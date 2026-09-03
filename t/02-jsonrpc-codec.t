use strict;
use warnings;
use Test::More;
use JSON::PP ();

use Odoo::Transport::JSONRPC;

my $t = Odoo::Transport::JSONRPC->new( url => 'https://unused.example' );

{
    my $body = $t->encode_request( 'common', 'version' );
    my $data = JSON::PP->new->decode($body);
    is( $data->{jsonrpc}, '2.0', 'jsonrpc 2.0 envelope' );
    is( $data->{method},  'call', 'method call' );
    is( $data->{params}{service}, 'common',  'service' );
    is( $data->{params}{method},  'version', 'rpc method' );
    is_deeply( $data->{params}{args}, [], 'no args' );
    is( $data->{id}, 1, 'first id' );

    my $data2 = JSON::PP->new->decode(
        $t->encode_request( 'object', 'execute_kw', 'db', 7, 'k' ) );
    is( $data2->{id}, 2, 'id increments' );
    is_deeply( $data2->{params}{args}, [ 'db', 7, 'k' ], 'args in order' );
}

{
    my $r = $t->decode_response(
        '{"jsonrpc":"2.0","id":3,"result":{"uid":28,"flag":true,"off":false}}');
    is( $r->{uid}, 28, 'result passthrough' );
    is( $r->{flag}, 1, 'true decodes to plain 1' );
    is( $r->{off},  0, 'false decodes to plain 0' );
    ok( !ref $r->{flag}, 'boolean is not an object' );
}

{
    my $err = do {
        local $@;
        eval {
            $t->decode_response(
                '{"jsonrpc":"2.0","id":4,"error":{"code":200,'
              . '"message":"Odoo Server Error",'
              . '"data":{"message":"Object res.bogus doesn\'t exist"}}}' );
        };
        $@;
    };
    isa_ok( $err, 'Odoo::Error', 'error member dies' );
    ok( $err->is_fault, 'kind fault' );
    like( $err->message, qr/res\.bogus/, 'inner data message included' );
}

{
    my $err = do {
        local $@;
        eval { $t->decode_response('<html>access request page</html>') };
        $@;
    };
    isa_ok( $err, 'Odoo::Error', 'HTML page dies' );
    ok( $err->is_transport, 'as transport error' );
    like( $err->message, qr/access request page/, 'response peek included' );
}

done_testing;
