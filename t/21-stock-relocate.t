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
sub run_op ($fake, %params) { $reg->class_for('stock.relocate')->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }

ok( $reg->class_for('stock.relocate'), 'stock.relocate is registered' );
my $fake = Odoo::Test::StockFixture->new;
# the fixture's Unknown bin holds PAL-1 (+10, L1) and PAL-2 (+8, L2); reserve part of PAL-2
$fake->record( 'stock.quant', 3 )->{reserved_quantity} = 3;
my %p = ( from => 'WH/Unknown', to => 'WH/Stock/Bay A', reason => 'Count sheet 2026-10-13: the pallets were in Bay A' );

my $plan = run_op( $fake, %p );
is_deeply( $plan->buckets, { relocate => 2 }, 'both pallets travel' ) or diag explain $plan->buckets;
is( $plan->to_hash->{input_count}, 2, 'two quants considered' );
my %by = map { $_->{key} => $_ } @{ $plan->changes };
is_deeply( [ @{ $by{'quant:1'}{vals} }{qw(from to package result_package quantity)} ], [ 2, 5, 1, 1, 10 ], 'PAL-1 goes whole, package kept' );
is_deeply( [ @{ $by{'quant:3'}{vals} }{qw(package result_package quantity)} ], [ 2, undef, 5 ], 'PAL-2: only the free part, loose (the package stays with its reserved stock)' );
is( $by{'quant:3'}{vals}{note}, $p{reason}, 'the reason goes on the transfer' );
is_deeply( $by{'quant:3'}{vals}{expect}, [ { quant => 3, quantity => 3 } ], 'the source quant is expected at its reserved part' );

my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' ) or do { open my $jf, '<', $r->to_hash->{journal} or die; diag $_ for grep { /"failed"/ } <$jf> };
is( $r->verified, 2, 'both transfers read back' );
is( $fake->record( 'stock.quant', 1 )->{quantity}, 0, 'PAL-1 gone from Unknown' );
is( $fake->record( 'stock.quant', 3 )->{quantity}, 3, 'PAL-2 keeps its reserved three in Unknown' );
my ($moved) = grep { $_->{location_id} == 5 && ( $_->{package_id} // 0 ) == 1 } values %{ $fake->{data}{'stock.quant'} };
is( $moved->{quantity}, 0, 'PAL-1 in Bay A nets to zero against the negative there (the mirror)' );
my ($loose) = grep { $_->{location_id} == 5 && !$_->{package_id} && ( $_->{lot_id} // 0 ) == 2 } values %{ $fake->{data}{'stock.quant'} };
is( $loose->{quantity}, 5, 'five loose units of L2 in Bay A' );
my ($se3) = grep { $_->{name} eq 'lot-totals-internal' } @{ $r->invariants };
ok( $se3 && $se3->{ok}, 'the apply checked the lot totals over internal locations and they held (SE3, from behaviours/stock.quant)' ) or diag explain $r->invariants;

# holds
is_deeply( run_op( $fake, %p )->buckets, { reserved => 1 }, 're-run: only the wholly reserved remainder, held' );
is_deeply( run_op( $fake, %p, from => 'WH/Stock/Bay A', to => 'WH/Stock' )->buckets, { relocate => 2, negative => 1 }, 'negatives never travel (PAL-4 and the arrived loose units go; the loose negative stays)' );
is_deeply( run_op( $fake, %p, product => 'P30' )->buckets, {}, 'nothing of the filter in the source: an empty plan' );

# reverse
my $rev = run_op( $fake, %p, reverse => $r->to_hash->{journal} );
is_deeply( $rev->buckets, { reverse => 2 }, 'the way back planned from the journal' );
is_deeply( [ @{ ( $rev->changes )->[1]{vals} }{qw(from to quantity)} ], [ 5, 2, 10 ], 'PAL-1 back from Bay A to Unknown' );

# refusals
like( caught { run_op( $fake, %p, to => 'WH/Nowhere' ) }, qr/no location named 'WH\/Nowhere'/, 'unknown destination refused' );
like( caught { run_op( $fake, %p, to => 'Partners/Customers' ) }, qr/not an internal location/, 'a customer location refused' );
like( caught { run_op( $fake, %p, to => 'WH/Unknown' ) }, qr/same location/, 'from == to refused' );
like( caught { run_op( $fake, from => 'WH/Unknown', to => 'WH/Stock' ) }, qr/parameter 'reason' is required/, 'a reason is required' );

done_testing;
