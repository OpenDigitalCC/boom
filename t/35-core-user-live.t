use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# core.user live, on a disposable Odoo: an internal and a portal user are
# created through Odoo's own flows, given passwords from files, the
# portal user signs in over the web session, the internal user mints an
# API key (as itself, through the identity check) and uses it, then
# users are deactivated and reactivated and their groups changed.
# Gated twice: an ops config with allow_writes = 1, and
# ODOO_OOM_LIVE_USER=1 in the environment.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_USER=1 to run the live user test' if ( $ENV{ODOO_OOM_LIVE_USER} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::User;
use Odoo::Transport::Session;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub plan_users (@rows) { Odoo::Ops::Core::User->new( ctx => ctx(), params => { records => \@rows } )->run }
sub apply ($plan) {
    my $dir = tempdir( 'user-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub journal ($r) { ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($e) { ref $e && $e->isa('Odoo::Error') ? ( $e->fault_category // $e->kind ) . ': ' . $e->message : "$e" }
sub spew ($path, $text) { open my $fh, '>', $path or die $!; chmod 0600, $path; print {$fh} $text; close $fh }
sub slurp1 ($path) { open my $fh, '<', $path or die "$path: $!"; my $l = <$fh>; close $fh; chomp $l; $l }

# unguarded, for the checks: an operation's client refuses reads outside its scope
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $gfield = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
diag "series $series, portal.wizard present: "
    . ( eval { $odoo->model('portal.wizard')->fields; 1 } ? 'yes' : 'no' );

my $stamp = 'oomu' . substr( time, -7 );
my $dir   = tempdir( 'user-secrets-XXXX', DIR => $runs, CLEANUP => 1 );
my ( $internal, $portal, $portal2 ) = map { "$stamp-$_\@oom.example" } qw(int por por2);
my $pw_int = "Pw-int-$stamp";
my $pw_por = "Pw-por-$stamp";
spew( "$dir/int.pw", "$pw_int\n" );
spew( "$dir/por.pw", "$pw_por\n" );

# an existing customer contact for the portal user
my $pid = $odoo->model('res.partner')->create( { name => "OOM Customer $stamp", ref => "C-$stamp", email => $portal } );

# --- create: internal, portal on an existing partner, portal on a new one --------------------------
my $plan = plan_users(
    { action => 'create', login => $internal, name => "OOM Internal $stamp", groups => 'base.group_user', lang => 'en_US', email => $internal },
    { action => 'create', login => $portal, kind => 'portal', partner => "ref=C-$stamp" },
    { action => 'create', login => $portal2, kind => 'portal', name => "OOM Portal Two $stamp" },
    { action => 'password', login => $internal, password_file => "$dir/int.pw" },
);
is_deeply( $plan->buckets, { create => 3, 'new-partner' => 1, 'unknown-user' => 1 }, 'create plan (the password row waits for the user)' ) or diag explain $plan->buckets;
my $r = apply($plan);
ok( $r->ok, 'users created' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
my %u = map { lc $_->{login} => $_ } @{ $odoo->model('res.users')->search_read( [ [ 'login', 'in', [ $internal, $portal, $portal2 ] ] ], [ 'login', 'share', 'active', 'partner_id', $gfield ] ) };
is( scalar( keys %u ), 3, 'three users exist' );
ok( !$u{ lc $internal }{share}, 'the internal user is not share' );
ok( $u{ lc $portal }{share}, 'the portal user is share' );
ok( $u{ lc $portal2 }{share}, 'the second portal user is share' );
is( $u{ lc $portal }{partner_id}[0], $pid, 'the portal user is on the existing partner' );
my $gp = $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_portal' ] ], ['res_id'] )->[0]{res_id};
ok( ( grep { $_ == $gp } @{ $u{ lc $portal }{$gfield} } ), 'in the portal group' );
my $inv = $odoo->model('mail.mail')->search_read( [ [ 'email_to', 'ilike', $portal ] ], [ 'state', 'subject' ], limit => 3 );
diag 'invitation mail.mail for the portal user: ' . ( @$inv ? join( '; ', map { "$_->{state} '$_->{subject}'" } @$inv ) : 'none found' );

# --- password: from a file, proved by authenticating ---------------------------------------------------
$plan = plan_users(
    { action => 'password', login => $internal, password_file => "$dir/int.pw" },
    { action => 'password', login => $portal, password_file => "$dir/por.pw" },
);
is_deeply( $plan->buckets, { password => 2 }, 'two passwords to set' );
my $json = JSON::PP->new->canonical->encode( $plan->to_hash );
unlike( $json, qr/\Q$pw_int\E|\Q$pw_por\E/, 'no password in the plan' );
$r = apply($plan);
ok( $r->ok, 'passwords set' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
my @pj = grep { $_->{bucket} eq 'password' } @{ journal($r) };
is_deeply( [ map { $_->{returned}{verified} } @pj ], [ 1, 1 ], 'the journal says both authenticated' );
{
    local $/;
    open my $jh, '<', $r->to_hash->{journal} or die;
    unlike( scalar <$jh>, qr/\Q$pw_int\E|\Q$pw_por\E/, 'no password in the journal' );
}
is_deeply( plan_users( { action => 'password', login => $internal, password_file => "$dir/int.pw" } )->buckets, { unchanged => 1 }, 're-plan: unchanged' );

# the portal user signs in over the web session (the t/95 test)
my $t  = Odoo::Transport::Session->new(%http);
my $id = $t->authenticate( $cfg->get('db'), $portal, $pw_por );
is( $id->{uid}, $u{ lc $portal }{id}, 'the portal user signed in over the web session' );
is( $id->{partner_id}, $pid, 'the session identity names their contact' );
$t->destroy;

# --- api key: as the user, through the identity check -------------------------------------------------------
$plan = plan_users(
    { action => 'api-key', login => $internal, password_file => "$dir/int.pw", key_file => "$dir/int.key", name => "oom $stamp" },
    { action => 'api-key', login => $portal, password_file => "$dir/por.pw", key_file => "$dir/por.key" },
);
is_deeply( $plan->buckets, { 'api-key' => 1, 'not-internal' => 1 }, 'a key for the internal user; a portal user is held' );
$r = apply($plan);
ok( $r->ok, 'key minted' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
ok( -s "$dir/int.key", 'the key is in its file' );
is( sprintf( '%04o', ( stat "$dir/int.key" )[2] & 07777 ), '0600', 'mode 0600' );
my $key = slurp1("$dir/int.key");
{
    local $/;
    open my $jh, '<', $r->to_hash->{journal} or die;
    unlike( scalar <$jh>, qr/\Q$key\E/, 'the key is not in the journal' );
}
my ($kj) = grep { $_->{bucket} eq 'api-key' } @{ journal($r) };
is( $kj->{returned}{verified}, 1, 'the journal says the key authenticated' );
my $as = Odoo::Client->new( %http, db => $cfg->get('db'), login => $internal, api_key_file => "$dir/int.key", retries => [0] );
is( $as->uid, $u{ lc $internal }{id}, 'the key works over RPC as the user' );
is( $as->model('res.users')->read_one( $as->uid, ['login'] )->{login}, $internal, 'and reads as the user' );
is_deeply( plan_users( { action => 'api-key', login => $internal, password_file => "$dir/int.pw", key_file => "$dir/int.key" } )->buckets, { unchanged => 1 }, 're-plan: the key file is unchanged' );
my $ak = $odoo->model('res.users.apikeys')->search_read( [ [ 'user_id', '=', $u{ lc $internal }{id} ] ], [ 'name', 'scope', 'create_date' ] );
diag 'keys listed for the user (admin read): ' . scalar(@$ak) . ( @$ak ? " name '$ak->[0]{name}'" : '' );

# --- reset: held without an email; with one, Odoo's own message ---------------------------------------------------
my $nm = "$stamp-nomail";
$odoo->model('res.users')->create( { login => $nm, name => "OOM Nomail $stamp", email => 0 }, context => { no_reset_password => JSON::PP::true } );
$plan = plan_users( { action => 'reset', login => $nm }, { action => 'reset', login => $internal } );
is_deeply( $plan->buckets, { 'no-email' => 1, reset => 1 }, 'reset: held without an email' );
$r = apply($plan);
my ($rj) = grep { $_->{bucket} eq 'reset' } @{ journal($r) };
diag 'reset outcome: ' . ( $r->ok ? 'applied' : 'FAILED ' . join( ' ', map { $_->{error}{message} } grep { $_->{error} } @{ journal($r) } ) );

# --- deactivate, activate, groups ---------------------------------------------------------------------------------------
$plan = plan_users( { action => 'deactivate', login => $internal }, { action => 'deactivate', login => 'nobody@oom.example' } );
is_deeply( $plan->buckets, { deactivate => 1, 'unknown-user' => 1 }, 'deactivate plan' );
ok( apply($plan)->ok, 'deactivated' );
is( $odoo->model('res.users')->read_one( $u{ lc $internal }{id}, ['active'] )->{active} ? 1 : 0, 0, 'inactive' );
ok( !$odoo->verify_credentials( $internal, $pw_int ), 'an inactive user does not authenticate' );
$plan = plan_users( { action => 'activate', login => $internal }, { action => 'deactivate', login => $internal } );
is_deeply( $plan->buckets, { activate => 1, unchanged => 1 }, 'activate plan; deactivate of an inactive user is unchanged' );
ok( apply($plan)->ok, 'activated' );
ok( $odoo->verify_credentials( $internal, $pw_int ), 'and authenticates again' );

$plan = plan_users( { action => 'groups', login => $internal, add => 'base.group_partner_manager' }, { action => 'groups', login => $internal, add => 'x.nope' } );
is_deeply( $plan->buckets, { groups => 1, 'unknown-group' => 1 }, 'groups plan' );
my $gc = ( grep { $_->{bucket} eq 'groups' } @{ $plan->changes } )[0];
is_deeply( [ sort keys %{ $gc->{before} } ], [$gfield], 'with a before-image of the groups' );
ok( apply($plan)->ok, 'group added' );
my $pm = $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_partner_manager' ] ], ['res_id'] )->[0]{res_id};
ok( ( grep { $_ == $pm } @{ $odoo->model('res.users')->read_one( $u{ lc $internal }{id}, [$gfield] )->{$gfield} } ), 'the user holds it' );
$plan = plan_users( { action => 'groups', login => $internal, remove => 'base.group_partner_manager' } );
ok( apply($plan)->ok, 'group removed' );
ok( !( grep { $_ == $pm } @{ $odoo->model('res.users')->read_one( $u{ lc $internal }{id}, [$gfield] )->{$gfield} } ), 'the user no longer holds it' );

# leave the test users inactive
apply( plan_users( map { { action => 'deactivate', login => $_ } } $internal, $portal, $portal2, $nm ) );

done_testing;
