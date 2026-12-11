use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use JSON::PP ();
use POSIX ();
use IO::Select;
use Time::HiRes ();
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Daemon;
use Odoo::Ops::Version;
use Odoo::Ops::Client::Daemon;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask oomd_wait_gone slurp spew);

# oomd (docs/specs/oomd-1.md) offline, against the CliFake instance: names and places, modes, the protocol, the
# instance and credential refusals, the log, workers (recycle, crash, concurrency), signals, pack reload, the
# client and its fallback, and two daemons on one instance. Each daemon runs as a child of this test.

my $JSON = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub mode_of ($p) { sprintf '%04o', ( stat $p )[2] & 07777 }
sub rows ($res) { $res->{result}{report}{rows} }
my @worlds;
sub world (%o) { my $w = oomd_world(%o); push @worlds, $w; return $w }
END { for my $w (@worlds) { oomd_stop( $w, $_ ) for keys %{ $w->{pids} // {} } } }

# ---- names, config, refusals at start -----------------------------------------------------------
{
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    sub run_oomd { my $out = qx($^X bin/oomd @_ 2>&1); return ( $out, $? >> 8 ) }
    my ( $out, $rc ) = run_oomd('--help');
    is( $rc, 0, 'oomd --help exits 0' );
    like( $out, qr/oomd --name NAME --config FILE/, 'and says how to start' );
    ( $out, $rc ) = run_oomd( '--name', '../x', '--config', $w->{ops_conf} );
    is( $rc, 2, 'a name with a slash is a usage error' );
    like( $out, qr/'\.\.\/x' is not a daemon name/, 'named' );
    ( $out, $rc ) = run_oomd( '--config', $w->{ops_conf} );
    is( $rc, 2, 'no name: usage' );
    ( $out, $rc ) = run_oomd( '--name', 'x', '--config', "$w->{dir}/none.conf" );
    is( $rc, 2, 'a config that cannot be read: exit 2' );
    like( $out, qr/oomd: config: cannot read config/, 'named as a config error' );

    my %bad = (
        'an unknown key'            => [ "bogus = 1\n",                        qr/unknown key 'bogus'/ ],
        'a key written inline'      => [ "api_key = abc\n",                    qr/api_key inline is refused/ ],
        'workers out of range'      => [ "workers = 0\n",                      qr/workers must be a whole number from 1 to 64/ ],
        'a relative socket'         => [ "socket = x.sock\n",                  qr/socket must be an absolute path/ ],
        'credentials with a key'    => [ "credentials = a=sk_live_abc\n",      qr/credential 'a' is a path to a key file, never a key/ ],
        'credentials, no file'      => [ "credentials = a=$w->{dir}/nokey\n",  qr/credential 'a': cannot read/ ],
    );
    for my $why ( sort keys %bad ) {
        spew( "$w->{dir}/bad.conf", $w->{conf_text} . $bad{$why}[0] );
        ( $out, $rc ) = run_oomd( '--name', 'bad', '--config', "$w->{dir}/bad.conf", '--foreground' );
        is( $rc, 2, "$why: refused, exit 2" );
        like( $out, $bad{$why}[1], "$why: named" );
        unlike( $out, qr/abc|sk_live/, "$why: the value is not echoed" ) if $why =~ /key/;
    }
    my $open = "$w->{dir}/open.key";
    spew( $open, "k\n" );
    chmod 0644, $open;
    spew( "$w->{dir}/bad.conf", $w->{conf_text} . "credentials = a=$open\n" );
    ( $out, $rc ) = run_oomd( '--name', 'bad', '--config', "$w->{dir}/bad.conf", '--foreground' );
    is( $rc, 2, 'a credential file that group or other can read is refused' );
    like( $out, qr/credential 'a': .* is mode 0644; it must deny group and other/, 'with its mode' );
    ok( !-e "$w->{dir}/xdg/oomd/bad.sock", 'and no socket was made' );
}

# ---- one daemon: places, modes, health, protocol -------------------------------------------------------------
{
    my $w = world( audit => 1 );
    my $pid = oomd_start( $w, name => 'one', extra => "workers = 2\nmax_requests = 1000\n" );
    like( $w->{ready}{one}, qr{\Aoomd one ready \Q$w->{dir}\E/xdg/oomd/one\.sock\n\z}, 'ready: one line, with the socket' );
    my $sock = $w->{socket}{one};
    ok( -S $sock, 'the socket is there' );
    is( mode_of($sock), '0600', 'the socket is owner-only' );
    is( mode_of("$w->{dir}/xdg/oomd"), '0700', 'in a directory only the owner enters' );
    is( mode_of("$w->{dir}/xdg/oomd/one.pid"), '0600', 'the pid file is owner-only' );
    my @pidf = split /\n/, slurp("$w->{dir}/xdg/oomd/one.pid");
    is( $pidf[0], $pid, 'and holds the pid' );
    is( mode_of("$w->{dir}/xdg/oomd/one.log"), '0600', 'the log is owner-only' );

    my $h = oomd_ask( $w, 'one', { verb => 'health' } );
    ok( $h->{ok}, 'health answers' );
    my $r = $h->{result};
    is( $r->{name}, 'one', 'health: the name' );
    is( $r->{version}, $Odoo::Ops::Version::VERSION, 'health: the OOM version' );
    is( $r->{pid}, $pid, 'health: the pid' );
    is( $r->{workers}{total}, 2, 'health: the workers' );
    is_deeply( $r->{instance}, { url => 'https://odoo.example', db => 'local16' }, 'health: the instance' );
    is( ref $r->{packs}, 'HASH', 'health: the packs' );
    ok( exists $r->{uptime}, 'health: uptime' );

    # --check and status
    my %env = %{ $w->{env} };
    my ( $out, $rc );
    {
        local %ENV = ( %ENV, %env );
        $out = qx($^X bin/oomd --check --name one 2>&1);
        $rc  = $? >> 8;
        is( $rc, 0, 'oomd --check exits 0 for a daemon that answers' );
        like( $out, qr/\Aoomd one ok version=\Q$Odoo::Ops::Version::VERSION\E/, 'and says so' );
        $out = qx($^X bin/oomd --check --name nobody 2>&1);
        is( $? >> 8, 1, 'oomd --check exits 1 when nothing answers' );
        $out = qx($^X bin/oomd status 2>&1);
        like( $out, qr/^one pid=$pid ok version=/m, 'oomd status lists it by its socket' );
    }

    # a second daemon of the same name is refused, naming the pid
    {
        local %ENV = ( %ENV, %env );
        $out = qx($^X bin/oomd --name one --config $w->{dir}/one.conf --foreground 2>&1);
        is( $? >> 8, 1, 'a second daemon of a running name is refused' );
        like( $out, qr/oomd: refused\/exists: oomd one is already running \(pid $pid\)/, 'naming the pid' );
        ok( kill( 0, $pid ), 'and the first is untouched' );
    }

    # the protocol: a read through the daemon is the report the library gives
    my $res = oomd_ask( $w, 'one', { op => 'test.echo', phase => 'run', id => 'r-1', params => {} } );
    ok( $res->{ok}, 'a read is answered' );
    is( $res->{id}, 'r-1', 'with the caller\'s request id' );
    is( $res->{result}{kind}, 'report', 'kind report' );
    is_deeply( rows($res), [ { n => 1 }, { n => 2 } ], 'the rows are the operation\'s' );
    ok( $res->{result}{path} =~ m{/runs/}, 'a read leaves its report in runs_dir, as in-process' );

    # refusals have the library's kind, code and fix
    $res = oomd_ask( $w, 'one', { op => 'nope.nothing', id => 'r-2' } );
    ok( !$res->{ok}, 'an unknown operation is an error' );
    is( $res->{id}, 'r-2', 'with the id' );
    is( $res->{error}{kind}, 'usage', 'kind usage' );
    like( $res->{error}{message}, qr/no operation 'nope\.nothing'/, 'as the library words it' );
    is( $res->{error}{fix}, 'oom-ops list names the operations', 'with its fix' );
    $res = oomd_ask( $w, 'one', { op => 'test.echo', phase => 'dance' } );
    like( $res->{error}{message}, qr/unknown phase 'dance'/, 'an unknown phase' );
    $res = Odoo::Ops::Daemon->ask( $sock, { v => 2, op => 'test.echo' } );
    like( $res->{error}{message}, qr/request version 2 is not understood/, 'an unknown protocol version' );
    $res = Odoo::Ops::Daemon->ask( $sock, { v => 1, verb => 'dance' } );
    like( $res->{error}{message}, qr/unknown verb 'dance'/, 'an unknown verb' );
    # a line that is not JSON
    {
        require IO::Socket::UNIX;
        my $s = IO::Socket::UNIX->new( Peer => $sock ) or die $!;
        print {$s} "this is not json\n";
        my $line = <$s>;
        my $j = JSON::PP->new->decode($line);
        is( $j->{error}{kind}, 'usage', 'a line that is not JSON is a usage error' );
        close $s;
    }
    # several requests on one connection
    {
        my $s = IO::Socket::UNIX->new( Peer => $sock ) or die $!;
        print {$s} $JSON->encode( { v => 1, op => 'oomd.pid', id => "m$_", params => {} } ), "\n" for 1 .. 3;
        my @ids = map { JSON::PP->new->decode( scalar <$s> )->{id} } 1 .. 3;
        is_deeply( \@ids, [qw(m1 m2 m3)], 'requests sent one after another on a connection are answered in order' );
        close $s;
    }

    # a key is never in a request
    $res = oomd_ask( $w, 'one', { op => 'test.echo', credential => { api_key => 'abc123' } } );
    is( $res->{error}{kind}, 'usage', 'a credential that is neither a label nor a session is refused' );
    unlike( $JSON->encode($res), qr/abc123/, 'and the value is not echoed' );
    $res = oomd_ask( $w, 'one', { op => 'test.echo', credential => { label => 'nobody' } } );
    like( $res->{error}{message}, qr/holds no credential labelled 'nobody' \(it holds: conn\)/, 'an unknown label names the labels held' );

    # another instance is refused, naming both
    $res = oomd_ask( $w, 'one', { op => 'test.echo', instance => { url => 'https://other.example', db => 'local16' } } );
    is( $res->{error}{code}, 'instance', 'a request for another url: refused/instance' );
    like( $res->{error}{message}, qr{serves https://odoo\.example \(database local16\); the request is for https://other\.example \(database local16\)}, 'naming both' );
    $res = oomd_ask( $w, 'one', { op => 'test.echo', params => { db => 'prod' } } );
    is( $res->{error}{code}, 'instance', 'a db in the params: refused/instance' );
    $res = oomd_ask( $w, 'one', { op => 'test.echo', instance => { url => 'https://odoo.example/', db => 'local16' } } );
    ok( $res->{ok}, 'the same instance, written with a trailing slash, is the same' );

    # the log: id, operation, outcome, milliseconds; no value
    my $sess = 'SESSIONID-' . join '', map { sprintf '%02x', $_ } 1 .. 8;
    my $val  = 'PARAMVALUE-' . $$;
    $res = oomd_ask( $w, 'one', { op => 'oomd.pid', id => 'sec-1', params => { echo => $val }, credential => { session => $sess }, actor => 'jane@example.com' } );
    ok( $res->{ok}, 'a request with a session id is answered' );
    is( rows($res)->[0]{echo}, $val, 'and the parameter reached the operation' );
    my $log = slurp("$w->{dir}/xdg/oomd/one.log");
    like( $log, qr/^\S+ req=sec-1 op=oomd\.pid outcome=ok ms=\d+$/m, 'the log has the request id, the operation, the outcome and the milliseconds' );
    my @odd = grep { !/^\d{4}-\d\d-\d\dT[\d:]+Z (?:start name=one pid=\d+ workers=2 version=\S+|req=[\w.:\/@=-]+ op=[\w.:\/@=-]+ outcome=[\w\/.-]+ ms=\d+|stopping|stopped served=\d+)$/ } split /\n/, $log;
    is_deeply( \@odd, [], 'every line of the log is one of those shapes' ) or diag join "\n", @odd;
    my $everything = join '', map { slurp($_) // '' } glob("$w->{dir}/xdg/oomd/one.*"), glob("$w->{dir}/xdg/oomd/*"), "$w->{dir}/audit.jsonl", glob("$w->{dir}/runs/*/*"), glob("$w->{dir}/cache/oomd/one/*");
    unlike( $log, qr/\Q$sess\E|\Q$val\E|jane\@example/, 'no session id, parameter value or actor in the log' );
    unlike( $everything, qr/\Q$sess\E/, 'the session id is in no file the daemon wrote: log, audit, runs, cache' );
    my $audit = slurp("$w->{dir}/audit.jsonl") // '';
    like( $audit, qr/"actor":"jane\@example\.com"/, 'the audit names the request\'s actor, not the daemon\'s' );
    like( $audit, qr/"command":"run"[^\n]*"event":"command"[^\n]*"outcome":"ok"/, 'and has the command line of the request' );
    unlike( $audit, qr/\Q$val\E/, 'but not a parameter value' );

    # core.credential's secrets: asked for, never in the request without being named
    $res = oomd_ask( $w, 'one', { op => 'core.credential', params => { action => 'change-password' } } );
    SKIP: {
        skip 'core.credential is not in this registry', 2 if !$res->{ok};
        is( $res->{result}{kind}, 'needs-secrets', 'an operation applied at once asks for its secrets' );
        is_deeply( $res->{result}{names}, [qw(old new)], 'by name' );
    }

    is( oomd_stop( $w, 'one' ), 0, 'SIGTERM exits 0' );
    ok( !-e $sock, 'and removes the socket' );
    ok( !-e "$w->{dir}/xdg/oomd/one.pid", 'and the pid file' );
    like( slurp("$w->{dir}/xdg/oomd/one.log"), qr/stopping\n.*stopped served=\d+\n\z/s, 'and logs it' );
}

# ---- workers: recycle, crash, concurrency ---------------------------------------------------------------------
{
    my $w = world();
    oomd_start( $w, name => 'wk', extra => "workers = 2\nmax_requests = 3\n" );
    my %pid;
    for my $i ( 1 .. 12 ) {
        my $r = oomd_ask( $w, 'wk', { op => 'oomd.pid', id => "p$i" } );
        $pid{ rows($r)->[0]{pid} }++;
    }
    cmp_ok( scalar keys %pid, '>', 2, 'workers are replaced after max_requests (more than two pids over twelve requests)' );
    cmp_ok( ( sort { $b <=> $a } values %pid )[0], '<=', 3, 'and none served more than max_requests' );
    my $h = oomd_ask( $w, 'wk', { verb => 'health' } )->{result};
    is( $h->{workers}{total}, 2, 'the pool is back to its size' );
    cmp_ok( $h->{requests}{recycled}, '>=', 3, 'health counts the recycles' );
    is( $h->{requests}{crashed}, 0, 'and no crash' );

    # a worker that dies: its request is answered with a transport fault naming the daemon; the daemon goes on
    my $r = oomd_ask( $w, 'wk', { op => 'oomd.pid', id => 'boom', params => { crash => 1 } } );
    ok( !$r->{ok}, 'a request whose worker died is answered' );
    is( $r->{id}, 'boom', 'with its id' );
    is( $r->{error}{kind}, 'transport', 'as a transport fault' );
    like( $r->{error}{message}, qr/oomd wk: the worker that held this request died/, 'naming the daemon' );
    $r = oomd_ask( $w, 'wk', { op => 'oomd.pid' } );
    ok( $r->{ok}, 'the next request is answered' );
    $h = oomd_ask( $w, 'wk', { verb => 'health' } )->{result};
    is( $h->{workers}{total}, 2, 'the dead worker was replaced' );
    is( $h->{requests}{crashed}, 1, 'and counted' );
    like( slurp("$w->{dir}/xdg/oomd/wk.log"), qr/req=boom op=oomd\.pid outcome=transport ms=\d+/, 'the log says transport' );

    # two requests at once are served at once
    my $t0 = Time::HiRes::time();
    my @kids;
    for my $i ( 1 .. 2 ) {
        my $k = fork // die;
        if ( !$k ) { my $x = oomd_ask( $w, 'wk', { op => 'oomd.pid', params => { seconds => 1 } } ); POSIX::_exit( $x->{ok} ? 0 : 1 ) }
        push @kids, $k;
    }
    my $bad = 0;
    for my $k (@kids) { waitpid $k, 0; $bad++ if $? }
    my $took = Time::HiRes::time() - $t0;
    is( $bad, 0, 'both slow requests were answered' );
    cmp_ok( $took, '<', 1.8, "and together took $took s, not the two seconds of one worker" );
    oomd_stop( $w, 'wk' );
}

# ---- eight workers: eight requests at once are served in parallel, a ninth waits in the backlog and is served ----------------
{
    my $w = world();
    oomd_start( $w, name => 'par', extra => "workers = 8\n" );
    my $burst = sub ($n) {
        my $t0 = Time::HiRes::time();
        my @kids;
        for my $i ( 1 .. $n ) {
            my $k = fork // die;
            if ( !$k ) { my $x = oomd_ask( $w, 'par', { op => 'oomd.pid', id => "b$i", params => { seconds => 1 } } ); POSIX::_exit( $x->{ok} ? 0 : 1 ) }
            push @kids, $k;
        }
        my $bad = 0;
        for my $k (@kids) { waitpid $k, 0; $bad++ if $? }
        return ( Time::HiRes::time() - $t0, $bad );
    };
    my ( $one ) = $burst->(1);
    my ( $eight, $bad8 ) = $burst->(8);
    is( $bad8, 0, 'eight requests at once are all answered' );
    cmp_ok( $eight, '<', $one + 0.8, sprintf( 'and take %.2f s together, close to one request\'s %.2f s, not eight', $eight, $one ) );
    my ( $nine, $bad9 ) = $burst->(9);
    is( $bad9, 0, 'a ninth request is not refused: it waits and is served' );
    cmp_ok( $nine, '>', 1.8, sprintf( 'having waited for a worker (%.2f s for nine)', $nine ) );
    cmp_ok( $nine, '<', 4, 'and nine take about two request times, not nine' );
    diag sprintf 'FACT workers=8: 1 request %.2f s, 8 at once %.2f s, 9 at once %.2f s', $one, $eight, $nine;
    oomd_stop( $w, 'par' );
}

# ---- signals ----------------------------------------------------------------------------------------------------
{
    my $w = world();
    my $pid = oomd_start( $w, name => 'sig', extra => "workers = 2\nshutdown_deadline = 20\n" );
    my $sock = $w->{socket}{sig};
    my @h = @{ oomd_ask( $w, 'sig', { verb => 'health' } )->{result}{workers}{pids} };
    my ($ino) = ( stat $sock )[1];

    # SIGTERM finishes the request in hand
    my $k = fork // die;
    if ( !$k ) { my $x = oomd_ask( $w, 'sig', { op => 'oomd.pid', params => { seconds => 1.5, echo => 'finished' } } ); POSIX::_exit( $x->{ok} && rows($x)->[0]{echo} eq 'finished' ? 0 : 1 ) }
    Time::HiRes::sleep(0.5);
    kill 'TERM', $pid;
    Time::HiRes::sleep(0.3);
    ok( !-e $sock, 'SIGTERM removes the socket at once' );
    my $late = eval { Odoo::Ops::Daemon->ask( $sock, { v => 1, verb => 'health' }, timeout => 2 ); 1 };
    ok( !$late, 'and a new request finds nobody' );
    waitpid $k, 0;
    is( $? >> 8, 0, 'the request in hand was finished and answered' );
    my $t0 = Time::HiRes::time();
    my $until = $t0 + 15;
    my $st;
    while ( Time::HiRes::time() < $until ) { my $d = waitpid( $pid, POSIX::WNOHANG() ); if ( $d == $pid ) { $st = $? >> 8; last } Time::HiRes::sleep(0.05) }
    is( $st, 0, 'then the daemon exits 0' );
    delete $w->{pids}{sig};
    my @left = grep { kill 0, $_ } @h;
    ok( !@left, 'and no worker is left' ) or diag 'left: ', join '; ', map { my $s = `ps -o pid=,ppid=,stat=,etimes=,args= -p $_ 2>&1`; chomp $s; $s || "$_ (gone by ps)" } @left;
    ok( !-e "$w->{dir}/xdg/oomd/sig.pid", 'nor a pid file' );

    # workers slow to go once retired, as on a loaded host: the daemon still waits for every one before it exits
    # (it once waited only for the workers left on its list, and the retired ones outlived it)
    {
        local $w->{env}{OOMD_TEST_SLOW_EXIT} = 1;
        my $spid = oomd_start( $w, name => 'slx', extra => "workers = 2\nshutdown_deadline = 20\n" );
        my @sh = @{ oomd_ask( $w, 'slx', { verb => 'health' } )->{result}{workers}{pids} };
        is( scalar @sh, 2, 'two workers to retire' );
        my $ts = Time::HiRes::time();
        kill 'TERM', $spid;
        my $sst;
        while ( Time::HiRes::time() < $ts + 15 ) { my $d = waitpid( $spid, POSIX::WNOHANG() ); if ( $d == $spid ) { $sst = $? >> 8; last } Time::HiRes::sleep(0.05) }
        is( $sst, 0, 'the daemon exits 0' );
        delete $w->{pids}{slx};
        cmp_ok( Time::HiRes::time() - $ts, '>=', 0.9, 'after its workers took their second to go' );
        my @sleft = grep { kill 0, $_ } @sh;
        ok( !@sleft, 'and none of them outlived it' ) or diag 'left: ', join '; ', @sleft;
    }

    # a request still running when shutdown_deadline passes is answered with a fault, and the daemon still exits 0
    $pid = oomd_start( $w, name => 'ddl', extra => "workers = 1\nshutdown_deadline = 1\n" );
    my $slow = fork // die;
    if ( !$slow ) { my $x = oomd_ask( $w, 'ddl', { op => 'oomd.pid', id => 'slow', params => { seconds => 30 } } ); POSIX::_exit( !$x->{ok} && $x->{error}{kind} eq 'transport' && $x->{id} eq 'slow' ? 0 : 1 ) }
    Time::HiRes::sleep(0.5);
    my $t1 = Time::HiRes::time();
    kill 'TERM', $pid;
    waitpid $slow, 0;
    is( $? >> 8, 0, 'past shutdown_deadline the request in hand is answered with a transport fault' );
    my $st2;
    for ( 1 .. 100 ) { my $d = waitpid( $pid, POSIX::WNOHANG() ); if ( $d == $pid ) { $st2 = $? >> 8; last } Time::HiRes::sleep(0.1) }
    is( $st2, 0, 'and the daemon exits 0' );
    cmp_ok( Time::HiRes::time() - $t1, '<', 8, 'within a few seconds of the deadline' );
    delete $w->{pids}{ddl};

    # SIGHUP reloads the config and keeps the socket
    $pid = oomd_start( $w, name => 'hup', extra => "workers = 2\n" );
    $sock = $w->{socket}{hup};
    ($ino) = ( stat $sock )[1];
    my $before = oomd_ask( $w, 'hup', { verb => 'health' } )->{result}{workers}{pids};
    spew( "$w->{dir}/hup.conf", $w->{conf_text} . "workers = 3\n" );
    kill 'HUP', $pid;
    my $h;
    for ( 1 .. 50 ) { Time::HiRes::sleep(0.1); $h = oomd_ask( $w, 'hup', { verb => 'health' } )->{result}; last if $h->{workers}{total} == 3 && !grep { my $p = $_; grep { $_ == $p } @$before } @{ $h->{workers}{pids} } }
    is( $h->{workers}{total}, 3, 'SIGHUP: the new config\'s worker count' );
    is_deeply( [ grep { my $p = $_; grep { $_ == $p } @$before } @{ $h->{workers}{pids} } ], [], 'with new workers' );
    is( ( stat $sock )[1], $ino, 'and the same socket, not dropped' );
    ok( oomd_ask( $w, 'hup', { op => 'oomd.pid' } )->{ok}, 'requests are answered after the reload' );
    # a config that does not load is refused and the old one stays
    spew( "$w->{dir}/hup.conf", $w->{conf_text} . "workers = 3\nbogus = 1\n" );
    kill 'HUP', $pid;
    Time::HiRes::sleep(0.7);
    is( oomd_ask( $w, 'hup', { verb => 'health' } )->{result}{workers}{total}, 3, 'a config that is wrong on reload changes nothing' );
    like( slurp("$w->{dir}/xdg/oomd/hup.log"), qr/reload refused: .*unknown key 'bogus'/, 'and the log says why' );
    # one instance per daemon: a reload to another database is refused
    spew( "$w->{dir}/hup.conf", ( $w->{conf_text} =~ s/db = local16/db = other/r ) . "workers = 3\n" );
    kill 'HUP', $pid;
    Time::HiRes::sleep(0.7);
    like( slurp("$w->{dir}/xdg/oomd/hup.log"), qr/reload refused: a daemon serves one instance/, 'a reload to another instance is refused' );
    is( oomd_stop( $w, 'hup' ), 0, 'and it still stops cleanly' );
}

# ---- a pack that changed version is loaded again, alone ----------------------------------------------------------
{
    my $w = world();
    my $packs = "$w->{dir}/packs";
    my $put = sub ($v, $word) {
        make_path("$packs/hello/lib/Odoo/Pack/Hello");
        spew( "$packs/hello/pack.yaml", "name: hello\nversion: $v\noom_min: \"0.30\"\nnamespace: Odoo::Pack::Hello\nseries: [16]\nsummary: a pack for the test of reload\n" );
        spew( "$packs/hello/lib/Odoo/Pack/Hello/Say.pm", <<"PM" );
package Odoo::Pack::Hello::Say;
use strict; use warnings;
use parent 'Odoo::Ops::Operation';
sub op_name { 'hello.say' }
sub summary { 'says a word' }
sub params { {} }
sub report { { word => '$word', pid => \$\$ } }
1;
PM
    };
    $put->( '1.0.0', 'first' );
    # pack_check = 0: the worker looks at its packs on every request, so the next request sees the change (t/202 has the default's minute)
    oomd_start( $w, name => 'pk', extra => "workers = 1\npack_dirs = $packs\npack_check = 0\n" );
    my $r = oomd_ask( $w, 'pk', { op => 'hello.say' } );
    is( $r->{result}{report}{word}, 'first', 'a pack operation is served' );
    my $pid1 = $r->{result}{report}{pid};
    my $h = oomd_ask( $w, 'pk', { verb => 'health' } )->{result};
    is( $h->{packs}{hello}{version}, '1.0.0', 'health lists the pack and its version' );
    Time::HiRes::sleep(1.1);
    $put->( '1.0.1', 'second' );
    $r = oomd_ask( $w, 'pk', { op => 'hello.say' } );
    is( $r->{result}{report}{word}, 'second', 'a pack whose version changed is served from its new code on the next request' );
    is( $r->{result}{report}{pid}, $pid1, 'by the same worker: nothing was restarted' );
    is( oomd_ask( $w, 'pk', { verb => 'health' } )->{result}{packs}{hello}{version}, '1.0.1', 'and health shows the new version' );
    oomd_stop( $w, 'pk' );
}

# ---- credentials as label:/path, and a secret among the params of a request --------------------------------------------
{
    my $w = world();
    my $k2 = "$w->{dir}/ana.key";
    spew( $k2, "k\n" );
    chmod 0600, $k2;
    oomd_start( $w, name => 'cr', extra => "workers = 1\ncredentials = conn:$w->{key}, grant-ana:$k2\n" );
    my $h = oomd_ask( $w, 'cr', { verb => 'health' } )->{result};
    is_deeply( $h->{credentials}, [ 'conn', 'grant-ana' ], 'credentials = label:/path, comma separated' );
    ok( oomd_ask( $w, 'cr', { op => 'oomd.pid', credential => { label => 'grant-ana' } } )->{ok}, 'a request names a label' );
    my $r = oomd_ask( $w, 'cr', { op => 'core.credential', params => { action => 'change-password', old => 'SECRET-OLD-1', new => 'SECRET-NEW-2' } } );
    unlike( $JSON->encode($r) . ( slurp("$w->{dir}/xdg/oomd/cr.log") // '' ), qr/SECRET-(?:OLD|NEW)/, 'secrets sent among the params are not echoed or logged' );
    isnt( $r->{result}{kind} // '', 'needs-secrets', 'and are taken as the secrets' );
    oomd_stop( $w, 'cr' );
}

# ---- the client, and its fallback ----------------------------------------------------------------------------------
{
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $c = Odoo::Ops::Client::Daemon->new( name => 'cl', config => $w->{ops_conf} );
    is( $c->{fallback}, 1, 'a client given a config falls back' );
    my $r = $c->run( 'oomd.pid', { echo => 'x' } );
    is( $c->run( op => 'oomd.pid', params => { echo => 'n' } )->{report}{rows}[0]{echo}, 'n', 'the calls also take their arguments by name' );
    is( $r->{via}, 'in-process', 'no daemon: the call runs in-process' );
    is( $r->{kind}, 'report', 'and answers the same hash' );
    is( $r->{report}{rows}[0]{pid}, $$, 'in this process' );
    my $e = caught { Odoo::Ops::Client::Daemon->new( name => 'cl' )->run('oomd.pid') };
    is( ref $e && $e->kind, 'transport', 'without a config there is no fallback: a transport error' );
    like( "$e", qr/oomd cl is not answering at .*cl\.sock \(no such socket\)/, 'saying what is missing' );

    oomd_start( $w, name => 'cl', extra => "workers = 1\n" );
    $c = Odoo::Ops::Client::Daemon->new( name => 'cl', config => $w->{ops_conf} );
    $r = $c->run( 'oomd.pid', { echo => 'y' } );
    is( $r->{via}, 'daemon', 'with the daemon up, it answers' );
    isnt( $r->{report}{rows}[0]{pid}, $$, 'from a worker' );
    $e = caught { $c->run( 'nope.nothing', {} ) };
    is( ref $e && $e->kind, 'usage', 'a refusal is an Odoo::Error of the same kind' );
    like( "$e", qr/no operation 'nope\.nothing'/, 'and message' );
    is( $e->fix, 'oom-ops list names the operations', 'and fix' );
    $e = caught { $c->run( 'oomd.pid', {}, credential => { label => 'zzz' } ) };
    like( "$e", qr/holds no credential labelled 'zzz'/, 'a label the daemon does not hold' );
    is( $c->health->{name}, 'cl', 'health through the client' );

    # killed, not stopped: the socket file is left and nothing listens
    oomd_stop( $w, 'cl', 'KILL' );
    ok( -S $w->{socket}{cl}, 'a daemon killed with SIGKILL leaves its socket file' );
    $c = Odoo::Ops::Client::Daemon->new( name => 'cl', config => $w->{ops_conf} );
    $r = $c->run( 'oomd.pid', {} );
    is( $r->{via}, 'in-process', 'a socket nobody answers on falls back to in-process' );
    # a new daemon of the same name starts over the stale files
    oomd_start( $w, name => 'cl', extra => "workers = 1\n" );
    like( $w->{ready}{cl}, qr/\Aoomd cl ready /, 'a stale socket and pid file do not stop a new daemon of that name' );
    oomd_stop( $w, 'cl' );
    sleep 1;    # the killed daemon's workers see the end of their socket and go
}

# ---- two daemons on one instance ----------------------------------------------------------------------------------
{
    my $w = world();
    my $state = "$w->{dir}/shared-state.json";
    $w->{env}{OOM_OPS_TEST_STATE} = $state;
    # a second world's runs and cache: its own config, its own socket, its own files; only the instance is shared
    my $w2 = world( state => $state );
    my $pa = oomd_start( $w,  name => 'sitea', extra => "workers = 1\n" );
    my $pb = oomd_start( $w2, name => 'siteb', extra => "workers = 1\n" );
    isnt( $pa, $pb, 'two daemons, two processes' );
    my $ha = oomd_ask( $w,  'sitea', { verb => 'health' } )->{result};
    my $hb = oomd_ask( $w2, 'siteb', { verb => 'health' } )->{result};
    is_deeply( $ha->{instance}, $hb->{instance}, 'serving the same instance' );
    isnt( $w->{socket}{sitea}, $w2->{socket}{siteb}, 'on sockets of their own' );
    isnt( $ha->{workers}{pids}[0], $hb->{workers}{pids}[0], 'with workers of their own' );

    my ( $rows_a, $rows_b ) = ( "$w->{dir}/rows-a.jsonl", "$w->{dir}/rows-b.jsonl" );
    spew( $rows_a, $JSON->encode( { ref => 'C001', email => 'a@two-daemons.example' } ) . "\n" );
    spew( $rows_b, $JSON->encode( { ref => 'C001', email => 'b@two-daemons.example' } ) . "\n" );
    # both plan to fill C001's empty email; B applies first; A's apply is then stale: the stale-plan check is the arbiter
    my $plan_a = oomd_ask( $w, 'sitea', { op => 'core.import', params => { model => 'res.partner', key => 'ref', rows => $rows_a } } );
    ok( $plan_a->{ok}, 'A plans a change' ) or diag $JSON->encode($plan_a);
    my $plan_b = oomd_ask( $w2, 'siteb', { op => 'core.import', params => { model => 'res.partner', key => 'ref', rows => $rows_b } } );
    ok( $plan_b->{ok}, 'B plans a different change to the same record' );
    {
        my $ap = oomd_ask( $w2, 'siteb', { phase => 'approve', plan => $plan_b->{result}{path} } );
        ok( $ap->{ok}, 'B approves' ) or diag $JSON->encode($ap);
        my $do = oomd_ask( $w2, 'siteb', { phase => 'apply', plan => $plan_b->{result}{path} } );
        ok( $do->{ok}, 'B applies' ) or diag $JSON->encode($do);
        is( $do->{result}{result}{counts}{done}, 1, 'and it was done' );
    }
    # the shared state now has the change; A's plan was made against the old data
    oomd_ask( $w, 'sitea', { phase => 'approve', plan => $plan_a->{result}{path} } );
    my $do = oomd_ask( $w, 'sitea', { phase => 'apply', plan => $plan_a->{result}{path} } );
    ok( !$do->{ok}, 'A\'s apply, after B changed the record, is refused' ) or diag $JSON->encode($do);
    is( $do->{error}{code} // '', 'stale', 'as stale: the plan check arbitrates, no lock between daemons' ) if !$do->{ok};
    # what B wrote, A reads
    my $g = oomd_ask( $w, 'sitea', { op => 'core.get', params => { model => 'res.partner', id => 1, fields => 'email' } } );
    ok( $g->{ok}, 'A reads' ) or diag $JSON->encode($g);
    like( $JSON->encode($g), qr/b\@two-daemons\.example/, 'and sees what B wrote' );
    my $st = qx($^X bin/oomd status 2>&1);
    {
        local %ENV = ( %ENV, %{ $w->{env} } );
        $st = qx($^X bin/oomd status 2>&1);
        like( $st, qr/^sitea pid=$pa ok /m, 'status lists the first by its socket' );
        local %ENV = ( %ENV, %{ $w2->{env} } );
        $st = qx($^X bin/oomd status 2>&1);
        like( $st, qr/^siteb pid=$pb ok /m, 'and the second (each in its own runtime directory)' );
    }
    # stopping one leaves the other
    oomd_stop( $w, 'sitea' );
    ok( oomd_ask( $w2, 'siteb', { op => 'oomd.pid' } )->{ok}, 'stopping one leaves the other serving' );
    oomd_stop( $w2, 'siteb' );
}

# ---- a supervisor that speaks sd_notify is told when the socket accepts ----------------------------------------------
{
    require Socket;
    my $w = world();
    my $ns = "$w->{dir}/notify.sock";
    socket( my $n, Socket::AF_UNIX(), Socket::SOCK_DGRAM(), 0 ) or die $!;
    bind( $n, Socket::pack_sockaddr_un($ns) ) or die $!;
    $w->{env}{NOTIFY_SOCKET} = $ns;
    oomd_start( $w, name => 'nt', extra => "workers = 1\n" );
    my $got = '';
    my $sel = IO::Select->new($n);
    $got .= do { my $b = ''; recv( $n, $b, 1024, 0 ); $b } if $sel->can_read(5);
    like( $got, qr/\AREADY=1\nMAINPID=$w->{pids}{nt}\n/, 'NOTIFY_SOCKET: READY=1 and the main pid, once the socket accepts' );
    kill 'TERM', $w->{pids}{nt};
    my $stop = '';
    $stop .= do { my $b = ''; recv( $n, $b, 1024, 0 ); $b } if $sel->can_read(5);
    is( $stop, "STOPPING=1\n", 'and STOPPING=1 when it begins to stop' );
    oomd_stop( $w, 'nt' );
}

# ---- same runtime directory, two names ------------------------------------------------------------------------------
{
    my $w = world();
    oomd_start( $w, name => 'a1', extra => "workers = 1\n" );
    oomd_start( $w, name => 'a2', extra => "workers = 1\n" );
    is( slurp("$w->{dir}/a1.conf") =~ /workers = 1/ ? 1 : 0, 1, 'two names in one runtime directory' );
    isnt( $w->{socket}{a1}, $w->{socket}{a2}, 'have two sockets' );
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $st = qx($^X bin/oomd status 2>&1);
    like( $st, qr/^a1 pid=\d+ ok .*\n^a2 pid=\d+ ok /m, 'both listed' );
    $st = qx($^X bin/oomd status --name a2 2>&1);
    unlike( $st, qr/^a1 /m, 'status --name lists one' );
    oomd_stop( $w, 'a1' );
    oomd_stop( $w, 'a2' );
}

# ---- background start ------------------------------------------------------------------------------------------------------
{
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    spew( "$w->{dir}/bg.conf", $w->{conf_text} . "workers = 1\n" );
    my $out = qx($^X bin/oomd --name bg --config $w->{dir}/bg.conf 2>&1);
    is( $? >> 8, 0, 'without --foreground the parent exits 0 once the daemon is ready' );
    like( $out, qr{\Aoomd bg ready \Q$w->{dir}\E/xdg/oomd/bg\.sock\n\z}, 'having printed the ready line' );
    my @pidf = split /\n/, slurp("$w->{dir}/xdg/oomd/bg.pid");
    ok( kill( 0, $pidf[0] ), 'the daemon is running in the background' );
    ok( oomd_ask( { socket => { bg => $pidf[1] } }, 'bg', { op => 'oomd.pid' } )->{ok}, 'and answers' );
    kill 'TERM', $pidf[0];
    ok( oomd_wait_gone( $pidf[0] ), 'SIGTERM stops it' );
    ok( !-e "$w->{dir}/xdg/oomd/bg.sock", 'and removes its socket' );
}

done_testing;
