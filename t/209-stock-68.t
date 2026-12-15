use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Invariant;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Stock::Dispatch;

# stock-68: every picking a custom handler validates or makes during an apply reaches the runner's touched set,
# so lot-totals-internal counts what each carried across the internal boundary. stock.dispatch names one picking
# and validates two (the pick, then the delivery, which on 18 and later the pick makes); stock.validate may make
# a backorder. A picking first seen after the apply counts all its done lines (no before row).

local $ENV{OOM_STRICT_CALLS} = 1;
my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub journal ($r) { ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] }
sub why ($r) { join ' | ', map { $_->{error}{message} // $_->{reason} // '' } grep { $_->{error} || $_->{reason} } @{ journal($r) } }
sub inv ($r) { ( grep { $_->{name} eq 'lot-totals-internal' } @{ $r->invariants } )[0] }
sub row (%v) { +{ key => $v{order}, values => { date => '2026-09-07', note => 'Loading sheet 2026-09-07', %v } } }
sub dispatch ($fake, @rows) { run_op( $fake, 'stock.dispatch', records => [@rows] ) }
sub touched_of ($r) { my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) }; [ sort { $a <=> $b } map { $_->{id} } @{ $e->{touched} // [] } ] }

# --- the pick, then the delivery: both counted, the delivery's lines leave internal stock ---------------------
{
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    my $o = Odoo::Test::StockFixture::add_order( $fake, name => 'S00123', lines => [ [ 1, 120 ], [ 2, 10 ] ],
        reserve => { 1 => [ [ 101, 40 ], [ 102, 80 ] ], 2 => [ [ 107, 10 ] ] } );
    my $plan = dispatch( $fake, row( order => 'S00123', lines => [ { product => 'C40', qty => 120, lots => { LA => 70, LB => 50 } }, { product => 'P30', qty => 10, lots => { L9 => 10 } } ] ) );
    is_deeply( $plan->buckets, { dispatch => 1 }, 'one order, one dispatch' ) or diag explain $plan->to_hash->{changes};
    is( $plan->changes->[0]{id}, $o->{delivery}, 'the change names the delivery only' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'the dispatch is ok' ) or diag why($r), explain $r->invariants;
    my $i = inv($r);
    ok( $i, 'lot-totals-internal judges a dispatch' );
    ok( $i && $i->{ok}, 'and holds' ) or diag explain $i;
    is_deeply( [ @{ $i->{expected} }{qw(change in out)} ], [ -130, 0, 130 ], 'expecting minus the 130 delivered' );
    is( $i->{before}{total} - $i->{after}{total}, 130, 'the internal total fell by 130' );
    is_deeply( touched_of($r), [ sort { $a <=> $b } $o->{pick}, $o->{delivery} ], 'the journal names the pick and the delivery it validated' );
}

# --- Odoo 18 and later: the pick makes the delivery; the change names the pick, the delivery is first seen after ---
my $push = sub () {
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    my $o = Odoo::Test::StockFixture::add_order( $fake, name => 'S00555', lines => [ [ 1, 120 ] ], push => 1, reserve => { 1 => [ [ 101, 40 ], [ 102, 80 ] ] } );
    my $plan = dispatch( $fake, row( order => 'S00555', lines => [ { product => 'C40', qty => 100, lots => { LA => 100 } } ] ) );
    is( $plan->changes->[0]{id}, $o->{pick}, 'the change names the pick' );
    return ( $fake, $o, $plan );
};
{
    my ( $fake, $o, $plan ) = $push->();
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'a dispatch through the pick is ok' ) or diag why($r), explain $r->invariants;
    my $i = inv($r);
    ok( $i && $i->{ok}, 'lot-totals-internal holds' ) or diag explain $i;
    is_deeply( [ @{ $i->{expected} }{qw(change in out)} ], [ -100, 0, 100 ], 'expecting minus the 100 the delivery made during the apply carried out' );
    my ($del) = grep { $_->{name} eq 'WH/OUT/00555' } values %{ $fake->{data}{'stock.picking'} };
    is_deeply( touched_of($r), [ $o->{pick}, $del->{id} ], 'the journal names the pick and the delivery it made' );
}

# --- the same dispatch with the delivery withheld from touched: the gap the test must see ------------------------
{
    my ( $fake, $o, $plan ) = $push->();
    my $orig = \&Odoo::Ops::Stock::Dispatch::apply_custom;
    my $r = do {
        no warnings 'redefine';
        # as a handler that reports only the picking it names
        local *Odoo::Ops::Stock::Dispatch::apply_custom = sub ($class, $client, $c) {
            my $out = $orig->( $class, $client, $c );
            return { %$out, id => $c->{id}, touched => [ grep { $_->{id} == $c->{id} } @{ $out->{touched} } ] };
        };
        apply( $fake, $plan );
    };
    ok( !$r->ok, 'without the delivery in touched the run fails' );
    my $i = inv($r);
    ok( !$i->{ok}, 'lot-totals-internal is violated' );
    is( $i->{expected}{change}, 0, 'nothing was expected to leave' );
    is( $i->{before}{total} - $i->{after}{total}, 100, 'while 100 left' );
}

# --- a dispatch whose pick and delivery both stay inside: unchanged expected ---------------------------------
{
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    my $o = Odoo::Test::StockFixture::add_order( $fake, name => 'S00777', lines => [ [ 1, 40 ] ], reserve => { 1 => [ [ 101, 40 ] ] } );
    # the delivery goes to another internal location (a warehouse's own bay), not to a customer
    $fake->record( 'stock.picking', $o->{delivery} )->{location_dest_id} = 5;
    $fake->record( 'stock.move', $o->{out_moves}{1} )->{location_dest_id} = 5;
    my $plan = dispatch( $fake, row( order => 'S00777', lines => [ { product => 'C40', qty => 40, lots => { LA => 40 } } ] ) );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'an internal-to-internal dispatch is ok' ) or diag why($r), explain $r->invariants;
    my $i = inv($r);
    is_deeply( [ @{ $i->{expected} }{qw(change in out)} ], [ 0, 0, 0 ], 'and expects unchanged' );
    is( $i->{before}{total}, $i->{after}{total}, 'the internal total did not move' );
    is_deeply( touched_of($r), [ sort { $a <=> $b } $o->{pick}, $o->{delivery} ], 'both pickings were still reported' );
}

# --- stock.validate with backorder=create: the backorder is reported ----------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    $fake->record( 'stock.quant', 6 )->{quantity} = 14;
    my $pid = $fake->insert( 'stock.picking', { name => 'WH/OUT/BO', state => 'assigned', picking_type_id => 2, location_id => 1, location_dest_id => 4, create_date => '2026-12-14 09:00:00' } );
    my $mid = $fake->insert( 'stock.move', { name => 'm', product_id => 2, product_uom_qty => 10, quantity_done => 0, product_uom => 1, location_id => 1, location_dest_id => 4,
        picking_id => $pid, state => 'assigned', move_orig_ids => [], move_dest_ids => [], move_line_ids => [] } );
    $fake->insert( 'stock.move.line', { product_id => 2, lot_id => 3, location_id => 1, location_dest_id => 4, reserved_uom_qty => 6, qty_done => 0,
        move_id => $mid, picking_id => $pid, product_uom_id => 1, state => 'assigned', create_date => '2026-12-14 09:00:00', create_uid => 2 } );
    my $r = apply( $fake, run_op( $fake, 'stock.validate', pickings => [$pid], backorder => 'create' ) );
    ok( $r->ok, 'a short delivery validated with a backorder is ok' ) or diag why($r), explain $r->invariants;
    my ($bo) = grep { ( $_->{backorder_id} // 0 ) == $pid } values %{ $fake->{data}{'stock.picking'} };
    ok( $bo, 'Odoo made a backorder' );
    is_deeply( touched_of($r), [ $bo->{id} ], 'the backorder is reported beside the picking the change names' );
    is_deeply( [ @{ inv($r)->{expected} }{qw(change in out)} ], [ -6, 0, 6 ], 'the six delivered are expected out; the open backorder carries nothing' );
}

# --- section 2: a picking first seen after the apply counts every done line ---------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    my $ctx  = ctx_for($fake);
    my ($i) = grep { $_->{name} eq 'lot-totals-internal' } Odoo::Ops::Invariant->for_models( $ctx, 'stock.quant' );
    my $pid = $fake->insert( 'stock.picking', { name => 'WH/OUT/X', state => 'done', picking_type_id => 2, location_id => 1, location_dest_id => 4 } );
    $fake->insert( 'stock.move.line', { product_id => 2, lot_id => 3, location_id => 1, location_dest_id => 4, qty_done => 4, picking_id => $pid, state => 'done' } );
    my $key = "$i->{model}\0$i->{name}\0crossed";
    $ctx->guard->with_scope( { map { $_ => ['search_read'] } qw(stock.quant stock.move.line stock.location) }, 't', sub {
    my ( $before, $after ) = map { Odoo::Ops::Invariant->measure_all( $ctx->client, [$i], touched => $_ ) } {}, { 'stock.picking' => [$pid] };
    is_deeply( $before->{$key}, {}, 'not known before: no before row' );
    is_deeply( $after->{$key}, { '2/3' => { in => 0, out => 4 } }, 'seen after: its done line counts whole' );
    my ($row) = Odoo::Ops::Invariant->judge( [$i], $before, { %$after, "$i->{model}\0$i->{name}" => $before->{"$i->{model}\0$i->{name}"} } );
    is( $row->{expected}{out}, 4, 'and is expected out' );
    # named before and after: a line already done before the apply counts for nothing
    my $both = Odoo::Ops::Invariant->measure_all( $ctx->client, [$i], touched => { 'stock.picking' => [$pid] } );
    ($row) = Odoo::Ops::Invariant->judge( [$i], $both, $both );
    is( $row->{expected}{change}, 0, 'a line done before the apply, on a picking known before, counts for nothing' );
    ok( $row->{ok}, 'and the totals unchanged hold' );
    } );
}

done_testing;
