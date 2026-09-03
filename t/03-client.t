use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Error;
use Odoo::Test::MockTransport;

sub client_with {
    my ($mock, %extra) = @_;
    return Odoo::Client->new(
        url       => 'https://unused.example',
        db        => 'testdb',
        login     => 'tester',
        api_key   => 'sekrit',
        transport => $mock,
        retries   => [ 0, 0, 0 ],
        %extra,
    );
}

{
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect(28);    # authenticate
    $mock->expect( [ 1, 2 ] );    # search

    my $c = client_with( $mock, context => { lang => 'en_GB' } );
    is( $c->uid, 28, 'lazy authenticate returns uid' );
    is( $c->uid, 28, 'uid cached' );

    my $ids = $c->execute_kw( 'res.partner', 'search', [ [] ], { limit => 2 } );
    is_deeply( $ids, [ 1, 2 ], 'result passthrough' );

    my $calls = $mock->calls;
    is( scalar @$calls, 2, 'exactly two transport calls' );
    is_deeply(
        $calls->[0],
        [ 'common', 'authenticate', 'testdb', 'tester', 'sekrit', {} ],
        'authenticate wire args'
    );
    is_deeply(
        $calls->[1],
        [   'object', 'execute_kw', 'testdb', 28, 'sekrit',
            'res.partner', 'search', [ [] ],
            { limit => 2, context => { lang => 'en_GB' } },
        ],
        'execute_kw wire args with default context merged'
    );
}

{
    # call-site context wins over the default
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect( 28, 'ok' );
    my $c = client_with( $mock, context => { lang => 'en_GB', tz => 'UTC' } );
    $c->execute_kw( 'res.partner', 'read', [ [1] ],
        { context => { lang => 'de_DE' } } );
    my $kw = $mock->calls->[-1][-1];
    is_deeply(
        $kw->{context},
        { lang => 'de_DE', tz => 'UTC' },
        'call context overrides default per key'
    );
}

{
    # authentication failure: server answers false
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect(0);
    my $c   = client_with($mock);
    my $err = do { local $@; eval { $c->uid }; $@ };
    isa_ok( $err, 'Odoo::Error', 'failed auth dies' );
    like( $err->message, qr/authentication failed/, 'clear message' );
    unlike( $err->message, qr/sekrit/, 'key never appears in errors' );
}

{
    # transport errors walk the retry ladder; then succeed
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect(
        Odoo::Error->new( kind => 'transport', message => 'conn reset' ),
        Odoo::Error->new( kind => 'transport', message => 'conn reset' ),
        { server_version => '16.0' },
    );
    my $c = client_with($mock);
    is( $c->version->{server_version}, '16.0', 'succeeds on third attempt' );
    is( scalar @{ $mock->calls }, 3, 'two retries happened' );
}

{
    # ladder exhausted -> last transport error surfaces
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect(
        map { Odoo::Error->new( kind => 'transport', message => "fail $_" ) }
            1 .. 3 );
    my $c   = client_with($mock);
    my $err = do { local $@; eval { $c->version }; $@ };
    like( $err->message, qr/fail 3/, 'last error after ladder exhausted' );
    is( scalar @{ $mock->calls }, 3, 'ladder length respected' );
}

{
    # faults are never retried
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect( Odoo::Error->new( kind => 'fault', message => 'Access Denied' ) );
    my $c   = client_with($mock);
    my $err = do { local $@; eval { $c->version }; $@ };
    ok( $err->is_fault, 'fault surfaces' );
    is( scalar @{ $mock->calls }, 1, 'no retry on fault' );
}

{
    # config validation
    my $err = do {
        local $@;
        eval { Odoo::Client->new( url => 'x', db => 'y', login => 'z' ) };
        $@;
    };
    like( $err->message, qr/api_key/, 'missing credential rejected' );

    $err = do {
        local $@;
        eval {
            Odoo::Client->new(
                url => 'x', db => 'y', login => 'z',
                api_key => 'k', transport => 'carrier-pigeon',
            );
        };
        $@;
    };
    like( $err->message, qr/unknown transport/, 'unknown transport rejected' );
}

{
    # verify_credentials: uid on success, undef on refusal, no session impact
    my $mock = Odoo::Test::MockTransport->new;
    $mock->expect( 42, 0 );
    my $c = client_with($mock);
    is( $c->verify_credentials( 'alice', 'her-password' ), 42,
        'good credentials return uid' );
    is( $c->verify_credentials( 'alice', 'wrong' ), undef,
        'refusal returns undef, no exception' );
    is_deeply(
        $mock->calls->[0],
        [ 'common', 'authenticate', 'testdb', 'alice', 'her-password', {} ],
        'verification wire args'
    );
    ok( !exists $c->{uid}, 'client session uid untouched by verification' );

    $mock->expect(7);
    is( $c->verify_credentials( 'bob', 'pw', db => 'otherdb' ), 7,
        'db override' );
    is( $mock->calls->[-1][2], 'otherdb', 'override reaches the wire' );
}

{
    # model handle cache
    my $mock = Odoo::Test::MockTransport->new;
    my $c    = client_with($mock);
    my $m1   = $c->model('res.partner');
    my $m2   = $c->model('res.partner');
    is( "$m1", "$m2", 'model handles cached per name' );
    is( $m1->name, 'res.partner', 'handle knows its model' );
}

done_testing;
