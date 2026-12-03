use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# stock-55: a transfer that stops at reserved (stock.transfer, stop=reserved), validate and cancel by id
# (stock.validate, stock.cancel), and what each revert says.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub journal ($r) { ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] }
sub why ($r) { join ' | ', map { $_->{error}{message} // $_->{reason} // '' } grep { $_->{error} || $_->{reason} } @{ journal($r) } }
sub state ($fake, $id) { $fake->record( 'stock.picking', $id )->{state} }
sub reserved ($fake, $q) { $fake->record( 'stock.quant', $q )->{reserved_quantity} }
sub qty ($fake, $q) { $fake->record( 'stock.quant', $q )->{quantity} }

sub fresh () {
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    $fake->record( 'ir.module.module', 3 )->{state} = 'installed';    # product_expiry
    return $fake;
}
my %where = ( from => 'WH/Stock', to => 'WH/Stock/Bay A', reason => 'the wall display shows it' );
# one reserved transfer: returns ( result, picking id, the journal entry of the transfer )
sub reserve ($fake, $quantity, %o) {
    my $plan = run_op( $fake, 'stock.transfer', %where, stop => 'reserved', lines => [ { product => 'C40', quantity => $quantity } ], %o );
    my $r = apply( $fake, $plan );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) };
    return ( $r, $e->{id}, $e );
}

ok( $reg->class_for($_), "$_ is registered" ) for qw(stock.validate stock.cancel);

# --- 1. stock.transfer: stop reserved ------------------------------------------------------------
{
    my $fake = fresh();
    my $plan = run_op( $fake, 'stock.transfer', %where, stop => 'reserved', lines => [ { product => 'C40', quantity => '30' } ] );
    my $c = $plan->changes->[0];
    is( $c->{vals}{stop}, 'reserved', 'the plan carries stop=reserved' );
    ok( !exists $c->{irreversible}, 'it is not marked irreversible: the revert cancels' );
    ok( !( grep { $_->[1] eq 'button_validate' } @{ $c->{calls} } ), 'and declares no validation' );
    ok( ( grep { $_->[1] eq 'action_assign' } @{ $c->{calls} } ), 'but the assignment' );
    my $default = run_op( $fake, 'stock.transfer', %where, lines => [ { product => 'C40', quantity => '30' } ] );
    ok( !exists $default->changes->[0]{vals}{stop}, 'the default plan is as it was: no stop in it' );
    like( $default->changes->[0]{irreversible}, qr/opposite transfer/, '... and still irreversible by the opposite transfer' );
    like( caught { run_op( $fake, 'stock.transfer', %where, stop => 'sideways', lines => [ { product => 'C40', quantity => '1' } ] ) }, qr/stop is 'validated' or 'reserved', got 'sideways'/, 'any other stop is usage' );
    like( caught { run_op( $fake, 'stock.transfer', %where, stop => 'reserved', lines => [ { product => 'C40', quantity => '1', result_package => 'PAL-12' } ] ) },
        qr/row 1: stop=reserved names a result_package only with a lot or a package/, 'a row that names only a result package is refused, naming the row (stock-56: a lot or package is reserved as named)' );

    my ( $r, $pid, $e ) = reserve( $fake, '30' );
    ok( $r->ok, 'applied' ) or diag why($r);
    is( $r->verified, 1, 'and verified' );
    is( state( $fake, $pid ), 'assigned', 'the picking is assigned, not done' );
    is( $e->{returned}{pickings}[0]{id}, $pid, 'the answer names the picking id' );
    like( $e->{returned}{name}, qr/\S/, 'and its name' );
    is( $e->{returned}{state}, 'assigned', 'and its state' );
    my ($m) = @{ $e->{returned}{moves} };
    is_deeply( [ @$m{qw(planned reserved)} ], [ 30, 30 ], 'the move: 30 planned, 30 reserved' );
    ok( !$m->{short}, 'not short' );
    is( reserved( $fake, 101 ), 30, 'Odoo reserved the stock' );
    is( qty( $fake, 101 ), 40, 'and moved none of it' );
    is( scalar( grep { $_->{state} eq 'done' && ( $_->{picking_id} // 0 ) == $pid } values %{ $fake->{data}{'stock.move.line'} } ), 0, 'nothing is done' );
    is( scalar( grep { ( $_->{action} // '' ) eq 'custom' && ( $_->{kind} // '' ) eq 'transfer' } @{ journal($r) } ), 1, 'it is journalled like every transfer' );

    # revert: the picking is cancelled and what it reserved is let go
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is( $undo->changes->[0]{handler}, 'stock.cancel', 'the revert is a cancel' );
    like( $undo->changes->[0]{reason}, qr/refused if it has been done since/, 'and says what happens if it was done' );
    my $ur = apply( $fake, $undo );
    ok( $ur->ok, 'the revert applied' ) or diag why($ur);
    is( state( $fake, $pid ), 'cancel', 'the picking is cancelled' );
    is( reserved( $fake, 101 ), 0, 'the reservation is let go' );
}

# a short reservation is reported, not decided
{
    my $fake = fresh();
    $fake->record( 'stock.quant', $_ )->{quantity} = 0 for 105, 106;    # nothing expired is in the way
    my ( $r, $pid, $e ) = reserve( $fake, '300' );
    ok( $r->ok, 'a reservation short of the demand is not an error' ) or diag why($r);
    is( $r->verified, 1, 'and is verified' );
    my ($m) = @{ $e->{returned}{moves} };
    is_deeply( [ @$m{qw(planned reserved)} ], [ 300, 220 ], 'planned 300, reserved 220' );
    ok( $m->{short}, 'the move is reported short' );
    ok( $e->{returned}{short}, 'and so is the picking' );
    is( state( $fake, $pid ), 'assigned', 'Odoo calls it assigned' );
}

# --- 2. stock.validate ------------------------------------------------------------------------------
{
    my $fake = fresh();
    my ( undef, $pid ) = reserve( $fake, '30' );
    my $plan = run_op( $fake, 'stock.validate', pickings => $pid );
    is_deeply( $plan->buckets, { validate => 1 }, 'an assigned picking is one validation' );
    like( $plan->changes->[0]{irreversible}, qr/return/, 'irreversible, with the way out' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied' ) or diag why($r);
    is( $r->verified, 1, 'verified' );
    is( state( $fake, $pid ), 'done', 'the picking is done' );
    is( qty( $fake, 101 ), 10, 'the reserved 30 left WH/Stock' );
    is( reserved( $fake, 101 ), 0, 'and the reservation is used up' );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) };
    is( $e->{returned}{state}, 'done', 'the answer: state after' );
    is_deeply( $e->{returned}{backorders}, [], 'no backorder' );
    is_deeply( $e->{returned}{wizards}, [], 'no wizard answered' );
    ok( !@{ $fake->{wizards_processed} // [] }, 'none was' );

    # its revert is refused, with the way out
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'the revert holds it irreversible' );
    like( $undo->summary->{held}[0]{reason}, qr/validated picking is undone by a return, which is a separate operation/, 'saying that a return undoes it' );
}

# every hold, per picking, with nothing written for a held picking
{
    my $fake = fresh();
    $fake->record( 'stock.quant', $_ )->{quantity} = 0 for 106;
    my ( undef, $ok ) = reserve( $fake, '5' );
    my ( undef, $gone ) = reserve( $fake, '6' );
    $fake->record( 'stock.picking', $gone )->{state} = 'done';
    my ( undef, $cancelled ) = reserve( $fake, '7' );
    $fake->record( 'stock.picking', $cancelled )->{state} = 'cancel';
    my ( undef, $waiting ) = reserve( $fake, '8' );
    $fake->record( 'stock.picking', $waiting )->{state} = 'confirmed';
    my ( undef, $short ) = reserve( $fake, '400' );
    # a reserved lot past its expiry (LX, id 6)
    my $xp = $fake->insert( 'stock.picking', { name => 'WH/INT/XP', state => 'assigned', picking_type_id => 3, location_id => 1, location_dest_id => 5 } );
    my $xm = $fake->insert( 'stock.move', { name => 'xp', product_id => 1, product_uom_qty => 5, quantity_done => 0, picking_id => $xp, state => 'assigned',
        location_id => 1, location_dest_id => 5, product_uom => 1, move_line_ids => [] } );
    $fake->insert( 'stock.move.line', { product_id => 1, lot_id => 6, location_id => 1, location_dest_id => 5, reserved_uom_qty => 5, qty_done => 0, move_id => $xm, picking_id => $xp, state => 'assigned' } );

    my $plan = run_op( $fake, 'stock.validate', pickings => [ $ok, $gone, $cancelled, $waiting, $short, $xp, 99999 ] );
    is_deeply( $plan->buckets, { validate => 1, 'already-done' => 1, cancelled => 1, 'not-reserved' => 1, backorder => 1, expiry => 1, 'not-found' => 1 },
        'every hold at least once; the buckets sum to the seven pickings' ) or diag explain $plan->buckets;
    my %by = map { $_->{key} => $_ } @{ $plan->changes };
    like( $by{"validate:$gone"}{reason}, qr/already done/, 'done: named' );
    like( $by{"validate:$cancelled"}{reason}, qr/is cancelled/, 'cancelled: named' );
    like( $by{"validate:$waiting"}{reason}, qr/is confirmed, not assigned/, 'not reserved: the state is named' );
    like( $by{"validate:$short"}{reason}, qr/reserved short \(Compost 40L planned 400 reserved 224\).*stock\.backorder\.confirmation.*backorder=create.*backorder=cancel/,
        'a short reservation: the wizard and the settings that answer it are named' ) or diag $by{"validate:$short"}{reason};
    like( $by{"validate:$xp"}{reason}, qr/lot past its expiry \(LX expired 2026-01-01\).*expiry\.picking\.confirmation.*allow_expired=1/,
        'an expired lot: the wizard and the setting are named' ) or diag $by{"validate:$xp"}{reason};
    like( $by{'validate:99999'}{reason}, qr/no picking has id 99999/, 'not found: named' );
    is( $by{"validate:$ok"}{bucket}, 'validate', 'the clean one is planned' );

    my $r = apply( $fake, $plan );
    is( $r->counts->{done}, 1, 'only the clean picking is applied' ) or diag why($r);
    is( state( $fake, $ok ), 'done', 'which is done' );
    is( state( $fake, $short ), 'assigned', 'the held picking is as it was' );
    is( state( $fake, $waiting ), 'confirmed', 'so is the unreserved one' );
    is( scalar( grep { ( $_->{picking_id} // 0 ) == $short && ( $_->{qty_done} // 0 ) > 0 } values %{ $fake->{data}{'stock.move.line'} } ), 0, 'and nothing was staged on the short one' );
    like( caught { run_op( $fake, 'stock.validate', pickings => $ok, backorder => 'maybe' ) }, qr/backorder is 'create' or 'cancel', got 'maybe'/, 'a backorder that is neither is usage' );
    like( caught { run_op( $fake, 'stock.validate', pickings => 'abc' ) }, qr/'abc' is not a picking id/, 'an id that is not a number is usage' );
    like( caught { run_op( $fake, 'stock.validate', pickings => [] ) }, qr/holds no picking id/, 'no ids is usage' );
}

# a backorder only with backorder: create
for my $choice ( 'create', 'cancel' ) {
    my $fake = fresh();
    $fake->record( 'stock.quant', $_ )->{quantity} = 0 for 105, 106;
    my ( undef, $pid ) = reserve( $fake, '300' );
    my $plan = run_op( $fake, 'stock.validate', pickings => $pid, backorder => $choice );
    is_deeply( $plan->buckets, { validate => 1 }, "backorder=$choice: planned" );
    my $r = apply( $fake, $plan );
    ok( $r->ok, "backorder=$choice: applied" ) or diag why($r);
    is( state( $fake, $pid ), 'done', '... done' );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) };
    is_deeply( $e->{returned}{wizards}, ['stock.backorder.confirmation'], '... the wizard answered' );
    my @bo = grep { ( $_->{backorder_id} // 0 ) == $pid } values %{ $fake->{data}{'stock.picking'} };
    if ( $choice eq 'create' ) {
        is( scalar @bo, 1, 'create: one backorder' );
        is_deeply( $e->{returned}{backorders}, [ { id => $bo[0]{id}, name => $bo[0]{name} } ], '... named in the answer (id and name)' );
        my ($bm) = grep { $_->{picking_id} == $bo[0]{id} } values %{ $fake->{data}{'stock.move'} };
        is( $bm->{product_uom_qty}, 80, '... for the 80 that were short' );
    }
    else {
        is( scalar @bo, 0, 'cancel: no backorder' );
        is_deeply( $e->{returned}{backorders}, [], '... none in the answer' );
    }
}

# the expiry wizard only with allow_expired
{
    my $fake = fresh();
    my $xp = $fake->insert( 'stock.picking', { name => 'WH/INT/XP', state => 'assigned', picking_type_id => 3, location_id => 1, location_dest_id => 5 } );
    my $xm = $fake->insert( 'stock.move', { name => 'xp', product_id => 1, product_uom_qty => 5, quantity_done => 0, picking_id => $xp, state => 'assigned',
        location_id => 1, location_dest_id => 5, product_uom => 1, move_line_ids => [] } );
    my $xl = $fake->insert( 'stock.move.line', { product_id => 1, lot_id => 6, location_id => 1, location_dest_id => 5, reserved_uom_qty => 5, qty_done => 0, move_id => $xm, picking_id => $xp, state => 'assigned' } );
    is_deeply( run_op( $fake, 'stock.validate', pickings => $xp )->buckets, { expiry => 1 }, 'without allow_expired: held at plan' );
    my $plan = run_op( $fake, 'stock.validate', pickings => $xp, allow_expired => 1 );
    is_deeply( $plan->buckets, { validate => 1 }, 'with it: planned' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied' ) or diag why($r);
    is( state( $fake, $xp ), 'done', 'done' );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) };
    is_deeply( $e->{returned}{wizards}, ['expiry.picking.confirmation'], 'the expiry wizard was answered' );
}

# Odoo asks what the plan did not expect: held at apply, the staged quantity put back, nothing answered
{
    my $fake = fresh();
    my ( undef, $pid ) = reserve( $fake, '5' );
    my $plan = run_op( $fake, 'stock.validate', pickings => $pid );
    $fake->record( 'stock.lot', 4 )->{expiration_date} = '2026-01-01 00:00:00';    # LA expires between the plan and the apply
    $fake->record( 'stock.lot', 4 )->{create_date}     = '2025-01-01 00:00:00';
    my $r = apply( $fake, $plan );
    is_deeply( [ @{ $r->counts }{qw(done held failed)} ], [ 0, 1, 0 ], 'held, not failed' ) or diag why($r);
    is( $r->to_hash->{held_changes}[0]{hold}, 'expiry-choice', 'the result names the hold' );
    like( $r->to_hash->{held_changes}[0]{reason}, qr/a lot is expired and the plan did not allow it.*allow_expired=1/, '... and the setting that answers it' );
    is( state( $fake, $pid ), 'assigned', 'the picking is as it was' );
    is( scalar( grep { ( $_->{picking_id} // 0 ) == $pid && ( $_->{qty_done} // 0 ) > 0 } values %{ $fake->{data}{'stock.move.line'} } ), 0, 'the staged quantity was put back' );
    ok( !@{ $fake->{wizards_processed} // [] }, 'no wizard was answered' );
}

# --- 3. stock.cancel ---------------------------------------------------------------------------------
{
    my $fake = fresh();
    my ( undef, $a ) = reserve( $fake, '10' );
    my ( undef, $b ) = reserve( $fake, '20' );
    my ( undef, $done ) = reserve( $fake, '1' );
    $fake->record( 'stock.picking', $done )->{state} = 'done';
    my ( undef, $was ) = reserve( $fake, '2' );
    $fake->record( 'stock.picking', $was )->{state} = 'cancel';
    my $plan = run_op( $fake, 'stock.cancel', pickings => "$a,$b,$done,$was,99999" );
    is_deeply( $plan->buckets, { cancel => 2, done => 1, 'already-cancelled' => 1, 'not-found' => 1 }, 'each case named; the buckets sum to the five' ) or diag explain $plan->buckets;
    my %by = map { $_->{key} => $_ } @{ $plan->changes };
    like( $by{"cancel:$done"}{reason}, qr/is done and Odoo cannot cancel a done picking.*return/, 'a done picking: named, with the way out' );
    like( $by{"cancel:$was"}{reason}, qr/is already cancelled/, 'a cancelled one: reported as such' );
    like( $by{'cancel:99999'}{reason}, qr/no picking has id 99999/, 'not found: named' );
    like( $by{"cancel:$a"}{irreversible}, qr/no un-cancel/, 'a cancel is irreversible' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'the batch applied: the held ones are not errors' ) or diag why($r);
    is( $r->counts->{done}, 2, 'two cancelled' );
    is( state( $fake, $_ ), 'cancel', "picking $_ is cancelled" ) for $a, $b;
    is( state( $fake, $done ), 'done', 'the done one is as it was' );
    is( reserved( $fake, 101 ), 3, q(what the two reserved is let go: only the 1 and 2 of the pickings made done and cancelled by hand are left) );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' && $_->{id} == $a } @{ journal($r) };
    is( $e->{returned}{state}, 'cancel', 'the answer: state after' );
    is( $e->{returned}{state_before}, 'assigned', '... and what it was' );

    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { irreversible => 2 }, 'the revert holds both irreversible' );
    like( $undo->summary->{held}[0]{reason}, qr/Odoo has no un-cancel/, 'saying Odoo has no un-cancel' );
}

# a reserved transfer reverted after it was done: refused, naming the picking
{
    my $fake = fresh();
    my ( $r, $pid ) = reserve( $fake, '4' );
    ok( apply( $fake, run_op( $fake, 'stock.validate', pickings => $pid ) )->ok, 'validated' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    my $ur = apply( $fake, $undo );
    is_deeply( [ @{ $ur->counts }{qw(done failed)} ], [ 0, 1 ], 'the revert fails, it does not cancel' ) or diag why($ur);
    like( why($ur), qr/picking \S+ \(id $pid\) is done and Odoo cannot cancel a done picking/, 'and names the picking and the reason' );
    is( state( $fake, $pid ), 'done', 'the picking is still done' );
}

done_testing;
