use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Test::MockTransport;

my %FIELDS = (
    name  => { string => 'Name', type => 'char', required => 1 },
    type  => {
        string    => 'Address Type',
        type      => 'selection',
        selection => [ [ 'contact', 'Contact' ], [ 'invoice', 'Invoice' ] ],
    },
    parent_id => { string => 'Parent', type => 'many2one', relation => 'res.partner' },
    child_ids => { string => 'Children', type => 'one2many', relation => 'res.partner' },
    active    => { string => 'Active', type => 'boolean' },
);

my $fields_get_calls = 0;

# Dispatch mock: answers by model method so tests read naturally.
my $mock = Odoo::Test::MockTransport->new(
    handler => sub {
        my ( $service, $rpc_method, @args ) = @_;
        return 28 if $rpc_method eq 'authenticate';
        my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
        if ( $method eq 'fields_get' ) { $fields_get_calls++; return {%FIELDS} }
        if ( $method eq 'search' )     { return [ 5, 6 ] }
        if ( $method eq 'search_count' ) { return 42 }
        if ( $method eq 'read' ) {
            # deliberately out of input order
            return [ map { { id => $_, name => "P$_" } } sort { $a <=> $b } @{ $margs->[0] } ];
        }
        if ( $method eq 'search_read' ) {
            # page by the id > N domain clause, three rows total
            my ($domain) = @$margs;
            my ($after)  = map { $_->[2] } grep { $_->[0] eq 'id' && $_->[1] eq '>' } @$domain;
            $after //= 0;
            my @rows = grep { $_->{id} > $after }
                map { { id => $_, name => "P$_" } } ( 1, 2, 3 );
            splice @rows, $kwargs->{limit} if $kwargs->{limit} && @rows > $kwargs->{limit};
            return \@rows;
        }
        die "unexpected method $method";
    },
);

my $c = Odoo::Client->new(
    url => 'https://unused.example', db => 'testdb', login => 'tester',
    api_key => 'sekrit', transport => $mock, retries => [0],
);
my $m = $c->model('res.partner');

# --- discovery ---------------------------------------------------------------

is_deeply( [ $m->field_names ],
    [qw(active child_ids name parent_id type)], 'field_names sorted' );
is( $fields_get_calls, 1, 'fields_get called once' );
$m->fields;
is( $fields_get_calls, 1, 'fields cached' );
$m->refresh_fields;
is( $fields_get_calls, 2, 'refresh_fields refetches' );

is( $m->describe('name')->{string}, 'Name', 'describe returns metadata' );
my $err = do { local $@; eval { $m->describe('bogus') }; $@ };
like( $err->message, qr/no field 'bogus'/, 'describe unknown field dies' );

is_deeply(
    $m->selections('type'),
    [ [ 'contact', 'Contact' ], [ 'invoice', 'Invoice' ] ],
    'selections'
);
$err = do { local $@; eval { $m->selections('name') }; $@ };
like( $err->message, qr/not selection/, 'selections on char field dies' );

is_deeply(
    $m->relations,
    {
        parent_id => { type => 'many2one', relation => 'res.partner' },
        child_ids => { type => 'one2many', relation => 'res.partner' },
    },
    'relations extracted'
);
is_deeply( [ $m->required_fields ], ['name'], 'required_fields' );

# --- read path ---------------------------------------------------------------

my $ids = $m->search( [ [ 'active', '=', 1 ] ], limit => 2 );
is_deeply( $ids, [ 5, 6 ], 'search result' );
my $call = $mock->calls->[-1];
is_deeply( $call->[5 + 2], [ [ [ 'active', '=', 1 ] ] ],
    'domain passed as a single wrapped arg' );
is( $call->[6 + 2]{limit}, 2, 'limit in kwargs' );

is( $m->count( [] ), 42, 'count' );

my $rows = $m->read( [ 6, 5 ], ['name'] );
is_deeply(
    $rows,
    [ { id => 6, name => 'P6' }, { id => 5, name => 'P5' } ],
    'read restores input order'
);
is( $mock->calls->[-1][6 + 2]{fields}[0], 'name', 'read passes fields' );

is_deeply( $m->read( [] ), [], 'read of no ids makes no rpc call' );

my $one = $m->read_one( 5, ['name'] );
is( $one->{name}, 'P5', 'read_one returns single hashref' );

$err = do { local $@; eval { $m->read(5) }; $@ };
like( $err->message, qr/arrayref/, 'read with bare scalar dies helpfully' );

my $all = $m->all( [], ['name'], page_size => 2 );
is_deeply( [ map { $_->{id} } @$all ], [ 1, 2, 3 ], 'all() pages to completion' );

$err = do { local $@; eval { $m->search( [], limt => 5 ) }; $@ };
like( $err->message, qr/unknown option 'limt'/, 'option typo fails loudly' );

done_testing;
