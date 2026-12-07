use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Find ();
use lib 't/lib';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::User;
use Odoo::Ops::Journal;
use Odoo::Ops::Runner;
use Odoo::Tools::Accounts;
use Odoo::Test::AccountsFixture qw(make_instance ctx_for);

# perf-53: key-only logins. core.user key-only (on and off, the holds), the api-key row with key_only (one run, a
# failure at each step and the run that finishes it), the secret that is never written, and oom-accounts' use and
# key_only (provision stage 3, rotate, probe, handover).

my $tmp = tempdir( CLEANUP => 1 );
my $n   = 0;
sub spew ($path, $text, $mode = 0600) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub first_line ($path) { my $t = slurp($path); $t =~ s/\n.*//s; $t }

# a world of one fake: its context, a plan, an apply
sub world ($series, %o) {
    my $dir  = "$tmp/w" . ++$n;
    mkdir $dir;
    my $fake = make_instance( $series, %o );
    return { fake => $fake, dir => $dir, series => $series };
}
sub ctx ($w, %c) { ctx_for( $w->{fake}, "$w->{dir}/runs", allow_writes => 1, approval => 'none', %c ) }
sub plan_of ($w, @rows) { Odoo::Ops::Core::User->new( ctx => ctx($w), params => { records => [@rows] } )->run }
sub apply ($w, $plan) { my $d = "$w->{dir}/run" . ++$n; mkdir $d; return Odoo::Ops::Runner->apply( ctx($w), $plan, dir => $d ) }
sub changes ($result) { ( Odoo::Ops::Journal->read( $result->to_hash->{journal} ) )[1] }
sub user ($w, $login) { ( grep { $_->{login} eq $login } map { $w->{fake}->record( 'res.users', $_ ) } @{ $w->{fake}->all_ids('res.users') } )[0] }
sub authenticates ($w, $login, $secret) { Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, api_key => $secret, transport => $w->{fake}, retries => [0] )->verify_credentials( $login, $secret ) ? 1 : 0 }

# an internal user with a password file, and a key made the way Odoo makes it (the api-key row)
sub add_user ($w, $login, %o) {
    my $g = $w->{series} >= 19 ? 'group_ids' : 'groups_id';
    $w->{fake}->_create( 'res.users', { login => $login, name => $login, email => $login, partner_id => 8, share => 0, $g => [ [ 6, 0, [10] ] ] } );
    $w->{fake}{pw}{$login} = "pw-of-$login";
    my $pwf = "$w->{dir}/$login.password";
    spew( $pwf, "pw-of-$login\n" );
    my $kf = "$w->{dir}/$login.key";
    if ( !$o{nokey} ) {
        my $p = plan_of( $w, { action => 'api-key', login => $login, password_file => $pwf, key_file => $kf, name => $o{name} // 'svc' } );
        die 'no key plan: ' . join( ',', keys %{ $p->buckets } ) if !$p->buckets->{'api-key'};
        die 'key apply failed' if !apply( $w, $p )->ok;
    }
    return ( $pwf, $kf );
}

# the totp secret the fake gave for a login, as Odoo shows it and as the wizard holds it, found in no file under a directory
sub secret_files ($w, $login, @dirs) {
    my $s = $w->{fake}{totp_secret_for}{$login} // return ('no secret was given');
    my @found;
    my $spaced = join ' ', $s =~ /(.{4})/g;
    File::Find::find( { no_chdir => 1, wanted => sub {
        return if !-f $_;
        my $t = slurp($_);
        push @found, $_ if index( $t, $s ) >= 0 || index( $t, $spaced ) >= 0;
    } }, @dirs );
    return @found;
}

sub err_of ($result) { join '|', map { ref $_->{error} ? $_->{error}{message} : $_->{error} // () } @{ changes($result) } }

for my $series ( 16, 18, 19 ) {
    subtest "series $series: key-only on and off" => sub {
        my $w = world( $series, portal => 1 );
        my ( $pwf, $kf ) = add_user( $w, 'svc@oom.example' );
        my $row = { action => 'key-only', login => 'svc@oom.example', key_only => 'on', password_file => $pwf };

        my $p = plan_of( $w, $row );
        is_deeply( $p->buckets, { 'key-only' => 1 }, 'a login with a key and a password file is planned' ) or diag explain $p->changes;
        like( join( ' ', @{ $p->notes } ), qr/web sign-in impossible.*minting a key impossible without an administrator.*only key_only: off reverses/, 'the plan says what it makes impossible' );
        my $r = apply( $w, $p );
        ok( $r->ok, 'applied' ) or diag err_of($r);
        is( user( $w, 'svc@oom.example' )->{totp_enabled}, 1, 'two-factor is on' );
        is( changes($r)->[0]{returned}{verified}, 1, 'and read back' );
        my $key = first_line($kf);
        ok( authenticates( $w, 'svc@oom.example', $key ), 'the key still authenticates' );
        ok( !authenticates( $w, 'svc@oom.example', 'pw-of-svc@oom.example' ), 'the password no longer does, over RPC' );
        my @leak = secret_files( $w, 'svc@oom.example', $tmp );
        is_deeply( \@leak, [], 'the two-factor secret is in no file: not a plan, a journal, an audit, a run folder, a key or a password file' );
        ok( $w->{fake}{totp_secret_for}{'svc@oom.example'}, '(and the fake did give one, so the search had something to find)' );
        # the search finds a secret that is written down (it would not be a gate otherwise)
        spew( "$w->{dir}/leak.txt", "x $w->{fake}{totp_secret_for}{'svc@oom.example'} y\n" );
        is( scalar( () = secret_files( $w, 'svc@oom.example', $tmp ) ), 1, 'the search finds the secret when it is in a file' );
        unlink "$w->{dir}/leak.txt";

        is_deeply( plan_of( $w, $row )->buckets, { unchanged => 1 }, 'already key-only is unchanged' );
        is_deeply( plan_of( $w, { %$row, key_only => 'maybe' } )->buckets, { invalid => 1 }, 'on or off' );

        # no key
        my ($pwf2) = add_user( $w, 'nokey@oom.example', nokey => 1 );
        my $h = plan_of( $w, { %$row, login => 'nokey@oom.example', password_file => $pwf2 } );
        is_deeply( $h->buckets, { 'no-key' => 1 }, 'a login with no key is held no-key' );
        like( $h->changes->[0]{reason}, qr/no unexpired API key/, 'and says why' );
        # a key that has expired is no key (18 and 19 give keys an expiry)
        if ( $series >= 18 ) {
            my ($pwf3) = add_user( $w, 'old@oom.example' );
            $_->{expiration_date} = '2020-01-01 00:00:00' for grep { $_->{user_id} == user( $w, 'old@oom.example' )->{id} } map { $w->{fake}->record( 'res.users.apikeys', $_ ) } @{ $w->{fake}->all_ids('res.users.apikeys') };
            is_deeply( plan_of( $w, { %$row, login => 'old@oom.example', password_file => $pwf3 } )->buckets, { 'no-key' => 1 }, 'an expired key is no key' );
        }
        # no password file
        my ($pwf4) = add_user( $w, 'nopw@oom.example' );
        is_deeply( plan_of( $w, { %$row, login => 'nopw@oom.example', password_file => "$w->{dir}/missing" } )->buckets, { 'password-file-missing' => 1 }, 'the identity check needs the password file' );
        # portal and unknown
        my $ph = plan_of( $w, { %$row, login => 'portal@acme.example' } );
        is_deeply( $ph->buckets, { 'not-internal' => 1 }, 'a portal user is held not-internal where portal.allow_api_keys is not set' );
        like( $ph->changes->[0]{reason}, qr/portal\.allow_api_keys/, 'and the hold names the parameter' );
        # Odoo asks only totp_enabled for key-only RPC, so where portal keys are allowed a portal user goes on to the
        # checks an internal user meets (proved live on shop18, 07/12/2026: a key check 754 -> 51 ms)
        {
            $w->{fake}{fields}{'ir.config_parameter'} //= { key => { type => 'char' }, value => { type => 'char' } };
            my $pid = $w->{fake}->_create( 'ir.config_parameter', { key => 'portal.allow_api_keys', value => 'True' } );
            my $pb = plan_of( $w, { %$row, login => 'portal@acme.example' } )->buckets;
            ok( !$pb->{'not-internal'}, 'a portal user is not held not-internal where portal.allow_api_keys is set' ) or diag explain $pb;
            $w->{fake}->_unlink( 'ir.config_parameter', $pid );
        }
        is_deeply( plan_of( $w, { %$row, login => 'ghost@oom.example' } )->buckets, { 'unknown-user' => 1 }, 'an unknown login is held' );
        # inactive
        my ($pwf5) = add_user( $w, 'idle@oom.example' );
        user( $w, 'idle@oom.example' )->{active} = 0;
        is_deeply( plan_of( $w, { %$row, login => 'idle@oom.example', password_file => $pwf5 } )->buckets, { 'inactive-user' => 1 }, 'an archived login is held' );

        # the instance has no two-factor
        {
            my $v = world( $series );
            my ( $vpw ) = add_user( $v, 'svc@oom.example' );
            delete $v->{fake}{fields}{'res.users'}{totp_enabled};
            my $q = plan_of( $v, { %$row, password_file => $vpw } );
            is_deeply( $q->buckets, { 'not-applicable' => 1 }, 'where auth_totp is not installed: not-applicable' );
            like( $q->changes->[0]{reason}, qr/auth_totp.*Odoo $series/, 'it names the module and the series' );
        }

        # off: an administrator whose secret is the password
        my $off = { action => 'key-only', login => 'svc@oom.example', key_only => 'off' };
        my $po = plan_of( $w, $off );
        is_deeply( $po->buckets, { 'key-only' => 1 }, 'off is planned for an administrator whose secret is a password' );
        my $ro = apply( $w, $po );
        ok( $ro->ok, 'off applied' ) or diag err_of($ro);
        ok( !user( $w, 'svc@oom.example' )->{totp_enabled}, 'two-factor is off' );
        ok( authenticates( $w, 'svc@oom.example', 'pw-of-svc@oom.example' ), 'the password authenticates again' );
        is_deeply( plan_of( $w, $off )->buckets, { unchanged => 1 }, 'off again is unchanged' );

        # off without an administrator password: the connection holds a real key
        apply( $w, plan_of( $w, $row ) );
        $w->{fake}->add_key( 'tester', 'REAL-ADMIN-KEY' );
        $w->{fake}{web_refuses_keys} = 1;
        $w->{fake}{pw}{tester} = 'not-the-key';
        my $ctx = Odoo::Ops::Context->new(
            config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$w->{dir}/runs", allow_writes => 1 ),
            credential => { login => 'tester', api_key => 'REAL-ADMIN-KEY' }, transport => $w->{fake}, retries => [0] );
        my $pk = Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => [$off] } )->run;
        is_deeply( $pk->buckets, { 'admin-password-needed' => 1 }, 'off with a connection whose secret is a real key is held admin-password-needed' );
        like( $pk->changes->[0]{reason}, qr/credential is password/, 'and names what to use' );
    };
}

# --- one run: off, mint, revoke, on ------------------------------------------------------------------------------------
sub keyonly_world ($series) {
    my $w = world($series);
    my ( $pwf, $kf ) = add_user( $w, 'svc@oom.example' );
    my $r = apply( $w, plan_of( $w, { action => 'key-only', login => 'svc@oom.example', key_only => 'on', password_file => $pwf } ) );
    die 'key-only on failed: ' . err_of($r) if !$r->ok;
    return ( $w, $pwf, $kf );
}
sub rot_row ($w, $pwf) { return { action => 'api-key', login => 'svc@oom.example', password_file => $pwf, key_file => "$w->{dir}/new.key", name => 'svc', key_only => 'yes', revoke_old => 'yes' } }

for my $series ( 16, 18, 19 ) {
    subtest "series $series: a key-only login's key in one run" => sub {
        my ( $w, $pwf, $kf ) = keyonly_world($series);
        my $old = first_line($kf);
        # without key_only the login is a person's, as far as boom knows
        my $held = plan_of( $w, { action => 'api-key', login => 'svc@oom.example', password_file => $pwf, key_file => "$w->{dir}/other.key", name => 'svc' } );
        is_deeply( $held->buckets, { 'two-factor-on' => 1 }, 'api-key without key_only is held two-factor-on' );
        like( $held->changes->[0]{reason}, qr/key_only: yes/, 'and names the way' );

        my $p = plan_of( $w, rot_row( $w, $pwf ) );
        is_deeply( $p->buckets, { 'api-key' => 1 }, 'the rotation is one change' ) or diag explain $p->changes;
        like( $p->changes->[0]{reason}, qr/two-factor off, then mint the key, then remove the older keys, then two-factor on/, 'with its four steps said' );
        my $r = apply( $w, $p );
        ok( $r->ok, 'applied' ) or diag err_of($r);
        is_deeply( changes($r)->[0]{returned}{steps}, [ 'two-factor off', 'key minted', 'older keys removed', 'two-factor on' ], 'the journal names the steps' );
        is( user( $w, 'svc@oom.example' )->{totp_enabled}, 1, 'two-factor is on again' );
        my $new = first_line("$w->{dir}/new.key");
        isnt( $new, $old, 'a new key' );
        ok( authenticates( $w, 'svc@oom.example', $new ), 'which authenticates' );
        ok( !authenticates( $w, 'svc@oom.example', $old ), 'and the old one does not' );
        is( scalar( grep { $_->{name} eq 'svc' } map { $w->{fake}->record( 'res.users.apikeys', $_ ) } @{ $w->{fake}->all_ids('res.users.apikeys') } ), 1, 'one key of that name is left' );
        is_deeply( [ secret_files( $w, 'svc@oom.example', $tmp ) ], [], 'no two-factor secret in any file, after two secrets were made and forgotten' );
        is_deeply( plan_of( $w, rot_row( $w, $pwf ) )->buckets, { unchanged => 1 }, 'planned again it is unchanged: the key file holds a working key, two-factor is on, nothing older remains' );
    };
}

# a failure at each step, offline, and the run that finishes it
my %STEP = (
    1 => [ 'res.users.action_totp_disable',      qr/stopped at step 1 \(two-factor off\).*State now: two-factor on, new key file not written, done: nothing/ ],
    2 => [ 'res.users.apikeys.description.make_key', qr/stopped at step 2 \(mint the key\).*State now: two-factor off, new key file not written, done: two-factor off/ ],
    3 => [ 'res.users.apikeys.remove',           qr/stopped at step 3 \(remove the older keys\).*State now: two-factor off, new key file written, done: two-factor off, key minted/ ],
    4 => [ 'auth_totp.wizard.enable',            qr/stopped at step 4 \(two-factor on\).*State now: two-factor off, new key file written, done: two-factor off, key minted, older keys removed/ ],
);
for my $step ( sort keys %STEP ) {
    for my $mode ( 'plan again', 'the same plan' ) {
        subtest "step $step fails, then $mode finishes it" => sub {
            my ( $w, $pwf, $kf ) = keyonly_world(18);
            my $old = first_line($kf);
            my ( $method, $says ) = @{ $STEP{$step} };
            my $orig = $w->{fake}{methods}{$method} // die "no method $method";
            $w->{fake}{methods}{$method} = sub { die "fake: forced failure at step $step\n" };
            my $p = plan_of( $w, rot_row( $w, $pwf ) );
            my $r = apply( $w, $p );
            ok( !$r->ok, 'the apply stops' );
            like( err_of($r), $says, 'the journal says which step and what state the login is in' ) or diag err_of($r);
            like( err_of($r), qr/forced failure at step $step/, "with Odoo's words" );
            is( user( $w, 'svc@oom.example' )->{totp_enabled} ? 1 : 0, $step == 1 ? 1 : 0, 'the state is as the message says' );
            is( -e "$w->{dir}/new.key" ? 1 : 0, $step >= 3 ? 1 : 0, 'the new key file is there only once a key was minted' );
            is( authenticates( $w, 'svc@oom.example', $old ), $step <= 3 ? 1 : 0, 'the old key works until the older keys are removed' );

            $w->{fake}{methods}{$method} = $orig;
            my $r2;
            if ( $mode eq 'the same plan' ) {
                # every step reads the state first: the change applied again does the rest and no more
                $r2 = apply( $w, $p );
                ok( $r2->ok, 'the same plan applied again' ) or diag err_of($r2);
            }
            else {
                my $p2 = plan_of( $w, rot_row( $w, $pwf ) );
                is_deeply( $p2->buckets, { 'api-key' => 1 }, 'planned afresh' ) or diag explain $p2->changes;
                $r2 = apply( $w, $p2 );
                ok( $r2->ok, 'and applied' ) or diag err_of($r2);
            }
            is( user( $w, 'svc@oom.example' )->{totp_enabled}, 1, 'two-factor is on' );
            my $new = first_line("$w->{dir}/new.key");
            ok( authenticates( $w, 'svc@oom.example', $new ), 'the new key authenticates' );
            ok( !authenticates( $w, 'svc@oom.example', $old ), 'the old one does not' );
            is( scalar( grep { $_->{name} eq 'svc' } map { $w->{fake}->record( 'res.users.apikeys', $_ ) } @{ $w->{fake}->all_ids('res.users.apikeys') } ), 1, 'one key of the name is left' );
            is_deeply( [ secret_files( $w, 'svc@oom.example', $tmp ) ], [], 'no two-factor secret in any file' );
        };
    }
}

subtest 'the rotation holds, and a login that is not yet key-only' => sub {
    my ( $w, $pwf ) = keyonly_world(18);
    # a connection whose secret is a real key cannot turn two-factor off
    $w->{fake}->add_key( 'tester', 'REAL-ADMIN-KEY' );
    $w->{fake}{web_refuses_keys} = 1;
    $w->{fake}{pw}{tester} = 'not-the-key';
    my $ctx = Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$w->{dir}/runs", allow_writes => 1 ),
        credential => { login => 'tester', api_key => 'REAL-ADMIN-KEY' }, transport => $w->{fake}, retries => [0] );
    my $pk = Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => [ rot_row( $w, $pwf ) ] } )->run;
    is_deeply( $pk->buckets, { 'admin-password-needed' => 1 }, 'a rotation that must turn two-factor off needs the administrator password' );
    # a key file that is there and does not work
    spew( "$w->{dir}/new.key", "NOT-A-KEY\n" );
    is_deeply( plan_of( $w, rot_row( $w, $pwf ) )->buckets, { 'key-file-exists' => 1 }, 'a key file that does not authenticate is held' );
    unlink "$w->{dir}/new.key";
    # a login that is not key-only yet, no key file: mint, then on
    my $v = world(18);
    my ( $vpw ) = add_user( $v, 'svc@oom.example' );
    my $p = plan_of( $v, rot_row( $v, $vpw ) );
    like( $p->changes->[0]{reason}, qr/mint the key, then remove the older keys, then two-factor on/, 'a login with two-factor off is minted for, then turned key-only' );
    ok( apply( $v, $p )->ok, 'applied' );
    is( user( $v, 'svc@oom.example' )->{totp_enabled}, 1, 'and it ends key-only' );
    # revoke_old off leaves the older keys
    my $x = world(18);
    my ( $xpw ) = add_user( $x, 'svc@oom.example' );
    apply( $x, plan_of( $x, { action => 'key-only', login => 'svc@oom.example', key_only => 'on', password_file => $xpw } ) );
    my $q = plan_of( $x, { %{ rot_row( $x, $xpw ) }, revoke_old => 'no' } );
    like( $q->changes->[0]{reason}, qr/two-factor off, then mint the key, then two-factor on;/, 'without revoke_old the older keys stay' );
    ok( apply( $x, $q )->ok, 'applied' );
    is( scalar( grep { $_->{name} eq 'svc' } map { $x->{fake}->record( 'res.users.apikeys', $_ ) } @{ $x->{fake}->all_ids('res.users.apikeys') } ), 2, 'two keys' );
    # a portal login
    my $pw = world( 18, portal => 1 );
    is_deeply( plan_of( $pw, { %{ rot_row( $pw, $xpw ) }, login => 'portal@acme.example' } )->buckets, { 'not-internal' => 1 }, 'a portal login is held' );
    # no totp installed
    my $nt = world(18);
    my ($npw) = add_user( $nt, 'svc@oom.example' );
    delete $nt->{fake}{fields}{'res.users'}{totp_enabled};
    is_deeply( plan_of( $nt, rot_row( $nt, $npw ) )->buckets, { 'not-applicable' => 1 }, 'without auth_totp: not-applicable' );
};

# --- the accounts file --------------------------------------------------------------------------------------------------
sub spec ($dir, @accounts) { { secrets_dir => "$dir/secrets", models => ['res.partner'], accounts => [@accounts] } }
sub acc (%o) { { password => 'generate', name => 'N', %o } }
sub bad ($dir, $a) { my $e = eval { Odoo::Tools::Accounts->check_spec( spec( $dir, $a ) ); 1 } ? '' : "$@"; return $e }

subtest 'the accounts file: use and key_only' => sub {
    my $d = "$tmp/spec";
    mkdir $d;
    my $ok = sub (%o) { Odoo::Tools::Accounts->check_spec( spec( $d, acc( login => 'a@oom.example', api_key => {}, %o ) ) )->{accounts}[0] };
    is( $ok->( use => 'service' )->{key_only}, 1, 'a service account is key-only by default' );
    is( $ok->( use => 'connection' )->{key_only}, 1, 'and a connection account' );
    is( $ok->( use => 'service', key_only => 'off' )->{key_only}, 0, 'key_only: off opts out' );
    is( $ok->( use => 'person' )->{key_only}, 0, 'a person is not' );
    is( $ok->()->{key_only}, 0, 'an account with no use stays as it was' );
    is( $ok->( key_only => 'on' )->{key_only}, 1, 'key_only: on asks for it by name' );
    is( $ok->( use => 'service' )->{use}, 'service', 'the use is kept' );
    like( bad( $d, acc( login => 'a@oom.example', api_key => {}, use => 'robot' ) ), qr/use is person, connection or service/, 'an unknown use' );
    like( bad( $d, acc( login => 'a@oom.example', api_key => {}, use => 'person', key_only => 'on' ) ), qr/a person never gets key-only/, 'a person never gets key-only' );
    like( bad( $d, acc( login => 'a@oom.example', use => 'service' ) ), qr/key-only needs a password.*and an api_key/, 'key-only needs the key it holds' );
    like( bad( $d, acc( login => 'a@oom.example', api_key => {}, use => 'service', two_factor => 'on' ) ), qr/two_factor and key-only are the same switch/, 'two_factor beside key-only is refused' );
    is( Odoo::Tools::Accounts->check_spec( spec( $d, acc( login => 'a@oom.example', api_key => {}, use => 'service', key_only => 'off', two_factor => 'on' ) ) )->{accounts}[0]{two_factor}, 1, 'with key_only: off, two_factor is as it was' );
    like( bad( $d, acc( login => 'a@oom.example', api_key => {}, use => 'service', kind => 'portal' ) ), qr/internal user/, 'a portal service login is refused' );
    like( bad( $d, acc( login => 'a@oom.example', api_key => {}, use => 'service', active => 'false' ) ), qr/inactive account/, 'an archived key-only account is refused' );
    like( bad( $d, acc( login => 'a@oom.example', api_key => {}, key_only => 'sometimes' ) ), qr/key_only is on or off/, 'on or off' );
};

for my $series ( 16, 18 ) {
    subtest "series $series: provision, probe, rotate and hand over key-only accounts" => sub {
        my $tmpd = "$tmp/acc$series";
        mkdir $tmpd;
        my $fake = make_instance($series);
        my $runs = "$tmpd/runs";
        my ( $out, $err ) = ( '', '' );
        my @acc = (
            acc( login => 'svc@oom.example', name => 'Service', use => 'service', api_key => { name => 'svc key' } ),
            acc( login => 'conn@oom.example', name => 'Connection', use => 'connection', api_key => { name => 'conn key' } ),
            acc( login => 'out@oom.example', name => 'Opted out', use => 'service', key_only => 'off', api_key => { name => 'out key' } ),
            acc( login => 'person@oom.example', name => 'Person', use => 'person' ),
            acc( login => 'plain@oom.example', name => 'No use', api_key => { name => 'plain key' } ),
        );
        my $new = sub (%o) {
            $out = $err = '';
            open my $oh, '>', \$out or die;
            open my $eh, '>', \$err or die;
            return Odoo::Tools::Accounts->new(
                spec => Odoo::Tools::Accounts->check_spec( spec( $tmpd, @acc ) ), config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester' ),
                context => sub { ctx_for( $fake, $runs ) }, out => $oh, err => $eh,
                client_for => sub ( $login, $kf ) { Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, api_key_file => $kf, transport => $fake, retries => [0] ) },
                now => sub { 1_800_000_000 }, yes => 1, %o );
        };
        my %u = ();
        my $users = sub { %u = map { $_->{login} => $_ } map { $fake->record( 'res.users', $_ ) } @{ $fake->all_ids('res.users') } };

        is( $new->()->provision, 0, 'provision exits 0' ) or diag "$out\n$err";
        like( $out, qr/stage 3 \(key-only\): key-only 2/, 'stage 3 makes the two service accounts key-only' ) or diag $out;
        $users->();
        is( $u{'svc@oom.example'}{totp_enabled}, 1, 'the service account is key-only' );
        is( $u{'conn@oom.example'}{totp_enabled}, 1, 'and the connection account' );
        ok( !$u{'out@oom.example'}{totp_enabled}, 'the opted-out account is not' );
        ok( !$u{'person@oom.example'}{totp_enabled}, 'a person is not' );
        ok( !$u{'plain@oom.example'}{totp_enabled}, 'an account with no use is as it was' );
        my $key = first_line("$tmpd/secrets/svc\@oom.example.key");
        ok( authenticates( { fake => $fake }, 'svc@oom.example', $key ), 'the key authenticates' );
        is_deeply( [ secret_files( { fake => $fake }, 'svc@oom.example', $tmpd ) ], [], 'no two-factor secret in any file of the run (service account)' );
        is_deeply( [ secret_files( { fake => $fake }, 'conn@oom.example', $tmpd ) ], [], '(connection account)' );
        is( $new->()->provision, 0, 'a second provision exits 0' );
        like( $out, qr/stage 3 \(key-only\): nothing to do/, 'and stage 3 has nothing to do' ) or diag $out;
        unlike( $out, qr/HELD/, 'nothing held' );

        # probe: key-only is reported, an account that pays the hash is a warning
        is( $new->()->probe, 0, 'probe exits 0' ) or diag "$out\n$err";
        like( $out, qr/== svc\@oom\.example\n.*key cost: ok \(key-only\)/s, 'probe says key-only' ) or diag $out;
        like( $out, qr/sign-in: refused \(second_factor\)/, 'a key-only login signs in to nothing on the web' );
        $u{'svc@oom.example'}{totp_enabled} = 0;
        is( $new->()->probe, 1, 'probe exits 1 when the file says key-only and Odoo does not' );
        like( $out, qr/MISMATCH: the file says key-only \(use: service\) and two-factor is off/, 'and says so' );
        $u{'svc@oom.example'}{totp_enabled} = 1;

        # handover
        $new->()->handover( for => 'a consumer' );
        like( $out, qr/`svc\@oom\.example` \| internal, API key only; no web sign-in \|/, 'the sheet lists key-only logins as API key only' ) or diag $out;
        unlike( $out, qr/`out\@oom\.example` \| internal, API key only/, 'and not the opted-out one' );

        # rotate: the key of a key-only account, in one run
        my $old = first_line("$tmpd/secrets/svc\@oom.example.key");
        is( $new->()->rotate( login => 'svc@oom.example', api_key => 1 ), 0, 'rotate of a key-only account exits 0' ) or diag "$out\n$err";
        like( $out, qr/rotate the key of svc\@oom\.example \(key-only\)/, 'in one stage' );
        $users->();
        is( $u{'svc@oom.example'}{totp_enabled}, 1, 'two-factor is on again' );
        my $now = first_line("$tmpd/secrets/svc\@oom.example.key");
        isnt( $now, $old, 'the key file holds a new key' );
        ok( authenticates( { fake => $fake }, 'svc@oom.example', $now ), 'which works' );
        ok( !authenticates( { fake => $fake }, 'svc@oom.example', $old ), 'and the old one does not' );
        is( first_line("$tmpd/secrets/svc\@oom.example.key.previous"), $old, 'the old file is kept as .previous' );
        is_deeply( [ secret_files( { fake => $fake }, 'svc@oom.example', $tmpd ) ], [], 'no two-factor secret in any file after the rotation' );

        # a rotation that stops leaves its new key, and rotating again finishes it
        my $orig = $fake->{methods}{'auth_totp.wizard.enable'};
        $fake->{methods}{'auth_totp.wizard.enable'} = sub { die "fake: forced failure\n" };
        is( $new->()->rotate( login => 'svc@oom.example', api_key => 1 ), 1, 'a rotation that stops exits 1' );
        like( $out, qr/FAILED api-key .*stopped at step 4 \(two-factor on\)/, 'and says where' ) or diag $out;
        ok( -e "$tmpd/secrets/svc\@oom.example.key.new", 'the new key is kept' );
        my $kept = first_line("$tmpd/secrets/svc\@oom.example.key.new");
        $fake->{methods}{'auth_totp.wizard.enable'} = $orig;
        is( $new->()->rotate( login => 'svc@oom.example', api_key => 1 ), 0, 'rotate again exits 0' ) or diag "$out\n$err";
        $users->();
        is( $u{'svc@oom.example'}{totp_enabled}, 1, 'two-factor is on' );
        is( first_line("$tmpd/secrets/svc\@oom.example.key"), $kept, 'the key kept is the key now in use' );
        ok( authenticates( { fake => $fake }, 'svc@oom.example', $kept ), 'and it works' );

    };
}

# --- a client on a web session checks another login's key over a wire of its own ----------------------------------------
{
    package StubHttp192 { sub new ($c) { bless { posts => 0 }, $c } sub post ($s, $url, $o) { $s->{posts}++; return { success => 1, status => 200, reason => 'OK', content => '{"jsonrpc":"2.0","id":1,"result":42}' } } }
    package StubSession192 {
        sub new ($c) { bless { http => StubHttp192->new }, $c }
        sub session_id { 'sid' } sub identity { { uid => 2, login => 'admin' } } sub http { $_[0]{http} }
        sub call { die "the session answered for itself\n" }
    }
}
{
    my $sess = StubSession192->new;
    my $c = Odoo::Client->new( url => 'https://odoo.example', db => 'd', transport => $sess, retries => [0] );
    is( $c->verify_credentials( 'svc@oom.example', 'KEY' ), 42, 'verify_credentials on a session client asks the server about the login named, not the session' );
    is( $sess->{http}{posts}, 1, 'over the session\'s HTTP client' );
}

done_testing;
