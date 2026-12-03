use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock-56 live, on a disposable Odoo (docs/specs/stock-56.md): stock.transfer with stop=reserved reserves a named
# package or lot. A whole pallet of two products is reserved (a move line per quant, no action_assign), shown as
# assigned with the quants' reservation raised and loose stock of the same products left alone, validated with
# stock.validate and found at the destination in its package, then moved back; a pallet reserved and cancelled
# leaves its quants unreserved; a lot row; the holds (short-stock, reserved-quant, no-match). On 16 (no picked field) a
# named row is held needs-17 and nothing is touched. Records are stamped
# st56-NNNNN; the pickings left open are cancelled, the stock the run made is counted back to zero with
# stock.adjust and its products archived at the end. FACT lines are what the run saw.
#
#   ODOO_OOM_LIVE_STOCK56=1 ODOO_OOM_OPS_CONF=<ops config with allow_writes = 1> prove -l t/194-stock-56-live.t

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK56=1 to run the live stock-56 checks' if ( $ENV{ODOO_OOM_LIVE_STOCK56} // '' ) ne '1';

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
    my $dir = tempdir( 'st56-XXXX', DIR => $runs );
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
my $stamp = 'st56-' . substr( time, -5 );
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
    L => $odoo->model('product.product')->create( { name => "$stamp L", default_code => "$stamp-L", %kind, tracking => 'lot' } ),
);
my $company = $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0];
my $lot_a = $odoo->model('stock.lot')->create( { name => "$stamp-LL", product_id => $prod{L}, company_id => $company } );
my $lot_b = $odoo->model('stock.lot')->create( { name => "$stamp-LM", product_id => $prod{L}, company_id => $company } );
my $pkg    = $odoo->model( $prof->model_name('package') )->create( { name => "$stamp-PAL" } );
my $quant = $odoo->model('stock.quant');
sub put ($product, $location, $qty, %o) {
    my $id = $quant->create( { product_id => $product, location_id => $location, quantity => $qty, %o } );
    return ref $id eq 'ARRAY' ? $id->[0] : $id;
}
sub sum_where ($field, $domain) {
    my $t = 0;
    $t += $_->{$field} for @{ $quant->search_read( $domain, [$field] ) };
    return 0 + sprintf( '%.3f', $t );
}
sub qty_at ($product, $location, %o) { sum_where( 'quantity', [ [ 'product_id', '=', $product ], [ 'location_id', '=', $location ], ( $o{package} ? [ 'package_id', '=', $o{package} ] : () ) ] ) }
sub reserved_at ($product, $location, %o) { sum_where( 'reserved_quantity', [ [ 'product_id', '=', $product ], [ 'location_id', '=', $location ], ( $o{package} ? [ 'package_id', '=', $o{package} ] : () ) ] ) }
# loose stock of A is made first, so Odoo's own choice would take it before the pallet
put( $prod{A}, $stock, 5 );
put( $prod{A}, $stock, 10, package_id => $pkg );
put( $prod{B}, $stock, 6,  package_id => $pkg );
put( $prod{L}, $stock, 8,  lot_id => $lot_a );
put( $prod{L}, $stock, 8,  lot_id => $lot_b );
pass("seeded $stamp on Odoo $series: pallet $stamp-PAL of A 10 and B 6, loose A 5, lot LL 8 and lot LM 8 of L");

my $picking = $odoo->model( $prof->model_name('picking') );
my $mline   = $odoo->model( $prof->model_name('move_line') );
sub state_of ($pid) { $picking->read_one( $pid, ['state'] )->{state} }
my @open;
sub reserve ($label, @rows) {
    my $plan = run_op( 'stock.transfer', from => $stock_name, to => $bay_name, reason => "$stamp: $label", stop => 'reserved', lines => \@rows );
    my $res = apply($plan);
    ok( $res->ok, "$label: applied" ) or diag explain [ failed_lines($res) ];
    my $e = custom($res);
    push @open, $e->{id} if $e;
    return ( $res, $e->{id}, $e );
}
sub plan_buckets ( @rows ) { run_op( 'stock.transfer', from => $stock_name, to => $bay_name, reason => "$stamp: plan", stop => 'reserved', lines => \@rows )->buckets }

my $reserves = $f->( move_line => 'picked' ) ? 1 : 0;
if ($reserves) {
# --- a whole pallet: reserved as named, validated, moved back ---------------------------------------------
my ( $res_p, $pid_p, $e_p ) = reserve( 'pallet', { package => "$stamp-PAL" } );
is( $res_p->verified, 1, 'the reserved pallet is verified' );
is( state_of($pid_p), 'assigned', 'the picking is assigned' );
my @took = sort { $a <=> $b } map { $_->{quantity} } @{ $e_p->{returned}{lines} };
is_deeply( \@took, [ 6, 10 ], 'a line per quant, each at its full quantity' );
is( scalar @{ $e_p->{returned}{moves} }, 2, 'a move per product' );
is_deeply( [ map { [ @$_{qw(planned reserved)} ] } sort { $a->{planned} <=> $b->{planned} } @{ $e_p->{returned}{moves} } ], [ [ 6, 6 ], [ 10, 10 ] ], 'planned against reserved: 6 of 6, 10 of 10' );
is( reserved_at( $prod{A}, $stock, package => $pkg ), 10, 'the pallet quant of A is reserved' );
is( reserved_at( $prod{B}, $stock, package => $pkg ), 6, 'and of B' );
is( reserved_at( $prod{A}, $stock ), 10, 'and the loose A is not reserved (only the pallet is)' );
is( qty_at( $prod{A}, $stock ), 15, 'nothing has moved' );
my $mf = $mline->search_read( [ [ 'picking_id', '=', $pid_p ] ], [ grep { defined } ( $f->( move_line => 'reserved' ), $f->( move_line => 'done' ), $f->( move_line => 'picked' ), 'package_id', 'result_package_id' ) ] );
fact( 'move lines', join( '; ', map { my $l = $_; join( ' ', map { "$_=" . ( ref $l->{$_} ? $l->{$_}[0] : $l->{$_} // 'null' ) } sort keys %$l ) } @$mf ) );
is( scalar( grep { ( $_->{package_id} && $_->{package_id}[0] == $pkg ) && ( $_->{result_package_id} && $_->{result_package_id}[0] == $pkg ) } @$mf ), 2, 'both lines carry the package and the same result package' );
fact( 'reserved', "$e_p->{returned}{name} state $e_p->{returned}{state}" );
my $vres = apply( run_op( 'stock.validate', pickings => $pid_p ) );
ok( $vres->ok, 'stock.validate applied' ) or diag explain [ failed_lines($vres) ];
is( $vres->verified, 1, '... verified' );
is( state_of($pid_p), 'done', 'the picking is done' );
is( qty_at( $prod{A}, $bay, package => $pkg ), 10, 'A arrived in the bay, in the pallet' );
is( qty_at( $prod{B}, $bay, package => $pkg ), 6, 'and B' );
is( qty_at( $prod{A}, $stock ), 5, 'the loose A is where it was' );
is( reserved_at( $prod{A}, $stock ), 0, 'nothing is reserved' );
# the pallet goes back (a validated transfer naming the package whole)
{
    my $plan = run_op( 'stock.transfer', from => $bay_name, to => $stock_name, reason => "$stamp: back", lines => [
        { product => "$stamp-A", quantity => '10', package => "$stamp-PAL", result_package => "$stamp-PAL" },
        { product => "$stamp-B", quantity => '6', package => "$stamp-PAL", result_package => "$stamp-PAL" } ] );
    my $back = apply($plan);
    ok( $back->ok, 'the pallet moved back' ) or diag explain [ failed_lines($back) ];
    is( qty_at( $prod{A}, $stock, package => $pkg ), 10, '... A is in the stock again in its package' );
    is( qty_at( $prod{B}, $bay ), 0, '... and the bay holds none of B' );
}

# --- reserved, then cancelled: the quants are unreserved -------------------------------------------------------
{
    my ( $r, $pid ) = reserve( 'pallet again', { package => "$stamp-PAL" } );
    is( reserved_at( $prod{A}, $stock, package => $pkg ), 10, 'reserved' );
    is_deeply( plan_buckets( { package => "$stamp-PAL" } ), { 'reserved-quant' => 1 }, 'the same pallet again is held reserved-quant' );
    my $cres = apply( run_op( 'stock.cancel', pickings => $pid ) );
    ok( $cres->ok, 'stock.cancel applied' ) or diag explain [ failed_lines($cres) ];
    is( state_of($pid), 'cancel', 'the picking is cancelled' );
    is( reserved_at( $prod{A}, $stock, package => $pkg ), 0, 'the pallet quant of A is unreserved' );
    is( reserved_at( $prod{B}, $stock, package => $pkg ), 0, 'and of B' );
    # the revert of a reserved pallet cancels it too
    my ( $r2, $pid2 ) = reserve( 'pallet revert', { package => "$stamp-PAL" } );
    my $rev = apply( Odoo::Ops::Runner->revert_plan( ctx(), $r2->to_hash->{journal} ) );
    ok( $rev->ok, 'the revert applied' ) or diag explain [ failed_lines($rev) ];
    is( state_of($pid2), 'cancel', '... cancelled' );
    is( reserved_at( $prod{B}, $stock, package => $pkg ), 0, '... and the pallet is unreserved' );
}

# --- a lot row; the holds ---------------------------------------------------------------------------------------
{
    my ( $r, $pid, $e ) = reserve( 'lot', { product => "$stamp-L", lot => "$stamp-LM", quantity => '5' } );
    is( state_of($pid), 'assigned', 'a lot row: the picking is assigned' );
    my $lq = $quant->search_read( [ [ 'product_id', '=', $prod{L} ], [ 'lot_id', '=', $lot_b ] ], [ 'reserved_quantity' ] );
    is( $lq->[0]{reserved_quantity}, 5, 'five of lot LM are reserved' );
    my $oq = $quant->search_read( [ [ 'product_id', '=', $prod{L} ], [ 'lot_id', '=', $lot_a ] ], [ 'reserved_quantity' ] );
    is( $oq->[0]{reserved_quantity}, 0, 'and none of the other lot' );
    my $lv = apply( run_op( 'stock.validate', pickings => $pid ) );
    ok( $lv->ok, 'the lot row validates' ) or diag explain [ failed_lines($lv) ];
    my $at = $quant->search_read( [ [ 'product_id', '=', $prod{L} ], [ 'location_id', '=', $bay ] ], [ 'quantity', 'lot_id' ] );
    is_deeply( [ map { [ $_->{quantity}, $_->{lot_id}[0] ] } @$at ], [ [ 5, $lot_b ] ], 'five of lot LM are in the bay' );
    is_deeply( plan_buckets( { product => "$stamp-L", lot => "$stamp-LM", quantity => '4' } ), { 'short-stock' => 1 }, 'lot LM has 3 left: 4 is held short-stock' );
    is_deeply( plan_buckets( { package => "$stamp-PAL", product => "$stamp-L" } ), { 'no-match' => 1 }, 'a product that is not in the package: no-match' );
    is_deeply( plan_buckets( { product => "$stamp-L", lot => "$stamp-LL", quantity => '100' } ), { 'short-stock' => 1 }, 'a quantity over the lot: held, never another lot' );
}

} else {
    # 16 reserves only through Odoo's action_assign, which chooses the quant: a named row is held needs-17 and nothing is touched
    is_deeply( plan_buckets( { package => "$stamp-PAL" } ), { 'needs-17' => 1 }, 'on 16 a row naming a package is held needs-17' );
    is_deeply( plan_buckets( { product => "$stamp-L", lot => "$stamp-LM", quantity => '5' } ), { 'needs-17' => 1 }, 'and a lot row' );
    my $pl = run_op( 'stock.transfer', from => $stock_name, to => $bay_name, reason => "$stamp: held", stop => 'reserved', lines => [ { package => "$stamp-PAL" } ] );
    like( $pl->summary->{held}[0]{reason}, qr/16 reserves only through Odoo's action_assign, which chooses the quant.*needs 17 or later/, 'the reason says 16 cannot and 17 is needed' );
    is( scalar @{ $pl->changes }, 1, 'no transfer is planned' );
    is( reserved_at( $prod{A}, $stock, package => $pkg ), 0, 'nothing of the pallet is reserved' );
    is( reserved_at( $prod{A}, $stock ), 0, 'nor the loose stock' );
    fact( 'series 16', 'named package and lot rows held needs-17; nothing written' );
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
    my %code = reverse %prod;
    my %lotname = ( $lot_a => "$stamp-LL", $lot_b => "$stamp-LM" );
    for my $q ( @{ $quant->search_read( [ [ 'product_id', 'in', [ values %prod ] ], [ 'quantity', '!=', 0 ], [ q(location_id.usage), q(=), q(internal) ] ], [ 'product_id', 'location_id', 'lot_id', 'package_id' ] ) } ) {
        my $loc = $odoo->model('stock.location')->read_one( $q->{location_id}[0], ['complete_name'] )->{complete_name};
        push @rows, { product => "$stamp-$code{ $q->{product_id}[0] }", location => $loc, quantity => '0',
            ( $q->{lot_id} ? ( lot => $lotname{ $q->{lot_id}[0] } ) : () ), ( $q->{package_id} ? ( package => "$stamp-PAL" ) : () ) };
    }
    if (@rows) {
        my $adj = apply( run_op( 'stock.adjust', reason => "$stamp: stock counted back to zero", rows => \@rows ) );
        ok( $adj->ok, 'stock.adjust counted ' . scalar(@rows) . ' quants back to zero' ) or diag explain [ failed_lines($adj) ];
    }
    my $left = 0;
    $left += abs $_->{quantity} for @{ $quant->search_read( [ [ 'product_id', 'in', [ values %prod ] ], [ q(location_id.usage), q(=), q(internal) ] ], ['quantity'] ) };
    is( $left, 0, q(no stock of the run is left in an internal location) );
    $odoo->model('product.product')->write( [ values %prod ], { active => JSON::PP::false } );
    pass("archived the $stamp products");
}

done_testing;
