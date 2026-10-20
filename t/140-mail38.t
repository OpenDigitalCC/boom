use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;
use Odoo::Test::MailingFixture;

# mail-38: the mailing pack on Odoo 18. The pack's own tests (the mailing operations, the mail-37
# operations, the mailshot tool, mail-37's tool) run again against the fake with the 18 shapes
# (mailing.subscription, subscription_ids, opt_out_datetime, no public renderer), and what is only
# true of 18 is asserted here: the profile and the behaviours load, the profile names what 18 names,
# a series with no profile is still refused by name, and mailing.preview says what it cannot render.

my $tmp = tempdir( CLEANUP => 1 );
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );

# --- the profile and the behaviours of 18 ---------------------------------------------------------------------------
{
    my $p16 = Odoo::Ops::Profile->load( pack => 'mailing', series => 16 );
    my $p18 = Odoo::Ops::Profile->load( pack => 'mailing', series => 18 );
    is( $p18->series, 18, 'the 18 profile is its own file' );
    is( $p18->requested_series, 18, '... and not the 16 one standing in' );
    is_deeply( $p18->warnings, [], 'with no warning' );
    is( $p16->model_name('subscription'), 'mailing.contact.subscription', '16: the subscription model' );
    is( $p18->model_name('subscription'), 'mailing.subscription', '18: the subscription model is renamed' );
    is( $p18->field( contact => 'subscriptions' ), 'subscription_ids', '18: the contact side is subscription_ids' );
    is( $p16->field( contact => 'subscriptions' ), 'subscription_list_ids', '16: subscription_list_ids' );
    is( $p18->field( subscription => 'since' ), 'opt_out_datetime', '18: the opt-out time' );
    is( $p16->field( subscription => 'since' ), 'unsubscription_date', '16: the opt-out time' );
    ok( $p18->has_action('send_mail') && $p18->has_action('process_mail_queue'), '18 names the send and the mail queue methods' );
    ok( $p16->has_action('render_one'), '16 names the composer\'s public render' );
    ok( !$p18->has_action('render_one'), '18 names none: Odoo 18 has no public renderer' );
    for my $m ( 'mailing', 'list', 'contact', 'trace', 'blacklist', 'mail', 'cron', 'country' ) {
        is( $p18->model_name($m), $p16->model_name($m), "18 and 16 name the $m model alike" );
    }
    for my $m (qw(mailing.mailing mailing.list mailing.contact)) {
        my $b = Odoo::Ops::Behaviour->load( model => $m, series => 18 );
        is( $b->series, 18, "$m has a behaviour file for 18" );
    }
}

# --- the rest of the pack's tests, against the 18 shapes ------------------------------------------------------------
for my $file (qw(t/42-mailing.t t/137-mail37.t t/138-mail37-tool.t t/46-mailshot-tool.t)) {
    my $log = "$tmp/" . $file =~ s{.*/}{}r . '.log';
    local $ENV{OOM_MAILING_FAKE_SERIES} = 18;
    local $ENV{OOM_STRICT_CALLS} = 1;
    my $rc = system("$^X -Ilib -It/lib $file > $log 2>&1") >> 8;
    ok( $rc == 0, "$file passes on the 18 fake" ) or do { open my $fh, '<', $log; my @l = grep { /^not ok|^#\s+Failed/ } <$fh>; diag join '', @l[ 0 .. ( $#l > 20 ? 20 : $#l ) ] };
}

# --- a series with no profile is still refused by name; 16 and 18 are not -----------------------------------------------
{
    my $reg = Odoo::Ops::Registry->new;
    for my $series ( 16, 17, 18, 19 ) {
        my $runs = "$tmp/runs$series";
        mkdir $runs;
        my ($fake) = Odoo::Test::MailingFixture->fake( series => $series );
        my $ctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs ),
            credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
        my $e = eval { $reg->class_for('mailing.lists')->new( ctx => $ctx, params => {} )->run; undef } // $@;
        if ( $series == 16 || $series == 18 ) { ok( !$e, "mailing.lists runs on $series" ) or diag $e }
        else { ok( $e && $e->code eq 'series' && $e->message =~ /not probed on Odoo $series.*profiles for series 16 and 18 only/, "mailing.lists on $series is refused as not probed" ) or diag $e }
    }
}

# --- mailing.preview on 18 says what it cannot do ----------------------------------------------------------------------------
{
    my $runs = "$tmp/runs-preview";
    mkdir $runs;
    my ($fake, $fx) = Odoo::Test::MailingFixture->fake( series => 18 );
    my $ctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
    my $list = $fake->insert( 'mailing.list', { name => 'News' } );
    my $c    = $fake->insert( 'mailing.contact', { name => 'Ann', email => 'ann@example.com' } );
    $fake->insert( 'mailing.subscription', { contact_id => $c, list_id => $list, opt_out => 0 } );
    my $m = $fake->insert( 'mailing.mailing', { subject => 'Hi', state => 'draft', body_html => '<p>x</p>', mailing_model_id => 1, contact_list_ids => [$list], mailing_domain => "[('list_ids', 'in', [$list])]" } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $r = Odoo::Ops::Registry->new->class_for('mailing.preview')->new( ctx => $ctx, params => { mailing => $m } )->run;
    is( $r->{rendered_by}, 'none', 'rendered_by none' );
    is( $r->{recipient}{email}, 'ann@example.com', 'the recipient is read' );
    ok( !( grep { exists $r->{$_} } qw(subject from reply_to html unsubscribe_url) ), 'no subject, from, reply_to, html or unsubscribe url' );
    is( $r->{text_derived_by}, 'oom', 'the text is derived from the stored body' );
    like( $r->{text_basis}, qr/stored body_html, unpersonalised/, 'and says what it is derived from' );
    like( $r->{placeholders}[0], qr/Odoo 18 has no public method that renders a mass mail/, 'the placeholders say why' );
    ok( !( grep { /get_mail_values|_prepare_mail_values/ } @{ $fx->{log} } ), 'no render was asked of Odoo' );
    like( $r->{fields}{rendered_by}{string}, qr/none \(Odoo 18\)/, 'the fields block explains rendered_by none' );
}

done_testing;
