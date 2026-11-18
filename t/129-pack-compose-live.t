use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# lab-36 O-27 live, on oomhr18 (Odoo 18 with hr_holidays): a pack's plan cancels a leave through core.wizard's change
# (hr.holidays.cancel.leave, then action_cancel_leave, as the OOM Lab did by hand), through Odoo::Ops::Pack->wizard, and takes it
# back through Odoo::Ops::Pack->action (action_reset_confirm); the apply is journalled and read back and the revert plans the
# behaviour file's undo. One stamped leave is made for the employee of the login the config runs as (Odoo cancels only the
# acting user's own leave) and removed at the end; nothing else is touched.
# Run it as the administrator: LIVE_AS_ADMIN=1 ./scripts/live-proof.sh oomhr18 t/129-pack-compose-live.t
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_LAB36=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_LAB36=1 to run the lab-36 live test' if ( $ENV{ODOO_OOM_LIVE_LAB36} // '' ) ne '1';

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);
my $ctx = Odoo::Ops::Context->new( config => $cfg );
sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
my $series = $ctx->client->server_series;
plan skip_all => "the cancel wizard is read for Odoo 18; this server is $series" if $series != 18;
sub installed ($n) { scalar @{ rpc( 'ir.module.module', 'search_read', [ [ [ 'name', '=', $n ], [ 'state', '=', 'installed' ] ] ], { fields => ['name'] } ) } }
plan skip_all => 'hr_holidays is not installed here' if !installed('hr_holidays');
my $me  = rpc( 'res.users', 'read', [ [ $ctx->client->uid ], ['employee_ids'] ] )->[0];
my ($emp) = @{ $me->{employee_ids} };
plan skip_all => 'the login the config runs as has no employee: Odoo cancels only the acting user\'s own leave' if !$emp;
ok( $ctx->client->uid, "signed in on Odoo $series as a login with employee $emp" );

my $stamp = 'l36-' . substr( time, -6 );
my ($type) = map { $_->{id} } @{ rpc( 'hr.leave.type', 'search_read', [ [ [ 'requires_allocation', '=', 'no' ], [ 'leave_validation_type', '!=', 'no_validation' ] ] ], { fields => ['id'], limit => 1 } ) };
plan skip_all => 'no leave type that needs no allocation here' if !$type;
my $leave;
for my $day ( 14 .. 28 ) {
    my $d = sprintf '2029-03-%02d', $day;

    $leave = eval { my $id = rpc( 'hr.leave', 'create', [ { name => "OOM $stamp lab-36", holiday_status_id => $type, employee_id => $emp, request_date_from => $d, request_date_to => $d, request_unit_half => JSON::PP::false } ] ); ref $id ? $id->[0] : $id };
    last if $leave;
}
plan skip_all => 'a stamped leave could not be made: ' . ( ( split /\n/, "$@" )[0] ) if !$leave;
END {
    if ($leave) {
        eval { rpc( 'hr.leave', 'unlink', [ [$leave] ] ) };
        my $err  = $@;
        my $left = eval { rpc( 'hr.leave', 'search', [ [ [ 'id', '=', $leave ] ] ] ) } // [$leave];
        diag "LEFT: hr.leave $leave (" . ( ( split /\n/, "$err" )[0] // '' ) . ')' if @$left;
    }
}
sub state () { rpc( 'hr.leave', 'read', [ [$leave], ['state'] ] )->[0]{state} }
diag "FACT the stamped leave $leave is made in state " . state();
# Odoo cancels a leave that is validated and starts today or later: the leave is approved first (seeding, as the administrator)
rpc( 'hr.leave', 'action_approve', [ [$leave] ] );
diag "FACT after action_approve the leave reads " . state();
plan skip_all => 'the stamped leave could not be validated here (state ' . state() . ')' if state() ne 'validate';

# the pack: the one operation, composing the wizard and the action
my $tmp  = tempdir( 'pack-XXXX', DIR => $runs, CLEANUP => 1 );
my $root = "$tmp/packs";
sub put ( $path, $text ) { make_path( ( $path =~ m{\A(.*)/[^/]+\z} )[0] ); open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
put( "$root/lab36/pack.yaml", "name: lab36\nversion: 1.0.0\noom_min: \"0.30\"\nnamespace: Odoo::Pack::Lab36\nseries: [18]\nsummary: composes core.wizard and core.action\n" );
put( "$root/lab36/lib/Odoo/Pack/Lab36/Cancel.pm", <<'PM' );
package Odoo::Pack::Lab36::Cancel;
use strict; use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use parent 'Odoo::Ops::Operation';
use Odoo::Ops::Pack;
sub op_name { 'lab36.cancel' }
sub summary { 'cancel a leave through its wizard, or reset it' }
sub params { { leave => { type => 'int', required => 1 }, reason => { type => 'str', default => 'booked in error' }, how => { type => 'str', default => 'wizard' } } }
sub buckets { [ { name => 'wizard', meaning => 'the wizard is created and its method called' }, { name => 'call', meaning => 'the action is called' } ] }
sub holds { [ { name => 'unknown-record', meaning => 'no such leave' } ] }
sub read_scope { { 'ir.module.module' => ['search_read'], 'hr.leave' => [ 'search_read', 'read' ] } }
sub write_scope { { 'hr.holidays.cancel.leave' => [ 'create', 'action_cancel_leave' ], 'hr.leave' => [ 'read', 'action_reset_confirm' ] } }
sub plan ($self) {
    my $plan = $self->new_plan( input_count => 1 );
    if ( $self->param('how') eq 'wizard' ) {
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
my $reg = Odoo::Ops::Registry->new( cache_dir => "$tmp/cache", pack_dirs => [$root], packs => 1 );
ok( $reg->class_for('lab36.cancel'), 'the pack loads' ) or diag explain [ $reg->refused ];
sub run_op (%p) { $reg->class_for('lab36.cancel')->new( ctx => $ctx, params => \%p )->run }
sub apply ($plan) {
    my $dir = tempdir( 'run-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub failmsg ($r) { join ' | ', map { $_->{message} =~ s/\s+/ /gr } @{ $r->to_hash->{failed_changes} } }

my $was = state();
my $plan = run_op( leave => $leave, reason => "$stamp booked in error" );
is_deeply( $plan->buckets, { wizard => 1 }, 'the pack plan holds the wizard change' );
my $c = $plan->changes->[0];
is_deeply( [ @$c{qw(action handler kind model)} ], [ 'custom', 'core.wizard', 'wizard', 'hr.holidays.cancel.leave' ], 'it is the change core.wizard makes' );
like( $c->{line}, qr/hr\.holidays\.cancel\.leave action_cancel_leave for hr\.leave $leave/, 'with the wizard, its method and the leave' );
my $r = apply($plan);
ok( $r->ok, 'applied: Odoo cancelled the leave through the wizard' ) or diag failmsg($r);
diag 'FACT ' . $r->to_hash->{custom}[0]{returned}{says};
isnt( state(), $was, "the leave left '$was': it reads '" . state() . "'" );
my ( undef, $jl ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} );
is_deeply( [ @{ $jl->[0] }{qw(outcome handler)} ], [ 'done', 'core.wizard' ], 'journalled done, under the core handler' );
is( $r->to_hash->{verified} + $r->to_hash->{not_verified}, 1, 'read back (verified or counted not verified)' );
is_deeply( $jl->[0]{returned}{state_before}, { $leave => { state => $was } }, 'the journal holds the state before' ) or diag explain $jl->[0]{returned};
is( $jl->[0]{returned}{state_after}{$leave}{state}, state(), '... and after, as read' );

# the revert plans the behaviour file's undo, and applies
my $undo = Odoo::Ops::Runner->revert_plan( $ctx, $r->to_hash->{journal} );
is( $undo->changes->[0]{handler}, 'core.action', 'the revert plans the undo of the behaviour file' );
my $ur = apply($undo);
ok( $ur->ok, 'the revert applies' ) or diag failmsg($ur);
is( state(), 'confirm', "... and the leave is reset to 'confirm' (the undo, action_reset_confirm, goes back to confirm; it does not re-approve)" );

# the action, composed the same way, takes a cancelled leave back too (the leave is approved again first, as seeding)
rpc( 'hr.leave', 'action_approve', [ [$leave] ] );
is( state(), 'validate', 'the leave is validated again' );
my $again = apply( run_op( leave => $leave, reason => "$stamp again" ) );
ok( $again->ok, 'cancelled again' ) or diag failmsg($again);
my $ap = run_op( leave => $leave, how => 'action' );
is_deeply( $ap->buckets, { call => 1 }, 'the action change is in the call bucket' );
like( $ap->changes->[0]{line}, qr/hr\.leave $leave.*action_reset_confirm/, 'its line names the leave and the method' );
my $ar = apply($ap);
ok( $ar->ok, 'applied: the action resets it' ) or diag failmsg($ar);
is( state(), 'confirm', "... the leave is reset to 'confirm'" );
diag 'FACT ' . $ar->to_hash->{custom}[0]{returned}{says};

done_testing;
