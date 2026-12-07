use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use JSON::PP ();
use Time::HiRes ();
use lib 't/lib';

# perf-61 (docs/specs/perf-61.md), live on shop18 and shop16: what a worker's warm-up saves the first request. Two private
# daemons of one worker each, over the same shop: one with warm = 0 (a cold worker, as before), one with warm = 1 and warm_models set
# to the models the cold worker's first request read the fields of. The first shop.catalogue of each is timed, its HTTP requests
# counted at HTTP::Tiny (Odoo::Test::HttpCount: the method and the path, never a header, cookie or body) and a second one timed
# beside it. The request is a consumer's web session, as a shop page sends it; the service login's key is the daemon's act_as.
# FACT lines record what was seen, with the load average.
#
#   ODOO_OOM_LIVE_SHOP_LATENCY=1 ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_OPS_CONF=<administrator ops config> \
#     ODOO_OOM_SHOP_DIR=<dir with the role configs> prove -l t/200-oomd-warm-live.t
#
# Run from the repository root.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

plan skip_all => 'set ODOO_OOM_LIVE_SHOP_LATENCY=1 to run the warm-up latency test' if ( $ENV{ODOO_OOM_LIVE_SHOP_LATENCY} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $name = $ENV{ODOO_OOM_SHOP_NAME} // 'shop16';
plan skip_all => "set ODOO_OOM_OPS_CONF to the administrator ops config of $name" if !-r $conf_path;
my $shopdir = $ENV{ODOO_OOM_SHOP_DIR} // '';
plan skip_all => "set ODOO_OOM_SHOP_DIR to the directory holding the $name role configs" if !-r "$shopdir/ops-$name-service.conf" || !-r "$shopdir/ops-$name-consumer.conf" || !-r "$shopdir/ops-$name-service-api.key";

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Daemon;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop);

my $series = $name eq 'shop18' ? 18 : 16;
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub load1 () { open my $fh, '<', '/proc/loadavg' or return '?'; my ($l) = split ' ', scalar <$fh>; close $fh; $l }
sub lines ($path) { open my $fh, '<', $path or return (); my @l = <$fh>; close $fh; chomp @l; return @l }

my $svc      = Odoo::Ops::Config->load("$shopdir/ops-$name-service.conf");
my $consumer = Odoo::Ops::Config->load("$shopdir/ops-$name-consumer.conf");
my $keyfile  = "$shopdir/ops-$name-service-api.key";
my $packs    = Cwd::abs_path('packs');

my @worlds;
END { oomd_stop( $_->[0], $_->[1] ) for @worlds }

# one daemon, one worker; the time it took to say ready, then the first two catalogue requests
sub measure ( $label, $extra ) {
    my $w = oomd_live_world($conf_path);
    my $count = "$w->{dir}/http.count";
    $w->{env}{PERL5OPT}            = '-MOdoo::Test::HttpCount';
    $w->{env}{ODOO_OOM_HTTP_COUNT} = $count;
    $w->{env}{ODOO_OOM_PACK_DIRS}  = $packs;
    push @worlds, [ $w, $label ];
    my $t0 = Time::HiRes::time();
    oomd_start( $w, name => $label, wait => 60,
        extra => "workers = 1\npack_dirs = $packs\ncredentials = svc:" . $svc->get('login') . ":$keyfile\nact_as = svc\n$extra" );
    my $ready_ms = ( Time::HiRes::time() - $t0 ) * 1000;
    like( $w->{ready}{$label}, qr/\Aoomd \Q$label\E ready /, "$label: the daemon is up" ) or BAIL_OUT('no daemon');
    my $at_ready = () = lines($count);
    my $sess = Odoo::Ops::Context->new( config => $consumer );
    my $sid  = $sess->session_transport->session_id;
    my $one = sub {
        my $n0 = () = lines($count);
        my $t = Time::HiRes::time();
        my $r = Odoo::Ops::Daemon->ask( $w->{socket}{$label}, { v => 1, op => 'shop.catalogue', phase => 'run', params => { page_size => 50 }, credential => { session => $sid } }, timeout => 120 );
        my $ms = ( Time::HiRes::time() - $t ) * 1000;
        my @seen = lines($count);
        return { ok => $r->{ok}, ms => $ms, rt => @seen - $n0, seen => [ @seen[ $n0 .. $#seen ] ], err => $r->{error} };
    };
    my $first  = $one->();
    my $second = $one->();
    eval { $sess->session_transport->destroy };
    return { ready_ms => $ready_ms, at_ready => $at_ready, first => $first, second => $second, load => load1() };
}

my $cold = measure( 'cold', "warm = 0\n" );
ok( $cold->{first}{ok}, 'warm = 0: the first catalogue is served' ) or diag explain $cold->{first}{err};
is( $cold->{at_ready}, 0, 'warm = 0: no HTTP request before the first request' );

# the models the cold worker read the fields of, by the first request
my %models;
for my $l ( @{ $cold->{first}{seen} } ) {
    $models{$1}++ if $l =~ /\s([a-z][\w.]*)\.fields_get\b/ || $l =~ m{/call_kw/([a-z][\w.]*)/fields_get};
}
my $wm = join ',', sort keys %models;
fact( "series $series the models the cold first request read the fields of", $wm || '(none seen)' );

my $warm = measure( 'warm', "warm = 1\n" . ( length $wm ? "warm_models = $wm\n" : '' ) );
ok( $warm->{first}{ok}, 'warm = 1: the first catalogue is served' ) or diag explain $warm->{first}{err};
cmp_ok( $warm->{at_ready}, '>', 0, 'warm = 1: the worker made HTTP requests before it said ready' );
cmp_ok( $warm->{first}{rt}, '<', $cold->{first}{rt}, 'the first catalogue of a warm worker makes fewer HTTP requests than a cold one' );
my $signins = grep { m{/authenticate\b|common\.authenticate} } @{ $warm->{first}{seen} };
is( $signins, 0, 'the first catalogue of a warm worker signs in nowhere' );

for my $r ( [ cold => $cold ], [ warm => $warm ] ) {
    my ( $l, $d ) = @$r;
    fact( "series $series $l worker: ready after", sprintf( '%.0f ms, %d HTTP requests before the first request', $d->{ready_ms}, $d->{at_ready} ) );
    fact( "series $series $l worker: first shop.catalogue", sprintf( '%.0f ms, %d HTTP requests', $d->{first}{ms}, $d->{first}{rt} ) );
    fact( "series $series $l worker: second shop.catalogue", sprintf( '%.0f ms, %d HTTP requests', $d->{second}{ms}, $d->{second}{rt} ) );
    fact( "series $series $l worker: load", $d->{load} );
    fact( "series $series $l worker: requests of the first catalogue", join( ' | ', map { s/\t[\d.]+\z//r } @{ $d->{first}{seen} } ) );
}

done_testing;
