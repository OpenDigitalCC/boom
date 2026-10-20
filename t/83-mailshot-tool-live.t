use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use HTTP::Tiny;

# oom-mailshot live, on a disposable Odoo 16 with mass_mailing and a mail
# catcher (Mailpit) behind its outgoing mail server: the whole run-book through
# the tool under a fresh stamp. audience, prepare (contacts and a draft), a
# second prepare that finds its own draft, the refusal to send untested, the
# test read from the catcher, send --now, status with traces, open-check (the
# opened counter moves), a forced untested send, a queued send followed by
# watch until Odoo's cron worker has sent it, one real run of the bin with
# --json, and cleanup, which deletes the drafts, archives the sent mailings,
# reverts the lists and contacts and leaves the record of what went out. The
# test then removes the archived stamped mailings itself (the tool keeps them
# on purpose) so the instance is left as it was found.
#
# Gated twice, like t/85: an ops config with allow_writes = 1 in
# ODOO_OOM_OPS_CONF and ODOO_OOM_LIVE_MAILING=1. ODOO_OOM_MAILCATCHER (default
# http://127.0.0.1:8025) is the catcher's address.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live mailshot tool' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Tools::Mailshot;

my $base_cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$base_cfg->allow_writes;
my $runs_dir = $base_cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $catcher = $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 15 );
plan skip_all => "no mail catcher at $catcher" if !$http->get("$catcher/api/v1/info")->{success};

# the tool's config: the instance's own, with the two keys this tool reads. The
# gate stays on for oom-ops: approval = self only lets the tool approve its own plans.
my $cfg = Odoo::Ops::Config->new( %$base_cfg, approval => 'self', mailcatcher => $catcher, actor => 'live-test' );

my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
my $S16 = $series == 16;
plan skip_all => 'mass_mailing is not installed' if !@{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] ) };
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'OOMS' . substr( time, -5 );
my $tmp   = tempdir( CLEANUP => 1 );
my @who   = qw(ann bob cat dan eve);
my %addr  = map { $_ => lc("$_.$stamp") . '@example.com' } @who;
my $test_to = lc("test.$stamp") . '@example.com';
my $html_file = File::Spec->catfile( 'docs', 'examples', 'mailing', 'newsletter.html' );
my $lname = "$stamp News";
my $trig_base = do { my $t = $odoo->model('ir.cron.trigger')->search( [], order => 'id desc', limit => 1 ); $t->[0] // 0 };

open my $cf, '>', "$tmp/people.csv" or die $!;
print {$cf} "name,email,company,tags\n", map { ucfirst($_) . " $stamp,$addr{$_},$stamp Ltd,$stamp-tag\n" } @who;
close $cf;

my $buf;
sub tool (%o) {
    $buf = '';
    open my $fh, '>', \$buf;
    return Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh, %o );
}
sub caught :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub catch ($subject, %o) {
    my $q = qq(subject:"$subject") . ( $o{to} ? qq( to:"$o{to}") : '' );
    ( my $enc = $q ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
    my $d;
    for ( 1 .. 20 ) {
        my $r = $http->get("$catcher/api/v1/search?query=$enc");
        $d = $r->{success} ? JSON::PP::decode_json( $r->{content} ) : { messages => [], messages_count => 0 };
        last if $d->{messages_count} >= ( $o{count} // 1 );
        select undef, undef, undef, 0.5;
    }
    return $d->{messages};
}
sub catcher_count ($q) {
    ( my $enc = qq(subject:"$q") ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
    ( my $enc2 = qq(to:"$q") ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
    my %ids;
    for my $e ( $enc, $enc2 ) {
        my $r = $http->get("$catcher/api/v1/search?query=$e&limit=500");
        next if !$r->{success};
        $ids{ $_->{ID} } = 1 for @{ JSON::PP::decode_json( $r->{content} )->{messages} // [] };
    }
    return scalar keys %ids;
}
sub mailing ($id) { $odoo->model('mailing.mailing')->read_one( $id, [qw(state sent expected opened clicked total active reply_to)] ) }

my $subject = "$stamp October news";

# --- audience of nothing, then prepare -------------------------------------------------------------------------------
my $e = caught { tool()->audience( list => $lname ) };
ok( $e && $e->kind eq 'usage' && $e->fix, 'audience of a list that does not exist is a usage error with a fix' );

my $t = tool();
is( $t->prepare( list => $lname, contacts => "$tmp/people.csv", subject => $subject, body => $html_file ), 0, 'prepare exits 0' ) or diag $buf;
my $ids = $t->result->{ids};
my $mid = $ids->{mailing};
ok( $mid && $ids->{list}, 'prepare made a list and a mailing' ) or diag $buf;
is( scalar @{ $ids->{contacts} }, 5, 'and five contacts' );
is( $t->result->{audience}{reachable}, 5, 'five reachable' );
like( $buf, qr/ids: list \d+, contacts (?:\d+ ){4}\d+, mailing $mid/, 'the ids are printed' );
is( mailing($mid)->{state}, 'draft', 'a draft in Odoo' );
is( mailing($mid)->{total}, 5, 'to five contacts' );
my ($sub_run) = grep { ( $_->{params}{list} // '' ) eq $lname } Odoo::Ops::Runs->new( dir => $runs_dir )->list( op => 'mailing.subscribe', state => 'applied' );
is( $sub_run->{approval}{by}, 'live-test', 'the registry shows who approved the subscribe plan' );

$t = tool();
$t->prepare( list => $lname, contacts => "$tmp/people.csv", subject => $subject, body => $html_file, reply_to => lc("reply.$stamp") . '@example.com' );
like( $buf, qr/the draft already exists: mailing $mid; updating it in place/, 'a second prepare finds the draft' ) or diag $buf;
is( $t->result->{existing}, $mid, 'and names it' );
is( mailing($mid)->{reply_to}, lc("reply.$stamp") . '@example.com', 'the draft was changed' );
is( $odoo->model('mailing.mailing')->count( [ [ 'subject', '=', $subject ] ] ), 1, 'still one mailing' );

$t = tool();
is( $t->audience( list => $lname ), 0, 'audience' );
like( $buf, qr/subscriptions 5, subscribed 5, opted out 0, blacklisted 0, reachable 5/, 'the counts' );
for my $w (@who) { like( $buf, qr/\Q$addr{$w}\E\s+subscribed/i, "$w is listed as subscribed" ) }

# --- the rule: not sent untested ---------------------------------------------------------------------------------------
$e = caught { tool()->send( mailing => $mid, now => 1 ) };
ok( $e && $e->code eq 'untested' && $e->fix =~ /oom-mailshot test/, 'send of an untested mailing is refused' );
is( mailing($mid)->{state}, 'draft', 'and nothing was sent' );
is( scalar( Odoo::Ops::Runs->new( dir => $runs_dir )->list( op => 'mailing.send', actor => 'live-test', record => "mailing.mailing:$mid" ) ), 0, 'no send run was recorded for it' );

# --- the test, read from the catcher -------------------------------------------------------------------------------------
$t = tool();
is( $t->test( mailing => $mid, to => $test_to ), 0, 'test exits 0' ) or diag $buf;
is( $t->result->{mail}{source}, 'catcher', 'the mail was read from the catcher' );
like( $buf, qr/as the catcher at \S+ holds it/, 'and the output says so' );
# Odoo 18 prefixes a test mail's subject with [TEST]
like( $buf, $S16 ? qr/subject: \Q$subject\E/ : qr/subject: \[TEST\] \Q$subject\E/, 'the subject' );
like( $buf, qr/Autumn news/, 'the text part' );
if ($S16) { like( $buf, qr{unsubscribe link: \S+/mailing/$mid/confirm_unsubscribe\?\S*token=<signed>}, 'the unsubscribe link Odoo rewrote, token elided' ) }
else      { like( $buf, qr{unsubscribe link: \S+/unsubscribe_from_list \(Odoo's generic link: a test mail carries no recipient's own}, 'on 18 the test mail keeps Odoo\'s generic link and the output says so' ) }
is( scalar @{ catch( $subject, to => $test_to ) }, 1, 'one test mail in the catcher' );

# without the catcher in the config: the preview, and it says so
{
    my $nocfg = Odoo::Ops::Config->new( %$base_cfg, approval => 'self', actor => 'live-test' );
    open my $fh, '>', \my $b;
    my $p = Odoo::Tools::Mailshot->new( config => $nocfg, conf => $conf_path, out => $fh );
    is( $p->test( mailing => $mid, to => $test_to ), 0, 'test with no catcher in the config' );
    is( $p->result->{mail}{source}, $S16 ? 'preview' : 'none', $S16 ? 'falls back to mailing.preview' : 'on 18 mailing.preview renders nothing, and the tool says so' );
    like( $b, qr/no public renderer for a mass mail/, '... in words' ) if !$S16;
    like( $b, qr/no mailcatcher key: oom-mailshot test shows mailing\.preview's rendering instead; on a development cluster add `mailcatcher = http:\/\/127\.0\.0\.1:8025`/, 'and says plainly which it did, in the words doctor uses' );
}

# doctor's line for the key, on the live instance: absent is information and the exit code is the
# instance's own; present and answering is ok. The copy is the config given plus the one key.
{
    require Odoo::Ops::Core::Doctor;
    my $bare = Odoo::Ops::Core::Doctor->examine($conf_path);
    my ($line) = grep { $_->{name} eq 'config.mailcatcher' } @{ $bare->{checks} };
    is( $line && $line->{status}, 'info', 'doctor: no mailcatcher key is an info line' ) if !defined $base_cfg->get('mailcatcher');
    my $copy = File::Spec->catfile( $tmp, 'ops-with-catcher.conf' );
    open my $in, '<', $conf_path or die $!;
    my $text = do { local $/; <$in> };
    close $in;
    $text =~ s/^mailcatcher\s*=.*\n//mg;
    open my $out, '>', $copy or die $!;
    print {$out} $text, ( $text =~ /\n\z/ ? '' : "\n" ), "mailcatcher = $catcher\n";
    close $out;
    chmod 0600, $copy;
    my $with = Odoo::Ops::Core::Doctor->examine($copy);
    ($line) = grep { $_->{name} eq 'config.mailcatcher' } @{ $with->{checks} };
    is( $line && $line->{status}, 'ok', 'doctor: with the key and a catcher that answers, the line is ok' ) or diag explain $line;
    like( $line->{detail}, qr/\Q$catcher\E/, 'naming the catcher' );
    is( $with->{summary}{exit}, $bare->{summary}{exit}, 'and the exit code is the same with and without the key' );
}

# --- send now --------------------------------------------------------------------------------------------------------------
$t = tool();
$e = caught { $t->send( mailing => $mid, now => 1, max => 3 ) };
ok( $e && $e->code eq 'over-max' && $e->fix, 'over --max is refused' );
$t = tool();
is( $t->send( mailing => $mid, now => 1 ), 0, 'a tested mailing is sent' ) or diag $buf;
like( $buf, qr/tested by run \S+-mailing\.test/, 'the test run is named' );
like( $buf, qr/to 5 address\(es\): 5 subscription\(s\), 0 opted out, 0 blacklisted/, 'the audience from the plan notes' );
my $m = mailing($mid);
is( $m->{state}, 'done', 'done in Odoo' );
is( $m->{sent}, 5, 'sent is 5' );
is( scalar @{ catch( $subject, count => 7 ) }, 7, 'seven messages in the catcher: five recipients and the test twice (catcher read, then preview fallback)' );

$t = tool();
$t->status( mailing => $mid, traces => 1, queue => 1 );
is( scalar @{ $t->result->{mailing}{traces} }, 5, 'status: a trace per recipient' );
like( $buf, qr/trace\s+email\s+status/, 'as a table' );
like( $buf, qr/mail queue: empty/, 'and the queue is empty' );

# --- open-check ------------------------------------------------------------------------------------------------------------------
$t = tool();
is( $t->open_check( mailing => $mid, email => $addr{bob} ), 0, 'open-check exits 0' ) or diag $buf;
like( $buf, qr/opened: 0 -> 1/, 'the counter moved' );
is( mailing($mid)->{opened}, 1, 'opened is 1 in Odoo' );
is( $t->result->{trace}{status}, 'open', "bob's trace is open" );

# --- click-check (item 11): a click moves clicked and, as in Odoo, opens the trace too -------------------------------------------------
{
    my $before = mailing($mid);
    my $e = caught { tool()->click_check( mailing => $mid, email => lc("nobody.$stamp") . '@example.com' ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-recipient', 'click-check of an address that was never mailed is not-recipient' ) or diag $e;
    $e = caught { tool()->open_check( mailing => $mid, email => lc("nobody.$stamp") . '@example.com' ) };
    ok( $e && $e->code eq 'not-recipient' && $e->message eq lc("nobody.$stamp") . "\@example.com is not a recipient of mailing $mid: no trace", 'and so is open-check, before it looks in the catcher' ) or diag $e;
    $t = tool();
    is( $t->click_check( mailing => $mid, email => $addr{cat} ), 0, 'click-check exits 0' ) or diag $buf;
    like( $buf, qr{followed the tracked link https://example\.com/autumn for the trace of \Q$addr{cat}\E \(trace \d+\) through \S+: HTTP \d+}, 'it says which link it followed' );
    like( $buf, qr/^clicked: $before->{clicked} -> @{[ $before->{clicked} + 1 ]}$/m, 'clicked moved by one' );
    like( $buf, qr/^that recipient's trace: open, clicked \S+ \S+, opened \S+ \S+$/m, 'and the trace is clicked and open' );
    like( $buf, qr/^a click also marks the trace opened: opened \d+ -> \d+$/m, 'it says the click also marked it opened' );
    my $after = mailing($mid);
    is( $after->{clicked}, $before->{clicked} + 1, 'clicked moved in Odoo' );
    is( $after->{opened}, $before->{opened} + 1, 'and so did opened' );
    ok( $t->result->{also_opened}, 'also_opened in --json' );
    my $again = tool();
    is( $again->click_check( mailing => $mid, email => $addr{cat} ), 1, 'the same recipient again does not move it: exit 1' );
}

# --- a forced untested send --------------------------------------------------------------------------------------------------------
my $subject2 = "$stamp second";
$t = tool();
$t->prepare( list => $lname, subject => $subject2, body => $html_file );
my $mid2 = $t->result->{ids}{mailing};
ok( $mid2 && $mid2 != $mid, 'a second mailing on the same list' );
$e = caught { tool()->send( mailing => $mid2, now => 1 ) };
ok( $e && $e->code eq 'untested', 'untested' );
$t = tool();
is( $t->send( mailing => $mid2, now => 1, force_untested => 1 ), 0, '--force-untested sends' );
like( $buf, qr/NOT TESTED/, 'and says so' );
my ($frun) = Odoo::Ops::Runs->new( dir => $runs_dir )->list( op => 'mailing.send', record => "mailing.mailing:$mid2" );
like( $frun->{approval}{note}, qr/--force-untested/, 'the approval note records the override' );
is( mailing($mid2)->{sent}, 5, 'it went to five' );

# --- queued, then watch -------------------------------------------------------------------------------------------------------------
my $subject3 = "$stamp by the cron";
$t = tool();
$t->prepare( list => $lname, subject => $subject3, body => $html_file );
my $mid3 = $t->result->{ids}{mailing};
tool()->test( mailing => $mid3, to => $test_to );
$t = tool();
is( $t->send( mailing => $mid3 ), 0, 'send without --now queues' ) or diag $buf;
like( $buf, qr/then: oom-mailshot watch/, 'and points at watch' );
$t = tool();
is( $t->watch( mailing => $mid3, until => 'done', timeout => 90, interval => 2 ), 0, "watch sees Odoo's cron worker send it" ) or diag $buf;
like( $buf, qr/reached: done/, 'reached' );
is( mailing($mid3)->{sent}, 5, 'five sent' );

# --- as a mailing operator (docs/specs/mailing-4.md; series 16, demo16) ------------------------------------------------------------
# The run-book through the tool as a user with the mass-mailing group and none of an administrator's rights: test, send
# (queued), watch, status with traces and the queue, open-check, and the bin as the operator runs it with --json. The user is made
# through core.user under the stamp and removed at the end of the block (Odoo::Test::MailOperator).
my $op_login;    # the mailing operator's login, for the cleanup below (docs/specs/runner-4.md)
my $opsub_list;
my $extra_sent = 0;    # the operator's own mailing, sent in the block below, is kept by cleanup like the others
SKIP: {
    my $opconf = $ENV{ODOO_OOM_LIVE_MAILOP_CONF} // '';
    skip 'ODOO_OOM_LIVE_MAILOP_CONF is not set (./scripts/live-proof.sh sets it)', 37 if !length $opconf;
    require Odoo::Test::MailOperator;
    my $op = Odoo::Test::MailOperator->make( cfg => $base_cfg, odoo => $odoo, stamp => $stamp, conf => $opconf );
    my $ocfg = Odoo::Ops::Config->new( %{ $op->config }, approval => 'self', mailcatcher => $catcher, actor => 'live-test-operator' );
    my $otool = sub (%o) { tool( config => $ocfg, conf => $opconf, %o ) };
    $op_login = $op->login;

    my $osubject = "$stamp Operator news";
    $t = tool();
    $t->prepare( list => $lname, subject => $osubject, body => $html_file );
    my $omid = $t->result->{ids}{mailing};
    ok( $omid, 'the administrator made the draft' ) or diag $buf;

    $t = $otool->();
    is( $t->test( mailing => $omid, to => $test_to ), 0, 'oom-mailshot test as the operator exits 0 (it faulted on ir.model.data)' ) or diag $buf;
    is( $t->result->{mail}{source}, 'catcher', 'and read the mail from the catcher' );
    like( $buf, qr/subject: /, 'showing the mail' );

    $t = $otool->();
    is( $t->send( mailing => $omid ), 0, 'send as the operator queues the mailing' ) or diag $buf;
    like( $buf, qr/then: oom-mailshot watch/, 'and points at watch' );
    $t = $otool->();
    is( $t->watch( mailing => $omid, until => 'done', timeout => 90, interval => 2 ), 0, "watch as the operator sees Odoo's cron worker send it" ) or diag $buf;
    like( $buf, qr/reached: done/, 'reached' );
    is( mailing($omid)->{sent}, 5, 'five sent' );
    $extra_sent = 1;

    # docs/specs/mailing-7.md item 1: send --now as the operator. The 0.21 try-out read mail.mail in the --now push, was refused,
    # and recorded the send as failed though the mail had gone. The send is applied now; the push is not verified, with a note.
    {
        $t = tool();
        $t->prepare( list => $lname, subject => "$stamp Operator immediate", body => $html_file );
        my $nmid = $t->result->{ids}{mailing};
        ok( $nmid, 'the administrator made a second draft for --now' ) or diag $buf;
        $t = $otool->();
        is( $t->test( mailing => $nmid, to => $test_to ), 0, 'the operator tests it' ) or diag $buf;
        like( $buf, qr/^then: oom-mailshot send --conf \Q$opconf\E --mailing $nmid$/m, 'the test names send' );
        ok( !exists $t->result->{send_now}, 'and --json carries no send_now' );
        $t = $otool->();
        is( $t->send( mailing => $nmid, now => 1 ), 0, 'oom-mailshot send --now as the operator exits 0 (it was FAILED, exit 3)' ) or diag $buf;
        unlike( $buf, qr/FAILED/, 'and nothing is reported failed' );
        like( $buf, qr/^applied \S+mailing\.send\S*: done 1, verified 0, not verified 1$/m, 'the change is done, not verified' );
        like( $buf, qr/^   note: .*mail\.mail needs Administration\/Settings\)/m, 'with a note naming mail.mail and its group' );
        is( mailing($nmid)->{state}, 'done', 'the mailing is done' );
        is( mailing($nmid)->{sent}, 5, 'five sent' );
        my ($run) = grep { ( $_->{params}{mailing} // 0 ) == $nmid } $t->{runs}->list( op => 'mailing.send' );
        is( $run && $run->{state}, 'applied', 'the run reads applied' );
        my ($tc) = grep { $_->{id} eq ( $run->{id} // '' ) } $t->{runs}->list( op => 'mailing.send', state => 'applied' );
        ok( $tc && $tc->{result}{ok}, 'and ok' );
        $extra_sent++;
    }

    # docs/specs/mailing-7.md item 2: a tags column that names a tag this user may not make is held, not failed after the list is made
    {
        my $tagfile = File::Spec->catfile( $tmp, "operator-tags-$$.csv" );
        open my $fh, '>', $tagfile or die $!;
        print {$fh} "name,email,tags\nOperator Tagged,\L$stamp\E-optag\@example.com,$stamp-newtag\n";
        close $fh;
        $t = $otool->();
        is( $t->prepare( list => $lname, contacts => $tagfile, subject => "$stamp Operator tagging", body => $html_file ), 0, 'prepare with a new tag, as the operator, exits 0' ) or diag $buf;
        unlike( $buf, qr/FAILED/, 'no change fails' );
        like( $buf, qr/^held: 1 tag-not-allowed \(\Q$stamp\E-optag\@example\.com\)\n  .*this user may not create partner tags \(Odoo's access check says no\): make the tag with a config that may, or leave the tags column empty$/mi, 'the row is held, with the reason' );
        is( $odoo->model('res.partner.category')->count( [ [ 'name', '=', "$stamp-newtag" ] ] ), 0, 'and no tag was made' );
        is( $odoo->model('mailing.contact')->count( [ [ 'email', 'ilike', "$stamp-optag" ] ] ), 0, 'nor a contact' );
        unlink $tagfile;
    }

    # docs/specs/runner-4.md: a subscribe run the operator makes under the stamp; the administrator's cleanup below reverts it
    {
        $opsub_list = "$stamp OpSub";
        $t = $otool->();
        $t->_step( 'operator subscribe', 'mailing.subscribe', { list => $opsub_list, email => lc("opsub.$stamp") . '@example.com' } );
        is( $odoo->model('mailing.list')->count( [ [ 'name', '=', $opsub_list ] ] ), 1, 'the operator made a stamped list through a subscribe run' ) or diag $buf;
    }

    $t = $otool->();
    is( $t->status( mailing => $omid, traces => 1, queue => 1 ), 0, 'status with traces and the queue as the operator' ) or diag $buf;
    like( $buf, qr/mailing $omid: done;/, 'the counters' );
    is( scalar( () = $buf =~ /\bsent\s+20\d\d-\d\d-\d\d \d\d:\d\d:\d\d/g ), 5, 'five traces, each with its time' );
    like( $buf, qr/mail queue: queue not readable by this user \(mail\.mail needs Administration\/Settings\)/, 'and the queue says why it is not shown' );

    $t = $otool->();
    is( $t->open_check( mailing => $omid, email => $addr{ann} ), 0, 'open-check as the operator moves the opened counter' ) or diag $buf;

    # the bin as the operator runs it
    my $out = `$^X -Ilib bin/oom-mailshot status --conf \Q$opconf\E --mailing $omid --json 2>/dev/null`;
    is( $? >> 8, 0, 'bin/oom-mailshot status --json as the operator exits 0' ) or diag substr( $out, 0, 300 );
    my $d = eval { JSON::PP->new->utf8->decode($out) };
    is( $d && $d->{mailing}{sent}, 5, 'one JSON object with the counters' ) or diag substr( $out, 0, 300 );

    my $note = $op->remove;
    diag "operator cleanup: $note" if $note;
    ok( !-e $opconf, 'the operator\'s config copy is removed' );
    is( scalar @{ $odoo->model('res.users')->search( [ [ 'login', '=', $op->login ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ] ) }, 0, 'and the user is gone' ) or diag 'it was archived or kept';
}

# --- the bin, once, as a person or an agent runs it ---------------------------------------------------------------------------------
{
    open my $oc, '<', $conf_path or die $!;
    my @lines = grep { !/^\s*(?:approval|mailcatcher|actor)\s*=/ } <$oc>;
    close $oc;
    my $f = "$tmp/tool.conf";
    open my $wc, '>', $f or die $!;
    print {$wc} @lines, "approval = self\n", "mailcatcher = $catcher\n", "actor = live-test\n";
    close $wc;
    chmod 0600, $f;
    my $out = `$^X -Ilib bin/oom-mailshot status --conf $f --mailing $mid --json 2>&1`;
    is( $? >> 8, 0, 'bin/oom-mailshot status --json exits 0' ) or diag $out;
    my $d = eval { JSON::PP::decode_json($out) };
    is( $d && $d->{mailing}{sent}, 5, 'one JSON object with the counters' ) or diag $out;
    my $err = `$^X -Ilib bin/oom-mailshot send --conf $f --mailing 99999999 2>&1`;
    is( $? >> 8, 1, 'an unknown mailing is exit 1: the command line is right' );
    like( $err, qr/\Aoom-mailshot: refused\/unknown-mailing: send: no mailing 99999999\nfix: oom-ops run mailing\.status --conf \S+ lists the mailings\n\z/, 'named for the tool\'s command, with a fix' ) or diag $err;
    $err = `$^X -Ilib bin/oom-mailshot test --conf $f --mailing 3 2>&1`;
    is( $? >> 8, 2, 'test with no --to is exit 2' );
    like( $err, qr/^oom-mailshot: usage: test: --to is required/, 'with the refusal on one line' ) or diag $err;
    $err = `$^X -Ilib bin/oom-mailshot test --conf $f --mailing abc --to a\@example.com 2>&1`;
    is( $err, "oom-mailshot: usage: test: mailing must be a number, got abc\nfix: oom-mailshot test --help\n", 'a bad number is one line' );
}

# --- cleanup -----------------------------------------------------------------------------------------------------------------------------
{
    # a stamped draft, a stamped blacklist row
    my $td = tool();
    $td->prepare( list => $lname, subject => "$stamp draft only", body => $html_file );
    my $draft = $td->result->{ids}{mailing};
    # a repeat of a sent mailing's subject: the plan and prepare say so, and the audience of the list leads to a mailing
    my $tr = tool();
    my $stop = caught { $tr->prepare( list => $lname, subject => $subject, body => $html_file ) };
    ok( $stop && $stop->kind eq 'refused' && $stop->code eq 'sent-before', 'an approved prepare after a send is refused sent-before' ) or diag $stop;
    like( $buf, qr/sent before: mailing $mid \(done, \d{4}-\d\d-\d\d \d\d:\d\d\) has this subject and these lists; this plan makes a new draft/, 'the note is printed' );
    like( $stop->fix, qr/^pass --new-draft to make another mailing under this subject, or oom-mailshot status --conf \S+ --mailing $mid\z/, 'with the fix' );
    is( $odoo->model('mailing.mailing')->count( [ [ 'subject', '=', $subject ] ] ), 1, 'and no second mailing was made' );
    $tr = tool();
    is( $tr->prepare( list => $lname, subject => $subject, body => $html_file, new_draft => 1 ), 0, '--new-draft makes the new draft' ) or diag $buf;
    my $again = $tr->result->{ids}{mailing};
    $tr = tool();
    $tr->audience( list => $lname );
    like( $tr->result->{then}[0], qr/^oom-mailshot status --conf \S+ --mailing \d+\z/, 'audience of a list a mailing used ends with status' );
    unlike( $buf, qr/then: oom-mailshot prepare/, 'not prepare' );
    $tr = tool();
    my $bad = caught { $tr->status( mailing => 99999999 ) };
    like( $bad->fix, qr/^oom-ops run mailing\.status --conf \S+ lists the mailings\z/, 'an unknown mailing: a fix that finds ids' );
    my $bl = Odoo::Ops::Registry->new->class_for('mailing.blacklist');
    my $ctx = Odoo::Ops::Context->new( config => $cfg );
    my $plan = $bl->new( ctx => $ctx, params => $bl->check_params( { email => lc("black.$stamp") . '@example.com', reason => 'live test' } ) )->run;
    my $dir = $ctx->run_dir('mailing.blacklist');
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'live-test' );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    ok( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir )->ok, 'a stamped address is blacklisted' );
    # a blacklist row with no contact (only mailing.blacklisted can find it), a contact and a list no subscribe run of this registry made
    my $solo = lc("solo.$stamp") . '@example.com';
    $odoo->model('mail.blacklist')->create( { email => $solo } );
    my $orphan_c = $odoo->model('mailing.contact')->create( { name => "Orphan $stamp", email => lc("orphan.$stamp") . '@example.com' } );
    my $orphan_l = $odoo->model('mailing.list')->create( { name => "$stamp Orphans" } );
    # item 14 of the seventh try-out: a subscribe run that named its list by id carries no stamp in its parameters
    my $byid_l = $odoo->model('mailing.list')->create( { name => "$stamp ById" } );
    my $byid   = lc("byid.$stamp") . '@example.com';
    tool()->_step( 'by id', 'mailing.subscribe', { list => $byid_l, email => $byid } );

    # --check lists it and changes nothing (items 4, 5, 15)
    my $nrun = scalar( () = Odoo::Ops::Runs->new( dir => $runs_dir )->list );
    my $nmail = catcher_count($stamp);
    ok( $nmail >= 7, "the catcher holds $nmail mails of the stamp" );
    $t = tool();
    is( $t->cleanup( stamp => $stamp, check => 1 ), 0, 'cleanup --check exits 0' ) or diag $buf;
    like( $buf, qr/^cleanup --check: what a cleanup of the stamp '\Q$stamp\E' would do; nothing is changed or recorded$/m, 'it says what it is' );
    like( $buf, qr/^  would delete mailing $draft \(\Q$stamp\E draft only\)$/m, 'a draft it would delete' );
    like( $buf, qr/^  would archive mailing $mid \(/m, 'a sent mailing it would archive' );
    like( $buf, qr/^  would unblacklist \Q$solo\E$/m, 'a blacklist row with no contact' );
    like( $buf, qr/^  would revert \S+-mailing\.subscribe \(mailing\.subscribe\)\n      list \d+ "\Q$lname\E"\n      contacts \d+ \d+ \d+ \d+ \d+\n      tag \d+ "\Q$stamp\E-tag"$/m, 'the revert with the list, five contacts and the stamped tag, by id and name' );
    like( $buf, qr/^  would delete contact \Qorphan.\E\L$stamp\E\@example\.com outright/m, 'what is deleted outright' );
    is( scalar( () = $buf =~ /^  would revert \S+-mailing\.subscribe /mg ), 2 + ( $opsub_list ? 1 : 0 ), 'the run that named its list by id is reverted too, and the operator\'s' );
    unlike( $buf, qr/would keep revert/, 'no run is kept with its owner\'s name: this config is an administrator\'s' );
    unlike( $buf, qr/would delete contact \Q$byid\E/, 'not deleted outright' );
    like( $buf, qr/^  would delete contact \Qorphan.\E\L$stamp\E\@example\.com outright \(no revert of this cleanup undoes it\)$/m, 'and a contact no run touched says so' );
    like( $buf, qr/^  catcher at \S+: would remove $nmail mail\(s\) whose subject or recipient carries '\Q$stamp\E':$/m, 'the catcher\'s mails of the stamp, counted' );
    is( $odoo->model('mailing.mailing')->count( [ [ 'id', '=', $draft ] ] ), 1, 'nothing was deleted' );
    is( scalar( () = Odoo::Ops::Runs->new( dir => $runs_dir )->list ), $nrun, 'and no run was recorded' );
    is( catcher_count($stamp), $nmail, 'and the catcher still holds them' );

    $t = tool();
    is( $t->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' ) or diag $buf;
    like( $buf, qr/^removed:\n(?:  .*\n|    .*\n)*  revert \S+-mailing\.subscribe\n    list \d+ "\Q$lname\E"\n    contacts \d+ \d+ \d+ \d+ \d+\n    tag \d+ "\Q$stamp\E-tag"\n/m, 'removed: names the lists, contacts and tags of the revert' );
    like( $buf, qr/^catcher: removed $nmail$/m, 'and the catcher\'s mails of the stamp' );
    is( catcher_count($stamp), 0, 'none is left in the catcher' );
    if ($opsub_list) {
        like( $buf, qr/this run was applied by \Q$op_login\E; you revert it as an administrator \(/, 'the cleanup says whose run it reverted (the operator\'s)' );
        is( $odoo->model('mailing.list')->count( [ [ 'name', '=', $opsub_list ] ] ), 0, 'the operator\'s stamped list is gone' );
    }
    is( $odoo->model('mailing.mailing')->count( [ [ 'id', '=', $draft ] ] ), 0, 'the draft is deleted' );
    my $kept = $odoo->model('mailing.mailing')->search_read( [ [ 'subject', 'like', $stamp ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], [qw(subject active state)] );
    is( scalar @$kept, 3 + $extra_sent, 'the sent mailings are kept' . ( $extra_sent ? ' (three, and the operator\'s)' : ' (three)' ) );
    ok( !( grep { $_->{active} } @$kept ), 'all archived' );
    is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 5, 'with their traces' );
    is( $odoo->model('mailing.list')->count( [ [ 'name', 'like', $stamp ] ] ), 0, 'the stamped list is gone' );
    is( $odoo->model('mailing.contact')->count( [ [ 'email', 'like', $stamp ] ] ), 0, 'and its contacts' );
    my $b = $odoo->model('mail.blacklist')->search_read( [ [ 'email', 'like', $stamp ] ], ['active'], context => { active_test => JSON::PP::false } );
    ok( !( grep { $_->{active} } @$b ), 'no stamped address stays on the blacklist' );
    like( $buf, qr/stayed:.*the record of what went out/s, 'the report says why the sent mailings stay' );
    like( $buf, qr/^applied \S+-revert: ok, undone \d+, verified \d+, not verified 0 \(undo-create \d+/m, 'a revert prints its counts' );
    my $after = $odoo->model('mailing.mailing')->read( [$mid], [qw(sent total)], context => { active_test => JSON::PP::false } )->[0];
    is( $after->{sent}, 5, 'a sent mailing keeps its sent count after cleanup' );
    {
        my $st = Odoo::Ops::Registry->new->class_for('mailing.status');
        my $row = $st->new( ctx => Odoo::Ops::Context->new( config => $cfg ), params => $st->check_params( { mailing => $mid, archived => 1 } ) )->run->{rows}[0];
        is( $row->{recipients_now}, 0, 'recipients_now: no contact is left on its lists' );
        is( $row->{sent}, 5, 'while sent keeps the record' );
    }
    ok( !( grep { $_->{email} eq $solo && $_->{active} } @{ $odoo->model('mail.blacklist')->search_read( [ [ 'email', '=', $solo ] ], [qw(email active)], context => { active_test => JSON::PP::false } ) } ), 'a stamped blacklist row with no contact is taken off too' );
    like( $buf, qr/unblacklist \Q$solo\E/, 'and the report says so' );
    is( $odoo->model('mailing.list')->count( [ [ 'name', '=', "$stamp Orphans" ] ] ), 0, 'a stamped list no subscribe run made is deleted outright' );
    is( $odoo->model('mailing.contact')->count( [ [ 'email', 'like', "orphan.$stamp" ] ] ), 0, 'and a stamped contact' );
    like( $buf, qr/removed:.*delete contact \Qorphan.\E\L$stamp\E\@example\.com outright.*delete list \d+ \($stamp Orphans\) outright/si, 'the report names what it deleted outright' );
    $t = tool();
    is( $t->cleanup( stamp => $stamp ), 0, 'a second cleanup is quiet' );
}

# --- the test's own hygiene: remove what the tool keeps on purpose ----------------------------------------------------------------------------
END {
    return if !$odoo || !defined $stamp;
    local $?;
    eval {
        my $mm = $odoo->model('mailing.mailing');
        my @ids = @{ $mm->search( [ [ 'subject', 'like', $stamp ] ], context => { active_test => JSON::PP::false } ) };
        if (@ids) {
            my $mails = $odoo->model('mail.mail')->search( [ [ 'mailing_id', 'in', \@ids ] ] );
            $odoo->model('mail.mail')->unlink($mails) if @$mails;
            $mm->unlink( \@ids );
        }
        for my $spec ( [ 'mailing.contact', 'email' ], [ 'mailing.list', 'name' ], [ 'mail.blacklist', 'email' ], [ 'res.partner.category', 'name' ] ) {
            my $ids = $odoo->model( $spec->[0] )->search( [ [ $spec->[1], 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
            $odoo->model( $spec->[0] )->unlink($ids) if @$ids;
        }
        my $tr = $odoo->model('ir.cron.trigger')->search( [ [ 'id', '>', $trig_base // 0 ], [ 'call_at', '>', time_now_odoo() ] ] );
        $odoo->model('ir.cron.trigger')->unlink($tr) if @$tr;
    };
    diag("cleanup: $@") if $@;
    eval {
        ( my $enc = qq(subject:"$stamp") ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
        $http->request( 'DELETE', "$catcher/api/v1/search?query=$enc" );
    };
}
sub time_now_odoo () { my @g = gmtime time; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }

done_testing;
