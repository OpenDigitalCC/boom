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
use Odoo::Ops::PlanPrint;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;

# A model-level method (docs/specs/actions-4.md): an entry with on: model is called on the model with no ids, its
# arguments checked against params; record and records are refused; what it made is the read-back; a revert plans the
# entry's undo with the same arguments, or is held irreversible naming what was made.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
mkdir "$tmp/behaviours";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

sub put ( $model, $series, $text ) {
    mkdir "$tmp/behaviours/$model";
    open my $fh, '>', "$tmp/behaviours/$model/$series.yaml" or die $!;
    print {$fh} $text;
    close $fh;
}

put( 'hr.employee', 18, <<'Y' );
model: hr.employee
series: 18
module: hr
actions:
- method: register_attendance
  on: model
  params:
  - name: card_code
    type: str
  creates:
  - model: hr.attendance
  creates_evidence: test fixture
  evidence: test fixture
- method: ping
  on: model
  evidence: test fixture
- method: lookup
  on: model
  params:
  - name: limit
    type: int
  - name: strict
    type: bool
  - name: extra
    type: json
  evidence: test fixture
- method: open_badge
  on: model
  params: [ { name: card_code, type: str } ]
  undo: close_badge
  creates:
  - model: hr.attendance
  creates_evidence: test fixture
  evidence: test fixture
- method: close_badge
  on: model
  params: [ { name: card_code, type: str } ]
  evidence: test fixture
- method: summary
  on: model
  evidence: test fixture
- method: by_record
  evidence: test fixture
Y
put( 'hr.attendance', 18, "model: hr.attendance\nseries: 18\nmodule: hr_attendance\n" );

my $c   = sub { { type => 'char', store => 1 } };
my $int = sub { { type => 'integer', store => 1 } };
my %fields = (
    'hr.employee'   => { id => $int->(), name => $c->(), display_name => $c->(), rfid_card_code => $c->() },
    'hr.attendance' => { id => $int->(), display_name => $c->(), create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'ir.model'      => { id => $int->(), model => $c->(), transient => { type => 'boolean', store => 1 } },
    'ir.module.module' => { id => $int->(), name => $c->(), state => $c->() },
);

sub make_fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'hr.employee'      => [ { id => 1, name => 'Ann', display_name => 'Ann', rfid_card_code => 'C-1' } ],
            'hr.attendance'    => [],
            'ir.model'         => [ { model => 'hr.attendance', transient => 0 } ],
            'ir.module.module' => [ { name => 'hr', state => 'installed' }, { name => 'hr_attendance', state => 'installed' } ],
        },
        methods => {
            'hr.employee.register_attendance' => sub ( $fake, $margs, $kw ) {
                die Odoo::Error->new( kind => 'fault', message => "register_attendance() takes 2 positional arguments but 3 were given" ) if ref $margs->[0];
                return { action => 'no_card' } if $margs->[0] ne 'C-1';
                my $id = $fake->_create( 'hr.attendance', { display_name => 'att' } );
                return { action => 'check_in', attendance => $id };
            },
            'hr.employee.open_badge' => sub ( $fake, $margs, $kw ) { $fake->_create( 'hr.attendance', { display_name => 'open' } ); return JSON::PP::true },
            'hr.employee.close_badge' => sub ( $fake, $margs, $kw ) { return JSON::PP::true },
            'hr.employee.ping'    => sub { undef },
            'hr.employee.lookup'  => sub { [ 1, 2 ] },
            'hr.employee.summary' => sub { { type_of => 'dict', n => 3 } },
        },
    );
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/behaviours"] );
}
sub run_op ( $fake, %p ) { $reg->class_for('core.action')->new( ctx => ctx_for($fake), params => { model => 'hr.employee', %p } )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub ret ($res)  { $res->to_hash->{custom}[0]{returned} }
sub usage_like ( $code, $re, $name ) {
    my $e = caught { $code->() };
    ok( ref $e && $e->isa('Odoo::Error') && $e->kind eq 'usage' && $e->message =~ $re, $name ) or diag "$e";
}

# ---- the file's keys ------------------------------------------------------------------------------------------------
{
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.employee', series => 18, dirs => ["$tmp/behaviours"] );
    ok( $b->on_model( $b->action('register_attendance') ), 'on: model is read' );
    ok( !$b->on_model( $b->action('by_record') ), 'the default is on: records' );
    is_deeply( [ $b->params( $b->action('register_attendance') ) ], [ { name => 'card_code', type => 'str' } ], 'params name and type the arguments' );
    is_deeply( [ $b->params( $b->action('ping') ) ], [], 'a model-level entry without params takes none' );
    my %bad = (
        'on' => "  on: sometimes\n",
        'params on a records entry' => "  params: [ { name: x, type: str } ]\n",
        'params not a list' => "  on: model\n  params: x\n",
        'param without a type' => "  on: model\n  params: [ { name: x } ]\n",
        'param of an unknown type' => "  on: model\n  params: [ { name: x, type: float } ]\n",
        'param twice' => "  on: model\n  params: [ { name: x, type: str }, { name: x, type: int } ]\n",
        'param without a name' => "  on: model\n  params: [ { type: str } ]\n",
    );
    for my $k ( sort keys %bad ) {
        put( 'm.x', 18, "model: m.x\nseries: 18\nactions:\n- method: a\n  evidence: e\n$bad{$k}" );
        like( caught { Odoo::Ops::Behaviour->load( model => 'm.x', series => 18, dirs => ["$tmp/behaviours"] ) }, qr/behaviour .*18\.yaml: action a: /, "a file with $k is refused as config" );
    }
    put( 'm.x', 18, "model: m.x\nseries: 18\nactions:\n- method: a\n  on: model\n  undo: b\n  evidence: e\n- method: b\n  evidence: e\n" );
    like( caught { Odoo::Ops::Behaviour->load( model => 'm.x', series => 18, dirs => ["$tmp/behaviours"] ) }, qr/action a: undo b is on: records and the action is on: model/, 'an undo called the other way is refused as config' );
}

# ---- refusals ------------------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    usage_like( sub { run_op( $f, record => 1, method => 'register_attendance', args => ['C-1'] ) }, qr/takes no records/, 'record is refused' );
    usage_like( sub { run_op( $f, records => [ 1, 2 ], method => 'register_attendance', args => ['C-1'] ) }, qr/takes no records/, 'records is refused' );
    usage_like( sub { run_op( $f, method => 'register_attendance' ) }, qr/takes 1 argument \(card_code: str\), got 0/, 'too few arguments' );
    usage_like( sub { run_op( $f, method => 'register_attendance', args => [ 'a', 'b' ] ) }, qr/takes 1 argument .*, got 2/, 'too many arguments' );
    usage_like( sub { run_op( $f, method => 'ping', args => ['x'] ) }, qr/takes no arguments, got 1/, 'an entry without params takes none' );
    usage_like( sub { run_op( $f, method => 'register_attendance', args => [42] ) }, qr/argument 1 \(card_code\) must be str, got int/, 'a number is not a str' );
    usage_like( sub { run_op( $f, method => 'register_attendance', args => { card_code => 'x' } ) }, qr/as a JSON list/, 'an object is not a list' );
    usage_like( sub { run_op( $f, method => 'lookup', args => [ 'x', JSON::PP::true, 1 ] ) }, qr/argument 1 \(limit\) must be int, got str/, 'a string is not an int' );
    usage_like( sub { run_op( $f, method => 'lookup', args => [ 5, 1, 1 ] ) }, qr/argument 2 \(strict\) must be bool, got int/, 'a number is not a bool' );
    ok( !caught { run_op( $f, method => 'lookup', args => [ 5, JSON::PP::true, { any => [ 1, undef ] } ] ) }, 'json takes anything' );
    ok( !caught { run_op( $f, method => 'lookup', args => [ 5, JSON::PP::false, 'text' ] ) }, '... a string too' );
    my $e = caught { run_op( $f, method => 'by_record', record => 1 ) };
    ok( !$e, 'an on: records entry still takes a record' );
    is( scalar( grep { $_->[6] =~ /register_attendance|by_record|lookup|ping/ } @{ $f->object_calls } ), 0, 'planning called no method' );
}

# ---- plan and apply: made records are the read-back ----------------------------------------------------------------
my ( $dir_in, $f_in );
{
    my $f    = make_fake();
    my $plan = run_op( $f, method => 'register_attendance', args => ['C-1'] );
    is_deeply( $plan->buckets, { call => 1 }, 'one call change' );
    my $ch = $plan->changes->[0];
    is( $ch->{action}, 'custom', 'a custom change' );
    ok( !defined $ch->{id}, 'it names no record' );
    like( $ch->{line}, qr/^hr\.employee: register_attendance\(card_code="C-1"\); no records; creates: hr\.attendance$/, 'the line shows the model, the method and the arguments' );
    is_deeply( $ch->{vals}{args}, ['C-1'], 'the arguments are kept' );
    unlike( $ch->{line}, qr/check_in/, 'the plan does not predict the result' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'applied' );
    my $calls = $f->object_calls('register_attendance');
    is( scalar @$calls, 1, 'called once' );
    is_deeply( $calls->[0][7], ['C-1'], 'with the card code alone: no ids' );
    my $r = ret($res);
    is_deeply( $res->to_hash->{custom}[0]{created}, [ { model => 'hr.attendance', id => 1, name => 'att', state => undef } ], 'the attendance made is named' );
    is( $r->{args_count}, 1, 'args_count is reported' );
    unlike( $r->{says}, qr/nothing read back/, 'the made lines are the read-back' );
    is_deeply( $r->{value}, { action => 'check_in', attendance => 1 }, 'a dict answer is kept whole' );
    like( $r->{says}, qr/Odoo answered: \{.*check_in.*\}/, '... and summarised in one line' );

    # again: nothing new is made
    my ($res2) = go( $f, run_op( $f, method => 'register_attendance', args => ['C-9'] ) );
    like( ret($res2)->{says}, qr/no record made in hr\.attendance by this login while it ran/, 'a call that made nothing says so' );

    # revert: no undo, held irreversible, naming what was made
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    my ($hold) = grep { $_->{bucket} eq 'irreversible' } @{ $undo->changes };
    like( $hold->{reason}, qr/register_attendance is a model-level method with no undo named in the behaviour file of hr\.employee, so OOM does not guess one; Odoo made hr\.attendance 1 \(att\) when it ran; the revert does not remove it/,
        'the revert is held irreversible and names the attendance' );
    like( join( "\n", @{ $undo->to_hash->{notes} } ), qr/Odoo made hr\.attendance 1 while/, 'the notes name the ids' );
    ($dir_in, $f_in) = ( $dir, $f );
    my ( $h, $changes ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    is_deeply( [ Odoo::Ops::PlanPrint::journal_made_lines("$dir/journal.jsonl") ],
        [ '#' . $changes->[0]{seq} . ' hr.employee [hr.employee:register_attendance]:', '  made: hr.attendance 1 (att)' ], 'runs show lists it' );
}

# ---- nothing listed: nothing read back -------------------------------------------------------------------------------
{
    my $f = make_fake();
    my ( $res, $dir ) = go( $f, run_op( $f, method => 'ping' ) );
    like( ret($res)->{says}, qr/^hr\.employee: ping; Odoo answered with nothing; nothing read back: a model-level method has no record$/, 'no creates: the line says nothing was read back' );
    my $calls = $f->object_calls('ping');
    is_deeply( $calls->[0][7], [], 'ping was called with no arguments and no ids' );
    like( run_op( $f, method => 'ping' )->changes->[0]{line}, qr/; creates: not listed$/, 'creates: not listed' );
    ( $res, $dir ) = go( $f, run_op( $f, method => 'lookup', args => [ 5, JSON::PP::true, undef ] ) );
    is_deeply( ret($res)->{value}, [ 1, 2 ], 'a list answer is kept whole' );
    ( $res, $dir ) = go( $f, run_op( $f, method => 'summary' ) );
    like( ret($res)->{says}, qr/Odoo answered: \{/, 'a dict answer is one line' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    like( ( grep { $_->{bucket} eq 'irreversible' } @{ $undo->changes } )[0]{reason}, qr/summary is a model-level method with no undo/, 'held irreversible with nothing made' );
}

# ---- a revert plans the undo with the same arguments ------------------------------------------------------------------
{
    my $f = make_fake();
    my ( $res, $dir ) = go( $f, run_op( $f, method => 'open_badge', args => ['C-1'] ) );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), "$dir/journal.jsonl" );
    my ($u) = grep { $_->{bucket} eq 'undo-action' } @{ $undo->changes };
    ok( $u, 'the named undo is planned' );
    is( $u->{vals}{method}, 'close_badge', '... it is the entry\'s undo' );
    is_deeply( $u->{vals}{args}, ['C-1'], '... with the same arguments' );
    is( $u->{vals}{on}, 'model', '... called on the model' );
    like( $u->{line}, qr/close_badge\(1 argument as for open_badge\); Odoo made hr\.attendance 1 \(open\) when it ran; the revert does not remove it$/, '... and its line says what the action made' );
    my $udir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $udir;
    $undo->save("$udir/plan.json");
    Odoo::Ops::Runs->index_plan( $udir, $undo, now => time, by => 'tester' );
    my $ures = Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none' ), $undo, dir => $udir );
    ok( $ures->ok, 'the undo applies' );
    is_deeply( $f->object_calls('close_badge')->[0][7], ['C-1'], 'close_badge was called with the card code and no ids' );
}

# ---- Odoo's refusal, and the audit line ---------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, method => 'register_attendance', args => ['C-1'] );
    my $log  = "$tmp/audit.jsonl";
    my $dir  = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $f, allow_writes => 1, approval => 'none', audit_log => $log ), $plan, dir => $dir );
    ok( $res->ok, 'applied with an audit log' );
    open my $fh, '<', $log or die $!;
    my @ev = map { JSON::PP::decode_json($_) } grep { /"event":"action"/ } <$fh>;
    close $fh;
    is( scalar @ev, 1, 'one action event' );
    is_deeply( $ev[0]{ids}, [], 'ids is empty' );
    is( $ev[0]{args_count}, 1, 'args_count is 1' );
    unlike( JSON::PP->new->encode( $ev[0] ), qr/C-1/, 'the argument value is never logged' );
    is_deeply( $ev[0]{created}, [ { model => 'hr.attendance', id => 1, name => 'att', state => undef } ], 'created is carried' );
}

done_testing;
