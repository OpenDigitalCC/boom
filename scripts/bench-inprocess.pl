#!/usr/bin/perl
# What one in-process call costs, stage by stage: N fresh perl processes, each making one operation call through
# Odoo::Ops::Service in the "inproc" mode (what an embedding program that has no daemon runs), timed per stage and per
# RPC. The instrument of docs/specs/perf-50.md. No network beyond the Odoo the config names (a login with
# --session-login opens one web session for the run and ends it); nothing is written to Odoo, and no key, password or
# session id is printed.
#
#   bench-inprocess.pl --conf OPS.conf --op core.read --set model=hr.job --set fields=name [options]
#
# --conf FILE            an OOM ops config (url, db, login, api_key_file, ssl_ca_file ...)
# --op NAME              the operation (default core.read)
# --set K=V              a parameter of the operation (repeatable)
# --runs N               fresh processes measured (default 8)
# --warmups N            fresh processes run first and left out, to fill the cache directory (default 1; 0 with --cold)
# --cold                 an empty cache directory for every run (nothing remembered)
# --no-cache-dir         the cache directory is a path that cannot be made: nothing can be kept, even by the registry
# --cache-dir DIR        the cache directory (default: a new one under the system's temporary directory, removed at the end)
# --session-login L      call as a person: open a web session as L (password in --session-password-file) and hand its id
#                        to each process, as a caller that holds the session id does
# --session-password-file F
# --identity             with --session-login: also hand the identity the login answered, as a caller that kept it does
# --namespaces A,B       extra operation namespaces (as the config's namespaces key)
# --phase check|run      check (default: no run folder) or run
# --registry-only        time only the registry of this configuration, N times, and print the stage
# --lib DIR             use another lib tree (a copy of an earlier release or commit) for the processes measured
# --json                 print the result as JSON
use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use FindBin ();
BEGIN { unshift @INC, $ENV{OOM_BENCH_LIB} // "$FindBin::RealBin/../lib" }
use Time::HiRes ();
use Getopt::Long qw(GetOptions);
use File::Temp qw(tempdir);
use File::Path qw(remove_tree);
use JSON::PP ();

# a caller that kept who the session is hands it over; the daemon does so from its memory
BEGIN {
    package Bench::Service;
    our @ISA = ('Odoo::Ops::Service');
    sub new ($class, %a) { my $id = delete $a{identity}; my $s = Odoo::Ops::Service::new( $class, %a ); $s->{bench_identity} = $id; return $s }
    sub _remembered_identity ($self, $digest) { return $self->{bench_identity} ? ( session_identity => { %{ $self->{bench_identity} } } ) : () }
}

my %o = ( op => 'core.read', runs => 8, set => [], phase => 'check' );
GetOptions( \%o, 'conf=s', 'op=s', 'set=s@', 'runs=i', 'warmups=i', 'cold', 'no-cache-dir', 'cache-dir=s', 'session-login=s',
    'session-password-file=s', 'identity', 'namespaces=s', 'phase=s', 'registry-only', 'json', 'child', 'lib=s' )
    or die "usage: see the head of $0\n";
die "--conf is required\n" if !defined $o{conf};
die "--phase is check or run\n" if $o{phase} !~ /\A(?:check|run)\z/;
$o{warmups} //= $o{cold} ? 0 : 1;

sub median (@v) { my @s = sort { $a <=> $b } @v; return undef if !@s; return @s % 2 ? $s[ $#s / 2 ] : ( $s[ @s / 2 - 1 ] + $s[ @s / 2 ] ) / 2 }
sub now () { Time::HiRes::time() }

# ======================================================================================================================
# a child: one call, timed
# ======================================================================================================================
if ( $o{child} ) {
    my $t_start = now();
    my %stage;
    my @rpc;
    my $lap = sub ( $name, $code ) { my $t = now(); my @r = $code->(); $stage{$name} += now() - $t; return wantarray ? @r : $r[0] };

    $lap->( load => sub {
        require Odoo::Ops::Config;
        require Odoo::Ops::Context;
        require Odoo::Ops::Service;
        require Odoo::Ops::Registry;
        require Odoo::Client;
        require Odoo::Error;
        1;
    } );

    # every RPC, by what it asks: the model and method of an execute_kw, else the service and method
    {
        no warnings 'redefine';
        my $orig = \&Odoo::Client::_call;
        *Odoo::Client::_call = sub ( $self, $service, $method, @args ) {
            my $what = $service eq 'object' && $method eq 'execute_kw' ? "$args[3].$args[4]" : "$service.$method";
            my $t = now();
            my @r = wantarray ? eval { $orig->( $self, $service, $method, @args ) } : scalar eval { $orig->( $self, $service, $method, @args ) };
            my $err = $@;
            push @rpc, [ $what, now() - $t ];
            die $err if $err;
            return wantarray ? @r : $r[0];
        };
        # the requests that really left the process (an identity handed over makes common.authenticate local)
        require HTTP::Tiny;
        my $http = \&HTTP::Tiny::request;
        *HTTP::Tiny::request = sub { $stage{http_n}++; return $http->(@_) };
        my $ctx_new = \&Odoo::Ops::Context::new;
        *Odoo::Ops::Context::new = sub { my $t = now(); my @r = $ctx_new->(@_); $stage{client} += now() - $t; return wantarray ? @r : $r[0] };
    }

    my $config = $lap->( config => sub { Odoo::Ops::Config->load( $o{conf} ) } );
    $config->{namespaces} = $o{namespaces} if defined $o{namespaces};

    $lap->( registry => sub {
        Odoo::Ops::Registry->use_config($config);
        Odoo::Ops::Registry->new->class_for( $o{op} ) if !$o{'registry-only'};
        Odoo::Ops::Registry->new->names if $o{'registry-only'};
        1;
    } );

    my $result = { ok => 1 };
    if ( !$o{'registry-only'} ) {
        my %params = map { my ( $k, $v ) = split /=/, $_, 2; ( $k => $v ) } @{ $o{set} };
        my $sid = $ENV{OOM_BENCH_SID};
        my $req = { op => $o{op}, params => \%params, phase => $o{phase}, credential => ( defined $sid ? { session => $sid } : { label => 'conn' } ) };
        my $svc = Bench::Service->new( config => $config, mode => 'inproc', ( defined $ENV{OOM_BENCH_IDENTITY} ? ( identity => JSON::PP->new->decode( $ENV{OOM_BENCH_IDENTITY} ) ) : () ) );
        my $ok  = eval { $svc->execute($req); 1 };
        if ( !$ok ) {
            my $e = $@;
            $result = { ok => 0, error => ref $e && $e->can('message') ? ( $e->kind . ': ' . $e->message ) : "$e" };
            $result->{error} =~ s/\s+/ /g;
        }
    }
    my $total = now() - $t_start;
    my $rpc_total = 0;
    $rpc_total += $_->[1] for @rpc;
    # the context is built inside the call, and the RPCs happen inside the operation: the rest is the operation's own work
    my %out = (
        %$result, total => $total, load => $stage{load} // 0, config => $stage{config} // 0, registry => $stage{registry} // 0,
        client => $stage{client} // 0, http => $stage{http_n} // 0, rpc_total => $rpc_total, rpc => \@rpc,
    );
    $out{other} = $total - $out{load} - $out{config} - $out{registry} - $out{client} - $rpc_total;
    print JSON::PP->new->canonical->encode( \%out ), "\n";
    exit 0;
}

# ======================================================================================================================
# the parent: N children
# ======================================================================================================================
my $tmp_cache = $o{'cache-dir'} // tempdir( 'oom-bench-XXXXXX', TMPDIR => 1, CLEANUP => 0 );
my $own_cache = !defined $o{'cache-dir'};
my ( $sess, %env );
if ( defined $o{'session-login'} && !$o{'registry-only'} ) {
    require Odoo::Ops::Config;
    require Odoo::Transport::Session;
    my $cfg = Odoo::Ops::Config->load( $o{conf} );
    my $pwf = $o{'session-password-file'} // die "--session-login needs --session-password-file\n";
    open my $fh, '<', $pwf or die "cannot read the password file: $!\n";
    my $pw = <$fh>;
    close $fh;
    chomp $pw;
    $sess = Odoo::Transport::Session->new( url => $cfg->get('url'), ( $cfg->get('ssl_ca_file') ? ( ssl_ca_file => $cfg->get('ssl_ca_file') ) : () ) );
    my $id = $sess->authenticate( $cfg->get('db'), $o{'session-login'}, $pw );
    undef $pw;
    die "the session did not open\n" if !$sess->session_id;
    $env{OOM_BENCH_SID} = $sess->session_id;
    if ( $o{identity} ) {
        my %kept = map { $_ => $id->{$_} } grep { $_ ne 'raw' } keys %$id;
        $env{OOM_BENCH_IDENTITY} = JSON::PP->new->canonical->encode( \%kept );
    }
}

my @child = ( $^X, $0, '--child', '--conf', $o{conf}, '--op', $o{op}, '--phase', $o{phase},
    ( map { ( '--set', $_ ) } @{ $o{set} } ), ( defined $o{namespaces} ? ( '--namespaces', $o{namespaces} ) : () ), ( $o{'registry-only'} ? ('--registry-only') : () ) );

sub one ($cache) {
    local %ENV = ( %ENV, %env, XDG_CACHE_HOME => $cache );
    open my $ph, '-|', @child or die "cannot start a child: $!\n";
    my $line = <$ph>;
    close $ph;
    return JSON::PP->new->decode( $line // '{"ok":0,"error":"child gave no answer"}' );
}
sub cache_for ($i) {
    return '/nonexistent/oom-bench-cache' if $o{'no-cache-dir'};
    return $tmp_cache if !$o{cold};
    my $d = "$tmp_cache/run$i";
    remove_tree($d);
    mkdir $d, 0700;
    return $d;
}

$env{OOM_BENCH_LIB} = $o{lib} if defined $o{lib};
my $n = 0;
one( cache_for( $n++ ) ) for 1 .. $o{warmups};
my @runs = map { one( cache_for( $n++ ) ) } 1 .. $o{runs};
$sess->destroy if $sess;
remove_tree($tmp_cache) if $own_cache;

my @bad = grep { !$_->{ok} } @runs;
my %rep = ( op => $o{op}, runs => scalar @runs, as => defined $o{'session-login'} ? ( $o{identity} ? 'session (identity handed over)' : 'session' ) : 'connection key',
    cache => $o{'no-cache-dir'} ? 'none' : $o{cold} ? 'empty each run' : 'kept between runs', failed => scalar @bad );
if (@bad) { $rep{error} = $bad[0]{error} }
my @ok = grep { $_->{ok} } @runs;
for my $s (qw(total load config registry client rpc_total other)) { $rep{stage}{$s} = median( map { $_->{$s} } @ok ) }
# the RPCs: per label, how many and the median of each run's time for it
my ( %cnt, %tim );
for my $r (@ok) {
    my ( %c, %t );
    for ( @{ $r->{rpc} } ) { $c{ $_->[0] }++; $t{ $_->[0] } += $_->[1] }
    for my $k ( keys %c ) { push @{ $cnt{$k} }, $c{$k}; push @{ $tim{$k} }, $t{$k} }
}
$rep{http_requests} = median( map { $_->{http} } @ok );
$rep{rpc_count} = median( map { scalar @{ $_->{rpc} } } @ok );
$rep{rpc} = [ map { { call => $_, count => median( @{ $cnt{$_} } ), ms => median( @{ $tim{$_} } ) * 1000, seen_in => scalar @{ $cnt{$_} } } } sort keys %cnt ];
$rep{stage}{$_} = ( $rep{stage}{$_} // 0 ) * 1000 for keys %{ $rep{stage} // {} };

if ( $o{json} ) {
    print JSON::PP->new->canonical->pretty->encode( \%rep );
    exit( @bad ? 1 : 0 );
}
printf "%s as %s; %d fresh processes (median); cache: %s\n", $rep{op}, $rep{as}, $rep{runs}, $rep{cache};
print "FAILED $rep{failed} of $rep{runs}: $rep{error}\n" if @bad;
if (@ok) {
    printf "  %-34s %8s\n", 'stage', 'ms';
    printf "  %-34s %8.0f\n", $_->[1], $rep{stage}{ $_->[0] } for ( [ load => 'load (modules)' ], [ config => 'config' ], [ registry => 'registry' ], [ client => 'client (context, transport)' ],
        [ rpc_total => 'RPCs (all)' ], [ other => 'operation and the rest' ], [ total => 'total' ] );
    printf "  RPCs per call: %s (HTTP requests that left the process: %s)\n", $rep{rpc_count}, $rep{http_requests};
    printf "    %-44s %5s %8s\n", 'call', 'n', 'ms';
    printf "    %-44s %5s %8.0f\n", $_->{call}, $_->{count}, $_->{ms} for @{ $rep{rpc} };
}
exit( @bad ? 1 : 0 );
