use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# delete-46: core.delete. The behaviour key `delete` and its checks; the refusals and holds; the marker
# guard and the 20-record limit; the cascade named from ir.model.fields; the before-image (a binary field by
# name and length only); one unlink call for the set; Odoo's refusal in Odoo's words; a revert that says
# a delete has no inverse.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($p) { open my $h, '<', $p or die "$p: $!"; local $/; my $s = <$h>; close $h; return $s }
sub spit ( $p, $s ) { open my $h, '>', $p or die "$p: $!"; print $h $s; close $h }

# ---- the behaviour key ---------------------------------------------------------------------------------------
{
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.payslip', series => 18 );
    is_deeply( $b->delete_rule->{states}, ['draft'], 'hr.payslip 18: delete in draft' );
    is( $b->delete_rule->{noun}, 'payslip', 'with its noun' );
    ok( length $b->delete_rule->{evidence}, 'and its evidence' );
    is_deeply( $b->unlink_requires->{state}, [qw(draft cancel)], 'unlink_requires still says what Odoo allows' );
    is_deeply( Odoo::Ops::Behaviour->load( model => 'hr.payslip.run', series => 18 )->delete_rule->{states}, ['draft'], 'hr.payslip.run 18: draft' );
    is_deeply( Odoo::Ops::Behaviour->load( model => 'mailing.mailing', series => $_ )->delete_rule->{states}, ['draft'], "mailing.mailing $_: draft" ) for 16, 18;
    ok( !Odoo::Ops::Behaviour->load( model => 'hr.payslip', series => 16 )->delete_rule, 'a series with no file: nothing deletable' );
    ok( !Odoo::Ops::Behaviour->load( model => 'res.partner', series => 18 )->delete_rule, 'a model with no delete key has no rule' );

    mkdir "$tmp/b";
    my $bad = sub ( $body, $re, $label ) {
        spit( "$tmp/b/x.yaml", "model: x.thing\nseries: 18\n$body" );
        like( caught { Odoo::Ops::Behaviour->from_file("$tmp/b/x.yaml") }, $re, $label );
    };
    $bad->( "delete: draft\n", qr/delete must be a map/, 'a delete that is not a map' );
    $bad->( "delete:\n  evidence: e\n", qr/delete needs a states list/, 'states are required' );
    $bad->( "delete:\n  states: []\n  evidence: e\n", qr/delete needs a states list/, 'and not empty' );
    $bad->( "delete:\n  states: [draft]\n", qr/delete needs evidence/, 'evidence is required' );
    $bad->( "delete:\n  states: [draft]\n  evidence: e\n  parent: [a]\n", qr/parent must be a field name/, 'parent is a field name' );
    $bad->( "unlink_requires:\n  state: [cancel]\ndelete:\n  states: [draft, cancel]\n  evidence: e\n", qr/states draft are not in unlink_requires states \(cancel\)/, 'delete is a subset of unlink_requires' );
    like( caught { Odoo::Ops::Behaviour->from_file("$tmp/b/x.yaml") }, qr{behaviour \Q$tmp\E/b/x\.yaml: delete}, 'the error names the file' );
    spit( "$tmp/b/x.yaml", "model: x.thing\nseries: 18\nunlink_requires:\n  state: [draft, cancel]\ndelete:\n  states: [draft]\n  evidence: e\n" );
    is_deeply( Odoo::Ops::Behaviour->from_file("$tmp/b/x.yaml")->delete_rule->{states}, ['draft'], 'a subset is accepted' );
    spit( "$tmp/b/x.yaml", "model: x.line\nseries: 18\nunlink_requires:\n  parent: sheet_id\n  state: [new, draft]\ndelete:\n  parent: sheet_id\n  states: [new, draft]\n  evidence: e\n" );
    ok( Odoo::Ops::Behaviour->from_file("$tmp/b/x.yaml")->delete_rule, 'a parent rule loads' );
}

# ---- the fake -------------------------------------------------------------------------------------------------
my $c = sub { { type => 'char', store => 1 } };
my $m2o = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
my %fields = (
    'hr.payslip' => {
        id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->(), number => $c->(),
        state => { type => 'selection', store => 1, selection => [ [ draft => 'Draft' ], [ verify => 'Waiting' ], [ done => 'Done' ], [ cancel => 'Rejected' ] ] },
        payslip_run_id => $m2o->('hr.payslip.run'), line_ids => { type => 'one2many', relation => 'hr.payslip.line', store => 0 },
        photo => { type => 'binary', store => 1 },
    },
    'hr.payslip.run' => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->(),
        state => { type => 'selection', store => 1, selection => [ [ draft => 'Draft' ], [ close => 'Close' ] ] } },
    'hr.payslip.line' => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->(), slip_id => $m2o->('hr.payslip') },
    'res.partner'     => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->() },
    'ir.attachment'   => { id => { type => 'integer', store => 1 }, name => $c->(), res_model => $c->(), res_id => { type => 'integer', store => 1 } },
    'mail.message'    => { id => { type => 'integer', store => 1 }, model => $c->(), res_id => { type => 'integer', store => 1 } },
    'ir.model.fields' => { id => { type => 'integer', store => 1 }, model => $c->(), name => $c->(), ttype => $c->(), relation => $c->(), on_delete => $c->(), store => { type => 'boolean', store => 1 } },
    # a chain deeper than three levels, and a child that cannot be deleted from some states
    'a.top' => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->(), state => $c->() },
    'a.l1'  => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, top => $m2o->('a.top') },
    'a.l2'  => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, l1 => $m2o->('a.l1') },
    'a.l3'  => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, l2 => $m2o->('a.l2') },
    'a.l4'  => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, l3 => $m2o->('a.l3') },
    'b.doc' => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->(), state => $c->() },
    'b.child' => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, doc => $m2o->('b.doc'), state => $c->() },
    'c.sheet' => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, state => $c->() },
    'c.line'  => { id => { type => 'integer', store => 1 }, display_name => { type => 'char', store => 0 }, name => $c->(), sheet_id => $m2o->('c.sheet') },
);
my $photo = 'QUJDREVGR0hJSg==';    # ten bytes
sub rel ( $model, $name, $rel, $od ) { { model => $model, name => $name, ttype => 'many2one', relation => $rel, on_delete => $od, store => 1 } }
sub make_fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'hr.payslip.run' => [ { id => 1, name => 'TEST COPY batch', display_name => 'TEST COPY batch', state => 'draft' }, { id => 2, name => 'Real batch', display_name => 'Real batch', state => 'draft' } ],
            'hr.payslip' => [
                { id => 10, name => 'TEST COPY a', display_name => 'TEST COPY a', state => 'draft', payslip_run_id => 1, photo => $photo },
                { id => 11, name => 'TEST COPY b', display_name => 'TEST COPY b', state => 'draft', payslip_run_id => 1 },
                { id => 12, name => 'TEST COPY c', display_name => 'TEST COPY c', state => 'verify' },
                { id => 13, name => 'Real slip', display_name => 'Real slip', state => 'draft' },
            ],
            'hr.payslip.line' => [
                { id => 100, name => 'BASIC', display_name => 'BASIC', slip_id => 10 }, { id => 101, name => 'NET', display_name => 'NET', slip_id => 10 },
                { id => 102, name => 'BASIC', display_name => 'BASIC', slip_id => 11 },
            ],
            'ir.attachment' => [ { id => 1, name => 'a.pdf', res_model => 'hr.payslip', res_id => 10 } ],
            'mail.message'  => [ { id => 1, model => 'hr.payslip', res_id => 10 }, { id => 2, model => 'hr.payslip', res_id => 10 }, { id => 3, model => 'hr.payslip', res_id => 11 } ],
            'ir.model.fields' => [
                rel( 'hr.payslip.line', 'slip_id',        'hr.payslip',     'cascade' ),
                rel( 'hr.payslip',      'payslip_run_id', 'hr.payslip.run', 'set null' ),
                rel( 'a.l1', 'top', 'a.top', 'cascade' ), rel( 'a.l2', 'l1', 'a.l1', 'cascade' ), rel( 'a.l3', 'l2', 'a.l2', 'cascade' ), rel( 'a.l4', 'l3', 'a.l3', 'cascade' ),
                rel( 'b.child', 'doc', 'b.doc', 'cascade' ),
            ],
            'a.top' => [ { id => 1, name => 'deep', display_name => 'deep', state => 'draft' }, { id => 2, name => 'shallow', display_name => 'shallow', state => 'draft' } ],
            'a.l1' => [ { id => 1, display_name => 'l1', top => 1 } ], 'a.l2' => [ { id => 1, display_name => 'l2', l1 => 1 } ],
            'a.l3' => [ { id => 1, display_name => 'l3', l2 => 1 } ], 'a.l4' => [ { id => 1, display_name => 'l4', l3 => 1 } ],
            'b.doc'   => [ { id => 1, name => 'doc with a posted child', display_name => 'doc with a posted child', state => 'draft' }, { id => 2, name => 'doc', display_name => 'doc', state => 'draft' } ],
            'b.child' => [ { id => 1, display_name => 'child', doc => 1, state => 'posted' } ],
            'c.sheet' => [ { id => 1, display_name => 'Sheet 1', state => 'draft' }, { id => 2, display_name => 'Sheet 2', state => 'confirm' } ],
            'c.line'  => [ { id => 1, name => 'on draft', display_name => 'on draft', sheet_id => 1 }, { id => 2, name => 'on confirmed', display_name => 'on confirmed', sheet_id => 2 }, { id => 3, name => 'no sheet', display_name => 'no sheet' } ],
            'res.partner' => [ { id => 1, name => 'Someone', display_name => 'Someone' } ],
        },
    );
}
mkdir "$tmp/beh";
for my $d ( [ 'a.top', "delete:\n  states: [draft]\n  noun: top\n  evidence: test\n" ],
    [ 'b.doc', "delete:\n  states: [draft]\n  noun: document\n  evidence: test\n" ],
    [ 'b.child', "state:\n  field: state\n  written_by: actions\nunlink_requires:\n  state: [draft]\n  noun: child\n" ],
    [ 'c.line', "unlink_requires:\n  parent: sheet_id\n  state: [new, draft]\n  noun: sheet\ndelete:\n  parent: sheet_id\n  states: [new, draft]\n  noun: timesheet sheet\n  evidence: test\n" ] ) {
    mkdir "$tmp/beh/$d->[0]";
    spit( "$tmp/beh/$d->[0]/18.yaml", "model: $d->[0]\nseries: 18\n$d->[1]" );
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/beh"] );
}
sub run_op ( $fake, %p ) { $reg->class_for('core.delete')->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub hold ( $plan, $bucket ) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub gone ( $fake, $model, $id ) { $fake->record( $model, $id ) ? 0 : 1 }

ok( $reg->class_for('core.delete'), 'core.delete is registered' );
ok( $reg->class_for('core.delete')->writes, 'a write operation' );

# ---- refusals as a whole ----------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $e = caught { run_op( $f, model => 'res.partner', ids => '1' ) };
    is( $e->code, 'not-deletable', 'a model with no delete key is refused' );
    like( $e->message, qr/res\.partner is not deletable on series 18.*deletable here: .*hr\.payslip, hr\.payslip\.run.*mailing\.mailing/, 'by name, saying which models are deletable here' );
    like( $e->fix, qr/delete: key/, 'with a fix' );
    is( caught { run_op( $f, model => 'hr.payslip', ids => '10' ) } ? 1 : 0, 0, 'a deletable model plans' );

    my $many = join ',', 1 .. 21;
    my $t = caught { run_op( $f, model => 'hr.payslip', ids => $many ) };
    is( $t->code, 'too-many', '21 records without a marker are refused as a whole' );
    like( $t->message, qr/21 records named and no marker/, 'saying how many' );
    like( $t->fix, qr/marker.*split/, 'and to name a marker or split the call' );
    my $ok = run_op( $f, model => 'hr.payslip', ids => join( ',', 1 .. 20 ) );
    is( $ok->input_count, 20, '20 are not too many' );
    my $with = run_op( $f, model => 'hr.payslip', ids => $many, marker => 'TEST COPY' );
    is( $with->input_count, 21, 'with a marker the limit does not apply' );
    like( caught { run_op( $f, model => 'hr.payslip', ids => '10', marker => '' ) }, qr/marker must not be empty/, 'an empty marker is a usage error' );
    like( caught { run_op( $f, model => 'hr.payslip', ids => 'x' ) }, qr/ids must be whole numbers, got 'x'/, 'ids are numbers' );
    like( caught { run_op( $f, model => 'hr.payslip', ids => '' ) }, qr/at least one|ids/, 'ids are required' );
    $f->no_such_model('hr.payslip');
    is( ( caught { run_op( $f, model => 'hr.payslip', ids => '10' ) } )->code, 'not-applicable', 'a model this server lacks is not applicable' );
}

# ---- holds -------------------------------------------------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, model => 'hr.payslip', ids => '10,12,13,99', marker => 'TEST COPY' );
    is( $plan->input_count, 4, 'four records named' );
    is_deeply( $plan->buckets, { delete => 1, 'not-deletable-state' => 1, 'no-marker' => 1, 'unknown-record' => 1 }, 'delete 10; 12 in verify; 13 has no marker; 99 unknown' );
    like( hold( $plan, 'not-deletable-state' )->{reason}, qr/^hr\.payslip 12 \(TEST COPY c\) is in state verify; core\.delete deletes a payslip only in state draft/, 'a state hold names the record, the state and the allowed states' );
    like( hold( $plan, 'no-marker' )->{reason}, qr/^hr\.payslip 13 \(Real slip\): its name does not contain the marker 'TEST COPY'/, 'a no-marker hold names the record' );
    like( hold( $plan, 'unknown-record' )->{reason}, qr/no hr\.payslip has id 99/, 'unknown names the id' );
    my $lower = run_op( $f, model => 'hr.payslip', ids => '10', marker => 'test copy' );
    is_deeply( $lower->buckets, { 'no-marker' => 1 }, 'the marker is case-sensitive' );
    my $dup = run_op( $f, model => 'hr.payslip', ids => '10,10,10' );
    is( $dup->input_count, 1, 'an id named twice counts once' );
    is( scalar( grep { $_->{action} eq 'write' || $_->{action} eq 'unlink' } @{ $plan->changes } ), 0, 'nothing is an RPC unlink or write: a custom change' );
    is( $f->record( 'hr.payslip', 10 )->{state}, 'draft', 'planning wrote nothing' );
}

# ---- the cascade, the counts and the before-image ------------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, model => 'hr.payslip', ids => '10', marker => 'TEST COPY' );
    my $ch   = $plan->changes->[0];
    is( $ch->{action}, 'custom', 'a custom change' );
    is( $ch->{kind}, 'delete-record', 'of kind delete-record' );
    is_deeply( [ sort map { "$_->{model} $_->{id} $_->{name}" } @{ $ch->{vals}{cascade} } ], [ 'hr.payslip.line 100 BASIC', 'hr.payslip.line 101 NET' ], 'the lines Odoo deletes with it are named by model, id and name' );
    is( $ch->{vals}{attachments}, 1, 'one attachment goes with it' );
    is( $ch->{vals}{messages}, 2, 'two messages' );
    like( $ch->{line}, qr/hr\.payslip 10 \(TEST COPY a\): deleted for good through Odoo's unlink; deleted with it: 2 hr\.payslip\.line \(100, 101\); goes with it: 1 attachment and 2 messages; it has no revert/, 'the line says it all' );
    is_deeply( $ch->{vals}{binary}, { photo => { bytes => 10 } }, 'a binary field is recorded by name and byte length' );
    ok( !exists $ch->{before}{photo}, 'and its content is not in the before-image' );
    is( $ch->{before}{name}, 'TEST COPY a', 'the before-image is a read of the stored fields' );
    is( $ch->{before}{state}, 'draft', 'including the state' );
    ok( !exists $ch->{before}{line_ids}, 'a one2many is not stored, and is named by the cascade' );
    my $json = JSON::PP->new->canonical->encode( $plan->changes );
    unlike( $json, qr/\Q$photo\E/, 'the binary content is nowhere in the plan' );
    ok( ( grep { /has no revert/ } @{ $plan->notes } ), 'the plan says plainly a delete has no revert' );
    ok( ( grep { /marker 'TEST COPY'/ } @{ $plan->notes } ), 'and states the marker' );

    # a batch: its payslips are not deleted with it (set null), and the plan says they stay
    my $b = run_op( $f, model => 'hr.payslip.run', ids => '1', marker => 'TEST COPY' );
    my $bc = $b->changes->[0];
    
    is_deeply( $bc->{vals}{cascade}, [], 'no record cascades from the batch' );
    like( $bc->{line}, qr/no record cascades from it; stays: 2 hr\.payslip \(10, 11\) keep existing with payslip_run_id cleared/, 'the payslips are named as staying, never as deleted' );
    is_deeply( [ sort map { $_->{id} } @{ $bc->{vals}{stays} } ], [ 10, 11 ], 'and listed' );
}

# ---- the whole apply: one unlink for the set, the cascade, the journal ------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, model => 'hr.payslip', ids => '10,11', marker => 'TEST COPY' );
    is( scalar( grep { $_->{action} eq 'custom' } @{ $plan->changes } ), 2, 'two changes' );
    is_deeply( $plan->changes->[0]{vals}{ids}, [ 10, 11 ], 'the first carries the ids together' );
    is( $plan->changes->[1]{vals}{with}, 'hr.payslip:10', 'the second says it goes with the first' );
    is_deeply( $plan->scope->{'hr.payslip'}, [qw(read search_read unlink)], 'the apply scope is read, search_read and unlink on the model' );
    my ( $res, $dir ) = go( $f, $plan );
    my $h = $res->to_hash;
    is( $h->{counts}{done}, 2, 'both done' );
    is( $h->{verified}, 2, 'and verified: each id read back as gone' );
    is( scalar( @{ $f->object_calls('unlink') } ), 1, 'one unlink call for the two records' );
    is_deeply( $f->object_calls("unlink")->[0][7][0], [ 10, 11 ], 'carrying both ids' );
    ok( gone( $f, 'hr.payslip', $_ ), "payslip $_ is gone" ) for 10, 11;
    ok( gone( $f, 'hr.payslip.line', $_ ), "line $_ went with it" ) for 100, 101, 102;
    ok( !gone( $f, 'hr.payslip', 13 ), 'the others stay' );
    my ( $hd, $entries ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    my ($e) = grep { $_->{id} == 10 } @$entries;
    is( $e->{before}{name}, 'TEST COPY a', 'the journal keeps the full read before the delete' );
    is( $e->{vals}{binary}{photo}{bytes}, 10, 'and the length of the binary field' );
    is( $e->{returned}{says}, q(hr.payslip 10 (TEST COPY a) deleted), q(the journal says it is deleted, read back absent) );

    # revert: no inverse, naming the record and the journal entry
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    is_deeply( $undo->buckets, { irreversible => 2 }, 'a revert holds both as irreversible' );
    my ($why) = map { $_->{reason} } grep { $_->{reason} =~ /hr\.payslip 10/ } @{ $undo->changes };
    like( $why, qr/^hr\.payslip 10 \(TEST COPY a\) was deleted by core\.delete and has no inverse/, 'the revert names the record' );
    like( $why, qr/before-image.*'before' of change \d+ in this run's journal\.jsonl/, 'and where the before-image is' );
}

# ---- a delete Odoo refuses: its words, nothing deleted ----------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, model => 'hr.payslip', ids => '10,11', marker => 'TEST COPY' );
    $f->{fail}{'hr.payslip.unlink'} = Odoo::Error->new( kind => 'fault', message => 'You cannot delete a payslip which is not draft or cancelled', fault_class => 'odoo.exceptions.UserError' );
    my ($res) = go( $f, $plan );
    my $h = $res->to_hash;
    is( $h->{counts}{failed}, 1, 'the first change failed' );
    is( $h->{failed_changes}[0]{message}, 'You cannot delete a payslip which is not draft or cancelled', q(carrying Odoo's message as Odoo gave it) );
    is( $h->{counts}{not_attempted}, 1, 'the run stopped' );
    ok( !gone( $f, 'hr.payslip', $_ ), "payslip $_ is still there" ) for 10, 11;
}

# ---- the cascade holds -------------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $d = run_op( $f, model => 'a.top', ids => '1,2' );
    is_deeply( $d->buckets, { 'cascade-deep' => 1, delete => 1 }, 'a cascade deeper than three levels holds that record' );
    like( hold( $d, 'cascade-deep' )->{reason}, qr/a\.top 1 \(deep\): Odoo would also delete a\.l4 1 \(l4\), more than 3 levels below it \(a\.top 1 > a\.l1 1 > a\.l2 1 > a\.l3 1 > a\.l4 1\)/, 'naming the path' );
    my ($shallow) = grep { $_->{action} eq 'custom' } @{ $d->changes };
    is( $shallow->{id}, 2, 'the shallow one is planned' );
    my $within = run_op( $f, model => 'a.top', ids => '2' );
    is_deeply( [ map { $_->{level} } @{ $within->changes->[0]{vals}{cascade} } ], [], 'a record with no children has none' );

    my $s = run_op( $f, model => 'b.doc', ids => '1,2' );
    is_deeply( $s->buckets, { 'cascade-state' => 1, delete => 1 }, 'a child Odoo would refuse holds the record' );
    like( hold( $s, 'cascade-state' )->{reason}, qr/b\.doc 1 \(doc with a posted child\): Odoo would delete b\.child 1 \(child\) with it, and that b\.child is in state posted; Odoo deletes a child only from draft, so it would refuse the whole unlink/, 'naming the child and its state' );
}

# ---- a line judged by its parent ----------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $p = run_op( $f, model => 'c.line', ids => '1,2,3' );
    is_deeply( $p->buckets, { delete => 2, 'not-deletable-state' => 1 }, 'a line on a confirmed sheet is held; one on a draft sheet and one on no sheet go' );
    like( hold( $p, 'not-deletable-state' )->{reason}, qr/^c\.line 2 \(on confirmed\): its timesheet sheet Sheet 2 \(2\) is in state confirm; core\.delete deletes a record only when its timesheet sheet is in state new or draft/, 'naming the parent and its state' );
}

# ---- the real behaviour files -------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $e = caught { $reg->class_for('core.delete')->new( ctx => Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => Odoo::Test::FakeOdoo->new( series => 16, fields => \%fields ), retries => [0] ),
        params => { model => 'hr.payslip', ids => '1' } )->run };
    is( $e->code, 'not-deletable', 'on 16 there is no payslip rule: refused' );
    like( $e->message, qr/deletable here: mailing\.mailing\z/, 'and only the mailing is deletable there' );
}

done_testing;
