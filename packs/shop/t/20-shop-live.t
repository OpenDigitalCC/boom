use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();

# The shop pack (packs/shop, docs/specs/shop-2.md) live on shop16 (Odoo 16): the seeded consumer and business customers, the
# visitor login and the shop service login, through the library as oomd would run them (each person's own credential, the service
# credential from act_as_conf). Under a fresh stamp it makes stocked products and a reorder rule, brings stock to known figures
# with stock.adjust, and proves: the bands against the levels read by hand; the price the pack shows equal to the order line's
# price for both customers (and across a quantity break); a full basket through to confirm for each customer (the consumer
# confirms; the business customer's order is short after a competing order takes the stock and is cancelled); the refusals; what
# no other customer can do; the audit naming the person with via. The orders and products it made are cancelled and archived
# at the end (Odoo does not delete a stocked product or an order with moves); the seed is left as it was.
#
#   ODOO_OOM_LIVE_SHOP=1 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_SHOP_DIR=<dir with ops-shop16-consumer.conf,
#   ops-shop16-business.conf, ops-shop16-visitor.conf and ops-shop16-service.conf> prove -l packs/shop/t/20-shop-live.t
#
# Run from the repository root. FACT lines are what the run saw.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }
$ENV{OOM_STRICT_CALLS} = 1;    # an apply makes only the calls its change declared

plan skip_all => 'set ODOO_OOM_LIVE_SHOP=1 to run the shop pack live test' if ( $ENV{ODOO_OOM_LIVE_SHOP} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
# the instance: shop16 (Odoo 16) by default, shop18 (Odoo 18.0) with ODOO_OOM_SHOP_NAME=shop18; its role configs are ops-<name>-<role>.conf
my $name = $ENV{ODOO_OOM_SHOP_NAME} // 'shop16';
plan skip_all => "set ODOO_OOM_OPS_CONF to the administrator ops config of $name" if !-r $conf_path;
my $shopdir = $ENV{ODOO_OOM_SHOP_DIR} // '';
plan skip_all => "set ODOO_OOM_SHOP_DIR to the directory holding the $name role configs" if !-r "$shopdir/ops-$name-service.conf" || !-r "$shopdir/ops-$name-consumer.conf" || !-r "$shopdir/ops-$name-business.conf";

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

my $T = JSON::PP::true;
my $F = JSON::PP::false;
my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $tmp = tempdir( 'shop2-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
mkdir "$tmp/runs-$_" for qw(admin consumer business visitor);
my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );

sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub odoo_for_login ( $site, $cfg, $login, $pw ) {
    return Odoo::Client->new( url => $site, db => $cfg->get('db'), login => $login, password => $pw, ( defined $cfg->get('ssl_ca_file') ? ( ssl_ca_file => $cfg->get('ssl_ca_file') ) : () ), transport => 'jsonrpc' );
}
sub odoo_for ($cfg) {
    my %o = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file);
    return Odoo::Client->new( %o, api_key_file => $cfg->get('api_key_file'), transport => 'jsonrpc' ) if defined $cfg->get('api_key_file');
    my $pw = slurp( $cfg->get('password_file') );
    chomp $pw;
    return Odoo::Client->new( %o, password => $pw, transport => 'jsonrpc' );
}
my $odoo   = odoo_for($admin);
my $series = $odoo->server_series;
plan skip_all => "the shop pack is proved on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
# what differs on 18.0 (MAPPER-SPEC section 9): a stocked product is type consu with is_storable, free_qty is narrowed by the context
# warehouse_id, a ribbon's text is its name, and a reserved move line holds quantity
my $s18 = $series == 18;
my $WHKEY = $s18 ? 'warehouse_id' : 'warehouse';
my $MLQTY = $s18 ? 'quantity' : 'reserved_qty';
ok( $odoo->uid, "signed in on Odoo $series" );
my $stamp = 'SH2' . substr( time, -6 );
diag "stamp $stamp, tmp $tmp";

# ---- a person's context: their own credential, the service credential from act_as_conf --------------------------------------------
my $audit = "$tmp/audit.jsonl";
my %conf = map { $_ => "$shopdir/ops-$name-$_.conf" } qw(consumer business visitor service);
my %pw;
for my $role (qw(consumer business visitor)) { next if !-r $conf{$role}; my $c = Odoo::Ops::Config->load( $conf{$role} ); $pw{$role} = slurp( $c->get('password_file') ); chomp $pw{$role} }
my $svc = Odoo::Ops::Config->load( $conf{service} );
my $svc_pw = slurp( $svc->get('password_file') );
chomp $svc_pw;
my $cfg_shared;    # one config for every person: the credential is each person's own, so a plan's instance is one
sub cfg_for ( $role, %o ) {
    my $c = Odoo::Ops::Config->load( $conf{$role} );
    return Odoo::Ops::Config->new( ( map { $_ => $c->get($_) } grep { defined $c->get($_) } qw(url db login credential password_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-$role", allow_writes => 1, approval => 'none', actor => "live-shop2:$role", cache => 0,
        act_as_conf => $conf{service}, service_only_allow => 'shop.abandoned, shop.guest_match, shop.confirm_paid', audit_log => $audit, audit_level => 'transaction', %o );
}
sub ctx_as ( $role, %o ) {
    Odoo::Ops::Trail->reset;
    my $c = Odoo::Ops::Config->load( $conf{$role} );
    return Odoo::Ops::Context->new( config => ( $o{shared} ? ( $cfg_shared //= cfg_for('consumer') ) : cfg_for($role) ), credential => { login => $c->get('login'), password => $pw{$role} } );
}
sub run_as ( $role, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_as($role), params => \%p )->run }
my $n = 0;
sub apply_as ( $role, $plan, %o ) {
    my $ctx = ctx_as( $role, %o );
    my $dir = sprintf '%s/runs-%s/run%03d', $tmp, $role, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => "live-shop2:$role" );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir );
}
sub go_as ( $role, $op, %p ) { my $plan = run_as( $role, $op, %p ); my ($res) = apply_as( $role, $plan ); return ( $plan, $res ) }

# ---- the administrator's context, for the world and the ground truth -------------------------------------------------------------
sub actx () { Odoo::Ops::Trail->reset; Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( ( map { $_ => $admin->get($_) } grep { defined $admin->get($_) } qw(url db login credential password_file api_key_file transport ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-admin", allow_writes => 1, approval => 'none', actor => 'live-shop2', cache => 0 ) ) }
sub admin_go ( $op, %p ) {
    my $ctx = actx();
    my $plan = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    my $dir = sprintf '%s/runs-admin/run%03d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'live-shop2' );
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}

my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [ [ 'code', '=', 'SHOP' ] ], [ 'name', 'lot_stock_id' ] ) };
plan skip_all => 'the SHOP warehouse (scripts/shop16-seed.pl) is not on this instance' if !$wh;
my $stock_name = $odoo->model('stock.location')->read_one( $wh->{lot_stock_id}[0], ['complete_name'] )->{complete_name};
my ($vat_in) = @{ $odoo->model('account.tax')->search( [ [ 'name', 'like', 'Standard rate sales (20%, VAT included)' ] ], limit => 1 ) };
my %seed = map { $_->{default_code} => $_ } @{ $odoo->model('product.product')->search_read( [ [ 'default_code', 'in', [qw(SHP-ALM-KG SHP-TEA-U SHP-RCE-KG)] ] ], [ 'default_code', 'product_tmpl_id' ] ) };
ok( 3 == keys %seed, 'the seeded almonds, tea and rice are there' );
my %who;
for my $role (qw(consumer business)) {
    my $c = Odoo::Ops::Config->load( $conf{$role} );
    my ($u) = @{ $odoo->model('res.users')->search_read( [ [ 'login', '=', $c->get('login') ] ], [ 'partner_id' ] ) };
    $who{$role} = { login => $c->get('login'), partner => $u->{partner_id}[0], uid => $u->{id} };
}
my $svc_uid = $odoo->model('res.users')->search( [ [ 'login', '=', $svc->get('login') ] ] )->[0];

# ---- the world: stocked products, a reorder rule, known stock ---------------------------------------------------------------------
my %prod;
for my $k (qw(P1 P2 P3 P4)) {
    my $code = "$stamp-$k";
    my $tid = $odoo->model('product.template')->create( { name => "$stamp $k goods", default_code => $code, list_price => 10, ( $s18 ? ( type => 'consu', is_storable => $T ) : ( detailed_type => 'product' ) ), sale_ok => $T, is_published => $T,
        available_threshold => 5, show_availability => $T, allow_out_of_stock_order => $F, taxes_id => [ [ 6, 0, [$vat_in] ] ] } );
    my ($vid) = @{ $odoo->model('product.product')->search( [ [ 'product_tmpl_id', '=', $tid ] ] ) };
    $prod{$k} = { code => $code, tmpl => $tid, var => $vid };
}
$odoo->model('stock.warehouse.orderpoint')->create( { product_id => $_->{var}, warehouse_id => $wh->{id}, location_id => $wh->{lot_stock_id}[0], product_min_qty => 5, product_max_qty => 30, trigger => 'manual' } ) for @prod{qw(P1 P2)};
$odoo->model('product.template')->write( [ $prod{P4}{tmpl} ], { is_published => $F } );    # no longer for sale on the site
sub set_stock ( $k, $q ) {
    my $r = admin_go( 'stock.adjust', reason => "$stamp $k to $q", rows => [ { product => $prod{$k}{code}, location => $stock_name, quantity => "$q" } ] );
    die "stock.adjust failed: " . JSON::PP->new->canonical->encode( $r->to_hash ) if !$r->ok;
}
sub free_of ($vid) { $odoo->model('product.product')->read( [$vid], ['free_qty'], context => { $WHKEY => $wh->{id} } )->[0]{free_qty} }
set_stock( $_->[0], $_->[1] ) for ( [ P1 => 40 ], [ P2 => 12 ], [ P4 => 7 ] );
is( free_of( $prod{P1}{var} ), 40, 'a known stock: P1 holds 40 in the shop warehouse' );
is( free_of( $prod{P3}{var} ), 0, '... P3 holds none' );

# ---- the bands, against the levels read by hand -----------------------------------------------------------------------------------
sub by_hand ($k) {
    my $vid = $prod{$k}{var};
    my $free = free_of($vid);
    my $low  = $odoo->model('product.template')->read_one( $prod{$k}{tmpl}, ['available_threshold'] )->{available_threshold};
    my ($max) = map { $_->{product_max_qty} } @{ $odoo->model('stock.warehouse.orderpoint')->search_read( [ [ 'product_id', '=', $vid ], [ 'warehouse_id', '=', $wh->{id} ] ], ['product_max_qty'] ) };
    return $free <= 0 ? 'none' : $free <= $low ? 'low' : ( defined $max && $free >= $max ) ? 'good' : 'available';
}
sub band_of ( $role, $k ) { run_as( $role, 'shop.availability', variants => $prod{$k}{var} )->{rows}[0] }
for my $q ( 0, 3, 5, 6, 29, 30, 41 ) {
    set_stock( P1 => $q );
    my $r = band_of( consumer => 'P1' );
    is( $r->{band}, by_hand('P1'), "band at $q (low level 5, good level 30): $r->{band}" );
    is( $r->{free_qty}, $q, '... read live: free_qty is what Odoo holds now' );
}
is_deeply( [ map { by_hand('P1') } 1 ], ['good'], 'the last count (41) is good' );
{
    my $r = band_of( consumer => 'P3' );
    is_deeply( [ @$r{qw(band orderable reason)} ], [ 'none', 0, 'out-of-stock' ], 'a stocked product with no stock and out-of-stock orders off: none, cannot be ordered' );
    $r = band_of( consumer => 'P2' );
    is( $r->{good_level}, 30, 'the good level is the reorder rule maximum for the shop warehouse' );
    is( $r->{low_level}, 5, '... the low level the product\'s available_threshold' );
    $r = band_of( consumer => 'P4' );
    is_deeply( [ @$r{qw(orderable reason)} ], [ 0, 'no-longer-available' ], 'an unpublished product is no longer available' );
    my ($row) = @{ run_as( consumer => 'shop.product', template => $prod{P4}{tmpl} )->{rows} };
    is_deeply( [ $row->{orderable}, $row->{reason} ], [ 0, 'no-longer-available' ], 'shop.product says it too: the customer who reorders it is told' );
}
set_stock( P1 => 40 );
fact( 'bands', 'none at or below 0, low up to the product\'s available_threshold, good at or above the reorder rule maximum, else available; read live' );

# ---- the visitor: the public pricelist ----------------------------------------------------------------------------------------------
SKIP: {
    skip 'no visitor login (scripts/shop16-seed.pl makes it)', 3 if !$pw{visitor};
    my $v = run_as( visitor => 'shop.catalogue', page_size => 50 );
    is( $v->{pricelist}{name}, $s18 ? 'Default' : 'Public Pricelist (GBP)', 'the visitor login is priced at the public pricelist' );
    is( $v->{currency}{code}, 'GBP', '... in pounds' );
    ok( ( grep { $_->{template} == $seed{'SHP-TEA-U'}{product_tmpl_id}[0] && $_->{price} == 6.5 } @{ $v->{rows} } ), '... the tea tin at 6.50, not the consumer\'s 5.90' );
    my $c = run_as( consumer => 'shop.catalogue', page_size => 50 );
    ok( ( grep { $_->{template} == $seed{'SHP-TEA-U'}{product_tmpl_id}[0] && $_->{price} == 5.9 } @{ $c->{rows} } ), '... and the consumer sees 5.90' );
    ok( !( grep { $_->{template} == $prod{P4}{tmpl} } @{ $c->{rows} } ), 'an unpublished product is not in the catalogue' );
    ok( ( grep { $_->{template} == $prod{P1}{tmpl} && $_->{band} eq 'good' } @{ $c->{rows} } ), 'a published, saleable one is, with its band' );
}

my %order;
# ---- the catalogue's filters and ribbons ---------------------------------------------------------------------------------------------------
{
    my $cat = $odoo->model('product.public.category')->create( { name => "$stamp Pantry" } );
    my ($rib) = @{ $odoo->model('product.ribbon')->search( [ [ ( $s18 ? 'name' : 'html' ), '=', 'New!' ] ], limit => 1 ) };
    $odoo->model('product.template')->write( [ $prod{P1}{tmpl} ], { public_categ_ids => [ [ 6, 0, [$cat] ] ], ( $rib ? ( website_ribbon_id => $rib ) : () ) } );
    my $r = run_as( consumer => 'shop.catalogue', category => $cat );
    is_deeply( [ map { $_->{template} } @{ $r->{rows} } ], [ $prod{P1}{tmpl} ], 'shop.catalogue by category gives the products of that category' );
    is( $r->{rows}[0]{categories}[0]{name}, "$stamp Pantry", '... naming it' );
    is( $r->{rows}[0]{ribbon}{text}, 'New!', '... and the product\'s ribbon, the way Odoo\'s shop carries a per-product message' ) if $rib;
    $r = run_as( consumer => 'shop.catalogue', search => "$stamp P2" );
    is_deeply( [ map { $_->{template} } @{ $r->{rows} } ], [ $prod{P2}{tmpl} ], 'shop.catalogue by search text finds the product by name' );
    $r = run_as( consumer => 'shop.catalogue', page => 2, page_size => 1 );
    is( scalar @{ $r->{rows} }, 1, 'a page of one product' );
    cmp_ok( $r->{pages}, '>=', 3, '... of several' );
    $order{category} = $cat;
}

# ---- shop.categories: a parent and a child made under this stamp (the seed has none), a product in the child ----------------------------------
{
    my $parent = $odoo->model('product.public.category')->create( { name => "$stamp Shelf", sequence => 9000 } );
    my $child  = $odoo->model('product.public.category')->create( { name => "$stamp Shelf top", parent_id => $parent, sequence => 1 } );
    $order{category_parent} = $parent;
    $order{category_child}  = $child;
    $odoo->model('product.template')->write( [ $prod{P2}{tmpl} ], { public_categ_ids => [ [ 6, 0, [$child] ] ] } );
    $odoo->model('product.template')->write( [ $prod{P4}{tmpl} ], { public_categ_ids => [ [ 6, 0, [$child] ] ] } );    # unpublished: never counted
    for my $role (qw(consumer business visitor)) {
        SKIP: {
            skip "no $role login", 8 if !$pw{$role};
            my $r = run_as( $role => 'shop.categories' );
            is( $r->{live}, 1, "$role: shop.categories answers live" );
            my @ids = map { $_->{id} } @{ $r->{rows} };
            my ($pi) = grep { $ids[$_] == $parent } 0 .. $#ids;
            ok( defined $pi, "$role: a portal login reads the website's categories (Odoo's own rules)" );
            is( $ids[ ( $pi // -2 ) + 1 ], $child, '... the child follows its parent' );
            my %row = map { $_->{id} => $_ } @{ $r->{rows} };
            is_deeply( [ @{ $row{$parent} }{qw(name parent depth sequence)} ], [ "$stamp Shelf", undef, 0, 9000 ], '... the parent: a top category, as it was made' );
            is_deeply( [ @{ $row{$child} }{qw(name parent sequence)} ], [ "$stamp Shelf top", $parent, 1 ], '... the child names its parent' );
            is( $row{$child}{depth}, 1, '... one deeper' );
            is( $row{$parent}{products}, undef, '... products are null without counts' );
            ok( !exists $r->{products_all} && !exists $r->{products_uncategorised}, '... and neither total is in the report' );
            my $c = run_as( $role => 'shop.categories', counts => 1 );
            my %cn = map { $_->{id} => $_->{products} } @{ $c->{rows} };
            is_deeply( [ @cn{ $parent, $child } ], [ 1, 1 ], '... with counts: the child holds P2 (P4 is unpublished), its parent counts its child\'s' );
            if ( $role ne 'visitor' ) {
                # every category's count is what shop.catalogue finds for it
                my @bad = grep { run_as( $role => 'shop.catalogue', category => $_, page_size => 1 )->{count} != $cn{$_} } sort { $a <=> $b } keys %cn;
                is_deeply( \@bad, [], "$role: every count agrees with shop.catalogue by category (" . scalar( keys %cn ) . ' categories)' );
                # the totals (stock-55): All is the catalogue's count with no category; the rest are the published products in no category
                my $all = run_as( $role => 'shop.catalogue', page_size => 1 )->{count};
                is( $c->{products_all}, $all, "$role: products_all is shop.catalogue's count with no category ($all)" );
                my $none = $odoo->model('product.template')->search( [ [ 'sale_ok', '=', JSON::PP::true ], [ 'is_published', '=', JSON::PP::true ],
                    '|', [ 'website_id', '=', JSON::PP::false ], [ 'website_id', '=', $c->{website}{id} ], [ 'public_categ_ids', '=', JSON::PP::false ] ] );
                is( $c->{products_uncategorised}, scalar(@$none), "$role: products_uncategorised are the published, saleable products in no category (" . scalar(@$none) . ')' );
                ok( $c->{products_uncategorised} <= $c->{products_all}, '... and no more than All' );
            }
        }
    }
    my %seen = map { $_->{id} => 1 } @{ run_as( consumer => 'shop.categories' )->{rows} };
    ok( $seen{ $order{category} }, 'the catalogue test\'s category is a top category too' );
    fact( 'shop.categories', 'a customer and the visitor login read product.public.category as themselves (no service credential); counts agree with shop.catalogue child_of' );
}

# ---- prices: what the pack shows is what the line charges, for both customers ---------------------------------------------------------
sub line_price ( $order, $vid ) { my ($l) = @{ $odoo->model('sale.order.line')->search_read( [ [ 'order_id', '=', $order ], [ 'product_id', '=', $vid ] ], [ 'price_unit', 'price_subtotal', 'price_total' ] ) }; $l }
sub basket_order ($role) { my $b = run_as( $role => 'shop.basket' ); return $b->{count} ? $b->{rows}[0]{order} : undef }
for my $role (qw(consumer business)) {
    my @want = ( [ 'SHP-ALM-KG', 3.5 ], [ 'SHP-TEA-U', 12 ], [ 'SHP-RCE-KG', 12 ] );
    my ( $plan, $res ) = go_as( $role, 'shop.basket_from', lines => JSON::PP->new->encode( [ map { { variant => $seed{ $_->[0] }{id}, quantity => $_->[1] } } @want ] ) );
    ok( $res->ok, "$role: the browser's basket becomes a quotation (shop.basket_from)" ) or diag explain $res->to_hash;
    my ($oid) = @{ $res->to_hash->{created}{'sale.order'} // [] };
    $order{$role} = $oid;
    my $o = $odoo->model('sale.order')->read_one( $oid, [ 'partner_id', 'create_uid', 'state', 'website_id', 'message_partner_ids', 'pricelist_id', 'fiscal_position_id' ] );
    is( $o->{partner_id}[0], $who{$role}{partner}, "$role: the quotation is for their own partner" );
    is( $o->{create_uid}[0], $svc_uid, '... made by the service login' );
    ok( ( grep { $_ == $who{$role}{partner} } @{ $o->{message_partner_ids} } ), '... which the customer follows' );
    ok( $o->{website_id}, '... a website quotation' );
    is( basket_order($role), $oid, '... and shop.basket finds it as their current basket' );
    for my $w (@want) {
        my $vid = $seed{ $w->[0] }{id};
        my $p = run_as( $role => 'shop.product', template => $seed{ $w->[0] }{product_tmpl_id}[0], quantity => $w->[1] )->{rows}[0]{variants}[0];
        my $l = line_price( $oid, $vid );
        is( $p->{price}, $l->{price_unit}, "$role: shop.product price of $w->[0] x$w->[1] ($p->{price}) equals the order line's price_unit" );
        is( $p->{price_total}, $l->{price_total}, '... and the line total' );
    }
    my $cat = run_as( $role => 'shop.catalogue', quantity => '12', page_size => 50 );
    my ($tea) = grep { $_->{template} == $seed{'SHP-TEA-U'}{product_tmpl_id}[0] } @{ $cat->{rows} };
    is( $tea->{price}, line_price( $oid, $seed{'SHP-TEA-U'}{id} )->{price_unit}, "$role: shop.catalogue at quantity 12 gives the tea's line price too" );
    fact( "$role price", join ', ', map { "$_->[0] x$_->[1] = " . line_price( $oid, $seed{ $_->[0] }{id} )->{price_unit} } @want );
}
{
    # a quantity break: rice for the business pricelist, 5 kg then 12 kg
    my $role = 'business';
    my $oid = $order{$role};
    my $line = run_as( $role => 'shop.basket' )->{rows}[0]{lines};
    for my $q ( 5, 12 ) {
        my ( $plan, $res ) = go_as( $role, 'shop.line', variant => $seed{'SHP-RCE-KG'}{id}, quantity => "$q" );
        ok( $res->ok, "business: shop.line sets rice to $q kg" );
        my $shown = run_as( $role => 'shop.product', template => $seed{'SHP-RCE-KG'}{product_tmpl_id}[0], quantity => "$q" )->{rows}[0]{variants}[0]{price};
        is( $shown, line_price( $oid, $seed{'SHP-RCE-KG'}{id} )->{price_unit}, "the business price of rice at $q kg ($shown) is the line's" );
    }
    my ($ben_rice12) = map { $_->{price_unit} } grep { $_->{variant} == $seed{'SHP-RCE-KG'}{id} } @{ run_as( $role => 'shop.basket' )->{rows}[0]{lines} };
    is( $ben_rice12, 3.2, 'rice at 12 kg is 3.20 for the business customer (the survey\'s figure)' );
}

# ---- the consumer: address, delivery, confirm ----------------------------------------------------------------------------------------
{
    my $role = 'consumer';
    my $oid  = $order{$role};
    # swap the basket's contents: tea and almonds stay, P1 is added, rice goes
    my ( $p, $r ) = go_as( $role, 'shop.line', variant => $prod{P1}{var}, quantity => '3' );
    ok( $r->ok, 'consumer: shop.line adds a stocked product' );
    ( $p, $r ) = go_as( $role, 'shop.line', variant => $seed{'SHP-RCE-KG'}{id}, quantity => '0' );
    ok( $r->ok, '... and removes rice (0)' );
    is( scalar( grep { $_->{variant} == $seed{'SHP-RCE-KG'}{id} } @{ run_as( $role => 'shop.basket' )->{rows}[0]{lines} } ), 0, '... the line is gone' );
    ( $p, $r ) = go_as( $role, 'shop.line', variant => $prod{P1}{var}, quantity => '3' );
    is_deeply( $p->buckets, { unchanged => 1 }, '... asking for what the basket holds changes nothing' );
    # an address of their own, then a new one
    my ($own_inv) = @{ $odoo->model('res.partner')->search( [ [ 'parent_id', '=', $who{$role}{partner} ], [ 'type', '=', 'invoice' ] ], limit => 1 ) };
    ( $p, $r ) = go_as( $role, 'shop.address', invoice => $own_inv );
    ok( $r->ok || $p->buckets->{unchanged}, 'consumer: shop.address sets an address of their own' );
    ( $p, $r ) = go_as( $role, 'shop.address', add => 'delivery', name => "$stamp at work", street => '3 Office Park', city => 'Bath', zip => 'BA3 3AA', country => 'gb' );
    ok( $r->ok, 'consumer: shop.address adds a delivery address' ) or diag explain $r->to_hash;
    my ($new) = @{ $r->to_hash->{created}{'res.partner'} // [] };
    my $np = $odoo->model('res.partner')->read_one( $new, [ 'parent_id', 'type', 'commercial_partner_id' ] );
    is( $np->{parent_id}[0], $who{$role}{partner}, '... a child contact of their own partner' );
    is( $odoo->model('sale.order')->read_one( $oid, ['partner_shipping_id'] )->{partner_shipping_id}[0], $new, '... which is now the basket\'s delivery address' );
    $order{consumer_address} = $new;
    # delivery
    my $dm = run_as( $role => 'shop.delivery_methods' );
    ok( $dm->{count} >= 2, "consumer: shop.delivery_methods lists $dm->{count} methods with prices" );
    my ($weight) = grep { $_->{type} eq 'base_on_rule' } @{ $dm->{rows} };
    ( $p, $r ) = go_as( $role, 'shop.delivery', carrier => $weight->{carrier} );
    ok( $r->ok, 'consumer: shop.delivery sets the method in one call' ) or diag explain $r->to_hash;
    my @dl = @{ $odoo->model('sale.order.line')->search_read( [ [ 'order_id', '=', $oid ], [ 'is_delivery', '=', $T ] ], [ 'price_unit' ] ) };
    is( scalar @dl, 1, '... one delivery line' );
    is( $dl[0]{price_unit}, $weight->{price}, "... at the price Odoo's wizard read ($weight->{price})" );
    ( $p, $r ) = go_as( $role, 'shop.delivery', carrier => ( grep { $_->{type} eq 'fixed' && $_->{name} =~ /Standard/ } @{ $dm->{rows} } )[0]{carrier} );
    is( scalar @{ $odoo->model('sale.order.line')->search( [ [ 'order_id', '=', $oid ], [ 'is_delivery', '=', $T ] ] ) }, 1, '... a second method replaces the line' );
    # the basket as read
    my $b = run_as( $role => 'shop.basket' )->{rows}[0];
    is( $b->{delivery_address}{id}, $new, 'consumer: shop.basket reports the delivery address' );
    ok( defined $b->{credit_warning}, '... and the credit warning Odoo computes (reported, never acted on)' );
    # confirm
    my ($cp, $cr) = go_as( $role, 'shop.confirm', order => $oid );
    ok( $cr->ok, 'consumer: shop.confirm applies' ) or diag explain $cr->to_hash;
    my $ret = $cr->to_hash->{custom}[0]{returned};
    is( $ret->{outcome}, 'confirmed', 'the answer is confirmed' );
    is( $odoo->model('sale.order')->read_one( $oid, ['state'] )->{state}, 'sale', '... and Odoo says the order is a sales order' );
    my $by_hand = 0;
    for my $l (@{ $ret->{lines} }) {
        my @mv = @{ $odoo->model('stock.move')->search_read( [ [ 'sale_line_id', '=', $l->{line} ] ], [ 'move_line_ids' ] ) };
        my $got = 0;
        $got += $_->{$MLQTY} for @{ $odoo->model('stock.move.line')->search_read( [ [ 'move_id', 'in', [ map { $_->{id} } @mv ] ] ], [$MLQTY] ) };
        is( $l->{reserved}, $got, "... line $l->{variant}: reserved $l->{reserved} is what the move lines hold read by hand" );
        is( $l->{short}, 0, '... and not short' );
    }
    my $seen = run_as( $role => 'shop.order', order => $oid );
    is( $seen->{rows}[0]{state}, 'sale', 'consumer: shop.order shows their order as them' );
    ok( scalar @{ $seen->{rows}[0]{lines} } >= 4, '... with its lines and the delivery line' );
    ok( ( grep { $_->{order} == $oid } @{ run_as( $role => 'shop.orders' )->{rows} } ), '... and shop.orders lists it' );
    is( basket_order($role), undef, 'the confirmed order is no longer a basket' );
    is( run_as( business => 'shop.order', order => $oid )->{count}, 0, 'the business customer cannot read the consumer\'s order (Odoo\'s own rules): count 0' );
    $order{consumer_confirmed} = $oid;
    fact( 'consumer confirm', "outcome $ret->{outcome}, order $oid, " . scalar( @{ $ret->{lines} } ) . ' goods lines reserved' );
}

# ---- the business customer: short stock at confirm ----------------------------------------------------------------------------------------
{
    my $role = 'business';
    # the browser's basket becomes the quotation again after the earlier basket: shop.basket_from adds to it
    my $oid = $order{$role};
    my ( $p, $r ) = go_as( $role, 'shop.line', variant => $seed{'SHP-RCE-KG'}{id}, quantity => '0' );
    ( $p, $r ) = go_as( $role, 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '0' );
    ( $p, $r ) = go_as( $role, 'shop.line', variant => $seed{'SHP-ALM-KG'}{id}, quantity => '0' );
    ( $p, $r ) = go_as( $role, 'shop.basket_from', lines => JSON::PP->new->encode( [ { variant => $prod{P2}{var}, quantity => 10 } ] ) );
    ok( $r->ok, 'business: P2 x10 is in the basket (12 free)' );
    my ($own_del) = @{ $odoo->model('res.partner')->search( [ [ 'parent_id', '=', $odoo->model('res.partner')->read_one( $who{$role}{partner}, ['commercial_partner_id'] )->{commercial_partner_id}[0] ], [ 'type', '=', 'delivery' ] ], limit => 1 ) };
    ( $p, $r ) = go_as( $role, 'shop.address', delivery => $own_del );
    ok( $r->ok || $p->buckets->{unchanged}, 'business: the delivery address is the company\'s own' );
    ( $p, $r ) = go_as( $role, 'shop.delivery', carrier => run_as( $role => 'shop.delivery_methods' )->{rows}[1]{carrier} );
    ok( $r->ok, 'business: a delivery method is set' );
    # the competing order takes the stock after the plan of the confirm was made
    my $plan = run_as( $role => 'shop.confirm', order => $oid );
    my $comp_partner = $odoo->model('res.partner')->create( { name => "$stamp Competitor" } );
    my $comp = $odoo->model('sale.order')->create( { partner_id => $comp_partner, warehouse_id => $wh->{id}, order_line => [ [ 0, 0, { product_id => $prod{P2}{var}, product_uom_qty => 8 } ] ] } );
    my $cres = admin_go( 'sale.confirm', order => $comp );
    ok( $cres->ok, 'a competing order for 8 of P2 is confirmed and reserves them' );
    is( free_of( $prod{P2}{var} ), 4, '... P2 has 4 free now, read by hand' );
    $order{competitor} = $comp;
    $order{competitor_partner} = $comp_partner;
    my ($res) = apply_as( $role, $plan );
    ok( $res->ok, 'business: the confirm is applied' ) or diag explain $res->to_hash;
    my $ret = $res->to_hash->{custom}[0]{returned};
    is( $ret->{outcome}, 'short', 'the answer is short' );
    is( $ret->{cancelled}, 1, '... the order was cancelled' );
    my ($short) = grep { $_->{variant} == $prod{P2}{var} } @{ $ret->{lines} };
    is( $short->{demand}, 10, '... the line wanted 10' );
    is( $short->{reserved}, 4, '... 4 were reserved' );
    is( $short->{short}, 6, '... 6 short' );
    is( $odoo->model('sale.order')->read_one( $oid, ['state'] )->{state}, 'cancel', 'Odoo holds the order as cancelled' );
    is( free_of( $prod{P2}{var} ), 4, '... and the reservation was released: P2 free is still 4, the competitor\'s 8 are the only ones held' );
    is( basket_order($role), undef, '... and the cancelled order is no longer their basket' );
    $order{business_short} = $oid;
    fact( 'business confirm', "outcome $ret->{outcome}: wanted $short->{demand}, reserved $short->{reserved}, short $short->{short}; free after the cancel " . free_of( $prod{P2}{var} ) );
}

# ---- the refusals ------------------------------------------------------------------------------------------------------------------------
{
    my $role = 'consumer';
    my $e = caught { run_as( $role, 'shop.line', variant => $prod{P3}{var}, quantity => '1' ) };
    is( code_of($e), 'refused/out-of-stock', 'out of stock cannot be ordered' );
    like( msg($e), qr/out of stock/, '... in words' );
    $e = caught { run_as( $role, 'shop.line', variant => $prod{P4}{var}, quantity => '1' ) };
    is( code_of($e), 'refused/no-longer-available', 'a product no longer for sale is refused: no longer available' );
    $e = caught { run_as( $role, 'shop.line', variant => $seed{'SHP-RCE-KG'}{id}, quantity => '2.3456' ) };
    is( code_of($e), 'refused/quantity', 'a quantity off the unit\'s precision is refused' );
    $e = caught { run_as( $role, 'shop.line', variant => $prod{P2}{var}, quantity => '5' ) };
    is( code_of($e), 'refused/insufficient-stock', 'more than is free is refused (P2 has 4 free)' );
    like( msg($e), qr/5 asked, 4 free/, '... saying how much is free' );
    my $plan = run_as( $role, 'shop.basket_from', lines => JSON::PP->new->encode( [ { variant => $prod{P3}{var}, quantity => 1 }, { variant => $prod{P4}{var}, quantity => 1 }, { variant => $seed{'SHP-TEA-U'}{id}, quantity => 1 } ] ) );
    my @holds = grep { $_->{action} eq 'hold' } @{ $plan->changes };
    is( scalar @holds, 2, 'shop.basket_from names the rows that cannot be ordered, each with its reason' );
    like( join( ' | ', map { $_->{reason} } @holds ), qr/out-of-stock.*no-longer-available/, '... out-of-stock and no-longer-available' );
    # the consumer has no basket now: a new line makes one
    my ( $p2, $r2 ) = go_as( $role, 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '1' );
    ok( $r2->ok, 'a new basket is made by shop.line when the customer has none' );
    my $mine = basket_order($role);
    $order{consumer_basket2} = $mine;

    # what no other customer can do: the business customer's orders are not the consumer's to name
    my $bo = $odoo->model('sale.order')->create( { partner_id => $odoo->model('res.partner')->read_one( $who{business}{partner}, ['commercial_partner_id'] )->{commercial_partner_id}[0], order_line => [] } );
    $order{business_other} = $bo;
    for my $call ( [ 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '1', order => $bo ], [ 'shop.address', delivery => $order{consumer_address}, order => $bo ],
        [ 'shop.delivery', carrier => 2, order => $bo ], [ 'shop.confirm', order => $bo ] ) {
        my ( $op, @p ) = @$call;
        my $x = caught { run_as( consumer => $op, @p ) };
        is( code_of($x), 'refused/not-yours', "$op on another customer's order is refused not-yours" );
        like( msg($x), qr/\Asale\.order $bo is not yours\z/, '... naming the order, and nothing of the other customer' );
        unlike( msg($x) . ( $x->fix // '' ), qr/Bramble|Bakery|Ben\b|bramble/i, '... no word of who the other customer is' );
    }
    my ($bram_inv) = @{ $odoo->model('res.partner')->search( [ [ 'name', 'like', 'Bramble Bakery (accounts)' ] ], limit => 1 ) };
    my $x = caught { run_as( consumer => 'shop.address', invoice => $bram_inv ) };
    is( code_of($x), 'refused/not-yours', 'an address of another customer cannot be the basket\'s' );
    is( $odoo->model('sale.order')->read_one( $bo, ['state'] )->{state}, 'draft', 'and their order is unchanged' );
    # a plan made by one person is applied only by that person
    my $pl = run_as( consumer => 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '2', );
    my $y = caught { apply_as( business => $pl, shared => 1 ) };
    is( code_of($y), 'refused/not-yours', 'a plan the consumer made cannot be applied by the business customer' );
    is( $odoo->model('sale.order.line')->search_read( [ [ 'order_id', '=', $mine ], [ 'product_id', '=', $seed{'SHP-TEA-U'}{id} ] ], ['product_uom_qty'] )->[0]{product_uom_qty}, 1, '... and nothing was written' );
    # confirm of an order that is not a draft: a basket is a draft quotation
    my $z = caught { run_as( consumer => 'shop.confirm', order => $order{consumer_confirmed} ) };
    is( code_of($z), 'refused/not-a-basket', 'a confirmed order is not a basket' );
    # a carrier Odoo does not offer
    my $w = caught { run_as( consumer => 'shop.delivery', carrier => 999999 ) };
    is( code_of($w), 'refused/carrier-unavailable', 'a delivery method Odoo does not offer is refused' );
    # the person is never a parameter
    my $q = caught { run_as( consumer => 'shop.basket', partner_id => $who{business}{partner} ) };
    like( msg($q), qr/unknown parameter 'partner_id'/, 'shop.basket takes no partner parameter' );
}

# ---- the service login never deletes (docs/specs/shop-3.md) ---------------------------------------------------------------------------------
# The login holds Sales User only: Odoo lets it unlink an order line of a draft quotation but not a quotation. So the revert of a basket
# the pack made cancels it, removing a line unlinks the line, and nothing the pack does deletes an order.
{
    my ($mgr) = @{ $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'sales_team' ], [ 'name', '=', 'group_sale_manager' ] ], ['res_id'] ) };
    my ($u) = @{ $odoo->model('res.users')->read( [$svc_uid], ['groups_id'] ) };
    ok( $mgr && !( grep { $_ == $mgr->{res_id} } @{ $u->{groups_id} } ), 'the service login holds no Sales Administrator (sales_team.group_sale_manager)' );
    my %gname = map { $_->{res_id} => "$_->{module}.$_->{name}" } @{ $odoo->model('ir.model.data')->search_read( [ [ 'model', '=', 'res.groups' ], [ 'res_id', 'in', $u->{groups_id} ] ], [qw(module name res_id)] ) };
    fact( 'the service login holds', join ', ', sort values %gname );
    my $mine = basket_order('consumer');
    admin_go( 'sale.cancel', order => $mine ) if $mine;
    is( basket_order('consumer'), undef, 'the consumer has no basket now' );
    my $plan = run_as( consumer => 'shop.basket_from', lines => JSON::PP->new->encode( [ { variant => $seed{'SHP-TEA-U'}{id}, quantity => 2 }, { variant => $seed{'SHP-ALM-KG'}{id}, quantity => 1.5 } ] ) );
    my ( $res, $dir ) = apply_as( consumer => $plan );
    ok( $res->ok, 'shop.basket_from makes a basket with two lines' ) or diag explain $res->to_hash;
    my ($oid) = @{ $res->to_hash->{created}{'sale.order'} };
    $order{revert_basket} = $oid;
    my @lids = map { $_->{id} } @{ $odoo->model('sale.order.line')->search_read( [ [ 'order_id', '=', $oid ] ], ['id'] ) };
    is( scalar @lids, 2, '... two lines' );
    my $cx = ctx_as('consumer');
    my $undo = Odoo::Ops::Runner->revert_plan( $cx, "$dir/journal.jsonl" );
    ok( ( grep { $_->{bucket} eq 'undo-basket' && $_->{line} =~ /\Acancel the basket sale\.order $oid / } @{ $undo->changes } ), 'the revert plan cancels the basket' );
    is( scalar( grep { $_->{action} eq 'unlink' && $_->{model} eq 'sale.order' } @{ $undo->changes } ), 0, '... and deletes no order' );
    my $udir = sprintf '%s/runs-consumer/undo%03d', $tmp, ++$n;
    mkdir $udir;
    my $ur = Odoo::Ops::Runner->apply( $cx, $undo, dir => $udir );
    ok( $ur->ok, 'the revert applies as the consumer, through the service login (Sales User)' ) or diag explain $ur->to_hash;
    is( $odoo->model('sale.order')->read_one( $oid, ['state'] )->{state}, 'cancel', 'Odoo holds the basket as cancelled' );
    is( scalar @{ $odoo->model('sale.order.line')->search( [ [ 'order_id', '=', $oid ] ] ) }, 0, '... its lines are unlinked (the lines of a draft are the login\'s to delete)' );
    is( basket_order('consumer'), undef, '... and the consumer has no basket' );
    fact( 'the revert of a basket', "order $oid is cancel, " . scalar(@lids) . ' lines unlinked, no order deleted' );
    # Odoo itself refuses the delete to this login, which is why nothing in the pack asks
    my $sc = odoo_for($svc);
    my $del = caught { $sc->model('sale.order')->unlink( [$oid] ) };
    like( msg($del), qr/not allowed to delete/i, 'Odoo refuses the service login the delete of a quotation' );
    fact( 'service login unlink of a cancelled quotation', ( msg($del) =~ s/\s+/ /gr ) =~ s/^(.{0,160}).*/$1/r );
    ok( $odoo->model('sale.order')->read( [$oid], ['state'] )->[0], '... and the order is still there' );
    # removing a line is an unlink of the line, which the login may do
    my ( $p2, $r2 ) = go_as( consumer => 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '2' );
    my $lb = basket_order('consumer');
    my ( $p3, $r3 ) = go_as( consumer => 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '0' );
    is_deeply( [ map { $_->{action} } @{ $p3->changes } ], ['unlink'], 'quantity 0 unlinks the line' );
    ok( $r3->ok, '... as Sales User' ) or diag explain $r3->to_hash;
    is( scalar @{ $odoo->model('sale.order.line')->search( [ [ 'order_id', '=', $lb ] ] ) }, 0, '... the line is gone from the draft order' );
    is( $odoo->model('sale.order')->read_one( $lb, ['state'] )->{state}, 'draft', '... and the order is a draft, not deleted' );
    $order{revert_basket2} = $lb;
}

# ---- shop.addresses: the customer's own, the set shop.address accepts, the defaults Odoo gives ----------------------------------------------------
{
    for my $role (qw(consumer business)) {
        my $p  = $who{$role}{partner};
        my ($row) = @{ $odoo->model('res.partner')->read( [$p], ['commercial_partner_id'] ) };
        my @mine = do { my %s; grep { !$s{$_}++ } ( $p, $row->{commercial_partner_id}[0] ) };
        my $truth = $odoo->model('res.partner')->search( [ '|', [ 'id', 'in', \@mine ], '&', [ 'parent_id', 'in', \@mine ], [ 'type', 'in', [qw(invoice delivery other)] ] ] );
        my $r = run_as( $role => 'shop.addresses' );
        is( $r->{live}, 1, "$role: shop.addresses answers live" );
        is_deeply( [ sort { $a <=> $b } map { $_->{id} } @{ $r->{rows} } ], [ sort { $a <=> $b } @$truth ], "$role: their partner, their company and the invoice, delivery and other addresses of either (" . scalar(@$truth) . ')' );
        is( $r->{rows}[0]{id}, $p, '... themselves first' );

        my $ag = $odoo->model('res.partner')->call( 'address_get', [ [$p], [qw(invoice delivery)] ] );
        my @di = map { $_->{id} } grep { $_->{default_invoice} } @{ $r->{rows} };
        my @dd = map { $_->{id} } grep { $_->{default_delivery} } @{ $r->{rows} };
        is_deeply( [ \@di, \@dd ], [ [ $ag->{invoice} ], [ $ag->{delivery} ] ], "$role: the defaults are the addresses Odoo\'s address_get gives (invoice $ag->{invoice}, delivery $ag->{delivery})" );
        my ($one) = grep { $_->{type} eq 'delivery' } @{ $r->{rows} };
        my ($raw) = @{ $odoo->model('res.partner')->read( [ $one->{id} ], [qw(street city zip country_id email phone is_company)] ) };

        is( $one->{city}, $raw->{city} || '', '... an address says what Odoo holds' );
        is( $one->{country} ? $one->{country}{code} : undef, $raw->{country_id} ? $odoo->model('res.country')->read_one( $raw->{country_id}[0], ['code'] )->{code} : undef, '... its country by code' );
        # the same set as shop.address accepts: a basket, then each listed address planned as the invoice address (nothing applied)
        go_as( $role, 'shop.line', variant => $seed{'SHP-TEA-U'}{id}, quantity => '1' );
        $order{"basket_$role"} = basket_order($role);
        my @refused = grep { caught { run_as( $role => 'shop.address', invoice => $_->{id} ) } } @{ $r->{rows} };
        is( scalar(@refused), 0, '... every address listed is one shop.address accepts' );
        # another customer's addresses are never listed, and shop.address refuses them
        my $other = $role eq 'consumer' ? 'business' : 'consumer';
        my %own = map { $_->{id} => 1 } @{ $r->{rows} };
        my $theirs = run_as( $other => 'shop.addresses' );
        is( scalar( grep { $own{ $_->{id} } } @{ $theirs->{rows} } ), 0, "... none of them is in the $other\'s list" );
        is( code_of( caught { run_as( $role => 'shop.address', invoice => $theirs->{rows}[0]{id} ) } ), 'refused/not-yours', '... and shop.address refuses the other customer\'s' );
    }
    my $c = run_as( consumer => 'shop.addresses' );
    ok( ( grep { $_->{id} == $order{consumer_address} } @{ $c->{rows} } ), 'an address the consumer added is in their list' );
    SKIP: {
        skip 'no visitor login', 1 if !$pw{visitor};
        my $v = run_as( visitor => 'shop.addresses' );
        ok( $v->{count} >= 1, 'the visitor login has its own partner' );
    }
    like( msg( caught { run_as( consumer => 'shop.addresses', partner_id => $who{business}{partner} ) } ), qr/unknown parameter 'partner_id'/, 'a person is never a parameter' );
    fact( 'shop.addresses', 'a customer reads their own res.partner rows as themselves (the family of their commercial partner); the defaults are the service login\'s onchange of a new sale.order' );
}

# ---- the audit: the person, and via the service login ----------------------------------------------------------------------------------------
{
    my @l = lines($audit);
    ok( @l > 100, 'the audit has the run\'s lines (' . scalar(@l) . ')' );
    my @acting = grep { $_->{acts_for} } @l;
    ok( scalar(@acting) > 100, '... most carry acts_for' );
    is( scalar( grep { ( $_->{via} // '' ) ne $svc->get('login') } @acting ), 0, '... each names the service login in via' );
    for my $role (qw(consumer business)) {
        ok( ( grep { $_->{event} eq 'apply' && $_->{login} eq $who{$role}{login} && $_->{via} eq $svc->get('login') && $_->{op} eq 'shop.confirm' } @acting ), "... shop.confirm's apply is $role\'s, via the service login" );
        ok( ( grep { ( $_->{client} // '' ) eq 'service' && $_->{login} eq $who{$role}{login} && $_->{uid} == $who{$role}{uid} && ( $_->{method} // '' ) eq 'create' } @acting ), "... a create by the service client is a line of $role (login and uid)" );
    }
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p ( $svc_pw, values %pw ) { push @hits, $f if length $p && index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'no password (the service\'s or a person\'s) is in the audit, a plan, a journal or a run file' );
}

# ---- shop-59: sign-up, the password, the guest's basket by its access token (docs/specs/shop-59.md) -----------------------------------------
# Mail goes to the mailcatcher (Mailpit, http://127.0.0.1:8025): an ir.mail_server named oom-test-<stamp> is added for this run and removed at the end.
# Every login made is oomu59<stamp>...@shop.example; they are archived at the end and named in the report.
use HTTP::Tiny ();
my $MP   = $ENV{ODOO_OOM_MAILPIT} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 15 );
my %made59 = ( users => [], partners => [], orders => [], mail_ids => [] );
my $mail_server = $odoo->model('ir.mail_server')->create( { name => "oom-test-$stamp", smtp_host => 'mailcatcher', smtp_port => 1025, smtp_encryption => 'none', sequence => 1 } );
# Odoo's mail template sends from the service login's address, and the lab's service login has none: the mail then goes to the exception
# state. For this run the service login's partner holds an address, and the partner is put back as it was at the end.
my ($svc_user) = @{ $odoo->model('res.users')->search_read( [ [ 'login', '=', $svc->get('login') ] ], ['partner_id'] ) };
my $svc_partner = $svc_user->{partner_id}[0];
my $svc_email_was = $odoo->model('res.partner')->read_one( $svc_partner, ['email'] )->{email};
$odoo->model('res.partner')->write( [$svc_partner], { email => "oomtest-svc\@shop.example" } );
sub caught_mail ( $to, $min = 1 ) {
    for ( 1 .. 12 ) {
        my $r = $http->get( "$MP/api/v1/search?query=" . ( $to =~ s/([^A-Za-z0-9])/sprintf '%%%02X', ord $1/ger =~ s/^/to%3A/r ) );
        my $d = $r->{success} ? JSON::PP->new->decode( $r->{content} ) : {};
        if ( ( my @m = @{ $d->{messages} // [] } ) >= $min ) {
            push @{ $made59{mail_ids} }, map { $_->{ID} } @m;
            my @full = map { JSON::PP->new->decode( $http->get("$MP/api/v1/message/$_->{ID}")->{content} ) } @m;
            return @full;
        }
        select undef, undef, undef, 1.5;
    }
    return ();
}
sub mail_count ($to) { my $r = $http->get( "$MP/api/v1/search?query=" . ( $to =~ s/([^A-Za-z0-9])/sprintf '%%%02X', ord $1/ger =~ s/^/to%3A/r ) ); return $r->{success} ? scalar @{ JSON::PP->new->decode( $r->{content} )->{messages} // [] } : -1 }
sub link_of ($msg) {
    my $body = ( $msg->{HTML} // '' ) . ( $msg->{Text} // '' );
    $body =~ s/&amp;/&/g;
    my ($u) = $body =~ m{(https?://[^\s"'<>]+/web/(?:signup|reset_password)\?[^\s"'<>]*)};
    return $u;
}
sub token_of ($u) { my ($t) = $u =~ /[?&]token=([^&#\s]+)/; return $t }
sub users_named ($login) { $odoo->model('res.users')->search_read( [ [ 'login', '=', $login ], [ 'active', 'in', [ $T, $F ] ] ], [ 'login', 'partner_id', 'share', 'active' ] ) }
my $site = $admin->get('url');
my ($web) = @{ $odoo->model('website')->search_read( [], [ 'domain', 'pricelist_id' ], limit => 1 ) };
# the public pricelist: the one the public user's partner holds (on 18.0 the website's own list is the consumer list, not this one)
my ($pub_user) = @{ $odoo->model('res.users')->search_read( [ [ 'login', '=', 'public' ], [ 'active', 'in', [ $T, $F ] ] ], ['partner_id'] ) };
my $public_pl = $odoo->model('res.partner')->read_one( $pub_user->{partner_id}[0], ['property_product_pricelist'] )->{property_product_pricelist}[0];
fact( 'pricelists', "public $public_pl, website $web->{pricelist_id}[0]" );
my $L = lc "oomu59$stamp\@shop.example";    # Odoo keeps a login in lower case
my $ret_url = "$site/shop/signup-done";
my $PW59 = "Pw-$stamp-" . join '', map { ( 'a' .. 'z', 0 .. 9 )[ rand 36 ] } 1 .. 12;
my $before_users = $odoo->model('res.users')->search_count( [ [ 'active', 'in', [ $T, $F ] ] ] );

my ( $sp, $sr ) = go_as( 'visitor', 'shop.signup', name => "OOM Test $stamp", email => $L, return_url => $ret_url );
ok( $sr->ok, 'visitor: shop.signup of a new address applies' ) or diag explain $sr->to_hash;
my $answer_new = $sr->custom->[0]{returned};
my @made = @{ users_named($L) };
is( scalar @made, 1, '... exactly one user, whose login is the address' );
push @{ $made59{users} }, $made[0]{id};
push @{ $made59{partners} }, $made[0]{partner_id}[0];
ok( $made[0]{share}, '... a portal user' );
my $np = $odoo->model('res.partner')->read_one( $made[0]{partner_id}[0], [ 'parent_id', 'property_product_pricelist', 'property_account_position_id', 'email', 'name' ] );
ok( !$np->{parent_id} && !$np->{property_account_position_id}, '... its own partner, no parent, no fiscal position' );
is( $np->{property_product_pricelist}[0], $public_pl, '... carrying the public pricelist' );
fact( 'visitor pricelist', "$np->{property_product_pricelist}[1]" );
my @mails = caught_mail($L);
ok( scalar @mails, '... Odoo\'s own mail reached the mailcatcher' );
my $url = @mails ? link_of( $mails[0] ) : undef;
ok( $url, '... and holds a signup link' );
( my $shape = $url // '' ) =~ s/token=[^&]+/token=<held>/;
fact( 'the mailed link', $shape );
fact( 'the link opens return_url', ( ( $url // '' ) =~ /\Q$ret_url\E|redirect=/ ? 'yes' : 'no: it opens Odoo\'s own page on its host; the template builds it with no url argument, so no redirect is carried' ) );
my $tok = $url ? token_of($url) : undef;
ok( $tok && length $tok, '... with a token' );
my $pw_ret = eval { $reg->class_for('shop.password')->new( ctx => ctx_as('visitor'), params => { token => $tok } )->perform( password => $PW59 ) };
is_deeply( $pw_ret, { ok => 1, verified => 1 }, 'visitor: shop.password sets the password from the mailed token' ) or diag msg($@);
my $signin = eval { odoo_for_login( $site, $admin, $L, $PW59 ) };
ok( $signin && $signin->uid, '... and the new login signs in with it' );
my $again = eval { $reg->class_for('shop.password')->new( ctx => ctx_as('visitor'), params => { token => $tok } )->perform( password => "$PW59-2" ); 1 };
is( code_of($@), 'refused/token-invalid', '... the same token a second time is token-invalid' );
is( msg($@), 'the link is not valid or has expired', '... and the answer says nothing more' );

# a known address: the same answer, a reset mail, no new account (the consumer's login is an address with an account)
my $known = $who{consumer}{login};
my $uc = $odoo->model('res.users')->search_count( [ [ 'active', 'in', [ $T, $F ] ] ] );
my $mc = mail_count($known);
my ( $kp, $kr ) = go_as( 'visitor', 'shop.signup', name => "OOM Test $stamp", email => $known, return_url => $ret_url );
ok( $kr->ok, 'visitor: shop.signup of a known address applies' ) or diag explain $kr->to_hash;
is_deeply( $kr->custom->[0]{returned}, $answer_new, '... the same answer as for the new address' );
is_deeply( [ map { $_->{action} } @{ $kp->changes } ], [ map { $_->{action} } @{ $sp->changes } ], '... and the same plan' );
is( $odoo->model('res.users')->search_count( [ [ 'active', 'in', [ $T, $F ] ] ] ), $uc, '... and no new user' );
my @km = caught_mail( $known, $mc + 1 );
ok( scalar(@km) > $mc, '... Odoo\'s mail (the invitation again) reached the mailcatcher' );
ok( ( grep { link_of($_) } @km ), '... holding Odoo\'s own link to set a password' );
fact( 'the known address\'s mail', join '; ', map { "[$_->{Subject}] " . ( ( link_of($_) // '' ) =~ s/token=[^&]+/token=<held>/r ) } @km );
# the bound: at most one mail an address in ten minutes
my $mb = mail_count($L);
my ( undef, $br ) = go_as( 'visitor', 'shop.signup', name => "OOM Test $stamp", email => $L, return_url => $ret_url );
select undef, undef, undef, 4;
is( mail_count($L), $mb, '... a second request for the same address inside ten minutes sends no mail' );
is_deeply( $br->custom->[0]{returned}, $answer_new, '... and gets the same answer' );
is( scalar @{ users_named($L) }, 1, '... and makes no second account' );
is( code_of( caught { run_as( 'visitor', 'shop.signup', name => "OOM Test $stamp", email => "oomu59$stamp\@shop.example", return_url => 'https://evil.example/x' ) } ), 'refused/return-url', '... a return_url on another host is refused' );
is( code_of( caught { run_as( 'visitor', 'shop.signup', name => '', email => $L, return_url => $ret_url ) } ), 'usage/', '... a bad name is usage' );

# a guest's order, basket to confirmed, by its access token
my $GL = lc "oomu59g$stamp\@shop.example";
my ( $gp, $gr ) = go_as( 'visitor', 'shop.guest_basket', email => $GL, name => "OOM Guest $stamp", street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', lines => [ { variant => $prod{P2}{var}, quantity => '2' } ] );
ok( $gr->ok, 'visitor: shop.guest_basket applies' ) or diag explain $gr->to_hash;
my ($ge) = grep { $_->{kind} eq 'guest-basket' } @{ $gr->custom };
my ( $goid, $gtok ) = ( $ge->{returned}{order}, $ge->{returned}{access_token} );
ok( $goid && $gtok, '... an order and its access token' );
push @{ $made59{orders} }, $goid;
my $gord = $odoo->model('sale.order')->read_one( $goid, [ 'partner_id', 'state', 'pricelist_id', 'access_token' ] );
push @{ $made59{partners} }, $gord->{partner_id}[0];
is( $gord->{state}, 'draft', '... a quotation' );
is( $gord->{access_token}, $gtok, '... holding that token' );
is( $gord->{pricelist_id}[0], $public_pl, '... at the public pricelist' );
isnt( $gord->{partner_id}[0], $who{consumer}{partner}, '... for a new partner' );
my %gt = ( order => $goid, access_token => $gtok );
my $gb = run_as( 'visitor', 'shop.basket', %gt );
is( $gb->{rows}[0]{order}, $goid, 'visitor: shop.basket by token shows the guest\'s order' );
my @wrong = ( [ 'a wrong token', { order => $goid, access_token => 'x' x 36 } ], [ 'another order\'s token', { order => $goid, access_token => $odoo->model('sale.order')->read_one( $goid, ['access_token'] )->{access_token} =~ tr/a-f0-9/0-9a-f/r } ] );
for my $w (@wrong) { is( code_of( caught { run_as( 'visitor', 'shop.basket', %{ $w->[1] } ) } ), 'refused/not-yours', "... $w->[0] is not-yours" ) }
is( code_of( caught { run_as( 'visitor', 'shop.line', variant => $prod{P2}{var}, quantity => '1', order => $goid, access_token => 'wrong-token' ) } ), 'refused/not-yours', '... shop.line with a wrong token is not-yours' );
is( code_of( caught { run_as( 'consumer', 'shop.basket', %gt ) } ), 'refused/not-yours', '... the right token from a request that is not the visitor login is not-yours' );
my ( $glp, $glr ) = go_as( 'visitor', 'shop.line', variant => $prod{P2}{var}, quantity => '3', %gt );
ok( $glr->ok, 'visitor: shop.line by token applies' );
my $gdm = run_as( 'visitor', 'shop.delivery_methods', %gt );
ok( $gdm->{count} >= 1, '... shop.delivery_methods by token lists ' . $gdm->{count} );
my ( $gdp, $gdr ) = go_as( 'visitor', 'shop.delivery', carrier => $gdm->{rows}[0]{carrier}, %gt );
ok( $gdr->ok, '... shop.delivery by token applies' );
# pay.payable and pay.settle on the guest's order: by the order's name and the same token
my $gname = $odoo->model('sale.order')->read_one( $goid, ['name'] )->{name};
if ($s18) {    # the pay pack is proved on Odoo 18 only
    my $payable = eval { run_as( 'visitor', 'pay.payable', order => $gname, access_token => $gtok ) };
    ok( $payable && $payable->{order} eq $gname, 'visitor: pay.payable takes the guest\'s order with the same token' ) or diag msg($@);
    fact( 'pay.payable on the guest order', $payable ? "payable=$payable->{payable} state=$payable->{state}" . ( $payable->{refusal} ? " refusal=$payable->{refusal}" : '' ) : 'none' );
    is( code_of( caught { run_as( 'visitor', 'pay.payable', order => $gname, access_token => 'x' x 36 ) } ), 'refused/not-found', '... and a wrong token is not-found' );
}
my ( $gcp, $gcr ) = go_as( 'visitor', 'shop.confirm', %gt, invite => $T );
ok( $gcr->ok, 'visitor: shop.confirm by token applies' ) or diag explain $gcr->to_hash;
is( $gcr->custom->[0]{returned}{outcome}, 'confirmed', '... confirmed' );
is( $odoo->model('sale.order')->read_one( $goid, ['state'] )->{state}, 'sale', '... and Odoo says it is a sales order' );
is( $gcr->custom->[0]{returned}{invited}, 1, '... the guest\'s address with no account was invited' );
my @gm = caught_mail($GL);
ok( scalar @gm, '... and Odoo\'s own invitation reached the mailcatcher' );
my @gu = @{ users_named($GL) };
push @{ $made59{users} }, map { $_->{id} } @gu;
is( scalar @gu, 1, '... one portal user for the guest\'s address' );
push @{ $made59{partners} }, $gu[0]{partner_id}[0] if @gu;
# the password, the token and the mailed token are in no plan, journal, run file or the audit
{
    my @hits;
    File::Find::find( { wanted => sub { push @hits, $File::Find::name if -f && ( -s $_ ) < 5_000_000 && do { my $t = slurp($_); grep { length $_ && index( $t, $_ ) >= 0 } $PW59, $gtok, $tok } }, no_chdir => 1 }, $tmp );
    is_deeply( \@hits, [], 'no password, guest token or mailed token is in any plan, journal, run file or audit line' );
}
# ---- shop-60: the partner carries the website, the link's validity, an order mail on confirm (docs/specs/shop-60.md) ---------------------------------
# Same mailcatcher and mail server as the shop-59 part above. Logins and partners made are oomu60<stamp>...@shop.example, archived at the end with the
# shop-59 ones and named in the report. The website's domain is set for one test and put back (here and, if the run dies, in the END below).
my $LOGIN60 = sub ($tag) { lc "oomu60$tag$stamp\@shop.example" };
my %made60 = ( domain_was => $web->{domain}, domain_set => 0 );
my $set_domain = sub ($d) { $odoo->model('website')->write( [ $web->{id} ], { domain => $d } ); $made60{domain_set} = 1 };
my $website_id = $web->{id};
# the test is meaningful only where Odoo's own default does not give a new partner a website
my $fid60 = $odoo->model('ir.model.fields')->search( [ [ 'model', '=', 'res.partner' ], [ 'name', '=', 'website_id' ] ], limit => 1 )->[0];
my $defaults60 = $fid60 ? scalar @{ $odoo->model('ir.default')->search( [ [ 'field_id', '=', $fid60 ] ] ) } : -1;
fact( 'ir.default of res.partner.website_id', $defaults60 == 0 ? 'none on this instance, so a partner carries the website only if the pack sets it' : "$defaults60 present: the website checks below are skipped" );
cmp_ok( $fid60 // 0, '>', 0, 'shop-60: res.partner has a website_id field' );
SKIP: {
    skip 'an ir.default of res.partner.website_id exists on this instance: it would hide whether the pack sets the website', 7 if $defaults60 != 0;
    my $A = $LOGIN60->('a');
    my ( undef, $ar ) = go_as( 'visitor', 'shop.signup', name => "OOM Test60 $stamp", email => $A, return_url => $ret_url );
    ok( $ar->ok, 'shop-60 visitor: shop.signup applies' );
    my @ua = @{ users_named($A) };
    push @{ $made59{users} }, map { $_->{id} } @ua;
    push @{ $made59{partners} }, map { $_->{partner_id}[0] } @ua;
    is( scalar @ua, 1, '... one portal user' );
    is( $odoo->model('res.partner')->read_one( $ua[0]{partner_id}[0], ['website_id'] )->{website_id}[0], $website_id, '... its partner reads back with the website' );
    # the link is on the website's own domain
    my $dom = "http://oom60-$stamp.localhost:8099";
    $set_domain->($dom);
    my $B = $LOGIN60->('b');
    my ( undef, $br ) = go_as( 'visitor', 'shop.signup', name => "OOM Test60b $stamp", email => $B, return_url => "$dom/shop/signup-done" );
    ok( $br->ok, 'shop-60 visitor: shop.signup applies with the website\'s domain set' ) or diag explain $br->to_hash;
    my @ub = @{ users_named($B) };
    push @{ $made59{users} }, map { $_->{id} } @ub;
    push @{ $made59{partners} }, map { $_->{partner_id}[0] } @ub;
    my @bm = caught_mail($B);
    my $blink = @bm ? link_of( $bm[0] ) : undef;
    ok( $blink, '... and Odoo\'s mail reached the mailcatcher with a link' );
    ( my $shape60 = $blink // '' ) =~ s/token=[^&]+/token=<held>/;
    fact( 'the mailed link with the website domain set', $shape60 );
    ok( ( $blink // '' ) =~ m{\A\Q$dom\E/web/(?:signup|reset_password)\?}, '... the link is on the website\'s domain' );
    # a guest's partner carries the website too
    my ( undef, $gr ) = go_as( 'visitor', 'shop.guest_basket', email => $LOGIN60->('g'), name => "OOM Guest60 $stamp", street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', lines => [ { variant => $prod{P2}{var}, quantity => '1' } ] );
    my $ge = $gr->custom->[0]{returned};
    push @{ $made59{orders} }, $ge->{order};
    push @{ $made59{partners} }, $ge->{partner};
    is( $odoo->model('res.partner')->read_one( $ge->{partner}, ['website_id'] )->{website_id}[0], $website_id, 'shop-60 visitor: a guest\'s new partner reads back with the website' );
    $odoo->model('website')->write( [ $web->{id} ], { domain => $made60{domain_was} || $F } );
    $made60{domain_set} = 0;
    is( $odoo->model('website')->read_one( $web->{id}, ['domain'] )->{domain} || '', $made60{domain_was} || '', '... the website\'s domain is put back' );
}

# the link's validity: the shorter of Odoo's two settings, or the series' defaults when the login cannot read them
{
    my $reset = $odoo->model('ir.config_parameter')->call( 'get_param', ['auth_signup.reset_password.validity.hours'] );
    my $signup = $odoo->model('ir.config_parameter')->call( 'get_param', ['auth_signup.signup.validity.hours'] );
    fact( 'the settings as the administrator reads them', 'reset ' . ( $reset || 'unset (4)' ) . ', signup ' . ( $signup || 'unset (144)' ) );
    my $C = $LOGIN60->('v');
    my ( undef, $vr ) = go_as( 'visitor', 'shop.signup', name => "OOM Test60v $stamp", email => $C, return_url => $ret_url );
    push @{ $made59{users} }, map { $_->{id} } @{ users_named($C) };
    push @{ $made59{partners} }, map { $_->{partner_id}[0] } @{ users_named($C) };
    my $vh = $vr->custom->[0]{returned}{valid_hours};
    is( $vh, 4, 'shop-60 visitor: the answer carries valid_hours, 4: the series\' default, as the service login cannot read the settings' );
    my ( undef, $kr ) = go_as( 'visitor', 'shop.signup', name => "OOM Test60v $stamp", email => $who{consumer}{login}, return_url => $ret_url );
    is( $kr->custom->[0]{returned}{valid_hours}, $vh, '... and a known address gets the same valid_hours' );
}

# an order mail on confirm: a guest order with notify reaches the mailcatcher, one without does not
{
    my $order60 = sub ($tag) {
        my $addr = $LOGIN60->($tag);
        my ( undef, $r ) = go_as( 'visitor', 'shop.guest_basket', email => $addr, name => "OOM Guest60$tag $stamp", street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', lines => [ { variant => $prod{P1}{var}, quantity => '1' } ] );
        my $e = $r->custom->[0]{returned} // {};
        diag explain $r->to_hash if !$e->{order};
        push @{ $made59{orders} }, $e->{order};
        push @{ $made59{partners} }, $e->{partner};
        my %t = ( order => $e->{order}, access_token => $e->{access_token} );
        my $dm = run_as( 'visitor', 'shop.delivery_methods', %t );
        go_as( 'visitor', 'shop.delivery', carrier => $dm->{rows}[0]{carrier}, %t ) if $dm->{count};
        return ( $addr, \%t );
    };
    my ( $addr_n, $t_n ) = $order60->('n');
    my ( undef, $cn ) = go_as( 'visitor', 'shop.confirm', %$t_n, notify => $T );
    ok( $cn->ok, 'shop-60 visitor: shop.confirm with notify applies' ) or diag explain $cn->to_hash;
    is( $cn->custom->[0]{returned}{outcome}, 'confirmed', '... confirmed' );
    is( $cn->custom->[0]{returned}{notified}, 1, '... and says it notified' );
    { no warnings 'once'; diag 'notify refused: ' . substr( $Odoo::Pack::Shop::Common::LAST_NOTIFY_ERROR // '', 0, 400 ) if !$cn->custom->[0]{returned}{notified} }
    my @nm = caught_mail($addr_n);
    ok( scalar @nm, '... Odoo\'s order confirmation reached the mailcatcher, to the guest' );
    fact( 'the order mail', join '; ', map { "[$_->{Subject}]" } @nm );
    ok( ( grep { ( $_->{Subject} // '' ) =~ /Order|S\d{3,}/i } @nm ), '... it is the order confirmation (its subject names the order)' );
    my ( $addr_o, $t_o ) = $order60->('o');
    my ( undef, $co ) = go_as( 'visitor', 'shop.confirm', %$t_o );
    is( $co->custom->[0]{returned}{outcome}, 'confirmed', 'shop-60 visitor: a guest order confirmed without notify is confirmed' );
    ok( !exists $co->custom->[0]{returned}{notified}, '... with no notified in the answer' );
    select undef, undef, undef, 6;
    is( mail_count($addr_o), 0, '... and nothing reached the mailcatcher' );
}
$made60{done} = 1;
END {
    local $@;
    return if !$odoo || !$stamp || !$web;
    if ( $made60{domain_set} ) {
        eval { $odoo->model('website')->write( [ $web->{id} ], { domain => $made60{domain_was} || $F } ) };
        diag $@ ? "LEFT website domain not restored: $@" : 'shop-60 run: the website\'s domain put back';
    }
    # only the mail rows this run's addresses made
    eval { my $mm = $odoo->model('mail.mail')->search( [ [ 'email_to', 'ilike', "oomu60" ], [ 'email_to', 'ilike', $stamp ] ] ); $odoo->model('mail.mail')->unlink($mm) if @$mm };
}

$made59{fact} = 1;
END {
    local $@;
    return if !$odoo || !$stamp || !defined $mail_server;
    for my $oid ( @{ $made59{orders} } ) {
        my $o = eval { $odoo->model('sale.order')->read_one( $oid, ['state'] ) } or next;
        next if $o->{state} eq 'cancel';
        eval { admin_go( 'sale.cancel', order => $oid ) };
        diag "LEFT sale.order $oid: $@" if $@;
    }
    eval { $odoo->model('res.users')->write( [ grep { $_ } @{ $made59{users} } ], { active => $F } ) };
    diag "LEFT users: $@" if $@;
    eval { $odoo->model('res.partner')->write( [ grep { $_ } @{ $made59{partners} } ], { active => $F } ) };
    diag "LEFT partners: $@" if $@;
    eval { my $mm = $odoo->model('mail.mail')->search( [ [ 'email_to', 'like', "oomu59$stamp" ] ] ); $odoo->model('mail.mail')->unlink($mm) if @$mm };
    eval { $odoo->model('res.partner')->write( [$svc_partner], { email => $svc_email_was || $F } ) } if $svc_partner;
    eval { $odoo->model('ir.mail_server')->unlink( [$mail_server] ) } if $mail_server;
    diag "LEFT ir.mail_server $mail_server: $@" if $@;
    eval { $http->request( 'DELETE', "$MP/api/v1/messages", { headers => { 'Content-Type' => 'application/json' }, content => JSON::PP->new->encode( { IDs => $made59{mail_ids} } ) } ) } if @{ $made59{mail_ids} };
    diag "shop-59 run: users oomu59$stamp* archived, mail server removed";
}

# ---- shop-62: abandoned baskets, oversold after payment, a guest matched to a customer (docs/specs/shop-62.md) --------------------------------------
# shop.abandoned selects quotations older than `days` (at least 1), and no live quotation is a day old, so the run makes its own website
# (oom-test-<stamp>, which holds nothing but this run's quotations), and the selecting plan is made with the test harness's clock two days on
# (the Context's `now`, which no operation takes as a parameter). The apply, the skip of an order written since the plan and the revert are then
# the real thing on quotations the run made; no other order is selected, so none is cancelled that the run did not make. Nothing is set in Odoo to age them.
my %made62 = ( orders => [], partners => [], website => undef, activities => [], tx => [] );
mkdir "$tmp/runs-service";
{
    my $site62 = $odoo->model('website')->create( { name => "oom-test-$stamp", domain => "oom62-$stamp.localhost", warehouse_id => $wh->{id} } );
    $made62{website} = $site62;
    $pw{service} = $svc_pw;
    my $svc_now = sub ( $op, %p ) {
        my $c = ctx_as('service');
        $c->{now} = sub { time + 2 * 86400 };
        return $reg->class_for($op)->new( ctx => $c, params => \%p )->run;
    };
    my $guest62 = sub ( $tag, $variant, $qty, %o ) {
        my $addr = lc "oomu62$tag$stamp\@shop.example";
        my ( undef, $r ) = go_as( 'visitor', 'shop.guest_basket', email => $addr, name => "OOM Guest62$tag $stamp", street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB',
            lines => [ { variant => $variant, quantity => $qty } ], ( $o{website} ? ( website => $o{website} ) : () ) );
        my $e = $r->custom->[0]{returned};
        die 'shop.guest_basket made no order: ' . JSON::PP->new->canonical->encode( $r->to_hash ) if !$e->{order};
        push @{ $made62{orders} },   $e->{order};
        push @{ $made62{partners} }, $e->{partner};
        return { order => $e->{order}, token => $e->{access_token}, partner => $e->{partner}, addr => $addr };
    };
    my @ab = map { $guest62->( "a$_", $prod{P1}{var}, '1', website => $site62 ) } 1 .. 3;
    my $st = sub ($id) { $odoo->model('sale.order')->read_one( $id, ['state'] )->{state} };
    is_deeply( [ map { $st->( $_->{order} ) } @ab ], [qw(draft draft draft)], 'shop-62: three quotations on the run\'s own website' );

    # a payment on the third: Odoo's own pending transaction (where the instance lets this run make one)
    my $tx_ok = 0;
    {
        # 16 and 18 both have payment.provider; 18 also asks the transaction for a payment method
        my ( $pm_model, $pf ) = ( 'payment.provider', 'provider_id' );
        my $id = eval {
            my ($prov) = @{ $odoo->model($pm_model)->search_read( [], ['name'], order => 'id', limit => 1 ) };
            die "no $pm_model on this instance\n" if !$prov;
            my $cur = $odoo->model('res.currency')->search( [ [ 'name', '=', 'GBP' ] ], limit => 1 )->[0] // 1;
            my $pmid = $s18 ? $odoo->model('payment.method')->search( [], limit => 1 )->[0] : undef;
            $odoo->model('payment.transaction')->create( { $pf => $prov->{id}, reference => "oom62-$stamp", amount => 1, currency_id => $cur, partner_id => $ab[2]{partner},
                sale_order_ids => [ [ 6, 0, [ $ab[2]{order} ] ] ], ( $pmid ? ( payment_method_id => $pmid ) : () ), ( operation => 'online_redirect' ) } );
        };
        my $err = $@;
        if ( $id && eval { $odoo->model('payment.transaction')->write( [$id], { state => 'pending' } ); 1 } ) { $tx_ok = 1; push @{ $made62{tx} }, $id }
        else { fact( 'a pending payment.transaction', 'not made on this instance: ' . substr( $err || $@ // '', 0, 200 ) ) }
    }
    ok( $tx_ok, 'shop-62: the third quotation carries a pending payment.transaction (Odoo\'s own)' ) or diag 'the payment part of the selection is not proved on this series';

    my $ab_plan = $svc_now->( 'shop.abandoned', website => $site62, days => 1 );
    my @sel = map { $_->{id} } @{ $ab_plan->changes };
    is_deeply( [ sort { $a <=> $b } @sel ], [ sort { $a <=> $b } map { $_->{order} } @ab[ 0 .. ( $tx_ok ? 1 : 2 ) ] ], 'shop-62: shop.abandoned selects the unpaid quotations of the website' . ( $tx_ok ? ' and not the one with a pending payment' : '' ) );
    is_deeply( [ map { $_->{bucket} } @{ $ab_plan->changes } ], [ ('cancel') x scalar(@sel) ], '... in the bucket cancel' );
    is_deeply( [ map { $st->( $_->{order} ) } @ab ], [qw(draft draft draft)], '... and the plan wrote nothing' );
    is( scalar @{ $svc_now->( 'shop.abandoned', website => $site62, days => 5 )->changes }, 0, '... days 5 selects none of them: they were made a moment ago' );
    for my $who (qw(visitor consumer)) {
        my $wp = run_as( $who, 'shop.abandoned', website => $site62, days => 1 );
        is( $wp->acts_for->{person}, 'none', "shop-63: a request as the $who login runs it with the service credential, for no person (reason $wp->{acts_for}{reason})" );
    }
    # an order written between the plan and the apply is skipped
    $odoo->model('sale.order')->write( [ $ab[1]{order} ], { client_order_ref => "oom62-$stamp" } );
    my ( $ares, $adir ) = apply_as( 'service', $ab_plan );
    ok( $ares->ok, 'shop-62: the apply works' ) or diag explain $ares->to_hash;
    is_deeply( [ map { $st->( $_->{order} ) } @ab ], [ 'cancel', 'draft', ( $tx_ok ? 'draft' : 'cancel' ) ], '... the untouched quotation is cancelled by Odoo\'s own action_cancel, the one written since the plan is skipped, the paid one is not in the plan' );
    my %ret = map { $_->{returned}{order} => $_->{returned} } @{ $ares->custom };
    like( $ret{ $ab[1]{order} }{skipped} // '', qr/written since the plan/, '... the skip says why' );
    is( $odoo->model('sale.order')->search_count( [ [ 'id', 'in', [ map { $_->{order} } @ab ] ] ] ), 3, '... no order was deleted' );
    # the revert is Odoo's own action_draft
    my $rplan = Odoo::Ops::Runner->revert_plan( ctx_as('service'), "$adir/journal.jsonl" );
    my $rdir  = sprintf '%s/runs-service/rev%03d', $tmp, ++$n;
    mkdir $rdir;
    my $rres = Odoo::Ops::Runner->apply( ctx_as('service'), $rplan, dir => $rdir );
    ok( $rres->ok, 'shop-62: the revert works' ) or diag explain $rres->to_hash;
    is( $st->( $ab[0]{order} ), 'draft', '... the cancelled quotation is a draft again' );
    # with a fresh plan the whole of it is cancelled and put back
    my ( $p2, $r2, $d2 ) = ( undef, undef, undef );
    $p2 = $svc_now->( 'shop.abandoned', website => $site62, days => 1 );
    ( $r2, $d2 ) = apply_as( 'service', $p2 );
    is_deeply( [ map { $st->( $_->{order} ) } @ab ], [ ( 'cancel', 'cancel', ( $tx_ok ? 'draft' : 'cancel' ) ) ], '... a second plan and apply cancels both unpaid quotations' );
    fact( 'shop.abandoned', 'selected ' . scalar(@sel) . ' of 3 quotations on the run\'s website; the payment ' . ( $tx_ok ? 'kept one out' : 'part not proved' ) );

    # ---- shop.confirm with paid: a stocked product with less free stock than the line reads back confirmed with one activity
    my $tid5 = $odoo->model('product.template')->create( { name => "$stamp P5 goods", default_code => "$stamp-P5", list_price => 10, ( $s18 ? ( type => 'consu', is_storable => $T ) : ( detailed_type => 'product' ) ),
        sale_ok => $T, is_published => $T, available_threshold => 5, show_availability => $T, allow_out_of_stock_order => $F, taxes_id => [ [ 6, 0, [$vat_in] ] ] } );
    my ($v5) = @{ $odoo->model('product.product')->search( [ [ 'product_tmpl_id', '=', $tid5 ] ] ) };
    $prod{P5} = { code => "$stamp-P5", tmpl => $tid5, var => $v5 };
    set_stock( P5 => 10 );
    my $g5 = $guest62->( 'p', $v5, '6' );
    my %t5 = ( order => $g5->{order}, access_token => $g5->{token} );
    my $confirm_plan = run_as( 'visitor', 'shop.confirm', %t5, paid => $T );
    my $comp_partner = $odoo->model('res.partner')->create( { name => "$stamp Competitor62" } );
    push @{ $made62{partners} }, $comp_partner;
    my $comp = $odoo->model('sale.order')->create( { partner_id => $comp_partner, warehouse_id => $wh->{id}, order_line => [ [ 0, 0, { product_id => $v5, product_uom_qty => 8 } ] ] } );
    push @{ $made62{orders} }, $comp;
    ok( admin_go( 'sale.confirm', order => $comp )->ok, 'shop-62: a competing order for 8 of 10 is confirmed' );
    is( free_of($v5), 2, '... 2 are free, read by hand, and the guest wants 6' );
    my ($pres) = apply_as( 'visitor', $confirm_plan );
    ok( $pres->ok, 'shop-62: shop.confirm with paid applies' ) or diag explain $pres->to_hash;
    my $pret = $pres->to_hash->{custom}[0]{returned};
    is_deeply( [ @$pret{qw(outcome cancelled fully_reserved flagged state)} ], [ 'oversold', 0, 0, 1, 'sale' ], '... the outcome is oversold: not cancelled, flagged 1, confirmed' );
    my ($pl) = grep { $_->{variant} == $v5 } @{ $pret->{lines} };
    is_deeply( [ @$pl{qw(demand reserved short)} ], [ 6, 2, 4 ], '... the line detail is the one short gives: wanted 6, reserved 2, short 4' );
    is( $odoo->model('sale.order')->read_one( $g5->{order}, ['state'] )->{state}, 'sale', '... Odoo holds the order as confirmed' );
    my $acts = $odoo->model('mail.activity')->search_read( [ [ 'res_model', '=', 'sale.order' ], [ 'res_id', '=', $g5->{order} ] ], [ 'summary', 'activity_type_id', 'user_id', 'note' ] );
    push @{ $made62{activities} }, map { $_->{id} } @$acts;
    is( scalar @$acts, 1, '... one mail.activity on the order' );
    is( $acts->[0]{summary}, 'Oversold: paid order short of stock', '... with the summary asked for' );
    like( $acts->[0]{activity_type_id}[1] // '', qr/To.?Do/i, '... of type To Do' );
    like( $acts->[0]{note} // '', qr/short by 4/, '... the note names the quantity' );
    my $so5 = $odoo->model('sale.order')->read_one( $g5->{order}, [ 'user_id', 'team_id' ] );
    fact( 'oversold activity', 'assigned to uid ' . ( $acts->[0]{user_id}[0] // '-' ) . '; the order\'s salesperson ' . ( $so5->{user_id} ? $so5->{user_id}[0] : 'none' ) . ', team ' . ( $so5->{team_id} ? $so5->{team_id}[1] : 'none' ) . ', the service login uid ' . $svc_uid );
    $order{s62_oversold} = $g5->{order};
    $order{s62_competitor} = $comp;

    # ---- shop.guest_match
    my $caddr = lc "oomu62c$stamp\@shop.example";
    my $cust = $odoo->model('res.partner')->create( { name => "$stamp Match Customer", email => $caddr } );
    push @{ $made62{partners} }, $cust;
    my $gm = $guest62->( 'c', $prod{P1}{var}, '1' );
    $odoo->model('res.partner')->write( [ $gm->{partner} ], { email => uc $caddr } );    # Odoo keeps the address as typed; the match is without case
    my %tm = ( order => $gm->{order}, access_token => $gm->{token} );
    my $before = $odoo->model('sale.order')->read_one( $gm->{order}, [qw(partner_id partner_invoice_id partner_shipping_id pricelist_id)] );
    is( run_as( 'visitor', 'shop.guest_match', %tm )->acts_for->{reason}, 'guest-email-confirmed', 'shop-63: shop.guest_match as the visitor login runs with the service credential, reason guest-email-confirmed' );
    is( code_of( caught { run_as( 'service', 'shop.guest_match', order => $gm->{order}, access_token => 'x' x 36 ) } ), 'refused/not-yours', '... a wrong token is refused/not-yours' );
    my ( $mplan, $mres, $mdir ) = ( undef, undef, undef );
    $mplan = run_as( 'service', 'shop.guest_match', %tm );
    ( $mres, $mdir ) = apply_as( 'service', $mplan );
    ok( $mres->ok, '... shop.guest_match applies' ) or diag explain $mres->to_hash;
    my $mret = $mres->custom->[0]{returned};
    is_deeply( [ @$mret{qw(outcome order partner)} ], [ 'matched', $gm->{order}, $cust ], '... one customer holds the address (the case differs): matched, with the customer\'s id' );
    my $after = $odoo->model('sale.order')->read_one( $gm->{order}, [qw(partner_id partner_invoice_id partner_shipping_id pricelist_id message_partner_ids)] );
    is_deeply( [ $after->{partner_id}[0], $after->{partner_invoice_id}[0], $after->{partner_shipping_id}[0] ], [ $cust, $cust, $gm->{partner} ], '... the order\'s partner and invoice address are the customer, its delivery address the guest\'s own' );
    my $gp = $odoo->model('res.partner')->read_one( $gm->{partner}, [qw(parent_id type active street)] );
    is_deeply( [ $gp->{parent_id}[0], $gp->{type}, $gp->{active} ? 1 : 0, $gp->{street} ], [ $cust, 'delivery', 1, '5 Quay St' ], '... the guest\'s partner is a delivery address of the customer, kept, with the address typed' );
    ok( ( grep { $_ == $cust } @{ $after->{message_partner_ids} } ), '... and the customer follows the order' );
    fact( 'guest_match: Odoo\'s own recompute', "pricelist before $before->{pricelist_id}[1], after $after->{pricelist_id}[1]; shipping address kept " . ( $after->{partner_shipping_id}[0] == $gm->{partner} ? 'yes' : 'no' ) );
    unlike( JSON::PP->new->canonical->encode( $mres->to_hash ), qr/Match Customer|\Q$caddr\E/i, '... the result names neither the customer nor the address' );
    # the revert puts both back
    my $rp = Odoo::Ops::Runner->revert_plan( ctx_as('service'), "$mdir/journal.jsonl" );
    my $rd = sprintf '%s/runs-service/gm%03d', $tmp, ++$n;
    mkdir $rd;
    my $rr = Odoo::Ops::Runner->apply( ctx_as('service'), $rp, dir => $rd );
    ok( $rr->ok, 'shop-62: the guest match is reverted' ) or diag explain $rr->to_hash;
    my $back = $odoo->model('sale.order')->read_one( $gm->{order}, [qw(partner_id partner_invoice_id partner_shipping_id)] );
    is_deeply( [ map { $back->{$_}[0] } qw(partner_id partner_invoice_id partner_shipping_id) ], [ ( $gm->{partner} ) x 3 ], '... the order\'s partners are the guest\'s again' );
    my $gp2 = $odoo->model('res.partner')->read_one( $gm->{partner}, [qw(parent_id type)] );
    ok( !$gp2->{parent_id} && $gp2->{type} eq 'contact', '... and the guest\'s partner has no parent and type contact' );
    # a second customer with the address: ambiguous; a guest nobody holds: none
    my $cust2 = $odoo->model('res.partner')->create( { name => "$stamp Match Customer Two", email => $caddr } );
    push @{ $made62{partners} }, $cust2;
    my ( undef, $ares2 ) = go_as( 'service', 'shop.guest_match', %tm );
    is_deeply( [ @{ $ares2->custom->[0]{returned} }{qw(outcome order)} ], [ 'ambiguous', $gm->{order} ], 'shop-62: two customers hold the address: ambiguous, nothing changed' );
    is( $odoo->model('sale.order')->read_one( $gm->{order}, ['partner_id'] )->{partner_id}[0], $gm->{partner}, '... the order is the guest\'s still' );
    my $gn = $guest62->( 'n', $prod{P1}{var}, '1' );
    my ( undef, $nres ) = go_as( 'service', 'shop.guest_match', order => $gn->{order}, access_token => $gn->{token} );
    is_deeply( $nres->custom->[0]{returned}, { outcome => 'none', order => $gn->{order} }, '... a guest nobody holds the address of: none' );
    # a returning guest: two earlier guest orders left guest partners with the address; they are not customers, so the one real customer is matched
    my $raddr = lc "oomu62r$stamp\@shop.example";
    my $cust3 = $odoo->model('res.partner')->create( { name => "$stamp Returning Customer", email => $raddr } );
    push @{ $made62{partners} }, $cust3;
    my @earlier = map { $guest62->( "r$_", $prod{P1}{var}, '1' ) } 1 .. 2;
    $odoo->model('res.partner')->write( [ map { $_->{partner} } @earlier ], { email => $raddr } );
    my $gr = $guest62->( 'rg', $prod{P1}{var}, '1' );
    $odoo->model('res.partner')->write( [ $gr->{partner} ], { email => $raddr } );
    my ( undef, $rres ) = go_as( 'service', 'shop.guest_match', order => $gr->{order}, access_token => $gr->{token} );
    is_deeply( [ @{ $rres->custom->[0]{returned} }{qw(outcome partner)} ], [ 'matched', $cust3 ], 'shop-62: a returning guest with two earlier guest orders and one real customer: matched, not ambiguous' );

    # ================================================================ shop-63 (docs/specs/shop-63.md)
    my $oname = sub ($id) { $odoo->model('sale.order')->read_one( $id, ['name'] )->{name} };
    my $made = sub ( $r ) { my $e = $r->custom->[0]{returned}; push @{ $made62{orders} }, $e->{order}; push @{ $made62{partners} }, $e->{partner} if $e->{partner}; return $e };

    # ---- shop.confirm_paid: a draft order is confirmed once; one Odoo confirmed before the call is read as it stands
    my $cp1 = $guest62->( 'q1', $prod{P1}{var}, '1' );
    my $cpplan = run_as( 'service', 'shop.confirm_paid', order => $oname->( $cp1->{order} ), access_token => $cp1->{token} );
    is( $cpplan->acts_for->{reason}, 'payment-handoff', 'shop-63: shop.confirm_paid is for no person, reason payment-handoff' );
    is( code_of( caught { run_as( 'service', 'shop.confirm_paid', order => $oname->( $cp1->{order} ), access_token => 'x' x 36 ) } ), 'refused/not-yours', '... a wrong token is refused/not-yours' );
    my ($cpres) = apply_as( 'service', $cpplan );
    ok( $cpres->ok, '... a draft order is confirmed' ) or diag explain $cpres->to_hash;
    my $cpr = $cpres->custom->[0]{returned};
    is_deeply( [ @$cpr{qw(outcome state was confirmed_now cancelled)} ], [ 'confirmed', 'sale', 'draft', 1, 0 ], '... confirmed by this call, Odoo holds it as sale' );
    is( $odoo->model('sale.order')->read_one( $cp1->{order}, ['state'] )->{state}, 'sale', '... read back from Odoo' );
    my $cp2 = $guest62->( 'q2', $prod{P1}{var}, '1' );
    ok( admin_go( 'sale.confirm', order => $cp2->{order} )->ok, 'shop-63: an order Odoo confirmed before the call' );
    my ( undef, $cpr2 ) = go_as( 'service', 'shop.confirm_paid', order => $oname->( $cp2->{order} ), access_token => $cp2->{token}, notify => $T );
    my $cpr2r = $cpr2->custom->[0]{returned};
    is_deeply( [ @$cpr2r{qw(outcome was confirmed_now)} ], [ 'confirmed', 'sale', 0 ], '... is read as it stands: confirmed_now 0, action_confirm not run again' );
    ok( !exists $cpr2r->{notified}, '... and notify sends nothing for an order this call did not confirm' );
    # short, paid, confirmed by Odoo first: oversold, one activity, and a repeat makes no second
    my $tid6 = $odoo->model('product.template')->create( { name => "$stamp P6 goods", default_code => "$stamp-P6", list_price => 10, ( $s18 ? ( type => 'consu', is_storable => $T ) : ( detailed_type => 'product' ) ),
        sale_ok => $T, is_published => $T, available_threshold => 5, show_availability => $T, allow_out_of_stock_order => $F, taxes_id => [ [ 6, 0, [$vat_in] ] ] } );
    my ($v6) = @{ $odoo->model('product.product')->search( [ [ 'product_tmpl_id', '=', $tid6 ] ] ) };
    $prod{P6} = { code => "$stamp-P6", tmpl => $tid6, var => $v6 };
    set_stock( P6 => 10 );
    my $g6 = $guest62->( 'q3', $v6, '6' );
    my $comp6p = $odoo->model('res.partner')->create( { name => "$stamp Competitor63" } );
    push @{ $made62{partners} }, $comp6p;
    my $comp6 = $odoo->model('sale.order')->create( { partner_id => $comp6p, warehouse_id => $wh->{id}, order_line => [ [ 0, 0, { product_id => $v6, product_uom_qty => 8 } ] ] } );
    push @{ $made62{orders} }, $comp6;
    ok( admin_go( 'sale.confirm', order => $comp6 )->ok, 'shop-63: a competing order takes 8 of 10' );
    my %t6 = ( order => $oname->( $g6->{order} ), access_token => $g6->{token} );
    my $p6 = run_as( 'service', 'shop.confirm_paid', %t6 );
    my ($r6) = apply_as( 'service', $p6 );
    my $o6 = $r6->custom->[0]{returned};
    is_deeply( [ @$o6{qw(outcome flagged cancelled state confirmed_now)} ], [ 'oversold', 1, 0, 'sale', 1 ], '... short and paid: oversold, flagged, not cancelled' );
    my ($l6) = grep { $_->{variant} == $v6 } @{ $o6->{lines} };
    is_deeply( [ @$l6{qw(demand reserved short)} ], [ 6, 2, 4 ], '... wanted 6, reserved 2, short 4' );
    my ( undef, $r6b ) = go_as( 'service', 'shop.confirm_paid', %t6 );
    my $o6b = $r6b->custom->[0]{returned};
    is_deeply( [ @$o6b{qw(outcome flagged already_flagged confirmed_now)} ], [ 'oversold', 1, 1, 0 ], '... a repeat: oversold, already flagged, not confirmed again' );
    my $acts6 = $odoo->model('mail.activity')->search_read( [ [ 'res_model', '=', 'sale.order' ], [ 'res_id', '=', $g6->{order} ] ], ['summary'] );
    push @{ $made62{activities} }, map { $_->{id} } @$acts6;
    is( scalar @$acts6, 1, '... and still one mail.activity on the order' );
    fact( 'shop.confirm_paid', "draft confirmed once; sale read as it stands; short flagged once and the repeat made no second activity (series $series)" );

    # ---- shop.guest_basket from an email or a phone, with a token of the caller's; shop.guest_address
    my $tokc = "oom63$stamp" . ( 'a' x 30 );
    my ( $gbp, $gbr ) = go_as( 'visitor', 'shop.guest_basket', phone => '0117 496 0' . substr( $stamp, -3 ), lines => [ { variant => $prod{P1}{var}, quantity => '1' } ], access_token => $tokc );
    ok( $gbr->ok, 'shop-63: a guest basket from a phone alone, with the caller\'s token, applies' ) or diag explain $gbr->to_hash;
    my $gb = $made->($gbr);
    my $gbo = $odoo->model('sale.order')->read_one( $gb->{order}, [ 'access_token', 'partner_id' ] );
    is( $gbo->{access_token}, $tokc, '... the quotation carries the caller\'s token' );
    my $gbp1 = $odoo->model('res.partner')->read_one( $gb->{partner}, [qw(name phone email street)] );
    is_deeply( [ $gbp1->{name}, $gbp1->{phone} ], [ ( $gbp1->{phone} ) x 2 ], '... the partner\'s name is the phone' );
    my $oc0 = $odoo->model('sale.order')->search_count( [ [ 'access_token', '=', $tokc ] ] );
    my ( $gbp2, $gbr2 ) = go_as( 'visitor', 'shop.guest_basket', phone => $gbp1->{phone}, lines => [ { variant => $prod{P1}{var}, quantity => '1' } ], access_token => $tokc );
    is_deeply( [ @{ $gbr2->custom->[0]{returned} }{qw(order existing)} ], [ $gb->{order}, 1 ], '... a repeat with the same token answers the same quotation' );
    ok( !exists $gbr2->custom->[0]{returned}{access_token}, '... without the token' );
    is( $odoo->model('sale.order')->search_count( [ [ 'access_token', '=', $tokc ] ] ), $oc0, '... and makes no second order' );
    is( code_of( caught { run_as( 'visitor', 'shop.guest_basket', email => "oomu63z$stamp\@shop.example", lines => [ { variant => $prod{P1}{var}, quantity => '1' } ], access_token => $tokc ) } ), 'refused/token-in-use', '... the token on another guest\'s request is refused/token-in-use' );
    # the address, later
    my %gat = ( order => $gb->{order}, access_token => $tokc );
    my ( $gap, $gar, $gadir );
    $gap = run_as( 'visitor', 'shop.guest_address', %gat, name => "OOM Guest63 $stamp", street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', email => lc "oomu63a$stamp\@shop.example" );
    ( $gar, $gadir ) = apply_as( 'visitor', $gap );
    ok( $gar->ok, 'shop-63: shop.guest_address applies' ) or diag explain $gar->to_hash;
    my $gap1 = $odoo->model('res.partner')->read_one( $gb->{partner}, [qw(name street city zip country_id email)] );
    is_deeply( [ @$gap1{qw(name street city zip)} ], [ "OOM Guest63 $stamp", '5 Quay St', 'Bristol', 'BS1 4AA' ], '... the fields are on the guest\'s own partner' );
    my $gao = $odoo->model('sale.order')->read_one( $gb->{order}, [qw(fiscal_position_id pricelist_id amount_total partner_shipping_id partner_invoice_id)] );
    is( $gar->custom->[0]{returned}{amount_total}, $gao->{amount_total}, '... and the answer carries the totals Odoo holds now' );
    fact( 'guest_address: Odoo\'s recompute', 'fiscal position ' . ( $gao->{fiscal_position_id} ? $gao->{fiscal_position_id}[1] : 'none' ) . ', pricelist ' . $gao->{pricelist_id}[1] );
    $gap = run_as( 'visitor', 'shop.guest_address', %gat, country => 'FR' );
    my ($gar2) = apply_as( 'visitor', $gap );
    ok( $gar2->ok, '... a change of country applies' );
    my $gao2 = $odoo->model('sale.order')->read_one( $gb->{order}, [qw(fiscal_position_id pricelist_id)] );
    fact( 'guest_address: country FR', 'fiscal position ' . ( $gao2->{fiscal_position_id} ? $gao2->{fiscal_position_id}[1] : 'none' ) . ', pricelist ' . $gao2->{pricelist_id}[1] . ' (what Odoo works out from the address on this instance)' );
    is( code_of( caught { run_as( 'consumer', 'shop.guest_address', %gat, street => 'x' ) } ), 'refused/not-yours', '... a customer\'s login is refused/not-yours' );
    my $rpa = Odoo::Ops::Runner->revert_plan( ctx_as('visitor'), "$gadir/journal.jsonl" );
    my $rda = sprintf '%s/runs-visitor/ga%03d', $tmp, ++$n;
    mkdir $rda;
    ok( Odoo::Ops::Runner->apply( ctx_as('visitor'), $rpa, dir => $rda )->ok, '... the first address is reverted' );

    # ---- the basket's version is pay.payable's (18 only: the pay pack is for 18.0)
    my $bv = run_as( 'visitor', 'shop.basket', order => $gb->{order}, access_token => $tokc )->{rows}[0];
    like( $bv->{version}, qr/\Av1:[0-9a-f]{64}\z/, 'shop-63: shop shop.basket answers a version' );
    if ($s18) {
        my $pv = run_as( 'visitor', 'pay.payable', order => $oname->( $gb->{order} ), access_token => $tokc );
        is( $bv->{version}, $pv->{version}, '... and it is the value pay.payable gives for the same order (shop18)' );
    }
    else { fact( 'version', 'pay.payable is for 18.0 only: on 16 the version is the shared code\'s value, not compared with pay' ) }

    # ---- shop.price_lines against shop.basket_from then shop.basket, for each kind of customer
    for my $role (qw(visitor consumer business)) {
        my $rows = [ { variant => $prod{P1}{var}, quantity => '2' }, { variant => $prod{P2}{var}, quantity => '1.5' } ];
        # a basket the run did not make is never touched: a role that holds one is skipped; one the run made is cancelled first
        my %known = map { $_ => 1 } grep { defined } ( values %order, @{ $made62{orders} } );
        my $cur = run_as( $role, 'shop.basket' );
        if ( $cur->{count} ) {
            if ( $known{ $cur->{rows}[0]{order} } ) { admin_go( 'sale.cancel', order => $cur->{rows}[0]{order} ) }
            else { fact( "price_lines vs basket_from as $role", 'skipped: the role holds a basket this run did not make' ); next }
        }
        my $o0 = $odoo->model('sale.order')->search_count( [] );
        my $pr = run_as( $role, 'shop.price_lines', lines => $rows );
        is( $odoo->model('sale.order')->search_count( [] ), $o0, "shop-63: price_lines as $role makes no order" );
        my ( $bfp, $bf ) = go_as( $role, 'shop.basket_from', lines => $rows );
        ok( $bf->ok, '... basket_from applies' );
        # a row basket_from holds is a row error in its own words and is not priced; the rest are priced as the basket's lines are
        my %held = map { $_->{key} => $_->{reason} } grep { $_->{bucket} eq 'unavailable' } @{ $bfp->changes };
        my %perr = map { ( "variant:$_->{variant}" => "$_->{error}{code}: $_->{error}{message}" ) } grep { $_->{error} } @{ $pr->{rows} };
        is_deeply( \%perr, \%held, "... $role: the rows basket_from holds are exactly price_lines' row errors, in the same words" );
        my $b = run_as( $role, 'shop.basket' )->{rows}[0];
        push @{ $made62{orders} }, $b->{order};
        my %bl = map { $_->{variant} => $_ } @{ $b->{lines} };
        my @priced = grep { !$_->{error} } @{ $pr->{rows} };
        is_deeply( [ sort { $a <=> $b } map { $_->{variant} } @priced ], [ sort { $a <=> $b } keys %bl ], "... $role: the priced rows are the basket's lines" );
        is_deeply( [ map { [ @$_{qw(unit_price subtotal total)} ] } @priced ], [ map { [ @{ $bl{ $_->{variant} } }{qw(price_unit price_subtotal price_total)} ] } @priced ], "... $role: each priced row is priced as the basket's line" );
        is_deeply( [ @{ $pr->{totals} }{qw(untaxed tax total)} ], [ @$b{qw(amount_untaxed amount_tax amount_total)} ], "... $role: the totals are the basket's" );
        admin_go( 'sale.cancel', order => $b->{order} );
    }
    my $pe = run_as( 'visitor', 'shop.price_lines', lines => [ { variant => $prod{P1}{var}, quantity => '1' }, { variant => $prod{P4}{var}, quantity => '1' }, { variant => 99999999, quantity => '1' } ] );
    is_deeply( [ map { $_->{error} ? $_->{error}{code} : 'priced' } @{ $pe->{rows} } ], [ 'priced', 'no-longer-available', 'no-longer-available' ], 'shop-63: an unpublished and a missing variant are row errors, the other is priced' );
}

    END {
        local $@;
        return if !$odoo || !$stamp || !$made62{website};
        for my $oid ( @{ $made62{orders} } ) {
            my $o = eval { $odoo->model('sale.order')->read_one( $oid, ['state'] ) } or next;
            next if $o->{state} eq 'cancel';
            eval { admin_go( 'sale.cancel', order => $oid ) };
            diag "LEFT sale.order $oid: $@" if $@;
        }
        eval { $odoo->model('mail.activity')->unlink( $made62{activities} ) } if @{ $made62{activities} };
        eval { $odoo->model('payment.transaction')->write( [ @{ $made62{tx} } ], { state => 'cancel' } ) } if @{ $made62{tx} };
        eval { $odoo->model('res.partner')->write( [ grep { $_ } @{ $made62{partners} } ], { active => $F, website_id => JSON::PP::false } ) };    # a partner holds the website by a foreign key, which stops the unlink
        diag "LEFT partners: $@" if $@;
        eval { $odoo->model('website')->unlink( [ $made62{website} ] ) } if $made62{website};
        diag "LEFT website $made62{website}: $@" if $@;
        diag "shop-62 run: orders cancelled, partners archived, website removed";
    }
# ---- shop-64: free_qty on the catalogue's rows; max_age (the data cache) with the stock always live (docs/specs/shop-64.md) ----------------------------
{
    set_stock( P1 => 20 );
    my ($row) = grep { $_->{template} == $prod{P1}{tmpl} } @{ run_as( consumer => 'shop.catalogue', search => "$stamp P1" )->{rows} };
    my $p = run_as( consumer => 'shop.product', template => $prod{P1}{tmpl} )->{rows}[0];
    is( $row->{free_qty}, $p->{variants}[0]{free_qty}, 'shop-64: free_qty on a catalogue row equals shop.product\'s for the same variant' );
    is( $row->{free_qty}, free_of( $prod{P1}{var} ), '... and is the free stock of the shop\'s warehouse read by hand (20)' );

    # a context with the data cache on, its files in this run's directory; each read a context of its own, as a worker makes one per request
    my $dc = "$tmp/data-cache";
    my $cached_as = sub ( $role, $op, %p ) {
        Odoo::Ops::Trail->reset;
        my $c = Odoo::Ops::Config->load( $conf{$role} );
        my $ctx = Odoo::Ops::Context->new( config => cfg_for( $role, cache => 1, cache_dir => $dc, data_cache => 1 ), credential => { login => $c->get('login'), password => $pw{$role} } );
        return $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    };
    my $read = sub (%p) {
        my $r = $cached_as->( consumer => 'shop.catalogue', search => "$stamp P1", %p );
        my ($x) = grep { $_->{template} == $prod{P1}{tmpl} } @{ $r->{rows} };
        return ( $r, $x );
    };
    my ( $r1, $x1 ) = $read->( max_age => 300 );
    is( $r1->{cached}, 0, 'shop-64: a catalogue read with max_age fills the cache (cached 0)' );
    my ( $r2, $x2 ) = $read->( max_age => 300 );
    is( $r2->{cached}, 1, '... read twice, the second answers cached' );
    is( $r2->{parts}{products}{cached}, 1, '... its products from the cache' );
    is( $r2->{parts}{prices}{cached}, 1, '... and its prices' );
    is_deeply( $r2->{parts}{stock}, { cached => 0, live => 'required' }, '... the stock part live' );
    is( $x2->{price}, $x1->{price}, '... the same price' );
    fact( 'shop-64 max_age', "first cached $r1->{cached}, second cached $r2->{cached} age " . ( $r2->{age} // '-' ) );
    set_stock( P1 => 23 );
    my ( $r3, $x3 ) = $read->( max_age => 300 );
    is( $x3->{free_qty} - $x2->{free_qty}, 3, '... free_qty is live: the 3 added on hand since are seen at once (free_qty is net of what the run\'s orders reserve)' );
    is( $r3->{parts}{products}{cached}, 1, '... while the products still come from the cache' );
    is( $x3->{free_qty}, free_of( $prod{P1}{var} ), '... the figure read by hand' );

    # a write to the product moves the signal: once the signal is looked at again (it is max_age old) the read is fresh
    $odoo->model('product.template')->write( [ $prod{P1}{tmpl} ], { name => "$stamp P1 goods renamed" } );
    sleep 4;
    my ( $r4, $x4 ) = $read->( max_age => 3 );
    is( $r4->{parts}{products}{cached}, 0, 'shop-64: a write to a product moves the signal: the next read of the products is fresh' );
    is( $x4->{name}, "$stamp P1 goods renamed", '... and gives the new name' );
    $odoo->model('product.template')->write( [ $prod{P1}{tmpl} ], { name => "$stamp P1 goods" } );

    # shop.product and shop.categories with max_age: the second answers cached, the stock of the product live
    my $pa = $cached_as->( consumer => 'shop.product', template => $prod{P1}{tmpl}, max_age => 300 );
    my $pb = $cached_as->( consumer => 'shop.product', template => $prod{P1}{tmpl}, max_age => 300 );
    is( $pb->{parts}{products}{cached}, 1, 'shop-64: shop.product read twice with max_age: the second from the cache' );
    is( $pb->{rows}[0]{variants}[0]{free_qty}, free_of( $prod{P1}{var} ), '... with its free_qty live' );
    $cached_as->( consumer => 'shop.categories', counts => 1, max_age => 300 );
    my $cb = $cached_as->( consumer => 'shop.categories', counts => 1, max_age => 300 );
    is( $cb->{parts}{categories}{cached}, 1, 'shop-64: shop.categories read twice with max_age: the second from the cache' );
    # the business customer is never given the consumer's cached price
    my ( $b1 ) = grep { $_->{template} == $prod{P1}{tmpl} } @{ $cached_as->( business => 'shop.catalogue', search => "$stamp P1", max_age => 300 )->{rows} };
    my ( $bl ) = grep { $_->{template} == $prod{P1}{tmpl} } @{ run_as( business => 'shop.catalogue', search => "$stamp P1" )->{rows} };
    is( $b1->{price}, $bl->{price}, 'shop-64: the business customer\'s price under max_age is his own, as the live read gives it' );
}

# ---- what the run made is cancelled and archived -----------------------------------------------------------------------------------------------
END {
    local $@;
    return if !$odoo || !$stamp;
    for my $k ( sort keys %order ) {
        next if $k =~ /address|partner|category/;
        my $id = $order{$k} or next;
        my $o = eval { $odoo->model('sale.order')->read_one( $id, ['state'] ) } or next;
        next if $o->{state} eq 'cancel';
        eval { admin_go( 'sale.cancel', order => $id ) };
        diag "LEFT sale.order $id: $@" if $@;
    }
    for my $k (qw(category_child category_parent category)) { eval { $odoo->model('product.public.category')->unlink( [ $order{$k} ] ) } if $order{$k} }
    eval { $odoo->model('res.partner')->write( [ grep { $_ } @order{qw(consumer_address competitor_partner)} ], { active => $F } ) };
    eval { $odoo->model('product.template')->write( [ map { $_->{tmpl} } values %prod ], { active => $F } ) } if %prod;
    eval { admin_go( 'stock.adjust', reason => "$stamp cleared", rows => [ map { { product => $prod{$_}{code}, location => $stock_name, quantity => '0' } } grep { $prod{$_} } qw(P1 P2 P4 P5 P6) ] ) };
    diag "stamp $stamp: orders cancelled, products archived" . ( $@ ? " (cleanup: $@)" : '' );
}

done_testing;
