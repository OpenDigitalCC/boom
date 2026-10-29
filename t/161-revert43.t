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
use Odoo::Ops::Journal;
use Odoo::Ops::PlanPrint;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Template;

# revert-43 (docs/specs/revert-43.md): a revert that cannot happen or would harm is said before it is made, and the
# records Odoo makes alongside an import or a send are named.
#   R-1 the default user template: a revert that puts groups back on it is refused; a forward write states the count
#   R-2 a journal's hash seal: the revert of turning it on is held once a hashed entry exists
#   R-3 the payslip undo on a payslip with an entry carries the fact
#   R-4 records made beside a create (core.import), beside a wizard (survey.invite), and the overtime of an attendance

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $int  = sub { { type => 'integer', store => 1 } };
my $char = sub { { type => 'char', store => 1 } };
my $bool = sub { { type => 'boolean', store => 1 } };
my $m2o  = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
my $m2m  = sub ($rel) { { type => 'many2many', relation => $rel, store => 1 } };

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
sub revert ( $fake, $dir ) { return Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" ) }
sub effects_text ($plan) { join "\n", map { $_->{effect} } map { @$_ } values %{ $plan->effects } }
sub notes ($plan) { join "\n", @{ $plan->notes } }

# ---- the new keys in a behaviour file -----------------------------------------------------------------------------------
{
    mkdir "$tmp/behaviours";
    my $put = sub ( $text ) {
        mkdir "$tmp/behaviours/m.x";
        open my $fh, '>', "$tmp/behaviours/m.x/18.yaml" or die $!;
        print {$fh} $text;
        close $fh;
    };
    my $load = sub { Odoo::Ops::Behaviour->load( model => 'm.x', series => 18, dirs => ["$tmp/behaviours"] ) };
    $put->("model: m.x\nseries: 18\neffects:\n- on: create\n  effect: e\n  evidence: v\n  creates:\n  - model: res.partner\n    link: p_id\n  - model: resource.resource\n    removed_with: record\n  creates_evidence: v\n");
    my $b = $load->();
    is_deeply( [ $b->side_creates ], [ { model => 'res.partner', link => 'p_id' }, { model => 'resource.resource', removed_with => 'record' } ], 'side_creates lists the effect on create' );
    my %bad = (
        'creates on a write effect' => "effects:\n- on: write\n  effect: e\n  evidence: v\n  creates:\n  - model: res.partner\n  creates_evidence: v\n",
        'creates without evidence'  => "effects:\n- on: create\n  effect: e\n  evidence: v\n  creates:\n  - model: res.partner\n",
        'removed_with not record'   => "effects:\n- on: create\n  effect: e\n  evidence: v\n  creates:\n  - model: res.partner\n    removed_with: always\n  creates_evidence: v\n",
        'a guard with no message'   => "guards:\n- field: f\n  value: false\n  refused_when: { model: a.b, domain: [] }\n  evidence: v\n",
        'a guard with no domain'    => "guards:\n- field: f\n  value: false\n  refused_when: { model: a.b }\n  message: m\n  evidence: v\n",
        'undo_when with no undo'    => "actions:\n- method: a\n  evidence: v\n  undo_when: { field: f, note: n }\n",
        'undo_when with no note'    => "actions:\n- method: a\n  undo: b\n  evidence: v\n  undo_when: { field: f }\n- method: b\n  evidence: v\n",
    );
    for my $k ( sort keys %bad ) {
        $put->( "model: m.x\nseries: 18\n$bad{$k}" );
        like( caught { $load->() }, qr/behaviour .*18\.yaml: /, "$k is refused as config" );
    }
    rmdir "$tmp/behaviours/m.x" if 0;
}

# ---- R-1: the default user template ------------------------------------------------------------------------------------
sub user_fake (%o) {
    my $series = $o{series} // 18;
    my $gf = $series >= 19 ? 'group_ids' : 'groups_id';
    my @groups = ( [ 1, 'Internal User' ], [ 2, 'Settings' ], [ 3, 'Technical Features' ], [ 4, 'Export' ], [ 5, 'Contact Creation' ] );
    return Odoo::Test::FakeOdoo->new(
        series => $series,
        fields => {
            'res.users' => { id => $int->(), login => $char->(), name => $char->(), display_name => $char->(), active => $bool->(), share => $bool->(), $gf => $m2m->('res.groups') },
            'res.groups' => { id => $int->(), name => $char->(), display_name => $char->() },
            'ir.model.data' => { id => $int->(), module => $char->(), name => $char->(), model => $char->(), res_id => $int->() },
        },
        records => {
            'res.groups' => [ map { { id => $_->[0], name => $_->[1], display_name => $_->[1] } } @groups ],
            'ir.model.data' => [
                { module => 'base', name => 'default_user', model => 'res.users', res_id => 10 },
                { module => 'base', name => 'group_user', model => 'res.groups', res_id => 1 },
                { module => 'base', name => 'group_system', model => 'res.groups', res_id => 2 },
                { module => 'base', name => 'group_no_one', model => 'res.groups', res_id => 3 },
                { module => 'base', name => 'group_allow_export', model => 'res.groups', res_id => 4 },
                { module => 'base', name => 'group_partner_manager', model => 'res.groups', res_id => 5 },
            ],
            'res.users' => [
                { id => 10, login => 'default', name => 'Default User Template', display_name => 'Default User Template', active => 0, share => 0, $gf => [ 1, 2, 3, 4 ] },
                { id => 11, login => 'ann', name => 'Ann', display_name => 'Ann', active => 1, share => 0, $gf => [1] },
                { id => 12, login => 'bob', name => 'Bob', display_name => 'Bob', active => 1, share => 0, $gf => [1] },
                { id => 13, login => 'cat', name => 'Cat', display_name => 'Cat', active => 1, share => 0, $gf => [1] },
                { id => 14, login => 'dan', name => 'Dan', display_name => 'Dan', active => 1, share => 0, $gf => [] },    # portal-like: not internal
            ],
        },
    );
}
sub groups_of ( $fake, $id, $f = 'groups_id' ) { [ @{ $fake->record( 'res.users', $id )->{$f} } ] }

{
    my $f = user_fake();
    my $info = Odoo::Ops::Template->find( ctx_for($f) );
    is( $info->{id}, 10, 'the template is found by its xml id' );
    is( Odoo::Ops::Template->internal_users( ctx_for($f), $info ), 3, 'three internal users would receive an added group (the template is not one of them)' );

    # a forward write adding a group to the template: stated with the count, not refused
    my $plan = run_op( $f, 'core.user', records => [ { action => 'groups', login => 'default', add => ['base.group_partner_manager'] } ] );
    is( $plan->changes->[0]{bucket}, 'groups', 'the forward write is planned' );
    like( effects_text($plan), qr/1 group added to the default user template are given by Odoo to the 3 internal users who exist/, 'the plan states the propagation with the count' );
    my ( $res, $add_dir ) = go( $f, $plan );
    ok( $res->ok, 'the forward write is applied' );
    is_deeply( groups_of( $f, 10 ), [ 1, 2, 3, 4, 5 ], 'the template holds the group now' );

    # an ordinary user's group is no template write: no statement
    my $p2 = run_op( $f, 'core.user', records => [ { action => 'groups', login => 'ann', add => ['base.group_partner_manager'] } ] );
    unlike( effects_text($p2), qr/default user template/, 'a write to an ordinary user states nothing about the template' );
    # a removal from the template states nothing either: it reaches no one
    my $p3 = run_op( $f, 'core.user', records => [ { action => 'groups', login => 'default', remove => ['base.group_no_one'] } ] );
    unlike( effects_text($p3), qr/default user template/, 'taking a group off the template reaches no one, so nothing is stated' );

    # the revert of the addition takes the group off the template again: planned, not refused
    my $undo = revert( $f, $add_dir );
    is( $undo->changes->[0]{bucket}, 'undo-write', 'putting the template back as it was before an addition is planned' );

    # a removal from the template, then its revert: refused, naming the groups and the count
    my ( $rres, $rm_dir ) = go( $f, run_op( $f, 'core.user', records => [ { action => 'groups', login => 'default', remove => [ 'base.group_system', 'base.group_no_one', 'base.group_allow_export' ] } ] ) );
    ok( $rres->ok, 'the removal from the template is applied' );
    is_deeply( groups_of( $f, 10 ), [ 1, 5 ], 'the template lost three groups' );
    my $err = caught { revert( $f, $rm_dir ) };
    isa_ok( $err, 'Odoo::Error' );
    is( $err->kind, 'refused', 'the revert is refused' );
    is( $err->code, 'template-groups-propagate', '... as template-groups-propagate' );
    like( $err->message, qr/write 3 groups back onto the default user template/, '... naming the count of groups' );
    like( $err->message, qr/Settings, Technical Features, Export/, '... and the groups by name' );
    like( $err->message, qr/3 internal users would receive them/, '... and the number of internal users who would receive them' );
    like( $err->fix, qr/add the groups you actually want to the users who need them, explicitly/, '... with the fix' );

    # an ordinary user's removal reverts as it always did
    my ( undef, $ann_dir ) = go( $f, run_op( $f, 'core.user', records => [ { action => 'groups', login => 'bob', add => ['base.group_partner_manager'] } ] ) );
    is( revert( $f, $ann_dir )->changes->[0]{bucket}, 'undo-write', 'an ordinary user is reverted' );

    # the template moved on since: held changed-since, no refusal (the record is no longer as the run left it)
    $f->{data}{'res.users'}{10}{groups_id} = [ 1, 5, 2 ];
    my $moved = eval { revert( $f, $rm_dir ) };
    ok( $moved && $moved->changes->[0]{bucket} eq 'changed-since', 'a template that moved on is held changed-since' ) or diag("$@");
}
{
    # 19 has no template user: nothing is claimed
    my $f19 = user_fake( series => 19 );
    is( Odoo::Ops::Template->find( ctx_for($f19) ), undef, 'Odoo 19 has no template to find' );
    # no template row on 18: nothing is claimed either
    my $f = user_fake();
    $f->{data}{'ir.model.data'}{1}{name} = 'something_else';
    is( Odoo::Ops::Template->find( ctx_for($f) ), undef, 'an instance whose xml id does not resolve is not guessed at by name' );
}
{
    # the shipped behaviour files say it, for 16 and 18, with the evidence
    for my $s ( 16, 18 ) {
        my $b = Odoo::Ops::Behaviour->load( model => 'res.users', series => $s );
        my $e = $b->record_effect('default-user-template');
        ok( $e && $e->{effect} =~ /given by Odoo to every internal user/ && $e->{evidence} =~ /source $s\.0 res_users\.write/, "res.users $s records the propagation with its source" );
    }
    # a 16 instance is covered as well
    my $f16 = user_fake( series => 16 );
    my $info = Odoo::Ops::Template->find( ctx_for($f16) );
    is( $info && $info->{field}, 'groups_id', 'the template is found on 16' );
}

# ---- R-2: a journal's hash seal --------------------------------------------------------------------------------------
sub journal_fake ($series) {
    my %move = ( id => $int->(), name => $char->(), display_name => $char->(), journal_id => $m2o->('account.journal'), state => $char->() );
    $move{secure_sequence_number} = $int->() if $series < 18;
    if ( $series >= 18 ) { $move{inalterable_hash} = $char->(); $move{restrict_mode_hash_table} = $bool->() }
    return Odoo::Test::FakeOdoo->new(
        series => $series,
        fields => {
            'account.journal' => { id => $int->(), code => $char->(), name => $char->(), display_name => $char->(), active => $bool->(), restrict_mode_hash_table => $bool->() },
            'account.move' => \%move,
        },
        records => {
            'account.journal' => [
                { id => 1, code => 'SAL', name => 'Sales', display_name => 'Sales', restrict_mode_hash_table => JSON::PP::false },
                { id => 2, code => 'PUR', name => 'Purchases', display_name => 'Purchases', restrict_mode_hash_table => JSON::PP::false },
            ],
        },
    );
}
for my $series ( 16, 18 ) {
    my $f = journal_fake($series);
    my $on = sub ( $code ) { go( $f, run_op( $f, 'core.import', model => 'account.journal', key => ['code'], on_match => 'overwrite', records => [ { code => $code, restrict_mode_hash_table => JSON::PP::true } ] ) ) };
    my ( undef, $d1 ) = $on->('SAL');
    my ( undef, $d2 ) = $on->('PUR');
    ok( $f->record( 'account.journal', 1 )->{restrict_mode_hash_table}, "$series: the seal is on for both journals" );
    # a sealed entry in journal 1 only; a posted entry with no seal in journal 2; a draft entry in journal 1
    if ( $series < 18 ) {
        $f->insert( 'account.move', { id => 1, name => 'INV/1', journal_id => 1, state => 'posted', secure_sequence_number => 3 } );
        $f->insert( 'account.move', { id => 2, name => 'BILL/1', journal_id => 2, state => 'posted', secure_sequence_number => 0 } );
    }
    else {
        $f->insert( 'account.move', { id => 1, name => 'INV/1', journal_id => 1, state => 'posted', inalterable_hash => 'abc', restrict_mode_hash_table => JSON::PP::true } );
        $f->insert( 'account.move', { id => 2, name => 'BILL/1', journal_id => 2, state => 'posted', restrict_mode_hash_table => JSON::PP::true } );
    }
    my $u1 = revert( $f, $d1 );
    my ($h) = @{ $u1->changes };
    is( $h->{action}, 'hold', "$series: the revert of the seal on a journal with a sealed entry is held" );
    is( $h->{bucket}, 'refused-by-odoo', "$series: ... as refused-by-odoo" );
    my $label = $series < 18 ? 'Lock Posted Entries with Hash' : 'Secure Posted Entries with Hash';
    like( $h->{reason}, qr/Odoo refuses this: "You cannot modify the field \Q$label\E of a journal that already has accounting entries\."/, "$series: ... in Odoo's own words" );
    like( $h->{reason}, qr/account\.journal 1/, "$series: ... naming the journal" );
    my $u2 = revert( $f, $d2 );
    is( $u2->changes->[0]{bucket}, 'undo-write', "$series: a journal with no sealed entry is reverted" );
    my $b = Odoo::Ops::Behaviour->load( model => 'account.journal', series => $series );
    my ($g) = $b->guards;
    like( $g->{message}, qr/\Q$label\E/, "$series: the behaviour file records the refusal" );
    like( $g->{evidence}, qr/source $series\.0 account_journal\.write/, "$series: ... with its source" );
}

# ---- R-3: the payslip undo on a payslip with an entry ---------------------------------------------------------------
{
    my $f = Odoo::Test::FakeOdoo->new(
        series => 18,
        fields => {
            'hr.payslip' => { id => $int->(), name => $char->(), display_name => $char->(), state => $char->(), move_id => $m2o->('account.move') },
            'account.move' => { id => $int->(), name => $char->() },
            'ir.module.module' => { id => $int->(), name => $char->(), state => $char->() },
            'ir.model' => { id => $int->(), model => $char->(), transient => $bool->() },
        },
        records => {
            'hr.payslip' => [
                { id => 1, name => 'SLIP/1', display_name => 'SLIP/1', state => 'verify', move_id => 5 },
                { id => 2, name => 'SLIP/2', display_name => 'SLIP/2', state => 'verify' },
            ],
            'account.move' => [ { id => 5, name => 'PAY/1' } ],
            'ir.module.module' => [ { name => 'payroll', state => 'installed' } ],
        },
        methods => { 'hr.payslip.action_payslip_done' => sub ( $fake, $margs, $kw ) { $fake->{data}{'hr.payslip'}{ $margs->[0][0] }{state} = 'done'; JSON::PP::true } },
    );
    my %line;
    for my $id ( 1, 2 ) {
        my ( undef, $dir ) = go( $f, run_op( $f, 'core.action', model => 'hr.payslip', record => $id, method => 'action_payslip_done' ) );
        my $u = revert( $f, $dir );
        my ($c) = grep { $_->{bucket} eq 'undo-action' } @{ $u->changes };
        $line{$id} = $c->{line};
        is( $c->{vals}{method}, 'action_payslip_draft', "payslip $id: the undo is still action_payslip_draft" );
    }
    like( $line{1}, qr/this payslip has a journal entry \(move_id\)\..*leaves the entry in place.*Odoo refuses the write as an access error naming the rule.*that instance's configuration, not the payroll module/, 'a payslip with an entry: the undo line says what an instance with locking rules does' );
    unlike( $line{2}, qr/journal entry/, 'a payslip without an entry carries no such note' );
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.payslip', series => 18 );
    like( $b->action('action_payslip_draft')->{evidence}, qr/ir\.rule 477 to 480 are global, write and unlink, with no ir\.model\.data row/, 'the behaviour file holds the evidence of what the rules are' );
}

# ---- R-4: the records Odoo makes beside a create -----------------------------------------------------------------------
sub hr_fake (%o) {
    my $series = $o{series} // 18;
    my %emp = ( id => $int->(), name => $char->(), display_name => $char->(), active => $bool->(), create_uid => $m2o->('res.users'), resource_id => $m2o->('resource.resource') );
    $emp{work_contact_id} = $m2o->('res.partner') if $series >= 18;
    my %fields = (
        'hr.employee' => \%emp,
        'res.partner' => { id => $int->(), name => $char->(), display_name => $char->(), active => $bool->(), create_uid => $m2o->('res.users') },
        'resource.resource' => { id => $int->(), name => $char->(), display_name => $char->(), active => $bool->(), create_uid => $m2o->('res.users') },
        'hr.attendance' => { id => $int->(), employee_id => $m2o->('hr.employee'), check_in => $char->(), display_name => $char->(), create_uid => $m2o->('res.users') },
        'hr.attendance.overtime' => { id => $int->(), employee_id => $m2o->('hr.employee'), display_name => $char->(), duration => $int->(), create_uid => $m2o->('res.users') },
        'ir.model' => { id => $int->(), model => $char->(), transient => $bool->() },
    );
    return Odoo::Test::FakeOdoo->new(
        series => $series, fields => \%fields,
        records => {
            'res.partner' => [ { id => 1, name => 'Company', display_name => 'Company', create_uid => 2 } ],
            'ir.model' => [ map { { model => $_, transient => 0 } } qw(res.partner resource.resource hr.attendance.overtime) ],
        },
        methods => {
            'hr.employee.create' => sub ( $fake, $margs, $kw ) {
                my $v   = $margs->[0];
                my $rid = $fake->_create( 'resource.resource', { name => $v->{name}, display_name => $v->{name} } );
                my %extra = ( resource_id => $rid );
                $extra{work_contact_id} = $fake->_create( 'res.partner', { name => $v->{name}, display_name => $v->{name} } ) if $series >= 18;
                return $fake->_create( 'hr.employee', { %$v, display_name => $v->{name}, %extra } );
            },
            'hr.attendance.create' => sub ( $fake, $margs, $kw ) {
                my $v  = $margs->[0];
                my $id = $fake->_create( 'hr.attendance', { %$v, display_name => "att $v->{employee_id}" } );
                $fake->_create( 'hr.attendance.overtime', { employee_id => $v->{employee_id}, display_name => 'overtime', duration => 2 } );
                return $id;
            },
        },
    );
}

{
    my $f = hr_fake();
    my $plan = run_op( $f, 'core.import', model => 'hr.employee', key => ['name'], records => [ { name => 'Ann Lee' }, { name => 'Bob Ray' } ] );
    ok( ( grep { $_ eq 'search_read' } @{ $plan->scope->{'res.partner'} // [] } ) && ( grep { $_ eq 'search_read' } @{ $plan->scope->{'ir.model'} // [] } ),
        'the apply scope names the reads that find what the rows brought into being' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'two employees imported' );
    my @alongside = grep { $_->{kind} eq 'made alongside' } @{ $res->custom };
    is( scalar @alongside, 2, 'the summary names what each created row brought into being' );
    is_deeply( [ map { { %$_ } } @{ $alongside[0]{created} } ],
        [ { model => 'res.partner', id => 2, name => 'Ann Lee', state => undef }, { model => 'resource.resource', id => 1, name => 'Ann Lee', state => undef, goes_with_record => JSON::PP::true } ],
        'the first row made its own contact and resource' );
    is( $alongside[1]{created}[0]{id}, 3, 'the second row is given its own contact, not the first one' );
    my ( $h, $changes ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    is_deeply( [ map { $_->{created}[0]{model} } grep { $_->{action} eq 'create' } @$changes ], [ 'res.partner', 'res.partner' ], 'the journal keeps created on each change' );
    is( scalar( () = Odoo::Ops::PlanPrint::journal_made_lines("$dir/journal.jsonl") ), 6, 'oom-ops show lists them under the change' );

    my $undo = revert( $f, $dir );
    my @unl = grep { $_->{bucket} eq 'undo-create' } @{ $undo->changes };
    is( scalar @unl, 2, 'both employees are unlinked by the revert' );
    my $fx = join "\n", map { $_->{effect} } @{ $unl[0]{effects} // [] };
    like( $fx, qr/Odoo made res\.partner 3 \(Bob Ray\) when it made this row; the revert does not remove it/, 'the revert lists the contact as left behind' );
    unlike( $fx, qr/resource\.resource/, '... and not the resource, which Odoo deletes with the employee' );
    like( notes($undo), qr/Odoo made res\.partner 3, 2 while the run's actions ran; the revert plans no change to them/, 'the notes name them as well' );
    ok( !( grep { ( $_->{model} // '' ) eq 'res.partner' } @{ $undo->changes } ), 'no change to a contact is planned' );

    # an import that is all updates or holds makes nothing alongside
    my ( $r2 ) = go( $f, run_op( $f, 'core.import', model => 'hr.employee', key => ['name'], records => [ { name => 'Ann Lee' } ] ) );
    ok( !( grep { $_->{kind} eq 'made alongside' } @{ $r2->custom } ), 'a re-run that creates nothing names nothing' );
}
{
    # 16: only the resource is made, and Odoo deletes it with the employee, so a revert has nothing to list
    my $f = hr_fake( series => 16 );
    my ( $res, $dir ) = go( $f, run_op( $f, 'core.import', model => 'hr.employee', key => ['name'], records => [ { name => 'Cy Dee' } ] ) );
    my ($a) = grep { $_->{kind} eq 'made alongside' } @{ $res->custom };
    is_deeply( [ map { $_->{model} } @{ $a->{created} } ], ['resource.resource'], '16: the resource is named' );
    my $undo = revert( $f, $dir );
    ok( !@{ $undo->changes->[0]{effects} // [] }, '16: the revert lists nothing left behind' );
    ok( !$undo->notes || notes($undo) !~ /Odoo made/, '16: ... and has no note about it' );
}
{
    # an attendance makes overtime rows
    my $f = hr_fake();
    my ( undef, $ed ) = go( $f, run_op( $f, 'core.import', model => 'hr.employee', key => ['name'], records => [ { name => 'Eve Fox' } ] ) );
    my ( $res, $dir ) = go( $f, run_op( $f, 'core.import', model => 'hr.attendance', key => [ 'employee_id', 'check_in' ], records => [ { employee_id => 'Eve Fox', check_in => '2026-10-20 08:00:00' } ] ) );
    ok( $res->ok, 'an attendance imported' ) or diag( join "\n", map { $_->{message} } @{ $res->to_hash->{failed_changes} } );
    my ($a) = grep { $_->{kind} eq 'made alongside' } @{ $res->custom };
    is_deeply( [ map { "$_->{model} $_->{id}" } @{ $a->{created} } ], ['hr.attendance.overtime 1'], 'the overtime row the attendance brought into being is named' );
    my $undo = revert( $f, $dir );
    like( join( "\n", map { $_->{effect} } @{ $undo->changes->[0]{effects} } ), qr/Odoo made hr\.attendance\.overtime 1 \(overtime\) when it made this row; the revert does not remove it/, 'the revert lists the overtime as left behind' );
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.attendance', series => 18 );
    is_deeply( [ map { $_->{model} } $b->side_creates ], ['hr.attendance.overtime'], 'the shipped hr.attendance file names the overtime' );
}
{
    # the shipped files
    my $e18 = Odoo::Ops::Behaviour->load( model => 'hr.employee', series => 18 );
    is_deeply( [ map { $_->{model} } $e18->side_creates ], [ 'res.partner', 'resource.resource' ], 'hr.employee 18 names the contact and the resource' );
    my $e16 = Odoo::Ops::Behaviour->load( model => 'hr.employee', series => 16 );
    ok( $e16->known && $e16->series == 16, 'hr.employee has a 16 file' );
    is_deeply( [ map { $_->{model} } $e16->side_creates ], ['resource.resource'], '... naming the resource only' );
}

# ---- R-4: the interview invitation --------------------------------------------------------------------------------------
{
    my $f = Odoo::Test::FakeOdoo->new(
        series => 18,
        fields => {
            'hr.applicant' => { id => $int->(), partner_name => $char->(), display_name => $char->(), response_ids => { type => 'one2many', relation => 'survey.user_input', store => 1 } },
            'survey.invite' => { id => $int->(), survey_id => $int->(), applicant_id => $int->(), partner_ids => $m2m->('res.partner'), create_uid => $m2o->('res.users') },
            'survey.user_input' => { id => $int->(), display_name => $char->(), email => $char->(), create_uid => $m2o->('res.users') },
            'mail.mail' => { id => $int->(), display_name => $char->(), create_uid => $m2o->('res.users') },
            'res.partner' => { id => $int->(), name => $char->() },
            'ir.model' => { id => $int->(), model => $char->(), transient => $bool->() },
            'ir.module.module' => { id => $int->(), name => $char->(), state => $char->() },
        },
        records => {
            'hr.applicant' => [ { id => 7, partner_name => 'Una Vee', display_name => 'Una Vee' } ],
            'res.partner' => [ { id => 1, name => 'Una Vee' } ],
            'ir.model' => [ { model => 'survey.user_input', transient => 0 }, { model => 'mail.mail', transient => 0 }, { model => 'survey.invite', transient => 1 } ],
            'ir.module.module' => [ map { { name => $_, state => 'installed' } } qw(hr_recruitment hr_recruitment_survey survey) ],
        },
        methods => {
            'survey.invite.create' => sub ( $fake, $margs, $kw ) { $fake->_create( 'survey.invite', { %{ $margs->[0] } } ) },
            'survey.invite.action_invite' => sub ( $fake, $margs, $kw ) {
                my $aid = $fake->_create( 'survey.user_input', { display_name => 'Una Vee answer', email => 'una@example.com' } );
                $fake->{data}{'hr.applicant'}{7}{response_ids} = [$aid];
                $fake->_create( 'mail.mail', { display_name => 'Interview' } );
                return { type => 'ir.actions.act_window_close' };
            },
        },
    );
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.applicant', series => 18 );
    my $w = $b->wizard( 'survey.invite', 'action_invite' );
    ok( $w, 'hr.applicant lists the Send Interview window' );
    is( $b->action('action_send_survey')->{wizard}, 'survey.invite', '... as the wizard action_send_survey answers with' );
    my $plan = run_op( $f, 'core.wizard', model => 'survey.invite', for => 'hr.applicant', records => '7', method => 'action_invite', values => { survey_id => 3, applicant_id => 7, partner_ids => [ [ 6, 0, [1] ] ] } );
    my $line = $plan->changes->[0]{line};
    like( $line, qr/"default_applicant_id":7/, 'no hand-built context: the applicant is set from the record' );
    like( $line, qr/"default_email_layout_xmlid":"mail\.mail_notification_light"/, '... and the layout the button sets' );
    like( $line, qr/creates: survey\.user_input, mail\.mail/, 'the plan line says which models are looked in' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'the invitation is applied' ) or diag( join "\n", map { $_->{message} } @{ $res->to_hash->{failed_changes} } );
    is_deeply( [ map { "$_->{model} $_->{id}" } @{ $res->custom->[0]{created} } ], [ 'survey.user_input 1', 'mail.mail 1' ], 'the answer record and the mail are named' );
    my $undo = revert( $f, $dir );
    my ($hold) = grep { $_->{bucket} eq 'irreversible' } @{ $undo->changes };
    like( $hold->{reason}, qr/Odoo made survey\.user_input 1 \(Una Vee answer\), mail\.mail 1 \(Interview\) when it ran; the revert does not remove it/, 'the revert lists them as left behind' );

    my $s = Odoo::Ops::Behaviour->load( model => 'survey.survey', series => 18 );
    is_deeply( [ map { $_->{model} } $s->creates( $s->wizard( 'survey.invite', 'action_invite' ) ) ], [ 'survey.user_input', 'mail.mail' ], 'survey.survey lists the same two' );
}

done_testing;
