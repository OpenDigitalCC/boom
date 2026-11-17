use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# delete-46 live (docs/specs/delete-46.md): core.delete on a disposable Odoo. Under a fresh stamp:
#   oomhr18 (payroll, hr_timesheet_sheet): a payslip batch with two draft payslips named with a fresh marker; the plan of the batch
#     says its payslips stay (payslip_run_id has no ondelete) and apply deletes only the batch; a computed payslip (verify) is
#     held not-deletable-state; a draft payslip with lines is deleted with its lines named by the plan; a model with no delete key
#     is refused; a timesheet line on a sheet waiting for review is held and Odoo's own refusal is read, then the sheet goes back
#     to draft and the line is deleted;
#   16 or 18 with mass_mailing: a stamped draft mailing deleted by core.delete.
# Gated like t/97: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_ACTIONS=1. Only records this run made are deleted.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACTIONS=1 to run the live delete test' if ( $ENV{ODOO_OOM_LIVE_ACTIONS} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $T   = JSON::PP::true;

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ] )->[0] }
sub mk ( $model, $vals, $c = {} ) { my $id = rpc( $model, 'create', [$vals], { context => $c } ); return ref $id ? $id->[0] : $id }
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'search_read', [ [ [ 'id', '=', $id ] ] ], { fields => ['id'], context => { active_test => JSON::PP::false } } ) };
    return $r ? !@$r : 0;
}
sub installed ($name) { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'delete-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub hold ( $plan, $bucket ) { return ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub st ( $model, $id, $f = 'state' ) { return rd( $model, $id, $f )->{$f} }
sub ids_of ( $model, $domain ) { return [ map { $_->{id} } @{ rpc( $model, 'search_read', [$domain], { fields => ['id'], context => { active_test => JSON::PP::false } } ) } ] }

my $series = $ctx->client->server_series;
ok( $ctx->client->uid, "signed in on Odoo $series" );
my $stamp = 'del46';
my $tail  = substr( time, -6 );
my $tag   = "TD46 $tail";    # the marker: every record this run makes carries it in its name
my ( %made, @left );
sub made ( $model, $id ) { push @{ $made{$model} }, $id; return $id }
sub seed ( $model, $vals, $c = {} ) { return made( $model, mk( $model, $vals, $c ) ) }

my $cleaned;
my $cleanup = sub {
    return if $cleaned++;
    local $@;
    for my $spec ( [ 'hr.payslip', 'action_payslip_draft' ], [ 'hr_timesheet.sheet', 'action_timesheet_draft' ] ) {
        for my $id ( reverse @{ $made{ $spec->[0] } // [] } ) {
            next if gone( $spec->[0], $id );
            eval { rpc( $spec->[0], $spec->[1], [ [$id] ] ) } if eval { st( $spec->[0], $id ) ne ( $spec->[0] eq 'hr.payslip' ? 'draft' : 'draft' ) };
        }
    }
    for my $model (qw(account.analytic.line hr.payslip hr_timesheet.sheet hr.payslip.run hr.contract hr.employee hr.payroll.structure hr.salary.rule res.users mailing.mailing project.project)) {
        for my $id ( reverse @{ $made{$model} // [] } ) {
            next if gone( $model, $id );
            eval { rpc( $model, 'unlink', [ [$id] ] ) };
            next if gone( $model, $id );
            eval { rpc( $model, 'write', [ [$id], { active => JSON::PP::false } ] ) };
            push @left, "$model $id";
        }
    }
    diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
};
END { $cleanup->() if $cleanup }

# ---- a model with no delete key, and the models that have one ---------------------------------------------------------------
{
    my $p = seed( 'res.partner', { name => "$tag partner" } );
    my $e = refused { run_op( 'core.delete', model => 'res.partner', ids => $p, marker => $tag ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-deletable', 'res.partner is refused not-deletable' ) or diag "$e";
    like( $e->message, qr/res\.partner is not deletable on series \Q$series\E.*deletable here: /, '... naming the series and the deletable models' );
    fact( 'not-deletable', $e->message );
    ok( !gone( 'res.partner', $p ), '... and the partner is untouched' );
    rpc( 'res.partner', 'unlink', [ [$p] ] );
    pop @{ $made{'res.partner'} };
}

if ( installed('payroll') && installed('hr_contract') ) {
    # the instance holds no demo data: the employee (with a user, which a timesheet sheet needs), the salary rule and the structure
    # are made here under the stamp
    my $usr  = seed( 'res.users', { name => "$tag User", login => lc( "td46-$tail" ) . '@oom.example' } );
    my $emp = seed( 'hr.employee', { name => "$tag Employee", user_id => $usr } );
    my $cat  = rpc( 'hr.salary.rule.category', 'search', [ [ [ 'code', '=', 'BASIC' ] ] ], { limit => 1 } )->[0];
    my $rule = seed( 'hr.salary.rule', { name => "$tag rule", code => "TD46$tail", category_id => $cat, sequence => 1, amount_select => 'fix', amount_fix => 100,
        condition_select => 'none', condition_python => 'result = True' } );
    my $struct = seed( 'hr.payroll.structure', { name => "$tag structure", code => "TD46S$tail", rule_ids => [ [ 6, 0, [$rule] ] ] } );
    my $con    = seed( 'hr.contract', { name => "$tag contract", employee_id => $emp, wage => 3000, date_start => '2031-01-01', struct_id => $struct, state => 'open' } );
    my $slip   = sub ($name, $run) { seed( 'hr.payslip', { name => $name, employee_id => $emp, contract_id => $con, struct_id => $struct, date_from => '2031-02-01', date_to => '2031-02-28', ( $run ? ( payslip_run_id => $run ) : () ) } ) };

    # ---- the batch and its two draft payslips ------------------------------------------------------------------------------
    my $run = seed( 'hr.payslip.run', { name => "$tag batch", date_start => '2031-02-01', date_end => '2031-02-28' } );
    my ( $pa, $pb ) = ( $slip->( "$tag slip a", $run ), $slip->( "$tag slip b", $run ) );
    is_deeply( [ sort @{ ids_of( 'hr.payslip', [ [ 'payslip_run_id', '=', $run ] ] ) } ], [ sort $pa, $pb ], 'seeded: a batch with two draft payslips' );
    {
        my $plan = run_op( 'core.delete', model => 'hr.payslip.run', ids => $run, marker => $tag );
        is_deeply( $plan->buckets, { delete => 1 }, 'the batch plans one delete' );
        my $ch = $plan->changes->[0];
        is_deeply( $ch->{vals}{cascade}, [], 'nothing cascades from the batch: payslip_run_id has no ondelete' );
        is_deeply( [ sort map { $_->{id} } @{ $ch->{vals}{stays} } ], [ sort $pa, $pb ], 'the plan names the two payslips as staying' );
        like( $ch->{line}, qr/stays: 2 hr\.payslip \((?:$pa, $pb|$pb, $pa)\) keep existing with payslip_run_id cleared/, '... in its line' );
        ok( $ch->{before}{name} eq "$tag batch" && $ch->{before}{state} eq 'draft', 'the before-image is a read of the batch' );
        fact( 'batch plan line', $ch->{line} );
        my $res = apply($plan);
        ok( $res->ok, 'apply of the batch delete' ) or diag failmsg($res);
        is( $res->to_hash->{verified}, 1, '... verified' );
        ok( gone( 'hr.payslip.run', $run ), 'the batch is gone' );
        ok( !gone( 'hr.payslip', $_ ), "payslip $_ is still there" ) for $pa, $pb;
        ok( !rd( 'hr.payslip', $pa, 'payslip_run_id' )->{payslip_run_id}, '... with its batch link cleared (set null)' );
    }

    # ---- a computed payslip is held; a draft one with lines goes with them named ------------------------------------------------
    for my $id ( $pa, $pb ) { rpc( 'hr.payslip', 'compute_sheet', [ [$id] ] ) }
    is( st( 'hr.payslip', $pb ), 'verify', 'compute_sheet moved a payslip to verify' );
    rpc( 'hr.payslip', 'action_payslip_draft', [ [$pa] ] );
    is( st( 'hr.payslip', $pa ), 'draft', 'the other went back to draft, with its lines' );
    my $lines  = rd( 'hr.payslip', $pa, 'line_ids', 'worked_days_line_ids', 'input_line_ids' );
    my $nlines = scalar @{ $lines->{line_ids} };
    cmp_ok( $nlines, '>', 0, "the draft payslip has $nlines lines" );
    {
        my $plan = run_op( 'core.delete', model => 'hr.payslip', ids => "$pa,$pb", marker => $tag );
        is_deeply( $plan->buckets, { delete => 1, 'not-deletable-state' => 1 }, 'the draft payslip is planned, the computed one held' );
        my $h = hold( $plan, 'not-deletable-state' );
        like( $h->{reason}, qr/^hr\.payslip $pb \(\Q$tag\E slip b\) is in state verify; core\.delete deletes a payslip only in state draft/, 'held not-deletable-state, naming the state and the allowed state' );
        fact( 'not-deletable-state', $h->{reason} );
        my ($ch) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
        my %named = map { $_->{model} . $_->{id} => 1 } @{ $ch->{vals}{cascade} };
        my @miss = grep { !$named{"hr.payslip.line$_"} } @{ $lines->{line_ids} };
        ok( !@miss, 'the plan names every payslip line Odoo deletes with it' ) or diag "missing @miss";
        ok( !( grep { !$named{"hr.payslip.worked_days$_"} } @{ $lines->{worked_days_line_ids} } ), '... and the worked-days lines' );
        ok( !( grep { !$named{"hr.payslip.input$_"} } @{ $lines->{input_line_ids} } ), '... and the input lines' );
        fact( 'payslip plan line', $ch->{line} );
        like( $ch->{line}, qr/deleted with it: $nlines hr\.payslip\.line/, 'the line counts them' );
        my $res = apply($plan);
        ok( $res->ok, 'apply of the payslip delete' ) or diag failmsg($res);
        ok( gone( 'hr.payslip', $pa ), 'the draft payslip is gone' );
        is( scalar( @{ ids_of( 'hr.payslip.line', [ [ 'id', 'in', $lines->{line_ids} ] ] ) } ), 0, '... and its lines went with it' );
        ok( !gone( 'hr.payslip', $pb ), 'the held payslip is untouched' );
        my ( undef, $entries ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
        is( ( grep { ( $_->{before}{name} // '' ) eq "$tag slip a" } @$entries )[0]{before}{name}, "$tag slip a", 'the journal keeps the payslip as it was read' );
        my $undo = Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} );
        is_deeply( $undo->buckets, { irreversible => 1 }, 'the revert holds it irreversible' );
        like( $undo->changes->[0]{reason}, qr/^hr\.payslip $pa \(\Q$tag\E slip a\) was deleted by core\.delete and has no inverse.*'before' of change \d+/, '... naming the record and the journal entry' );
        fact( 'revert hold', $undo->changes->[0]{reason} );
    }
    # a wrong marker holds; a computed payslip back to draft then goes
    {
        # the state is checked before the marker, so the computed payslip goes back to draft first
        rpc( 'hr.payslip', 'action_payslip_draft', [ [$pb] ] );
        my $plan = run_op( 'core.delete', model => 'hr.payslip', ids => $pb, marker => 'NOT THIS' );
        is_deeply( $plan->buckets, { 'no-marker' => 1 }, 'a marker the name lacks holds no-marker' );
        my ( $p2, $r2 ) = go( 'core.delete', model => 'hr.payslip', ids => $pb, marker => $tag );
        ok( $r2->ok && gone( 'hr.payslip', $pb ), 'back in draft, the second payslip is deleted' ) or diag failmsg($r2);
    }

    # ---- a timesheet line on a sheet waiting for review ----------------------------------------------------------------------------
    if ( installed('hr_timesheet_sheet') ) {
        my $proj = seed( 'project.project', { name => "$tag Project", allow_timesheets => $T } );
        my $sh   = seed( 'hr_timesheet.sheet', { employee_id => $emp, date_start => '2031-03-03', date_end => '2031-03-09' } );
        my $ln   = seed( 'account.analytic.line', { name => "$tag line", project_id => $proj, employee_id => $emp, date => '2031-03-04', unit_amount => 1 } );
        my $on   = rd( 'account.analytic.line', $ln, 'sheet_id' )->{sheet_id};
        ok( $on && $on->[0] == $sh, 'the line is on the sheet' ) or diag explain $on;
        my $free = seed( 'account.analytic.line', { name => "$tag free line", project_id => $proj, employee_id => $emp, date => '2031-04-04', unit_amount => 1 } );
        fact( 'sheet of a line outside any sheet', explain( rd( 'account.analytic.line', $free, 'sheet_id' )->{sheet_id} ) );
        my $in_draft = run_op( 'core.delete', model => 'account.analytic.line', ids => $ln, marker => $tag );
        is_deeply( $in_draft->buckets, { delete => 1 }, 'a line on a sheet in state ' . st( 'hr_timesheet.sheet', $sh ) . ' is deletable' );
        rpc( 'hr_timesheet.sheet', 'action_timesheet_confirm', [ [$sh] ] );
        is( st( 'hr_timesheet.sheet', $sh ), 'confirm', 'the sheet is waiting for review' );
        my $plan = run_op( 'core.delete', model => 'account.analytic.line', ids => $ln, marker => $tag );
        is_deeply( $plan->buckets, { 'not-deletable-state' => 1 }, 'its line is held not-deletable-state' );
        fact( 'timesheet line hold', hold( $plan, 'not-deletable-state' )->{reason} );
        like( hold( $plan, 'not-deletable-state' )->{reason}, qr/its timesheet sheet .* is in state confirm; core\.delete deletes a record only when its timesheet sheet is in state new or draft/, '... naming the sheet and its state' );
        my $e = eval { rpc( 'account.analytic.line', 'unlink', [ [$ln] ] ); 0 } ? undef : $@;
        ok( $e && "$e" =~ /confirmed timesheet sheet/, "Odoo's own unlink refuses it too" ) or diag "$e";
        fact( 'Odoo refusal of a line on a confirmed sheet', "$e" =~ s/\s+/ /gr );
        ok( !gone( 'account.analytic.line', $ln ), '... and the line is still there' );
        # OCA's sheet goes back to draft only from done (approved)
        rpc( 'hr_timesheet.sheet', 'action_timesheet_done', [ [$sh] ] );
        rpc( 'hr_timesheet.sheet', 'action_timesheet_draft', [ [$sh] ] );
        my ( $p3, $r3 ) = go( 'core.delete', model => 'account.analytic.line', ids => "$ln,$free", marker => $tag );
        ok( $r3->ok, 'the sheet back in draft, both lines are deleted' ) or diag failmsg($r3);
        ok( gone( 'account.analytic.line', $ln ) && gone( 'account.analytic.line', $free ), '... and gone' );
    }
}
else {
    diag 'payroll and hr_contract are not installed here: the payslip checks are not run';
}

# ---- a draft mailing ------------------------------------------------------------------------------------------------------------
if ( installed('mass_mailing') ) {
    my $pm = rpc( 'ir.model', 'search', [ [ [ 'model', '=', 'res.partner' ] ] ], { limit => 1 } )->[0];
    my $mm = seed( 'mailing.mailing', { subject => "$tag mailing", mailing_model_id => $pm, body_html => '<p>test</p>' } );
    is( st( 'mailing.mailing', $mm ), 'draft', 'a mailing is made in draft' );
    my $plan = run_op( 'core.delete', model => 'mailing.mailing', ids => $mm, marker => $tag );
    is_deeply( $plan->buckets, { delete => 1 }, 'core.delete plans the draft mailing' );
    fact( 'mailing plan line', $plan->changes->[0]{line} );
    my $res = apply($plan);
    ok( $res->ok && gone( 'mailing.mailing', $mm ), 'applied: the mailing is gone' ) or diag failmsg($res);
    is( $res->to_hash->{verified}, 1, '... verified' );
    my $other = seed( 'mailing.mailing', { subject => "$tag second", mailing_model_id => $pm, body_html => '<p>test</p>' } );
    my $nm = run_op( 'core.delete', model => 'mailing.mailing', ids => $other, marker => 'ELSEWHERE' );
    is_deeply( $nm->buckets, { 'no-marker' => 1 }, 'a marker the subject lacks holds no-marker' );
}
else {
    diag 'mass_mailing is not installed here: the mailing check is not run';
}

done_testing;
