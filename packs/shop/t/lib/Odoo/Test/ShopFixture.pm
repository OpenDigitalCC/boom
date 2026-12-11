package Odoo::Test::ShopFixture;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Test::FakeOdoo;

# A small shop-shaped Odoo 16 for the shop pack's offline tests (packs/shop/t): the models and the computations the pack asks of
# Odoo, kept as Odoo gives them on shop16 (the survey and the live run). Strict like the rest of the fake: only what is modelled.
# With series => 18 the same shop as Odoo 18.0 holds it (docs/specs/shop18-48.md, the MAPPER-SPEC section 9 rows): a product's stock is
# type 'consu' with is_storable (no detailed_type), free_qty narrows to a warehouse by the context key warehouse_id (the key warehouse
# narrows nothing), a ribbon has name and position (no html or html_class) and a tag carries no ribbon, a reserved move line holds
# quantity (no reserved_qty), an order line has no product_qty, and a carrier has no website_published.
#
#   uid 2  tester (the administrator)        uid 3  shopsvc (the service login, partner 90)
#   uid 7  alice  (consumer, partner 70, pricelist 2)           uid 8  ben (business contact 71 of company 700, pricelist 3, fiscal position 1)
#   uid 9  carol  (another consumer, partner 72)                uid 11 visitor (portal login on partner 73, the public pricelist 1)
#
# What it computes (as Odoo does): sale.order onchange prices a line from the partner's pricelist (given in the values, or the
# public one: the quirk of the first call), the business customer's line price has the tax taken out; free_qty is on hand in the
# context warehouse less what open moves reserved; action_confirm reserves what is free and confirms the rest as waiting;
# action_cancel releases it; a portal login sees an order only once it follows it and an unpublished product not at all.

our $FAKE;
our %KEY = (
    tester => 'KEY-TESTER-0002', shopsvc => 'KEY-SVC-SECRET-0003', 'alice@x.example' => 'KEY-ALICE-0007', 'ben@bramble.example' => 'KEY-BEN-0008',
    'carol@y.example' => 'KEY-CAROL-0009', 'visitor@shop.example' => 'KEY-VISITOR-0011',
);
my %PORTAL = ( 7 => 70, 8 => 71, 9 => 72, 11 => 73 );    # portal uid => its partner

# a pricelist's rule per (pricelist:product): a fixed price or a percent off the list price
my %RULE  = ( '2:102' => [ fixed => 5.9 ], '3:101' => [ percent => 10 ] );

sub world ($class = __PACKAGE__, %o) {
    # a new server on the same address: what the shop kept of the last one (the website, a pricelist) is not this one's
    require Odoo::Pack::Shop::Common;
    Odoo::Pack::Shop::Common->forget;
    my $c   = sub { { type => 'char', store => 1 } };
    my $num = sub { { type => 'float', store => 1 } };
    my $int = sub { { type => 'integer', store => 1 } };
    my $bool = sub { { type => 'boolean', store => 1 } };
    my $m2o = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
    my $m2m = sub ($rel) { { type => 'many2many', relation => $rel, store => 1 } };
    my $o2m = sub ($rel, $f) { { type => 'one2many', relation => $rel, relation_field => $f, store => 1 } };
    my $sel = sub { { type => 'selection', store => 1 } };
    my $f;
    $f = Odoo::Test::FakeOdoo->new(
        series  => $o{series} // 16,
        secrets => { tester => 'pw' },
        fields  => {
            'res.users'   => { login => $c->(), name => $c->(), partner_id => $m2o->('res.partner'), active => $bool->(), share => $bool->() },
            'portal.wizard' => { partner_ids => $m2m->('res.partner') },
            'portal.wizard.user' => { wizard_id => $m2o->('portal.wizard'), partner_id => $m2o->('res.partner'), email => $c->() },
            'res.partner' => { name => $c->(), commercial_partner_id => $m2o->('res.partner'), parent_id => $m2o->('res.partner'), type => $c->(), street => $c->(), street2 => $c->(),
                city => $c->(), zip => $c->(), phone => $c->(), country_id => $m2o->('res.country'), active => $bool->(), display_name => $c->(),
                email => $c->(), is_company => $bool->(), website_id => $m2o->('website'), state_id => $m2o->('res.country.state'), property_product_pricelist => $m2o->('product.pricelist') },
            'res.country' => { name => $c->(), code => $c->() },
            'res.country.state' => { name => $c->() },
            'res.currency' => { name => $c->(), symbol => $c->(), position => $c->(), decimal_places => $int->() },
            'website' => { name => $c->(), domain => $c->(), warehouse_id => $m2o->('stock.warehouse'), pricelist_id => $m2o->('product.pricelist'), salesteam_id => $m2o->('crm.team'), sequence => $int->() },
            'crm.team' => { name => $c->(), user_id => $m2o->('res.users') },
            'payment.transaction' => { state => $c->(), provider_reference => $c->(), sale_order_ids => $m2m->('sale.order') },
            'mail.activity' => { res_model => $c->(), res_id => $int->(), activity_type => $c->(), summary => $c->(), note => $c->(), user_id => $m2o->('res.users') },
            'stock.warehouse' => { name => $c->() },
            'product.pricelist' => { name => $c->(), currency_id => $m2o->('res.currency') },
            # the models of a price's signal (shop-64: a price kept under max_age): the pricelist rules and the fiscal positions
            'product.pricelist.item' => { pricelist_id => $m2o->('product.pricelist'), fixed_price => $num->() },
            'account.fiscal.position' => { name => $c->() },
            'account.tax' => { name => $c->(), price_include => $bool->() },
            'uom.uom' => { name => $c->(), rounding => $num->() },
            'product.ribbon' => { html => $c->(), bg_color => $c->(), text_color => $c->(), html_class => $c->() },
            'product.tag' => { name => $c->(), ribbon_id => $m2o->('product.ribbon') },
            'product.public.category' => { name => $c->(), parent_id => $m2o->('product.public.category'), sequence => $int->(), website_id => $m2o->('website') },
            'product.attribute' => { name => $c->() },
            'product.template.attribute.value' => { name => $c->(), attribute_id => $m2o->('product.attribute') },
            'product.template' => {
                name => $c->(), default_code => $c->(), description_sale => $c->(), sale_ok => $bool->(), is_published => $bool->(), active => $bool->(), website_id => $m2o->('website'),
                website_ribbon_id => $m2o->('product.ribbon'), product_tag_ids => $m2m->('product.tag'), public_categ_ids => $m2m->('product.public.category'),
                product_variant_ids => $o2m->( 'product.product', 'product_tmpl_id' ), alternative_product_ids => $m2m->('product.template'), accessory_product_ids => $m2m->('product.product'),
                available_threshold => $num->(), show_availability => $bool->(), allow_out_of_stock_order => $bool->(), out_of_stock_message => $c->(), uom_id => $m2o->('uom.uom'),
                website_sequence => $int->(),
            },
            'product.product' => { product_tmpl_id => $m2o->('product.template'), active => $bool->(), free_qty => $num->(), detailed_type => $c->(), display_name => $c->(), default_code => $c->(),
                product_template_attribute_value_ids => $m2m->('product.template.attribute.value'),
                # the template's fields, which Odoo's product.product reaches by _inherits (read through the template below)
                sale_ok => $bool->(), is_published => $bool->(), available_threshold => $num->(), show_availability => $bool->(), allow_out_of_stock_order => $bool->(),
                out_of_stock_message => $c->(), uom_id => $m2o->('uom.uom') },
            'stock.warehouse.orderpoint' => { product_id => $m2o->('product.product'), warehouse_id => $m2o->('stock.warehouse'), product_max_qty => $num->(), active => $bool->() },
            'delivery.carrier' => { name => $c->(), delivery_type => $c->(), is_published => $bool->(), website_published => $bool->() },
            'choose.delivery.carrier' => { order_id => $m2o->('sale.order'), carrier_id => $m2o->('delivery.carrier'), delivery_price => $num->(), delivery_type => $c->(), delivery_message => $c->() },
            'sale.order' => {
                name => $c->(), state => $sel->(), partner_id => $m2o->('res.partner'), partner_invoice_id => $m2o->('res.partner'), partner_shipping_id => $m2o->('res.partner'),
                pricelist_id => $m2o->('product.pricelist'), fiscal_position_id => $int->(), website_id => $m2o->('website'), warehouse_id => $m2o->('stock.warehouse'), team_id => $m2o->('crm.team'),
                carrier_id => $m2o->('delivery.carrier'), amount_untaxed => $num->(), amount_tax => $num->(), amount_total => $num->(), amount_delivery => $num->(),
                currency_id => $m2o->('res.currency'), partner_credit_warning => $c->(), order_line => $o2m->( 'sale.order.line', 'order_id' ), message_partner_ids => $m2m->('res.partner'),
                access_token => $c->(), date_order => $c->(), delivery_status => $c->(), invoice_status => $c->(), invoice_ids => $m2m->('account.move'), create_uid => $m2o->('res.users'), write_date => $c->(), user_id => $m2o->('res.users'),
            },
            'sale.order.line' => {
                order_id => $m2o->('sale.order'), product_id => $m2o->('product.product'), name => $c->(), product_uom_qty => $num->(), product_qty => $num->(), product_uom => $m2o->('uom.uom'),
                price_unit => $num->(), price_subtotal => $num->(), price_total => $num->(), discount => $num->(), is_delivery => $bool->(), display_type => $c->(), sequence => $int->(),
                qty_delivered => $num->(), tax_id => $m2m->('account.tax'),
            },
            'account.move' => { name => $c->(), state => $c->(), payment_state => $c->(), amount_total => $num->(), invoice_date => $c->(), move_type => $c->() },
            'stock.move' => { sale_line_id => $m2o->('sale.order.line'), product_qty => $num->(), state => $c->(), move_line_ids => $o2m->( 'stock.move.line', 'move_id' ) },
            'stock.move.line' => { move_id => $m2o->('stock.move'), reserved_qty => $num->(), location_id => $int->(), lot_id => $int->() },
        },
        records => {
            'res.currency' => [ { id => 1, name => 'GBP', symbol => "\x{a3}", position => 'before', decimal_places => 2 } ],
            'res.country' => [ { id => 231, name => 'United Kingdom', code => 'GB' }, { id => 74, name => 'France', code => 'FR' } ],
            'res.country.state' => [ { id => 3, name => 'Somerset' } ],
            'crm.team' => [ { id => 2, name => 'Website' } ],
            'stock.warehouse' => [ { id => 1, name => 'My Company' }, { id => 2, name => 'Retail Shop' } ],
            'product.pricelist' => [ { id => 1, name => 'Public Pricelist', currency_id => 1 }, { id => 2, name => 'Consumer', currency_id => 1 }, { id => 3, name => 'Business', currency_id => 1 } ],
            'website' => [ { id => 1, name => 'My Website', domain => 'shop.example', warehouse_id => 2, pricelist_id => 1, salesteam_id => 2, sequence => 1 } ],
            'account.tax' => [ { id => 12, name => 'VAT included', price_include => JSON::PP::true }, { id => 10, name => 'VAT excluded', price_include => JSON::PP::false } ],
            'uom.uom' => [ { id => 1, name => 'Units', rounding => 1 }, { id => 12, name => 'kg', rounding => 0.001 } ],
            'product.ribbon' => [ { id => 4, html => 'New!', bg_color => 'blue', text_color => 'white', html_class => 'o_ribbon_left' } ],
            'product.tag' => [ { id => 1, name => 'New in', ribbon_id => 4 } ],
            # a tree: Pantry (with Dry goods), Drinks (Cold drinks first by sequence, then Coffee before Tea by name, Loose tea under Tea), a category of
            # another website with a child (neither is offered), and one of this website
            'product.public.category' => [
                { id => 5, name => 'Pantry', sequence => 10 }, { id => 6, name => 'Drinks', sequence => 10 },
                { id => 7, name => 'Tea', parent_id => 6, sequence => 20 }, { id => 8, name => 'Coffee', parent_id => 6, sequence => 20 },
                { id => 9, name => 'Cold drinks', parent_id => 6, sequence => 5 }, { id => 10, name => 'Dry goods', parent_id => 5, sequence => 1 },
                { id => 11, name => 'Loose tea', parent_id => 7, sequence => 1 },
                { id => 12, name => 'Another site', sequence => 1, website_id => 2 }, { id => 13, name => 'Its child', parent_id => 12, sequence => 1 },
                { id => 14, name => 'Home', sequence => 5, website_id => 1 },
            ],
            'product.attribute' => [ { id => 2, name => 'Size' } ],
            'product.template.attribute.value' => [ { id => 6, name => 'S', attribute_id => 2 }, { id => 7, name => 'M', attribute_id => 2 } ],
            'res.partner' => [
                { id => 70, name => 'Alice Consumer', commercial_partner_id => 70, type => 'contact' },
                { id => 71, name => 'Ben Baker', commercial_partner_id => 700, parent_id => 700, type => 'contact' },
                { id => 700, name => 'Bramble Bakery', commercial_partner_id => 700, type => 'contact' },
                { id => 701, name => 'Bramble Bakery (goods in)', commercial_partner_id => 700, parent_id => 700, type => 'delivery', street => 'Unit 4', city => 'Bristol', zip => 'BS3' },
                { id => 702, name => 'Bramble Bakery (accounts)', commercial_partner_id => 700, parent_id => 700, type => 'invoice', street => '12 Mill Lane', city => 'Bristol', zip => 'BS1' },
                { id => 72, name => 'Carol Other', commercial_partner_id => 72, type => 'contact' },
                { id => 720, name => 'Carol (deliver)', commercial_partner_id => 72, parent_id => 72, type => 'delivery', street => '9 Elm', city => 'Bath', zip => 'BA9' },
                { id => 73, name => 'Shop Visitor', commercial_partner_id => 73, type => 'contact' },
                { id => 90, name => 'Shop Service', commercial_partner_id => 90, type => 'contact' },
                { id => 780, name => 'Alice Consumer (invoice)', commercial_partner_id => 70, parent_id => 70, type => 'invoice', street => '1 Orchard Row', city => 'Bath', zip => 'BA1' },
                { id => 790, name => 'Alice Consumer (deliver)', commercial_partner_id => 70, parent_id => 70, type => 'delivery', street => '7 Hill View', city => 'Bath', zip => 'BA2' },
            ],
            'res.users' => [
                { share => 0, id => 2, login => 'tester', name => 'Tester', partner_id => 90, active => 1 },
                { share => 0, id => 3, login => 'shopsvc', name => 'Shop Service', partner_id => 90, active => 1 },
                { share => 1, id => 7, login => 'alice@x.example', name => 'Alice', partner_id => 70, active => 1 },
                { share => 1, id => 8, login => 'ben@bramble.example', name => 'Ben', partner_id => 71, active => 1 },
                { share => 1, id => 9, login => 'carol@y.example', name => 'Carol', partner_id => 72, active => 1 },
                { share => 1, id => 11, login => 'visitor@shop.example', name => 'Visitor', partner_id => 73, active => 1 },
                { share => 1, id => 12, login => 'public', name => 'Public user', partner_id => 73, active => 0 },
            ],
            'delivery.carrier' => [
                { id => 2, name => 'Standard courier', delivery_type => 'fixed', is_published => 1, website_published => 1 },
                { id => 3, name => 'Parcel by weight', delivery_type => 'base_on_rule', is_published => 1, website_published => 1 },
                { id => 4, name => 'Staff pickup', delivery_type => 'fixed', is_published => 0, website_published => 0 },
            ],
            'product.template' => [
                { id => 1, name => 'Almonds (per kg)', default_code => 'ALM', sale_ok => 1, is_published => 1, available_threshold => 5, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 12, website_sequence => 10,
                    product_tag_ids => [1], public_categ_ids => [5], alternative_product_ids => [ 2, 6 ] },
                { id => 2, name => 'Tea tin', default_code => 'TEA', sale_ok => 1, is_published => 1, available_threshold => 10, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 1, website_sequence => 20,
                    accessory_product_ids => [ 103, 107 ], website_ribbon_id => 4 },
                { id => 3, name => 'Rice (per kg)', default_code => 'RCE', sale_ok => 1, is_published => 1, available_threshold => 20, show_availability => 0, allow_out_of_stock_order => 0, uom_id => 12, website_sequence => 30 },
                { id => 4, name => 'Tote bag', sale_ok => 1, is_published => 1, available_threshold => 5, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 1, website_sequence => 40 },
                { id => 5, name => 'Saffron', default_code => 'SAF', sale_ok => 1, is_published => 1, available_threshold => 1, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 12, website_sequence => 50 },
                { id => 6, name => 'Cashews (per kg)', default_code => 'CSH', sale_ok => 1, is_published => 1, available_threshold => 5, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 12, website_sequence => 60 },
                { id => 7, name => 'Old line (unpublished)', default_code => 'OLD', sale_ok => 1, is_published => 0, available_threshold => 5, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 1, website_sequence => 70,
                    alternative_product_ids => [1] },
                { id => 8, name => 'Backorder goods', default_code => 'BKO', sale_ok => 1, is_published => 1, available_threshold => 5, show_availability => 1, allow_out_of_stock_order => 1, uom_id => 1, website_sequence => 80 },
                { id => 9, name => 'Gift card (a service)', default_code => 'GFT', sale_ok => 1, is_published => 1, available_threshold => 0, show_availability => 0, allow_out_of_stock_order => 0, uom_id => 1, website_sequence => 90 },
                { id => 10, name => 'Not for sale', default_code => 'NFS', sale_ok => 0, is_published => 1, available_threshold => 5, show_availability => 1, allow_out_of_stock_order => 0, uom_id => 1, website_sequence => 100 },
            ],
            'product.product' => [
                ( map { { id => 100 + $_->[0], product_tmpl_id => $_->[0], display_name => $_->[1], default_code => $_->[2], detailed_type => $_->[3] // 'product' } }
                    [ 1, 'Almonds (per kg)', 'ALM' ], [ 2, 'Tea tin', 'TEA' ], [ 3, 'Rice (per kg)', 'RCE' ], [ 5, 'Saffron', 'SAF' ], [ 6, 'Cashews (per kg)', 'CSH' ],
                    [ 7, 'Old line (unpublished)', 'OLD' ], [ 8, 'Backorder goods', 'BKO' ], [ 9, 'Gift card (a service)', 'GFT', 'service' ], [ 10, 'Not for sale', 'NFS' ] ),
                { id => 114, product_tmpl_id => 4, display_name => 'Tote bag (S)', detailed_type => 'product', product_template_attribute_value_ids => [6] },
                { id => 115, product_tmpl_id => 4, display_name => 'Tote bag (M)', detailed_type => 'product', product_template_attribute_value_ids => [7] },
                { id => 116, product_tmpl_id => 4, display_name => 'Tote bag (L, archived)', detailed_type => 'product', active => 0 },
            ],
            'stock.warehouse.orderpoint' => [
                { id => 1, product_id => 101, warehouse_id => 2, product_max_qty => 40 }, { id => 2, product_id => 102, warehouse_id => 2, product_max_qty => 30 },
                { id => 3, product_id => 102, warehouse_id => 2, product_max_qty => 50 },    # a second rule: the greatest counts
                { id => 4, product_id => 101, warehouse_id => 1, product_max_qty => 900 },    # another warehouse's rule: not the shop's
            ],
        },
        methods => {},
    );
    # a template's variants are those of its variants that are not archived (the fake does not compute a one2many it was seeded with)
    for my $t ( values %{ $f->{data}{'product.template'} } ) {
        $t->{active} //= 1;
        $t->{product_variant_ids} = [ map { $_->{id} } sort { $a->{id} <=> $b->{id} } grep { _id( $_->{product_tmpl_id} ) == $t->{id} && $_->{active} } values %{ $f->{data}{'product.product'} } ];
    }
    to_18($f) if ( $o{series} // 16 ) == 18;
    $f->add_key( $_ => $KEY{$_} ) for keys %KEY;
    $f->{shop} = {
        onhand => { 101 => 37.75, 102 => 40, 103 => 55.125, 105 => 0, 106 => 8.75, 107 => 7, 108 => 0, 114 => 20, 115 => 20, 116 => 5, 109 => 0, 110 => 3 },
        other  => { 101 => 100 },    # the other warehouse's almonds: free_qty with no warehouse in the context counts them
    };
    install( $f );
    return $FAKE = $f;
}

# the fixture as Odoo 18.0 holds it: the fields that moved or went, and the rows that carried them
sub to_18 ($f) {
    my ( $fl, $d ) = @{$f}{qw(fields data)};
    $fl->{'product.ribbon'} = { name => { type => 'char', store => 1 }, bg_color => { type => 'char', store => 1 }, text_color => { type => 'char', store => 1 }, position => { type => 'selection', store => 1 } };
    for my $r ( values %{ $d->{'product.ribbon'} } ) {
        $r->{name} = delete $r->{html};
        $r->{position} = ( delete $r->{html_class} ) =~ /right/ ? 'right' : 'left';
    }
    delete $fl->{'product.tag'}{ribbon_id};
    delete $_->{ribbon_id} for values %{ $d->{'product.tag'} };
    delete $fl->{'product.product'}{detailed_type};
    $fl->{'product.product'}{type}        = { type => 'selection', store => 1 };
    $fl->{'product.product'}{is_storable} = { type => 'boolean', store => 1 };
    for my $p ( values %{ $d->{'product.product'} } ) {
        my $kind = delete $p->{detailed_type} // '';
        $p->{type} = $kind eq 'service' ? 'service' : 'consu';
        $p->{is_storable} = $kind eq 'product' ? 1 : 0;
    }
    delete $fl->{'sale.order.line'}{product_qty};
    delete $_->{product_qty} for values %{ $d->{'sale.order.line'} // {} };
    delete $fl->{'delivery.carrier'}{website_published};
    delete $_->{website_published} for values %{ $d->{'delivery.carrier'} };
    delete $fl->{'stock.move.line'}{reserved_qty};
    $fl->{'stock.move.line'}{quantity} = { type => 'float', store => 1 };
    return;
}

# 18.0's onchange reads each field of the spec as a map (a flat '1' faults `'str' object has no attribute 'get'`); 16 takes it flat
sub _nested_spec ($f, $spec) {
    return if !is18($f);
    for my $k ( keys %{ $spec // {} } ) { Odoo::Test::FakeOdoo->_fault("'str' object has no attribute 'get'") if ref $spec->{$k} ne 'HASH' }
    return;
}

# the series of a fake, and what differs in it
sub is18 ($f) { return $f->{series} == 18 }
sub move_qty ($f) { return is18($f) ? 'quantity' : 'reserved_qty' }
sub warehouse_key ($f) { return is18($f) ? 'warehouse_id' : 'warehouse' }
sub stocked ($f, $p) { return is18($f) ? ( $p->{is_storable} ? 1 : 0 ) : ( ( $p->{detailed_type} // '' ) eq 'product' ? 1 : 0 ) }

sub context_args ($class, %o) { return ( transport => $FAKE, retries => [0] ) }

# ---- the computations --------------------------------------------------------------------------------------------------------------
sub _num ($v) { defined $v && !ref $v ? 0 + $v : 0 }
sub _id ($v) { ref $v eq 'ARRAY' ? $v->[0] : $v }

sub list_price ($f, $pid) {
    return { 101 => 14.4, 102 => 6.5, 103 => 4.8, 105 => 3200, 106 => 16.8, 107 => 9.5, 108 => 12, 109 => 5, 110 => 8, 114 => 8, 115 => 8, 116 => 8 }->{$pid} // 10;
}

# the pricelist price, then the line price: for a fiscal position that swaps the included tax for the excluded one the tax is taken out
sub line_price ($f, $pricelist, $fpos, $pid, $qty) {
    my $price = list_price( $f, $pid );
    if ( my $r = $RULE{"$pricelist:$pid"} ) { $price = $r->[0] eq 'fixed' ? $r->[1] : sprintf( '%.2f', $price * ( 100 - $r->[1] ) / 100 ) + 0 }
    $price = 3.84 if $pricelist == 3 && $pid == 103 && $qty >= 10;
    $price = sprintf( '%.2f', $price / 1.2 ) + 0 if $fpos;
    return $price;
}

sub reserved_of ($f, $pid) {
    my $n = 0;
    for my $m ( values %{ $f->{data}{'stock.move'} // {} } ) {
        next if ( $m->{state} // '' ) =~ /\A(?:cancel|done)\z/;
        my $l = $f->{data}{'sale.order.line'}{ _id( $m->{sale_line_id} ) } or next;
        next if _id( $l->{product_id} ) != $pid;
        $n += _num( $f->{data}{'stock.move.line'}{$_}{ move_qty($f) } ) for @{ $m->{move_line_ids} // [] };
    }
    return $n;
}

sub free_qty ($f, $pid, $warehouse) {
    my $on = _num( $f->{shop}{onhand}{$pid} );
    $on += _num( $f->{shop}{other}{$pid} ) if !$warehouse;
    return $on - reserved_of( $f, $pid );
}

# the lines of an order: those that point at it (the fake keeps a one2many only for what a create's commands made)
sub lines_of ($f, $oid) { return [ sort { $a <=> $b } map { $_->{id} } grep { _id( $_->{order_id} ) == $oid } values %{ $f->{data}{'sale.order.line'} // {} } ] }

sub reprice ($f, $oid) {
    my $o = $f->{data}{'sale.order'}{$oid} or return;
    my ( $un, $tax ) = ( 0, 0 );
    my $fpos = $o->{fiscal_position_id};
    my $pl   = _id( $o->{pricelist_id} ) // 1;
    $o->{order_line} = lines_of( $f, $oid );
    for my $lid ( @{ $o->{order_line} } ) {
        my $l = $f->{data}{'sale.order.line'}{$lid} or next;
        $l->{product_qty} = $l->{product_uom_qty} if !is18($f);
        $l->{product_uom} //= $f->{data}{'product.template'}{ _id( $f->{data}{'product.product'}{ _id( $l->{product_id} ) }{product_tmpl_id} ) }{uom_id};
        if ( $l->{is_delivery} ) { $l->{price_subtotal} = $l->{price_total} = _num( $l->{price_unit} ) }
        else {
            my $q = _num( $l->{product_uom_qty} );
            $l->{price_unit} = line_price( $f, $pl, $fpos, _id( $l->{product_id} ), $q );
            my $net = $fpos ? $l->{price_unit} : sprintf( '%.2f', $l->{price_unit} / 1.2 ) + 0;
            $l->{price_subtotal} = sprintf( '%.2f', $net * $q ) + 0;
            $l->{price_total} = sprintf( '%.2f', $l->{price_subtotal} * 1.2 ) + 0;
        }
        $un  += $l->{price_subtotal};
        $tax += $l->{price_total} - $l->{price_subtotal};
    }
    $o->{amount_untaxed} = sprintf( '%.2f', $un ) + 0;
    $o->{amount_tax}     = sprintf( '%.2f', $tax ) + 0;
    $o->{amount_total}   = sprintf( '%.2f', $un + $tax ) + 0;
    $o->{amount_delivery} = sum_delivery( $f, $o );
}

sub sum_delivery ($f, $o) { my $s = 0; for my $lid ( @{ lines_of( $f, $o->{id} ) } ) { my $l = $f->{data}{'sale.order.line'}{$lid}; $s += $l->{price_total} if $l && $l->{is_delivery} } return $s }

sub partner_head ($f, $partner) {
    my $p = $f->{data}{'res.partner'}{$partner} or return {};
    my $c = $p->{commercial_partner_id} // $partner;
    my $biz = $c == 700;
    my $consumer = $c == 70;
    return { pricelist_id => $p->{property_product_pricelist} // ( $biz ? 3 : $consumer ? 2 : 1 ), fiscal_position_id => $biz ? 1 : 0 };
}

# the invoice and delivery address Odoo gives a new order of a partner: its commercial partner's first invoice and delivery address, else the partner
sub default_addresses ($f, $partner) {
    my $pr = $f->{data}{'res.partner'}{$partner} or return ( $partner, $partner );
    my @kin = grep { ( $_->{active} // 1 ) && ( _id( $_->{parent_id} ) // 0 ) == ( $pr->{commercial_partner_id} // $pr->{id} ) } sort { $a->{id} <=> $b->{id} } values %{ $f->{data}{'res.partner'} };
    my ($inv) = grep { $_->{type} eq 'invoice' } @kin;
    my ($del) = grep { $_->{type} eq 'delivery' } @kin;
    return ( $inv ? $inv->{id} : $partner, $del ? $del->{id} : $partner );
}

# a category and its descendants (Odoo's child_of on the category tree)
sub descendants ($f, $root) {
    my %in = ( $root => 1 );
    my $grew = 1;
    while ($grew) {
        $grew = 0;
        for my $c ( values %{ $f->{data}{'product.public.category'} // {} } ) {
            next if $in{ $c->{id} } || !defined $c->{parent_id} || !$in{ _id( $c->{parent_id} ) };
            $in{ $c->{id} } = 1;
            $grew = 1;
        }
    }
    return [ sort { $a <=> $b } keys %in ];
}

sub install ($f) {
    my $portal_partner = sub ($fk) { $PORTAL{ $fk->{caller_uid} // 0 } };
    # ---- what a portal login sees: an order once it follows it, a product once it is published
    for my $m (qw(search_read search search_count read)) {
        my $key = "sale.order.$m";
        $f->{methods}{$key} = sub ( $fk, $margs, $kw ) {
            my $pp = $portal_partner->($fk);
            my @m = @$margs;
            if ( defined $pp ) {
                if ( $m eq 'read' ) { @m = ( [ grep { my $o = $fk->{data}{'sale.order'}{$_}; $o && grep { $_ == $pp } @{ $o->{message_partner_ids} // [] } } @{ $m[0] } ], @m[ 1 .. $#m ] ) }
                else { $m[0] = [ @{ $m[0] // [] }, [ 'message_partner_ids', 'in', [$pp] ] ] }
            }
            local $fk->{methods}{$key};
            return $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'sale.order', $m, \@m, $kw );
        };
    }
    # child_of on the website categories is the category and its descendants
    for my $m (qw(search_read search_count)) {
        my $key = "product.template.$m";
        $f->{methods}{$key} = sub ( $fk, $margs, $kw ) {
            my @m = @$margs;
            $m[0] = [ map { ref $_ eq 'ARRAY' && $_->[1] eq 'child_of' ? [ $_->[0], 'in', descendants( $fk, $_->[2] ) ] : $_ } @{ $m[0] // [] } ];
            local $fk->{methods}{$key};
            return $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.template', $m, \@m, $kw );
        };
    }
    $f->{methods}{'product.template.read'} = sub ( $fk, $margs, $kw ) {
        if ( defined $portal_partner->($fk) ) {
            for my $id ( @{ $margs->[0] } ) {
                my $t = $fk->{data}{'product.template'}{$id} or next;
                $fk->_access_fault( 'Product', 'product.template', [] ) if !$t->{is_published};
            }
        }
        local $fk->{methods}{'product.template.read'};
        return $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.template', 'read', $margs, $kw );
    };
    # ---- 18.0 gives product.ribbon read to internal users only (website_sale's access csv): a portal login is refused, 16 allowed everyone
    if ( is18($f) ) {
        $f->{methods}{'product.ribbon.read'} = sub ( $fk, $margs, $kw ) {
            $fk->_access_fault( 'Product ribbon', 'product.ribbon', [ 'User types/Internal User', 'Sales/Administrator' ] ) if defined $portal_partner->($fk);
            local $fk->{methods}{'product.ribbon.read'};
            return $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.ribbon', 'read', $margs, $kw );
        };
    }
    # ---- free_qty is a computed field of the context's warehouse
    $f->{methods}{'product.product.read'} = sub ( $fk, $margs, $kw ) {
        local $fk->{methods}{'product.product.read'};
        my %inherited = map { $_ => 1 } qw(sale_ok is_published available_threshold show_availability allow_out_of_stock_order out_of_stock_message uom_id);
        my $rows = $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.product', 'read', $margs, { %$kw, fields => [ grep { $_ ne 'free_qty' && !$inherited{$_} } @{ $kw->{fields} // [] } ] } );
        my %want = map { $_ => 1 } @{ $kw->{fields} // [] };
        my @take = grep { $inherited{$_} } sort keys %want;
        my %tmpl;
        if (@take) {
            my @tids = do { my %s; grep { !$s{$_}++ } map { _id( $fk->{data}{'product.product'}{ $_->{id} }{product_tmpl_id} ) } @$rows };
            local $fk->{methods}{'product.template.read'};
            %tmpl = map { $_->{id} => $_ } @{ $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.template', 'read', [ \@tids, \@take ], { context => { active_test => JSON::PP::false } } ) };
        }
        for my $r (@$rows) {
            $r->{free_qty} = free_qty( $fk, $r->{id}, $kw->{context}{ warehouse_key($fk) } ) if $want{free_qty};
            my $t = $tmpl{ _id( $fk->{data}{'product.product'}{ $r->{id} }{product_tmpl_id} ) } // {};
            $r->{$_} = $t->{$_} for @take;
        }
        return $rows;
    };
    # ---- search_read reaches the template's fields and free_qty as read does (Odoo's search_read is a search and a read): the read above
    $f->{methods}{'product.product.search_read'} = sub ( $fk, $margs, $kw ) {
        my %k = %$kw;
        my $fields = delete $k{fields} // $margs->[1];
        my $ids = $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.product', 'search', [ $margs->[0] ], \%k );
        return [] if !@$ids;
        return $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'product.product', 'read', [$ids], { fields => $fields // [], ( $kw->{context} ? ( context => $kw->{context} ) : () ) } );
    };
    # ---- Odoo prices a line when it is made or changed, and the order's totals follow
    for my $m (qw(create write)) {
        $f->{methods}{"sale.order.line.$m"} = sub ( $fk, $margs, $kw ) {
            local $fk->{methods}{"sale.order.line.$m"};
            my $r = $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'sale.order.line', $m, $margs, $kw );
            for my $id ( $m eq 'create' ? ( ref $r eq 'ARRAY' ? @$r : $r ) : @{ $margs->[0] } ) { my $l = $fk->{data}{'sale.order.line'}{$id}; reprice( $fk, _id( $l->{order_id} ) ) if $l }
            return $r;
        };
        $f->{methods}{"sale.order.$m"} = sub ( $fk, $margs, $kw ) {
            local $fk->{methods}{"sale.order.$m"};
            my $vals = $m eq 'create' ? $margs->[0] : $margs->[1];
            my $r = $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'sale.order', $m, $margs, $kw );
            for my $id ( $m eq 'create' ? ($r) : @{ $margs->[0] } ) {
                my $o = $fk->{data}{'sale.order'}{$id} or next;
                if ( $m eq 'create' ) {
                    $o->{name} = sprintf 'S%05d', $id;
                    $o->{state} //= 'draft';
                    $o->{currency_id} //= 1;
                    my $h = partner_head( $fk, _id( $o->{partner_id} ) );
                    $o->{pricelist_id} //= $h->{pricelist_id};
                    $o->{fiscal_position_id} = $h->{fiscal_position_id} if !defined $o->{fiscal_position_id};
                    my ( $inv, $del ) = default_addresses( $fk, _id( $o->{partner_id} ) );
                    $o->{partner_invoice_id} //= $inv;
                    $o->{partner_shipping_id} //= $del;
                    $o->{create_uid} = $fk->{caller_uid};
                    $o->{date_order} = '2026-10-19 10:00:00';
                    $o->{delivery_status} = '';
                    $o->{invoice_status} = 'no';
                    $o->{partner_credit_warning} = '';
                }
                # Odoo works the addresses and the pricelist out again from a partner written on an order, unless the write names them
                if ( $m eq 'write' && exists $vals->{partner_id} ) {
                    my ( $inv, $del ) = default_addresses( $fk, _id( $vals->{partner_id} ) );
                    $o->{partner_invoice_id}  = $inv if !exists $vals->{partner_invoice_id};
                    $o->{partner_shipping_id} = $del if !exists $vals->{partner_shipping_id};
                    $o->{pricelist_id} = partner_head( $fk, _id( $vals->{partner_id} ) )->{pricelist_id} if !exists $vals->{pricelist_id};
                }
                reprice( $fk, $id );
            }
            return $r;
        };
    }
    # ---- Odoo's own onchange of a new order and of the delivery wizard: nothing is written
    $f->{methods}{'sale.order.onchange'} = sub ( $fk, $margs, $kw ) {
        my ( undef, $vals, undef, $spec ) = @$margs;
        _nested_spec( $fk, $spec );
        my $h = partner_head( $fk, $vals->{partner_id} );
        my %v = ( partner_id => [ $vals->{partner_id}, 'p' ], pricelist_id => [ $h->{pricelist_id}, $fk->{data}{'product.pricelist'}{ $h->{pricelist_id} }{name} ], company_id => [ 1, 'co' ] );
        $v{fiscal_position_id} = $h->{fiscal_position_id} ? [ $h->{fiscal_position_id}, 'fp' ] : JSON::PP::false;
        my ( $inv, $del ) = default_addresses( $fk, $vals->{partner_id} );
        @v{qw(partner_invoice_id partner_shipping_id)} = is18($fk) ? ( $inv, $del ) : ( [ $inv, 'a' ], [ $del, 'a' ] );
        my $pl   = _id( $vals->{pricelist_id} ) // 1;    # the quirk: lines are priced under the pricelist the values carry, else the public one
        my $fpos = $vals->{fiscal_position_id} ? 1 : 0;
        my @lines = ( [ 5, 0, 0 ] );
        for my $c ( @{ $vals->{order_line} // [] } ) {
            my ( $pid, $q ) = @{ $c->[2] }{qw(product_id product_uom_qty)};
            my $price = line_price( $fk, $pl, $fpos, $pid, $q );
            my $net = $fpos ? $price : sprintf( '%.2f', $price / 1.2 ) + 0;
            my $sub = sprintf( '%.2f', $net * $q ) + 0;
            push @lines, [ 0, 0, { product_id => [ $pid, 'p' ], product_uom_qty => $q, price_unit => $price, price_subtotal => $sub, price_total => sprintf( '%.2f', $sub * 1.2 ) + 0, discount => 0,
                tax_id => [ [ 5, 0, 0 ], [ 4, $fpos ? 10 : 12, 0 ] ] } ];
        }
        $v{order_line} = \@lines if @lines > 1 || $vals->{order_line};
        return { value => \%v };
    };
    $f->{methods}{'choose.delivery.carrier.onchange'} = sub ( $fk, $margs, $kw ) {
        my ( undef, $vals, undef, $spec ) = @$margs;
        _nested_spec( $fk, $spec );
        return { value => { available_carrier_ids => [ [ 5, 0, 0 ], [ 4, 2, 0 ], [ 4, 3, 0 ], [ 4, 4, 0 ] ], order_id => [ $vals->{order_id}, 'o' ] } } if !$vals->{carrier_id};
        my $o = $fk->{data}{'sale.order'}{ $vals->{order_id} };
        my $q = 0;
        $q += _num( $fk->{data}{'sale.order.line'}{$_}{product_uom_qty} ) for grep { !$fk->{data}{'sale.order.line'}{$_}{is_delivery} } @{ lines_of( $fk, $vals->{order_id} ) };
        my $c = $vals->{carrier_id};
        return { value => { delivery_price => ( $c == 3 ? ( $q <= 2 ? 3.95 : 11.49 ) : 4.95 ), delivery_type => ( $c == 3 ? 'base_on_rule' : 'fixed' ) } };
    };
    $f->{methods}{'choose.delivery.carrier.button_confirm'} = sub ( $fk, $margs, $kw ) {
        my $wiz = $fk->{data}{'choose.delivery.carrier'}{ $margs->[0][0] };
        my $oid = _id( $wiz->{order_id} );
        my $o = $fk->{data}{'sale.order'}{$oid};
        for my $lid ( grep { $fk->{data}{'sale.order.line'}{$_}{is_delivery} } @{ lines_of( $fk, $oid ) } ) { $fk->_unlink( 'sale.order.line', $lid ) }
        my $price = _num( $wiz->{delivery_price} );
        my $name = $fk->{data}{'delivery.carrier'}{ _id( $wiz->{carrier_id} ) }{name};
        my $lid = $fk->_create( 'sale.order.line', { order_id => $oid, product_id => 100, name => $name, product_uom_qty => 1, price_unit => $price, is_delivery => JSON::PP::true } );
        $o->{carrier_id} = _id( $wiz->{carrier_id} );
        reprice( $fk, $oid );
        return JSON::PP::true;
    };
    $f->{data}{'product.product'}{100} = { id => 100, active => 1, product_tmpl_id => 11, display_name => 'Delivery', ( is18($f) ? ( type => 'service', is_storable => 0 ) : ( detailed_type => 'service' ) ) };
    $f->{data}{'product.template'}{11} = { id => 11, name => 'Delivery', active => 1, sale_ok => 0, is_published => 0, uom_id => 1 };
    # ---- confirm reserves what is free, cancel releases it
    $f->{methods}{'sale.order.action_confirm'} = sub ( $fk, $margs, $kw ) {
        for my $oid ( @{ $margs->[0] } ) {
            my $o = $fk->{data}{'sale.order'}{$oid};
            reprice( $fk, $oid );
            $o->{state} = 'sale';
            for my $lid ( @{ lines_of( $fk, $oid ) } ) {
                my $l = $fk->{data}{'sale.order.line'}{$lid};
                next if $l->{is_delivery};
                my $pid = _id( $l->{product_id} );
                next if !stocked( $fk, $fk->{data}{'product.product'}{$pid} );
                my $free = free_qty( $fk, $pid, 2 );
                $free = 0 if $free < 0;
                my $want = _num( $l->{product_uom_qty} );    # in the product's unit (the fixture's lines are in it)
                my $res = $free < $want ? $free : $want;
                my $mid = $fk->_create( 'stock.move', { sale_line_id => $lid, product_qty => $want, state => ( $res >= $want ? 'assigned' : $res > 0 ? 'partially_available' : 'confirmed' ) } );
                $fk->_create( 'stock.move.line', { move_id => $mid, move_qty($fk) => $res, location_id => 18, lot_id => 1 } ) if $res > 0;
                $fk->{data}{'stock.move'}{$mid}{move_line_ids} = [ map { $_->{id} } grep { _id( $_->{move_id} ) == $mid } values %{ $fk->{data}{'stock.move.line'} } ];
            }
            $o->{delivery_status} = 'pending';
        }
        return JSON::PP::true;
    };
    $f->{methods}{'sale.order.action_cancel'} = sub ( $fk, $margs, $kw ) {
        for my $oid ( @{ $margs->[0] } ) {
            my $o = $fk->{data}{'sale.order'}{$oid};
            $o->{state} = 'cancel';
            for my $m ( values %{ $fk->{data}{'stock.move'} } ) {
                my $l = $fk->{data}{'sale.order.line'}{ _id( $m->{sale_line_id} ) } or next;
                next if _id( $l->{order_id} ) != $oid;
                $m->{state} = 'cancel';
                $fk->_unlink( 'stock.move.line', $_ ) for grep { $fk->{data}{'stock.move.line'}{$_} } @{ $m->{move_line_ids} // [] };
                $m->{move_line_ids} = [];
            }
        }
        return JSON::PP::true;
    };
    # Odoo's own action_draft: a cancelled quotation is a draft again
    $f->{methods}{'sale.order.action_draft'} = sub ( $fk, $margs, $kw ) {
        for my $oid ( @{ $margs->[0] } ) { my $o = $fk->{data}{'sale.order'}{$oid}; $fk->_fault('Only cancelled quotations can be set to draft') if $o->{state} ne 'cancel'; $o->{state} = 'draft' }
        return JSON::PP::true;
    };
    # the activity every record with a chatter can schedule (mail.activity.mixin.activity_schedule): the type by its xml id, an assignee, which Odoo requires (its default is the caller)
    $f->{methods}{'sale.order.activity_schedule'} = sub ( $fk, $margs, $kw ) {
        $fk->_fault('fake: the activity was refused') if $fk->{shop}{refuse_activity};
        my $oid = $margs->[0][0];
        return [ $fk->_create( 'mail.activity', { res_model => 'sale.order', res_id => $oid, activity_type => $kw->{act_type_xmlid}, summary => $kw->{summary}, note => $kw->{note}, user_id => $kw->{user_id} || $fk->{caller_uid} } ) ];
    };
    # ---- Odoo's portal wizard makes a portal user and mails it; reset_password mails an existing one (the mails are kept in $f->{shop}{mails})
    $f->{methods}{'portal.wizard.create'} = sub ( $fk, $margs, $kw ) {
        my $vals = $margs->[0];
        my @pids = map { @{ $_->[2] } } grep { ref $_ eq 'ARRAY' && $_->[0] == 6 } @{ $vals->{partner_ids} // [] };
        my $wid = $fk->_create( 'portal.wizard', { partner_ids => [ [ 6, 0, \@pids ] ] } );
        for my $pid (@pids) { $fk->_create( 'portal.wizard.user', { wizard_id => $wid, partner_id => $pid, email => $fk->{data}{'res.partner'}{$pid}{email} // '' } ) }
        return $wid;
    };
    $f->{methods}{'portal.wizard.user.action_grant_access'} = sub ( $fk, $margs, $kw ) {
        for my $lid ( @{ $margs->[0] } ) {
            my $l = $fk->{data}{'portal.wizard.user'}{$lid};
            my $uid = $fk->_create( 'res.users', { login => lc $l->{email}, name => $fk->{data}{'res.partner'}{ _id( $l->{partner_id} ) }{name}, partner_id => _id( $l->{partner_id} ), active => 1, share => 1 } );
            push @{ $fk->{shop}{mails} }, { to => lc $l->{email}, kind => 'invitation', user => $uid };
        }
        return JSON::PP::true;
    };
    $f->{methods}{'portal.wizard.user.action_invite_again'} = sub ( $fk, $margs, $kw ) {
        for my $lid ( @{ $margs->[0] } ) {
            my $l = $fk->{data}{'portal.wizard.user'}{$lid};
            my ($u) = grep { _id( $_->{partner_id} ) == _id( $l->{partner_id} ) } values %{ $fk->{data}{'res.users'} };
            $fk->_fault('No account found') if !$u;
            push @{ $fk->{shop}{mails} }, { to => $u->{login}, kind => 'reset', user => $u->{id} };
        }
        return JSON::PP::true;
    };
    # Odoo's own settings are the administrator's: the shop's service login is refused, which is what the pack finds live (shop16, shop18)
    $f->{methods}{'ir.config_parameter.get_param'} = sub ( $fk, $margs, $kw ) { $fk->_access_fault( 'System Parameter', 'ir.config_parameter', ['Administration/Settings'] ) };
    # the order confirmation mail: Odoo picks its template for a confirmed order, and the series' public call posts it (16 message_post_with_template, 18 message_post_with_source)
    $f->{methods}{'sale.order.action_quotation_send'} = sub ( $fk, $margs, $kw ) { return { type => 'ir.actions.act_window', context => { default_template_id => 12 } } };
    my $mail = sub ( $fk, $oid, $tid, $kw ) {
        my $o  = $fk->{data}{'sale.order'}{$oid};
        my $pa = $fk->{data}{'res.partner'}{ _id( $o->{partner_id} ) };
        push @{ $fk->{shop}{mails} }, { to => lc( $pa->{email} // '' ), kind => 'order-confirmation', order => $oid, template => $tid, force_send => ( ( $kw->{context}{force_send} || $kw->{force_send} ) ? 1 : 0 ) };
        return 1;
    };
    $f->{methods}{'sale.order.message_post_with_template'} = sub ( $fk, $margs, $kw ) {
        $fk->_fault("The method 'sale.order.message_post_with_template' does not exist") if $fk->{series} == 18;
        return $mail->( $fk, $margs->[0][0], $margs->[1], $kw );
    };
    $f->{methods}{'mail.template.send_mail'} = sub ( $fk, $margs, $kw ) { return $mail->( $fk, $margs->[1], $margs->[0][0], $kw ) };
    # the shop login holds Sales User: Odoo lets it unlink an order line but not a quotation (checked live on shop16, docs/TEST-RESULTS.md)
    $f->{methods}{'sale.order.unlink'} = sub ( $fk, $margs, $kw ) { $fk->_access_fault( 'Sales Order', 'sale.order', ['Sales/Administrator'] ) };
    $f->{methods}{'sale.order.message_subscribe'} = sub ( $fk, $margs, $kw ) { return JSON::PP::true };
    return;
}

1;
