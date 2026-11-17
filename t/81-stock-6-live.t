use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock-6 live, on a disposable Odoo: the backorder choice both ways (O-12), a package of three
# quants moved by one stock.transfer and put back by revert (O-13), numeric-string ids (O-14), the
# state read back after action_assign (O-15), the scope checked at plan (O-16). Records are stamped
# st6-1018-NNNNN; the pickings left open are cancelled and the products archived at the end.
# Gated twice, like t/94: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_STOCK6=1.

BEGIN { $ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops' }

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK6=1 to run the live stock-6 checks' if ( $ENV{ODOO_OOM_LIVE_STOCK6} // '' ) ne '1';

use Odoo::Commands qw(x2m_create);
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Stock::Transfer;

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
    my $dir = tempdir( 'st6-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub journal ($res) { ( Odoo::Ops::Journal->read( $res->to_hash->{journal} ) )[1] }
sub failed_lines ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return grep { /"failed"/ } <$jf> }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# the checks read and seed through the context, one call at a time under a scope of that one method, so a
# key config and a password config (oomhr18) are driven the same way
my $ctx0 = ctx();
my $odoo = LiveClient->new($ctx0);
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'stock' ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'stock is not installed' if !@$mods;
my $prof = Odoo::Ops::Profile->load( pack => 'stock', series => $series );
my $f = sub ($lm, $lf) { $prof->has_field( $lm => $lf ) ? $prof->field( $lm => $lf ) : undef };

# --- seed ---------------------------------------------------------------------------------
my $stamp = 'st6-1018-' . substr( time, -5 );
sub ensure ($model, $domain, $vals, %opts) {
    my $m = $odoo->model($model);
    my $r = $m->search( $domain, limit => 1, %opts );
    return $r->[0] if @$r;
    return $m->create($vals);
}
my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], [ 'lot_stock_id', 'view_location_id' ] ) };
my $stock = $wh->{lot_stock_id}[0];
my $bay   = ensure( 'stock.location', [ [ 'complete_name', '=', ( $odoo->model('stock.location')->read_one( $stock, ['complete_name'] )->{complete_name} ) . '/Bay A' ] ],
    { name => 'Bay A', location_id => $stock, usage => 'internal' } );
my $stock_name = $odoo->model('stock.location')->read_one( $stock, ['complete_name'] )->{complete_name};
my $bay_name   = $odoo->model('stock.location')->read_one( $bay,   ['complete_name'] )->{complete_name};
my $pf   = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => JSON::PP::true );
my %prod = map { $_ => $odoo->model('product.product')->create( { name => "$stamp $_", default_code => "$stamp-$_", %kind } ) } qw(A B C D E);
my $pkg_model = $series >= 19 ? 'stock.package' : 'stock.quant.package';
my $quant = $odoo->model('stock.quant');
sub put ($product, $location, $package, $qty) {
    my $id = $quant->create( { product_id => $product, location_id => $location, quantity => $qty, ( $package ? ( package_id => $package ) : () ) } );
    return ref $id eq 'ARRAY' ? $id->[0] : $id;
}
sub qty_at ($product, $location, $package = undef) {
    my $rows = $quant->search_read( [ [ 'product_id', '=', $product ], [ 'location_id', '=', $location ], [ 'package_id', '=', $package || JSON::PP::false ] ], ['quantity'] );
    my $t = 0;
    $t += $_->{quantity} for @$rows;
    return 0 + sprintf( '%.3f', $t );
}
put( $prod{$_}, $stock, undef, 30 ) for qw(A B);
pass("seeded $stamp on Odoo $series");

# a picking staged with `done` of `demand`, validated by nobody yet
my @open;
sub stage ($product, $demand, $done, $name) {
    my $type = Odoo::Ops::Stock::Transfer::_internal_type( $odoo, $prof, $stock );
    my $uom  = $odoo->model('product.product')->read_one( $product, ['uom_id'] )->{uom_id}[0];
    my %pick = (
        $f->( picking => 'type' ) => $type, $f->( picking => 'source' ) => $stock, $f->( picking => 'destination' ) => $bay,
        $f->( picking => 'origin' ) => "$stamp:$name",
        $f->( picking => 'moves' ) => [ x2m_create( {
            ( $f->( move => 'name' ) ? ( $f->( move => 'name' ) => $name ) : () ),
            $f->( move => 'product' ) => $product, $f->( move => 'demand' ) => $demand, $f->( move => 'uom' ) => $uom,
            $f->( move => 'source' ) => $stock, $f->( move => 'destination' ) => $bay } ) ],
    );
    # no immediate flag: on 16 an immediate transfer never asks about a backorder
    my $picking = $odoo->model( $prof->model_name('picking') );
    my $pid = $picking->create( \%pick );
    $picking->call( 'action_confirm', [ [$pid] ] );
    push @open, $pid;
    my $mv = $odoo->model( $prof->model_name('move') )->search_read( [ [ $f->( move => 'picking' ), '=', $pid ] ], ['id'] )->[0]{id};
    my $line = $odoo->model( $prof->model_name('move_line') );
    my $old  = $line->search( [ [ $f->( move_line => 'picking' ), '=', $pid ] ] );
    $line->unlink($old) if @$old;
    my %ml = ( $f->( move_line => 'move' ) => $mv, $f->( move_line => 'picking' ) => $pid, $f->( move_line => 'product' ) => $product,
        $f->( move_line => 'source' ) => $stock, $f->( move_line => 'destination' ) => $bay, $f->( move_line => 'done' ) => $done, product_uom_id => $uom );
    $ml{ $f->( move_line => 'picked' ) } = JSON::PP::true if $f->( move_line => 'picked' );
    $line->create( \%ml );
    return $pid;
}
sub state_of ($pid) { $odoo->model( $prof->model_name('picking') )->read_one( $pid, ['state'] )->{state} }
sub backorders_of ($pid) { $odoo->model( $prof->model_name('picking') )->search( [ [ 'backorder_id', '=', $pid ] ] ) }

# --- O-14: a string id is read as a number ---------------------------------------------------
{
    my %by = ( $prod{A} => 1 );
    my $rows = $odoo->model('product.product')->read( [ keys %by ], ['default_code'] );
    is( $rows->[0]{default_code}, "$stamp-A", 'read of an id that was a hash key answers (O-14)' );
    like( caught { $odoo->model('product.product')->read( ['A'] ) }, qr/a record id must be a positive integer, got 'A'/, 'a word is refused by name, before Odoo' );
}

# --- O-12: the backorder choice, both ways -----------------------------------------------------
{
    my $p1 = stage( $prod{A}, 10, 6, 'bo-create' );
    my $r0 = apply( run_op( 'test.backorder', picking => $p1 ) );
    is( $r0->counts->{held}, 1, 'no choice: the change is held' ) or diag explain [ $r0->counts, failed_lines($r0) ];
    my $h = $r0->to_hash->{held_changes}[0];
    is( $h->{hold}, 'backorder-choice', 'held backorder-choice' );
    like( $h->{reason}, qr/short .*demand 10(?:\.0)? done 6(?:\.0)?/, 'naming the move short' ) or diag $h->{reason};
    isnt( state_of($p1), 'done', 'nothing was validated' );
    my $r1 = apply( run_op( 'test.backorder', picking => $p1, backorder => 'create' ) );
    ok( $r1->ok && $r1->counts->{done} == 1, 'create: validated' ) or diag explain [ $r1->counts, failed_lines($r1) ];
    is( state_of($p1), 'done', 'the picking is done' );
    my $bo = backorders_of($p1);
    is( scalar @$bo, 1, 'and Odoo made a backorder' );
    my $bo_move = $odoo->model( $prof->model_name('move') )->search_read( [ [ $f->( move => 'picking' ), '=', $bo->[0] ] ], [ $f->( move => 'demand' ) ] );
    is( $bo_move->[0]{ $f->( move => 'demand' ) }, 4, 'for the four that were short' );
    push @open, @$bo;
    is( qty_at( $prod{A}, $bay ), 6, 'six arrived in Bay A' );

    my $p2 = stage( $prod{A}, 10, 6, 'bo-cancel' );
    my $r2 = apply( run_op( 'test.backorder', picking => $p2, backorder => 'cancel' ) );
    ok( $r2->ok && $r2->counts->{done} == 1, 'cancel: validated' ) or diag explain [ $r2->counts, failed_lines($r2) ];
    is( state_of($p2), 'done', 'the picking is done' );
    is( scalar @{ backorders_of($p2) }, 0, 'and no backorder was made' );
    is( qty_at( $prod{A}, $bay ), 12, 'six more arrived' );
}

# --- O-13: a package of three quants moves by one transfer, and comes back -----------------------
{
    my $pk = $odoo->model($pkg_model)->create( { name => "$stamp-PAL" } );
    my @q  = ( put( $prod{C}, $stock, $pk, 4 ), put( $prod{D}, $stock, $pk, 3 ), put( $prod{E}, $stock, $pk, 5 ) );
    my @lines = map { { product => "$stamp-$_->[0]", quantity => $_->[1], package => "$stamp-PAL", result_package => "$stamp-PAL" } } [ C => 4 ], [ D => 3 ], [ E => 5 ];
    my $plan = run_op( 'stock.transfer', from => $stock_name, to => $bay_name, reason => "$stamp: the pallet goes to Bay A", lines => \@lines );
    is_deeply( $plan->buckets, { transfer => 1 }, 'one transfer for the three lines' );
    is( scalar @{ $plan->changes->[0]{vals}{expect} }, 3, 'each of the three quants is predicted' );
    my $res = apply($plan);
    ok( $res->ok, 'applied' ) or diag explain [ failed_lines($res) ];
    is( $res->verified, 1, 'read back: the picking done, the three quants as predicted' );
    is_deeply( [ map { qty_at( $prod{$_}, $stock, $pk ) } qw(C D E) ], [ 0, 0, 0 ], 'nothing of the pallet is left in the source' );
    is_deeply( [ map { qty_at( $prod{$_}, $bay, $pk ) } qw(C D E) ], [ 4, 3, 5 ], 'all three arrived in Bay A, in the pallet' );
    my $pick_id = ( grep { ( $_->{action} // '' ) eq 'custom' && ( $_->{outcome} // '' ) eq 'done' } @{ journal($res) } )[0]{id};
    is( scalar @{ $odoo->model( $prof->model_name('move_line') )->search( [ [ $f->( move_line => 'picking' ), '=', $pick_id ] ] ) }, 3, 'the one picking has three lines' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} );
    is_deeply( $undo->buckets, { reverse => 1 }, 'revert plans the way back as one transfer' );
    my $back = apply($undo);
    ok( $back->ok, 'the revert applied' ) or diag explain [ failed_lines($back) ];
    is_deeply( [ map { qty_at( $prod{$_}, $stock, $pk ) } qw(C D E) ], [ 4, 3, 5 ], 'the pallet is back in the source' );
}

# --- O-15: a call reads the state back ------------------------------------------------------------
{
    my $picking = $odoo->model( $prof->model_name('picking') );
    my $pid = stage( $prod{D}, 2, 0, 'assign' );
    my $before = state_of($pid);
    # D has no free stock in the source now (it is all in the pallet that came back, so reserved by nobody): make sure it is short, then give it
    my $r = apply( run_op( 'test.call', model => $prof->model_name('picking'), id => $pid, method => 'action_assign', declare => 'action_assign,read' ) );
    ok( $r->ok, 'action_assign applied' ) or diag explain [ failed_lines($r) ];
    my ($e) = grep { ( $_->{action} // '' ) eq 'call' } @{ journal($r) };
    my $now = state_of($pid);
    is( $r->verified, 1, 'the call is verified (O-15)' );
    like( $e->{state_read}, qr/\Astate \w+ -> \Q$now\E\z/, "it says the state it read: $e->{state_read}" );
    is( $e->{after}{state}, $now, 'and the after-image holds it' );
    push @open, $pid;
}

# --- O-16: the scope is checked at plan --------------------------------------------------------------
{
    my $e = caught { run_op( 'test.call', model => $prof->model_name('picking'), id => 1, method => 'action_assign', declare => 'read' ) };
    is( $e && $e->code, 'scope', 'a call outside the declared scope is refused at plan' );
    ok( !caught { run_op( 'stock.relocate', from => $bay_name, to => $stock_name, reason => $stamp ) }, 'stock.relocate plans under its scope' );
    ok( !caught { run_op( 'stock.net' ) }, 'stock.net plans under its scope' );
}

# --- clean up ------------------------------------------------------------------------------------------
{
    my $picking = $odoo->model( $prof->model_name('picking') );
    for my $pid (@open) {
        next if state_of($pid) =~ /^(?:done|cancel)\z/;
        eval { $picking->call( 'action_cancel', [ [$pid] ] ) };
    }
    my @left = grep { state_of($_) !~ /^(?:done|cancel)\z/ } @open;
    is_deeply( \@left, [], 'every picking left open was cancelled' );
    $odoo->model('product.product')->write( [ values %prod ], { active => JSON::PP::false } );
    pass("archived the $stamp products");
}

done_testing;
