#!/usr/bin/perl
# Seed a shop-shaped Odoo 16 or 18.0 (docs/specs/shop-1.md, S-1; docs/specs/shop18-48.md) through OOM operations:
# core.configure, core.make, core.set, core.import and core.user, each planned,
# approved and applied through the runner, so every change is journalled.
# Re-runnable: records are keyed (or looked up) and a second run plans nothing.
#
#   perl scripts/shop-seed.pl [--name shop16|shop18] [--conf OPS_CONF] [--stamp STAMP] [--keys-dir DIR]
#
# --name picks the instance (default shop16): its ops config tmp/ops-<name>.conf and the file names of the portal logins. The series is
# On shop18 the seed also makes the payments of docs/specs/pay-48.md S-6 (the last step). Give --keys-dir the directory that holds the role configs and the service login's config (tmp/shop18-secrets): a portal login whose password file is not there is given a new password.
# Odoo's answer; where 18.0 differs from 16 the step says so in a comment (each difference is a MAPPER-SPEC section 9 row).
#
# The instance must have website_sale, website_sale_stock, sale_management,
# sale_stock, stock, delivery, account, payment, product_expiry, stock_account,
# contacts, portal, auth_signup and the UK chart (l10n_uk, installed by the
# cluster tool; the chart loads with it). Nothing is printed that is a secret;
# the portal users' password files and configs are written 0600 under
# --keys-dir as ops-<name>-<role>-pw.conf and ops-<name>-<role>.conf.
use strict;
use warnings;
use feature qw(say signatures);
no warnings 'experimental::signatures';
use FindBin ();
use lib "$FindBin::RealBin/../lib";
use Getopt::Long;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $name      = 'shop16';
my $conf_path;
my $stamp     = 'SHP';
my $keys_dir  = '/srv/projects/odoo/boom/tmp';
GetOptions( 'name=s' => \$name, 'conf=s' => \$conf_path, 'stamp=s' => \$stamp, 'keys-dir=s' => \$keys_dir ) or die "usage: shop-seed.pl [--name N] [--conf C] [--stamp S] [--keys-dir D]\n";
$conf_path //= "/srv/projects/odoo/boom/tmp/ops-$name.conf";

my $cfg  = Odoo::Ops::Config->load($conf_path);
my $runs = $cfg->get('runs_dir');
mkdir $runs if !-d $runs;
my $reg = Odoo::Ops::Registry->new;
my $T   = JSON::PP::true;
my $F   = JSON::PP::false;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }

my $pf = $cfg->get('password_file');
open my $pfh, '<', $pf or die "cannot read the admin password file: $!";
chomp( my $apw = <$pfh> );
close $pfh;
my $odoo = Odoo::Client->new( ( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file) ), password => $apw, transport => 'jsonrpc' );
my $series = $odoo->server_series;
die "this seed is for Odoo 16 or 18, the server is $series\n" if $series != 16 && $series != 18;
my $s18 = $series == 18;

my @made;    # one line per step, for the report
sub step ( $label, $op, %params ) {
    my $tolerate = delete $params{tolerate_invariant};
    my $plan = $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run;
    my @hold = grep { ( $_->{action} // '' ) eq 'hold' } @{ $plan->changes };
    if (@hold) { die "$label: held: " . join( '; ', map { ( $_->{bucket} // '' ) . ' ' . ( $_->{key} // '' ) . ': ' . ( $_->{reason} // '' ) } @hold ) . "\n" }
    my @todo = grep { ( $_->{action} // '' ) ne 'skip' } @{ $plan->changes };
    my $bk = $plan->buckets;
    my $b = join ' ', map { "$_=$bk->{$_}" } sort keys %$bk;
    if ( !@todo ) { say sprintf '%-34s %s (nothing to do)', $label, $b; return }
    my $dir = tempdir( 'seed-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'shop-seed' );
    $plan->save("$dir/plan.json");
    my $r = Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
    die "$label: apply failed; see $dir\n" if !$r->ok && !( $tolerate && !$r->counts->{failed} && !$r->counts->{not_attempted} );
    say sprintf '%-34s %s; run %s', $label, $b, File::Spec->abs2rel( $dir, $runs );
    push @made, "$label: $b";
    return $r;
}
sub one ( $model, $domain, %o ) {
    my $ids = $odoo->model($model)->search( $domain, limit => 1, %o );
    return $ids->[0];
}
sub need ( $what, $id ) { defined $id or die "missing: $what\n"; return $id }
sub imp ( $label, $model, $key, $rows, %extra ) {
    return step( $label, 'core.import', model => $model, key => $key, records => $rows, on_match => 'overwrite', %extra );
}
sub rows (@r) { [@r] }

# --- company, chart, settings -----------------------------------------------------------
my $conf_yaml = "$keys_dir/$name-seed-configure.yaml";    # a plain file, no secrets
open my $cy, '>', $conf_yaml or die $!;
# pricelists: 16 has the setting product_pricelist_setting (basic or advanced); 18.0 has only group_product_pricelist (the feature on or off,
# its rules are the advanced ones) and no product_pricelist_setting (core.configure says "unknown settings field")
my $pricelists = $s18 ? 'group_product_pricelist: true' : 'product_pricelist_setting: advanced';
print {$cy} <<"YAML";
company:
  name: Corner Provisions Ltd
  country: GB
  currency: GBP
settings:
  group_stock_multi_locations: true
  group_stock_production_lot: true
  group_expiry_date_on_delivery_slip: true
  group_lot_on_delivery_slip: true
  group_uom: true
  group_product_variant: true
  group_sale_delivery_address: true
  $pricelists
  show_line_subtotals_tax_selection: tax_included
  account_use_credit_limit: true
  portal_allow_api_keys: true
YAML
close $cy;
step( 'company, currency, settings', 'core.configure', file => $conf_yaml );
unlink $conf_yaml;

# --- decimals: three on a quantity, a kilogram that rounds to a gram -------------------------
imp( 'precision of quantities', 'decimal.precision', ['name'], rows( { name => 'Product Unit of Measure', digits => 3 } ) );
imp( 'kg rounds to a gram', 'uom.uom', ['name'], rows( { name => 'kg', rounding => '0.001' } ) );

# --- taxes: the standard 20% sale tax is price-excluded; make its price-included twin -------------
# 16: l10n_uk loads the UK chart, which has this tax. 18.0: l10n_uk installs on a company whose country was not yet GB, so the chart the
# company holds is the generic one (company chart_template generic_coa, one sale tax "15%"), and core.configure loads a chart only when
# there is none. The seed makes the 20% tax itself, in the generic chart's tax group.
if ( $s18 && !one( 'account.tax', [ [ 'name', '=', 'Standard rate sales (20%)' ], [ 'type_tax_use', '=', 'sale' ] ] ) ) {
    my $any = need( 'a sale tax of the chart', one( 'account.tax', [ [ 'type_tax_use', '=', 'sale' ] ] ) );
    my $g   = $odoo->model('account.tax')->read_one( $any, ['tax_group_id'] )->{tax_group_id}[0];
    step( 'tax: 20% standard rate', 'core.make', model => 'account.tax', 'set.name' => 'Standard rate sales (20%)', 'set.type_tax_use' => 'sale',
        'set.amount_type' => 'percent', 'set.amount' => 20, 'set.tax_group_id' => $g );
}
my $excl = need( 'Standard rate sales (20%)', one( 'account.tax', [ [ 'name', '=', 'Standard rate sales (20%)' ], [ 'type_tax_use', '=', 'sale' ] ] ) );
my $grp  = $odoo->model('account.tax')->read_one( $excl, ['tax_group_id'] )->{tax_group_id}[0];
if ( !one( 'account.tax', [ [ 'name', '=', 'Standard rate sales (20%, VAT included)' ] ] ) ) {
    step( 'tax: 20% price-included', 'core.make', model => 'account.tax',
        'set.name' => 'Standard rate sales (20%, VAT included)', 'set.type_tax_use' => 'sale', 'set.amount_type' => 'percent',
        'set.amount' => 20, ( $s18 ? () : ( 'set.price_include' => 1 ) ), 'set.include_base_amount' => 0, 'set.tax_group_id' => $grp );
}
else { say sprintf '%-34s (exists)', 'tax: 20% price-included' }
my $incl = need( 'the price-included tax', one( 'account.tax', [ [ 'name', '=', 'Standard rate sales (20%, VAT included)' ] ] ) );
# 18.0: price_include is computed from price_include_override (and the company's account_price_include), and writing it changes nothing, so
# the twin is made included by the override (MAPPER-SPEC section 9)
step( 'tax: price-included by override', 'core.set', model => 'account.tax', id => $incl, 'set.price_include_override' => 'tax_included' )
    if $s18 && ( $odoo->model('account.tax')->read_one( $incl, ['price_include_override'] )->{price_include_override} // '' ) ne 'tax_included';

# the business customer's fiscal position swaps the included tax for the excluded one
if ( !one( 'account.fiscal.position', [ [ 'name', '=', 'Business (VAT shown separately)' ] ] ) ) {
    step( 'fiscal position: business', 'core.make', model => 'account.fiscal.position', 'set.name' => 'Business (VAT shown separately)',
        'lines.tax_ids' => [ { tax_src_id => $incl, tax_dest_id => $excl } ] );
}
else { say sprintf '%-34s (exists)', 'fiscal position: business' }
my $fpos = need( 'fiscal position', one( 'account.fiscal.position', [ [ 'name', '=', 'Business (VAT shown separately)' ] ] ) );

# --- the retail warehouse SHOP and six bins ----------------------------------------------
if ( !one( 'stock.warehouse', [ [ 'code', '=', 'SHOP' ] ] ) ) {
    imp( 'warehouse SHOP', 'stock.warehouse', ['code'], rows( { code => 'SHOP', name => 'Retail Shop' } ) );
}
else { say sprintf '%-34s (exists)', 'warehouse SHOP' }
my $wh   = need( 'warehouse SHOP', one( 'stock.warehouse', [ [ 'code', '=', 'SHOP' ] ] ) );
my $whr  = $odoo->model('stock.warehouse')->read_one( $wh, [ 'lot_stock_id', 'sequence' ] );
my $stockloc = $whr->{lot_stock_id}[0];
# the retail warehouse comes first, so an order's default warehouse is the shop's
my $old = one( 'stock.warehouse', [ [ 'code', '=', 'WH' ] ] );
step( 'SHOP first in sequence', 'core.set', model => 'stock.warehouse', id => $wh, 'set.sequence' => 1 ) if $whr->{sequence} != 1;
step( 'WH after SHOP', 'core.set', model => 'stock.warehouse', id => $old, 'set.sequence' => 20 ) if $old && $odoo->model('stock.warehouse')->read_one( $old, ['sequence'] )->{sequence} != 20;
my $webwh = $odoo->model('website')->read_one( one( 'website', [] ), ['warehouse_id'] )->{warehouse_id};
if ( !$webwh || $webwh->[0] != $wh ) {
    # the website's warehouse is a setting; website_sale_stock reads availability for it
    my $wy = "$keys_dir/$name-seed-website.yaml";
    open my $wf, '>', $wy or die $!;
    print {$wf} "settings:\n  website_warehouse_id: $wh\n";
    close $wf;
    step( 'website sells from SHOP', 'core.configure', file => $wy );
    unlink $wy;
}
my @bins = qw(A1 A2 B1 B2 C1 C2);
imp( 'bins under SHOP/Stock', 'stock.location', [ 'name', 'location_id' ],
    rows( map { { name => $_, location_id => $stockloc, usage => 'internal' } } @bins ), lookup => { location_id => 'id' } );
my %bin = map { $_ => need( "bin $_", one( 'stock.location', [ [ 'name', '=', $_ ], [ 'location_id', '=', $stockloc ] ] ) ) } @bins;

# first expiry first out: Odoo reserves by in_date (FIFO) until the location or the category names another removal strategy
my $fefo = need( 'FEFO removal strategy (product_expiry)', one( 'product.removal', [ [ 'method', '=', 'fefo' ] ] ) );
my $cur  = $odoo->model('stock.location')->read_one( $stockloc, ['removal_strategy_id'] )->{removal_strategy_id};
step( 'SHOP/Stock reserves FEFO', 'core.set', model => 'stock.location', id => $stockloc, 'set.removal_strategy_id' => $fefo ) if !$cur || $cur->[0] != $fefo;

# --- attributes (two) for the variant product ------------------------------------------------
imp( 'attributes', 'product.attribute', ['name'], rows( { name => 'Size', create_variant => 'always' }, { name => 'Colour', create_variant => 'always' } ) );
imp( 'attribute values', 'product.attribute.value', [ 'attribute_id', 'name' ],
    rows( ( map { { attribute_id => 'Size', name => $_ } } qw(S M L) ), ( map { { attribute_id => 'Colour', name => $_ } } qw(Natural Black) ) ) );

# --- products --------------------------------------------------------------------------------
my $p = sub ($c) { "$stamp-$c" };
# 18.0 has no detailed_type: stocked goods are type consu with is_storable (MAPPER-SPEC section 9).
# out of stock cannot be ordered (the owner's ruling): allow_out_of_stock_order is off on the shop's goods
my %base = ( ( $s18 ? ( type => 'consu', is_storable => $T ) : ( detailed_type => 'product' ) ), sale_ok => $T, website_published => $T, allow_out_of_stock_order => $F, taxes_id => ['Standard rate sales (20%, VAT included)'] );
my @prod = (
    { default_code => $p->('ALM-KG'), name => 'Almonds, whole (per kg)',   list_price => '14.40', uom_id => 'kg', uom_po_id => 'kg', tracking => 'lot', use_expiration_date => $T, expiration_time => 240, use_time => 180, removal_time => 60, alert_time => 30, weight => '1', available_threshold => 5, show_availability => $T },
    { default_code => $p->('CSH-KG'), name => 'Cashews, raw (per kg)',     list_price => '16.80', uom_id => 'kg', uom_po_id => 'kg', tracking => 'lot', use_expiration_date => $T, expiration_time => 240, use_time => 180, removal_time => 60, alert_time => 30, weight => '1', available_threshold => 5, show_availability => $T },
    { default_code => $p->('RCE-KG'), name => 'Basmati rice (per kg)',     list_price => '4.80',  uom_id => 'kg', uom_po_id => 'kg', tracking => 'lot', use_expiration_date => $T, expiration_time => 540, use_time => 400, removal_time => 90, alert_time => 30, weight => '1', available_threshold => 20, show_availability => $T },
    { default_code => $p->('SAF-KG'), name => 'Saffron threads (per kg)',  list_price => '3200.00', uom_id => 'kg', uom_po_id => 'kg', tracking => 'lot', use_expiration_date => $T, expiration_time => 720, use_time => 600, removal_time => 120, alert_time => 60, weight => '1', available_threshold => 1, show_availability => $T },
    { default_code => $p->('TEA-U'),  name => 'Loose leaf tea, 250 g tin', list_price => '6.50',  uom_id => 'Units', uom_po_id => 'Units', tracking => 'lot', use_expiration_date => $T, expiration_time => 365, use_time => 300, removal_time => 60, alert_time => 30, weight => '0.3', available_threshold => 10, show_availability => $T },
    { default_code => $p->('INF-U'),  name => 'Tea infuser',               list_price => '3.60',  uom_id => 'Units', uom_po_id => 'Units', tracking => 'none', weight => '0.05', available_threshold => 10, show_availability => $T },
    { default_code => $p->('GRN-U'),  name => 'Spice grinder',             list_price => '12.00', uom_id => 'Units', uom_po_id => 'Units', tracking => 'none', weight => '0.6', available_threshold => 5, show_availability => $T },
);
imp( 'products', 'product.template', ['default_code'], [ map { { %base, %$_ } } @prod ], lookup => { uom_id => 'name', uom_po_id => 'name', taxes_id => 'name' } );
# a template with variants has no default_code of its own, so the tote bag is keyed by name
imp( 'tote bag', 'product.template', ['name'],
    [ { %base, name => 'Cotton tote bag', list_price => '8.00', uom_id => 'Units', uom_po_id => 'Units', tracking => 'none', weight => '0.2', available_threshold => 5, show_availability => $T } ],
    lookup => { uom_id => 'name', uom_po_id => 'name', taxes_id => 'name' } );
my %tmpl = map { $_->{default_code} => need( $_->{default_code}, one( 'product.template', [ [ 'default_code', '=', $_->{default_code} ] ] ) ) } @prod;
$tmpl{ $p->('TOT') } = need( 'tote bag', one( 'product.template', [ [ 'name', '=', 'Cotton tote bag' ] ] ) );
# tote bag variants: two attributes, six variants
imp( 'tote bag attribute lines', 'product.template.attribute.line', [ 'product_tmpl_id', 'attribute_id' ],
    rows( { product_tmpl_id => $tmpl{ $p->('TOT') }, attribute_id => 'Size', value_ids => 'S;M;L' }, { product_tmpl_id => $tmpl{ $p->('TOT') }, attribute_id => 'Colour', value_ids => 'Natural;Black' } ),
    lookup => { product_tmpl_id => 'id' } );
# alternatives (templates) and accessories (variants)
my %var = map { $_->{default_code} => $_->{id} } @{ $odoo->model('product.product')->search_read( [ [ 'default_code', 'in', [ map { $_->{default_code} } @prod ] ] ], [ 'default_code' ] ) };
imp( 'alternatives and accessories', 'product.template', ['default_code'],
    rows(
        { default_code => $p->('ALM-KG'), alternative_product_ids => $p->('CSH-KG'), accessory_product_ids => $p->('GRN-U') },
        { default_code => $p->('CSH-KG'), alternative_product_ids => $p->('ALM-KG') },
        { default_code => $p->('TEA-U'),  accessory_product_ids => $p->('INF-U') },
    ),
    lookup => { alternative_product_ids => 'default_code', accessory_product_ids => 'default_code' } );
my %pid = map { $_->{default_code} => $_->{id} } @{ $odoo->model('product.product')->search_read( [ [ 'default_code', 'in', [ map { $_->{default_code} } @prod ] ] ], ['default_code'] ) };

# the good level of availability is the reorder rule's maximum for the shop's warehouse (a manual rule: no purchase is made from it)
my $stockloc0 = need( 'SHOP/Stock', one( 'stock.location', [ [ 'complete_name', '=', 'SHOP/Stock' ] ] ) );
my %rule = ( 'ALM-KG' => [ 10, 40 ], 'CSH-KG' => [ 5, 20 ], 'RCE-KG' => [ 20, 60 ], 'SAF-KG' => [ 1, 3 ], 'TEA-U' => [ 10, 30 ], 'INF-U' => [ 10, 40 ], 'GRN-U' => [ 5, 20 ] );
for my $c ( sort keys %rule ) {
    my $pv = $pid{ $p->($c) } // next;
    next if one( 'stock.warehouse.orderpoint', [ [ 'product_id', '=', $pv ], [ 'warehouse_id', '=', $wh ] ] );
    step( "reorder rule $c", 'core.make', model => 'stock.warehouse.orderpoint', 'set.product_id' => $pv, 'set.warehouse_id' => $wh, 'set.location_id' => $stockloc0,
        'set.product_min_qty' => $rule{$c}[0], 'set.product_max_qty' => $rule{$c}[1], 'set.trigger' => 'manual' );
}
# a ribbon for a per-product message (the owner: ribbons carry them)
# 18.0: a ribbon's text is its name (16: html); the same four ribbons ship with website_sale, "New!" among them
my $newrib = one( 'product.ribbon', [ [ $s18 ? 'name' : 'html', '=', 'New!' ] ] );
step( 'ribbon on the spice grinder', 'core.set', model => 'product.template', id => $tmpl{ $p->('GRN-U') }, 'set.website_ribbon_id' => $newrib )
    if $newrib && ( ( $odoo->model('product.template')->read_one( $tmpl{ $p->('GRN-U') }, ['website_ribbon_id'] )->{website_ribbon_id} // [0] )->[0] // 0 ) != $newrib;

# --- lots, then stock on hand across bins -------------------------------------------------------
my @lots = (
    [ 'ALM-KG', 'AL-A', '2027-03-01' ], [ 'ALM-KG', 'AL-B', '2027-01-15' ], [ 'CSH-KG', 'CS-A', '2027-02-10' ], [ 'RCE-KG', 'RC-A', '2027-06-30' ],
    [ 'SAF-KG', 'SF-A', '2027-02-01' ], [ 'TEA-U', 'TE-A', '2027-09-01' ], [ 'TEA-U', 'TE-B', '2027-04-01' ],
);
imp( 'lots with expiry dates', 'stock.lot', [ 'name', 'product_id' ],
    [ map { { name => "$stamp-$_->[1]", product_id => $pid{ $p->( $_->[0] ) }, expiration_date => "$_->[2] 12:00:00", company_id => 1 } } @lots ], lookup => { product_id => 'id', company_id => 'id' } );
my %lot = map { $_->[1] => need( "lot $_->[1]", one( 'stock.lot', [ [ 'name', '=', "$stamp-$_->[1]" ] ] ) ) } @lots;
# (product code, lot or '', bin, quantity); the rice is one lot split over two bins, the saffron is nearly gone
my @stock = (
    [ 'ALM-KG', 'AL-A', 'A1', '25.500' ], [ 'ALM-KG', 'AL-B', 'A2', '12.250' ], [ 'CSH-KG', 'CS-A', 'A1', '8.750' ],
    [ 'RCE-KG', 'RC-A', 'B1', '40.000' ], [ 'RCE-KG', 'RC-A', 'B2', '15.125' ], [ 'SAF-KG', 'SF-A', 'C1', '0.250' ],
    [ 'TEA-U', 'TE-A', 'C2', '30' ], [ 'TEA-U', 'TE-B', 'C1', '10' ], [ 'INF-U', '', 'C2', '50' ], [ 'GRN-U', '', 'B2', '15' ],
);
my $tv = $odoo->model('product.product')->search_read( [ [ 'product_tmpl_id', '=', $tmpl{ $p->('TOT') } ] ], [ 'id', 'display_name' ], order => 'id' );
push @stock, map { [ "VARIANT:$_->{id}", '', 'C2', '20' ] } @$tv;
# weight lives on the variant: a template's weight written before its variants exist reaches none of them
for my $v (@$tv) {
    my $w = $odoo->model('product.product')->read_one( $v->{id}, ['weight'] )->{weight};
    step( "weight of variant $v->{id}", 'core.set', model => 'product.product', id => $v->{id}, 'set.weight' => '0.2' ) if $w != 0.2;
}

my $have = $odoo->model('stock.quant')->search_read( [ [ 'location_id', 'child_of', $stockloc ] ], [ 'product_id', 'lot_id', 'location_id', 'quantity' ] );
my %onhand = map { ( $_->{product_id}[0] . '|' . ( $_->{lot_id} ? $_->{lot_id}[0] : '' ) . '|' . $_->{location_id}[0] ) => 1 } @$have;
for my $s (@stock) {
    my ( $code, $lt, $b, $q ) = @$s;
    my $pidv = $code =~ /^VARIANT:(\d+)/ ? $1 : $pid{ $p->($code) };
    my $key = join '|', $pidv, ( $lt ? $lot{$lt} : '' ), $bin{$b};
    next if $onhand{$key};
    # OOM has no receipt or inventory-adjustment operation: the quant is made with its quantity, as t/94 does (no stock move, no valuation)
    step( "stock $code $lt $b $q", 'core.make', model => 'stock.quant', 'set.product_id' => $pidv, 'set.location_id' => $bin{$b},
        ( $lt ? ( 'set.lot_id' => $lot{$lt} ) : () ), 'set.quantity' => $q,
        tolerate_invariant => 1 );    # stock arriving changes the lot totals: the stock.quant invariant says so, and it is right
}

# --- pricelists (advanced pricelists are on) ------------------------------------------------------
imp( 'pricelists', 'product.pricelist', ['name'], rows( { name => 'Consumer (GBP)', currency_id => 'GBP', selectable => $T }, { name => 'Business (GBP)', currency_id => 'GBP', selectable => $T } ),
    lookup => { currency_id => 'name' } );
# 18.0: the public pricelist is "Default" (16: "Public Pricelist (GBP)") and it keeps the currency it was made with, USD, when the company's
# currency is set to GBP afterwards; the visitor is priced under it, so it is made GBP (MAPPER-SPEC section 9)
if ($s18) {
    my $gbp = need( 'GBP', one( 'res.currency', [ [ 'name', '=', 'GBP' ] ], context => { active_test => $F } ) );
    my $def = need( 'the default pricelist', one( 'product.pricelist', [ [ 'name', '=', 'Default' ] ] ) );
    step( 'public pricelist in GBP', 'core.set', model => 'product.pricelist', id => $def, 'set.currency_id' => $gbp )
        if ( $odoo->model('product.pricelist')->read_one( $def, ['currency_id'] )->{currency_id}[0] // 0 ) != $gbp;
}
my $plc = need( 'consumer pricelist', one( 'product.pricelist', [ [ 'name', '=', 'Consumer (GBP)' ] ] ) );
my $plb = need( 'business pricelist', one( 'product.pricelist', [ [ 'name', '=', 'Business (GBP)' ] ] ) );
# a rule has no natural key (min_quantity is a float): one per pricelist, product and minimum quantity, looked up before it is made
my @items = (
    [ $plc, 'TEA-U', 0,  compute_price => 'fixed',      fixed_price   => '5.90' ],
    [ $plb, 'ALM-KG', 1, compute_price => 'percentage', percent_price => 10 ],
    [ $plb, 'RCE-KG', 10, compute_price => 'percentage', percent_price => 20 ],
);
for my $it (@items) {
    my ( $pl, $code, $minq, %v ) = @$it;
    if ( one( 'product.pricelist.item', [ [ 'pricelist_id', '=', $pl ], [ 'product_tmpl_id', '=', $tmpl{ $p->($code) } ], [ 'min_quantity', '=', $minq ] ] ) ) { say sprintf '%-34s (exists)', "rule $code"; next }
    step( "pricelist rule $code", 'core.make', model => 'product.pricelist.item', 'set.pricelist_id' => $pl, 'set.applied_on' => '1_product',
        'set.product_tmpl_id' => $tmpl{ $p->($code) }, 'set.min_quantity' => $minq, map { ( "set.$_" => $v{$_} ) } sort keys %v );
}

# --- delivery methods ----------------------------------------------------------------------------
my $dprod = one( 'product.product', [ [ 'default_code', '=', 'Delivery_007' ] ] ) // one( 'product.product', [ [ 'type', '=', 'service' ], [ 'name', 'ilike', 'delivery' ] ] );
if ( !one( 'delivery.carrier', [ [ 'name', '=', 'Standard courier' ] ] ) ) {
    step( 'delivery: fixed price', 'core.make', model => 'delivery.carrier', 'set.name' => 'Standard courier', 'set.delivery_type' => 'fixed',
        'set.fixed_price' => '4.95', 'set.product_id' => $dprod, 'set.website_published' => 1 );
}
if ( !one( 'delivery.carrier', [ [ 'name', '=', 'Parcel by weight' ] ] ) ) {
    step( 'delivery: by weight', 'core.make', model => 'delivery.carrier', 'set.name' => 'Parcel by weight', 'set.delivery_type' => 'base_on_rule',
        'set.product_id' => $dprod, 'set.website_published' => 1,
        'lines.price_rule_ids' => [
            { variable => 'weight', operator => '<=', max_value => 2,  list_base_price => '3.95', variable_factor => 'weight' },
            { variable => 'weight', operator => '<=', max_value => 10, list_base_price => '5.95', variable_factor => 'weight' },
            { variable => 'weight', operator => '>',  max_value => 10, list_base_price => '5.95', list_price => '0.40', variable_factor => 'weight' },
        ] );
}

# --- customers: a consumer and a business, each with addresses and a portal login --------------------
my $mail = lc($stamp);
my $uk = 'GB';
imp( 'customers', 'res.partner', ['ref'],
    rows(
        { ref => "$stamp-C001", name => 'Alice Consumer', email => "alice.$mail\@consumer.example", phone => '01632 960001', street => '1 Orchard Row', city => 'Bath', zip => 'BA1 1AA', country_id => $uk },
        { ref => "$stamp-B001", name => 'Bramble Bakery Ltd', is_company => $T, email => "orders.$mail\@bramble.example", street => '12 Mill Lane', city => 'Bristol', zip => 'BS1 2AB', country_id => $uk,
          credit_limit => 1500, use_partner_credit_limit => $T },
    ),
    lookup => { country_id => 'code' } );
my $alice = need( 'consumer', one( 'res.partner', [ [ 'ref', '=', "$stamp-C001" ] ] ) );
my $bram  = need( 'business', one( 'res.partner', [ [ 'ref', '=', "$stamp-B001" ] ] ) );
imp( 'contact and addresses', 'res.partner', ['ref'],
    rows(
        { ref => "$stamp-C001-INV", name => 'Alice Consumer (invoice)',  type => 'invoice',  parent_id => $alice, street => '1 Orchard Row', city => 'Bath', zip => 'BA1 1AA', country_id => $uk },
        { ref => "$stamp-C001-DEL", name => 'Alice Consumer (deliver)',  type => 'delivery', parent_id => $alice, street => '7 Hill View', city => 'Bath', zip => 'BA2 4CD', country_id => $uk },
        { ref => "$stamp-B001-INV", name => 'Bramble Bakery (accounts)', type => 'invoice',  parent_id => $bram, street => '12 Mill Lane', city => 'Bristol', zip => 'BS1 2AB', country_id => $uk, email => "accounts.$mail\@bramble.example" },
        { ref => "$stamp-B001-DEL", name => 'Bramble Bakery (goods in)', type => 'delivery', parent_id => $bram, street => 'Unit 4 Trade Park', city => 'Bristol', zip => 'BS3 9EF', country_id => $uk },
        { ref => "$stamp-B001-BEN", name => 'Ben Baker', type => 'contact', parent_id => $bram, email => "ben.$mail\@bramble.example" },
    ),
    lookup => { country_id => 'code', parent_id => 'id' } );
# the operator's choices per customer: pricelist, fiscal position (properties, company-dependent)
step( 'consumer pricelist', 'core.set', model => 'res.partner', id => $alice, 'set.property_product_pricelist' => $plc )
    if ( $odoo->model('res.partner')->read_one( $alice, ['property_product_pricelist'] )->{property_product_pricelist}[0] // 0 ) != $plc;
my $bb = $odoo->model('res.partner')->read_one( $bram, [ 'property_product_pricelist', 'property_account_position_id' ] );
step( 'business pricelist and fiscal position', 'core.set', model => 'res.partner', id => $bram, 'set.property_product_pricelist' => $plb, 'set.property_account_position_id' => $fpos )
    if ( $bb->{property_product_pricelist}[0] // 0 ) != $plb || ( $bb->{property_account_position_id} ? $bb->{property_account_position_id}[0] : 0 ) != $fpos;

# portal users: Odoo's portal wizard, then a password from a 0600 file, then a config for each
sub spew ( $path, $text ) {
    open my $fh, '>', $path or die "cannot write $path: $!";
    chmod 0600, $path;
    print {$fh} $text;
    close $fh;
}
sub rand_pw () {
    open my $fh, '<', '/dev/urandom' or die $!;
    read $fh, my $raw, 18;
    close $fh;
    return 'Sp-' . unpack( 'H*', $raw );
}
# the visitor: a portal login for the anonymous visitor, whose partner carries the public pricelist  (an operation that acts for a person refuses the service login as the person)
imp( 'visitor', 'res.partner', ['ref'], rows( { ref => "$stamp-V001", name => 'Shop Visitor', email => "visitor.$mail\@shop.example", country_id => $uk } ), lookup => { country_id => 'code' } );
my %portal = ( consumer => [ "alice.$mail\@consumer.example", "$stamp-C001" ], business => [ "ben.$mail\@bramble.example", "$stamp-B001-BEN" ], visitor => [ "visitor.$mail\@shop.example", "$stamp-V001" ] );
for my $role ( sort keys %portal ) {
    my ( $login, $ref ) = @{ $portal{$role} };
    my $pw = "$keys_dir/ops-$name-$role-pw.conf";
    my $cf = "$keys_dir/ops-$name-$role.conf";
    spew( $pw, rand_pw() . "\n" ) if !-e $pw;
    my $uid = one( 'res.users', [ [ 'login', '=', $login ] ] );
    step( "portal user $role", 'core.user', records => [ { action => 'create', login => $login, kind => 'portal', partner => "ref=$ref" } ] ) if !$uid;
    step( "portal password $role", 'core.user', records => [ { action => 'password', login => $login, password_file => $pw } ] );
    my @copy = map { defined $cfg->get($_) ? "$_ = " . $cfg->get($_) : () } qw(url db ssl_ca_file runs_dir);
    spew( $cf, join( "\n", @copy, "name = $name-$role", 'allow_writes = 1', "login = $login", 'credential = password', "password_file = $pw", 'approval = none' ) . "\n" );
}
# --- payments on 18.0: the provider and the right to read it (docs/specs/pay-48.md S-6) --------------------------------------------------
# What OOM's own shop18 has so that pay.record can run, made as Odoo's administrator through the ORM (setup of this instance, like the rest
# of the seed; OOM itself never makes any of it at call time, and a site's operator makes the same in their Odoo: packs/pay/README.md).
# Each step looks first and writes only what differs, so a second run changes nothing. Nothing calls Stripe: the keys are placeholders that
# say so, and the provider only has to be not disabled for Odoo to post a payment from a transaction.
if ($s18) {
    my $W = sub ($what) { say sprintf '%-34s %s', 'payments', $what };
    # 1. the group "OOM: read payment providers": Odoo gives payment.provider to Settings alone (only base.group_system has an access row), so
    #    the service login gets a group of its own with one read-only access row on the model
    my $gname = 'OOM: read payment providers';
    my $gid = one( 'res.groups', [ [ 'name', '=', $gname ] ] );
    if ( !$gid ) { $gid = $odoo->model('res.groups')->create( { name => $gname, comment => 'pay-48: read payment.provider, nothing else' } ); $W->("made the group $gname") }
    my $pm = need( 'the model payment.provider', one( 'ir.model', [ [ 'model', '=', 'payment.provider' ] ] ) );
    my $aname = 'access_payment_provider_oom_read';
    if ( !one( 'ir.model.access', [ [ 'name', '=', $aname ], [ 'group_id', '=', $gid ] ] ) ) {
        $odoo->model('ir.model.access')->create( { name => $aname, model_id => $pm, group_id => $gid, perm_read => $T, perm_write => $F, perm_create => $F, perm_unlink => $F } );
        $W->('made the access row: read on payment.provider, no write, create or unlink');
    }
    # 2. the service login joins the group (its login is the one the service config names; nothing else is added to it)
    my $svc_conf = "$keys_dir/ops-$name-service.conf";
    if ( -r $svc_conf ) {
        my $login = Odoo::Ops::Config->load($svc_conf)->get('login');
        my ($u) = @{ $odoo->model('res.users')->search_read( [ [ 'login', '=', $login ] ], ['groups_id'] ) };
        if ( !$u ) { $W->("the service login $login is not on this instance: not added to the group") }
        elsif ( !grep { $_ == $gid } @{ $u->{groups_id} } ) { $odoo->model('res.users')->write( [ $u->{id} ], { groups_id => [ [ 4, $gid ] ] } ); $W->("added $login to the group") }
    }
    else { $W->("no $svc_conf: the service login is not added to the group") }
    # 3. the Stripe provider in test mode, with placeholder keys, the bank journal and so the inbound method line that names it. Odoo enables
    #    the default payment methods itself when the state leaves disabled, and makes the method line when the journal is set.
    my $pid = need( 'the Stripe provider (payment_stripe)', one( 'payment.provider', [ [ 'code', '=', 'stripe' ] ] ) );
    my %want = ( state => 'test', stripe_publishable_key => 'pk_test_PLACEHOLDER_oom_seed_not_a_stripe_key', stripe_secret_key => 'sk_test_PLACEHOLDER_oom_seed_not_a_stripe_key',
        stripe_webhook_secret => 'whsec_PLACEHOLDER_oom_seed_not_a_stripe_key' );
    my $have = $odoo->model('payment.provider')->read_one( $pid, [ keys %want, 'journal_id' ] );
    my %diff = map { $_ => $want{$_} } grep { ( $have->{$_} // '' ) ne $want{$_} } sort keys %want;
    if (%diff) { $odoo->model('payment.provider')->write( [$pid], \%diff ); $W->( 'Stripe provider set: ' . join( ', ', map { $_ eq 'state' ? "state $want{state}" : "$_ (placeholder)" } sort keys %diff ) ) }
    my $bank = need( 'a bank journal', one( 'account.journal', [ [ 'type', '=', 'bank' ] ], order => 'sequence, id' ) );
    my $pj = $odoo->model('payment.provider')->read_one( $pid, ['journal_id'] )->{journal_id};
    if ( !$pj || $pj->[0] != $bank ) { $odoo->model('payment.provider')->write( [$pid], { journal_id => $bank } ); $W->("Stripe's journal set to journal $bank") }
    need( "an inbound payment method line naming the Stripe provider (the journal's)",
        one( 'account.payment.method.line', [ [ 'payment_provider_id', '=', $pid ], [ 'payment_type', '=', 'inbound' ], [ 'journal_id', '=', $bank ] ] ) );
    # 4. Odoo's post-processing cron: Odoo switches it on while a provider is not disabled; the seed makes sure it is (never run by OOM)
    my $cron = need( 'the post-processing cron', one( 'ir.cron', [ [ 'cron_name', '=', 'Payment: Post-process transactions' ] ], context => { active_test => $F } ) );
    if ( !$odoo->model('ir.cron')->read_one( $cron, ['active'] )->{active} ) { $odoo->model('ir.cron')->write( [$cron], { active => $T } ); $W->('switched on the post-processing cron') }
    $W->('payments in place: group, provider (test), journal, method line, cron');
}

say 'seed complete: ', scalar(@made), ' steps made changes';
