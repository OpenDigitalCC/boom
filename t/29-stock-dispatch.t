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
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Profile;
use Odoo::Ops::Stock::Validate;

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, %params) { $reg->class_for('stock.dispatch')->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub journal ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return map { JSON::PP::decode_json($_) } <$jf> }
sub why ($res) { join ' | ', map { $_->{error}{message} // '' } grep { $_->{error} } journal($res) }
sub qty ($fake, $id) { $fake->record( 'stock.quant', $id )->{quantity} }
sub row (%v) { +{ key => $v{order}, values => { date => '2026-09-07', note => 'Loading sheet 2026-09-07', %v } } }
sub fresh () {
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    return $fake;
}
sub c40_p30 ($fake, $name = 'S00123') {
    return Odoo::Test::StockFixture::add_order( $fake, name => $name, lines => [ [ 1, 120 ], [ 2, 10 ] ],
        reserve => { 1 => [ [ 101, 40 ], [ 102, 80 ] ], 2 => [ [ 107, 10 ] ] } );
}
sub paper_ok () { ( lines => [ { product => 'C40', qty => 120, lots => { LA => 70, LB => 50 } }, { product => 'P30', qty => 10, lots => { L9 => 10 } } ] ) }

ok( $reg->class_for('stock.dispatch'), 'stock.dispatch is registered' );

# --- the plan of one order ----------------------------------------------------------
my $fake = fresh();
my $o = c40_p30($fake);
$fake->record( 'stock.quant', 103 )->{reserved_quantity} = 20;    # another move holds the loose LB
my $plan = run_op( $fake, records => [ row( order => 'S00123', paper_ok() ) ] );
is_deeply( $plan->buckets, { dispatch => 1 }, 'one order, one dispatch' ) or diag explain $plan->to_hash->{changes};
my $c = $plan->changes->[0];
is( $c->{action}, 'custom', 'a custom change' );
is( $c->{kind}, 'dispatch', 'of kind dispatch' );
like( $c->{irreversible}, qr/return/, 'irreversible, with the way out' );
like( $c->{reason}, qr/^S00123 2026-09-07: C40 120 \(LA=70, LB=50\); P30 10 \(L9=10\) on WH\/PICK\/00123 then WH\/OUT\/00123/, 'the reason is one line a person reads' ) or diag $c->{reason};
my $v = $c->{vals};
is( $v->{stage}, 'pick', 'staged on the pick' );
my ($c40) = grep { $_->{product_code} eq 'C40' } @{ $v->{moves} };
my @take = map { [ $_->{lot_name}, $_->{quantity}, $_->{package_name}, $_->{location} ] } @{ $c40->{portions} };
is_deeply( \@take, [ [ 'LA', 40, undef, 1 ], [ 'LA', 30, 'PAL-11', 5 ], [ 'LB', 50, 'PAL-12', 1 ] ],
    'LA: the stock the move reserves, loose first then the package, 30 of it taken loose from PAL-11; LB: the free package, not the loose quant another move reserved' )
    or diag explain \@take;
is( $c40->{delivered_after}, 120, 'expected delivered after is the paper quantity' );
is_deeply( [ map { [ $_->{lot_name}, $_->{quantity}, $_->{location}, $_->{package} ] } @{ $c40->{out_lines} } ], [ [ 'LA', 70, 3, undef ], [ 'LB', 50, 3, undef ] ],
    'the delivery takes the same lots, loose, from output' );
is_deeply( $c40->{changed}, [ 'LA: system had 120, paper says 70', 'LB: system had 0, paper says 50' ], 'what changed against the system, per lot' ) or diag explain $c40->{changed};
is( $plan->changes->[0]{before}{state}, 'waiting', 'the delivery state is the before-image' );

# SE4: the same lot in output never counts for a pick
my $se4 = fresh();
c40_p30( $se4, 'S00123' );
my $plan_se4 = run_op( $se4, records => [ row( order => 'S00123', lines => [ { product => 'C40', qty => 120, lots => { LA => 120 } }, { product => 'P30', qty => 10, lots => { L9 => 10 } } ] ) ] );
my ($m_se4) = grep { $_->{product_code} eq 'C40' } @{ $plan_se4->changes->[0]{vals}{moves} };
is( ( grep { $_->{location} == 3 } @{ $m_se4->{portions} } ) + 0, 0, 'SE4: the 25 of LA in WH/Output are not drawn by the pick' );

# --- every hold -----------------------------------------------------------------------
my $h = fresh();
$fake = $h;
$h->record( 'stock.quant', 103 )->{reserved_quantity} = 20;
$h->insert( 'stock.move.line', { id => 50, product_id => 1, lot_id => 5, location_id => 1, location_dest_id => 3, reserved_uom_qty => 20, qty_done => 0, picking_id => 1, state => 'assigned' } );
my $add = sub (%o) { Odoo::Test::StockFixture::add_order( $h, %o ) };
c40_p30( $h, 'S00123' );
$add->( name => 'S00200', lines => [ [ 1, 10 ] ], invoices => 1 );
$add->( name => 'S00300', lines => [ [ 1, 10 ] ], extra_out => 1 );
$add->( name => 'S00400', lines => [ [ 1, 25 ] ], pick_state => 'done' );
$add->( name => 'S00401', lines => [ [ 1, 25 ] ], pick_state => 'done' );
$add->( name => 'S00500', lines => [ [ 1, 10 ] ] );
$add->( name => 'S00600', lines => [ [ 1, 10 ] ] );
$add->( name => 'S00700', lines => [ [ 1, 100 ] ] );
$add->( name => 'S00701', lines => [ [ 1, 100 ] ] );
$add->( name => 'S00800', lines => [ [ 1, 100 ] ] );
$add->( name => 'S00900', lines => [ [ 1, 30 ] ] );
$add->( name => 'S00901', lines => [ [ 1, 30 ] ] );
$add->( name => 'S00902', lines => [ [ 1, 10 ] ] );
$add->( name => 'S01000', lines => [ [ 1, 10 ] ] );
my $s11 = $add->( name => 'S01100', lines => [ [ 1, 40 ] ], reserve => { 1 => [ [ 101, 40 ] ] } );
my $line = ( sort { $a <=> $b } keys %{ $h->{data}{'stock.move.line'} } )[-1];
@{ $h->record( 'stock.move.line', $line ) }{qw(write_uid write_date)} = ( 9, '2026-10-04 11:00:00' );
my $s12 = $add->( name => 'S01200', lines => [ [ 1, 10 ] ] );
$h->record( 'stock.picking', $s12->{delivery} )->{state} = 'done';
$h->insert( 'sale.order', { name => 'S01300', state => 'sale', partner_id => 1, picking_ids => [], order_line => [], invoice_ids => [] } );
$add->( name => 'S01400', lines => [ [ 1, 10 ] ] );

my @rows = (
    row( order => 'S00123', paper_ok() ),
    row( order => 'S99999', lines => [ { product => 'C40', qty => 1, lots => { LA => 1 } } ] ),
    row( order => 'S00200', lines => [ { product => 'C40', qty => 10, lots => { LA => 10 } } ] ),
    row( order => 'S00300', lines => [ { product => 'C40', qty => 10, lots => { LA => 10 } } ] ),
    row( order => 'S00400', lines => [ { product => 'C40', qty => 25, lots => { LA => 25 } } ] ),
    row( order => 'S00401', lines => [ { product => 'C40', qty => 25, lots => { LA => 25 } } ], allow => ['stage-out'] ),
    row( order => 'S00500', lines => [ { product => 'C40', qty => 20, lots => { LA => 20 } } ] ),
    row( order => 'S00600', lines => [ { product => 'P30', qty => 10, lots => { L9 => 10 } } ] ),
    row( order => 'S00700', lines => [ { product => 'C40', qty => 70, lots => { LB => 70 } } ] ),
    row( order => 'S00701', lines => [ { product => 'C40', qty => 70, lots => { LB => 70 } } ], allow => ['reserved'] ),
    row( order => 'S00800', lines => [ { product => 'C40', qty => 100, lots => { LB => 100 } } ] ),
    row( order => 'S00900', lines => [ { product => 'C40', qty => 30, lots => { LX => 30 } } ] ),
    row( order => 'S00901', lines => [ { product => 'C40', qty => 30, lots => { LX => 30 } } ], allow => ['expired'] ),
    row( order => 'S00902', lines => [ { product => 'C40', qty => 10, lots => { LN => 10 } } ] ),
    row( order => 'S01000', date => '07/09/2026', lines => [ { product => 'C40', qty => 10, lots => { LA => 10 } } ] ),
    row( order => 'S01100', lines => [ { product => 'C40', qty => 40, lots => { LA => 40 } } ] ),
    row( order => 'S01200', lines => [ { product => 'C40', qty => 10, lots => { LA => 10 } } ] ),
    row( order => 'S01300', lines => [ { product => 'C40', qty => 10, lots => { LA => 10 } } ] ),
    row( order => 'S01400', lines => [ { product => 'C40', qty => 10, lots => { NOPE => 10 } } ] ),
    { key => 'row-held', values => { order => 'S00123' }, held => 'rule:the sheet is not signed' },
);
my $all = run_op( $h, records => \@rows );
is_deeply( $all->buckets, {
        dispatch => 5, 'no-order' => 1, invoiced => 1, 'multi-out' => 1, 'stage-out' => 1, 'quantity-differs' => 1, 'no-move' => 1,
        reserved => 1, shortfall => 2, expired => 1, 'paper-date' => 1, 'staff-edit' => 1, 'already-done' => 1, 'no-delivery' => 1, 'held-rule' => 1 },
    'every bucket at least once; the buckets sum to the twenty rows' ) or diag explain $all->buckets;
my %by = map { $_->{key} => $_ } @{ $all->changes };
is( $by{'dispatch:S00123'}{bucket}, 'dispatch', 'the clean order dispatches' );
like( $by{'dispatch:S00200'}{reason}, qr/1 invoice\(s\)/, 'invoiced (SA4) names the count' );
like( $by{'dispatch:S00300'}{reason}, qr/2 outgoing pickings \(WH\/OUT\/00300, WH\/OUT\/00300-B\)/, 'multi-out names the pickings' );
like( $by{'dispatch:S00400'}{reason}, qr/pick WH\/PICK\/00400 is done.*allow stage-out/, 'stage-out says what to allow' );
is( $by{'dispatch:S00401'}{bucket}, 'dispatch', 'stage-out allowed: dispatched' );
is( $by{'dispatch:S00401'}{vals}{stage}, 'delivery', 'staged on the delivery' );
is_deeply( [ map { [ $_->{lot_name}, $_->{quantity}, $_->{location} ] } @{ $by{'dispatch:S00401'}{vals}{moves}[0]{portions} } ], [ [ 'LA', 25, 3 ] ], 'drawn from output' );
like( $by{'dispatch:S00500'}{reason}, qr/exceeds ordered 10/, 'quantity-differs: the delivery would over-deliver' );
like( $by{'dispatch:S00600'}{reason}, qr/P30 is not on S00600/, 'no-move: the product is not on the order' );
like( $by{'dispatch:S00700'}{reason}, qr/10 of LB is reserved by WH\/PICK\/00001.*allow reserved/, 'reserved names who holds it' ) or diag $by{'dispatch:S00700'}{reason};
is( $by{'dispatch:S00701'}{bucket}, 'dispatch', 'reserved, allowed: dispatched' );
is_deeply( $by{'dispatch:S00701'}{vals}{reservations_released}, { C40 => ['WH/PICK/00001'] }, 'and the reservation released is listed, by pick' ) or diag explain $by{'dispatch:S00701'}{vals};
like( $by{'dispatch:S00800'}{reason}, qr/LB: 20 short of 100/, 'shortfall says how much' );
like( $by{'dispatch:S00900'}{reason}, qr/LX \(expired 2026-01-01\)/, 'expired names the lot' );
is( $by{'dispatch:S00901'}{vals}{allow_expired}, JSON::PP::true, 'expired, allowed: the apply may answer the wizard' );
is( $by{'dispatch:S00902'}{bucket}, 'dispatch', 'SC4: a lot whose expiration equals its creation was never given one: not expired' );
is( $by{'dispatch:S00902'}{vals}{allow_expired}, JSON::PP::true, 'but Odoo\'s own check still asks (live 16), so the plan answers the wizard' );
is( $by{'dispatch:S00123'}{vals}{allow_expired}, JSON::PP::false, 'a plan with no such lot answers none' );
like( $by{'dispatch:S01000'}{reason}, qr/'07\/09\/2026' is not a date/, 'paper-date' );
like( $by{'dispatch:S01100'}{reason}, qr/was changed by user 9 \(created by 2\) on 2026-10-04/, 'staff-edit' );
like( $by{'dispatch:S01200'}{reason}, qr/already done/, 'a delivery already done is stale rows' );
like( $by{'dispatch:S01400'}{reason}, qr/lot NOPE/, 'a lot the system does not know is a shortfall' );
is( $by{'dispatch:S01400'}{bucket}, 'shortfall', 'bucket shortfall' );
is( $by{'dispatch:row-held'}{bucket}, 'held-rule', 'a held row is carried into the plan' );

# the acting user needs an email address (SA1)
my $nm = fresh();
c40_p30($nm);
$nm->record( 'res.users', 2 )->{email} = undef;
my $blk = run_op( $nm, records => [ row( order => 'S00123', paper_ok() ) ] );
is_deeply( $blk->buckets, { blocker => 1 }, 'blocker: no email address on the acting user' );
like( $blk->changes->[0]{reason}, qr/user \(id 2\) has no email address/, 'which names the user' );

# --- input -----------------------------------------------------------------------------
my $f = "$tmp/orders.jsonl";
open my $fh, '>', $f or die;
print $fh JSON::PP::encode_json( row( order => 'S00123', paper_ok() ) ), "\n";
close $fh;
my $file_plan = run_op( $nm = do { my $x = fresh(); c40_p30($x); $x }, rows => $f );
is_deeply( $file_plan->buckets, { dispatch => 1 }, 'rows= reads a .jsonl file' );
like( caught { run_op( $fake, rows => $f, records => [] ) }, qr/exactly one of records, rows/, 'one source of rows' );
like( caught { run_op( $fake, records => [ row( order => 'S00123', allow => ['magic'] ) ] ) }, qr/allows 'magic'/, 'an unknown allow is refused by name' );

# --- apply -----------------------------------------------------------------------------
my $av = fresh();
$av->{wizard_ids_as_list} = 1;    # SD2: XML-RPC answers a list of ids for a wizard create
my $ao = c40_p30($av);
my $ap = run_op( $av, records => [ row( order => 'S00123', paper_ok() ) ] );
my $r = apply( $av, $ap );
ok( $r->ok, 'applied' ) or diag why($r);
is( $r->verified, 1, 'read back: both pickings done and each sale line at its expected delivered quantity' );
is( $av->record( 'stock.picking', $ao->{pick} )->{state}, 'done', 'the pick is done' );
is( $av->record( 'stock.picking', $ao->{delivery} )->{state}, 'done', 'the delivery is done' );
is( $av->record( 'sale.order.line', $ao->{lines}{1} )->{qty_delivered}, 120, 'C40 delivered 120 (SC1)' );
is( $av->record( 'sale.order.line', $ao->{lines}{2} )->{qty_delivered}, 10, 'P30 delivered 10' );
is( $av->record( 'stock.picking', $ao->{pick} )->{date_done}, '2026-09-07 12:00:00', 'the pick is backdated to the paper date (SC6)' );
is( $av->record( 'stock.picking', $ao->{delivery} )->{date_done}, '2026-09-07 12:00:00', 'the delivery too' );
is( join( ',', map { $av->record( 'stock.move', $_ )->{date} } values %{ $ao->{out_moves} }, values %{ $ao->{pick_moves} } ), join( ',', ('2026-09-07 12:00:00') x 4 ), 'their moves too' );
is( ( grep { ( $_->{date} // '' ) ne '2026-09-07 12:00:00' } grep { $_->{state} eq 'done' && ( $_->{picking_id} // 0 ) > 2 } values %{ $av->{data}{'stock.move.line'} } ) + 0, 0, 'and every done move line' )
    or diag explain [ map { [ $_->{id}, $_->{date} ] } values %{ $av->{data}{'stock.move.line'} } ];
is_deeply( [ sort map { $_->[0] } @{ $av->{posted} } ], [ sort $ao->{pick}, $ao->{delivery} ], 'an internal note on each transfer' );
like( $av->{posted}[0][1], qr/paper LA=70, LB=50; system held LA=120; changed: LA: system had 120, paper says 70, LB: system had 0, paper says 50/, 'what the paper said, what the system held, what changed' ) or diag $av->{posted}[0][1];
like( $av->{posted}[0][1], qr/Loading sheet 2026-09-07/, 'the note from the row' );
is( $av->{posted}[0][2]{subtype_xmlid}, 'mail.mt_note', 'an internal note' );
is( $av->{posted}[0][2]{author_id}, 1, 'with the author given (SD1)' );
is( qty( $av, 101 ), 0, 'the reserved loose LA is gone' );
is( qty( $av, 102 ), 70, '30 came loose off PAL-11' );
is( qty( $av, 103 ), 0, 'the loose LB went first' );
is( qty( $av, 104 ), 30, 'and 30 came loose off PAL-12' );
my ($cust) = grep { $_->{location_id} == 4 && $_->{product_id} == 1 && $_->{lot_id} == 4 } values %{ $av->{data}{'stock.quant'} };
is( $cust->{quantity}, 70, '70 of LA at the customer' );
is( qty( $av, 108 ), 25, 'the 25 already in output are untouched' );
is( $av->{data}{'stock.quant'}{102}{reserved_quantity}, 0, 'the removed reservation is released' );
ok( !@{ $av->{wizards_processed} // [] }, 'no wizard answered when the paper equals the demand' );

# short of demand: the backorder wizard is closed with no backorder
my $b = fresh();
$b->{wizard_ids_as_list} = 1;
my $bo = c40_p30( $b, 'S00124' );
my $bp = run_op( $b, records => [ row( order => 'S00124', lines => [ { product => 'C40', qty => 100, lots => { LA => 100 } } ] ) ] );
is_deeply( $bp->buckets, { dispatch => 1 }, 'a paper below the demand plans' );
my $br = apply( $b, $bp );
ok( $br->ok, 'applied short of demand' ) or diag why($br);
is( $b->record( 'sale.order.line', $bo->{lines}{1} )->{qty_delivered}, 100, 'delivered 100 of 120' );
is( scalar( grep { $_ eq 'stock.backorder.confirmation' } @{ $b->{wizards_processed} } ), 2, 'the backorder wizard was closed on the pick and on the delivery' );
is( scalar( grep { $_->{name} =~ /WH\/(PICK|OUT)\/00124/ } values %{ $b->{data}{'stock.picking'} } ), 2, 'no backorder picking exists' );
is_deeply( [ map { $_->{returned} } grep { ( $_->{action} // '' ) eq 'custom' } journal($br) ], ['WH/PICK/00124, WH/OUT/00124'], 'the journal names what was validated' );

# an expired lot: the expiry wizard is answered only when the plan allowed it
my $e = fresh();
c40_p30($e);
my $eo = Odoo::Test::StockFixture::add_order( $e, name => 'S00900', lines => [ [ 1, 30 ] ] );
my $ep = run_op( $e, records => [ row( order => 'S00900', lines => [ { product => 'C40', qty => 30, lots => { LX => 30 } } ], allow => ['expired'] ) ] );
my $er = apply( $e, $ep );
ok( $er->ok, 'an allowed expired lot dispatches' ) or diag why($er);
ok( scalar( grep { $_ eq 'expiry.picking.confirmation' } @{ $e->{wizards_processed} } ), 'the expiry wizard was processed' );
is( $e->record( 'sale.order.line', $eo->{lines}{1} )->{qty_delivered}, 30, 'delivered' );

# an unallowed wizard is a fault (the loop on its own)
my $e2 = fresh();
my $e2p = $e2->insert( 'stock.picking', { name => 'WH/OUT/EXP', state => 'assigned', picking_type_id => 2, location_id => 1, location_dest_id => 4 } );
my $e2m = $e2->insert( 'stock.move', { product_id => 1, product_uom_qty => 30, quantity_done => 0, picking_id => $e2p, state => 'assigned', location_id => 1, location_dest_id => 4, product_uom => 1 } );
$e2->insert( 'stock.move.line', { product_id => 1, lot_id => 6, location_id => 1, location_dest_id => 4, qty_done => 30, move_id => $e2m, picking_id => $e2p, state => 'assigned' } );
my $eprof = Odoo::Ops::Profile->load( pack => 'stock', series => 16 );
my $ectx = ctx_for($e2);
my $wscope = { 'stock.picking' => [qw(button_validate read)], 'stock.backorder.confirmation' => [qw(create process_cancel_backorder)], 'expiry.picking.confirmation' => [qw(create process)] };
like( caught { $ectx->guard->with_scope( $wscope, 't', sub { Odoo::Ops::Stock::Validate->run( $ectx->client, $eprof, $e2p, backorder => 'cancel' ) } ) },
    qr/opened expiry\.picking\.confirmation: a lot is expired and the plan did not allow it/, 'an expired lot the plan did not allow is a fault' );

# a failure names what was done, and nothing is rolled back
my $f2 = fresh();
my $f2o = c40_p30($f2);
my $f2p = run_op( $f2, records => [ row( order => 'S00123', paper_ok() ) ] );
$f2->{fail}{'stock.move.write'} = Odoo::Error->new( kind => 'fault', message => 'boom' );
my $f2r = apply( $f2, $f2p );
ok( !$f2r->ok, 'a failing step fails the apply' );
like( why($f2r), qr/boom; done before the failure: staged WH\/PICK\/00123; validated WH\/PICK\/00123; assigned WH\/OUT\/00123; staged WH\/OUT\/00123; validated WH\/OUT\/00123 \(nothing is rolled back\)/, 'which names what was done' ) or diag why($f2r);
is( $f2->record( 'stock.picking', $f2o->{delivery} )->{state}, 'done', 'the validated delivery stays validated' );

# a stale plan: the order moved on since planning
my $s = fresh();
my $so = c40_p30($s);
my $sp = run_op( $s, records => [ row( order => 'S00123', paper_ok() ) ] );
$s->record( 'sale.order.line', $so->{lines}{1} )->{qty_delivered} = 5;
my $sr = apply( $s, $sp );
ok( !$sr->ok, 'a changed sale line stops the apply' );
like( why($sr), qr/now reads delivered 5, planned from 0: re-plan/, 'with the reason' );
is( $s->record( 'stock.picking', $so->{pick} )->{state}, 'assigned', 'and nothing was written' );
my $stale = fresh();
my $sto = c40_p30($stale);
my $stp = run_op( $stale, records => [ row( order => 'S00123', paper_ok() ) ] );
$stale->record( 'stock.picking', $sto->{delivery} )->{state} = 'assigned';
like( caught { apply( $stale, $stp ) }, qr/plan is stale/, 'a delivery whose state moved since planning is a stale plan' );

# staging on the delivery when the pick is done
my $d = fresh();
my $do = Odoo::Test::StockFixture::add_order( $d, name => 'S00401', lines => [ [ 1, 25 ] ], pick_state => 'done' );
my $dp = run_op( $d, records => [ row( order => 'S00401', lines => [ { product => 'C40', qty => 25, lots => { LA => 25 } } ], allow => ['stage-out'] ) ] );
my $dr = apply( $d, $dp );
ok( $dr->ok, 'stage-out allowed: applied on the delivery alone' ) or diag why($dr);
is( $d->record( 'sale.order.line', $do->{lines}{1} )->{qty_delivered}, 25, 'delivered 25' );
is( qty( $d, 108 ), 0, 'drawn from output' );
is( scalar @{ $d->{posted} }, 1, 'one transfer, one note' );

# Odoo 19: no delivery exists until the pick is validated; a push rule makes it
my $pu = fresh();
my $puo = Odoo::Test::StockFixture::add_order( $pu, name => 'S00555', lines => [ [ 1, 120 ] ], push => 1, reserve => { 1 => [ [ 101, 40 ], [ 102, 80 ] ] } );
is( $puo->{delivery}, undef, 'the fixture made no delivery' );
my $pup = run_op( $pu, records => [ row( order => 'S00555', lines => [ { product => 'C40', qty => 100, lots => { LA => 100 } } ] ) ] );
is_deeply( $pup->buckets, { dispatch => 1 }, 'an order with one open pick and no delivery plans' ) or diag explain $pup->to_hash->{changes};
is( $pup->changes->[0]{id}, $puo->{pick}, 'the change is keyed on the pick, whose state is the before-image' );
ok( $pup->changes->[0]{vals}{delivery}{pending}, 'the delivery is pending' );
like( $pup->changes->[0]{reason}, qr/on WH\/PICK\/00555 then the delivery the pick makes/, 'and the reason says so' );
my $pur = apply( $pu, $pup );
ok( $pur->ok, 'applied: the delivery is found through the pick after it is validated' ) or diag why($pur);
my ($pud) = grep { $_->{name} eq 'WH/OUT/00555' } values %{ $pu->{data}{'stock.picking'} };
is( $pud->{state}, 'done', 'the delivery the push rule made is done' );
is( $pud->{date_done}, '2026-09-07 12:00:00', 'and backdated' );
is( $pu->record( 'sale.order.line', $puo->{lines}{1} )->{qty_delivered}, 100, 'delivered 100' );
is( scalar @{ $pu->{posted} }, 2, 'a note on each' );
my $pu2 = fresh();
Odoo::Test::StockFixture::add_order( $pu2, name => 'S00556', lines => [ [ 1, 10 ] ], push => 1, pick_state => 'done' );
is_deeply( run_op( $pu2, records => [ row( order => 'S00556', lines => [ { product => 'C40', qty => 10, lots => { LA => 10 } } ] ) ] )->buckets, { 'no-delivery' => 1 }, 'a done pick with no delivery is not a chain to dispatch on' );

# --- the wizard loop on its own ------------------------------------------------------------
my $w = fresh();
my $wp = $w->insert( 'stock.picking', { name => 'WH/INT/1', state => 'assigned', picking_type_id => 3, location_id => 1, location_dest_id => 1 } );
$w->insert( 'stock.move', { product_id => 1, product_uom_qty => 5, quantity_done => 0, picking_id => $wp, state => 'assigned', location_id => 1, location_dest_id => 1, product_uom => 1 } );
my $prof = Odoo::Ops::Profile->load( pack => 'stock', series => 16 );
my $client = ctx_for($w)->client;
my $wctx = ctx_for($w);
like( caught { $wctx->guard->with_scope( { 'stock.picking' => [qw(button_validate read)], 'stock.immediate.transfer' => ['create'] }, 't', sub { Odoo::Ops::Stock::Validate->run( $wctx->client, $prof, $wp ) } ) }, qr/opened stock\.immediate\.transfer: no quantity was staged.*\(SA9\)/, 'the immediate-transfer wizard is a refusal (SA9)' );

done_testing;
