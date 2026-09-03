use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Error;
use Odoo::Test::MockTransport;

my %FIELDS = ( name => { string => 'Name', type => 'char', store => 1 } );

sub make_client {
    my (%behaviour) = @_;
    my @calls;
    my $mock = Odoo::Test::MockTransport->new(
        handler => sub {
            my ( $service, $rpc_method, @args ) = @_;
            return { server_version => $behaviour{server_version} // '16.0-20250909' }
                if $rpc_method eq 'version';
            return 28 if $rpc_method eq 'authenticate';
            my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
            push @calls, $method;
            return {%FIELDS} if $method eq 'fields_get';
            if ( $method eq 'name_get' ) {
                die Odoo::Error->new(
                    kind    => 'fault',
                    message => "AttributeError: 'res.partner' object has no attribute 'name_get'",
                ) if $behaviour{no_name_get};
                return [ map { [ $_, "via name_get $_" ] } @{ $margs->[0] } ];
            }
            return [ map { { id => $_, display_name => "via read $_" } } @{ $margs->[0] } ]
                if $method eq 'read';
            return { active => 1, type => 'contact' } if $method eq 'default_get';
            die "unexpected method $method";
        },
    );
    my $c = Odoo::Client->new(
        url => 'https://unused.example', db => 'testdb', login => 'tester',
        api_key => 'sekrit', transport => $mock, retries => [0],
    );
    return ( $c, \@calls );
}

# --- server_series -----------------------------------------------------------

for my $case (
    [ '16.0-20250909' => 16 ],
    [ '17.0+e'        => 17 ],
    [ '20.0'          => 20 ],
) {
    my ($c) = make_client( server_version => $case->[0] );
    is( $c->server_series, $case->[1], "series $case->[1] from '$case->[0]'" );
}
{
    my ($c) = make_client( server_version => 'saas~x' );
    my $err = do { local $@; eval { $c->server_series }; $@ };
    like( $err->message, qr/cannot parse/, 'unparseable version dies clearly' );
}

# --- name_get: native on 16-era servers --------------------------------------

{
    my ( $c, $calls ) = make_client();
    my $pairs = $c->model('res.partner')->name_get( [ 3, 4 ] );
    is_deeply(
        $pairs,
        [ [ 3, 'via name_get 3' ], [ 4, 'via name_get 4' ] ],
        'native name_get used when the server has it'
    );
}

# --- name_get: removed on 17+ ------------------------------------------------

{
    my ( $c, $calls ) = make_client( no_name_get => 1 );
    my $m     = $c->model('res.partner');
    my $pairs = $m->name_get( [ 3, 4 ] );
    is_deeply(
        $pairs,
        [ [ 3, 'via read 3' ], [ 4, 'via read 4' ] ],
        'fallback reads display_name, same shape'
    );
    @$calls = ();
    $m->name_get( [5] );
    is_deeply( $calls, ['read'],
        'removal remembered per client - no second name_get attempt' );
}

# --- unrelated faults are not swallowed --------------------------------------

{
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect( 28,
        Odoo::Error->new( kind => 'fault', message => 'Access Denied' ) );
    my $c = Odoo::Client->new(
        url => 'https://unused.example', db => 'testdb', login => 'tester',
        api_key => 'sekrit', transport => $mock, retries => [0],
    );
    my $err = do {
        local $@;
        eval { $c->model('res.partner')->name_get( [1] ) };
        $@;
    };
    like( $err->message, qr/Access Denied/,
        'a fault that is not about name_get propagates' );
}

# --- defaults ----------------------------------------------------------------

{
    my ( $c, $calls ) = make_client();
    my $d = $c->model('res.partner')->defaults;
    is( $d->{type}, 'contact', 'defaults returns the server suggestions' );
}

done_testing;
