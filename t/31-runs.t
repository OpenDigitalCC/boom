use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::FakeOdoo;

sub caught :prototype(&) { my $c = shift; local $@; eval { $c->(); 1 } ? undef : $@ }

my $tmp  = tempdir( CLEANUP => 1 );
my $root = "$tmp/runs";
mkdir $root;

my $T0   = 1790000000;                     # the injected clock, moved by the tests
my $now  = $T0;
my $inst = { url => 'https://odoo.example', db => 'd', login => 'tester' };

my %fields = ( 'x.item' => { name => { type => 'char', store => 1 } } );

sub mkplan (%o) {
    my $p = Odoo::Ops::Plan->new( op => $o{op} // 'test.make', instance => $inst, params => $o{params} // {},
        input_count => 1, created => Odoo::Ops::iso_time( $o{at} // $now ), actor => 'planner' );
    $p->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => $o{name} // 'one' } );
    $p->set_scope( { 'x.item' => [qw(create read)] } );
    return $p->finalize;
}

# a run folder as `oom-ops run` leaves it
sub plan_run ($plan, $stamp) {
    my $dir = "$root/$stamp-" . $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $now, by => 'planner' );
    return $dir;
}

sub ctx_for (%conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( %$inst, runs_dir => $root, allow_writes => 1, %conf ),
        credential => { login => 'tester', api_key => 'k' },
        transport  => Odoo::Test::FakeOdoo->new( fields => \%fields, records => {} ),
        retries    => [0], now => sub { $now } );
}

sub code_of ($err) { ref $err && $err->can('code') ? $err->code : 'none' }

my $runs = Odoo::Ops::Runs->new( dir => $root, now => sub { $now } );

# --- planned, approved, applied, failed, expired -----------------------------------------------

my $pa  = mkplan( name => 'a', params => { n => 1 } );
my $da  = plan_run( $pa, '20261013100000' );
my $rec = $runs->get( File::Spec->abs2rel( $da, $root ) );
is( $rec->{state}, 'planned', 'a fresh run is planned' );
is( $rec->{planned}{by}, 'planner', 'planned by the actor' );
is_deeply( $rec->{buckets}, { create => 1 }, 'buckets summarised' );
is( $rec->{changes}, 1, 'change count' );
is( $rec->{fingerprint}, $pa->fingerprint, 'fingerprint kept' );
is( $rec->{expires}, Odoo::Ops::iso_time( $T0 + 86400 ), 'expires 24 hours after planning' );
is_deeply( $rec->{instance}, $inst, 'instance recorded' );
my $id_a = $rec->{id};
like( $runs->record($id_a)->{paths}{journal}, qr/journal\.jsonl\z/, 'record names the journal path' );

# --- the gate -----------------------------------------------------------------------------------

is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for(), $pa, dir => $da ) } ), 'unapproved',
    'apply refuses an unapproved run (approval defaults to required)' );
like( caught { Odoo::Ops::Runner->apply( ctx_for(), $pa, dir => $da ) }->message, qr/\Q$id_a\E/, 'and names the run' );
is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for(), $pa, dir => "$tmp/nowhere-" . int rand 1e6 ) } ), 'unapproved',
    'a folder with no run record is refused too' );
is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for( allow_writes => 0 ), $pa, dir => $da ) } ), 'read-only',
    "the Runner's own refusals stay first" );

$now += 60;
my $ap = $runs->approve( $id_a, by => 'sjm', note => 'looked at it' );
is( $ap->{state}, 'approved', 'approve moves the state' );
is( $runs->get($id_a)->{approval}{by}, 'sjm', 'approver recorded' );
is( $runs->get($id_a)->{approval}{note}, 'looked at it', 'note recorded' );
is( $runs->get($id_a)->{approval}{fingerprint}, $pa->fingerprint, 'approval carries the fingerprint' );

my $other = mkplan( name => 'edited' );    # same run folder, a different plan
is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for(), $other, dir => $da ) } ), 'approval-stale',
    'a plan other than the approved one is refused approval-stale' );

my $res = Odoo::Ops::Runner->apply( ctx_for(), $pa, dir => $da );
ok( $res->ok, 'the approved plan applies' );
my $done = $runs->get($id_a);
is( $done->{state}, 'applied', 'state applied' );
ok( $done->{result}{ok}, 'result ok' );
is( $done->{result}{counts}{done}, 1, 'result counts' );
is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for(), $pa, dir => $da ) } ), 'applied',
    'a second apply says applied, not unapproved' );
is( code_of( caught { $runs->approve($id_a) } ), 'state', 'an applied run cannot be approved' );

# approval = none needs no approval and still records
{
    my $p  = mkplan( name => 'free', op => 'test.free' );
    my $d  = plan_run( $p, '20261013101000' );
    ok( Odoo::Ops::Runner->apply( ctx_for( approval => 'none' ), $p, dir => $d )->ok, 'approval = none applies unapproved' );
    is( $runs->get( File::Spec->abs2rel( $d, $root ) )->{state}, 'applied', 'and the run is recorded applied' );
}
{
    # approval = self is for the workflow tools, which approve their own plan; the gate itself is the required one
    my $p = mkplan( name => 'selfgate', op => 'test.selfgate' );
    my $d = plan_run( $p, '20261013101500' );
    my $e = caught { Odoo::Ops::Runner->apply( ctx_for( approval => 'self' ), $p, dir => $d ) };
    ok( $e && $e->code eq 'unapproved', 'approval = self still refuses an unapproved plan: only a tool approves for itself' );
}
like( caught { Odoo::Ops::Config->new( %$inst, approval => 'maybe' ) }->message, qr/approval must be required, self or none/,
    'a bad approval value is a config error' );

# --- failed -------------------------------------------------------------------------------------

{
    my $p = Odoo::Ops::Plan->new( op => 'test.fail', instance => $inst, input_count => 2, created => Odoo::Ops::iso_time($now), actor => 'planner' );
    $p->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => 'ok' } );
    $p->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => 'bad', nonesuch => 1 } );
    $p->set_scope( { 'x.item' => [qw(create read)] } );
    $p->finalize;
    my $d = plan_run( $p, '20261013102000' );
    my $r = eval { Odoo::Ops::Runner->apply( ctx_for( approval => 'none' ), $p, dir => $d ) };
    ok( $r && !$r->ok, 'the second create fails' ) or diag $@;
    my $rec = $runs->get('20261013102000-test.fail');
    is( $rec->{state}, 'partly-applied', 'a run that stopped after applying a change is partly-applied' );
    ok( !$rec->{result}{ok}, 'with result.ok false' );
    is( $rec->{result}{stopped_by}, 2, 'and stopped_by set' );
}

# --- expired -------------------------------------------------------------------------------------

my $pe = mkplan( name => 'late', op => 'test.late' );
my $de = plan_run( $pe, '20261013103000' );
$runs->approve( '20261013103000-test.late', by => 'sjm' );
$now += 86400 + 1;
is( $runs->get('20261013103000-test.late')->{state}, 'expired', 'an approved run past its expiry is expired' );
is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for(), $pe, dir => $de ) } ), 'expired', 'apply refuses it expired' );
is( code_of( caught { Odoo::Ops::Runner->apply( ctx_for( approval => 'none' ), $pe, dir => $de ) } ), 'expired',
    'expiry holds with approval = none' );
is( code_of( caught { $runs->approve('20261013103000-test.late') } ), 'expired', 'and it cannot be approved' );

# plan_ttl is honoured
{
    my $p = mkplan( name => 'ttl', op => 'test.ttl', at => $now );
    my $d = "$root/20261014000000-test.ttl";
    mkdir $d;
    $p->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $p, now => $now, ttl => 3600 );
    is( $runs->get('20261014000000-test.ttl')->{expires}, Odoo::Ops::iso_time( $now + 3600 ), 'ttl sets expires' );
}

# --- superseded ----------------------------------------------------------------------------------

{
    my $p1 = mkplan( op => 'test.sup', params => { k => 1 }, name => 'x', at => $now );
    plan_run( $p1, '20261014010000' );
    my $p2 = mkplan( op => 'test.sup', params => { k => 1 }, name => 'y', at => $now + 5 );
    plan_run( $p2, '20261014010005' );
    my $p3 = mkplan( op => 'test.sup', params => { k => 2 }, name => 'z', at => $now + 3 );
    plan_run( $p3, '20261014010003' );
    is( $runs->get('20261014010000-test.sup')->{state}, 'superseded', 'an earlier plan of the same op and params is superseded' );
    is( $runs->get('20261014010005-test.sup')->{state}, 'planned', 'the later one stands' );
    is( $runs->get('20261014010003-test.sup')->{state}, 'planned', 'other params are not superseded' );
}

# --- filters, order -------------------------------------------------------------------------------

{
    my @all = $runs->list;
    my @ids = map { $_->{id} } @all;
    is_deeply( \@ids, [ sort { $b cmp $a } @ids ], 'newest first' );
    is_deeply( [ map { $_->{id} } $runs->list( state => 'applied' ) ],
        [ '20261013101000-test.free', $id_a ], 'filter by state' );
    is_deeply( [ map { $_->{op} } $runs->list( op => 'test.ttl' ) ], ['test.ttl'], 'filter by op' );
    is( scalar( $runs->list( instance => 'https://odoo.example' ) ), scalar(@all), 'filter by instance url' );
    is( scalar( $runs->list( instance => 'other' ) ), 0, 'and a different instance finds none' );
    is( scalar( $runs->list( since => Odoo::Ops::iso_time( $T0 + 3 * 86400 ) ) ), 0, 'since a later date finds none' );
    ok( scalar( $runs->list( since => '2000-01-01' ) ), 'since an early date finds them' );
}

# --- run.json rebuilt when missing -----------------------------------------------------------------

{
    my $before = $runs->get($id_a);
    unlink "$da/run.json";
    ok( !-e "$da/run.json", 'run.json removed' );
    my $after = Odoo::Ops::Runs->new( dir => $root, now => sub { $now } )->get($id_a);
    is( $after->{state}, 'applied', 'rebuilt from result.json: applied' );
    is( $after->{fingerprint}, $before->{fingerprint}, 'same fingerprint' );
    ok( $after->{result}{ok}, 'result recovered' );
    ok( -e "$da/run.json", 'and run.json written again' );

    # a planned run with no index
    my $p = mkplan( op => 'test.old', name => 'old', at => $now );
    my $d = "$root/20261014020000-test.old";
    mkdir $d;
    $p->save("$d/plan.json");
    is( $runs->get('20261014020000-test.old')->{state}, 'planned', 'a plan with no run.json lists as planned' );
    is( $runs->get('20261014020000-test.old')->{planned}{by}, 'planner', 'planner read from the plan' );
}

# --- revert marks the original -----------------------------------------------------------------------

{
    my $p = mkplan( op => 'test.orig', name => 'orig', at => $now );
    my $d = plan_run( $p, '20261014030000' );
    $runs->approve( '20261014030000-test.orig', by => 'sjm' );
    $runs->mark_reverted( '20261014030000-test.orig', '20261014030100-revert' );
    my $r = $runs->get('20261014030000-test.orig');
    is( $r->{state}, 'reverted', 'mark_reverted' );
    is( $r->{reverted}{by_run}, '20261014030100-revert', 'names the revert run' );
}

is( $runs->get('nope'), undef, 'unknown run is undef' );
my $e = caught { $runs->record('nope') };
like( $e->message, qr/no run 'nope'/, 'record on an unknown run names it' );
is( $e->kind . '/' . $e->code, 'refused/unknown-run', 'and refuses it unknown-run' );

done_testing;
