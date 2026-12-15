use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock.dispatch and stock.link_stranded live, on a disposable Odoo. The test
# seeds what it needs under a fresh stamp: the warehouse set to deliver in two
# steps, lot-tracked products with stock in the bay (quants created directly,
# as t/94 does), a customer and confirmed sale orders (so Odoo makes the pick
# and the delivery), then a paper row whose lots differ from what Odoo
# reserved. It dispatches, asserts, then reproduces SA3 by adding a line to the
# done pick by hand and links it. Gated like t/94: an ops config with
# allow_writes = 1 and ODOO_OOM_LIVE_STOCK=1. Cleanup, at the end and in END
# on a run that stops early, as t/210 does: every order cancelled (action_cancel
# with disable_cancel_warning, which also cancels their open pickings and the
# draft invoice), the stock left counted back to zero with stock.adjust,
# delivery_steps and the acting user's email put back, the product and the
# customer archived; a final check that no order, picking or move line of the
# run is left open.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK=1 to run the live stock pack' if ( $ENV{ODOO_OOM_LIVE_STOCK} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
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
    my $dir = tempdir( 'disp-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub journal ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return map { JSON::PP::decode_json($_) } <$jf> }
sub why ($res) { join ' | ', map { $_->{error}{message} // '' } grep { $_->{error} } journal($res) }
my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', 'in', [qw(stock sale_stock product_expiry)] ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'stock, sale_stock and product_expiry are not all installed' if @$mods != 3;

# --- seed ------------------------------------------------------------------------------
my $stamp = 'OOMD' . substr( time, -5 );
my $t0 = time;
my $T = JSON::PP::true;
# what the run made, for the cleanup (declared before END, which closes over them)
my ( $uid, $had_email, $wh, $was_steps, $p1, $cust, @orders, $cleaned );
END {
    # a run that stopped early: what it made is put back the same way
    cleanup() if $odoo && $wh && !$cleaned;
}
# SA1: the acting user needs an email address for a validation that posts
$uid = $odoo->uid;
my $me = $odoo->model('res.users')->read_one( $uid, [ 'email', 'partner_id' ] );
$had_email = $me->{email} ? 1 : 0;
$odoo->model('res.users')->write( $uid, { email => "oom-$stamp\@example.invalid" } ) if !$had_email;
diag( $had_email ? 'the acting user has an email address' : 'the acting user had NO email address; one was written for the run' );

($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], [ 'lot_stock_id', 'wh_output_stock_loc_id', 'delivery_steps' ] ) };
$was_steps = $wh->{delivery_steps};
$odoo->model('stock.warehouse')->write( $wh->{id}, { delivery_steps => 'pick_ship' } );
$odoo->model('stock.location')->write( $wh->{wh_output_stock_loc_id}[0], { active => JSON::PP::true } );
my $stock  = $wh->{lot_stock_id}[0];
my $output = $wh->{wh_output_stock_loc_id}[0];
diag("warehouse delivery_steps was '$was_steps', set to pick_ship");

my $pf = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => JSON::PP::true );
my %exp = $pf->{use_expiration_date} ? ( use_expiration_date => JSON::PP::true, expiration_time => 0 ) : ();
$p1 = $odoo->model('product.product')->create( { name => "$stamp Compost 40L", default_code => "$stamp-C40", %kind, tracking => 'lot', %exp, list_price => 10 } );
my %co = $odoo->model('stock.lot')->fields->{company_id}{required} ? ( company_id => 1 ) : ();
my ( $la, $lb, $lx, $ln ) = map { $odoo->model('stock.lot')->create( { name => "$stamp-$_", product_id => $p1, %co } ) } qw(LA LB LX LN);
my $lots = $odoo->model('stock.lot')->read( [ $la, $lb, $lx, $ln ], [ 'expiration_date', 'create_date' ] );
my %lotrow = map { $_->{id} => $_ } @$lots;
diag( 'new lots expiration_date: ' . join( ', ', map { ( $_->{expiration_date} || 'none' ) . ' (created ' . $_->{create_date} . ')' } @$lots ) );
$odoo->model('stock.lot')->write( $lx, { expiration_date => '2026-01-01 00:00:00' } );
# real dates for the lots meant to be sold: on 19 Odoo asks the expiry wizard for a lot whose removal date has passed although its expiration date is in 2030, and does not reserve it (live); a product made with expiration_time 0 stamps every date with the creation time
my $lotf = $odoo->model('stock.lot')->fields;
$odoo->model('stock.lot')->write( [ $la, $lb ], { map { $_ => '2030-01-01 00:00:00' } grep { $lotf->{$_} } qw(expiration_date use_date removal_date alert_date) } );
my $quant = $odoo->model('stock.quant');
sub put ($product, $lotid, $location, $qty) {
    my $id = $quant->create( { product_id => $product, location_id => $location, quantity => $qty, lot_id => $lotid } );
    return ref $id eq 'ARRAY' ? $id->[0] : $id;
}
put( $p1, $la, $stock, 100 );
put( $p1, $lb, $stock, 100 );
put( $p1, $lx, $stock, 40 );
put( $p1, $ln, $stock, 40 );
$cust = $odoo->model('res.partner')->create( { name => "$stamp Customer" } );
pass("seeded $stamp");

sub order ($name_suffix, $qty) {
    my $so = $odoo->model('sale.order')->create( { partner_id => $cust, client_order_ref => "$stamp-$name_suffix", order_line => [ [ 0, 0, { product_id => $p1, product_uom_qty => $qty } ] ] } );
    push @orders, $so;
    $odoo->model('sale.order')->call( 'action_confirm', [ [$so] ] );
    my $r = $odoo->model('sale.order')->read_one( $so, [ 'name', 'picking_ids', 'order_line' ] );
    # a person presses Check Availability: Odoo 19 left the pick 'confirmed' on some orders until then (live)
    $odoo->model('stock.picking')->call( 'action_assign', [ $r->{picking_ids} ] ) if $series >= 18;
    my $pk = $odoo->model('stock.picking')->read( $r->{picking_ids}, [ 'name', 'state', 'picking_type_id', 'location_id', 'location_dest_id' ] );
    return { id => $so, name => $r->{name}, line => $r->{order_line}[0], pickings => $pk };
}
my $o1 = order( 'A', 100 );
# 16 makes the pick and the delivery on confirmation; from 18 (19 and 18 probed; 17 not) only the pick: a push rule makes the delivery when the pick is validated (live 2026-10-13)
is( scalar @{ $o1->{pickings} }, $series >= 18 ? 1 : 2, $series >= 18 ? 'confirming made the pick only (the delivery comes from a push rule)' : 'confirming made a pick and a delivery (two-step warehouse)' ) or diag explain $o1;
diag( 'pickings: ' . join( ', ', map { "$_->{name} $_->{state}" } @{ $o1->{pickings} } ) );
my ($reserved) = @{ $odoo->model('stock.move.line')->search_read( [ [ 'picking_id', '=', ( grep { $_->{name} =~ /PICK/ } @{ $o1->{pickings} } )[0]{id} ] ], [ 'lot_id' ] ) };
diag( 'Odoo reserved lot ' . ( $reserved && $reserved->{lot_id} ? $reserved->{lot_id}[1] : 'none' ) );

# --- plan ----------------------------------------------------------------------------------
my $rows = [
    { key => $o1->{name}, values => { order => $o1->{name}, date => '2026-09-07', note => "Loading sheet $stamp", lines => [ { product => "$stamp-C40", qty => 60, lots => { "$stamp-LB" => 60 } } ] } },
];
my $plan = run_op( 'stock.dispatch', records => $rows );
is_deeply( $plan->buckets, { dispatch => 1 }, 'the paper that differs from the reservation dispatches' ) or diag explain $plan->to_hash->{changes};
my %pk = map { $_->{key} => $_ } @{ $plan->changes };
my $c = $pk{ 'dispatch:' . $o1->{name} };
is( $c->{vals}{stage}, 'pick', 'staged on the pick' );
is_deeply( [ map { [ $_->{lot_name}, $_->{quantity} ] } @{ $c->{vals}{moves}[0]{portions} } ], [ [ "$stamp-LB", 60 ] ], 'the plan takes the paper lot, not the reserved one' );
is_deeply( $c->{vals}{moves}[0]{changed}, [ "$stamp-LA: system had 100, paper says 0", "$stamp-LB: system had 0, paper says 60" ], 'what changed against the reservation' ) or diag explain $c->{vals}{moves}[0]{changed};

# --- apply ---------------------------------------------------------------------------------------
my $res = apply($plan);
ok( $res->ok, 'dispatch applied' ) or diag why($res);
is( $res->verified, 1, 'read back: both pickings done, qty_delivered at the paper' );
my $after = $odoo->model('sale.order')->read_one( $o1->{id}, [ 'picking_ids', 'order_line' ] );
my $pks = $odoo->model('stock.picking')->read( $after->{picking_ids}, [ 'name', 'state', 'date_done' ] );
is_deeply( [ map { $_->{state} } @$pks ], [ ('done') x scalar @$pks ], 'every picking of the order is done (no backorder left)' ) or diag explain $pks;
is( scalar @$pks, 2, 'and there are two: the remainder was closed with no backorder' );
is_deeply( [ map { substr( $_->{date_done}, 0, 10 ) } @$pks ], [ ('2026-09-07') x 2 ], 'backdated to the paper date' ) or diag explain $pks;
my $sl = $odoo->model('sale.order.line')->read_one( $o1->{line}, [ 'qty_delivered' ] );
is( $sl->{qty_delivered}, 60, 'qty_delivered equals the paper (SC1)' );
my $mv = $odoo->model('stock.move')->search_read( [ [ 'picking_id', 'in', $after->{picking_ids} ] ], [ 'date', 'state' ] );
is_deeply( [ map { substr( $_->{date}, 0, 10 ) } @$mv ], [ ('2026-09-07') x scalar @$mv ], 'moves backdated' ) or diag explain $mv;
my $ml = $odoo->model('stock.move.line')->search_read( [ [ 'picking_id', 'in', $after->{picking_ids} ] ], [ 'date', 'lot_id' ] );
is_deeply( [ map { substr( $_->{date}, 0, 10 ) } @$ml ], [ ('2026-09-07') x scalar @$ml ], 'move lines backdated' ) or diag explain $ml;
is_deeply( [ sort map { $_->{lot_id}[1] } @$ml ], [ ("$stamp-LB") x scalar @$ml ], 'every line carries the paper lot' ) or diag explain $ml;
for my $p (@$pks) {
    my $msg = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'stock.picking' ], [ 'res_id', '=', $p->{id} ], [ 'body', 'ilike', 'Dispatch recorded' ] ], [ 'subtype_id', 'body' ] );
    is( scalar @$msg, 1, "an internal note on $p->{name}" );
    like( $msg->[0]{subtype_id}[1] // '', qr/Note/, 'a note, not a message' );
}
my $quants = $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $p1 ], [ 'location_id.usage', '=', 'internal' ] ], [ 'lot_id', 'quantity' ] );
my %have; $have{ $_->{lot_id}[1] } += $_->{quantity} for @$quants;
is( $have{"$stamp-LB"}, 40, 'LB: 100 - 60 left in the warehouse' );
is( $have{"$stamp-LA"}, 100, 'LA: untouched' );

# --- a second order takes every free unit in its reservation: the paper beyond the stock is a shortfall,
# and a third order's paper for a reserved lot is held `reserved`, naming the pick that holds it
my $o2 = order( 'B', 500 );
my $o6 = order( 'F', 10 );
my $sp = run_op( 'stock.dispatch', records => [
    { key => 'b', values => { order => $o2->{name}, date => '2026-09-07', lines => [ { product => "$stamp-C40", qty => 400, lots => { "$stamp-LA" => 400 } } ] } },
    { key => 'f', values => { order => $o6->{name}, date => '2026-09-07', lines => [ { product => "$stamp-C40", qty => 10, lots => { "$stamp-LA" => 10 } } ] } },
] );
is_deeply( $sp->buckets, { shortfall => 1, reserved => 1 }, 'beyond the stock: shortfall; reserved by the other order: reserved' ) or diag explain $sp->to_hash->{changes};
my %sk = map { $_->{key} => $_ } @{ $sp->changes };
$sk{ 'dispatch:' . $o2->{name} } = $sk{'dispatch:b'};
$sk{ 'dispatch:' . $o6->{name} } = $sk{'dispatch:f'};
like( $sk{ 'dispatch:' . $o2->{name} }{reason}, qr/LA: 300 short of 400/, 'the shortfall says how much (the order holds 100 itself)' ) or diag $sk{ 'dispatch:' . $o2->{name} }{reason};
like( $sk{ 'dispatch:' . $o6->{name} }{reason}, qr/10 of \Q$stamp\E-LA is reserved by WH\/PICK\/\d+/, 'reserved names the pick that holds it' ) or diag $sk{ 'dispatch:' . $o6->{name} }{reason};
$odoo->model('stock.picking')->call( 'do_unreserve', [ [ map { $_->{id} } @{ $o2->{pickings} } ] ] );
$odoo->model('stock.picking')->call( 'do_unreserve', [ [ map { $_->{id} } @{ $o6->{pickings} } ] ] );

# --- expiry: a lot whose expiration equals its creation was never given one (SC4); an expired lot is held, then allowed
my $o3 = order( 'C', 20 );
my $o4 = order( 'D', 20 );
my $ep = run_op( 'stock.dispatch', records => [
    { key => 'ln', values => { order => $o3->{name}, date => '2026-09-08', lines => [ { product => "$stamp-C40", qty => 20, lots => { "$stamp-LN" => 20 } } ] } },
    { key => 'lx', values => { order => $o4->{name}, date => '2026-09-08', lines => [ { product => "$stamp-C40", qty => 20, lots => { "$stamp-LX" => 20 } } ] } },
] );
my $ln_given = $lotrow{$ln}{expiration_date} && $lotrow{$ln}{expiration_date} ne '0' ? 1 : 0;
diag( $ln_given ? 'LN got an expiration date at creation' : 'LN got no expiration date at creation (the product class does not stamp one)' );
is( $ep->buckets->{expired}, 1, 'the expired lot is held' ) or diag explain $ep->buckets;
is( $ep->buckets->{dispatch}, 1, 'the lot without a real expiration is not expired (SC4)' ) or diag explain $ep->buckets;
my $ex = run_op( 'stock.dispatch', records => [ { key => 'lx', values => { order => $o4->{name}, date => '2026-09-08', allow => ['expired'], lines => [ { product => "$stamp-C40", qty => 20, lots => { "$stamp-LX" => 20 } } ] } } ] );
is_deeply( $ex->buckets, { dispatch => 1 }, 'allowed: it dispatches' );
my $exr = apply($ex);
ok( $exr->ok, 'the expired lot dispatched through the expiry wizard' ) or diag why($exr);
sub delivered ($o) { $odoo->model('sale.order.line')->read_one( $odoo->model('sale.order')->read_one( $o->{id}, ['order_line'] )->{order_line}[0], ['qty_delivered'] )->{qty_delivered} }
is( delivered($o4), 20, 'delivered 20' );
my $lnr = apply($ep);
ok( $lnr->ok, 'the lot with a placeholder expiration dispatched: the plan answered the expiry wizard Odoo still asks' ) or diag why($lnr);
is( delivered($o3), 20, 'delivered 20' );

# --- SA4: an order with a draft invoice is held ----------------------------------------------------------
my $o5 = order( 'E', 10 );
my $inv_made = eval {
    my $wiz = $odoo->model('sale.advance.payment.inv')->create( { advance_payment_method => 'delivered' }, context => { active_model => 'sale.order', active_ids => [ $o5->{id} ], active_id => $o5->{id} } );
    1;
};
my $inv = eval {
    my $so5 = $odoo->model('sale.order');
    my $adv = $odoo->model('sale.advance.payment.inv');
    my $w = $adv->create( { advance_payment_method => 'fixed', fixed_amount => 5 }, context => { active_model => 'sale.order', active_ids => [ $o5->{id} ], active_id => $o5->{id} } );
    $w = $w->[0] if ref $w eq 'ARRAY';
    $adv->call( 'create_invoices', [ [$w] ], context => { active_model => 'sale.order', active_ids => [ $o5->{id} ], active_id => $o5->{id} } );
    scalar @{ $so5->read_one( $o5->{id}, ['invoice_ids'] )->{invoice_ids} };
};
diag( $inv ? "draft down-payment invoice made on $o5->{name}" : "no invoice made: $@" );
SKIP: {
    skip 'the draft invoice could not be made', 1 if !$inv;
    my $ip = run_op( 'stock.dispatch', records => [ { key => 'inv', values => { order => $o5->{name}, date => '2026-09-08', lines => [ { product => "$stamp-C40", qty => 10, lots => { "$stamp-LA" => 10 } } ] } } ] );
    is_deeply( $ip->buckets, { invoiced => 1 }, 'an order with an invoice is held (SA4)' ) or diag explain $ip->buckets;
}

# --- stranded: add a line to the done pick by hand (SA3), then link it ----------------------------------
my ($pick) = grep { $_->{name} =~ /PICK/ } @$pks;
my ($delivery) = grep { $_->{name} =~ /OUT/ } @$pks;
my $uom = $odoo->model('product.product')->read_one( $p1, ['uom_id'] )->{uom_id}[0];
my %q = $series >= 17 ? ( quantity => 10, picked => JSON::PP::true ) : ( qty_done => 10 );
my $added = $odoo->model('stock.move.line')->create( { picking_id => $pick->{id}, product_id => $p1, lot_id => $lb, location_id => $stock, location_dest_id => $output, product_uom_id => $uom, %q } );
$added = $added->[0] if ref $added eq 'ARRAY';
my $strand = $odoo->model('stock.move.line')->read_one( $added, [ 'move_id' ] );
my $smove = $odoo->model('stock.move')->read_one( $strand->{move_id}[0], [ 'state', 'sale_line_id', 'move_dest_ids', 'picking_id' ] );
is( $smove->{state}, 'done', 'SA3: the line added to the done pick made a done move' );
ok( !$smove->{sale_line_id}, 'with no sale line' );
ok( !@{ $smove->{move_dest_ids} }, 'and no onward move' );
is( $odoo->model('sale.order.line')->read_one( $o1->{line}, ['qty_delivered'] )->{qty_delivered}, 60, 'qty_delivered did not move' );
my $lp = run_op( 'stock.link_stranded', orders => $o1->{name} );
is_deeply( $lp->buckets, { link => 1 }, 'one link planned' ) or diag explain $lp->to_hash->{changes};
is_deeply( [ @{ $lp->changes->[0]{vals} }{qw(delivered_before delivered_after)} ], [ 60, 70 ], 'the expected delivered quantity after' );
my $lr = apply($lp);
ok( $lr->ok, 'linked' ) or diag why($lr);
is( $lr->verified, 1, 'read back: qty_delivered at its expected quantity' );
is( $odoo->model('sale.order.line')->read_one( $o1->{line}, ['qty_delivered'] )->{qty_delivered}, 70, 'qty_delivered rose by the stranded quantity' );
my $dmoves = $odoo->model('stock.move')->search_read( [ [ 'picking_id', '=', $delivery->{id} ], [ 'state', '=', 'done' ] ], [ 'sale_line_id', 'move_orig_ids', 'date' ] );
my ($linked) = grep { $_->{sale_line_id} && grep { $_ == $smove->{id} } @{ $_->{move_orig_ids} } } @$dmoves;
ok( $linked, 'a done move on the delivery carries the sale line and the stranded move as its origin' );
is( substr( $linked->{date}, 0, 10 ), '2026-09-07', 'dated to the delivery' );
is( scalar @{ $odoo->model('stock.move')->read_one( $smove->{id}, ['move_dest_ids'] )->{move_dest_ids} }, 1, 'and the stranded move has its onward move' );
is_deeply( run_op( 'stock.link_stranded', orders => $o1->{name} )->buckets, { 'no-stranded' => 1 }, 're-plan: nothing stranded' );

cleanup();
diag( sprintf( 'ran %d s', time - $t0 ) );
done_testing;

# --- clean up: the orders cancelled, the stock counted back to zero, the settings put back, nothing of the run left open ----
# Each step is tried on its own so one that fails does not leave the rest; what stays is named LEFT.
sub cleanup {
    $cleaned = 1;
    local $@;
    my $so = $odoo->model('sale.order');
    # cancelling first frees what the open orders reserve, so the count below sees no reservation; the context stops
    # Odoo's confirmation wizard, which a confirmed order would answer and stay confirmed (as in the pay pack)
    for my $id (@orders) {
        my $o = eval { $so->read_one( $id, [ 'name', 'state' ] ) } or next;
        next if $o->{state} eq 'cancel';
        eval { $so->call( 'action_cancel', [ [$id] ], context => { disable_cancel_warning => $T } ); 1 } or diag "LEFT sale.order $o->{name}: $@";
    }
    if (@orders) {
        my $st = eval { $so->read( [@orders], [ 'name', 'state', 'invoice_ids', 'picking_ids' ] ) } // [];
        my @left = grep { $_->{state} ne 'cancel' } @$st;
        is( scalar @left, 0, 'every order of the run is cancelled (' . scalar(@orders) . ')' ) or diag explain [ map { "$_->{name} $_->{state}" } @left ];
        my @inv = map { @{ $_->{invoice_ids} } } @$st;
        if (@inv) {
            my $iv = eval { $odoo->model('account.move')->read( [@inv], [ 'name', 'state' ] ) } // [];
            is_deeply( [ map { $_->{state} } @$iv ], [ ('cancel') x @inv ], 'and its draft invoice with it' ) or diag explain $iv;
        }
        my @pk = map { @{ $_->{picking_ids} } } @$st;
        my $open = @pk ? eval { $odoo->model('stock.picking')->search_read( [ [ 'id', 'in', [@pk] ], [ 'state', 'not in', [ 'done', 'cancel' ] ] ], ['name'] ) } // [] : [];
        is( scalar @$open, 0, 'no picking of the run is left open (' . scalar(@pk) . ' done or cancelled)' ) or diag explain $open;
    }
    if ($p1) {
        # the stock left, counted back to zero (one row per location and lot: stock.adjust refuses a quant counted twice)
        my ( @rows, %seen );
        my $qs = eval { $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $p1 ], [ 'location_id.usage', '=', 'internal' ], [ 'quantity', '!=', 0 ] ], [ 'location_id', 'lot_id' ] ) } // [];
        for my $q (@$qs) {
            next if $seen{ $q->{location_id}[0] }{ $q->{lot_id} ? $q->{lot_id}[0] : 0 }++;
            my $loc = $odoo->model('stock.location')->read_one( $q->{location_id}[0], ['complete_name'] )->{complete_name};
            my $lot = $q->{lot_id} ? $odoo->model('stock.lot')->read_one( $q->{lot_id}[0], ['name'] )->{name} : undef;
            push @rows, { product => "$stamp-C40", location => $loc, ( defined $lot ? ( lot => $lot ) : () ), quantity => '0' };
        }
        if (@rows) {
            my $adj = eval { apply( run_op( 'stock.adjust', reason => "$stamp: stock counted back to zero", rows => \@rows ) ) };
            ok( $adj && $adj->ok, 'stock.adjust counted ' . scalar(@rows) . ' quant(s) back to zero' ) or diag( $adj ? why($adj) : $@ );
        }
        my $left = 0;
        $left += $_->{quantity} for @{ $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $p1 ], [ 'location_id.usage', '=', 'internal' ] ], ['quantity'] ) };
        is( 0 + sprintf( '%.3f', $left ), 0, 'no stock of the run is left in an internal location' );
        my $ml = $odoo->model('stock.move.line')->search_read( [ [ 'product_id', '=', $p1 ], [ 'state', 'not in', [ 'done', 'cancel' ] ] ], ['id'] );
        is( scalar @$ml, 0, 'nothing of the run is reserved' );
    }
    # put the setting back when Odoo allows it (it refuses while the output location holds stock)
    my $back = eval { $odoo->model('stock.warehouse')->write( $wh->{id}, { delivery_steps => $was_steps } ); 1 };
    ok( $back, "delivery_steps put back to '$was_steps'" ) or diag $@;
    if ( defined $had_email && !$had_email ) {
        eval { $odoo->model('res.users')->write( $uid, { email => JSON::PP::false } ); 1 } or diag "LEFT the email written on the acting user: $@";
    }
    eval { $odoo->model('product.product')->write( [$p1], { active => JSON::PP::false } ); 1 } or diag "LEFT product $stamp-C40 active: $@" if $p1;
    eval { $odoo->model('res.partner')->write( [$cust], { active => JSON::PP::false } ); 1 } or diag "LEFT partner $stamp Customer active: $@" if $cust;
    diag("stamp $stamp: cleaned up");
    return;
}
