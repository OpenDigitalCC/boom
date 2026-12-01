use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use utf8;
use Test::More;
use Encode ();
use File::Temp qw(tempdir);
use IPC::Open3 qw(open3);
use Symbol qw(gensym);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Utf8;

# docs/specs/fields-43.md: D-1 text from the command line reaches Odoo as typed; D-2 many2many in core.set and core.make;
# D-3 an empty value that is meant (core.import and core.set); D-4 a refusal is not a missing record; D-5 a required field
# Odoo fills on create; D-6 the URL core.action was answered with.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
mkdir "$tmp/behaviours";
my $reg  = Odoo::Ops::Registry->new;
my $n    = 0;
my $JSON = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? ( $e->code // '' ) : '' }
sub msg_of ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

# ---- D-1: the command line is UTF-8 text, decoded once -------------------------------------------------------------------
{
    my $text = "Zoë – café 😀 x";    # an accent, an en-dash, a letter outside the BMP
    my $bytes = Encode::encode( 'UTF-8', $text );

    my @arg = ( $bytes, 'plain', $text );
    Odoo::Ops::Utf8->start( \@arg );
    is( $arg[0], $text, 'start decodes an argument from UTF-8 bytes' );
    is( $arg[1], 'plain', '... an ASCII one is unchanged' );
    is( $arg[2], $text, '... and one that is already text is not decoded twice' );
    my @bad = ( "caf\xE9" );
    my $e = caught { Odoo::Ops::Utf8->start( \@bad ) };
    is( $e && $e->kind, 'usage', 'an argument that is not UTF-8 is a usage error' );
    like( msg_of($e), qr/argument 1 is not valid UTF-8/, '... naming its position' );

    # the whole path: oom-ops --set to the fake, the plan, the apply, and the answer back, with nothing on stderr
    my $key = "$tmp/key";
    open my $kf, '>', $key or die $!;
    print {$kf} "k\n";
    close $kf;
    chmod 0600, $key;
    my $conf = "$tmp/ops.conf";
    open my $cf, '>', $conf or die $!;
    print {$cf} "url = https://odoo.example\ndb = local16\nlogin = tester\napi_key_file = $key\nruns_dir = $tmp/runs\nallow_writes = 1\nactor = alice\n";
    close $cf;
    local $ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::CliFake';
    local $ENV{OOM_OPS_TEST_STATE}     = "$tmp/fake-state.json";
    local $ENV{PERL5LIB}               = join ':', 'lib', 't/lib', grep { defined } $ENV{PERL5LIB};
    my $oom = sub (@a) {
        my $err = gensym;
        my $pid = open3( my $in, my $out, $err, $^X, 'bin/oom-ops', map { Encode::encode( 'UTF-8', $_ ) } @a );
        close $in;
        my $o = do { local $/; <$out> } // '';
        my $x = do { local $/; <$err> } // '';
        waitpid $pid, 0;
        return ( $o, $x, $? >> 8 );
    };
    my ( $out, $err, $rc ) = $oom->( 'run', 'core.set', '--conf', $conf, '--set', 'model=res.partner', '--set', 'id=1', '--set', "set.name=$text" );
    is( $rc, 0, 'core.set with a title in --set plans' ) or diag $err;
    is( $err, '', '... with nothing on stderr (no "Wide character")' );
    my $shown = Encode::decode( "UTF-8", $out, Encode::FB_CROAK() | Encode::LEAVE_SRC() );
    like( $shown, qr/name 'ACME Ltd' -> '\Q$text\E'/, '... and the plan line shows the typed text, once encoded' );
    my ($plan_path) = $out =~ m{--plan (\S+)};
    ok( $plan_path && -f $plan_path, 'the plan is a file' );
    open my $pf, '<:raw', $plan_path or die $!;
    my $plan = JSON::PP->new->utf8->decode( do { local $/; <$pf> } );
    my ($w) = grep { $_->{action} eq 'write' } @{ $plan->{changes} };
    is( $w->{vals}{name}, $text, 'the plan holds the typed text, not a double encoding' );

    ( $out, $err, $rc ) = $oom->( 'approve', '--conf', $conf, '--plan', $plan_path );
    is( $rc, 0, 'approve' ) or diag "$out$err";
    ( $out, $err, $rc ) = $oom->( 'apply', '--conf', $conf, '--plan', $plan_path );
    is( $rc, 0, 'apply' ) or diag "$out$err";
    unlike( $err, qr/Wide character/, '... no wide character warning' );
    open my $sf, '<:raw', "$tmp/fake-state.json" or die $!;
    my $state = JSON::PP->new->utf8->decode( do { local $/; <$sf> } );
    is( $state->{data}{'res.partner'}{1}{name}, $text, 'the record holds the typed text' );

    ( $out, $err, $rc ) = $oom->( 'run', 'core.get', '--conf', $conf, '--set', 'model=res.partner', '--set', 'id=1', '--set', 'fields=name' );
    unlike( $err, qr/Wide character/, 'a read prints with no wide character warning' );
    is( JSON::PP->new->utf8->decode($out)->{rows}[0]{name}, $text, '... the answer is the text once encoded' );
    ( $out, $err, $rc ) = $oom->( 'run', 'core.get', '--conf', $conf, '--json', '--set', 'model=res.partner', '--set', 'id=1', '--set', 'fields=name' );
    is( JSON::PP->new->utf8->decode($out)->{rows}[0]{name}, $text, '--json too' );
    is( $err, '', '... and quiet' );

    # a name in the error text
    ( $out, $err, $rc ) = $oom->( 'run', 'core.get', '--conf', $conf, '--set', 'model=res.partner', '--set', 'id=1', '--set', 'fields=nöpe' );
    is( $rc, 2, 'a usage error names a field with an accent' );
    like( Encode::decode( 'UTF-8', $err ), qr/no field 'nöpe'/, '... as typed' );

    # not UTF-8
    {
        my $errh = gensym;
        my $pid = open3( my $in, my $o, $errh, $^X, 'bin/oom-ops', 'run', 'core.get', '--conf', $conf, '--set', 'model=res.partner', '--set', "id=1\xE9" );
        close $in;
        my $se = do { local $/; <$errh> };
        waitpid $pid, 0;
        is( $? >> 8, 2, 'an argument that is not UTF-8 exits 2' );
        like( $se, qr/argument 8 is not valid UTF-8/, '... naming it' );
    }
}

# ---- fixtures ------------------------------------------------------------------------------------------------------------
my $c = sub { { type => 'char', store => 1, string => 'Char' } };
my %fields = (
    'x.task' => {
        id => { type => 'integer', store => 1 },
        name => { %{ $c->() }, required => 1 },
        display_name => $c->(),
        stage_id => { type => 'many2one', relation => 'x.stage', store => 1 },
        user_ids => { type => 'many2many', relation => 'res.users', store => 1 },
        tag_ids  => { type => 'many2many', relation => 'x.tag', store => 1 },
        line_ids => { type => 'one2many', relation => 'x.line', store => 1, relation_field => 'task_id' },
    },
    'x.line'  => { id => { type => 'integer', store => 1 }, task_id => { type => 'many2one', relation => 'x.task', store => 1 }, name => $c->(),
        tag_ids => { type => 'many2many', relation => 'x.tag', store => 1 } },
    'x.stage' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'x.tag'   => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(), active => { type => 'boolean', store => 1 } },
    'res.users' => { id => { type => 'integer', store => 1 }, name => $c->(), login => $c->(), display_name => $c->() },
    'hr.employee' => {
        id => { type => 'integer', store => 1 }, name => { %{ $c->() }, required => 1, related => 'resource_id.name', depends => ['resource_id.name'] },
        resource_id => { type => 'many2one', relation => 'resource.resource', store => 1, required => 1, depends => [] },
        company_id  => { type => 'many2one', relation => 'res.company', store => 1, required => 1, related => 'resource_id.company_id', depends => ['resource_id.company_id'] },
        employee_type => { type => 'selection', store => 1, required => 1, depends => [], default => 'employee', selection => [ [ employee => 'Employee' ] ] },
        badge => { %{ $c->() }, required => 1, depends => [] },
        display_name => $c->(),
    },
    'resource.resource' => { id => { type => 'integer', store => 1 }, name => $c->() },
    'res.company' => { id => { type => 'integer', store => 1 }, name => $c->() },
);
sub make_fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'x.stage' => [ { id => 1, name => 'New', display_name => 'New' }, { id => 2, name => 'Done', display_name => 'Done' } ],
            'x.tag'   => [ map { { id => $_->[0], name => $_->[1], display_name => $_->[1], active => ( $_->[2] // 1 ) } } [ 1, 'Red' ], [ 2, 'Green' ], [ 3, 'Blue' ], [ 4, 'Old', 0 ], [ 5, 'blue' ] ],
            'res.users' => [ { id => 2, name => 'Admin', login => 'admin', display_name => 'Admin' }, { id => 7, name => 'Ann', login => 'ann', display_name => 'Ann' } ],
            'x.task'  => [
                { id => 1, name => 'One', stage_id => 1, user_ids => [ 2, 7 ], tag_ids => [ 1, 2 ] },
                { id => 2, name => 'Two', stage_id => 2, user_ids => [], tag_ids => [] },
            ],
        },
        methods => {
            # Odoo defaults the assignee to the creating user, whatever the create is given
            'x.task.create' => sub ( $fake, $margs, $kw ) {
                my $v = { %{ $margs->[0] } };
                $v->{user_ids} = [ [ 6, 0, [2] ] ];
                return $fake->_create( 'x.task', $v );
            },
        },
    );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/behaviours"] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ($fake, $plan) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub revert ($fake, $dir) {
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    my $udir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $udir;
    $undo->save("$udir/plan.json");
    Odoo::Ops::Runs->index_plan( $udir, $undo, now => time, by => 'tester' );
    return ( $undo, $udir );
}
sub change ($plan, $action) { ( grep { $_->{action} eq $action } @{ $plan->changes } )[0] }
sub users ($fake, $id) { $fake->record( 'x.task', $id )->{user_ids} }
sub tags ($fake, $id) { $fake->record( 'x.task', $id )->{tag_ids} }

# ---- D-2: many2many in core.set ------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '[1,3]' );
    my $w = change( $p, 'write' );
    is_deeply( $w->{vals}, { tag_ids => [ [ 6, 0, [ 1, 3 ] ] ] }, 'a JSON list of ids is Odoo\'s replace command' );
    is_deeply( $w->{before}, { tag_ids => [] }, '... with the before-image, the ids the record has' );
    like( $w->{line}, qr/tag_ids \[\] -> \[1, 3\]/, '... and the line shows both sets' );
    my ( $res, $dir ) = go( $f, $p );
    is_deeply( tags( $f, 2 ), [ 1, 3 ], 'applied' );
    is( $res->to_hash->{verified}, 1, '... and read back' );

    $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '1,3' );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', 'the same ids in any order are unchanged' );
    $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '3;1' );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', '... with ; too' );

    $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '["Red","green"]' );
    is_deeply( change( $p, 'write' )->{vals}, { tag_ids => [ [ 6, 0, [ 1, 2 ] ] ] }, 'names are looked up as core.import looks them up, without case' );
    $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => 'Red, 2' );
    is_deeply( change( $p, 'write' )->{vals}, { tag_ids => [ [ 6, 0, [ 1, 2 ] ] ] }, 'plain text: a whole number is an id, anything else a name' );
    is( msg_of( caught { $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '["2"]' ) } ), 'core.set: x.task.tag_ids: no x.tag is named \'2\'', 'a JSON string is a name, never an id' );
    $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '[1,1,"Red"]' );
    is_deeply( change( $p, 'write' )->{vals}, { tag_ids => [ [ 6, 0, [1] ] ] }, 'a repeated record counts once' );
    $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '["Old"]' );
    is_deeply( change( $p, 'write' )->{vals}, { tag_ids => [ [ 6, 0, [4] ] ] }, 'an archived record is found, as core.import finds it' );

    my $e = caught { run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '["Blue"]' ) };
    is( $e && $e->kind, 'usage', 'a name two records carry is a usage error' );
    like( msg_of($e), qr/'Blue' names x\.tag 3, 5/, '... naming the ids' );
    like( $e->fix, qr/id of the one meant/, '... and the way out' );
    $e = caught { run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '["Nope"]' ) };
    like( msg_of($e), qr/no x\.tag is named 'Nope'/, 'a name no record has is a usage error' );
    $e = caught { run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '[{"a":1}]' ) };
    like( msg_of($e), qr/must be an id or a name/, 'a list item that is neither is refused' );
    $e = caught { run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.tag_ids' => '[1,' ) };
    like( msg_of($e), qr/not a JSON list/, 'broken JSON is refused' );
    $e = caught { run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.line_ids' => '[1]' ) };
    like( msg_of($e), qr/line_ids is a one2many field/, 'one2many stays refused' );
    like( $e->fix, qr/core\.import/, '... pointing at core.import' );

    # the revert puts the old set back
    ( $res, $dir ) = go( $f, run_op( $f, 'core.set', model => 'x.task', id => 1, 'set.user_ids' => '[7]' ) );
    is_deeply( users( $f, 1 ), [7], 'user_ids replaced' );
    my ( $undo, $udir ) = revert( $f, $dir );
    my $uw = change( $undo, 'write' );
    is_deeply( $uw->{vals}, { user_ids => [ [ 6, 0, [ 2, 7 ] ] ] }, 'the revert writes the before-image back' );
    go( $f, $undo );
    is_deeply( users( $f, 1 ), [ 2, 7 ], '... and the old set is back' );
}

# ---- D-2: many2many in core.make; D-3 on make -------------------------------------------------------------------------
{
    my $f = make_fake();
    my $p = run_op( $f, 'core.make', model => 'x.task', 'set.name' => 'New one', 'set.tag_ids' => '["Red","Green"]', 'set.user_ids' => '[]' );
    my $cr = change( $p, 'create' );
    is_deeply( $cr->{vals}->{tag_ids}, [ [ 6, 0, [ 1, 2 ] ] ], 'core.make takes a many2many by names' );
    is_deeply( $cr->{vals}->{user_ids}, [ [ 6, 0, [] ] ], '... and [] as the empty set' );
    like( $cr->{line}, qr/tag_ids \[1, 2\]/, 'the plan line shows the ids' );
    like( $cr->{line}, qr/user_ids \[\]/, '... and the empty set' );

    my $e = caught { run_op( $f, 'core.make', model => 'x.task', 'set.name' => 'X', 'lines.tag_ids' => '[{"name":"a"}]' ) };
    like( msg_of($e), qr/tag_ids is a many2many field, not a one2many/, 'lines.<field> is for a one2many' );
    like( $e->fix, qr/set\.tag_ids, a list of ids or names/, '... and the fix names set.' );

    # a many2many inside a line
    $p = run_op( $f, 'core.make', model => 'x.task', 'set.name' => 'With line', 'lines.line_ids' => '[{"name":"L","tag_ids":"Green"}]' );
    is_deeply( change( $p, 'create' )->{vals}{line_ids}, [ [ 0, 0, { name => 'L', tag_ids => [ [ 6, 0, [2] ] ] } ] ], 'a line\'s many2many is typed too' );
}

# ---- D-3: an empty value that is meant, in core.import -----------------------------------------------------------------
sub imp ($fake, $rows, %p) { run_op( $fake, 'core.import', model => 'x.task', key => 'name', records => $rows, %p ) }
{
    my $f = make_fake();
    # [] under overwrite clears a many2many
    my $p = imp( $f, [ { name => 'One', user_ids => [] } ], on_match => 'overwrite', policy => { user_ids => 'overwrite' } );
    my $w = change( $p, 'write' );
    is_deeply( $w->{vals}, { user_ids => [ [ 6, 0, [] ] ] }, '[] with policy overwrite plans a write of none' );
    is_deeply( $w->{before}, { user_ids => [ 2, 7 ] }, '... with the before value' );
    my ( $res, $dir ) = go( $f, $p );
    is_deeply( users( $f, 1 ), [], 'applied: the field is empty' );
    my ( $undo ) = revert( $f, $dir );
    go( $f, $undo );
    is_deeply( users( $f, 1 ), [ 2, 7 ], 'the revert writes the before value back' );

    # the same on an empty field: unchanged
    $p = imp( $f, [ { name => 'Two', user_ids => [] } ], policy => { user_ids => 'overwrite' } );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', 'clearing an empty field is unchanged' );

    # under the other policies an empty value leaves the field alone
    for my $pol (qw(add append ignore fill)) {
        $p = imp( $f, [ { name => 'One', user_ids => [] } ], policy => { user_ids => $pol } );
        is( change( $p, 'skip' )->{bucket}, 'unchanged', "[] under policy $pol leaves the field alone" );
    }
    $p = imp( $f, [ { name => 'One', user_ids => [] } ] );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', '[] with the default policy (add) leaves the field alone' );
    $p = imp( $f, [ { name => 'One', user_ids => [] } ], on_match => 'overwrite' );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', 'on_match overwrite alone does not clear a many2many: its default is add' );

    # false clears a many2one under overwrite
    $p = imp( $f, [ { name => 'One', stage_id => JSON::PP::false } ], on_match => 'overwrite' );
    $w = change( $p, 'write' );
    ok( !$w->{vals}{stage_id}, 'false with overwrite plans a write of false' ) or diag $JSON->encode($w);
    is( $w->{before}{stage_id}[0], 1, '... with the stage as the before value' );
    unlike( $JSON->encode( $p->changes ), qr/\[0\]|"stage_id":0\b/, '... and false is never the id 0' );
    ( $res, $dir ) = go( $f, $p );
    ok( !$f->record( 'x.task', 1 )->{stage_id}, 'applied: no stage' );
    ( $undo ) = revert( $f, $dir );
    go( $f, $undo );
    is( $f->record( 'x.task', 1 )->{stage_id}, 1, 'the revert puts the stage back' );

    for my $args ( [ on_match => 'fill' ], [], [ policy => { stage_id => 'add' } ] ) {
        $p = imp( $f, [ { name => 'One', stage_id => JSON::PP::false } ], @$args );
        is( change( $p, 'skip' )->{bucket}, 'unchanged', 'false leaves the stage alone without overwrite (' . ( @$args ? $JSON->encode( {@$args} ) : 'default' ) . ')' );
        unlike( $JSON->encode( $p->changes ), qr/\[0\]|"stage_id":0\b/, '... not the id 0' );
    }
    # a record with no stage and false: unchanged even under overwrite
    $p = imp( $f, [ { name => 'Two', stage_id => JSON::PP::false } ], on_match => 'overwrite' );
    $f->{data}{'x.task'}{2}{stage_id} = 0;
    $p = imp( $f, [ { name => 'Two', stage_id => JSON::PP::false } ], on_match => 'overwrite' );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', 'false on an empty many2one is unchanged' );
    # false on a many2many (the evidence case) clears under overwrite and is never [0]
    $p = imp( $f, [ { name => 'One', user_ids => JSON::PP::false } ], policy => { user_ids => 'overwrite' } );
    is_deeply( change( $p, 'write' )->{vals}, { user_ids => [ [ 6, 0, [] ] ] }, 'false on a many2many with overwrite clears it' );
    unlike( $JSON->encode( $p->changes ), qr/\[0\]/, '... never [0]' );
    $p = imp( $f, [ { name => 'One', user_ids => [ JSON::PP::false ] } ], policy => { user_ids => 'overwrite' } );
    is( $p->changes->[0]{bucket}, 'unresolved', 'a false inside a list is not the id 0: the row is held' );

    # a created record: the clear is written after the create, in the same run, and the plan says so
    $p = imp( $f, [ { name => 'Three', user_ids => [], stage_id => 2 } ], policy => { user_ids => 'overwrite' }, lookup => { stage_id => 'id' } );
    my @ch = @{ $p->changes };
    is( scalar @ch, 2, 'a created row that clears is two changes' );
    my ( $mk, $cl ) = @ch;
    is( $mk->{action}, 'create', 'the create' );
    ok( !exists $mk->{vals}{user_ids}, '... without the cleared field' );
    is( $cl->{action}, 'write', 'then a write' );
    is( $cl->{id_ref}, $mk->{ref}, '... on the record just made' );
    is_deeply( $cl->{vals}, { user_ids => [ [ 6, 0, [] ] ] }, '... that clears it' );
    like( $cl->{line}, qr/after the create, clears user_ids/, '... and the plan line states the step' );
    ok( $cl->{support}, 'it is a support change: the row still counts once' );
    ( $res, $dir ) = go( $f, $p );
    is( $res->to_hash->{counts}{done}, 2, 'both changes are done' );
    my ($new) = grep { $_->{name} eq 'Three' } values %{ $f->{data}{'x.task'} };
    is_deeply( $new->{user_ids}, [], 'the default the create gave is cleared' );
    is( $new->{stage_id}, 2, '... and the rest of the row is there' );
    ( $undo ) = revert( $f, $dir );
    is_deeply( [ map { $_->{action} } @{ $undo->changes } ], [ qw(skip unlink) ], 'the revert undoes the create (the clear goes with the record)' )
        or diag $JSON->encode( [ map { { %$_{qw(action bucket)} } } @{ $undo->changes } ] );
    go( $f, $undo );
    ok( !( grep { $_->{name} eq 'Three' } values %{ $f->{data}{'x.task'} } ), 'the record is gone' );

    # without the clear the default stands
    $p = imp( $f, [ { name => 'Four' } ] );
    ( $res ) = go( $f, $p );
    ($new) = grep { $_->{name} eq 'Four' } values %{ $f->{data}{'x.task'} };
    is_deeply( $new->{user_ids}, [2], 'the fake\'s create does default the assignee (the control)' );
}

# ---- D-3: core.set takes the same empty values ----------------------------------------------------------------------------
{
    my $f = make_fake();
    for my $v ( '[]', 'false', '' ) {
        my $p = run_op( $f, 'core.set', model => 'x.task', id => 1, 'set.user_ids' => $v );
        is_deeply( change( $p, 'write' )->{vals}, { user_ids => [ [ 6, 0, [] ] ] }, "core.set user_ids='$v' clears a many2many" );
    }
    for my $v ( 'false', '' ) {
        my $p = run_op( $f, 'core.set', model => 'x.task', id => 1, 'set.stage_id' => $v );
        my $w = change( $p, 'write' );
        ok( !$w->{vals}{stage_id}, "core.set stage_id='$v' clears a many2one" );
        is( $w->{before}{stage_id}[0], 1, '... with the before value' );
    }
    my $p = run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.user_ids' => '[]' );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', 'clearing what is empty is unchanged' );
    my ( $res, $dir ) = go( $f, run_op( $f, 'core.set', model => 'x.task', id => 1, 'set.user_ids' => '[]', 'set.stage_id' => 'false' ) );
    is_deeply( [ users( $f, 1 ), ( $f->record( 'x.task', 1 )->{stage_id} ? 1 : 0 ) ], [ [], 0 ], 'applied' );
    my ($undo) = revert( $f, $dir );
    go( $f, $undo );
    is_deeply( [ users( $f, 1 ), $f->record( 'x.task', 1 )->{stage_id} ], [ [ 2, 7 ], 1 ], 'reverted' );
    ok( !change( run_op( $f, 'core.set', model => 'x.task', id => 1, 'set.name' => '' ), 'write' )->{vals}{name}, 'a char still clears as before' );
}

# ---- D-4: a refusal is not a missing record --------------------------------------------------------------------------------
{
    my $f = make_fake();
    $f->hide_record( 'x.task', 2 );
    my $e = caught { run_op( $f, 'core.get', model => 'x.task', id => 2 ) };
    is( $e && $e->kind, 'refused', 'a record a rule hides is a refusal' );
    is( code_of($e), 'access', '... refused/access' );
    like( msg_of($e), qr/core\.get: Odoo refuses to show x\.task 2 to this login: Due to security restrictions, you are not allowed to access 'x\.task'/, '... with Odoo\'s own text' );
    unlike( msg_of($e), qr/has no record/, '... and not as a record that is not there' );
    ok( defined $e->fix && length $e->fix, '... with a fix line' );
    $e = caught { run_op( $f, 'core.get', model => 'x.task', id => 99 ) };
    is( code_of($e), 'missing', 'an id nobody has is still refused/missing' );
    like( msg_of($e), qr/x\.task has no record with id 99/, '... naming it' );
    is( run_op( $f, 'core.get', model => 'x.task', id => 1 )->{rows}[0]{id}, 1, 'a readable record reads' );
    $e = caught { run_op( $f, 'core.set', model => 'x.task', id => 2, 'set.name' => 'x' ) };
    is( code_of($e), 'access', 'core.set shares it: refused/access' );
    my $p = run_op( $f, 'core.set', model => 'x.task', id => 99, 'set.name' => 'x' );
    is( change( $p, 'hold' )->{bucket}, 'unknown-record', '... and a record that is not there is still held unknown-record' );
    # the fault is other than access or missing: it is thrown as it came
    $f->{fail}{'x.task.read'} = Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' );
    $e = caught { run_op( $f, 'core.get', model => 'x.task', id => 99 ) };
    is( msg_of($e), 'boom', 'any other fault is thrown as Odoo said it' );
}

# ---- D-5: a required field Odoo fills on create ------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $p = run_op( $f, 'core.make', model => 'hr.employee', 'set.name' => 'Eve', 'set.badge' => 'B1' );
    my $cr = change( $p, 'create' );
    is_deeply( $cr->{vals}, { name => 'Eve', badge => 'B1' }, 'core.make plans hr.employee without resource_id' );
    my ($note) = grep { /^left for Odoo to fill/ } @{ $p->notes };
    ok( $note, 'the plan names the fields left for Odoo to fill' );
    like( $note, qr/company_id \(computed by Odoo/, '... a computed one' );
    like( $note, qr/employee_type \(its default\)/, '... a defaulted one' );
    like( $note, qr/resource_id \(the record Odoo makes with this one \(fields of hr\.employee are read through it\)\)/, '... and the record a delegating model makes' );
    # what is still missing is still refused
    my $e = caught { run_op( $f, 'core.make', model => 'hr.employee', 'set.name' => 'Eve' ) };
    like( msg_of($e), qr/hr\.employee needs badge \(required/, 'a required field nothing fills is refused, by name' );
    unlike( msg_of($e), qr/resource_id/, '... without the ones Odoo fills' );
    # a required many2one that nothing is related to is still missing
    my $g = make_fake();
    $g->{fields}{'hr.employee'}{$_}{related} = "other.$_" for qw(company_id name);
    $e = caught { run_op( $g, 'core.make', model => 'hr.employee', 'set.name' => 'Eve', 'set.badge' => 'B' ) };
    ok( $e, 'without any field related to it a required many2one is not assumed filled' );
    like( msg_of($e), qr/needs resource_id/, '... it is named' );
}

# ---- D-6: the URL core.action was answered with ------------------------------------------------------------------------------
{
    mkdir "$tmp/behaviours/x.cand";
    open my $bf, '>', "$tmp/behaviours/x.cand/18.yaml" or die $!;
    print {$bf} "model: x.cand\nseries: 18\nactions:\n- method: action_consult\n  evidence: test fixture\n- method: action_plain\n  evidence: test fixture\n";
    close $bf;
    my $url = 'https://meet.example/room/abc?token=s3cret#top';
    my $f = Odoo::Test::FakeOdoo->new(
        series => 18,
        fields => { 'x.cand' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() } },
        records => { 'x.cand' => [ { id => 1, name => 'Cand', display_name => 'Cand' } ] },
        methods => {
            'x.cand.action_consult' => sub { { type => 'ir.actions.act_url', url => $url, target => 'new' } },
            'x.cand.action_plain'   => sub { { type => 'ir.actions.act_url', url => '/my/home' } },
        },
    );
    my ( $res ) = go( $f, run_op( $f, 'core.action', model => 'x.cand', record => '1', method => 'action_consult' ) );
    my $ret = $res->to_hash->{custom}[0]{returned};
    like( $ret->{says}, qr/Odoo answered with a URL: \Q$url\E \(target new\)$/, 'a URL answer is said whole, with its target' );
    is_deeply( $ret->{url}, { url => $url, target => 'new' }, '... and held in returned.url' );
    ( $res ) = go( $f, run_op( $f, 'core.action', model => 'x.cand', record => '1', method => 'action_plain' ) );
    $ret = $res->to_hash->{custom}[0]{returned};
    like( $ret->{says}, qr/Odoo answered with a URL: \/my\/home$/, 'a URL with no target says none' );
    is_deeply( $ret->{url}, { url => '/my/home' }, '... returned.url has the url alone' );
    require Odoo::Ops::Core::ActionCommon;
    is( Odoo::Ops::Core::ActionCommon->answer( { type => 'ir.actions.act_url' } )->{says}, 'Odoo answered with a URL (it gave none)', 'an act_url with no url says so' );
    is( Odoo::Ops::Runner::_audit_says( { says => "x; Odoo answered with a URL: $url (target new)", url => { url => $url } } ), 'x; Odoo answered with a URL: https://meet.example/room/abc (target new)',
        'the audit keeps the link without its query or fragment (it may carry a token)' );
}

done_testing;
