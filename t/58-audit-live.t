use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# docs/specs/audit-1.md live: the audit trail of a config, on a disposable Odoo. A copy of the ops config is made with
# audit_log (the copy is mode 0600 and is removed at the end), and a read, a plan, an approve, an apply, a revert and,
# where hr_holidays is installed, a core.action round trip are run through it; the lines and their counts are asserted,
# and nothing from the rows appears in the file. Syslog is not tested live: the host's syslog is not a target.
#
# Gated like t/49: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_AUDIT=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_AUDIT=1 to run the live audit test' if ( $ENV{ODOO_OOM_LIVE_AUDIT} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

my $orig = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$orig->allow_writes;

my $tail  = substr( time, -6 );
my $stamp = "aud-1017-$tail";
my $dir   = -w dirname($conf_path) ? dirname($conf_path) : tempdir( CLEANUP => 1 );
my $log   = "$dir/audit-live-$tail.jsonl";
my $copy  = "$dir/audit-live-$tail.conf";
{
    open my $in, '<', $conf_path or die "cannot read the ops config: $!";
    local $/;
    my $text = <$in>;
    close $in;
    $text .= "\n" if $text !~ /\n\z/;
    open my $out, '>', $copy or die "cannot write the test config: $!";
    chmod 0600, $copy;
    print {$out} $text, "audit_log = $log\naudit_level = core\nactor = $stamp-config\n";
    close $out;
}
END { unlink $copy, $log if defined $copy }

my $cfg = Odoo::Ops::Config->load($copy);
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

sub lines {
    return () if !-e $log;
    open my $fh, '<', $log or die $!;
    my @l = map { JSON::PP->new->decode($_) } <$fh>;
    close $fh;
    return @l;
}
sub slurp { open my $fh, '<', $log or die $!; local $/; my $t = <$fh>; close $fh; $t }
sub of ( $event, @l ) { grep { $_->{event} eq $event } @l }

Odoo::Ops::Trail->reset;
Odoo::Ops::Trail->program('oom-ops');
Odoo::Ops::Trail->command('live');
my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $series = $ctx->client->server_series;
ok( $ctx->client->uid, "signed in on Odoo $series" );
my @mode = stat $log;
is( sprintf( '%04o', $mode[2] & 07777 ), '0600', 'the audit file is created owner-only' );

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => $reg->class_for($op)->check_params( {%params} ) )->run }
sub indexed ($plan) {
    my $d = tempdir( 'audit-XXXX', DIR => $runs );
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, ttl => $ctx->plan_ttl, by => 'live-test' );
    return $d;
}
sub apply_plan ($plan) {
    my $d = indexed($plan);
    Odoo::Ops::Runs->approve_plan( $d, $plan, by => 'live-test' );
    $ctx->use_run_dir($d);
    my $res = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $d );
    return ( $res, $d );
}

# ---- a read, a plan, an approve, an apply, a revert -------------------------------------------------------------------------
my $before = scalar( () = lines() );
my $rd = run_op( 'core.read', model => 'res.partner', limit => 2 );
my @l  = lines();
my ($read) = of( read => @l );
is( $read->{op}, 'core.read', 'read: the operation' );
is_deeply( $read->{models}, ['res.partner'], 'read: the model' );
is( $read->{rows}, $rd->{count}, 'read: the count of rows' );

my $rows = "$runs/$stamp-rows.jsonl";
{
    open my $fh, '>', $rows or die $!;
    print {$fh} JSON::PP->new->canonical->encode($_), "\n"
        for { ref => "$stamp-1", name => "$stamp ZZMARK one" }, { ref => "$stamp-2", name => "$stamp ZZMARK two" };
    close $fh;
}
my $plan = run_op( 'core.import', model => 'res.partner', key => 'ref', rows => $rows );
my $dir1 = indexed($plan);
Odoo::Ops::Runs->approve_plan( $dir1, $plan, by => 'live-test' );
$ctx->use_run_dir($dir1);
my $res = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir1 );
ok( $res->ok, 'the import applied' );
my $made = $res->to_hash->{created}{'res.partner'};
is( scalar @$made, 2, 'two partners made' );

my $undo = Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} );
my ( $rres, $rdir ) = apply_plan($undo);
ok( $rres->ok, 'the revert applied' );

@l = lines();
my %n;
$n{ $_->{event} }++ for @l;
is( $n{call}, undef, 'core level: no line per RPC call' );
is( $n{plan}, 2, 'plan: the import and the revert' );
is( $n{approve}, 2, 'approve: two' );
is( $n{apply}, 1, 'apply: one' );
is( $n{revert}, 1, 'revert: one' );
my ($ap) = of( apply => @l );
is( $ap->{outcome}, 'applied', 'apply: the run state' );
is_deeply( $ap->{changes}, { done => 2, failed => 0, held => 0 }, 'apply: the counts' );
is_deeply( [ sort @{ $ap->{touched} } ], [ sort map {"res.partner:$_"} @$made ], 'apply: every record written, as model:id' );
my ($rv) = of( revert => @l );
is( $rv->{outcome}, 'reverted', 'revert: the run state' );
is_deeply( [ sort @{ $rv->{touched} } ], [ sort map {"res.partner:$_"} @$made ], 'revert: the same records' );
my ($pl) = of( plan => @l );
is( $pl->{input_count}, 2, 'plan: the input count' );
is_deeply( $pl->{models}, ['res.partner'], 'plan: the model' );
is( $ap->{actor}, "$stamp-config", 'the actor is the config\'s' );
is( $ap->{actor_from}, 'config', '... and says so' );
is( $ap->{os_user}, scalar getpwuid($<), 'os_user is the process\'s Unix user' );
ok( $ap->{login} && $ap->{uid} && $ap->{host} && $ap->{pid} && $ap->{db}, 'login, uid, host, pid and db are there' );
fact( 'who', join ' ', map { "$_=$ap->{$_}" } qw(actor_from login uid instance db) );
is( $ap->{uid}, $ctx->client->uid, 'uid is the Odoo user id' );

# ---- a core.action round trip, where the HR modules are here -------------------------------------------------------------------
my @left;
if ( eval { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', 'hr_holidays' ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } } ) {
    my ( $emp, $user, $lt, $leave );
    # Odoo deletes none of these in a free order: a refused leave is reset through its own action before its delete,
    # the type, the employee and the user follow, then the two partners they made (found by their exact stamped names)
    my $cleanup = sub {
        local $@;
        my $gone = sub ( $m, $id ) {
            my $ok = eval { rpc( $m, 'unlink', [ [$id] ], { context => { active_test => JSON::PP::false } } ); 1 };
            return $ok if $ok;
            diag "cleanup: $m $id: " . ( split /\n/, "$@" )[0];
            eval { rpc( $m, 'write', [ [$id], { active => JSON::PP::false } ] ) };
            push @left, "$m $id (archived)";
            return 0;
        };
        if ($leave) {
            my $st = eval { rpc( 'hr.leave', 'read', [ [$leave], ['state'] ] )->[0]{state} } // '';
            eval { rpc( 'hr.leave', 'action_reset_confirm', [ [$leave] ] ) } if $st =~ /\A(?:refuse|cancel)\z/;
            $gone->( 'hr.leave', $leave );
        }
        for my $x ( [ 'hr.leave.type', $lt ], [ 'hr.employee', $emp ], [ 'res.users', $user ] ) {
            $gone->(@$x) if $x->[1];
        }
        my $partners = eval { rpc( 'res.partner', 'search', [ [ [ 'name', 'in', [ "$stamp Employee", "$stamp User" ] ] ] ], { context => { active_test => JSON::PP::false } } ) } // [];
        $gone->( 'res.partner', $_ ) for @$partners;
    };
    my $ok = eval {
        $emp   = rpc( 'hr.employee', 'create', [ { name => "$stamp Employee" } ] );
        $emp   = $emp->[0] if ref $emp;
        # Internal User only: without groups_id a new user gets the template user's groups (quiet-43 Q-4)
        my $gu = rpc( 'ir.model.data', 'check_object_reference', [ 'base', 'group_user' ] )->[1];
        my $gf = ( ref rpc( 'res.users', 'fields_get', [ ['group_ids'] ] ) eq 'HASH' && %{ rpc( 'res.users', 'fields_get', [ ['group_ids'] ] ) } ) ? 'group_ids' : 'groups_id';
        $user  = rpc( 'res.users', 'create', [ { name => "$stamp User", login => "$stamp\@example.invalid", email => "$stamp\@example.invalid", $gf => [ [ 6, 0, [$gu] ] ] } ], { context => { no_reset_password => JSON::PP::true } } );
        $user  = $user->[0] if ref $user;
        rpc( 'hr.employee', 'write', [ [$emp], { user_id => $user } ] );
        $lt = rpc( 'hr.leave.type', 'create', [ { name => "$stamp Type", leave_validation_type => 'hr', requires_allocation => 'no', request_unit => 'day' } ] );
        $lt = $lt->[0] if ref $lt;
        $leave = rpc( 'hr.leave', 'create', [ { employee_id => $emp, holiday_status_id => $lt, request_date_from => '2031-03-03', request_date_to => '2031-03-03', private_name => "$stamp leave" } ] );
        $leave = $leave->[0] if ref $leave;
        1;
    };
    ok( $ok && $leave, "seeded a leave under stamp $stamp" ) or diag "$@";
    SKIP: {
        skip 'no leave to act on', 8 if !$leave;
        my $a1 = run_op( 'core.action', model => 'hr.leave', record => $leave, method => 'action_approve' );
        my ($r1) = apply_plan($a1);
        ok( $r1->ok, 'core.action action_approve applied' ) or diag join ' | ', map { $_->{message} } @{ $r1->to_hash->{failed_changes} };
        my $a2 = run_op( 'core.action', model => 'hr.leave', record => $leave, method => 'action_refuse' );
        my ($r2) = apply_plan($a2);
        ok( $r2->ok, 'core.action action_refuse applied' );
        my @act = of( action => lines() );
        is( scalar @act, 2, 'two action lines' );
        is( $act[0]{method}, 'action_approve', 'action: the method' );
        is( $act[0]{model}, 'hr.leave', 'action: the model' );
        is_deeply( $act[0]{ids}, [$leave], 'action: the ids' );
        is_deeply( [ $act[0]{state_before}{state}, $act[0]{state_after}{state} ], [ 'confirm', 'validate' ], 'action: the state before and after' );
        like( $act[0]{answer}, qr/action_approve/, 'action: the one-line answer' );
        fact( 'action', "$act[0]{answer}" );
    }
    $cleanup->();
}
else { diag 'hr_holidays is not installed here: the core.action round trip is not run' }

# ---- the file ---------------------------------------------------------------------------------------------------------------------
@l = lines();
unlike( slurp(), qr/ZZMARK|\Q$rows\E|\Q$stamp-1\E/, 'nothing from the rows, no parameter value, appears in the file' );
my %ok = map { my $e = $_; $e => { map { $_ => 1 } qw(ts event op run outcome actor actor_from os_user login uid host pid instance db), Odoo::Ops::Trail->event_keys($e) } } Odoo::Ops::Trail->events;
is( scalar( grep { my $l = $_; grep { !$ok{ $l->{event} }{$_} } keys %$l } @l ), 0, 'every line carries only its event\'s keys' );

# ---- the transaction level: a line per call ---------------------------------------------------------------------------------
{
    Odoo::Ops::Trail->reset;
    my $tlog = "$dir/audit-live-$tail-tx.jsonl";
    my $tcopy = "$dir/audit-live-$tail-tx.conf";
    my $text = do { open my $in, '<', $conf_path or die $!; local $/; my $t = <$in>; close $in; $t };
    $text .= "\n" if $text !~ /\n\z/;
    open my $out, '>', $tcopy or die $!;
    chmod 0600, $tcopy;
    print {$out} $text, "audit_log = $tlog\naudit_level = transaction\n";
    close $out;
    my $tctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->load($tcopy) );
    my $t = $reg->class_for('core.read')->new( ctx => $tctx, params => $reg->class_for('core.read')->check_params( { model => 'res.partner', limit => 1 } ) )->run;
    open my $fh, '<', $tlog or die $!;
    my @tl = map { JSON::PP->new->decode($_) } <$fh>;
    close $fh;
    my @calls = grep { $_->{event} eq 'call' } @tl;
    ok( scalar @calls >= 1, 'transaction level: a line per RPC call made (a warm process may make only the read) (' . scalar(@calls) . ')' );
    ok( ( grep { $_->{method} eq 'search_read' && $_->{outcome} eq 'answered' && ref $_->{fields} eq 'ARRAY' } @calls ), 'the read is one of them, with its fields named' );
    is( scalar( grep { !defined $_->{uid} } grep { $_->{method} eq 'search_read' } @calls ), 0, 'and carries the uid' );
    is( ( grep { $_->{event} eq 'read' } @tl ) ? 1 : 0, 1, 'with the core read line as well' );
    unlink $tlog, $tcopy;
}

sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
unlink $rows;
done_testing;
