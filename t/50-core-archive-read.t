use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# core.archive, core.unarchive and core.read on a fake: archive through Odoo's own
# action (never a write of active), the holds, the read-back, the undo by revert,
# and the plain read (many2one folding, schema, limit, archived, refusals by name).

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.partner' => { id => { type => 'integer', store => 1 }, name => $c->(), ref => $c->(), active => { type => 'boolean', store => 1 },
        parent_id => { type => 'many2one', relation => 'res.partner', store => 1 },
        state => { type => 'selection', store => 1, selection => [ [ draft => 'Draft' ], [ done => 'Done' ] ] },
        display_name => { type => 'char', store => 0 } },
    'res.country' => { id => { type => 'integer', store => 1 }, display_name => $c->(), name => $c->() },     # no active field
);
sub make_fake () {
    my $f = Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'res.partner' => [
            { id => 1, ref => 'C001', name => 'ACME Ltd', display_name => 'ACME Ltd' },
            { id => 2, ref => 'C002', name => 'Old Co', display_name => 'Old Co', active => 0 },
            { id => 3, ref => 'DUP',  name => 'One', display_name => 'One' },
            { id => 4, ref => 'DUP',  name => 'Two', display_name => 'Two', parent_id => 1 },
        ],
        'res.country' => [ { id => 1, name => 'Narnia', display_name => 'Narnia' } ],
    } );
    return $f;
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ($fake, $plan) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub hold ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub active ($fake, $id) { $fake->record( 'res.partner', $id )->{active} }

ok( $reg->class_for($_), "$_ is registered" ) for qw(core.archive core.unarchive core.read);
ok( $reg->class_for('core.archive')->writes && $reg->class_for('core.unarchive')->writes, 'archive and unarchive are writes' );
ok( !$reg->class_for('core.read')->writes, 'core.read is a read' );

# ---- core.archive -------------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.archive', model => 'res.partner', record => 'ref=C001' );
    is_deeply( $plan->buckets, { archive => 1 }, 'one record found by field=value: one archive change' );
    my $ch = $plan->changes->[0];
    is( $ch->{action}, 'custom', 'a custom change (Odoo\'s action, not a write)' );
    is( $ch->{vals}{method}, 'action_archive', 'through action_archive' );
    is( $ch->{line}, 'res.partner 1 (ACME Ltd): active -> archived', 'the plan names the record and the state change' );
    is( $plan->summary->{lines}[0], $ch->{line}, 'and the summary carries the line' );
    is( active( $f, 1 ), 1, 'planning wrote nothing' );
    is_deeply( $plan->scope->{'res.partner'}, [qw(action_archive action_unarchive read search_read)], q(the apply scope is the two actions, read and search_read: a revert uses the other) );

    my ( $res, $dir ) = go( $f, $plan );
    is( active( $f, 1 ), 0, 'applied: the record is archived' );
    my $h = $res->to_hash;
    is( $h->{counts}{done}, 1, 'one change done' );
    is( $h->{verified}, 1, 'and verified by the read-back of active' );
    is_deeply( [ map { $_->{kind} } @{ $h->{custom} } ], ['archive'], 'labelled archive' );
    is( scalar( @{ $f->object_calls(q(write)) } ), 0, q(active was never written) );
    is( scalar( @{ $f->object_calls(q(action_archive)) } ), 1, q(action_archive was called once) );

    # the revert: action_unarchive
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    is_deeply( $undo->buckets, { 'undo-unarchive' => 1 }, 'a revert plans the opposite action' );
    is( $undo->changes->[0]{vals}{method}, 'action_unarchive', 'action_unarchive' );
    ok( ( grep { $_ eq 'action_unarchive' } @{ $undo->scope->{'res.partner'} } ), 'and its scope names it' );
    my $udir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $udir;
    my $ures = Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $undo, dir => $udir );
    is( active( $f, 1 ), 1, 'the revert brought the record back' );
    is( $ures->to_hash->{counts}{done}, 1, 'done' );
}
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.archive', model => 'res.partner', ids => '1,2,3,99,3' );
    is( $plan->input_count, 4, 'ids are counted once each' );
    is_deeply( $plan->buckets, { archive => 2, already => 1, 'unknown-record' => 1 }, 'archive 1 and 3; 2 already; 99 unknown' );
    like( hold( $plan, 'already' )->{reason}, qr/^res\.partner 2 \(Old Co\) is archived already/, 'already names the record' );
    like( hold( $plan, 'unknown-record' )->{reason}, qr/no res\.partner has id 99/, 'unknown names the id' );
    my ($res) = go( $f, $plan );
    is( join( ',', map { active( $f, $_ ) } 1 .. 4 ), '0,0,0,1', 'the two are archived, the rest as they were' );

    my $none = run_op( $f, 'core.archive', model => 'res.partner', record => 'ref=NOPE' );
    is_deeply( $none->buckets, { 'unknown-record' => 1 }, 'a field=value matching nothing is unknown-record' );
    like( caught { run_op( $f, 'core.archive', model => 'res.partner', record => 'ref=DUP' ) }, qr/ref=DUP matches res\.partner records 3, 4/, 'a value matching two is refused, naming both' );
    my $nf = run_op( $f, 'core.archive', model => 'res.country', ids => '1' );
    is_deeply( $nf->buckets, { 'no-active-field' => 1 }, 'a model with no active field is held' );
    like( hold( $nf, 'no-active-field' )->{reason}, qr/res\.country 1 \(.*\): res\.country has no active field/, 'naming the model' );
    like( caught { run_op( $f, 'core.archive', model => 'res.partner' ) }, qr/give exactly one of record and ids/, 'a call naming no record is a usage error' );
    like( caught { run_op( $f, 'core.archive', model => 'res.partner', record => 'x', ids => '1' ) }, qr/exactly one/, 'and both' );
    like( caught { run_op( $f, 'core.archive', model => 'res.partner', ids => 'a' ) }, qr/ids must be whole numbers, got 'a'/, 'ids are numbers' );
    $f->no_such_model('nope.model');
    my $na = caught { run_op( $f, 'core.archive', model => 'nope.model', ids => '1' ) };
    like( $na, qr/no model 'nope\.model' on this server/, 'a model the server does not have is named' );
    is( $na->code, 'not-applicable', 'and is not applicable here' );
    like( caught { run_op( $f, 'core.archive', model => 'res.partner', record => 'colour=red' ) }, qr/res\.partner has no field 'colour'/, 'and an unknown field' );
}

# ---- core.unarchive -----------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.unarchive', model => 'res.partner', ids => '1,2' );
    is_deeply( $plan->buckets, { unarchive => 1, already => 1 }, 'the archived one comes back, the active one is already' );
    is( $plan->changes->[1]{line} // $plan->changes->[0]{line}, 'res.partner 2 (Old Co): archived -> active', 'the line says so' );
    my ( $res, $dir ) = go( $f, $plan );
    is( active( $f, 2 ), 1, 'unarchived through action_unarchive' );
    is( $res->to_hash->{verified}, 1, 'verified' );
    is_deeply( [ map { $_->{kind} } @{ $res->to_hash->{custom} } ], ['unarchive'], 'the journal labels the change unarchive, not archive' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    is( $undo->changes->[0]{vals}{method}, 'action_archive', 'its revert archives' );
    is( $undo->changes->[0]{kind}, 'archive', 'and is labelled archive' );
    my $udir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $udir;
    Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $undo, dir => $udir );
    is( active( $f, 2 ), 0, 'archived again' );
}

# ---- a method that does not take is not verified ---------------------------------------
{
    my $f = make_fake();
    $f->{methods}{'res.partner.action_archive'} = sub { 1 };    # Odoo said yes and did nothing
    my $plan = run_op( $f, 'core.archive', model => 'res.partner', ids => '1' );
    my ($res) = go( $f, $plan );
    is( $res->to_hash->{not_verified}, 1, 'active did not read back as false: not verified' );
}

# ---- core.read ------------------------------------------------------------------------
{
    my $f = make_fake();
    my $r = run_op( $f, 'core.read', model => 'res.partner' );
    is( $r->{count}, 3, 'the default read leaves the archived out' );
    is_deeply( [ sort keys %{ $r->{rows}[0] } ], [qw(display_name id state)], 'default fields: id, display_name and the model\'s state' );
    is_deeply( [ sort keys %{ $r->{fields} } ], [qw(display_name id state)], 'the fields block describes them' );
    is_deeply( $r->{fields}{state}{values}, [qw(draft done)], 'with the selection values' );
    $r = run_op( $f, 'core.read', model => 'res.country' );
    is_deeply( [ sort keys %{ $r->{rows}[0] } ], [qw(display_name id)], 'no state on a model with none' ) if $fields{'res.country'}{display_name};
    $r = run_op( $f, 'core.read', model => 'res.partner', fields => 'name,parent_id', ids => '4,1' );
    is( $r->{count}, 2, 'ids narrow the read' );
    my ($four) = grep { $_->{id} == 4 } @{ $r->{rows} };
    is( $four->{parent_id}, 1, 'a many2one is its id' );
    is( $four->{parent_id_name}, 'ACME Ltd', 'and its label beside it' );
    my ($one) = grep { $_->{id} == 1 } @{ $r->{rows} };
    ok( !defined $one->{parent_id} && !defined $one->{parent_id_name}, 'an empty many2one is null twice' );
    is( $r->{fields}{parent_id}{relation}, 'res.partner', 'the schema names the comodel' );
    $r = run_op( $f, 'core.read', model => 'res.partner', fields => 'name', archived => 1 );
    is( $r->{count}, 4, 'archived=1 includes the inactive' );
    $r = run_op( $f, 'core.read', model => 'res.partner', fields => 'name', domain => [ [ 'ref', '=', 'C002' ] ], archived => 1 );
    is( $r->{rows}[0]{name}, 'Old Co', 'a domain' );
    $r = run_op( $f, 'core.read', model => 'res.partner', fields => 'name', limit => 2 );
    is( $r->{count}, 2, 'limit' );
    ok( $r->{limit_reached}, 'and says the limit was reached' );
    is( $r->{limit_reached} ? 1 : 0, 1, 'flag' );

    my $e = caught { run_op( $f, 'core.read', model => 'res.partner', fields => 'name,colour' ) };
    like( $e, qr/res\.partner has no field 'colour'/, 'an unknown field is named' );
    like( $e->fix, qr/oom-ops describe core\.read.*fields_get/, 'with a fix naming describe and fields_get' );
    is( $e->kind, 'usage', 'usage' );
    $f->no_such_model('no.such');
    $e = caught { run_op( $f, 'core.read', model => 'no.such' ) };
    like( $e, qr/no model 'no\.such' on this server/, 'a model the server does not have is named' );
    is( $e->kind . '/' . $e->code, 'refused/not-applicable', 'refused not-applicable, not usage' );
    ok( length $e->fix, 'with a fix' );
    like( caught { run_op( $f, 'core.read', model => 'res.partner', domain => '{}' ) }, qr/domain must be a JSON list/, 'a domain that is not a list' );
    like( caught { run_op( $f, 'core.read', model => 'res.partner', limit => 0 ) }, qr/limit must be/, 'limit 0' );
    my @methods = map { $_->[5] } grep { ( $_->[5] // '' ) =~ /^(?:search_read|read|write)$/ } @{ $f->calls };
    ok( !grep( { $_ eq 'write' } @methods ), 'a read writes nothing' );
    is_deeply( run_op( $f, 'core.read', model => 'res.partner' )->{rows}, run_op( $f, 'core.read', model => 'res.partner', fields => 'id,display_name,state' )->{rows}, 'default equals the spelled-out default' );
    is_deeply( $reg->class_for('core.read')->scope_for_test, undef, 'placeholder' ) if 0;
}

done_testing;
