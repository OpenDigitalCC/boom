use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use Time::HiRes ();
use lib 't/lib';

use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask slurp spew);

# perf-61 (docs/specs/perf-61.md): an oomd worker warms itself before it says READY. Offline, against
# Odoo::Test::WarmFake, which logs the calls it is asked for (never an argument) and can be made unreachable or slow.

my @worlds;
sub world (%o) {
    my $w = oomd_world(%o);
    $w->{env}{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::WarmFake';
    $w->{env}{OOMD_WARM_LOG}   = "$w->{dir}/calls.log";
    $w->{env}{OOMD_WARM_CACHE} = "$w->{dir}/cache/oom";
    $w->{env}{OOMD_WARM_DOWN}  = "$w->{dir}/down";
    make_path("$w->{dir}/cache/oom");
    spew( "$w->{dir}/svc.key", "k2\n" );
    chmod 0600, "$w->{dir}/svc.key";
    push @worlds, $w;
    return $w;
}
END { for my $w (@worlds) { oomd_stop( $w, $_ ) for keys %{ $w->{pids} // {} } } }

sub calls ($w) { my $t = slurp( $w->{env}{OOMD_WARM_LOG} ) // ''; return [ split /\n/, $t ] }
sub count ($w, $what) { return scalar grep { / \Q$what\E\z/ } @{ calls($w) } }
sub clear ($w) { unlink $w->{env}{OOMD_WARM_LOG} }
sub get ($w, $name) { return oomd_ask( $w, $name, { op => 'core.get', params => { model => 'res.partner', id => 1, fields => 'name' }, id => 'g' } ) }
sub fields_files ($w) { return scalar( () = glob("$w->{env}{OOMD_WARM_CACHE}/fields-res.partner-*.json") ) }
sub creds ($w) { "credentials = svc:svc\@x.example:$w->{dir}/svc.key\nact_as = svc\n" }

# ---- warm = 1: each credential signs in once, before READY; the first request signs in no more -----------------
{
    my $w = world();
    oomd_start( $w, name => 'on', extra => "workers = 1\n" . creds($w) );
    ok( $w->{socket}{on}, 'warm = 1: the daemon says ready' );
    # conn, the act_as credential, and the worker's own uncached connection that reads the state of ir.model.fields
    is( count( $w, 'common.authenticate' ), 3, 'each credential signed in once before the first request (conn, act_as, and the connection that reads the state of ir.model.fields)' );
    ok( count( $w, 'common.version' ) >= 1, '... and the version was asked for' );
    my $before = count( $w, 'common.authenticate' );
    my $r = get( $w, 'on' );
    ok( $r->{ok}, 'the first request is served' ) or diag explain $r;
    is( count( $w, 'common.authenticate' ), $before, '... and signs in no more' );
    is( count( $w, 'common.version' ), 1, '... nor asks for the version again' );
    oomd_stop( $w, 'on' );
}

# ---- warm = 0: nothing is called before the first request ----------------------------------------------------------
{
    my $w = world();
    oomd_start( $w, name => 'off', extra => "workers = 1\nwarm = 0\n" . creds($w) );
    ok( $w->{socket}{off}, 'warm = 0: the daemon says ready' );
    is( scalar @{ calls($w) }, 0, '... having made no call at all' );
    my $r = get( $w, 'off' );
    ok( $r->{ok}, 'the first request is served' );
    ok( count( $w, 'common.authenticate' ) >= 1, '... and pays the sign-in itself' );
    oomd_stop( $w, 'off' );
}

# ---- an unreachable Odoo: READY all the same, the first request meets the transport error -----------------------
{
    my $w = world();
    spew( $w->{env}{OOMD_WARM_DOWN}, '' );
    oomd_start( $w, name => 'down', extra => "workers = 1\n" );
    ok( $w->{socket}{down}, 'Odoo unreachable: the daemon still says ready' );
    ok( scalar @{ calls($w) } > 0, '... after the warm-up tried' );
    my $r = get( $w, 'down' );
    ok( !$r->{ok}, 'the first request fails' );
    is( $r->{error}{kind}, 'transport', '... as a transport error, in its own words' );
    like( $r->{error}{message}, qr/not reachable/, '... naming the cause' );
    unlink $w->{env}{OOMD_WARM_DOWN};
    ok( get( $w, 'down' )->{ok}, 'once Odoo is back the failed warm-up has left no refusal behind' );
    oomd_stop( $w, 'down' );
}

# ---- the limit: a slow Odoo does not hold a worker back past warm_timeout ----------------------------------------
{
    my $w = world();
    $w->{env}{OOMD_WARM_SLOW} = 30;
    my $t0 = Time::HiRes::time();
    oomd_start( $w, name => 'slow', extra => "workers = 1\nwarm_timeout = 1\n", wait => 20 );
    my $took = Time::HiRes::time() - $t0;
    ok( $w->{socket}{slow}, 'warm_timeout reached: the daemon says ready' );
    cmp_ok( $took, '<', 10, '... within a few seconds of the limit' ) or diag "took $took";
    oomd_stop( $w, 'slow' );
}

# ---- warm_models: the fields files are primed for the logins ---------------------------------------------------------
{
    my $w = world();
    oomd_start( $w, name => 'plain', extra => "workers = 1\n" );
    is( fields_files($w), 0, 'no warm_models: no fields file before a request' );
    oomd_stop( $w, 'plain' );

    my $w2 = world();
    oomd_start( $w2, name => 'wm', extra => "workers = 1\nwarm_models = res.partner, res.partner.category\n" );
    is( fields_files($w2), 1, 'warm_models: the fields of the model are kept before any request' );
    is( scalar( () = glob("$w2->{env}{OOMD_WARM_CACHE}/fields-res.partner.category-*.json") ), 1, '... and of the second model' );
    my $n = count( $w2, 'res.partner.fields_get' );
    ok( get( $w2, 'wm' )->{ok}, 'a request is served' );
    is( count( $w2, 'res.partner.fields_get' ), $n, '... without reading the fields again' );
    oomd_stop( $w2, 'wm' );
}

# ---- a replacement worker and a reload's workers are warm and take requests --------------------------------------------
{
    my $w = world();
    oomd_start( $w, name => 'rep', extra => "workers = 1\nmax_requests = 1\n" );
    ok( get( $w, 'rep' )->{ok}, 'a request is served by the first worker, which then retires' );
    ok( get( $w, 'rep' )->{ok}, '... and the next by its replacement' );
    ok( get( $w, 'rep' )->{ok}, '... and the next' );
    my $r = oomd_ask( $w, 'rep', { verb => 'reload' } );
    ok( $r->{ok}, 'a reload is answered' ) or diag explain $r;
    is( $r->{result}{generation}, 2, '... with the next generation' );
    my $n = count( $w, 'common.authenticate' );
    ok( get( $w, 'rep' )->{ok}, 'the new generation serves' );
    is( count( $w, 'common.authenticate' ), $n, '... without a sign-in of its own' );
    oomd_stop( $w, 'rep' );
}

# ---- the keys are refused when wrong, by name --------------------------------------------------------------------------
{
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my %bad = (
        'warm = 2'                   => qr/warm must be 1 or 0, not '2'/,
        'warm = yes'                 => qr/warm must be 1 or 0, not 'yes'/,
        'warm_timeout = 0'           => qr/warm_timeout must be a whole number from 1 to 600, not '0'/,
        'warm_timeout = soon'        => qr/warm_timeout must be a whole number from 1 to 600, not 'soon'/,
        'warm_models = res.partner;' => qr/warm_models: 'res\.partner;' is not a model name/,
    );
    for my $line ( sort keys %bad ) {
        spew( "$w->{dir}/bad.conf", $w->{conf_text} . "$line\n" );
        my $out = qx($^X bin/oomd --name bad --config $w->{dir}/bad.conf --foreground 2>&1);
        is( $? >> 8, 2, "$line: refused, exit 2" );
        like( $out, $bad{$line}, '... naming the key' );
    }
}

done_testing;
