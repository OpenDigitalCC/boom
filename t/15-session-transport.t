use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Transport::Session;
use Odoo::Client;

# A fake HTTP::Tiny: records every post, answers from a script keyed by
# path. No network.
package FakeHTTP {
    sub new ($class, %script) { bless { script => \%script, posts => [] }, $class }
    sub posts ($self) { $self->{posts} }
    sub post ($self, $url, $opts) {
        my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
        my $json = JSON::PP->new->utf8;
        push @{ $self->{posts} }, { path => $path, headers => $opts->{headers}, body => $json->decode( $opts->{content} ) };
        my $answer = $self->{script}{$path} // $self->{script}{ ( $path =~ s{^(/web/dataset/call_kw)/.*}{$1}r ) }
            // return { success => 0, status => 404, reason => 'Not Found', headers => {}, content => '' };
        $answer = $answer->($self->{posts}[-1]) if ref $answer eq 'CODE';
        my %res = ( success => 1, status => 200, reason => 'OK', headers => {}, %$answer );
        $res{content} = $json->encode( { jsonrpc => '2.0', id => 1, %{ $res{rpc} } } ) if $res{rpc};
        return \%res;
    }
}

my $session_info = {
    uid => 7, username => 'jane@example.com', name => 'Jane Doe', partner_id => 12,
    user_context   => { lang => 'en_GB', tz => 'Europe/London', uid => 7 },
    user_companies => { current_company => 1, allowed_companies => { 1 => { id => 1, name => 'Demo' }, 3 => { id => 3, name => 'Other' } } },
    is_admin => JSON::PP::false, is_system => JSON::PP::false, db => 'demo19',
};

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# --- authenticate ------------------------------------------------------------

{
    my $http = FakeHTTP->new(
        '/web/session/authenticate' => sub ($post) {
            return { rpc => { error => { code => 200, message => 'Odoo Server Error',
                data => { name => 'odoo.exceptions.AccessDenied', message => 'Access Denied' } } } }
                if $post->{body}{params}{password} ne 'right';
            return { headers => { 'set-cookie' => 'session_id=abc123def; Expires=Fri, 01 Jan 2027 00:00:00 GMT; Path=/; HttpOnly' },
                rpc => { result => $session_info } };
        },
    );
    my $t = Odoo::Transport::Session->new( url => 'https://odoo.example/', http => $http );
    is( $t->name, 'session', 'transport name' );
    ok( !defined $t->session_id, 'no session before authenticate' );

    my $err = caught { $t->authenticate( 'demo19', 'jane@example.com', 'wrong' ) };
    ok( $err && $err->isa('Odoo::Error') && $err->is_invalid_credential, 'a refused login is a credential fault' )
        or diag $err;
    ok( !defined $t->session_id, 'and leaves no session behind' );

    my $id = $t->authenticate( 'demo19', 'jane@example.com', 'right' );
    is( $t->session_id, 'abc123def', 'session id taken from the set-cookie header' );
    is( $http->posts->[-1]{path}, '/web/session/authenticate', 'posted to the session route' );
    is_deeply( [ @{$id}{qw(uid login name lang tz company_id)} ], [ 7, 'jane@example.com', 'Jane Doe', 'en_GB', 'Europe/London', 1 ],
        'identity normalised' );
    is_deeply( $id->{company_ids}, [ 1, 3 ], 'allowed companies as ids' );
    is( $id->{raw}{partner_id}, 12, 'the raw answer is kept' );
}

# --- calls over the session, the client on top, expiry, destroy --------------

{
    my $expired = 0;
    my $http = FakeHTTP->new(
        '/web/dataset/call_kw' => sub ($post) {
            return { rpc => { error => { code => 100, message => 'Odoo Session Expired',
                data => { name => 'odoo.http.SessionExpiredException', message => 'Session expired' } } } } if $expired;
            my $p = $post->{body}{params};
            return { rpc => { result => [ { id => 1, name => "$p->{model}.$p->{method}", args => $p->{args}, kwargs => $p->{kwargs} } ] } };
        },
        '/web/webclient/version_info'   => { rpc => { result => { server_version => '19.0', server_serie => '19.0' } } },
        '/web/session/get_session_info' => { rpc => { result => $session_info } },
        '/web/session/destroy'          => { rpc => { result => undef } },
    );
    # resumed from a carried value: no authenticate call at all
    my $t = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $http, session => 'carried-sid' );
    my $odoo = Odoo::Client->new( url => 'https://odoo.example', db => 'demo19', transport => $t, retries => [0] );
    ok( $odoo, 'a client needs no login or key on a session transport' );

    is( $odoo->version->{server_version}, '19.0', 'common.version -> version_info' );
    is( $http->posts->[-1]{path}, '/web/webclient/version_info', 'right route' );

    is( $odoo->uid, 7, 'uid from the session, not from a key' );
    is( $http->posts->[-1]{path}, '/web/session/get_session_info', 'a resumed session learns who it is once' );
    is( $odoo->session_identity->{login}, 'jane@example.com', 'identity reachable from the client' );
    is( $odoo->login, 'jane@example.com', 'and the client login follows it' );

    # the field types are known, so the read is the last post (a read asks fields_get once to type its empties)
    $odoo->model('res.partner')->{fields} = { name => { type => 'char' } };
    my $rows = $odoo->model('res.partner')->search_read( [ [ 'is_company', '=', 1 ] ], ['name'], limit => 5 );
    my $post = $http->posts->[-1];
    is( $post->{path}, '/web/dataset/call_kw/res.partner/search_read', 'execute_kw becomes call_kw on the model route' );
    is( $post->{headers}{cookie}, 'session_id=carried-sid', 'the session rides as the cookie' );
    is_deeply( $post->{body}{params}{args}, [ [ [ 'is_company', '=', 1 ] ] ], 'positional args passed through' );
    is( $post->{body}{params}{kwargs}{limit}, 5, 'kwargs passed through' );
    is( $post->{body}{params}{kwargs}{fields}[0], 'name', 'fields in kwargs' );
    is( $rows->[0]{name}, 'res.partner.search_read', 'result returned' );
    ok( !grep( { $_->{path} eq '/web/session/authenticate' } @{ $http->posts } ), 'never re-authenticated' );

    $expired = 1;
    my $err = caught { $odoo->model('res.partner')->search_read( [], ['name'] ) };
    ok( $err && $err->isa('Odoo::Error') && $err->is_session_expired, 'an expired session is a session fault' ) or diag $err;
    ok( !defined $t->session_id, 'and the transport forgets the session' );
    my $n = @{ $http->posts };
    $err = caught { $odoo->model('res.partner')->search_read( [], ['name'] ) };
    ok( $err && $err->is_session_expired, 'with no session, a call dies as session without a round trip' );
    is( scalar @{ $http->posts }, $n, 'no request was made' );

    my $t2 = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $http, session => 'sid-2' );
    ok( $t2->destroy, 'destroy' );
    is( $http->posts->[-1]{path}, '/web/session/destroy', 'posted to the destroy route' );
    ok( !defined $t2->session_id, 'session forgotten after destroy' );
    ok( $t2->destroy, 'destroying twice is fine and makes no request' );
}

# --- under the guard: scope, audit, plan/apply unchanged ----------------------

{
    require Odoo::Ops::Config;
    require Odoo::Ops::Context;
    my $http = FakeHTTP->new(
        '/web/dataset/call_kw' => sub ($post) {
            my $p = $post->{body}{params};
            return { rpc => { result => { id => { type => 'integer', string => 'ID' }, name => { type => 'char', string => 'Name' } } } }
                if $p->{method} eq 'fields_get';
            return { rpc => { result => [ { id => 7, login => 'jane@example.com', name => 'Jane Doe' } ] } }
                if $p->{model} eq 'res.users';
            return { rpc => { result => [ { id => 1, name => 'ACME' } ] } };
        },
        '/web/session/get_session_info' => { rpc => { result => $session_info } },
    );
    my $config = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'demo19', credential => 'session', session => 'sid-3', name => 't' );
    my $t = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $http, session => 'sid-3' );
    my $ctx = Odoo::Ops::Context->new( config => $config, transport => $t, actor => 'tester' );
    is( $ctx->client->uid, 7, 'context client on a session: uid from the session' );
    my $err = caught { $ctx->client->model('res.partner')->search_read( [], ['name'] ) };
    ok( $err && $err->is_refused, 'the guard refuses a call outside any operation, over the session as over any transport' );
    my $me = $ctx->client->model('res.users')->read( [7], ['login'] );
    is( $me->[0]{login}, 'jane@example.com', 'res.users.read is in the base scope: identity for the consumer' );
    is( $http->posts->[-1]{headers}{cookie}, 'session_id=sid-3', 'the guarded call carried the session' );
    $err = caught { Odoo::Ops::Credential->resolve( Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', credential => 'session' ) ) };
    like( $err, qr/run-time session value/, 'the session strategy needs a run-time value' );
    # never from a file
    require File::Temp;
    my ( $fh, $path ) = File::Temp::tempfile();
    print {$fh} "url = u\ndb = d\nlogin = l\nsession = sid\n";
    close $fh;
    like( caught( sub { Odoo::Ops::Config->load($path) } ), qr/run-time value, never a file entry/, 'a session in a config file is refused' );
    unlink $path;
}

# --- every cookie the server or a proxy sets comes back -----------------------

{
    package CookieHTTP {
        sub new ($class) { bless { seen => [], timeout => 120, set => {} }, $class }
        sub timeout ($self, $v = undef) { $self->{timeout} = $v if defined $v; $self->{timeout} }
        sub _answer ($self, $headers, $body) {
            push @{ $self->{seen} }, $headers->{cookie};
            return { success => 1, status => 200, reason => 'OK', headers => { 'set-cookie' => $self->{set}{ scalar @{ $self->{seen} } } // [] }, content => $body };
        }
        sub post ($self, $url, $o) {
            my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
            my $rpc = JSON::PP->new->utf8->encode( { jsonrpc => '2.0', id => 1, result => $path =~ /authenticate/ ? { uid => 3, username => 'u' } : [] } );
            return $self->_answer( $o->{headers}, $rpc );
        }
        sub get ($self, $url, $o = {}) { push @{ $self->{timeouts} }, $self->{timeout}; return $self->_answer( $o->{headers}, 'body' ) }
    }
    my $http = CookieHTTP->new;
    $http->{set}{1} = [ 'session_id=s1; Path=/; HttpOnly', 'SRV=host-a; Path=/', 'lang=en; Path=/' ];
    $http->{set}{2} = 'SRV=host-b; Path=/';
    $http->{set}{3} = 'lang=; Path=/; Max-Age=0';
    $http->{set}{6} = 'session_id=s2; Path=/';
    my $t = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $http );
    $t->authenticate( 'd', 'u', 'p' );
    is( $t->session_id, 's1', 'the session id is among several set-cookie lines' );
    is_deeply( $t->cookies, [qw(SRV lang session_id)], 'every cookie the server set is held' );
    $t->call( 'object', 'execute_kw', 'd', 1, 'k', 'res.partner', 'search', [ [] ], {} );
    is( $http->{seen}[1], 'session_id=s1; SRV=host-a; lang=en', 'all of them ride the next call, the session id first' );
    $t->get('/report/pdf/x/1');
    is( $http->{seen}[2], 'session_id=s1; SRV=host-b; lang=en', 'a cookie the server changed is sent as changed, on the route fetch too' );
    $t->get('/report/pdf/x/1');
    is( $http->{seen}[3], 'session_id=s1; SRV=host-b', 'a cookie the server expired is dropped' );
    is( $t->get( '/x', timeout => 7 )->{status}, 200, 'get answers the raw response' );
    is( $http->{timeouts}[-1], 7, 'a timeout applies to that request' );
    is( $http->timeout, 120, 'and is put back after it' );
    $t->authenticate( 'd', 'u', 'p' );
    is( $http->{seen}[-1], undef, 'a new login starts with no cookies (a lost host\'s sticky cookie must not pin it)' );
    $t->destroy;
    ok( !defined $t->session_id && !grep( { $_ eq 'session_id' } @{ $t->cookies } ), 'destroy drops the session cookie' );

    # a response over the size cap through get is refused by name
    my $big = CookieHTTP->new;
    no warnings 'redefine';
    local *CookieHTTP::get = sub { { success => 0, status => 599, reason => 'x', headers => {}, content => 'Size of response body exceeds the maximum allowed of 10' } };
    my $err = caught { Odoo::Transport::Session->new( url => 'https://odoo.example', http => $big, session => 's' )->get('/r') };
    ok( $err && $err->is_refused && $err->code eq 'oversize', 'get: an oversize answer is refused/oversize' ) or diag $err;
}

# --- post_form: a public page's form, with the cookies held -----------------------------------------------------
{
    package FormHTTP;
    sub new { bless { seen => [] }, shift }
    sub get ($s, $url, $o) { { success => 1, status => 200, headers => { 'set-cookie' => [ 'session_id=anon1; Path=/', 'lb=node7; Path=/' ] }, content => 'page' } }
    sub post_form ($s, $url, $data, $o) { push @{ $s->{seen} }, { url => $url, data => $data, headers => $o->{headers} }; { success => 1, status => 303, headers => { location => '/web' }, content => '' } }
}
{
    my $http = FormHTTP->new;
    my $t = Odoo::Transport::Session->new( url => 'https://odoo.example/', http => $http );
    $t->get('/web/reset_password?token=x');
    my $res = $t->post_form( '/web/reset_password', { token => 'x', password => 'p' } );
    is( $res->{status}, 303, 'post_form answers the raw response, a redirect is not followed' );
    is( $http->{seen}[0]{url}, 'https://odoo.example/web/reset_password', 'to the route under the url' );
    is( $http->{seen}[0]{headers}{cookie}, 'session_id=anon1; lb=node7', 'with every cookie the GET set' );
    is( $http->{seen}[0]{data}{token}, 'x', 'and the fields as given' );
}

done_testing;
