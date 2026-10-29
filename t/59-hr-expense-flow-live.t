use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';
use File::Spec;
use File::Basename ();

# The expense flow and the payroll accounting of docs/specs/actions-3.md live, on the screenshot demo hr18 (Odoo 18 with the
# OCA modules hr_expense_payment, _invoice, _advance_clearing, _petty_cash, _exception, _cancel, _tier_validation, base_exception,
# base_tier_validation, hr_payroll_document and payroll_account). Every record is made here under the stamp hx1-1017 and taken
# away at the end (reset, cancelled, deleted, or archived with a LEFT line); no existing record is touched. FACT lines are what
# the run saw, for the behaviour files, MAPPER-SPEC and TEST-RESULTS.
#
# Gated like t/97: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_ACTIONS=1. Posting and payment make journal entries
# Odoo keeps for good (a posted entry and its reversal stay), so they run only with ODOO_OOM_LIVE_POSTS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACTIONS=1 to run the live actions' if ( $ENV{ODOO_OOM_LIVE_ACTIONS} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::PlanPrint;
use Odoo::Test::GroupOperator;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $T   = JSON::PP::true;
my $F   = JSON::PP::false;
my $json = JSON::PP->new->canonical;
my $POSTS = ( $ENV{ODOO_OOM_LIVE_POSTS} // '' ) eq '1';

# one raw call, in a scope of its own: the seeding and the clean-up are not an operation
sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ] )->[0] }
sub sr ( $model, $dom, @f ) { rpc( $model, 'search_read', [$dom], { fields => [@f], context => { active_test => $F } } ) }
sub mk ( $model, $vals, $c = {} ) { my $id = rpc( $model, 'create', [$vals], { context => $c } ); return ref $id ? $id->[0] : $id }
# a search finds what is there; a read of display_name alone is answered for an id that is not (a transient model's too), so it is the fallback
# for a model the login may not search
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'search', [ [ [ 'id', '=', $id ] ] ], { context => { active_test => $F } } ) };
    return !@$r if $r;
    $r = eval { rpc( $model, 'read', [ [$id], ['display_name'] ] ) };
    return !@$r if $r;
    my $e = $@;
    return ( ref $e && $e->can('fault_category') && ( $e->fault_category // '' ) eq 'missing' ) ? 1 : 0;
}
sub installed ($name) { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } }

sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'flow-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub revplan ($res) { return Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub hold ( $plan, $bucket ) { return ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub says ($res) { return $res->to_hash->{custom}[0]{returned}{says} }
sub ret ($res)  { return $res->to_hash->{custom}[0]{returned} }
sub madeof ($res) { return $res->to_hash->{custom}[0]{created} // [] }
sub of_model ( $list, $m ) { return grep { $_->{model} eq $m } @$list }
sub madefact ( $what, $res ) { fact( $what, join( '; ', Odoo::Ops::PlanPrint::made_lines( madeof($res) ) ) || 'made: nothing' ) }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub failed ($res) { return $res->to_hash->{counts}{failed} // 0 }
sub act ( $model, $id, $method, %more ) { return go( 'core.action', model => $model, record => $id, method => $method, %more ) }
sub wiz ( $model, $for, $records, $method, $values, %more ) {
    my @r = go( 'core.wizard', model => $model, for => $for, ( defined $records ? ( records => $records ) : () ), method => $method, values => $json->encode($values), %more );
    # a wizard's record is transient but Odoo keeps it until its vacuum runs, and a payment wizard holds the partner: it goes with the run
    my $wid = eval { $r[1]->to_hash->{custom}[0]{returned}{wizard_id} };
    made( $model, $wid ) if $wid;
    return @r;
}
sub st ( $model, $id, $f = 'state' ) { return rd( $model, $id, $f )->{$f} }
sub ctxj ($h) { return $json->encode($h) }

my $series = $ctx->client->server_series;
plan skip_all => "the HR behaviour files are for Odoo 18; this server is $series" if $series !~ /\A18/;
ok( $ctx->client->uid, "signed in on Odoo $series" );

my @need = qw(hr_expense hr_expense_cancel hr_expense_payment hr_expense_invoice hr_expense_advance_clearing hr_expense_petty_cash
    hr_expense_exception base_exception hr_expense_tier_validation base_tier_validation hr_payroll_document payroll payroll_account);
if ( my @missing = grep { !installed($_) } @need ) {
    diag 'the modules ' . join( ', ', @missing ) . ' are needed: not run here';
    done_testing;
    exit 0;
}

my $stamp = 'hx1-1017';
my $tail  = substr( time, -5 );
my $tag   = "$stamp $tail";
my %made;    # model => [ids] in the order made
my ( @left, @partners );
# the split wizard and its lines are transient records no login may delete (no access rule for unlink): Odoo's vacuum removes them
sub made ( $model, $id ) { push @{ $made{$model} }, $id if $model !~ /\Ahr\.expense\.split(?:\.wizard)?\z/; return $id }
sub seed ( $model, $vals, $c = {} ) { return made( $model, mk( $model, $vals, $c ) ) }

# ---- the clean-up: everything the stamp made goes, or is archived and named; it runs at the end and when the test dies ----
my $cleaned;
my $exop;
my @moves_before;
my $cleanup = sub {
    return if $cleaned++;
    local $@;
    my %order = (
        'tier.definition' => 0, 'exception.rule' => 0, 'hr.payslip' => 1, 'hr.payslip.run' => 2, 'hr.expense.sheet' => 5, 'hr.expense' => 6,
        'account.payment' => 7, 'account.move' => 8, 'petty.cash' => 9, 'hr.contract' => 10, 'hr.payroll.structure' => 11, 'hr.salary.rule' => 12, 'hr.expense.split.wizard' => 4, 'hr.expense.split' => 4, 'account.payment.register' => 3, 'comment.wizard' => 3, 'expense.sheet.exception.confirm' => 3,
        'hr.employee' => 13, 'ir.attachment.payroll.custom' => 13, 'ir.attachment' => 14, 'mail.mail' => 13, 'account.account' => 15,
    );
    for my $id ( reverse @{ $made{'hr.payslip'} // [] } ) {
        next if gone( 'hr.payslip', $id );
        # payroll_account takes the entry away at the cancel; a done payslip goes back to draft first
        my $s = eval { st( 'hr.payslip', $id ) } // '';
        eval { rpc( 'hr.payslip', 'action_payslip_draft', [ [$id] ] ) } if $s eq 'done';
        $s = eval { st( 'hr.payslip', $id ) } // '';
        eval { rpc( 'hr.payslip', 'action_payslip_cancel', [ [$id] ] ) } if $s ne 'cancel';
    }
    for my $id ( @{ $made{'hr.expense.sheet'} // [] } ) {
        next if gone( 'hr.expense.sheet', $id );
        my $s = eval { st( 'hr.expense.sheet', $id ) } // '';
        # a validation that is done keeps the report from being reset: its reviews go first
        eval { rpc( 'hr.expense.sheet', 'restart_validation', [ [$id] ] ) } if @{ ( eval { rd( 'hr.expense.sheet', $id, 'review_ids' )->{review_ids} } ) // [] };
        eval { rpc( 'hr.expense.sheet', 'action_reset_expense_sheets', [ [$id] ] ) } if $s ne 'draft';
    }
    for my $model ( sort { ( $order{$a} // 99 ) <=> ( $order{$b} // 99 ) } keys %made ) {
        for my $id ( reverse @{ $made{$model} } ) {
            next if gone( $model, $id );
            if ( $model eq 'hr.contract' ) { eval { rpc( 'hr.contract', 'write', [ [$id], { state => 'cancel' } ] ) } }
            my $partner = $model eq 'hr.employee' ? eval { rd( $model, $id, 'work_contact_id' )->{work_contact_id} } : undef;
            push @partners, $partner->[0] if ref $partner eq 'ARRAY';
            if ( $model eq 'account.move' ) {
                eval { rpc( $model, 'button_draft', [ [$id] ] ) } if ( eval { st( $model, $id ) } // '' ) eq 'posted';
                eval { rpc( $model, 'button_cancel', [ [$id] ] ) } if ( eval { st( $model, $id ) } // '' ) eq 'draft';
            }
            if ( $model eq 'petty.cash' && $exop ) { eval { $exop->client->model($model)->unlink( [$id] ) } }
            else { eval { rpc( $model, 'unlink', [ [$id] ], { context => { active_test => $F, force_delete => $T } } ) } }
            next if gone( $model, $id );
            # what stays is named as it is: archived or deprecated where the model has the field, else as it stands
            my $flag = $model eq 'account.account' ? 'deprecated' : 'active';
            my $off  = $flag eq 'active' ? $F : $T;
            eval { rpc( $model, 'write', [ [$id], { $flag => $off } ] ) };
            my $now = eval { rd( $model, $id, $flag )->{$flag} };
            my $kept = defined $now && ( $flag eq 'active' ? !$now : $now ) ? ( $flag eq 'active' ? 'archived' : 'deprecated' ) : 'left as it is';
            my $stt  = eval { st( $model, $id ) };
            push @left, "$model $id ($kept" . ( defined $stt ? ", state $stt" : '' ) . ')';
        }
    }
    if ($exop) { my $note = $exop->remove; push @left, "the exception manager user: $note" if $note }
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
    push @left, 'account.move ' . join( ',', @new ) . ' (posted; Odoo keeps a posted entry, and its reversal where one was made)' if @new;
};
END { $cleanup->() if $cleanup }

@moves_before = @{ rpc( 'account.move', 'search', [ [] ], { context => { active_test => $F } } ) };

# ---- seed: an employee with a work email, a product to expense ---------------------------------------------------------------
my $emp  = seed( 'hr.employee', { name => "$tag Employee", work_email => "hx1-1017-$tail\@example.invalid" } );
push @partners, $_->[0] for grep { ref } rd( 'hr.employee', $emp, 'work_contact_id' )->{work_contact_id};
my $prod = rpc( 'product.product', 'search', [ [ [ 'can_be_expensed', '=', 1 ] ] ], { limit => 1 } )->[0];
ok( $emp && $prod, "seeded under stamp $tag" );

# The ops login of hr18 reads exception rules and petty cash holders but may not make them. A user under the stamp holds the
# groups that may (exception manager; accounting features), makes those records and takes them away; the reports and the actions are
# the ops login's.
my $opconf = File::Spec->catfile( File::Basename::dirname($conf_path), 'ops-hx1op.conf' );
{
    # the login signs in by its password file (a password config) or by its API key file (a key config)
    my $pwf = $cfg->get('password_file');
    my @secret;
    if ( defined $pwf ) {
        open my $pfh, '<', $pwf or die "cannot read the ops login's password file: $!";
        chomp( my $pw = <$pfh> );
        close $pfh;
        @secret = ( password => $pw );
    }
    else { @secret = ( api_key_file => $cfg->get('api_key_file') ) }
    require Odoo::Client;
    my $plain = Odoo::Client->new( ( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db ssl_ca_file) ),
        login => $cfg->get('login'), @secret, transport => 'jsonrpc', retries => [0] );
    $exop = Odoo::Test::GroupOperator->make( cfg => $cfg, odoo => $plain, stamp => $stamp, conf => $opconf, label => 'op',
        groups => [ 'base_exception.group_exception_rule_manager', 'account.group_account_user' ] );
}
ok( $exop->uid, 'a user under the stamp holds the exception-manager and accounting groups' );

# an expense and the report Odoo makes of it, in draft: the id of the sheet
sub new_sheet ( $what, %more ) {
    my $ex = seed( 'hr.expense', { name => "$tag $what", employee_id => $emp, product_id => $prod, total_amount_currency => 25, %more } );
    my ( undef, $sub ) = act( 'hr.expense', $ex, 'action_submit_expenses' );
    my $sheet = rd( 'hr.expense', $ex, 'sheet_id' )->{sheet_id}[0];
    made( 'hr.expense.sheet', $sheet );
    return ( $ex, $sheet, $sub );
}

# ---- the exception wizard: submit refused by an exception rule, the wizard goes past it -----------------------------------------
{
    my $rule = $exop->client->model('exception.rule')->create( { name => "$tag rule", description => "$tag rule", model => 'hr.expense.sheet',
        exception_type => 'by_py_code', code => "if '$stamp' in (self.name or ''):\n    failed = True", is_blocking => $F, active => $T } );
    $rule = $rule->[0] if ref $rule;
    my ( $ex, $sheet ) = new_sheet('exception');
    my ( $plan, $sub ) = act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    is( failed($sub), 1, 'action_submit_sheet with an exception rule that fails: Odoo refuses' );
    fact( 'action_submit_sheet past an exception rule', failmsg($sub) );
    is( st( 'hr.expense.sheet', $sheet, 'approval_state' ), 0, '... the report is not submitted' ) if 0;
    my $x = rd( 'hr.expense.sheet', $sheet, 'exception_ids', 'main_exception_id', 'ignore_exception', 'approval_state', 'state' );
    is_deeply( $x->{exception_ids}, [$rule], '... and the exception is stored on the report (it is written in a transaction of its own)' ) or diag explain $x;
    fact( 'state after the refused submit', $json->encode($x) );
    # the wizard resets the report (which clears the stored exceptions), sets ignore_exception and submits again; the submit
    # finds the rule as a new exception and Odoo refuses again, so the whole call is rolled back
    my ( $wp, $wr ) = wiz( 'expense.sheet.exception.confirm', 'hr.expense.sheet', $sheet, 'action_confirm', { ignore => $T } );
    is( failed($wr), 1, 'core.wizard expense.sheet.exception.confirm action_confirm (ignore): Odoo refuses with the same exception' );
    like( failmsg($wr), qr/"src_model": "hr\.expense\.sheet"/, '... in the same words' );
    fact( 'expense.sheet.exception.confirm action_confirm (ignore=true)', failmsg($wr) );
    my $y = rd( 'hr.expense.sheet', $sheet, 'ignore_exception', 'exception_ids', 'approval_state' );
    ok( !$y->{ignore_exception} && !$y->{approval_state}, '... nothing was changed: not ignored, not submitted' ) or diag explain $y;
    # the way past: ignore the stored exceptions, then submit
    my ( undef, $ig0 ) = act( 'hr.expense.sheet', $sheet, 'action_ignore_exceptions' );
    ok( $ig0->ok, 'action_ignore_exceptions applied' ) or diag failmsg($ig0);
    ok( rd( 'hr.expense.sheet', $sheet, 'ignore_exception' )->{ignore_exception}, '... ignore_exception is set' );
    fact( 'action_ignore_exceptions', says($ig0) );
    my ( undef, $s1 ) = act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    ok( $s1->ok, 'action_submit_sheet past the ignored exception applied' ) or diag failmsg($s1);
    is( st( 'hr.expense.sheet', $sheet, 'approval_state' ), 'submit', '... approval_state submit' );
    fact( 'action_submit_sheet past an ignored exception', says($s1) );
    my ( undef, $rs ) = act( 'hr.expense.sheet', $sheet, 'action_reset_expense_sheets' );
    is( st( 'hr.expense.sheet', $sheet ), 'draft', 'the reset takes the exceptions away' );
    $y = rd( 'hr.expense.sheet', $sheet, 'exception_ids', 'ignore_exception' );
    ok( !@{ $y->{exception_ids} } && !$y->{ignore_exception}, '... exception_ids is empty and ignore_exception off' );
    # detect_exceptions, then ignore them through action_ignore_exceptions
    my ( undef, $d ) = act( 'hr.expense.sheet', $sheet, 'detect_exceptions' );
    fact( 'detect_exceptions', ( failed($d) ? failmsg($d) : says($d) ) );
    my $z = rd( 'hr.expense.sheet', $sheet, 'exception_ids' );
    fact( 'exception_ids after detect_exceptions', $json->encode($z) );
    my ( undef, $ig ) = act( 'hr.expense.sheet', $sheet, 'action_ignore_exceptions' );
    ok( $ig->ok, 'action_ignore_exceptions after detect_exceptions applied' ) or diag failmsg($ig);
    my ( undef, $s2 ) = act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    ok( $s2->ok, 'the report is submitted once detect_exceptions has stored the exceptions and they are ignored' ) or diag failmsg($s2);
    act( 'hr.expense.sheet', $sheet, 'action_reset_expense_sheets' );
    $exop->client->model('exception.rule')->unlink( [$rule] );
    ok( gone( 'exception.rule', $rule ), 'the rule is taken away' );
}

# ---- tier validation: request, validate, reject, restart; the comment wizard -------------------------------------------------
{
    my $mid = rpc( 'ir.model', 'search', [ [ [ 'model', '=', 'hr.expense.sheet' ] ] ] )->[0];
    my $def = seed( 'tier.definition', { name => "$tag tier", model_id => $mid, review_type => 'individual', reviewer_id => $ctx->client->uid,
        definition_domain => qq([["name","ilike","$stamp"]]), has_comment => $F } );
    ok( $def, 'a tier definition under the stamp, for reports whose name carries it' );

    # a review's status is Odoo's to change through the validation methods: a write of it through core.import is held
    my $imp = run_op( 'core.import', model => 'tier.review', key => ['model'], records => [ { model => 'hr.expense.sheet', status => 'approved' } ] );
    ok( hold( $imp, 'state-field' ), 'core.import of status on tier.review is held state-field' ) or diag explain $imp->buckets;
    fact( 'tier.review state-field hold', hold( $imp, 'state-field' )->{reason} );

    my ( $ex1, $s1 ) = new_sheet('tier approve');
    act( 'hr.expense.sheet', $s1, 'action_submit_sheet' );
    is( st( 'hr.expense.sheet', $s1, 'validation_status' ), 'no', 'a submitted report has validation_status no until a validation is requested' );
    my ( $rp, $req ) = act( 'hr.expense.sheet', $s1, 'request_validation' );
    ok( $req->ok, 'request_validation applied' ) or diag failmsg($req);
    like( $rp->changes->[0]{line}, qr/; creates: tier\.review$/, '... the plan says which model is looked in' );
    my $revs = rd( 'hr.expense.sheet', $s1, 'review_ids', 'validation_status' );
    is( scalar @{ $revs->{review_ids} }, 1, '... one review' );
    is( $revs->{validation_status}, 'pending', '... validation_status pending' );
    my @mr = of_model( madeof($req), 'tier.review' );
    is_deeply( [ map { $_->{id} } @mr ], $revs->{review_ids}, '... the review Odoo made is named, and review_ids of the report agrees' ) or diag explain madeof($req);
    is( $mr[0]{state}, undef, '... (tier.review has no state field the file names)' ) if 0;
    madefact( 'hr.expense.sheet request_validation made', $req );
    fact( 'request_validation', says($req) );
    my $review = $revs->{review_ids}[0];
    is( st( 'tier.review', $review, 'status' ), 'pending', 'the review reads pending' );

    my ( undef, $ap0 ) = act( 'hr.expense.sheet', $s1, 'action_approve_expense_sheets' );
    is( failed($ap0), 1, 'approving a report whose validation is pending: Odoo refuses' );
    fact( 'action_approve_expense_sheets with a pending validation', failmsg($ap0) );

    my ( undef, $val ) = act( 'hr.expense.sheet', $s1, 'validate_tier' );
    ok( $val->ok, 'validate_tier applied' ) or diag failmsg($val);
    is( st( 'tier.review', $review, 'status' ), 'approved', '... the review reads approved' );
    is( st( 'hr.expense.sheet', $s1, 'validation_status' ), 'validated', '... validation_status validated' );
    fact( 'validate_tier', says($val) );
    my ( undef, $ap1 ) = act( 'hr.expense.sheet', $s1, 'action_approve_expense_sheets' );
    ok( $ap1->ok, 'the report is approved once the validation is' ) or diag failmsg($ap1);
    is( st( 'hr.expense.sheet', $s1, 'approval_state' ), 'approve', '... approval_state approve' );
    act( 'hr.expense.sheet', $s1, 'action_reset_expense_sheets' );
    is( st( 'hr.expense.sheet', $s1 ), 'draft', 'the reset: draft' );
    fact( 'reviews after the reset', $json->encode( rd( 'hr.expense.sheet', $s1, 'review_ids', 'validation_status' ) ) );

    # the revert of the request, then reject and restart
    my ( $ex2, $s2 ) = new_sheet('tier reject');
    act( 'hr.expense.sheet', $s2, 'action_submit_sheet' );
    my ( undef, $req2 ) = act( 'hr.expense.sheet', $s2, 'request_validation' );
    my ( $rv, $rr ) = revert($req2);
    is_deeply( $rv->buckets, { 'undo-action' => 1 }, 'the revert of request_validation plans restart_validation' );
    ok( $rr->ok, '... and applies' ) or diag failmsg($rr);
    ok( !@{ rd( 'hr.expense.sheet', $s2, 'review_ids' )->{review_ids} }, '... the reviews are gone' );
    is( st( 'hr.expense.sheet', $s2, 'validation_status' ), 'no', '... validation_status no' );
    fact( 'restart_validation as the revert of request_validation', says($rr) );
    my ( undef, $req2b ) = act( 'hr.expense.sheet', $s2, 'request_validation' );
    my ( undef, $rej ) = act( 'hr.expense.sheet', $s2, 'reject_tier' );
    ok( $rej->ok, 'reject_tier applied' ) or diag failmsg($rej);
    is( st( 'hr.expense.sheet', $s2, 'validation_status' ), 'rejected', '... validation_status rejected' );
    fact( 'reject_tier', says($rej) );
    my $stale = refused { revert($req2b) };
    ok( $stale && "$stale" =~ /plan is stale/, 'the revert of the request, after the rejection moved validation_status on, is refused as stale' ) or diag "$stale";
    my ( undef, $rs ) = act( 'hr.expense.sheet', $s2, 'restart_validation' );
    ok( $rs->ok, 'restart_validation applied' ) or diag failmsg($rs);
    ok( !@{ rd( 'hr.expense.sheet', $s2, 'review_ids' )->{review_ids} }, '... the reviews are gone' );
    fact( 'restart_validation', says($rs) );
    act( 'hr.expense.sheet', $s2, 'action_reset_expense_sheets' );

    # a definition that asks for a comment: the methods answer with the comment wizard
    rpc( 'tier.definition', 'write', [ [$def], { has_comment => $T } ] );
    my ( $ex3, $s3 ) = new_sheet('tier comment');
    act( 'hr.expense.sheet', $s3, 'action_submit_sheet' );
    act( 'hr.expense.sheet', $s3, 'request_validation' );
    my ( undef, $win ) = act( 'hr.expense.sheet', $s3, 'validate_tier' );
    like( says($win), qr/Odoo answered with a window: comment\.wizard \(form\); it is a wizard: use core\.wizard --set model=comment\.wizard --set for=hr\.expense\.sheet --set method=add_comment/, 'validate_tier answers with the comment wizard window and the line names core.wizard' ) or diag says($win);
    fact( 'validate_tier with a comment definition', says($win) );
    my $rev3 = rd( 'hr.expense.sheet', $s3, 'review_ids' )->{review_ids};
    fact( 'review_ids of the report the comment wizard acts on', "sheet $s3 reviews " . join( ',', @$rev3 ) );
    my ( undef, $cw ) = wiz( 'comment.wizard', 'hr.expense.sheet', $s3, 'add_comment',
        { res_model => 'hr.expense.sheet', res_id => $s3, review_ids => [ [ 6, 0, $rev3 ] ], validate_reject => 'validate', comment => "$tag fine" } );
    ok( $cw->ok, 'core.wizard comment.wizard add_comment applied' ) or diag failmsg($cw);
    is( st( 'hr.expense.sheet', $s3, 'validation_status' ), 'validated', '... validation_status validated' );
    is( rd( 'tier.review', $rev3->[0], 'comment' )->{comment}, "$tag fine", '... the comment is on the review' );
    fact( 'comment.wizard add_comment', says($cw) );
    # the validation is done and the report is still submitted: its reviews go before the reset can write approval_state
    my ( undef, $bad ) = act( 'hr.expense.sheet', $s3, 'action_reset_expense_sheets' );
    is( failed($bad), 1, 'the reset of a submitted report whose validation is done: Odoo refuses to write approval_state under validation' );
    fact( 'action_reset_expense_sheets under a done validation', failmsg($bad) );
    act( 'hr.expense.sheet', $s3, 'restart_validation' );
    act( 'hr.expense.sheet', $s3, 'action_reset_expense_sheets' );
    is( st( 'hr.expense.sheet', $s3 ), 'draft', '... restart_validation, then the reset: draft' );
    rpc( 'tier.definition', 'unlink', [ [$def] ] );
    ok( gone( 'tier.definition', $def ), 'the definition is taken away' );
    $made{'tier.definition'} = [];
}

# ---- hr_expense_invoice: a vendor bill made from an expense ---------------------------------------------------------------------
my $bill;
{
    my $ex0 = seed( 'hr.expense', { name => "$tag invoice alone", employee_id => $emp, product_id => $prod, total_amount_currency => 40 } );
    my ( undef, $alone ) = act( 'hr.expense', $ex0, 'action_expense_create_invoice' );
    is( failed($alone), 1, 'action_expense_create_invoice on an expense that is in no report: Odoo refuses' );
    like( failmsg($alone), qr/Vendor bill state must be Posted/, '... in its own words' );
    fact( 'action_expense_create_invoice on an expense with no report', failmsg($alone) );
    ok( !rd( 'hr.expense', $ex0, 'invoice_id' )->{invoice_id}, '... no bill was left' );
    my ( $ex, $sh ) = new_sheet( 'invoice', total_amount_currency => 40 );
    my ( $plan, $res ) = act( 'hr.expense', $ex, 'action_expense_create_invoice' );
    like( $plan->changes->[0]{line}, qr/; creates: account\.move$/, 'action_expense_create_invoice: the plan says which model is looked in' );
    ok( $res->ok, '... applied' ) or diag failmsg($res);
    my $e = rd( 'hr.expense', $ex, 'invoice_id', 'total_amount_currency', 'quantity' );
    ok( $e->{invoice_id}, '... the expense now has a vendor bill (invoice_id ' . ( $e->{invoice_id} ? $e->{invoice_id}[0] : '-' ) . ')' );
    $bill = $e->{invoice_id}[0] if $e->{invoice_id};
    made( 'account.move', $bill ) if $bill;
    my ($mb) = of_model( madeof($res), 'account.move' );
    ok( $mb && $bill && $mb->{id} == $bill, '... the bill Odoo made is named' ) or diag explain madeof($res);
    is( $mb->{state}, 'draft', '... in draft' ) if $mb;
    ok( ( grep { $_->{field} eq 'invoice_id' && $_->{made} } @{ ret($res)->{links} // [] } ), '... and invoice_id read back names it as made' );
    my $mv = rd( 'account.move', $bill, 'move_type', 'state', 'amount_total', 'name' );
    fact( 'the bill action_expense_create_invoice made', $json->encode($mv) );
    madefact( 'hr.expense action_expense_create_invoice made', $res );
    fact( 'hr.expense action_expense_create_invoice', says($res) );
    my $rv = revplan($res);
    ok( hold( $rv, 'irreversible' ), 'the revert plan holds irreversible (the file names no undo)' );
    like( hold( $rv, 'irreversible' )->{reason}, qr/Odoo made account\.move $bill .* when it ran; the revert does not remove it/, '... and names the bill' ) if $bill;
    # the bill goes through its own action, Odoo's cancel, then it is deleted: nothing else made it
}

# ---- hr_expense_cancel: action_cancel on an approved report -------------------------------------------------------------------
{
    my ( $ex, $sheet ) = new_sheet('cancel');
    act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    act( 'hr.expense.sheet', $sheet, 'action_approve_expense_sheets' );
    is( st( 'hr.expense.sheet', $sheet ), 'approve', 'a report in approve' );
    my ( undef, $c ) = act( 'hr.expense.sheet', $sheet, 'action_cancel' );
    ok( $c->ok, 'action_cancel applied' ) or diag failmsg($c);
    my $r = rd( 'hr.expense.sheet', $sheet, 'state', 'approval_state', 'account_move_ids' );
    is( $r->{state}, 'submit', '... the report reads submit again' ) or diag explain $r;
    fact( 'hr.expense.sheet action_cancel from approve', says($c) );
    my ( $rp, $rr ) = revert($c);
    fact( 'revert plan of action_cancel', join( '; ', map { $_->{reason} } @{ $rp->changes } ) );
    act( 'hr.expense.sheet', $sheet, 'action_reset_expense_sheets' );
}

# ---- posting and payment: journal entries Odoo keeps for good, so only with ODOO_OOM_LIVE_POSTS=1 ----------------------------------
diag 'ODOO_OOM_LIVE_POSTS is not set: the post, the payment, the petty-cash post and the payslip entries are not run' if !$POSTS;
if ($POSTS) {
    # an own-account report: post, register the payment through the wizard, cancel it
    my ( $ex, $sheet ) = new_sheet( 'post and pay', total_amount_currency => 60 );
    act( 'hr.expense.sheet', $sheet, 'action_submit_sheet' );
    act( 'hr.expense.sheet', $sheet, 'action_approve_expense_sheets' );
    my ( undef, $post ) = act( 'hr.expense.sheet', $sheet, 'action_sheet_move_post' );
    ok( $post->ok, 'action_sheet_move_post applied' ) or diag failmsg($post);
    my $moves = rd( 'hr.expense.sheet', $sheet, 'account_move_ids' )->{account_move_ids};
    is( st( 'hr.expense.sheet', $sheet ), 'post', '... the report reads post' );
    madefact( 'hr.expense.sheet action_sheet_move_post made', $post );
    fact( 'action_sheet_move_post', says($post) );
    fact( 'moves of the posted report', join( ', ', map { my $m = rd( 'account.move', $_, 'name', 'state', 'move_type' ); "$_ $m->{name} $m->{state} $m->{move_type}" } @$moves ) );
    my ( undef, $pw ) = act( 'hr.expense.sheet', $sheet, 'action_register_payment' );
    like( says($pw), qr/Odoo answered with a window: account\.payment\.register \(form\); it is a wizard: use core\.wizard --set model=account\.payment\.register --set for=hr\.expense\.sheet --set method=action_create_payments/, 'action_register_payment answers with the payment wizard window' ) or diag says($pw);
    fact( 'hr.expense.sheet action_register_payment', says($pw) );
    my ( $wplan, $wres ) = wiz( 'account.payment.register', 'hr.expense.sheet', $sheet, 'action_create_payments', {},
        context => ctxj( { active_model => 'account.move', active_ids => $moves, expense_sheet_ids => [$sheet] } ) );
    ok( $wres->ok, 'core.wizard account.payment.register action_create_payments applied' ) or diag failmsg($wres);
    fact( 'account.payment.register action_create_payments', $wres->ok ? says($wres) : failmsg($wres) );
    if ( $wres->ok ) {
        my $r = rd( 'hr.expense.sheet', $sheet, 'state', 'payment_state', 'payment_ids' );
        fact( 'the report after the payment', $json->encode($r) );
        is( $r->{state}, 'done', '... the report reads done' );
        madefact( 'account.payment.register action_create_payments made', $wres );
        my ($mpay) = of_model( madeof($wres), 'account.payment' );
        ok( $mpay && $mpay->{id} == $r->{payment_ids}[0], '... the payment Odoo made is named, and payment_ids of the report agrees' ) or diag explain madeof($wres);
        ok( ( grep { $_->{field} eq 'payment_ids' && $_->{made} } @{ ret($wres)->{links} // [] } ), '... and the link reads back as made' );
        ok( scalar( of_model( madeof($wres), 'account.move' ) ), '... with the payment\'s own journal entry' );
        for my $pid ( @{ $r->{payment_ids} } ) { made( 'account.payment', $pid ) }
        my ( undef, $cx ) = act( 'hr.expense.sheet', $sheet, 'action_cancel' );
        ok( $cx->ok, 'action_cancel of a paid report applied' ) or diag failmsg($cx);
        fact( 'hr.expense.sheet action_cancel of a paid report', $cx->ok ? says($cx) : failmsg($cx) );
        fact( 'the report after the cancel', $json->encode( rd( 'hr.expense.sheet', $sheet, 'state', 'payment_state', 'payment_ids', 'account_move_ids' ) ) );
    }

    # an expense that carries a posted vendor bill: the report's post makes the transfer entry that clears the bill
    {
        my ( $iex, $isheet ) = new_sheet( 'bill linked', total_amount_currency => 40 );
        act( 'hr.expense', $iex, 'action_expense_create_invoice' );
        my $ibill = rd( 'hr.expense', $iex, 'invoice_id' )->{invoice_id}[0];
        made( 'account.move', $ibill );
        my $vend = seed( 'res.partner', { name => "$tag Vendor", supplier_rank => 1 } );
        rpc( 'account.move', 'write', [ [$ibill], { partner_id => $vend, invoice_date => '2031-01-06' } ] );
        my ( undef, $ipost ) = go( 'account.post', ids => $ibill ) if 0;
        rpc( 'account.move', 'action_post', [ [$ibill] ] );
        is( st( 'account.move', $ibill ), 'posted', 'the bill made from the expense is posted' );
        act( 'hr.expense.sheet', $isheet, 'action_submit_sheet' );
        my ( undef, $iap ) = act( 'hr.expense.sheet', $isheet, 'action_approve_expense_sheets' );
        ok( $iap->ok, 'the report of an expense with a posted bill: approve applied' ) or diag failmsg($iap);
        my ( undef, $ipp ) = act( 'hr.expense.sheet', $isheet, 'action_sheet_move_post' );
        ok( $ipp->ok, '... action_sheet_move_post applied' ) or diag failmsg($ipp);
        madefact( 'bill-linked action_sheet_move_post made', $ipp ) if $ipp->ok;
        fact( 'the bill-linked report after the post', $json->encode( rd( 'hr.expense.sheet', $isheet, 'state', 'payment_state', 'account_move_ids' ) ) );
        my ( undef, $icx ) = act( 'hr.expense.sheet', $isheet, 'action_cancel' );
        fact( 'the bill-linked report: action_cancel', $icx->ok ? says($icx) : failmsg($icx) );
        fact( 'the bill-linked report after the cancel', $json->encode( rd( 'hr.expense.sheet', $isheet, 'state', 'payment_state', 'account_move_ids' ) ) . '; bill ' . ( gone( 'account.move', $ibill ) ? 'gone' : st( 'account.move', $ibill ) ) );
    }

    # a company-paid report: the post makes the payment as well
    {
        my ( $cex, $csheet ) = new_sheet( 'company paid', payment_mode => 'company_account', total_amount_currency => 35 );
        act( 'hr.expense.sheet', $csheet, 'action_submit_sheet' );
        my ( undef, $capp ) = act( 'hr.expense.sheet', $csheet, 'action_approve_expense_sheets' );
        fact( 'company-paid action_approve_expense_sheets', $capp->ok ? says($capp) : failmsg($capp) );
        madefact( 'company-paid action_approve_expense_sheets made', $capp ) if $capp->ok;
        my ( undef, $cpost ) = act( 'hr.expense.sheet', $csheet, 'action_sheet_move_post' );
        fact( 'company-paid action_sheet_move_post', $cpost->ok ? says($cpost) : failmsg($cpost) );
        madefact( 'company-paid action_sheet_move_post made', $cpost ) if $cpost->ok;
        fact( 'the company-paid report after the post', $json->encode( rd( 'hr.expense.sheet', $csheet, 'state', 'payment_state', 'payment_ids', 'account_move_ids' ) ) );
        act( 'hr.expense.sheet', $csheet, 'action_reset_expense_sheets' );
        fact( 'the company-paid report after the reset', $json->encode( rd( 'hr.expense.sheet', $csheet, 'state', 'payment_ids', 'account_move_ids' ) ) );
    }

    # petty cash: a holder with an account and a limit, funded by a bill marked petty cash; a report paid from it posts to the holder's account
    {
        my $pacc = seed( 'account.account', { code => "HX1$tail", name => "$tag petty cash", account_type => 'asset_current', reconcile => $F } );
        my $hold = seed( 'res.partner', { name => "$tag Petty Cash Holder" } );
        my $pc   = $exop->client->model('petty.cash')->create( { partner_id => $hold, account_id => $pacc, petty_cash_limit => 500 } );
        $pc = $pc->[0] if ref $pc;
        made( 'petty.cash', $pc );
        my $fund = seed( 'account.move', { move_type => 'in_invoice', partner_id => $hold, is_petty_cash => $T, invoice_date => '2031-01-05', date => '2031-01-05',
            invoice_line_ids => [ [ 0, 0, { name => "$tag petty cash fund", account_id => $pacc, quantity => 1, price_unit => 200 } ] ] } );
        my ( undef, $fp ) = go( 'account.post', ids => $fund ) if 0;
        rpc( 'account.move', 'action_post', [ [$fund] ] );
        is( st( 'account.move', $fund ), 'posted', 'the funding bill is posted' );
        is( rd( 'petty.cash', $pc, 'petty_cash_balance' )->{petty_cash_balance}, 200, '... the holder\'s balance is 200' );
        my ( $pex, $psheet ) = new_sheet( 'petty', payment_mode => 'petty_cash', petty_cash_id => $pc, total_amount_currency => 30 );
        is( rd( 'hr.expense.sheet', $psheet, 'payment_mode' )->{payment_mode}, 'petty_cash', 'the report is paid from petty cash' );
        act( 'hr.expense.sheet', $psheet, 'action_submit_sheet' );
        my ( undef, $pa ) = act( 'hr.expense.sheet', $psheet, 'action_approve_expense_sheets' );
        ok( $pa->ok, 'petty cash: approve applied' ) or diag failmsg($pa);
        madefact( 'petty-cash action_approve_expense_sheets made', $pa) if $pa->ok;
        is( st( 'hr.expense.sheet', $psheet ), 'post', '... the approve of a petty-cash report makes and posts its entry: the report reads post' );
        my ( undef, $pp ) = act( 'hr.expense.sheet', $psheet, 'action_sheet_move_post' );
        is( failed($pp), 1, 'action_sheet_move_post of a petty-cash report that the approve posted: Odoo refuses' );
        fact( 'petty-cash action_sheet_move_post after the approve', $pp->ok ? says($pp) : failmsg($pp) );
        fact( 'the petty-cash report after the post', $json->encode( rd( 'hr.expense.sheet', $psheet, 'state', 'payment_state', 'account_move_ids' ) ) );
        fact( 'the holder balance after the post', rd( 'petty.cash', $pc, 'petty_cash_balance' )->{petty_cash_balance} );
        act( 'hr.expense.sheet', $psheet, 'action_reset_expense_sheets' );
        fact( 'the petty-cash report after the reset', $json->encode( rd( 'hr.expense.sheet', $psheet, 'state', 'account_move_ids' ) ) );
        # a report for more than the holder has: Odoo refuses at the report
        my $bex = seed( 'hr.expense', { name => "$tag petty over", employee_id => $emp, product_id => $prod, payment_mode => 'petty_cash', petty_cash_id => $pc, total_amount_currency => 900 } );
        my ( undef, $bs ) = act( 'hr.expense', $bex, 'action_submit_expenses' );
        is( failed($bs), 1, 'a petty-cash report for more than the balance: Odoo refuses' );
        fact( 'a petty-cash report for more than the balance', failmsg($bs) );
    }
}

# ---- advances: the advance product has no account on hr18, so Odoo refuses an advance expense -----------------------------------
{
    my $adv = rpc( 'ir.model.data', 'search_read', [ [ [ 'module', '=', 'hr_expense_advance_clearing' ], [ 'name', '=', 'product_emp_advance' ] ] ], { fields => ['res_id'] } )->[0];
    my $e = refused { mk( 'hr.expense', { name => "$tag advance", employee_id => $emp, product_id => $adv->{res_id}, advance => $T, total_amount_currency => 50, payment_mode => 'own_account' } ) };
    my $made_it = !$e;
    if ($made_it) { diag 'the advance expense was made: the advance product has an account here' }
    else {
        like( "$e", qr/Employee advance product has no payable account/, 'an advance expense: Odoo refuses, the advance product has no account on this instance' );
        fact( 'hr.expense advance with the advance product', "$e" );
    }
}

# ---- payroll_account: the entries of a payslip -------------------------------------------------------------------------------------
if ($POSTS) {
    my $cat = rpc( 'hr.salary.rule.category', 'search', [ [ [ 'code', '=', 'BASIC' ] ] ], { limit => 1 } )->[0];
    my $dr  = seed( 'account.account', { code => "HX1D$tail", name => "$tag payroll expense", account_type => 'expense' } );
    my $cr  = seed( 'account.account', { code => "HX1C$tail", name => "$tag payroll payable", account_type => 'liability_current' } );
    my $rule = seed( 'hr.salary.rule', { name => "$tag rule", code => "HX1B", category_id => $cat, sequence => 1, amount_select => 'fix', amount_fix => 100,
        condition_select => 'none', condition_python => 'result = True', account_debit => $dr, account_credit => $cr } );
    my $struct = seed( 'hr.payroll.structure', { name => "$tag structure", code => "HX1S$tail", rule_ids => [ [ 6, 0, [$rule] ] ] } );
    my $stype  = rpc( 'hr.contract', 'read', [ [ rpc( 'hr.contract', 'search', [ [] ], { limit => 1 } )->[0] ], ['structure_type_id'] ] )->[0]{structure_type_id}[0];
    my $misc   = rpc( 'account.journal', 'search', [ [ [ 'code', '=', 'MISC' ] ] ], { limit => 1 } )->[0];
    my $con    = seed( 'hr.contract', { name => "$tag contract", employee_id => $emp, wage => 3000, date_start => '2031-01-01', structure_type_id => $stype,
        struct_id => $struct, journal_id => $misc, state => 'open' } );
    my $ps = seed( 'hr.payslip', { name => "$tag payslip", employee_id => $emp, contract_id => $con, struct_id => $struct, date_from => '2031-02-01', date_to => '2031-02-28' } );
    my ( undef, $c1 ) = act( 'hr.payslip', $ps, 'compute_sheet' );
    ok( $c1->ok, 'payroll_account: compute_sheet applied' ) or diag failmsg($c1);
    fact( 'hr.payslip compute_sheet (payroll_account)', $c1->ok ? says($c1) : failmsg($c1) );
    my ( $dplan, $dn ) = act( 'hr.payslip', $ps, 'action_payslip_done' );
    ok( $dn->ok, 'action_payslip_done applied' ) or diag failmsg($dn);
    like( $dplan->changes->[0]{line}, qr/; creates: [^;]*account\.move/, '... the plan says account.move is looked in' ) or diag $dplan->changes->[0]{line};
    my $p = rd( 'hr.payslip', $ps, 'state', 'move_id', 'number' );
    ok( $p->{move_id}, '... Odoo made the payslip\'s journal entry (move_id ' . ( $p->{move_id} ? $p->{move_id}[0] : '-' ) . ')' );
    my @pm = of_model( madeof($dn), 'account.move' );
    ok( @pm == 1 && $p->{move_id} && $pm[0]{id} == $p->{move_id}[0], '... and the result names it' ) or diag explain madeof($dn);
    is( $pm[0]{state}, 'posted', '... posted' ) if @pm;
    ok( ( grep { $_->{field} eq 'move_id' && $_->{made} } @{ ret($dn)->{links} // [] } ), '... move_id read back names it as made' );
    madefact( 'hr.payslip action_payslip_done made', $dn );
    fact( 'hr.payslip action_payslip_done (payroll_account)', says($dn) );
    made( 'account.move', $p->{move_id}[0] ) if $p->{move_id};
    # the refund: a credit note, confirmed, with its own entry
    my ( undef, $rf ) = act( 'hr.payslip', $ps, 'refund_sheet' );
    ok( $rf->ok, 'refund_sheet applied' ) or diag failmsg($rf);
    fact( 'hr.payslip refund_sheet (payroll_account)', $rf->ok ? says($rf) : failmsg($rf) );
    madefact( 'hr.payslip refund_sheet made', $rf ) if $rf->ok;
    fact( 'refunded_id after refund_sheet', $json->encode( rd( 'hr.payslip', $ps, 'refunded_id' ) ) );
    my @refslips = of_model( madeof($rf), 'hr.payslip' );
    made( 'hr.payslip', $_->{id} ) for @refslips;
    my @refmoves = of_model( madeof($rf), 'account.move' );
    made( 'account.move', $_->{id} ) for @refmoves;
    # the refund goes first: Odoo will not cancel a payslip whose refund is not cancelled
    for my $r (@refslips) {
        rpc( 'hr.payslip', 'action_payslip_draft', [ [ $r->{id} ] ] );
        rpc( 'hr.payslip', 'action_payslip_cancel', [ [ $r->{id} ] ] );
    }
    # the cancel of a done payslip: payroll_account removes the entry, then Odoo refuses the payslip
    my ( undef, $cx ) = act( 'hr.payslip', $ps, 'action_payslip_cancel' );
    is( failed($cx), 1, 'action_payslip_cancel of a done payslip: Odoo refuses' );
    fact( 'hr.payslip action_payslip_cancel of a done payslip (payroll_account)', failmsg($cx) );
    ok( !gone( 'account.move', $p->{move_id}[0] ), '... the refusal rolled the removal of the entry back: the entry is still there' ) if $p->{move_id};
    # hr18 holds four global record rules that lock a done payslip with an entry (ir.rule 477 to 480, made by hand: instance
    # configuration, not the payroll module); an instance with them refuses action_payslip_draft, one without takes it
    my $locked = eval {
        scalar @{ rpc( 'ir.rule', 'search', [ [ [ 'model_id.model', '=', 'hr.payslip' ], [ 'global', '=', $T ], [ 'perm_write', '=', $T ], [ 'domain_force', 'like', 'move_id' ] ] ] ) }
    } ? 1 : 0;
    fact( 'record rules that lock a done payslip with an entry', $locked ? 'present on this instance' : 'none on this instance' );
    my ( $rp, $rr ) = revert($dn);
    like( join( ' ', map { $_->{line} // '' } @{ $rp->changes } ), qr/this payslip has a journal entry \(move_id\)\..*not the payroll module/, 'the revert plan says a payslip with an entry may be refused by the instance\'s rules' );
    if ($locked) {
        is( failed($rr), 1, 'the revert of action_payslip_done: this instance\'s record rules refuse action_payslip_draft' );
        like( failmsg($rr), qr/not allowed|security restrictions|access/i, '... as an access error' );
        fact( 'action_payslip_draft of a done payslip with an entry (record rules)', failmsg($rr) );
        is( st( 'hr.payslip', $ps ), 'done', '... the payslip stays done' );
        ok( !gone( 'account.move', $p->{move_id}[0] ), '... with its entry' ) if $p->{move_id};
        push @left, "hr.payslip $ps (done, with its entry: the instance's record rules lock it)";
        diag 'the cancel of the draft payslip is not run: the instance locks a done payslip with an entry';
    }
    else {
        is( st( 'hr.payslip', $ps ), 'draft', 'the revert of action_payslip_done ran action_payslip_draft' );
        my $after = rd( 'hr.payslip', $ps, 'move_id' );
        fact( 'move_id after action_payslip_draft', $json->encode($after) );
        like( join( ' ', map { $_->{reason} // '' } @{ $rp->changes } ), qr/\S/, 'the revert plan of the done payslip has a reason' );
        my ( undef, $cx2 ) = act( 'hr.payslip', $ps, 'action_payslip_cancel' );
        ok( $cx2->ok, 'action_payslip_cancel of a draft payslip applied' ) or diag failmsg($cx2);
        fact( 'hr.payslip action_payslip_cancel (payroll_account)', $cx2->ok ? says($cx2) : failmsg($cx2) );
        fact( 'the payslip after the cancel', $json->encode( rd( 'hr.payslip', $ps, 'state', 'move_id' ) ) );
        ok( gone( 'account.move', $p->{move_id}[0] ), 'the cancel took the payslip\'s entry away (payroll_account)' ) if $p->{move_id};
    }
}

# ---- hr_payroll_document: the send wizard --------------------------------------------------------------------------------------
{
    # a one-page PDF whose text is the employee's identification number: the wizard splits the PDF by the numbers it finds
    my $idn = "HX1017N$tail";
    rpc( 'hr.employee', 'write', [ [$emp], { identification_id => $idn } ] );
    my $text = "BT /F1 12 Tf 72 720 Td ($idn) Tj ET";
    my @obj = (
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        "<< /Length " . length($text) . " >>\nstream\n$text\nendstream",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    );
    my ( $pdf, @off ) = ("%PDF-1.4\n");
    for my $i ( 0 .. $#obj ) { push @off, length $pdf; $pdf .= ( $i + 1 ) . " 0 obj\n$obj[$i]\nendobj\n" }
    my $xref = length $pdf;
    $pdf .= "xref\n0 " . ( @obj + 1 ) . "\n0000000000 65535 f \n" . join( '', map { sprintf "%010d 00000 n \n", $_ } @off );
    $pdf .= "trailer\n<< /Size " . ( @obj + 1 ) . " /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n";
    require MIME::Base64;
    my $att = seed( 'ir.attachment', { name => "$tag payrolls.pdf", type => 'binary', mimetype => 'application/pdf', datas => MIME::Base64::encode_base64( $pdf, '' ) } );
    my $tmpl = rpc( 'ir.model.data', 'search_read', [ [ [ 'module', '=', 'hr_payroll_document' ], [ 'name', '=', 'payroll_employee_email_template' ] ] ], { fields => ['res_id'] } )->[0]{res_id};
    my $tatt = rd( 'mail.template', $tmpl, 'attachment_ids' )->{attachment_ids};
    my $mails0 = rpc( 'mail.mail', 'search', [ [] ], { context => { active_test => $F } } );
    my $given = refused { run_op( 'core.wizard', model => 'payroll.management.wizard', for => 'ir.attachment', records => $att, method => 'send_payrolls', values => '{}' ) };
    like( $given, qr/opened from a menu, not from a record/, 'the menu wizard takes no records: records is refused usage' );
    my ( $plan, $res ) = wiz( 'payroll.management.wizard', 'ir.attachment', undef, 'send_payrolls', { subject => "$tag June", payrolls => [ [ 6, 0, [$att] ] ] } );
    ok( $res->ok, 'core.wizard payroll.management.wizard send_payrolls applied' ) or diag failmsg($res);
    fact( 'payroll.management.wizard send_payrolls', $res->ok ? says($res) : failmsg($res) );
    if ( $res->ok ) {
        for my $c ( @{ madeof($res) } ) { made( $c->{model}, $c->{id} ) }
        madefact( 'payroll.management.wizard send_payrolls made', $res );
        # the employee's avatar images are attachments Odoo stores the first time they are read, so they are named as made in the call as well
        is( scalar( grep { $_->{name} =~ /^Payroll_.*\.pdf\z/ } of_model( madeof($res), 'ir.attachment' ) ), 2, '... Odoo made two payroll attachments, and the result names them' ) or diag explain madeof($res);
        is( scalar( of_model( madeof($res), 'ir.attachment.payroll.custom' ) ) + scalar( of_model( madeof($res), 'mail.mail' ) ), 2, '... and the payroll record and the mail' );
        my $pa = rpc( 'ir.attachment', 'search_read', [ [ [ 'res_model', '=', 'hr.employee' ], [ 'res_id', '=', $emp ] ] ], { fields => [ 'name', 'document_type' ] } );
        fact( 'the attachments on the employee', $json->encode($pa) );
        my $cu = rpc( 'ir.attachment.payroll.custom', 'search_read', [ [ [ 'identification_id', '=', $idn ] ] ], { fields => [ 'subject', 'employee' ] } );
        fact( 'the payroll record', $json->encode($cu) );
        made( 'ir.attachment.payroll.custom', $_->{id} ) for @$cu;
        made( 'ir.attachment', $_->{id} ) for @$pa;
        my $mk = rpc( 'mail.mail', 'search_read', [ [ [ 'res_id', '=', $emp ], [ 'model', '=', 'hr.employee' ] ] ], { fields => [ 'subject', 'state', 'failure_reason' ] } );
        fact( 'the mail the wizard queued', $json->encode($mk) );
        made( 'mail.mail', $_->{id} ) for grep { 1 } @$mk;
    }
    fact( 'the template attachment_ids before the wizard', $json->encode($tatt) );
}

# ---- hr.expense: the duplicate confirmation and the split ---------------------------------------------------------------------
{
    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'hr.expense' );
    is_deeply( [ sort map { $_->{method} } @{ $d->{actions} } ], [qw(action_approve_duplicates action_expense_create_invoice action_split_wizard action_submit_expenses)], 'describe lists the four methods of hr.expense' );
    my $ex = seed( 'hr.expense', { name => "$tag twin a", employee_id => $emp, product_id => $prod, total_amount_currency => 30 } );
    my $tw = seed( 'hr.expense', { name => "$tag twin b", employee_id => $emp, product_id => $prod, total_amount_currency => 30 } );
    my $dups = rd( 'hr.expense', $ex, 'duplicate_expense_ids' )->{duplicate_expense_ids};
    is_deeply( [ sort @$dups ], [ sort $ex, $tw ], 'Odoo finds the two expenses similar (same employee, product, date and amount)' );
    my $msgs = sub { scalar @{ sr( 'mail.message', [ [ 'model', '=', 'hr.expense' ], [ 'res_id', 'in', [ $ex, $tw ] ], [ 'body', 'ilike', 'is not a duplicate' ] ], 'id' ) } };
    my $was = $msgs->();
    my ( $plan, $res ) = act( 'hr.expense', $ex, 'action_approve_duplicates' );
    ok( $res->ok, 'core.action action_approve_duplicates applied' ) or diag failmsg($res);
    is( $msgs->() - $was, 2, '... Odoo posted one message on each of the two expenses' );
    is( st( 'hr.expense', $ex ), 'draft', '... and changed no state' );
    fact( 'hr.expense action_approve_duplicates', says($res) );
    madefact( 'hr.expense action_approve_duplicates made', $res );
    is( scalar( of_model( madeof($res), 'mail.message' ) ), 2, '... and the result names the two messages' ) or diag explain madeof($res);
    my $mm = sr( 'mail.message', [ [ 'model', '=', 'hr.expense' ], [ 'res_id', '=', $ex ], [ 'body', 'ilike', 'is not a duplicate' ] ], 'author_id', 'create_uid', 'body' );
    fact( 'hr.expense approve duplicates message', $json->encode( $mm->[0] // {} ) );

    # the split: the action makes the wizard and its two lines (transient) and answers with the wizard's window
    my ( undef, $sw ) = act( 'hr.expense', $ex, 'action_split_wizard' );
    ok( $sw->ok, 'core.action action_split_wizard applied' ) or diag failmsg($sw);
    like( says($sw), qr/Odoo answered with a window: hr\.expense\.split\.wizard \(form\); it is a wizard: use core\.wizard/, '... answered with the split wizard\'s window, and said to use core.wizard' );
    fact( 'hr.expense action_split_wizard', says($sw) );
    made( 'hr.expense.split.wizard', $_->{id} ) for @{ sr( 'hr.expense.split.wizard', [ [ 'expense_id', '=', $ex ] ], 'id' ) };
    made( 'hr.expense.split', $_->{id} ) for @{ sr( 'hr.expense.split', [ [ 'expense_id', '=', $ex ] ], 'id' ) };
    is( st( 'hr.expense', $ex, 'total_amount_currency' ) + 0, 30, '... the expense is as it was' );

    my $xr = rd( 'hr.expense', $ex, 'currency_id', 'company_id' );
    my $line = sub ($amount) { [ 0, 0, { expense_id => $ex, name => "$tag part", product_id => $prod, total_amount_currency => $amount, employee_id => $emp, currency_id => $xr->{currency_id}[0], company_id => $xr->{company_id}[0] } ] };
    my ( $wp, $wr ) = wiz( 'hr.expense.split.wizard', 'hr.expense', $ex, 'action_split_expense', { expense_id => $ex, expense_split_line_ids => [ $line->(10), $line->(20) ] } );
    ok( $wr->ok, 'core.wizard hr.expense.split.wizard action_split_expense applied' ) or diag failmsg($wr);
    my @made = of_model( madeof($wr), 'hr.expense' );
    is( scalar @made, 1, '... Odoo made one expense, and the result names it' ) or diag explain madeof($wr);
    made( 'hr.expense', $_->{id} ) for @made;
    is( st( 'hr.expense', $ex, 'total_amount_currency' ) + 0, 10, '... the first part is written onto the expense' );
    is( st( 'hr.expense', $made[0]{id}, 'total_amount_currency' ) + 0, 20, '... the second is the copy' ) if @made;
    fact( 'hr.expense.split.wizard action_split_expense', says($wr) );
    madefact( 'hr.expense.split.wizard action_split_expense made', $wr );
    ok( hold( revplan($wr), 'irreversible' ), '... the wizard has no undo: the revert holds irreversible' );
}

# ---- the listing: what describe says, and the methods left out by name -------------------------------------------------------------
{
    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'hr.expense.sheet' );
    my %have = map { $_->{method} => $_ } @{ $d->{actions} };
    for my $m (qw(action_register_payment detect_exceptions action_ignore_exceptions request_validation validate_tier reject_tier restart_validation action_cancel)) {
        ok( $have{$m}, "describe lists $m for hr.expense.sheet" );
        is( $have{$m}{here} // 'applies', 'applies', '... applicable here' );
    }
    for my $m (qw(set_to_paid set_to_posted action_open_account_moves action_view_invoices open_clear_advance action_popup_exceptions)) {
        my $e = refused { run_op( 'core.action', model => 'hr.expense.sheet', record => 1, method => $m ) };
        ok( $e && $e->kind eq 'refused' && $e->code eq 'unlisted-action', "$m is not listed: refused/unlisted-action" ) or diag "$e";
    }
    my $w = $reg->class_for('core.wizard')->describe_model( $ctx, 'hr.expense.sheet' );
    is_deeply( [ sort( map { "$_->{model} $_->{method}" } @{ $w->{wizards} } ) ],
        [ sort( 'hr.expense.refuse.wizard action_refuse', 'hr.expense.approve.duplicate action_approve', 'hr.expense.approve.duplicate action_refuse',
            'account.payment.register action_create_payments', 'expense.sheet.exception.confirm action_confirm', 'comment.wizard add_comment' ) ],
        'describe lists the six wizards of hr.expense.sheet' );
    my $pw = $reg->class_for('core.wizard')->describe_model( $ctx, 'ir.attachment' );
    is( $pw->{wizards}[0]{model}, 'payroll.management.wizard', 'describe lists the payroll send wizard under ir.attachment' );
    my $e = refused { run_op( 'core.action', model => 'tier.review', record => 1, method => 'unlink' ) };
    ok( $e && $e->code eq 'unlisted-action', 'tier.review lists no method: refused/unlisted-action' );
}

$cleanup->();
ok( 1, 'clean-up done' );
diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
done_testing;
