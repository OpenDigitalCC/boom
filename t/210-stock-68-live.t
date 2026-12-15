use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock-68 live, on a disposable Odoo (docs/specs/stock-68.md): a seeded two-step chain (the stock-6 dispatch
# fixture: the warehouse set to pick_ship, a lot-tracked product with stock in the bay, a confirmed sale order)
# dispatched with stock.dispatch, which validates the pick and then the delivery while its change names one of
# them. The apply is ok (oom-ops exit 0), lot-totals-internal holds expecting minus the quantity delivered, and the
# journal reports both pickings. Records are stamped st68-NNNNN. Cleanup: the stock left is counted back to zero
# with stock.adjust, the order cancelled (action_cancel with disable_cancel_warning, checked), delivery_steps put
# back, the product archived. FACT lines are what the run saw.
#
#   ODOO_OOM_LIVE_STOCK68=1 ODOO_OOM_OPS_CONF=<ops config with allow_writes = 1> prove -l t/210-stock-68-live.t

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK68=1 to run the live stock-68 checks' if ( $ENV{ODOO_OOM_LIVE_STOCK68} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Client;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $reg  = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'st68-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub journal ($res) { ( Odoo::Ops::Journal->read( $res->to_hash->{journal} ) )[1] }
sub why ($res) { join ' | ', map { $_->{error}{message} // '' } grep { $_->{error} } @{ journal($res) } }
sub fact ($what, $value) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub inv ($res) { ( grep { $_->{name} eq 'lot-totals-internal' } @{ $res->invariants } )[0] }
sub one ($id) { ref $id eq 'ARRAY' ? $id->[0] : $id }
my $T = JSON::PP::true;

my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', 'in', [qw(stock sale_stock product_expiry)] ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'stock, sale_stock and product_expiry are not all installed' if @$mods != 3;

# --- seed: the stock-6 chain -----------------------------------------------------------------------------------
my $stamp = 'st68-' . substr( time, -5 );
my $me = $odoo->model('res.users')->read_one( $odoo->uid, ['email'] );
plan skip_all => 'the acting user has no email address (SA1): a dispatch would be held blocker' if !$me->{email};
my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], [ 'lot_stock_id', 'wh_output_stock_loc_id', 'delivery_steps' ], limit => 1 ) };
my $was_steps = $wh->{delivery_steps};
my $stock = $wh->{lot_stock_id}[0];
my ( $prod, $lot, $so );
END {
    # a run that stopped early: what it seeded is put back the same way
    cleanup() if $prod && !$main::cleaned;
}
$odoo->model('stock.warehouse')->write( $wh->{id}, { delivery_steps => 'pick_ship' } );
$odoo->model('stock.location')->write( $wh->{wh_output_stock_loc_id}[0], { active => $T } );
my $pf   = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => $T );
my %exp  = $pf->{use_expiration_date} ? ( use_expiration_date => $T, expiration_time => 0 ) : ();
$prod = one( $odoo->model('product.product')->create( { name => "$stamp C40", default_code => "$stamp-C40", %kind, tracking => 'lot', %exp, list_price => 10 } ) );
my %co = $odoo->model('stock.lot')->fields->{company_id}{required} ? ( company_id => $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0] ) : ();
$lot = one( $odoo->model('stock.lot')->create( { name => "$stamp-LA", product_id => $prod, %co } ) );
my $lotf = $odoo->model('stock.lot')->fields;
$odoo->model('stock.lot')->write( [$lot], { map { $_ => '2030-01-01 00:00:00' } grep { $lotf->{$_} } qw(expiration_date use_date removal_date alert_date) } );
$odoo->model('stock.quant')->create( { product_id => $prod, location_id => $stock, quantity => 100, lot_id => $lot } );
my $cust = one( $odoo->model('res.partner')->create( { name => "$stamp Customer" } ) );
$so = one( $odoo->model('sale.order')->create( { partner_id => $cust, client_order_ref => $stamp, order_line => [ [ 0, 0, { product_id => $prod, product_uom_qty => 60 } ] ] } ) );
$odoo->model('sale.order')->call( 'action_confirm', [ [$so] ] );
my $order = $odoo->model('sale.order')->read_one( $so, [ 'name', 'picking_ids' ] );
$odoo->model('stock.picking')->call( 'action_assign', [ $order->{picking_ids} ] ) if $series >= 18;
pass("seeded $stamp on Odoo $series: $order->{name}, " . scalar( @{ $order->{picking_ids} } ) . ' picking(s) on confirmation');

sub internal_total () {
    my $t = 0;
    $t += $_->{quantity} for @{ $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $prod ], [ 'location_id.usage', '=', 'internal' ] ], ['quantity'] ) };
    return 0 + sprintf( '%.3f', $t );
}

# --- dispatch: the pick, then the delivery ----------------------------------------------------------------------
my $plan = run_op( 'stock.dispatch', records => [ { key => $order->{name}, values => { order => $order->{name}, date => '2026-12-15', note => "Loading sheet $stamp",
    lines => [ { product => "$stamp-C40", qty => 60, lots => { "$stamp-LA" => 60 } } ] } } ] );
is_deeply( $plan->buckets, { dispatch => 1 }, 'the paper dispatches' ) or diag explain $plan->to_hash->{changes};
my $c = $plan->changes->[0];
is( $c->{vals}{stage}, 'pick', 'staged on the pick' );
fact( 'the change names', "picking $c->{id} (" . ( $c->{vals}{delivery}{pending} ? 'the pick; the delivery is made by validating it' : 'the delivery' ) . ')' );
my $before = internal_total();
my $res = apply($plan);
ok( $res->ok, 'the dispatch applies ok (oom-ops exit 0)' ) or diag why($res), explain $res->invariants;
my $i = inv($res);
ok( $i, 'lot-totals-internal judges the dispatch' );
ok( $i && $i->{ok}, 'and holds' ) or diag explain $res->invariants;
is_deeply( [ @{ $i->{expected} }{qw(change in out)} ], [ -60, 0, 60 ], 'expecting minus the 60 delivered' );
is( internal_total() - $before, -60, 'the internal total fell by 60' );
my $after = $odoo->model('sale.order')->read_one( $so, ['picking_ids'] );
my $pks = $odoo->model('stock.picking')->read( $after->{picking_ids}, [ 'name', 'state' ] );
my ($entry) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($res) };
is_deeply( [ sort { $a <=> $b } map { $_->{id} } @{ $entry->{touched} // [] } ], [ sort { $a <=> $b } @{ $after->{picking_ids} } ], 'the journal reports every picking of the order, pick and delivery' )
    or diag explain [ $entry->{touched}, $pks ];
is_deeply( [ map { $_->{state} } @$pks ], [ ('done') x @$pks ], 'all of them done' ) or diag explain $pks;
fact( 'pickings', join( ', ', map { "$_->{name} $_->{state}" } @$pks ) );
fact( 'invariant', "before $i->{before}{total}, after $i->{after}{total}, expected $i->{expected}{change} (in $i->{expected}{in}, out $i->{expected}{out})" ) if $i;

cleanup();
done_testing;

# --- clean up: stock counted back to zero, the order cancelled, delivery_steps put back, the product archived ------
sub cleanup {
    $main::cleaned = 1;
    my @rows;
    for my $q ( @{ $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $prod ], [ 'location_id.usage', '=', 'internal' ], [ 'quantity', '!=', 0 ] ], [ 'location_id', 'lot_id' ] ) } ) {
        my $loc = $odoo->model('stock.location')->read_one( $q->{location_id}[0], ['complete_name'] )->{complete_name};
        push @rows, { product => "$stamp-C40", location => $loc, lot => "$stamp-LA", quantity => '0' };
    }
    if (@rows) {
        my $adj = apply( run_op( 'stock.adjust', reason => "$stamp: stock counted back to zero", rows => \@rows ) );
        ok( $adj->ok, 'stock.adjust counted ' . scalar(@rows) . ' quant(s) back to zero' ) or diag why($adj);
    }
    is( internal_total(), 0, 'no stock of the run is left in an internal location' );
    if ($so) {
        eval { $odoo->model('sale.order')->call( 'action_cancel', [ [$so] ], context => { disable_cancel_warning => $T } ); 1 } or diag "action_cancel: $@";
        my $st = $odoo->model('sale.order')->read_one( $so, ['state'] )->{state};
        is( $st, 'cancel', 'the order is cancelled' );
        my $open = $odoo->model('stock.move.line')->search_read( [ [ 'product_id', '=', $prod ], [ 'state', 'not in', [ 'done', 'cancel' ] ] ], ['id'] );
        is( scalar @$open, 0, 'nothing of the run is reserved' );
    }
    my $back = eval { $odoo->model('stock.warehouse')->write( $wh->{id}, { delivery_steps => $was_steps } ); 1 };
    ok( $back, "delivery_steps put back to '$was_steps'" ) or diag $@;
    $odoo->model('product.product')->write( [$prod], { active => JSON::PP::false } );
    pass("archived the $stamp product");
    return;
}
