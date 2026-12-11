use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Basename ();
use File::Spec;
use HTTP::Tiny;
use Odoo::Transport::HTTP;
use JSON::PP ();
use Time::HiRes ();
use lib 't/lib';

# docs/specs/perf-2.md P-4, live on a disposable Odoo (16, 18, 19): what OOM adds to the Odoo queries an operation
# makes, as an ordinary (non-admin) login, through oomd. A login made under the stamp lat-1019 (Odoo::Test::GroupOperator),
# a fixed read of four queries (Odoo::Test::Perf2Ops::Page), asked of a daemon this test starts on a private socket (one
# worker, so its memory is the one measured) with that login's session id as the credential, and the same four queries
# as raw JSON-RPC on one kept-alive connection with a session of the same login. 3 warm-ups, then 20 runs of each,
# alternating, so both see the same load. The HTTP requests a run makes are counted at HTTP::Tiny
# (Odoo::Test::HttpCount, loaded into the daemon by PERL5OPT; one line per request, no header or body).
# It fails when OOM's requests per run exceed the queries', or when the gap of the medians exceeds the margin
# (ODOO_OOM_LATENCY_MARGIN_MS, default 40). FACT lines record what was seen, with the host's load beside each.
# The login, its config and password file, the sessions and the daemon are removed at the end.
#
# Gated: an ops config with allow_writes = 1 (to make the login) and ODOO_OOM_LIVE_LATENCY=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_LATENCY=1 to run the live latency test' if ( $ENV{ODOO_OOM_LIVE_LATENCY} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Daemon;
use Odoo::Test::GroupOperator;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop slurp);
use Odoo::Test::Perf2Ops::Page;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;

my $MARGIN = $ENV{ODOO_OOM_LATENCY_MARGIN_MS} // 40;
my ( $WARM, $RUNS ) = ( 3, 20 );
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub load1 () { open my $fh, '<', '/proc/loadavg' or return '?'; my ($l) = split ' ', scalar <$fh>; close $fh; $l }
sub median (@v) { my @s = sort { $a <=> $b } @v; return $s[ int( $#s / 2 ) ] }
sub lines ($path) { open my $fh, '<', $path or return 0; my $n = 0; $n++ while <$fh>; close $fh; $n }

my $C    = Odoo::Ops::Context->new( config => $cfg );
my $odoo = $C->client;
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'lat-1019-' . substr( time, -6 );
my $opconf = File::Spec->catfile( File::Basename::dirname($conf_path), "ops-latency$series-$$.conf" );
my ( $op, $w, $sess, $sid );
END {
    local $@;
    eval { oomd_stop( $w, 'lat' ) } if $w;
    eval { $sess->session_transport->destroy } if $sess;
    my $note = $op ? eval { $op->remove } : undef;
    diag "LEFT: $note" if $note;
    unlink $opconf if -e $opconf;
}

my $plain = Odoo::Client->new( ( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db ssl_ca_file) ),
    login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'), retries => [0] );
$op = Odoo::Test::GroupOperator->make( cfg => $cfg, odoo => $plain, stamp => $stamp, conf => $opconf, label => 'lat', groups => ['base.group_user'] );
ok( $op->uid, 'an ordinary login made under the stamp' );
my $pcfg = $op->config;
$sess = Odoo::Ops::Context->new( config => $pcfg );
$sid  = $sess->session_transport->session_id;
ok( $sid, 'that login has a session' );
my $ident = $sess->client->session_identity;
ok( !$ident->{is_admin} && !$ident->{is_system}, 'and is not an administrator' );

# ---- the daemon ------------------------------------------------------------------------------------------------------
$w = oomd_live_world($conf_path);
my $count = "$w->{dir}/http.count";
$w->{env}{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Perf2Ops';
$w->{env}{PERL5OPT}            = '-MOdoo::Test::HttpCount';
$w->{env}{ODOO_OOM_HTTP_COUNT} = $count;
oomd_start( $w, name => 'lat', extra => "workers = 1\n" );
like( $w->{ready}{lat}, qr/\Aoomd lat ready /, 'the daemon is up on a private socket' ) or BAIL_OUT('no daemon');
my $sock = $w->{socket}{lat};

my $oomd = sub {
    my $n0 = lines($count);
    my $t0 = Time::HiRes::time();
    my $r  = Odoo::Ops::Daemon->ask( $sock, { v => 1, op => 'perf2.page', phase => 'run', params => {}, credential => { session => $sid } }, timeout => 60 );
    my $ms = ( Time::HiRes::time() - $t0 ) * 1000;
    die 'oomd: ' . JSON::PP->new->encode( $r->{error} ) . "\n" if !$r->{ok};
    return ( $ms, lines($count) - $n0, $r->{result}{report}{rows}[0] );
};

# ---- the same queries as raw JSON-RPC --------------------------------------------------------------------------------
# the raw side sends as OOM sends (Odoo::Transport::HTTP: HTTP::Tiny with TCP_NODELAY), so a plain HTTP::Tiny's ~40 ms delayed-ACK stall per
# POST is on neither side and the gap is OOM's own cost (docs/notes/ctr1-differences-2026-12-11.md)
my $http = Odoo::Transport::HTTP->new( keep_alive => 1, timeout => 60, verify_SSL => $cfg->get('ssl_verify') // 1,
    ( $cfg->get('ssl_ca_file') ? ( SSL_options => { SSL_ca_file => $cfg->get('ssl_ca_file') } ) : () ) );
my $url = $cfg->get('url') =~ s{/+\z}{}r;
my $json = JSON::PP->new->utf8;
my $rid = 0;
my $raw = sub {
    my $n = 0;
    my $t0 = Time::HiRes::time();
    my @got;
    for my $q ( Odoo::Test::Perf2Ops::Page::QUERIES() ) {
        my ( $model, $method, $args, $kw ) = @$q;
        my $res = $http->post( "$url/web/dataset/call_kw/$model/$method", { headers => { 'content-type' => 'application/json', cookie => "session_id=$sid" },
                content => $json->encode( { jsonrpc => '2.0', method => 'call', id => ++$rid, params => { model => $model, method => $method, args => $args, kwargs => $kw } } ) } );
        $n++;
        die "raw $model.$method: HTTP $res->{status}\n" if !$res->{success};
        my $d = $json->decode( $res->{content} );
        die "raw $model.$method: " . ( $d->{error}{data}{message} // 'fault' ) . "\n" if $d->{error};
        push @got, scalar @{ $d->{result} };
    }
    return ( ( Time::HiRes::time() - $t0 ) * 1000, $n, \@got );
};

# ---- warm up, then measure alternately -----------------------------------------------------------------------------
my ( $first_ms, $first_rt, $row ) = $oomd->();
fact( "series $series first oomd run (cold: field definitions, state, identity)", sprintf( '%.0f ms, %d requests, load %s', $first_ms, $first_rt, load1() ) );
ok( $row && $row->{partners} > 0, 'the operation answers as that login' );
$raw->();
for ( 2 .. $WARM ) { $oomd->(); $raw->() }
my ( @o, @r, @ort, @rrt );
my $load0 = load1();
for ( 1 .. $RUNS ) {
    my ( $ms, $rt, $got ) = $oomd->();
    push @o, $ms;
    push @ort, $rt;
    my ( $rms, $rrt, $rgot ) = $raw->();
    push @r, $rms;
    push @rrt, $rrt;
}
my $load1 = load1();
my ( $mo, $mr ) = ( median(@o), median(@r) );
my ( $rto, $rtr ) = ( median(@ort), median(@rrt) );
my ($maxrt) = sort { $b <=> $a } @ort;
fact( "series $series oomd median", sprintf( '%.1f ms over %d runs (min %.1f, max %.1f)', $mo, $RUNS, ( sort { $a <=> $b } @o )[0], ( sort { $a <=> $b } @o )[-1] ) );
fact( "series $series raw JSON-RPC median", sprintf( '%.1f ms over %d runs (min %.1f, max %.1f)', $mr, $RUNS, ( sort { $a <=> $b } @r )[0], ( sort { $a <=> $b } @r )[-1] ) );
fact( "series $series gap", sprintf( '%.1f ms (margin %d ms)', $mo - $mr, $MARGIN ) );
fact( "series $series round trips per run", "oomd median $rto (max $maxrt), raw $rtr, queries 4" );
fact( "series $series load", "$load0 before, $load1 after" );

is( $rtr, 4, 'the raw baseline makes the four queries and nothing else' );
cmp_ok( $maxrt, '<=', 4, 'OOM makes no more requests than the queries: none for who the session is, the definitions or the state' );
cmp_ok( $mo - $mr, '<=', $MARGIN, "the median through oomd is within $MARGIN ms of raw JSON-RPC" );

done_testing;
