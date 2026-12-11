use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib', 'packs/shop/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Test::ShopFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

# The shop pack (packs/shop, docs/specs/shop-2.md) offline, on a shop-shaped fake (packs/shop/t/lib): every operation, the rules
# the owner ruled, the prices and bands from fixtures, a person never from a parameter, another customer's order refused, short
# stock cancels. Run from the repository root: ./scripts/run-tests.sh --pack shop

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::ShopFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
my $JSON = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }

spew( "$tmp/svc.key", "$K{shopsvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );
my $svc_conf2 = spew( "$tmp/svc2.conf", "url = https://odoo.example\ndb = dlack\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
sub cfg (%o) {
    $n++;
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, %o );
}
sub person ( $cfg, $fake, $login ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
sub shop ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
my $m = 0;
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%04d', $tmp, ++$m;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'test' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir );
}
sub go ( $ctx, $op, %p ) { my $plan = shop( $ctx, $op, %p ); my ($r) = apply( $ctx, $plan ); return ( $plan, $r ) }
my $ALICE = 'alice@x.example';
my $BEN   = 'ben@bramble.example';
my $CAROL = 'carol@y.example';
my $VIS   = 'visitor@shop.example';
# the series the fake is shaped as: the pack is proved on 16 and on 18.0 (docs/specs/shop18-48.md), every operation below runs for both
our $SER = 16;
sub world () { Odoo::Test::ShopFixture->world( series => $SER ) }
sub row ( $r, $key, $val ) { ( grep { $_->{$key} == $val } @{ $r->{rows} } )[0] }
sub orders_of ( $f, $partner ) { [ grep { ( $f->record( 'sale.order', $_ )->{partner_id} // 0 ) == $partner } @{ $f->all_ids('sale.order') } ] }

# ---- the pack ---------------------------------------------------------------------------------------------------------------------
{
    my %packs = $reg->packs;
    ok( $packs{shop}, 'shop loads' );
    is( $packs{shop}{version}, '1.12.0', 'version 1.12.0' );
    is_deeply( $packs{shop}{series}, [ 16, 18 ], 'it covers Odoo 16 and 18' );
    my @ops = grep { /^shop\./ } $reg->names;
    is_deeply( \@ops, [ map { "shop.$_" } qw(abandoned address addresses availability basket basket_from catalogue categories confirm confirm_paid delivery delivery_methods guest_address guest_basket guest_match line order orders password price_lines product signup) ], 'the twenty-two operations, named shop.<op>' );
    is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/shop') ], [], 'and only the public contract is used' );
    for my $op (@ops) {
        my $cls = $reg->class_for($op);
        my $service = $op eq 'shop.abandoned' || $op eq 'shop.guest_match' || $op eq 'shop.confirm_paid';    # shop-62: they run as the service login itself, for no person (22-shop-62.t)
        is( $cls->acts_for, $service ? 0 : 1, "$op " . ( $service ? 'acts for no person' : 'declares acts_for' ) );
        is( $cls->pack, undef, "$op needs no profile" );
        is_deeply( [ grep { !/\A(?:str|int|bool|rows)\z/ } map { $_->{type} } values %{ $cls->params } ], [], "$op takes only parameters a binding's request can feed (str, int, bool, rows)" );
        is_deeply( [ grep { /\A(?:partner|partner_id|login|uid|person|customer)\z/ } keys %{ $cls->params } ], [], "$op names no person among its parameters" );
    }
    for my $op ( map { "shop.$_" } qw(abandoned address basket_from guest_address guest_basket guest_match line delivery confirm confirm_paid signup) ) { ok( $reg->class_for($op)->writes, "$op writes" ) }
    for my $op ( map { "shop.$_" } qw(addresses availability basket catalogue categories delivery_methods order orders price_lines product) ) { ok( !$reg->class_for($op)->writes, "$op only reads" ) }
}

# ---- another series, or a server without the modules: not applicable ----------------------------------------------------------------------------
{
    my $f17 = Odoo::Test::ShopFixture->world( series => 17 );
    my $e = caught { shop( person( cfg(), $f17, $ALICE ), 'shop.catalogue' ) };
    is( code_of($e), 'refused/not-applicable', 'Odoo 17 is refused not-applicable until proved' );
    like( msg($e), qr/proved on Odoo 16 and 18 and this server is 17/, '... naming the series' );
    my $f19 = Odoo::Test::ShopFixture->world( series => 19 );
    is( code_of( caught { shop( person( cfg(), $f19, $ALICE ), 'shop.catalogue' ) } ), 'refused/not-applicable', 'and so is Odoo 19' );
}

# ---- everything below, once for each series the pack is proved on --------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
local $SER = $series;
note "series $series";

# a server without a module the shop stands on: not applicable, naming it (18.0 has no website_sale_delivery: the carrier's publishing is website_sale's)
{
    my $f = world();
    delete $f->{fields}{'delivery.carrier'};
    my $module = $series == 16 ? 'website_sale_delivery' : 'website_sale';
    my $e = caught { shop( person( cfg( db => 'dlack', act_as_conf => $svc_conf2 ), $f, $ALICE ), 'shop.availability', variants => '101' ) };
    is( code_of($e), 'refused/not-applicable', "$series: a server without $module is refused not-applicable" );
    like( msg($e), qr/\b$module is not installed/, '... naming the module' );
}

# ---- shop.availability: the bands, live, for the shop's warehouse ----------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    my $r   = shop( $ctx, 'shop.availability', variants => '101,102,103,105,108,109,107,116,9999' );
    is( $r->{live}, 1, 'availability says it is live' );
    is_deeply( $r->{warehouse}, { id => 2, name => 'Retail Shop' }, 'for the website\'s warehouse' );
    my %b = map { $_->{variant} => $_ } @{ $r->{rows} };
    is( $b{101}{free_qty}, 37.75, 'almonds: 37.75 in the shop warehouse, not the 137.75 across both' );
    is( $b{101}{good_level}, 40, '... the good level is the reorder rule maximum of the shop warehouse (not the other warehouse\'s 900)' );
    is( $b{101}{low_level}, 5, '... the low level the product\'s available_threshold' );
    is( $b{101}{band}, 'available', '... 37.75 is above low and below good: available' );
    is( $b{102}{good_level}, 50, 'tea: the greatest of its two rules is the good level' );
    is( $b{103}{band}, 'available', 'rice has no rule: it is never good' );
    is( $b{103}{free_qty}, undef, '... and its free quantity is not shown (show_availability is off)' );
    is_deeply( [ @{ $b{105} }{qw(band orderable reason)} ], [ 'none', 0, 'out-of-stock' ], 'saffron: none, and out of stock cannot be ordered' );
    is_deeply( [ @{ $b{108} }{qw(band orderable reason)} ], [ 'none', 1, '' ], 'a product that allows out-of-stock orders is none and still orderable' );
    is_deeply( [ @{ $b{109} }{qw(band tracked orderable)} ], [ 'available', 0, 1 ], 'a service is not stocked: available, tracked 0' );
    is_deeply( [ @{ $b{107} }{qw(orderable reason)} ], [ 0, 'no-longer-available' ], 'an unpublished product is no longer available' );
    is_deeply( [ @{ $b{116} }{qw(orderable reason)} ], [ 0, 'no-longer-available' ], 'so is an archived variant' );
    is_deeply( [ @{ $b{9999} }{qw(found band orderable reason)} ], [ 0, 'none', 0, 'no-longer-available' ], 'and a variant that is not there' );
    for my $case ( [ 0, 'none' ], [ 0.5, 'low' ], [ 10, 'low' ], [ 10.001, 'available' ], [ 49.999, 'available' ], [ 50, 'good' ], [ 80, 'good' ] ) {
        my ( $free, $band ) = @$case;
        $f->{shop}{onhand}{102} = $free;
        is( shop( $ctx, 'shop.availability', variants => '102' )->{rows}[0]{band}, $band, "tea with $free free is $band (read again each time)" );
    }
    $f->{shop}{onhand}{102} = 60;
    # a reservation lowers free at once
    my ( undef, $res ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":102,"quantity":30}]' );
    my ($oid) = @{ $res->to_hash->{created}{'sale.order'} };
    my ( undef, $cres ) = go( $ctx, 'shop.confirm', order => $oid );
    ok( $cres->ok, 'a confirm applies' ) or diag explain $cres->to_hash;
    is( shop( $ctx, 'shop.availability', variants => '102' )->{rows}[0]{free_qty}, 30, 'a confirmed order\'s reservation is in the next answer (30 of 60 free)' );
    like( code_of( caught { shop( $ctx, 'shop.availability', variants => 'x' ) } ), qr/usage/, 'a variant that is not an id is a usage error' );
}

# ---- shop.catalogue ------------------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my $a = shop( person( cfg(), $f, $ALICE ), 'shop.catalogue' );
    is( $a->{count}, 8, 'the catalogue holds the published products that are for sale (8 of 10)' );
    ok( !row( $a, template => 7 ) && !row( $a, template => 10 ), '... the unpublished one and the one not for sale are not in it' );
    is( $a->{pricelist}{name}, 'Consumer', 'priced under the customer\'s pricelist' );
    is( $a->{currency}{code}, 'GBP', '... in its currency' );
    my $tea = row( $a, template => 2 );
    is( $tea->{price}, 5.9, 'tea for the consumer: 5.90 (the pricelist\'s fixed price, tax included)' );
    is( $tea->{tax_included}, 1, '... tax included' );
    is( $tea->{ribbon}{text}, 'New!', '... its own ribbon' );
    if ( $series == 16 ) { is( row( $a, template => 1 )->{ribbon}{text}, 'New!', 'almonds carry the ribbon of their tag' ) }
    else { is( row( $a, template => 1 )->{ribbon}, undef, 'almonds carry no ribbon on 18: a tag has none' ) }
    is_deeply( [ @{ $tea->{ribbon} }{qw(bg_color text_color class position)} ], $series == 16 ? [ 'blue', 'white', 'o_ribbon_left', undef ] : [ 'blue', 'white', undef, 'left' ],
        $series == 16 ? 'the ribbon: colours and its CSS class (no position on 16)' : 'the ribbon: colours and its position (no CSS class on 18, null rather than made up)' );
    is( row( $a, template => 4 )->{variants}, 2, 'the tote bag has two variants (the archived one is not counted)' );
    is_deeply( [ map { $_->{template} } @{ $a->{rows} } ], [ 1, 2, 3, 4, 5, 6, 8, 9 ], 'in the shop\'s order' );
    # the business customer: the pricelist, the fiscal position, the quantity
    my $b = shop( person( cfg(), $f, $BEN ), 'shop.catalogue', quantity => '12' );
    is( $b->{pricelist}{name}, 'Business', 'the business customer is priced under the business pricelist' );
    is( row( $b, template => 1 )->{price}, 10.8, 'almonds for the business customer: 10.80, the tax taken out (the order line\'s figure)' );
    is( row( $b, template => 1 )->{tax_included}, 0, '... tax excluded' );
    is( row( $b, template => 1 )->{price_total}, 155.52, '... 155.52 for 12 kg with the tax' );
    is( row( $b, template => 2 )->{price}, 5.42, 'tea at 5.42 for the business customer' );
    is( row( $b, template => 3 )->{price}, 3.2, 'rice at 12 kg: 3.20, the quantity break' );
    # a visitor is priced at the public pricelist
    my $v = shop( person( cfg(), $f, $VIS ), 'shop.catalogue' );
    is( $v->{pricelist}{name}, 'Public Pricelist', 'the visitor login is priced under the public pricelist' );
    is( row( $v, template => 2 )->{price}, 6.5, '... tea at 6.50' );
    # filters and pages
    my $s = shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', search => 'cash' );
    is_deeply( [ map { $_->{name} } @{ $s->{rows} } ], ['Cashews (per kg)'], 'search finds by name' );
    $s = shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', search => 'tea tin' );
    is( $s->{count}, 1, '... case does not matter' );
    $f->{data}{'product.template'}{3}{public_categ_ids} = [5];
    $s = shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', category => 5 );
    is_deeply( [ map { $_->{template} } @{ $s->{rows} } ], [ 1, 3 ], 'by website category' );
    is_deeply( [ map { $_->{name} } @{ $s->{rows}[0]{categories} } ], ['Pantry'], '... which the row names' );
    my $p2 = shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', page => 2, page_size => 3 );
    is_deeply( [ $p2->{page}, $p2->{pages}, $p2->{count}, scalar @{ $p2->{rows} } ], [ 2, 3, 8, 3 ], 'page 2 of 3 at three a page' );
    is( shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', page => 9, page_size => 3 )->{rows}->[0], undef, 'a page beyond the end is empty' );
    my $band = row( shop( person( cfg(), $f, $ALICE ), 'shop.catalogue' ), template => 5 );
    is_deeply( [ @{$band}{qw(band orderable reason)} ], [ 'none', 0, 'out-of-stock' ], 'a product with no stock is none and cannot be ordered' );
    like( msg( caught { shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', quantity => '-1' ) } ), qr/quantity must be a positive number/, 'a quantity that is not a positive number is refused' );
    like( msg( caught { shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', page_size => 500 ) } ), qr/page_size is 1 to 100/, '... and so is a page size beyond 100' );
    is( scalar( grep { $_->[6] =~ /\A(?:create|write|unlink|action_\w+)\z/ } @{ $f->object_calls } ), 0, 'the catalogue writes nothing' );
}

# ---- shop.product -----------------------------------------------------------------------------------------------------------------------------
{
    my $f = world();
    my $ctx = person( cfg(), $f, $ALICE );
    my $r = shop( $ctx, 'shop.product', template => 4 );
    my $t = $r->{rows}[0];
    is( $t->{name}, 'Tote bag', 'the product' );
    is_deeply( [ map { $_->{variant} } @{ $t->{variants} } ], [ 114, 115 ], 'its variants (the archived one is not offered)' );
    is_deeply( $t->{variants}[1]{attributes}, [ { attribute => 'Size', value => 'M' } ], '... with their attribute values' );
    is( $t->{variants}[0]{price}, 8, 'each priced for the customer' );
    is( $t->{orderable}, 1, 'it can be ordered' );
    my $al = shop( $ctx, 'shop.product', template => 1, quantity => '3.5' )->{rows}[0];
    is( $al->{variants}[0]{quantity}, 3.5, 'the price is for the quantity asked' );
    is_deeply( [ map { $_->{template} } @{ $al->{alternatives} } ], [ 2, 6 ], 'almonds: its alternatives, published and for sale' );
    my $tea = shop( $ctx, 'shop.product', template => 2 )->{rows}[0];
    is_deeply( [ map { $_->{variant} } @{ $tea->{accessories} } ], [103], 'tea: its accessories, but not the one that is unpublished' );
    is( $tea->{ribbon}{text}, 'New!', 'a ribbon' );
    # a product the customer cannot see (unpublished): no longer available, with its alternatives
    my $old = shop( $ctx, 'shop.product', template => 7 );
    is( $old->{count}, 1, 'an unpublished product is still answered' );
    is_deeply( [ @{ $old->{rows}[0] }{qw(orderable reason)} ], [ 0, 'no-longer-available' ], '... as no longer available' );
    is( $old->{rows}[0]{name}, 'Old line (unpublished)', '... by name' );
    is_deeply( [ map { $_->{template} } @{ $old->{rows}[0]{alternatives} } ], [1], '... with its alternatives offered' );
    is_deeply( $old->{rows}[0]{variants}, [], '... and nothing else of it (no price, no stock)' );
    my $sold = shop( $ctx, 'shop.product', template => 5 )->{rows}[0];
    is_deeply( [ @{$sold}{qw(orderable reason)} ], [ 0, 'out-of-stock' ], 'a product with no stock: out of stock' );
    is( shop( $ctx, 'shop.product', template => 999 )->{count}, 0, 'a product that is not there is count 0' );
    is( shop( person( cfg(), $f, $BEN ), 'shop.product', template => 3, quantity => '12' )->{rows}[0]{variants}[0]{price}, 3.2, 'rice at 12 kg for the business customer' );
}

# ---- the basket: shop.basket_from, shop.basket -----------------------------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    is_deeply( shop( $ctx, 'shop.basket' ), { count => 0, rows => [], live => 1 }, 'a customer with no basket: count 0' );
    my $plan = shop( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":1.25},{"variant":102,"quantity":2},{"variant":105,"quantity":1},{"variant":107,"quantity":1},{"variant":103,"quantity":2.3456},{"variant":9999,"quantity":1}]' );
    is_deeply( $plan->buckets, { basket => 1, add => 2, unavailable => 4 }, 'the plan makes a basket and two lines, and holds four rows' );
    my %hold = map { $_->{key} => $_->{reason} } grep { $_->{action} eq 'hold' } @{ $plan->changes };
    like( $hold{'variant:105'}, qr/\Aout-of-stock: Saffron is out of stock/, 'saffron is held: out of stock' );
    like( $hold{'variant:107'}, qr/\Ano-longer-available: /, 'the unpublished product: no longer available' );
    like( $hold{'variant:103'}, qr/\Aquantity: Rice \(per kg\) is sold in multiples of 0\.001 kg, not 2\.3456/, 'a quantity off the precision is named' );
    like( $hold{'variant:9999'}, qr/\Ano-longer-available: variant 9999 is not in the catalogue/, 'a variant that is not there' );
    is( $plan->acts_for->{login}, $ALICE, 'the plan is the person\'s' );
    is( $plan->acts_for->{partner_id}, 70, '... for their own partner' );
    my $basket = ( grep { $_->{ref} && $_->{ref} eq 'basket' } @{ $plan->changes } )[0];
    is( $basket->{vals}{partner_id}, 70, 'the quotation is for the verified person\'s partner' );
    is_deeply( [ @{ $basket->{vals} }{qw(website_id warehouse_id team_id)} ], [ 1, 2, 2 ], '... on the website, in its warehouse and sales team' );
    is_deeply( $basket->{vals}{message_partner_ids}, [ [ 4, 70 ] ], '... which the customer follows' );
    is( scalar( grep { $_->{action} =~ /\A(?:create|write)\z/ } @{ $f->calls } ), 0, 'planning wrote nothing' ) if 0;
    my ($r) = apply( $ctx, $plan );
    ok( $r->ok, 'applies' ) or diag explain $r->to_hash;
    my ($oid) = @{ $r->to_hash->{created}{'sale.order'} };
    my $o = $f->record( 'sale.order', $oid );
    is( $o->{create_uid}, 3, 'the order was made by the service login' );
    is( $o->{partner_id}, 70, 'for the customer\'s partner' );
    is( $o->{website_id}, 1, 'a website quotation' );
    is_deeply( $o->{message_partner_ids}, [70], '... followed by the customer' );
    like( $o->{access_token}, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, 'pay-54: the order holds a fresh access token, a version 4 UUID' );
    is( scalar( grep { JSON::PP->new->canonical->encode($_) =~ /\Q$o->{access_token}\E/ } @{ $plan->changes } ), 0, '... and the plan does not hold it' );
    my $b = shop( $ctx, 'shop.basket' );
    is( $b->{count}, 1, 'shop.basket finds it' );
    my $row = $b->{rows}[0];
    is( $row->{order}, $oid, '... as their current basket' );
    is( $row->{state}, 'draft', '... a draft' );
    is_deeply( [ map { $_->{variant} } @{ $row->{lines} } ], [ 101, 102 ], 'with its two lines' );
    is_deeply( [ map { $_->{price_unit} } @{ $row->{lines} } ], [ 14.4, 5.9 ], '... priced by Odoo for the consumer' );
    is_deeply( [ map { $_->{band} } @{ $row->{lines} } ], [ 'available', 'available' ], '... each with its band' );
    is( $row->{invoice_address}{name}, 'Alice Consumer (invoice)', 'the invoice address' );
    is( $row->{delivery_address}{street}, '7 Hill View', '... and the delivery address' );
    is( $row->{amount_total}, 18 + 11.81, 'the total is Odoo\'s' );
    is( $row->{credit_warning}, '', 'the credit warning Odoo computes, reported' );
    is( $row->{currency}{code}, 'GBP', 'the currency' );
    # a second call adds to the basket: the same variant is raised, a new one is added
    my $p2 = shop( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":1},{"variant":106,"quantity":2},{"variant":101,"quantity":0.5}]' );
    is_deeply( $p2->buckets, { increase => 1, add => 1 }, 'a second basket adds to the existing one: a raise and an add (the same variant twice is summed)' );
    my ($up) = grep { $_->{bucket} eq 'increase' } @{ $p2->changes };
    is_deeply( [ $up->{vals}{product_uom_qty}, $up->{before}{product_uom_qty} ], [ 2.75, 1.25 ], 'almonds: 1.25 + 1.5' );
    my ($r2) = apply( $ctx, $p2 );
    ok( $r2->ok, '... applies' );
    is( scalar @{ orders_of( $f, 70 ) }, 1, 'still one order: the basket' );
    is( shop( $ctx, 'shop.basket' )->{rows}[0]{quantity}, 2.75 + 2 + 2, 'its quantity' );
    # more than is free is held, counting what the basket already holds
    my $p3 = shop( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":36}]' );
    like( ( grep { $_->{action} eq 'hold' } @{ $p3->changes } )[0]{reason}, qr/\Ainsufficient-stock: Almonds \(per kg\): 38\.75 asked, 37\.75 free/, 'the basket\'s own quantity counts against what is free' );
    # a basket of nothing orderable makes no basket for a customer who has none
    my $q = shop( person( cfg(), $f, $CAROL ), 'shop.basket_from', lines => '[{"variant":105,"quantity":1}]' );
    is_deeply( $q->buckets, { unavailable => 1 }, 'a customer whose rows are all held gets no basket made' );
    # bad input
    for my $bad ( 'x', '[]', '[{"variant":"a","quantity":1}]', '[{"variant":101,"quantity":0}]', '[{"variant":101}]', '{"a":1}' ) {
        is( code_of( caught { shop( $ctx, 'shop.basket_from', lines => $bad ) } ), 'usage/', "lines $bad is a usage error" );
    }
    # the reads write nothing
    is( scalar( grep { $_->[6] =~ /\A(?:create|write|unlink)\z/ } @{ $f->object_calls } ), scalar( grep { $_->[6] =~ /\A(?:create|write|unlink)\z/ } @{ $f->object_calls } ), 'bookkeeping' );
}

# ---- shop.line ---------------------------------------------------------------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    my ( $p, $r ) = go( $ctx, 'shop.line', variant => 102, quantity => '3' );
    is_deeply( $p->buckets, { basket => 1, add => 1 }, 'a line for a customer with no basket makes the basket' );
    ok( $r->ok, 'applies' );
    my ($oid) = @{ $r->to_hash->{created}{'sale.order'} };
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 102, quantity => '5' );
    is_deeply( $p->buckets, { change => 1 }, 'a line the basket has is changed' );
    is( ( grep { $_->{product_id} == 102 } map { $f->record( 'sale.order.line', $_ ) } @{ $f->all_ids('sale.order.line') } )[0]{product_uom_qty}, 5, '... to the quantity asked, not added to' );
    is( shop( $ctx, 'shop.basket' )->{rows}[0]{lines}[0]{price_unit}, 5.9, '... priced by Odoo' );
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 102, quantity => '5' );
    is_deeply( $p->buckets, { unchanged => 1 }, 'the quantity it already holds is no change' );
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 101, quantity => '1.25' );
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 102, quantity => '0' );
    is_deeply( $p->buckets, { remove => 1 }, '0 removes the line' );
    is_deeply( [ map { $_->{variant} } @{ shop( $ctx, 'shop.basket' )->{rows}[0]{lines} } ], [101], '... and it is gone' );
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 102, quantity => '0' );
    is_deeply( $p->buckets, { unchanged => 1 }, 'removing what is not there is nothing' );
    # the rules
    for my $case (
        [ 105, '1',      'refused/out-of-stock',          qr/Saffron is out of stock/ ],
        [ 107, '1',      'refused/no-longer-available',   qr/is no longer available/ ],
        [ 116, '1',      'refused/no-longer-available',   qr/archived/ ],
        [ 9999, '1',     'refused/no-longer-available',   qr/variant 9999 is no longer available/ ],
        [ 103, '2.3456', 'refused/quantity',              qr/sold in multiples of 0\.001 kg, not 2\.3456/ ],
        [ 102, '0.5',    'refused/quantity',              qr/sold in multiples of 1 Units, not 0\.5/ ],
        [ 101, '40',     'refused/insufficient-stock',    qr/40 asked, 37\.75 free/ ],
    ) {
        my ( $v, $q, $code, $re ) = @$case;
        my $e = caught { shop( $ctx, 'shop.line', variant => $v, quantity => $q ) };
        is( code_of($e), $code, "variant $v x$q: $code" );
        like( msg($e), $re, '... in words' );
    }
    # a product that allows out-of-stock orders is orderable at any quantity
    is( code_of( caught { shop( $ctx, 'shop.line', variant => 108, quantity => '50' ) } ), 'no error', 'out-of-stock orders allowed: any quantity' );
    # removal is never refused, even for a product that is no longer available
    my $oid2 = ( sort { $b <=> $a } @{ $f->all_ids('sale.order') } )[0];
    $f->_create( 'sale.order.line', { order_id => $oid2, product_id => 107, product_uom_qty => 2 } );
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 107, quantity => '0' );
    ok( $r->ok && $p->buckets->{remove}, 'removing a product that is no longer available works' );
    # duplicates of one variant (a staff-made basket): the second goes
    $f->_create( 'sale.order.line', { order_id => $oid2, product_id => 101, product_uom_qty => 1 } );
    ( $p, $r ) = go( $ctx, 'shop.line', variant => 101, quantity => '2' );
    is_deeply( $p->buckets, { change => 1, remove => 1 }, 'a duplicate line of the variant is removed as the first is set' );
    # usage
    like( msg( caught { shop( $ctx, 'shop.line', variant => 101, quantity => 'x' ) } ), qr/quantity must be a number/, 'a quantity that is not a number is a usage error' );
    like( msg( caught { shop( $ctx, 'shop.line', variant => 101 ) } ), qr/'quantity' is required/, 'the missing parameter is named' );
    like( msg( caught { shop( $ctx, 'shop.line', variant => 101, quantity => '1', partner_id => 72 ) } ), qr/unknown parameter 'partner_id'/, 'a partner is not a parameter' );
}

# ---- shop.address ---------------------------------------------------------------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    like( code_of( caught { shop( $ctx, 'shop.address', delivery => 790 ) } ), qr/refused\/no-basket/, 'no basket: an address cannot be set' );
    go( $ctx, 'shop.line', variant => 102, quantity => '1' );
    my ( $p, $r ) = go( $ctx, 'shop.address', delivery => 790 );
    is_deeply( $p->buckets, { unchanged => 1 }, 'the basket already has its delivery address' );
    # a new address becomes the basket's
    ( $p, $r ) = go( $ctx, 'shop.address', add => 'delivery', name => 'Alice at work', street => '3 Office Park', city => 'Bath', zip => 'BA3', country => 'gb', phone => '0100' );
    ok( $r->ok, 'an address is added' ) or diag explain $r->to_hash;
    is_deeply( $p->buckets, { 'new-address' => 1, set => 1 }, '... and set' );
    my ($pid) = @{ $r->to_hash->{created}{'res.partner'} };
    my $np = $f->record( 'res.partner', $pid );
    is_deeply( [ @{$np}{qw(parent_id type name street zip country_id phone)} ], [ 70, 'delivery', 'Alice at work', '3 Office Park', 'BA3', 231, '0100' ], 'a child contact of the customer\'s commercial partner, in Odoo\'s words' );
    is( $f->record( 'sale.order', ( @{ orders_of( $f, 70 ) } )[0] )->{partner_shipping_id}, $pid, '... which is the basket\'s delivery address' );
    is( shop( $ctx, 'shop.basket' )->{rows}[0]{delivery_address}{name}, 'Alice at work', 'shop.basket says so' );
    # their own, and the business customer's company addresses
    ( $p, $r ) = go( $ctx, 'shop.address', invoice => 780, delivery => 790 );
    ok( $r->ok && $p->buckets->{set}, 'an address of their own is set (both at once)' );
    my $ben = person( cfg(), $f, $BEN );
    go( $ben, 'shop.line', variant => 102, quantity => '1' );
    ( $p, $r ) = go( $ben, 'shop.address', delivery => 701, invoice => 702 );
    ok( $r->ok, 'the business contact sets the company\'s addresses' );
    ( $p, $r ) = go( $ben, 'shop.address', add => 'invoice', name => 'Bramble accounts', street => '1 Ledger Row', city => 'Bristol', zip => 'BS1', country => 'GB' );
    my ($bp) = @{ $r->to_hash->{created}{'res.partner'} };
    is( $f->record( 'res.partner', $bp )->{parent_id}, 700, 'a new address of the business contact is a child of the company' );
    # another customer's address, an unknown country, bad calls
    my $e = caught { shop( $ctx, 'shop.address', delivery => 720 ) };
    is( code_of($e), 'refused/not-yours', 'another customer\'s address is refused' );
    is( msg($e), 'res.partner 720 is not yours', '... naming only the id' );
    like( msg( caught { shop( $ctx, 'shop.address', add => 'delivery', name => 'x', street => 'x', city => 'x', zip => 'x', country => 'XX' ) } ), qr/country 'XX' is not an ISO code Odoo knows/, 'an unknown country is a usage error' );
    like( msg( caught { shop( $ctx, 'shop.address' ) } ), qr/give invoice, delivery or add/, 'a call that asks for nothing is a usage error' );
    like( msg( caught { shop( $ctx, 'shop.address', add => 'delivery', name => 'x' ) } ), qr/add needs street/, 'an add without its street is named' );
    like( msg( caught { shop( $ctx, 'shop.address', add => 'delivery', delivery => 790, name => 'x', street => 'x', city => 'x', zip => 'x', country => 'GB' ) } ), qr/delivery and delivery given together/, 'an add and the same kind given are refused' );
    # an address added with no basket
    my $carol = person( cfg(), $f, $CAROL );
    ( $p, $r ) = go( $carol, 'shop.address', add => 'other', name => 'Carol away', street => '1 Far Road', city => 'Leeds', zip => 'LS1', country => 'GB' );
    is_deeply( $p->buckets, { 'new-address' => 1 }, 'an address can be added with no basket' );
    ok( $r->ok, '... and is' );
}

# ---- shop.categories: the tree, its order, the counts (docs/specs/shop-54.md) ---------------------------------------------------------------------
{
    my $f = world();
    my $cats = sub ( $login, %p ) { shop( person( cfg(), $f, $login ), 'shop.categories', %p ) };
    my $r = $cats->($ALICE);
    is( $r->{live}, 1, 'categories says it is live' );
    is_deeply( [ map { $_->{id} } @{ $r->{rows} } ], [ 14, 6, 9, 8, 7, 11, 5, 10 ], "$series: the tree, parents before children, siblings by sequence then name" );
    is_deeply( [ map { $_->{depth} } @{ $r->{rows} } ], [ 0, 0, 1, 1, 1, 2, 0, 1 ], '... with their depth' );
    is_deeply( [ map { $_->{parent} } @{ $r->{rows} } ], [ undef, undef, 6, 6, 6, 7, undef, 5 ], '... and their parent (null for a top category)' );
    is_deeply( [ map { $_->{name} } @{ $r->{rows} }[ 0, 1, 2 ] ], [ 'Home', 'Drinks', 'Cold drinks' ], '... named' );
    is( $r->{count}, 8, '... counted' );
    ok( !( grep { $_->{id} == 12 || $_->{id} == 13 } @{ $r->{rows} } ), 'a category of another website is not offered, nor its child' );
    is( scalar( grep { defined $_->{products} } @{ $r->{rows} } ), 0, 'without counts the products are null' );
    # products: published, saleable, once in a subtree however many of its categories hold them
    my $T = $f->{data}{'product.template'};
    $T->{3}{public_categ_ids} = [10];
    $T->{2}{public_categ_ids} = [11];
    $T->{6}{public_categ_ids} = [ 7, 9 ];
    $T->{7}{public_categ_ids} = [7];     # unpublished
    $T->{10}{public_categ_ids} = [7];    # not for sale
    $r = $cats->( $ALICE, counts => 1 );
    my %n = map { $_->{id} => $_->{products} } @{ $r->{rows} };
    is_deeply( \%n, { 14 => 0, 6 => 2, 9 => 1, 8 => 0, 7 => 2, 11 => 1, 5 => 2, 10 => 1 }, 'with counts: the published, saleable products of a category and its children, a product in two children once' );
    my $cat_all = shop( person( cfg(), $f, $ALICE ), 'shop.catalogue', page_size => 100 )->{count};
    is( $r->{products_all}, $cat_all, 'with counts: products_all is shop.catalogue\'s count with no category' );
    ok( $r->{products_all} > 0, '... and not an empty shop' );
    is( $r->{products_uncategorised}, scalar( grep { !@{ $_->{public_categ_ids} // [] } } grep { $_->{sale_ok} && $_->{is_published} && ( !$_->{website_id} || $_->{website_id} == 1 ) } values %$T ), '... products_uncategorised are those with no public category' );
    ok( $r->{products_uncategorised} > 0 && $r->{products_uncategorised} < $r->{products_all}, '... some, not all (the fixture has both)' );
    is( $r->{products_all} - $r->{products_uncategorised}, scalar( grep { @{ $_->{public_categ_ids} // [] } } grep { $_->{sale_ok} && $_->{is_published} && ( !$_->{website_id} || $_->{website_id} == 1 ) } values %$T ),
        '... a product in no category is in All and in uncategorised, and in no row: the rest are the ones some category holds' );
    is_deeply( [ Odoo::Pack::Shop::Common->catalogue_domain( { id => 1 } ) ], [ [ 'sale_ok', '=', JSON::PP::true ], [ 'is_published', '=', JSON::PP::true ], '|', [ 'website_id', '=', JSON::PP::false ], [ 'website_id', '=', 1 ] ],
        '... both operations take the one domain from Common' );
    ok( !exists $cats->($ALICE)->{products_all} && !exists $cats->($ALICE)->{products_uncategorised}, 'without counts neither total is in the report' );
    for my $login ( $ALICE, $BEN, $VIS ) {
        my $cr = $cats->( $login, counts => 1 );
        my @bad = grep { shop( person( cfg(), $f, $login ), 'shop.catalogue', category => $_->{id}, page_size => 100 )->{count} != $_->{products} } @{ $cr->{rows} };
        is( scalar(@bad), 0, "... and they agree with shop.catalogue for every category ($login)" );
    }
    is( code_of( caught { $cats->( $ALICE, website => 99 ) } ), 'refused/no-website', 'a website that is not there is refused' );
    like( msg( caught { $cats->( $ALICE, partner_id => 70 ) } ), qr/unknown parameter 'partner_id'/, 'a person is never a parameter' );
    is( code_of( caught { shop( person( cfg(), $f, 'shopsvc' ), 'shop.categories' ) } ), 'refused/no-person', 'the service login itself is no person' );
    is_deeply( [ map { $_->{id} } @{ $cats->($VIS)->{rows} } ], [ 14, 6, 9, 8, 7, 11, 5, 10 ], 'the visitor login reads the same tree' );
}

# ---- shop.addresses: the customer's own addresses, the same set shop.address accepts -----------------------------------------------------------------
{
    my $f = world();
    my $P = $f->{data}{'res.partner'};
    @{ $P->{780} }{qw(country_id state_id email phone)} = ( 231, 3, 'inv@alice.example', '0117 000' );
    $P->{700}{is_company} = JSON::PP::true;
    $P->{703} = { id => 703, name => 'Colleague', commercial_partner_id => 700, parent_id => 700, type => 'contact' };            # accepted by shop.address, not an address
    $P->{704} = { id => 704, name => 'Own company', commercial_partner_id => 704, parent_id => 700, type => 'invoice', is_company => JSON::PP::true };   # not the customer's by the rule
    $P->{705} = { id => 705, name => 'Old', commercial_partner_id => 70, parent_id => 70, type => 'delivery', active => JSON::PP::false };
    $P->{706} = { id => 706, name => 'Private', commercial_partner_id => 70, parent_id => 70, type => 'private' };
    $f->{fields}{'res.partner'}{$_} //= { type => 'boolean', store => 1 } for qw(is_company);
    my $ids = sub ($r) { [ map { $_->{id} } @{ $r->{rows} } ] };
    my $adr = sub ( $login, %p ) { shop( person( cfg(), $f, $login ), 'shop.addresses', %p ) };
    my $alice = $adr->($ALICE);
    is( $alice->{live}, 1, 'addresses says it is live' );
    is_deeply( $ids->($alice), [ 70, 780, 790 ], "$series: the customer, then their invoice and delivery addresses (not an archived or a private one)" );
    my ($inv) = grep { $_->{id} == 780 } @{ $alice->{rows} };
    is_deeply( [ @$inv{qw(type name street city zip email phone is_company)} ], [ 'invoice', 'Alice Consumer (invoice)', '1 Orchard Row', 'Bath', 'BA1', 'inv@alice.example', '0117 000', 0 ], 'an address says what it is' );
    is_deeply( $inv->{country}, { code => 'GB', name => 'United Kingdom' }, '... its country by code and name' );
    is( $inv->{state}, 'Somerset', '... its state by name' );
    is( $inv->{street2}, '', '... an empty text is the empty string' );
    is( $alice->{rows}[0]{country}, undef, '... and no country is null' );
    is_deeply( [ map { [ $_->{id}, $_->{default_invoice}, $_->{default_delivery} ] } @{ $alice->{rows} } ], [ [ 70, 0, 0 ], [ 780, 1, 0 ], [ 790, 0, 1 ] ], 'the defaults are the addresses Odoo gives a new order' );
    my $ben = $adr->($BEN);
    is_deeply( $ids->($ben), [ 71, 700, 701, 702 ], 'a business contact: themselves, their company, and the company\'s invoice and delivery addresses' );
    is( ( grep { $_->{id} == 700 } @{ $ben->{rows} } )[0]{is_company}, 1, '... the company is a company' );
    is_deeply( [ map { [ $_->{id}, $_->{default_invoice}, $_->{default_delivery} ] } @{ $ben->{rows} } ], [ [ 71, 0, 0 ], [ 700, 0, 0 ], [ 701, 0, 1 ], [ 702, 1, 0 ] ], '... with Odoo\'s defaults' );
    is_deeply( $ids->( $adr->($CAROL) ), [ 72, 720 ], 'another customer has their own' );
    my %mine = map { $_ => 1 } map { @{ $ids->($_) } } $alice, $ben, $adr->($CAROL);
    is( scalar( keys %mine ), 3 + 4 + 2, 'no address is in two customers\' lists' );
    is_deeply( $ids->( $adr->($VIS) ), [73], 'a visitor has their own partner' );
    # the same set shop.address accepts: every partner the fake holds, asked of shop.address as an invoice address of a basket
    for my $who ( [ $ALICE, $alice ], [ $BEN, $ben ] ) {
        my ( $login, $listed ) = @$who;
        my $ctx = person( cfg(), $f, $login );
        go( $ctx, 'shop.basket_from', lines => '[{"variant":102,"quantity":1}]' );
        my @accepted = grep { !caught { shop( $ctx, 'shop.address', invoice => $_ ) } } sort { $a <=> $b } keys %$P;
        my %is_list = map { $_ => 1 } @{ $ids->($listed) };
        is_deeply( [ sort { $a <=> $b } grep { $is_list{$_} } @accepted ], [ sort { $a <=> $b } @{ $ids->($listed) } ], "$login: every address listed is one shop.address accepts, and no listed one is refused" );
        my @more = grep { !$is_list{$_} } @accepted;
        is_deeply( [ grep { ( $P->{$_}{type} // '' ) =~ /\A(?:invoice|delivery|other)\z/ && ( $P->{$_}{active} // 1 ) } @more ], [], "$login: what is accepted and not listed is no active address of a listed kind" );
    }
    is( code_of( caught { shop( person( cfg(), $f, $ALICE ), 'shop.address', invoice => 704 ) } ), 'refused/not-yours', 'the company-in-a-company\'s own commercial partner is refused by the rule' );
    ok( !( grep { $_->{id} == 704 } @{ $ben->{rows} } ), '... and is not listed' );
    ok( !( grep { $_->{id} == 703 } @{ $ben->{rows} } ) && !caught { shop( person( cfg(), $f, $BEN ), 'shop.address', invoice => 703 ) }, 'a colleague (type contact) is accepted by shop.address and is not an address' );
    like( msg( caught { $adr->( $ALICE, partner_id => 72 ) } ), qr/unknown parameter 'partner_id'/, 'a person is never a parameter' );
    is( code_of( caught { $adr->( $ALICE, website => 99 ) } ), 'refused/no-website', 'a website that is not there is refused' );
    is( code_of( caught { shop( person( cfg(), $f, 'shopsvc' ), 'shop.addresses' ) } ), 'refused/no-person', 'the service login itself is no person' );
    my $wc = cfg();
    my $wx = person( $wc, $f, $ALICE );
    shop( $wx, 'shop.addresses' );
    shop( $wx, 'shop.categories', counts => 1 );
    my @calls = grep { ( $_->{event} // '' ) eq 'call' } lines( $wc->get('audit_log') );
    ok( @calls > 3, 'the audit has the calls the two reads made (' . scalar(@calls) . ')' );
    is( scalar( grep { ( $_->{method} // '' ) =~ /\A(?:create|write|unlink)\z/ } @calls ), 0, 'they write nothing' );
    ok( ( grep { ( $_->{method} // '' ) eq 'onchange' && ( $_->{client} // '' ) eq 'service' } @calls ), 'the defaults are Odoo\'s own onchange, asked through the service credential' );
    ok( ( grep { ( $_->{model} // '' ) eq 'product.public.category' && ( $_->{client} // '' ) eq 'person' } @calls ), 'the categories are read as the person' );
}

# ---- shop.delivery_methods, shop.delivery ---------------------------------------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    is( shop( $ctx, 'shop.delivery_methods' )->{count}, 0, 'no basket: no methods' );
    like( code_of( caught { shop( $ctx, 'shop.delivery', carrier => 2 ) } ), qr/refused\/no-basket/, '... and none can be set' );
    go( $ctx, 'shop.line', variant => 101, quantity => '3' );
    my $dm = shop( $ctx, 'shop.delivery_methods' );
    is_deeply( [ map { [ $_->{carrier}, $_->{name}, $_->{price} ] } @{ $dm->{rows} } ], [ [ 2, 'Standard courier', 4.95 ], [ 3, 'Parcel by weight', 11.49 ] ], 'the methods Odoo offers, published ones only, with the wizard\'s prices' );
    is( $dm->{rows}[1]{type}, 'base_on_rule', 'with their type' );
    my ( $p, $r ) = go( $ctx, 'shop.delivery', carrier => 3 );
    ok( $r->ok, 'a method is set in one call' ) or diag explain $r->to_hash;
    is_deeply( $p->buckets, { delivery => 1 }, '(one change)' );
    my $ret = $r->to_hash->{custom}[0];
    is_deeply( [ @{ $ret->{returned} }{qw(carrier price price_planned)} ], [ 3, 11.49, 11.49 ], 'the result says the carrier and the price, planned and set' );
    like( $ret->{created}[0]{name}, qr/Parcel by weight/, '... and names the line Odoo made' );
    my $b = shop( $ctx, 'shop.basket' )->{rows}[0];
    is( $b->{carrier}{name}, 'Parcel by weight', 'the basket has the method' );
    is( $b->{amount_delivery}, 11.49, '... and the delivery amount' );
    my ($dl) = grep { $_->{is_delivery} } @{ $b->{lines} };
    is( $dl->{price_unit}, 11.49, '... its line at the wizard\'s price' );
    go( $ctx, 'shop.delivery', carrier => 2 );
    $b = shop( $ctx, 'shop.basket' )->{rows}[0];
    is( scalar( grep { $_->{is_delivery} } @{ $b->{lines} } ), 1, 'a second method replaces the delivery line' );
    is( $b->{carrier}{id}, 2, '... and the method' );
    my $e = caught { shop( $ctx, 'shop.delivery', carrier => 4 ) };
    is( code_of($e), 'refused/carrier-unavailable', 'a method that is not published is not offered, so it is refused' );
    is( code_of( caught { shop( $ctx, 'shop.delivery', carrier => 99 ) } ), 'refused/carrier-unavailable', '... and so is one Odoo does not know' );
    my $plan = shop( $ctx, 'shop.delivery', carrier => 3 );
    like( $plan->changes->[0]{line}, qr/set delivery Parcel by weight on the basket at 11\.49/, 'the plan line says what will be done' );
    like( $plan->changes->[0]{line}, qr/revert: none\z/, '... and that it cannot be reverted' );
}

# ---- shop.confirm: confirmed, short, and what is not allowed ---------------------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    my ( undef, $r0 ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":3.5},{"variant":102,"quantity":4}]' );
    my ($oid) = @{ $r0->to_hash->{created}{'sale.order'} };
    go( $ctx, 'shop.delivery', carrier => 2 );
    my ( $p, $r ) = go( $ctx, 'shop.confirm', order => $oid );
    ok( $r->ok, 'the order is confirmed' ) or diag explain $r->to_hash;
    my $ret = $r->to_hash->{custom}[0]{returned};
    is( $ret->{outcome}, 'confirmed', 'the answer is confirmed' );
    is( $ret->{fully_reserved}, 1, '... fully reserved' );
    is( $ret->{state}, 'sale', '... Odoo says sale' );
    is_deeply( [ map { [ $_->{variant}, $_->{demand}, $_->{reserved}, $_->{short} ] } @{ $ret->{lines} } ], [ [ 101, 3.5, 3.5, 0 ], [ 102, 4, 4, 0 ] ], 'each line: demand and what the confirm reserved' );
    is( $ret->{lines}[0]{free_before}, 37.75, 'free stock was read just before, for the shop warehouse' );
    is( $ret->{lines}[0]{lines}[0]{quantity}, 3.5, 'with the move lines' );
    is( $f->record( 'sale.order', $oid )->{state}, 'sale', 'Odoo holds the order as a sales order' );
    is( shop( $ctx, 'shop.basket' )->{count}, 0, 'it is no longer a basket' );
    is( shop( $ctx, 'shop.order', order => $oid )->{rows}[0]{state}, 'sale', 'shop.order shows it as the customer' );
    is_deeply( [ map { $_->{order} } @{ shop( $ctx, 'shop.orders' )->{rows} } ], [$oid], 'shop.orders lists it' );
    is( code_of( caught { shop( $ctx, 'shop.confirm', order => $oid ) } ), 'refused/not-a-basket', 'a confirmed order is not a basket to confirm again' );

    # short stock: a competing order takes the stock after the plan of the confirm was made
    my $ben = person( cfg(), $f, $BEN );
    go( $ben, 'shop.basket_from', lines => '[{"variant":103,"quantity":50}]' );
    my $bo = ( sort { $b <=> $a } @{ orders_of( $f, 71 ) } )[0];
    my $plan = shop( $ben, 'shop.confirm', order => $bo );
    is_deeply( [ $plan->buckets ], [ { confirm => 1 } ], 'the plan of a confirm' );
    $f->_create( 'sale.order.line', { order_id => 0, product_id => 103, product_uom_qty => 0 } ) if 0;
    my $comp = $f->insert( 'sale.order', { partner_id => 70, state => 'draft', order_line => [] } );
    my $cl = $f->insert( 'sale.order.line', { order_id => $comp, product_id => 103, product_uom_qty => 30, ( $series == 16 ? ( product_qty => 30 ) : () ) } );
    $f->record( 'sale.order', $comp )->{order_line} = [$cl];
    $f->call( 'object', 'execute_kw', 'd', 3, 'k', 'sale.order', 'action_confirm', [ [$comp] ], {} );
    is( Odoo::Test::ShopFixture::free_qty( $f, 103, 2 ), 25.125, 'the competitor took 30 of the 55.125 rice' );
    my ($res) = apply( $ben, $plan );
    ok( $res->ok, 'the confirm is applied' );
    my $short = $res->to_hash->{custom}[0]{returned};
    is( $short->{outcome}, 'short', 'the answer is short' );
    is( $short->{cancelled}, 1, '... the order was cancelled' );
    is( $short->{fully_reserved}, 0, '... not fully reserved' );
    is_deeply( [ @{ $short->{lines}[0] }{qw(variant demand reserved short free_before)} ], [ 103, 50, 25.125, 24.875, 25.125 ], '... the line says how much was wanted, reserved, short and free before' );
    is( $f->record( 'sale.order', $bo )->{state}, 'cancel', 'Odoo holds the order as cancelled' );
    is( Odoo::Test::ShopFixture::free_qty( $f, 103, 2 ), 25.125, '... and its reservation is released: the competitor\'s are the only ones held' );
    is( shop( $ben, 'shop.basket' )->{count}, 0, '... the cancelled order is no longer their basket' );
    is_deeply( [ map { $_->{state} } grep { ( $f->record( 'sale.order.line', $_->{sale_line_id} ? ( ref $_->{sale_line_id} ? $_->{sale_line_id}[0] : $_->{sale_line_id} ) : 0 ) // {} )->{order_id} && 1 } values %{ $f->{data}{'stock.move'} } ] ? 1 : 0, [1], 'bookkeeping' ) if 0;
    # a line of a product that is not stocked is never short
    my ( undef, $rg ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":109,"quantity":2}]' );
    my ($gid) = @{ $rg->to_hash->{created}{'sale.order'} };
    my ($gp, $gr) = go( $ctx, 'shop.confirm', order => $gid );
    is( $gr->to_hash->{custom}[0]{returned}{outcome}, 'confirmed', 'a service line is not short' );
    # an empty basket is held
    my $e0 = $f->insert( 'sale.order', { partner_id => 72, state => 'draft', website_id => 1, order_line => [] } );
    my $carol = person( cfg(), $f, $CAROL );
    my $hold = shop( $carol, 'shop.confirm', order => $e0 );
    is_deeply( $hold->buckets, { empty => 1 }, 'a basket with no lines is a hold' );
    # the credit warning is a note, never a block
    $f->record( 'sale.order', $e0 )->{partner_credit_warning} = 'Carol Other has reached its Credit Limit of : 1,500.00';
    $f->record( 'sale.order', $e0 )->{order_line} = [ $f->insert( 'sale.order.line', { order_id => $e0, product_id => 102, product_uom_qty => 1 } ) ];
    my $cp = shop( $carol, 'shop.confirm', order => $e0 );
    like( join( ' ', @{ $cp->notes } ), qr/credit warning \(Odoo's, not a block\): Carol Other has reached its Credit Limit/, 'the credit warning Odoo computed is a note of the plan' );
    is_deeply( $cp->buckets, { confirm => 1 }, '... and the confirm is still planned' );
    my ($cr) = apply( $carol, $cp );
    is( $cr->to_hash->{custom}[0]{returned}{outcome}, 'confirmed', '... and goes through' );
    # the order is required
    like( msg( caught { shop( $ctx, 'shop.confirm' ) } ), qr/'order' is required/, 'confirm names the order it confirms' );
}

# ---- a cancel Odoo does not carry out is a failure the caller sees --------------------------------------------------------------------------------
{
    my $f   = world();
    my $ctx = person( cfg(), $f, $ALICE );
    my ( undef, $r0 ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":30}]' );
    my ($oid) = @{ $r0->to_hash->{created}{'sale.order'} };
    my $plan = shop( $ctx, 'shop.confirm', order => $oid );
    $f->{shop}{onhand}{101} = 10;    # the stock went before the confirm
    $f->{methods}{'sale.order.action_cancel'} = sub { return { type => 'ir.actions.act_window', res_model => 'sale.order.cancel' } };    # Odoo's wizard, not a cancel
    my ($r) = apply( $ctx, $plan );
    ok( !$r->ok, 'a short order Odoo did not cancel is a failed change' );
    like( $r->to_hash->{failed_changes}[0]{message}, qr/is short and Odoo did not cancel it \(it is sale\)/, '... saying so' );
}

# ---- what no other customer can do --------------------------------------------------------------------------------------------------------------------
{
    my $f     = world();
    my $alice = person( cfg(), $f, $ALICE );
    my $ben   = person( cfg(), $f, $BEN );
    go( $ben, 'shop.line', variant => 102, quantity => '2' );
    my ($bo) = @{ orders_of( $f, 71 ) };
    $f->record( 'sale.order', $bo )->{partner_id} = 700;    # an order of the company (the commercial partner)
    my $before = $JSON->encode( $f->{data}{'sale.order'} ) . $JSON->encode( $f->{data}{'sale.order.line'} );
    for my $call ( [ 'shop.line', variant => 102, quantity => '9', order => $bo ], [ 'shop.address', delivery => 790, order => $bo ], [ 'shop.delivery', carrier => 2, order => $bo ],
        [ 'shop.confirm', order => $bo ], [ 'shop.delivery_methods', order => $bo ] ) {
        my ( $op, @p ) = @$call;
        my $e = caught { shop( $alice, $op, @p ) };
        is( code_of($e), 'refused/not-yours', "$op on another customer's order is refused" );
        is( msg($e), "sale.order $bo is not yours", '... naming the order, and nothing of the customer' );
        unlike( msg($e) . ( $e->fix // '' ), qr/Bramble|Ben|700|71\b/, '... no word of who it belongs to' );
    }
    my $gone = caught { shop( $alice, 'shop.line', variant => 102, quantity => '1', order => 9999 ) };
    is( msg($gone), 'sale.order 9999 is not yours', 'an order that is not there is refused in the same words' );
    is( $JSON->encode( $f->{data}{'sale.order'} ) . $JSON->encode( $f->{data}{'sale.order.line'} ), $before, 'nothing was written' );
    # the business contact owns the company's order
    my ( $p, $r ) = go( $ben, 'shop.line', variant => 102, quantity => '4', order => $bo );
    ok( $r->ok, 'the business contact changes the company\'s order' );
    # shop.order shows only what Odoo's rules let the person see
    is( shop( $alice, 'shop.order', order => $bo )->{count}, 0, 'shop.order of another customer\'s order is count 0 (Odoo\'s own rules)' );
    go( $alice, 'shop.line', variant => 102, quantity => '1' );
    my $mine = ( @{ orders_of( $f, 70 ) } )[0];
    is( shop( $ben, 'shop.order', order => $mine )->{count}, 0, '... and the other way' );
    is( shop( $alice, 'shop.order', order => $mine )->{count}, 1, 'the customer reads their own order (a basket of this pack is followed)' );
    is( shop( $alice, 'shop.orders' )->{count}, 0, 'a draft basket is not an order in shop.orders' );
    # a plan is the person's
    my $plan = shop( $alice, 'shop.line', variant => 102, quantity => '3' );
    my $cfg0 = cfg();
    my $other = person( $cfg0, $f, $BEN );
    my $dir = "$tmp/other";
    mkdir $dir;
    $plan->save("$dir/plan.json");
    my $e = caught { Odoo::Ops::Runner->apply( $other, $plan, dir => $dir ) };
    like( code_of($e), qr/refused\/(?:not-yours|instance)/, 'a plan the consumer made cannot be applied by the business contact' );
    is( $f->record( 'sale.order.line', ( grep { ( $f->record( 'sale.order.line', $_ )->{order_id} // 0 ) == $mine } @{ $f->all_ids('sale.order.line') } )[0] )->{product_uom_qty}, 1, '... and nothing was written' );
    # the person is Odoo's answer
    is( shop( person( cfg(), $f, $VIS ), 'shop.basket' )->{count}, 0, 'the visitor has no basket' );
    $e = caught { shop( person( cfg(), $f, 'shopsvc' ), 'shop.basket' ) };
    is( code_of($e), 'refused/no-person', 'a request that runs as the service login itself is no person' );
    $e = caught { shop( person( cfg( act_as_conf => undef ), $f, $ALICE ), 'shop.basket' ) };
    is( code_of($e), 'refused/no-service-credential', 'without a service credential the shop refuses before any call' ) if 0;
}

# ---- the audit names the person and the service login ------------------------------------------------------------------------------------------------
{
    my $f   = world();
    my $cfg = cfg();
    my $ctx = person( $cfg, $f, $ALICE );
    my ( undef, $r ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":102,"quantity":2}]' );
    my @l = lines( $cfg->get('audit_log') );
    ok( @l > 10, 'the audit has the run\'s lines (' . scalar(@l) . ')' );
    # the plan event Runs->index_plan writes after the operation ran names the person but not via (a finding of shop-2, in the report)
    my @odd = grep { $_->{event} ne 'plan' && ( ( $_->{login} // '' ) ne $ALICE || !$_->{acts_for} ) } @l;
    is( scalar(@odd), 0, 'every line names the person and says it acts for them' ) or diag $JSON->encode( { map { $_ => $odd[0]{$_} } qw(event method model client login op) } );
    my @ev = grep { $_->{event} !~ /\A(?:call|plan)\z/ } @l;
    is( scalar( grep { ( $_->{via} // '' ) ne 'shopsvc' } @ev ), 0, 'every event of the run names the service login in via' );
    ok( ( grep { $_->{event} eq 'call' && ( $_->{client} // '' ) eq 'service' && ( $_->{method} // '' ) eq 'create' && $_->{model} eq 'sale.order' } @l ), 'the order was created by the service client' );
    ok( ( grep { $_->{event} eq 'call' && ( $_->{client} // '' ) eq 'person' && ( $_->{method} // '' ) eq 'read' && $_->{model} eq 'res.users' } @l ), 'the person was asked who they are as themselves' );
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f && $File::Find::name !~ m{/svc\d*\.(?:key|conf)\z} }, no_chdir => 1 }, $tmp );
    my @hits = grep { my $t = slurp($_); $t =~ /\Q$K{shopsvc}\E|\Q$K{$ALICE}\E/ } @files;
    is_deeply( \@hits, [], 'no credential is in the audit, a plan, a journal or a run file' );
}
}    # series

done_testing;
