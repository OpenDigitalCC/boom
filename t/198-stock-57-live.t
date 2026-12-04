use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock-57 live, on a disposable Odoo (docs/specs/stock-57.md): one stock.transfer with stop=reserved and an origin;
# the picking is read back, its origin is the label (not the change key) and its id is in the result's created, and in
# custom's created list as { model, id, name, state }; the picking is then cancelled. Records are stamped st57-NNNNN; the
# stock the run made is counted back to zero with stock.adjust and its product archived at the end.
#
#   ODOO_OOM_LIVE_STOCK57=1 ODOO_OOM_OPS_CONF=<ops config with allow_writes = 1> prove -l t/198-stock-57-live.t

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK57=1 to run the live stock-57 checks' if ( $ENV{ODOO_OOM_LIVE_STOCK57} // '' ) ne '1';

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
    my $dir = tempdir( 'st57-XXXX', DIR => $runs );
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
my $stamp = 'st57-' . substr( time, -5 );
my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], ['lot_stock_id'] ) };
my $stock = $wh->{lot_stock_id}[0];
my $stock_name = $odoo->model('stock.location')->read_one( $stock, ['complete_name'] )->{complete_name};
my $bay_name   = "$stock_name/Bay $stamp";
my ($bay) = @{ $odoo->model('stock.location')->search( [ [ 'complete_name', '=', $bay_name ] ], limit => 1 ) };
$bay //= $odoo->model('stock.location')->create( { name => "Bay $stamp", location_id => $stock, usage => 'internal' } );
my $pf   = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => JSON::PP::true );
my $prod = $odoo->model('product.product')->create( { name => "$stamp A", default_code => "$stamp-A", %kind } );
my $quant = $odoo->model('stock.quant');
my $qid = $quant->create( { product_id => $prod, location_id => $stock, quantity => 5 } );
pass("seeded $stamp on Odoo $series: product $stamp-A, 5 in $stock_name");

my $picking = $odoo->model( $prof->model_name('picking') );
my $origin  = "$stamp wallboard";
my $plan = run_op( 'stock.transfer', from => $stock_name, to => $bay_name, reason => "$stamp: origin check", stop => 'reserved', origin => $origin,
    lines => [ { product => "$stamp-A", quantity => '2' } ] );
like( join( "\n", @{ $plan->notes } ), qr/origin: \Q$origin\E/, 'the plan shows the origin' );
is( $plan->changes->[0]{key}, "transfer:$stock_name>$bay_name", 'the change key is not the origin' );
my $res = apply($plan);
ok( $res->ok, 'applied' ) or diag explain [ failed_lines($res) ];
my $ids = $res->created->{'stock.picking'} // [];
is( scalar @$ids, 1, 'one picking is in created' );
my $pid = $ids->[0];
my $e = custom($res);
is( $e->{id}, $pid, 'and it is the one the journal holds' );
my ($m) = @{ $e->{created} // [] };
my $c = ( grep { ( $_->{kind} // '' ) eq 'transfer' } @{ $res->custom } )[0];
is_deeply( [ map { $c->{created}[0]{$_} } qw(model id) ], [ 'stock.picking', $pid ], "custom's created list names the picking" );
ok( defined $c->{created}[0]{name} && defined $c->{created}[0]{state}, 'with its name and state' );
is( $c->{returned}{pickings}[0]{id}, $pid, 'custom keeps what it returned' );
my $back = $picking->read_one( $pid, [ 'origin', 'name', 'state' ] );
is( $back->{origin}, $origin, 'read back: the picking origin is the label' );
is( $back->{name}, $c->{created}[0]{name}, 'read back: the name is the one reported' );
is( $back->{state}, $c->{created}[0]{state}, 'read back: the state is the one reported' );
fact( 'picking', "$pid $back->{name} $back->{state} origin=$back->{origin}" );

my $cres = apply( run_op( 'stock.cancel', pickings => $pid ) );
ok( $cres->ok, 'stock.cancel applied' ) or diag explain [ failed_lines($cres) ];
is( $picking->read_one( $pid, ['state'] )->{state}, 'cancel', 'the picking is cancelled' );

# --- clean up ---------------------------------------------------------------------------------------------
{
    my @rows;
    for my $q ( @{ $quant->search_read( [ [ 'product_id', '=', $prod ], [ 'quantity', '!=', 0 ], [ q(location_id.usage), q(=), q(internal) ] ], [ 'location_id' ] ) } ) {
        my $loc = $odoo->model('stock.location')->read_one( $q->{location_id}[0], ['complete_name'] )->{complete_name};
        push @rows, { product => "$stamp-A", location => $loc, quantity => '0' };
    }
    if (@rows) {
        my $adj = apply( run_op( 'stock.adjust', reason => "$stamp: stock counted back to zero", rows => \@rows ) );
        ok( $adj->ok, 'stock.adjust counted the stock back to zero' ) or diag explain [ failed_lines($adj) ];
    }
    my $left = 0;
    $left += abs $_->{quantity} for @{ $quant->search_read( [ [ 'product_id', '=', $prod ], [ q(location_id.usage), q(=), q(internal) ] ], ['quantity'] ) };
    is( $left, 0, 'no stock of the run is left in an internal location' );
    $odoo->model('product.product')->write( [$prod], { active => JSON::PP::false } );
    pass("archived the $stamp product");
}

done_testing;
