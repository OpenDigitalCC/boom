use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# people-43 live (docs/specs/people-43.md), on a cluster instance (16 or 18): P-1 an activity marked done with
# action_feedback and action_done, P-2 an activity made without mailing the assignee (core.make quiet), P-3 core.user
# delete of a stamped login this test makes, P-4 rules and access rows on an existing group, and the category
# refusal of the group category create (filing 2026-10-27). Everything is made under the stamp oomp43 and taken away at the end; FACT lines are what the
# run saw, for MAPPER-SPEC and TEST-RESULTS.
#
# Gated like t/97: an ops config with allow_writes = 1 (an administrator) and ODOO_OOM_LIVE_RUNNER=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNNER=1 to run the live people-43 tests' if ( $ENV{ODOO_OOM_LIVE_RUNNER} // '' ) ne '1';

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

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $T   = JSON::PP::true;
my $F   = JSON::PP::false;

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub rd ( $model, $id, @f ) { rpc( $model, 'read', [ [$id], [@f] ], { context => { active_test => $F } } )->[0] }
sub mk ( $model, $vals, $c = {} ) { my $id = rpc( $model, 'create', [$vals], { context => $c } ); return ref $id ? $id->[0] : $id }
sub sr ( $model, $dom, $f = ['id'], %kw ) { rpc( $model, 'search_read', [ $dom, $f ], { context => { active_test => $F }, %kw } ) }
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'read', [ [$id], ['display_name'] ] ) };
    return !@$r if $r;
    my $e = $@;
    return ( ref $e && $e->can('fault_category') && ( $e->fault_category // '' ) eq 'missing' ) ? 1 : 0;
}
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'people43-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( $ctx, $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub fact ( $what, $value ) { ( my $v = $value // '' ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub ret ($res, $i = 0) { return $res->to_hash->{custom}[$i]{returned} }

my $series = $ctx->client->server_series;
my $uid    = $ctx->client->uid;
ok( $uid, "signed in on Odoo $series as uid $uid" );
plan skip_all => "people-43 is proved on the cluster's 16 and 18; this server is $series" if $series !~ /\A(?:16|18)/;

my $stamp = 'oomp43' . substr( time, -6 );
my ( @acts, @types, @partners, @cleanup_users );

# ---- the clean-up: everything the stamp made goes; it runs at the end and when the test dies
sub cleanup {
    local $@;
    my @left;
    for my $a (@acts) { eval { rpc( 'mail.activity', 'unlink', [ [$a] ] ) } }
    for my $t ( reverse @types ) {
        next if gone( 'mail.activity.type', $t );
        eval { rpc( 'mail.activity.type', 'unlink', [ [$t] ] ) };
        push @left, "mail.activity.type $t" if !gone( 'mail.activity.type', $t );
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
    diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
}
END { cleanup() if @acts || @types || @partners || @cleanup_users }

# ---- seed: a partner the activities hang on, a stamped login to assign to and to delete
my $pid = mk( 'res.partner', { name => "$stamp partner" } );
push @partners, $pid;
my $model_id = rpc( 'ir.model', 'search', [ [ [ 'model', '=', 'res.partner' ] ] ] )->[0];
my $todo = rpc( 'ir.model.data', 'search_read', [ [ [ 'module', '=', 'mail' ], [ 'name', '=', 'mail_activity_data_todo' ] ], ['res_id'] ] )->[0]{res_id};

# the stamped login: made through core.user with explicit groups (Internal User only), so it holds nothing more
my $login = "$stamp-user\@oom.example";
my ( $cplan, $cres ) = go( 'core.user', records => [ { action => 'create', login => $login, name => "$stamp user", groups => ['base.group_user'], email => $login } ] );
ok( $cres->ok, 'the stamped login is made' ) or diag failmsg($cres);
my $suid = ( @{ sr( 'res.users', [ [ 'login', '=', $login ] ] ) } )[0]->{id};
push @cleanup_users, $suid;
my $spartner = rd( 'res.users', $suid, 'partner_id' )->{partner_id}[0];
push @partners, $spartner;

sub mail_count () { scalar @{ sr( 'mail.message', [ [ 'model', '=', 'res.partner' ], [ 'res_id', '=', $pid ], [ 'message_type', '=', 'user_notification' ] ] ) } }

# ---- P-2: an activity made without mailing the assignee ------------------------------------------------------------
my %act = ( model => 'mail.activity', 'set.summary' => "$stamp quiet", 'set.res_model_id' => $model_id, 'set.res_id' => $pid, 'set.user_id' => $suid, 'set.activity_type_id' => $todo );
my $m0 = mail_count();
my ( $qplan, $qres ) = go( 'core.make', %act, quiet => 1 );
like( $qplan->changes->[0]{line}, qr/quiet: sends mail_activity_quick_update=true/, 'P-2: the plan says the assignee is not mailed' );
ok( $qres->ok, 'P-2: the quiet activity is made' ) or diag failmsg($qres);
my $qid = $qres->to_hash->{created}{'mail.activity'}[0] // $qres->to_hash->{created}{'mail.activity'};
($qid) = @$qid if ref $qid eq 'ARRAY';
ok( $qid, 'P-2: and named' );
push @acts, $qid;
is( mail_count(), $m0, 'P-2: no assignment mail was posted to the assignee' );
my ( $lplan, $lres ) = go( 'core.make', %act, 'set.summary' => "$stamp loud" );
like( $lplan->changes->[0]{line}, qr/not quiet: emails "activity assigned"/, 'P-2: not quiet, the plan says the assignee is mailed' );
if ( $lres->ok ) {
    my ($lid) = @{ $lres->to_hash->{created}{'mail.activity'} };
    push @acts, $lid;
    cmp_ok( mail_count(), '>', $m0, 'P-2: without quiet, Odoo posted the assignment mail' );
    fact( "P-2 $series assignment mail", 'quiet: ' . ( mail_count() - $m0 ) . ' extra after the loud one, 0 after the quiet one' );
}
else { fact( "P-2 $series loud create", failmsg($lres) ) }

# ---- P-1: action_feedback and action_done --------------------------------------------------------------------------
# an activity assigned to the signed-in user
my %mine = ( %act, 'set.user_id' => $uid, 'set.summary' => "$stamp mine" );
my ( undef, $m1 ) = go( 'core.make', %mine, quiet => 1 );
my ($aid) = @{ $m1->to_hash->{created}{'mail.activity'} };
push @acts, $aid;
my ( $fp, $fr ) = go( 'core.action', model => 'mail.activity', record => "$aid", method => 'action_feedback', args => { feedback => "$stamp seen" } );
my $line = $fp->changes->[0]{line};
like( $line, qr/the activity will be deleted/, "P-1: $series: the plan says the activity will be deleted (the To Do type keeps none)" );
like( $line, qr/assigned to .* \(the signed-in user\)/, 'P-1: and who it is assigned to' );
like( $line, qr/there is no revert/, 'P-1: and that there is no revert' );
ok( $fr->ok, 'P-1: action_feedback applied' ) or diag failmsg($fr);
ok( gone( 'mail.activity', $aid ), 'P-1: the activity is gone' );
my $note = sr( 'mail.message', [ [ 'model', '=', 'res.partner' ], [ 'res_id', '=', $pid ], [ 'body', 'ilike', "$stamp seen" ] ], ['body'] );
is( scalar @$note, 1, 'P-1: the feedback is on the record\'s chatter' );
fact( "P-1 $series action_feedback says", ret($fr)->{says} );
my ($revp) = ( Odoo::Ops::Runner->revert_plan( $ctx, $fr->to_hash->{journal} ) );
ok( scalar( grep { $_->{action} eq 'hold' } @{ $revp->changes } ), 'P-1: the revert plan holds it' );

# action_done, with no feedback
my ( undef, $m2 ) = go( 'core.make', %mine, 'set.summary' => "$stamp mine2", quiet => 1 );
my ($aid2) = @{ $m2->to_hash->{created}{'mail.activity'} };
push @acts, $aid2;
my ( $dp, $dr ) = go( 'core.action', model => 'mail.activity', record => "$aid2", method => 'action_done' );
ok( $dr->ok, 'P-1: action_done applied' ) or diag failmsg($dr);
ok( gone( 'mail.activity', $aid2 ), 'P-1: and the activity is gone' );
fact( "P-1 $series action_done says", ret($dr)->{says} );

# a type that keeps done activities (17 and 18: keep_done) and a chain (the type makes the next one)
my $tf = rpc( 'mail.activity.type', 'fields_get', [], { attributes => ['type'] } );
my $t2 = mk( 'mail.activity.type', { name => "$stamp next" } );
push @types, $t2;
my %tv = ( name => "$stamp keep", chaining_type => 'trigger', triggered_next_type_id => $t2, ( $tf->{keep_done} ? ( keep_done => $T ) : () ) );
my $t1 = mk( 'mail.activity.type', \%tv );
push @types, $t1;
my ( undef, $m3 ) = go( 'core.make', %mine, 'set.summary' => "$stamp kept", 'set.activity_type_id' => $t1, quiet => 1 );
my ($aid3) = @{ $m3->to_hash->{created}{'mail.activity'} };
push @acts, $aid3;
my ( $kp, $kr ) = go( 'core.action', model => 'mail.activity', record => "$aid3", method => 'action_feedback', args => { feedback => "$stamp kept" } );
if ( $tf->{keep_done} ) {
    like( $kp->changes->[0]{line}, qr/will be archived \(type '\Q$stamp\E keep' keeps done activities\)/, "P-1: $series: a type with keep_done: the plan says archived" );
}
else {
    like( $kp->changes->[0]{line}, qr/will be deleted/, "P-1: $series: no keep_done on this series: deleted" );
}
like( $kp->changes->[0]{line}, qr/the chain makes the next activity of type '\Q$stamp\E next'/, 'P-1: the chain is named' );
ok( $kr->ok, 'P-1: the chained activity was marked done' ) or diag failmsg($kr);
if ( $tf->{keep_done} ) {
    ok( !gone( 'mail.activity', $aid3 ), 'P-1: the activity is still there' );
    is( rd( 'mail.activity', $aid3, 'active' )->{active}, $F, 'P-1: archived' );
}
else { ok( gone( 'mail.activity', $aid3 ), 'P-1: deleted' ) }
my $next = sr( 'mail.activity', [ [ 'res_id', '=', $pid ], [ 'res_model', '=', 'res.partner' ], [ 'activity_type_id', '=', $t2 ] ], ['id'] );
is( scalar @$next, 1, 'P-1: the next activity of the chain was made' );
push @acts, map { $_->{id} } @$next;
my @madeact = grep { $_->{model} eq 'mail.activity' } @{ $kr->to_hash->{custom}[0]{created} // [] };
ok( scalar @madeact, 'P-1: and the result names it as made' ) or diag explain $kr->to_hash->{custom}[0];
fact( "P-1 $series chain/keep says", ret($kr)->{says} );

# ---- P-3: core.user delete ------------------------------------------------------------------------------------------
# a second stamped login that did nothing, to delete cleanly
my $login_b = "$stamp-clean\@oom.example";
my ( undef, $cb ) = go( 'core.user', records => [ { action => 'create', login => $login_b, name => "$stamp clean", groups => ['base.group_user'], email => $login_b } ] );
ok( $cb->ok, 'P-3: the second stamped login is made' ) or diag failmsg($cb);
my $buid = ( @{ sr( 'res.users', [ [ 'login', '=', $login_b ] ] ) } )[0]->{id};
push @cleanup_users, $buid;
my $bpartner = rd( 'res.users', $buid, 'partner_id' )->{partner_id}[0];
push @partners, $bpartner;
# three rows: the superuser (Odoo refuses), the first login (activities are assigned to it, so Odoo refuses), the clean login.
# A refused row fails alone with Odoo's words and the next goes on, with no --continue-on-error.
my $dplan = run_op( 'core.user', records => [ { action => 'delete', login => '__system__' }, { action => 'delete', login => $login }, { action => 'delete', login => $login_b } ] );
is_deeply( $dplan->buckets, { delete => 3 }, 'P-3: three delete changes' );
my ($bchg) = grep { ( $_->{login} // '' ) eq $login_b } @{ $dplan->changes };
like( $bchg->{line}, qr/has never signed in; its partner $bpartner \(\Q$stamp\E clean\) stays/, 'P-3: the plan says never signed in and names the partner that stays' );
like( $bchg->{line}, qr/there is no revert/, 'P-3: and that there is no revert' );
ok( ref $bchg->{before} eq 'HASH' && $bchg->{before}{login} eq $login_b, 'P-3: the before-image of the user is on the change' );
fact( "P-3 $series plan line", $bchg->{line} );
my $dres = apply($dplan);
my $dh   = $dres->to_hash;
# Odoo 16 has no ondelete on mail.activity.user_id, so the user the activities are assigned to cannot be deleted; 17 and
# later cascade (source read 2026-10-29: 16.0 mail_activity.py user_id, 17.0/18.0/19.0 ondelete='cascade')
my $cascade = $series >= 17;
is( $dh->{counts}{failed}, $cascade ? 1 : 2, 'P-3: Odoo refused ' . ( $cascade ? 'the superuser row' : 'two rows' ) );
is( $dh->{counts}{done}, $cascade ? 2 : 1, 'P-3: and the other login' . ( $cascade ? 's were' : ' was' ) . ' deleted after the refusal' );
fact( "P-3 $series Odoo's refusals", join( ' || ', map { $_->{message} =~ s/\s+/ /gr } @{ $dh->{failed_changes} } ) );
like( join( ' ', map { $_->{message} } @{ $dh->{failed_changes} } ), qr/can not remove the admin user/, 'P-3: the superuser refusal is in Odoo\'s words' );
if ($cascade) {
    ok( gone( 'res.users', $suid ), 'P-3: the user with activities is deleted too: Odoo cascades the activities' );
    ok( gone( 'mail.activity', $qid ), 'P-3: and the activity assigned to it went with it' );
}
else {
    like( join( ' ', map { $_->{message} } @{ $dh->{failed_changes} } ), qr/mail_activity_user_id_fkey|another model requires the record/, 'P-3: so is the refusal for the user that records depend on' );
    ok( !gone( 'res.users', $suid ), 'P-3: the user with activities stays' );
}
ok( gone( 'res.users', $buid ), 'P-3: the clean user is gone' );
ok( !gone( 'res.partner', $bpartner ), 'P-3: its partner stays' );
my ($dret) = map { $_->{returned} } grep { $_->{kind} eq 'delete' && $_->{returned}{login} eq $login_b } @{ $dh->{custom} };
is( $dret->{partner_left}{id}, $bpartner, 'P-3: the result names the partner left behind' );
fact( "P-3 $series result", $dret->{says} );
if ( !$cascade ) {
    # take the dependent records away, and the first login deletes
    for my $a (@acts) { eval { rpc( 'mail.activity', 'unlink', [ [$a] ] ) } }
    my ( undef, $d2 ) = go( 'core.user', records => [ { action => 'delete', login => $login } ] );
    ok( $d2->ok, 'P-3: with its activities gone, the first login deletes' ) or diag failmsg($d2);
    ok( gone( 'res.users', $suid ), 'P-3: and is gone' );
}

# the config's own login and the admin are refused with a code
my $own = $cfg->get('login');
my $e1 = refused { run_op( 'core.user', records => [ { action => 'delete', login => $own } ] ) };
ok( $e1 && $e1->kind eq 'refused' && ( $e1->code // '' ) eq 'protected-user', 'P-3: delete of the config\'s own login: refused/protected-user' ) or diag "$e1";
my $e2 = refused { run_op( 'core.user', records => [ { action => 'delete', login => 'admin' } ] ) };
ok( $e2 && $e2->kind eq 'refused' && ( $e2->code // '' ) eq 'protected-user', 'P-3: delete of the admin user: refused/protected-user' ) or diag "$e2";

# ---- P-4: rules and access rows on an existing group ----------------------------------------------------------------
my $role = "$stamp-grp";
my $dir  = tempdir( 'roles-XXXX', DIR => $runs );
my $file = "$dir/role.yaml";
open my $fh, '>', $file or die $!;
print {$fh} "role: $role\ngroup: base.group_partner_manager\naccess:\n  - { model: res.partner.industry, read: true }\nrules:\n  - { label: all-industries, model: res.partner.industry, domain: \"[(1, '=', 1)]\", create: false, write: false, unlink: false }\n";
close $fh;
my $gid = rpc( 'ir.model.data', 'search_read', [ [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_partner_manager' ] ], ['res_id'] ] )->[0]{res_id};
my $gname_before = rd( 'res.groups', $gid, 'name', 'implied_ids' );
my ( $gplan, $gres ) = go( 'core.access', file => $file );
my ($gl) = grep { $_->{bucket} eq 'unchanged' } @{ $gplan->changes };
like( $gl->{reason}, qr/base\.group_partner_manager \(.+, res\.groups $gid\)/, 'P-4: the plan names the existing group by xml id and display name' );
ok( $gres->ok, 'P-4: the rows were made on the existing group' ) or diag failmsg($gres);
my $arows = sr( 'ir.model.access', [ [ 'name', '=', "oom:$role:res.partner.industry" ] ], ['group_id'] );
is( $arows->[0]{group_id}[0], $gid, 'P-4: the access row is on the existing group' );
my $rrows = sr( 'ir.rule', [ [ 'name', '=', "oom:$role:all-industries" ] ], ['groups'] );
is_deeply( $rrows->[0]{groups}, [$gid], 'P-4: the rule is on the existing group' );
is_deeply( rd( 'res.groups', $gid, 'name', 'implied_ids' ), $gname_before, 'P-4: the group itself is as it was' );
my $quiet = run_op( 'core.access', file => $file );
is_deeply( $quiet->buckets, { unchanged => 3 }, 'P-4: a re-run is quiet' );
my ( undef, $rv ) = revert($gres);
ok( $rv->ok, 'P-4: the revert applied' ) or diag failmsg($rv);
ok( !@{ sr( 'ir.model.access', [ [ 'name', '=', "oom:$role:res.partner.industry" ] ] ) }, 'P-4: the access row is gone' );
ok( !@{ sr( 'ir.rule', [ [ 'name', '=', "oom:$role:all-industries" ] ] ) }, 'P-4: and the rule' );
ok( !gone( 'res.groups', $gid ), 'P-4: the group is still there' );
is_deeply( rd( 'res.groups', $gid, 'name', 'implied_ids' ), $gname_before, 'P-4: and as it was' );
my $mis = "$dir/miss.yaml";
open $fh, '>', $mis or die $!;
print {$fh} "role: $role-no\ngroup: base.group_nothing_here\naccess:\n  - { model: res.partner.industry, read: true }\n";
close $fh;
my $e3 = refused { run_op( 'core.access', file => $mis ) };
ok( $e3 && $e3->message =~ /group base\.group_nothing_here does not exist on this instance/, 'P-4: a group that does not exist is refused by name' ) or diag "$e3";

# ---- category refusal: a group category with the administrator's config ---------------------------------------------------------
my $own_role = "$dir/own.yaml";
open $fh, '>', $own_role or die $!;
print {$fh} "role: $role-own\nname: $stamp own group\naccess:\n  - { model: res.partner.industry, read: true }\n";
close $fh;
my $oplan = run_op( 'core.access', file => $own_role );
my ($cnote) = grep { /ir\.module\.category/ } @{ $oplan->to_hash->{notes} };
my $can = eval { rpc( 'ir.module.category', 'check_access_rights', [], { operation => 'create', raise_exception => $F } ) };
if ($can) { fact( "category refusal $series", 'the administrator may create ir.module.category here; the plan makes the category' ) }
else {
    ok( $cnote, 'category refusal: the plan says the category cannot be made' );
    like( $cnote // '', qr/Odoo says '/, 'category refusal: and quotes Odoo' );
    fact( "category refusal $series plan note", $cnote // 'no note' );
    my $err = refused { rpc( 'ir.module.category', 'create', [ { name => "$stamp category" } ] ) };
    ok( $err, 'category refusal: Odoo refuses the create' );
    fact( "category refusal $series create refusal", "$err" =~ s/\s+/ /gr );
}

cleanup();
@acts = @types = @partners = @cleanup_users = ();
done_testing;
