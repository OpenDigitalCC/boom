use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Commands qw(:all);
use Odoo::Test::MockTransport;

my %FIELDS = (
    name       => { string => 'Name', type => 'char', store => 1 },
    comment    => { string => 'Notes', type => 'text', store => 1 },
    date       => { string => 'Date', type => 'date', store => 1 },
    write_date => { string => 'Updated', type => 'datetime', store => 1 },
    image      => { string => 'Image', type => 'binary', store => 1 },
    kpi        => { string => 'KPI', type => 'integer', store => 0 },
    parent_id  => { string => 'Parent', type => 'many2one', relation => 'res.partner', store => 1 },
    child_ids  => { string => 'Children', type => 'one2many', relation => 'res.partner', store => 1 },
);

my %ROWS = (
    1 => { id => 1, name => 'Root',  comment => 'r', parent_id => 0,
           child_ids => [ 2, 3 ], date => '2026-09-01',
           write_date => '2026-09-03 10:30:00' },
    2 => { id => 2, name => 'Kid A', comment => 'a', parent_id => [ 1, 'Root' ],
           child_ids => [], date => 0, write_date => 0 },
    3 => { id => 3, name => 'Kid B', comment => 'b', parent_id => [ 1, 'Root' ],
           child_ids => [], date => 0, write_date => 0 },
);

my @rpc;    # [method, args, kwargs] per object call
my $mock = Odoo::Test::MockTransport->new(
    handler => sub {
        my ( $service, $rpc_method, @args ) = @_;
        return 28 if $rpc_method eq 'authenticate';
        my ( $db, $uid, $key, $model, $method, $margs, $kwargs ) = @args;
        push @rpc, [ $method, $margs, $kwargs ];
        return {%FIELDS} if $method eq 'fields_get';
        if ( $method eq 'read' ) {
            # honour the fields list, like the real server
            my @fields = @{ $kwargs->{fields} // [] };
            return [
                map {
                    my $r = $ROWS{$_};
                    @fields
                        ? { id => $r->{id}, map { $_ => $r->{$_} } @fields }
                        : {%$r};
                } @{ $margs->[0] }
            ];
        }
        return 1 if $method eq 'write';
        return 1 if $method eq 'unlink';
        return scalar @{ $margs->[0][0] } if $method eq 'search_count';
        die "unexpected method $method";
    },
);

my $c = Odoo::Client->new(
    url => 'https://unused.example', db => 'testdb', login => 'tester',
    api_key => 'sekrit', transport => $mock, retries => [0],
);
my $m = $c->model('res.partner');

sub reads { scalar grep { $_->[0] eq 'read' } @rpc }

# --- laziness and accessors --------------------------------------------------

my $rec = $m->browse(1);
is( reads(), 0, 'browse costs no RPC' );
is( $rec->id, 1, 'id known without loading' );

is( $rec->name, 'Root', 'field accessor reads' );
is( reads(), 1, 'first access loads the row' );
is( $rec->comment, 'r', 'second field from cache' );
is( reads(), 1, 'no second read' );

my ($read_call) = grep { $_->[0] eq 'read' } @rpc;
ok( !( grep { $_ eq 'image' } @{ $read_call->[2]{fields} } ),
    'binary field excluded from default load' );
ok( !( grep { $_ eq 'kpi' } @{ $read_call->[2]{fields} } ),
    'non-stored computed field excluded from default load' );
ok( !( grep { $_ eq 'child_ids' } @{ $read_call->[2]{fields} } ),
    'x2many excluded from default load' );
ok( ( grep { $_ eq 'name' } @{ $read_call->[2]{fields} } ),
    'stored scalar fields included' );

my $r_before = reads();
is_deeply( $rec->get('child_ids'), [ 2, 3 ], 'on-demand fetch of an excluded field' );
is( reads(), $r_before + 1, 'costs one single-field read' );
$rec->get('child_ids');
is( reads(), $r_before + 1, 'and is cached after that' );

# --- relations ---------------------------------------------------------------

my $kid = $m->browse(2);
my $parent = $kid->parent_id;
isa_ok( $parent, 'Odoo::Record', 'many2one traversal' );
is( $parent->id, 1, 'right target id, no fetch needed for it' );
ok( !defined $m->browse(1)->parent_id, 'empty many2one is undef' );

my $kids = $rec->child_ids;
isa_ok( $kids, 'Odoo::RecordSet', 'x2many traversal' );
is_deeply( $kids->ids, [ 2, 3 ], 'set knows its ids without loading' );

# --- get/set/save ------------------------------------------------------------

is( $rec->get('parent_id'), undef, 'an empty many2one is undef, not Odoo\'s false as 0' );

$rec->name('Renamed');
$rec->set( comment => 'edited' );
is_deeply( [ $rec->dirty ], [ 'comment', 'name' ], 'dirty tracks both' );
is( $rec->name, 'Renamed', 'read-your-writes before save' );

my $writes_before = scalar grep { $_->[0] eq 'write' } @rpc;
$rec->save;
my ($write) = grep { $_->[0] eq 'write' } @rpc;
is_deeply( $write->[1], [ [1], { name => 'Renamed', comment => 'edited' } ],
    'save writes exactly the dirty fields' );
is_deeply( [ $rec->dirty ], [], 'clean after save' );
$rec->save;
is( scalar( grep { $_->[0] eq 'write' } @rpc ), $writes_before + 1,
    'saving a clean record makes no RPC' );
is( $rec->name, 'Renamed', 'scalar change merged locally, no refetch' );

# --- relational writes -------------------------------------------------------

$rec->parent_id($kid);
is( $rec->get('parent_id'), 2, 'many2one set from a Record collapses to id' );
$rec->parent_id(3);
is( $rec->get('parent_id'), 3, 'many2one set from an id' );

$rec->child_ids( [ 2, $m->browse(3) ] );
is_deeply( $rec->get('child_ids'), [ [ 6, 0, [ 2, 3 ] ] ],
    'id/record list collapses to one x2m_set' );

$rec->child_ids( [ x2m_link(9), x2m_unlink(2) ] );
is_deeply( $rec->get('child_ids'), [ [ 4, 9, 0 ], [ 3, 2, 0 ] ],
    'command triplets pass through' );

my $err = do { local $@; eval { $rec->child_ids( [ 2, x2m_link(9) ] ) }; $@ };
like( $err->message, qr/ambiguous/, 'mixing ids and triplets refused' );

my $before = reads();
$rec->save;
is( $rec->{loaded}, 0, 'relational save invalidates the cached row' );
is( $rec->name, 'Root', 'next access refetches from server' );
is( reads(), $before + 1, 'exactly one refetch' );

# --- helpers -----------------------------------------------------------------

my $ts = $m->browse(1)->dt('write_date');
isa_ok( $ts, 'Time::Piece', 'dt inflates datetime' );
is( $ts->ymd, '2026-09-03', 'datetime value' );
is( $m->browse(1)->dt('date')->ymd, '2026-09-01', 'dt inflates plain date' );
ok( !defined $m->browse(2)->dt('date'), 'empty date is undef' );

my $hash = $m->browse(2)->to_hash;
is( $hash->{name}, 'Kid A', 'to_hash' );

ok( $m->browse(1)->has_field('name'), 'has_field yes' );
ok( !$m->browse(1)->has_field('bogus'), 'has_field no' );

$err = do { local $@; eval { $m->browse(1)->bogus }; $@ };
like( $err->message, qr/no method or field 'bogus'/, 'unknown accessor dies' );

# update = set + save
@rpc = ();
$m->browse(2)->update( { comment => 'x' } );
is_deeply( [ map { $_->[0] } @rpc ], ['write'], 'update writes without loading' );

# delete
$m->browse(3)->delete;
is( $rpc[-1][0], 'unlink', 'delete unlinks' );
is_deeply( $rpc[-1][1], [ [3] ], 'right id' );

done_testing;
