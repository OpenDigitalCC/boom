use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Test::MockTransport;

my %FIELDS = (
    name   => { string => 'Name', type => 'char', store => 1 },
    email  => { string => 'Email', type => 'char', store => 1 },
);

sub make_client {
    my (%extra) = @_;
    my $mock = Odoo::Test::MockTransport->new(
        handler => sub {
            my ( $service, $rpc_method, @args ) = @_;
            return 28 if $rpc_method eq 'authenticate';
            my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
            return {%FIELDS} if $method eq 'fields_get';
            return [ { id => 1, name => 'acme', email => 'x@y' } ]
                if $method eq 'read';
            die "unexpected method $method";
        },
    );
    return Odoo::Client->new(
        url => 'https://unused.example', db => 'testdb', login => 'tester',
        api_key => 'sekrit', transport => $mock, retries => [0],
        %extra,
    );
}

{
    my $c   = make_client( overlay => 'My::Overlay' );
    my $rec = $c->model('res.partner')->browse(1);

    isa_ok( $rec, 'My::Overlay::ResPartner', 'record inherits the overlay' );
    isa_ok( $rec, 'Odoo::Record', 'and the base' );

    is( $rec->display_label, 'acme!', 'overlay business method works' );
    is( $rec->name, 'ACME', 'overlay method shadows the field accessor' );
    is( $rec->get('name'), 'acme', 'shadowed field still reachable via get' );
    is( $rec->email, 'x@y', 'other fields keep their accessors' );
}

{
    # model with no overlay class present: plain records, no error
    my $c   = make_client( overlay => 'My::Overlay' );
    my $rec = $c->model('res.users')->browse(1);
    ok( !$rec->isa('My::Overlay::ResUsers'), 'missing overlay class is fine' );
    is( $rec->name, 'acme', 'field accessor unaffected' );
}

{
    # no overlay configured at all
    my $c   = make_client();
    my $rec = $c->model('res.partner')->browse(1);
    is( $rec->name, 'acme', 'without overlay the field accessor answers' );
}

# camelization mapping
is( Odoo::Model::_camelize('sale.order.line'), 'SaleOrderLine',
    'dots and underscores camelize' );
is( Odoo::Model::_camelize('res.partner'), 'ResPartner', 'simple case' );
is( Odoo::Model::_camelize('account_move'), 'AccountMove', 'underscore only' );

done_testing;
