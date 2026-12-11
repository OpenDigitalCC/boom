use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();
use Time::HiRes ();
use File::Path qw(make_path);
use lib 't/lib';

# oomd live (docs/specs/oomd-1.md) on a disposable Odoo (16, 18, 19, oomhr18): a read, and a plan, approval, apply and
# revert, through a daemon under the stamp od1-1018; the same read through oom-ops --daemon and in-process; a person's
# session id as the credential; two daemons on the instance at once, where the stale-plan check arbitrates; the log
# and the cache hold no key, session id or value. The stamp's records are removed at the end. FACT lines are what the
# run saw. Nothing without the stamp is touched.
#
# Gated like t/65: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_OOMD=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_OOMD=1 to run the live oomd test' if ( $ENV{ODOO_OOM_LIVE_OOMD} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Client::Daemon;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop oomd_ask slurp spew);

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;

my $JSON = JSON::PP->new->canonical;
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub rows ($res) { $res->{result}{report}{rows} }

# the test's own calls, through the guard like everything else
my $C = Odoo::Ops::Context->new( config => $cfg );
my $odoo = $C->client;
sub rpc ( $model, $method, $args, $kw = {} ) { $C->guard->with_scope( { $model => [$method] }, 'live-test', sub { $odoo->execute_kw( $model, $method, $args, $kw ) } ) }
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'od1-1018-' . substr( time, -6 );
END {
    local $@;
    return if !$C;
    my $ids = eval { rpc( 'res.partner', 'search', [ [ [ 'name', 'like', 'od1-1018-' ] ] ], { context => { active_test => JSON::PP::false } } ) };
    eval { rpc( 'res.partner', 'unlink', [$ids] ) } if $ids && @$ids;
    diag "LEFT: could not remove the od1-1018 partners: $@" if $@;
}
sub stamped_count () { scalar @{ rpc( 'res.partner', 'search', [ [ [ 'name', 'like', $stamp ] ] ], { context => { active_test => JSON::PP::false } } ) } }

my $w = oomd_live_world($conf_path);
my $pid = oomd_start( $w, name => 'live', extra => "workers = 2\n" );
like( $w->{ready}{live}, qr/\Aoomd live ready /, 'the daemon is up' ) or BAIL_OUT('no daemon');
my $h = oomd_ask( $w, 'live', { verb => 'health' } )->{result};
is( $h->{instance}{db}, $cfg->get('db'), 'it serves the config\'s database' );

# ---- a read: the daemon, the library and oom-ops --daemon give the same rows -------------------------------------
my $read = sub { oomd_ask( $w, 'live', { op => 'core.get', params => { model => 'res.partner', id => 1, fields => 'name,email,is_company' } } ) };
my $r = $read->();
ok( $r->{ok}, 'a read through the daemon' ) or diag $JSON->encode($r);
my $viaop = Odoo::Ops::Registry->new->class_for('core.get')->new( ctx => Odoo::Ops::Context->new( config => $cfg ), params => { model => 'res.partner', id => 1, fields => 'name,email,is_company' } )->run;
is_deeply( rows($r), $viaop->{rows}, 'the rows are the rows the library reads in-process' );
is_deeply( $r->{result}{report}{fields}, $viaop->{fields}, 'and the descriptors' );
{
    local %ENV = ( %ENV, %{ $w->{env} } );
    my $a = qx($^X bin/oom-ops --daemon live run core.get --conf $w->{ops_conf} --set model=res.partner --set id=1 --set fields=name,email,is_company --json 2>&1);
    my $b = qx($^X bin/oom-ops run core.get --conf $w->{ops_conf} --set model=res.partner --set id=1 --set fields=name,email,is_company --json 2>&1);
    is( $a, $b, 'oom-ops --daemon prints what oom-ops prints in-process' );
}

# ---- plan, approve, apply, revert through the daemon ------------------------------------------------------------
my $make = oomd_ask( $w, 'live', { op => 'core.make', actor => 'od1-test', params => { model => 'res.partner', 'set.name' => "$stamp one", 'set.email' => "$stamp\@example.invalid" } } );
ok( $make->{ok}, 'core.make planned through the daemon' ) or diag $JSON->encode($make);
is( $make->{result}{kind}, 'plan', 'a plan' );
my $path = $make->{result}{path};
is( stamped_count(), 0, 'planning wrote nothing' );
my $bad = oomd_ask( $w, 'live', { phase => 'apply', plan => $path } );
is( $bad->{error}{code}, 'unapproved', 'apply before approval is refused/unapproved' );
my $ap = oomd_ask( $w, 'live', { phase => 'approve', plan => $path, note => 'od1', actor => 'od1-test' } );
ok( $ap->{ok}, 'approved' ) or diag $JSON->encode($ap);
is( $ap->{result}{record}{approval}{by}, 'od1-test', 'by the request\'s actor' );
my $do = oomd_ask( $w, 'live', { phase => 'apply', plan => $path } );
ok( $do->{ok}, 'applied' ) or diag $JSON->encode($do);
my $res = $do->{result}{result};
is( $res->{counts}{done}, 1, 'one change done' );
is( $res->{verified}, 1, 'and read back' );
my ($new_id) = @{ $res->{created}{'res.partner'} // [] };
ok( $new_id, "named: res.partner $new_id" );
is( stamped_count(), 1, 'the record is in Odoo' );
my $g = oomd_ask( $w, 'live', { op => 'core.get', params => { model => 'res.partner', id => $new_id, fields => 'name,email' } } );
is( rows($g)->[0]{name}, "$stamp one", 'read back through the daemon' );

# the revert plans the inbound-reference walk, one search_read per stored field that points at res.partner (96 on an HR instance):
# 120 s, not the helper's 30, so a slow Odoo does not end it (docs/notes/ctr1-differences-2026-12-11.md)
my $rv = oomd_ask( $w, 'live', { phase => 'revert', journal => $res->{journal} }, timeout => 120 );
ok( $rv->{ok}, 'the revert is planned' ) or diag $JSON->encode($rv);
oomd_ask( $w, 'live', { phase => 'approve', plan => $rv->{result}{path} } );
my $rd = oomd_ask( $w, 'live', { phase => 'apply', plan => $rv->{result}{path} } );
is( $rd->{result}{result}{counts}{done}, 1, 'the revert is applied' ) or diag $JSON->encode($rd);
is( stamped_count(), 0, 'and the record is gone' );

# ---- a person's session ------------------------------------------------------------------------------------------
my $sess_conf = $ENV{ODOO_OOM_LIVE_REPORT_CONF} // '';
SKIP: {
    skip 'no session-capable (password) config for this instance', 4 if !-r $sess_conf;
    my $scfg = Odoo::Ops::Config->load($sess_conf);
    my $sctx = Odoo::Ops::Context->new( config => $scfg );
    my $st   = $sctx->session_transport;
    my $sid  = $st ? $st->session_id : undef;
    skip 'the session config opened no session', 4 if !$sid;
    my $who = oomd_ask( $w, 'live', { op => 'core.whoami', credential => { session => $sid } } );
    ok( $who->{ok}, 'a request with a session id as its credential is answered' ) or diag $JSON->encode($who);
    is( $who->{result}{report}{login}, $scfg->get('login'), 'as the person whose session it is' ) or diag $JSON->encode($who);
    my $get = oomd_ask( $w, 'live', { op => 'core.get', credential => { session => $sid }, params => { model => 'res.partner', id => 1, fields => 'name' } } );
    ok( $get->{ok}, 'and a read as that person' ) or diag $JSON->encode($get);
    my $log = slurp("$w->{dir}/xdg/oomd/live.log");
    my $all = join '', map { slurp($_) // '' } glob("$w->{dir}/xdg/oomd/live.*"), glob("$w->{dir}/runs/*/*"), glob("$w->{dir}/cache/oomd/live/*");
    unlike( $all, qr/\Q$sid\E/, 'the session id is in no file the daemon wrote (log, runs, cache)' );
    $st->destroy if $st->can('destroy');
}

# ---- two daemons on the instance, the stale-plan check arbitrating ---------------------------------------------------
{
    my $w2 = oomd_live_world($conf_path);
    oomd_start( $w2, name => 'liveb', extra => "workers = 1\n" );
    like( $w2->{ready}{liveb}, qr/\Aoomd liveb ready /, 'a second daemon, another name, on the same instance' );
    my $mk = oomd_ask( $w, 'live', { op => 'core.make', params => { model => 'res.partner', 'set.name' => "$stamp two" } } );
    oomd_ask( $w, 'live', { phase => 'approve', plan => $mk->{result}{path} } );
    my $mr = oomd_ask( $w, 'live', { phase => 'apply', plan => $mk->{result}{path} } );
    my ($id2) = @{ $mr->{result}{result}{created}{'res.partner'} // [] };
    ok( $id2, 'daemon A made a record' ) or diag $JSON->encode($mr);
    my $seen = oomd_ask( $w2, 'liveb', { op => 'core.get', params => { model => 'res.partner', id => $id2, fields => 'name' } } );
    is( rows($seen)->[0]{name}, "$stamp two", 'daemon B reads what A made' );
    my $pa = oomd_ask( $w,  'live',  { op => 'core.set', params => { model => 'res.partner', id => $id2, 'set.name' => "$stamp from-A" } } );
    my $pb = oomd_ask( $w2, 'liveb', { op => 'core.set', params => { model => 'res.partner', id => $id2, 'set.name' => "$stamp from-B" } } );
    ok( $pa->{ok} && $pb->{ok}, 'both plan a different name for it' ) or diag $JSON->encode( [ $pa, $pb ] );
    oomd_ask( $w2, 'liveb', { phase => 'approve', plan => $pb->{result}{path} } );
    my $db = oomd_ask( $w2, 'liveb', { phase => 'apply', plan => $pb->{result}{path} } );
    is( $db->{result}{result}{counts}{done}, 1, 'B applies first' ) or diag $JSON->encode($db);
    oomd_ask( $w, 'live', { phase => 'approve', plan => $pa->{result}{path} } );
    my $da = oomd_ask( $w, 'live', { phase => 'apply', plan => $pa->{result}{path} } );
    is( $da->{error}{code}, 'stale', 'A\'s apply is refused as stale: no lock between daemons, the plan check arbitrates' ) or diag $JSON->encode($da);
    like( $da->{error}{message} // '', qr/name: /, 'naming the field' );
    my $now = oomd_ask( $w, 'live', { op => 'core.get', params => { model => 'res.partner', id => $id2, fields => 'name' } } );
    is( rows($now)->[0]{name}, "$stamp from-B", 'what stands is what B wrote' );
    my $hs = qx($^X bin/oomd status 2>&1);
    {
        local %ENV = ( %ENV, %{ $w->{env} } );
        like( qx($^X bin/oomd status 2>&1), qr/^live pid=$pid ok /m, 'oomd status lists daemon A' );
    }
    oomd_stop( $w2, 'liveb' );
}

# ---- an explicit socket, a daemon named for a site (docs/specs/oomd-2.md) -------------------------------------------
{
    my $w3 = oomd_live_world($conf_path);
    my $sdir = "$w3->{dir}/site/lazysite";
    make_path($sdir);
    chmod 0700, $sdir;
    my $sock = "$sdir/oomd.sock";
    oomd_start( $w3, name => 'site.example.org', extra => "workers = 1\nsocket = $sock\n" );
    is( $w3->{socket}{'site.example.org'}, $sock, 'a daemon with a socket of its own in the site\'s directory' ) or BAIL_OUT('no daemon');
    local %ENV = ( %ENV, %{ $w3->{env} } );
    my $out = qx($^X bin/oomd --check --socket $sock 2>&1);
    is( $? >> 8, 0, 'oomd --check --socket PATH answers' );
    like( qx($^X bin/oomd status 2>&1), qr/^site\.example\.org pid=\d+ ok .* \Q$sock\E$/m, 'oomd status lists it with that socket' );
    my $c = Odoo::Ops::Client::Daemon->new( socket => $sock );
    my $res = $c->run( 'core.get', { model => 'res.partner', id => 1, fields => 'name,email,is_company' } );
    is( $res->{via}, 'daemon', 'the client with socket => PATH reads through it' );
    is_deeply( $res->{report}{rows}, $viaop->{rows}, 'and the rows are the library\'s' );
    my $t0 = Time::HiRes::time();
    $c->run( 'core.get', { model => 'res.partner', id => 1, fields => 'name' } );
    fact( 'explicit socket, warm read ms', sprintf( '%.0f', ( Time::HiRes::time() - $t0 ) * 1000 ) );
    is( $c->health->{version}, do { require Odoo::Ops::Version; $Odoo::Ops::Version::VERSION }, 'health reports the installed version string' );
    is( oomd_stop( $w3, 'site.example.org' ), 0, 'SIGTERM: exit 0' );
    ok( !-e $sock && !-e "$w3->{dir}/xdg/oomd/site.example.org.pid", 'the socket and the record are gone' );
    my $e = eval { $c->run( 'core.get', { model => 'res.partner', id => 1 } ); undef } // $@;
    is( ref $e && $e->code, 'daemon-down', 'a client without fallback is refused with daemon-down once it has stopped' );
}

# ---- the log and the cache ----------------------------------------------------------------------------------------------
{
    my $log = slurp("$w->{dir}/xdg/oomd/live.log");
    my @odd = grep { !/^\d{4}-\d\d-\d\dT[\d:]+Z (?:start name=live pid=\d+ workers=2 version=\S+|req=[\w.:\/@=-]+ op=[\w.:\/@=-]+ outcome=[\w\/.-]+ ms=\d+|stopping|stopped served=\d+)$/ } split /\n/, $log;
    is_deeply( \@odd, [], 'every line of the log is a request id, an operation, an outcome and milliseconds' ) or diag join "\n", @odd;
    my $key = defined $cfg->get('api_key_file') ? ( slurp( $cfg->get('api_key_file') ) // '' ) : '';
    $key =~ s/\s+//g;
    if ( length $key ) {
        my $all = join '', map { slurp($_) // '' } glob("$w->{dir}/xdg/oomd/live.*"), glob("$w->{dir}/cache/oomd/live/*"), glob("$w->{dir}/runs/*/*");
        unlike( $all, qr/\Q$key\E/, 'the API key is in no file the daemon wrote' );
    }
    my @modes = map { sprintf '%04o', ( stat $_ )[2] & 0777 } glob("$w->{dir}/cache/oomd/live/*.json");
    is_deeply( [ grep { $_ ne '0600' } @modes ], [], 'the cache files are 0600' );
}

is( oomd_stop( $w, 'live' ), 0, 'SIGTERM stops it with exit 0' );
fact( 'series', $series );
is( stamped_count(), 1, 'one stamped record (daemon A\'s second) is left for the END cleanup' );
done_testing;
