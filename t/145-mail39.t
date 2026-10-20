use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Mailing::Catcher;
use Odoo::Test::MailingFixture;

# mail-39 offline, on the fake Odoo 16 and the fake Odoo 18: mailing.preview's text part and text_links (16 from the
# rendered body, 18 from the stored body), the one warning line on the plans of mailing.create, mailing.send and
# mailing.send chunk=, mailing.test's read-back from a mail catcher (both parts, the headers, the verdicts) and its
# answer without one. The port of html2plaintext itself is t/144-html2plaintext.t.

my $tmp = tempdir( CLEANUP => 1 );
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );
my $reg = Odoo::Ops::Registry->new;
my ( $runs, $n ) = ( undef, 0 );

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub go ($fake, $op, %params) {
    my $conf = delete $params{_conf} // {};
    my $plan = $reg->class_for($op)->new( ctx => ctx_for( $fake, %$conf ), params => \%params )->run;
    my $dir  = sprintf '%s/%04d-%s', $runs, ++$n, $op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $T, by => 'tester' );
    return ( $plan, Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none', %$conf ), $plan, dir => $dir ), $dir );
}
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
sub notes ($plan) { @{ $plan->to_hash->{notes} } }

my $WARN = qr/the text part's unsubscribe(?: and view)? link (?:will 404|will not work) .*the HTML part and the List-Unsubscribe header work; see Odoo fault 001/;

sub setup ($series, %o) {
    $runs = sprintf '%s/runs%d', $tmp, ++$n;
    mkdir $runs;
    my ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $series );
    $fx->{now} = stamp($T);
    my $sub  = $fx->{sub_model};
    my $list = $fake->insert( 'mailing.list', { name => 'News' } );
    my @c = map { $fake->insert( 'mailing.contact', { name => $_, email => lc($_) . '@example.com' } ) } qw(Ann Bob);
    $fake->insert( $sub, { contact_id => $_, list_id => $list, opt_out => 0 } ) for @c;
    Odoo::Test::MailingFixture::recompute($fake);
    my $body = $o{body} // '<p>Hello <t t-out="object.name"/></p><p><a href="/offers">Offers</a> <a href="/view">View online</a></p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>';
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'Autumn', state => 'draft', body_html => $body, mailing_model_id => 1, contact_list_ids => [$list],
        schedule_type => 'now', email_from => 'news@example.com', write_date => stamp($T), mailing_domain => "[('list_ids', 'in', [$list])]" } );
    Odoo::Test::MailingFixture::recompute($fake);
    return ( $fake, $fx, $mid );
}

# a Mailpit that answers three routes; the mail arrives when the test has sent it
package FakeCatcher {
    sub new ($class, %o) { bless { %o, calls => 0, searches => [] }, $class }
    sub get ($self, $url) {
        my $json = sub { +{ success => 1, content => JSON::PP::encode_json( $_[0] ) } };
        if ( $url =~ m{/api/v1/search\?query=([^&]*)} ) {
            ( my $q = $1 ) =~ s/%([0-9A-F]{2})/chr hex $1/ge;
            push @{ $self->{searches} }, $q;
            return $json->( { messages => $self->{arrived} ? [ { ID => 'm1' } ] : [] } );
        }
        return $json->( { ID => 'm1', Subject => $self->{subject}, Text => $self->{text}, HTML => $self->{html} } ) if $url =~ m{/api/v1/message/m1\z};
        return $json->( $self->{headers} ) if $url =~ m{/api/v1/message/m1/headers\z};
        return { success => 0, status => 404 };
    }
}

for my $series ( 16, 18 ) {
    my $label = "Odoo $series";
    my ( $fake, $fx, $mid ) = setup($series);

    # --- preview ------------------------------------------------------------------------------------------------------
    my $pv = run_op( $fake, 'mailing.preview', mailing => $mid );
    is( $pv->{text_derived_by}, 'oom', "$label: preview: the text is derived here" );
    like( $pv->{text}, qr/Offers \[1\]\s+View online \[2\]\s+Unsubscribe \[3\]/, "$label: links become text [n]" ) or diag $pv->{text};
    like( $pv->{text}, qr{\[3\] https://odoo\.example/unsubscribe_from_list}, "$label: and are listed after, the unsubscribe URL as the placeholder" );
    is_deeply( [ map { $_->{verdict} } @{ $pv->{text_links} } ], [qw(ok view-placeholder unsubscribe-placeholder)], "$label: text_links: ok, view-placeholder, unsubscribe-placeholder" );
    is_deeply( [ map { $_->{n} } @{ $pv->{text_links} } ], [ 1, 2, 3 ], "$label: numbered" );
    is( $pv->{text_links}[2]{answers}, $series == 16 ? '404' : '301 to /mailing/my, a page that needs a login: an anonymous recipient reaches the login page and unsubscribes nobody', "$label: the placeholder's answer is the series' own" );
    is( $pv->{text_links}[2]{series}, $series, "$label: and names the series" );
    like( $pv->{text_links}[2]{fault}, qr/mass_mailing\/models\/mail_mail\.py/, "$label: and cites the fault" );
    ok( ( grep { $_ =~ $WARN } @{ $pv->{placeholders} } ), "$label: the placeholders carry the one line" );
    if ( $series == 16 ) {
        is( $pv->{rendered_by}, 'odoo', "$label: rendered by Odoo" );
        like( $pv->{text}, qr/^Hello Ann\b/m, "$label: from the body rendered for the recipient" );
        like( $pv->{text_basis}, qr/rendered body before the recipient's links are swapped in/, "$label: and says so" );
        like( $pv->{html}, qr/confirm_unsubscribe/, "$label: the HTML part has the recipient's link" );
    }
    else {
        is( $pv->{rendered_by}, 'none', "$label: nothing rendered" );
        like( $pv->{text}, qr/^Hello\b/m, "$label: the stored body, unpersonalised" );
        like( $pv->{text_basis}, qr/stored body_html, unpersonalised and without the mass-mailing layout/, "$label: and says so" );
        ok( ( grep { /unpersonalised.*without the layout/ } @{ $pv->{placeholders} } ), "$label: the placeholders say it too" );
        ok( !exists $pv->{html}, "$label: still no html" );
    }

    # a body whose links are all fine has no placeholder and no warning
    my ( $f2, undef, $m2 ) = setup( $series, body => '<p><a href="https://example.com/x">x</a></p>' );
    my $ok = run_op( $f2, 'mailing.preview', mailing => $m2 );
    is_deeply( [ map { $_->{verdict} } @{ $ok->{text_links} } ], ['ok'], "$label: a body with no placeholder link: ok" );
    ok( !( grep { $_ =~ $WARN } @{ $ok->{placeholders} } ), "$label: and no warning" );

    # --- the plans -------------------------------------------------------------------------------------------------------
    my $send = run_op( $fake, 'mailing.send', mailing => $mid );
    is( scalar( () = grep { $_ =~ $WARN } notes($send) ), 1, "$label: mailing.send: the plan carries the warning once" );
    ok( ( grep { $_->{bucket} eq 'send' } @{ $send->changes } ), "$label: and still plans the send (a warning, never a refusal)" );
    my $chunk = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 1 );
    is( scalar( () = grep { $_ =~ $WARN } notes($chunk) ), 1, "$label: mailing.send chunk=: the same line" );
    my $quiet = run_op( $f2, 'mailing.send', mailing => $m2 );
    is( scalar( () = grep { $_ =~ $WARN } notes($quiet) ), 0, "$label: a body with no placeholder: no line" );

    my $create = run_op( $fake, 'mailing.create', subject => 'New', lists => 'News', body => '<p>Hi</p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>' );
    is( scalar( () = grep { $_ =~ $WARN } notes($create) ), 1, "$label: mailing.create (what oom-mailshot prepare runs): the line" );
    my $none = run_op( $fake, 'mailing.create', subject => 'New2', lists => 'News', allow_no_unsubscribe => 1, body => '<p>Hi</p>' );
    is( scalar( () = grep { $_ =~ $WARN } notes($none) ), 0, "$label: a body with no placeholder link: no line from create" );

    # --- mailing.test without a catcher ---------------------------------------------------------------------------------
    {
        my ( undef, $res ) = go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com' );
        ok( $res->ok, "$label: mailing.test applied" );
        my $ret = $res->to_hash->{custom}[0]{returned};
        is( $ret->{read_back}{made}, 0, "$label: without a catcher: the read-back was not made" );
        like( $ret->{read_back}{why}, qr/config names no mailcatcher/, "$label: and says why" );
        like( $ret->{note}, qr/read back/, "$label: the answer's note says it" );
        like( $ret->{note}, qr/not a recipient's mail.*generic \/unsubscribe_from_list/, "$label: and that a test mail is not a recipient's" );
    }

    # --- mailing.test with a catcher ---------------------------------------------------------------------------------------
    {
        my $text = "Hello Ann\nOffers [1]\nView online [2]\nUnsubscribe [3]\n\n[1] https://odoo.example/offers\n[2] https://odoo.example/view\n[3] https://odoo.example/unsubscribe_from_list\n";
        my $oneclick = 'https://odoo.example/mailing/' . $mid . '/unsubscribe_oneclick?res_id=0&email=me%40example.com&token=SECRET';
        local $Odoo::Ops::Mailing::Catcher::HTTP = FakeCatcher->new(
            subject => 'Autumn', text => $text =~ s/\n/\r\n/gr, html => '<p>html part</p>',
            headers => { 'List-Unsubscribe' => ["<$oneclick>"], 'List-Unsubscribe-Post' => ['List-Unsubscribe=One-Click'] },
        );
        # the mail reaches the catcher when the wizard sends it
        my $http = $Odoo::Ops::Mailing::Catcher::HTTP;
        $fx->{on_test} = sub { $http->{arrived} = 1 };
        my ( $plan, $res ) = go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com', _conf => { mailcatcher => 'http://catcher.example:8025/' } );
        ok( $res->ok, "$label: mailing.test applied with a catcher" );
        is( $plan->changes->[0]{vals}{catcher}, 'http://catcher.example:8025/', "$label: the plan carries the catcher" );
        my $ret = $res->to_hash->{custom}[0]{returned};
        is( $ret->{read_back}{made}, 1, "$label: the read-back was made" );
        my ($m) = @{ $ret->{read_back}{mails} };
        is( $m->{caught}, 1, "$label: the mail was caught" );
        is( $m->{to}, 'me@example.com', "$label: for the address" );
        is( $m->{html}, '<p>html part</p>', "$label: both parts: html" );
        like( $m->{text}, qr/^Hello Ann\nOffers \[1\]/, "$label: and text (line ends as lines)" );
        is( $m->{list_unsubscribe}, "<$oneclick>", "$label: the List-Unsubscribe header" );
        is( $m->{list_unsubscribe_post}, 'List-Unsubscribe=One-Click', "$label: and List-Unsubscribe-Post" );
        is( $m->{one_click_url}, $oneclick, "$label: the one-click address" );
        is_deeply( [ map { $_->{verdict} } @{ $m->{text_links} } ], [qw(ok view-placeholder unsubscribe-placeholder)], "$label: the same text_links verdicts" );
        like( $ret->{note}, qr/not a recipient's mail/, "$label: and the note about a test mail" );
        unlike( $ret->{note}, qr/not read back/, "$label: with no 'not read back' once it was" );
        ok( ( grep { /to:"me\@example\.com"/ } @{ $http->{searches} } ), "$label: the catcher was asked for the address" );
        is( $http->{searches}[0] =~ /subject:"Autumn"/ ? 1 : 0, 1, "$label: and the mailing's subject" );
    }

    delete $fx->{on_test};

    # a catcher that never receives the mail: said, not an error
    {
        local $Odoo::Ops::Mailing::Catcher::HTTP = FakeCatcher->new( subject => 'x', text => '', html => '', headers => {} );
        no warnings 'redefine';
        local *Odoo::Ops::Mailing::Catcher::read_back = sub ( $url, %o ) { undef };
        my ( undef, $res ) = go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com', _conf => { mailcatcher => 'http://catcher.example:8025' } );
        ok( $res->ok, "$label: a test whose mail the catcher does not hold still applies" );
        my ($m) = @{ $res->to_hash->{custom}[0]{returned}{read_back}{mails} };
        is( $m->{caught}, 0, "$label: caught 0" );
        like( $m->{why}, qr/holds no new mail to me\@example\.com/, "$label: and says what was not found" );
    }
}

done_testing;
