use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use HTTP::Tiny;
use Encode ();
use lib 't/lib';

# mail-39 live: the plain-text part as a recipient gets it, on a disposable Odoo 16 or 18 with mass_mailing and a mail
# catcher (Mailpit) behind its outgoing mail server. Under a fresh stamp:
#
#   1. every fixture of t/data/html2plaintext/ is sent as the body of a mail.mail; Odoo makes the text part with its own
#      html2plaintext, the catcher holds it, and the port must give the same text (a known difference is a TODO);
#   2. three stamped contacts are on a list and a mailing is made with an unsubscribe and a view link; mailing.preview's
#      text and text_links name both placeholders (16 from the rendered body, 18 from the stored body);
#   3. mailing.test with the catcher in the config reads the test mail back: both parts, the headers, the verdicts; without
#      the catcher it says the read-back was not made;
#   4. the mailing is sent now: each recipient's text part holds the placeholder (the verdict is unsubscribe-placeholder), the
#      List-Unsubscribe header holds that recipient's own one-click address, the unsubscribe page built from the header's
#      parameters answers 200, the placeholder's own route answers 404, and a POST to the one-click address opts the stamped
#      contact out of the list (and no other);
#   5. everything the stamp made is removed, the outgoing server a run made is removed even if the test dies.
#
# Gated like t/85: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_MAILING=1; ODOO_OOM_MAILCATCHER (default
# http://127.0.0.1:8025) is the catcher's address. ODOO_OOM_CAPTURE_H2P=1 rewrites t/data/html2plaintext/*.odooNN.txt from
# this run's Odoo.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live mailing pack' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Mailing::Catcher;
use Odoo::Ops::Mailing::Plaintext;
use Odoo::Test::HelpdeskMail;

my $base_cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$base_cfg->allow_writes;
my $runs = $base_cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $catcher = $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 15 );
plan skip_all => "no mail catcher at $catcher" if !$http->get("$catcher/api/v1/info")->{success};

# one config with the catcher named, one without
my $cfg_with = Odoo::Ops::Config->new( %$base_cfg, mailcatcher => $catcher );
my $reg = Odoo::Ops::Registry->new;
sub ctx ($cfg = $base_cfg) { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub run_with ($cfg, $op, %params) { $reg->class_for($op)->new( ctx => ctx($cfg), params => \%params )->run }
sub apply ($plan, $cfg = $base_cfg) {
    my $dir = tempdir( 'mail39-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx($cfg), $plan, dir => $dir );
}
sub go ($op, %params) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }

my $odoo = Odoo::Client->new( map { $_ => $base_cfg->get($_) } grep { defined $base_cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => 'mass_mailing is not installed' if !@{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] ) };
plan skip_all => "the mailing pack is probed on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
my $S16 = $series == 16;
my $submodel = $S16 ? 'mailing.contact.subscription' : 'mailing.subscription';
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'M39L' . substr( time, -5 );
my ( $up, $server ) = Odoo::Test::HelpdeskMail::prepare( $odoo, $catcher, $stamp );
ok( $up, 'the catcher answers' );

sub enc ($s) { $s =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ger }
sub slurp ($f) { open my $fh, '<:raw', $f or die "$f: $!"; local $/; my $c = <$fh>; utf8::decode($c); return $c }
sub catch_text ($subject, $to = undef) {
    my $q = qq(subject:"$subject") . ( $to ? qq( to:"$to") : '' );
    for ( 1 .. 24 ) {
        my $r = $http->get( "$catcher/api/v1/search?query=" . enc($q) );
        my $d = $r->{success} ? JSON::PP::decode_json( $r->{content} ) : {};
        if ( $d->{messages_count} ) {
            my $m = JSON::PP::decode_json( $http->get( "$catcher/api/v1/message/$d->{messages}[0]{ID}" )->{content} );
            return $m;
        }
        select undef, undef, undef, 0.5;
    }
    return undef;
}

# --- 1. the port against this Odoo's own html2plaintext -------------------------------------------------------------------
{
    my %known = ( '24-cdata-section' => 'libxml2 version: <![CDATA[ in HTML is parsed differently by the Odoo image' );
    my @files = sort glob 't/data/html2plaintext/*.html';
    my ( %mail, %name );
    my $author = $odoo->model('res.users')->read_one( $odoo->uid, ['partner_id'] )->{partner_id}[0];
    for my $f (@files) {
        my ($n) = $f =~ m{/(\d+)-[^/]*\.html\z};
        ( $name{$n} = $f ) =~ s{.*/(.*)\.html\z}{$1};
        # auto_delete: Odoo removes the mail when it has sent it; the author is the connected user so that a mail left behind can be removed
        $mail{$n} = $odoo->model('mail.mail')->create( { subject => "$stamp $n", email_from => 'oom-test@example.com', email_to => "$stamp-$n\@example.com", author_id => $author,
            body_html => slurp($f), auto_delete => JSON::PP::true } );
    }
    $odoo->model('mail.mail')->call( 'send', [ [ values %mail ] ] );
    my $same = 0;
    for my $f (@files) {
        my ($n) = $f =~ m{/(\d+)-[^/]*\.html\z};
        my $got = catch_text("$stamp $n");
        if ( !$got ) { fail("$name{$n}: Odoo's mail reached the catcher"); next }
        my $odoo_text = $got->{Text} // '';
        $odoo_text =~ s/\r\n/\n/g;
        $odoo_text =~ s/\n\z//;
        my $out = $f; $out =~ s/\.html\z/.odoo$series.txt/;
        if ( $ENV{ODOO_OOM_CAPTURE_H2P} ) { open my $o, '>:raw', $out or die; print $o Encode::encode( 'UTF-8', $odoo_text ); close $o }
        my $mine = Odoo::Ops::Mailing::Plaintext::html2plaintext( slurp($f) );
      TODO: {
            local $TODO = $known{ $name{$n} } if $known{ $name{$n} };
            is( $mine, $odoo_text, "$name{$n}: the port gives what Odoo $series made" ) and $same++;
        }
        is( $odoo_text, slurp($out), "$name{$n}: and the stored Odoo $series output is still what Odoo makes" ) if !$ENV{ODOO_OOM_CAPTURE_H2P};
    }
    my $left = $odoo->model('mail.mail')->search( [ [ 'subject', '=like', "$stamp %" ] ] );
    if (@$left) {
        # a mail that did not go: move its message onto the author's partner so that it can be unlinked
        $odoo->model('mail.mail')->write( $left, { model => 'res.partner', res_id => $author } );
        $odoo->model('mail.mail')->unlink($left);
    }
    is( scalar @$left, 0, 'Odoo removed the mails it sent (auto_delete)' );
}

# --- 2. a stamped list, three contacts, a mailing with an unsubscribe and a view link ------------------------------------------
my $lname = "$stamp News";
my %addr = map { $_ => lc("$_.$stamp") . '@example.com' } qw(ann bob cat);
my $test_to = lc("test.$stamp") . '@example.com';
my ( $plan, $res ) = go( 'mailing.subscribe', list => $lname, records => [ map { +{ name => ucfirst($_) . " $stamp", email => $addr{$_} } } qw(ann bob cat) ] );
ok( $res->ok, 'three stamped contacts on a stamped list' );
my $body = slurp( File::Spec->catfile( 'docs', 'examples', 'mailing', 'newsletter.html' ) );
$body =~ s{(<hr>)}{<p><a href="/view">View this mail online</a></p>\n  $1};
my $subject = "$stamp Autumn news";
( $plan, $res ) = go( 'mailing.create', subject => $subject, lists => $lname, body => $body );
ok( $res->ok, 'the mailing is made' );
my ($mid) = @{ $odoo->model('mailing.mailing')->search( [ [ 'subject', '=', $subject ] ] ) };
ok( $mid, "mailing $mid" );
{
    my @notes = @{ $plan->to_hash->{notes} };
    is( scalar( grep { /the text part's unsubscribe and view link (?:will 404|will not work)/ } @notes ), 1, 'mailing.create carries the one line' );
}
( my $base = $odoo->model('mailing.mailing')->call( 'get_base_url', [ [$mid] ] ) ) =~ s{/+\z}{};

# --- 3. the preview ------------------------------------------------------------------------------------------------------------
my $pv = run_op( 'mailing.preview', mailing => $mid, email => $addr{ann} );
is( $pv->{text_derived_by}, 'oom', 'preview: the text is derived here' );
like( $pv->{text}, qr/Autumn news/, 'it reads the body' );
like( $pv->{text}, qr{\[\d+\] \Q$base\E/unsubscribe_from_list}, 'and lists the unsubscribe placeholder' );
my %verdict = map { $_->{url} => $_->{verdict} } @{ $pv->{text_links} };
is( $verdict{"$base/unsubscribe_from_list"}, 'unsubscribe-placeholder', 'text_links: the unsubscribe link is the placeholder' );
my ($up) = grep { $_->{verdict} eq 'unsubscribe-placeholder' } @{ $pv->{text_links} };
is( $up->{answers}, $S16 ? '404' : '301 to /mailing/my, a page that needs a login: an anonymous recipient reaches the login page and unsubscribes nobody', 'and says what it answers on this series' );
is( $verdict{"$base/view"}, 'view-placeholder', 'and the view link' );
is( $verdict{'https://example.com/autumn'}, 'ok', 'and another link ok' );
ok( ( grep { /text part's unsubscribe and view link (?:will 404|will not work)/ } @{ $pv->{placeholders} } ), 'the preview carries the one line' );
if ($S16) { is( $pv->{rendered_by}, 'odoo', '16: rendered by Odoo' ) }
else      { is( $pv->{rendered_by}, 'none', '18: nothing rendered' ); like( $pv->{text_basis}, qr/stored body_html, unpersonalised/, 'and the text says it is the stored body' ) }
my $send_plan = run_op( 'mailing.send', mailing => $mid, now => 1 );
is( scalar( grep { /the text part's unsubscribe and view link (?:will 404|will not work)/ } @{ $send_plan->to_hash->{notes} } ), 1, 'mailing.send: the plan carries the line' );
is_deeply( $send_plan->buckets, { send => 1 }, 'and still plans the send' );

# --- 4. the test mail, read back ---------------------------------------------------------------------------------------------
{
    my $nc = run_with( $base_cfg, 'mailing.test', mailing => $mid, to => $test_to );
    my $r0 = apply($nc);
    ok( $r0->ok, 'a test without a catcher in the config applies' );
    my $ret0 = $r0->to_hash->{custom}[0]{returned};
    is( $ret0->{read_back}{made}, 0, 'without a catcher: the read-back was not made' );
    like( $ret0->{note}, qr/was not read back.*not a recipient's mail/, 'and the answer says so, and that a test mail is not a recipient\'s' );
    # let the first test's mail settle so that the next only reads its own
    catch_text( $subject, $test_to );

    my $wp = run_with( $cfg_with, 'mailing.test', mailing => $mid, to => $test_to );
    my $r1 = apply( $wp, $cfg_with );
    ok( $r1->ok, 'a test with the catcher applies' );
    my $ret = $r1->to_hash->{custom}[0]{returned};
    is( $ret->{read_back}{made}, 1, 'the read-back was made' );
    my ($m) = @{ $ret->{read_back}{mails} };
    ok( $m && $m->{caught}, 'the test mail was caught' ) or diag explain $ret;
    like( $m->{text}, qr/Autumn news/, 'its text part' );
    like( $m->{html}, qr/Autumn news/, 'and its HTML part' );
    my %tv = map { $_->{url} => $_->{verdict} } @{ $m->{text_links} };
    is( $tv{"$base/unsubscribe_from_list"}, 'unsubscribe-placeholder', 'the text part of the test mail holds the unsubscribe placeholder' );
    is( $tv{"$base/view"}, 'view-placeholder', 'and the view placeholder' );
    diag( 'test mail headers on ' . $series . ': List-Unsubscribe=' . ( defined $m->{list_unsubscribe} ? ( $m->{list_unsubscribe} =~ s/(token=)[^&>]+/$1<signed>/gr ) : '(none)' )
        . ' Post=' . ( $m->{list_unsubscribe_post} // '(none)' ) );
    if ($S16) { like( $m->{html}, qr{/mailing/$mid/confirm_unsubscribe\?res_id=0}, '16: the HTML part carries the test link (res_id=0), not a recipient\'s' ) }
    else      { like( $m->{html}, qr{href="[^"]*/unsubscribe_from_list"}, '18: the HTML part keeps the generic link too' ) }
    like( $ret->{note}, qr/not a recipient's mail/, 'the answer says a test mail is not a recipient\'s' );
    unlike( $ret->{note}, qr/was not read back/, 'and does not say it was not read back' );
    is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 0, 'a test makes no trace' );
}

# --- 5. the send, and what each recipient gets -----------------------------------------------------------------------------------
{
    ( $plan, $res ) = go( 'mailing.send', mailing => $mid, now => 1 );
    ok( $res->ok, 'the mailing is sent' ) or diag explain $res->to_hash->{failed_changes};
    my $inst = HTTP::Tiny->new( timeout => 30, max_redirect => 0, verify_SSL => ( $base_cfg->get('ssl_verify') // 1 ) ? 1 : 0,
        ( $base_cfg->get('ssl_ca_file') ? ( SSL_options => { SSL_ca_file => $base_cfg->get('ssl_ca_file') } ) : () ) );
    ( my $ibase = $base_cfg->get('url') ) =~ s{/+\z}{};
    my %mail;
    for my $who (qw(ann bob cat)) {
        my $m = Odoo::Ops::Mailing::Catcher::read_back( $catcher, to => $addr{$who}, subject => $subject, seen => {}, base_url => $base );
        ok( $m, "$who: the sent mail is in the catcher" ) or next;
        $mail{$who} = $m;
        my ($ph) = grep { $_->{verdict} eq 'unsubscribe-placeholder' } @{ $m->{text_links} };
        ok( $ph, "$who: the text part holds the unsubscribe placeholder ($base/unsubscribe_from_list)" );
        my ($vp) = grep { $_->{verdict} eq 'view-placeholder' } @{ $m->{text_links} };
        ok( $vp, "$who: and the view placeholder" );
        my $enc_addr = enc( $addr{$who} );
        # 16 serves it at /mail/mailing/<id>/unsubscribe_oneclick with res_id and token, 18 at /mailing/<id>/unsubscribe_oneclick with document_id and hash_token
        my $oc_re = $S16 ? qr{^<\Q$base\E/mail/mailing/$mid/unsubscribe_oneclick\?res_id=\d+&email=\Q$enc_addr\E&token=}
                         : qr{^<\Q$base\E/mailing/$mid/unsubscribe_oneclick\?document_id=\d+&email=\Q$enc_addr\E&hash_token=};
        like( $m->{list_unsubscribe} // '', $oc_re, "$who: the List-Unsubscribe header holds the recipient's own one-click address" )
            or diag $m->{list_unsubscribe};
        is( $m->{list_unsubscribe_post}, 'List-Unsubscribe=One-Click', "$who: and List-Unsubscribe-Post says one-click" );
        like( $m->{html}, qr{href="[^"]*/mailing/$mid/confirm_unsubscribe\?}, "$who: the HTML part has the recipient's own link" );
        unlike( $m->{html}, qr{href="\Q$base\E/unsubscribe_from_list"}, "$who: and no placeholder" );
    }
    SKIP: {
        skip 'no sent mail to ann', 13 if !$mail{ann};
        my $m = $mail{ann};
        if ($S16) {
            # the preview's text is the sent text up to the references the send adds (the tracking image, the shortened links)
            ( my $pv_prose = $pv->{text} ) =~ s/\n\n\n?\[1\] .*\z//s;
            my ($sent_prose) = $m->{text} =~ /\A(.*?)\n\n\n?\[1\] /s;
            # the send adds the tracking image to the body, so "blank [n]" ends the sent prose
            $sent_prose =~ s/\s*\n\s*blank \[\d+\]\s*\z// if defined $sent_prose;
            s/\s+\z// for grep { defined } $pv_prose, $sent_prose;
            is( $sent_prose, $pv_prose, '16: the preview text reads as the sent text before its list of links' );
        }
        else { pass('18: the sent text includes the layout, which a stored-body preview does not: not compared') }
        diag( 'links of the sent text part: ' . join( ' ', map { "[$_->{n}] $_->{verdict}" } @{ $m->{text_links} } ) );
        my ($oneclick) = ( $m->{list_unsubscribe} // '' ) =~ /<([^>]+)>/;
        ok( $oneclick, 'the header holds an address' ) or skip 'no one-click address', 5;
        my ($path_q) = $oneclick =~ m{^https?://[^/]+(/.*)\z};
        my $g1 = $inst->get("$ibase$path_q");
        diag( "GET of the one-click address answers $g1->{status} (the route takes POST)" );
        my ($q) = $path_q =~ /\?(.*)\z/;
        my $page = $inst->get("$ibase/mailing/$mid/confirm_unsubscribe?$q");
        is( $page->{status}, 200, "a GET of the unsubscribe page built from the header's parameters answers 200" ) or diag $page->{content};
        like( $page->{content}, qr/unsubscribe/i, 'and it is the unsubscribe page' );
        # the placeholder's own route: 16 raises NotFound; 18 redirects to /mailing/my, which needs a login
        my $dummy = $inst->get("$ibase/unsubscribe_from_list");
        if ($S16) { is( $dummy->{status}, 404, '16: the placeholder\'s own route answers 404' ) }
        else {
            is( $dummy->{status}, 301, '18: the placeholder\'s own route redirects (301)' );
            like( $dummy->{headers}{location} // '', qr{/mailing/my\z}, '... to /mailing/my' );
            my $my = $inst->get( $dummy->{headers}{location} );
            like( $my->{headers}{location} // '', qr{/web/login}, '... which sends an anonymous visitor to the login page: nobody is unsubscribed' );
        }
        # the one-click POST opts a stamped contact out of the list, and only that one
        my $opt_out = sub ($who) {
            my ($c) = @{ $odoo->model('mailing.contact')->search( [ [ 'email', '=', $addr{$who} ] ] ) };
            my ($s) = @{ $odoo->model($submodel)->search_read( [ [ 'contact_id', '=', $c ] ], ['opt_out'] ) };
            return $s ? ( $s->{opt_out} ? 1 : 0 ) : undef;
        };
        is( $opt_out->('ann'), 0, 'ann is subscribed before' );
        my $post = $inst->post_form( "$ibase$path_q", {} );
        is( $post->{status}, 200, 'a POST to the one-click address answers 200' ) or diag $post->{content};
        is( $opt_out->('ann'), 1, 'and ann is opted out' );
        is( $opt_out->('cat'), 0, 'cat is still subscribed' );
    }
}

# --- 6. clean up what the stamp made -----------------------------------------------------------------------------------------------
END {
    return if !$odoo || !defined $stamp;
    local $?;
    eval {
        my $mm  = $odoo->model('mailing.mailing');
        my @ids = @{ $mm->search( [ [ 'subject', 'like', $stamp ] ], context => { active_test => JSON::PP::false } ) };
        if (@ids) {
            my $mails = $odoo->model('mail.mail')->search( [ [ 'mailing_id', 'in', \@ids ] ] );
            $odoo->model('mail.mail')->unlink($mails) if @$mails;
            $mm->unlink( \@ids );
        }
        my $mine = $odoo->model('mail.mail')->search( [ [ 'subject', '=like', "$stamp %" ] ] );
        if (@$mine) {
            my $author = $odoo->model('res.users')->read_one( $odoo->uid, ['partner_id'] )->{partner_id}[0];
            $odoo->model('mail.mail')->write( $mine, { model => 'res.partner', res_id => $author } );
            $odoo->model('mail.mail')->unlink($mine);
        }
        my $cm = $odoo->model('mailing.contact');
        my $cs = $cm->search( [ [ 'email', 'ilike', $stamp ] ] );
        $cm->unlink($cs) if @$cs;
        my $ls = $odoo->model('mailing.list')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
        $odoo->model('mailing.list')->unlink($ls) if @$ls;
    };
    diag("cleanup: $@") if $@;
    eval { $http->request( 'DELETE', "$catcher/api/v1/search?query=" . enc(qq(subject:"$stamp")) ) };
    Odoo::Test::HelpdeskMail::remove( $odoo, $server );
}

done_testing;
