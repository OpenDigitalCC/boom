use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# shop-61 (docs/specs/shop-61.md) live: the requests a warm shop.catalogue page and a shop.line plan make to Odoo, counted at HTTP::Tiny
# (Odoo::Test::HttpCount: the method, the path and the model.method, never a body or header). A first call reads the settings rows; the calls
# after it, in the same process and the 60 s, do not, and a first page shorter than page_size is not counted. The answers of a short page and a
# full-size one are the same. Nothing is written (shop.line is planned, not applied). For the before and after counts against another checkout
# run the same calls from that checkout (the numbers are in docs/TEST-RESULTS.md).
#
#   ODOO_OOM_LIVE_SHOP=1 ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_SHOP_DIR=<dir with the role configs>
#   ODOO_OOM_SHOP_SERVICE_KEY_CONF=<an ops config of the service login with api_key_file> prove -l packs/shop/t/32-shop-61-live.t
#
# Run from the repository root.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }
my $tmp0;
BEGIN { $tmp0 = tempdir( CLEANUP => 1 ); $ENV{ODOO_OOM_HTTP_COUNT} = "$tmp0/http.count" }
use Odoo::Test::HttpCount;

plan skip_all => 'set ODOO_OOM_LIVE_SHOP=1 to run the shop-61 live test' if ( $ENV{ODOO_OOM_LIVE_SHOP} // '' ) ne '1';
my $name    = $ENV{ODOO_OOM_SHOP_NAME} // 'shop16';
my $shopdir = $ENV{ODOO_OOM_SHOP_DIR} // '';
my $svcconf = $ENV{ODOO_OOM_SHOP_SERVICE_KEY_CONF} // '';
plan skip_all => "set ODOO_OOM_SHOP_DIR to the directory holding the $name role configs" if !-r "$shopdir/ops-$name-consumer.conf";
plan skip_all => 'set ODOO_OOM_SHOP_SERVICE_KEY_CONF to an ops config of the service login that holds an api_key_file' if !-r $svcconf;

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Trail;

my $count = "$tmp0/http.count";
sub lines () { open my $fh, '<', $count or return (); my @l = <$fh>; close $fh; chomp @l; return @l }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
my $consumer = Odoo::Ops::Config->load("$shopdir/ops-$name-consumer.conf");
my $cfg = Odoo::Ops::Config->new( ( map { $_ => $consumer->get($_) } grep { defined $consumer->get($_) } qw(url db login credential password_file ssl_ca_file ssl_verify) ),
    runs_dir => "$tmp0/runs", allow_writes => 1, approval => 'none', actor => 'live-shop-61', cache => 1, cache_dir => "$tmp0/cache", act_as_conf => $svcconf );
mkdir "$tmp0/runs";
mkdir "$tmp0/cache", 0700;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );
my $sc  = Odoo::Ops::Config->load($svcconf);
my $raw = Odoo::Client->new( url => $sc->get('url'), db => $sc->get('db'), login => $sc->get('login'), api_key_file => $sc->get('api_key_file'), ssl_ca_file => $sc->get('ssl_ca_file'), transport => 'jsonrpc' );
my ($tea) = @{ $raw->model('product.product')->search( [ [ 'default_code', '=', 'SHP-TEA-U' ] ] ) };
ok( $tea, 'the seeded tea tin is there' );
my $series = $raw->server_series;

sub call ( $op, %p ) {
    my $n0  = () = lines();
    my $r   = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    my @new = ( lines() )[ $n0 .. $#{ [ lines() ] } ];
    return ( $r, [ map { ( split /\t/ )[0] } @new ] );
}
sub n_of ( $list, $re ) { scalar grep { /$re/ } @$list }

call( 'shop.catalogue', page_size => 12 );    # the gate, the sign-in and the definitions
my ( $first, $c1 ) = call( 'shop.catalogue', page_size => 12 );
fact( "series $series warm catalogue page (12 a page)", scalar(@$c1) . ' requests: ' . join( ', ', map { s{^POST /(?:jsonrpc|web/dataset/call_kw/)}{}r } @$c1 ) );
is( n_of( $c1, qr/website\.search_read/ ), 0, 'a warm catalogue page does not read the website' );
is( n_of( $c1, qr/product\.pricelist\.read|res\.currency\.read|account\.tax\.read/ ), 0, '... nor the pricelist, the currency or the taxes' );
is( n_of( $c1, qr/sale\.order\.onchange/ ), 2, '... and the price is still two onchange calls' );
cmp_ok( scalar(@$c1), '<=', 8, 'a warm catalogue page of 12 is at most 8 requests (' . scalar(@$c1) . ')' );
if ( $first->{count} < 12 ) {
    is( n_of( $c1, qr/search_count/ ), 0, '... and a short first page makes no search_count' );
}
my ( $big, $cb ) = call( 'shop.catalogue', page_size => 100 );
is( n_of( $cb, qr/search_count/ ), 0, 'a first page shorter than page_size makes no search_count' );
is( $big->{count}, $first->{count}, '... and its count is the same' );
is( $big->{pages}, 1, '... and its pages is 1' );
my ( $one, $co ) = call( 'shop.catalogue', page_size => 1 );
is( n_of( $co, qr/search_count/ ), 1, 'a full first page is counted' );
is( $one->{count} . '/' . $one->{pages}, $first->{count} . '/' . $first->{count}, '... count and pages as the short page said' );
is_deeply( [ map { $_->{template} } @{ $big->{rows} } ], [ map { $_->{template} } @{ $first->{rows} } ], 'the rows are the same whatever the page size' );
my ( $plan, $cp ) = call( 'shop.line', variant => $tea, quantity => '2' );
fact( "series $series warm shop.line plan", scalar(@$cp) . ' requests: ' . join( ', ', map { s{^POST /(?:jsonrpc|web/dataset/call_kw/)}{}r } @$cp ) );
is( n_of( $cp, qr/website\.search_read/ ), 0, 'a warm shop.line plan does not read the website' );
cmp_ok( scalar(@$cp), '<=', 3, 'a warm shop.line plan is at most 3 requests (' . scalar(@$cp) . ')' );

done_testing;
