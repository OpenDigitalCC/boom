use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib q(t/lib);

# oom-accounts live, on a disposable Odoo: a file of four accounts under a fresh
# stamp is provisioned (two stages, approved and applied), re-run quietly, probed
# from the consumer's side, rotated (password, then key, the old key refused),
# handed over and listed; then the two session asks against the same instance:
# the groups of a person's session and of a portal user's, and the named
# fault (is_no_session) for the two-factor account. Secrets live in a tempdir under
# the runs directory and are searched for in everything printed.
# Then take-reset: a reset link (a user made and sent Odoo's reset mail) becomes a password
# file and a scratch config that the doctor proves, and a second use of the link is held.
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_ACCOUNTS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACCOUNTS=1 to run the live accounts test' if ( $ENV{ODOO_OOM_LIVE_ACCOUNTS} // '' ) ne '1';

use Odoo::Tools::Accounts;
use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Transport::Session;
use Odoo::Ops::Core::Doctor;
use Odoo::Test::ResetLive ();

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
plan skip_all => 'the config has no api_key_file (a password config): this test signs in with an API key, so run it with a key config' if !length( $cfg->get('api_key_file') // '' );
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub first_line ($path) { my $t = slurp($path); $t =~ s/\n.*//s; $t }

ok( $odoo->uid, "signed in on Odoo $series" );
my $gfield = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';

my $stamp = 'oomacc' . substr( time, -7 );
my $tmp   = tempdir( 'acc-XXXX', DIR => $runs, CLEANUP => 1 );
my $dir   = "$tmp/secrets";
my @logins = map { "$stamp-$_\@oom.example" } qw(conn person totp gone);
my $file = {
    secrets_dir => $dir,
    accounts    => [
        { login => $logins[0], name => "OOM $stamp connection", groups => ['sales_team.group_sale_salesman'], password => 'generate',
          api_key => { name => "$stamp key", duration => 90 } },
        { login => $logins[1], name => "OOM $stamp person", groups => ['sales_team.group_sale_salesman'], password => 'generate' },
        { login => $logins[2], name => "OOM $stamp two-factor", groups => ['sales_team.group_sale_salesman'], password => 'generate', two_factor => 'on' },
        { login => $logins[3], name => "OOM $stamp archived", password => 'generate', active => JSON::PP::false },
    ],
};
my ( $out, $err ) = ( '', '' );
my $acc = sub (%o) {
    $out = $err = '';
    open my $oh, '>', \$out or die;
    open my $eh, '>', \$err or die;
    return Odoo::Tools::Accounts->new( spec => Odoo::Tools::Accounts->check_spec($file), config => $cfg, out => $oh, err => $eh, %o );
};
my $nothing_secret = sub ($what) {
    my @v = map { first_line($_) } grep { -f && !/\.json\z/ } glob("$dir/*");
    my $all = $out . $err . join( '', map { slurp($_) } grep { -f } glob("$runs/*/*") );
    ok( scalar(@v) && !grep( { index( $all, $_ ) >= 0 } @v ), "$what: no secret value in output, plans, journals or audit" );
};

# --- provision ---------------------------------------------------------------------------------
is( $acc->( yes => 1 )->provision, 0, 'provision exits 0' ) or diag "$out\n$err";
like( $out, qr/stage 1 \(create users\): create 4/, 'stage 1: four users created' );
like( $out, qr/stage 2 .*api-key 1.*deactivate 1.*password 4.*totp 1/, 'stage 2: password, key, two-factor, archive' ) or diag $out;
unlike( $out, qr/FAILED|HELD/, 'nothing failed or held' );
$nothing_secret->('provision');
my %u = map { lc $_->{login} => $_ } @{ $odoo->model('res.users')->search_read(
    [ [ 'login', 'in', \@logins ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], [ 'login', 'active', 'share', 'totp_enabled', $gfield ] ) };
is( scalar( keys %u ), 4, 'four users exist' );
ok( $u{ lc $logins[1] }{active}, 'the person is active' );
ok( !$u{ lc $logins[3] }{active}, 'the archived account is archived' );
ok( $u{ lc $logins[2] }{totp_enabled}, 'Odoo says two-factor is on for the two-factor account' );
ok( !$u{ lc $logins[1] }{totp_enabled}, 'and off for the person' );
is( sprintf( '%04o', ( stat "$dir/$logins[0].key" )[2] & 07777 ), '0600', 'the key file is 0600' );

# the shape of the real accounts: a re-run is quiet
is( $acc->( yes => 1 )->provision, 0, 're-run exits 0' );
like( $out, qr/stage 1 .*nothing to do/, 're-run: stage 1 quiet' );
like( $out, qr/stage 2 .*unchanged \d+\n\s+nothing to do/, 're-run: stage 2 all unchanged' ) or diag $out;
unlike( $out, qr/applied:/, 're-run: nothing applied' );

# --- probe -----------------------------------------------------------------------------------------
is( $acc->()->probe, 0, 'probe exits 0' ) or diag $out;
like( $out, qr/\Q$logins[0]\E\n\s+key: connects as uid \d+; administrator no/, 'the key connects, not an administrator' );
like( $out, qr/sale\.order\.line\s+read allowed create allowed write allowed unlink allowed/, 'rights on the order line' );
like( $out, qr/product\.product\s+read allowed create refused write refused unlink refused/, 'rights on product.product' );
like( $out, qr/\Q$logins[1]\E\n\s+sign-in: signed in as uid \d+/, 'the person signs in' );
like( $out, qr/\Q$logins[2]\E\n\s+sign-in: refused \(second_factor\) - the password was accepted/, 'the two-factor account is refused as second_factor' );
like( $out, qr/\Q$logins[3]\E\n\s+sign-in: refused \(credential\)/, 'the archived account as credential' );
my $expiry = $out =~ /key expiry: (\S+(?: \S+)?)/ ? $1 : '';
diag "key expiry on $series: $expiry";
if ( $series >= 18 ) { like( $expiry, qr/^\d{4}-\d\d-\d\d/, "the key has an expiry on $series" ) }
else                 { is( $expiry, 'never', "the key has none on $series" ) }
$nothing_secret->('probe');

# a mismatch is an exit 1: two-factor turned off by someone else
{
    my $y = Odoo::Tools::Accounts->check_spec($file);
    $y->{accounts}[1]{two_factor} = 1;    # the file now says the person should have two-factor
    open my $oh, '>', \my $o or die;
    open my $eh, '>', \my $e or die;
    is( Odoo::Tools::Accounts->new( spec => $y, config => $cfg, out => $oh, err => $eh )->probe, 1, 'probe exits 1 when an account is not as the file says' );
    like( $o, qr/MISMATCH: two-factor is off and the file says on/, 'and names it' );
}

# --- rotate: password, then the key, the old key refused ------------------------------------------------
my $old_pw  = first_line("$dir/$logins[0].password");
my $old_key = first_line("$dir/$logins[0].key");
is( $acc->( yes => 1 )->rotate( login => $logins[0], password => 1, api_key => 1 ), 0, 'rotate password and key exits 0' ) or diag "$out\n$err";
my $new_key = first_line("$dir/$logins[0].key");
isnt( first_line("$dir/$logins[0].password"), $old_pw, 'a new password' );
isnt( $new_key, $old_key, 'a new key' );
ok( -e "$dir/$logins[0].key.previous" && -e "$dir/$logins[0].password.previous", 'the old files are kept as .previous' );
my $new = Odoo::Client->new( %http, db => $cfg->get('db'), login => $logins[0], api_key_file => "$dir/$logins[0].key", retries => [0] );
ok( $new->uid, 'the new key connects' );
my $old = Odoo::Client->new( %http, db => $cfg->get('db'), login => $logins[0], api_key_file => "$dir/$logins[0].key.previous", retries => [0] );
ok( caught { $old->uid }, 'the old key is refused (revoked)' );
my $keys = $odoo->model('res.users.apikeys')->search_read( [ [ 'user_id', '=', $new->uid ] ], ['name'] );
is( scalar(@$keys), 1, 'one key of that description is left' );
$nothing_secret->('rotate');
is( $acc->()->probe, 0, 'probe after the rotation is clean' ) or diag $out;
is( $acc->( yes => 1 )->rotate( login => $logins[0], forget => 1 ), 0, 'forget' );
ok( !-e "$dir/$logins[0].key.previous", 'previous files removed' );

# an administrator cannot remove another user's key over RPC (series fact)
{
    my $e = caught { $odoo->model('res.users.apikeys')->call( 'unlink', [ [ $keys->[0]{id} ] ] ) };
    ok( ref $e && $e->is_access_denied, "an administrator's unlink of another user's key is refused on $series" ) or diag $e;
}

# --- handover and list -------------------------------------------------------------------------------------
is( $acc->()->handover( for => 'testers', out => "$tmp/handover.md" ), 0, 'handover exits 0' );
my $h = slurp("$tmp/handover.md");
like( $h, qr/\Q$logins[0]\E` \| internal \| password: signs in; key: connects, not an administrator/, 'the sheet carries the rights' );
like( $h, qr/\Q$logins[2]\E` \| internal, two-factor on \| password: refused \(second_factor\)/, 'and the two-factor account' );
my @vals = map { first_line($_) } grep { -f && !/\.json\z/ } glob("$dir/*");
ok( !grep( { index( $h, $_ ) >= 0 } @vals ), 'the sheet holds no secret value' );
is( $acc->()->list, 0, 'list exits 0' );
like( $out, qr/\Q$logins[2]\E\s+present\s+active yes\s+two-factor on/, 'list shows two-factor' );

# --- the two session asks ------------------------------------------------------------------------------------
my $pw_person = first_line("$dir/$logins[1].password");
my $web = Odoo::Transport::Session->new(%http);
$web->authenticate( $cfg->get('db'), $logins[1], $pw_person );
my $me = Odoo::Client->new( %http, db => $cfg->get('db'), transport => $web, retries => [0] );
my $rep = $me->session_groups_report;
is( $rep->{field}, $gfield, "session_groups reads $gfield on $series" );
is( $rep->{groups_readable}, 1, 'a person may read the group names' );
ok( scalar( grep { $_->{name} =~ /User: Own Documents Only/ } @{ $rep->{groups} } ), 'their sales group is in the list, by name' );
diag "groups of a person on $series: " . join( '; ', map { $_->{name} } @{ $rep->{groups} } );
diag 'xml ids offered to a person: ' . ( grep( { $_->{xmlid} } @{ $rep->{groups} } ) ? 'yes' : 'no' );
is_deeply( [ map { $_->{name} } @{ $rep->{groups} } ], [ sort { lc $a cmp lc $b } map { $_->{name} } @{ $rep->{groups} } ], 'sorted by name' );
$web->destroy;

# core.whoami through the operation layer (the connection's own identity)
my $who = Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => Odoo::Ops::Context->new( config => $cfg ) )->run;
is( $who->{login}, $cfg->get('login'), 'core.whoami: the connection login' );
ok( scalar @{ $who->{groups} }, 'core.whoami: the administrator holds groups' );
ok( scalar( grep { $_->{xmlid} } @{ $who->{groups} } ), 'core.whoami: an administrator is offered xml ids' );

# the portal user
{
    my $pw = "Pw-portal-$stamp";
    my $pl = "$stamp-portal\@oom.example";
    my $gp = $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_portal' ] ], ['res_id'] )->[0]{res_id};
    my $pid = $odoo->model('res.partner')->create( { name => "OOM Portal $stamp", email => $pl } );
    my $uid = $odoo->model('res.users')->create( { login => $pl, name => "OOM Portal $stamp", partner_id => $pid, password => $pw,
        $gfield => [ [ 6, 0, [$gp] ] ] }, context => { no_reset_password => JSON::PP::true } );
    my $pweb = Odoo::Transport::Session->new(%http);
    $pweb->authenticate( $cfg->get('db'), $pl, $pw );
    my $pc = Odoo::Client->new( %http, db => $cfg->get('db'), transport => $pweb, retries => [0] );
    my $r  = eval { $pc->session_groups_report };
    ok( $r, 'a portal user: session_groups_report answers (no fault)' ) or diag "$@";
    diag "portal user on $series: groups_readable $r->{groups_readable}, " . scalar( @{ $r->{groups} } ) . ' group(s): ' . join( '; ', map { $_->{name} } @{ $r->{groups} } );
    ok( $r->{groups_readable} ? scalar @{ $r->{groups} } >= 1 : !@{ $r->{groups} }, 'readable means a list, not readable means the empty list' );
    $pweb->destroy;
    $odoo->model('res.users')->write( $uid, { active => JSON::PP::false } );
}

# is_no_session against the two-factor account
{
    my $t = Odoo::Transport::Session->new(%http);
    my $r = $t->authenticate( $cfg->get('db'), $logins[2], first_line("$dir/$logins[2].password") );
    is_deeply( $r, { second_factor => 'totp', pending => 1 }, 'the two-factor account: the sign-in is pending' );
    my $e = caught { Odoo::Transport::Session::require_signed_in( $t, $r ) };
    ok( ref $e && $e->is_no_session, 'the two-factor account: is_no_session' ) or diag "$e";
    is( $e->fault_category, 'second-factor-required', 'category second-factor-required' );
    ok( !$e->is_invalid_credential, 'not a credential fault' );
    $e = caught { $t->authenticate( $cfg->get('db'), $logins[2], 'a wrong password' ) };
    ok( ref $e && $e->is_invalid_credential && !$e->is_no_session, 'a wrong password for the same account: credential' );
    $e = caught { $t->authenticate( $cfg->get('db'), $logins[3], first_line("$dir/$logins[3].password") ) };
    ok( ref $e && $e->is_invalid_credential && !$e->is_no_session, 'the archived account: credential' );
    ok( !defined $t->session_id, 'no session was opened by any of them' );
}

# --- two-factor off, again, through the action ------------------------------------------------------------------
{
    my $y = Odoo::Tools::Accounts->check_spec($file);
    $y->{accounts}[2]{two_factor} = 0;
    open my $oh, '>', \my $o or die;
    open my $eh, '>', \my $e or die;
    is( Odoo::Tools::Accounts->new( spec => $y, config => $cfg, out => $oh, err => $eh, yes => 1 )->provision, 0, 'two_factor off applies' ) or diag "$o\n$e";
    ok( !$odoo->model('res.users')->read_one( $u{ lc $logins[2] }{id}, ['totp_enabled'] )->{totp_enabled}, 'Odoo says two-factor is off' );
    my $t = Odoo::Transport::Session->new(%http);
    ok( eval { $t->authenticate( $cfg->get('db'), $logins[2], first_line("$dir/$logins[2].password") ) }, 'and the password signs in' );
    $t->destroy;
}

# --- take-reset: a reset link becomes a password file and a config that the doctor proves --------------------
{
    my $catcher = $cfg->get('mailcatcher') // $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
    my $rt   = Odoo::Test::ResetLive::reset_user( $cfg, $odoo, $stamp, 'tr' );
    my ( undef, $mail_id ) = Odoo::Test::ResetLive::catcher_link( $catcher, $rt->{login} );
    my ( $mlink ) = Odoo::Test::ResetLive::catcher_link( $catcher, $rt->{login} );
    my $link = Odoo::Test::ResetLive::rebase( $rt->{signup_url}->() // $mlink // 'https://x.invalid/', $cfg );
    like( $link, qr{/web/reset_password\?db=\S+&token=\S+}, "take-reset on $series: a user with a reset link" ) or diag explain $rt;
    my $tdir = tempdir( 'tr-XXXX', DIR => $runs, CLEANUP => 1 );
    my $conf = "$tdir/scratch.conf";
    my $pwf  = "$tdir/scratch.password";
    # the scratch config holds only what the tool cannot know: the instance's private CA, and where to keep runs
    { open my $fh, '>', $conf or die; chmod 0600, $conf; print {$fh} ( $cfg->get('ssl_ca_file') ? 'ssl_ca_file = ' . $cfg->get('ssl_ca_file') . "\n" : '' ), "runs_dir = $tdir/runs\n"; close $fh }
    my ( $o, $e );
    my $take = sub (%a) {
        ( $o, $e ) = ( '', '' );
        open my $oh, '>', \$o or die;
        open my $eh, '>', \$e or die;
        return Odoo::Tools::Accounts->take_reset( link => $link, password_file => $pwf, conf => $conf, out => $oh, err => $eh, yes => 1, %a );
    };
    # 19's form names no user, so --login is required there and cannot be checked before the post
    my @who = $series >= 19 ? ( login => $rt->{login} ) : ();
    if ( $series < 19 ) {
        is( $take->( login => 'nobody@oom.example' ), 1, 'a wrong --login exits 1' );
        like( $o, qr/HELD login-mismatch/, 'held login-mismatch' );
    }
    else {
        is( $take->(), 1, '19: no --login exits 1' );
        like( $o, qr/HELD needs-login/, 'held needs-login' );
    }
    is( $take->( check => 1, @who ), 0, '--check exits 0' ) or diag "$o\n$e";
    like( $o, qr/form: login \Q$rt->{login}\E.*name .*database \Q@{[ $cfg->get('db') ]}\E, Odoo $series/, '--check prints login, name, database and series' );
    ok( !-e $pwf, '--check and the held run write nothing' );

    is( $take->(@who), 0, 'take-reset exits 0' ) or diag "$o\n$e";
    like( $o, qr/applied: done 1.*verified 1, not verified 0/, 'applied and verified' );
    like( $o, qr/config written: \Q$conf\E|config completed: \Q$conf\E/, 'the config is completed' );
    like( $o, qr/doctor: summary:/, 'the doctor ran and its summary line is printed' );
    like( $o, qr/^then: oom-ops doctor --conf \Q$conf\E$/m, 'the then line' );
    my $ct = slurp($conf);
    like( $ct, qr/^url = \Q@{[ $cfg->get('url') ]}\E$/m, 'url from the link' );
    like( $ct, qr/^db = \Q@{[ $cfg->get('db') ]}\E$/m, 'db from the link' );
    like( $ct, qr/^login = \Q$rt->{login}\E$/m, 'login from the form' );
    like( $ct, qr/^credential = password$/m, 'credential = password' );
    like( $ct, qr/^password_file = \Q$pwf\E$/m, 'password_file' );
    like( $ct, qr/^runs_dir = /m, 'the keys it already had stay' );
    is( sprintf( '%04o', ( stat $pwf )[2] & 07777 ), '0600', 'the password file is 0600' );
    my $report = Odoo::Ops::Core::Doctor->examine($conf);
    my ($login_check) = grep { $_->{name} eq 'auth.login' } @{ $report->{checks} };
    is( $login_check->{status}, 'ok', 'oom-ops doctor --conf <scratch conf>: auth.login ok' ) or diag( Odoo::Ops::Core::Doctor->format_text($report) );
    like( $login_check->{detail}, qr/\Q$rt->{login}\E/, 'and it reports the login' );
    like( $login_check->{detail}, qr/uid \Q$rt->{uid}\E/, 'as the user the link was for (the password credential opens a web session)' );
    diag 'doctor, not ok: ' . $_->{status} . ' ' . $_->{name} . ': ' . $_->{detail} for grep { $_->{status} =~ /fail|warn/ } @{ $report->{checks} };
    diag 'doctor on the scratch config, ' . $series . ': ' . ( split /\n/, Odoo::Ops::Core::Doctor->format_text($report) )[-1];
    my $secret = first_line($pwf);
    ok( index( $o . $e, $secret ) < 0 && index( $o . $e, ( $link =~ /token=([^&]+)/ )[0] ) < 0, 'neither the password nor the token was printed' );

    is( $take->(@who), 1, 'the same link again exits 1' );
    like( $o, qr/HELD invalid-token: Odoo says: Invalid signup token/, 'held invalid-token: the token is consumed' );
    diag "second use of the link on $series: " . ( $o =~ /HELD invalid-token: (.*)/ )[0];

    my @stays = Odoo::Test::ResetLive::remove_user( $odoo, $rt );
    diag "take-reset user removed on $series" . ( @stays ? ': ' . join( '; ', @stays ) : ' (user and partner deleted)' );
    Odoo::Test::ResetLive::mail_cleanup( $catcher, $mail_id );
}

# leave the test users archived
for my $l (@logins) {
    my $id = $odoo->model('res.users')->search( [ [ 'login', '=', $l ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], limit => 1 )->[0];
    $odoo->model('res.users')->write( $id, { active => JSON::PP::false } ) if $id;
}

done_testing;
