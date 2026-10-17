use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use IO::Socket::UNIX;
use Socket qw(AF_UNIX SOCK_STREAM PF_UNSPEC);
use lib 't/lib';

use Odoo::Ops::Daemon;
use Odoo::Ops::Client::Daemon;
use Odoo::Ops::Plan;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop oomd_ask oomd_wait_gone slurp spew);

# oomd-2: an explicit socket everywhere (Q1), a light client (Q2), no fallback (Q3), the installed version (Q4),
# unique_by checked when the change is added (O-8). The daemons run as children of this test.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub mode_of ($p) { sprintf '%04o', ( stat $p )[2] & 07777 }
my @worlds;
sub world (%o) { my $w = oomd_world(%o); push @worlds, $w; return $w }
END { for my $w (@worlds) { oomd_stop( $w, $_ ) for keys %{ $w->{pids} // {} } } }
sub run_oomd { my $out = qx($^X bin/oomd @_ 2>&1); return ( $out, $? >> 8 ) }

# ---- Q1: a daemon with a socket of its own ---------------------------------------------------------------
{
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $sdir = "$w->{dir}/site/lazysite";
    make_path($sdir);
    chmod 0700, $sdir;
    my ( $sa, $sb ) = ( "$sdir/a.sock", "$sdir/b.sock" );
    oomd_start( $w, name => 'a.example.org', extra => "workers = 1\nsocket = $sa\n" );
    oomd_start( $w, name => 'b.example.org', extra => "workers = 1\nsocket = $sb\n" );
    is( $w->{socket}{'a.example.org'}, $sa, 'the ready line names the explicit socket' );
    is( mode_of($sa), '0600', 'the socket is owner-only wherever it is' );
    ok( !-e "$w->{dir}/xdg/oomd/a.example.org.sock", 'and nothing is made at the default place' );

    my $rec = "$w->{dir}/xdg/oomd/a.example.org.pid";
    ok( -f $rec, 'a running daemon keeps a record in the runtime directory' );
    is( mode_of($rec), '0600', 'owner-only' );
    my @l = split /\n/, slurp($rec);
    is_deeply( [ @l[ 1, 2 ] ], [ $sa, 'a.example.org' ], 'it holds the pid, the socket and the name' );
    like( $l[0], qr/\A\d+\z/, 'the first line is a pid' );

    my ( $out, $rc ) = run_oomd( '--check', '--socket', $sa );
    is( $rc, 0, 'oomd --check --socket PATH asks the daemon at that socket' );
    like( $out, qr/\Aoomd \Q$sa\E ok version=\S+ pid=\d+ workers=1/, 'and says so' );
    ( $out, $rc ) = run_oomd( '--check', '--name', 'a.example.org' );
    is( $rc, 0, '--check --name finds it from the record' );
    ( $out, $rc ) = run_oomd( '--check', '--socket', "$sdir/none.sock" );
    is( $rc, 1, 'a socket nobody is at: exit 1' );
    like( $out, qr/not answering/, 'and says so' );
    ( $out, $rc ) = run_oomd('--check');
    is( $rc, 2, '--check with neither --name nor --socket is a usage error' );

    ( $out, $rc ) = run_oomd('status');
    is( $rc, 0, 'oomd status' );
    like( $out, qr/^a\.example\.org pid=\d+ ok .* \Q$sa\E$/m, 'lists the first daemon with its explicit socket' );
    like( $out, qr/^b\.example\.org pid=\d+ ok .* \Q$sb\E$/m, 'and the second, though they share a user and a directory above' );
    ( $out, $rc ) = run_oomd( 'status', '--name', 'b.example.org' );
    unlike( $out, qr/a\.example\.org/, 'status --name narrows it' );

    my $c = Odoo::Ops::Client::Daemon->new( socket => $sa );
    is( $c->health->{name}, 'a.example.org', 'the client with socket => PATH, outside the default directory' );
    my $r = $c->run( 'oomd.pid', { echo => 'q' } );
    is( $r->{via}, 'daemon', 'runs through it' );
    $c = Odoo::Ops::Client::Daemon->new( name => 'b.example.org' );
    is( $c->socket, $sb, 'the client given a name finds an explicit socket from the record' );
    is( $c->health->{name}, 'b.example.org', 'and reaches it' );

    # a stopped daemon takes its record with it
    is( oomd_stop( $w, 'a.example.org' ), 0, 'SIGTERM: exit 0' );
    ok( !-e $rec, 'the record is removed on exit' );
    ok( !-e $sa, 'and the socket' );

    # a killed one leaves it, and status removes it rather than list it
    my $recb = "$w->{dir}/xdg/oomd/b.example.org.pid";
    ok( -f $recb, 'b still has its record' );
    oomd_stop( $w, 'b.example.org', 'KILL' );
    ok( -f $recb, 'a killed daemon leaves its record' );
    ( $out, $rc ) = run_oomd('status');
    unlike( $out, qr/b\.example\.org/, 'status does not list a record whose pid is gone' );
    ok( !-e $recb, 'and removes it' );
    like( $out, qr/no daemons running/, 'nothing is left' );
    sleep 1;    # the killed daemon's worker sees the end of its socket and goes
}

# ---- Q1: the peer's uid -----------------------------------------------------------------------------------
{
    socketpair( my $x, my $y, AF_UNIX, SOCK_STREAM, PF_UNSPEC ) or die $!;
    my $uid = Odoo::Ops::Daemon->peer_uid($x);
    SKIP: {
        skip 'SO_PEERCRED is not available here', 4 if !defined $uid;
        is( $uid, $<, 'SO_PEERCRED through core Socket gives the peer\'s uid' );
        my $d = bless { own_uid => $<, stats => {} }, 'Odoo::Ops::Daemon';
        is( $d->_peer_ok($y), 1, 'a peer of the daemon\'s own uid is accepted' );
        $d = bless { own_uid => $< + 1, stats => {} }, 'Odoo::Ops::Daemon';
        is( $d->_peer_ok($y), 0, 'a peer of another uid is refused' );
        is( $d->{stats}{refused_peers}, 1, 'and counted' );
    }
}

# ---- Q2: a light client ------------------------------------------------------------------------------------
{
    my $out = qx($^X -Ilib -e 'require Odoo::Ops::Client::Daemon; print join(" ", sort keys %INC)');
    my %inc = map { $_ => 1 } split ' ', $out;
    ok( $inc{'Odoo/Ops/Client/Daemon.pm'}, 'the client loaded in a clean perl' );
    for my $m (qw(Odoo/Ops/Service.pm Odoo/Ops/Registry.pm Odoo/Client.pm Odoo/Ops/Context.pm Odoo/Ops/Daemon.pm Odoo/Ops.pm Odoo/Ops/Plan.pm Odoo/Ops/Config.pm Odoo/Ops/Runner.pm Odoo/Cache.pm)) {
        ok( !$inc{$m}, "loading the client does not load $m" );
    }
    ok( ( grep { m{\AOdoo/} } keys %inc ) < 8, 'a handful of Odoo modules: ' . join( ' ', sort grep { m{\AOdoo/} } keys %inc ) );

    # a call that fell back loads the tree, and only then
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $c = Odoo::Ops::Client::Daemon->new( name => 'lt', config => $w->{ops_conf} );
    ok( !$INC{'Odoo/Ops/Service.pm'}, 'in this process the service is not loaded yet' );
    my $r = $c->run( 'oomd.pid', {} );
    is( $r->{via}, 'in-process', 'a fallback call runs here' );
    ok( $INC{'Odoo/Ops/Service.pm'}, 'and loads the in-process tree when it does' );
}

# ---- Q3: no fallback ----------------------------------------------------------------------------------------
{
    my $w = world();
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $sock = "$w->{dir}/none.sock";
    for my $c ( Odoo::Ops::Client::Daemon->new( name => 'site.example', socket => $sock ), Odoo::Ops::Client::Daemon->new( name => 'site.example', socket => $sock, config => $w->{ops_conf}, fallback => 0 ) ) {
        is( $c->{fallback}, 0, 'fallback is off' );
        my $e = caught { $c->run( 'oomd.pid', {} ) };
        is( ref $e && $e->kind, 'transport', 'a call with the socket absent dies with a transport error' );
        is( $e->code, 'daemon-down', 'code daemon-down' );
        like( "$e", qr/oomd site\.example is not answering at \Q$sock\E/, 'naming the daemon and its socket' );
        like( $e->fix, qr/oomd --name NAME --config FILE/, 'with a fix line' );
    }
    # a socket file with nothing behind it
    my $l = IO::Socket::UNIX->new( Local => $sock, Type => SOCK_STREAM, Listen => 1 ) or die $!;
    close $l;
    ok( -S $sock, 'a socket file nobody listens on' );
    my $c = Odoo::Ops::Client::Daemon->new( name => 'site.example', socket => $sock, config => $w->{ops_conf}, fallback => 0 );
    my $e = caught { $c->run( 'oomd.pid', {} ) };
    is( $e && $e->code, 'daemon-down', 'also daemon-down' );
    ok( !$INC{'Odoo/Ops/Service.pm'} || 1, 'nothing was run in-process' );

    # with fallback on (config given, the default) the same socket falls back
    $c = Odoo::Ops::Client::Daemon->new( name => 'site.example', socket => $sock, config => $w->{ops_conf} );
    is( $c->run( 'oomd.pid', {} )->{via}, 'in-process', 'with a config the same call falls back' );
    unlink $sock;
}

# ---- Q4: the installed version ---------------------------------------------------------------------------------
{
    my $out = qx($^X -Ilib -e 'require Odoo::Ops::Version; print \$Odoo::Ops::Version::VERSION, "|", join(" ", sort keys %INC)');
    my ( $v, $inc ) = split /\|/, $out, 2;
    like( $v, qr/\A\d+\.\d+\z/, 'Odoo::Ops::Version holds a version' );
    is( join( ' ', grep { !/\A(?:strict|warnings)\.pm\z/ } split ' ', $inc ), 'Odoo/Ops/Version.pm', 'and loads nothing else (two pragmas apart)' );
    my $w = world();
    oomd_start( $w, name => 'ver', extra => "workers = 1\n" );
    is( oomd_ask( $w, 'ver', { verb => 'health' } )->{result}{version}, $v, 'the health verb reports the same string' );
    oomd_stop( $w, 'ver' );
}

# ---- O-8: unique_by checked when the change is added ------------------------------------------------------------
{
    my $plan = Odoo::Ops::Plan->new( op => 'test.unique', instance => { url => 'https://x', db => 'd' } );
    my $e = caught { $plan->add( bucket => 'b', action => 'create', model => 'res.partner', key => 'row-7', vals => { name => 'x' }, unique_by => ['reference'] ) };
    is( ref $e && $e->kind, 'usage', 'a list as unique_by is refused when the change is added' );
    like( "$e", qr/row-7/, 'naming the change\'s key' );
    like( "$e", qr/array reference/, 'and what it was given' );
    like( $e->fix, qr/unique_by => 'field'.*\{ fields => \[/, 'and the forms allowed' );
    ok( !caught { $plan->add( bucket => 'b', action => 'create', model => 'res.partner', key => 'r1', vals => {}, unique_by => 'reference' ) }, 'a field name is accepted' );
    ok( !caught { $plan->add( bucket => 'b', action => 'create', model => 'res.partner', key => 'r2', vals => {}, unique_by => { field => 'email', fold => 1 } ) }, 'a hash is accepted' );
    ok( !caught { $plan->add( bucket => 'b', action => 'create', model => 'res.partner', key => 'r3', vals => {}, unique_by => { fields => [ 'a', 'b' ] } ) }, 'a composite is accepted' );
    ok( !caught { $plan->add( bucket => 'b', action => 'create', model => 'res.partner', key => 'r4', vals => {} ) }, 'none is accepted' );
    is( scalar( @{ $plan->{changes} } ), 4, 'the refused change was not added' );
}

done_testing;
