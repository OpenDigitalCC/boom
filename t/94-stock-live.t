use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# The stock pack live, on a disposable Odoo. The test seeds its own
# anomalies under a fresh stamp (a "location unknown" bin, the output
# location, packages in two places, negatives of every kind), then:
# stock.inspect classifies them, stock.net nets the certain
# counterparts, the lot totals are unchanged, a re-plan finds nothing,
# and a same-place netting is reversed from its journal and redone.
# Gated twice, like t/96: an ops config with allow_writes = 1 and
# ODOO_OOM_LIVE_STOCK=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_STOCK=1 to run the live stock pack' if ( $ENV{ODOO_OOM_LIVE_STOCK} // '' ) ne '1';

use FindBin ();
use Odoo::Ops::Plan;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Client;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $reg  = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'stock-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub failed_lines ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return grep { /"failed"/ } <$jf> }
my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', 'in', [qw(stock product_expiry)] ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'stock and product_expiry are not both installed' if @$mods != 2;

# --- seed ----------------------------------------------------------------------------
my $stamp = 'OOMS' . substr( time, -5 );
sub ensure ($model, $domain, $vals, %opts) {
    my $m = $odoo->model($model);
    my $f = $m->search( $domain, limit => 1, %opts );
    return $f->[0] if @$f;
    return $m->create($vals);
}
my ($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], [ 'lot_stock_id', 'view_location_id', 'wh_output_stock_loc_id' ] ) };
my $stock   = $wh->{lot_stock_id}[0];
my $unknown = ensure( 'stock.location', [ [ 'complete_name', '=', 'WH/Unknown' ] ], { name => 'Unknown', location_id => $wh->{view_location_id}[0], usage => 'internal' }, context => { active_test => JSON::PP::false } );
my $bay     = ensure( 'stock.location', [ [ 'complete_name', '=', 'WH/Stock/Bay A' ] ], { name => 'Bay A', location_id => $stock, usage => 'internal' } );
my $output  = $wh->{wh_output_stock_loc_id}[0];
$odoo->model('stock.location')->write( $output, { active => JSON::PP::true } );
my $pf = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => JSON::PP::true );
my $p1 = $odoo->model('product.product')->create( { name => "$stamp Compost 40L", default_code => "$stamp-C40", %kind, tracking => 'lot' } );
my $p2 = $odoo->model('product.product')->create( { name => "$stamp Pot 30cm", default_code => "$stamp-P30", %kind, tracking => 'lot' } );
my %co = $odoo->model('stock.lot')->fields->{company_id}{required} ? ( company_id => 1 ) : ();
my ( $l1, $l2, $l3 ) = map { $odoo->model('stock.lot')->create( { name => "$stamp-$_->[0]", product_id => $_->[1], %co } ) } [ L1 => $p1 ], [ L2 => $p1 ], [ L3 => $p2 ];
my $pkg_model = $series >= 19 ? 'stock.package' : 'stock.quant.package';
my @pal = map { $odoo->model($pkg_model)->create( { name => "$stamp-PAL-$_" } ) } 1 .. 5;
# quants created directly with their quantity (an administrator may, as the live site's sweep did - SB3);
# an inventory adjustment is a move and Odoo refuses a package in two places through a move (SA8)
my $quant = $odoo->model('stock.quant');
sub put ($product, $lotid, $location, $package, $qty) {
    my $id = $quant->create( { product_id => $product, location_id => $location, quantity => $qty, ( $lotid ? ( lot_id => $lotid ) : () ), ( $package ? ( package_id => $package ) : () ) } );
    return ref $id eq 'ARRAY' ? $id->[0] : $id;
}
put( $p1, $l1, $unknown, $pal[0], 10 );   put( $p1, $l1, $bay,   $pal[0], -10 );    # mirror pallet
put( $p1, $l2, $unknown, $pal[1], 8 );    put( $p1, $l2, $stock, $pal[1], -5 );     # partial
put( $p2, $l3, $stock,   $pal[2], -4 );   put( $p2, $l3, $stock, undef,   4 );      # neg-only pallet, loose in place
put( $p2, $l3, $stock,   $pal[3], 3 );    put( $p2, $l3, $bay,   $pal[3], 3 );      # a pallet in two positive places
put( $p1, $l1, $output,  $pal[4], 8 );                                               # stranded in output
put( $p2, undef, $bay,   undef,  -7 );                                               # a loose negative, no counterpart
pass("seeded $stamp");

sub lot_totals () {
    my %t;
    my $rows = $quant->search_read( [ [ 'location_id.usage', '=', 'internal' ], [ 'product_id', 'in', [ $p1, $p2 ] ] ], [ 'product_id', 'lot_id', 'quantity' ] );
    $t{ $_->{product_id}[0] . '/' . ( ref $_->{lot_id} ? $_->{lot_id}[0] : '' ) } += $_->{quantity} for @$rows;
    $_ = 0 + sprintf( '%.3f', $_ ) for values %t;
    return \%t;
}
my $before = lot_totals();
is_deeply( $before, { "$p1/$l1" => 8, "$p1/$l2" => 3, "$p2/$l3" => 6, "$p2/" => -7 }, 'lot totals over internal locations as seeded' );

# --- inspect -------------------------------------------------------------------------
my $r = run_op( 'stock.inspect', list => 1 );
ok( $r->{profile}{validation}{ok}, "stock profile validates on $series" ) or diag explain $r->{profile}{validation};
is_deeply( $r->{locations}, { unknown => 1, output => 1 }, 'the unknown bin and the output location found' );
my %split = map { $_->{package} => $_->{kind} } grep { $_->{package} =~ /^\Q$stamp\E-/ } @{ $r->{split_packages}{rows} };
is_deeply( \%split, { "$stamp-PAL-1" => 'mirror', "$stamp-PAL-2" => 'partial', "$stamp-PAL-3" => 'neg-only', "$stamp-PAL-4" => 'other' }, 'split packages classified' ) or diag explain \%split;
my %neg = map { ( $_->{package} // 'loose' ) . '@' . $_->{location} => join( '+', sort map { $_->{kind} } @{ $_->{matches} } ) } grep { $_->{product} =~ /\Q$stamp\E/ } @{ $r->{negatives}{rows} };
is_deeply( \%neg, { "$stamp-PAL-1\@WH/Stock/Bay A" => 'same-package', "$stamp-PAL-2\@WH/Stock" => 'same-package', "$stamp-PAL-3\@WH/Stock" => 'same-place', 'loose@WH/Stock/Bay A' => 'none' },
    'each negative matched to its counterpart kind' ) or diag explain \%neg;
my ($stranded) = grep { $_->{product_lot} =~ /\Q$stamp\E/ } @{ $r->{stranded_in_output}{rows} };
is( $stranded->{free}, 8, 'eight units stranded in output' );

# --- net ------------------------------------------------------------------------------
my $plan = run_op( 'stock.net', product => "$stamp-C40" );
is_deeply( $plan->buckets, { net => 1, uncovered => 1 }, 'C40: the mirror pallet nets; the partial pallet is uncovered by the default kinds' ) or diag explain $plan->buckets;
my ($mirror) = grep { $_->{key} =~ /mirror/ } @{ $plan->changes };
is( $mirror->{vals}{package}, $pal[0], 'the whole package moves' );
is( $mirror->{vals}{result_package}, $pal[0], 'and keeps its identity' );
my $res = apply($plan);
ok( $res->ok, 'C40 transfer applied' ) or diag failed_lines($res);
is( $res->verified, 1, 'read back: picking done, both quants at zero' );
my $plan2 = run_op( 'stock.net', product => "$stamp-P30" );
is_deeply( $plan2->buckets, { net => 1, uncovered => 1 }, 'P30: the loose units in place net into the package; the lone negative is uncovered' ) or diag explain $plan2->buckets;
my $res2 = apply($plan2);
ok( $res2->ok, 'P30 transfer applied' ) or diag failed_lines($res2);
is_deeply( lot_totals(), $before, 'every lot total over internal locations unchanged (SE3)' ) or diag explain [ $before, lot_totals() ];

my $after = run_op( 'stock.inspect', list => 1 );
my %split2 = map { $_->{package} => $_->{kind} } grep { $_->{package} =~ /^\Q$stamp\E-/ } @{ $after->{split_packages}{rows} };
is_deeply( \%split2, { "$stamp-PAL-2" => 'partial', "$stamp-PAL-4" => 'other' }, 'the mirror and the neg-only pallets are repaired' ) or diag explain \%split2;
is_deeply( run_op( 'stock.net', product => "$stamp-C40" )->buckets, { uncovered => 1 }, 'C40 re-plan: nothing left to net' );

# the "unknown" kind would take the partial pallet's counterpart, but into the same package: held
is_deeply( run_op( 'stock.net', product => "$stamp-C40", kinds => 'unknown,same-package' )->buckets, { 'split-package' => 1 }, 'netting the partial pallet into itself would split it: held (SA8)' );

# --- relocate: the pallet stranded in output goes to Bay A, with the reason, and back ---------------
my $rl = run_op( 'stock.relocate', from => 'WH/Output', to => 'WH/Stock/Bay A', product => "$stamp-C40", reason => "Loading sheet $stamp: never left the yard" );
is_deeply( $rl->buckets, { relocate => 1 }, 'one pallet to relocate' ) or diag explain $rl->buckets;
is( $rl->changes->[0]{vals}{result_package}, $pal[4], 'the stranded pallet travels whole' );
my $rlr = apply($rl);
ok( $rlr->ok, 'relocated' ) or diag failed_lines($rlr);
is( $rlr->verified, 1, 'read back: the output quant at zero' );
is_deeply( run_op( 'stock.relocate', from => 'WH/Output', to => 'WH/Stock/Bay A', product => "$stamp-C40", reason => 'again' )->buckets, {}, 'nothing left in output for the product' );

# --- the relocation undone through the front door: oom-ops revert, then oom-ops apply -------------------
# (no reverse= parameter: the handler's undo_custom is what revert_plan asks)
sub oom ($cmd, @args) {
    my $bin = "$FindBin::Bin/../bin/oom-ops";
    my $json = $cmd =~ /^(?:revert|apply)\z/ ? '--json' : '';    # the default stdout is for people
    my $out = qx{$^X $bin $cmd --conf $conf_path @args $json 2>/dev/null};
    return ( $? >> 8, eval { JSON::PP::decode_json($out) } );
}
my ( $rc, $rv ) = oom( 'revert', '--journal', $rlr->to_hash->{journal} );
is( $rc, 0, 'oom-ops revert planned' );
is_deeply( $rv->{buckets}, { reverse => 1 }, 'one undo, from the handler\'s undo_custom' ) or diag explain $rv;
my $revplan = Odoo::Ops::Plan->load( $rv->{plan} );
is( $revplan->changes->[0]{handler}, 'stock.relocate', 'a custom change of the relocate handler' );
is( $revplan->to_hash->{params}{reverts}, $rlr->to_hash->{journal}, 'which says what it reverts' );
my ( $urc, $ur ) = oom( 'apply', '--plan', $rv->{plan} );
is( $urc, 1, 'oom-ops apply refuses the unapproved revert' );
my ( $prc ) = oom( 'approve', '--plan', $rv->{plan} );
is( $prc, 0, 'oom-ops approve records the approval' );
my ( $arc, $ar ) = oom( 'apply', '--plan', $rv->{plan} );
is( $arc, 0, 'oom-ops apply of the approved revert exits 0' ) or diag explain $ar;
is( $ar->{counts}{done}, 1, 'one change done' );
is( $ar->{verified}, 1, 'read back' );
my ($back) = grep { $_->{package_id} && $_->{package_id}[0] == $pal[4] && $_->{location_id}[0] == $output } @{ $quant->search_read( [ [ 'package_id', '=', $pal[4] ] ], [ 'location_id', 'package_id', 'quantity' ] ) };
is( $back && $back->{quantity}, 8, 'the pallet is back in output' );
is_deeply( lot_totals(), $before, 'lot totals unchanged by relocation and its revert' );

# --- reverse the same-place netting from its journal, then net it again -----------------------
# (the mirror's reversal would put the package back in two places; Odoo 16 refuses that as a move)
my $rev = run_op( 'stock.net', reverse => $res2->to_hash->{journal} );
is_deeply( $rev->buckets, { reverse => 1 }, 'one reversal planned from the journal' );
my $rres = apply($rev);
ok( $rres->ok, 'reversal applied' ) or diag failed_lines($rres);
is_deeply( run_op( 'stock.net', product => "$stamp-P30" )->buckets, { net => 1, uncovered => 1 }, 'the loose units are back and would be netted again' );
ok( apply( run_op( 'stock.net', product => "$stamp-P30" ) )->ok, 'netted again' );
is_deeply( lot_totals(), $before, 'lot totals unchanged after reverse and redo' );

done_testing;
