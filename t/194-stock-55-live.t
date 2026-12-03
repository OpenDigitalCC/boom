use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock-55 live, on a disposable Odoo (docs/specs/stock-55.md): a transfer that stops at reserved
# (stock.transfer stop=reserved), then validated (stock.validate) on a real internal transfer; reserved,
# then cancelled (stock.cancel) and reverted; a reservation short of the demand, reported, held without
# a backorder choice and validated with one; a pallet whose lot expired after it was reserved, held without allow_expired
# and validated with it; every hold by name; both reverts refused. Records are stamped st55-NNNNN; the
# pickings left open are cancelled, the stock the run made is counted back to zero with stock.adjust
# and its products archived at the end. FACT lines are what the run saw.
#
#   ODOO_OOM_LIVE_STOCK55=1 ODOO_OOM_OPS_CONF=<ops config with allow_writes = 1> prove -l t/194-stock-55-live.t

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK55=1 to run the live stock-55 checks' if ( $ENV{ODOO_OOM_LIVE_STOCK55} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

{
    package LiveClient;
    sub new ($c, $ctx) { bless { ctx => $ctx }, $c }
    sub model ($s, $name) { bless { ctx => $s->{ctx}, name => $name }, 'LiveModel' }
    sub server_series ($s) { $s->{ctx}->client->server_series }
    sub uid ($s) { $s->{ctx}->client->uid }
    package LiveModel;
    sub _in ($s, $m, $code) { $s->{ctx}->guard->with_scope( { $s->{name} => [$m] }, 'live-test', $code ) }
    sub _m ($s) { $s->{ctx}->client->model( $s->{name} ) }
    for my $m (qw(read read_one search search_read create write unlink)) {
        my $real = $m eq 'read_one' ? 'read' : $m;
        no strict 'refs';
        *{"LiveModel::$m"} = sub { my ( $s, @a ) = @_; $s->_in( $real, sub { $s->_m->$m(@a) } ) };
    }
    sub fields ($s) { $s->_m->fields }
    sub call ($s, $method, @a) { $s->_in( $method, sub { $s->_m->call( $method, @a ) } ) }
}

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $reg  = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'st55-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub journal ($res) { ( Odoo::Ops::Journal->read( $res->to_hash->{journal} ) )[1] }
sub failed_lines ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return grep { /"failed"/ } <$jf> }
sub custom ($res) { ( grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($res) } )[0] }
sub fact ($what, $value) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $ctx0 = ctx();
my $odoo = LiveClient->new($ctx0);
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', 'in', [qw(stock product_expiry)] ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'stock and product_expiry are not both installed' if @$mods != 2;
my $prof = Odoo::Ops::Profile->load( pack => 'stock', series => $series );
my $f = sub ($lm, $lf) { $prof->has_field( $lm => $lf ) ? $prof->field( $lm => $lf ) : undef };

# --- seed ---------------------------------------------------------------------------------
my $stamp = 'st55-' . substr( time, -5 );
my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], ['lot_stock_id'] ) };
my $stock = $wh->{lot_stock_id}[0];
my $stock_name = $odoo->model('stock.location')->read_one( $stock, ['complete_name'] )->{complete_name};
my $bay_name   = "$stock_name/Bay $stamp";
my ($bay) = @{ $odoo->model('stock.location')->search( [ [ 'complete_name', '=', $bay_name ] ], limit => 1 ) };
$bay //= $odoo->model('stock.location')->create( { name => "Bay $stamp", location_id => $stock, usage => 'internal' } );
my $pf   = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => JSON::PP::true );
my %prod = (
    A => $odoo->model('product.product')->create( { name => "$stamp A", default_code => "$stamp-A", %kind } ),
    B => $odoo->model('product.product')->create( { name => "$stamp B", default_code => "$stamp-B", %kind } ),
    X => $odoo->model('product.product')->create( { name => "$stamp X", default_code => "$stamp-X", %kind, tracking => 'lot', use_expiration_date => JSON::PP::true } ),
);
my $company = $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0];
my $lot = $odoo->model('stock.lot')->create( { name => "$stamp-LX", product_id => $prod{X}, company_id => $company, expiration_date => '2030-01-01 00:00:00' } );
my $pkg = $odoo->model( $prof->model_name('package') )->create( { name => "$stamp-PAL" } );
my $quant = $odoo->model('stock.quant');
sub put ($product, $location, $qty, %o) {
    my $id = $quant->create( { product_id => $product, location_id => $location, quantity => $qty, %o } );
    return ref $id eq 'ARRAY' ? $id->[0] : $id;
}
sub qty_at ($product, $location) {
    my $t = 0;
    $t += $_->{quantity} for @{ $quant->search_read( [ [ 'product_id', '=', $product ], [ 'location_id', '=', $location ] ], ['quantity'] ) };
    return 0 + sprintf( '%.3f', $t );
}
sub reserved_at ($product, $location) {
    my $t = 0;
    $t += $_->{reserved_quantity} for @{ $quant->search_read( [ [ 'product_id', '=', $product ], [ 'location_id', '=', $location ] ], ['reserved_quantity'] ) };
    return 0 + sprintf( '%.3f', $t );
}
put( $prod{A}, $stock, 30 );
put( $prod{B}, $stock, 30 );
put( $prod{X}, $stock, 8, lot_id => $lot, package_id => $pkg );
pass("seeded $stamp on Odoo $series: A 30, B 30, X 8 in a pallet with an expired lot");

my $picking = $odoo->model( $prof->model_name('picking') );
sub state_of ($pid) { $picking->read_one( $pid, ['state'] )->{state} }
my @open;
sub reserve ($code, $quantity, %o) {
    my $plan = run_op( 'stock.transfer', from => $stock_name, to => $bay_name, reason => "$stamp: $code", stop => 'reserved', lines => [ { product => "$stamp-$code", quantity => $quantity } ], %o );
    is_deeply( $plan->buckets, { transfer => 1 }, "reserve $quantity of $code: planned" );
    my $res = apply($plan);
    ok( $res->ok, '... applied' ) or diag explain [ failed_lines($res) ];
    my $e = custom($res);
    push @open, $e->{id};
    return ( $res, $e->{id}, $e );
}

# --- reserve, then validate, on a real internal transfer -----------------------------------------------
my ( $res_a, $pid_a, $e_a ) = reserve( 'A', '10' );
is( $res_a->verified, 1, 'verified' );
is( state_of($pid_a), 'assigned', 'the picking is assigned, not done' );
my ($ma) = @{ $e_a->{returned}{moves} };
is_deeply( [ @$ma{qw(planned reserved)} ], [ 10, 10 ], 'the move: 10 planned, 10 reserved' );
ok( !$ma->{short}, '... not short' );
is( reserved_at( $prod{A}, $stock ), 10, 'Odoo holds the reservation on the quant' );
is( qty_at( $prod{A}, $stock ), 30, '... and moved nothing' );
fact( 'reserved', "$e_a->{returned}{name} state $e_a->{returned}{state}, 10 of 10 reserved" );
my $vplan = run_op( 'stock.validate', pickings => $pid_a );
is_deeply( $vplan->buckets, { validate => 1 }, 'stock.validate plans the reserved picking' );
my $vres = apply($vplan);
ok( $vres->ok, 'validated' ) or diag explain [ failed_lines($vres) ];
is( $vres->verified, 1, '... and verified' );
is( state_of($pid_a), 'done', 'the picking is done' );
is( qty_at( $prod{A}, $bay ), 10, 'ten arrived in the bay' );
is( qty_at( $prod{A}, $stock ), 20, 'and left the stock' );
is( reserved_at( $prod{A}, $stock ), 0, 'the reservation is used up' );
my $ve = custom($vres);
is( $ve->{returned}{state}, 'done', 'the answer: state after' );
is_deeply( [ $ve->{returned}{backorders}, $ve->{returned}{wizards} ], [ [], [] ], '... no backorder, no wizard' );
# a done picking is held by both operations; its revert is refused
is_deeply( run_op( 'stock.validate', pickings => $pid_a )->buckets, { 'already-done' => 1 }, 'a done picking: stock.validate holds it already-done' );
is_deeply( run_op( 'stock.cancel', pickings => $pid_a )->buckets, { done => 1 }, 'and stock.cancel holds it done' );
my $uv = Odoo::Ops::Runner->revert_plan( ctx(), $vres->to_hash->{journal} );
is_deeply( $uv->buckets, { irreversible => 1 }, 'the revert of the validation is refused' );
like( $uv->summary->{held}[0]{reason}, qr/undone by a return, which is a separate operation/, '... saying a return undoes it' );
my $ur = Odoo::Ops::Runner->revert_plan( ctx(), $res_a->to_hash->{journal} );
my $urr = apply($ur);
is( $urr->counts->{failed}, 1, 'the revert of the reserved transfer, once done, fails' );
like( join( ' ', failed_lines($urr) ), qr/is done and Odoo cannot cancel a done picking/, '... naming the reason' );
is( state_of($pid_a), 'done', '... and the picking is still done' );

# --- reserve, then cancel ---------------------------------------------------------------------------------
{
    my ( $r1, $pid ) = reserve( 'A', '5' );
    is( reserved_at( $prod{A}, $stock ), 5, 'five reserved' );
    my $cres = apply( run_op( 'stock.cancel', pickings => $pid ) );
    ok( $cres->ok, 'stock.cancel applied' ) or diag explain [ failed_lines($cres) ];
    is( $cres->verified, 1, '... verified' );
    is( state_of($pid), 'cancel', 'the picking is cancelled' );
    is( reserved_at( $prod{A}, $stock ), 0, 'the reservation is let go' );
    is( custom($cres)->{returned}{state_before}, 'assigned', 'the answer says what it was' );
    is_deeply( run_op( 'stock.cancel', pickings => $pid )->buckets, { 'already-cancelled' => 1 }, 'cancelling it again: reported, a hold, not an error' );
    is_deeply( run_op( 'stock.validate', pickings => $pid )->buckets, { cancelled => 1 }, 'validating it: held cancelled' );
    my $uc = Odoo::Ops::Runner->revert_plan( ctx(), $cres->to_hash->{journal} );
    is_deeply( $uc->buckets, { irreversible => 1 }, 'the revert of a cancel is refused' );
    like( $uc->summary->{held}[0]{reason}, qr/Odoo has no un-cancel/, '... saying Odoo has no un-cancel' );

    # the revert of a reserved transfer cancels it
    my ( $r2, $pid2 ) = reserve( 'A', '4' );
    my $rev = apply( Odoo::Ops::Runner->revert_plan( ctx(), $r2->to_hash->{journal} ) );
    ok( $rev->ok, 'the revert of a reserved transfer applied' ) or diag explain [ failed_lines($rev) ];
    is( state_of($pid2), 'cancel', '... the picking is cancelled' );
    is( reserved_at( $prod{A}, $stock ), 0, '... and nothing is reserved' );
    is_deeply( run_op( 'stock.validate', pickings => '999999999' )->buckets, { 'not-found' => 1 }, 'an id that is not there: not-found' );
    is_deeply( run_op( 'stock.cancel', pickings => '999999999' )->buckets, { 'not-found' => 1 }, '... on both' );
}

# --- a reservation short of the demand: reported, held without a choice, validated with one -----------------
{
    my ( $r, $pid, $e ) = reserve( 'B', '40' );
    ok( $r->ok, 'a short reservation is not an error' );
    my ($m) = @{ $e->{returned}{moves} };
    is_deeply( [ @$m{qw(planned reserved)} ], [ 40, 30 ], '40 planned, 30 reserved' );
    ok( $m->{short}, '... the move is reported short' );
    fact( 'short', "state $e->{returned}{state}; 40 planned, 30 reserved" );
    my $p0 = run_op( 'stock.validate', pickings => $pid );
    is_deeply( $p0->buckets, { backorder => 1 }, 'without backorder: held' );
    like( $p0->changes->[0]{reason}, qr/stock\.backorder\.confirmation.*backorder=create.*backorder=cancel/, '... naming the wizard and the settings that answer it' );
    is( state_of($pid), $e->{returned}{state}, 'nothing was written to the picking' );
    my $v = apply( run_op( 'stock.validate', pickings => $pid, backorder => 'create' ) );
    ok( $v->ok, 'backorder=create: validated' ) or diag explain [ failed_lines($v) ];
    is( state_of($pid), 'done', '... done' );
    my $ve = custom($v)->{returned};
    is_deeply( $ve->{wizards}, ['stock.backorder.confirmation'], '... the wizard answered' );
    is( scalar @{ $ve->{backorders} }, 1, '... one backorder made' );
    my $bo = $ve->{backorders}[0];
    like( $bo->{name}, qr/\S/, "... named ($bo->{name})" );
    push @open, $bo->{id};
    my $bm = $odoo->model( $prof->model_name('move') )->search_read( [ [ $f->( move => 'picking' ), '=', $bo->{id} ] ], [ $f->( move => 'demand' ) ] );
    is( $bm->[0]{ $f->( move => 'demand' ) }, 10, '... for the ten that were short' );
    is( qty_at( $prod{B}, $bay ), 30, 'the thirty arrived in the bay' );
    my $cb = apply( run_op( 'stock.cancel', pickings => $bo->{id} ) );
    ok( $cb->ok, 'the backorder is cancelled with stock.cancel' ) or diag explain [ failed_lines($cb) ];
    is( state_of( $bo->{id} ), 'cancel', '... cancelled' );
}

# --- a pallet with an expired lot: held without allow_expired, done with it ---------------------------------
{
    my ( $r, $pid ) = reserve( 'X', '8' );
    # 17 and later never reserve a lot already past its expiry (the lot is seeded valid, reserved, then expires), so the pallet is reserved first
    is( reserved_at( $prod{X}, $stock ), 8, 'the pallet is reserved' );
    $odoo->model('stock.lot')->write( [$lot], { expiration_date => '2020-01-01 00:00:00' } );
    my $pl = run_op( 'stock.validate', pickings => $pid );
    is_deeply( $pl->buckets, { expiry => 1 }, 'without allow_expired: held' );
    like( $pl->changes->[0]{reason}, qr/lot past its expiry \(\Q$stamp\E-LX expired 2020-01-01\).*expiry\.picking\.confirmation.*allow_expired=1/, '... naming the lot, the wizard and the setting' );
    is( state_of($pid), 'assigned', 'nothing was written to the picking' );
    my $v = apply( run_op( 'stock.validate', pickings => $pid, allow_expired => 1 ) );
    ok( $v->ok, 'with allow_expired: validated' ) or diag explain [ failed_lines($v) ];
    is( $v->verified, 1, '... verified' );
    is( state_of($pid), 'done', '... done' );
    is_deeply( custom($v)->{returned}{wizards}, ['expiry.picking.confirmation'], '... the expiry wizard was answered' );
    is( qty_at( $prod{X}, $bay ), 8, 'the pallet arrived in the bay' );
}

# --- clean up: pickings left open cancelled, the stock the run made counted back to zero -----------------------
{
    for my $pid (@open) {
        next if state_of($pid) =~ /^(?:done|cancel)\z/;
        eval { $picking->call( 'action_cancel', [ [$pid] ] ) };
    }
    my @left = grep { state_of($_) !~ /^(?:done|cancel)\z/ } @open;
    is_deeply( \@left, [], 'every picking left open was cancelled' );
    my @rows;
    for my $q ( @{ $quant->search_read( [ [ 'product_id', 'in', [ values %prod ] ], [ 'quantity', '!=', 0 ] ], [ 'product_id', 'location_id', 'lot_id', 'package_id' ] ) } ) {
        my $loc = $odoo->model('stock.location')->read_one( $q->{location_id}[0], ['complete_name'] )->{complete_name};
        my ($code) = grep { $prod{$_} == $q->{product_id}[0] } keys %prod;
        push @rows, { product => "$stamp-$code", location => $loc, quantity => '0',
            ( $q->{lot_id} ? ( lot => "$stamp-LX" ) : () ), ( $q->{package_id} ? ( package => "$stamp-PAL" ) : () ) };
    }
    if (@rows) {
        my $adj = apply( run_op( 'stock.adjust', reason => "$stamp: stock counted back to zero", rows => \@rows ) );
        ok( $adj->ok, 'stock.adjust counted ' . scalar(@rows) . ' quants back to zero' ) or diag explain [ failed_lines($adj) ];
    }
    my $left = 0;
    $left += abs $_->{quantity} for @{ $quant->search_read( [ [ 'product_id', 'in', [ values %prod ] ], [ q(location_id.usage), q(=), q(internal) ] ], ['quantity'] ) };
    is( $left, 0, q(no stock of the run is left in an internal location (Odoo keeps the counterpart in Virtual Locations/Inventory adjustment)) );
    $odoo->model('product.product')->write( [ values %prod ], { active => JSON::PP::false } );
    pass("archived the $stamp products");
}

done_testing;
