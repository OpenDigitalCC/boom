use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# revert-43 live (docs/specs/revert-43.md), on the 16 and 18 cluster instances. Every record is made under a stamp and
# taken away at the end, except what Odoo keeps for good (a posted, hashed entry) which is named on a LEFT line.
#   R-1 the default user template: a group added to it is given to every internal user (the plan's count is checked
#       against what Odoo did), and the revert of taking it off is refused, naming the group and the count
#   R-2 a journal's hash seal: turned on, an entry posted, and the revert of turning it on is held with Odoo's words
#       (and Odoo's own refusal of the write is read); before the entry the same revert is planned
#   R-4 core.import of employees: what Odoo made beside each row is named in the summary and the journal, the revert
#       lists the contact (18) as left behind; attendances and the interview invitation need modules this instance may lack
# FACT lines are what the run saw, for MAPPER-SPEC and TEST-RESULTS.
#
# Gated like t/60: an ops config with allow_writes = 1 in ODOO_OOM_OPS_CONF and ODOO_OOM_LIVE_ACTIONS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACTIONS=1 to run the live revert-43 checks' if ( $ENV{ODOO_OOM_LIVE_ACTIONS} // '' ) ne '1';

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

my $reg    = Odoo::Ops::Registry->new;
my $ctx    = Odoo::Ops::Context->new( config => $cfg );
my $T      = JSON::PP::true;
my $F      = JSON::PP::false;
my $series = $ctx->client->server_series;
plan skip_all => "revert-43 is probed on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;

# one raw call, in a scope of its own: the seeding, the reading of facts and the clean-up are not an operation
sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ] )->[0] }
sub mk ( $model, $vals, $c = {} ) { my $id = rpc( $model, 'create', [$vals], { context => $c } ); return ref $id ? $id->[0] : $id }
sub sr ( $model, $dom, @f ) { rpc( $model, 'search_read', [$dom], { fields => [@f], context => { active_test => $F } } ) }
sub installed ($name) { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $series $what: $v" }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }

sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'revert43-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revplan ($res) { Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ) }
sub failmsg ($res) { join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub effects_text ($plan) { join "\n", map { $_->{effect} } map { @$_ } values %{ $plan->effects } }

my $stamp = 'rv43-' . substr( time, -6 );
my ( @cleanup, @left );
my $cleaned;
my $clean = sub {
    return if $cleaned++;
    local $@;
    $_->() for reverse @cleanup;
    diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
};
END { $clean->() if $clean }

# ---- R-1: the default user template ------------------------------------------------------------------------------------
{
    my $users = $ctx->client->model('res.users');
    my $gf    = $users->fields->{groups_id} ? 'groups_id' : 'group_ids';
    my $tpl   = sr( 'ir.model.data', [ [ 'module', '=', 'base' ], [ 'name', '=', 'default_user' ], [ 'model', '=', 'res.users' ] ], 'res_id' )->[0]{res_id};
    ok( $tpl, "base.default_user resolves to res.users $tpl" );
    my $gu = sr( 'ir.model.data', [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_user' ] ], 'res_id' )->[0]{res_id};
    my $internal = rpc( 'res.users', 'search', [ [ [ $gf, 'in', [$gu] ], [ 'id', '!=', $tpl ] ] ] );
    my $n = scalar @$internal;
    cmp_ok( $n, '>', 0, "there are $n internal users who would receive a group added to the template" );

    my $g = mk( 'res.groups', { name => "$stamp template probe" } );
    my $x = mk( 'ir.model.data', { module => '__rv43__', name => "g_" . lc( $stamp =~ s/\W/_/gr ), model => 'res.groups', res_id => $g } );
    my $xmlid = '__rv43__.g_' . lc( $stamp =~ s/\W/_/gr );
    push @cleanup, sub { eval { rpc( 'ir.model.data', 'unlink', [ [$x] ] ) }; eval { rpc( 'res.groups', 'unlink', [ [$g] ] ) } };

    my ( $fplan, $fres ) = go( 'core.user', records => [ { action => 'groups', login => 'default', add => [$xmlid] } ] );
    like( effects_text($fplan), qr/1 group added to the default user template are given by Odoo to the $n internal users? who exist/, "the forward write states the propagation with the count ($n)" );
    ok( $fres->ok, 'the group was added to the template' ) or diag failmsg($fres);
    my $holders = rpc( 'res.users', 'search', [ [ [ $gf, 'in', [$g] ], [ 'id', '!=', $tpl ] ] ], { context => { active_test => $T } } );
    is( scalar @$holders, $n, "Odoo gave the group to $n users, as the plan said" );
    fact( 'groups added to the default user template reached internal users', scalar(@$holders) . " of $n" );

    my ( $rplan, $rres ) = go( 'core.user', records => [ { action => 'groups', login => 'default', remove => [$xmlid] } ] );
    ok( $rres->ok, 'the group was taken off the template again' ) or diag failmsg($rres);
    my $still = rpc( 'res.users', 'search', [ [ [ $gf, 'in', [$g] ], [ 'id', '!=', $tpl ] ] ], { context => { active_test => $T } } );
    is( scalar @$still, $n, 'taking it off the template reached no one: the internal users still hold it' );

    my $err = refused { revplan($rres) };
    ok( $err && ref $err && $err->kind eq 'refused' && $err->code eq 'template-groups-propagate', 'the revert is refused as template-groups-propagate' ) or diag "$err";
    like( "$err", qr/\Q$stamp template probe\E/, '... naming the group' ) if $err;
    like( "$err", qr/$n internal users? would receive them/, "... and the $n internal users" ) if $err;
    fact( 'revert of a template group removal', "$err" ) if $err;

    # the revert of the addition is the harmless one: the template goes back without the group
    my $ok = refused { revplan($fres) };
    ok( !$ok, 'the revert of the addition to the template is planned, not refused' ) or diag "$ok";
    # clean: take the group off every user by deleting it
    rpc( 'ir.model.data', 'unlink', [ [$x] ] );
    rpc( 'res.groups', 'unlink', [ [$g] ] );
    @cleanup = ();
}

# ---- R-2: a journal's hash seal ----------------------------------------------------------------------------------------
{
    my $code = 'R' . substr( $stamp, -4 ) =~ s/\W//gr;
    my $j = mk( 'account.journal', { name => "$stamp seal", code => $code, type => 'general' } );
    push @cleanup, sub { eval { rpc( 'account.journal', 'write', [ [$j], { active => $F } ] ) } };
    my ( undef, $on ) = go( 'core.import', model => 'account.journal', key => ['code'], on_match => 'overwrite', records => [ { code => $code, restrict_mode_hash_table => $T } ] );
    ok( $on->ok, 'the seal is turned on' ) or diag failmsg($on);
    ok( rd( 'account.journal', $j, 'restrict_mode_hash_table' )->{restrict_mode_hash_table}, '... and reads on' );

    my $before = revplan($on);
    is( $before->changes->[0]{bucket}, 'undo-write', 'before any entry is posted, the revert of the seal is planned' );

    my $accts = rpc( 'account.account', 'search', [ [ [ 'account_type', 'in', [ 'expense', 'income' ] ] ] ], { limit => 2 } );
    SKIP: {
        skip 'no two accounts to post an entry between', 6 if @$accts < 2;
        my $m = mk( 'account.move', { move_type => 'entry', journal_id => $j, ref => "$stamp entry",
            line_ids => [ [ 0, 0, { account_id => $accts->[0], debit => 10, credit => 0, name => $stamp } ], [ 0, 0, { account_id => $accts->[1], debit => 0, credit => 10, name => $stamp } ] ] } );
        rpc( 'account.move', 'action_post', [ [$m] ] );
        my $mv = rd( 'account.move', $m, 'state', ( $series < 18 ? 'secure_sequence_number' : 'inalterable_hash' ) );
        is( $mv->{state}, 'posted', 'an entry is posted in the sealed journal' );
        ok( $series < 18 ? $mv->{secure_sequence_number} : $mv->{inalterable_hash}, '... and carries the seal' );
        push @left, "account.move $m (posted and sealed in journal $j; Odoo keeps it) and the archived journal $j";

        my $hold = revplan($on)->changes->[0];
        is( $hold->{action}, 'hold', 'once an entry is sealed, the revert of the seal is held' );
        is( $hold->{bucket}, 'refused-by-odoo', '... as refused-by-odoo' );
        my $e = refused { rpc( 'account.journal', 'write', [ [$j], { restrict_mode_hash_table => $F } ] ) };
        ok( $e, 'Odoo refuses turning the seal off' );
        my ($said) = "$e" =~ /(You cannot modify the field [^\n]*? of a journal that already has accounting entries\.)/;
        ok( $said, "... in its words: $said" );
        fact( 'turning restrict_mode_hash_table off with a sealed entry', $said // "$e" );
        like( $hold->{reason}, qr/\Q$said\E/, "the hold's reason is Odoo's sentence" ) if $said;
    }
}

# ---- R-4: employees, and what Odoo makes beside them -----------------------------------------------------------------------
{
    my @rows = map { +{ name => "$stamp emp $_" } } qw(a b);
    my @max = map { my $m = $_; [ $m, ( rpc( $m, 'search_read', [ [] ], { fields => ['id'], limit => 1, order => 'id desc', context => { active_test => $F } } )->[0] // { id => 0 } )->{id} ] } qw(res.partner resource.resource resource.calendar);
    push @cleanup, sub {
        eval {
            my $e = sr( 'hr.employee', [ [ 'name', 'like', "$stamp emp" ] ], 'id' );
            rpc( 'hr.employee', 'unlink', [ [ map { $_->{id} } @$e ] ] ) if @$e;
            my $p = sr( 'res.partner', [ [ 'name', 'like', "$stamp emp" ] ], 'id' );
            rpc( 'res.partner', 'unlink', [ [ map { $_->{id} } @$p ] ] ) if @$p;
        };
    };
    my ( $plan, $res ) = go( 'core.import', model => 'hr.employee', key => ['name'], records => \@rows );
    ok( $res->ok, 'two employees imported' ) or diag failmsg($res);
    my @along = grep { ( $_->{kind} // '' ) eq 'made alongside' } @{ $res->custom };
    is( scalar @along, 2, 'the summary names what each row brought into being' );
    my %by_model;
    $by_model{ $_->{model} }++ for map { @{ $_->{created} } } @along;
    if ( $series >= 18 ) {
        is_deeply( \%by_model, { 'res.partner' => 2, 'resource.resource' => 2 }, '18: a work contact and a resource per employee' );
    }
    else {
        is_deeply( \%by_model, { 'resource.resource' => 2 }, '16: a resource per employee, no contact' );
    }
    ok( !exists $by_model{'resource.calendar'}, 'no working schedule (resource.calendar) is made: the company calendar is linked' );
    fact( 'what a created hr.employee brought into being', join( ', ', map { "$_ x$by_model{$_}" } sort keys %by_model ) );
    my @after = map { [ $_->[0], scalar @{ sr( $_->[0], [ [ 'id', '>', $_->[1] ] ], 'id' ) } ] } @max;
    fact( 'records above the marks after the import (partner, resource, calendar)', join( ', ', map { "$_->[0]=$_->[1]" } @after ) );

    my $undo = revplan($res);
    my @unl = grep { $_->{action} eq 'unlink' } @{ $undo->changes };
    is( scalar @unl, 2, 'the revert unlinks both employees' );
    my $left = join "\n", grep { /^Odoo made/ } map { $_->{effect} } map { @{ $_->{effects} // [] } } @unl;
    if ( $series >= 18 ) { like( $left, qr/Odoo made res\.partner \d+ \(\Q$stamp\E emp [ab]\) when it made this row; the revert does not remove it/, '18: the revert lists the contact as left behind' ) }
    else                 { is( $left, '', '16: the revert lists nothing left behind' ) }
    unlike( $left, qr/resource\.resource/, 'the resource goes with the employee, so it is not listed' );
    my $rr = apply($undo);
    ok( $rr->ok, 'the revert is applied' ) or diag failmsg($rr);
    is( scalar @{ sr( 'hr.employee', [ [ 'name', 'like', "$stamp emp" ] ], 'id' ) }, 0, 'the employees are gone' );
    my $contacts = scalar @{ sr( 'res.partner', [ [ 'name', 'like', "$stamp emp" ] ], 'id' ) };
    is( $contacts, $series >= 18 ? 2 : 0, $series >= 18 ? '18: the two contacts are left behind, as the plan said' : '16: no contact was made, none is left' );
    fact( 'contacts left after deleting the employees', $contacts );
}

# ---- R-4: attendances and the interview invitation: modules this instance may not have ------------------------------------
SKIP: {
    skip 'hr_attendance is not installed here (the overtime of an attendance revert is not reproduced)', 1 if !installed('hr_attendance');
    my $emp = mk( 'hr.employee', { name => "$stamp att" } );
    push @cleanup, sub { eval { rpc( 'hr.attendance', 'unlink', [ rpc( 'hr.attendance', 'search', [ [ [ 'employee_id', '=', $emp ] ] ] ) ] ) }; eval { rpc( 'hr.employee', 'unlink', [ [$emp] ] ) } };
    my ( undef, $res ) = go( 'core.import', model => 'hr.attendance', key => [ 'employee_id', 'check_in' ], lookup => { employee_id => 'id' },
        records => [ { employee_id => $emp, check_in => '2026-10-20 07:00:00', check_out => '2026-10-20 19:00:00' } ] );
    my @along = grep { ( $_->{kind} // '' ) eq 'made alongside' } @{ $res->custom };
    fact( 'what a created hr.attendance brought into being', join( ', ', map { "$_->{model} $_->{id}" } map { @{ $_->{created} } } @along ) || 'nothing' );
    my $rr = apply( revplan($res) );
    my $ot = sr( 'hr.attendance.overtime', [ [ 'employee_id', '=', $emp ] ], 'duration' );
    fact( 'overtime rows of the employee after the attendance was reverted', scalar(@$ot) );
    is( scalar @$ot, 0, 'the overtime is gone with the reverted attendance' );
}

$clean->();
done_testing;
