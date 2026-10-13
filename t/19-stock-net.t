use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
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
sub lot_totals ($fake) {
    my %t;
    for my $q ( values %{ $fake->{data}{'stock.quant'} } ) {
        next if $q->{location_id} == 4;    # customers
        $t{ "$q->{product_id}/" . ( $q->{lot_id} // '' ) } += $q->{quantity};
    }
    return \%t;
}

ok( $reg->class_for('stock.net'), 'stock.net is registered' );
my $fake = Odoo::Test::StockFixture->new;
my $before = lot_totals($fake);

# default kinds: same-place and mirror
my $plan = run_op( $fake, 'stock.net' );
is_deeply( $plan->buckets, { net => 2, uncovered => 2 }, 'the mirror pallet and the loose-in-place negative are netted; the partial pallet and the lone negative are uncovered' )
    or diag explain $plan->buckets;
is( $plan->to_hash->{input_count}, 4, 'four negatives considered' );
my %by = map { $_->{key} => $_ } @{ $plan->changes };
my ($mirror) = grep { $_->{key} =~ /mirror/ } @{ $plan->changes };
is( $mirror->{action}, 'custom', 'a transfer is a custom change' );
is( $mirror->{kind}, 'transfer', 'of kind transfer' );
is_deeply( [ @{ $mirror->{vals} }{qw(from to package result_package quantity)} ], [ 2, 5, 1, 1, 10 ],
    'mirror: the whole package PAL-1 from Unknown to Bay A, package kept' ) or diag explain $mirror->{vals};
is_deeply( $mirror->{vals}{expect}, [ { quant => 2, quantity => 0 }, { quant => 1, quantity => 0 } ], 'both quants predicted to read back zero' );
my ($place) = grep { $_->{key} =~ /same-place/ } @{ $plan->changes };
is_deeply( [ @{ $place->{vals} }{qw(from to package result_package quantity)} ], [ 1, 1, undef, 3, 4 ],
    'same-place: four loose units into PAL-3 without leaving WH/Stock' ) or diag explain $place->{vals};
like( $mirror->{irreversible}, qr/opposite transfer/, 'a transfer says how it is undone' );
my ($lone) = grep { $_->{key} eq 'quant:10' } @{ $plan->changes };
is( $lone->{bucket}, 'uncovered', 'the loose negative with no counterpart is held' );
like( $lone->{reason}, qr/no counterpart/, 'with the reason' );

my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' ) or do { open my $jf, '<', $r->to_hash->{journal} or die; diag $_ for grep { /"failed"/ } <$jf> };
is( $r->counts->{done}, 2, 'two transfers done' );
is( $r->verified, 2, 'both read back: picking done and quants as predicted' );
is( $fake->record( 'stock.quant', 2 )->{quantity}, 0, 'the Bay A negative is gone' );
is( $fake->record( 'stock.quant', 1 )->{quantity}, 0, 'the Unknown positive is gone' );
is( $fake->record( 'stock.quant', 5 )->{quantity}, 0, 'PAL-3 negative gone' );
is( $fake->record( 'stock.quant', 6 )->{quantity}, 0, 'the loose units went into the package' );
is_deeply( lot_totals($fake), $before, 'every lot total over internal locations unchanged (SE3)' );
# the same knowledge now lives in behaviours/stock.quant/*.yaml and the apply checks it itself
my ($se3) = grep { $_->{name} eq 'lot-totals-internal' } @{ $r->invariants };
ok( $se3 && $se3->{ok}, 'the apply read the SE3 invariant before and after, and it held' ) or diag explain $r->invariants;
is( $se3->{before}{total}, $se3->{after}{total}, 'with the same total on both sides' );
is( $r->invariants_failed, 0, 'no invariant failed' );
my @pickings = grep { $_->{state} eq 'done' && ( $_->{origin} // '' ) =~ /^quant:/ } values %{ $fake->{data}{'stock.picking'} };
is( scalar @pickings, 2, 'two internal transfers validated' );
is( scalar @{ $fake->{posted} // [] }, 2, 'an internal note on each' );

# re-plan: the two netted negatives are gone; the rest still held
my $again = run_op( $fake, 'stock.net' );
is_deeply( $again->buckets, { uncovered => 2 }, 're-run: nothing left to net by the default kinds' ) or diag explain $again->buckets;

# the unknown kind nets the partial pallet - but the same package cannot be split, so it is held
my $unk = run_op( $fake, 'stock.net', kinds => 'unknown,same-package' );
is_deeply( $unk->buckets, { 'split-package' => 1, uncovered => 1 }, 'a partial take of the same package into itself would split it: held' )
    or diag explain $unk->buckets;

# a reserved counterpart is held
$fake->record( 'stock.quant', 1 )->{quantity} = 10;    # bring the mirror back
$fake->record( 'stock.quant', 2 )->{quantity} = -10;
$fake->record( 'stock.quant', 1 )->{reserved_quantity} = 10;
is_deeply( run_op( $fake, 'stock.net' )->buckets, { 'reserved-counterpart' => 1, uncovered => 2 }, 'a reserved counterpart is never taken' );
$fake->record( 'stock.quant', 1 )->{reserved_quantity} = 0;

# reverse: the opposite of a journal's done transfers
my $rev = run_op( $fake, 'stock.net', reverse => $r->to_hash->{journal} );
is_deeply( $rev->buckets, { reverse => 2 }, 'two reversals planned from the journal' ) or diag explain $rev->buckets;
my ($rv) = grep { $_->{key} =~ /mirror/ } @{ $rev->changes };
is_deeply( [ @{ $rv->{vals} }{qw(from to package result_package quantity)} ], [ 5, 2, 1, 1, 10 ], 'the mirror transfer reversed' );

# refusals
like( caught { run_op( $fake, 'stock.net', kinds => 'magic' ) }, qr/unknown kind 'magic'/, 'kinds checked' );
like( caught { run_op( $fake, 'stock.net', product => 'NOPE' ) }, qr/no product with default_code 'NOPE'/, 'product filter checked' );

done_testing;
