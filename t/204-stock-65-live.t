use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# stock-65 live, on a disposable Odoo (docs/specs/stock-65.md): a seeded receipt of 24 of a lot-tracked product
# (vendor to stock) and a seeded delivery of 10 of the same lot (stock to customer), each validated with
# stock.validate; both apply ok (oom-ops exit 0) and the lot-totals-internal invariant expects +24 and -10.
# Records are stamped st65-NNNNN; the stock the run made is counted back to zero with stock.adjust and the
# product archived at the end. FACT lines are what the run saw.
#
#   ODOO_OOM_LIVE_STOCK65=1 ODOO_OOM_OPS_CONF=<ops config with allow_writes = 1> prove -l t/204-stock-65-live.t

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK65=1 to run the live stock-65 checks' if ( $ENV{ODOO_OOM_LIVE_STOCK65} // '' ) ne '1';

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
    my $dir = tempdir( 'st65-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub failed_lines ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return grep { /"failed"/ } <$jf> }
sub fact ($what, $value) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub inv ($res) { ( grep { $_->{name} eq 'lot-totals-internal' } @{ $res->invariants } )[0] }
sub one ($id) { ref $id eq 'ARRAY' ? $id->[0] : $id }

my $odoo = LiveClient->new( ctx() );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $prof = Odoo::Ops::Profile->load( pack => 'stock', series => $series );
my $f = sub ($lm, $lf) { $prof->has_field( $lm => $lf ) ? $prof->field( $lm => $lf ) : undef };

# --- seed ---------------------------------------------------------------------------------------------------
my $stamp = 'st65-' . substr( time, -5 );
my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], [qw(lot_stock_id in_type_id out_type_id)], limit => 1 ) };
my $stock = $wh->{lot_stock_id}[0];
my $stock_name = $odoo->model('stock.location')->read_one( $stock, ['complete_name'] )->{complete_name};
my ($vendor)   = @{ $odoo->model('stock.location')->search( [ [ 'usage', '=', 'supplier' ] ], limit => 1 ) };
my ($customer) = @{ $odoo->model('stock.location')->search( [ [ 'usage', '=', 'customer' ] ], limit => 1 ) };
ok( $vendor && $customer, 'a vendor and a customer location' );
my $pf   = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => JSON::PP::true );
my $prod = one( $odoo->model('product.product')->create( { name => "$stamp R", default_code => "$stamp-R", %kind, tracking => 'lot' } ) );
my $uom  = $odoo->model('product.product')->read_one( $prod, ['uom_id'] )->{uom_id}[0];
my $company = $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0];
my $lot = one( $odoo->model( $prof->model_name('lot') )->create( { name => "$stamp-L", product_id => $prod, company_id => $company } ) );
pass("seeded $stamp on Odoo $series: a lot-tracked product and its lot");

my $picking = $odoo->model( $prof->model_name('picking') );
my $line    = $odoo->model( $prof->model_name('move_line') );
# a picking of the type, confirmed and reserved, its lines on the lot
sub seed_picking ($type, $from, $to, $qty) {
    my $pid = one( $picking->create( {
        $f->( picking => 'type' ) => $type, $f->( picking => 'source' ) => $from, $f->( picking => 'destination' ) => $to, $f->( picking => 'origin' ) => $stamp,
        $f->( picking => 'moves' ) => [ [ 0, 0, { $f->( move => 'name' ) ? ( $f->( move => 'name' ) => "$stamp R" ) : (), $f->( move => 'product' ) => $prod,
            $f->( move => 'demand' ) => $qty, $f->( move => 'uom' ) => $uom, $f->( move => 'source' ) => $from, $f->( move => 'destination' ) => $to } ] ],
    } ) );
    $picking->call( 'action_confirm', [ [$pid] ] );
    $picking->call( 'action_assign', [ [$pid] ] );
    my $ids = $line->search( [ [ $f->( move_line => 'picking' ), '=', $pid ] ] );
    $line->write( $ids, { $f->( move_line => 'lot' ) => $lot } ) if @$ids;
    return $pid;
}
sub internal_total () {
    my $t = 0;
    $t += $_->{quantity} for @{ $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $prod ], [ 'lot_id', '=', $lot ], [ 'location_id.usage', '=', 'internal' ] ], ['quantity'] ) };
    return 0 + sprintf( '%.3f', $t );
}

for my $case ( [ receipt => $wh->{in_type_id}[0], $vendor, $stock, 24, 24 ], [ delivery => $wh->{out_type_id}[0], $stock, $customer, 10, -10 ] ) {
    my ( $what, $type, $from, $to, $qty, $change ) = @$case;
    my $pid = seed_picking( $type, $from, $to, $qty );
    is( $picking->read_one( $pid, ['state'] )->{state}, 'assigned', "the $what of $qty is reserved" );
    my $before = internal_total();
    my $plan = run_op( 'stock.validate', pickings => $pid );
    is_deeply( $plan->buckets, { validate => 1 }, "stock.validate plans the $what" );
    my $res = apply($plan);
    ok( $res->ok, "the $what applies ok (oom-ops exit 0)" ) or diag explain [ failed_lines($res), $res->invariants ];
    my $i = inv($res);
    ok( $i && $i->{ok}, "lot-totals-internal holds on the $what" ) or diag explain $res->invariants;
    is( $i->{expected}{change}, $change, "expecting $change" );
    is( internal_total() - $before, $change, "and the lot's internal total moved by $change" );
    fact( $what, "before $i->{before}{total}, after $i->{after}{total}, expected $i->{expected}{change} (in $i->{expected}{in}, out $i->{expected}{out})" );
}

# --- clean up: the stock the run made counted back to zero, the product archived ---------------------------------
{
    my @rows;
    for my $q ( @{ $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $prod ], [ 'location_id.usage', '=', 'internal' ], [ 'quantity', '!=', 0 ] ], ['location_id'] ) } ) {
        my $loc = $odoo->model('stock.location')->read_one( $q->{location_id}[0], ['complete_name'] )->{complete_name};
        push @rows, { product => "$stamp-R", location => $loc, lot => "$stamp-L", quantity => '0' };
    }
    if (@rows) {
        my $adj = apply( run_op( 'stock.adjust', reason => "$stamp: stock counted back to zero", rows => \@rows ) );
        ok( $adj->ok, 'stock.adjust counted ' . scalar(@rows) . ' quant(s) back to zero' ) or diag explain [ failed_lines($adj) ];
    }
    is( internal_total(), 0, 'no stock of the run is left in an internal location' );
    $odoo->model('product.product')->write( [$prod], { active => JSON::PP::false } );
    pass("archived the $stamp product");
}

done_testing;
