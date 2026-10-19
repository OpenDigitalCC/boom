use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# comms.render and comms.send live (V15): two leads under a fresh stamp
# with addresses on the .invalid domain, a test send to the configured
# user, then the real send. The proof is Odoo's own: the composer leaves a
# message in each lead's history and a mail.mail in the queue (the
# disposable instances have no outgoing server, so nothing leaves). What
# the test made is removed afterwards. Gated like t/96: an ops config with
# allow_writes = 1 and ODOO_OOM_LIVE_COMMS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_COMMS=1 to run the live mail composer' if ( $ENV{ODOO_OOM_LIVE_COMMS} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Client;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $reg  = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'comms-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'oomc' . time;
my $tmp   = tempdir( CLEANUP => 1 );

# the configured user needs an address for the test send
my $me = $odoo->model('res.users')->read( [ $odoo->uid ], [ 'email', 'partner_id' ] )->[0];
if ( !$me->{email} ) {
    $odoo->model('res.partner')->write( $me->{partner_id}[0], { email => 'admin@oom-probe.invalid' } );
    diag 'the configured user had no email address: set to admin@oom-probe.invalid';
}

my $tag   = $odoo->model('crm.tag')->create( { name => "oom-comms-$stamp" } );
my @leads = map { $odoo->model('crm.lead')->create( {
        name => "oom comms $_ $stamp", contact_name => "Person $_", email_from => "p$_.$stamp\@oom-probe.invalid",
        tag_ids => [ [ 6, 0, [$tag] ] ] } ) } 1, 2;

my $tpl = "$tmp/t.yaml";
open my $th, '>', $tpl or die;
print {$th} "campaign: oom-$stamp\nsubject: \"Hello [% lead.contact_name %] $stamp\"\nbody: |\n  <p>Dear [% lead.contact_name | html %],</p>\n";
close $th;

my $rep = run_op( 'comms.render', tag => "oom-comms-$stamp", template => $tpl );
is( $rep->{counts}{rendered}, 2, 'two messages rendered' );

my @made_mail;
my $test = run_op( 'comms.send', messages => $rep->{messages}, test => 1 );
is_deeply( $test->buckets, { 'test-send' => 1 }, 'test plan: one send' );
my $tr = apply($test);
ok( $tr->ok, 'the test send applied' ) or diag explain $tr->to_hash;
my $tmails = $odoo->model('mail.mail')->search_read( [ [ 'subject', 'like', "[TEST] Hello Person 1 $stamp" ] ], [ 'id', 'state', 'model', 'res_id' ] );
is( scalar @$tmails, 1, 'one mail queued for the test' );
is( $tmails->[0]{model}, 'res.partner', 'against the user\'s own contact' ) if @$tmails;
push @made_mail, map { $_->{id} } @$tmails;
is( scalar @{ $odoo->model('mail.message')->search( [ [ 'model', '=', 'crm.lead' ], [ 'res_id', 'in', \@leads ], [ 'subject', 'like', 'TEST' ] ] ) }, 0,
    'nothing from the test in the leads\' history' );

my $plan = run_op( 'comms.send', messages => $rep->{messages}, from => 'none' );
is_deeply( $plan->buckets, { send => 2 }, 'two sends planned' );
my $r = apply($plan);
ok( $r->ok, 'sent' ) or diag explain $r->to_hash;
is( $r->verified, 2, 'each send found in the lead history afterwards' );

my $mails = $odoo->model('mail.mail')->search_read( [ [ 'model', '=', 'crm.lead' ], [ 'res_id', 'in', \@leads ] ],
    [ 'id', 'state', 'email_to', 'subject', 'res_id', 'message_type' ] );
push @made_mail, map { $_->{id} } @$mails;
is( scalar @$mails, 2, 'a mail.mail queued for each lead' );
# The state depends on whether the instance has an active outgoing mail server, so the test reads that.
# 16 sends at once: parked in exception with no server, sent through one (the server may also refuse: exception).
# 17+ leaves it queued (force_send off) for the cron, with or without a server (the cron may have sent it).
my $servers = scalar @{ $odoo->model('ir.mail_server')->search( [ [ 'active', '=', 1 ] ] ) };
my %allowed =
      $series >= 17 ? ( $servers ? ( outgoing => 1, sent => 1 ) : ( outgoing => 1 ) )
    : $servers      ? ( sent => 1, exception => 1 )
    :                 ( exception => 1 );
diag "series $series: $servers active outgoing mail server(s); the mail may be in state " . join( ' or ', sort keys %allowed );
my @bad = grep { !$allowed{ $_->{state} } } @$mails;
is( scalar @bad, 0, "series $series: each mail is in a state the composer and this instance's outgoing servers allow" )
    or diag explain [ map { $_->{state} } @$mails ];
like( $mails->[0]{email_to}, qr/\@oom-probe\.invalid/, 'addressed to the lead\'s own address' );
my $msgs = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'crm.lead' ], [ 'res_id', 'in', \@leads ], [ 'message_type', 'in', [qw(email email_outgoing)] ] ],
    [ 'id', 'message_type', 'subject' ] );
is( scalar @$msgs, 2, 'a copy in each lead\'s history' );
is( $msgs->[0]{message_type}, $series >= 17 ? 'email_outgoing' : 'email', 'message type for this series' );

my $again = run_op( 'comms.send', messages => $rep->{messages}, from => 'none' );
is_deeply( $again->buckets, { 'already-sent' => 2 }, 're-planning sends nothing twice' );

# remove what the test made
$odoo->model('mail.mail')->unlink( [ grep {$_} @made_mail ] ) if @made_mail;
$odoo->model('crm.lead')->unlink( \@leads );
$odoo->model('crm.tag')->unlink( [$tag] );

done_testing;
