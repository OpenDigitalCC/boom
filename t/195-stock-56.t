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
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# stock-56: stock.transfer with stop=reserved reserves a named package or lot (a move line per quant, no action_assign),
# holds a row the named stock cannot cover, never falls back to another lot or package, and what it makes validates
# and reverts as any reserved transfer does.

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
sub journal ($r) { ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] }
sub why ($r) { join ' | ', map { $_->{error}{message} // $_->{reason} // '' } grep { $_->{error} || $_->{reason} } @{ journal($r) } }
sub state ($fake, $id) { $fake->record( 'stock.picking', $id )->{state} }
sub reserved ($fake, $q) { $fake->record( 'stock.quant', $q )->{reserved_quantity} }
sub qty ($fake, $q) { $fake->record( 'stock.quant', $q )->{quantity} }
sub fresh () {
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    $fake->{line_reserves} = 1 if $ENV{STOCK56_SERIES17};
    $fake->record( 'ir.module.module', 3 )->{state} = 'installed';    # product_expiry
    return $fake;
}
my %where = ( from => 'WH/Stock', to => 'WH/Stock/Bay A', reason => 'the wall display shows it' );
sub plan_for ($fake, @rows) { run_op( $fake, 'stock.transfer', %where, stop => 'reserved', lines => \@rows ) }
# one reserved transfer: ( result, picking id, the journal entry of the transfer )
sub reserve ($fake, @rows) {
    my $r = apply( $fake, plan_for( $fake, @rows ) );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) };
    return ( $r, $e->{id}, $e );
}
# quants 101 LA loose 40, 103 LB loose 20, 104 LB in PAL-12 60 (all WH/Stock), 102 LA in PAL-11 100 (Bay A)

# --- on 16 a named row is held needs-17 ---------------------------------------------------------------------
{
    my $fake = fresh();
    my $plan = plan_for( $fake, { package => 'PAL-12' } );
    is_deeply( $plan->buckets, { 'needs-17' => 1 }, 'on 16 a row naming a package is held needs-17' );
    like( $plan->summary->{held}[0]{reason}, qr/row 1 .* on Odoo 16 a package or lot cannot be reserved by name: 16 reserves only through Odoo's action_assign, which chooses the quant.*needs 17 or later/, 'saying 16 reserves only through action_assign and 17 is needed' );
    is_deeply( plan_for( $fake, { product => 'C40', lot => 'LB', quantity => '5' } )->buckets, { 'needs-17' => 1 }, 'and a lot row' );
    is( scalar @{ $plan->changes }, 1, 'no transfer is planned' );
    my $mixed = plan_for( $fake, { package => 'PAL-12' }, { product => 'P30', quantity => '3' } );
    is_deeply( $mixed->buckets, { 'needs-17' => 1, transfer => 1 }, 'a row naming nothing still goes to Odoo' );
    my $r = apply( $fake, $mixed );
    ok( $r->ok, 'applied' ) or diag why($r);
    is( reserved( $fake, 104 ), 0, 'the pallet quant is not touched' );
    is( reserved( $fake, 6 ), 3, 'Odoo reserved the plain row' );
}

# the rest stands for 17 and later: the fake is 16-shaped, so a line made by hand reserves as it does there
{
    no warnings 'redefine';
    *Odoo::Ops::Stock::Transfer::_line_reserves = sub { 1 };
    $ENV{STOCK56_SERIES17} = 1;
}

# --- a whole package: reserved, validated, at the destination ------------------------------------------
{
    my $fake = fresh();
    my $plan = plan_for( $fake, { package => 'PAL-12' } );
    is_deeply( $plan->buckets, { transfer => 1 }, 'a row naming a package alone is one transfer' );
    my $c = $plan->changes->[0];
    ok( !( grep { $_->[1] eq 'action_assign' } @{ $c->{calls} } ), 'it declares no action_assign' );
    ok( ( grep { $_->[1] eq 'create' && $_->[0] eq 'stock.move.line' } @{ $c->{calls} } ), 'but the move line create' );
    my $l = $c->{vals}{lines};
    is( scalar @$l, 1, 'one line: the one quant in the package' );
    is_deeply( [ @{ $l->[0] }{qw(quant quantity package result_package)} ], [ 104, 60, 12, 12 ], 'quant 104, its full 60, the same package as result' );
    my ( $r, $pid, $e ) = reserve( $fake, { package => 'PAL-12' } );
    ok( $r->ok, 'applied' ) or diag why($r);
    is( $r->verified, 1, 'and verified' );
    is( state( $fake, $pid ), 'assigned', 'the picking is assigned' );
    is( reserved( $fake, 104 ), 60, 'the pallet quant is reserved' );
    is( reserved( $fake, 101 ), 0, 'and not what Odoo would have chosen first (101)' );
    is_deeply( [ map { $_->{id} } @{ $e->{returned}{lines} } ], [ undef ], 'the answer lines carry no id of their own' ) if 0;
    is_deeply( [ map { $_->{quant} } @{ $e->{returned}{lines} } ], [104], 'the answer says which quant it took' );
    my ($m) = @{ $e->{returned}{moves} };
    is_deeply( [ @$m{qw(planned reserved)} ], [ 60, 60 ], 'the move: 60 planned, 60 reserved' );
    is( qty( $fake, 104 ), 60, 'nothing moved yet' );
    my $v = apply( $fake, run_op( $fake, 'stock.validate', pickings => $pid ) );
    ok( $v->ok, 'stock.validate applied' ) or diag why($v);
    is( state( $fake, $pid ), 'done', 'the picking is done' );
    is( qty( $fake, 104 ), 0, 'the pallet left WH/Stock' );
    my ($at) = grep { ( $_->{package_id} // 0 ) == 12 && $_->{location_id} == 5 && $_->{quantity} > 0 } values %{ $fake->{data}{'stock.quant'} };
    is( $at && $at->{quantity}, 60, 'and is in Bay A, in its package' );
    is( $at && $at->{lot_id}, 5, '... with its lot' );
}

# --- a package with two quants: each at its full quantity -----------------------------------------------
{
    my $fake = fresh();
    $fake->insert( 'stock.quant', { id => 120, product_id => 2, lot_id => 8, location_id => 1, package_id => 12, quantity => 7, reserved_quantity => 0 } );
    my ( $r, $pid, $e ) = reserve( $fake, { package => 'PAL-12' } );
    ok( $r->ok, 'a two-product pallet applies' ) or diag why($r);
    is_deeply( [ sort { $a <=> $b } map { $_->{quant} } @{ $e->{returned}{lines} } ], [ 104, 120 ], 'a line per quant' );
    is( scalar @{ $e->{returned}{moves} }, 2, 'a move per product' );
    is_deeply( [ map { $_->{reserved} } @{ $e->{returned}{moves} } ], [ 60, 7 ], 'each reserved in full' );
    is( state( $fake, $pid ), 'assigned', 'assigned' );
}

# --- a lot row ---------------------------------------------------------------------------------------------
{
    my $fake = fresh();
    my ( $r, $pid, $e ) = reserve( $fake, { product => 'C40', lot => 'LB', quantity => '5' } );
    ok( $r->ok, 'a lot row applies' ) or diag why($r);
    is_deeply( [ map { [ $_->{quant}, $_->{quantity} ] } @{ $e->{returned}{lines} } ], [ [ 103, 5 ] ], 'five from the first quant of the lot' );
    is( reserved( $fake, 103 ), 5, 'reserved there' );
    is( reserved( $fake, 104 ), 0, 'and not on the other quant of the lot' );
    is( reserved( $fake, 101 ), 0, 'and not on another lot' );
    is( state( $fake, $pid ), 'assigned', 'assigned' );
    # the same lot again: the first quant has 15 free, the rest comes from the pallet
    my ( $r2, undef, $e2 ) = reserve( $fake, { product => 'C40', lot => 'LB', quantity => '30' } );
    ok( $r2->ok, 'a second reservation of the lot' ) or diag why($r2);
    is_deeply( [ map { [ $_->{quant}, $_->{quantity} ] } @{ $e2->{returned}{lines} } ], [ [ 103, 15 ], [ 104, 15 ] ], 'takes what is unreserved of the first quant, then the next' );
    is( reserved( $fake, 103 ), 20, 'the loose quant is fully reserved' );
    is( reserved( $fake, 104 ), 15, 'the pallet partly' );
    my $v = apply( $fake, run_op( $fake, 'stock.validate', pickings => $e2->{id} ) );
    ok( $v->ok, 'it validates' ) or diag why($v);
    is( qty( $fake, 104 ), 45, 'the pallet quant lost the 15' );
}

# --- held: short, reserved, no match; never another lot or package ----------------------------------------
{
    my $fake = fresh();
    my $plan = plan_for( $fake, { product => 'C40', lot => 'LB', quantity => '100' } );
    is_deeply( $plan->buckets, { 'short-stock' => 1 }, 'a quantity the lot cannot cover is held short-stock' );
    like( $plan->summary->{held}[0]{reason}, qr/row 1 \(100 C40 lot LB\) is held: 80 of the 100 is unreserved; nothing else was reserved in its place/, 'with the numbers' );
    is( scalar @{ $plan->changes }, 1, 'and no transfer is planned' );
    my $lone = apply( $fake, $plan );
    is( reserved( $fake, 101 ), 0, 'nothing was reserved of another lot' );

    is_deeply( plan_for( $fake, { product => 'C40', lot => 'LA', quantity => '100' } )->buckets, { 'short-stock' => 1 }, 'LA: only the 40 in WH/Stock count, not the 100 in Bay A' );
    is_deeply( plan_for( $fake, { package => 'PAL-11' } )->buckets, { 'no-match' => 1 }, 'a package that is not in the source location: no-match' );
    is_deeply( plan_for( $fake, { package => 'PAL-12', product => 'C40', lot => 'LA' } )->buckets, { 'no-match' => 1 }, 'a lot that is not in that package: no-match, not another lot' );
    is_deeply( plan_for( $fake, { product => 'C40', package => 'PAL-12', quantity => '10', lot => 'LA' } )->buckets, { 'no-match' => 1 }, '... nor with a quantity' );

    # a reserved quant
    my ( undef, $pid ) = reserve( $fake, { package => 'PAL-12' } );
    my $again = plan_for( $fake, { package => 'PAL-12' } );
    is_deeply( $again->buckets, { 'reserved-quant' => 1 }, 'the package again: held reserved-quant' );
    like( $again->summary->{held}[0]{reason}, qr/quant 104 .* holds 60 and is reserved already \(60\)/, 'naming the quant' );
    is_deeply( plan_for( $fake, { product => 'C40', lot => 'LB', package => 'PAL-12', quantity => '1' } )->buckets, { 'reserved-quant' => 1 }, 'a quantity out of it: held too' );
    # a partly reserved quant covers what is free
    $fake->record( 'stock.quant', 101 )->{reserved_quantity} = 35;
    is_deeply( plan_for( $fake, { product => 'C40', lot => 'LA', quantity => '5' } )->buckets, { transfer => 1 }, 'the 5 that are free of a part-reserved quant' );
    is_deeply( plan_for( $fake, { product => 'C40', lot => 'LA', quantity => '6' } )->buckets, { 'short-stock' => 1 }, 'but not 6' );
    # the picking still stands
    is( state( $fake, $pid ), 'assigned', 'the first picking is untouched' );
}

# --- the rows that stand go on when one is held ----------------------------------------------------------------
{
    my $fake = fresh();
    my $plan = plan_for( $fake, { package => 'PAL-12' }, { package => 'PAL-11' }, { product => 'C40', lot => 'LA', quantity => '4' } );
    is_deeply( $plan->buckets, { transfer => 1, 'no-match' => 1 }, 'one held, the rest planned as one transfer' );
    is( scalar @{ $plan->changes->[0]{vals}{lines} }, 2, 'with the two lines that stand' );
    # the same quant is not promised twice in one transfer
    my $two = plan_for( $fake, { package => 'PAL-12' }, { product => 'C40', lot => 'LB', package => 'PAL-12', quantity => '1' } );
    is_deeply( $two->buckets, { transfer => 1, 'reserved-quant' => 1 }, 'a quant claimed by an earlier row is held for a later one' );
}

# --- the revert cancels ---------------------------------------------------------------------------------------
{
    my $fake = fresh();
    my ( $r, $pid ) = reserve( $fake, { package => 'PAL-12' } );
    is( reserved( $fake, 104 ), 60, 'reserved' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is( $undo->changes->[0]{handler}, 'stock.cancel', 'the revert is a cancel' );
    my $ur = apply( $fake, $undo );
    ok( $ur->ok, 'applied' ) or diag why($ur);
    is( state( $fake, $pid ), 'cancel', 'the picking is cancelled' );
    is( reserved( $fake, 104 ), 0, 'the pallet is unreserved' );
    is_deeply( plan_for( $fake, { package => 'PAL-12' } )->buckets, { transfer => 1 }, 'and can be reserved again' );
}

# --- rows that name nothing still go to Odoo; the rules of a row ---------------------------------------------
{
    my $fake = fresh();
    my ( $r, $pid, $e ) = reserve( $fake, { product => 'C40', quantity => '30' } );
    ok( $r->ok, 'a row naming nothing is applied as in stock-55' ) or diag why($r);
    is( reserved( $fake, 101 ), 30, 'Odoo chose the first quant' );
    is_deeply( [ map { $_->{quant} } @{ $e->{returned}{lines} // [] } ], [], 'and the answer names no quants' );
    my ( $r2, undef, $e2 ) = reserve( $fake, { product => 'P30', quantity => '10' }, { package => 'PAL-12' } );
    ok( $r2->ok, 'a plain row and a package row in one transfer' ) or diag why($r2);
    is( reserved( $fake, 104 ), 60, 'the package is reserved as named' );
    is( state( $fake, $e2->{id} ), 'assigned', '... assigned' );
    like( caught { plan_for( $fake, { product => 'C40', quantity => '10' }, { product => 'C40', lot => 'LB', quantity => '5' } ) }, qr/product id 1 is in a row that names a lot or package and in a row that names none/, 'one product named and unnamed in one transfer is refused' );
    like( caught { plan_for( $fake, { lot => 'LB', quantity => '5' } ) }, qr/row 1: a row that names a lot needs the product too/, 'a lot needs a product' );
    like( caught { plan_for( $fake, { product => 'C40', lot => 'LB' } ) }, qr/row 1: a row with no quantity moves a whole package/, 'no quantity and no package: usage' );
    like( caught { plan_for( $fake, { package => 'PAL-12', quantity => '5' } ) }, qr/row 1: a row with a quantity names the product too/, 'a quantity needs a product' );
    like( caught { plan_for( $fake, { package => 'PAL-99' } ) }, qr/row 1: no package named 'PAL-99'/, 'an unknown package is usage' );
    like( caught { plan_for( $fake, { product => 'C40' } ) }, qr/row 1: key 'quantity' is required/, 'a plain row still needs its quantity' );
    like( caught { run_op( $fake, 'stock.transfer', %where, lines => [ { package => 'PAL-12' } ] ) }, qr/row 1: key 'product' is required/, 'and stop=validated still needs both' );
}

done_testing;
