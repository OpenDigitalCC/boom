use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use Time::HiRes ();
use lib q(t/lib);

# docs/specs/session-2.md live: Odoo's two-factor step through the session transport,
# on a disposable Odoo. A stamped internal user is made and given two-factor through
# auth_totp's own wizard (the secret goes to a 0600 file under the runs directory and is
# removed at the end). Then: sign-in answers second_factor; a wrong code is a
# second-factor fault and the pending sign-in stays open; the right code opens the
# session; a read is made as that user; remember returns Odoo's trusted-device cookie
# and a later sign-in with it needs no code; sign-out. The route and the fields found
# are diag lines. The user is removed (archived when Odoo will not delete it).
# Gated: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_SESSION=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_SESSION=1 to run the live session test' if ( $ENV{ODOO_OOM_LIVE_SESSION} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::User;
use Odoo::Ops::Totp;
use Odoo::Transport::Session;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
mkdir $runs if !-d $runs;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($e) { ref $e && $e->isa('Odoo::Error') ? ( $e->fault_category // $e->kind ) . ': ' . $e->message : "$e" }

my %http   = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $db     = $cfg->get('db');
# unguarded, as t/35: the connection's login with its key file, or with its password file
my $odoo   = Odoo::Client->new( %http, db => $db, login => $cfg->get('login'),
    api_key_file => $cfg->get('api_key_file') // $cfg->get('password_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
plan skip_all => 'this instance has no auth_totp' if !$odoo->model('res.users')->fields->{totp_enabled};

my $stamp = 's2-1017-' . substr( time, -6 );
my $login = "$stamp\@oom.example";
my $pw    = "Pw-$stamp-x";
my $dir   = tempdir( 'session-totp-XXXX', DIR => $runs, CLEANUP => 1 );
my $uid;
END {
    if ($uid) {
        my $ok = eval { $odoo->model('res.users')->unlink( [$uid] ); 1 };
        if ( !$ok ) {
            my $why = $@;
            eval { $odoo->model('res.users')->write( [$uid], { active => 0 } ) };
            diag "user $login could not be deleted (" . why($why) . '); archived';
        }
    }
}

$uid = $odoo->model('res.users')->create( { name => "OOM session test $stamp", login => $login, email => $login, password => $pw,
    # Internal User only: without groups_id a new user gets the template user's groups
    ( $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id' ) => [ [ 6, 0, [ $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ 'base', 'group_user' ] )->[1] ] ] ] } );
ok( $uid, "test user $login made" );

# --- two-factor on, through auth_totp's own wizard, as the user ----------------------------
my $secret_file = "$dir/totp.secret";
my $last;    # the counter of the last code given
{
    my ( $as, $web ) = Odoo::Ops::Core::User->_as_user( $odoo, $login, $pw );
    my $act = $as->model('res.users')->call( 'action_totp_enable_wizard', [ [$uid] ] );
    $act = Odoo::Ops::Core::User->_identity_check( $as, $act, $pw, $series );
    my $wm     = $as->model('auth_totp.wizard');
    my $secret = $wm->read_one( $act->{res_id}, ['secret'] )->{secret};
    ok( $secret, 'the wizard gave a secret' );
    open my $fh, '>', $secret_file or die $!;
    chmod 0600, $secret_file;
    print {$fh} "$secret\n";
    close $fh;
    $last = int( time / 30 );
    my $code = Odoo::Ops::Totp->code( $secret, time => $last * 30 );
    if ( $series < 19 ) { $wm->write( $act->{res_id}, { code => $code } ); $wm->call( 'enable', [ [ $act->{res_id} ] ] ) }
    else                { $wm->call( 'enable', [ [ $act->{res_id} ] ], context => { code => $code } ) }
    eval { $web->destroy };
}
ok( $odoo->model('res.users')->read_one( $uid, ['totp_enabled'] )->{totp_enabled}, 'two-factor is on for the user' );

# the next code Odoo has not seen: a counter after the last given, never beyond the next step
sub next_code () {
    open my $fh, '<', $secret_file or die $!;
    chomp( my $secret = <$fh> );
    close $fh;
    my $want = $last + 1;
    sleep 1 while int( time / 30 ) + 1 < $want;
    $last = $want;
    return Odoo::Ops::Totp->code( $secret, time => $want * 30 );
}
sub wrong_code () { my $c = next_code(); $last--; return sprintf '%06d', ( $c + 123457 ) % 1_000_000 }

# --- sign-in: the pending answer, a wrong code, the right one ------------------------------
my $t = Odoo::Transport::Session->new(%http);
my $r = $t->authenticate( $db, $login, $pw );
is_deeply( $r, { second_factor => 'totp', pending => 1 }, 'the password sign-in answers second_factor totp, pending' );
ok( $t->pending && defined $t->session_id, 'the half-open session is held' );
my $sid = $t->session_id;

my $e = caught { $t->call( 'object', 'execute_kw', $db, 0, '', 'res.users', 'read', [ [$uid], ['login'] ], {} ) };
ok( $e && $e->fault_category eq 'second-factor-required', 'a call while pending is second-factor-required' ) or diag why($e);

$e = caught { $t->complete_totp( wrong_code() ) };
ok( $e && $e->isa('Odoo::Error') && $e->is_wrong_code, 'a wrong code is a fault of category second-factor' ) or diag why($e);
diag "Odoo's words for a wrong code on $series: " . ( $e ? $e->message : '' );
ok( $t->pending, 'the pending sign-in stays open after a wrong code' );

# a pending session carried to another request
my $later = $t->resume_pending( session => $t->session_id );
my $id = $later->complete_totp( next_code() );
is( $id->{uid}, $uid, 'the right code opens the session as the user (through a resumed pending transport)' );
is( $id->{login}, $login, 'and names the login' );
ok( !$later->pending, 'no longer pending' );
my $as = Odoo::Client->new( %http, db => $db, transport => $later, retries => [0] );
my $me = $as->model('res.users')->read_one( $uid, [ 'login', 'name' ] );
is( $me->{login}, $login, 'a read as that user' );
ok( $later->destroy, 'sign-out' );
$e = caught { $as->model('res.users')->read_one( $uid, ['login'] ) };
ok( $e && ref $e && $e->can('is_session_expired') && ( $e->is_session_expired || $e->kind eq 'fault' ), 'and the session is gone at Odoo' ) or diag why($e);

# --- remember: the trusted-device cookie ---------------------------------------------------
my $t2 = Odoo::Transport::Session->new(%http);
$t2->authenticate( $db, $login, $pw );
my $id2 = $t2->complete_totp( next_code(), remember => 1 );
is( $id2->{uid}, $uid, 'sign-in with remember' );
my $td = $id2->{trusted_device};
ok( $td && $td->{name} && length $td->{value}, 'Odoo set a trusted-device cookie, returned as trusted_device' );
diag "trusted-device cookie on $series: " . ( $td ? $td->{name} : 'none' );
ok( !scalar( grep { $_ eq ( $td->{name} // '' ) } @{ $t2->cookies } ), 'the transport does not keep it' );
$t2->destroy;

my $t3 = Odoo::Transport::Session->new(%http);
my $id3 = $t3->authenticate( $db, $login, $pw, trusted_device => $td->{value} );
is( $id3->{uid}, $uid, 'a later sign-in with the trusted device needs no code' );
ok( !$t3->pending, 'not pending' );
# the person revokes their trusted devices (Odoo's own method, with its identity check); this also lets the user be deleted
my $as3 = Odoo::Client->new( %http, db => $db, transport => $t3, retries => [0] );
my $act = $as3->model('res.users')->call( 'revoke_all_devices', [ [$uid] ] );
Odoo::Ops::Core::User->_identity_check( $as3, $act, $pw, $series );
$t3->destroy;
my $t5 = Odoo::Transport::Session->new(%http);
is_deeply( $t5->authenticate( $db, $login, $pw, trusted_device => $td->{value} ), { second_factor => 'totp', pending => 1 }, 'a device Odoo no longer trusts is asked for a code again' );
$t5->destroy;

my $t4 = Odoo::Transport::Session->new(%http);
my $r4 = $t4->authenticate( $db, $login, $pw, trusted_device => 'not-a-device-' . $stamp );
is_deeply( $r4, { second_factor => 'totp', pending => 1 }, 'a device Odoo does not know is asked for a code' );
$t4->destroy;

# a wrong password stays a credential fault
$e = caught { Odoo::Transport::Session->new(%http)->authenticate( $db, $login, "$pw-no" ) };
ok( $e && $e->is_invalid_credential, 'a wrong password is credential, not second-factor' ) or diag why($e);

# the Context's fault
{
    my $copy = "$dir/pw.conf";
    open my $in, '<', $conf_path or die;
    my @keep = grep { !/^\s*(?:login|api_key_file|password_file|credential|transport)\s*=/ } <$in>;
    close $in;
    open my $pf, '>', "$dir/user.pw" or die; chmod 0600, "$dir/user.pw"; print {$pf} "$pw\n"; close $pf;
    open my $out, '>', $copy or die; chmod 0600, $copy;
    print {$out} @keep, "\nlogin = $login\ncredential = password\npassword_file = $dir/user.pw\n";
    close $out;
    my $c2 = Odoo::Ops::Config->load($copy);
    my $err = caught { Odoo::Ops::Context->new( config => $c2 ) };
    ok( $err && $err->kind eq 'fault' && $err->fault_category eq 'second-factor-required', 'a session Context for this user dies fault/second-factor-required' ) or diag why($err);
    like( $err ? $err->fix : '', qr/complete_totp/, 'with the fix line' );
    my $c3 = Odoo::Ops::Context->new( config => $c2, defer_login => 1 );
    $err = caught { $c3->open_session };
    ok( $err && $err->is_no_session, 'open_session dies the same way' );
    my $i3 = $c3->complete_totp( next_code() );
    is( $i3->{uid}, $uid, 'and complete_totp through the Context opens the session' );
    $c3->session_transport->destroy;
}

done_testing;
