use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

BEGIN { $ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops' }

use Odoo::Error;
use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Stock::Validate;

# stock-6: the backorder choice (O-12), a transfer of several lines (O-13), numeric-string ids (O-14),
# the state read back after a call (O-15), the scope checked when the plan is made (O-16), a custom
# change that says it cannot be undone (O-17).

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

# a staged picking: demand 10, six done
sub staged ($fake, $done = 6) {
    my $pid = $fake->insert( 'stock.picking', { name => 'WH/INT/BO', state => 'assigned', picking_type_id => 3, location_id => 1, location_dest_id => 5 } );
    my $mid = $fake->insert( 'stock.move', { name => 'bo', product_id => 1, product_uom_qty => 10, quantity_done => 0, picking_id => $pid, state => 'assigned',
        location_id => 1, location_dest_id => 5, product_uom => 1, move_line_ids => [] } );
    $fake->insert( 'stock.move.line', { product_id => 1, lot_id => 1, location_id => 1, location_dest_id => 5, qty_done => $done, reserved_uom_qty => 0,
        move_id => $mid, picking_id => $pid, state => 'assigned' } );
    return $pid;
}
sub methods_called ($fake) {
    my @log;
    for my $m (qw(stock.backorder.confirmation.process stock.backorder.confirmation.process_cancel_backorder)) {
        my $orig = $fake->{methods}{$m};
        $fake->{methods}{$m} = sub { push @log, $m =~ s/.*\.//r; $orig->(@_) };
    }
    return \@log;
}

# --- O-14: ids are numbers ---------------------------------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    my $ctx  = ctx_for($fake);
    my $q    = $ctx->client->model('stock.quant');
    my %by   = ( 1 => 'x', 3 => 'y' );
    $ctx->guard->with_scope( { 'stock.quant' => [qw(read unlink)] }, 't', sub {
    my $rows = $q->read( [ sort keys %by ], ['quantity'] );
    is_deeply( [ map { $_->{id} } @$rows ], [ 1, 3 ], 'read takes ids that were hash keys' );
    is( $q->browse('3')->id, 3, 'browse takes a numeric string' );
    is_deeply( $q->browse( ['1', '3'] )->ids, [ 1, 3 ], 'browse takes a list of them' );
    like( caught { $q->read( ['abc'] ) }, qr/a record id must be a positive integer, got 'abc'/, 'a word is refused by name' );
    like( caught { $q->read( [0] ) }, qr/got '0'/, 'zero is refused' );
    like( caught { $q->read( [ -3 ] ) }, qr/got '-3'/, 'a negative id is refused' );
    like( caught { $q->read( ['1.5'] ) }, qr/got '1\.5'/, 'a fraction is refused' );
    like( caught { $q->unlink( ['x'] ) }, qr/positive integer/, 'unlink refuses too' );
    my $e = caught { $q->unlink( [undef] ) };
    is( $e->kind, 'usage', 'the refusal is usage' );
    } );
    my $miss = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => 'Database fetch misses ids (\'5\') and has been invalidated' );
    is( $miss->fault_category, 'missing', 'a fetch that misses ids is not an access fault' );
    unlike( $miss->fix, qr/may not|administrator/, 'and its fix does not send the reader to the rights' );
    my $acc = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => "You are not allowed to access 'Quant' (stock.quant) records." );
    like( $acc->fix, qr/this user may not read stock\.quant/, 'a real access fault keeps its hint' );
}

# --- O-12: the backorder choice ----------------------------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    my $prof = Odoo::Ops::Profile->load( pack => 'stock', series => 16 );
    my $ctx  = ctx_for($fake);
    my $scope = { 'stock.picking' => [qw(button_validate read)], 'stock.move' => ['search_read'], 'stock.move.line' => ['search_read'],
        'stock.backorder.confirmation' => [qw(create process process_cancel_backorder)] };
    my $run = sub ($pid, %o) { $ctx->guard->with_scope( $scope, 't', sub { Odoo::Ops::Stock::Validate->run( $ctx->client, $prof, $pid, %o ) } ) };
    my $log = methods_called($fake);

    my $p1 = staged($fake);
    my $e  = caught { $run->( $p1 ) };
    is( $e->code, 'backorder-choice', 'no choice: refused backorder-choice' ) or diag $e;
    like( $e->message, qr/WH\/INT\/BO \(id $p1\).*short Compost 40L demand 10 done 6.*staged and not validated/, 'it names the picking and the move short' );
    like( $e->fix, qr/backorder=create.*backorder=cancel/, 'and the two ways out' );
    is( $fake->record( 'stock.picking', $p1 )->{state}, 'assigned', 'nothing was validated' );
    is_deeply( $log, [], 'no wizard was answered' );

    my $w = $run->( $p1, backorder => 'create' );
    is_deeply( $w, ['stock.backorder.confirmation'], 'create: the wizard answered' );
    is_deeply( $log, ['process'], '... with process' );
    is( $fake->record( 'stock.picking', $p1 )->{state}, 'done', '... and the picking is done' );

    my $p2 = staged($fake);
    $run->( $p2, backorder => 'cancel' );
    is_deeply( $log, [ 'process', 'process_cancel_backorder' ], 'cancel: process_cancel_backorder' );

    like( caught { $run->( $p2, backorder => 'yes' ) }, qr/backorder is 'create' or 'cancel', got 'yes'/, 'any other value is usage' );

    # through the runner: a change with no choice is held, not failed, and says why
    my $p3  = staged($fake);
    my $plan = run_op( $fake, 'test.backorder', picking => $p3 );
    ok( ( grep { /scope checked at apply for test\.backorder/ } @{ $plan->notes } ), 'a custom change with no calls says its scope is checked at apply' );
    my $r = apply( $fake, $plan );
    is_deeply( [ @{ $r->counts }{qw(done held failed)} ], [ 0, 1, 0 ], 'held, not failed' ) or diag explain $r->counts;
    my $h = $r->to_hash->{held_changes};
    is( $h->[0]{hold}, 'backorder-choice', 'the result names the hold' );
    like( $h->[0]{reason}, qr/short Compost 40L demand 10 done 6/, '... and the moves short' );
    is( ( grep { ( $_->{outcome} // '' ) eq 'held' && ( $_->{hold} // '' ) eq 'backorder-choice' } @{ journal($r) } ), 1, 'the journal has it' );
    my $r2 = apply( $fake, run_op( $fake, 'test.backorder', picking => $p3, backorder => 'create' ) );
    is( $r2->counts->{done}, 1, 'with a choice the same change is done' );
    is( $fake->record( 'stock.picking', $p3 )->{state}, 'done', 'and the picking is done' );
}

# --- O-13: a transfer of several lines ------------------------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    $fake->insert( 'stock.quant.package', { name => 'PAL-6' } );
    my $pk = (sort { $a <=> $b } keys %{ $fake->{data}{'stock.quant.package'} })[-1];
    my @q = map { $fake->insert( 'stock.quant', { product_id => $_->[0], lot_id => $_->[1], location_id => 1, package_id => $pk, quantity => $_->[2], reserved_quantity => 0 } ) }
        ( [ 1, 1, 4 ], [ 1, 2, 3 ], [ 2, 3, 5 ] );
    my @lines = (
        { product => 'C40', lot => 'L1', quantity => '4', package => 'PAL-6', result_package => 'PAL-6' },
        { product => 'C40', lot => 'L2', quantity => '3', package => 'PAL-6', result_package => 'PAL-6' },
        { product => 'P30', lot => 'L3', quantity => '5', package => 'PAL-6', result_package => 'PAL-6' },
    );
    my %p = ( from => 'WH/Stock', to => 'WH/Stock/Bay A', reason => 'PAL-6 goes to Bay A' );
    my $plan = run_op( $fake, 'stock.transfer', %p, lines => \@lines );
    is_deeply( $plan->buckets, { transfer => 1 }, 'one transfer for three lines' );
    my $c = $plan->changes->[0];
    is( scalar @{ $c->{vals}{lines} }, 3, 'the change carries the three lines' );
    is_deeply( [ sort { $a->{quant} <=> $b->{quant} } @{ $c->{vals}{expect} } ], [ map { { quant => $_, quantity => 0 } } @q ], 'each quant is predicted at zero' );
    ok( ( grep { $_->[0] eq 'stock.picking' && $_->[1] eq 'button_validate' } @{ $c->{calls} } ), 'the change declares its calls' );
    like( $c->{reason}, qr/4 of \[C40\] Compost 40L L1 in PAL-6/, 'the reason lists the lines' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied' ) or diag explain [ grep { /"failed"/ } map { Odoo::Ops::json()->encode($_) } @{ journal($r) } ];
    is( $r->verified, 1, 'read back' );
    my %at = map { $_->{id} => $_ } values %{ $fake->{data}{'stock.quant'} };
    is_deeply( [ map { $at{$_}{quantity} } @q ], [ 0, 0, 0 ], 'all three left WH/Stock' );
    my @there = sort { $a->{lot_id} <=> $b->{lot_id} } grep { $_->{location_id} == 5 && ( $_->{package_id} // 0 ) == $pk } values %{ $fake->{data}{'stock.quant'} };
    is_deeply( [ map { [ $_->{product_id}, $_->{lot_id}, $_->{quantity} ] } @there ], [ [ 1, 1, 4 ], [ 1, 2, 3 ], [ 2, 3, 5 ] ], 'and arrived in Bay A, in PAL-6' );
    my @picks = grep { ( $_->{origin} // '' ) =~ /^transfer:/ } values %{ $fake->{data}{'stock.picking'} };
    is( scalar @picks, 1, 'one picking' );
    is( scalar( grep { $_->{picking_id} == $picks[0]{id} } values %{ $fake->{data}{'stock.move'} } ), 2, 'with a move for each product' );
    is( scalar( grep { ( $_->{picking_id} // 0 ) == $picks[0]{id} } values %{ $fake->{data}{'stock.move.line'} } ), 3, 'and a line for each' );

    # the way back is the same three lines reversed
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { reverse => 1 }, 'revert plans one opposite transfer' );
    is( scalar @{ $undo->changes->[0]{vals}{lines} }, 3, 'of three lines' );
    my $rr = apply( $fake, $undo );
    ok( $rr->ok, 'the revert applied' ) or diag explain [ grep { /"failed"/ } map { Odoo::Ops::json()->encode($_) } @{ journal($rr) } ];
    is_deeply( [ map { $at{$_}{quantity} } @q ], [ 4, 3, 5 ], 'the pallet is back' );

    # the rows are checked before anything is planned
    like( caught { run_op( $fake, 'stock.transfer', %p, lines => [ $lines[0], { product => 'C40' } ] ) }, qr/row 2: key 'quantity' is required/, 'a row without a quantity names its number' );
    like( caught { run_op( $fake, 'stock.transfer', %p, lines => [ { %{ $lines[0] }, extra => 1 } ] ) }, qr/row 1: key 'extra' is not declared/, 'an undeclared key is refused' );
    like( caught { run_op( $fake, 'stock.transfer', %p, lines => [ { %{ $lines[0] }, quantity => '0' } ] ) }, qr/row 1: key 'quantity' must be a positive number/, 'zero is refused' );
    like( caught { run_op( $fake, 'stock.transfer', %p, lines => [ { %{ $lines[0] }, lot => 'NOPE' } ] ) }, qr/row 1: no lot 'NOPE' of C40/, 'an unknown lot is refused' );
    like( caught { run_op( $fake, 'stock.transfer', %p, lines => [ { %{ $lines[0] }, product => 'ZZZ' } ] ) }, qr/row 1: no product with default_code 'ZZZ'/, 'an unknown product is refused' );
    like( caught { run_op( $fake, 'stock.transfer', %p, lines => [] ) }, qr/holds no rows/, 'no rows is refused' );
    my $json = run_op( $fake, 'stock.transfer', %p, lines => Odoo::Ops::json()->encode( [ $lines[0] ] ) );
    is( scalar @{ $json->changes->[0]{vals}{lines} }, 1, 'the lines may be the JSON text of the array (--set lines=JSON)' );
    my $d = $reg->class_for('stock.transfer')->params->{lines};
    is_deeply( [ $d->{type}, $d->{max} ], [ 'rows', 50 ], 'describe declares the rows' );
}

# --- O-15: a call reads the model's state back ---------------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    $fake->{methods}{'stock.move.action_assign'} = sub { 1 };
    my $pid = $fake->insert( 'stock.picking', { name => 'WH/INT/ST', state => 'confirmed', picking_type_id => 3, location_id => 1, location_dest_id => 5 } );
    my $r = apply( $fake, run_op( $fake, 'test.call', model => 'stock.picking', id => $pid, method => 'action_assign', declare => 'action_assign,read' ) );
    ok( $r->ok, 'the call applied' );
    is( $r->verified, 1, 'and it is verified' );
    my ($e) = grep { ( $_->{action} // '' ) eq 'call' } @{ journal($r) };
    is( $e->{state_read}, 'state confirmed -> assigned', 'it says what the state was and is' );
    is_deeply( $e->{after}, { ids => [$pid], state => 'assigned' }, 'the after-image is the state' );

    my $mv = $fake->insert( 'stock.move', { name => 'm', product_id => 1, product_uom_qty => 1, picking_id => $pid, state => 'confirmed', location_id => 1, location_dest_id => 5, product_uom => 1 } );
    my $r2 = apply( $fake, run_op( $fake, 'test.call', model => 'stock.move', id => $mv, method => 'action_assign', declare => 'action_assign,read' ) );
    is( $r2->not_verified, 1, 'a model with no state field stays not verified' );
    my ($e2) = grep { ( $_->{action} // '' ) eq 'call' } @{ journal($r2) };
    like( $e2->{unverified}, qr/not verified: stock\.move names no state field in its behaviour file/, 'and says why' );

    my $r3 = apply( $fake, run_op( $fake, 'test.call', model => 'stock.picking', id => $pid, method => 'action_assign', declare => 'action_assign,read',
        verify => { model => 'stock.picking', ids => [$pid], fields => { state => 'assigned' } } ) );
    my ($e3) = grep { ( $_->{action} // '' ) eq 'call' } @{ journal($r3) };
    ok( !defined $e3->{state_read}, 'an explicit verify keeps its own read-back' );
    is_deeply( $e3->{after}, { ids => [$pid], state => 'assigned' }, '... and its after-image' );
}

# --- O-16: the scope is checked when the plan is made -------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    my $e = caught { run_op( $fake, 'test.call', model => 'stock.picking', id => 1, method => 'action_assign', declare => 'read' ) };
    is( $e->code, 'scope', 'a call outside the scope is refused at plan, as a scope refusal' ) or diag $e;
    like( $e->message, qr/will call stock\.picking\.action_assign \(change 1\), which the operation does not declare/, 'it names the pair and the change' );
    like( $e->fix, qr/read_scope or write_scope.*calls => /, 'and the fix' );
    $e = caught { run_op( $fake, 'test.call', model => 'stock.picking', id => 1, action => 'write', declare => 'write' ) };
    like( $e->message, qr/stock\.picking\.read \(change 1\)/, 'a write needs its read-back declared' );
    $e = caught { run_op( $fake, 'test.call', model => 'stock.picking', id => 1, action => 'unlink', declare => '' ) };
    like( $e->message, qr/stock\.picking\.read \(change 1\); stock\.picking\.unlink \(change 1\)|stock\.picking\.read.*stock\.picking\.unlink/, 'an unlink names every pair missing' );
    $e = caught { run_op( $fake, 'test.call', model => 'stock.picking', id => 1, action => 'create', declare => 'create' ) };
    like( $e->message, qr/stock\.picking\.read/, 'a create needs its read-back' );
    ok( !caught { run_op( $fake, 'test.call', model => 'stock.picking', id => 1, action => 'create', declare => 'create,read' ) }, 'declared, it plans' );
    $e = caught { run_op( $fake, 'test.backorder', picking => 1, calls => [ [ 'stock.picking', 'unlink' ], [ 'stock.picking', 'read' ] ] ) };
    like( $e->message, qr/stock\.picking\.unlink \(change 1\)/, 'a custom change is checked by the calls it declares' );
    unlike( $e->message, qr/stock\.picking\.read/, '... and only the pairs outside the scope are named' );
    ok( !caught { run_op( $fake, 'test.backorder', picking => 1, calls => [ [ 'stock.picking', 'button_validate' ], [ 'stock.picking', 'read' ] ] ) }, 'declared inside the scope, it plans' );
    # the shipped stock operations plan under their own scope
    ok( !caught { run_op( $fake, 'stock.net' ) }, 'stock.net plans under its scope' );
    ok( !caught { run_op( $fake, 'stock.relocate', from => 'WH/Unknown', to => 'WH/Stock/Bay A', reason => 'r' ) }, 'stock.relocate plans under its scope' );
}

# --- O-17: a custom change says whether it can be undone -------------------------------------
{
    my $fake = Odoo::Test::StockFixture->new;
    my $plan = run_op( $fake, 'test.backorder', picking => staged($fake), backorder => 'cancel' );
    like( $plan->changes->[0]{line}, qr/revert: none\z/, 'the plan line of a change with no undo_custom ends revert: none' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    like( $undo->changes->[0]{reason}, qr/^test\.backorder has no inverse: the operation defines no undo_custom/, 'the revert holds it irreversible and names the operation' );
    my $tplan = run_op( $fake, 'stock.relocate', from => 'WH/Unknown', to => 'WH/Stock/Bay A', reason => 'r' );
    ok( !( grep { defined $_->{line} && $_->{line} =~ /revert: none/ } @{ $tplan->changes } ), 'an operation with an undo_custom is not marked' );
}

done_testing;
