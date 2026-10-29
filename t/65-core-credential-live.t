use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib q(t/lib);

# docs/specs/cred-1.md live: core.credential on a disposable Odoo. A stamped internal user
# (cr1-1018-N) changes their own password (the new one signs in, the old one does not; a wrong
# old password and a refused new one are Odoo's words), turns two-factor on in Odoo's own wizard
# (the secret and the URI once, a wrong code, the right one, the secret in a 0600 file for the
# test's own code and removed), signs in through the TOTP step of the session transport, turns
# two-factor off, and changes the password once more through oom-ops with the secrets on
# standard input. The audit, every answer and every output are searched for each secret. The
# user is removed at the end (archived when Odoo will not delete it).
# Gated: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_SESSION=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_SESSION=1 to run the live credential test' if ( $ENV{ODOO_OOM_LIVE_SESSION} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Credential;
use Odoo::Ops::Totp;
use Odoo::Ops::Trail;
use Odoo::Transport::Session;

my $cfg0 = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg0->allow_writes;
my $runs = $cfg0->get('runs_dir') or plan skip_all => 'config has no runs_dir';
mkdir $runs if !-d $runs;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($e) { ref $e && $e->isa('Odoo::Error') ? ( $e->fault_category // $e->kind ) . ': ' . $e->message : "$e" }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die $!; chmod 0600, $path; print {$fh} $text; close $fh }
sub tree ($dir) { opendir my $dh, $dir or return (); my @f = sort grep { !/^\./ } readdir $dh; closedir $dh; return @f }

my %http = map { $_ => $cfg0->get($_) } grep { defined $cfg0->get($_) } qw(url ssl_ca_file);
my $db   = $cfg0->get('db');
my $odoo = Odoo::Client->new( %http, db => $db, login => $cfg0->get('login'),
    api_key_file => $cfg0->get('api_key_file') // $cfg0->get('password_file'),
    transport => $cfg0->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
plan skip_all => 'this instance has no auth_totp' if !$odoo->model('res.users')->fields->{totp_enabled};

my $stamp = 'cr1-1018-' . substr( time, -6 );
my $login = "$stamp\@oom.example";
my @pw    = map { "Pw$_-$stamp-" . join '', map { ( 'a' .. 'z' )[ rand 26 ] } 1 .. 6 } 0 .. 4;
my $dir   = tempdir( 'credential-XXXX', DIR => $runs, CLEANUP => 1 );
my $audit = "$dir/audit.jsonl";
my $uid;
my $cur;    # the password the user has now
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

# a config like the ops config, with an audit file
{
    open my $in, '<', $conf_path or die;
    my @keep = grep { !/^\s*(?:audit_\w+)\s*=/ } <$in>;
    close $in;
    spew( "$dir/audited.conf", join( '', @keep ) . "\naudit_log = $audit\naudit_level = transaction\nactor = cr1-live\n" );
}
my $cfg = Odoo::Ops::Config->load("$dir/audited.conf");

$uid = $odoo->model('res.users')->create( { name => "OOM credential test $stamp", login => $login, email => $login, password => $pw[0],
    # Internal User only: without groups_id a new user gets the template user's groups
    ( $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id' ) => [ [ 6, 0, [ $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ 'base', 'group_user' ] )->[1] ] ] ] } );
ok( $uid, "test user $login made" );
$cur = $pw[0];

sub ctx_pw ($pw) { Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, password => $pw } ) }
sub cred ( $ctx, %p ) { Odoo::Ops::Core::Credential->new( ctx => $ctx, params => {%p} ) }
my @said;    # every answer and every error text
sub said (@x) { push @said, map { ref $_ ? JSON::PP->new->canonical->encode($_) : "$_" } @x }
sub signs_in ($pw) { my $t = Odoo::Transport::Session->new(%http); my $r = eval { $t->authenticate( $db, $login, $pw ) }; my $e = $@; eval { $t->destroy } if $r && !$r->{pending}; return $r ? $r : $e }

# --- change-password -------------------------------------------------------------------------------------
my $ctx = ctx_pw( $pw[0] );
my $r = cred( $ctx, action => 'change-password' )->perform( old => $pw[0], new => $pw[1] );
said($r);
is_deeply( $r, { action => 'change-password', answer => 1 }, "change-password: Odoo's answer" );
$cur = $pw[1];
is( ( signs_in( $pw[1] ) )->{uid}, $uid, 'the new password signs in' );
my $old = signs_in( $pw[0] );
ok( ref $old && $old->isa('Odoo::Error') && $old->is_invalid_credential, 'the old one does not' ) or diag why($old);
ok( !$odoo->verify_credentials( $login, $pw[0] ), 'and Odoo\'s own authenticate refuses it' );

# Odoo ends the session the change was made on: a second call on it is not answered
my $after = caught { cred( $ctx, action => 'change-password' )->perform( old => $pw[1], new => $pw[2] ) };
said("$after") if $after;
ok( $after, 'the session the password was changed on is ended by Odoo: a second call on it is refused' );
diag 'a second call on the changed session: ' . ( $after ? why($after) : 'answered' );

my $e = caught { cred( ctx_pw($cur), action => 'change-password' )->perform( old => "$cur-wrong", new => $pw[3] ) };
said("$e");
ok( ref $e && $e->is_invalid_credential, 'a wrong old password is the credential fault' ) or diag why($e);
diag "Odoo's words for a wrong old password on $series: " . ( $e ? $e->message : '' );
$e = caught { cred( ctx_pw($cur), action => 'change-password' )->perform( old => $cur, new => '   ' ) };
said("$e");
ok( ref $e && $e->is_fault, 'a blank new password is refused by Odoo' ) or diag why($e);
diag "Odoo's words for a blank new password on $series: " . ( $e ? $e->message : '' );
ok( signs_in($cur)->{uid}, 'the password is unchanged after the refusals' );

# a policy: tried with a very short one; if the instance has none, it is changed back
{
    my $c = ctx_pw($cur);
    my $res = eval { cred( $c, action => 'change-password' )->perform( old => $cur, new => 'a' ) };
    my $pe = $@;
    if ($res) {
        diag "Odoo $series has no password policy that refuses a one-character password; changed back";
        my $back = cred( ctx_pw('a'), action => 'change-password' )->perform( old => 'a', new => $cur );
        is( $back->{answer}, 1, 'changed back' );
    }
    else {
        said("$pe");
        diag "Odoo's words for a policy refusal on $series: " . why($pe);
        pass('a password the policy refuses is refused');
    }
}

# --- two-factor on: the secret and the URI once, a wrong code, the right one ----------------------------
my $secret_file = "$dir/totp.secret";
my $one = cred( ctx_pw($cur), action => 'totp-enable' )->perform( password => $cur );
ok( $one->{wizard} && length $one->{secret} && ( $one->{uri} // '' ) =~ m{^otpauth://totp/}, 'totp-enable step one: the wizard, the secret and the URI' )
    or diag join ',', sort keys %$one;
spew( $secret_file, "$one->{secret}\n" );
my ($raw) = map { s/\s//g; $_ } ( $one->{secret} );
ok( !$odoo->model('res.users')->read_one( $uid, ['totp_enabled'] )->{totp_enabled}, 'two-factor is not on after step one' );
my $last = int( time / 30 );
my $good = Odoo::Ops::Totp->code( $raw, time => $last * 30 );
my $bad  = sprintf '%06d', ( $good + 123457 ) % 1_000_000;
$e = caught { cred( ctx_pw($cur), action => 'totp-enable', wizard => $one->{wizard} )->perform( password => $cur, code => $bad ) };
said("$e");
ok( $e, 'a wrong code is refused' ) or diag 'no error';
diag "Odoo's words for a wrong enable code on $series: " . ( $e ? why($e) : '' );
ok( !$odoo->model('res.users')->read_one( $uid, ['totp_enabled'] )->{totp_enabled}, 'two-factor is still off' );
my $live = ctx_pw($cur);    # a session opened before two-factor is on
my $two = cred( $live, action => 'totp-enable', wizard => $one->{wizard} )->perform( password => $cur, code => $good );
said($two);
is_deeply( $two, { action => 'totp-enable', step => 'enabled', two_factor => 'on', verified => 1 }, 'step two: on, read back' );
ok( $odoo->model('res.users')->read_one( $uid, ['totp_enabled'] )->{totp_enabled}, 'and Odoo says so' );

# the next code Odoo has not seen (a later counter, never beyond the next step)
sub next_code () {
    my $secret = slurp($secret_file);
    $secret =~ s/\s//g;
    my $want = $last + 1;
    sleep 1 while int( time / 30 ) + 1 < $want;
    $last = $want;
    return Odoo::Ops::Totp->code( $secret, time => $want * 30 );
}

# --- sign in through OOM's TOTP step, then the session turns two-factor off ----------------------------
my $t = Odoo::Transport::Session->new(%http);
is_deeply( $t->authenticate( $db, $login, $cur ), { second_factor => 'totp', pending => 1 }, 'the password alone now answers second_factor' );
my $id = $t->complete_totp( next_code() );
is( $id->{uid}, $uid, 'the code opens the session' );
my $sctx = Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, session => $t->session_id } );
my $off = cred( $sctx, action => 'totp-disable' )->perform( password => $cur );
said($off);
is_deeply( $off, { action => 'totp-disable', two_factor => 'off', verified => 1 }, 'totp-disable on that session: off, read back' );
ok( !$odoo->model('res.users')->read_one( $uid, ['totp_enabled'] )->{totp_enabled}, 'and Odoo says so' );
eval { $t->destroy };
ok( signs_in($cur)->{uid}, 'the password signs in without a code again' );

# the live session of step two (opened before two-factor was on) was Odoo's own to keep or end
$e = caught { cred( ctx_pw($cur), action => 'totp-disable' )->perform( password => "$cur-wrong" ) };
said("$e");
ok( $e, 'totp-disable with a wrong password is refused at the identity check' );
diag "Odoo's words for a wrong identity check on $series: " . ( $e ? why($e) : '' );

# --- the command line: the secrets on standard input -----------------------------------------------------
{
    spew( "$dir/user.pw", "$cur\n" );
    open my $in, '<', $conf_path or die;
    my @keep = grep { !/^\s*(?:login|api_key_file|password_file|credential|transport)\s*=/ } <$in>;
    close $in;
    spew( "$dir/user.conf", join( '', @keep ) . "\nlogin = $login\ncredential = password\npassword_file = $dir/user.pw\naudit_log = $audit\n" );
    spew( "$dir/in", "$cur\n$pw[4]\n" );
    my $out = qx($^X bin/oom-ops run core.credential --set action=change-password --conf $dir/user.conf < $dir/in 2>$dir/err);
    is( $? >> 8, 0, 'oom-ops run core.credential change-password: exit 0' ) or diag slurp("$dir/err");
    my $j = eval { JSON::PP->new->decode($out) } // {};
    is_deeply( $j, { action => 'change-password', answer => 1 }, 'it prints what is now true' );
    said( $out, slurp("$dir/err") );
    $cur = $pw[4];
    ok( signs_in($cur)->{uid}, 'the new password signs in' );
    # a --set secret is refused
    my $o2 = qx($^X bin/oom-ops run core.credential --set action=change-password --set old=x --conf $dir/user.conf < $dir/in 2>$dir/err);
    isnt( $? >> 8, 0, 'a secret as --set is refused' );
    said( $o2, slurp("$dir/err") );
}

# --- nothing at rest, nothing echoed ---------------------------------------------------------------------------
is_deeply( [ grep { /core\.credential/ } tree($runs) ], [], 'no run folder of core.credential was made in runs_dir' );
my $trail = slurp($audit);
my @ev = grep { $_->{event} eq 'credential' } map { JSON::PP->new->decode($_) } split /\n/, $trail;
cmp_ok( scalar @ev, '>=', 8, 'the audit has the credential events (' . scalar(@ev) . ')' );
is_deeply( [ sort { $a cmp $b } keys %{ { map { $_->{action} => 1 } @ev } } ], [qw(change-password totp-disable totp-enable)], 'for the three actions' );
ok( ( grep { $_->{outcome} eq 'ok' } @ev ) && ( grep { $_->{outcome} ne 'ok' } @ev ), 'with their outcomes, the successes and the refusals' );
ok( ( !grep { $_->{login} ne $login } @ev ), 'all as the user' );
my $said = join "\n", @said;
for my $s ( @pw, $raw, "$pw[0]-wrong" ) {
    next if !length $s;
    unlike( $trail, qr/\Q$s\E/, 'the audit holds no secret' );
    unlike( $said,  qr/\Q$s\E/, 'no answer, error or output holds one' ) if $s ne $raw;
}
unlike( $trail, qr/\Q$one->{uri}\E/, 'nor the URI' );
unlike( $trail, qr/\Q$good\E|\Q$bad\E/, 'nor a code' );
diag 'credential events: ' . join ', ', map { "$_->{action}/$_->{outcome}" . ( $_->{fault_category} ? "($_->{fault_category})" : '' ) } @ev;

done_testing;
