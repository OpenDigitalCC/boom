use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();
use lib 't/lib';

use Odoo::Client;
use Odoo::Test::MockTransport;

# lab-36 O-24 and O-25: search_count is Odoo's name for count; an id that was a Perl hash key (a string of digits)
# is sent as a number in a domain's value for id or a relational field, and in the ids of a plan's change; a value
# that is no id there is refused by name.

my %FIELDS = (
    name       => { string => 'Name',    type => 'char',     store => 1 },
    parent_id  => { string => 'Parent',  type => 'many2one', relation => 'res.partner', store => 1 },
    child_ids  => { string => 'Kids',    type => 'one2many', relation => 'res.partner', store => 1 },
    category_id => { string => 'Tags',   type => 'many2many', relation => 'res.partner.category', store => 1 },
    ref        => { string => 'Ref',     type => 'char',     store => 1 },
);
my @rpc;
my $mock = Odoo::Test::MockTransport->new( handler => sub ( $service, $rpc_method, @args ) {
    return 28 if $rpc_method eq 'authenticate';
    my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
    push @rpc, [ $method, $margs, $kwargs ];
    return {%FIELDS} if $method eq 'fields_get';
    return 3 if $method eq 'search_count';
    return [] if $method =~ /\A(?:search|search_read|read_group)\z/;
    die "unexpected $method";
} );
my $c = Odoo::Client->new( url => 'https://unused.example', db => 'testdb', login => 'tester', api_key => 'k', transport => $mock, retries => [0] );
my $m = $c->model('res.partner');
my $J = JSON::PP->new->canonical;
sub sent_domain { my @s = grep { $_->[0] =~ /\Asearch/ } @rpc; return $s[-1][1][0] }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# ---- O-24
is( $m->search_count( [ [ 'name', '=', 'x' ] ] ), 3, 'search_count answers' );
is( $m->count( [] ), 3, 'count answers the same' );
is( $rpc[-2][0], 'search_count', 'both are the server search_count' );

# ---- O-25: strings, integers
$m->search( [ [ 'id', 'in', [ '4', 5, '006' ] ] ] );
is( $J->encode( sent_domain() ), '[["id","in",[4,5,6]]]', 'id in: digit strings go as numbers' );
my %h = ( 7 => 1, 8 => 1 );
$m->search_read( [ [ 'id', 'in', [ sort keys %h ] ] ], ['name'] );
is( $J->encode( sent_domain() ), '[["id","in",[7,8]]]', 'keys of a hash (strings) go as numbers' );
$m->search( [ [ 'id', '=', '9' ] ] );
is( $J->encode( sent_domain() ), '[["id","=",9]]', 'id = a digit string' );
$m->count( [ [ 'parent_id', '=', '12' ] ] );
is( $J->encode( sent_domain() ), '[["parent_id","=",12]]', 'many2one = a digit string (type from fields_get)' );
$m->search( [ [ 'child_ids', 'in', [ '1', '2' ] ], [ 'category_id', 'not in', ['3'] ] ] );
is( $J->encode( sent_domain() ), '[["child_ids","in",[1,2]],["category_id","not in",[3]]]', 'one2many and many2many lists' );
$m->search( [ '|', [ 'name', '=', '5' ], [ 'parent_id', 'in', ['5'] ] ] );
is( $J->encode( sent_domain() ), '["|",["name","=","5"],["parent_id","in",[5]]]', 'a plain char field keeps its string; operators pass' );
$m->search( [ [ 'ref', 'in', [ '1', '2' ] ] ] );
is( $J->encode( sent_domain() ), '[["ref","in",["1","2"]]]', 'a char field is never converted' );
$m->search( [ [ 'parent_id', '=', 'Azure' ] ] );
is( $J->encode( sent_domain() ), '[["parent_id","=","Azure"]]', 'a many2one named by text is left for Odoo' );
$m->search_read( [ [ 'id', 'in', [ 1, 2 ] ] ] );
is( $J->encode( sent_domain() ), '[["id","in",[1,2]]]', 'integers are as they were' );
$m->read_group( [ [ 'id', 'in', ['3'] ] ], ['name'], ['name'] );
is( $J->encode( $rpc[-1][1][0] ), '[["id","in",[3]]]', 'read_group too' );

# ---- O-25: refusals name the field and the value
for my $case (
    [ [ [ 'id', 'in', [ 1, 'abc' ] ] ], 'id', 'abc' ],
    [ [ [ 'id', '=', 'x1' ] ], 'id', 'x1' ],
    [ [ [ 'parent_id', 'in', [ 'Azure' ] ] ], 'parent_id', 'Azure' ],
    [ [ [ 'category_id', 'in', [ '1.5' ] ] ], 'category_id', '1.5' ],
) {
    my $e = caught { $m->search( $case->[0] ) };
    ok( $e, "refused: $case->[1] $case->[2]" ) or next;
    is( $e->kind, 'usage', 'usage' );
    like( $e->message, qr/value for '\Q$case->[1]\E'.*got '\Q$case->[2]\E'/, 'names the field and the value' );
}
my $before = @rpc;
caught { $m->search( [ [ 'id', 'in', ['zz'] ] ] ) };
is( scalar( grep { $_->[0] eq 'search' } @rpc[ $before .. $#rpc ] ), 0, 'nothing was sent for a refused domain' );

# ---- ids of a plan's change
require Odoo::Ops::Plan;
my $plan = Odoo::Ops::Plan->new( op => 't.x', instance => { url => 'u', db => 'd' } );
$plan->add( bucket => 'b', action => 'call', model => 'res.partner', method => 'm', ids => [ '4', 5 ], key => 'k' );
is_deeply( $plan->changes->[0]{ids}, [ 4, 5 ], 'a call: digit strings in ids become numbers' );
like( $J->encode( $plan->changes->[0]{ids} ), qr/\A\[4,5\]\z/, '... and encode as numbers' );
$plan->add( bucket => 'b', action => 'write', model => 'res.partner', id => '9', vals => { name => 'n' }, key => 'w' );
is( $plan->changes->[1]{id}, 9, 'a write: the id' );
my $e = caught { $plan->add( bucket => 'b', action => 'call', model => 'res.partner', method => 'm', ids => [ 'abc' ], key => 'bad' ) };
is( $e && $e->kind, 'usage', 'a non-numeric id in ids is refused' );
like( $e->message, qr/ids must be record ids.*'abc'/, '... naming the value' );

done_testing;
