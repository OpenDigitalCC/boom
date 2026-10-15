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
ok( $odoo->uid, "signed in on Odoo $series" );
plan skip_all => 'mass_mailing is not installed' if !@{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] ) };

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
sub mailing ($id) { $odoo->model('mailing.mailing')->read_one( $id, [qw(state sent expected opened total active reply_to)] ) }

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
like( $buf, qr/subject: \Q$subject\E/, 'the subject' );
like( $buf, qr/Autumn news/, 'the text part' );
like( $buf, qr{unsubscribe link: \S+/mailing/$mid/confirm_unsubscribe\?\S*token=<signed>}, 'the unsubscribe link Odoo rewrote, token elided' );
is( scalar @{ catch( $subject, to => $test_to ) }, 1, 'one test mail in the catcher' );

# without the catcher in the config: the preview, and it says so
{
    my $nocfg = Odoo::Ops::Config->new( %$base_cfg, approval => 'self', actor => 'live-test' );
    open my $fh, '>', \my $b;
    my $p = Odoo::Tools::Mailshot->new( config => $nocfg, conf => $conf_path, out => $fh );
    is( $p->test( mailing => $mid, to => $test_to ), 0, 'test with no catcher in the config' );
    is( $p->result->{mail}{source}, 'preview', 'falls back to mailing.preview' );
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
    is( $? >> 8, 2, 'an unknown mailing is exit 2' );
    like( $err, qr/oom-mailshot: usage: .*no mailing 99999999\nfix: /, 'printed as kind: message and a fix line' ) or diag $err;
}

# --- cleanup -----------------------------------------------------------------------------------------------------------------------------
{
    # a stamped draft, a stamped blacklist row
    my $td = tool();
    $td->prepare( list => $lname, subject => "$stamp draft only", body => $html_file );
    my $draft = $td->result->{ids}{mailing};
    # a repeat of a sent mailing's subject: the plan and prepare say so, and the audience of the list leads to a mailing
    my $tr = tool();
    is( $tr->prepare( list => $lname, subject => $subject, body => $html_file ), 0, 'a prepare after a send makes a new draft' ) or diag $buf;
    like( $buf, qr/sent before: mailing $mid \(done, \d{4}-\d\d-\d\d \d\d:\d\d\) has this subject and these lists; this plan makes a new draft/, 'and says that mailing $mid was sent' );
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

    $t = tool();
    is( $t->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' ) or diag $buf;
    is( $odoo->model('mailing.mailing')->count( [ [ 'id', '=', $draft ] ] ), 0, 'the draft is deleted' );
    my $kept = $odoo->model('mailing.mailing')->search_read( [ [ 'subject', 'like', $stamp ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], [qw(subject active state)] );
    is( scalar @$kept, 3, 'the three sent mailings are kept' );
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
