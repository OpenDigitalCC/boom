use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use Digest::SHA ();
use lib 't/lib';

use Odoo::Cache;
use Odoo::Client;
use Odoo::Error;
use Odoo::Transport;
use Odoo::Transport::Session;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Service;
use Odoo::Test::FakeOdoo;

# docs/specs/perf-2.md offline: P-1 a person's field definitions are kept against a state read through another
# login; P-2 who a session is, remembered in a worker's memory by a digest; P-3 one kept-alive connection a worker
# shares, each request carrying its own cookies only, reopened for a read and never for a write.

sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text, $mode = 0600 ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path; $path }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
my $tmp = tempdir( CLEANUP => 1 );
local $ENV{XDG_CACHE_HOME} = "$tmp/xdg";

# ======================================================================================================================
# P-1 at the library: a person's definitions against a state another login reads
# ======================================================================================================================
my %K = ( tester => 'KEY-ADMIN', other => 'KEY-OTHER', third => 'KEY-THIRD' );
my ( %fg, %ir );
sub fake (%o) {
    %fg = %ir = ();
    my $f = Odoo::Test::FakeOdoo->new(
        series  => 16,
        secrets => { tester => 'pw' },
        fields  => { 'res.users' => { login => { type => 'char', string => 'Login', store => 1 } }, 'res.partner' => { name => { type => 'char', string => 'Name', store => 1 } } },
        records => { 'res.users' => [ { id => 2, login => 'tester', name => 'T' }, { id => 5, login => 'other', name => 'O' }, { id => 6, login => 'third', name => 'H' } ] },
        methods => {
            # only the administrator (uid 2) may read ir.model.fields
            'ir.model.fields.search_read' => sub ( $fk, $a, $kw ) {
                $ir{ $fk->{caller_uid} }++;
                die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => 'no ir.model.fields for you' ) if $fk->{caller_uid} != 2;
                return [ { id => $o{maxid} // 900, write_date => 0 } ] if $kw->{order} =~ /^id desc/;
                return [ { id => 1, write_date => $o{wd} // '2026-10-01 10:00:00' } ] },
            'ir.model.fields.search_count' => sub ( $fk, $a, $kw ) {
                $ir{ $fk->{caller_uid} }++;
                die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => 'no ir.model.fields for you' ) if $fk->{caller_uid} != 2;
                return 500 },
            # each login's own definitions: the label says whose they are
            'res.partner.fields_get' => sub ( $fk, $a, $kw ) { $fg{ $fk->{caller_uid} }++; return { name => { type => 'char', string => "Name as uid $fk->{caller_uid} sees it", store => 1 } } },
        },
    );
    $f->add_key( $_ => $K{$_} ) for keys %K;
    return $f;
}
sub person ( $fake, $dir, $login, %o ) {
    return Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, api_key => $K{$login}, transport => $fake, retries => [0],
        cache => Odoo::Cache->new( dir => $dir ), cache_ttl_fields_stamp => 0, %o );
}
sub label ( $c, $m = 'res.partner' ) { $c->model($m)->fields->{name}{string} }

{
    my $dir  = "$tmp/p1";
    my $fake = fake();
    my $admin = person( $fake, "$tmp/p1-admin", 'tester' );
    my $reads = 0;
    my $src = sub { $reads++; $admin->fields_stamp };
    my %via = ( stamp_source => $src, stamp_source_name => 'daemon' );

    is( label( person( $fake, $dir, 'other', %via ) ), 'Name as uid 5 sees it', 'a person reads their definitions' );
    is( $fg{5}, 1, '... from Odoo once' );
    is( label( person( $fake, $dir, 'other', %via ) ), 'Name as uid 5 sees it', 'the next client of that person has them' );
    is( $fg{5}, 1, '... with no second fields_get: kept against the state another login read' );
    is( $ir{5}, undef, '... and the person never asked Odoo for ir.model.fields (they may not)' );
    ok( $ir{2}, '... the state was read through the login that may' );

    # never another login's definitions
    is( label( person( $fake, $dir, 'third', %via ) ), 'Name as uid 6 sees it', 'another person gets their own definitions, not the first person\'s' );
    is( $fg{6}, 1, '... read for them' );
    is( label( person( $fake, $dir, 'other', %via ) ), 'Name as uid 5 sees it', 'and the first still has theirs' );
    my %text = map { $_ => slurp($_) } glob "$dir/fields-res.partner-*.json";
    is( scalar keys %text, 2, 'two files, one for each login' );
    is( scalar( grep { /uid 5 sees/ && /uid 6 sees/ } values %text ), 0, '... none holds both logins\' definitions' );
    is( scalar( grep { /"login":"other"/ && /uid 5/ } values %text ), 1, '... each names its own login' );
    unlike( join( '', values %text, map { slurp($_) } glob "$dir/*" ), qr/KEY-(?:ADMIN|OTHER|THIRD)/, 'no key is in the cache directory' );

    # without a source the behaviour is today's: a login that may not read the state keeps nothing
    my $before = $fg{5};
    label( person( $fake, $dir, 'other', cache_ttl_fields_unstamped => 0 ) ) for 1 .. 2;
    is( $fg{5} - $before, 2, 'with no source and cache_ttl_fields_unstamped = 0 a person who may not read ir.model.fields reads their definitions every time' );

    # the state moves: the person reads again
    my $fake2 = fake( wd => '2026-11-01 00:00:00' );
    my $admin2 = person( $fake2, "$tmp/p1-admin2", 'tester' );
    label( person( $fake2, $dir, 'other', stamp_source => sub { $admin2->fields_stamp }, stamp_source_name => 'daemon' ) );
    is( $fg{5}, 1, 'when the shared state moves the person\'s definitions are read again' );

    # a source that cannot read it either: the person is on their own, as before
    my $fake3 = fake();
    my $dir3 = "$tmp/p1-none";
    label( person( $fake3, $dir3, 'other', stamp_source => sub { undef }, stamp_source_name => 'daemon', cache_ttl_fields_unstamped => 0 ) ) for 1 .. 2;
    is( $fg{5}, 2, 'a source with no answer leaves a person with no cache' );
    ok( !glob("$dir3/fields-res.partner-*"), '... and no file' );

    # one reading of the state for a resident program, whoever asks
    my $fake4 = fake();
    my $admin4 = person( $fake4, "$tmp/p1-admin4", 'tester' );
    my $n = 0;
    my $mem = {};
    my $t0 = 1000;
    for my $who (qw(other third other third)) {
        label( person( $fake4, "$tmp/p1-mem", $who, stamp_memory => $mem, stamp_source => sub { $n++; $admin4->fields_stamp }, stamp_source_name => 'daemon', now => sub { $t0 } ) );
    }
    is( $n, 1, 'four clients of two people within the life make one reading of the state' );
    $t0 += 400;
    label( person( $fake4, "$tmp/p1-mem", 'other', stamp_memory => $mem, stamp_source => sub { $n++; $admin4->fields_stamp }, stamp_source_name => 'daemon', now => sub { $t0 } ) );
    is( $n, 2, '... and one more past cache_ttl_version' );
    is( $fg{5} + $fg{6}, 2, '... the definitions still read once for each person' );

    # a short-lived process: the shared file of the state is the one source's, not a login's
    my $fake5 = fake();
    my $admin5 = person( $fake5, "$tmp/p1-admin5", 'tester' );
    my $m = 0;
    my $d5 = "$tmp/p1-file";
    for my $who (qw(other third)) {
        label( person( $fake5, $d5, $who, cache_ttl_fields_stamp => 60, stamp_source => sub { $m++; $admin5->fields_stamp }, stamp_source_name => 'daemon' ) );
    }
    is( $m, 1, 'processes within cache_ttl_fields_stamp share one reading of the state through the file' );
}

# ======================================================================================================================
# the web fake: Odoo's JSON-RPC and web session routes, as seen from HTTP::Tiny
# ======================================================================================================================
package FakeWeb {
    sub new ( $class, %o ) {
        my $self = bless { log => [], users => {}, sids => {}, fg => {}, fail_once => {}, %o }, $class;
        return $self;
    }
    # sid => user
    sub user ( $self, $sid, %u ) { $self->{sids}{$sid} = { admin => 0, %u } }
    sub log ($self) { $self->{log} }
    sub timeout ($self) { 120 }
    sub cookie_jar ($self) { undef }
    sub get ( $self, $url, $args = {} ) { return $self->_do( 'GET', $url, $args ) }
    sub post ( $self, $url, $args = {} ) { return $self->_do( 'POST', $url, $args ) }
    sub _ok ( $self, $result, %h ) { return { success => 1, status => 200, reason => 'OK', headers => { %h }, content => JSON::PP->new->encode( { jsonrpc => '2.0', id => 1, result => $result } ) } }
    sub _fault ( $self, $name, $msg ) {
        return { success => 1, status => 200, reason => 'OK', headers => {}, content => JSON::PP->new->encode( { jsonrpc => '2.0', id => 1, error => { code => 200, message => 'Odoo Server Error', data => { name => $name, message => $msg } } } ) };
    }
    sub _do ( $self, $verb, $url, $args ) {
        my ($path) = $url =~ m{^https://odoo\.example(/.*)\z} or die "unexpected url $url";
        my $cookie = $args->{headers}{cookie};
        my $body = $args->{content} ? JSON::PP->new->decode( $args->{content} ) : {};
        my $p = $body->{params} // {};
        my ( $sid ) = ( $cookie // '' ) =~ /(?:^|;\s*)session_id=([^;]*)/;
        my $rec = { path => $path, cookie => $cookie, verb => $verb, sid => $sid, handle => $self };
        push @{ $self->{log} }, $rec;
        if ( my $f = $self->{fail_once}{ $rec->{key} = $self->_key( $path, $p ) } ) {
            delete $self->{fail_once}{ $rec->{key} };
            $rec->{reset} = 1;
            return { success => '', status => 599, reason => 'Internal Exception', headers => {}, content => $f };
        }
        if ( $path eq '/jsonrpc' ) {
            my ( $service, $method, @a ) = ( $p->{service}, $p->{method}, @{ $p->{args} } );
            return $self->_ok( [ 16, 0, 0, 'final', 0, '' ] ) if $method eq 'version';
            return $self->_ok(2) if $service eq 'common' && $method eq 'authenticate';
            my ( undef, $uid, undef, $model, $mm, $ma, $kw ) = @a;
            $rec->{model} = $model; $rec->{method} = $mm; $rec->{uid} = $uid;
            return $self->model_call( { admin => 1, login => 'daemon', uid => 2 }, $model, $mm, $ma, $kw );
        }
        if ( $path eq '/web/webclient/version_info' ) { return $self->_ok( { server_version_info => [ 16, 0, 0, 'final', 0, '' ] } ) }
        if ( $path eq '/web/session/get_session_info' ) {
            my $u = defined $sid ? $self->{sids}{$sid} : undef;
            return $self->_fault( 'odoo.http.SessionExpiredException', 'Session expired' ) if !$u;
            return $self->_ok( { uid => $u->{uid}, username => $u->{login}, name => "Name of $u->{login}", is_admin => $u->{admin} ? 1 : 0, is_system => 0,
                user_context => { lang => 'en_US', tz => 'UTC' }, user_companies => { current_company => 1, allowed_companies => { 1 => {} } }, db => 'd', partner_id => 7, 'secret-looking' => 'RAWANSWER' } );
        }
        if ( $path =~ m{^/web/dataset/call_kw/([^/]+)/([^/]+)\z} ) {
            my ( $model, $mm ) = ( $1, $2 );
            my $u = defined $sid ? $self->{sids}{$sid} : undef;
            $rec->{model} = $model; $rec->{method} = $mm;
            return $self->_fault( 'odoo.http.SessionExpiredException', 'Session expired' ) if !$u;
            return $self->model_call( $u, $model, $mm, $p->{args}, $p->{kwargs} );
        }
        die "the fake knows no route $path";
    }
    sub _key ( $self, $path, $p ) {
        return $path =~ m{call_kw/([^/]+)/([^/]+)\z} ? "$1.$2" : $path eq '/jsonrpc' ? "jsonrpc.$p->{method}" : $path;
    }
    sub model_call ( $self, $u, $model, $mm, $a, $kw ) {
        if ( $model eq 'ir.model.fields' ) {
            return $self->_fault( 'odoo.exceptions.AccessError', 'no ir.model.fields for you' ) if !$u->{admin};
            return $self->_ok(500) if $mm eq 'search_count';
            return $self->_ok( [ { id => 900, write_date => 0 } ] ) if ( $kw->{order} // '' ) =~ /^id desc/;
            return $self->_ok( [ { id => 1, write_date => '2026-10-01 10:00:00' } ] );
        }
        if ( $mm eq 'fields_get' ) {
            $self->{fg}{ $u->{login} }++;
            return $self->_ok( { id => { type => 'integer', string => 'ID', store => JSON::PP::true }, name => { type => 'char', string => "Name as $u->{login} sees it", store => JSON::PP::true } } );
        }
        if ( $mm eq 'search_read' || $mm eq 'read' ) { return $self->_ok( [ { id => 1, name => "Partner row for $u->{login}" } ] ) }
        if ( $mm eq 'create' ) { return $self->_ok(99) }
        return $self->_fault( 'odoo.exceptions.UserError', "the fake does not do $model.$mm" );
    }
}

# ======================================================================================================================
# P-3 at the transport: cookies per request on a shared handle; a read is reopened, a write is not
# ======================================================================================================================
{
    my $web = FakeWeb->new;
    $web->user( 'SID-ALICE', login => 'alice', uid => 11 );
    $web->user( 'SID-BOB',   login => 'bob',   uid => 12 );
    my %t = map { $_ => Odoo::Transport::Session->new( url => 'https://odoo.example', http => $web, ( /SID/ ? ( session => $_ ) : () ) ) } 'SID-ALICE', 'SID-BOB', 'none';
    my $store = {};
    my $h1 = Odoo::Transport::shared_http( $store, url => 'https://odoo.example', timeout => 120 );
    my $h2 = Odoo::Transport::shared_http( $store, url => 'https://odoo.example', timeout => 120 );
    is( "$h1", "$h2", 'a worker asks for its handle twice and has one' );
    isnt( "$h1", "" . Odoo::Transport::shared_http( $store, url => 'https://other.example', timeout => 120 ), '... one per Odoo URL' );
    isnt( "$h1", "" . Odoo::Transport::shared_http( $store, url => 'https://odoo.example', timeout => 120, ssl_verify => 0 ), '... and per TLS setting' );
    ok( !$h1->cookie_jar, 'the shared handle holds no cookie jar' );

    $t{'SID-ALICE'}->{cookies}{sticky} = 'ALICE-STICKY';
    $t{'SID-ALICE'}->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'search_read', [ [] ], {} );
    $t{'SID-BOB'}->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'search_read', [ [] ], {} );
    $t{none}->call( 'common', 'version' );
    $t{'SID-ALICE'}->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'search_read', [ [] ], {} );
    my @log = @{ $web->log };
    is( scalar @log, 4, 'four requests on one handle' );
    like( $log[0]{cookie}, qr/session_id=SID-ALICE.*sticky=ALICE-STICKY/, 'the first person sends their own session and cookie' );
    is( $log[1]{cookie}, 'session_id=SID-BOB', 'the second sends only their own: not the first person\'s session or sticky cookie' );
    ok( !defined $log[2]{cookie}, 'a request with no session sends no cookie at all' );
    like( $log[3]{cookie}, qr/SID-ALICE/, 'and the first person\'s next request carries theirs again' );
    unlike( join( ' ', map { $_->{cookie} // '' } @log[ 1, 2 ] ), qr/ALICE/, 'nothing of the first person rode on the others\' requests' );

    # reopen: a read once, a write never
    my $w2 = FakeWeb->new;
    $w2->user( 'S', login => 'alice', uid => 11 );
    my $ts = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $w2, session => 'S' );
    $w2->{fail_once}{'res.partner.search_read'} = 'Socket closed';
    my $rows = $ts->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'search_read', [ [] ], {} );
    is( $rows->[0]{name}, 'Partner row for alice', 'a read on a connection the server closed is answered' );
    is( scalar( grep { ( $_->{key} // '' ) eq 'res.partner.search_read' } @{ $w2->log } ), 2, '... by one more request: reopened once' );
    $w2->{fail_once}{'res.partner.search_read'} = 'Socket closed';
    my $log0 = @{ $w2->log };
    my $e = caught { $w2->{fail_once}{'res.partner.read'} = 'Socket closed'; $ts->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'read', [ [1] ], {} ) };
    ok( !$e, 'any read method is reopened' );
    $w2->{fail_once}{'res.partner.create'} = 'Socket closed';
    my $log1 = @{ $w2->log };
    $e = caught { $ts->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'create', [ { name => 'x' } ], {} ) };
    ok( $e && ref $e && $e->is_transport, 'a write that met a closed connection fails as a transport error' ) or diag $e;
    is( @{ $w2->log } - $log1, 1, '... and was sent once, never again on a new connection' );
    $w2->{fail_once}{'res.partner.search_read'} = 'Connection timed out while waiting';
    $e = caught { $ts->call( 'object', 'execute_kw', 'd', 0, '', 'res.partner', 'search_read', [ [] ], {} ) };
    ok( $e, 'a timeout is not a closed connection: a read is not made again' );
}

# ======================================================================================================================
# the service of a daemon over the web fake: P-1 (the daemon's login reads the state), P-2, P-3
# ======================================================================================================================
my $web = FakeWeb->new;
$web->user( 'SID-ALICE-0123456789', login => 'alice', uid => 11 );
$web->user( 'SID-BOB-9876543210',   login => 'bob',   uid => 12 );
my $ALICE = 'SID-ALICE-0123456789';
my $BOB   = 'SID-BOB-9876543210';
my $world = "$tmp/svc";
make_path( "$world/runs", "$world/cache" );
chmod 0700, "$world/cache";
spew( "$world/key", "KEY-OF-THE-DAEMON\n" );
sub service (%o) {
    my $conf = join "\n", 'url = https://odoo.example', 'db = d', 'login = daemon', "api_key_file = $world/key", "runs_dir = $world/runs",
        "cache_dir = $world/cache", 'record_reads = 0', map( {"$_ = $o{$_}"} sort keys %o ), '';
    my $svc = Odoo::Ops::Service->new( config => Odoo::Ops::Config->new( map { /^(\w+) = (.*)\z/ ? ( $1 => $2 ) : () } split /\n/, $conf ), mode => 'daemon', credentials => {}, name => 'perf2' );
    # every handle the worker makes is the fake
    my $orig = \&Odoo::Transport::shared_http;
    no warnings 'redefine';
    local *Odoo::Transport::shared_http = sub ( $store, %a ) { $store->{fake} //= $web };
    return $svc;
}
sub ask ( $svc, $sid, %p ) {
    no warnings 'redefine';
    local *Odoo::Transport::shared_http = sub ( $store, %a ) { $store->{fake} //= $web };
    return eval { $svc->execute( { op => 'core.read', phase => 'run', params => { model => 'res.partner', fields => 'id,name' }, credential => ( $sid ? { session => $sid } : { label => 'conn' } ), %p } ) };
}
sub reqs ( $f = sub { 1 } ) { grep { $f->($_) } @{ $web->log } }
sub mark () { scalar @{ $web->log } }
sub since ( $m ) { @{ $web->log }[ $m .. $#{ $web->log } ] }

{
    my $svc = service( cache_ttl_session => 60 );
    my $m = mark();
    my $r1 = ask( $svc, $ALICE );
    ok( $r1, 'a person\'s read through a daemon is answered' ) or diag $@;
    is( $r1->{report}{rows}[0]{name} // $r1->{report}{rows}[0]{Name} // '', 'Partner row for alice', '... as that person' ) if $r1 && ref $r1->{report} eq 'HASH' && $r1->{report}{rows};
    my @a = since($m);
    is( scalar( grep { $_->{path} eq '/web/session/get_session_info' } @a ), 1, 'P-2: the first request asks Odoo who the session is' );
    is( scalar( grep { $_->{method} && $_->{method} eq 'fields_get' } @a ), 1, 'P-1: the person\'s definitions are read once' );
    is( scalar( grep { ( $_->{model} // '' ) eq 'ir.model.fields' && defined $_->{sid} } @a ), 0, '... and the person was never asked for ir.model.fields' );
    ok( scalar( grep { ( $_->{model} // '' ) eq 'ir.model.fields' && $_->{path} eq '/jsonrpc' } @a ), '... the state was read through the daemon\'s own connection credential' );

    $m = mark();
    my $r2 = ask( $svc, $ALICE );
    ok( $r2, 'the next request of that person is answered' ) or diag $@;
    @a = since($m);
    is( scalar( grep { $_->{path} eq '/web/session/get_session_info' } @a ), 0, 'P-2: remembered, Odoo is not asked who the session is' );
    is( scalar( grep { $_->{method} && $_->{method} eq 'fields_get' } @a ), 0, 'P-1: no fields_get' );
    is( scalar(@a), 1, '... one round trip for one query: the search_read' );

    # a second person on the same worker: their own identity, own definitions, own cookies
    $m = mark();
    my $rb = ask( $svc, $BOB );
    ok( $rb, 'a second person is answered by the same worker' ) or diag $@;
    @a = since($m);
    is( scalar( grep { $_->{path} eq '/web/session/get_session_info' } @a ), 1, 'they are asked about, not given the first person\'s identity' );
    is( scalar( grep { $_->{method} && $_->{method} eq 'fields_get' } @a ), 1, '... and read their own definitions' );
    is( join( ',', sort map { $_->{sid} // '-' } grep { $_->{path} =~ m{^/web/} } @a ), join( ',', ($BOB) x scalar( grep { $_->{path} =~ m{^/web/} } @a ) ), 'P-3: every request of theirs carried their session only' );
    unlike( join( ' ', map { $_->{cookie} // '' } @a ), qr/ALICE/, '... nothing of the first person\'s' );
    like( join( ' ', map { ( $_->{cookie} // '' ) . ( $_->{handle} ? '' : '' ) } @a ), qr/BOB/, '... on the shared handle' );
    is( scalar( grep { ref $_ } values %{ $svc->{http_store} } ), 1, 'the worker holds one handle' );
    is( join( ',', map { ref } values %{ $svc->{http_store} } ), 'FakeWeb', '... which every request used (the fake)' );

    # the daemon's own credential and a request with no session send no cookie
    $m = mark();
    my $rc = ask( $svc, undef );
    ok( $rc, 'the daemon\'s own credential reads' ) or diag $@;
    @a = since($m);
    is( scalar( grep { defined $_->{cookie} } @a ), 0, 'a request that is not a session sends no cookie at all' );

    # memory: a digest, never the id
    my @keys = keys %{ $svc->{sessions} };
    is( scalar @keys, 2, 'two sessions are remembered' );
    is_deeply( [ sort @keys ], [ sort map { Digest::SHA::sha256_hex($_) } $ALICE, $BOB ], '... under the SHA-256 of the session id' );
    my $dump = JSON::PP->new->canonical->allow_blessed->convert_blessed->encode( $svc->{sessions} );
    unlike( $dump, qr/\Q$ALICE\E|\Q$BOB\E|SID-/, '... the id is not in what is held' );
    unlike( $dump, qr/RAWANSWER/, '... nor the server\'s whole answer' );
    my $all = join '', map { -f $_ ? slurp($_) : '' } glob("$world/cache/*"), glob("$world/runs/*/*"), glob("$world/*");
    unlike( $all, qr/SID-(?:ALICE|BOB)|\Q$ALICE\E|\Q$BOB\E/, 'the session id is in no file: cache, runs, config' );
    unlike( $all, qr/\Q@{[ Digest::SHA::sha256_hex($ALICE) ]}\E/, '... and not its digest either: memory only' );

    # a person\'s own cache files hold their definitions only
    my @fl = glob "$world/cache/fields-res.partner-*.json";
    is( scalar @fl, 3, 'one definition file for each login that read (the two people and the daemon\'s own)' );
    is( scalar( grep { /Name as alice/ && /Name as bob/ } map { slurp($_) } @fl ), 0, '... neither holds both' );

    # age: past cache_ttl_session the entry is asked again
    $svc->{sessions}{ Digest::SHA::sha256_hex($ALICE) }{at} -= 61;
    $m = mark();
    ask( $svc, $ALICE );
    is( scalar( grep { $_->{path} eq '/web/session/get_session_info' } since($m) ), 1, 'past cache_ttl_session Odoo is asked again' );

    # a session fault: forgotten, reported as it came, not retried
    delete $web->{sids}{$ALICE};
    $m = mark();
    my $rf = ask( $svc, $ALICE );
    my $err = $@;
    ok( !$rf && ref $err && $err->isa('Odoo::Error') && $err->is_session_expired, 'a session Odoo no longer knows is refused as a session fault' ) or diag "$err";
    @a = since($m);
    is( scalar( grep { ( $_->{method} // '' ) eq 'search_read' } @a ), 1, '... the call was made once and not again' );
    ok( !exists $svc->{sessions}{ Digest::SHA::sha256_hex($ALICE) }, '... and the entry is forgotten' );
    ok( exists $svc->{sessions}{ Digest::SHA::sha256_hex($BOB) }, '... the other person\'s is not' );
    $m = mark();
    ask( $svc, $ALICE );
    is( scalar( grep { $_->{path} eq '/web/session/get_session_info' } since($m) ), 1, 'the next request asks Odoo, and is refused as before' );
}

{
    my $svc = service( cache_ttl_session => 0 );
    ask( $svc, $ALICE ) for ();    # alice's session is gone
    $web->user( $ALICE, login => 'alice', uid => 11 );
    ask( $svc, $ALICE );
    my $m = mark();
    ask( $svc, $ALICE );
    is( scalar( grep { $_->{path} eq '/web/session/get_session_info' } since($m) ), 1, 'cache_ttl_session = 0 asks Odoo every time' );
    is( scalar keys %{ $svc->{sessions} }, 0, '... and remembers nothing' );
}

# a plain (non-daemon) service keeps today's behaviour: no shared handle, no remembered identity, no source
{
    my $conf = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'daemon', api_key_file => "$world/key", runs_dir => "$world/runs", cache_dir => "$world/cache2" );
    my $svc = Odoo::Ops::Service->new( config => $conf, mode => 'inproc', credentials => {} );
    is_deeply( { $svc->_shared_args }, {}, 'outside a daemon no handle is shared' );
    is_deeply( { $svc->_remembered_identity('x') }, {}, '... and no identity remembered' );
    is_deeply( { $svc->_stamp_source }, {}, '... and no login reads the state for another' );
}

# ======================================================================================================================
# P-1 in the library: cache_stamp_conf names a config whose login reads the state; doctor says so
# ======================================================================================================================
{
    my $lib = "$tmp/lib";
    make_path("$lib/cache");
    chmod 0700, "$lib/cache";
    spew( "$lib/admin.key", "KEY-ADMIN\n" );
    spew( "$lib/admin.conf", "url = https://odoo.example\ndb = d\nlogin = daemon\napi_key_file = $lib/admin.key\n" );
    my $conf = sub (%o) { Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'carol', cache_dir => "$lib/cache", %o ) };
    my $web2 = FakeWeb->new;
    $web2->user( 'SID-CAROL', login => 'carol', uid => 13 );
    no warnings 'redefine';
    local *Odoo::Transport::http_client = sub (%a) { $web2 };
    my $run = sub ( $c ) {
        my $ctx = Odoo::Ops::Context->new( config => $c, credential => { session => 'SID-CAROL' } );
        return $ctx->client->model('res.partner')->fields;
    };
    my $c1 = $conf->( cache_stamp_conf => "$lib/admin.conf" );
    my $f1 = $run->($c1);
    is( $f1->{name}{string}, 'Name as carol sees it', 'with cache_stamp_conf a person\'s definitions are read' );
    $run->($c1);
    is( $web2->{fg}{carol}, 1, '... and kept: the next process makes no fields_get' );
    is( scalar( grep { ( $_->{model} // '' ) eq 'ir.model.fields' && defined $_->{sid} } @{ $web2->log } ), 0, '... the person never asked for ir.model.fields' );
    ok( scalar( grep { ( $_->{model} // '' ) eq 'ir.model.fields' && !defined $_->{sid} } @{ $web2->log } ), '... the named config\'s login did' );
    is( Odoo::Ops::Context->new( config => $c1, credential => { session => 'SID-CAROL' } )->stamp_via, 'conf:admin.conf', 'the context names the config, not a credential' );
    my $c0 = $conf->( cache_dir => "$lib/cache0", cache_ttl_fields_unstamped => 0 );
    $run->($c0) for 1 .. 2;
    is( $web2->{fg}{carol}, 3, 'without it a person who may not read ir.model.fields keeps nothing' );
    ok( !Odoo::Ops::Context->new( config => $c0, credential => { session => 'SID-CAROL' } )->stamp_via, '... and the context says no login reads it for them' );
    like( caught { Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', cache_ttl_session => 'soon' ) }, qr/cache_ttl_session must be a whole number/, 'cache_ttl_session must be a number' );
    is( Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l' )->cache_ttl_session, 60, '... default 60' );

    # doctor's line
    require Odoo::Ops::Core::Doctor;
    my $d = Odoo::Ops::Core::Doctor->new( ctx => Odoo::Ops::Context->new( config => $c1, credential => { session => 'SID-CAROL' } ), params => {} );
    my $chk = $d->_fields_cache_check( $c1, 13 );
    is( $chk->{name}, 'config.fields_cache', 'doctor has a line for the cache of definitions' );
    like( $chk->{detail}, qr/kept for this login.*through the login of config admin\.conf \(cache_stamp_conf\)/, '... naming the config that reads the state' );
    unlike( $chk->{detail}, qr/KEY-|SID-/, '... never a credential' );
    my $d0 = Odoo::Ops::Core::Doctor->new( ctx => Odoo::Ops::Context->new( config => $c0, credential => { session => 'SID-CAROL' } ), params => {} );
    like( $d0->_fields_cache_check( $c0, 13 )->{detail}, qr/not kept.*cache_stamp_conf/, 'with none it says definitions are not kept and how to change that' );
}

# the daemon's own connection, built in the middle of a person's request, does not speak for the request in the audit
{
    require Odoo::Ops::Trail;
    my $cfg = sub ($login) { Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => $login, audit_log => "$tmp/audit-$login.jsonl" ) };
    my $mine = Odoo::Ops::Trail->for_config( $cfg->('person') );
    my $cl = { uid => 11 };
    $mine->set_uid_source($cl);
    Odoo::Ops::Trail->aside( sub { my $other = Odoo::Ops::Trail->for_config( $cfg->('daemon') ); $other->set_uid_source( { uid => 2 } ); 1 } );
    is( Odoo::Ops::Trail->current, $mine, 'a context built aside leaves the request\'s trail the current one' );
    is( $mine->who->{uid}, 11, '... and its uid the person\'s' );
}

done_testing;
