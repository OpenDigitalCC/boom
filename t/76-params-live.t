use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(decode_base64);

# params-2 live (docs/specs/params-2.md) on a disposable Odoo (16, 18, 19, oomhr18): under a fresh
# stamp, core.make makes a quotation with two lines from a lines.order_line rows parameter, the
# lines are read back, core.report renders the quotation inline (the bytes start %PDF and match
# what a file write holds), a line the comodel does not have is refused by row and key, and the
# quotation is reverted away. Everything with the stamp is deleted at the end.
#
# Gated: ODOO_OOM_OPS_CONF (an ops config with allow_writes = 1), ODOO_OOM_LIVE_IMPORT=1, and
# ODOO_OOM_LIVE_REPORT_CONF, a config of the same instance whose credential is password (the
# render needs a web session).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $sess_path = $ENV{ODOO_OOM_LIVE_REPORT_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live rows test' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';
plan skip_all => 'set ODOO_OOM_LIVE_REPORT_CONF to an ops config whose credential is password' if !-r $sess_path;

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg  = Odoo::Ops::Config->load($conf_path);
my $scfg = Odoo::Ops::Config->load($sess_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
plan skip_all => 'the report config is not credential = password' if ( $scfg->get('credential') // '' ) ne 'password';
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $reg = Odoo::Ops::Registry->new;
sub ctx ()  { Odoo::Ops::Context->new( config => $cfg ) }
sub sctx () { Odoo::Ops::Context->new( config => $scfg ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'rows-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $C = ctx();
sub rpc ( $model, $method, $args, $kw = {} ) { $C->guard->with_scope( { $model => [$method] }, 'live-test', sub { $C->client->execute_kw( $model, $method, $args, $kw ) } ) }
my $series = $C->client->server_series;
ok( $C->client->uid, "signed in on Odoo $series" );

my $has_sale = eval { rpc( 'ir.model', 'search_count', [ [ [ 'model', '=', 'sale.order.line' ] ] ] ) };
plan skip_all => "sale.order.line is not installed on Odoo $series" if !$has_sale;

my $stamp = 'pa2-1018-' . substr( time, -6 );
my $F     = JSON::PP::false;
my ( @products, $partner, $order );
sub gone ($model, $id) { !@{ rpc( $model, 'search', [ [ [ 'id', '=', $id ] ] ], { context => { active_test => $F } } ) } }
my $cleanup = sub {
    local $@;
    if ($order) { eval { rpc( 'sale.order', 'action_cancel', [ [$order] ] ) }; eval { rpc( 'sale.order', 'unlink', [ [$order] ] ) } }
    eval { rpc( 'product.product', 'unlink', [ [$_] ] ) } for @products;
    eval { rpc( 'res.partner', 'unlink', [ [$partner] ] ) } if $partner;
};
END { $cleanup->() if $cleanup }

$partner = rpc( 'res.partner', 'create', [ { name => "$stamp customer" } ] );
push @products, rpc( 'product.product', 'create', [ { name => "$stamp desk" } ] );
push @products, rpc( 'product.product', 'create', [ { name => "$stamp chair" } ] );

# ---- the rows parameter: a quotation with two lines ---------------------------------------
my $rows = JSON::PP->new->canonical->encode( [
    { product_id => $products[0], product_uom_qty => 2 },
    { product_id => $products[1], product_uom_qty => 1, name => "$stamp chair, grey" },
] );
my ( $plan, $res ) = go( 'core.make', model => 'sale.order', 'set.partner_id' => "$partner", 'lines.order_line' => $rows );
like( $plan->changes->[0]{line}, qr/order_line 2 lines of sale\.order\.line/, 'the plan line counts the lines' );
is( $res->to_hash->{counts}{done}, 1, 'core.make applied' );
is( $res->to_hash->{verified}, 1, 'and read back' );
($order) = @{ $res->to_hash->{created}{'sale.order'} // [] };
ok( $order, "named: sale.order $order" );
my $lines = rpc( 'sale.order.line', 'search_read', [ [ [ 'order_id', '=', $order ] ], [ 'product_id', 'product_uom_qty', 'name' ] ] );
is( scalar @$lines, 2, 'the quotation holds its two lines' );
is_deeply( [ sort { $a <=> $b } map { $_->{product_uom_qty} } @$lines ], [ 1, 2 ], 'with the quantities asked' );
ok( ( grep { $_->{name} eq "$stamp chair, grey" } @$lines ), 'and the description given' );
fact( 'order lines', scalar(@$lines) . ' lines on sale.order ' . $order );

# a bad line is refused at plan, by row and key
my $e = refused { run_op( 'core.make', model => 'sale.order', 'set.partner_id' => "$partner", 'lines.order_line' => '[{"product_id":1},{"nosuch":1}]' ) };
like( "$e", qr/lines\.order_line row 2: sale\.order\.line has no field 'nosuch'/, 'a key the comodel lacks: row and key named' );
$e = refused { run_op( 'core.make', model => 'sale.order', 'set.partner_id' => "$partner", 'lines.order_line' => '[{"product_id":1,"product_uom_qty":"many"}]' ) };
like( "$e", qr/row 1: sale\.order\.line\.product_uom_qty: 'many' is not a number/, 'a wrong value: row and field named' );

# ---- core.report inline ------------------------------------------------------------------------
my $rep = $reg->class_for('core.report')->new( ctx => sctx(), params => { report => 'sale.report_saleorder', model => 'sale.order', record => $order, inline => 1 } )->run;
my $row = $rep->{rows}[0];
my $bytes = decode_base64( $row->{content_base64} );
like( $bytes, qr/\A%PDF-/, 'the inline sale order bytes start %PDF' );
is( $row->{bytes}, length($bytes), 'bytes is the length' );
is( $row->{mimetype}, 'application/pdf', 'mimetype' );
ok( !exists $row->{path} && !exists $rep->{dir}, 'no file and no dir' );
ok( $row->{pages} >= 1, 'pages counted' );
fact( 'inline pdf', "$row->{name} $row->{bytes} bytes, $row->{pages} page(s)" );
my $dir = tempdir( 'rep-XXXX', DIR => $runs, CLEANUP => 1 );
my $file = $reg->class_for('core.report')->new( ctx => sctx(), params => { report => 'sale.report_saleorder', model => 'sale.order', record => $order, dir => $dir } )->run;
is( $file->{rows}[0]{size} > 0 ? 1 : 0, 1, 'the same report to a file has a size' );
$e = refused { $reg->class_for('core.report')->new( ctx => sctx(), params => { report => 'sale.report_saleorder', model => 'sale.order', record => $order, inline => 1, dir => $dir } )->run };
like( "$e", qr/dir and inline are exclusive/, 'dir and inline together are refused' );

# ---- revert -------------------------------------------------------------------------------------------
my ( $rp, $rres ) = revert($res);
is( $rres->to_hash->{counts}{done}, 1, 'revert applied' );
ok( gone( 'sale.order', $order ), 'the quotation is gone' );
is( scalar @{ rpc( 'sale.order.line', 'search', [ [ [ 'order_id', '=', $order ] ] ] ) }, 0, 'and its lines with it' );
undef $order;

done_testing;
