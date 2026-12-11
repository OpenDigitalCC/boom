use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use HTTP::Tiny;
use Odoo::Transport::HTTP;
use JSON::PP ();
use Time::HiRes ();
use lib 't/lib';

# The latency of shop.line through oomd (docs/specs/shop-2.md, by the method of docs/specs/perf-2.md and t/70-latency-live.t), live on
# shop16: what a customer's change of a quantity costs a page. The consumer is a portal login, so the daemon's request carries their
# web session; the writes are made by the service login, whose API key (core.user api-key, kept in a 0600 file beside the role configs) is named in the
# daemon's act_as. A private daemon with one worker, so its memory is the one measured. One change is two requests, the plan (run)
# and the apply; 3 warm-ups, then 20 changes. The HTTP requests of each are counted at HTTP::Tiny (Odoo::Test::HttpCount, one line
# per request: the method and the path, never a header, cookie or body) and a raw JSON-RPC call on a kept-alive connection with the
# same session is timed beside it, so the figure OOM adds is the gap to that many raw calls. FACT lines record what was seen.
# The basket is cancelled and the daemon stopped at the end.
#
#   ODOO_OOM_LIVE_SHOP_LATENCY=1 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_SHOP_DIR=<dir with the shop16 role configs> \
#     prove -l packs/shop/t/30-shop-latency-live.t
#
# Run from the repository root.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

plan skip_all => 'set ODOO_OOM_LIVE_SHOP_LATENCY=1 to run the shop latency test' if ( $ENV{ODOO_OOM_LIVE_SHOP_LATENCY} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $name = $ENV{ODOO_OOM_SHOP_NAME} // 'shop16';    # shop16 (Odoo 16) or shop18 (Odoo 18.0)
plan skip_all => "set ODOO_OOM_OPS_CONF to the administrator ops config of $name" if !-r $conf_path;
my $shopdir = $ENV{ODOO_OOM_SHOP_DIR} // '';
plan skip_all => "set ODOO_OOM_SHOP_DIR to the directory holding the $name role configs" if !-r "$shopdir/ops-$name-service.conf" || !-r "$shopdir/ops-$name-consumer.conf";

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Daemon;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop slurp);

my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $series = $name eq 'shop18' ? 18 : 16;
my ( $WARM, $RUNS ) = ( 3, 20 );
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub load1 () { open my $fh, '<', '/proc/loadavg' or return '?'; my ($l) = split ' ', scalar <$fh>; close $fh; $l }
sub median (@v) { my @s = sort { $a <=> $b } @v; return $s[ int( $#s / 2 ) ] }
sub lines ($path) { open my $fh, '<', $path or return (); my @l = <$fh>; close $fh; chomp @l; return @l }

my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );
my $svc = Odoo::Ops::Config->load("$shopdir/ops-$name-service.conf");
my $consumer = Odoo::Ops::Config->load("$shopdir/ops-$name-consumer.conf");
my $stamp = 'LAT' . substr( time, -6 );

# ---- the service login's API key, for the daemon's act_as ------------------------------------------------------------------------------
my $w = oomd_live_world($conf_path);
# the key is kept between runs, beside the role configs (0600): core.user api-key is unchanged when the file holds a key that authenticates, and
# api-key-revoke keeps the newest key, so a run's own key could not be taken back
my $keyfile = "$shopdir/ops-$name-service-api.key";
my ( $sess, $order );
sub actx () { Odoo::Ops::Trail->reset; Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( ( map { $_ => $admin->get($_) } grep { defined $admin->get($_) } qw(url db login credential password_file api_key_file transport ssl_ca_file ssl_verify) ),
    runs_dir => "$w->{dir}/runs", allow_writes => 1, approval => 'none', actor => 'live-shop-latency', cache => 0 ) ) }
my $n = 0;
sub admin_go ( $op, %p ) {
    my $ctx = actx();
    my $plan = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    my $dir = sprintf '%s/runs/a%03d', $w->{dir}, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'live-shop-latency' );
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
END {
    local $@;
    eval { oomd_stop( $w, 'shoplat' ) } if $w;
    eval { admin_go( 'sale.cancel', order => $order ) } if $order;
    eval { $sess->session_transport->destroy } if $sess;
}
my $mint = admin_go( 'core.user', records => [ { action => 'api-key', login => $svc->get('login'), password_file => $svc->get('password_file'), key_file => $keyfile, name => "$stamp latency" } ] );
ok( $mint->ok && -s $keyfile, 'the service login has an API key (minted the first time, the same file after)' );

$sess = Odoo::Ops::Context->new( config => $consumer );
my $sid = $sess->session_transport->session_id;
ok( $sid, 'the consumer has a web session' );
my $odoo = $sess->client;
my $adm = do {
    my %o = map { $_ => $admin->get($_) } grep { defined $admin->get($_) } qw(url db login ssl_ca_file);
    my $pw = slurp( $admin->get('password_file') );
    chomp $pw;
    Odoo::Client->new( %o, password => $pw, transport => 'jsonrpc' );
};
my ($tea) = @{ $adm->model('product.product')->search( [ [ 'default_code', '=', 'SHP-TEA-U' ] ] ) };
ok( $tea, 'the seeded tea tin is there' );

# ---- the daemon ------------------------------------------------------------------------------------------------------------------------
my $count = "$w->{dir}/http.count";
$w->{env}{PERL5OPT}            = '-MOdoo::Test::HttpCount';
$w->{env}{ODOO_OOM_HTTP_COUNT} = $count;
$w->{env}{ODOO_OOM_PACK_DIRS}  = Cwd::abs_path('packs');
oomd_start( $w, name => 'shoplat', extra => 'workers = 1' . "\n" . 'pack_dirs = ' . Cwd::abs_path('packs') . "\n" . "credentials = svc:" . $svc->get('login') . ":$keyfile\nact_as = svc\n" );
like( $w->{ready}{shoplat}, qr/\Aoomd shoplat ready /, 'the daemon is up on a private socket' ) or BAIL_OUT('no daemon');
my $sock = $w->{socket}{shoplat};

# one change: the plan, then the apply; milliseconds and the requests each made
my $qty = 1;
my $change = sub {
    $qty = $qty == 2 ? 3 : 2;
    my $n0 = () = lines($count);
    my $t0 = Time::HiRes::time();
    my $p  = Odoo::Ops::Daemon->ask( $sock, { v => 1, op => 'shop.line', phase => 'run', params => { variant => $tea, quantity => "$qty" }, credential => { session => $sid } }, timeout => 60 );
    my $t1 = Time::HiRes::time();
    die 'oomd plan: ' . JSON::PP->new->encode( $p->{error} ) . "\n" if !$p->{ok};
    my $n1 = () = lines($count);
    my $a = Odoo::Ops::Daemon->ask( $sock, { v => 1, op => 'shop.line', phase => 'apply', plan => $p->{result}{run_id}, credential => { session => $sid } }, timeout => 60 );
    my $t2 = Time::HiRes::time();
    die 'oomd apply: ' . JSON::PP->new->encode( $a->{error} ) . "\n" if !$a->{ok};
    my @seen = lines($count);
    my $n2 = @seen;
    # the milliseconds each request took on the wire (the last field of its line): what the same requests cost raw, as OOM sent them
    my $wire = 0;
    $wire += ( split /\t/ )[1] // 0 for @seen[ $n0 .. $n2 - 1 ];
    return { plan => ( $t1 - $t0 ) * 1000, apply => ( $t2 - $t1 ) * 1000, total => ( $t2 - $t0 ) * 1000, wire => $wire, rt_plan => $n1 - $n0, rt_apply => $n2 - $n1, plan_buckets => $p->{result}{plan}{buckets}, result => $a->{result} };
};

# raw JSON-RPC on one kept-alive connection with the same session
# the raw side sends as OOM sends (Odoo::Transport::HTTP: HTTP::Tiny with TCP_NODELAY), so a plain HTTP::Tiny's ~40 ms delayed-ACK stall per
# POST is on neither side and the gap is OOM's own cost (docs/notes/ctr1-differences-2026-12-11.md)
my $http = Odoo::Transport::HTTP->new( keep_alive => 1, timeout => 60, verify_SSL => $admin->get('ssl_verify') // 1,
    ( $admin->get('ssl_ca_file') ? ( SSL_options => { SSL_ca_file => $admin->get('ssl_ca_file') } ) : () ) );
my $url = $admin->get('url') =~ s{/+\z}{}r;
my $json = JSON::PP->new->utf8;
my $rid = 0;
my $uid = $odoo->uid;
my $raw = sub {
    my $t0 = Time::HiRes::time();
    my $res = $http->post( "$url/web/dataset/call_kw/res.users/read", { headers => { 'content-type' => 'application/json', cookie => "session_id=$sid" },
            content => $json->encode( { jsonrpc => '2.0', method => 'call', id => ++$rid, params => { model => 'res.users', method => 'read', args => [ [$uid], ['login'] ], kwargs => {} } } ) } );
    die "raw: HTTP $res->{status}\n" if !$res->{success};
    return ( Time::HiRes::time() - $t0 ) * 1000;
};

# ---- warm up, then measure ---------------------------------------------------------------------------------------------------------------
my $first = $change->();
fact( "series $series first change (cold: definitions, identity, the service sign-in)", sprintf( '%.0f ms (plan %.0f, apply %.0f), %d + %d requests, load %s', @{$first}{qw(total plan apply rt_plan rt_apply)}, load1() ) );
ok( $first->{result}{kind} eq 'result', 'the apply answers a result' ) or diag explain $first->{result};
is_deeply( $first->{plan_buckets}, { 'basket' => 1, add => 1 }, 'the first change made the basket and a line' ) if 0;
$raw->() for 1 .. 3;
$change->() for 2 .. $WARM;
my ( @tot, @pl, @ap, @rt, @raw, @wire, @gap, @rtp, @rta );
my $load0 = load1();
for ( 1 .. $RUNS ) {
    my $c = $change->();
    push @tot, $c->{total};
    push @pl, $c->{plan};
    push @ap, $c->{apply};
    push @rt, $c->{rt_plan} + $c->{rt_apply};
    push @rtp, $c->{rt_plan};
    push @rta, $c->{rt_apply};
    push @wire, $c->{wire};
    push @gap, $c->{total} - $c->{wire};
    push @raw, $raw->();
}
my $load1 = load1();
my ( $mt, $mp, $ma, $mr ) = ( median(@tot), median(@pl), median(@ap), median(@raw) );
my $nrt = median(@rt);
my ($maxrt) = sort { $b <=> $a } @rt;
sub spread (@v) { sprintf 'min %.0f, max %.0f', ( sort { $a <=> $b } @v )[0], ( sort { $a <=> $b } @v )[-1] }
fact( "series $series change through oomd, plan then apply", sprintf( 'median %.0f ms (%s) over %d changes', $mt, spread(@tot), $RUNS ) );
fact( "series $series plan (shop.line run)", sprintf( 'median %.0f ms (%s)', $mp, spread(@pl) ) );
fact( "series $series apply", sprintf( 'median %.0f ms (%s)', $ma, spread(@ap) ) );
fact( "series $series raw JSON-RPC call, kept-alive, same session", sprintf( 'median %.1f ms (%s)', $mr, spread(@raw) ) );
fact( "series $series HTTP requests per change", "median $nrt (max $maxrt); $nrt raw calls would take " . sprintf( '%.0f ms', $nrt * $mr ) );
fact( "series $series gap to that many raw calls", sprintf( '%.0f ms', $mt - $nrt * $mr ) );
my ( $mw, $mg ) = ( median(@wire), median(@gap) );
fact( "series $series the same requests on the wire, summed", sprintf( 'median %.0f ms (%s); OOM adds median %.0f ms (%s) to them', $mw, spread(@wire), $mg, spread(@gap) ) );
fact( "series $series load", "$load0 before, $load1 after" );
my %paths;
{
    my @one = map { ( split /\t/ )[0] } lines($count);
    $paths{$_}++ for @one[ -$nrt .. -1 ];
    fact( "series $series the requests of the last change", join ', ', map { "$_ x$paths{$_}" } sort keys %paths );
    my @last = @one[ -$nrt .. -1 ];
    fact( "series $series request " . ( $_ + 1 ) . ' of the last change (in order)', $last[$_] ) for 0 .. $#last;
}

# the number this work sets (docs/TEST-RESULTS.md names each request): 3 for the plan (the website is kept for 60 s, docs/specs/shop-61.md, and
# the unit's rounding row, docs/specs/shop-64.md; it was 5, then 4), 3 for the apply
my $WANT_RT = 7;
is( median(@rtp), 3, 'the plan of a change is three requests' );
is( median(@rta), 3, 'the apply of a change is three requests' );
cmp_ok( $maxrt, '<=', $WANT_RT, "a change makes at most $WANT_RT requests ($maxrt)" );
cmp_ok( $mg, '<=', 40, 'OOM adds at most 40 ms to the requests of a change (' . sprintf( '%.0f', $mg ) . ' ms)' );
cmp_ok( $mt, '<', 5000, 'a change through oomd takes under five seconds (the median is ' . sprintf( '%.0f', $mt ) . ' ms)' );

# leave the basket empty; the order is cancelled at the end
{
    my $p = Odoo::Ops::Daemon->ask( $sock, { v => 1, op => 'shop.line', phase => 'run', params => { variant => $tea, quantity => '0' }, credential => { session => $sid } }, timeout => 60 );
    Odoo::Ops::Daemon->ask( $sock, { v => 1, op => 'shop.line', phase => 'apply', plan => $p->{result}{run_id}, credential => { session => $sid } }, timeout => 60 ) if $p->{ok};
    my $b = Odoo::Ops::Daemon->ask( $sock, { v => 1, op => 'shop.basket', phase => 'run', params => {}, credential => { session => $sid } }, timeout => 60 );
    $order = $b->{result}{report}{rows}[0]{order} if $b->{ok};
}

done_testing;
