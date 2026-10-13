package Odoo::Test::StockFixture;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Odoo::Test::FakeOdoo;

# A fake Odoo 16 with enough stock to exercise the stock pack offline:
# a stock bay, a "location unknown" bin, an output location; packages
# recorded in two places; negatives with every kind of counterpart;
# open reservations made at confirmation and later by a person.

my $c  = sub { { type => 'char', store => 1 } };
my $m2o = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
my $fl = sub { { type => 'float', store => 1 } };

sub fields () {
    return {
        'ir.module.module' => { name => $c->(), state => $c->() },
        'product.category' => { name => $c->(), property_valuation => $c->() },
        'product.product'  => { name => $c->(), default_code => $c->(), display_name => $c->(), uom_id => $m2o->('uom.uom') },
        'stock.location'   => { name => $c->(), complete_name => $c->(), usage => $c->(), location_id => $m2o->('stock.location'),
            active => { type => 'boolean' }, warehouse_id => $m2o->('stock.warehouse') },
        'stock.warehouse'  => { name => $c->() },
        'stock.quant.package' => { name => $c->(), location_id => $m2o->('stock.location') },
        'stock.lot' => { name => $c->(), product_id => $m2o->('product.product'), expiration_date => { type => 'datetime' }, create_date => { type => 'datetime' } },
        'stock.quant' => { product_id => $m2o->('product.product'), lot_id => $m2o->('stock.lot'), location_id => $m2o->('stock.location'),
            package_id => $m2o->('stock.quant.package'), quantity => $fl->(), reserved_quantity => $fl->(), inventory_quantity => $fl->(),
            company_id => $m2o->('res.company') },
        'res.company' => { name => $c->() },
        'stock.picking.type' => { name => $c->(), code => $c->(), reservation_method => $c->(), warehouse_id => $m2o->('stock.warehouse'),
            default_location_src_id => $m2o->('stock.location'), default_location_dest_id => $m2o->('stock.location') },
        'stock.picking' => { name => $c->(), origin => $c->(), state => $c->(), picking_type_id => $m2o->('stock.picking.type'),
            location_id => $m2o->('stock.location'), location_dest_id => $m2o->('stock.location'), partner_id => $m2o->('res.partner'),
            date_done => { type => 'datetime' }, scheduled_date => { type => 'datetime' }, immediate_transfer => { type => 'boolean' },
            move_ids => { type => 'one2many', relation => 'stock.move', relation_field => 'picking_id' },
            move_line_ids => { type => 'one2many', relation => 'stock.move.line', relation_field => 'picking_id' },
            sale_id => $m2o->('sale.order'), note => { type => 'html' }, create_date => { type => 'datetime' } },
        'res.partner' => { name => $c->() },
        'sale.order'  => { name => $c->(), state => $c->(), partner_id => $m2o->('res.partner'), date_order => { type => 'datetime' },
            picking_ids => { type => 'one2many', relation => 'stock.picking' }, invoice_ids => { type => 'many2many', relation => 'account.move' },
            order_line => { type => 'one2many', relation => 'sale.order.line' } },
        'account.move' => { name => $c->() },
        'sale.order.line' => { order_id => $m2o->('sale.order'), product_id => $m2o->('product.product'), product_uom_qty => $fl->(),
            qty_delivered => $fl->(), qty_invoiced => $fl->() },
        'stock.move' => { name => $c->(), product_id => $m2o->('product.product'), product_uom_qty => $fl->(), quantity_done => $fl->(),
            product_uom => $m2o->('uom.uom'), location_id => $m2o->('stock.location'), location_dest_id => $m2o->('stock.location'),
            picking_id => $m2o->('stock.picking'), state => $c->(), date => { type => 'datetime' }, sale_line_id => $m2o->('sale.order.line'),
            move_orig_ids => { type => 'many2many', relation => 'stock.move' }, move_dest_ids => { type => 'many2many', relation => 'stock.move' },
            move_line_ids => { type => 'one2many', relation => 'stock.move.line' }, reference => $c->() },
        'uom.uom' => { name => $c->() },
        'stock.move.line' => { product_id => $m2o->('product.product'), lot_id => $m2o->('stock.lot'), lot_name => $c->(),
            package_id => $m2o->('stock.quant.package'), result_package_id => $m2o->('stock.quant.package'),
            location_id => $m2o->('stock.location'), location_dest_id => $m2o->('stock.location'),
            reserved_uom_qty => $fl->(), qty_done => $fl->(), move_id => $m2o->('stock.move'), picking_id => $m2o->('stock.picking'),
            product_uom_id => $m2o->('uom.uom'),
            state => $c->(), date => { type => 'datetime' }, reference => $c->(), create_date => { type => 'datetime' },
            create_uid => $m2o->('res.users'), write_date => { type => 'datetime' }, write_uid => $m2o->('res.users') },
        'res.users' => { name => $c->(), login => $c->() },
        'stock.backorder.confirmation' => { pick_ids => { type => 'many2many', relation => 'stock.picking' } },
        'stock.immediate.transfer'     => { pick_ids => { type => 'many2many', relation => 'stock.picking' } },
    };
}

# locations: 1 WH/Stock, 2 WH/Unknown, 3 WH/Output, 4 Customers, 5 WH/Stock/Bay A
sub records () {
    return {
        'ir.module.module' => [ map { { id => $_->[0], name => $_->[1], state => $_->[2] } }
                [ 1, 'stock', 'installed' ], [ 2, 'sale_stock', 'installed' ], [ 3, 'product_expiry', 'uninstalled' ], [ 4, 'stock_account', 'installed' ] ],
        'product.category' => [ { id => 1, name => 'All', property_valuation => 'manual_periodic' } ],
        'product.product'  => [ { id => 1, name => 'Compost 40L', default_code => 'C40', display_name => '[C40] Compost 40L', uom_id => 1 },
                                { id => 2, name => 'Pot 30cm', default_code => 'P30', display_name => '[P30] Pot 30cm', uom_id => 1 } ],
        'uom.uom'          => [ { id => 1, name => 'Units' } ],
        'stock.warehouse'  => [ { id => 1, name => 'WH' } ],
        'stock.location'   => [
            { id => 1, name => 'WH/Stock',       complete_name => 'WH/Stock',       usage => 'internal', active => 1, warehouse_id => 1 },
            { id => 2, name => 'WH/Unknown',     complete_name => 'WH/Unknown',     usage => 'internal', active => 1, warehouse_id => 1 },
            { id => 3, name => 'WH/Output',      complete_name => 'WH/Output',      usage => 'internal', active => 1, warehouse_id => 1 },
            { id => 4, name => 'Customers',      complete_name => 'Partners/Customers', usage => 'customer', active => 1 },
            { id => 5, name => 'WH/Stock/Bay A', complete_name => 'WH/Stock/Bay A', usage => 'internal', active => 1, warehouse_id => 1, location_id => 1 },
        ],
        'stock.quant.package' => [ map { { id => $_, name => "PAL-$_" } } 1 .. 5 ],
        'stock.lot' => [ { id => 1, name => 'L1', product_id => 1 }, { id => 2, name => 'L2', product_id => 1 }, { id => 3, name => 'L3', product_id => 2 } ],
        'res.company' => [ { id => 1, name => 'Co' } ],
        'stock.quant' => [
            # PAL-1 mirror: +10 in Unknown, -10 in Bay A (same lot)        -> negative matched 'same-package'? no: unknown counts first? order: same-place, same-package(not output), unknown
            { id => 1, product_id => 1, lot_id => 1, location_id => 2, package_id => 1, quantity => 10, reserved_quantity => 0 },
            { id => 2, product_id => 1, lot_id => 1, location_id => 5, package_id => 1, quantity => -10, reserved_quantity => 0 },
            # PAL-2 partial: +8 in Unknown, -5 in Stock
            { id => 3, product_id => 1, lot_id => 2, location_id => 2, package_id => 2, quantity => 8, reserved_quantity => 0 },
            { id => 4, product_id => 1, lot_id => 2, location_id => 1, package_id => 2, quantity => -5, reserved_quantity => 0 },
            # PAL-3 neg-only: -4 in Stock, nothing in Unknown; loose +4 in the same place (same-place match)
            { id => 5, product_id => 2, lot_id => 3, location_id => 1, package_id => 3, quantity => -4, reserved_quantity => 0 },
            { id => 6, product_id => 2, lot_id => 3, location_id => 1, package_id => undef, quantity => 4, reserved_quantity => 0 },
            # PAL-4 in two positive places (other)
            { id => 7, product_id => 2, lot_id => 3, location_id => 1, package_id => 4, quantity => 3, reserved_quantity => 0 },
            { id => 8, product_id => 2, lot_id => 3, location_id => 5, package_id => 4, quantity => 3, reserved_quantity => 0 },
            # stranded in Output: 6 free, 2 reserved
            { id => 9, product_id => 1, lot_id => 1, location_id => 3, package_id => 5, quantity => 8, reserved_quantity => 2 },
            # a loose negative with nothing anywhere: 'none'
            { id => 10, product_id => 2, lot_id => undef, location_id => 5, package_id => undef, quantity => -7, reserved_quantity => 0 },
            # reserved positive must not be used as a counterpart
            { id => 11, product_id => 2, lot_id => undef, location_id => 1, package_id => undef, quantity => 7, reserved_quantity => 7 },
        ],
        'stock.picking.type' => [
            { id => 1, name => 'Pick',      code => 'internal', reservation_method => 'manual',     warehouse_id => 1 },
            { id => 2, name => 'Delivery',  code => 'outgoing', reservation_method => 'at_confirm', warehouse_id => 1 },
            { id => 3, name => 'Internal',  code => 'internal', reservation_method => 'at_confirm', warehouse_id => 1 },
        ],
        'res.users'   => [ { id => 2, name => 'Tester', login => 'tester' }, { id => 9, name => 'Warehouse Person', login => 'wh' } ],
        'res.partner' => [ { id => 1, name => 'Customer Ltd' } ],
        'stock.picking' => [
            { id => 1, name => 'WH/PICK/00001', origin => 'S00001', state => 'assigned', picking_type_id => 1, location_id => 1, location_dest_id => 3, create_date => '2026-10-01 09:00:00' },
            { id => 2, name => 'WH/OUT/00001',  origin => 'S00001', state => 'assigned', picking_type_id => 2, location_id => 3, location_dest_id => 4, create_date => '2026-10-01 09:00:00' },
        ],
        'stock.move.line' => [
            # reserved at confirmation (within 2 minutes of the picking)
            { id => 1, product_id => 2, lot_id => undef, location_id => 1, location_dest_id => 3, reserved_uom_qty => 7, qty_done => 0, picking_id => 1, state => 'assigned',
                create_date => '2026-10-01 09:00:30', create_uid => 2, write_date => '2026-10-01 09:00:30', write_uid => 2 },
            # reserved three days later by a person, and changed since by another
            { id => 2, product_id => 1, lot_id => 1, location_id => 3, location_dest_id => 4, package_id => 5, reserved_uom_qty => 2, qty_done => 0, picking_id => 2, state => 'assigned',
                create_date => '2026-10-04 11:00:00', create_uid => 9, write_date => '2026-10-05 08:00:00', write_uid => 2 },
            # a done line, ignored
            { id => 3, product_id => 1, lot_id => 1, location_id => 1, location_dest_id => 3, reserved_uom_qty => 0, qty_done => 5, picking_id => 1, state => 'done',
                create_date => '2026-09-01 09:00:00', create_uid => 2, write_date => '2026-09-01 09:00:00', write_uid => 2 },
        ],
    };
}

sub new ($class, %args) {
    my $f = Odoo::Test::FakeOdoo->new( fields => fields(), records => records(), series => 16, %args );
    # the stock behaviour the write operations rely on: confirming a
    # picking, validating it (quants move by its lines), the chatter
    $f->{methods}{'stock.picking.action_confirm'} = sub ($fk, $args, $kw) {
        $fk->record( 'stock.picking', $_ )->{state} = 'assigned' for @{ $args->[0] };
        return 1;
    };
    $f->{methods}{'stock.picking.message_post'} = sub ($fk, $args, $kw) { push @{ $fk->{posted} }, [ $args->[0], $kw->{body} ]; return 1 };
    $f->{methods}{'stock.picking.button_validate'} = sub ($fk, $args, $kw) {
        for my $pid ( @{ $args->[0] } ) {
            my @lines = grep { ( $_->{picking_id} // 0 ) == $pid } values %{ $fk->{data}{'stock.move.line'} };
            die "fake: a picking without done quantities opens the immediate-transfer wizard\n" if !grep { ( $_->{qty_done} // 0 ) > 0 } @lines;
            for my $l (@lines) {
                _move_quant( $fk, $l->{product_id}, $l->{lot_id}, $l->{location_id}, $l->{package_id}, -$l->{qty_done} );
                _move_quant( $fk, $l->{product_id}, $l->{lot_id}, $l->{location_dest_id}, $l->{result_package_id}, $l->{qty_done} );
                $l->{state} = 'done';
            }
            # SA8: a package may not end up in two locations
            my %where;
            for my $q ( values %{ $fk->{data}{'stock.quant'} } ) {
                next if !$q->{package_id} || abs( $q->{quantity} ) < 0.001;
                $where{ $q->{package_id} }{ $q->{location_id} } = 1;
            }
            for my $pk ( keys %where ) {
                die "fake: You cannot move the same package content more than once in the same transfer or split the same package into two location.\n"
                    if keys %{ $where{$pk} } > 1 && grep { ( $_->{package_id} // 0 ) == $pk || ( $_->{result_package_id} // 0 ) == $pk } @lines;
            }
            my $pk = $fk->record( 'stock.picking', $pid );
            $pk->{state} = 'done';
            $pk->{date_done} = '2026-10-13 12:00:00';
            $_->{state} = 'done' for grep { ( $_->{picking_id} // 0 ) == $pid } values %{ $fk->{data}{'stock.move'} };
        }
        return JSON::PP::true;
    };
    return $f;
}

# find or create the quant for product/lot/location/package and add the quantity
sub _move_quant ($fk, $product, $lot, $location, $package, $delta) {
    my ($q) = grep { $_->{product_id} == $product && ( $_->{lot_id} // 0 ) == ( $lot // 0 ) && $_->{location_id} == $location && ( $_->{package_id} // 0 ) == ( $package // 0 ) }
        values %{ $fk->{data}{'stock.quant'} };
    if ( !$q ) {
        my $id = $fk->insert( 'stock.quant', { product_id => $product, lot_id => $lot, location_id => $location, package_id => $package, quantity => 0, reserved_quantity => 0 } );
        $q = $fk->record( 'stock.quant', $id );
    }
    $q->{quantity} += $delta;
    return;
}

1;
