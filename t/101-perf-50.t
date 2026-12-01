use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Cache;
use Odoo::Client;
use Odoo::Error;
use Odoo::Transport::Session;
use Odoo::Ops::Acting;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Trail;
use Odoo::Test::FakeOdoo;

# docs/specs/perf-50.md offline: P-1 no readable state of ir.model.fields is no reason to ask every time (the refusal is
# kept, the definitions are kept by time); P-2 the commercial partner of a person is kept in the cache directory; P-3 a
# session whose identity the caller holds is not asked who it is; P-4 is t/100-json-encoders.t and the whole suite run with
# ODOO_OOM_JSON=pp.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
my $tmp = tempdir( CLEANUP => 1 );

# ======================================================================================================================
# P-1
# ======================================================================================================================
my %K = ( tester => 'KEY-ADMIN', other => 'KEY-OTHER' );
my ( %fg, %ir, %fail );
sub fake (%o) {
    %fg = %ir = ();
    my $f = Odoo::Test::FakeOdoo->new(
        series  => 16,
        secrets => { tester => 'pw' },
        fields  => { 'res.users' => { login => { type => 'char', string => 'Login', store => 1 } }, 'res.partner' => { name => { type => 'char', string => 'Name', store => 1 } } },
        records => { 'res.users' => [ { id => 2, login => 'tester', name => 'T' }, { id => 5, login => 'other', name => 'O' } ] },
        methods => {
            'ir.model.fields.search_read' => sub ( $fk, $a, $kw ) {
                $ir{ $fk->{caller_uid} }++;
                die Odoo::Error->new( kind => 'transport', message => 'connection reset', sent => 0 ) if $o{transport_fail};
                die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => 'no ir.model.fields for you' ) if $fk->{caller_uid} != 2;
                return [ { id => 900, write_date => 0 } ] if $kw->{order} =~ /^id desc/;
                return [ { id => 1, write_date => $o{wd} // '2026-10-01 10:00:00' } ] },
            'ir.model.fields.search_count' => sub ( $fk, $a, $kw ) { $ir{ $fk->{caller_uid} }++; return 500 },
            'res.partner.fields_get' => sub ( $fk, $a, $kw ) { $fg{ $fk->{caller_uid} }++; return { name => { type => 'char', string => "Name v" . ( $o{schema} // 1 ), store => 1 } } },
        },
    );
    $f->add_key( $_ => $K{$_} ) for keys %K;
    return $f;
}
my $clock = 1_000_000;
sub person ( $fake, $dir, $login, %o ) {
    return Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, api_key => $K{$login}, transport => $fake, retries => [0],
        cache => Odoo::Cache->new( dir => $dir ), now => sub { $clock }, cache_ttl_fields_stamp => 0, %o );
}
sub label ( $c, $m = 'res.partner' ) { $c->model($m)->fields->{name}{string} }
sub irs { ( $ir{5} // 0 ) }

{
    my $dir  = "$tmp/p1";
    my $fake = fake();
    is( label( person( $fake, $dir, 'other' ) ), 'Name v1', 'a login that may not read ir.model.fields reads its definitions' );
    is( $fg{5}, 1, '... one fields_get' );
    my $asked = irs();
    ok( $asked >= 1, '... and asked for the state once, which Odoo refused' );

    # a new process within both lives: nothing is asked
    $clock += 100;
    is( label( person( $fake, $dir, 'other' ) ), 'Name v1', 'the next process, within 300 s, has the definitions' );
    is( $fg{5}, 1, '... with no fields_get' );
    is( irs(), $asked, '... and does not ask for the refused state again' );
    my ($file) = glob "$dir/fields-res.partner-*.json";
    like( do { open my $fh, '<', $file or die; local $/; <$fh> }, qr/"stamp":""/, 'the kept answer says it has no state (stamp empty)' );

    # past the life of the refusal and of the definitions
    $clock += 250;
    is( label( person( $fake, $dir, 'other' ) ), 'Name v1', 'past 300 s the definitions are read again' );
    is( $fg{5}, 2, '... a second fields_get' );
    ok( irs() > $asked, '... and the state is asked for again (it is still refused)' );

    # forget_fields clears the refusal and the definitions at once
    my $c = person( $fake, $dir, 'other' );
    label($c);
    my ( $fg0, $ir0 ) = ( $fg{5}, irs() );
    $c->forget_fields('res.partner');
    label( person( $fake, $dir, 'other' ) );
    is( $fg{5}, $fg0 + 1, 'forget_fields: the definitions are read again at once' );
    ok( irs() > $ir0, '... and the refusal is forgotten, the state asked for again' );

    # a changed schema is seen within the life, at once after refresh_fields
    my $fake2 = fake( schema => 1 );
    my $d2 = "$tmp/p1-schema";
    label( person( $fake2, $d2, 'other' ) );
    my $fake2b = fake( schema => 2 );
    is( label( person( $fake2b, $d2, 'other' ) ), 'Name v1', 'a changed schema is not seen before the life ends' );
    my $c2 = person( $fake2b, $d2, 'other' );
    is( $c2->model('res.partner')->refresh_fields->{name}{string}, 'Name v2', '... and is seen at once after refresh_fields' );
    is( label( person( $fake2b, $d2, 'other' ) ), 'Name v2', '... for the next process too' );
    $clock += 301;
    my $fake2c = fake( schema => 3 );
    is( label( person( $fake2c, $d2, 'other' ) ), 'Name v3', '... and after cache_ttl_fields_unstamped seconds' );
}

{
    # cache_ttl_stamp_denied 0 asks every time; the definitions are still kept by time
    my $dir  = "$tmp/p1-d0";
    my $fake = fake();
    label( person( $fake, $dir, 'other', cache_ttl_stamp_denied => 0 ) );
    my $n = irs();
    label( person( $fake, $dir, 'other', cache_ttl_stamp_denied => 0 ) );
    ok( irs() > $n, 'cache_ttl_stamp_denied = 0: the state is asked for by every client' );
    is( $fg{5}, 1, '... the definitions are still kept by time' );

    # cache_ttl_fields_unstamped 0: today's behaviour, fetched every time (the refusal is still kept)
    my $d1 = "$tmp/p1-u0";
    my $f1 = fake();
    label( person( $f1, $d1, 'other', cache_ttl_fields_unstamped => 0 ) ) for 1 .. 3;
    is( $fg{5}, 3, 'cache_ttl_fields_unstamped = 0: fetched every time' );
    ok( !glob("$d1/fields-res.partner-*"), '... and kept nowhere' );
    my $stamp_asks = irs();
    my $f1b = fake();
    label( person( $f1b, $d1, 'other', cache_ttl_fields_unstamped => 0 ) ) for 1 .. 3;
    is( irs(), 0, '... while the refusal is still remembered (no ask in a fresh counter)' ) if $stamp_asks;

    # both 0: as before this change
    my $f2 = fake();
    my $d2 = "$tmp/p1-both0";
    label( person( $f2, $d2, 'other', cache_ttl_fields_unstamped => 0, cache_ttl_stamp_denied => 0 ) ) for 1 .. 2;
    is( $fg{5}, 2, 'both 0: the definitions are fetched every time' );
    ok( irs() >= 2, '... and the state asked for every time' );
}

{
    # stamped and unstamped answers are never taken for each other
    my $dir  = "$tmp/p1-mix";
    my $fake = fake();
    my $admin = person( $fake, "$tmp/p1-mix-admin", 'tester' );
    my %via = ( stamp_source => sub { $admin->fields_stamp }, stamp_source_name => 'daemon' );
    label( person( $fake, $dir, 'other' ) );
    is( $fg{5}, 1, 'kept by time first' );
    label( person( $fake, $dir, 'other', %via ) );
    is( $fg{5}, 2, 'a client with a state does not take the answer kept without one' );
    label( person( $fake, $dir, 'other', %via ) );
    is( $fg{5}, 2, '... and keeps its own' );
    label( person( $fake, $dir, 'other' ) );
    is( $fg{5}, 3, 'a client with no state does not take the answer kept with one' );
}

{
    # stamp_memory holds the refusal for a resident program
    my $fake = fake();
    my %mem;
    label( person( $fake, "$tmp/p1-m1", 'other', stamp_memory => \%mem ) );
    my $n = irs();
    label( person( $fake, "$tmp/p1-m2", 'other', stamp_memory => \%mem ) );
    is( irs(), $n, 'stamp_memory: the next client (another cache directory) does not ask again' );
    $clock += 301;
    label( person( $fake, "$tmp/p1-m3", 'other', stamp_memory => \%mem ) );
    ok( irs() > $n, '... until cache_ttl_stamp_denied seconds have passed' );
}

{
    # a transport failure is no sign that the login may not read the state
    my $fake = fake( transport_fail => 1 );
    my $dir = "$tmp/p1-tf";
    label( person( $fake, $dir, 'other' ) );
    my $n = irs();
    label( person( $fake, $dir, 'other' ) );
    ok( irs() > $n, 'a transport failure reading the state is not remembered as a refusal' );
}

# ======================================================================================================================
# P-2 and P-3: a web session on a stub that logs the routes
# ======================================================================================================================
package Web {
    sub new ( $class, %o ) { bless { log => [], partner => 7, commercial => 9, %o }, $class }
    sub log ($self) { $self->{log} }
    sub timeout ($self) { 120 }
    sub cookie_jar ($self) { undef }
    sub get  ( $self, $url, $args = {} ) { $self->_do( 'GET',  $url, $args ) }
    sub post ( $self, $url, $args = {} ) { $self->_do( 'POST', $url, $args ) }
    sub _ok ( $self, $result ) { return { success => 1, status => 200, reason => 'OK', headers => {}, content => JSON::PP->new->encode( { jsonrpc => '2.0', id => 1, result => $result } ) } }
    sub _err ( $self, $name, $msg ) {
        return { success => 1, status => 200, reason => 'OK', headers => {}, content => JSON::PP->new->encode( { jsonrpc => '2.0', id => 1,
            error => { code => 100, message => 'Odoo Server Error', data => { name => $name, message => $msg } } } ) };
    }
    sub _do ( $self, $verb, $url, $args ) {
        my ($path) = $url =~ m{^https://odoo\.example(/.*)\z} or die "unexpected url $url";
        push @{ $self->{log} }, $path;
        return $self->_err( 'odoo.http.SessionExpiredException', 'Session expired' ) if $self->{expired} && $path =~ m{^/web/dataset/call_kw/};
        return $self->_ok( { server_version_info => [ 16, 0, 0, 'final', 0, '' ] } ) if $path eq '/web/webclient/version_info';
        return $self->_ok( { uid => 11, username => 'alice@x.example', name => 'Alice', is_admin => 0, is_system => 0, user_context => { lang => 'en_US', tz => 'UTC' },
            user_companies => { current_company => 1, allowed_companies => { 1 => {} } }, db => 'd', partner_id => $self->{partner} } )
            if $path eq '/web/session/get_session_info';
        if ( $path =~ m{/ir\.model\.fields/(search_read|search_count)\z} ) {
            return $self->_err( 'odoo.exceptions.AccessError', 'no ir.model.fields' ) if !$self->{ir_ok};
            return $self->_ok( $1 eq 'search_count' ? 500 : [ { id => 900, write_date => '2026-10-01 10:00:00' } ] );
        }
        return $self->_ok( { title => { type => 'char', string => 'Title' } } ) if $path eq '/web/dataset/call_kw/hr.job/fields_get';
        return $self->_ok( [ { id => 1, title => 'Cook' }, { id => 2, title => 0 } ] ) if $path eq '/web/dataset/call_kw/hr.job/search_read';
        if ( $path eq '/web/dataset/call_kw/res.partner/read' ) {
            return $self->_err( 'odoo.exceptions.AccessError', 'no read for you' ) if $self->{refuse};
            return $self->_ok( [ { id => $self->{answer_id} // $self->{partner}, commercial_partner_id => [ $self->{commercial}, 'Acme' ] } ] );
        }
        die "the stub knows no route $path";
    }
}
sub count ( $web, $re ) { scalar grep { $_ =~ $re } @{ $web->log } }

# ---- P-2 ---------------------------------------------------------------------------------------------------------------
{
    my $cdir = "$tmp/p2-cache";
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", allow_writes => 1, approval => 'none',
        audit_log => "$tmp/audit.jsonl", audit_level => 'transaction', actor => 'caller', cache => 1, cache_dir => $cdir );
    my $now = 5_000_000;
    my $ctx = sub ( $web, %o ) { Odoo::Ops::Trail->reset; Odoo::Ops::Context->new( config => $cfg, credential => { session => 'SID' }, http => $web, now => sub { $now }, cache_dir => $cdir, %o ) };
    my $reads = sub ($web) { count( $web, qr{res\.partner/read\z} ) };

    my $w1 = Web->new;
    my $p1 = Odoo::Ops::Acting->person( $ctx->($w1) );
    is( $p1->{commercial_partner_id}, 9, 'P-2: the person is what Odoo answers' );
    is( $reads->($w1), 1, '... the commercial partner asked once' );
    my @files = glob "$cdir/person-*.json";
    is( scalar @files, 1, '... and kept in the cache directory' );
    unlike( do { open my $fh, '<', $files[0] or die; local $/; <$fh> }, qr/SID/, '... with no session id in it' );

    my $w2 = Web->new;
    is_deeply( Odoo::Ops::Acting->person( $ctx->($w2) ), $p1, 'a new process gets the same person' );
    is( $reads->($w2), 0, '... without asking for the commercial partner' );

    $now += 301;
    my $w3 = Web->new;
    Odoo::Ops::Acting->person( $ctx->($w3) );
    is( $reads->($w3), 1, 'past cache_ttl_version it is asked again' );

    # another partner is never served another partner's answer
    my $w4 = Web->new( partner => 8, commercial => 10 );
    is( Odoo::Ops::Acting->person( $ctx->($w4) )->{commercial_partner_id}, 10, 'a person with another partner is read for' );
    is( $reads->($w4), 1, '... not served the kept answer of the first' );

    # a refused read is not kept; an answer for another partner is not kept
    my $cdir2 = "$tmp/p2-cache2";
    my $ctx2 = sub ( $web, %o ) { Odoo::Ops::Trail->reset; Odoo::Ops::Context->new( config => $cfg, credential => { session => 'SID' }, http => $web, now => sub { $now }, cache_dir => $cdir2 ) };
    my $w5 = Web->new( refuse => 1 );
    my $err = caught { Odoo::Ops::Acting->person( $ctx2->($w5) ) };
    ok( $err, 'a refused read of the partner is refused' );
    ok( !glob("$cdir2/person-*.json"), '... and nothing is kept' );
    my $w6 = Web->new( answer_id => 99 );
    caught { Odoo::Ops::Acting->person( $ctx2->($w6) ) };
    ok( !glob("$cdir2/person-*.json"), 'an answer for another partner is not kept' );

    # cache_ttl_version = 0 keeps nothing
    my $cfg0 = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", allow_writes => 1, approval => 'none',
        audit_log => "$tmp/audit.jsonl", audit_level => 'transaction', actor => 'caller', cache => 1, cache_dir => "$tmp/p2-cache0", cache_ttl_version => 0 );
    Odoo::Ops::Trail->reset;
    my $w7 = Web->new;
    Odoo::Ops::Acting->person( Odoo::Ops::Context->new( config => $cfg0, credential => { session => 'SID' }, http => $w7, now => sub { $now }, cache_dir => "$tmp/p2-cache0" ) );
    ok( !glob("$tmp/p2-cache0/person-*.json"), 'cache_ttl_version = 0 keeps nothing' );
}

# ---- P-3 ---------------------------------------------------------------------------------------------------------------
{
    my $read = sub ( $web, %id ) {
        my $t = Odoo::Transport::Session->new( url => 'https://odoo.example', session => 'SID', http => $web, ( %id ? ( identity => {%id} ) : () ) );
        my $c = Odoo::Client->new( url => 'https://odoo.example', db => 'd', transport => $t, retries => [0] );
        return ( $c, $c->model('hr.job')->search_read( [], ['title'] ) );
    };

    # the least identity: the uid
    my $w1 = Web->new;
    my ( $c1, $rows ) = $read->( $w1, uid => 11 );
    is( count( $w1, qr{get_session_info} ), 0, 'P-3: an identity of the uid alone: no get_session_info' );
    is_deeply( $w1->log, [ '/web/dataset/call_kw/hr.job/search_read', '/web/dataset/call_kw/hr.job/fields_get' ], '... the read makes its own two calls and no more' );
    is( $rows->[1]{title}, undef, '... and the rows are read as with any other identity' );

    # with the login too: the definitions can be kept in a cache directory
    my $w2 = Web->new;
    my $t2 = Odoo::Transport::Session->new( url => 'https://odoo.example', session => 'SID', http => $w2, identity => { uid => 11, login => 'alice@x.example' } );
    my $cdir = "$tmp/p3-cache";
    my $mk = sub { Odoo::Client->new( url => 'https://odoo.example', db => 'd', transport => $t2, retries => [0], cache => Odoo::Cache->new( dir => $cdir ), now => sub { $clock } ) };
    $mk->()->model('hr.job')->search_read( [], ['title'] );
    is( count( $w2, qr{get_session_info} ), 0, 'with uid and login, a cache directory: no get_session_info' );
    ok( scalar( glob "$cdir/fields-hr.job-*.json" ), '... and the definitions are kept for that login' );

    # without any identity it is asked, as before
    my $w3 = Web->new;
    $read->($w3);
    is( count( $w3, qr{get_session_info} ), 1, 'with no identity the session is asked who it is, once' );

    # a session Odoo no longer accepts still fails, as category session, on the first real call
    my $w4 = Web->new( expired => 1 );
    my $err = caught { $read->( $w4, uid => 11, login => 'alice@x.example' ) };
    ok( ref $err && $err->isa('Odoo::Error') && $err->is_session_expired, 'a session Odoo no longer accepts fails as category session' );
    is( count( $w4, qr{get_session_info} ), 0, '... on the first real call, with no identity request' );
}

# ---- P-1.4: what doctor says -------------------------------------------------------------------------------------------
{
    require Odoo::Ops::Core::Doctor;
    my $line = sub ( $web, %cfg ) {
        my $c = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', cache => 1, cache_dir => "$tmp/doc-cache", %cfg );
        Odoo::Ops::Trail->reset;
        my $ctx = Odoo::Ops::Context->new( config => $c, credential => { session => 'SID' }, http => $web, cache_dir => "$tmp/doc-cache" );
        return Odoo::Ops::Core::Doctor->new( ctx => $ctx, params => {} )->_fields_cache_check( $c, 11 )->{detail};
    };
    like( $line->( Web->new ), qr/\Aby time \(300 s; this login may not read ir\.model\.fields\)/, 'doctor: a login that may not read ir.model.fields is by time, with the seconds' );
    like( $line->( Web->new, cache_ttl_fields_unstamped => 60 ), qr/\Aby time \(60 s;/, '... the configured seconds' );
    like( $line->( Web->new, cache_ttl_fields_unstamped => 0 ), qr/\Anot kept \(cache_ttl_fields_unstamped = 0;/, '... and not kept with 0' );
    like( $line->( Web->new( ir_ok => 1 ) ), qr/\Astamped: /, 'doctor: a login that reads it is stamped' );
    unlike( $line->( Web->new ), qr/SID/, '... never a credential' );
    like( caught { Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', cache_ttl_stamp_denied => 'soon' ) }, qr/cache_ttl_stamp_denied must be a whole number/, 'the new keys must be numbers' );
    is( Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l' )->cache_ttl_fields_unstamped, 300, '... default 300' );
    is( Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l' )->cache_ttl_stamp_denied, 300, '... both' );
}

done_testing;

