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

# What an Odoo action made (docs/specs/actions-2.md): a behaviour file's creates: lists the models a method makes
# records in; apply reads the highest id of each before the call and names, after it, the records above that id made by
# the session's login. A record another login made, a transient model, a record only linked, and a window on a record the
# search did not cover are each told apart; a revert names what was made and never plans a change to it.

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

put( 'hr.expense', 18, <<'Y' );
model: hr.expense
series: 18
module: hr_expense
state:
  field: state
  written_by: actions
  operations:
  - core.action
actions:
- method: action_submit_expenses
  creates:
  - model: hr.expense.sheet
    link: sheet_id
  creates_evidence: test fixture
  evidence: test fixture
- method: action_submit_twice
  creates:
  - model: hr.expense.sheet
    link: sheet_id
  creates_evidence: test fixture
  evidence: test fixture
- method: action_touch
  creates:
  - model: hr.expense.sheet
    link: sheet_id
  creates_evidence: test fixture
  evidence: test fixture
- method: action_other_login
  creates:
  - model: hr.expense.sheet
  creates_evidence: test fixture
  evidence: test fixture
- method: action_relink
  creates:
  - model: hr.expense.sheet
    link: sheet_id
  creates_evidence: test fixture
  evidence: test fixture
- method: action_window_elsewhere
  creates:
  - model: hr.expense.sheet
  creates_evidence: test fixture
  evidence: test fixture
- method: action_window_covered
  creates:
  - model: hr.expense.sheet
  creates_evidence: test fixture
  evidence: test fixture
- method: action_window_unlisted
  evidence: test fixture
- method: action_with_wizard_record
  creates:
  - model: hr.expense.sheet
  - model: hr.thing.wizard
  creates_evidence: test fixture
  evidence: test fixture
- method: action_unlisted
  evidence: test fixture
- method: action_make_undoable
  undo: action_unmake
  creates:
  - model: hr.expense.sheet
  creates_evidence: test fixture
  evidence: test fixture
- method: action_unmake
  evidence: test fixture
wizards:
- model: hr.thing.wizard
  method: action_go
  creates:
  - model: hr.expense.sheet
  creates_evidence: test fixture
  evidence: test fixture
Y
put( 'hr.expense.sheet', 18, <<'Y' );
model: hr.expense.sheet
series: 18
module: hr_expense
state:
  field: approval_state
  also: [state]
  written_by: actions
  operations:
  - core.action
Y

my $c = sub { { type => 'char', store => 1 } };
my $int = sub { { type => 'integer', store => 1 } };
my %fields = (
    'hr.expense' => { id => $int->(), name => $c->(), display_name => $c->(), state => $c->(),
        sheet_id => { type => 'many2one', relation => 'hr.expense.sheet', store => 1 } },
    'hr.expense.sheet' => { id => $int->(), name => $c->(), display_name => $c->(), approval_state => $c->(), state => $c->(),
        create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'hr.thing.wizard' => { id => $int->(), name => $c->(), create_uid => { type => 'many2one', relation => 'res.users', store => 1 } },
    'ir.model' => { id => $int->(), model => $c->(), transient => { type => 'boolean', store => 1 } },
    'ir.module.module' => { id => $int->(), name => $c->(), state => $c->() },
);
my $window = sub ( $model, $id ) { { type => 'ir.actions.act_window', res_model => $model, view_mode => 'form', res_id => $id } };

# a sheet made by the call, as the caller of the call (the fake's caller_uid), or by another login
sub make_sheet ( $fake, $name, %o ) {
    local $fake->{caller_uid} = $o{uid} if defined $o{uid};
    return $fake->_create( 'hr.expense.sheet', { name => $name, display_name => $name, approval_state => 0, state => 'draft' } );
}

sub make_fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 18, fields => \%fields,
        records => {
            'hr.expense' => [ map { { id => $_, name => "Taxi $_", display_name => "Taxi $_", state => 'draft' } } 1 .. 3 ],
            'hr.expense.sheet' => [ { id => 1, name => 'OLD0001', display_name => 'OLD0001', approval_state => 'draft', state => 'draft', create_uid => 2 } ],
            'ir.model' => [ { model => 'hr.expense.sheet', transient => 0 }, { model => 'hr.thing.wizard', transient => 1 } ],
            'ir.module.module' => [ { name => 'hr_expense', state => 'installed' } ],
        },
        methods => {
            'hr.expense.action_submit_expenses' => sub ( $fake, $margs, $kw ) {
                my $sid = make_sheet( $fake, 'EX0002' );
                $fake->{data}{'hr.expense'}{ $margs->[0][0] }{sheet_id} = $sid;
                return $window->( 'hr.expense.sheet', $sid );
            },
            'hr.expense.action_submit_twice' => sub ( $fake, $margs, $kw ) {
                my @s = ( make_sheet( $fake, 'EX0010' ), make_sheet( $fake, 'EX0011' ) );
                $fake->{data}{'hr.expense'}{ $margs->[0][0] }{sheet_id} = $s[0];
                return JSON::PP::true;
            },
            'hr.expense.action_touch'         => sub { JSON::PP::true },
            'hr.expense.action_other_login'   => sub ( $fake, $margs, $kw ) { make_sheet( $fake, 'EX0099', uid => 99 ); return JSON::PP::true },
            'hr.expense.action_relink'        => sub ( $fake, $margs, $kw ) { $fake->{data}{'hr.expense'}{ $margs->[0][0] }{sheet_id} = 1; return JSON::PP::true },
            'hr.expense.action_window_elsewhere' => sub { $window->( 'res.partner', 5 ) },
            'hr.expense.action_window_covered'   => sub ( $fake, $margs, $kw ) { $window->( 'hr.expense.sheet', make_sheet( $fake, 'EX0020' ) ) },
            'hr.expense.action_window_unlisted'  => sub { $window->( 'res.partner', 7 ) },
            'hr.expense.action_with_wizard_record' => sub ( $fake, $margs, $kw ) {
                make_sheet( $fake, 'EX0030' );
                $fake->_create( 'hr.thing.wizard', { name => 'wiz' } );
                return JSON::PP::true;
            },
            'hr.expense.action_unlisted'      => sub ( $fake, $margs, $kw ) { make_sheet( $fake, 'EX0040' ); return JSON::PP::true },
            'hr.expense.action_make_undoable' => sub ( $fake, $margs, $kw ) { make_sheet( $fake, 'EX0050' ); return JSON::PP::true },
            'hr.expense.action_unmake'        => sub { JSON::PP::true },
            'hr.thing.wizard.create'          => sub ( $fake, $margs, $kw ) { return $fake->_create( 'hr.thing.wizard', { %{ $margs->[0] } } ) },
            'hr.thing.wizard.action_go'       => sub ( $fake, $margs, $kw ) { make_sheet( $fake, 'EX0060' ); return JSON::PP::true },
        },
    );
}
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/behaviours"] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub act ( $fake, $method, $id = 1 ) { my $plan = run_op( $fake, 'core.action', model => 'hr.expense', record => $id, method => $method ); return ( $plan, go( $fake, $plan ) ) }
sub ret ($res)     { $res->to_hash->{custom}[0]{returned} }
sub created ($res) { $res->to_hash->{custom}[0]{created} }
sub revert ( $fake, $dir ) { return Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" ) }

# ---- the file's key ------------------------------------------------------------------------------------------------
{
    my $b = Odoo::Ops::Behaviour->load( model => 'hr.expense', series => 18, dirs => ["$tmp/behaviours"] );
    is_deeply( [ $b->creates( $b->action('action_submit_expenses') ) ], [ { model => 'hr.expense.sheet', link => 'sheet_id' } ], 'creates lists the model and the link' );
    is_deeply( [ $b->creates( $b->action('action_unlisted') ) ], [], 'an entry without creates lists none' );
    my %bad = (
        'not a list' => "creates: hr.employee\n",
        'no model'   => "creates:\n  - link: employee_id\n",
        'bare model' => "creates:\n  - model: employee\n",
        'no evidence' => "creates:\n  - model: hr.employee\n",
        twice        => "creates:\n  - model: hr.employee\n  - model: hr.employee\n",
        'bad link'   => "creates:\n  - model: hr.employee\n    link: [a]\n",
    );
    for my $k ( sort keys %bad ) {
        put( 'm.x', 18, "model: m.x\nseries: 18\nactions:\n- method: a\n  evidence: e\n  " . ( $bad{$k} =~ s/\n(?=.)/\n  /gr ) );
        like( caught { Odoo::Ops::Behaviour->load( model => 'm.x', series => 18, dirs => ["$tmp/behaviours"] ) }, qr/behaviour .*18\.yaml: action a: creates/, "creates that is $k is refused as config" );
    }
}

# ---- one record made ------------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.action', model => 'hr.expense', record => 1, method => 'action_submit_expenses' );
    like( $plan->changes->[0]{line}, qr/; creates: hr\.expense\.sheet$/, 'the plan line says which model is looked in' );
    ok( ( grep { $_ eq 'search_read' } @{ $plan->scope->{'hr.expense.sheet'} } ) && ( grep { $_ eq 'search_read' } @{ $plan->scope->{'ir.model'} } ),
        'the apply scope names the reads that find what was made' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'applied' );
    is_deeply( created($res), [ { model => 'hr.expense.sheet', id => 2, name => 'EX0002', state => 'draft' } ], 'the sheet Odoo made is named, with its state' );
    is_deeply( ret($res)->{created}, created($res), '... in the returned block too' );
    is_deeply( [ map { { %$_, made => $_->{made} ? 1 : 0 } } @{ ret($res)->{links} } ], [ { field => 'sheet_id', model => 'hr.expense.sheet', id => 2, name => 'EX0002', made => 1 } ],
        'the link read back names the same sheet' );
    unlike( ret($res)->{says}, qr/Odoo's answer names/, 'a window on a model the search covered adds nothing' );
    is_deeply( [ Odoo::Ops::PlanPrint::made_lines( created($res) ) ], ['made: hr.expense.sheet 2 (EX0002, draft)'], 'the printed line' );
    my ( $h, $changes ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    is_deeply( $changes->[0]{created}, created($res), 'the journal keeps created on the change' );
    is_deeply( [ Odoo::Ops::PlanPrint::journal_made_lines("$dir/journal.jsonl") ],
        [ '#' . $changes->[0]{seq} . ' hr.expense 1 [hr.expense:1]:', '  made: hr.expense.sheet 2 (EX0002, draft)' ], 'runs show lists it under the change' );

    # the revert: no undo is named, so it is held irreversible, and says what was made
    my $undo = revert( $f, $dir );
    my ($hold) = grep { $_->{bucket} eq 'irreversible' } @{ $undo->changes };
    like( $hold->{reason}, qr/action_submit_expenses has no undo named in the behaviour file of hr\.expense, so OOM does not guess one; Odoo made hr\.expense\.sheet 2 \(EX0002, draft\) when it ran; the revert does not remove it/,
        'the held revert names the sheet' );
    like( join( "\n", @{ $undo->to_hash->{notes} } ), qr/Odoo made hr\.expense\.sheet 2 while the run's actions ran; the revert plans no change to them/, 'the notes end with one line per model' );
    ok( !( grep { ( $_->{model} // '' ) eq 'hr.expense.sheet' } @{ $undo->changes } ), 'no change to the sheet is planned' );
}

# ---- two made, none made, another login's, a link to an older record -----------------------------------------------------
{
    my $f = make_fake();
    my ( undef, $res ) = act( $f, 'action_submit_twice' );
    is_deeply( [ map { $_->{id} } @{ created($res) } ], [ 2, 3 ], 'two sheets made: both named, in id order' );
    is( scalar @{ ret($res)->{links} }, 1, '... the link names the one the expense points at' );

    ( undef, $res ) = act( $f, 'action_touch' );
    ok( !created($res), 'nothing made: no created key' );
    ok( !exists ret($res)->{created}, '... and none in the returned block' );
    is_deeply( [ Odoo::Ops::PlanPrint::made_lines(undef) ], [], '... and no made line' );

    ( undef, $res ) = act( $f, 'action_other_login' );
    ok( !created($res), 'a sheet another login made in the same call is not reported' );
    is( scalar( grep { $_->{create_uid} == 99 } values %{ $f->{data}{'hr.expense.sheet'} } ), 1, '... though it exists' );

    ( undef, $res ) = act( $f, 'action_relink', 2 );
    ok( !created($res), 'a link to an older sheet: nothing was made' );
    my $l = ret($res)->{links}[0];
    ok( $l && !$l->{made} && $l->{id} == 1 && $l->{name} eq 'OLD0001', '... it is reported as linked, not made in this call' );
    is_deeply( [ Odoo::Ops::Core::ActionCommon->creates_lines( { created => [], links => [$l], unread => {} } ) ],
        ['sheet_id names hr.expense.sheet 1 (OLD0001): linked, not made in this call (it is not among the records this login made while the action ran)'], '... in those words' );
}

# ---- windows, a transient model, nothing listed -------------------------------------------------------------------------
{
    my $f = make_fake();
    my ( undef, $res ) = act( $f, 'action_window_elsewhere' );
    like( ret($res)->{says}, qr/Odoo answered with a window: res\.partner \(form\); Odoo's answer names res\.partner 5$/, 'a window on a model the search did not cover names the record, and does not say it was made' );
    ok( !created($res), '... nothing is reported as made' );

    ( undef, $res ) = act( $f, 'action_window_covered' );
    unlike( ret($res)->{says}, qr/Odoo's answer names/, 'a window on a covered model says nothing more' );
    is( scalar @{ created($res) }, 1, '... the sheet is named as made' );

    ( undef, $res ) = act( $f, 'action_window_unlisted' );
    like( ret($res)->{says}, qr/Odoo's answer names res\.partner 7$/, 'a window with a res_id is reported even when the entry lists nothing' );

    ( undef, $res ) = act( $f, 'action_with_wizard_record' );
    is_deeply( [ map { "$_->{model} $_->{id}" } @{ created($res) } ], ['hr.expense.sheet 3'], 'a transient model the entry lists is never reported' )
        or diag explain created($res);

    my $plan = run_op( $f, 'core.action', model => 'hr.expense', record => 1, method => 'action_unlisted' );
    like( $plan->changes->[0]{line}, qr/; creates: not listed$/, 'an entry with no creates says creates: not listed' );
    ok( !exists $plan->changes->[0]{vals}{creates}, '... and carries no search' );
    my ($r2) = go( $f, $plan );
    ok( !created($r2), '... the sheet it made is not reported (nothing is guessed)' );
    is( scalar( grep { $_->{name} eq 'EX0040' } values %{ $f->{data}{'hr.expense.sheet'} } ), 1, '... though it exists' );
    ok( !( grep { $_ eq 'search_read' } @{ $plan->scope->{'hr.expense.sheet'} // [] } ), '... and no read of the sheet model is asked for' );
}

# ---- core.wizard ---------------------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.wizard', model => 'hr.thing.wizard', for => 'hr.expense', records => '1', method => 'action_go', values => '{}' );
    like( $plan->changes->[0]{line}, qr/; creates: hr\.expense\.sheet$/, 'the wizard plan line says which model is looked in' );
    my ( $res, $dir ) = go( $f, $plan );
    ok( $res->ok, 'the wizard applied' );
    is_deeply( created($res), [ { model => 'hr.expense.sheet', id => 2, name => 'EX0060', state => 'draft' } ], 'the sheet the wizard made is named; the wizard record is not news' );
    my $undo = revert( $f, $dir );
    like( ( grep { $_->{bucket} eq 'irreversible' } @{ $undo->changes } )[0]{reason}, qr/Odoo made hr\.expense\.sheet 2 \(EX0060, draft\) when it ran; the revert does not remove it$/, 'the wizard revert names the sheet' );
}

# ---- a revert that plans an undo says what the action made ---------------------------------------------------------------
{
    my $f = make_fake();
    my ( undef, $res, $dir ) = act( $f, 'action_make_undoable' );
    my $undo = revert( $f, $dir );
    my ($u) = grep { $_->{bucket} eq 'undo-action' } @{ $undo->changes };
    ok( $u, 'the named undo is planned' );
    like( $u->{line}, qr/: action_unmake; Odoo made hr\.expense\.sheet \d+ \(EX0050, draft\) when it ran; the revert does not remove it$/, 'its line says what the action made' );
    ok( !( grep { ( $_->{model} // '' ) eq 'hr.expense.sheet' } @{ $undo->changes } ), 'no change to the sheet is planned' );
}

done_testing;
