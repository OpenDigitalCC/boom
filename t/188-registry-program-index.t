#!/usr/bin/perl
use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use lib 'lib';
use Odoo::JSON;
use File::Path qw(make_path);
use File::Temp qw(tempdir);

# docs/specs/perf-51.md Q-3: an extra namespace costs nothing on a cold or read-only cache. (1) The index a program ships
# beside its modules is read before any scan, and only while the modules are as they were when it was built; (2) a scan
# reads a literal op_name from the source without compiling the module, and compiles any module whose text it cannot be
# sure of.

my $tmp = tempdir( CLEANUP => 1 );
my $lib = "$tmp/lib/Ex/Packs";
make_path($lib);

sub put ( $file, $body ) {
    open my $fh, '>', "$lib/$file.pm" or die "$file: $!";
    print {$fh} $body;
    close $fh;
}
my $tail = "sub summary { 's' } sub pack { undef } sub params { +{} } sub read_scope { +{} } sub write_scope { +{} } sub report { +{} }\n1;\n";
sub op ( $file, $decl, $extra = '' ) { put( $file, "package Ex::Packs::$file;\nuse parent 'Odoo::Ops::Operation';\n$extra\n$decl\n$tail" ) }

# the literal forms
op( 'Plain',  q{sub op_name { 'ex.plain' }} );
op( 'Sig',    q{sub op_name ($class) { "ex.sig" }} );
op( 'Spaced', q{sub op_name    ( $class )  { 'ex.spaced'; }} );
# a name in a comment is no declaration; the real one is read
op( 'Commented', q{sub op_name { 'ex.commented' }}, q{# sub op_name { 'fake.commented' }} );
# texts that deceive the reader: each must be compiled, and indexed by what it answers
op( 'Heredoc', q{sub op_name ($class) { 'ex.' . 'heredoc' }}, qq{my \$t = <<'END';\nsub op_name { 'fake.heredoc' }\nEND} );
op( 'Pod', q{sub op_name ($class) { 'ex.' . 'pod' }}, qq{\n=pod\n\nsub op_name { 'fake.pod' }\n\n=cut\n} );
op( 'Trailing', q{sub op_name ($class) { 'ex.' . 'trailing' } # was sub op_name { 'fake.trailing' }} );
op( 'Computed', q{sub op_name ($class) { lc 'EX.COMPUTED' }} );
op( 'Multiline', q{sub op_name ($class) { 'ex.' . 'multiline' }}, qq{my \$s = q{\nsub op_name { 'fake.multiline' }\n};} );
put( 'Child', "package Ex::Packs::Child;\nuse parent 'Ex::Packs::Plain';\n1;\n" );    # inherits a name it does not declare: not an operation of its own
# not an operation at all
put( 'Helper', "package Ex::Packs::Helper;\nsub op_name { 'ex.helper' }\n1;\n" );

my %want = (
    'ex.plain' => 'Plain', 'ex.sig' => 'Sig', 'ex.spaced' => 'Spaced', 'ex.commented' => 'Commented', 'ex.heredoc' => 'Heredoc',
    'ex.pod' => 'Pod', 'ex.trailing' => 'Trailing', 'ex.computed' => 'Computed', 'ex.multiline' => 'Multiline',
);
my %literal  = map { $_ => 1 } qw(Plain Sig Spaced Commented);
my $expected = { map { $_ => "Ex::Packs::$want{$_}" } keys %want };
# Child isa Plain isa Operation, answering ex.plain: the registry holds one package per name
my $child_clash = qr/claimed by both/;

sub run_perl ( $code, %env ) {
    local %ENV = ( %ENV, %env );
    my $out = qx{$^X -Ilib -I$tmp/lib -e '$code' 2>&1};
    return $out;
}
# 1. the plain scan: a literal is read, the rest compiled; Child and Helper are told apart. Child inherits ex.plain, so the
# scan of this namespace as written is refused as a clash: take it out for the rest.
{
    my $out = run_perl(q{ use Odoo::Ops::Registry; eval { Odoo::Ops::Registry->scan_namespace("Ex::Packs"); 1 } and print "no clash\n"; print $@->message });
    like( $out, $child_clash, 'a module inheriting an operation answers its name too: the clash is the loader\'s, as before' );
}
unlink "$lib/Child.pm";

my $names = q{ use Odoo::Ops::Registry; use Odoo::JSON; my $o = Odoo::Ops::Registry->scan_namespace("Ex::Packs"); print Odoo::JSON->new->canonical->encode( { ops => $o, loaded => [ sort map { s{Ex/Packs/}{}r =~ s{\.pm}{}r } grep { m{^Ex/Packs/} } keys %INC ] } ) };
{
    my $out = run_perl($names);
    my $got = eval { Odoo::JSON::decode($out) };
    ok( $got, 'the scan answers' ) or diag $out;
    is_deeply( $got->{ops}, $expected, 'every operation is indexed under the name it answers (a comment, here-document or POD block with another name does not mislead)' );
    is_deeply( [ sort grep { $literal{$_} } @{ $got->{loaded} } ], [], 'a module that declares its name as a literal was not compiled' );
    is_deeply( [ sort grep { !$literal{$_} } @{ $got->{loaded} } ], [ sort 'Helper', grep { !$literal{$_} } map { $want{$_} } keys %want ], '... and every module the reader could not be sure of was (and Helper, which declares no parent)' );
}
# the index builders compile everything
{
    my $out = run_perl(q{ use Odoo::Ops::Registry; use Odoo::JSON; Odoo::Ops::Registry->scan_namespace("Ex::Packs", compile => 1); print join ",", sort map { s{Ex/Packs/}{}r =~ s{\.pm}{}r } grep { m{^Ex/Packs/} } keys %INC });
    like( $out, qr/\bCommented\b/, 'compile => 1 loads the literal modules too' );
    like( $out, qr/\bPlain\b/, '... Plain among them' );
}

# 2. the shipped index: written beside the modules, used with no cache directory, and not when stale
my $built = qx{$^X scripts/build-registry-index.pl --namespace Ex::Packs --lib $tmp/lib 2>&1};
like( $built, qr/wrote \Q$lib\E\/registry-index\.json \(9 operations\)/, 'the builder writes registry-index.json beside the modules of the namespace' );
ok( -f "$lib/registry-index.json", '... the file is there' );
my $reg = q{ use Odoo::Ops::Registry; use Odoo::JSON; my $r = Odoo::Ops::Registry->new( namespaces => ["Ex::Packs"] ); print Odoo::JSON->new->canonical->encode( { names => [ $r->names ], loaded => scalar( grep { m{^Ex/Packs/} } keys %INC ) } ) };
{
    my $cache = "$tmp/cache1";
    my $out = run_perl( $reg, XDG_CACHE_HOME => $cache, HOME => $tmp );
    my $got = Odoo::JSON::decode($out);
    is_deeply( $got->{names}, [ sort keys %$expected ], 'a registry reads the shipped index' );
    is( $got->{loaded}, 0, '... and compiles no module of the namespace' );
    ok( !-e "$cache/oom/registry-index.json", '... and keeps nothing in the cache directory' );
    my $none = Odoo::JSON::decode( run_perl( $reg, XDG_CACHE_HOME => '/nonexistent/x', HOME => '/nonexistent' ) );
    is( $none->{loaded}, 0, 'the same with a cache directory that cannot be made' );
}
# a module changed after the index was built: the index is not used
{
    my $path = "$lib/Plain.pm";
    open my $fh, '>>', $path or die;
    print {$fh} "# edited\n";
    close $fh;
    my $out = Odoo::JSON::decode( run_perl( $reg, XDG_CACHE_HOME => "$tmp/cache2", HOME => $tmp ) );
    is_deeply( $out->{names}, [ sort keys %$expected ], 'a stale index is ignored: the namespace is scanned and answers the same' );
    ok( -f "$tmp/cache2/oom/registry-index.json", '... and the scan is kept in the cache directory, as before' );
    # a rewritten index of the same files is used again
    qx{$^X scripts/build-registry-index.pl --namespace Ex::Packs --lib $tmp/lib 2>&1};
    my $again = Odoo::JSON::decode( run_perl( $reg, XDG_CACHE_HOME => "$tmp/cache3", HOME => $tmp ) );
    is( $again->{loaded}, 0, 'rebuilt, the index is used again' );
}
# an index that is not this namespace's, or not JSON
{
    open my $fh, '>', "$lib/registry-index.json" or die;
    print {$fh} '{"namespaces":{"Other::Packs":{"signature":"x","ops":{"ex.fake":"Other::Packs::Fake"}}}}';
    close $fh;
    my $out = Odoo::JSON::decode( run_perl( $reg, XDG_CACHE_HOME => "$tmp/cache4", HOME => $tmp ) );
    is_deeply( $out->{names}, [ sort keys %$expected ], 'an index that names another namespace is ignored' );
    open $fh, '>', "$lib/registry-index.json" or die;
    print {$fh} 'not json {';
    close $fh;
    $out = Odoo::JSON::decode( run_perl( $reg, XDG_CACHE_HOME => "$tmp/cache5", HOME => $tmp ) );
    is_deeply( $out->{names}, [ sort keys %$expected ], 'an index that is not JSON is ignored' );
}
# the package's own index is untouched by the option: no argument still writes it
{
    my $git = qx{git diff --stat -- lib/Odoo/Ops/registry-index.json};
    is( $git, '', 'the shipped index of the package is as the modules answer (scripts/build-registry-index.pl)' );
}

done_testing;
