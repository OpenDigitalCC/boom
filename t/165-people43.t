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
use Odoo::Ops::Core::Access;

# people-43 (docs/specs/people-43.md), offline: P-1 an activity marked done
# (core.action on mail.activity, the plan saying deleted or archived), P-2 an
# activity made without mailing the assignee (core.make quiet), P-3 core.user
# delete, P-4 rules and access rows on an existing group and a group category.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? ( $e->code // '' ) : '' }

my $c = sub { { type => 'char', store => 1 } };
my $i = sub { { type => 'integer', store => 1 } };
my $m2o = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
my $b = sub { { type => 'boolean', store => 1 } };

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

# ---- P-1: an activity marked done --------------------------------------------------------------------------------
sub act_fake ( $series, $keep ) {
    my %f = (
        'mail.activity' => { id => $i->(), display_name => $c->(), active => $b->(), activity_type_id => $m2o->('mail.activity.type'),
            res_model => $c->(), res_id => $i->(), user_id => $m2o->('res.users'), summary => $c->() },
        'mail.activity.type' => { id => $i->(), name => $c->(), chaining_type => $c->(), triggered_next_type_id => $m2o->('mail.activity.type'),
            ( $series == 19 ? () : $series == 16 ? () : ( keep_done => $b->() ) ) },
        'mail.message' => { id => $i->(), body => $c->() },
        'res.users' => { id => $i->(), name => $c->(), login => $c->() },
    );
    my $fake;
    $fake = Odoo::Test::FakeOdoo->new(
        series => $series, fields => \%f,
        records => {
            'mail.activity.type' => [
                { id => 1, name => 'To Do', chaining_type => 'suggest', ( $series == 16 || $series == 19 ? () : ( keep_done => 0 ) ) },
                { id => 2, name => 'Kept', chaining_type => 'trigger', triggered_next_type_id => 1, ( $series == 16 || $series == 19 ? () : ( keep_done => $keep ) ) },
            ],
            'mail.activity' => [
                { id => 10, display_name => 'Call', activity_type_id => 1, res_model => 'res.partner', res_id => 7, user_id => 2, summary => 'Call' },
                { id => 11, display_name => 'Review', activity_type_id => 2, res_model => 'res.partner', res_id => 7, user_id => 9, summary => 'Review' },
            ],
            'res.users' => [ { id => 2, name => 'Admin', login => 'admin' }, { id => 9, name => 'Other', login => 'other' } ],
            'ir.module.module' => [ { name => 'mail', state => 'installed' } ],
        },
        methods => {
            'mail.activity.action_feedback' => sub ( $fake, $margs, $kw ) {
                for my $id ( @{ $margs->[0] } ) {
                    my $r = $fake->{data}{'mail.activity'}{$id} or die Odoo::Error->new( kind => 'fault', message => "record $id gone" );
                    my $t = $fake->{data}{'mail.activity.type'}{ ref $r->{activity_type_id} ? $r->{activity_type_id}[0] : $r->{activity_type_id} };
                    if ( $series == 19 || ( $t->{keep_done} && $series != 16 ) ) { $r->{active} = 0 }
                    else { delete $fake->{data}{'mail.activity'}{$id} }
                }
                return 77;
            },
        },
    );
    return $fake;
}

for my $case ( [ 16, 0, 'deleted' ], [ 18, 1, 'archived' ], [ 19, 0, 'archived' ] ) {
    my ( $series, $keep, $fate ) = @$case;
    my $f = act_fake( $series, $keep );
    my $beh = Odoo::Ops::Behaviour->load( model => 'mail.activity', series => $series );
    ok( $beh->action('action_feedback'), "$series: mail.activity lists action_feedback" );
    ok( $beh->action('action_done'),     "$series: and action_done" );
    ok( !$beh->action('action_feedback')->{undo}, "$series: with no undo" );
    my $plan = run_op( $f, 'core.action', model => 'mail.activity', record => '10', method => 'action_feedback', args => { feedback => 'seen' } );
    is_deeply( $plan->buckets, { call => 1 }, "$series: one call change" );
    my $line = $plan->changes->[0]{line};
    like( $line, qr/there is no revert/, "$series: the plan says there is no revert" );
    my $want = $series == 18 ? qr/will be deleted \(type 'To Do' does not keep done/ : $series == 16 ? qr/will be deleted \(every activity of this series is deleted when done; type 'To Do'/ : qr/will be archived/;
    like( $line, $want, "$series: the plan says the activity will be deleted/archived as its series does" );
    like( $line, qr/assigned to Admin \(the signed-in user\)/, "$series: the assignee is named" );
    like( $line, qr/posts the done note on res\.partner 7/, "$series: the record the note goes on" );
    like( $line, qr/no next activity is made/, "$series: no chain on a suggest type" );

    my $p2 = run_op( $f, 'core.action', model => 'mail.activity', record => '11', method => 'action_done' );
    if ( $series == 18 ) {
        like( $p2->changes->[0]{line}, qr/will be archived \(type 'Kept' keeps done activities\)/, '18: a type that keeps done activities: archived' );
    }
    like( $p2->changes->[0]{line}, qr/assigned to Other \(not the signed-in user\)/, "$series: an activity of another assignee says so" );
    like( $p2->changes->[0]{line}, qr/the chain makes the next activity of type 'To Do'/, "$series: a trigger type names the next" );

    my $target = $fate eq 'archived' ? 11 : 10;    # on 18 only the type that keeps done activities archives
    my $applying = $target == 10 ? $plan : run_op( $f, 'core.action', model => 'mail.activity', record => "$target", method => 'action_feedback', args => { feedback => 'seen' } );
    my ( $res, $dir ) = go( $f, $applying );
    is( $res->to_hash->{counts}{done}, 1, "$series: applied" ) or diag explain $res->to_hash;
    my $ret = $res->to_hash->{custom}[0]{returned};
    if ( $fate eq 'deleted' ) {
        ok( $ret->{gone}, "$series: read back: the activity is gone" );
        ok( !$f->record( 'mail.activity', $target ), "$series: and deleted" );
    }
    else {
        ok( !$ret->{gone}, "$series: read back: still there" );
        ok( !$f->record( 'mail.activity', $target )->{active}, "$series: archived" );
    }
    my $kw = $f->object_calls('action_feedback')->[0];
    ok( $kw, "$series: action_feedback was called" );
    is( $kw->[8]{feedback}, 'seen', "$series: with the feedback keyword" ) if ref $kw->[8] eq 'HASH';

    # no revert: the revert plan holds it
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    my ($held) = grep { $_->{action} eq 'hold' } @{ $undo->changes };
    ok( $held, "$series: revert holds it" );
    like( $held->{reason}, qr/action_feedback/, "$series: naming the method" ) if $held;
}

# ---- P-2: core.make quiet on mail.activity --------------------------------------------------------------------
for my $series ( 16, 18, 19 ) {
    my $f = Odoo::Test::FakeOdoo->new(
        series => $series,
        fields => { 'mail.activity' => { id => $i->(), summary => $c->(), res_id => $i->(), res_model_id => $m2o->('ir.model'), user_id => $m2o->('res.users'), active => $b->() },
                    'res.partner' => { id => $i->(), name => $c->() } },
        records => { 'ir.module.module' => [ { name => 'mail', state => 'installed' } ] },
    );
    my %p = ( model => 'mail.activity', 'set.summary' => 'Check', 'set.res_id' => 5, 'set.user_id' => 2 );
    my $loud = run_op( $f, 'core.make', %p );
    ok( !( $loud->changes->[0]{context} && %{ $loud->changes->[0]{context} } ), "$series: not quiet sends no context" );
    like( $loud->changes->[0]{line}, qr/not quiet: emails "activity assigned" to the assignee.*--set quiet=1 sends mail_activity_quick_update/, "$series: the plan says the assignee is mailed and how to stop it" );
    my $q = run_op( $f, 'core.make', %p, quiet => 1 );
    ok( $q->changes->[0]{context}{mail_activity_quick_update}, "$series: quiet carries mail_activity_quick_update" );
    like( $q->changes->[0]{line}, qr/quiet: sends .*mail_activity_quick_update.* \(silences: .*\)/, "$series: the plan says the assignee is not mailed" );
    my ( $res ) = go( $f, $q );
    is( $res->to_hash->{counts}{done}, 1, "$series: applied" );
    my $cr = $f->object_calls('create')->[0];
    ok( $cr && JSON::PP::encode_json( $cr->[8] // {} ) =~ /mail_activity_quick_update/, "$series: the create reached Odoo with the context" ) or diag explain $cr;
    # import-44: a model with no recorded silencing context is still sent the shared context, and the plan says no effect applies
    my $e = run_op( $f, 'core.make', model => 'res.partner', 'set.name' => 'X', quiet => 1 );
    ok( $e->changes->[0]{context}{tracking_disable}, "$series: quiet on a model with no recorded context sends the shared context" );
    like( $e->changes->[0]{line}, qr/no recorded effect applies/, "$series: and the plan says no recorded effect applies" );
    my $e2 = run_op( $f, 'core.make', model => 'mail.activity', 'set.summary' => 'x', 'set.res_id' => 1, quiet => 1 );
    like( $e2->changes->[0]{line}, qr/no recorded effect applies/, "$series: quiet with no assignee set has nothing to silence, and says so" );
    ok( !$e2->changes->[0]{context}{mail_activity_quick_update}, "$series: the behaviour key is not sent when its effect does not apply" );
}

# ---- P-3: core.user delete --------------------------------------------------------------------------------------
sub user_fake {
    my $g = 'groups_id';
    my %f = (
        'res.users' => { login => $c->(), name => $c->(), email => $c->(), active => $b->(), share => $b->(), login_date => $c->(),
            partner_id => $m2o->('res.partner'), $g => { type => 'many2many', relation => 'res.groups' } },
        'res.partner' => { name => $c->(), email => $c->(), active => $b->() },
        'hr.employee' => { name => $c->(), user_id => $m2o->('res.users'), active => $b->() },
        'res.users.log' => { create_uid => $m2o->('res.users') },
        'ir.model.data' => { module => $c->(), name => $c->(), model => $c->(), res_id => $i->() },
    );
    my $f = Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%f, secrets => { tester => 'k' },
        records => {
            'res.partner' => [ map { { id => $_->[0], name => $_->[1], email => '' } } [ 1, 'Admin P' ], [ 2, 'Tester P' ], [ 3, 'Ana P' ], [ 4, 'Bob P' ], [ 5, 'Locked P' ], [ 6, 'Cy P' ] ],
            'res.users' => [
                { id => 2, login => 'admin', name => 'Admin', partner_id => 1, share => 0, login_date => 0 },
                { id => 7, login => 'tester', name => 'Tester', partner_id => 2, share => 0, login_date => '2026-10-01 09:00:00' },
                { id => 10, login => 'ana@acme.example', name => 'Ana', partner_id => 3, share => 0, login_date => 0 },
                { id => 11, login => 'bob@acme.example', name => 'Bob', partner_id => 4, share => 0, login_date => '2026-10-02 10:00:00' },
                { id => 12, login => 'locked@acme.example', name => 'Locked', partner_id => 5, share => 0, login_date => 0 },
                { id => 13, login => 'cy@acme.example', name => 'Cy', partner_id => 6, share => 0, login_date => 0 },
            ],
            'hr.employee' => [ { id => 51, name => 'Ana E', user_id => 10, active => 1 } ],
            'res.users.log' => [ { id => 1, create_uid => 11 }, { id => 2, create_uid => 11 } ],
            'ir.model.data' => [ { id => 1, module => 'base', name => 'user_admin', model => 'res.users', res_id => 2 } ],
        },
        methods => {
            'res.users.unlink' => sub ( $fake, $margs, $kw ) {
                for my $id ( @{ $margs->[0] } ) {
                    die Odoo::Error->new( kind => 'fault', message => "You cannot delete user $id: records still depend on it", fault_class => 'odoo.exceptions.UserError' ) if $id == 12;
                    $fake->_unlink( 'res.users', $id );
                }
                return JSON::PP::true;
            },
        },
    );
    return $f;
}
{
    my $f = user_fake();
    my $plan = run_op( $f, 'core.user', records => [ { action => 'delete', login => 'ana@acme.example' }, { action => 'delete', login => 'bob@acme.example' } ] );
    is_deeply( $plan->buckets, { delete => 2 }, 'two delete changes' );
    my ($ana, $bob) = @{ $plan->changes };
    like( $ana->{line}, qr/res\.users 10 \(ana\@acme\.example\): delete; has never signed in; its partner 3 \(Ana P\) stays.*linked employee 51 \(Ana E\).*there is no revert/, 'the plan: never signed in, the partner that stays, the employee, no revert' );
    like( $bob->{line}, qr/has signed in \(latest 2026-10-02 10:00:00, 2 log row/, 'a user who signed in says so, with the log rows' );
    is_deeply( $ana->{before}, { login => 'ana@acme.example', name => 'Ana', active => 1, partner_id => [ 3, 'Ana P' ] }, 'the before-image of the user is on the change' );
    is( scalar @{ $f->object_calls('unlink') }, 0, 'planning deleted nothing' );
    my ( $res, $dir ) = go( $f, $plan );
    my $h = $res->to_hash;
    is( $h->{counts}{done}, 2, 'both deleted' );
    ok( !$f->record( 'res.users', 10 ) && !$f->record( 'res.users', 11 ), 'the users are gone' );
    ok( $f->record( 'res.partner', 3 ), 'the partner stays' );
    like( $h->{custom}[0]{returned}{says}, qr/res\.users 10 \(ana\@acme\.example\) deleted; partner 3 \(Ana P\) is left behind/, 'the result names the partner left behind' );
    is( $h->{custom}[0]{returned}{partner_left}{id}, 3, 'and carries it' );
    is( $h->{verified}, 2, 'each delete is read back' ) if exists $h->{verified};
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    is( scalar( grep { $_->{action} eq 'hold' && $_->{bucket} eq 'irreversible' } @{ $undo->changes } ), 2, 'revert holds both: there is none' );

    # Odoo's refusal is per row: the row after it goes on, with no --continue-on-error
    my $f2 = user_fake();
    my $p2 = run_op( $f2, 'core.user', records => [ { action => 'delete', login => 'locked@acme.example' }, { action => 'delete', login => 'cy@acme.example' } ] );
    my ( $r2 ) = go( $f2, $p2 );
    my $h2 = $r2->to_hash;
    is( $h2->{counts}{failed}, 1, 'Odoo refused one row' );
    is( $h2->{counts}{done}, 1, 'and the other went on' );
    like( $h2->{failed_changes}[0]{message}, qr/records still depend on it/, 'the refusal is in Odoo\'s words' );
    ok( $f2->record( 'res.users', 12 ) && !$f2->record( 'res.users', 13 ), 'the refused user stays, the next is deleted' );

    # a hold for a login that is not there
    my $p3 = run_op( $f, 'core.user', records => [ { action => 'delete', login => 'nobody' } ] );
    is_deeply( $p3->buckets, { 'unknown-user' => 1 }, 'an unknown login is the hold unknown-user' );

    # the config's own login and the admin user are refused with a code
    for my $case ( [ tester => 'the login this config signs in as' ], [ admin => 'the admin user' ] ) {
        my ( $login, $why ) = @$case;
        my $e = caught { run_op( user_fake(), 'core.user', records => [ { action => 'delete', login => $login } ] ) };
        ok( ref $e && $e->kind eq 'refused' && code_of($e) eq 'protected-user', "delete of $login: refused/protected-user" ) or diag "$e";
        like( "$e", qr/\Q$why\E/, "$login: the message says why" );
        ok( length( $e->fix // '' ), "$login: with a fix line" );
    }
    # the admin is found by base.user_admin even when it is not id 2
    my $f4 = user_fake();
    $f4->{data}{'ir.model.data'}{1}{res_id} = 13;
    my $e4 = caught { run_op( $f4, 'core.user', records => [ { action => 'delete', login => 'cy@acme.example' } ] ) };
    is( ref $e4 && code_of($e4), 'protected-user', 'the user base.user_admin names is protected whatever its id' );
}

# ---- P-4: rules and access rows on an existing group --------------------------------------------------------------
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub m2m ($rel) { { type => 'many2many', relation => $rel } }
sub access_fake ( $series, %opt ) {
    my %fields = (
        'res.groups' => { name => $c->(), display_name => $c->(), implied_ids => m2m('res.groups'),
            ( $series >= 19 ? ( privilege_id => $m2o->('res.groups.privilege') ) : ( category_id => $m2o->('ir.module.category') ) ) },
        'ir.module.category' => { name => $c->() },
        ( $series >= 19 ? ( 'res.groups.privilege' => { name => $c->(), category_id => $m2o->('ir.module.category') } ) : () ),
        'ir.model'        => { model => $c->(), name => $c->() },
        'ir.model.data'   => { module => $c->(), name => $c->(), model => $c->(), res_id => $i->(), noupdate => $b->() },
        'ir.model.access' => { name => $c->(), model_id => $m2o->('ir.model'), group_id => $m2o->('res.groups'), active => $b->(), map { ( "perm_$_" => $b->() ) } qw(read create write unlink) },
        'ir.rule' => { name => $c->(), model_id => $m2o->('ir.model'), domain_force => $c->(), groups => m2m('res.groups'), active => $b->(), map { ( "perm_$_" => $b->() ) } qw(read create write unlink) },
        'hr.payslip.line' => { name => $c->() },
        'res.users' => { login => $c->() },
    );
    my $f = Odoo::Test::FakeOdoo->new(
        series => $series, fields => \%fields, secrets => { tester => 'k' },
        records => {
            'res.groups' => [ { id => 10, name => 'Internal User', display_name => 'User types / Internal User' }, { id => 20, name => 'Officer', display_name => 'Payroll / Officer' } ],
            'res.users'  => [ { id => 2, login => 'tester' } ],
            'ir.model'   => [ { id => 1, model => 'hr.payslip.line', name => 'hr.payslip.line' } ],
            'ir.model.data' => [
                { module => 'base', name => 'group_user', model => 'res.groups', res_id => 10 },
                { module => 'hr_payroll', name => 'group_hr_payroll_user', model => 'res.groups', res_id => 20 },
            ],
        },
    );
    $f->{keys}{tester}{k} = 1;
    $f->{methods}{'ir.module.category.check_access_rights'} = sub ( $fk, $args, $kw ) {
        return 1 if !$opt{deny_category};
        die Odoo::Error->new( kind => 'fault', message => "You are not allowed to create 'Application' (ir.module.category) records.\n\nNo group currently allows this operation.", fault_class => 'odoo.exceptions.AccessError' ) if $kw->{raise_exception};
        return 0;
    };
    for my $m ( 'ir.model.access', 'ir.rule', 'res.groups' ) {
        $f->{methods}{"$m.unlink"} = sub ( $fk, $args, $kw ) {
            for my $id ( @{ $args->[0] } ) {
                delete $fk->{data}{$m}{$id};
                for my $d ( values %{ $fk->{data}{'ir.model.data'} // {} } ) { delete $fk->{data}{'ir.model.data'}{ $d->{id} } if $d->{model} eq $m && $d->{res_id} == $id }
            }
            return 1;
        };
    }
    return $f;
}
sub rows ( $fake, $model ) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
my $grole = <<'YAML';
role: payslip-read-all
group: hr_payroll.group_hr_payroll_user
access:
  - { model: hr.payslip.line, read: true }
rules:
  - { label: read-all-lines, model: hr.payslip.line, domain: "[(1, '=', 1)]", create: false, write: false, unlink: false }
YAML
for my $series ( 16, 18, 19 ) {
    spew( "$tmp/grole.yaml", $grole );
    my $f = access_fake($series);
    my $plan = run_op( $f, 'core.access', file => "$tmp/grole.yaml" );
    my %by = %{ $plan->buckets };
    is_deeply( \%by, { unchanged => 1, 'access-create' => 1, 'rule-create' => 1, 'xmlid-create' => 2 }, "$series: the group is one unchanged line, the access row and the rule are made" ) or diag explain \%by;
    my ($g) = grep { $_->{bucket} eq 'unchanged' } @{ $plan->changes };
    is( scalar( grep { !$_->{support} } @{ $plan->changes } ), 3, "$series: three counted changes: the group line, the access row, the rule" );
    like( $g->{reason}, qr/hr_payroll\.group_hr_payroll_user \(Payroll \/ Officer, res\.groups 20\)/, "$series: the plan names the group by xml id and display name" );
    ok( !( grep { ( $_->{model} // '' ) eq 'res.groups' && $_->{action} =~ /create|write|unlink/ } @{ $plan->changes } ), "$series: no change to a group" );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $plan, dir => do { my $d = sprintf '%s/runs/%04d', $tmp, ++$n; mkdir $d; $d } );
    ok( $res->ok, "$series: applied" ) or diag explain $res->to_hash;
    my ($acc) = grep { $_->{name} eq 'oom:payslip-read-all:hr.payslip.line' } @{ rows( $f, 'ir.model.access' ) };
    my $gid = ref $acc->{group_id} ? $acc->{group_id}[0] : $acc->{group_id};
    is( $gid, 20, "$series: the access row is on the existing group" );
    my ($rule) = @{ rows( $f, 'ir.rule' ) };
    is_deeply( [ sort @{ $rule->{groups} } ], [20], "$series: the rule is on the existing group" );
    is( scalar @{ rows( $f, 'res.groups' ) }, 2, "$series: no group was made" );
    is_deeply( run_op( $f, 'core.access', file => "$tmp/grole.yaml" )->buckets, { unchanged => 3 }, "$series: a re-run is quiet" );

    # another role on the same group: its rows are not this role's to remove
    spew( "$tmp/grole2.yaml", "role: other\ngroup: hr_payroll.group_hr_payroll_user\naccess:\n  - { model: hr.payslip.line, read: true, write: true }\n" );
    Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), run_op( $f, 'core.access', file => "$tmp/grole2.yaml" ), dir => do { my $d = sprintf '%s/runs/%04d', $tmp, ++$n; mkdir $d; $d } );
    my $again = run_op( $f, 'core.access', file => "$tmp/grole.yaml" );
    is_deeply( $again->buckets, { unchanged => 3 }, "$series: the first role does not remove the second role's rows on the group" ) or diag explain $again->buckets;

    # the revert removes the rows and rules, never the group
    my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($f), $res->to_hash->{journal} );
    my $rdir = sprintf '%s/runs/%04d', $tmp, ++$n; mkdir $rdir;
    my $ru = Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $rev, dir => $rdir );
    ok( $ru->ok, "$series: the revert applied" ) or diag explain $ru->to_hash;
    ok( $f->record( 'res.groups', 20 ), "$series: the group is still there" );
    ok( !( grep { $_->{name} eq 'oom:payslip-read-all:hr.payslip.line' } @{ rows( $f, 'ir.model.access' ) } ), "$series: the role's access row is gone" );
    is( scalar @{ rows( $f, 'ir.rule' ) }, 0, "$series: and its rule" );
    ok( ( grep { $_->{name} eq 'oom:other:hr.payslip.line' } @{ rows( $f, 'ir.model.access' ) } ), "$series: the other role's row stays" );

    # a group the instance lacks is refused by name
    spew( "$tmp/gmiss.yaml", "role: nope\ngroup: hr_payroll.group_nothing\naccess:\n  - { model: hr.payslip.line, read: true }\n" );
    my $e = caught { run_op( $f, 'core.access', file => "$tmp/gmiss.yaml" ) };
    ok( ref $e && $e->kind eq 'config' && $e->message =~ /group hr_payroll\.group_nothing does not exist on this instance/, "$series: an unknown group is refused by name" ) or diag "$e";
    # name and implied beside group are a file error
    spew( "$tmp/gname.yaml", "role: nm\ngroup: hr_payroll.group_hr_payroll_user\nname: Renamed\n" );
    my $e5 = caught { run_op( $f, 'core.access', file => "$tmp/gname.yaml" ) };
    like( "$e5", qr/name belongs to a group the role creates/, "$series: name beside group is refused" );
    spew( "$tmp/gimp.yaml", "role: im\ngroup: hr_payroll.group_hr_payroll_user\nimplied: [base.group_user]\n" );
    my $e6 = caught { run_op( $f, 'core.access', file => "$tmp/gimp.yaml" ) };
    like( "$e6", qr/implied belongs to a group the role creates/, "$series: implied beside group is refused" );
}

# category refusal (filing 2026-10-27): an administrator cannot make a group category; the plan quotes Odoo and says what to do
for my $series ( 16, 18 ) {
    spew( "$tmp/own.yaml", "role: lazy\nname: lazy group\naccess:\n  - { model: hr.payslip.line, read: true }\n" );
    my $f = access_fake( $series, deny_category => 1 );
    my $plan = run_op( $f, 'core.access', file => "$tmp/own.yaml" );
    my ($note) = grep { /cannot be created by this user/ } @{ $plan->to_hash->{notes} };
    ok( $note, "$series: the plan says the category cannot be made" );
    like( $note // '', qr/Odoo says 'You are not allowed to create 'Application' \(ir\.module\.category\) records\. No group currently allows this operation\.'/, "$series: and quotes Odoo's words" );
    like( $note // '', qr/a module's data file/, "$series: with the fix" );
}

done_testing;
