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
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# docs/specs/cleanup-1.md: a wizard entry with on: model (a wizard a menu opens, no records), the shipped files for the
# project timers (F1) and the expense split and duplicate confirmation (F2), and the words core.doctor uses for the newest
# run (F6). F3's live proof is t/59-hr-expense-flow-live.t (the payroll send wizard).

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
sub beh ($model) { Odoo::Ops::Behaviour->load( model => $model, series => 18 ) }

# ---- the shipped files (F1, F2, F3) ---------------------------------------------------------------------------------------
{
    my $pp = beh('project.project');
    is_deeply( [ sort map { $_->{method} } @{ $pp->actions } ], [qw(button_end_work button_start_work)], 'project.project lists the two timer buttons' );
    is( $pp->action('button_start_work')->{wizard}, 'hr.timesheet.switch', '... start answers with the timer wizard' );
    ok( !$pp->action('button_resume_work'), '... button_resume_work is the line\'s, not listed' );
    is_deeply( [ $pp->creates( $pp->wizard( 'hr.timesheet.switch', 'action_switch' ) ) ], [ { model => 'account.analytic.line' } ], '... the wizard makes a line' );
    is( $pp->module, 'project', '... of the project module' );
    is( $pp->action($_)->{module}, 'project_timesheet_time_control', "... $_ is added by project_timesheet_time_control" ) for qw(button_start_work button_end_work);

    my $e = beh('hr.expense');
    is_deeply( [ $e->creates( $e->action('action_approve_duplicates') ) ], [ { model => 'mail.message' } ], 'hr.expense: action_approve_duplicates names the messages it posts' );
    like( $e->action('action_approve_duplicates')->{note}, qr/changes no state/, '... and says it changes no state' );
    is( $e->action('action_split_wizard')->{wizard}, 'hr.expense.split.wizard', '... action_split_wizard answers with the split wizard' );
    my $w = $e->wizard( 'hr.expense.split.wizard', 'action_split_expense' );
    is_deeply( [ $e->creates($w) ], [ { model => 'hr.expense' } ], '... which makes the copies' );
    ok( !$e->on_model($w), '... and acts on the expense' );

    my $a = beh('ir.attachment')->wizard( 'payroll.management.wizard', 'send_payrolls' );
    ok( beh('ir.attachment')->on_model($a), 'ir.attachment: the payroll send wizard is on: model (a menu opens it)' );

    for my $m ( [ 'project.project', 'actions', 't/60-hr-coverage-live' ], [ 'project.project', 'wizards', 't/60-hr-coverage-live' ],
        [ 'hr.expense', 'wizards', 't/59-hr-expense-flow-live' ] ) {
        my ( $model, $kind, $t ) = @$m;
        my @bad = grep { $_->{evidence} !~ /\Q$t\E/ || $_->{evidence} =~ /PENDING/ } @{ beh($model)->$kind };
        is( scalar @bad, 0, "every $model $kind entry cites $t.t" );
    }
}

# ---- a wizard with on: model --------------------------------------------------------------------------------------------
put( 'm.target', 18, <<'Y' );
model: m.target
series: 18
module: m_mod
wizards:
- model: m.menu.wizard
  method: send_out
  on: model
  values: [subject]
  creates:
  - model: m.made
  creates_evidence: test fixture
  note: opened from a menu
  evidence: test fixture
- model: m.menu.wizard
  method: send_quiet
  on: model
  evidence: test fixture
- model: m.row.wizard
  method: act_on_row
  evidence: test fixture
Y
{
    for my $bad (
        [ 'on a wizard that is not records or model', "  on: sometimes\n", qr/wizard m\.w go: on must be records or model/ ],
        [ 'context_from_record on an on: model wizard', "  on: model\n  context_from_record: [default_x]\n", qr/context_from_record names a record/ ],
        [ 'undo on an on: model wizard', "  on: model\n  undo: a\n", qr/undo names an action of the record/ ],
    ) {
        put( 'm.x', 18, "model: m.x\nseries: 18\nactions:\n- method: a\n  evidence: e\nwizards:\n- model: m.w\n  method: go\n  evidence: e\n$bad->[1]" );
        like( caught { Odoo::Ops::Behaviour->load( model => 'm.x', series => 18, dirs => ["$tmp/behaviours"] ) }, $bad->[2], "a file with $bad->[0] is refused as config" );
    }
    my $b = Odoo::Ops::Behaviour->load( model => 'm.target', series => 18, dirs => ["$tmp/behaviours"] );
    ok( $b->on_model( $b->wizard( 'm.menu.wizard', 'send_out' ) ), 'on: model is read on a wizard' );
    ok( !$b->on_model( $b->wizard( 'm.row.wizard', 'act_on_row' ) ), 'the default is on: records' );
}

my %f = ( id => { type => 'integer', store => 1 } );
my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'm.target'  => { %f, name => $c->(), display_name => $c->() },
    'm.menu.wizard' => { %f, subject => $c->() },
    'm.row.wizard'  => { %f },
    'm.made'    => { %f, display_name => $c->(), create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'ir.model'  => { %f, model => $c->(), transient => { type => 'boolean', store => 1 } },
    'ir.module.module' => { %f, name => $c->(), state => $c->() },
);
sub make_fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'm.target' => [ { id => 1, name => 'One', display_name => 'One' } ],
            'm.made'   => [],
            'ir.model' => [ { model => 'm.made', transient => 0 } ],
            'ir.module.module' => [ { name => 'm_mod', state => 'installed' } ],
        },
        methods => {
            'm.menu.wizard.create'    => sub ( $fake, $margs, $kw ) { $fake->_create( 'm.menu.wizard', { %{ $margs->[0] } } ) },
            'm.menu.wizard.send_out'  => sub ( $fake, $margs, $kw ) { $fake->_create( 'm.made', { display_name => 'mail' } ); return { type => 'ir.actions.client', tag => 'display_notification' } },
            'm.menu.wizard.send_quiet' => sub { JSON::PP::true },
            'm.row.wizard.create'     => sub ( $fake, $margs, $kw ) { $fake->_create( 'm.row.wizard', {} ) },
        },
    );
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/behaviours"] );
}
sub wiz ( $fake, %p ) { $reg->class_for('core.wizard')->new( ctx => ctx_for($fake), params => { for => 'm.target', model => 'm.menu.wizard', method => 'send_out', %p } )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub usage_like ( $code, $re, $name ) {
    my $e = caught { $code->() };
    ok( ref $e && $e->isa('Odoo::Error') && $e->kind eq 'usage' && $e->message =~ $re, $name ) or diag "$e";
}

{
    my $f = make_fake();
    usage_like( sub { wiz( $f, records => '1' ) }, qr/opened from a menu, not from a record: it takes no records/, 'records is refused for an on: model wizard' );
    usage_like( sub { wiz( $f, model => 'm.row.wizard', method => 'act_on_row' ) }, qr/acts on records: records is required/, 'a wizard on records still needs records' );
    my $plan = wiz( $f, values => '{"subject":"June"}' );
    is_deeply( $plan->buckets, { wizard => 1 }, 'one wizard change, no records needed' );
    my $ch = $plan->changes->[0];
    is_deeply( $ch->{vals}{ids}, [], 'it names no record' );
    ok( !grep( { /\Aactive_/ } keys %{ $ch->{vals}{context} } ), 'and the context carries no active_* key' );
    like( $ch->{line}, qr/^m\.menu\.wizard send_out; no records; values \{"subject":"June"\}; context \{\}; creates: m\.made$/, 'the line says no records' );
    is( scalar( @{ $f->object_calls('send_out') } ) + scalar( @{ $f->object_calls('create') } ), 0, 'planning created and called nothing' );
    my ( $res ) = go( $f, $plan );
    ok( $res->ok, 'applied' );
    my $calls = $f->object_calls('send_out');
    is( scalar @$calls, 1, 'the wizard method was called once' );
    my $cr = $f->object_calls('create');
    is_deeply( $cr->[0][7], [ { subject => 'June' } ], 'the transient was created with the values' );
    ok( !exists $cr->[0][8]{context}{active_ids}, '... and no active_ids in the context' );
    my $says = $res->to_hash->{custom}[0]{returned}{says};
    like( $says, qr/^m\.menu\.wizard \d+: send_out; Odoo answered with an action: ir\.actions\.client/, 'it says what Odoo answered' );
    is( scalar @{ $res->to_hash->{custom}[0]{created} }, 1, 'the record made is named' );
    unlike( $says, qr/nothing read back/, '... so the made line is the read-back' );
    my $q = wiz( $f, method => 'send_quiet' );
    my ($r2) = go( $f, $q );
    like( $r2->to_hash->{custom}[0]{returned}{says}, qr/; Odoo answered with true; nothing read back: a wizard opened with no records has none$/, 'with nothing listed the line says nothing was read back' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($f), $res->to_hash->{journal} );
    my ($hold) = grep { $_->{action} eq 'hold' } @{ $rev->changes };
    ok( $hold && $hold->{bucket} eq 'irreversible', 'the revert is held irreversible' );
}

# ---- F6: what core.doctor says of the newest run -------------------------------------------------------------------------
sub spew ( $path, $data ) { open my $fh, '>', $path or die $!; print {$fh} JSON::PP->new->canonical->encode($data); close $fh }
sub runs_check ( $name, $result, $record = undef ) {
    my $root = "$tmp/doctor-$name";
    mkdir $root;
    my $d = "$root/20261017100000-core.import";
    mkdir $d;
    spew( "$d/result.json", $result );
    spew( "$d/run.json", $record ) if $record;
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $root );
    return Odoo::Ops::Core::Doctor->_runs_check($cfg);
}
{
    my $r = runs_check( 'partly', { counts => { done => 1, failed => 1, not_attempted => 5, held => 0, skipped => 0 } } );
    is( $r->{status}, 'warn', 'a run that stopped after some changes warns' );
    like( $r->{detail}, qr/newest run 20261017100000-core\.import: partly-applied \(done 1, failed 1, not attempted 5\);/, '... in the registry\'s state and counts' );
    unlike( $r->{detail}, qr/applied with/, '... not "applied with"' );
    my $f = runs_check( 'failed', { counts => { done => 0, failed => 1, not_attempted => 2 } } );
    is( $f->{status}, 'warn', 'a run that stopped at its first change warns' );
    like( $f->{detail}, qr/: failed \(done 0, failed 1, not attempted 2\);/, '... as failed' );
    my $k = runs_check( 'clean', { counts => { done => 3, failed => 0, not_attempted => 0 } } );
    is( $k->{status}, 'ok', 'a clean run is ok' );
    like( $k->{detail}, qr/: applied;/, '... and says applied' );
    my $rec = runs_check( 'record', { counts => { done => 1, failed => 1, not_attempted => 0 } }, { state => 'closed' } );
    like( $rec->{detail}, qr/: closed \(done 1, failed 1, not attempted 0\);/, 'the registry\'s own state is the word used (a closed run reads closed)' );
    is( $rec->{status}, 'ok', '... and a run the caller closed does not warn' );
    my $res = runs_check( 'resumed', { counts => { done => 1, failed => 1, not_attempted => 0 } }, { state => 'applied' } );
    is( $res->{status}, 'ok', 'a run the registry reads applied does not warn' );
}

done_testing;
