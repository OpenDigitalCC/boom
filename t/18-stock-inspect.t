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

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub ctx_for ($fake) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub inspect ($fake, %params) { $reg->class_for('stock.inspect')->new( ctx => ctx_for($fake), params => \%params )->run }

ok( $reg->class_for('stock.inspect'), 'stock.inspect is registered' );
my $fake = Odoo::Test::StockFixture->new;
my $r = inspect($fake);

ok( $r->{profile}{validation}{ok}, 'stock profile validates against the fake 16' ) or diag explain $r->{profile};
is_deeply( $r->{modules}, { stock => 1, sale_stock => 1, product_expiry => 0, stock_account => 1 }, 'modules by state' );
is( scalar @{ $r->{picking_types} }, 3, 'three picking types' );
is( $r->{picking_types}[0]{reservation_method}, 'manual', 'reservation method read' );
is_deeply( $r->{valuation}, { categories_by_method => { manual_periodic => 1 } }, 'valuation per category' );
is_deeply( $r->{locations}, { unknown => 1, output => 1 }, 'the unknown bin and one output location found' );

is( $r->{quants}{records}, 11, 'eleven non-zero internal quants' );
is( $r->{quants}{negative_records}, 4, 'four negatives' );
is( $r->{quants}{negative_units}, 26, 'twenty-six units negative' );

my $n = $r->{negatives};
is( $n->{records}, 4, 'four negative records classified' );
is( $n->{batches}, 4, 'four product/lot batches' );
is_deeply( $n->{units_by_match}, { 'same-package' => 15, 'same-place' => 4, none => 7 },
    'units by match: both split pallets by their own package (the package outranks the unknown bin), the loose one in place, the rest none' )
    or diag explain $n;
is_deeply( $n->{records_by_match_mix}, { 'same-package' => 2, 'same-place' => 1, none => 1 }, 'records per mix' );
ok( !exists $n->{rows}, 'no rows unless asked' );

my $s = $r->{split_packages};
is( $s->{packages_with_stock}, 5, 'five packages carry stock' );
is( $s->{flagged}, 4, 'four flagged' );
is_deeply( $s->{by_kind}, { mirror => 1, partial => 1, 'neg-only' => 1, other => 1 }, 'each kind once' ) or diag explain $s;

is_deeply( $r->{stranded_in_output}, { records => 1, free_units => 6, products_and_lots => 1 }, 'six units free in output' );

my $v = $r->{reservations};
is( $v->{lines}, 2, 'two open reserving lines (the done one ignored)' );
is_deeply( $v->{by_picking_type}, { Pick => 1, Delivery => 1 }, 'by picking type' );
is( $v->{reserved_later_by_a_person}, 1, 'one reserved days after its picking was created' );
is( $v->{changed_by_another_user}, 1, 'one changed since by another user' );

# listing
my $l = inspect( $fake, list => 1 );
is( scalar @{ $l->{negatives}{rows} }, 4, 'rows listed on request' );
my ($mirror) = grep { $_->{kind} eq 'mirror' } @{ $l->{split_packages}{rows} };
is( $mirror->{package}, 'PAL-1', 'the mirror pallet named' );
is( $mirror->{net}, 0, 'nets to zero' );
is( $l->{stranded_in_output}{rows}[0]{product_lot}, 'Compost 40L L1', 'stranded stock named by product and lot' );

# a site without the unknown bin or output locations
my $plain = inspect( $fake, unknown => 'WH/Nowhere', output => 'WH/Nothing' );
is_deeply( $plain->{locations}, { unknown => 0, output => 0 }, 'absent locations reported absent' );
is_deeply( $plain->{negatives}{units_by_match}, { 'same-package' => 15, 'same-place' => 4, none => 7 }, 'without the bins the package matches still stand' )
    or diag explain $plain->{negatives};

# no stock module: the stock pack is not applicable here, said before anything is surveyed
$fake->record( 'ir.module.module', 1 )->{state} = 'uninstalled';
my $none = eval { inspect($fake) };
my $e = $@;
ok( !$none && ref $e && $e->kind eq 'refused' && $e->code eq 'not-applicable', 'without the stock module the pack is refused not-applicable' );
like( "$e", qr/the stock pack is not applicable here: module stock is not installed/, 'naming the module' );

done_testing;
