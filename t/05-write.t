use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Commands qw(:all);
use Odoo::Test::MockTransport;

# --- command grammar ---------------------------------------------------------

is_deeply( x2m_create( { name => 'x' } ), [ 0, 0, { name => 'x' } ], 'create triplet' );
is_deeply( x2m_update( 7, { name => 'y' } ), [ 1, 7, { name => 'y' } ], 'update triplet' );
is_deeply( x2m_delete(7), [ 2, 7, 0 ], 'delete triplet' );
is_deeply( x2m_unlink(7), [ 3, 7, 0 ], 'unlink triplet' );
is_deeply( x2m_link(7),   [ 4, 7, 0 ], 'link triplet' );
is_deeply( x2m_clear(),   [ 5, 0, 0 ], 'clear triplet' );
is_deeply( x2m_set( [ 7, 8 ] ), [ 6, 0, [ 7, 8 ] ], 'set triplet' );
is_deeply( x2m_set( [] ), [ 6, 0, [] ], 'set of nothing empties the field' );
is_deeply( x2m_update( '7', { a => 1 } )->[1], 7, 'stringy id normalised to int' );

for my $bad (
    [ 'x2m_create without hashref', sub { x2m_create('name') } ],
    [ 'x2m_link with undef',        sub { x2m_link(undef) } ],
    [ 'x2m_link with float',        sub { x2m_link(7.5) } ],
    [ 'x2m_set with non-int id',    sub { x2m_set( ['x'] ) } ],
) {
    my ( $label, $code ) = @$bad;
    my $err = do { local $@; eval { $code->() }; $@ };
    isa_ok( $err, 'Odoo::Error', "$label dies" );
}

# signature arity catches this before our validation can - a plain
# Perl death, but still a loud one
{
    my $err = do { local $@; eval { x2m_set( 7, 8 ) }; $@ };
    ok( $err, 'x2m_set with a bare list dies (signature arity)' );
}

# --- model write methods -----------------------------------------------------

my $mock = Odoo::Test::MockTransport->new(
    handler => sub {
        my ( $service, $rpc_method, @args ) = @_;
        return 28 if $rpc_method eq 'authenticate';
        my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
        return 101 if $method eq 'create' && ref $margs->[0] eq 'HASH';
        return [ 101, 102 ] if $method eq 'create';
        return 1   if $method eq 'write';
        return 1   if $method eq 'unlink';
        return 202 if $method eq 'copy';
        die "unexpected method $method";
    },
);

my $c = Odoo::Client->new(
    url => 'https://unused.example', db => 'testdb', login => 'tester',
    api_key => 'sekrit', transport => $mock, retries => [0],
);
my $m = $c->model('res.partner');

sub last_call { $mock->calls->[-1] }
sub last_args { last_call()->[7] }

{
    my $vals = {
        name      => 'ACME',
        child_ids => [ x2m_create( { name => 'Billing' } ), x2m_link(42) ],
    };
    my $id = $m->create($vals);
    is( $id, 101, 'create returns id' );
    is( last_call()->[6], 'create', 'create method on wire' );
    is_deeply( last_args(), [$vals], 'vals passed as single arg, commands intact' );
}

{
    my $ids = $m->create( [ { name => 'A' }, { name => 'B' } ] );
    is_deeply( $ids, [ 101, 102 ], 'batch create returns ids' );
    is_deeply( last_args(), [ [ { name => 'A' }, { name => 'B' } ] ],
        'batch vals passed through' );
}

{
    ok( $m->write( 5, { name => 'Renamed' } ), 'write single id' );
    is_deeply( last_args(), [ [5], { name => 'Renamed' } ],
        'single id wrapped for the wire' );

    $m->write( [ 5, 6 ], { active => \0 } );
    is_deeply( last_args(), [ [ 5, 6 ], { active => \0 } ], 'write id list' );
}

{
    ok( $m->unlink(9), 'unlink single id' );
    is_deeply( last_args(), [ [9] ], 'unlink wraps id' );
    $m->unlink( [ 9, 10 ] );
    is_deeply( last_args(), [ [ 9, 10 ] ], 'unlink id list' );
}

{
    my $rec = $m->create_record( { name => 'ACME' } );
    isa_ok( $rec, 'Odoo::Record', 'create_record returns a record' );
    is( $rec->id, 101, 'with the new id' );

    my $rs = $m->create_record( [ { name => 'A' }, { name => 'B' } ] );
    isa_ok( $rs, 'Odoo::RecordSet', 'batch create_record returns a set' );
    is_deeply( $rs->ids, [ 101, 102 ], 'set ids' );
}

{
    is( $m->copy( 7, { name => 'Clone' } ), 202, 'copy returns new id' );
    is_deeply( last_args(), [ [7] ], 'copy targets one id' );
    is_deeply( last_call()->[8]{default}, { name => 'Clone' },
        'defaults in kwargs' );
}

for my $bad (
    [ 'create with scalar',   sub { $m->create('name') } ],
    [ 'write with undef vals', sub { $m->write( 5, undef ) } ],
    [ 'write with hash ids',  sub { $m->write( {}, {} ) } ],
    [ 'unlink with undef',    sub { $m->unlink(undef) } ],
    [ 'write option typo',    sub { $m->write( 5, {}, contxt => {} ) } ],
) {
    my ( $label, $code ) = @$bad;
    my $err = do { local $@; eval { $code->() }; $@ };
    isa_ok( $err, 'Odoo::Error', "$label dies" );
}

done_testing;
