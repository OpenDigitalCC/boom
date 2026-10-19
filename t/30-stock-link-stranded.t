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

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub journal ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return map { JSON::PP::decode_json($_) } <$jf> }
sub why ($res) { join ' | ', map { $_->{error}{message} // '' } grep { $_->{error} } journal($res) }
sub add_order ($fake, %o) { Odoo::Test::StockFixture::add_order( $fake, %o ) }

# an order whose pick and delivery are done, the delivery having sent $delivered of C40
sub done_chain ($fake, $name, %o) {
    my $ch = add_order( $fake, name => $name, lines => [ [ 1, $o{ordered} // 100 ] ], pick_state => 'done', invoices => $o{invoices} // 0 );
    my $dpk = $fake->record( 'stock.picking', $ch->{delivery} );
    $dpk->{state} = $o{delivery_state} // 'done';
    $dpk->{date_done} = '2026-09-07 12:00:00';
    my $dm = $fake->record( 'stock.move', $ch->{out_moves}{1} );
    @$dm{qw(state quantity_done)} = ( ( $o{delivery_state} // 'done' ) eq 'done' ? 'done' : 'assigned', $o{delivered} // 80 );
    $fake->record( 'sale.order.line', $ch->{lines}{1} )->{qty_delivered} = $o{delivered} // 80 if ( $o{delivery_state} // 'done' ) eq 'done';
    return $ch;
}
# SA3: a line added to the done pick
sub strand ($fake, $ch, $lot, $qty) {
    return $fake->{methods}{'stock.move.line.create'}->( $fake, [ { picking_id => $ch->{pick}, product_id => 1, product_uom_id => 1, lot_id => $lot,
        location_id => 1, location_dest_id => 3, qty_done => $qty } ], {} );
}

ok( $reg->class_for('stock.link_stranded'), 'stock.link_stranded is registered' );

# --- the whole shape: dispatch, a line added to the done pick, link ---------------------------------
my $fake = Odoo::Test::StockFixture->new( sales => 1 );
my $o = add_order( $fake, name => 'S00123', lines => [ [ 1, 150 ], [ 2, 10 ] ], reserve => { 1 => [ [ 101, 40 ], [ 102, 80 ] ], 2 => [ [ 107, 10 ] ] } );
my $dplan = $reg->class_for('stock.dispatch')->new( ctx => ctx_for($fake), params => { records => [ { key => 'S00123', values => { order => 'S00123', date => '2026-09-07',
    lines => [ { product => 'C40', qty => 120, lots => { LA => 70, LB => 50 } }, { product => 'P30', qty => 10, lots => { L9 => 10 } } ] } } ] } )->run;
ok( apply( $fake, $dplan )->ok, 'dispatched' );
is( $fake->record( 'sale.order.line', $o->{lines}{1} )->{qty_delivered}, 120, 'C40 delivered 120' );
my $lid = strand( $fake, $o, 4, 10 );
my $stranded = $fake->record( 'stock.move.line', $lid )->{move_id};
is( $fake->record( 'stock.move', $stranded )->{sale_line_id}, undef, 'the added line made a stand-alone done move with no sale line (SA3)' );
is( $fake->record( 'sale.order.line', $o->{lines}{1} )->{qty_delivered}, 120, 'and the delivered quantity did not move' );
my $out_la = sub { my ($q) = grep { $_->{location_id} == 3 && $_->{lot_id} == 4 && !$_->{package_id} } values %{ $fake->{data}{'stock.quant'} }; $q->{quantity} };
is( $out_la->(), 35, 'ten more units sit in output' );

my $plan = run_op( $fake, 'stock.link_stranded', orders => 'S00123' );
is_deeply( $plan->buckets, { link => 1 }, 'one stranded move, one link' ) or diag explain $plan->to_hash->{changes};
my $c = $plan->changes->[0];
is( $c->{kind}, 'link', 'kind link' );
like( $c->{irreversible}, qr/return/, 'irreversible' );
is_deeply( [ @{ $c->{vals} }{qw(stranded_move delivered_before delivered_after)} ], [ $stranded, 120, 130 ], 'the expected delivered quantity after' );
is_deeply( [ map { [ $_->{lot_name}, $_->{quantity} ] } @{ $c->{vals}{lines} } ], [ [ 'LA', 10 ] ], 'the lots and quantities of the stranded move' );
is( $c->{vals}{date}, '2026-09-07 12:00:00', 'dated at the delivery\'s own done date' );
like( $c->{reason}, qr/LA=10\).*stranded move $stranded on WH\/PICK\/00123\) onto WH\/OUT\/00123.*delivered 120 to 130/, 'one line a person reads' ) or diag $c->{reason};

my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' ) or diag why($r);
is( $r->verified, 1, 'read back: the sale line at its expected quantity' );
is( $fake->record( 'sale.order.line', $o->{lines}{1} )->{qty_delivered}, 130, 'delivered rose by the stranded quantity (SC1)' );
is( $out_la->(), 25, 'the ten left output' );
my ($new) = grep { $_->{picking_id} == $o->{delivery} && $_->{name} eq 'stand-alone' } values %{ $fake->{data}{'stock.move'} };
is( $new->{sale_line_id}, $o->{lines}{1}, 'the new move on the delivery carries the sale line' );
is_deeply( $new->{move_orig_ids}, [$stranded], 'and the stranded move as its origin' );
is( $new->{date}, '2026-09-07 12:00:00', 'dated to the delivery' );
is( scalar( grep { $_->[0] == $o->{delivery} } @{ $fake->{posted} } ), 2, 'a note on the delivery (beside the dispatch note)' );
like( $fake->{posted}[-1][1], qr/Stranded pick stock linked to this delivery \(S00123\)/, 'saying what happened' );
is_deeply( run_op( $fake, 'stock.link_stranded', orders => 'S00123' )->buckets, { 'no-stranded' => 1 }, 're-plan: the stranded move has an onward move now' );

# --- every hold ---------------------------------------------------------------------------------------
my $h = Odoo::Test::StockFixture->new( sales => 1 );
my $a = done_chain( $h, 'S10001' );                      strand( $h, $a, 4, 10 );
my $b = done_chain( $h, 'S10002', invoices => 1 );       strand( $h, $b, 4, 10 );
my $d = done_chain( $h, 'S10003', delivery_state => 'assigned' );  strand( $h, $d, 4, 10 );
my $e = add_order( $h, name => 'S10004', lines => [ [ 2, 10 ] ], pick_state => 'done' );
$h->record( 'stock.picking', $e->{delivery} )->{state} = 'done';
strand( $h, $e, 4, 10 );
my $f = done_chain( $h, 'S10005' );                      strand( $h, $f, 5, 10 );
my ($lb_out) = grep { $_->{location_id} == 3 && $_->{lot_id} == 5 } values %{ $h->{data}{'stock.quant'} };
$lb_out->{reserved_quantity} = $lb_out->{quantity};
my $g = done_chain( $h, 'S10006', ordered => 85 );       strand( $h, $g, 4, 10 );
my $i = done_chain( $h, 'S10007' );                      strand( $h, $i, 4, 10 );
$h->insert( 'stock.move', { name => 'by hand', product_id => 1, product_uom_qty => 3, quantity_done => 3, picking_id => $i->{delivery}, state => 'done', location_id => 3, location_dest_id => 4, product_uom => 1, move_orig_ids => [], move_dest_ids => [], move_line_ids => [] } );
done_chain( $h, 'S10008' );
my $hold = run_op( $h, 'stock.link_stranded', orders => 'S10001,S10002,S10003,S10004,S10005,S10006,S10007,S10008,S99999' );
is_deeply( $hold->buckets, { link => 1, invoiced => 1, 'delivery-not-done' => 1, 'no-sale-line' => 1, 'not-free' => 1, 'over-delivery' => 1, 'already-linked' => 1, 'no-stranded' => 1, 'no-order' => 1 },
    'every bucket; the nine rows sum' ) or diag explain $hold->buckets;
my %by = map { $_->{key} => $_ } @{ $hold->changes };
my ($k) = grep { /^link:S10002/ } keys %by;
like( $by{'link:S10002'}{reason}, qr/1 invoice/, 'invoiced (SA4)' );
my ($dnd) = grep { /^link:S10003/ } keys %by;
like( $by{$dnd}{reason}, qr/is assigned, not done: validate it normally/, 'delivery-not-done' );
my ($nsl) = grep { /^link:S10004/ } keys %by;
like( $by{$nsl}{reason}, qr/0 sale lines for the product/, 'no-sale-line' );
my ($nf) = grep { /^link:S10005/ } keys %by;
like( $by{$nf}{reason}, qr/no longer free in WH\/Output \(LB: 0 free, 10 needed\)/, 'not-free' ) or diag $by{$nf}{reason};
my ($ov) = grep { /^link:S10006/ } keys %by;
like( $by{$ov}{reason}, qr/delivered 80 \+ 10 = 90 exceeds ordered 85 \(allow_over=1 permits\)/, 'over-delivery' );
my ($al) = grep { /^link:S10007/ } keys %by;
like( $by{$al}{reason}, qr/already carries unlinked done move/, 'already-linked' );
is( $by{'link:S10008'}{bucket}, 'no-stranded', 'no-stranded' );
is( run_op( $h, 'stock.link_stranded', orders => 'S10006', allow_over => 1 )->buckets->{link}, 1, 'allow_over=1 permits the over-delivery' );
is( run_op( $h, 'stock.link_stranded', orders => 'S10001', date => '2026-09-10' )->changes->[0]{vals}{date}, '2026-09-10 12:00:00', 'date= backdates to another day' );

# two stranded moves on one line add up
my $two = Odoo::Test::StockFixture->new( sales => 1 );
my $t = done_chain( $two, 'S10100', ordered => 100, delivered => 80 );
strand( $two, $t, 4, 10 );
strand( $two, $t, 4, 8 );
my $tp = run_op( $two, 'stock.link_stranded', orders => 'S10100' );
is_deeply( $tp->buckets, { link => 2 }, 'two stranded moves, two changes' );
is_deeply( [ map { [ @{ $_->{vals} }{qw(delivered_before delivered_after)} ] } @{ $tp->changes } ], [ [ 80, 90 ], [ 90, 98 ] ], 'each expects the quantity after the one before' );
my $tr = apply( $two, $tp );
ok( $tr->ok, 'both applied in order' ) or diag why($tr);
is( $tr->verified, 2, 'each read back' );
is( $two->record( 'sale.order.line', $t->{lines}{1} )->{qty_delivered}, 98, 'delivered 98' );

# rows= from a file; a held row
my $file = "$tmp/link.jsonl";
open my $fh, '>', $file or die;
print $fh JSON::PP::encode_json( { key => 'a', values => { order => 'S10001' } } ), "\n";
print $fh JSON::PP::encode_json( { key => 'b', values => { order => 'S10001' }, held => 'rule:not yet' } ), "\n";
close $fh;
is_deeply( run_op( $h, 'stock.link_stranded', rows => $file )->buckets, { link => 1, 'held-rule' => 1 }, 'rows= reads a file; a held row is carried' );
like( caught { run_op( $h, 'stock.link_stranded' ) }, qr/exactly one of orders, rows/, 'a source is required' );
like( caught { run_op( $h, 'stock.link_stranded', orders => 'S10001', date => 'yesterday' ) }, qr/date 'yesterday' is not YYYY-MM-DD/, 'date checked' );

done_testing;
