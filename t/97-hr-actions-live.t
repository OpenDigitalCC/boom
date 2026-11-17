use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# core.action and core.wizard live (docs/specs/actions-1.md), with the HR behaviour files of Odoo 18, on the
# the OOM-owned HR instance oomhr18 and, for the one check that needs a missing module, on a plain 18. Every record is made here
# under the stamp act-1016 and taken away at the end (reverted, cancelled, deleted, or archived with a LEFT line);
# no existing record is touched. FACT lines are what the run saw, for MAPPER-SPEC and TEST-RESULTS.
#
# Gated like t/49: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_ACTIONS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACTIONS=1 to run the live actions' if ( $ENV{ODOO_OOM_LIVE_ACTIONS} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;
use Odoo::Ops::PlanPrint;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $T   = JSON::PP::true;
my $F   = JSON::PP::false;
my $json = JSON::PP->new->canonical;

# one raw call, in a scope of its own: the seeding and the clean-up are not an operation
sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ] )->[0] }
sub mk ( $model, $vals, $c = {} ) { my $id = rpc( $model, 'create', [$vals], { context => $c } ); return ref $id ? $id->[0] : $id }
# a read finds an archived record that a search leaves out (an application refused by its wizard is one); display_name
# is asked for because Odoo answers a read of id alone without looking for the record
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'read', [ [$id], ['display_name'] ] ) };
    return !@$r if $r;
    my $e = $@;
    return ( ref $e && $e->can('fault_category') && ( $e->fault_category // '' ) eq 'missing' ) ? 1 : 0;
}
sub installed ($name) { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } }

sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'actions-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub hold ( $plan, $bucket ) { return ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub says ($res) { return $res->to_hash->{custom}[0]{returned}{says} }
sub ret ($res)  { return $res->to_hash->{custom}[0]{returned} }
# what Odoo made as a side effect of the change (docs/specs/actions-2.md): [ { model, id, name, state } ]
sub madeof ($res) { return $res->to_hash->{custom}[0]{created} // [] }
sub of_model ($list, $m) { return grep { $_->{model} eq $m } @$list }
sub madefact ($what, $res) { fact( $what, join( '; ', Odoo::Ops::PlanPrint::made_lines( madeof($res) ) ) || 'made: nothing' ) }
# the revert plan of a done change, not applied
sub revplan ($res) { return Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ) }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
# the action on the model's record: plan, apply, the result
sub act ( $model, $id, $method, %more ) { return go( 'core.action', model => $model, record => $id, method => $method, %more ) }
sub st ( $model, $id, $f = 'state' ) { return rd( $model, $id, $f )->{$f} }

my $series = $ctx->client->server_series;
plan skip_all => "the HR behaviour files are for Odoo 18; this server is $series" if $series !~ /\A18/;
ok( $ctx->client->uid, "signed in on Odoo $series" );

# ---- a module that is not here: the one refusal that needs a plain 18 ---------------------------------------------------
if ( installed('hr_expense') && !installed('hr_expense_cancel') ) {
    my $e = refused { run_op( 'core.action', model => 'hr.expense.sheet', record => 1, method => 'action_cancel' ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-applicable', 'hr.expense.sheet action_cancel: refused/not-applicable' ) or diag "$e";
    like( $e->message, qr/not applicable here: module hr_expense_cancel is not installed/, '... naming the module' );
    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'hr.expense.sheet' );
    my ($x) = grep { $_->{method} eq 'action_cancel' } @{ $d->{actions} };
    is( $x->{here}, 'not applicable here (module hr_expense_cancel)', 'describe lists it as not applicable here' );
    fact( 'not-applicable', $e->message );
}
# ---- core hr_expense without the OCA hr_expense_invoice: the draft journal entry is made at approve (docs/specs/actions-2.md) ----
# On a plain 18 the report's approve makes one draft vendor bill (account_move_ids); its reset deletes it. Nothing is posted.
if ( installed('hr_expense') && !installed('hr_expense_invoice') && !installed('hr_holidays') ) {
    my $tg   = 'act-1016 ' . substr( time, -5 );
    my $emp  = mk( 'hr.employee', { name => "$tg Employee" } );
    my $prod = rpc( 'product.product', 'search', [ [ [ 'can_be_expensed', '=', 1 ] ] ], { limit => 1 } )->[0];
    my $ex   = mk( 'hr.expense', { name => "$tg expense", employee_id => $emp, product_id => $prod, total_amount_currency => 25 } );
    my ( undef, $sub ) = act( 'hr.expense', $ex, 'action_submit_expenses' );
    my $sheet = rd( 'hr.expense', $ex, 'sheet_id' )->{sheet_id}[0];
    my ($ms) = of_model( madeof($sub), 'hr.expense.sheet' );
    ok( $ms && $ms->{id} == $sheet, 'plain 18: action_submit_expenses names the report Odoo made' ) or diag explain madeof($sub);
    act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    my ( $plan, $ap ) = act( 'hr.expense.sheet', $sheet, 'action_approve_expense_sheets' );
    like( $plan->changes->[0]{line}, qr/; creates: account\.move$/, '... the approve plan says which model is looked in' );
    ok( $ap->ok, '... approve applied' ) or diag failmsg($ap);
    my @mv  = of_model( madeof($ap), 'account.move' );
    my $ids = rd( 'hr.expense.sheet', $sheet, 'account_move_ids' )->{account_move_ids};
    is_deeply( [ map { $_->{id} } @mv ], $ids, '... the draft journal entry Odoo made is named, and account_move_ids of the report agrees' ) or diag explain madeof($ap);
    is( $mv[0]{state}, 'draft', '... in draft' ) if @mv;
    ok( ( grep { $_->{field} eq 'account_move_ids' && $_->{made} } @{ ret($ap)->{links} // [] } ), '... and the link reads back as made' );
    madefact( 'plain 18 hr.expense.sheet action_approve_expense_sheets made', $ap );
    act( 'hr.expense.sheet', $sheet, 'action_reset_expense_sheets' );
    ok( !@{ rd( 'hr.expense.sheet', $sheet, 'account_move_ids' )->{account_move_ids} }, '... the reset took the draft entry away' );
    my @gone;
    for ( [ 'hr.expense.sheet', $sheet ], [ 'hr.expense', $ex ], [ 'hr.employee', $emp ] ) {
        eval { rpc( $_->[0], 'unlink', [ [ $_->[1] ] ] ) };
        push @gone, "$_->[0] $_->[1]" if !gone( $_->[0], $_->[1] );
    }
    diag 'LEFT ' . $series . ': ' . ( join( '; ', @gone ) || 'nothing' );
}

if ( !( installed('hr_holidays') && installed('hr_expense') && installed('payroll') && installed('hr_timesheet_sheet') ) ) {
    diag 'hr_holidays, hr_expense, payroll and hr_timesheet_sheet are needed for the rest: not run here';
    done_testing;
    exit 0;
}

my $stamp  = 'act-1016';
my $tail   = substr( time, -5 );
my $tag    = "$stamp $tail";
my %made;     # model => [ids] in the order made
my ( @left, @partners );
sub made ( $model, $id ) { push @{ $made{$model} }, $id; return $id }
sub seed ( $model, $vals, $c = {} ) { return made( $model, mk( $model, $vals, $c ) ) }

# ---- the clean-up: everything the stamp made goes, or is archived and named; it runs at the end and when the test dies
my @moves_before;
my $cleaned;
my $cleanup = sub {
    return if $cleaned++;
    local $@;
    # a leave and an allocation in a state Odoo deletes from; payslips cancelled first
    for my $id ( @{ $made{'hr.payslip'} // [] } ) {
        next if gone( 'hr.payslip', $id );
        eval { rpc( 'hr.payslip', 'action_payslip_cancel', [ [$id] ] ) } if st( 'hr.payslip', $id ) !~ /^(?:draft|cancel)\z/;
    }
    my %order = (
        'hr.payslip' => 1, 'hr.payslip.run' => 2, 'hr.appraisal' => 3, 'hr_timesheet.sheet' => 4, 'hr.leave' => 5, 'hr.leave.allocation' => 6,
        'hr.expense' => 7, 'hr.expense.sheet' => 8, 'hr.contract' => 9, 'hr.applicant' => 10, 'hr.employee' => 11, 'hr.candidate' => 12, 'hr.job' => 13,
        'res.users' => 14, 'hr.leave.type' => 15,
    );
    for my $model ( sort { ( $order{$a} // 99 ) <=> ( $order{$b} // 99 ) } keys %made ) {
        for my $id ( reverse @{ $made{$model} } ) {
            next if gone( $model, $id );
            if ( $model eq 'hr.contract' ) { eval { rpc( 'hr.contract', 'write', [ [$id], { state => 'cancel' } ] ) } }
            # an employee or a login keeps its contact behind: it goes too, or is archived and named
            my $partner = $model eq 'hr.employee' ? eval { rd( $model, $id, 'work_contact_id' )->{work_contact_id} } : $model eq 'res.users' ? eval { rd( $model, $id, 'partner_id' )->{partner_id} } : undef;
            push @partners, $partner->[0] if ref $partner eq 'ARRAY';
            eval { rpc( $model, 'unlink', [ [$id] ], { context => { active_test => $F } } ) };
            next if gone( $model, $id );
            eval { rpc( $model, 'write', [ [$id], { active => $F } ] ) };
            push @left, "$model $id (archived)";
        }
    }
    my %seen;
    for my $p ( grep { !$seen{$_}++ } @partners ) {
        next if gone( 'res.partner', $p );
        eval { rpc( 'res.partner', 'unlink', [ [$p] ], { context => { active_test => $F } } ) };
        next if gone( 'res.partner', $p );
        eval { rpc( 'res.partner', 'write', [ [$p], { active => $F } ] ) };
        push @left, "res.partner $p (archived)";
    }
    my @after = @{ rpc( 'account.move', 'search', [ [] ], { context => { active_test => $F } } ) };
    my %was = map { $_ => 1 } @moves_before;
    my @new = grep { !$was{$_} } @after;
    push @left, 'account.move ' . join( ',', @new ) . ' (posted by action_sheet_move_post and reversed by action_reset_expense_sheets: Odoo keeps a posted entry and its reversal)' if @new;
};
END { $cleanup->() if $cleanup }

# ---- seed: an employee with a login, a contract, two leave types ------------------------------------------------------
my $emp  = seed( 'hr.employee', { name => "$tag Employee" } );
# the contact Odoo makes with the employee is replaced by the login's own once they are linked, and stays behind
push @partners, $_->[0] for grep { ref } rd( 'hr.employee', $emp, 'work_contact_id' )->{work_contact_id};
my $user = seed( 'res.users', { name => "$tag User", login => "act-1016-$tail\@example.invalid", email => "act-1016-$tail\@example.invalid" }, { no_reset_password => $T } );
rpc( 'hr.employee', 'write', [ [$emp], { user_id => $user } ] );
my $lt1 = seed( 'hr.leave.type', { name => "$tag Type", leave_validation_type => 'hr', requires_allocation => 'no', request_unit => 'day' } );
my $lt2 = seed( 'hr.leave.type', { name => "$tag Alloc Type", leave_validation_type => 'hr', requires_allocation => 'yes', allocation_validation_type => 'hr', request_unit => 'day' } );
# the instance holds no demo data: a salary rule and a structure are made under the stamp
my $cat    = rpc( 'hr.salary.rule.category', 'search', [ [ [ 'code', '=', 'BASIC' ] ] ], { limit => 1 } )->[0];
my $rule   = seed( 'hr.salary.rule', { name => "$tag rule", code => "ACT" . $tail, category_id => $cat, sequence => 1, amount_select => 'fix', amount_fix => 100, condition_select => 'none', condition_python => 'result = True' } );
my $struct = seed( 'hr.payroll.structure', { name => "$tag structure", code => "ACTS" . $tail, rule_ids => [ [ 6, 0, [$rule] ] ] } );
my $stype  = rpc( 'hr.payroll.structure.type', 'search', [ [] ], { limit => 1 } )->[0] // do { my $t = rpc( 'hr.payroll.structure.type', 'create', [ { name => "$tag type" } ] ); ref $t ? $t->[0] : $t };
my $con    = seed( 'hr.contract', { name => "$tag contract", employee_id => $emp, wage => 3000, date_start => '2031-01-01', structure_type_id => $stype, struct_id => $struct, state => 'open' } );
ok( $emp && $user && $lt1 && $lt2 && $con, "seeded under stamp $tag" );

# ---- describe and the refusals by name ---------------------------------------------------------------------------------
{
    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'hr.leave' );
    is_deeply( [ sort map { $_->{method} } @{ $d->{actions} } ], [qw(action_approve action_cancel action_refuse action_reset_confirm action_validate)], 'describe lists the five listed methods of hr.leave' );
    ok( !( grep { ( $_->{here} // 'applies' ) ne 'applies' } @{ $d->{actions} } ), '... all applicable here' );
    my $w = $reg->class_for('core.wizard')->describe_model( $ctx, 'hr.leave' );
    is( $w->{wizards}[0]{model}, 'hr.holidays.cancel.leave', 'describe lists the cancel wizard' );

    my $leave = seed( 'hr.leave', { employee_id => $emp, holiday_status_id => $lt1, request_date_from => '2031-03-03', request_date_to => '2031-03-03', private_name => "$tag refusals" } );
    my $e = refused { run_op( 'core.action', model => 'hr.leave', record => $leave, method => 'action_documents' ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'unlisted-action', 'a public method that is not listed: refused/unlisted-action' ) or diag "$e";
    like( $e->fix, qr{behaviours/hr\.leave/18\.yaml}, '... the fix names the behaviour file' );
    fact( 'unlisted-action', "$e; fix: " . $e->fix );
    $e = refused { run_op( 'core.action', model => 'hr.leave', record => $leave, method => '_action_user_cancel' ) };
    ok( $e && $e->code eq 'unlisted-action' && $e->message =~ /private/, 'a method that starts with _ is refused' );
    $e = refused { run_op( 'core.wizard', model => 'hr.holidays.cancel.leave', for => 'hr.leave', records => $leave, method => 'unlink', values => '{}' ) };
    ok( $e && $e->code eq 'unlisted-wizard', 'a wizard method that is not listed: refused/unlisted-wizard' ) or diag "$e";
    fact( 'unlisted-wizard', "$e; fix: " . $e->fix );
    $e = refused { run_op( 'core.action', model => 'hr.leave.type', record => $lt1, method => 'toggle_active' ) };
    ok( $e && $e->code eq 'unlisted-action', 'a model with no behaviour file lists nothing' );

    # the import hold: state is never written
    my $p = run_op( 'core.import', model => 'hr.leave', key => ['private_name'], records => [ { private_name => "$tag refusals", state => 'validate' } ] );
    ok( hold( $p, 'state-field' ), 'core.import of state on hr.leave is held state-field' ) or diag explain $p->buckets;
    like( hold( $p, 'state-field' )->{reason}, qr/core\.action/, '... and names core.action' );
    fact( 'state-field hold', hold( $p, 'state-field' )->{reason} );
    is( st( 'hr.leave', $leave ), 'confirm', '... nothing was written' );
    for my $m ( [ 'hr.expense.sheet', 'approval_state', 'submit', 'name' ], [ 'hr_timesheet.sheet', 'state', 'confirm', 'employee_id' ], [ 'hr.payslip', 'state', 'done', 'name' ] ) {
        my ( $model, $f, $v, $key ) = @$m;
        my $q = run_op( 'core.import', model => $model, key => [$key], records => [ { $key => ( $key eq 'name' ? "$tag held" : $emp ), $f => $v } ] );
        ok( hold( $q, 'state-field' ), "core.import of $f on $model is held state-field" ) or diag explain $q->buckets;
    }
}

# ---- hr.leave: approve, refuse, reset to confirm; the revert; the window and the wizard ------------------------------------
{
    my $leave = seed( 'hr.leave', { employee_id => $emp, holiday_status_id => $lt1, request_date_from => '2031-03-10', request_date_to => '2031-03-10', private_name => "$tag leave" } );
    is( st( 'hr.leave', $leave ), 'confirm', 'a leave is made in confirm' );
    my $plan = run_op( 'core.action', model => 'hr.leave', record => $leave, method => 'action_approve' );
    is_deeply( $plan->buckets, { call => 1 }, 'core.action: one call change' );
    like( $plan->changes->[0]{line}, qr/action_approve; state confirm; creates: [^;]*$/, '... the plan shows the state as read now, and no prediction' );
    is( st( 'hr.leave', $leave ), 'confirm', '... planning wrote nothing' );
    my $res = apply($plan);
    ok( $res->ok, 'action_approve applied' ) or diag failmsg($res);
    is( st( 'hr.leave', $leave ), 'validate', '... the leave reads validate' );
    is_deeply( ret($res)->{state_before}, { state => 'confirm' }, '... the result says confirm before' );
    is_deeply( ret($res)->{state_after}, { state => 'validate' }, '... and validate after' );
    like( says($res), qr/state confirm -> validate; Odoo answered with true$/, '... and what Odoo answered' );
    fact( 'hr.leave action_approve', says($res) );
    my $rl = rd( 'hr.leave', $leave, 'meeting_id', 'first_approver_id' );
    fact( 'hr.leave after approve', 'meeting_id ' . ( $rl->{meeting_id} ? 'set' : 'none' ) . ', first_approver_id ' . ( $rl->{first_approver_id} ? 'set' : 'none' ) );

    my @rcl = of_model( madeof($res), 'resource.calendar.leaves' );
    ok( scalar(@rcl) >= 1, 'action_approve: Odoo made the resource leave as the acting user, and the result names it' ) or diag explain madeof($res);
    ok( ( grep { $_->{model} eq 'account.analytic.line' } @{ madeof($res) } ) || !installed('project_timesheet_holidays'), '... and the timesheet line, where project_timesheet_holidays is installed' );
    if ( $rl->{meeting_id} ) {
        my ($mt) = grep { $_->{field} eq 'meeting_id' } @{ ret($res)->{links} // [] };
        ok( $mt && !$mt->{made} && $mt->{id} == $rl->{meeting_id}[0], '... the calendar event meeting_id names is linked, not made in this call: the employee\'s own login made it' ) or diag explain ret($res)->{links};
        ok( !( grep { $_->{model} eq 'calendar.event' } @{ madeof($res) } ), '... and it is not in what the acting user made' );
    }
    madefact( 'hr.leave action_approve made', $res );

    # Odoo decides what a state allows
    my ( undef, $again ) = act( 'hr.leave', $leave, 'action_approve' );
    is( $again->to_hash->{counts}{failed}, 1, 'approving a validated leave: Odoo refuses' );
    like( failmsg($again), qr/must be confirmed/, '... in its own words' );
    fact( 'hr.leave action_approve of a validate leave', failmsg($again) );
    is( st( 'hr.leave', $leave ), 'validate', '... nothing changed' );

    # revert: action_refuse is the undo named for action_approve
    like( revplan($res)->changes->[0]{line}, qr/: action_refuse; Odoo made .*resource\.calendar\.leaves \d+.* when it ran; the revert does not remove it$/, 'the revert plan of the approve names what Odoo made' );
    my ( $rp, $rr ) = revert($res);
    is_deeply( $rp->buckets, { 'undo-action' => 1 }, 'revert of action_approve plans the named undo' );
    ok( $rr->ok, '... and applies' ) or diag failmsg($rr);
    is( st( 'hr.leave', $leave ), 'refuse', '... the leave is refused (action_refuse ran)' );
    fact( 'hr.leave revert of action_approve', says($rr) );

    my ( undef, $rc ) = act( 'hr.leave', $leave, 'action_reset_confirm' );
    ok( $rc->ok, 'action_reset_confirm applied' ) or diag failmsg($rc);
    is( st( 'hr.leave', $leave ), 'confirm', '... the leave reads confirm' );
    fact( 'hr.leave action_reset_confirm', says($rc) );
    my ( $up, undef ) = ( Odoo::Ops::Runner->revert_plan( $ctx, $rc->to_hash->{journal} ) );
    is_deeply( $up->buckets, { irreversible => 1 }, 'revert of action_reset_confirm: no undo in the file, held irreversible' );
    like( hold( $up, 'irreversible' )->{reason}, qr/action_reset_confirm has no undo named in the behaviour file/, '... naming the method' );

    # the window answer and the wizard
    act( 'hr.leave', $leave, 'action_approve' );
    my ( undef, $win ) = act( 'hr.leave', $leave, 'action_cancel' );
    like( says($win), qr/Odoo answered with a window: hr\.holidays\.cancel\.leave \(form\); it is a wizard: use core\.wizard --set model=hr\.holidays\.cancel\.leave --set for=hr\.leave --set method=action_cancel_leave/, 'action_cancel answers with a window and the line names core.wizard' );
    fact( 'hr.leave action_cancel', says($win) );
    is( st( 'hr.leave', $leave ), 'validate', '... OOM did not follow the window' );
    my $wplan = run_op( 'core.wizard', model => 'hr.holidays.cancel.leave', for => 'hr.leave', records => $leave, values => '{"reason":"act-1016 booked in error"}', method => 'action_cancel_leave' );
    like( $wplan->changes->[0]{line}, qr/values \{"reason":"act-1016 booked in error"\}; context \{.*"default_leave_id":$leave.*\}; $leave: state validate; creates: [^;]*$/, 'core.wizard plans the values, the context and the record with its state' );
    my $wres = apply($wplan);
    is( $wres->to_hash->{counts}{failed}, 1, 'the cancel wizard: Odoo refuses (the leave is not the acting user\'s own)' );
    like( failmsg($wres), qr/This time off cannot be cancelled/, '... in its own words' );
    fact( 'hr.holidays.cancel.leave action_cancel_leave', failmsg($wres) . ' (can_cancel needs the leave\'s employee to be the acting user)' );
    is( st( 'hr.leave', $leave ), 'validate', '... nothing changed' );
    # the leave goes back to a state Odoo deletes from
    act( 'hr.leave', $leave, 'action_refuse' );
    act( 'hr.leave', $leave, 'action_reset_confirm' );
    is( st( 'hr.leave', $leave ), 'confirm', 'the leave is back in confirm for the clean-up' );
}

# ---- hr.leave.allocation --------------------------------------------------------------------------------------------------
{
    my $al = seed( 'hr.leave.allocation', { name => "$tag allocation", employee_id => $emp, holiday_status_id => $lt2, number_of_days => 3, allocation_type => 'regular' } );
    is( st( 'hr.leave.allocation', $al ), 'confirm', 'an allocation is made in confirm' );
    my ( undef, $res ) = act( 'hr.leave.allocation', $al, 'action_approve' );
    ok( $res->ok, 'allocation action_approve applied' ) or diag failmsg($res);
    is( st( 'hr.leave.allocation', $al ), 'validate', '... the allocation reads validate' );
    fact( 'hr.leave.allocation action_approve', says($res) );
    my ( $rp, $rr ) = revert($res);
    is( st( 'hr.leave.allocation', $al ), 'refuse', 'its revert ran action_refuse' );
    my ( undef, $rs ) = act( 'hr.leave.allocation', $al, 'action_set_to_confirm' );
    is( st( 'hr.leave.allocation', $al ), 'confirm', 'action_set_to_confirm: confirm' );
}

# ---- an expense: submit, report, approve, post; the refuse wizard -------------------------------------------------------------
@moves_before = @{ rpc( 'account.move', 'search', [ [] ], { context => { active_test => $F } } ) };
{
    my $ex = seed( 'hr.expense', { name => "$tag expense", employee_id => $emp, product_id => rpc( 'product.product', 'search', [ [ [ 'can_be_expensed', '=', 1 ] ] ], { limit => 1 } )->[0], total_amount_currency => 25 } );
    my ( undef, $sub ) = act( 'hr.expense', $ex, 'action_submit_expenses' );
    ok( $sub->ok, 'hr.expense action_submit_expenses applied' ) or diag failmsg($sub);
    like( says($sub), qr/state draft -> reported; Odoo answered with a window: hr\.expense\.sheet/, '... draft to reported, and the window on the report' );
    fact( 'hr.expense action_submit_expenses', says($sub) );
    my $sheet = rd( 'hr.expense', $ex, 'sheet_id' )->{sheet_id}[0];
    made( 'hr.expense.sheet', $sheet );
    my ($msheet) = of_model( madeof($sub), 'hr.expense.sheet' );
    ok( $msheet && $msheet->{id} == $sheet && length( $msheet->{name} ), "action_submit_expenses: the result names the report Odoo made (hr.expense.sheet $sheet)" ) or diag explain madeof($sub);
    is( $msheet->{state}, 'draft', '... with its state' );
    ok( ( grep { $_->{field} eq 'sheet_id' && $_->{made} && $_->{id} == $sheet } @{ ret($sub)->{links} // [] } ), '... and sheet_id read back names the same report' );
    madefact( 'hr.expense action_submit_expenses made', $sub );
    {
        my $rv = revplan($sub);
        like( hold( $rv, 'irreversible' )->{reason}, qr/^hr\.expense \d+: action_submit_expenses has no undo named in the behaviour file of hr\.expense, so OOM does not guess one; Odoo made hr\.expense\.sheet $sheet \(.*\) when it ran; the revert does not remove it$/, 'the revert plan of the submit holds irreversible and names the report' );
        like( join( "\n", @{ $rv->to_hash->{notes} } ), qr/Odoo made hr\.expense\.sheet $sheet while the run's actions ran; the revert plans no change to them/, '... the notes list the id' );
        ok( !( grep { ( $_->{model} // '' ) eq 'hr.expense.sheet' } @{ $rv->changes } ), '... and plans no change to the report' );
        fact( 'hr.expense revert plan', hold( $rv, 'irreversible' )->{reason} );
    }
    my ( undef, $s1 ) = act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    is( st( 'hr.expense.sheet', $sheet, 'approval_state' ), 'submit', 'action_submit_sheet: approval_state submit' );
    like( says($s1), qr/approval_state none -> submit, state draft -> submit/, '... both state fields are reported' );
    my ( undef, $s2 ) = act( 'hr.expense.sheet', $sheet, 'action_approve_expense_sheets' );
    ok( $s2->ok, 'action_approve_expense_sheets applied' ) or diag failmsg($s2);
    {
        my @mv = of_model( madeof($s2), 'account.move' );
        # core hr_expense makes the draft vendor bill at approve; the OCA hr_expense_invoice module, installed on oomhr18, leaves it to the post
        if ( installed('hr_expense_invoice') ) { is( scalar @mv, 0, 'action_approve_expense_sheets: hr_expense_invoice leaves the journal entry to the post, so none is reported' ) or diag explain madeof($s2) }
        else { ok( scalar(@mv) >= 1, 'action_approve_expense_sheets: the draft journal entry Odoo made is named' ) }
        my $ids = rd( 'hr.expense.sheet', $sheet, 'account_move_ids' )->{account_move_ids};
        is( scalar @$ids, scalar @mv, '... the sheet\'s account_move_ids agree with what is reported' );
        madefact( 'hr.expense.sheet action_approve_expense_sheets made', $s2 );
    }
    is( st( 'hr.expense.sheet', $sheet ), 'approve', '... the report reads approve' );
    # posting makes journal entries Odoo never deletes (a posted entry and its reversal stay), so on a
    # shared demo it runs only when asked: ODOO_OOM_LIVE_POSTS=1
    if ( $ENV{ODOO_OOM_LIVE_POSTS} ) {
        my ( undef, $s3 ) = act( 'hr.expense.sheet', $sheet, 'action_sheet_move_post' );
        ok( $s3->ok, 'action_sheet_move_post applied' ) or diag failmsg($s3);
        is( st( 'hr.expense.sheet', $sheet ), 'post', '... the report reads post' );
        fact( 'hr.expense.sheet submit, approve, post', join( ' | ', map { says($_) } $s1, $s2, $s3 ) );
        my $moves = rd( 'hr.expense.sheet', $sheet, 'account_move_ids' )->{account_move_ids};
        ok( scalar(@$moves), 'Odoo made and posted the journal entry (' . join( ',', @$moves ) . ')' );
        fact( 'hr.expense.sheet account.move', join( ', ', map { my $m = rd( 'account.move', $_, 'name', 'state' ); "$m->{name} $m->{state}" } @$moves ) );
    
        # the revert of the post: action_reset_expense_sheets is its named undo
        my ( $rp, $rr ) = revert($s3);
        ok( $rr->ok, 'the revert of action_sheet_move_post applies' ) or diag failmsg($rr);
        is( st( 'hr.expense.sheet', $sheet ), 'draft', '... the report reads draft (action_reset_expense_sheets ran)' );
        fact( 'hr.expense.sheet revert of the post', says($rr) );
    }
    else {
        my ( undef, $rs ) = act( 'hr.expense.sheet', $sheet, 'action_reset_expense_sheets' );
        ok( $rs->ok, 'action_reset_expense_sheets applied (the post is left out: ODOO_OOM_LIVE_POSTS is not set)' ) or diag failmsg($rs);
        is( st( 'hr.expense.sheet', $sheet ), 'draft', '... the report reads draft' );
    }

    # the refuse wizard
    act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    my ( undef, $win ) = act( 'hr.expense.sheet', $sheet, 'action_refuse_expense_sheets' );
    like( says($win), qr/window: hr\.expense\.refuse\.wizard \(form\); it is a wizard: use core\.wizard/, 'action_refuse_expense_sheets answers with the refuse wizard window' );
    my ( undef, $wres ) = go( 'core.wizard', model => 'hr.expense.refuse.wizard', for => 'hr.expense.sheet', records => $sheet, values => '{"reason":"act-1016 refused"}', method => 'action_refuse' );
    ok( $wres->ok, 'core.wizard hr.expense.refuse.wizard applied' ) or diag failmsg($wres);
    is( st( 'hr.expense.sheet', $sheet, 'approval_state' ), 'cancel', '... the report is refused (approval_state cancel)' );
    fact( 'hr.expense.refuse.wizard action_refuse', says($wres) );
    my ( $wp, $wr ) = revert($wres);
    is( st( 'hr.expense.sheet', $sheet ), 'draft', 'the revert of the wizard ran the named undo, action_reset_expense_sheets' );
}

# ---- hr.payslip: compute, cancel, draft, compute, done; Odoo refuses cancelling a done one -------------------------------------
{
    my $ps = seed( 'hr.payslip', { name => "$tag payslip", employee_id => $emp, contract_id => $con, struct_id => $struct, date_from => '2031-02-01', date_to => '2031-02-28' } );
    is( st( 'hr.payslip', $ps ), 'draft', 'a payslip is made in draft' );
    my $before = rd( 'hr.payslip', $ps, 'number', 'line_ids' );
    ok( !$before->{number} && !@{ $before->{line_ids} }, '... with no number and no lines' );
    my ( undef, $c1 ) = act( 'hr.payslip', $ps, 'compute_sheet' );
    ok( $c1->ok, 'compute_sheet applied' ) or diag failmsg($c1);
    my $after = rd( 'hr.payslip', $ps, 'number', 'line_ids', 'state' );
    is( $after->{state}, 'verify', '... the payslip reads verify' );
    ok( $after->{number} && @{ $after->{line_ids} } > 0, '... Odoo took number ' . $after->{number} . ' and made ' . scalar( @{ $after->{line_ids} } ) . ' lines' );
    {
        my @pl = of_model( madeof($c1), 'hr.payslip.line' );
        is( scalar @pl, scalar @{ $after->{line_ids} }, 'compute_sheet: the lines Odoo made are named, one for each line the payslip now holds' ) or diag explain madeof($c1);
        madefact( 'hr.payslip compute_sheet made', $c1 );
    }
    fact( 'hr.payslip compute_sheet', says($c1) . "; number $after->{number}, " . scalar( @{ $after->{line_ids} } ) . ' lines' );
    my ( undef, $x ) = act( 'hr.payslip', $ps, 'action_payslip_cancel' );
    is( st( 'hr.payslip', $ps ), 'cancel', 'action_payslip_cancel from verify: cancel' );
    my ( undef, $dr ) = act( 'hr.payslip', $ps, 'action_payslip_draft' );
    is( st( 'hr.payslip', $ps ), 'draft', 'action_payslip_draft: draft' );
    act( 'hr.payslip', $ps, 'compute_sheet' );
    my ( undef, $dn ) = act( 'hr.payslip', $ps, 'action_payslip_done' );
    ok( $dn->ok, 'action_payslip_done applied' ) or diag failmsg($dn);
    is( st( 'hr.payslip', $ps ), 'done', '... the payslip reads done' );
    fact( 'hr.payslip action_payslip_done', says($dn) );
    my ( undef, $cx ) = act( 'hr.payslip', $ps, 'action_payslip_cancel' );
    is( $cx->to_hash->{counts}{failed}, 1, 'action_payslip_cancel of a done payslip: Odoo refuses' );
    like( failmsg($cx), qr/Cannot cancel a payslip that is done/, '... in its own words' );
    fact( 'hr.payslip action_payslip_cancel of a done payslip', failmsg($cx) );
    my ( $rp, $rr ) = revert($dn);
    is( st( 'hr.payslip', $ps ), 'draft', 'the revert of action_payslip_done ran action_payslip_draft' );

    # the batch wizard
    my $run = seed( 'hr.payslip.run', { name => "$tag batch", date_start => '2031-03-01', date_end => '2031-03-31' } );
    my $wplan = run_op( 'core.wizard', model => 'hr.payslip.employees', for => 'hr.payslip.run', records => $run, values => "{\"employee_ids\":[[6,0,[$emp]]]}", method => 'compute_sheet' );
    my $wres = apply($wplan);
    ok( $wres->ok, 'core.wizard hr.payslip.employees applied' ) or diag failmsg($wres);
    my $slips = rd( 'hr.payslip.run', $run, 'slip_ids' )->{slip_ids};
    is( scalar(@$slips), 1, '... the batch has one payslip for the employee' );
    made( 'hr.payslip', $_ ) for @$slips;
    {
        my @ps = of_model( madeof($wres), 'hr.payslip' );
        is_deeply( [ sort { $a <=> $b } map { $_->{id} } @ps ], [ sort { $a <=> $b } @$slips ], 'the batch wizard: the payslips Odoo made are named, and slip_ids of the batch names them' ) or diag explain madeof($wres);
        ok( ( grep { $_->{field} eq 'slip_ids' && $_->{made} } @{ ret($wres)->{links} // [] } ), '... as made in this call' );
        ok( scalar( of_model( madeof($wres), 'hr.payslip.line' ) ) > 0, '... with their lines' );
        madefact( 'hr.payslip.employees compute_sheet made', $wres );
    }
    fact( 'hr.payslip.employees compute_sheet', says($wres) . '; payslips ' . join( ',', @$slips ) );
    my ( undef, $cl ) = act( 'hr.payslip.run', $run, 'close_payslip_run' );
    is( st( 'hr.payslip.run', $run ), 'close', 'close_payslip_run: close' );
    my ( $rp2, $rr2 ) = revert($cl);
    is( st( 'hr.payslip.run', $run ), 'draft', 'its revert ran draft_payslip_run' );
}

# ---- hr.appraisal -----------------------------------------------------------------------------------------------------------
{
    my $ap = seed( 'hr.appraisal', { employee_id => $emp, date_close => '2031-03-31' } );
    is( st( 'hr.appraisal', $ap ), '1_new', 'an appraisal is made in 1_new' );
    my ( undef, $cf ) = act( 'hr.appraisal', $ap, 'action_confirm' );
    ok( $cf->ok, 'action_confirm applied' ) or diag failmsg($cf);
    is( st( 'hr.appraisal', $ap ), '2_pending', '... 2_pending' );
    fact( 'hr.appraisal action_confirm', says($cf) );
    my ( $rp, $rr ) = revert($cf);
    is( st( 'hr.appraisal', $ap ), '1_new', 'the revert ran action_back' );
}

# ---- hr_timesheet.sheet -----------------------------------------------------------------------------------------------------
{
    my $sh = seed( 'hr_timesheet.sheet', { employee_id => $emp, date_start => '2031-03-03', date_end => '2031-03-09' } );
    my ( undef, $c ) = act( 'hr_timesheet.sheet', $sh, 'action_timesheet_confirm' );
    is( st( 'hr_timesheet.sheet', $sh ), 'confirm', 'action_timesheet_confirm: confirm' );
    my ( undef, $d ) = act( 'hr_timesheet.sheet', $sh, 'action_timesheet_done' );
    ok( $d->ok, 'action_timesheet_done applied' ) or diag failmsg($d);
    is( st( 'hr_timesheet.sheet', $sh ), 'done', '... done' );
    fact( 'hr_timesheet.sheet confirm, done', says($c) . ' | ' . says($d) );
    my ( $rp, $rr ) = revert($d);
    is( st( 'hr_timesheet.sheet', $sh ), 'draft', 'the revert of action_timesheet_done ran action_timesheet_draft' );
}

# ---- hr.applicant: hire, refuse wizard ---------------------------------------------------------------------------------------
{
    my $job  = seed( 'hr.job', { name => "$tag Job" } );
    my $cand = seed( 'hr.candidate', { partner_name => "$tag Candidate", email_from => "act-1016-cand-$tail\@example.invalid" } );
    my $app  = seed( 'hr.applicant', { candidate_id => $cand, job_id => $job } );
    my ( $plan, $res ) = act( 'hr.applicant', $app, 'create_employee_from_applicant' );
    unlike( $plan->changes->[0]{line}, qr/state/, 'an applicant has no state field: the plan line names none' );
    ok( $res->ok, 'create_employee_from_applicant applied' ) or diag failmsg($res);
    my $hired = rd( 'hr.applicant', $app, 'employee_id', 'application_status' );
    ok( $hired->{employee_id}, 'Odoo made employee ' . ( $hired->{employee_id} ? $hired->{employee_id}[0] : '-' ) . ' from the applicant' );
    made( 'hr.employee', $hired->{employee_id}[0] ) if $hired->{employee_id};
    {
        my ($me) = of_model( madeof($res), 'hr.employee' );
        ok( $me && $hired->{employee_id} && $me->{id} == $hired->{employee_id}[0], 'create_employee_from_applicant: the result names the employee Odoo made' ) or diag explain madeof($res);
        ok( ( grep { $_->{field} eq 'employee_id' && $_->{made} } @{ ret($res)->{links} // [] } ), '... and employee_id read back names it' );
        unlike( ret($res)->{says}, qr/Odoo's answer names/, '... the window on the employee, a model the search covered, adds no more' );
        like( hold( revplan($res), 'irreversible' )->{reason}, qr/Odoo made hr\.employee $me->{id} \(.*\) when it ran; the revert does not remove it/, 'the revert plan names the employee' ) if $me;
        madefact( 'hr.applicant create_employee_from_applicant made', $res );
    }
    like( says($res), qr/Odoo answered with a window: hr\.employee/, '... and answered with the window on it' );
    fact( 'hr.applicant create_employee_from_applicant', says($res) . "; application_status $hired->{application_status}" );
    my ( undef, $w ) = act( 'hr.applicant', $app, 'archive_applicant' );
    like( says($w), qr/window: applicant\.get\.refuse\.reason \(form\); it is a wizard: use core\.wizard/, 'archive_applicant answers with the refuse-reason wizard window' );
    my $reason = rpc( 'hr.applicant.refuse.reason', 'search', [ [] ], { limit => 1 } )->[0];
    my $bad = apply( run_op( 'core.wizard', model => 'applicant.get.refuse.reason', for => 'hr.applicant', records => $app, values => "{\"refuse_reason_id\":$reason,\"applicant_ids\":[[6,0,[$app]]],\"send_mail\":true}", method => 'action_refuse_reason_apply' ) );
    is( $bad->to_hash->{counts}{failed}, 1, 'the refuse wizard with send_mail and no template: Odoo refuses' );
    like( failmsg($bad), qr/Email template must be selected/, '... in its own words' );
    my ( undef, $ok ) = go( 'core.wizard', model => 'applicant.get.refuse.reason', for => 'hr.applicant', records => $app, values => "{\"refuse_reason_id\":$reason,\"applicant_ids\":[[6,0,[$app]]],\"send_mail\":false}", method => 'action_refuse_reason_apply' );
    ok( $ok->ok, 'core.wizard applicant.get.refuse.reason applied' ) or diag failmsg($ok);
    my $ra = rd( 'hr.applicant', $app, 'active', 'refuse_reason_id' );
    ok( !$ra->{active} && $ra->{refuse_reason_id}, '... the application is refused and archived' );
    fact( 'applicant.get.refuse.reason action_refuse_reason_apply', failmsg($bad) . ' / ' . says($ok) );
}

# ---- hr.candidate with no contact: Odoo makes the contact as well as the employee (docs/specs/actions-2.md) ---------------------
{
    my $cand = seed( 'hr.candidate', { partner_name => "$tag Candidate Two", email_from => "act-1016-cand2-$tail\@example.invalid" } );
    rpc( 'hr.candidate', 'write', [ [$cand], { partner_id => $F } ] );
    ok( !rd( 'hr.candidate', $cand, 'partner_id' )->{partner_id}, 'a candidate with its contact taken off' );
    my ( $plan, $res ) = act( 'hr.candidate', $cand, 'create_employee_from_candidate' );
    like( $plan->changes->[0]{line}, qr/; creates: hr\.employee, res\.partner$/, 'the plan line says which models are looked in' );
    ok( $res->ok, 'create_employee_from_candidate applied' ) or diag failmsg($res);
    my $c = rd( 'hr.candidate', $cand, 'employee_id', 'partner_id' );
    made( 'hr.employee', $c->{employee_id}[0] ) if $c->{employee_id};
    push @partners, $c->{partner_id}[0] if $c->{partner_id};
    my ($me) = of_model( madeof($res), 'hr.employee' );
    my ($mp) = of_model( madeof($res), 'res.partner' );
    ok( $me && $c->{employee_id} && $me->{id} == $c->{employee_id}[0], 'the employee Odoo made is named' ) or diag explain madeof($res);
    ok( $mp && $c->{partner_id} && $mp->{id} == $c->{partner_id}[0], '... and the contact it made for the candidate' ) or diag explain madeof($res);
    ok( 2 == scalar( grep { $_->{made} } @{ ret($res)->{links} // [] } ), '... both links (employee_id, partner_id) read back as made' ) or diag explain ret($res)->{links};
    madefact( 'hr.candidate create_employee_from_candidate made', $res );
}

$cleanup->();
ok( 1, 'clean-up done' );
diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
done_testing;
