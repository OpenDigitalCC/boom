use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(encode_base64);

# HR coverage on 18 (docs/specs/actions-3.md, part B): the contract, public holiday, resource booking, timer, autodraft
# and attendance rows of the table, and the functions not yet tried, on the OOM-owned HR instance oomhr18. Every record is made
# here under the stamp hx2-1017 and taken away at the end (reverted, deleted, or archived with a LEFT line); no existing
# record is touched. The two settings core.configure changes are read first and set back. FACT lines are what the run
# saw, for MAPPER-SPEC and TEST-RESULTS.
#
# docs/specs/actions-4.md adds core.action on a model-level method: hr.employee register_attendance (a badge check in and
# out) and dms.field.template create_dms_directory, under the stamp ac4-1017.
#
# Gated like t/97: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_ACTIONS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACTIONS=1 to run the live actions' if ( $ENV{ODOO_OOM_LIVE_ACTIONS} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::PlanPrint;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg  = Odoo::Ops::Registry->new;
my $ctx  = Odoo::Ops::Context->new( config => $cfg );
my $T    = JSON::PP::true;
my $F    = JSON::PP::false;
my $json = JSON::PP->new->canonical;

# one raw call, in a scope of its own: the seeding and the clean-up are not an operation
sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ] )->[0] }
sub mk ( $model, $vals, $c = {} ) { my $id = rpc( $model, 'create', [$vals], { context => $c } ); return ref $id ? $id->[0] : $id }
sub sr ( $model, $dom, @f ) { rpc( $model, 'search_read', [$dom], { fields => [@f], context => { active_test => $F } } ) }
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'read', [ [$id], ['display_name'] ] ) };
    return !@$r if $r;
    my $e = $@;
    return ( ref $e && $e->can('fault_category') && ( $e->fault_category // '' ) eq 'missing' ) ? 1 : 0;
}
sub installed ($name) { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } }

sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'coverage-XXXX', DIR => $runs );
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
sub madeof ($res) { return $res->to_hash->{custom}[0]{created} // [] }
sub of_model ( $list, $m ) { return grep { $_->{model} eq $m } @$list }
sub madefact ( $what, $res ) { fact( $what, join( '; ', Odoo::Ops::PlanPrint::made_lines( madeof($res) ) ) || 'made: nothing' ) }
sub revplan ($res) { return Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ) }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub act ( $model, $id, $method, %more ) { return go( 'core.action', model => $model, record => $id, method => $method, %more ) }
# core.action on a model-level method (no record)
sub act_model ( $model, $method, %more ) { return go( 'core.action', model => $model, method => $method, %more ) }
sub st ( $model, $id, $f = 'state' ) { return rd( $model, $id, $f )->{$f} }
sub counts ($res) { return $res->to_hash->{counts} }
# a core.import of rows (each a hash of values) keyed by @$key
sub imp ( $model, $key, $rows, %more ) {
    my $i = 0;
    my ( $plan, $res ) = go( 'core.import', model => $model, key => $key, records => [ map { { key => 'r' . $i++, values => $_ } } @$rows ], %more );
    fact( "import $model", join( ' ', map { "$_ " . $json->encode( $res->to_hash->{$_} // {} ) } grep { $res->to_hash->{$_} && %{ $res->to_hash->{$_} } } qw(created written) ) || 'nothing' );
    return ( $plan, $res );
}
sub planline ( $plan, $n = 0 ) { return $plan->changes->[$n]{line} }

my $series = $ctx->client->server_series;
plan skip_all => "the HR behaviour files are for Odoo 18; this server is $series" if $series !~ /\A18/;
for my $m (qw(hr_contract hr_holidays project_timesheet_time_control hr_timesheet_sheet_autodraft hr_timesheet_sheet resource_booking calendar_public_holiday hr_attendance)) {
    plan skip_all => "module $m is not installed here" if !installed($m);
}
my $stamp = 'hx2-1017';
my $tail  = substr( time, -5 );
my $tag   = "$stamp $tail";
my $stamp4 = 'ac4-1017';
my $tag4   = "$stamp4 $tail";

# what a run under the stamp makes, searched by the names it gives ($n, $n4: the stamp, or the stamp and the run's own tail) and the keys it uses
sub sweeps ( $n, $n4, $login ) {
    return (
        [ 'hr.employee', [ [ 'name', 'ilike', $n ] ] ], [ 'res.users', [ [ 'login', 'ilike', $login ] ] ], [ 'res.partner', [ [ 'name', 'ilike', $n ] ] ],
        [ 'hr.contract', [ [ 'name', 'ilike', $n ] ] ], [ 'project.project', [ [ 'name', 'ilike', $n ] ] ], [ 'project.task', [ [ 'name', 'ilike', $n ] ] ],
        [ 'account.analytic.line', [ [ 'name', 'ilike', $n ] ] ], [ 'hr_timesheet.sheet', [ [ 'employee_id.name', 'ilike', $n ] ] ],
        [ 'resource.booking', [ [ 'name', 'ilike', $n ] ] ], [ 'resource.booking.type', [ [ 'name', 'ilike', $n ] ] ], [ 'resource.resource', [ [ 'name', 'ilike', $n ] ] ],
        [ 'calendar.event', [ [ 'name', 'ilike', $n ] ] ], [ 'calendar.public.holiday', [ [ 'year', 'in', [ 2084, 2085, 2087, 2088 ] ] ] ],
        [ 'hr.shift.planning', [ [ 'year', '=', 2088 ] ] ], [ 'hr.leave.type', [ [ 'name', 'ilike', $n ] ] ], [ 'hr.leave.accrual.plan', [ [ 'name', 'ilike', $n ] ] ],
        [ 'hr.leave.allocation', [ [ 'name', 'ilike', $n ] ] ], [ 'hr.candidate', [ [ 'partner_name', 'ilike', $n ] ] ], [ 'hr.job', [ [ 'name', 'ilike', $n ] ] ],
        [ 'survey.survey', [ [ 'title', 'ilike', $n ] ] ], [ 'dms.file', [ [ 'name', 'ilike', $n ] ] ], [ 'dms.storage', [ [ 'name', 'ilike', $n ] ] ],
        [ 'dms.field.template', [ [ 'name', 'ilike', $n ] ] ], [ 'dms.access.group', [ [ 'name', 'ilike', $n ] ] ],
        [ 'hr.employee', [ [ 'name', 'ilike', $n4 ] ] ], [ 'hr.attendance', [ [ 'employee_id.name', 'ilike', $n4 ] ] ], [ 'res.partner', [ [ 'name', 'ilike', $n4 ] ] ],
        [ 'dms.field.template', [ [ 'name', 'ilike', $n4 ] ] ], [ 'dms.storage', [ [ 'name', 'ilike', $n4 ] ] ], [ 'dms.access.group', [ [ 'name', 'ilike', $n4 ] ] ],
        [ 'dms.directory', [ [ 'res_model', '=', 'hr.employee' ], [ 'name', 'ilike', $n4 ] ] ],
    );
}
sub found (@sweeps) {
    my @rest;
    for my $s (@sweeps) {
        my $rows = eval { sr( $s->[0], $s->[1], 'id' ) } or next;
        push @rest, "$s->[0] " . join( ',', map { $_->{id} } @$rows ) if @$rows;
    }
    return @rest;
}
# records of an earlier run under the stamp (or a public holiday of the years the test makes) would fail this run's checks and its final
# sweep: they are named here and the test is skipped; removing them is the instance owner's step
my @stale = found( sweeps( $stamp, $stamp4, $stamp ) );
plan skip_all => 'stale records of an earlier run under ' . "$stamp/$stamp4 are on this instance (remove them first): " . join( '; ', @stale ) if @stale;
ok( $ctx->client->uid, "signed in on Odoo $series" );
my %made;    # model => [ids] in the order made
my ( @left, @partners );
sub made ( $model, $id ) { push @{ $made{$model} }, $id; return $id }
sub seed ( $model, $vals, $c = {} ) { return made( $model, mk( $model, $vals, $c ) ) }

# the settings core.configure changes: read first, put back at the end
my %settings_was;
my $restore_settings = sub { };
my $cleaned;
my $cleanup = sub {
    return if $cleaned++;
    local $@;
    $restore_settings->();
    my %order = (
        'account.analytic.line' => 1, 'hr_timesheet.sheet' => 2, 'resource.booking' => 3, 'hr.attendance' => 4, 'hr.leave.allocation' => 5,
        'hr.leave.accrual.plan' => 6, 'hr.leave.type' => 7, 'hr.contract' => 8, 'project.task' => 9, 'project.project' => 10,
        'calendar.public.holiday' => 11, 'dms.file' => 12, 'hr.shift.planning' => 13, 'hr.resume.line' => 14, 'hr.candidate.skill' => 15,
        'survey.user_input' => 16, 'hr.applicant' => 17, 'hr.candidate' => 18, 'hr.job' => 19, 'survey.survey' => 20,
        'hr.employee' => 21, 'res.users' => 22, 'resource.booking.type' => 23, 'resource.booking.combination' => 24, 'resource.resource' => 25,
        'dms.field.template' => 0, 'dms.directory' => 27, 'dms.storage' => 28, 'dms.access.group' => 29,
    );
    for my $model ( sort { ( $order{$a} // 99 ) <=> ( $order{$b} // 99 ) } keys %made ) {
        for my $id ( reverse @{ $made{$model} } ) {
            next if gone( $model, $id );
            if ( $model eq 'hr.contract' ) { eval { rpc( 'hr.contract', 'write', [ [$id], { state => 'cancel' } ] ) } }
            # a year's lines are deleted by the ORM first: each line's unlink takes its calendar event with it, a cascade does not
            if ( $model eq 'calendar.public.holiday' ) { eval { my $ls = rpc( 'calendar.public.holiday.line', 'search', [ [ [ 'public_holiday_id', '=', $id ] ] ] ); rpc( 'calendar.public.holiday.line', 'unlink', [$ls] ) if @$ls } }
            if ( $model eq 'hr.leave.allocation' ) { eval { rpc( $model, 'action_refuse', [ [$id] ] ) } }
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
};
END { $cleanup->() if $cleanup }

# ---- seed: an employee with a login ---------------------------------------------------------------------------------
my $emp  = seed( 'hr.employee', { name => "$tag Employee" } );
push @partners, $_->[0] for grep { ref } rd( 'hr.employee', $emp, 'work_contact_id' )->{work_contact_id};
my $user = seed( 'res.users', { name => "$tag User", login => "hx2-1017-$tail\@example.invalid", email => "hx2-1017-$tail\@example.invalid" }, { no_reset_password => $T } );
rpc( 'hr.employee', 'write', [ [$emp], { user_id => $user } ] );
ok( $emp && $user, "seeded under stamp $tag" );
my $acting = rpc( 'hr.employee', 'search', [ [ [ 'user_id', '=', $ctx->client->uid ] ] ], { limit => 1 } )->[0];
ok( $acting, 'the acting user has an employee of its own (the timers run as it)' );

# ---- Contracts ----------------------------------------------------------------------------------------------------------
{
    my $stype = rpc( 'hr.payroll.structure.type', 'search', [ [] ], { limit => 1 } )->[0] // do { my $t = rpc( 'hr.payroll.structure.type', 'create', [ { name => "$tag type" } ] ); ref $t ? $t->[0] : $t };
    my ( $ip, $ir ) = imp( 'hr.contract', ['name'],
        [ { name => "$tag contract", employee_id => "$tag Employee", wage => 3000, date_start => '2031-01-01', structure_type_id => $stype, state => 'open' } ],
        lookup => { employee_id => 'name', structure_type_id => 'id' } );
    ok( $ir->ok, 'core.import made a contract with state open (written_by: write: not held)' ) or diag failmsg($ir);
    ok( !hold( $ip, 'state-field' ), '... no state-field hold' );
    my ($con) = map { $_->{id} } @{ sr( 'hr.contract', [ [ 'name', '=', "$tag contract" ] ], 'id' ) };
    made( 'hr.contract', $con );
    is( st( 'hr.contract', $con ), 'open', '... the contract reads open' );
    my ( $cp, $cr ) = imp( 'hr.contract', ['name'], [ { name => "$tag contract", state => 'close' } ], on_match => 'overwrite' );
    ok( !hold( $cp, 'state-field' ) && $cr->ok, 'core.import of state close on hr.contract is a write, not held' ) or diag failmsg($cr);
    is( st( 'hr.contract', $con ), 'close', '... the status-bar state moved by the write' );
    fact( 'hr.contract state', 'import with on_match overwrite wrote state open -> close; no state-field hold' );
    imp( 'hr.contract', ['name'], [ { name => "$tag contract", state => 'open' } ], on_match => 'overwrite' );
    is( st( 'hr.contract', $con ), 'open', '... and back to open' );
    # Odoo gave the closed contract an end date; the renew wizard wants a contract that has none
    fact( 'hr.contract close', 'date_end after the write of state close: ' . ( rd( 'hr.contract', $con, 'date_end' )->{date_end} // 'none' ) );
    rpc( 'hr.contract', 'write', [ [$con], { date_end => $F } ] );

    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'hr.contract' );
    is_deeply( [ sort map { $_->{method} } @{ $d->{actions} } ], ['action_update_overtime'], 'describe lists action_update_overtime for hr.contract' );
    my ( $plan, $res ) = act( 'hr.contract', $con, 'action_update_overtime' );
    like( planline($plan), qr/action_update_overtime; state open; creates: not listed$/, 'action_update_overtime: the plan line says creates: not listed' );
    ok( $res->ok, '... applied' ) or diag failmsg($res);
    my $msg = sr( 'mail.message', [ [ 'model', '=', 'hr.contract' ], [ 'res_id', '=', $con ], [ 'body', 'ilike', 'Overtime updated' ] ], 'id' );
    is( scalar @$msg, 1, '... Odoo posted "Overtime updated" on the contract' );
    fact( 'hr.contract action_update_overtime', says($res) );
    my $e = refused { run_op( 'core.action', model => 'hr.contract', record => $con, method => 'update_state' ) };
    ok( $e && $e->code eq 'unlisted-action', 'update_state (the cron method) is not listed: refused/unlisted-action' );

    # the renew wizard: a new draft contract from the end date; the old one ends the day before
    my ( $wp, $wr ) = go( 'core.wizard', model => 'hr.contract.renew.wizard', for => 'hr.contract', records => $con, method => 'action_renew_contract', values => { contract_id => $con, date_end => '2032-01-01' } );
    ok( $wr->ok, 'core.wizard hr.contract.renew.wizard action_renew_contract applied' ) or diag failmsg($wr);
    my $old = rd( 'hr.contract', $con, 'date_end', 'state' );
    is( $old->{date_end}, '2031-12-31', '... the old contract ends the day before' );
    my @new = @{ sr( 'hr.contract', [ [ 'employee_id', '=', $emp ], [ 'id', '!=', $con ] ], 'id', 'state', 'date_start', 'name' ) };
    is( scalar @new, 1, '... and one new contract exists' );
    made( 'hr.contract', $new[0]{id} ) if @new;
    is( $new[0]{state}, 'draft', '... in draft' ) if @new;
    is( $new[0]{date_start}, '2032-01-01', '... starting on the end date' ) if @new;
    my ($mc) = of_model( madeof($wr), 'hr.contract' );
    ok( $mc && @new && $mc->{id} == $new[0]{id}, '... the result names the contract Odoo made' ) or diag explain madeof($wr);
    madefact( 'hr.contract.renew.wizard action_renew_contract made', $wr );
    fact( 'hr.contract.renew.wizard action_renew_contract', ret($wr)->{says} // join( ' | ', %{ ret($wr) } ) );
    my $rv = revplan($wr);
    ok( hold( $rv, 'irreversible' ), 'the renew wizard has no undo: the revert holds irreversible' );
}

# ---- Public holidays: calendar.public.holiday and the next-year wizard ----------------------------------------------------
{
    my ( $is, $nz ) = map { rpc( 'res.country', 'search', [ [ [ 'code', '=', $_ ] ] ], { limit => 1 } )->[0] } qw(IS NZ);
    my $before = @{ sr( 'calendar.public.holiday', [ [ 'year', 'in', [ 2084, 2087, 2088, 2085 ] ] ], 'id' ) };
    is( $before, 0, 'no public holidays in 2084-2088 before the test' );
    my ( $ip, $ir ) = imp( 'calendar.public.holiday', [ 'year', 'country_id' ],
        [ { year => 2087, country_id => 'IS' }, { year => 2084, country_id => 'NZ' } ], lookup => { country_id => 'code' } );
    ok( $ir->ok, 'core.import made two public-holiday years (key year,country_id)' ) or diag failmsg($ir);
    my %ph = map { $_->{year} => $_->{id} } @{ sr( 'calendar.public.holiday', [ [ 'year', 'in', [ 2084, 2087 ] ] ], 'id', 'year' ) };
    made( 'calendar.public.holiday', $_ ) for values %ph;
    my ( $lp, $lr ) = imp( 'calendar.public.holiday.line', [ 'public_holiday_id', 'date' ],
        [ { public_holiday_id => $ph{2087}, date => '2087-03-02', name => "$tag spring" }, { public_holiday_id => $ph{2087}, date => '2087-06-17', name => "$tag national" },
          { public_holiday_id => $ph{2084}, date => '2084-02-29', name => "$tag leap day" } ],
        lookup => { public_holiday_id => 'id' } );
    ok( $lr->ok, 'core.import made the dated lines (key public_holiday_id,date)' ) or diag failmsg($lr);
    my $p2 = run_op( 'core.import', model => 'calendar.public.holiday.line', key => [ 'public_holiday_id', 'date' ], records => [ { key => 'r0', values => { public_holiday_id => $ph{2087}, date => '2087-03-02', name => "$tag spring" } } ], lookup => { public_holiday_id => 'id' } );
    is_deeply( $p2->buckets, { unchanged => 1 }, '... a second run finds the line again (unchanged)' );
    my $ev = sr( 'calendar.event', [ [ 'name', 'ilike', $tag ] ], 'id', 'name' );
    is( scalar @$ev, 3, '... and Odoo made a calendar event for each line' );

    my $d = $reg->class_for('core.wizard')->describe_model( $ctx, 'calendar.public.holiday' );
    is( $d->{wizards}[0]{model}, 'calendar.public.holiday.next.year', 'describe lists the next-year wizard' );
    my ( $wp, $wr ) = go( 'core.wizard', model => 'calendar.public.holiday.next.year', for => 'calendar.public.holiday', records => $ph{2087}, method => 'create_public_holidays',
        values => { public_holiday_ids => [ [ 6, 0, [ $ph{2087} ] ] ], year => 2088 } );
    ok( $wr->ok, 'create_public_holidays applied' ) or diag failmsg($wr);
    my @new = @{ sr( 'calendar.public.holiday', [ [ 'year', '=', 2088 ] ], 'id', 'country_id' ) };
    is( scalar @new, 1, '... one new year, 2088' );
    made( 'calendar.public.holiday', $new[0]{id} ) if @new;
    is( $new[0]{country_id}[0], $is, '... for the template\'s country' ) if @new;
    my $nl = @new ? sr( 'calendar.public.holiday.line', [ [ 'public_holiday_id', '=', $new[0]{id} ] ], 'date', 'name', 'meeting_id' ) : [];
    is_deeply( [ sort map { $_->{date} } @$nl ], [ '2088-03-02', '2088-06-17' ], '... with the lines moved to 2088' );
    ok( 2 == grep( { $_->{meeting_id} } @$nl ), '... and an event for each' );
    for my $m ( 'calendar.public.holiday', 'calendar.public.holiday.line', 'calendar.event' ) {
        my @c = of_model( madeof($wr), $m );
        diag "  $m made: " . scalar(@c);
    }
    madefact( 'calendar.public.holiday.next.year create_public_holidays made', $wr );
    fact( 'calendar.public.holiday.next.year create_public_holidays', ret($wr)->{says} // '' );
    my $wf = $ctx->behaviour('calendar.public.holiday')->wizard( 'calendar.public.holiday.next.year', 'create_public_holidays' );
    ok( $wf->{creates}, 'the behaviour file lists what the wizard makes' );
    my $bad = apply( run_op( 'core.wizard', model => 'calendar.public.holiday.next.year', for => 'calendar.public.holiday', records => $ph{2084}, method => 'create_public_holidays',
        values => { public_holiday_ids => [ [ 6, 0, [ $ph{2084} ] ] ], year => 2085 } ) );
    is( counts($bad)->{failed}, 1, 'a template with a line on 29 February: Odoo refuses' );
    like( failmsg($bad), qr/29th of February/, '... in its own words' );
    fact( 'create_public_holidays 29 February', failmsg($bad) );
    is( scalar @{ sr( 'calendar.public.holiday', [ [ 'year', '=', 2085 ] ], 'id' ) }, 0, '... and made nothing' );
    my $dup = apply( run_op( 'core.wizard', model => 'calendar.public.holiday.next.year', for => 'calendar.public.holiday', records => $ph{2087}, method => 'create_public_holidays',
        values => { public_holiday_ids => [ [ 6, 0, [ $ph{2087} ] ] ], year => 2088 } ) );
    is( counts($dup)->{failed}, 1, 'the same year again: Odoo refuses' );
    fact( 'create_public_holidays duplicate', failmsg($dup) );
    my $rev = revplan($wr);
    ok( hold( $rev, 'irreversible' ), 'the wizard has no undo: the revert holds irreversible, naming the records Odoo made' );
    fact( 'create_public_holidays revert plan', hold( $rev, 'irreversible' )->{reason} );
}

# ---- Resource booking ----------------------------------------------------------------------------------------------------
{
    my $partner = seed( 'res.partner', { name => "$tag Requester", email => "hx2-1017-req-$tail\@example.invalid" } );
    my $res  = seed( 'resource.resource', { name => "$tag Room", resource_type => 'material' } );
    my $comb = seed( 'resource.booking.combination', { resource_ids => [ [ 6, 0, [$res] ] ] } );
    my $cal  = rpc( 'resource.calendar', 'search', [ [] ], { limit => 1 } )->[0];
    my $type = seed( 'resource.booking.type', { name => "$tag Type", duration => 1.0, slot_duration => 0.5, modifications_deadline => 1.0, combination_assignment => 'sorted',
        resource_calendar_id => $cal, combination_rel_ids => [ [ 0, 0, { combination_id => $comb, sequence => 1 } ] ] } );
    my ( $ip, $ir ) = imp( 'resource.booking', ['name'], [ { name => "$tag booking", type_id => "$tag Type", partner_ids => "$tag Requester" } ],
        lookup => { type_id => 'name', partner_ids => 'name' } );
    ok( $ir->ok && $ip->buckets->{create}, 'core.import made a booking (key name, the type and the attendee by name)' ) or diag failmsg($ir) . $json->encode( $ip->buckets );
    my ($bk) = map { $_->{id} } @{ sr( 'resource.booking', [ [ 'name', '=', "$tag booking" ] ], 'id' ) };
    made( 'resource.booking', $bk );
    is( st( 'resource.booking', $bk ), 'pending', 'a booking with no start is pending' );
    my $sp = run_op( 'core.import', model => 'resource.booking', key => ['name'], records => [ { key => 'r', values => { name => "$tag booking", state => 'confirmed' } } ], on_match => 'overwrite' );
    ok( hold( $sp, 'state-field' ), 'core.import of state on resource.booking is held state-field' ) or diag explain $sp->buckets;
    like( hold( $sp, 'state-field' )->{reason}, qr/core\.action/, '... and names core.action' );

    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'resource.booking' );
    is_deeply( [ sort map { $_->{method} } @{ $d->{actions} } ], [qw(action_cancel action_confirm action_schedule action_unschedule)], 'describe lists the four methods' );
    my ( undef, $sc ) = act( 'resource.booking', $bk, 'action_schedule' );
    like( says($sc), qr/Odoo answered with a window: calendar\.event/, 'action_schedule answers with the calendar window' );
    is( st( 'resource.booking', $bk ), 'pending', '... and changes nothing' );
    fact( 'resource.booking action_schedule', says($sc) );

    # the booking is scheduled by writing its start (the meeting is Odoo's)
    rpc( 'resource.booking', 'write', [ [$bk], { start => '2031-03-04 15:00:00' } ] );
    my $b1 = rd( 'resource.booking', $bk, 'state', 'meeting_id', 'combination_id', 'stop' );
    is( $b1->{state}, 'scheduled', 'writing start: Odoo made the meeting, the booking is scheduled' ) or diag explain $b1;
    my ( $cp, $cr ) = act( 'resource.booking', $bk, 'action_confirm' );
    like( planline($cp), qr/action_confirm; state scheduled; creates: not listed$/, 'action_confirm: the plan shows state scheduled' );
    ok( $cr->ok, '... applied' ) or diag failmsg($cr);
    is( st( 'resource.booking', $bk ), 'confirmed', '... the booking reads confirmed' );
    like( says($cr), qr/state scheduled -> confirmed/, '... and says so' );
    fact( 'resource.booking action_confirm', says($cr) );
    my ( $up, $ur ) = act( 'resource.booking', $bk, 'action_unschedule' );
    ok( $ur->ok, 'action_unschedule applied' ) or diag failmsg($ur);
    my $b2 = rd( 'resource.booking', $bk, 'state', 'meeting_id', 'active' );
    is( $b2->{state}, 'pending', '... the booking is pending again' );
    ok( !$b2->{meeting_id}, '... with no meeting' );
    fact( 'resource.booking action_unschedule', says($ur) );
    my $rv = revplan($ur);
    ok( hold( $rv, 'irreversible' ), 'action_unschedule has no undo: the revert holds irreversible' );
    rpc( 'resource.booking', 'write', [ [$bk], { start => '2031-03-04 15:00:00' } ] );
    is( st( 'resource.booking', $bk ), 'scheduled', 'scheduled again by writing start' );
    my ( undef, $cx ) = act( 'resource.booking', $bk, 'action_cancel' );
    ok( $cx->ok, 'action_cancel applied' ) or diag failmsg($cx);
    my $b3 = rd( 'resource.booking', $bk, 'state', 'active', 'meeting_id' );
    is( $b3->{state}, 'canceled', '... canceled' );
    ok( !$b3->{active}, '... and archived' );
    fact( 'resource.booking action_cancel', says($cx) );
    my $un = apply( run_op( 'core.unarchive', model => 'resource.booking', record => $bk ) ) if eval { $reg->class_for('core.unarchive') };
    ok( !$un || $un->ok, 'core.unarchive brings the booking back' ) or diag failmsg($un);
    is( st( 'resource.booking', $bk ), 'pending', '... as a pending booking (the meeting is gone)' ) if $un;
}

# ---- core.configure: two HR settings, read first and put back --------------------------------------------------------------
my $setdir = tempdir( 'settings-XXXX', DIR => $runs );
# what the server holds, read where the setting is kept (not through the settings record core.configure compares with)
sub setting_now ($name) {
    return rd( 'res.company', 1, 'timesheet_sheets_autodraft' )->{timesheet_sheets_autodraft} ? 1 : 0 if $name eq 'timesheet_sheets_autodraft';
    my $r = sr( 'ir.config_parameter', [ [ 'key', '=', 'hr.hr_employee_self_edit' ] ], 'value' );
    return @$r && $r->[0]{value} && $r->[0]{value} ne 'False' ? 1 : 0 if $name eq 'hr_employee_self_edit';
    die "no reader for the setting $name";
}
sub setcfg (%kv) {
    for my $k ( keys %kv ) { $settings_was{$k} //= setting_now($k) }
    my $file = "$setdir/settings-" . ++$main::cfgn . '.yaml';
    open my $fh, '>', $file or die "$file: $!";
    print $fh "company:\n  company: 1\nsettings:\n", map { "  $_: " . ( $kv{$_} ? 'true' : 'false' ) . "\n" } sort keys %kv;
    close $fh;
    return go( 'core.configure', file => $file );
}
$restore_settings = sub { local $@; if (%settings_was) { my @r = eval { setcfg( %settings_was ) }; diag "restore: $@" if $@; diag 'restore failed: ' . failmsg( $r[1] ) if !$@ && !$r[1]->ok; } %settings_was = () };
sub param_now ($key) { my $r = sr( 'ir.config_parameter', [ [ 'key', '=', $key ] ], 'value' ); return @$r ? $r->[0]{value} : undef }

# ---- Timesheet timers: project.task and account.analytic.line --------------------------------------------------------------
{
    my $proj = seed( 'project.project', { name => "$tag Project", allow_timesheets => $T } );
    my $task = seed( 'project.task', { name => "$tag Task", project_id => $proj } );
    my $da = $reg->class_for('core.action')->describe_model( $ctx, 'project.task' );
    is_deeply( [ sort map { $_->{method} } @{ $da->{actions} } ], [qw(button_end_work button_start_work)], 'describe lists the two timer methods of project.task' );
    my ( undef, $sw ) = act( 'project.task', $task, 'button_start_work' );
    like( says($sw), qr/Odoo answered with a window: hr\.timesheet\.switch \(form\); it is a wizard: use core\.wizard/, 'button_start_work answers with the timer wizard window' );
    fact( 'project.task button_start_work', says($sw) );

    # a timer is started by the wizard. The acting user's employee has two placeholder timers on oomhr18 already, so
    # Odoo's search for "the" running timer refuses; running_timer_id given as false skips the search
    my $others = scalar @{ sr( 'account.analytic.line', [ [ 'date_time', '!=', $F ], [ 'unit_amount', '=', 0 ], [ 'employee_id', '=', $acting ], [ 'project_id', '!=', $F ] ], 'id' ) };
    my $vals = { name => "$tag timer", project_id => $proj, task_id => $task, date_time => '2031-03-04 15:00:00' };
    if ( $others > 1 ) {
        my $bad = apply( run_op( 'core.wizard', model => 'hr.timesheet.switch', for => 'project.task', records => $task, method => 'action_switch', values => $vals ) );
        is( counts($bad)->{failed}, 1, "the wizard with $others running timers already on the employee: Odoo refuses" );
        like( failmsg($bad), qr/running timers found\. Cannot know which one to stop/, '... in its own words' );
        fact( 'hr.timesheet.switch with several running timers', failmsg($bad) );
    }
    # with no line to copy, hr_timesheet_time_control_begin_end (installed on oomhr18) breaks the wizard's own default_get
    if ( installed('hr_timesheet_time_control_begin_end') ) {
        my $nolines = apply( run_op( 'core.wizard', model => 'hr.timesheet.switch', for => 'project.task', records => $task, method => 'action_switch', values => { %$vals, running_timer_id => $F } ) );
        is( counts($nolines)->{failed}, 1, 'the wizard with no line to copy: Odoo refuses' );
        like( failmsg($nolines), qr/unsupported operand type\(s\) for \+: 'dict_keys' and 'list'/, '... in its own words' );
        fact( 'hr.timesheet.switch with no line to copy', failmsg($nolines) );
        is( scalar @{ sr( 'account.analytic.line', [ [ 'task_id', '=', $task ] ], 'id' ) }, 0, '... and made no line' );
    }
    # a stopped line on the task is the one to copy; the copy is the running timer
    my $l0 = seed( 'account.analytic.line', { name => "$tag first", project_id => $proj, task_id => $task, employee_id => $acting, date => '2031-03-03', unit_amount => 1 } );
    fact( 'timer ids', "project $proj, task $task, line to copy $l0" );
    my ( $wp, $wr ) = go( 'core.wizard', model => 'hr.timesheet.switch', for => 'project.task', records => $task, method => 'action_switch', values => { %$vals, analytic_line_id => $l0, running_timer_id => $F } );
    ok( $wr->ok, 'core.wizard hr.timesheet.switch action_switch applied (a line to copy, running_timer_id false)' ) or diag failmsg($wr);
    my @l1 = @{ sr( 'account.analytic.line', [ [ 'task_id', '=', $task ], [ 'id', '!=', $l0 ] ], 'id', 'unit_amount', 'date_time', 'employee_id', 'name' ) };
    is( scalar @l1, 1, '... one new timer line on the task' );
    made( 'account.analytic.line', $_->{id} ) for @l1;
    is( $l1[0]{unit_amount} + 0, 0, '... running (no hours)' ) if @l1;
    is( $l1[0]{employee_id}[0], $acting, '... the acting user\'s employee\'s' ) if @l1;
    my ($ml) = of_model( madeof($wr), 'account.analytic.line' );
    ok( $ml && @l1 && $ml->{id} == $l1[0]{id}, '... the result names the line Odoo made' ) or diag explain madeof($wr);
    madefact( 'hr.timesheet.switch action_switch made', $wr );
    fact( 'hr.timesheet.switch action_switch', says($wr) );
    is( st( 'project.task', $task, 'show_time_control' ), 'stop', '... the task offers stop' );
    ok( hold( revplan($wr), 'irreversible' ), 'the wizard has no undo: the revert holds irreversible' );
    fact( 'hr.timesheet.switch revert plan', hold( revplan($wr), 'irreversible' )->{reason} );

    my ( $ep, $er ) = act( 'project.task', $task, 'button_end_work', context => { stop_dt => '2031-03-04 17:00:00' } );
    ok( $er->ok, 'project.task button_end_work applied (stop_dt 17:00)' ) or diag failmsg($er);
    my $line1 = rd( 'account.analytic.line', $l1[0]{id}, 'unit_amount', 'date_time' );
    is( $line1->{unit_amount} + 0, 2, '... the line has 2 hours' );
    fact( 'project.task button_end_work', says($er) );
    my $again = apply( run_op( 'core.action', model => 'project.task', record => $task, method => 'button_end_work' ) );
    is( counts($again)->{failed}, 1, 'button_end_work with no timer running: Odoo refuses' );
    like( failmsg($again), qr/No running timer found in/, '... in its own words' );
    fact( 'project.task button_end_work, none running', failmsg($again) );

    # project.project has the same two buttons (the mixin), and the same wizard
    my $dp = $reg->class_for('core.action')->describe_model( $ctx, 'project.project' );
    is_deeply( [ sort map { $_->{method} } @{ $dp->{actions} } ], [qw(button_end_work button_start_work)], 'describe lists the two timer methods of project.project' );
    my $pe = refused { run_op( 'core.action', model => 'project.project', record => $proj, method => 'button_resume_work' ) };
    ok( $pe && $pe->code eq 'unlisted-action', 'button_resume_work is the line\'s, not the project\'s: refused/unlisted-action' );
    my ( undef, $ps ) = act( 'project.project', $proj, 'button_start_work' );
    like( says($ps), qr/Odoo answered with a window: hr\.timesheet\.switch \(form\); it is a wizard: use core\.wizard/, 'project.project button_start_work answers with the timer wizard window' );
    fact( 'project.project button_start_work', says($ps) );
    is( ret($ps)->{window}{context}{default_task_id}, $F, '... the window\'s context asks for no task' ) if ref ret($ps)->{window} eq 'HASH' && ref ret($ps)->{window}{context} eq 'HASH';
    my $pl = seed( 'account.analytic.line', { name => "$tag project first", project_id => $proj, employee_id => $acting, date => '2031-03-05', unit_amount => 1 } );
    my ( undef, $pw ) = go( 'core.wizard', model => 'hr.timesheet.switch', for => 'project.project', records => $proj, method => 'action_switch',
        values => { name => "$tag project timer", project_id => $proj, analytic_line_id => $pl, date_time => '2031-03-05 09:00:00', running_timer_id => $F } );
    ok( $pw->ok, 'core.wizard hr.timesheet.switch for project.project applied (a line of the project to copy)' ) or diag failmsg($pw);
    my @pl1 = @{ sr( 'account.analytic.line', [ [ 'project_id', '=', $proj ], [ 'task_id', '=', $F ], [ 'id', '!=', $pl ] ], 'id', 'unit_amount', 'task_id' ) };
    is( scalar @pl1, 1, '... one new timer line on the project, with no task' );
    made( 'account.analytic.line', $_->{id} ) for @pl1;
    my ($pm) = of_model( madeof($pw), 'account.analytic.line' );
    ok( $pm && @pl1 && $pm->{id} == $pl1[0]{id}, '... the result names the line Odoo made' ) or diag explain madeof($pw);
    fact( 'project.project hr.timesheet.switch action_switch', says($pw) );
    madefact( 'project.project hr.timesheet.switch made', $pw );
    is( st( 'project.project', $proj, 'show_time_control' ), 'stop', '... the project offers stop' );
    my ( undef, $pend ) = act( 'project.project', $proj, 'button_end_work', context => { stop_dt => '2031-03-05 11:30:00' } );
    ok( $pend->ok, 'project.project button_end_work applied (stop_dt 11:30)' ) or diag failmsg($pend);
    is( st( 'account.analytic.line', $pl1[0]{id}, 'unit_amount' ) + 0, 2.5, '... the line has 2.5 hours' ) if @pl1;
    fact( 'project.project button_end_work', says($pend) );
    my $pagain = apply( run_op( 'core.action', model => 'project.project', record => $proj, method => 'button_end_work' ) );
    is( counts($pagain)->{failed}, 1, 'project.project button_end_work with none running: Odoo refuses' );
    like( failmsg($pagain), qr/No running timer found in/, '... in its own words' );
    fact( 'project.project button_end_work, none running', failmsg($pagain) );

    my $dl = $reg->class_for('core.action')->describe_model( $ctx, 'account.analytic.line' );
    is_deeply( [ sort map { $_->{method} } @{ $dl->{actions} } ], [qw(action_autodraft_timesheet_sheets button_end_work button_resume_work)], 'describe lists the three methods of account.analytic.line' );
    my $stopped = apply( run_op( 'core.action', model => 'account.analytic.line', record => $l1[0]{id}, method => 'button_end_work' ) );
    is( counts($stopped)->{failed}, 1, 'account.analytic.line button_end_work on a stopped line: Odoo refuses' );
    like( failmsg($stopped), qr/Cannot stop timer \d+ because it is not running/, '... in its own words' );
    fact( 'account.analytic.line button_end_work, stopped', failmsg($stopped) );
    my ( undef, $rs ) = act( 'account.analytic.line', $l1[0]{id}, 'button_resume_work' );
    like( says($rs), qr/window: hr\.timesheet\.switch \(form\); it is a wizard: use core\.wizard/, 'button_resume_work answers with the timer wizard window' );
    my ( undef, $w2 ) = go( 'core.wizard', model => 'hr.timesheet.switch', for => 'account.analytic.line', records => $l1[0]{id}, method => 'action_switch',
        values => { analytic_line_id => $l1[0]{id}, name => "$tag timer again", date_time => '2031-03-04 18:00:00', running_timer_id => $F } );
    ok( $w2->ok, 'the wizard run for the stopped line starts a copy' ) or diag failmsg($w2);
    my @l2 = grep { $_->{id} != $l1[0]{id} && $_->{id} != $l0 } @{ sr( 'account.analytic.line', [ [ 'task_id', '=', $task ] ], 'id', 'unit_amount', 'name' ) };
    is( scalar @l2, 1, '... one new line' );
    made( 'account.analytic.line', $l2[0]{id} ) if @l2;
    my ($m2) = of_model( madeof($w2), 'account.analytic.line' );
    ok( $m2 && @l2 && $m2->{id} == $l2[0]{id}, '... named in the result' ) or diag explain madeof($w2);
    my ( undef, $e2 ) = act( 'account.analytic.line', $l2[0]{id}, 'button_end_work', context => { stop_dt => '2031-03-04 19:30:00' } );
    ok( $e2->ok, 'account.analytic.line button_end_work applied' ) or diag failmsg($e2);
    is( st( 'account.analytic.line', $l2[0]{id}, 'unit_amount' ) + 0, 1.5, '... 1.5 hours' );
    fact( 'account.analytic.line button_end_work', says($e2) );
    fact( 'account.analytic.line wizard resume made', join( '; ', Odoo::Ops::PlanPrint::made_lines( madeof($w2) ) ) );
}

# ---- Timesheet autodraft: account.analytic.line action_autodraft_timesheet_sheets ---------------------------------------------
{
    my $proj = seed( 'project.project', { name => "$tag Autodraft Project", allow_timesheets => $T } );
    my @ln = map { seed( 'account.analytic.line', { name => "$tag line $_", project_id => $proj, employee_id => $emp, date => $_, unit_amount => 1 } ) } ( '2031-04-08', '2031-04-09' );
    is( scalar( grep { rd( 'account.analytic.line', $_, 'sheet_id' )->{sheet_id} } @ln ), 0, 'two timesheet lines on no sheet' );
    my ( $cp0, $cr0 ) = act( 'account.analytic.line', \@ln, 'action_autodraft_timesheet_sheets' ) if 0;
    # with the company setting off Odoo makes no sheet
    is( setting_now('timesheet_sheets_autodraft'), 0, 'the company setting timesheet_sheets_autodraft is off to begin with' );
    my ( $p0, $r0 ) = go( 'core.action', model => 'account.analytic.line', records => join( ',', @ln ), method => 'action_autodraft_timesheet_sheets' );
    ok( $r0->ok, 'action_autodraft_timesheet_sheets with the setting off applied' ) or diag failmsg($r0);
    is( scalar( grep { rd( 'account.analytic.line', $_, 'sheet_id' )->{sheet_id} } @ln ), 0, '... and made no sheet' );
    is( scalar @{ sr( 'hr_timesheet.sheet', [ [ 'employee_id', '=', $emp ] ], 'id' ) }, 0, '... none for the employee' );

    # the setting through core.configure: plan, apply, read back; put back below
    my $cp = do { my $f = "$setdir/plan-only.yaml"; open my $fh, '>', $f or die; print $fh "company:\n  company: 1\nsettings:\n  timesheet_sheets_autodraft: true\n"; close $fh; run_op( 'core.configure', file => $f ) };
    is_deeply( $cp->buckets, { settings => 1 }, 'core.configure plans one settings change' );
    my ( undef, $on ) = setcfg( timesheet_sheets_autodraft => 1 );
    ok( $on->ok, 'core.configure applied timesheet_sheets_autodraft: true' ) or diag failmsg($on);
    is( rd( 'res.company', 1, 'timesheet_sheets_autodraft' )->{timesheet_sheets_autodraft} ? 1 : 0, 1, '... the company reads it on' );
    # a field related to the company is left out of default_get: the plan reads it from the company all the same
    my $offf = "$setdir/off.yaml";
    { open my $fh, '>', $offf or die; print $fh "company:\n  company: 1\nsettings:\n  timesheet_sheets_autodraft: false\n"; close $fh }
    is_deeply( run_op( 'core.configure', file => $offf )->buckets, { settings => 1 }, 'core.configure plans the change to off while the company has it on (not unchanged)' );
    my $onf = "$setdir/on.yaml";
    { open my $fh, '>', $onf or die; print $fh "company:\n  company: 1\nsettings:\n  timesheet_sheets_autodraft: true\n"; close $fh }
    is_deeply( run_op( 'core.configure', file => $onf )->buckets, { unchanged => 1 }, '... and the change to on is unchanged' );
    my ( $p1, $r1 ) = go( 'core.action', model => 'account.analytic.line', records => join( ',', @ln ), method => 'action_autodraft_timesheet_sheets' );
    like( planline($p1), qr/creates: hr_timesheet\.sheet$/, 'the plan line says which model is looked in' );
    ok( $r1->ok, 'action_autodraft_timesheet_sheets with the setting on applied' ) or diag failmsg($r1);
    my @sh = @{ sr( 'hr_timesheet.sheet', [ [ 'employee_id', '=', $emp ] ], 'id', 'state', 'date_start', 'date_end' ) };
    is( scalar @sh, 1, '... one sheet for the employee' );
    made( 'hr_timesheet.sheet', $_->{id} ) for @sh;
    is( $sh[0]{state}, 'draft', '... in draft' ) if @sh;
    is( scalar( grep { rd( 'account.analytic.line', $_, 'sheet_id' )->{sheet_id} } @ln ), 2, '... both lines are on it' );
    my ($ms) = of_model( madeof($r1), 'hr_timesheet.sheet' );
    ok( $ms && @sh && $ms->{id} == $sh[0]{id}, '... the result names the sheet Odoo made' ) or diag explain madeof($r1);
    madefact( 'account.analytic.line action_autodraft_timesheet_sheets made', $r1 );
    fact( 'account.analytic.line action_autodraft_timesheet_sheets says', join( ' || ', map { $_->{returned}{says} } @{ $r1->to_hash->{custom} } ) );
    fact( 'sheet period', "$sh[0]{date_start} .. $sh[0]{date_end}" ) if @sh;
    ok( hold( revplan($r1), 'irreversible' ), 'the revert holds irreversible: no undo, and the sheet is named' );
    fact( 'autodraft revert plan', hold( revplan($r1), 'irreversible' )->{reason} );
    # a second run: the lines are on a sheet now, so there is nothing to make
    my ( undef, $r2 ) = go( 'core.action', model => 'account.analytic.line', records => join( ',', @ln ), method => 'action_autodraft_timesheet_sheets' );
    is( scalar @{ madeof($r2) }, 0, 'a second call makes nothing' );
    # core.configure back
    $restore_settings->();
    is( rd( 'res.company', 1, 'timesheet_sheets_autodraft' )->{timesheet_sheets_autodraft} ? 1 : 0, 0, 'the setting is back off' );
    fact( 'timesheet_sheets_autodraft settings plan', join( '; ', map { $_->{reason} } @{ $cp->changes } ) );

    # the cron-only part: autodraft by the company setting runs from the create of a line, with no method of its own
    my $d = $reg->class_for('core.action')->describe_model( $ctx, 'hr_timesheet.sheet' );
    ok( !( grep { $_->{method} =~ /autodraft/ } @{ $d->{actions} } ), 'hr_timesheet.sheet lists no autodraft method: the sheet is made from the lines' );
}

# ---- HR settings through core.configure ----------------------------------------------------------------------------------
{
    my $was = param_now('hr.hr_employee_self_edit');
    my $wasv = setting_now('hr_employee_self_edit');
    my $want = $wasv ? 0 : 1;
    my ( $p, $r ) = setcfg( hr_employee_self_edit => $want );
    ok( $r->ok, "core.configure applied hr_employee_self_edit: $want" ) or diag failmsg($r);
    is( setting_now('hr_employee_self_edit'), $want, '... the setting reads it back' );
    fact( 'core.configure hr_employee_self_edit', "parameter hr.hr_employee_self_edit was " . ( $was // 'absent' ) . ", now " . ( param_now('hr.hr_employee_self_edit') // 'absent' ) );
    my $unchanged = run_op( 'core.configure', file => "$setdir/settings-" . $main::cfgn . '.yaml' );
    is_deeply( $unchanged->buckets, { unchanged => 1 }, '... a second plan of the same file is unchanged' );
    $restore_settings->();
    is( setting_now('hr_employee_self_edit'), $wasv, '... and set back to what it was' );
}

# ---- Attendance ----------------------------------------------------------------------------------------------------------
{
    my ( $ip, $ir ) = imp( 'hr.attendance', [ 'employee_id', 'check_in' ], [ { employee_id => "$tag Employee", check_in => '2031-03-05 08:00:00', check_out => '2031-03-05 18:00:00' } ], lookup => { employee_id => 'name' } );
    ok( $ir->ok && $ip->buckets->{create}, 'core.import made an attendance (key employee_id,check_in)' ) or diag failmsg($ir) . $json->encode( $ip->buckets );
    my ($at) = map { $_->{id} } @{ sr( 'hr.attendance', [ [ 'employee_id', '=', $emp ] ], 'id' ) };
    made( 'hr.attendance', $at );
    my $s0 = st( 'hr.attendance', $at, 'overtime_status' );
    my ( $rp, $rr ) = act( 'hr.attendance', $at, 'action_refuse_overtime' );
    ok( $rr->ok, 'action_refuse_overtime applied' ) or diag failmsg($rr);
    is( st( 'hr.attendance', $at, 'overtime_status' ), 'refused', '... overtime_status refused' );
    my ( undef, $ap ) = revert($rr);
    is( st( 'hr.attendance', $at, 'overtime_status' ), 'approved', 'the revert ran action_approve_overtime: approved' );
    fact( 'hr.attendance overtime', "was " . ( $s0 // 'none' ) . "; " . says($rr) );

    # check in and check out by a badge: register_attendance(card_code) of the OCA module hr_attendance_rfid is an
    # @api.model method, so it is listed on: model and core.action calls it with the card code and no ids
    if ( installed('hr_attendance_rfid') ) {
        my $emp4 = seed( 'hr.employee', { name => "$tag4 Badge Employee" } );
        push @partners, $_->[0] for grep { ref } rd( 'hr.employee', $emp4, 'work_contact_id' )->{work_contact_id};
        my $code = "$stamp4-$tail";
        rpc( 'hr.employee', 'write', [ [$emp4], { rfid_card_code => $code } ] );
        my $viaids = eval { rpc( 'hr.employee', 'register_attendance', [ [$emp4], $code ] ) };
        fact( 'hr.employee register_attendance called with the ids first', $@ ? "$@" : $json->encode($viaids) );
        my $open = sub { scalar @{ sr( 'hr.attendance', [ [ 'employee_id', '=', $emp4 ], [ 'check_out', '=', $F ] ], 'id' ) } };
        is( $open->(), 0, 'no open attendance before the badge call' );

        my $e = refused { run_op( 'core.action', model => 'hr.employee', record => $emp4, method => 'register_attendance', args => [$code] ) };
        ok( $e && $e->kind eq 'usage' && $e->message =~ /takes no records/, 'register_attendance with a record: refused/usage, it takes no records' ) or diag "$e";
        $e = refused { run_op( 'core.action', model => 'hr.employee', method => 'register_attendance' ) };
        ok( $e && $e->kind eq 'usage' && $e->message =~ /takes 1 argument \(card_code: str\), got 0/, 'without the card code: usage, naming the parameter' ) or diag "$e";
        $e = refused { run_op( 'core.action', model => 'hr.employee', method => 'register_attendance', args => [12345] ) };
        ok( $e && $e->kind eq 'usage' && $e->message =~ /argument 1 \(card_code\) must be str, got int/, 'a number for the card code: usage' ) or diag "$e";

        my ( $ip, $in ) = act_model( 'hr.employee', 'register_attendance', args => [$code] );
        like( planline($ip), qr/^hr\.employee: register_attendance\(card_code="\Q$code\E"\); no records; creates: hr\.attendance$/, 'the plan line shows the model, the method and the card code' );
        ok( $in->ok, 'core.action register_attendance applied' ) or diag failmsg($in);
        is( ret($in)->{value}{action}, 'check_in', '... Odoo answered check_in' );
        is( $open->(), 1, '... the employee has an open attendance' );
        my @in_made = of_model( madeof($in), 'hr.attendance' );
        is( scalar @in_made, 1, '... the result names the attendance Odoo made' ) or diag explain madeof($in);
        made( 'hr.attendance', $_->{id} ) for @in_made;
        unlike( says($in), qr/nothing read back/, '... the made line is the read-back' );
        madefact( 'hr.employee register_attendance (in) made', $in );

        my ( undef, $out ) = act_model( 'hr.employee', 'register_attendance', args => [$code] );
        ok( $out->ok, 'the same call again applied' ) or diag failmsg($out);
        is( ret($out)->{value}{action}, 'check_out', '... Odoo answered check_out' );
        is( $open->(), 0, '... the attendance is closed' );
        is( scalar( of_model( madeof($out), 'hr.attendance' ) ), 0, '... and no attendance was made' );
        like( says($out), qr/no record made in hr\.attendance by this login while it ran/, '... the line says so' );
        my $att = sr( 'hr.attendance', [ [ 'employee_id', '=', $emp4 ] ], 'id', 'check_in', 'check_out' );
        is( scalar @$att, 1, 'one attendance for the employee, in and out' );
        fact( 'hr.employee register_attendance', 'in: ' . says($in) . ' | out: ' . says($out) );

        my ( undef, $bad ) = act_model( 'hr.employee', 'register_attendance', args => ["$code-unknown"] );
        ok( $bad->ok && !ret($bad)->{value}{logged}, 'a card no employee holds is answered by Odoo with logged false, not refused' );
        fact( 'hr.employee register_attendance unknown card', ret($bad)->{value}{error_message} // '' );

        my $rv = revplan($in);
        my $hold = hold( $rv, 'irreversible' );
        ok( $hold && $hold->{reason} =~ /register_attendance is a model-level method with no undo/ && $hold->{reason} =~ /Odoo made hr\.attendance $in_made[0]{id} /,
            'the revert holds irreversible and names the attendance' ) or diag explain $rv->changes;
        fact( 'hr.employee register_attendance revert plan', $hold ? $hold->{reason} : 'no hold' );
    }
    my $e = refused { run_op( 'core.action', model => 'hr.employee', record => $emp, method => '_attendance_action_change' ) };
    ok( $e && $e->code eq 'unlisted-action' && $e->message =~ /private/, '_attendance_action_change is private: refused' );
}

# ---- Functions not yet tried: resume lines -------------------------------------------------------------------------------
{
    my $rows = [ { employee_id => "$tag Employee", name => "$tag Analyst", date_start => '2020-01-06', date_end => '2022-06-30', line_type_id => 'Experience', description => 'Stamped by the coverage test' } ];
    my ( $p, $r ) = imp( 'hr.resume.line', [ 'employee_id', 'name' ], $rows, lookup => { employee_id => 'name', line_type_id => 'name' } );
    ok( $r->ok && $p->buckets->{create}, 'core.import made a resume line (key employee_id,name)' ) or diag failmsg($r) . $json->encode( $p->buckets );
    my @l = @{ sr( 'hr.resume.line', [ [ 'employee_id', '=', $emp ], [ 'name', '=', "$tag Analyst" ] ], 'id', 'date_start', 'date_end', 'line_type_id', 'display_type' ) };
    is( scalar @l, 1, '... one line on the employee' );
    made( 'hr.resume.line', $l[0]{id} ) if @l;
    is( $l[0]{line_type_id}[1], 'Experience', '... of the type Experience' ) if @l;
    fact( 'hr.resume.line created', $l[0]{id} );
    is( run_op( 'core.import', model => 'hr.resume.line', key => [ 'employee_id', 'name' ], records => [ { key => 'r0', values => $rows->[0] } ], lookup => { employee_id => 'name', line_type_id => 'name' } )->buckets->{unchanged}, 1, '... a second run is unchanged' );
    fact( 'hr.resume.line import', $json->encode($rows->[0]) . ' -> ' . $json->encode( $l[0] // {} ) );
    my ( $rp, $rr ) = revert($r);
    ok( $rr->ok && gone( 'hr.resume.line', $l[0]{id} ), 'the revert of the import removes the line' ) or diag failmsg($rr);
}

# ---- shift planning: no name field, so the test finds its plan by the key the import used (year 2088, week 17) -------------------
{
    # generate_shifts reads the acting user's tz (hr_shift: pytz.timezone(template.tz or user.tz)), and Odoo answers
    # "Odoo Server Error: False" when the login has none; the planning is made and written under hr_shift.group_shift_manager
    my $mgr   = run_op( 'core.has_groups', groups => 'hr_shift.group_shift_manager' )->{groups}{'hr_shift.group_shift_manager'};
    my $my_tz = rpc( 'res.users', 'read', [ [ $ctx->client->uid ], ['tz'] ] )->[0]{tz};
    my $why = !$mgr ? 'the login is not in the group hr_shift.group_shift_manager' : !$my_tz ? 'the login has no timezone (res.users tz), which generate_shifts reads' : '';
    if ($why) {
        diag "shift planning not run: $why; it is proved by LIVE_AS_ADMIN=1";
    }
    else {
        my $had = scalar @{ sr( 'hr.shift.planning', [ [ 'year', '=', 2088 ], [ 'week_number', '=', 17 ] ], 'id' ) };
        is( $had, 0, 'no shift planning for 2088 week 17 before the test' );
        my $mark = scalar @{ sr( 'hr.employee', [ [ 'shift_planning', '=', $T ] ], 'id' ) };
        rpc( 'hr.employee', 'write', [ [$emp], { shift_planning => $T } ] );
        my ( $p, $r ) = imp( 'hr.shift.planning', [ 'year', 'week_number' ], [ { year => 2088, week_number => 17 } ] );
        ok( $r->ok && $p->buckets->{create}, 'core.import made a shift planning (key year,week_number: no name field)' ) or diag failmsg($r) . $json->encode( $p->buckets );
        my ($pl) = @{ sr( 'hr.shift.planning', [ [ 'year', '=', 2088 ], [ 'week_number', '=', 17 ] ], 'id', 'state', 'start_date', 'end_date' ) };
        made( 'hr.shift.planning', $pl->{id} );
        is( $pl->{state}, 'new', '... in state new' );
        is( run_op( 'core.import', model => 'hr.shift.planning', key => [ 'year', 'week_number' ], records => [ { key => 'r', values => { year => 2088, week_number => 17 } } ] )->buckets->{unchanged}, 1, '... a second run is unchanged' );
        fact( 'hr.shift.planning created', $pl->{id} );
        fact( 'hr.shift.planning', "start_date $pl->{start_date}, end_date $pl->{end_date}; employees flagged for shift planning: " . ( $mark + 1 ) );
        my ( $gp, $gr ) = act( 'hr.shift.planning', $pl->{id}, 'generate_shifts' );
        ok( $gr->ok, 'generate_shifts applied' ) or diag failmsg($gr);
        my @sh = @{ sr( 'hr.shift.planning.shift', [ [ 'planning_id', '=', $pl->{id} ] ], 'id', 'employee_id' ) };
        is( scalar @sh, $mark + 1, '... a shift for each flagged employee' ) or diag explain \@sh;
        ok( ( grep { $_->{employee_id} && $_->{employee_id}[0] == $emp } @sh ), '... one of them is the test employee\'s' );
        is( st( 'hr.shift.planning', $pl->{id} ), 'assignment', '... the planning reads assignment' );
        my @ms = of_model( madeof($gr), 'hr.shift.planning.shift' );
        is( scalar @ms, scalar @sh, '... the result names the shifts Odoo made' ) or diag explain madeof($gr);
        fact( 'hr.shift.planning generate_shifts changes', scalar @{ $gr->to_hash->{custom} } );
        fact( 'hr.shift.planning generate_shifts', says($gr) . '; ' . join( '; ', Odoo::Ops::PlanPrint::made_lines( madeof($gr) ) ) );
        ok( hold( revplan($gr), 'irreversible' ), 'generate_shifts has no undo: the revert holds irreversible' );
        my ( undef, $rg ) = act( 'hr.shift.planning', $pl->{id}, 'regenerate_shifts' );
        ok( $rg->ok, 'regenerate_shifts applied' ) or diag failmsg($rg);
        is( scalar @{ sr( 'hr.shift.planning.shift', [ [ 'planning_id', '=', $pl->{id} ] ], 'id' ) }, $mark + 1, '... the planning still holds one shift per employee' );
        rpc( 'hr.employee', 'write', [ [$emp], { shift_planning => $F } ] );
    }
}

# ---- recruitment skills and survey -----------------------------------------------------------------------------------------
{
    # the instance holds no demo skills: a skill type, a skill and a level are made under the stamp
    my $stype  = seed( 'hr.skill.type', { name => "$tag skill type" } );
    my $skill  = seed( 'hr.skill', { name => "$tag skill", skill_type_id => $stype } );
    my $level  = seed( 'hr.skill.level', { name => "$tag level", skill_type_id => $stype, level_progress => 50 } );
    my ( $cp, $cr ) = imp( 'hr.candidate', ['partner_name'], [ { partner_name => "$tag Candidate", email_from => "hx2-1017-cand-$tail\@example.invalid" } ] );
    ok( $cr->ok && $cp->buckets->{create}, 'core.import made a candidate' ) or diag failmsg($cr);
    my ($cand) = map { $_->{id} } @{ sr( 'hr.candidate', [ [ 'partner_name', '=', "$tag Candidate" ] ], 'id', 'partner_id' ) };
    made( 'hr.candidate', $cand );
    push @partners, $_->{partner_id}[0] for grep { $_->{partner_id} } @{ sr( 'hr.candidate', [ [ 'id', '=', $cand ] ], 'partner_id' ) };
    my $srows = [ { candidate_id => "$tag Candidate", skill_id => $skill, skill_level_id => $level, skill_type_id => $stype } ];
    my ( $sp, $sr ) = imp( 'hr.candidate.skill', [ 'candidate_id', 'skill_id' ], $srows, lookup => { candidate_id => 'partner_name', skill_id => 'id', skill_level_id => 'id', skill_type_id => 'id' } );
    ok( $sr->ok && $sp->buckets->{create}, 'core.import made a candidate skill (key candidate_id,skill_id; level and type by id)' ) or diag failmsg($sr) . $json->encode( $sp->buckets );
    my @cs = @{ sr( 'hr.candidate.skill', [ [ 'candidate_id', '=', $cand ] ], 'id', 'skill_id' ) };
    is( scalar @cs, 1, '... one skill on the candidate' );
    made( 'hr.candidate.skill', $cs[0]{id} ) if @cs;
    is( run_op( 'core.import', model => 'hr.candidate.skill', key => [ 'candidate_id', 'skill_id' ], records => [ { key => 'r', values => $srows->[0] } ], lookup => { candidate_id => 'partner_name', skill_id => 'id', skill_level_id => 'id', skill_type_id => 'id' } )->buckets->{unchanged}, 1, '... a second run is unchanged' );
    my $cn = rd( 'hr.candidate', $cand, 'skill_ids' )->{skill_ids};
    is_deeply( $cn, [$skill], '... and the candidate\'s skill_ids reads it' );
    fact( 'hr.candidate.skill import', "created hr.candidate $cand, hr.candidate.skill " . join( ',', map { $_->{id} } @cs ) );

    # the interview survey of a job (hr_recruitment_survey): survey_id on hr.job
    my $sv = seed( 'survey.survey', { title => "$tag Survey" } );
    my ( $jp, $jr ) = imp( 'hr.job', ['name'], [ { name => "$tag Job", survey_id => "$tag Survey" } ], lookup => { survey_id => 'title' } );
    ok( $jr->ok && $jp->buckets->{create}, 'core.import made a job with its interview survey (the survey by its title)' ) or diag failmsg($jr) . $json->encode( $jp->buckets );
    my ($job) = map { $_->{id} } @{ sr( 'hr.job', [ [ 'name', '=', "$tag Job" ] ], 'id', 'survey_id' ) };
    made( 'hr.job', $job );
    is( rd( 'hr.job', $job, 'survey_id' )->{survey_id}[0], $sv, '... survey_id reads it' );
    my $app = seed( 'hr.applicant', { candidate_id => $cand, job_id => $job } );
    is( rd( 'hr.applicant', $app, 'survey_id' )->{survey_id}[0], $sv, 'an application for the job carries the survey' );
    my ( undef, $ps ) = act( 'hr.applicant', $app, 'action_print_survey' );
    like( says($ps), qr/Odoo answered with/, 'hr.applicant action_print_survey: Odoo answered' );
    fact( 'hr.applicant action_print_survey', says($ps) );
    push @partners, $_->{partner_id}[0] for grep { $_->{partner_id} } @{ sr( 'hr.applicant', [ [ 'id', '=', $app ] ], 'partner_id' ) };
    my $nq = apply( run_op( 'core.action', model => 'hr.applicant', record => $app, method => 'action_send_survey' ) );
    is( counts($nq)->{failed}, 1, 'hr.applicant action_send_survey on a survey with no questions: Odoo refuses' );
    like( failmsg($nq), qr/cannot send an invitation for a survey that has no questions/, '... in its own words' );
    fact( 'hr.applicant action_send_survey, no questions', failmsg($nq) );
    rpc( 'survey.survey', 'write', [ [$sv], { question_and_page_ids => [ [ 0, 0, { title => "$tag question", question_type => 'char_box' } ] ] } ] );
    my ( $sp2, $ss ) = act( 'hr.applicant', $app, 'action_send_survey' );
    ok( $ss->ok, 'with a question, action_send_survey applied' ) or diag failmsg($ss);
    like( says($ss), qr/window: survey\.invite/, '... answers with the survey.invite window' );
    fact( 'hr.applicant action_send_survey', says($ss) . '; ' . join( '; ', Odoo::Ops::PlanPrint::made_lines( madeof($ss) ) ) );
}

# ---- time off: a leave type's settings, an accrual plan with its level, an allocation that follows the plan -------------------------
{
    my ( $tp, $tr ) = imp( 'hr.leave.type', ['name'],
        [ { name => "$tag Accrued Type", leave_validation_type => 'hr', requires_allocation => 'yes', allocation_validation_type => 'hr', request_unit => 'day' } ] );
    ok( $tr->ok && $tp->buckets->{create}, 'core.import made a time-off type with its settings (key name; the selections by value)' ) or diag failmsg($tr) . $json->encode( $tp->buckets );
    my ($lt) = @{ sr( 'hr.leave.type', [ [ 'name', '=', "$tag Accrued Type" ] ], 'id', 'leave_validation_type', 'requires_allocation', 'request_unit' ) };
    made( 'hr.leave.type', $lt->{id} );
    is( "$lt->{leave_validation_type}/$lt->{requires_allocation}/$lt->{request_unit}", 'hr/yes/day', '... the settings read back' );

    my ( $pp, $pr ) = imp( 'hr.leave.accrual.plan', ['name'], [ { name => "$tag Plan", transition_mode => 'immediately', accrued_gain_time => 'end', carryover_date => 'year_start' } ] );
    ok( $pr->ok && $pp->buckets->{create}, 'core.import made an accrual plan (key name)' ) or diag failmsg($pr) . $json->encode( $pp->buckets );
    my ($plan) = @{ sr( 'hr.leave.accrual.plan', [ [ 'name', '=', "$tag Plan" ] ], 'id', 'transition_mode', 'accrued_gain_time' ) };
    made( 'hr.leave.accrual.plan', $plan->{id} );
    my ( $lp, $lr ) = imp( 'hr.leave.accrual.level', [ 'accrual_plan_id', 'start_count' ],
        [ { accrual_plan_id => "$tag Plan", start_count => 0, start_type => 'day', added_value => 1, added_value_type => 'day', frequency => 'weekly', week_day => 'mon',
            accrual_validity_type => 'days', action_with_unused_accruals => 'all' } ], lookup => { accrual_plan_id => 'name' } );
    ok( $lr->ok && $lp->buckets->{create}, 'core.import made a level of the plan (key accrual_plan_id,start_count)' ) or diag failmsg($lr) . $json->encode( $lp->buckets );
    my @lv = @{ sr( 'hr.leave.accrual.level', [ [ 'accrual_plan_id', '=', $plan->{id} ] ], 'id', 'added_value', 'frequency', 'week_day' ) };
    is( scalar @lv, 1, '... one level on the plan' );
    fact( 'hr.leave.accrual.level', $json->encode( $lv[0] // {} ) );

    my $arow = { name => "$tag allocation", employee_id => "$tag Employee", holiday_status_id => "$tag Accrued Type", allocation_type => 'accrual', accrual_plan_id => "$tag Plan", date_from => '2031-01-01', number_of_days => 0 };
    my ( $ap, $ar ) = imp( 'hr.leave.allocation', ['name'], [$arow], lookup => { employee_id => 'name', holiday_status_id => 'name', accrual_plan_id => 'name' } );
    ok( $ar->ok && $ap->buckets->{create}, 'core.import made an accrual allocation (key name, the plan by name)' ) or diag failmsg($ar) . $json->encode( $ap->buckets );
    my ($al) = @{ sr( 'hr.leave.allocation', [ [ 'name', '=', "$tag allocation" ] ], 'id', 'state', 'allocation_type', 'accrual_plan_id' ) };
    made( 'hr.leave.allocation', $al->{id} );
    is( $al->{allocation_type}, 'accrual', '... of type accrual' );
    is( $al->{accrual_plan_id}[0], $plan->{id}, '... on the plan' );
    my ( undef, $ap2 ) = act( 'hr.leave.allocation', $al->{id}, 'action_approve' );
    ok( $ap2->ok, 'core.action action_approve on the accrual allocation applied' ) or diag failmsg($ap2);
    fact( 'hr.leave.allocation accrual action_approve', says($ap2) );
    my ( undef, $rf ) = act( 'hr.leave.allocation', $al->{id}, 'action_refuse' );
    ok( $rf->ok, '... and action_refuse' ) or diag failmsg($rf);
}

# ---- DMS: a file into a directory (dms.file), and an employee's documents (hr_employee_document, hr_dms_field) -------------------
{
    my $dir = rpc( 'dms.directory', 'search', [ [ [ 'name', '=', 'Onboarding' ], [ 'is_root_directory', '=', $T ] ] ], { limit => 1 } )->[0];
    my $text = "hx2-1017 file $tail\n";
    my ( $p, $r ) = imp( 'dms.file', [ 'directory_id', 'name' ], [ { directory_id => $dir, name => "$tag note.txt", content => encode_base64( $text, '' ) } ], lookup => { directory_id => 'id' } );
    my @held = grep { $_->{action} eq 'hold' } @{ $p->changes };
    fact( 'dms.file import', $json->encode( $p->buckets ) . ( @held ? ' ' . join( '; ', map { $_->{reason} } @held ) : '' ) );
    if ( $p->buckets->{create} && $r->ok ) {
        my ($f) = @{ sr( 'dms.file', [ [ 'name', '=', "$tag note.txt" ] ], 'id', 'directory_id', 'size', 'mimetype' ) };
        made( 'dms.file', $f->{id} );
        is( $f->{directory_id}[0], $dir, 'core.import made a dms.file in the directory' );
        my $c = rd( 'dms.file', $f->{id}, 'content' )->{content};
        is( $c, encode_base64( $text, '' ), '... its content reads back' );
    }
}
{
    my $file = "$setdir/passport-$tail.txt";
    open my $fh, '>', $file or die "$file: $!";
    print $fh "hx2-1017 passport copy $tail\n";
    close $fh;
    is( rd( 'hr.employee', $emp, 'document_count' )->{document_count}, 0, 'the employee has no documents' );
    my ( $ap, $ar ) = go( 'core.attach', records => [ { model => 'hr.employee', record => $emp, file => $file, name => "$tag passport.txt" } ] );
    ok( $ar->ok, 'core.attach put a file on the employee' ) or diag failmsg($ar);
    is( rd( 'hr.employee', $emp, 'document_count' )->{document_count}, 1, '... document_count (hr_employee_document) reads 1' );
    my $at = sr( 'ir.attachment', [ [ 'res_model', '=', 'hr.employee' ], [ 'res_id', '=', $emp ] ], 'name', 'file_size' );
    is( $at->[0]{name}, "$tag passport.txt", '... the attachment is the employee\'s document' );
    is( run_op( 'core.attach', records => [ { model => 'hr.employee', record => $emp, file => $file, name => "$tag passport.txt" } ] )->buckets->{unchanged}, 1, '... a second run is unchanged' );
    fact( 'core.attach on hr.employee', $json->encode( $ap->buckets ) . "; document_count 1" );
    my ( $rvp, $rv ) = revert($ar);
    ok( hold( $rvp, 'irreversible' ), 'the revert of core.attach holds irreversible (it defines no inverse)' );
    like( hold( $rvp, 'irreversible' )->{reason}, qr/goes when that record is deleted/, '... and says the attachment goes with the employee' );
    fact( 'core.attach revert plan', hold( $rvp, 'irreversible' )->{reason} );
}

# ---- hr_dms_field: a template makes an employee's directory; a file goes into it ---------------------------------------------------
# The template exists for as long as it takes to make one employee and load one file: while it stands every employee
# anyone creates gets a directory.
{
    my ($mid) = map { $_->{id} } @{ sr( 'ir.model', [ [ 'model', '=', 'hr.employee' ] ], 'id' ) };
    my $store = seed( 'dms.storage', { name => "$tag Storage", save_type => 'database', model_ids => [ [ 6, 0, [$mid] ] ] } );
    # the directory is made with the template's groups; the acting user must be in one to see it
    my $grp   = seed( 'dms.access.group', { name => "$tag Group", perm_create => $T, perm_write => $T, perm_unlink => $T, explicit_user_ids => [ [ 6, 0, [ $ctx->client->uid ] ] ] } );
    my $tpl   = seed( 'dms.field.template', { name => "$tag Template", model_id => $mid, storage_id => $store, group_ids => [ [ 6, 0, [$grp] ] ] }, { install_mode => $T } );
    my $emp2  = seed( 'hr.employee', { name => "$tag DMS Employee" } );
    push @partners, $_->[0] for grep { ref } rd( 'hr.employee', $emp2, 'work_contact_id' )->{work_contact_id};
    my $dirs = rd( 'hr.employee', $emp2, 'dms_directory_ids' )->{dms_directory_ids};
    is( scalar @$dirs, 1, 'with a dms.field.template for hr.employee, Odoo made the new employee a directory' ) or diag explain $dirs;
    if (@$dirs) {
        my $rd = rd( 'dms.directory', $dirs->[0], 'name', 'res_model', 'res_id', 'storage_id' );
        is( "$rd->{res_model}/$rd->{res_id}", "hr.employee/$emp2", '... linked to the employee' );
        my ( $p, $r ) = imp( 'dms.file', [ 'directory_id', 'name' ], [ { directory_id => $dirs->[0], name => "$tag contract-copy.txt", content => encode_base64( "hx2-1017 employee file $tail\n", '' ) } ], lookup => { directory_id => 'id' } );
        ok( $r->ok && $p->buckets->{create}, 'core.import put a dms.file into the employee\'s directory' ) or diag failmsg($r) . $json->encode( $p->buckets );
        my @f = @{ sr( 'dms.file', [ [ 'directory_id', '=', $dirs->[0] ] ], 'id', 'name' ) };
        is( scalar @f, 1, '... one file there' );
        made( 'dms.file', $_->{id} ) for @f;
        fact( 'hr_dms_field', "directory $rd->{name} (id $dirs->[0]) made for the employee; file loaded by core.import" );
    }
    # the template goes first and takes the directories under it with it
    eval { rpc( 'dms.field.template', 'unlink', [ [$tpl] ] ) };
    ok( gone( 'dms.field.template', $tpl ), 'the template is deleted again' );
}

# ---- dms.field.template create_dms_directory: a model-level method that makes a directory for a record named in the context ------
# The employee exists before the template does, so Odoo makes it no directory by itself (install_mode makes the template its own
# root directory, which create_dms_directory copies); the template stands only for the
# calls below (while it stands every employee anyone creates gets a directory) and is deleted straight after.
if ( installed('hr_dms_field') ) {
    my $emp5  = seed( 'hr.employee', { name => "$tag4 Directory Employee" } );
    push @partners, $_->[0] for grep { ref } rd( 'hr.employee', $emp5, 'work_contact_id' )->{work_contact_id};
    my ($mid) = map { $_->{id} } @{ sr( 'ir.model', [ [ 'model', '=', 'hr.employee' ] ], 'id' ) };
    my $store = seed( 'dms.storage', { name => "$tag4 Storage", save_type => 'database', model_ids => [ [ 6, 0, [$mid] ] ] } );
    my $grp   = seed( 'dms.access.group', { name => "$tag4 Group", perm_create => $T, perm_write => $T, perm_unlink => $T, explicit_user_ids => [ [ 6, 0, [ $ctx->client->uid ] ] ] } );
    is( scalar @{ rd( 'hr.employee', $emp5, 'dms_directory_ids' )->{dms_directory_ids} }, 0, 'the employee has no directory yet' );
    my $e = refused { run_op( 'core.action', model => 'dms.field.template', method => 'create_dms_directory', args => [1] ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /takes no arguments, got 1/, 'create_dms_directory takes no arguments: usage' ) or diag "$e";
    $e = refused { run_op( 'core.action', model => 'dms.field.template', record => 1, method => 'create_dms_directory' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /takes no records/, '... and no records: usage' ) or diag "$e";
    my $tpl = seed( 'dms.field.template', { name => "$tag4 Template", model_id => $mid, storage_id => $store, group_ids => [ [ 6, 0, [$grp] ] ] } , { install_mode => $T } );
    my ( $p, $r, $p2, $r2 );
    eval {
        my $ctxj = { res_model => 'hr.employee', res_id => $emp5 };
        ( $p, $r ) = act_model( 'dms.field.template', 'create_dms_directory', context => $ctxj );
        # a second call: Odoo refuses, and says why
        ( $p2, $r2 ) = act_model( 'dms.field.template', 'create_dms_directory', context => $ctxj );
        1;
    };
    my $err = $@;
    eval { rpc( 'dms.field.template', 'unlink', [ [$tpl] ] ) };
    ok( gone( 'dms.field.template', $tpl ), 'the template is deleted again' );
    ok( !$err, 'both calls ran' ) or diag "$err";
    if ($r) {
        like( planline($p), qr/^dms\.field\.template: create_dms_directory\(\); no records; creates: dms\.directory$/, 'the plan line shows the method with no arguments and no records' );
        ok( $r->ok, 'core.action create_dms_directory applied' ) or diag failmsg($r);
        my @d = of_model( madeof($r), 'dms.directory' );
        is( scalar @d, 1, '... the result names the directory Odoo made' ) or diag explain madeof($r);
        my $dirs = rd( 'hr.employee', $emp5, 'dms_directory_ids' )->{dms_directory_ids};
        is( scalar @$dirs, 1, '... the employee has one directory' );
        ok( @d && @$dirs && $d[0]{id} == $dirs->[0], '... the one the result names' );
        my $rd = @$dirs ? rd( 'dms.directory', $dirs->[0], 'res_model', 'res_id' ) : {};
        is( "$rd->{res_model}/$rd->{res_id}", "hr.employee/$emp5", '... linked to the employee named in the context' ) if @$dirs;
        madefact( 'dms.field.template create_dms_directory made', $r );
        fact( 'dms.field.template create_dms_directory', says($r) );
        my $hold = hold( revplan($r), 'irreversible' );
        ok( $hold && $hold->{reason} =~ /Odoo made dms\.directory $d[0]{id} /, 'the revert holds irreversible and names the directory' ) if @d;
    }
    if ($r2) {
        ok( !$r2->ok, 'a second call is refused by Odoo' );
        like( failmsg($r2), qr/already a linked directory/, '... in its own words' );
        fact( 'dms.field.template create_dms_directory twice', failmsg($r2) );
    }
}

$cleanup->();
ok( 1, 'clean-up done' );
# what the stamp left: a search of the models the test wrote to, by the stamp or by the keys it used
{
    # this run's own records: the names carry the stamp and the run's tail (a stale run's are named at the start, above)
    my @rest = found( sweeps( $tag, $tag4, "$stamp-$tail" ) );
    is( scalar @rest, 0, 'nothing the test made is left' ) or diag explain \@rest;
    push @left, @rest;
}
diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );

done_testing;
