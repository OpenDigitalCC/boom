use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();

use Odoo::Client;
use Odoo::Error;
use Odoo::Transport::JSON2;

# A fake HTTP::Tiny: records every post, answers from a route table.
{
    package FakeHTTP;
    sub new ($class, %routes) { bless { routes => \%routes, log => [] }, $class }
    sub post ($self, $url, $opt) {
        my $body = $opt->{content} ne '' ? JSON::PP->new->utf8->allow_nonref->decode( $opt->{content} ) : undef;
        push @{ $self->{log} }, { url => $url, body => $body, headers => $opt->{headers} };
        my ($path) = $url =~ m{^https://odoo\.test(/.*)\z};
        my $r = $self->{routes}{$path} // $self->{routes}{'*'} // { status => 404, reason => 'Not Found',
            headers => { 'content-type' => 'text/html' }, content => '<html>no</html>' };
        $r = $r->( $body, $opt->{headers} ) if ref $r eq 'CODE';
        return { success => ( $r->{status} < 400 ? 1 : 0 ), reason => 'x', headers => {}, %$r };
    }
    sub last_req ($self) { $self->{log}[-1] }
}

sub json ($status, $data) {
    return { status => $status, headers => { 'content-type' => 'application/json; charset=utf-8' },
        content => JSON::PP->new->canonical->allow_nonref->encode($data) };
}
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $v19 = json( 200, { jsonrpc => '2.0', id => undef, result => { server_version => '19.0', server_version_info => [ 19, 0, 0, 'final', 0, '' ] } } );
my $v18 = json( 200, { jsonrpc => '2.0', id => undef, result => { server_version => '18.0' } } );

sub mk ( $http, %extra ) {
    my $t = Odoo::Transport::JSON2->new( url => 'https://odoo.test/', http => $http, %extra );
    return ( $t, Odoo::Client->new( url => 'https://odoo.test', db => 'prod', login => 'admin',
        api_key => 'KEY123', transport => $t, retries => [0] ) );
}

# --- the surface and the wire shape
{
    my $http = FakeHTTP->new(
        '/web/webclient/version_info'  => $v19,
        '/json/2/res.partner/search_read' => json( 200, [ { id => 3, name => 'A' } ] ),
        '/json/2/res.partner/create'   => json( 200, [44] ),
        '/json/2/res.partner/write'    => json( 200, JSON::PP::true ),
        '/json/2/res.partner/copy'     => json( 200, [45] ),
        '/json/2/res.partner/read'     => json( 200, [ { id => 3 } ] ),
        '/json/2/sale.order/action_confirm' => json( 200, JSON::PP::true ),
        '/json/2/res.users/context_get' => json( 200, { lang => 'en_US', uid => 2 } ),
        '/json/2/res.users/read'       => json( 200, [ { id => 2, login => 'Admin' } ] ),
    );
    my ( $t, $odoo ) = mk($http);
    is( $t->name, 'json2', 'name' );

    is( $odoo->version->{server_version}, '19.0', 'version via version_info' );
    is( $odoo->uid, 2, 'uid from context_get, login checked case-insensitively' );
    my $auth = $http->{log}[-2];
    like( $http->last_req->{url}, qr{/json/2/res\.users/read\z}, 'login read for the check' );

    # the field types are known, so the read is the last request (a read asks fields_get once to type its empties)
    $odoo->model('res.partner')->{fields} = { name => { type => 'char' } };
    my $rows = $odoo->model('res.partner')->search_read( [ ['id', '=', 3] ], ['name'], limit => 1, order => 'id' );
    is_deeply( $rows, [ { id => 3, name => 'A' } ], 'search_read answer' );
    my $req = $http->last_req;
    is( $req->{url}, 'https://odoo.test/json/2/res.partner/search_read', 'url, trailing slash trimmed' );
    is( $req->{headers}{authorization}, 'Bearer KEY123', 'API key as bearer' );
    is( $req->{headers}{'x-odoo-database'}, 'prod', 'database header' );
    is_deeply( $req->{body}, { domain => [ ['id','=',3] ], fields => ['name'], limit => 1, order => 'id' },
        'positional domain and fields named, kwargs kept' );

    $odoo->model('res.partner')->search_read( [], ['name'] , context => { lang => 'en_GB' } );
    is_deeply( $http->last_req->{body}{context}, { lang => 'en_GB' }, 'context travels top level' );

    is( $odoo->model('res.partner')->create( { name => 'N' } ), 44, 'create of one hashref answers one id' );
    is_deeply( $http->last_req->{body}, { vals_list => [ { name => 'N' } ] }, 'sent as a list of one' );
    $http->{routes}{'/json/2/res.partner/create'} = json( 200, [ 46, 47 ] );
    is_deeply( $odoo->model('res.partner')->create( [ { name => 'a' }, { name => 'b' } ] ), [ 46, 47 ], 'a list creates a list' );

    ok( $odoo->model('res.partner')->write( [ 3, 4 ], { name => 'W' } ), 'write' );
    is_deeply( $http->last_req->{body}, { ids => [ 3, 4 ], vals => { name => 'W' } }, 'ids first, vals named' );

    is( $odoo->model('res.partner')->copy( 3, { name => 'C' } ), 45, 'copy of one id answers one id' );
    is_deeply( $http->last_req->{body}, { ids => [3], default => { name => 'C' } }, 'copy default named' );

    $odoo->model('res.partner')->read( [3], ['name'] );
    is_deeply( $http->last_req->{body}, { ids => [3], fields => ['name'] }, 'read' );

    $odoo->model('sale.order')->call( 'action_confirm', [[7]], context => { x => 1 } );
    is_deeply( $http->last_req->{body}, { ids => [7], context => { x => 1 } }, 'a button: ids and context only' );

    $odoo->model('sale.order')->call( 'action_confirm', [7] );
    is_deeply( $http->last_req->{body}, { ids => [7] }, 'one bare integer id is taken as a list of one' );

    my $e = caught { $odoo->model('sale.order')->call( 'some_method', [ [7], 'positional' ] ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /some_method/, 'an unnameable positional argument is refused by name' ) or diag $e;
    $e = caught { $odoo->model('sale.order')->call( 'some_method', [ { a => 1 } ] ) };
    ok( $e && $e->kind eq 'usage', 'a first argument that is not ids is refused' );
    $e = caught { $odoo->model('res.partner')->call( 'write', [ [3], {}, 'extra' ] ) };
    ok( $e && $e->kind eq 'usage', 'too many positional arguments for a known method' );
    $e = caught { $odoo->model('res.partner')->call( 'write', [ [3], {} ], vals => {} ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /twice/, 'an argument given positionally and by name' );
}

# --- authentication outcomes
{
    my $bad = json( 401, { name => 'werkzeug.exceptions.Unauthorized', message => 'Invalid apikey',
        arguments => [ 'Invalid apikey', 401 ], context => {}, debug => "Traceback...SECRET-PATH" } );
    my $http = FakeHTTP->new( '/web/webclient/version_info' => $v19, '/json/2/res.users/context_get' => $bad );
    my ( $t, $odoo ) = mk($http);
    my $e = caught { $odoo->uid };
    ok( $e && $e->kind eq 'fault' && $e->message =~ /authentication failed/, 'a refused key is an authentication failure' ) or diag $e;
    is( $odoo->verify_credentials( 'admin', 'KEY123' ), undef, 'verify_credentials answers undef for a refused key' );

    $http->{routes}{'/json/2/res.users/context_get'} = json( 200, { uid => 2 } );
    $http->{routes}{'/json/2/res.users/read'}        = json( 200, [ { id => 2, login => 'someone-else' } ] );
    is( $odoo->verify_credentials( 'admin', 'KEY123' ), undef, 'a key that belongs to another login is refused' );

    $odoo->{uid} = 2;
    $http->{routes}{'/json/2/res.partner/search'} = $bad;
    $e = caught { $odoo->model('res.partner')->search( [] ) };
    ok( $e && $e->is_invalid_credential, '401 is a credential fault' ) or diag $e;
    unlike( "$e", qr/SECRET-PATH|Traceback/, 'the debug traceback is not copied into the message' );
}

# --- faults and failures keep their categories
{
    my %err = (
        access  => [ 403, 'odoo.exceptions.AccessError', 'no rights' ],
        missing => [ 404, 'odoo.exceptions.MissingError', 'gone' ],
        user    => [ 422, 'odoo.exceptions.UserError', 'refused' ],
        value   => [ 500, 'builtins.ValueError', "Invalid field 'x'" ],
    );
    my $http = FakeHTTP->new( '/web/webclient/version_info' => $v19,
        map { ( "/json/2/res.partner/$_" => json( $err{$_}[0], { name => $err{$_}[1], message => $err{$_}[2], arguments => [], context => {}, debug => 'tb' } ) ) } keys %err );
    my ( undef, $odoo ) = mk($http);
    $odoo->{uid} = 2;
    my %cat = ( access => 'is_access_denied', missing => 'is_missing', user => 'is_validation' );
    for my $m ( sort keys %cat ) {
        my $e = caught { $odoo->model('res.partner')->call($m) };
        my $is = $cat{$m};
        ok( $e && $e->is_fault && $e->$is, "$m: fault category" ) or diag $e;
        is( $e->code, $err{$m}[0], "$m: HTTP status in code" );
    }
    my $e = caught { $odoo->model('res.partner')->call('value') };
    is( $e->fault_class, 'builtins.ValueError', 'a 500 with a JSON body is a fault with its class' );
    is( $e->fault_category, 'other', 'and category other' );

    $http->{routes}{'/json/2/res.partner/bad'} = { status => 502, reason => 'Bad Gateway', headers => { 'content-type' => 'text/html' }, content => '<html>proxy</html>' };
    $e = caught { $odoo->model('res.partner')->call('bad') };
    ok( $e && $e->is_transport, 'an HTML 502 is a transport failure (retried)' ) or diag $e;
    $http->{routes}{'/json/2/res.partner/redir'} = { status => 303, reason => 'See Other', headers => { location => 'https://x/login' }, content => '' };
    $e = caught { $odoo->model('res.partner')->call('redir') };
    ok( $e && $e->is_refused && $e->code eq 'redirect', 'a redirect is refused' ) or diag $e;
}

# --- the series gate
{
    my $http = FakeHTTP->new( '/web/webclient/version_info' => $v18 );
    my ( $t, $odoo ) = mk($http);
    my $e = caught { $odoo->uid };
    ok( $e && $e->is_refused && $e->code eq 'series' && $e->message =~ /19/, 'refused on 18, naming the needed series' ) or diag $e;
    is( scalar( grep { $_->{url} =~ m{/json/2/} } @{ $http->{log} } ), 0, 'no credential was sent to /json/2' );
    ok( !grep( { $_->{headers}{authorization} } @{ $http->{log} } ), 'no bearer header sent at all' );

    my $absent = FakeHTTP->new( '/web/webclient/version_info' => $v19 );
    ( undef, $odoo ) = mk($absent);
    $odoo->{uid} = 2;
    $e = caught { $odoo->model('res.partner')->search( [] ) };
    ok( $e && $e->is_refused && $e->code eq 'series' && $e->message =~ /no \/json\/2 route/, 'a 404 page names the missing route' ) or diag $e;

    my ( $t20 ) = mk( FakeHTTP->new(), min_series => 20 );
    isa_ok( $t20, 'Odoo::Transport::JSON2' );
    is( $t20->min_series, 20, 'min_series is settable' );
}

# --- other services are not carried; the client builds it by name
{
    my ($t) = mk( FakeHTTP->new() );
    my $e = caught { $t->call( 'db', 'list' ) };
    ok( $e && $e->kind eq 'usage', 'db.list is not carried' );
    my $c = Odoo::Client->new( url => 'https://odoo.test', db => 'd', login => 'l', api_key => 'k', transport => 'json2' );
    is( $c->transport->name, 'json2', 'transport => json2 selects the class' );
}

done_testing;
