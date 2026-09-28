use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Error;
use Odoo::Client;
use Odoo::Transport;
use Odoo::Transport::JSONRPC;
use Odoo::Transport::XMLRPC;
use Odoo::Test::MockTransport;

sub caught (&) { my $c = shift; local $@; eval { $c->(); 1 } ? undef : $@ }

# --- fault classes from the JSON-RPC wire -------------------------------------

my $j = Odoo::Transport::JSONRPC->new( url => 'https://unused.example' );

for my $case (
    [ 'odoo.exceptions.AccessError',       'access',     'is_access_denied' ],
    [ 'odoo.exceptions.AccessDenied',      'credential', 'is_invalid_credential' ],
    [ 'odoo.http.SessionExpiredException', 'session',    'is_session_expired' ],
    [ 'odoo.exceptions.ValidationError',   'validation', 'is_validation' ],
    [ 'odoo.exceptions.UserError',         'validation', 'is_validation' ],
    [ 'odoo.exceptions.MissingError',      'missing',    'is_missing' ],
    [ 'builtins.KeyError',                 'other',      undef ],
) {
    my ( $class, $cat, $pred ) = @$case;
    my $body = qq({"jsonrpc":"2.0","id":1,"error":{"code":200,"message":"Odoo Server Error",)
        . qq("data":{"name":"$class","message":"nope"}}});
    my $err = caught { $j->decode_response($body) };
    isa_ok( $err, 'Odoo::Error', "$class dies" );
    is( $err->fault_class,    $class, "$class carried" );
    is( $err->fault_category, $cat,   "$class categorised $cat" );
    ok( $err->$pred, "$pred true" ) if $pred;
}

{
    my $err = caught { $j->decode_response('{"jsonrpc":"2.0","id":1,"error":{"message":"x"}}') };
    is( $err->fault_class, undef, 'fault without data has no class' );
    is( $err->fault_category, 'other', 'and falls into other' );
    ok( !$err->is_access_denied, 'predicates false' );
}

# --- fault classes from the XML-RPC traceback ---------------------------------

{
    my $tb = "Traceback (most recent call last):\n"
        . "  File \"/opt/odoo/odoo/service/model.py\", line 1, in wrapper\n"
        . "odoo.exceptions.AccessError: You are not allowed to access 'Lead'";
    my $xml = '<?xml version="1.0"?><methodResponse><fault><value><struct>'
        . '<member><name>faultCode</name><value><string>You are not allowed</string></value></member>'
        . "<member><name>faultString</name><value><string>$tb</string></value></member>"
        . '</struct></value></fault></methodResponse>';
    my $err = caught { Odoo::Transport::XMLRPC::decode_response($xml) };
    is( $err->fault_class, 'odoo.exceptions.AccessError', 'class recovered from traceback' );
    ok( $err->is_access_denied, 'categorised access' );
}

is( Odoo::Error::fault_class_from_text('plain words'), undef, 'no class in plain text' );
is( Odoo::Error::fault_class_from_text("odoo.exceptions.UserError: a\nodoo.exceptions.ValidationError: b"),
    'odoo.exceptions.ValidationError', 'last class in a chained traceback wins' );

{
    my $e = Odoo::Error->new( kind => 'transport', message => 'x' );
    is( $e->fault_category, undef, 'non-fault has no category' );
}

# --- HTTP policy ---------------------------------------------------------------

{
    my $http = Odoo::Transport::http_client( max_response_bytes => 1000 );
    is( $http->{max_redirect}, 0,    'redirects never followed' );
    is( $http->{max_size},     1000, 'size cap passed through' );
    ok( $http->{verify_SSL}, 'TLS verification on' );
    ok( !exists Odoo::Transport::http_client()->{max_size} || !defined Odoo::Transport::http_client()->{max_size},
        'no cap unless asked' );
}

{
    my $err = caught {
        Odoo::Transport::refuse_by_policy(
            { status => 302, headers => { location => 'https://elsewhere.example/' } }, 'jsonrpc x.y' );
    };
    isa_ok( $err, 'Odoo::Error', '302 dies' );
    ok( $err->is_refused, 'as refused' );
    is( $err->code, 'redirect', 'named redirect' );
    like( $err->message, qr/elsewhere\.example/, 'names the target' );
}

{
    my $err = caught {
        Odoo::Transport::refuse_by_policy(
            { status => 599, content => 'Size of response body exceeds the maximum allowed of 10' }, 'l' );
    };
    ok( $err && $err->is_refused, 'oversize refused' );
    is( $err->code, 'oversize', 'named oversize' );
}

ok( !caught { Odoo::Transport::refuse_by_policy( { status => 200 }, 'l' ) }, '200 passes' );
ok( !caught { Odoo::Transport::refuse_by_policy( { status => 599, content => 'connect failed' }, 'l' ) },
    'plain 599 left to the transport error path' );

# --- the client never retries a refusal ----------------------------------------

{
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect(
        Odoo::Error->new( kind => 'refused', code => 'redirect', message => 'redirect refused' ),
    );
    my $c = Odoo::Client->new(
        url => 'https://unused.example', db => 'd', login => 'l', api_key => 'k',
        transport => $mock, retries => [ 0, 0, 0 ],
    );
    my $err = caught { $c->version };
    ok( $err && $err->is_refused, 'refusal surfaces' );
    is( scalar @{ $mock->calls }, 1, 'and is not retried' );
}

done_testing;
