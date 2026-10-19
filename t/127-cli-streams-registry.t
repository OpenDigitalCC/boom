use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Registry;
use Odoo::Test::Oomd qw(oomd_world);

# lab-36 O-30 and O-31: with --json oom-ops run writes nothing to stderr that belongs in the answer; without it the hint
# follows the answer when the streams are read together. A pack operation not found where its name says names the pack, the
# folder looked in and the file expected, and no scan of the other namespaces is made.

# ---- O-30
{
    my $w = oomd_world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $err = "$w->{dir}/err";
    my $run = sub (@a) { my $out = qx(@{[ join ' ', $^X, 'bin/oom-ops', @a, "2>$err" ]}); open my $fh, '<', $err or die; my $e = do { local $/; <$fh> }; close $fh; return ( $out, $e ) };
    my ( $out, $e ) = $run->( 'run', 'test.echo', '--conf', $w->{ops_conf}, '--json' );
    is( $e, '', 'a read with --json: stderr is empty' );
    ok( JSON::PP->new->decode($out)->{fields}, '... and the fields block is in the answer' );
    ( $out, $e ) = $run->( 'run', 'test.fail', '--conf', $w->{ops_conf}, '--json' );
    is( $e, '', 'a plan with --json: stderr is empty' );
    ok( JSON::PP->new->decode($out)->{plan}, '... and the plan is the answer' );

    # the streams read together: the answer, then the hint
    my $both = qx(@{[ join ' ', $^X, 'bin/oom-ops', 'run', 'test.echo', '--conf', $w->{ops_conf}, '2>&1' ]});
    like( $both, qr/\A\{.*\}\nfields \(what each row key means\): oom-ops run test\.echo --schema --conf \S+\n\z/s, 'without --json the hint follows the whole answer' );
    my ($json) = $both =~ /\A(\{.*\})\nfields \(/s;
    ok( eval { JSON::PP->new->decode($json); 1 }, '... so the answer before it is one JSON document' );
}

# ---- O-31
{
    my $tmp = tempdir( CLEANUP => 1 );
    sub put ( $path, $text ) { make_path( ( $path =~ m{\A(.*)/[^/]+\z} )[0] ); open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
    my $root = "$tmp/packs";
    put( "$root/lab31/pack.yaml", "name: lab31\nversion: 1.0.0\noom_min: \"0.30\"\nnamespace: Odoo::Pack::Lab31\nseries: [18]\nsummary: a pack\n" );
    put( "$root/lab31/lib/Odoo/Pack/Lab31/Hello.pm", "package Odoo::Pack::Lab31::Hello;\nuse strict; use warnings;\nuse parent 'Odoo::Ops::Operation';\nsub op_name { 'lab31.hello' }\nsub summary { 'hi' }\nsub params { {} }\nsub report { { hello => 1 } }\n1;\n" );
    # an operation file in the wrong folder (a sub folder the registry does not read)
    put( "$root/lab31/lib/Odoo/Pack/Lab31/Time/Off_request.pm", "package Odoo::Pack::Lab31::Time::Off_request;\nuse strict; use warnings;\nuse parent 'Odoo::Ops::Operation';\nsub op_name { 'lab31.time_off_request' }\n1;\n" );
    my $reg = Odoo::Ops::Registry->new( cache_dir => "$tmp/cache", pack_dirs => [$root], packs => 1 );
    ok( $reg->class_for('lab31.hello'), 'the pack operation in its folder is found' );

    my $said = '';
    my $e;
    {
        local *STDERR;
        open STDERR, '>', \$said or die;
        $e = eval { $reg->class_for('lab31.time_off_request'); 1 } ? undef : $@;
    }
    ok( $e, 'an operation of the pack that its folder does not hold is refused' );
    is( $e->kind, 'usage', 'usage' );
    like( $e->message, qr/\Apack lab31 has no operation 'lab31\.time_off_request'/, 'it names the pack and the operation' );
    like( $e->message, qr{looked in \Q$root\E/lab31/lib/Odoo/Pack/Lab31/, which holds Hello\.pm}, '... the folder it looked in and what it holds' );
    like( $e->message, qr/expected a module there \(such as TimeOffRequest\.pm\) whose op_name is 'lab31\.time_off_request'/, '... and the file it expected' );
    like( $e->fix, qr{put the operation's module in \Q$root\E/lab31/lib/Odoo/Pack/Lab31/}, '... with the fix' );
    unlike( $e->message . $said, qr/scanning every namespace/, 'no scan of every namespace is announced' );
    is( $said, '', '... and nothing was written to stderr' );

    # a name that is no pack's still scans, and says so once on stderr as before
    $said = '';
    {
        local *STDERR;
        open STDERR, '>', \$said or die;
        eval { $reg->class_for('nope.x') };
    }
    like( $said, qr/scanning every namespace/, 'a name no pack owns is looked for as before' );
}

done_testing;
