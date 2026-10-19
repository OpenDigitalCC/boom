use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# lab-36 O-27 and O-29: a pack's plan takes the changes of core.wizard and core.action through Odoo::Ops::Pack
# (the lab's leave-cancel window, by hand, was hr.holidays.cancel.leave then action_cancel_leave), with the same
# journal, read-back and revert; and a pack asks may( model, operation ) and has_groups( ... ).

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
sub put ( $path, $text ) { make_path( ( $path =~ m{\A(.*)/[^/]+\z} )[0] ); open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# the pack: one operation that cancels a leave through the wizard, one that approves it through the action,
# one that asks what the login may do
my $root = "$tmp/packs";
put( "$root/lab36/pack.yaml", "name: lab36\nversion: 1.0.0\noom_min: \"0.30\"\nnamespace: Odoo::Pack::Lab36\nseries: [18]\nsummary: composes core.wizard and core.action\n" );
put( "$root/lab36/lib/Odoo/Pack/Lab36/Cancel.pm", <<'PM' );
package Odoo::Pack::Lab36::Cancel;
use strict; use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use parent 'Odoo::Ops::Operation';
use Odoo::Ops::Pack;
sub op_name { 'lab36.cancel' }
sub summary { 'cancel a leave through its wizard' }
sub params { { leave => { type => 'int', required => 1 }, reason => { type => 'str', default => 'booked in error' }, how => { type => 'str', default => 'wizard' } } }
sub buckets { [ { name => 'wizard', meaning => 'the wizard is created and its method called' }, { name => 'call', meaning => 'the action is called' } ] }
sub holds { [ { name => 'unknown-record', meaning => 'no such leave' } ] }
sub read_scope { { 'ir.module.module' => ['search_read'], 'hr.leave' => [ 'search_read', 'read' ] } }
sub write_scope { { 'hr.holidays.cancel.leave' => [ 'create', 'action_cancel_leave' ], 'hr.leave' => [ 'read', 'action_reset_confirm' ] } }
sub plan ($self) {
    my $plan = $self->new_plan( input_count => 1 );
    if ( $self->param('how') eq 'unlisted' ) {
        Odoo::Ops::Pack->wizard( $self, $plan, model => 'x.y', for => 'hr.leave', records => $self->param('leave'), method => 'z' );
    }
    elsif ( $self->param('how') eq 'wizard' ) {
        Odoo::Ops::Pack->wizard( $self, $plan, model => 'hr.holidays.cancel.leave', for => 'hr.leave', records => $self->param('leave'),
            values => { reason => $self->param('reason') }, method => 'action_cancel_leave' );
    }
    else {
        Odoo::Ops::Pack->action( $self, $plan, model => 'hr.leave', record => $self->param('leave'), method => 'action_reset_confirm' );
    }
    return $plan;
}
1;
PM
put( "$root/lab36/lib/Odoo/Pack/Lab36/Ask.pm", <<'PM' );
package Odoo::Pack::Lab36::Ask;
use strict; use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use parent 'Odoo::Ops::Operation';
use Odoo::Ops::Pack;
sub op_name { 'lab36.ask' }
sub summary { 'what may this login do' }
sub params { { model => { type => 'str', required => 1 }, op => { type => 'str', default => 'read' }, groups => { type => 'str' } } }
sub read_scope { { 'res.users' => ['has_group'], 'ir.model.data' => ['check_object_reference'], 'hr.leave' => [ 'check_access_rights', 'has_access' ], 'res.partner' => [ 'check_access_rights', 'has_access' ] } }
sub report ($self) {
    return { may => Odoo::Ops::Pack->may( $self, $self->param('model'), $self->param('op') ),
        ( defined $self->param('groups') ? ( has => Odoo::Ops::Pack->has_groups( $self, split /,/, $self->param('groups') ) ) : () ) };
}
1;
PM

my $f = sub { { type => 'char', store => 1 } };
my $i = sub { { type => 'integer', store => 1 } };
my %fields = (
    'hr.leave' => { id => $i->(), display_name => $f->(), state => $f->(), name => $f->() },
    'hr.holidays.cancel.leave' => { id => $i->(), reason => $f->(), display_name => $f->() },
    'ir.module.module' => { id => $i->(), name => $f->(), state => $f->() },
    'res.partner' => { id => $i->(), name => $f->() },
);
my $fake = Odoo::Test::FakeOdoo->new(
    series => 18, fields => \%fields,
    records => {
        'hr.leave' => [ { id => 5, display_name => 'Ann: time off', name => 'time off', state => 'validate' }, { id => 6, display_name => 'Bob', name => 'b', state => 'confirm' } ],
        'ir.module.module' => [ map { { name => $_, state => 'installed' } } qw(hr_holidays hr) ],
    },
    methods => {
        'hr.holidays.cancel.leave.action_cancel_leave' => sub ( $fk, $a, $kw ) {
            my $w = $fk->record( 'hr.holidays.cancel.leave', $a->[0][0] );
            $fk->record( 'hr.leave', $kw->{context}{default_leave_id} )->{state} = 'cancel';
            return undef;
        },
        'hr.leave.action_reset_confirm' => sub ( $fk, $a, $kw ) { $fk->record( 'hr.leave', $a->[0][0] )->{state} = 'confirm'; return undef },
        'hr.leave.has_access' => sub ( $fk, $a, $kw ) { return $a->[1] eq 'read' ? JSON::PP::true : JSON::PP::false },
        'res.partner.has_access' => sub { JSON::PP::true },
        'res.users.has_group' => sub ( $fk, $a, $kw ) { return $a->[1] eq 'base.group_user' ? JSON::PP::true : JSON::PP::false },
        'ir.model.data.check_object_reference' => sub { [ 'res.groups', 1 ] },
    },
);
sub ctx_for (%conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ['behaviours'] );
}
my $reg = Odoo::Ops::Registry->new( cache_dir => "$tmp/cache", pack_dirs => [$root], packs => 1 );
is( ( $reg->refused )[0], undef, 'the pack loads' ) or diag explain [ $reg->refused ];
sub run_op ( $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for(), params => \%p )->run }
my $n = 0;
sub go ($plan) {
    my $d = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => 'tester' );
    return Odoo::Ops::Runner->apply( ctx_for( allow_writes => 1, approval => 'none' ), $plan, dir => $d );
}

# ---- O-27: the wizard
my $plan = run_op( 'lab36.cancel', leave => 5 );
is_deeply( $plan->buckets, { wizard => 1 }, 'the plan holds the wizard change' );
my $c = $plan->changes->[0];
is_deeply( [ @$c{qw(action handler kind model)} ], [ 'custom', 'core.wizard', 'wizard', 'hr.holidays.cancel.leave' ], 'it is the change core.wizard makes' );
like( $c->{line}, qr/hr\.holidays\.cancel\.leave action_cancel_leave for hr\.leave 5.*state validate/, 'with its plan line (the state as read now)' );
my $res = go($plan);
ok( $res->ok, 'applied' ) or diag explain $res->to_hash->{failed_changes};
is( $fake->record( 'hr.leave', 5 )->{state}, 'cancel', 'the leave is cancelled by the wizard' );
like( $res->to_hash->{custom}[0]{returned}{says}, qr/action_cancel_leave; hr\.leave 5 \(Ann: time off\): state validate -> cancel/, 'the answer says the state before and after' );
my ( undef, $jc ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
is( $jc->[0]{outcome}, 'done', 'journalled done' );
is( $jc->[0]{handler}, 'core.wizard', '... under the core handler' );
is( $res->to_hash->{verified} + $res->to_hash->{not_verified}, 1, 'read back (verified or counted not verified)' );
my $undo = Odoo::Ops::Runner->revert_plan( ctx_for(), $res->to_hash->{journal} );
is( $undo->changes->[0]{handler}, 'core.action', 'the revert plans the behaviour file\'s undo' );
like( $undo->changes->[0]{line}, qr/hr\.leave 5.*action_reset_confirm/, '... action_reset_confirm on the leave' );
my $ur = Odoo::Ops::Runner->apply( ctx_for( allow_writes => 1, approval => 'none' ), $undo, dir => do { my $d = "$tmp/runs/rev"; mkdir $d; $undo->save("$d/plan.json"); Odoo::Ops::Runs->index_plan( $d, $undo, now => time, by => 'tester' ); $d } );
ok( $ur->ok, 'the revert applies' ) or diag explain $ur->to_hash->{failed_changes};
is( $fake->record( 'hr.leave', 5 )->{state}, 'confirm', '... and the leave is back' );

# a wizard that is not listed is refused as core.wizard refuses it
my $e = caught { run_op( 'lab36.cancel', leave => 5, reason => 'x', how => 'unlisted' ) };
is( $e && $e->code, 'unlisted-wizard', 'an unlisted wizard is refused, as core.wizard does' );

# an unknown record is a hold in the pack's own bucket
$plan = run_op( 'lab36.cancel', leave => 99 );
is_deeply( $plan->buckets, { 'unknown-record' => 1 }, 'an unknown leave is held' );

# ---- O-27: the action
$fake->record( 'hr.leave', 6 )->{state} = 'refuse';
$plan = run_op( 'lab36.cancel', leave => 6, how => 'action' );
is_deeply( $plan->buckets, { call => 1 }, 'the action change is in the call bucket' );
$res = go($plan);
ok( $res->ok, 'applied' ) or diag explain $res->to_hash->{failed_changes};
is( $fake->record( 'hr.leave', 6 )->{state}, 'confirm', 'the leave is reset by the action' );
like( $res->to_hash->{custom}[0]{returned}{says}, qr/state refuse -> confirm/, '... with the state before and after' );

# the scope the pack declares holds: a pack that does not declare the wizard's model is refused at plan time
{
    package Odoo::Test::NoScope;
    our @ISA = ('Odoo::Pack::Lab36::Cancel');
    sub write_scope { { 'hr.leave' => ['read'] } }
    sub op_name { 'lab36.noscope' }
}
my $ns = Odoo::Test::NoScope->new( ctx => ctx_for(), params => { leave => 5 } );
$e = caught { $ns->run };
is( $e && $e->code, 'scope', 'a pack that does not declare what the wizard calls is refused scope' );
like( $e->message, qr/hr\.holidays\.cancel\.leave\.create/, '... naming the call' );

# ---- O-29: may and has_groups
my $r = run_op( 'lab36.ask', model => 'hr.leave', op => 'read' );
is( $r->{may}, 1, 'may: read of hr.leave' );
$r = run_op( 'lab36.ask', model => 'hr.leave', op => 'unlink' );
is( $r->{may}, 0, 'may: unlink of hr.leave is refused to this login' );
is( ( run_op( 'lab36.ask', model => 'res.partner', op => 'create' ) )->{may}, 1, 'may: create of res.partner' );
$e = caught { run_op( 'lab36.ask', model => 'hr.leave', op => 'delete' ) };
is( $e && $e->kind, 'usage', 'an operation that is not read, write, create or unlink is usage' );
like( $e->message, qr/read, write, create, unlink, got 'delete'/, '... naming it' );
$e = caught { run_op( 'lab36.ask', model => 'leave', op => 'read' ) };
like( $e && $e->message, qr/physical model name/, 'a model without a dot is usage' );
$r = run_op( 'lab36.ask', model => 'hr.leave', groups => 'base.group_user,sales_team.group_x' );
is_deeply( $r->{has}{groups}, { 'base.group_user' => 1, 'sales_team.group_x' => 0 }, 'has_groups: held and not held' );

# on 16 the model method with raise_exception false; the series picks the method
my @sent;
my $fake16 = Odoo::Test::FakeOdoo->new( series => 16, fields => \%fields, records => { 'ir.module.module' => [] },
    methods => { 'res.partner.check_access_rights' => sub ( $fk, $a, $kw ) { push @sent, [ $a, $kw ]; return JSON::PP::false } } );
my $ctx16 = Odoo::Ops::Context->new(
    config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
    credential => { login => 'tester', api_key => 'k' }, transport => $fake16, retries => [0], profile_dirs => ['behaviours'] );
my $ask = $reg->class_for('lab36.ask')->new( ctx => $ctx16, params => { model => 'res.partner', op => 'write' } );
my $a16 = $ask->run;
is( $a16->{may}, 0, '16: check_access_rights answered false' );
is_deeply( $sent[0][0], ['write'], '... asked for the operation' );
ok( !$sent[0][1]{raise_exception}, '... with raise_exception false' );

done_testing;
