use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# core.action and core.wizard on a fake: a listed method is called through
# execute_kw and read back, an unlisted, private or module-less one is refused by
# name, a window answer is reported and not followed, Odoo's refusal fails the
# change in Odoo's words, revert follows the file's undo and holds without one,
# and the state a behaviour file names is held in core.import.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
mkdir "$tmp/behaviours";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

sub put ( $model, $series, $text ) {
    mkdir "$tmp/behaviours/$model";
    open my $fh, '>', "$tmp/behaviours/$model/$series.yaml" or die $!;
    print {$fh} $text;
    close $fh;
}

put( 'hr.leave', 18, <<'Y' );
model: hr.leave
series: 18
module: hr_holidays
state:
  field: state
  written_by: actions
  operations:
  - core.action
actions:
- method: action_approve
  from: [confirm]
  to: [validate]
  undo: action_refuse
  note: needs the acting user to be an employee
  evidence: test fixture
- method: action_refuse
  from: [confirm, validate]
  to: [refuse]
  undo: action_reset_confirm
  evidence: test fixture
- method: action_reset_confirm
  evidence: test fixture
- method: action_cancel
  wizard: hr.holidays.cancel.leave
  evidence: test fixture
- method: action_boom
  evidence: test fixture
- method: action_nothing
  evidence: test fixture
- method: action_extra
  module: hr_extra
  evidence: test fixture
wizards:
- model: hr.holidays.cancel.leave
  method: action_cancel_leave
  button: action_cancel
  values: [reason]
  context_from_record: [default_leave_id]
  undo: action_reset_confirm
  evidence: test fixture
- model: hr.holidays.cancel.leave
  method: action_cancel_leave_no_undo
  evidence: test fixture
Y
put( 'hr.expense.sheet', 18, <<'Y' );
model: hr.expense.sheet
series: 18
module: hr_expense
state:
  field: approval_state
  also: [state]
  written_by: actions
  operations:
  - core.action
actions:
- method: action_submit_sheet
  evidence: test fixture
Y
put( 'hr.contract', 18, <<'Y' );
model: hr.contract
series: 18
module: hr_contract
state:
  field: state
  written_by: write
Y

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'hr.leave' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(),
        state => { type => 'selection', store => 1, selection => [ [ confirm => 'To Approve' ], [ validate => 'Approved' ], [ refuse => 'Refused' ], [ cancel => 'Cancelled' ] ] },
        active => { type => 'boolean', store => 1 } },
    'hr.holidays.cancel.leave' => { id => { type => 'integer', store => 1 }, leave_id => { type => 'many2one', relation => 'hr.leave', store => 1 }, reason => { type => 'text', store => 1 } },
    'hr.expense.sheet' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(), approval_state => $c->(), state => $c->() },
    'hr.contract' => { id => { type => 'integer', store => 1 }, name => $c->(), state => $c->() },
    'ir.module.module' => { id => { type => 'integer', store => 1 }, name => $c->(), state => $c->() },
    'res.nothing' => { id => { type => 'integer', store => 1 }, name => $c->() },
);
my $window = { type => 'ir.actions.act_window', res_model => 'hr.holidays.cancel.leave', view_mode => 'form', target => 'new' };

sub setstate ( $to, $from = undef ) {
    return sub ( $fake, $margs, $kw ) {
        for my $id ( @{ $margs->[0] } ) {
            my $r = $fake->{data}{'hr.leave'}{$id} or die Odoo::Error->new( kind => 'fault', message => "record $id gone" );
            die Odoo::Error->new( kind => 'fault', message => "Time off request must be confirmed (\"To Approve\") in order to approve it.", fault_class => 'odoo.exceptions.UserError' )
                if $from && $r->{state} ne $from;
            $r->{state} = $to;
        }
        return JSON::PP::true;
    };
}

sub make_fake ( %o ) {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'hr.leave' => [
                { id => 1, name => 'Holiday', display_name => 'Holiday', state => 'confirm' },
                { id => 2, name => 'Sick', display_name => 'Sick', state => 'validate' },
                { id => 3, name => 'Dup', display_name => 'Dup', state => 'confirm' },
                { id => 4, name => 'Dup', display_name => 'Dup', state => 'confirm' },
            ],
            'hr.expense.sheet' => [ { id => 1, name => 'Trip', display_name => 'Trip', approval_state => 'draft', state => 'draft' } ],
            'ir.module.module' => $o{modules} // [
                { name => 'hr_holidays', state => 'installed' }, { name => 'hr_expense', state => 'installed' },
                { name => 'hr_contract', state => 'installed' }, { name => 'hr_extra', state => 'uninstalled' },
            ],
        },
        methods => {
            'hr.leave.action_approve'       => setstate( 'validate', 'confirm' ),
            'hr.leave.action_refuse'        => setstate('refuse'),
            'hr.leave.action_reset_confirm' => setstate('confirm'),
            'hr.leave.action_cancel'        => sub { $window },
            'hr.leave.action_nothing'       => sub { undef },
            'hr.leave.action_extra'         => sub { JSON::PP::true },
            'hr.holidays.cancel.leave.create' => sub ( $fake, $margs, $kw ) {
                my $vals = { %{ $margs->[0] } };
                $vals->{leave_id} //= $kw->{context}{default_leave_id};
                return $fake->_create( 'hr.holidays.cancel.leave', $vals );
            },
            'hr.holidays.cancel.leave.action_cancel_leave' => sub ( $fake, $margs, $kw ) {
                my $w = $fake->{data}{'hr.holidays.cancel.leave'}{ $margs->[0][0] };
                $fake->{data}{'hr.leave'}{ $w->{leave_id} }{state} = 'cancel';
                return { type => 'ir.actions.client', tag => 'display_notification' };
            },
            'hr.holidays.cancel.leave.action_cancel_leave_no_undo' => sub ( $fake, $margs, $kw ) {
                my $w = $fake->{data}{'hr.holidays.cancel.leave'}{ $margs->[0][0] };
                $fake->{data}{'hr.leave'}{ $w->{leave_id} }{state} = 'cancel';
                return JSON::PP::true;
            },
        },
        fail => { 'hr.leave.action_boom' => Odoo::Error->new( kind => 'fault', message => 'You cannot do that: the leave is locked', fault_class => 'odoo.exceptions.UserError' ) },
    );
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/behaviours"] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub revert ( $fake, $dir ) {
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    my $udir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $udir;
    $undo->save("$udir/plan.json");
    Odoo::Ops::Runs->index_plan( $udir, $undo, now => time, by => 'tester' );
    return ( $undo, $udir );
}
sub st ( $fake, $id ) { $fake->record( 'hr.leave', $id )->{state} }
sub hold ( $plan, $bucket ) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub refusal ( $code ) { my $e = $@; ok( ref $e && $e->isa('Odoo::Error') && $e->kind eq 'refused' && ( $e->code // '' ) eq $code, "refused/$code" ) or diag "$e" }

ok( $reg->class_for($_), "$_ is registered" ) for qw(core.action core.wizard);
ok( $reg->class_for($_)->writes, "$_ is a write operation" ) for qw(core.action core.wizard);

# ---- the behaviour file's keys ------------------------------------------------------------------------------------
{
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.leave', series => 18, dirs => ["$tmp/behaviours"] );
    is( $b->module, 'hr_holidays', 'the module that provides the model' );
    is( scalar @{ $b->actions }, 7, 'seven actions' );
    is( $b->action('action_approve')->{undo}, 'action_refuse', 'an action names its undo' );
    is( $b->wizard( 'hr.holidays.cancel.leave', 'action_cancel_leave' )->{button}, 'action_cancel', 'a wizard names its button' );
    ok( $b->state_rule, 'written_by actions: a state rule' );
    my $e = Odoo::Ops::Behaviour->load( model => 'hr.expense.sheet', series => 18, dirs => ["$tmp/behaviours"] );
    is_deeply( [ $e->state_fields ], [qw(approval_state state)], 'state.field and state.also are the state fields' );
    my $k = Odoo::Ops::Behaviour->load( model => 'hr.contract', series => 18, dirs => ["$tmp/behaviours"] );
    ok( !$k->state_rule, 'written_by write: no state rule, so core.import does not hold it' );
    is_deeply( [ $k->state_fields ], ['state'], 'but the state field is known' );
    is( Odoo::Ops::Behaviour->latest( 'hr.leave', "$tmp/behaviours" ), 18, 'latest finds the newest file' );

    my %bad = (
        private => "model: m.x\nseries: 18\nactions:\n- method: _hidden\n  evidence: e\n",
        twice   => "model: m.x\nseries: 18\nactions:\n- method: a\n  evidence: e\n- method: a\n  evidence: e\n",
        undo    => "model: m.x\nseries: 18\nactions:\n- method: a\n  undo: b\n  evidence: e\n",
        proof   => "model: m.x\nseries: 18\nactions:\n- method: a\n",
        wizard  => "model: m.x\nseries: 18\nactions:\n- method: a\n  wizard: w.y\n  evidence: e\n",
        written => "model: m.x\nseries: 18\nstate:\n  field: state\n  written_by: magic\n",
    );
    for my $k ( sort keys %bad ) {
        put( 'm.x', 18, $bad{$k} );
        like( caught { Odoo::Ops::Behaviour->load( model => 'm.x', series => 18, dirs => ["$tmp/behaviours"] ) }, qr/behaviour .*18\.yaml: /, "a file with a bad $k is refused as config" );
    }
}

# ---- core.action: a listed method ---------------------------------------------------------------------------------
my ( $dir_approve, $fake_a );
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_approve' );
    is_deeply( $plan->buckets, { call => 1 }, 'one record: one call change' );
    my $ch = $plan->changes->[0];
    is( $ch->{action}, 'custom', 'a custom change' );
    like( $ch->{line}, qr/^hr\.leave 1 \(Holiday\): action_approve; state confirm; creates: not listed$/, 'the plan shows the record, the method and the state as read now' );
    unlike( $ch->{line}, qr/validate/, 'the plan does not predict the result' );
    is_deeply( $ch->{before}, { state => 'confirm' }, 'the state is the before-image' );
    like( join( "\n", @{ $plan->to_hash->{notes} } ), qr/hr\.leave action_approve: needs the acting user to be an employee/, 'the note of a listed method is on the plan' );
    is( st( $f, 1 ), 'confirm', 'planning wrote nothing' );
    is( scalar @{ $f->object_calls('action_approve') }, 0, 'and called nothing' );
    ok( ( grep { $_ eq 'action_approve' } @{ $plan->scope->{'hr.leave'} } ), 'the apply scope names the method' );
    ok( ( grep { $_ eq 'search_read' } @{ $plan->scope->{'ir.module.module'} } ), 'and reads the module table' );

    my ( $res, $dir ) = go( $f, $plan );
    is( st( $f, 1 ), 'validate', 'applied: Odoo\'s method ran' );
    is( scalar @{ $f->object_calls('action_approve') }, 1, 'action_approve called once' );
    is( scalar @{ $f->object_calls('write') }, 0, 'state was never written' );
    my $h = $res->to_hash;
    is( $h->{counts}{done}, 1, 'one change done' );
    my $ret = $h->{custom}[0]{returned};
    is_deeply( $ret->{state_before}, { state => 'confirm' }, 'the state before is reported' );
    is_deeply( $ret->{state_after}, { state => 'validate' }, 'and the state after' );
    like( $ret->{says}, qr/^hr\.leave 1 \(Holiday\): action_approve; state confirm -> validate; Odoo answered with true$/, 'the line says what Odoo answered' );

    # revert: the file names action_refuse as the undo of action_approve
    my ( $undo, $udir ) = revert( $f, $dir );
    is_deeply( $undo->buckets, { 'undo-action' => 1 }, 'a revert plans the named undo' );
    is( $undo->changes->[0]{vals}{method}, 'action_refuse', 'action_refuse' );
    ok( ( grep { $_ eq 'action_refuse' } @{ $undo->scope->{'hr.leave'} } ), 'and its scope names the method' );
    my $ures = Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $undo, dir => $udir );
    is( st( $f, 1 ), 'refuse', 'the revert ran the undo action' );
    is( $ures->to_hash->{counts}{done}, 1, 'done' );

    # the undo of the undo is action_reset_confirm? no: the undo change names none, so it is held
    my ( $undo2 ) = revert( $f, $udir );
    is_deeply( $undo2->buckets, { irreversible => 1 }, 'a revert of an undo that names none is held irreversible' );
    like( hold( $undo2, 'irreversible' )->{reason}, qr/action_refuse has no undo named in the behaviour file of hr\.leave/, 'naming the method' );
    ( $dir_approve, $fake_a ) = ( $dir, $f );
}

# ---- a method with no undo is held irreversible -------------------------------------------------------------------
{
    my $f = make_fake();
    my ( $res, $dir ) = go( $f, run_op( $f, 'core.action', model => 'hr.leave', record => '2', method => 'action_reset_confirm' ) );
    is( st( $f, 2 ), 'confirm', 'action_reset_confirm ran' );
    my ($undo) = revert( $f, $dir );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'no undo in the file: irreversible' );
    like( hold( $undo, 'irreversible' )->{reason}, qr/hr\.leave 2: action_reset_confirm has no undo named in the behaviour file/, 'the hold names the record and the method' );
}

# ---- refusals by name ---------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    eval { run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_nope' ) };
    refusal('unlisted-action');
    like( $@->message, qr/hr\.leave action_nope is not listed/, 'the message names the model and the method' );
    like( $@->fix, qr/behaviours\/hr\.leave\/18\.yaml/, 'the fix names the behaviour file to add it to' );
    like( $@->fix, qr/oom-ops describe core\.action --set model=hr\.leave/, 'and the describe command that lists the methods' );
    eval { run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => '_action_validate' ) };
    refusal('unlisted-action');
    like( $@->message, qr/private/, 'a method that starts with _ is private' );
    eval { run_op( $f, 'core.action', model => 'hr.contract', record => '1', method => 'action_x' ) };
    refusal('unlisted-action');
    like( $@->message, qr/not listed for hr\.contract in its behaviour file/, 'a model with a file and no actions lists none' );
    eval { run_op( $f, 'core.action', model => 'hr.expense.sheet', record => '1', method => 'action_approve_expense_sheets' ) };
    refusal('unlisted-action');
    eval { run_op( $f, 'core.action', model => 'res.nothing', record => '1', method => 'x' ) };
    refusal('unlisted-action');
    like( $@->message, qr/\(there is none\)/, 'a model with no file says so' );
    like( $@->fix, qr/no behaviour file yet/, 'and the fix says to make one' );

    # the module is not installed: listed, refused with that reason
    eval { run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_extra' ) };
    refusal('not-applicable');
    like( $@->message, qr/hr\.leave action_extra is not applicable here: module hr_extra is not installed$/, 'not applicable here, naming the module' );
    my $g = make_fake( modules => [ { name => 'hr_holidays', state => 'installed' } ] );
    eval { run_op( $g, 'core.action', model => 'hr.leave', record => '1', method => 'action_extra' ) };
    like( $@->message, qr/module hr_extra is not installed$/, 'a module the server does not know is plainly not installed' );
    # an unreadable module table says nothing about the module: the call is planned
    my $u = make_fake();
    $u->refuse_model( 'ir.module.module', 'Module', 'base.group_system' );
    my $p = run_op( $u, 'core.action', model => 'hr.leave', record => '1', method => 'action_extra' );
    is_deeply( $p->buckets, { call => 1 }, 'a module table the user may not read: nothing is claimed, the call is planned' );
}

# ---- records ------------------------------------------------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.action', model => 'hr.leave', records => '1,2,99,1', method => 'action_refuse' );
    is( $plan->input_count, 3, 'ids are counted once each' );
    is_deeply( $plan->buckets, { call => 2, 'unknown-record' => 1 }, 'two calls, one unknown' );
    like( hold( $plan, 'unknown-record' )->{reason}, qr/no hr\.leave has id 99/, 'unknown names the id' );
    my $by = run_op( $f, 'core.action', model => 'hr.leave', record => 'name=Holiday', method => 'action_refuse' );
    is( $by->changes->[0]{id}, 1, 'field=value finds the record' );
    like( caught { run_op( $f, 'core.action', model => 'hr.leave', record => 'name=Dup', method => 'action_refuse' ) }, qr/name=Dup matches hr\.leave records 3, 4/, 'a value matching two is refused, naming both' );
    my $none = run_op( $f, 'core.action', model => 'hr.leave', record => 'name=Nobody', method => 'action_refuse' );
    is_deeply( $none->buckets, { 'unknown-record' => 1 }, 'a field=value matching nothing is held' );
    like( caught { run_op( $f, 'core.action', model => 'hr.leave', method => 'action_refuse' ) }, qr/exactly one of record and records/, 'no record named is a usage error' );
    like( caught { run_op( $f, 'core.action', model => 'hr.leave', record => '1', records => '2', method => 'action_refuse' ) }, qr/exactly one/, 'and both' );
    like( caught { run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_refuse', args => '"x"' ) }, qr/args must be a JSON list or object/, 'args is a list or an object' );
    like( caught { run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_refuse', context => '[1]' ) }, qr/context must be a JSON object/, 'context is an object' );

    # the context and the arguments reach Odoo
    my ( $res ) = go( $f, run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_refuse', context => '{"tracking_disable":true}', args => '[false]' ) );
    my ($call) = @{ $f->object_calls('action_refuse') };
    is_deeply( $call->[7], [ [1], JSON::PP::false ], 'ids first, then the arguments' );
    is( $call->[8]{context}{tracking_disable}, JSON::PP::true, 'the context is sent' );
}

# ---- Odoo's answers -----------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my ( $res ) = go( $f, run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_cancel' ) );
    my $ret = $res->to_hash->{custom}[0]{returned};
    like( $ret->{says}, qr/Odoo answered with a window: hr\.holidays\.cancel\.leave \(form\)/, 'a window answer is reported with its model and view' );
    like( $ret->{says}, qr/use core\.wizard --set model=hr\.holidays\.cancel\.leave --set for=hr\.leave --set method=action_cancel_leave/, 'and, the file naming the wizard, the line says to use core.wizard' );
    is( $ret->{window}{res_model}, 'hr.holidays.cancel.leave', 'the window is in the returned facts' );
    is( st( $f, 1 ), 'confirm', 'OOM does not follow the window' );
    is( scalar @{ $f->object_calls('create') }, 0, 'nothing was created' );

    my ($r2) = go( $f, run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_nothing' ) );
    like( $r2->to_hash->{custom}[0]{returned}{says}, qr/Odoo answered with nothing$/, 'nothing is reported as nothing' );

    # Odoo refuses: the change fails with Odoo's words
    my ( $r3, $d3 ) = go( $f, run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_boom' ) );
    is( $r3->to_hash->{counts}{failed}, 1, 'the change failed' );
    like( $r3->to_hash->{failed_changes}[0]{message}, qr/You cannot do that: the leave is locked/, 'in Odoo\'s words' );
    # and the state rule in the method itself
    my ( $r4 ) = go( $f, run_op( $f, 'core.action', model => 'hr.leave', record => '2', method => 'action_approve' ) );
    like( $r4->to_hash->{failed_changes}[0]{message}, qr/must be confirmed/, 'Odoo decides what a state allows (OOM does not refuse on from and to)' );
    is( st( $f, 2 ), 'validate', 'and nothing changed' );
}

# ---- a stale plan is refused --------------------------------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.action', model => 'hr.leave', record => '1', method => 'action_approve' );
    $f->{data}{'hr.leave'}{1}{state} = 'refuse';
    my $e = caught { go( $f, $plan ) };
    like( "$e", qr/stale|changed|before-image/i, 'the state moved after the plan: the apply is refused' );
    is( scalar @{ $f->object_calls('action_approve') }, 0, 'and the method was not called' );
}

# ---- the expense sheet: two state fields --------------------------------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.action', model => 'hr.expense.sheet', record => '1', method => 'action_submit_sheet' );
    like( $plan->changes->[0]{line}, qr/approval_state draft, state draft; creates: not listed$/, 'both state fields are read and shown' );
}

# ---- describe -----------------------------------------------------------------------------------------------------
{
    my $f   = make_fake();
    my $ctx = ctx_for($f);
    my $d   = $reg->class_for('core.action')->describe_model( $ctx, 'hr.leave' );
    is( $d->{series}, 18, 'the server\'s series picks the file' );
    is( scalar @{ $d->{actions} }, 7, 'every listed method' );
    my ($x) = grep { $_->{method} eq 'action_extra' } @{ $d->{actions} };
    is( $x->{here}, 'not applicable here (module hr_extra)', 'a method whose module is not installed says so' );
    my ($a) = grep { $_->{method} eq 'action_approve' } @{ $d->{actions} };
    is( $a->{here}, 'applies', 'a method whose module is installed applies' );
    is( $a->{evidence}, 'test fixture', 'each carries its evidence' );
    my $w = $reg->class_for('core.wizard')->describe_model( $ctx, 'hr.leave' );
    is( scalar @{ $w->{wizards} }, 2, 'the wizards of the model' );
    my $off = $reg->class_for('core.action')->describe_model( undef, 'hr.leave' );
    ok( !grep( { exists $_->{here} } @{ $off->{actions} } ), 'with no connection nothing is claimed about the server' );
    my $none = $reg->class_for('core.action')->describe_model( $ctx, 'res.nothing' );
    like( $none->{note}, qr/no behaviour file for res\.nothing/, 'a model with no file says that nothing is listed' );
    $f->no_such_model('fleet.vehicle');
    my $gone = caught { $reg->class_for('core.action')->describe_model( $ctx, 'fleet.vehicle' ) };
    is( $gone->code, 'not-applicable', 'describe of a model the server does not have is refused not-applicable' );
    like( "$gone", qr/model fleet\.vehicle is not on this server: module fleet is not installed/, 'naming the model and the module' );
}

# ---- core.import: the state field of the file is held -------------------------------------------------------------
{
    my $f = make_fake();
    my $imp = sub ( $model, $row ) { run_op( $f, 'core.import', model => $model, key => ['name'], records => [$row] ) };
    my $p = $imp->( 'hr.leave', { name => 'New', state => 'validate' } );
    is_deeply( $p->buckets, { 'state-field' => 1 }, 'hr.leave: a row that sets state is held' );
    like( hold( $p, 'state-field' )->{reason}, qr/hr\.leave state is changed through Odoo's own action, never written: oom-ops run core\.action; take state out of the row/, 'the reason names core.action' );
    my $q = $imp->( 'hr.expense.sheet', { name => 'S', approval_state => 'submit' } );
    is_deeply( $q->buckets, { 'state-field' => 1 }, 'hr.expense.sheet: approval_state is the state field' );
    my $q2 = $imp->( 'hr.expense.sheet', { name => 'S2', state => 'post' } );
    is_deeply( $q2->buckets, { 'state-field' => 1 }, 'and so is the state it computes (state.also)' );
    my $ok = $imp->( 'hr.leave', { name => 'Plain' } );
    is_deeply( $ok->buckets, { create => 1 }, 'a row without the state is created' );
    my $k = $imp->( 'hr.contract', { name => 'C', state => 'open' } );
    is_deeply( $k->buckets, { create => 1 }, 'written_by write: the state is a plain write, so it is not held' );
}

# ---- core.wizard --------------------------------------------------------------------------------------------------
{
    my $f    = make_fake();
    my @args = ( model => 'hr.holidays.cancel.leave', for => 'hr.leave', records => '2', values => '{"reason":"booked twice"}', method => 'action_cancel_leave' );
    my $plan = run_op( $f, 'core.wizard', @args );
    is_deeply( $plan->buckets, { wizard => 1 }, 'one wizard change' );
    my $ch = $plan->changes->[0];
    like( $ch->{line}, qr/^hr\.holidays\.cancel\.leave action_cancel_leave for hr\.leave 2 \(Sick\); values \{"reason":"booked twice"\}; context \{.*"active_id":2.*"active_ids":\[2\].*"active_model":"hr\.leave".*"default_leave_id":2.*\}; 2: state validate; creates: not listed$/, 'the plan shows the values, the context and the record with its state' );
    is( scalar @{ $f->object_calls('create') }, 0, 'planning created nothing' );
    is( st( $f, 2 ), 'validate', 'and wrote nothing' );

    my ( $res, $dir ) = go( $f, $plan );
    is( st( $f, 2 ), 'cancel', 'the wizard\'s method ran: the leave is cancelled' );
    my $ret = $res->to_hash->{custom}[0]{returned};
    is_deeply( $ret->{state_before}, { 2 => { state => 'validate' } }, 'the state of the target before' );
    is_deeply( $ret->{state_after}, { 2 => { state => 'cancel' } }, 'and after' );
    like( $ret->{says}, qr/hr\.leave 2 \(Sick\): state validate -> cancel; Odoo answered with an action: ir\.actions\.client \(display_notification\)$/, 'with what Odoo answered' );
    my ($create) = @{ $f->object_calls('create') };
    is( $create->[7][0]{reason}, 'booked twice', 'the wizard was created with the values' );
    is( $create->[8]{context}{active_model}, 'hr.leave', 'and the context of the button' );
    my $w = $f->record( 'hr.holidays.cancel.leave', 1 );
    is( $w->{leave_id}, 2, 'default_leave_id gave the wizard its record' );

    # revert: the wizard names action_reset_confirm as its undo
    my ( $undo, $udir ) = revert( $f, $dir );
    is_deeply( $undo->buckets, { 'undo-action' => 1 }, 'a revert plans the undo action of the target' );
    is( $undo->changes->[0]{model}, 'hr.leave', 'on the target model' );
    Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $undo, dir => $udir );
    is( st( $f, 2 ), 'confirm', 'and it ran' );
}
{
    my $f = make_fake();
    my @base = ( model => 'hr.holidays.cancel.leave', for => 'hr.leave', records => '1', values => '{"reason":"x","leave_id":1}' );
    my ( $res, $dir ) = go( $f, run_op( $f, 'core.wizard', @base, method => 'action_cancel_leave_no_undo' ) );
    is( st( $f, 1 ), 'cancel', 'a wizard with no undo ran' );
    like( $res->to_hash->{custom}[0]{returned}{says}, qr/Odoo answered with true$/, 'true is reported as true' );
    my ($undo) = revert( $f, $dir );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'no undo in the file: irreversible' );
    like( hold( $undo, 'irreversible' )->{reason}, qr/hr\.holidays\.cancel\.leave action_cancel_leave_no_undo has no undo named/, 'naming the wizard method' );

    eval { run_op( $f, 'core.wizard', @base, method => 'action_nope' ) };
    refusal('unlisted-wizard');
    like( $@->fix, qr/under 'wizards:' in .*hr\.leave\/18\.yaml/, 'the fix names the file and the list' );
    like( $@->fix, qr/describe core\.wizard --set for=hr\.leave/, 'and the describe command' );
    eval { run_op( $f, 'core.wizard', model => 'hr.other.wizard', for => 'hr.leave', records => '1', method => 'action_cancel_leave' ) };
    refusal('unlisted-wizard');
    eval { run_op( $f, 'core.wizard', @base, method => '_do_it' ) };
    refusal('unlisted-wizard');
    like( caught { run_op( $f, 'core.wizard', @base, records => '1,2', method => 'action_cancel_leave' ) }, qr/sets default_leave_id from the record, so it acts on one record; 2 were named/, 'a wizard that takes its record from the context acts on one' );
    like( caught { run_op( $f, 'core.wizard', @base, values => '[1]', method => 'action_cancel_leave' ) }, qr/values must be a JSON object/, 'values is an object' );
    my $none = run_op( $f, 'core.wizard', @base, records => '99', method => 'action_cancel_leave' );
    is_deeply( $none->buckets, { 'unknown-record' => 1 }, 'an unknown record is held' );
    my $by = run_op( $f, 'core.wizard', @base, records => 'name=Holiday', method => 'action_cancel_leave' );
    is_deeply( $by->changes->[0]{vals}{ids}, [1], 'records takes field=value too' );
}

# ---- the HR behaviour files of Odoo 18 ----------------------------------------------------------------------------
{
    # model => [ module, state field, written_by, actions, wizards ] as the spec's section 4 names them
    my %hr = (
        'hr.leave'            => [ 'hr_holidays', 'state', 'actions', [qw(action_approve action_validate action_refuse action_reset_confirm action_cancel)], ['hr.holidays.cancel.leave'] ],
        'hr.leave.allocation' => [ 'hr_holidays', 'state', 'actions', [qw(action_approve action_validate action_refuse action_set_to_confirm)], [] ],
        'hr.expense'          => [ 'hr_expense', 'state', 'actions', [qw(action_submit_expenses)], [] ],
        'hr.expense.sheet'    => [ 'hr_expense', 'approval_state', 'actions', [qw(action_submit_sheet action_approve_expense_sheets action_refuse_expense_sheets action_sheet_move_post action_reset_expense_sheets action_cancel)], [qw(hr.expense.refuse.wizard hr.expense.approve.duplicate)] ],
        'hr.applicant'        => [ 'hr_recruitment', undef, undef, [qw(create_employee_from_applicant archive_applicant reset_applicant)], ['applicant.get.refuse.reason'] ],
        'hr.candidate'        => [ 'hr_recruitment', undef, undef, [qw(create_employee_from_candidate)], [] ],
        'hr.appraisal'        => [ 'hr_appraisal_oca', 'state', 'actions', [qw(action_confirm action_done action_back)], ['hr.appraisal.request.wizard'] ],
        'hr_timesheet.sheet'  => [ 'hr_timesheet_sheet', 'state', 'actions', [qw(action_timesheet_confirm action_timesheet_done action_timesheet_refuse action_timesheet_draft)], [] ],
        'hr.payslip'          => [ 'payroll', 'state', 'actions', [qw(compute_sheet action_payslip_done action_payslip_cancel action_payslip_draft refund_sheet)], ['hr.payslip.change.state'] ],
        'hr.payslip.run'      => [ 'payroll', 'state', 'actions', [qw(draft_payslip_run close_payslip_run)], ['hr.payslip.employees'] ],
        'hr.contract'         => [ 'hr_contract', 'state', 'write', [], [] ],
        'hr.attendance'       => [ 'hr_attendance', 'overtime_status', 'write', [qw(action_approve_overtime action_refuse_overtime)], [] ],
        'hr.employee'         => [ 'hr', undef, undef, [], ['hr.departure.wizard'] ],
        'hr.work.entry'       => [ 'hr_work_entry', 'state', 'actions', [qw(action_validate)], [] ],
        'hr.course.schedule'  => [ 'hr_course', 'state', 'actions', [qw(draft2waiting waiting2inprogress inprogress2validation validation2complete back2draft cancel_course)], [] ],
        'hr.shift.planning'   => [ 'hr_shift', undef, undef, [qw(generate_shifts regenerate_shifts copy_to_planning)], ['shift.planning.wizard'] ],
        'document.page.history' => [ 'document_page_approval', 'state', 'actions', [qw(action_draft action_to_approve action_approve action_cancel action_cancel_and_draft)], [] ],
        'gamification.challenge' => [ 'gamification', 'state', 'actions', [qw(action_start action_check action_report_progress)], [] ],
        'gamification.badge'  => [ 'gamification', undef, undef, [], ['gamification.badge.user.wizard'] ],
        'slide.channel'       => [ 'website_slides', undef, undef, [qw(action_channel_enroll action_channel_invite)], ['slide.channel.invite'] ],
        'survey.survey'       => [ 'survey', undef, undef, [qw(action_send_survey)], ['survey.invite'] ],
    );
    for my $model ( sort keys %hr ) {
        my ( $module, $field, $by, $actions, $wizards ) = @{ $hr{$model} };
        my $b = Odoo::Ops::Behaviour->load( model => $model, series => 18 );
        ok( $b->known, "$model has a behaviour file" ) or next;
        is( $b->module, $module, "$model: provided by $module" );
        my %have = map { $_->{method} => 1 } @{ $b->actions };
        is_deeply( [ grep { !$have{$_} } @$actions ], [], "$model: lists its actions" );
        my %wiz = map { $_->{model} => 1 } @{ $b->wizards };
        is_deeply( [ grep { !$wiz{$_} } @$wizards ], [], "$model: lists its wizards" );
        is( $b->state_info ? $b->state_info->{field} : undef, $field, "$model: state field" );
        is( $b->state_info ? $b->state_info->{written_by} : undef, $by, "$model: state written by" );
        ok( !grep( { !length( $_->{evidence} // '' ) } @{ $b->actions }, @{ $b->wizards } ), "$model: every entry has its evidence" );
        ok( !grep( { $_->{method} =~ /\A_/ } @{ $b->actions }, @{ $b->wizards } ), "$model: no private method" );
    }
    ok( !Odoo::Ops::Behaviour->load( model => 'hr.leave', series => 16 )->known, 'a series below 18 has no HR file: nothing is listed' );
}

done_testing;
