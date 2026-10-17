#!/usr/bin/perl
# What one read costs a web page: a new oom-ops process each time, and a request to a resident oomd. The lab's
# timing-warm.pl and timing-auth.pl asked the same of the library; this asks it of the daemon. It starts its own
# daemon (a private runtime directory, its own cache, its own runs directory) over the instance the config names,
# reads one record, and stops the daemon. Reads from the test instance the config names; no other network.
#
#   perf-oomd.pl KEYCONF [SESSIONCONF]
#
# KEYCONF is an ops config with an API key; SESSIONCONF (optional) a password-credential config of the same
# instance, whose web session is then the credential of the daemon's requests. The read is core.get of
# res.partner 1, planned with --check (no run folder), as a page would ask. Numbers are milliseconds.
use strict;
use warnings;
use feature qw(signatures);
no warnings "experimental::signatures";
use FindBin ();
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../t/lib";
use File::Temp qw(tempdir);
use Time::HiRes qw(time);

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Client::Daemon;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop);

my ( $keyconf, $sessconf ) = @ARGV;
die "usage: perf-oomd.pl KEYCONF [SESSIONCONF]\n" if !defined $keyconf;
my @set = ( '--set', 'model=res.partner', '--set', 'id=1', '--set', 'fields=name,email' );
my %params = ( model => 'res.partner', id => 1, fields => 'name,email' );
my $oomops = "$FindBin::RealBin/../bin/oom-ops";

sub median { my @s = sort { $a <=> $b } @_; return $s[ int( @s / 2 ) ] }
sub ms { sprintf '%5.0f', $_[0] * 1000 }
# a child whose output is not wanted
sub quiet (@cmd) {
    my $pid = fork // die "fork: $!";
    if ( !$pid ) { open STDOUT, '>', '/dev/null'; open STDERR, '>', '/dev/null'; exec @cmd or exit 127 }
    waitpid $pid, 0;
    return $? == 0;
}
sub timed ($code) { my $t = time; $code->(); return time - $t }

# a fresh oom-ops process each time; $cache is its cache directory ('' for none: cache = 0 in a copy of the config)
sub cli ( $conf, $cache, @extra ) {
    local $ENV{XDG_CACHE_HOME} = $cache;
    return timed( sub { quiet( $^X, $oomops, @extra, 'run', 'core.get', '--conf', $conf, '--check', '--quiet', @set, '--json' ) or die "oom-ops failed ($?)\n" } );
}

sub row ( $label, @t ) { printf "  %-58s %s ms\n", $label, join ' ', map { ms($_) } @t }

my $kc = ( Odoo::Ops::Config->load($keyconf)->get('credential') // 'file' ) eq 'password' ? 'login+password' : 'API key';
my $w = oomd_live_world($keyconf);
my $name = 'perf';
printf "instance: %s   (%s)\n\n", Odoo::Ops::Config->load($keyconf)->get('db'), scalar localtime;

# ---- a new process each call (what a page pays today) -------------------------------------------------------------
print "a new oom-ops process for each read:\n";
my $c1 = tempdir( CLEANUP => 1 );
my @cold = map { cli( $keyconf, tempdir( DIR => $c1 ) ) } 1 .. 3;
row( "$kc, nothing remembered (empty cache each time)", @cold );
my $kept = tempdir( CLEANUP => 1 );
cli( $keyconf, $kept );
my @kept = map { cli( $keyconf, $kept ) } 1 .. 5;
row( "$kc, uid/version/fields remembered (the cache from before)", @kept );
my @sess_cli;
if ( defined $sessconf ) {
    @sess_cli = map { cli( $sessconf, tempdir( DIR => $c1 ) ) } 1 .. 3;
    row( 'password credential: the process signs in for a session each time', @sess_cli );
}

# ---- through oomd -------------------------------------------------------------------------------------------------------
print "\nthrough a resident oomd (library client, one request each):\n";
oomd_start( $w, name => $name, extra => "workers = 1\n" );
my $sock = $w->{socket}{$name} or die "no daemon\n";
my $client = Odoo::Ops::Client::Daemon->new( socket => $sock );
my $ask = sub ( %o ) { $client->check( 'core.get', {%params}, %o ) };
my $first = timed( sub { $ask->() } );
my @warm = map { timed( sub { $ask->() } ) } 1 .. 20;
row( "$kc: the first request (an empty cache, nothing loaded yet)", $first );
row( "$kc: the next 20 requests, min / median / max", ( sort { $a <=> $b } @warm )[ 0, 10, 19 ] );
{
    local $ENV{XDG_RUNTIME_DIR} = $w->{env}{XDG_RUNTIME_DIR};
    my @viacli = map { timed( sub { quiet( $^X, $oomops, '--daemon', $name, 'run', 'core.get', '--conf', $w->{ops_conf}, '--check', '--quiet', @set, '--json' ) or die "oom-ops --daemon failed\n" } ) } 1 .. 5;
    row( "$kc: oom-ops --daemon (a new CLI process asking the daemon)", @viacli );
}
my ( $sfirst, @swarm );
if ( defined $sessconf ) {
    my $scfg = Odoo::Ops::Config->load($sessconf);
    my $opened = time;
    my $sctx = Odoo::Ops::Context->new( config => $scfg );
    my $sid = $sctx->session_transport->session_id;
    printf "  (a person signs in once, outside the daemon: %s ms)\n", ms( time - $opened );
    my $sask = sub { $client->check( 'core.get', {%params}, credential => { session => $sid } ) };
    $sfirst = timed( sub { $sask->() } );
    @swarm = map { timed( sub { $sask->() } ) } 1 .. 20;
    row( "person's session: the first request", $sfirst );
    row( "person's session: the next 20 requests, min / median / max", ( sort { $a <=> $b } @swarm )[ 0, 10, 19 ] );
    $sctx->session_transport->destroy if $sctx->session_transport->can('destroy');
}
oomd_stop( $w, $name );

print "\nsummary (median of the repeats):\n";
printf "  %-62s %s ms\n", "new process, $kc, nothing remembered", ms( median(@cold) );
printf "  %-62s %s ms\n", "new process, $kc, remembered", ms( median(@kept) );
printf "  %-62s %s ms\n", 'new process, person signs in', ms( median(@sess_cli) ) if @sess_cli;
printf "  %-62s %s ms\n", "oomd, $kc, first request", ms($first);
printf "  %-62s %s ms\n", "oomd, $kc, warm", ms( median(@warm) );
printf "  %-62s %s ms\n", "oomd, person's session, first request", ms($sfirst) if defined $sfirst;
printf "  %-62s %s ms\n", "oomd, person's session, warm", ms( median(@swarm) ) if @swarm;
