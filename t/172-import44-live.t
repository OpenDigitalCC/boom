use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# import-44 live (docs/specs/import-44.md), on a cluster instance:
#   T-2 quiet on core.set, core.action and core.make: an assignee written on a stamped lead with quiet posts no assignment
#       message, and without quiet it does (or Odoo refuses it: the acting login has no email), on 16 and 18;
#   T-3 core.make of an hr.employee plans, applies and reverts on any series that has hr, 19 included, where Odoo makes the
#       employee's version records in the same create.
# Everything is made under the stamp oomi44 and taken away at the end. FACT lines are what the run saw.
#
# Gated like t/97: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_IMPORT=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live import-44 tests' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

$ENV{OOM_STRICT_CALLS} = 1;
my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $F   = JSON::PP::false;

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ], { context => { active_test => $F } } )->[0] }
sub mk ( $model, $vals ) { my $id = rpc( $model, 'create', [$vals] ); return ref $id ? $id->[0] : $id }
sub sr ( $model, $dom, $f = ['id'], %kw ) { rpc( $model, 'search_read', [ $dom, $f ], { context => { active_test => $F }, %kw } ) }
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'read', [ [$id], ['display_name'] ] ) };
    return !@$r if $r;
    my $e = $@;
    return ( ref $e && $e->can('fault_category') && ( $e->fault_category // '' ) eq 'missing' ) ? 1 : 0;
}
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'import44-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub fact ( $what, $value ) { ( my $v = $value // '' ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }

my $series = $ctx->client->server_series;
my $uid    = $ctx->client->uid;
ok( $uid, "signed in on Odoo $series as uid $uid" );
my $stamp = 'oomi44' . substr( time, -6 );
my ( %made, @cleanup_users, @partners );
sub track ( $model, $id ) { push @{ $made{$model} }, $id; return $id }

sub cleanup {
    local $@;
    my @left;
    for my $model ( 'crm.lead', 'hr.employee', 'mail.activity' ) {
        for my $id ( @{ $made{$model} // [] } ) {
            next if gone( $model, $id );
            eval { rpc( $model, 'unlink', [ [$id] ] ) };
            push @left, "$model $id" if !gone( $model, $id );
        }
    }
    for my $u (@cleanup_users) {
        next if gone( 'res.users', $u );
        eval { rpc( 'res.users', 'unlink', [ [$u] ] ) };
        push @left, "res.users $u" if !gone( 'res.users', $u );
    }
    for my $p (@partners) {
        next if gone( 'res.partner', $p );
        eval { rpc( 'res.partner', 'unlink', [ [$p] ] ) };
        push @left, "res.partner $p" if !gone( 'res.partner', $p );
    }
    diag "LEFT $series: " . ( join( '; ', @left ) || 'nothing' );
}
END { cleanup() if %made || @cleanup_users || @partners }

# ---- T-2: quiet on core.set, core.make and core.action ----------------------------------------------------------------------
SKIP: {
    skip "T-2 is proved on the cluster's 16 and 18; this server is $series", 0 if $series !~ /\A(?:16|18)/;
    my $login = "$stamp-user\@oom.example";
    my ( undef, $ures ) = go( 'core.user', records => [ { action => 'create', login => $login, name => "$stamp user", groups => ['base.group_user'], email => $login } ] );
    ok( $ures->ok, 'the stamped assignee is made' ) or diag failmsg($ures);
    my $suid = ( @{ sr( 'res.users', [ [ 'login', '=', $login ] ] ) } )[0]->{id};
    push @cleanup_users, $suid;
    push @partners, rd( 'res.users', $suid, 'partner_id' )->{partner_id}[0];

    my $lead_a = track( 'crm.lead', mk( 'crm.lead', { name => "$stamp lead A", type => 'opportunity' } ) );
    my $lead_b = track( 'crm.lead', mk( 'crm.lead', { name => "$stamp lead B", type => 'opportunity' } ) );
    sub notes ($lead) { scalar @{ sr( 'mail.message', [ [ 'model', '=', 'crm.lead' ], [ 'res_id', '=', $lead ], [ 'message_type', '=', 'user_notification' ] ] ) } }

    # quiet: the assignee is written, no assignment message is posted
    my $n0 = notes($lead_a);
    my ( $qp, $qr ) = go( 'core.set', model => 'crm.lead', id => $lead_a, 'set.user_id' => $suid, quiet => 1 );
    like( $qp->changes->[0]{line}, qr/quiet: sends .*mail_auto_subscribe_no_notify.* \(silences: emails the new assignee/, 'T-2: the plan names the keys and the effect silenced' );
    ok( $qr->ok, 'T-2: core.set quiet writes the assignee' ) or diag failmsg($qr);
    is( rd( 'crm.lead', $lead_a, 'user_id' )->{user_id}[0], $suid, 'T-2: the lead holds the assignee' );
    is( notes($lead_a), $n0, 'T-2: no assignment message was posted' );

    # not quiet: either the message is posted, or Odoo refuses because the acting login has no email
    my $n1 = notes($lead_b);
    my ( $lp, $lr ) = go( 'core.set', model => 'crm.lead', id => $lead_b, 'set.user_id' => $suid );
    unlike( $lp->changes->[0]{line}, qr/quiet:/, 'T-2: without quiet the plan has no quiet words' );
    if ( $lr->ok ) {
        cmp_ok( notes($lead_b), '>', $n1, 'T-2: without quiet Odoo posts the assignment message (the control)' );
        fact( "T-2 $series loud write", 'accepted; ' . ( notes($lead_b) - $n1 ) . ' assignment message(s), 0 with quiet' );
    }
    else { fact( "T-2 $series loud write", 'refused: ' . failmsg($lr) ); pass('T-2: the loud write was refused by Odoo (the acting login has no email); the quiet one was accepted') }

    # core.make with an assignee, quiet
    my $m0 = scalar @{ sr( 'mail.message', [ [ 'model', '=', 'crm.lead' ], [ 'message_type', '=', 'user_notification' ], [ 'body', 'ilike', "$stamp lead C" ] ] ) };
    my ( $mp, $mr ) = go( 'core.make', model => 'crm.lead', 'set.name' => "$stamp lead C", 'set.type' => 'opportunity', 'set.user_id' => $suid, quiet => 1 );
    like( $mp->changes->[0]{line}, qr/quiet: sends .*mail_auto_subscribe_no_notify.*\(silences: emails the assignee/, 'T-2: core.make quiet names the keys and the effect' );
    ok( $mr->ok, 'T-2: core.make quiet creates the lead with its assignee' ) or diag failmsg($mr);
    my ($cid) = @{ $mr->to_hash->{created}{'crm.lead'} // [] };
    track( 'crm.lead', $cid ) if $cid;
    ok( $cid && notes($cid) == 0, 'T-2: and no assignment message was posted' );

    # core.action quiet: a listed method with no recorded silencing effect still sends the shared context and says so
    my $act = mk( 'mail.activity', { res_model_id => rpc( 'ir.model', 'search', [ [ [ 'model', '=', 'crm.lead' ] ] ] )->[0], res_id => $lead_a,
        summary => "$stamp act", user_id => $uid, activity_type_id => rpc( 'ir.model.data', 'search_read', [ [ [ 'module', '=', 'mail' ], [ 'name', '=', 'mail_activity_data_todo' ] ], ['res_id'] ] )->[0]{res_id} } );
    track( 'mail.activity', $act );
    my ( $ap, $ar ) = go( 'core.action', model => 'mail.activity', record => "$act", method => 'action_feedback', args => { feedback => "$stamp seen" }, quiet => 1 );
    like( $ap->changes->[0]{line}, qr/quiet: sends .*no recorded effect applies, so only the shared context is sent/, 'T-2: core.action quiet says no recorded effect applies' );
    ok( $ar->ok, 'T-2: core.action quiet applies' ) or diag failmsg($ar);
    ok( gone( 'mail.activity', $act ) || !rd( 'mail.activity', $act, 'active' )->{active}, 'T-2: the activity was marked done' );
}

# ---- T-3: core.make of an hr.employee ---------------------------------------------------------------------------------------
SKIP: {
    my $has_hr = eval { rpc( 'ir.model', 'search_count', [ [ [ 'model', '=', 'hr.employee' ] ] ] ) };
    skip 'hr is not installed here', 0 if !$has_hr;
    my $p = run_op( 'core.make', model => 'hr.employee', 'set.name' => "$stamp Employee" );
    my ($note) = grep { /^left for Odoo to fill/ } @{ $p->notes };
    like( $note // '', qr/resource_id/, 'T-3: the plan names resource_id as left for Odoo' ) or diag explain $p->notes;
    like( $note // '', qr/version_ids \(the hr\.version records Odoo makes with this one, through version_id\)/, 'T-3 (19): and version_ids, through the delegate' ) if $series =~ /\A19/;
    unlike( $note // '', qr/version_ids/, 'T-3 (16, 18): there is no version_ids' ) if $series !~ /\A19/;
    my $res = apply($p);
    ok( $res->ok, 'T-3: applied' ) or diag failmsg($res);
    my ($eid) = @{ $res->to_hash->{created}{'hr.employee'} // [] };
    track( 'hr.employee', $eid ) if $eid;
    ok( $eid, 'T-3: the employee is made' );
    if ( $eid && $series =~ /\A19/ ) {
        my $v = sr( 'hr.version', [ [ 'employee_id', '=', $eid ] ], ['id'] );
        cmp_ok( scalar @$v, '>=', 1, 'T-3 (19): Odoo made the employee a version record in the same create' );
        fact( "T-3 $series versions made", scalar @$v );
    }
    if ($eid) {
        my ( undef, $rv ) = revert($res);
        ok( $rv->ok, 'T-3: reverted' ) or diag failmsg($rv);
        ok( gone( 'hr.employee', $eid ), 'T-3: and the employee is gone' );
    }
}

done_testing;
