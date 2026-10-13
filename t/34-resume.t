use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;

# Resume and the queue: resume_plan returns the rest of a run that failed or
# stopped; apply tells a row's failure from a dead connection and takes
# stop_after and only.

my $tmp = tempdir( CLEANUP => 1 );
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my %SCOPE = (
    'res.partner'     => [qw(create read write search_read)],
    'uom.uom'         => [qw(create read write search_read)],
    'product.product' => [qw(create read write search_read)],
);
sub new_plan ($fake, $n) { Odoo::Ops::Plan->new( op => 't.queue', instance => ctx_for($fake)->instance, input_count => $n, scope => {%SCOPE} ) }
# the plan is saved beside its journal, as oom-ops run and apply leave them
sub run_plan ($fake, $plan, %opts) {
    my $dir = tempdir( DIR => $tmp );
    $plan->save( File::Spec->catfile( $dir, 'plan.json' ) );
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir, %opts );
    return ( $r, $dir );
}
sub resume ($fake, $r) { Odoo::Ops::Runner->resume_plan( ctx_for($fake), $r->to_hash->{journal} ) }
sub partner ($key, %v) { ( bucket => 'create', action => 'create', model => 'res.partner', key => $key, vals => { name => $key, %v } ) }
sub names ($fake) { [ sort map { $_->{name} // "" } values %{ $fake->{data}{'res.partner'} } ] }
sub outcomes ($r) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} ); return { map { $_->{key} => $_->{outcome} } @$ch } }

# --- a failure in the middle, then resume -------------------------------------------------
my $fake = Odoo::Test::StockFixture->new;
my $o1 = $fake->insert( 'res.partner', { name => 'old1' } );
my $o2 = $fake->insert( 'res.partner', { name => 'old2' } );
my $plan = new_plan( $fake, 7 );
$plan->add( partner('p1') );
$plan->add( partner( 'p2', bogus => 1 ) );    # Odoo refuses this row
$plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $o1, key => 'w1', vals => { name => 'new1' }, before => { name => 'old1' } );
$plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $o2, key => 'w2', vals => { name => 'new2' }, before => { name => 'old2' } );
$plan->add( partner( 'p5', ), unique_by => 'name' );
$plan->add( bucket => 'held', action => 'hold', key => 'h6', reason => 'needs a person' );
$plan->add( bucket => 'skip', action => 'skip', key => 's7', reason => 'already there' );
$plan->finalize;

my ( $r1, $dir1 ) = run_plan( $fake, $plan );
is_deeply( [ @{ $r1->counts }{qw(done failed not_attempted)} ], [ 1, 1, 5 ], 'stopped at the first failure: p1 done, p2 failed, the rest not attempted' ) or diag explain $r1->counts;
is_deeply( outcomes($r1), { p1 => 'done', p2 => 'failed' }, 'the journal holds the attempted ones only' );

# a person edits one of the rows meanwhile, and a row the failed attempt left half-done exists
$fake->record( 'res.partner', $o2 )->{name} = 'edited by hand';
$fake->insert( 'res.partner', { name => 'p5' } );

my $res = resume( $fake, $r1 );
is( $res->op, 't.queue', 'the resume plan is of the same operation' );
is_deeply( [ map { $_->{key} } @{ $res->changes } ], [qw(p2 w1 w2 p5)], 'the failed and not-attempted changes, in their original order, keys unchanged; holds and skips not carried' )
    or diag explain [ map { $_->{key} } @{ $res->changes } ];
is_deeply( $res->buckets, { create => 2, write => 1, stale => 1 }, 'the changed row is held stale in the new plan, the rest carried' ) or diag explain $res->buckets;
my %rc = map { $_->{key} => $_ } @{ $res->changes };
is( $rc{w2}{action}, 'hold', 'w2 (record edited since planning) is held' );
like( $rc{w2}{reason}, qr/^stale: res\.partner \Q$o2\E changed/, 'with the reason' );
is( $rc{w1}{action}, 'write', 'w1 (unchanged) is carried' );
is_deeply( $rc{w1}{before}, { name => 'old1' }, 'with its before-image' );
is( $rc{p5}{unique_by}, 'name', 'a create keeps unique_by' );
is( $rc{p2}{resumes}, 2, 'a carried change names the change it resumes' );
my $rh = $res->to_hash;
is( $rh->{applied}, 0, 'unapplied' );
ok( $rh->{fingerprint}, 'and sealed' );
is( $rh->{params}{resumes}, $r1->to_hash->{journal}, 'the plan says which run it resumes' );
ok( ( grep { /^resumes .*: 4 changes failed or were not attempted/ } @{ $rh->{notes} } ), 'and notes it' ) or diag explain $rh->{notes};
is( $rh->{input_count}, 4, 'every carried change counts (buckets sum)' );

# p2 is still bad: continue past it. p5 is found by unique_by and skipped.
my ( $r2 ) = run_plan( $fake, $res, continue_on_error => 1 );
is_deeply( outcomes($r2), { p2 => 'failed', w1 => 'done', w2 => 'held', p5 => 'skipped' }, 'resumed: the bad row fails again, w1 done, w2 held, p5 reused' ) or diag explain outcomes($r2);
is( $fake->record( 'res.partner', $o1 )->{name}, 'new1', 'w1 written' );
is( $fake->record( 'res.partner', $o2 )->{name}, 'edited by hand', 'w2 left alone' );
is( scalar( grep { $_ eq 'p5' } @{ names($fake) } ), 1, 'p5 exists once' );

# --- a $ref to a record the first run made is replaced by its id ---------------------------------
my $f2 = Odoo::Test::StockFixture->new;
my $rp = new_plan( $f2, 3 );
$rp->add( bucket => 'unit', action => 'create', model => 'uom.uom', key => 'u', ref => 'u', vals => { name => 'Box' } );
$rp->add( partner( 'bad', bogus => 1 ) );
$rp->add( bucket => 'product', action => 'create', model => 'product.product', key => 'prod', vals => { name => 'Thing', uom_id => { '$ref' => 'u' } } );
$rp->finalize;
my ($rr) = run_plan( $f2, $rp );
is_deeply( outcomes($rr), { u => 'done', bad => 'failed' }, 'ref: the unit made, the bad row failed, the product not attempted' );
my ($made) = grep { $_->{name} eq 'Box' } values %{ $f2->{data}{'uom.uom'} };
my $rrp = resume( $f2, $rr );
my ($prod) = grep { $_->{key} eq 'prod' } @{ $rrp->changes };
is( $prod->{vals}{uom_id}, $made->{id}, 'the $ref became the id the first run created' );

# --- a row's fault continues, a dead connection stops ----------------------------------------------
my $f3 = Odoo::Test::StockFixture->new;
my $q = new_plan( $f3, 4 );
$q->add( partner('a') );
$q->add( partner( 'b', bogus => 1 ) );
$q->add( partner('c') );
$q->add( partner('d') );
$q->finalize;
my ($rq) = run_plan( $f3, $q, continue_on_error => 1 );
is_deeply( outcomes($rq), { a => 'done', b => 'failed', c => 'done', d => 'done' }, 'continue-on-error: a refused row is failed and the next rows go on' );
is( $rq->counts->{not_attempted}, 0, 'nothing left' );

my $f4 = Odoo::Test::StockFixture->new;
$f4->{fail}{'uom.uom.create'} = Odoo::Error->new( kind => 'transport', message => 'connection refused' );
my $t = new_plan( $f4, 4 );
$t->add( partner('a') );
$t->add( bucket => 'unit', action => 'create', model => 'uom.uom', key => 'b', vals => { name => 'Box' } );
$t->add( partner('c') );
$t->add( partner('d') );
$t->finalize;
my ($rt) = run_plan( $f4, $t, continue_on_error => 1 );
is_deeply( outcomes($rt), { a => 'done', b => 'failed' }, 'a transport fault stops the run even with continue-on-error' ) or diag explain outcomes($rt);
is( $rt->counts->{not_attempted}, 2, 'the rest are not attempted, not marked failed' );
is( $rt->counts->{failed}, 1, 'one failure' );
my ( undef, $tch ) = Odoo::Ops::Journal->read( $rt->to_hash->{journal} );
is( $tch->[1]{error}{kind}, 'transport', 'journalled as a transport fault' );
my $rest = resume( $f4, $rt );
is_deeply( [ map { $_->{key} } @{ $rest->changes } ], [qw(b c d)], 'and resume plans the failed row and the two not attempted' );

# --- stop_after ------------------------------------------------------------------------------------------
my $f5 = Odoo::Test::StockFixture->new;
my $s = new_plan( $f5, 6 );
$s->add( partner('k1') );
$s->add( partner( 'k2', bogus => 1 ) );
$s->add( partner('k3') );
$s->add( partner( 'k4', bogus => 1 ) );
$s->add( partner('k5') );
$s->add( partner('k6') );
$s->finalize;
my ($rs) = run_plan( $f5, $s, stop_after => 2 );
is_deeply( outcomes($rs), { k1 => 'done', k2 => 'failed', k3 => 'done', k4 => 'failed' }, 'stop-after 2: carries on past the first failure, stops at the second' ) or diag explain outcomes($rs);
is( $rs->counts->{not_attempted}, 2, 'two not attempted' );
is( $rs->stopped_by, 4, 'stopped by change 4' );
my ($rs1) = run_plan( Odoo::Test::StockFixture->new, $s, stop_after => 1 );
is_deeply( outcomes($rs1), { k1 => 'done', k2 => 'failed' }, 'stop-after 1 is the default stop' );

# --- only ------------------------------------------------------------------------------------------------------
my $f6 = Odoo::Test::StockFixture->new;
my $w = $f6->insert( 'res.partner', { name => 'w-old' } );
my $o = new_plan( $f6, 5 );
$o->add( partner('r1') );
$o->add( partner('r2') );
$o->add( bucket => 'write', action => 'write', model => 'res.partner', id => $w, key => 'wr', vals => { name => 'w-new' }, before => { name => 'w-old' } );
$o->add( partner('r4') );
$o->add( partner('r5') );
$o->finalize;
$f6->record( 'res.partner', $w )->{name} = 'someone else';    # the write is stale
my $none = eval { run_plan( $f6, $o ); 1 } ? undef : $@;
like( "$none", qr/plan is stale: .*change\(s\) 3/, 'without only, the stale write refuses the whole plan' );
my ($ro) = run_plan( $f6, $o, only => [qw(r2 r4)] );
is_deeply( outcomes($ro), { r2 => 'done', r4 => 'done' }, 'only: the named rows applied' );
is( $ro->counts->{not_attempted}, 3, 'the rest not attempted' );
ok( !( grep { $_ eq 'r1' || $_ eq 'r5' } @{ names($f6) } ), 'and nothing else written' );
my $more = resume( $f6, $ro );
is_deeply( [ map { $_->{key} } @{ $more->changes } ], [qw(r1 wr r5)], 'resume after only plans the rest (the stale write held)' ) or diag explain [ map { [ $_->{key}, $_->{action} ] } @{ $more->changes } ];

done_testing;
