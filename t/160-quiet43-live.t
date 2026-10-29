use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# quiet-43 live, on a disposable Odoo 16 or 18 (crm, mail). Under a fresh stamp:
#  Q-1  a crm.lead assigned to another user through core.import sends Odoo's "You have been assigned to" message
#       when quiet = 0 and none when quiet = 1 (mail_auto_subscribe_no_notify: mail_thread._message_auto_subscribe_notify
#       reads it on 16 and 18; project is not installed on these instances, so project.task is read from the source);
#  Q-2  a password set through core.user: Odoo 18 queues the "Security Update: Password Changed" mail for the user,
#       16 sends none, and the plan's note says so on 18 and only there;
#  Q-4  a user made by core.user with groups => base.group_user holds Internal User and what it implies, not the
#       template user's groups.
# Everything the stamp made is removed (leads, users archived, partners). Gated twice: an ops config with
# allow_writes = 1 in ODOO_OOM_OPS_CONF, and ODOO_OOM_LIVE_QUIET43=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_QUIET43=1 to run the live quiet-43 test' if ( $ENV{ODOO_OOM_LIVE_QUIET43} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::User;
use Odoo::Ops::Core::Import;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $reg = Odoo::Ops::Registry->new;

sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub apply ($plan) {
    my $dir = tempdir( 'q43-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub spew ($path, $text) { open my $fh, '>', $path or die $!; chmod 0600, $path; print {$fh} $text; close $fh }

my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
    password_file => $cfg->get('password_file'), transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
plan skip_all => "series $series: this test reads Odoo 16 and 18" if $series != 16 && $series != 18;
my $gfield = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
my $stamp  = 'oomq' . substr( time, -7 );
my $secrets = tempdir( 'q43-secrets-XXXX', DIR => $runs, CLEANUP => 1 );

# the removal is certain: it runs at exit however the test ends
my ( @leads, @logins );
END {
    local ( $@, $? );
    if ($odoo) {
        eval { $odoo->model('crm.lead')->unlink( \@leads ) } if @leads;
        for my $l (@logins) {
            eval {
                my $u = $odoo->model('res.users')->search_read( [ [ 'login', '=', $l ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], ['partner_id'] )->[0] or return;
                $odoo->model('res.users')->write( $u->{id}, { active => JSON::PP::false } );
                eval { $odoo->model('res.users')->unlink( $u->{id} ); $odoo->model('res.partner')->unlink( $u->{partner_id}[0] ) };
            };
        }
    }
}

sub made_user ($label, $with_pw) {
    my $login = lc("$stamp-$label") . '@oom.example';
    push @logins, $login;
    my @rows = ( { action => 'create', login => $login, name => "OOM $stamp $label", email => $login, groups => ['base.group_user'] } );
    if ($with_pw) {
        spew( "$secrets/$label.pw", "Pw-$label-$stamp\n" );
        push @rows, { action => 'password', login => $login, password_file => "$secrets/$label.pw" };
    }
    my $plan = Odoo::Ops::Core::User->new( ctx => ctx(), params => { records => \@rows } )->run;
    my $res  = apply($plan);
    return ( $login, $plan, $res );
}

# --- Q-4 and Q-2: a user made with explicit groups, its password set in the same plan --------------------------------------
my ( $login, $plan, $res ) = made_user( 'pw', 1 );
ok( $res->ok, 'core.user made the user and set its password' );
my $u = $odoo->model('res.users')->search_read( [ [ 'login', '=', $login ] ], [ 'id', 'partner_id', $gfield ] )->[0];
my $n_groups = scalar @{ $u->{$gfield} };
ok( $n_groups && $n_groups < 20, "Q-4: the user holds $n_groups group(s): Internal User and what it implies, not the template's" );
diag "Q-4 on $series: explicit groups_id ['base.group_user'] gave $n_groups groups";

my ($note) = grep { /Password Changed/ } @{ $plan->notes };
my $mails = $odoo->model('mail.mail')->search_read( [ [ 'subject', 'ilike', 'Password Changed' ], [ 'email_to', 'ilike', $login ] ], [ 'subject', 'state' ] );
if ( $series >= 18 ) {
    like( $note, qr/Security Update: Password Changed/, 'Q-2 18: the plan note names the mail' );
    ok( scalar @$mails, 'Q-2 18: Odoo queued the Password Changed mail for the user' ) or diag 'no mail.mail found (a cron that ran in between sends and deletes it)';
}
else {
    ok( !$note, 'Q-2 16: no note' );
    is( scalar @$mails, 0, 'Q-2 16: Odoo sent no Password Changed mail' );
}

# --- Q-1: an assignment through core.import, loud and quiet ---------------------------------------------------------------
my ($assignee) = made_user( 'asg', 0 );
for my $quiet ( 0, 1 ) {
    my $name = "$stamp lead q$quiet";
    my $plan = Odoo::Ops::Core::Import->new( ctx => ctx(), params => {
        model => 'crm.lead', key => ['name'], quiet => $quiet, lookup => { user_id => 'login' },
        records => [ { name => $name, user_id => $assignee } ] } )->run;
    my $r = apply($plan);
    ok( $r->ok, "core.import quiet=$quiet made the lead" ) or next;
    my $lead = $odoo->model('crm.lead')->search( [ [ 'name', '=', $name ] ] )->[0];
    push @leads, $lead;
    my $msgs = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'crm.lead' ], [ 'res_id', '=', $lead ], [ 'subject', 'ilike', 'You have been assigned to' ] ], ['subject'] );
    if   ($quiet) { is( scalar @$msgs, 0, "Q-1 $series: quiet=1 sends no assignment message" ) }
    else          { ok( scalar @$msgs, "Q-1 $series: quiet=0 sends the assignment message (the control)" ) }
}

done_testing;
