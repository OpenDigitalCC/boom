use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask spew);
use Odoo::Test::FakeOdoo;

# lab-36 O-26: an apply that stops on a failed change carries, in its answer, the failed change's key, model, action
# and Odoo's own message, as the journal holds it: through the library (the result object), through oom-ops --json
# and through the oomd wire. Odoo's words are in `message`; the run's kind is still the caller's to name.

my $J = JSON::PP->new->canonical;
my $WHY = "You can not enter an attendance in a submitted timesheet.\nSecond line, which the journal keeps whole.";
my @WANT = ( { seq => 1, key => 'refuse:7', action => 'custom', model => 'purchase.order', id => 7, message => $WHY } );

# ---- the library
{
    $ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops';
    require Odoo::Ops::Registry;
    my $tmp = tempdir( CLEANUP => 1 );
    mkdir "$tmp/runs";
    my $fake = Odoo::Test::FakeOdoo->new( fields => { 'purchase.order' => { name => { type => 'char', store => 1 } } }, records => { 'purchase.order' => [ { id => 7, name => 'PO7' } ] } );
    my $ctx = sub (%c) { Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 't', runs_dir => "$tmp/runs", %c ),
        credential => { login => 't', api_key => 'k' }, transport => $fake, retries => [0] ) };
    my $plan = Odoo::Ops::Registry->new->class_for('test.fail')->new( ctx => $ctx->(), params => { why => $WHY =~ s/\n/\\n/gr } )->run;
    my $d = "$tmp/runs/one";
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => 't' );
    my $r = Odoo::Ops::Runner->apply( $ctx->( allow_writes => 1, approval => 'none' ), $plan, dir => $d );
    ok( !$r->ok, 'library: the apply did not complete' );
    is_deeply( $r->failed_changes, \@WANT, 'library: failed_changes carries key, model, action and Odoo\'s message' );
    is_deeply( $r->to_hash->{failed_changes}, \@WANT, '... and to_hash too' );
    my ( undef, $jl ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} );
    is( $jl->[0]{error}{message}, $WHY, '... the same words the journal holds' );

    # a change refused with a code: failed_changes carries the code, as the journal does
    my $p2 = Odoo::Ops::Registry->new->class_for('test.fail')->new( ctx => $ctx->(), params => { why => 'not yours', code => 'not-yours' } )->run;
    my $d2 = "$tmp/runs/two";
    mkdir $d2;
    $p2->save("$d2/plan.json");
    Odoo::Ops::Runs->index_plan( $d2, $p2, now => time, by => 't' );
    my $r2 = Odoo::Ops::Runner->apply( $ctx->( allow_writes => 1, approval => 'none' ), $p2, dir => $d2 );
    is( $r2->failed_changes->[0]{code}, 'not-yours', 'library: a refused change\'s failed_changes entry carries its code' );
    is( $r2->to_hash->{failed_changes}[0]{code}, 'not-yours', '... and to_hash too' );
    ok( !exists $r->failed_changes->[0]{code}, '... and a fault with no code carries none' );
    is( $jl->[0]{outcome}, 'failed', '... outcome failed' );
}

# ---- oom-ops --json
{
    my $w = oomd_world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $run = sub (@a) { my $cmd = join ' ', $^X, 'bin/oom-ops', @a, "2>$w->{dir}/err"; my $out = qx($cmd); return ( $out, $? >> 8 ) };
    my ( $out ) = $run->( 'run', 'test.fail', '--conf', $w->{ops_conf}, '--set', q('why=Odoo said no, in its own words.'), '--json' );
    my $p = JSON::PP->new->decode($out);
    $run->( 'approve', '--conf', $w->{ops_conf}, '--plan', $p->{plan} );
    my $rc;
    ( $out, $rc ) = $run->( 'apply', '--conf', $w->{ops_conf}, '--plan', $p->{plan}, '--json' );
    is( $rc, 3, '--json: apply exits 3' );
    my $r = JSON::PP->new->decode($out);
    is_deeply( $r->{failed_changes}, [ { seq => 1, key => 'refuse:7', action => 'custom', model => 'purchase.order', id => 7, message => 'Odoo said no, in its own words.' } ],
        '--json: failed_changes carries key, model, action and the message' );
    is( $r->{counts}{failed}, 1, '--json: and the counts say failed' );
    # lab-36 O-30: with --json nothing that belongs in the answer goes to stderr
    open my $fh, '<', "$w->{dir}/err" or die;
    my $err = do { local $/; <$fh> };
    close $fh;
    unlike( $err, qr/applied\. Verify|fields \(what each row key means\)/, '--json: stderr holds no hint' );
    like( $r->{hints}[0], qr/\Aapplied\. Verify against Odoo itself; journal: \S+\z/, '--json: as hints' );
}

# ---- the oomd wire
{
    my $w = oomd_world();
    oomd_start( $w, name => 'fa', extra => "workers = 1\n" );
    my $plan = oomd_ask( $w, 'fa', { op => 'test.fail', params => { why => 'Refused by Odoo over the wire.' } } );
    ok( $plan->{ok}, 'oomd: the plan is made' ) or diag $J->encode($plan);
    my $ap = oomd_ask( $w, 'fa', { phase => 'approve', plan => $plan->{result}{path} } );
    ok( $ap->{ok}, 'oomd: approved' );
    my $do = oomd_ask( $w, 'fa', { phase => 'apply', plan => $plan->{result}{path} } );
    ok( $do->{ok}, 'oomd: the apply request is answered' ) or diag $J->encode($do);
    is( $do->{result}{result}{counts}{failed}, 1, 'oomd: the answer says a change failed' );
    is_deeply( $do->{result}{result}{failed_changes}, [ { seq => 1, key => 'refuse:7', action => 'custom', model => 'purchase.order', id => 7, message => 'Refused by Odoo over the wire.' } ],
        'oomd: the answer carries key, model, action and the message' );
    oomd_stop( $w, 'fa' );
}

done_testing;
