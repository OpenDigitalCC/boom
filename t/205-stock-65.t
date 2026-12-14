use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Test::StockFixture;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Invariant;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# stock-65: lot-totals-internal expects each internal total of a product and lot to change by what the apply's
# done move lines carried across the internal boundary; a receipt or a delivery is no violation, an internal
# transfer still expects unchanged, and anything else names the expected change beside before and after.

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

# locations of the fixture: 1 WH/Stock, 3 WH/Output, 4 Customers (customer), 5 WH/Stock/Bay A; 6 is a supplier
sub fresh () {
    my $fake = Odoo::Test::StockFixture->new;
    $fake->insert( 'stock.location', { id => 6, name => 'Vendors', complete_name => 'Partners/Vendors', usage => 'supplier', active => 1 } );
    $fake->insert( 'stock.picking.type', { id => 4, name => 'Receipts', code => 'incoming', reservation_method => 'at_confirm', warehouse_id => 1 } );
    $fake->record( 'stock.quant', 6 )->{quantity} = 14;    # P30 L3 loose in WH/Stock, enough to deliver ten
    return $fake;
}
# a reserved picking with one move and one reserved line per row [product, lot, from, to, quantity]
sub picking ($fake, $type, @rows) {
    my $pid = $fake->insert( 'stock.picking', { name => "WH/T/$type", state => 'assigned', picking_type_id => $type,
        location_id => $rows[0][2], location_dest_id => $rows[0][3], create_date => '2026-12-14 09:00:00' } );
    for my $r (@rows) {
        my ( $product, $lot, $from, $to, $q ) = @$r;
        my $mid = $fake->insert( 'stock.move', { name => "m $product", product_id => $product, product_uom_qty => $q, quantity_done => 0, product_uom => 1,
            location_id => $from, location_dest_id => $to, picking_id => $pid, state => 'assigned', move_orig_ids => [], move_dest_ids => [], move_line_ids => [] } );
        $fake->insert( 'stock.move.line', { product_id => $product, lot_id => $lot, location_id => $from, location_dest_id => $to, reserved_uom_qty => $q, qty_done => 0,
            move_id => $mid, picking_id => $pid, product_uom_id => 1, state => 'assigned', create_date => '2026-12-14 09:00:00', create_uid => 2 } );
    }
    return $pid;
}
sub validate ($fake, $pid) {
    my $plan = run_op( $fake, 'stock.validate', pickings => [$pid] );
    ok( ( grep { $_ eq 'search_read' } @{ $plan->scope->{'stock.move.line'} // [] } ) && ( grep { $_ eq 'search_read' } @{ $plan->scope->{'stock.location'} // [] } ),
        'the plan scope reads the move lines and locations the crossings need' );
    return apply( $fake, $plan );
}

# --- the shipped files: every series reads the same way --------------------------------------------------------
my %qty = ( 16 => 'qty_done', 17 => 'quantity', 18 => 'quantity', 19 => 'quantity' );
for my $s ( 16 .. 19 ) {
    my ($i) = grep { $_->{name} eq 'lot-totals-internal' } @{ Odoo::Ops::Behaviour->load( model => 'stock.quant', series => $s )->invariants };
    is( $i->{expect}, 'crossings', "$s: lot-totals-internal expects the crossings" );
    my %x = %{ $i->{crossings} };
    is( delete $x{quantity}, $qty{$s}, "$s: the move line's done quantity is $qty{$s}" );
    is_deeply( \%x, { model => 'stock.move.line', of => 'stock.picking', by => 'picking_id', done => [ [ 'state', '=', 'done' ] ], from => 'location_id',
        to => 'location_dest_id', places => 'stock.location', inside => [ [ 'usage', '=', 'internal' ] ], labels => [qw(receipts deliveries)] }, "$s: and the rest as on 16" );
}

# --- a receipt of 24 passes -------------------------------------------------------------------------------------
{
    my $fake = fresh();
    my $pid = picking( $fake, 4, [ 1, 1, 6, 1, 24 ] );
    my $r = validate( $fake, $pid );
    ok( $r->ok, 'a receipt of 24 (supplier to internal) is ok' ) or diag why($r), explain $r->invariants;
    my $i = inv($r);
    ok( $i && $i->{ok}, 'the lot totals held as expected' );
    is( $i->{after}{total} - $i->{before}{total}, 24, 'the internal total rose by 24' );
    is_deeply( $i->{expected}, { change => 24, in => 24, out => 0, in_label => 'receipts', out_label => 'deliveries' }, 'and 24 in was expected' );
}

# --- a delivery of 10 passes ------------------------------------------------------------------------------------
{
    my $fake = fresh();
    my $pid = picking( $fake, 2, [ 2, 3, 1, 4, 10 ] );
    my $r = validate( $fake, $pid );
    ok( $r->ok, 'a delivery of 10 (internal to customer) is ok' ) or diag why($r), explain $r->invariants;
    my $i = inv($r);
    is( $i->{before}{total} - $i->{after}{total}, 10, 'the internal total fell by 10' );
    is_deeply( [ @{ $i->{expected} }{qw(change in out)} ], [ -10, 0, 10 ], 'and 10 out was expected' );
}

# --- an internal transfer passes, expecting unchanged -----------------------------------------------------------
{
    my $fake = fresh();
    my $pid = picking( $fake, 3, [ 2, 3, 1, 5, 2 ] );
    my $r = validate( $fake, $pid );
    ok( $r->ok, 'an internal transfer is ok' ) or diag why($r), explain $r->invariants;
    my $i = inv($r);
    is( $i->{before}{total}, $i->{after}{total}, 'the internal total did not move' );
    is_deeply( [ @{ $i->{expected} }{qw(change in out)} ], [ 0, 0, 0 ], 'and no change was expected' );
}

# --- a receipt whose quant rises by 48 fails, naming the expected change ----------------------------------------
{
    my $fake = fresh();
    my $orig = $fake->{methods}{'stock.picking.button_validate'};
    $fake->{methods}{'stock.picking.button_validate'} = sub ($fk, $args, $kw) {
        my $ret = $orig->( $fk, $args, $kw );
        my ($q) = grep { $_->{product_id} == 1 && ( $_->{lot_id} // 0 ) == 1 && $_->{location_id} == 1 && !$_->{package_id} } values %{ $fk->{data}{'stock.quant'} };
        $q->{quantity} += 24;    # the server books the receipt twice
        return $ret;
    };
    my $pid = picking( $fake, 4, [ 1, 1, 6, 1, 24 ] );
    my $r = validate( $fake, $pid );
    ok( !$r->ok, 'a receipt of 24 that leaves the total 48 higher is not ok' );
    is( $r->invariants_failed, 1, 'one invariant failed' );
    my $i = inv($r);
    ok( !$i->{ok}, 'lot-totals-internal is violated' );
    is( $i->{after}{total} - $i->{before}{total}, 48, 'the total rose by 48' );
    is( $i->{expected}{change}, 24, 'where 24 was expected' );
    my ($g) = values %{ $i->{changed} };
    is_deeply( [ keys %{ $i->{changed} } ], ['1/1'], 'the group named is the product and lot received' );
    is( $g->{after} - $g->{before}, 48, 'it moved 48' );
    is( $g->{expected}, 24, 'and says the 24 expected' );

    # the line oom-ops prints
    my $text = do {
        local @ARGV;
        my $src = do { local $/; open my $fh, '<', 'bin/oom-ops' or die $!; <$fh> };
        my ($sub) = $src =~ /^(sub expected_text .*?^\})/ms;
        eval "package OomOpsText; use feature qw(signatures); no warnings 'experimental::signatures'; $sub; 1" or die $@;
        OomOpsText::expected_text($i);
    };
    is( $text, ', expected +24.00 (receipts 24.00, deliveries 0.00)', 'the violation line names the expected change beside before and after' );
}

# --- a delivery that changes a lot it did not carry fails ------------------------------------------------------
{
    my $fake = fresh();
    my $orig = $fake->{methods}{'stock.picking.button_validate'};
    $fake->{methods}{'stock.picking.button_validate'} = sub ($fk, $args, $kw) {
        my $ret = $orig->( $fk, $args, $kw );
        $fk->record( 'stock.quant', 1 )->{quantity} -= 3;    # L1 in WH/Unknown, which the delivery did not carry
        return $ret;
    };
    my $pid = picking( $fake, 2, [ 2, 3, 1, 4, 10 ] );
    my $r = validate( $fake, $pid );
    ok( !$r->ok, 'a delivery that moves another lot is not ok' );
    my $i = inv($r);
    is_deeply( [ sort keys %{ $i->{changed} } ], ['1/1'], 'only the lot it did not carry is named' );
    is( $i->{changed}{'1/1'}{expected}, 0, 'with no change expected' );
}

# --- one picking, two lots: one received, one moved internally -------------------------------------------------
{
    my $fake = fresh();
    my $pid = picking( $fake, 4, [ 1, 2, 6, 1, 5 ], [ 2, 3, 1, 5, 2 ] );
    my $r = validate( $fake, $pid );
    ok( $r->ok, 'a picking with a received lot and an internally moved lot is ok' ) or diag why($r), explain $r->invariants;
    is_deeply( [ @{ inv($r)->{expected} }{qw(change in out)} ], [ 5, 5, 0 ], 'only the received five was expected' );
}

# --- a stock.transfer between internal locations (a picking the apply makes) still holds ---------------------------
{
    my $fake = fresh();
    my $plan = run_op( $fake, 'stock.transfer', from => 'WH/Stock', to => 'WH/Stock/Bay A', reason => 'stock-65', lines => [ { product => 'P30', quantity => '3' } ] );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'an internal stock.transfer is ok' ) or diag why($r), explain $r->invariants;
    is( inv($r)->{expected}{change}, 0, 'expecting no change' );
}

# --- the definition is checked --------------------------------------------------------------------------------
{
    my $base = { name => 'n', model => 'x.model', check => 'sum', field => 'q', expect => 'crossings' };
    my $err = sub ($i) { my $ok = eval { Odoo::Ops::Invariant->check_definition( 'f', $i ); 1 }; $ok ? '' : ref $@ ? $@->message : $@ };
    like( $err->($base), qr/needs a crossings block/, 'crossings without a block is refused' );
    my %x = ( model => 'm.l', of => 'm.p', by => 'p', quantity => 'q', from => 'f', to => 't', places => 'loc' );
    is( $err->( { %$base, crossings => \%x } ), '', 'a whole block is accepted' );
    like( $err->( { %$base, crossings => { %x, from => undef } } ), qr/crossings without from/, 'a missing key is named' );
    like( $err->( { %$base, crossings => { %x, inside => 'internal' } } ), qr/inside is not a list/, 'inside must be a domain' );
    like( $err->( { %$base, crossings => { %x, labels => ['in'] } } ), qr/labels are not two names/, 'two labels' );
    like( $err->( { %$base, expect => 'unchanged', crossings => \%x } ), qr/does not expect crossings/, 'a block on an unchanged sum is refused' );
}

done_testing;
