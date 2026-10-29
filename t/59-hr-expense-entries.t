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
use Odoo::Ops::PlanPrint;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# The behaviour files of the expense flow and the payroll accounting (docs/specs/actions-3.md), as they ship: every
# entry loads, names what it makes and which module adds it, the methods left out are refused by name, a module that is
# not installed is refused by name, and the records the validation and the payslip make are named on a fake. The live run
# is t/59-hr-expense-flow-live.t.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub beh ($model) { Odoo::Ops::Behaviour->load( model => $model, series => 18 ) }

# ---- the shipped files ----------------------------------------------------------------------------------------------
{
    my $s = beh('hr.expense.sheet');
    is( $s->module, 'hr_expense', 'hr.expense.sheet: the models module' );
    is_deeply( [ $s->state_fields ], [qw(approval_state state validation_status)], '... approval_state, state and the validation status are the state fields' );
    is_deeply(
        [ sort map { $_->{method} } @{ $s->actions } ],
        [ sort qw(action_submit_sheet action_approve_expense_sheets action_refuse_expense_sheets action_sheet_move_post action_reset_expense_sheets
            action_register_payment action_cancel detect_exceptions action_ignore_exceptions request_validation validate_tier reject_tier restart_validation) ],
        '... the thirteen actions' );
    is_deeply( [ sort map { "$_->{model} $_->{method}" } @{ $s->wizards } ],
        [ sort 'hr.expense.refuse.wizard action_refuse', 'hr.expense.approve.duplicate action_approve', 'hr.expense.approve.duplicate action_refuse',
            'account.payment.register action_create_payments', 'expense.sheet.exception.confirm action_confirm', 'comment.wizard add_comment' ],
        '... and the six wizards' );
    my %mod = map { $_->{method} => $_->{module} } @{ $s->actions };
    is( $mod{action_cancel}, 'hr_expense_cancel', 'action_cancel is added by hr_expense_cancel' );
    is( $mod{$_}, 'hr_expense_tier_validation', "$_ is added by hr_expense_tier_validation" ) for qw(request_validation validate_tier reject_tier restart_validation);
    is( $mod{$_}, 'hr_expense_exception', "$_ is added by hr_expense_exception" ) for qw(detect_exceptions action_ignore_exceptions);
    ok( !defined $mod{action_register_payment}, 'action_register_payment is the models own' );
    is( $s->action('request_validation')->{undo}, 'restart_validation', 'request_validation: the undo is restart_validation' );
    is( $s->action('validate_tier')->{wizard}, 'comment.wizard', 'validate_tier names the comment wizard' );
    is( $s->action('reject_tier')->{wizard}, 'comment.wizard', 'reject_tier names it too' );
    is( $s->action('action_register_payment')->{wizard}, 'account.payment.register', 'action_register_payment names the payment wizard' );
    is_deeply( [ $s->creates( $s->action('request_validation') ) ], [ { model => 'tier.review', link => 'review_ids' } ], 'request_validation makes tier.review rows, named by review_ids' );
    is_deeply( [ $s->creates( $s->action('action_sheet_move_post') ) ], [ { model => 'account.move', link => 'account_move_ids' } ], 'action_sheet_move_post makes account.move rows' );
    is_deeply( [ $s->creates( $s->wizard( 'account.payment.register', 'action_create_payments' ) ) ], [ { model => 'account.payment', link => 'payment_ids' }, { model => 'account.move' } ],
        'the payment wizard makes the payment, named by payment_ids, and its entry' );
    is( $s->wizard( 'expense.sheet.exception.confirm', 'action_confirm' )->{module}, 'hr_expense_exception', 'the exception wizard is added by hr_expense_exception' );
    ok( !$s->action($_), "$_ is not listed" ) for qw(set_to_paid set_to_posted action_open_account_moves action_view_invoices open_clear_advance action_popup_exceptions);

    my $e = beh('hr.expense');
    is( $e->action('action_expense_create_invoice')->{module}, 'hr_expense_invoice', 'hr.expense: action_expense_create_invoice is added by hr_expense_invoice' );
    is_deeply( [ $e->creates( $e->action('action_expense_create_invoice') ) ], [ { model => 'account.move', link => 'invoice_id' } ], '... and makes the draft bill, named by invoice_id' );
    is( scalar @{ $e->actions }, 4, '... beside action_submit_expenses, action_approve_duplicates and action_split_wizard' );

    my $p = beh('hr.payslip');
    is_deeply( [ $p->creates( $p->action('action_payslip_done') ) ], [ { model => 'hr.payslip.line' }, { model => 'account.move', link => 'move_id' } ], 'hr.payslip: the confirm makes lines and, with payroll_account, the entry named by move_id' );
    is_deeply( [ $p->creates( $p->action('refund_sheet') ) ], [ { model => 'hr.payslip', link => 'refunded_id' }, { model => 'hr.payslip.line' }, { model => 'account.move' } ], '... and the refund makes the credit note, its lines and its entry' );
    like( $p->action('action_payslip_cancel')->{note}, qr/payroll_account/, '... the cancel says what payroll_account does' );

    my $t = beh('tier.review');
    ok( $t->state_rule, 'tier.review: a state rule' );
    is( $t->state_rule->{field}, 'status', '... on status' );
    is( scalar @{ $t->actions }, 0, '... and no action of its own' );

    my $a = beh('ir.attachment');
    my $w = $a->wizard( 'payroll.management.wizard', 'send_payrolls' );
    is( $w->{module}, 'hr_payroll_document', 'ir.attachment: the payroll send wizard is added by hr_payroll_document' );
    ok( !defined $a->module, '... and the file names no module for the model, so attachments work without it' );
    is_deeply( [ map { $_->{model} } $a->creates($w) ], [ 'ir.attachment', 'ir.attachment.payroll.custom', 'mail.mail' ], '... and names what it makes' );
}

# ---- a fake with the models the validation and the payslip touch ----------------------------------------------------------
my $c   = sub { { type => 'char', store => 1 } };
my $int = sub { { type => 'integer', store => 1 } };
my $uid = sub { { type => 'many2one', relation => 'res.users', store => 1 } };
my %fields = (
    'hr.expense.sheet' => { id => $int->(), name => $c->(), display_name => $c->(), approval_state => $c->(), state => $c->(), validation_status => $c->(),
        review_ids => { type => 'one2many', relation => 'tier.review', store => 1 }, create_uid => $uid->() },
    'tier.review' => { id => $int->(), name => $c->(), display_name => $c->(), status => $c->(), create_uid => $uid->() },
    'hr.payslip' => { id => $int->(), name => $c->(), display_name => $c->(), state => $c->(), create_uid => $uid->(),
        move_id => { type => 'many2one', relation => 'account.move', store => 1 } },
    'account.move' => { id => $int->(), name => $c->(), display_name => $c->(), state => $c->(), create_uid => $uid->() },
    'ir.model' => { id => $int->(), model => $c->(), transient => { type => 'boolean', store => 1 } },
    'ir.module.module' => { id => $int->(), name => $c->(), state => $c->() },
);
sub make_fake ( $modules ) {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'hr.expense.sheet' => [ { id => 1, name => 'EX0001', display_name => 'EX0001', approval_state => 'submit', state => 'submit', validation_status => 'no', review_ids => [] } ],
            'hr.payslip' => [ { id => 1, name => 'Slip', display_name => 'Slip', state => 'verify', move_id => 0 } ],
            'ir.model' => [ map { { model => $_, transient => 0 } } qw(hr.expense.sheet tier.review hr.payslip account.move) ],
            'ir.module.module' => [ map { { name => $_, state => 'installed' } } @$modules ],
        },
        methods => {
            'hr.expense.sheet.request_validation' => sub ( $fake, $margs, $kw ) {
                my $rid = $fake->_create( 'tier.review', { name => 'review', display_name => 'review', status => 'pending' } );
                my $sheet = $fake->{data}{'hr.expense.sheet'}{ $margs->[0][0] };
                push @{ $sheet->{review_ids} }, $rid;
                $sheet->{validation_status} = 'pending';
                return "tier.review($rid,)";
            },
            'hr.expense.sheet.restart_validation' => sub ( $fake, $margs, $kw ) {
                my $sheet = $fake->{data}{'hr.expense.sheet'}{ $margs->[0][0] };
                $sheet->{review_ids} = [];
                $sheet->{validation_status} = 'no';
                return JSON::PP::true;
            },
            'hr.payslip.action_payslip_done' => sub ( $fake, $margs, $kw ) {
                my $mid = $fake->_create( 'account.move', { name => 'MISC/1', display_name => 'MISC/1', state => 'posted' } );
                my $slip = $fake->{data}{'hr.payslip'}{ $margs->[0][0] };
                @$slip{qw(state move_id)} = ( 'done', $mid );
                return JSON::PP::true;
            },
        },
    );
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub ret ($res)     { $res->to_hash->{custom}[0]{returned} }
sub created ($res) { $res->to_hash->{custom}[0]{created} }
my @mods = qw(hr_expense hr_expense_tier_validation hr_expense_exception payroll payroll_account);

# ---- the refusals name the file and the module ----------------------------------------------------------------------------
{
    my $f = make_fake( \@mods );
    for my $m (qw(set_to_paid set_to_posted action_open_account_moves)) {
        my $e = caught { run_op( $f, 'core.action', model => 'hr.expense.sheet', record => 1, method => $m ) };
        ok( $e && $e->kind eq 'refused' && $e->code eq 'unlisted-action', "$m: refused/unlisted-action" ) or diag "$e";
        like( $e->fix, qr{behaviours/hr\.expense\.sheet/18\.yaml}, '... the fix names the behaviour file' );
    }
    my $g = make_fake( [qw(hr_expense)] );
    my $e = caught { run_op( $g, 'core.action', model => 'hr.expense.sheet', record => 1, method => 'request_validation' ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-applicable', 'request_validation without hr_expense_tier_validation: refused/not-applicable' ) or diag "$e";
    like( $e->message, qr/not applicable here: module hr_expense_tier_validation is not installed/, '... naming the module' );
    $e = caught { run_op( $g, 'core.wizard', model => 'comment.wizard', for => 'hr.expense.sheet', records => 1, method => 'add_comment', values => '{}' ) };
    ok( $e && $e->code eq 'not-applicable', 'the comment wizard without the module: refused/not-applicable' ) or diag "$e";
    my $d = $reg->class_for('core.action')->describe_model( ctx_for($g), 'hr.expense.sheet' );
    my %here = map { $_->{method} => $_->{here} // 'applies' } @{ $d->{actions} };
    is( $here{action_submit_sheet}, 'applies', 'describe: the models own method applies' );
    like( $here{validate_tier}, qr/not applicable here \(module hr_expense_tier_validation\)/, '... validate_tier is not applicable here' );
    like( $here{detect_exceptions}, qr/not applicable here \(module hr_expense_exception\)/, '... nor detect_exceptions' );
}

# ---- request_validation names the review it made; its revert is restart_validation -------------------------------------------
{
    my $f = make_fake( \@mods );
    my $plan = run_op( $f, 'core.action', model => 'hr.expense.sheet', record => 1, method => 'request_validation' );
    like( $plan->changes->[0]{line}, qr/; creates: tier\.review$/, 'request_validation: the plan says which model is looked in' );
    like( $plan->changes->[0]{line}, qr/approval_state submit, state submit, validation_status no/, '... and shows the validation status as read now' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'applied' );
    is_deeply( created($res), [ { model => 'tier.review', id => 1, name => 'review', state => 'pending' } ], 'the review Odoo made is named' ) or diag explain created($res);
    is_deeply( [ map { { field => $_->{field}, id => $_->{id}, made => $_->{made} ? 1 : 0 } } @{ ret($res)->{links} } ], [ { field => 'review_ids', id => 1, made => 1 } ], '... review_ids reads back as made' );
    like( ret($res)->{says}, qr/validation_status no -> pending/, '... and the status before and after is a fact' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    is_deeply( $undo->buckets, { 'undo-action' => 1 }, 'the revert plans restart_validation' );
    like( $undo->changes->[0]{line}, qr/: restart_validation/, '... by name' );
}

# ---- the payslip confirm names the entry payroll_account made --------------------------------------------------------------
{
    my $f = make_fake( \@mods );
    my $plan = run_op( $f, 'core.action', model => 'hr.payslip', record => 1, method => 'action_payslip_done' );
    like( $plan->changes->[0]{line}, qr/; creates: hr\.payslip\.line, account\.move$/, 'action_payslip_done: the plan says which models are looked in' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'applied' );
    is_deeply( [ grep { $_->{model} eq 'account.move' } @{ created($res) } ], [ { model => 'account.move', id => 1, name => 'MISC/1', state => 'posted' } ], 'the posted entry Odoo made is named' ) or diag explain created($res);
    ok( ( grep { $_->{field} eq 'move_id' && $_->{made} } @{ ret($res)->{links} } ), '... move_id reads back as made' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    like( $undo->changes->[0]{line}, qr/: action_payslip_draft; Odoo made account\.move 1 \(MISC\/1, posted\) when it ran; the revert does not remove it; this payslip has a journal entry \(move_id\)\. action_payslip_draft is a plain write of state that leaves the entry in place/, 'the revert plan runs the undo, says the entry stays and what the instance\'s rules may do' ) or diag $undo->changes->[0]{line};
}

# ---- core.import holds the status of a review -----------------------------------------------------------------------------------
{
    my $f = make_fake( \@mods );
    my $p = run_op( $f, 'core.import', model => 'tier.review', key => ['name'], records => [ { name => 'review', status => 'approved' } ] );
    is_deeply( $p->buckets, { 'state-field' => 1 }, 'tier.review: a row that sets status is held' );
    my ($h) = grep { $_->{bucket} eq 'state-field' } @{ $p->changes };
    like( $h->{reason}, qr/tier\.review status is changed through Odoo's own action, never written: oom-ops run core\.action/, '... naming core.action' );
}

done_testing;
