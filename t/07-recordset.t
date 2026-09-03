use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Test::MockTransport;

my %FIELDS = ( name => { string => 'Name', type => 'char', store => 1 } );
my @rpc;
my $mock = Odoo::Test::MockTransport->new(
    handler => sub {
        my ( $service, $rpc_method, @args ) = @_;
        return 28 if $rpc_method eq 'authenticate';
        my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
        push @rpc, [ $method, $margs, $kwargs ];
        return {%FIELDS} if $method eq 'fields_get';
        return [ 5, 6, 7 ] if $method eq 'search';
        return [ map { { id => $_, name => "P$_" } } @{ $margs->[0] } ]
            if $method eq 'read';
        return [ { id => 9, name => 'P9' } ] if $method eq 'search_read';
        die "unexpected method $method";
    },
);

my $c = Odoo::Client->new(
    url => 'https://unused.example', db => 'testdb', login => 'tester',
    api_key => 'sekrit', transport => $mock, retries => [0],
);
my $m = $c->model('res.partner');

sub reads { scalar grep { $_->[0] eq 'read' } @rpc }

# --- construction ------------------------------------------------------------

my $rs = $m->browse( [ 5, 6, 7 ] );
isa_ok( $rs, 'Odoo::RecordSet', 'browse arrayref' );
is( $rs->count, 3, 'count without RPC' );
is( reads(), 0, 'no read yet' );
ok( !$rs->is_empty, 'not empty' );

# --- prefetch ----------------------------------------------------------------

my @records = $rs->records;
is( reads(), 1, 'all rows in ONE read call' );
is_deeply( [ map { $_->id } @records ], [ 5, 6, 7 ], 'order kept' );
is( $records[1]->name, 'P6', 'records arrive pre-loaded' );
is( reads(), 1, 'still one read' );

# --- iteration ---------------------------------------------------------------

$rs->reset;
my @seen;
while ( my $r = $rs->next ) { push @seen, $r->id }
is_deeply( \@seen, [ 5, 6, 7 ], 'next walks the set' );
ok( !defined $rs->next, 'and stops' );
$rs->reset;
is( $rs->next->id, 5, 'reset rewinds' );

@seen = ();
$rs->each( sub { push @seen, $_[0]->name } );
is_deeply( \@seen, [qw(P5 P6 P7)], 'each' );

is( $rs->first->id, 5, 'first' );

# --- empty set ---------------------------------------------------------------

my $empty = $m->browse( [] );
ok( $empty->is_empty, 'empty set' );
is( $empty->count, 0, 'count 0' );
ok( !defined $empty->first, 'first is undef' );
ok( !defined $empty->next, 'next is undef' );
my $r = reads();
$empty->records;
is( reads(), $r, 'empty set never reads' );

# --- search_rs and find ------------------------------------------------------

my $found = $m->search_rs( [ [ 'x', '=', 1 ] ], limit => 3 );
is_deeply( $found->ids, [ 5, 6, 7 ], 'search_rs ids from search' );

my $one = $m->find( [ [ 'x', '=', 1 ] ] );
isa_ok( $one, 'Odoo::Record', 'find returns a record' );
is( $one->id, 9, 'find id' );
is( $one->name, 'P9', 'find pre-loads in the same RPC' );
is( $rpc[-1][0], 'search_read', 'find used one search_read' );
is( $rpc[-1][2]{limit}, 1, 'with limit 1' );

# --- refresh -----------------------------------------------------------------

$rs->refresh;
$rs->records;
is( reads(), 2, 'refresh drops the cache and reloads' );

done_testing;
