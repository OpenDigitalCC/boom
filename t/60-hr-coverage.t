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

# HR coverage on 18 (docs/specs/actions-3.md, part B). The shipped behaviour files for contracts, public holidays, resource
# bookings, timesheet timers, timesheet autodraft and shift planning load, list what they say they list, carry the live run
# that proved each entry, and drive core.action and core.wizard on a fake: a listed method is planned with the creates
# words, an unlisted one (the cron method, a private one, a model-level one) is refused by name, a module that is not
# installed is not applicable here. core.configure reads a company-related setting from the company, not from default_get.
# The live proof is t/60-hr-coverage-live.t.

my $dir = 'behaviours';
sub beh ($model) { Odoo::Ops::Behaviour->from_file("$dir/$model/18.yaml") }
sub methods ($list) { [ sort map { $_->{method} } @$list ] }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# ---- the files --------------------------------------------------------------------------------------------------------
my $c = beh('hr.contract');
is( $c->state_info->{written_by}, 'write', 'hr.contract: the state is written (no public method of hr_contract changes it)' );
is_deeply( methods( $c->actions ), ['action_update_overtime'], 'hr.contract lists action_update_overtime' );
is( $c->action('action_update_overtime')->{module}, 'hr_contract_update_overtime', '... of its module' );
my $rn = $c->wizard( 'hr.contract.renew.wizard', 'action_renew_contract' );
is( $rn->{module}, 'hr_contract_renew', 'hr.contract lists the renew wizard of hr_contract_renew' );
is_deeply( [ $c->creates($rn) ], [ { model => 'hr.contract' } ], '... and that it makes a contract' );
is_deeply( $rn->{context_from_record}, ['default_contract_id'], '... for one contract' );

my $ph = beh('calendar.public.holiday');
my $ny = $ph->wizard( 'calendar.public.holiday.next.year', 'create_public_holidays' );
ok( $ny, 'calendar.public.holiday lists the next-year wizard' );
is_deeply( [ map { $_->{model} } $ph->creates($ny) ], [ 'calendar.public.holiday', 'calendar.public.holiday.line', 'calendar.event' ], '... which makes the year, its lines and their events' );
is_deeply( methods( $ph->actions ), [], '... and no action: the model has no state and no validate method' );

my $rb = beh('resource.booking');
is_deeply( methods( $rb->actions ), [qw(action_cancel action_confirm action_schedule action_unschedule)], 'resource.booking lists its four methods' );
is( $rb->state_rule->{field}, 'state', '... the state is changed by actions' );

my $aal = beh('account.analytic.line');
is_deeply( methods( $aal->actions ), [qw(action_autodraft_timesheet_sheets button_end_work button_resume_work)], 'account.analytic.line lists the timer and autodraft methods' );
my ($auto) = $aal->creates( $aal->action('action_autodraft_timesheet_sheets') );
is_deeply( $auto, { model => 'hr_timesheet.sheet', link => 'sheet_id' }, '... autodraft makes a sheet, named by sheet_id' );
is( $aal->action('button_resume_work')->{wizard}, 'hr.timesheet.switch', '... resume answers with the timer wizard' );
my $sw = $aal->wizard( 'hr.timesheet.switch', 'action_switch' );
is_deeply( [ $aal->creates($sw) ], [ { model => 'account.analytic.line' } ], '... which makes a line' );
like( $sw->{note}, qr/running_timer_id given in the values \(false for none\)/, '... and its note says how to start with the search for a running timer off' );

my $pt = beh('project.task');
is_deeply( methods( $pt->actions ), [qw(button_end_work button_start_work)], 'project.task lists the timer buttons' );
is( $pt->action('button_start_work')->{wizard}, 'hr.timesheet.switch', '... start answers with the timer wizard' );
ok( $pt->wizard( 'hr.timesheet.switch', 'action_switch' ), '... and lists the wizard' );

my $sp = beh('hr.shift.planning');
is_deeply( [ map { $_->{model} } $sp->creates( $sp->action('generate_shifts') ) ], ['hr.shift.planning.shift'], 'hr.shift.planning generate_shifts makes shifts' );
is_deeply( [ map { $_->{model} } $sp->creates( $sp->action('regenerate_shifts') ) ], ['hr.shift.planning.shift'], '... and regenerate_shifts' );

my $ap = beh('hr.applicant');
is( $ap->action($_)->{module}, 'hr_recruitment_survey', "hr.applicant $_ is of hr_recruitment_survey" ) for qw(action_print_survey action_send_survey);

# every entry this part added cites the live run that proved it, and the row with no public method says why
for my $m ( [ 'hr.contract', 'actions' ], [ 'hr.contract', 'wizards' ], [ 'calendar.public.holiday', 'wizards' ], [ 'resource.booking', 'actions' ], [ 'account.analytic.line', 'actions' ],
    [ 'account.analytic.line', 'wizards' ], [ 'project.task', 'actions' ], [ 'project.task', 'wizards' ] ) {
    my ( $model, $kind ) = @$m;
    my @bad = grep { $_->{evidence} !~ /t\/60-hr-coverage-live\.t/ } @{ beh($model)->$kind };
    is( scalar @bad, 0, "every $model $kind entry cites t/60-hr-coverage-live.t" ) or diag explain [ map { $_->{method} } @bad ];
}
for my $m ( [ 'hr.employee', qr/register_attendance.*on: model/s ], [ 'hr.contract', qr/update_state is a model method/ ], [ 'calendar.public.holiday', qr/not hr\.holidays\.public/ ],
    [ 'hr_timesheet.sheet', qr/adds no method to the sheet/ ] ) {
    open my $fh, '<', "$dir/$m->[0]/18.yaml" or die $!;
    local $/;
    like( <$fh>, $m->[1], "behaviours/$m->[0]/18.yaml says why it lists what it lists" );
}

# ---- the operations on a fake, with the shipped files ------------------------------------------------------------------------
my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
my $f   = sub { { type => 'char', store => 1 } };
my $i   = sub { { type => 'integer', store => 1 } };
my %fields = (
    'hr.contract' => { id => $i->(), name => $f->(), display_name => $f->(), state => $f->() },
    'resource.booking' => { id => $i->(), name => $f->(), display_name => $f->(), state => $f->() },
    'calendar.public.holiday' => { id => $i->(), display_name => $f->(), year => $i->(), create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'calendar.public.holiday.line' => { id => $i->(), display_name => $f->(), create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'calendar.event' => { id => $i->(), display_name => $f->(), create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'calendar.public.holiday.next.year' => { id => $i->(), year => $i->(), public_holiday_ids => { type => 'many2many', relation => 'calendar.public.holiday', store => 1 } },
    'account.analytic.line' => { id => $i->(), name => $f->(), display_name => $f->() },
    'hr.employee' => { id => $i->(), name => $f->(), display_name => $f->() },
    'ir.module.module' => { id => $i->(), name => $f->(), state => $f->() },
);
sub make_fake ( $modules ) {
    my $fake = Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'hr.contract'      => [ { id => 1, name => 'C1', display_name => 'C1', state => 'open' } ],
            'resource.booking' => [ { id => 1, name => 'B1', display_name => 'B1', state => 'scheduled' } ],
            'calendar.public.holiday' => [ { id => 1, display_name => '2087 (Iceland)', year => 2087, create_uid => 0 } ],
            'account.analytic.line' => [ { id => 1, name => 'L1', display_name => 'L1' } ],
            'hr.employee' => [ { id => 1, name => 'E1', display_name => 'E1' } ],
            'ir.module.module' => [ map { { name => $_, state => 'installed' } } @$modules ],
        },
        methods => {
            'hr.contract.action_update_overtime' => sub { return undef },
            'resource.booking.action_confirm'    => sub ( $fk, $a, $kw ) { $fk->record( 'resource.booking', $a->[0][0] )->{state} = 'confirmed'; return undef },
            'calendar.public.holiday.next.year.create_public_holidays' => sub ( $fk, $a, $kw ) {
                my $y = $fk->_create( 'calendar.public.holiday', { display_name => '2088 (Iceland)', year => 2088 } );
                $fk->_create( 'calendar.public.holiday.line', { display_name => 'spring' } );
                $fk->_create( 'calendar.event', { display_name => 'spring (Iceland)' } );
                return { type => 'ir.actions.act_window', res_model => 'calendar.public.holiday', view_mode => 'list,form', domain => [ [ 'id', 'in', [$y] ] ] };
            },
        },
    );
    return $fake;
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => [$dir] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ( $fake, $plan ) {
    my $d = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => 'tester' );
    return Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $d );
}
sub refusal ( $e, $code ) { ok( ref $e && $e->isa('Odoo::Error') && $e->kind eq 'refused' && ( $e->code // '' ) eq $code, "refused/$code" ) or diag "$e" }

my @mods = qw(hr analytic project hr_contract hr_contract_update_overtime hr_contract_renew resource_booking calendar_public_holiday project_timesheet_time_control hr_attendance hr_attendance_rfid);
my $fake = make_fake( \@mods );

my $plan = run_op( $fake, 'core.action', model => 'hr.contract', record => 1, method => 'action_update_overtime' );
like( $plan->changes->[0]{line}, qr/action_update_overtime; state open; creates: not listed$/, 'core.action hr.contract action_update_overtime: the plan shows the state and creates: not listed' );
my $res = go( $fake, $plan );
ok( $res->ok, '... applied' );
like( $res->to_hash->{custom}[0]{returned}{says}, qr/Odoo answered with nothing/, '... Odoo answered with nothing' );

my $e = caught { run_op( $fake, 'core.action', model => 'hr.contract', record => 1, method => 'update_state' ) };
refusal( $e, 'unlisted-action' );
like( $e->fix, qr{behaviours/hr\.contract/18\.yaml}, '... update_state (the cron method): the fix names the behaviour file' );
$e = caught { run_op( $fake, 'core.action', model => 'hr.employee', record => 1, method => 'register_attendance', args => ['card'] ) };
ok( ref $e && $e->kind eq 'usage' && $e->message =~ /takes no records/, 'register_attendance is a model-level entry: a record is refused as usage' ) or diag "$e";
$plan = run_op( $fake, 'core.action', model => 'hr.employee', method => 'register_attendance', args => ['card'] );
like( $plan->changes->[0]{line}, qr/^hr\.employee: register_attendance\(card_code="card"\); no records; creates: hr\.attendance$/, '... with the card code alone the plan is one change with no record' );
$e = caught { run_op( $fake, 'core.action', model => 'hr.employee', record => 1, method => '_attendance_action_change' ) };
refusal( $e, 'unlisted-action' );
like( $e->message, qr/private/, '... _attendance_action_change is private' );

$plan = run_op( $fake, 'core.action', model => 'resource.booking', record => 1, method => 'action_confirm' );
$res  = go( $fake, $plan );
like( $res->to_hash->{custom}[0]{returned}{says}, qr/state scheduled -> confirmed/, 'resource.booking action_confirm: the state is read back before and after' );

$plan = run_op( $fake, 'core.wizard', model => 'calendar.public.holiday.next.year', for => 'calendar.public.holiday', records => 1, method => 'create_public_holidays',
    values => { public_holiday_ids => [ [ 6, 0, [1] ] ], year => 2088 } );
like( $plan->changes->[0]{line}, qr/creates: calendar\.public\.holiday, calendar\.public\.holiday\.line, calendar\.event$/, 'core.wizard next-year: the plan line names the models looked in' );
$res = go( $fake, $plan );
ok( $res->ok, '... applied' ) or diag join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} };
is_deeply( [ map { $_->{model} } @{ $res->to_hash->{custom}[0]{created} // [] } ], [ 'calendar.public.holiday', 'calendar.public.holiday.line', 'calendar.event' ], '... the result names the year, the line and the event Odoo made' );

# a module that is not installed
my $bare = make_fake( [qw(hr analytic project hr_contract hr_contract_update_overtime resource_booking calendar_public_holiday hr_attendance)] );
$e = caught { run_op( $bare, 'core.action', model => 'account.analytic.line', record => 1, method => 'button_end_work' ) };
refusal( $e, 'not-applicable' );
like( $e->message, qr/module project_timesheet_time_control is not installed/, '... button_end_work without project_timesheet_time_control names the module' );
$e = caught { run_op( $bare, 'core.wizard', model => 'hr.contract.renew.wizard', for => 'hr.contract', records => 1, method => 'action_renew_contract', values => {} ) };
refusal( $e, 'not-applicable' );
like( $e->message, qr/module hr_contract_renew is not installed/, '... the renew wizard without hr_contract_renew names the module' );

# resource.booking's state is changed by actions: core.import does not write it
{
    my $p = run_op( $fake, 'core.import', model => 'resource.booking', key => ['name'], records => [ { name => 'B1', state => 'confirmed' } ] );
    my ($h) = grep { $_->{bucket} eq 'state-field' && $_->{action} eq 'hold' } @{ $p->changes };
    ok( $h, 'core.import of state on resource.booking is held state-field' );
    like( $h->{reason}, qr/core\.action/, '... naming core.action' ) if $h;
    $p = run_op( $fake, 'core.import', model => 'hr.contract', key => ['name'], records => [ { name => 'C1', state => 'close' } ] );
    ok( !( grep { $_->{bucket} eq 'state-field' } @{ $p->changes } ), 'core.import of state on hr.contract is not held: the state is a status-bar write' );
}

# ---- core.configure: a company-related setting is read from the company ----------------------------------------------------------
{
    my $company_has = 1;
    my $cf = Odoo::Test::FakeOdoo->new( fields => {
            'ir.module.module'    => { name => $f->(), state => $f->() },
            'res.company'         => { name => $f->() },
            'res.config.settings' => { timesheet_sheets_autodraft => { type => 'boolean' }, hr_employee_self_edit => { type => 'boolean' } },
        }, records => { 'ir.module.module' => [], 'res.company' => [ { id => 1, name => 'Only Co' } ] } );
    my @calls;
    # default_get leaves out the field that is related to the company; onchange computes it from the company
    $cf->{methods}{'res.config.settings.default_get'} = sub ( $fk, $a, $kw ) { push @calls, 'default_get'; return { map { $_ => 0 } grep { $_ ne 'timesheet_sheets_autodraft' } @{ $a->[0] } } };
    $cf->{methods}{'res.config.settings.onchange'}    = sub ( $fk, $a, $kw ) { push @calls, 'onchange'; return { value => { company_id => 1, timesheet_sheets_autodraft => $company_has } } };
    my $cctx = Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $cf, retries => [0] );
    my $want = sub ($v) {
        my $file = "$tmp/want-$v.yaml";
        open my $fh, '>', $file or die $!;
        print {$fh} "settings:\n  timesheet_sheets_autodraft: $v\n";
        close $fh;
        return $reg->class_for('core.configure')->new( ctx => $cctx, params => { file => $file } )->run;
    };
    is_deeply( $want->('false')->buckets, { settings => 1 }, 'core.configure: a company that has timesheet_sheets_autodraft on plans the change to off (default_get left it out)' );
    is_deeply( $want->('true')->buckets, { unchanged => 1 }, '... and the change to on is unchanged' );
    ok( ( grep { $_ eq 'onchange' } @calls ), '... the value was read with onchange' );
    $company_has = 0;
    is_deeply( $want->('false')->buckets, { unchanged => 1 }, 'a company that has it off: off is unchanged' );
    @calls = ();
    my $file = "$tmp/other.yaml";
    open my $fh, '>', $file or die $!;
    print {$fh} "settings:\n  hr_employee_self_edit: true\n";
    close $fh;
    is_deeply( $reg->class_for('core.configure')->new( ctx => $cctx, params => { file => $file } )->run->buckets, { settings => 1 }, 'a field default_get answers is planned from its answer' );
    ok( !( grep { $_ eq 'onchange' } @calls ), '... and onchange is not asked' );
}

done_testing;
