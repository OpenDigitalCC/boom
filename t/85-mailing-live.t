use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use HTTP::Tiny;

# The mailing pack live, on a disposable Odoo 16 with mass_mailing and a mail
# catcher (Mailpit) behind its outgoing mail server. Under a fresh stamp:
# five contacts are subscribed to a list, a mailing is made from the example
# HTML, refused for want of a test, tested to one address (found in the
# catcher), sent now (five messages in the catcher, five sent traces), an open
# and a click are made through the instance, a contact is opted out and
# another blacklisted and a second mailing shows their cancelled traces, a
# queued mailing is cancelled, a queued mailing whose schedule has passed is
# pushed by mailing.process in the request, and everything the stamp made is
# removed. Gated twice, like t/94: an ops config with allow_writes = 1 and
# ODOO_OOM_LIVE_MAILING=1. ODOO_OOM_MAILCATCHER (default http://127.0.0.1:8025)
# is the catcher's address.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live mailing pack' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $catcher = $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 15 );
plan skip_all => "no mail catcher at $catcher" if !$http->get("$catcher/api/v1/info")->{success};

my $reg = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'mailing-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ($op, %params) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub journal ($res) { open my $fh, '<', $res->to_hash->{journal} or die; return map { JSON::PP::decode_json($_) } <$fh> }
sub failed_lines ($res) { return grep { ( $_->{outcome} // '' ) eq 'failed' } journal($res) }

# unguarded, for the checks: an operation's client refuses reads outside its scope
my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'mass_mailing is not installed' if !@$mods;

my $stamp = 'OOMM' . substr( time, -5 );
my $lname = "$stamp News";
my @who   = qw(ann bob cat dan eve);
my %addr  = map { $_ => lc("$_.$stamp") . '@example.com' } @who;
my $test_to = lc("test.$stamp") . '@example.com';
my $html_file = File::Spec->catfile( 'docs', 'examples', 'mailing', 'newsletter.html' );
my @mailings;
my $trig_base = do { my $t = $odoo->model('ir.cron.trigger')->search( [], order => 'id desc', limit => 1 ); $t->[0] // 0 };

sub catch ($subject, %o) {
    my $q = qq(subject:"$subject") . ( $o{to} ? qq( to:"$o{to}") : '' );
    ( my $enc = $q ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
    my $want = $o{count} // 1;
    my $d;
    for ( 1 .. 20 ) {
        my $r = $http->get("$catcher/api/v1/search?query=$enc");
        $d = $r->{success} ? JSON::PP::decode_json( $r->{content} ) : { messages => [], messages_count => 0 };
        last if $d->{messages_count} >= $want;
        select undef, undef, undef, 0.5;
    }
    return $d->{messages};
}
sub body_of ($msg) { JSON::PP::decode_json( $http->get("$catcher/api/v1/message/$msg->{ID}")->{content} )->{HTML} }
sub status ($id, %o) { run_op( 'mailing.status', mailing => $id, %o ) }
sub counters ($id) { my $r = status($id)->{rows}[0]; return $r }

# --- subscribe five contacts to a new list ------------------------------------------------------
my $recs = [ map { +{ name => ucfirst($_) . " $stamp", email => uc( $addr{$_} ), company => "$stamp Ltd", tags => "$stamp-tag" } } @who ];
my ( $plan, $res ) = go( 'mailing.subscribe', list => $lname, records => $recs );
is_deeply( $plan->buckets->{'contact-create'}, 5, 'five contacts to create' ) or diag explain $plan->buckets;
is( $plan->buckets->{'list-create'}, 1, 'and the list' );
ok( $res->ok, 'applied' ) or diag explain [ failed_lines($res) ];
my $lists = run_op( 'mailing.lists', name => $stamp );
is( $lists->{count}, 1, 'mailing.lists finds the list' );
my $L = $lists->{rows}[0];
is_deeply( [ @$L{qw(contacts subscribed opted_out reachable)} ], [ 5, 5, 0, 5 ], 'five subscribed, none opted out, all reachable' );
my $again = run_op( 'mailing.subscribe', list => $lname, records => $recs );
is_deeply( $again->buckets, { 'already-subscribed' => 5 }, 'the same rows again plan already-subscribed' );
my $cts = run_op( 'mailing.contacts', list => $lname );
is( $cts->{matching}, 5, 'mailing.contacts: five on the list' );
is( ( grep { lc $_->{email} eq $addr{ann} } @{ $cts->{rows} } )[0]{lists}[0]{name}, $lname, 'with the list named on the contact (address matched without regard to case)' );
is_deeply( ( grep { lc $_->{email} eq $addr{ann} } @{ $cts->{rows} } )[0]{tags}, ["$stamp-tag"], 'and the tag made by the plan' );

# --- a mailing from the example HTML ---------------------------------------------------------------
my $subject = "$stamp October news";
( $plan, $res ) = go( 'mailing.create', subject => $subject, lists => $lname, body_file => $html_file );
is_deeply( $plan->buckets, { 'mailing-create' => 1 }, 'a draft is planned' );
ok( $res->ok, 'applied' ) or diag explain [ failed_lines($res) ];
my ($made) = grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res);
my $mid = $made->{id};
push @mailings, $mid;
my $m = $odoo->model('mailing.mailing')->read_one( $mid, [qw(state email_from expected total body_html)] );
is( $m->{state}, 'draft', 'a draft' );
ok( $m->{email_from}, "email_from was left unset and Odoo filled it: $m->{email_from}" );
is( $m->{total}, 5, 'Odoo addresses five contacts' );
is( $m->{expected}, 0, 'expected is 0 on a draft (it counts traces)' );
like( $m->{body_html}, qr{href="/unsubscribe_from_list"}, 'the body carries the unsubscribe anchor' );
my $st = status($mid);
is( $st->{rows}[0]{state}, 'draft', 'mailing.status: draft' );
is( $st->{rows}[0]{recipients}, 5, 'recipients 5' );
is_deeply( run_op( 'mailing.create', subject => $subject, lists => $lname, body_file => $html_file )->buckets, { exists => 1 }, 'planning it again holds exists' );
is_deeply( run_op( 'mailing.create', subject => "$stamp x", lists => $lname, body => '<p>no link</p>' )->buckets, { 'no-unsubscribe-link' => 1 }, 'a body with no unsubscribe link is held' );
is_deeply( run_op( 'mailing.create', subject => "$stamp x", lists => "$stamp Nowhere", body_file => $html_file )->buckets, { 'unknown-list' => 1 }, 'an unknown list is held' );
my $upd = run_op( 'mailing.create', mailing => $mid, reply_to => lc("reply.$stamp") . '@example.com' );
is_deeply( $upd->buckets, { 'mailing-update' => 1 }, 'a draft can be updated' );

# --- send refused before a test --------------------------------------------------------------------
my $e = refused { run_op( 'mailing.send', mailing => $mid, now => 1 ) };
ok( $e && $e->code eq 'untested', 'mailing.send is refused as untested before the test' ) or diag $e;
$res = apply($upd);
ok( $res->ok, 'the update applied' );

# --- the test, found in the catcher ----------------------------------------------------------------------
( $plan, $res ) = go( 'mailing.test', mailing => $mid, to => $test_to );
ok( $res->ok, 'the test applied' ) or diag explain [ failed_lines($res) ];
my $got = catch( $subject, to => $test_to );
is( scalar @$got, 1, 'the test mail is in the catcher, under the mailing\'s own subject' );
is( $got->[0]{To}[0]{Address}, $test_to, 'to the address asked for' );
my $tbody = body_of( $got->[0] );
unlike( $tbody, qr{href="/unsubscribe_from_list"}, 'the anchor is no longer the bare path' );
like( $tbody, qr{/mailing/$mid/confirm_unsubscribe\?}, 'Odoo rewrote it to the unsubscribe page of this mailing' );
is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 0, 'a test makes no trace' );

# --- send now ------------------------------------------------------------------------------------------------
my $sp = run_op( 'mailing.send', mailing => $mid, now => 1 );
is_deeply( $sp->buckets, { send => 1 }, 'after the test the send plans' );
ok( ( grep { /tested by run/ } @{ $sp->to_hash->{notes} } ), 'finding the test run in the registry' );
$res = apply($sp);
ok( $res->ok && $res->verified == 1, 'the send applied and was verified' ) or diag explain [ failed_lines($res) ];
my $c = counters($mid);
is( $c->{state}, 'done', 'done' );
is( $c->{sent}, 5, 'sent is 5' );
is( $c->{expected}, 5, 'expected is 5' );
$st = status( $mid, traces => 1, queue => 1 );
is( scalar @{ $st->{traces} }, 5, 'a trace per recipient' );
is_deeply( [ sort keys %{ { map { $_->{status} => 1 } @{ $st->{traces} } } } ], ['sent'], 'every trace is sent' );
is_deeply( [ sort map { $_->{email} } @{ $st->{traces} } ], [ sort values %addr ], 'to the five addresses' );
is_deeply( $st->{queue}{$mid}{states}, {}, 'no mail left in the queue' );
my %caught;
for my $who (@who) {
    my $r = catch( $subject, to => $addr{$who} );
    $caught{$who} = $r->[0];
}
is( scalar( grep { $_ } values %caught ), 5, 'five messages in the catcher, one per recipient' );
my $all = catch( $subject, count => 6 );
is( scalar @$all, 6, 'six in all: five recipients and the test' );
like( body_of( $caught{ann} ), qr{/mailing/$mid/confirm_unsubscribe\?res_id=\d+&amp;email=ann\.}i, 'each carries its own unsubscribe link' );
$e = refused { run_op( 'mailing.send', mailing => $mid ) };
ok( $e && $e->code eq 'not-draft', 'a sent mailing cannot be sent again' );

# --- an open and a click, through the instance -----------------------------------------------------------------
{
    my $html = body_of( $caught{bob} );
    my ($track) = $html =~ m{src="(https?://[^"]*/mail/track/[^"]+/blank\.gif)"};
    my ($click) = $html =~ m{href="(https?://[^"]*/r/[^"]+)"};
    ok( $track, 'the mail carries a tracking image' );
    ok( $click, 'and a tracked link' );
    my $ua = HTTP::Tiny->new( max_redirect => 0, SSL_options => { SSL_ca_file => $cfg->get('ssl_ca_file') } );
    ( my $base = $cfg->get('url') ) =~ s{/+\z}{};
    my $go = sub ($u) { ( my $path = $u ) =~ s{^https?://[^/]+}{}; return $ua->get( $base . $path =~ s/&amp;/&/gr ) };
    is( $c->{opened}, 0, 'nothing opened yet' );
    my $o = $go->($track);
    is( $o->{status}, 200, 'the tracking image answers' );
    my $k = $go->($click);
    is( $k->{status}, 301, 'the tracked link redirects' );
    $c = counters($mid);
    is( $c->{opened}, 1, 'opened becomes 1' );
    is( $c->{clicked}, 1, 'clicked becomes 1' );
    my ($tr) = grep { $_->{status} eq 'open' } @{ status( $mid, traces => 1 )->{traces} };
    is( $tr->{email}, $addr{bob}, 'on the right recipient\'s trace' );
    ok( $tr->{opened} && $tr->{clicked}, 'with its times' );
}

# --- opt one out, blacklist another; a second mailing shows the cancelled traces ------------------------
( $plan, $res ) = go( 'mailing.subscribe', list => $lname, records => [ { email => $addr{ann} } ], mode => 'unsubscribe' );
is_deeply( $plan->buckets, { unsubscribe => 1 }, 'ann opts out' );
ok( $res->ok, 'applied' );
my $oo = run_op( 'mailing.contacts', list => $lname, opted_out => 1 );
is( $oo->{matching}, 1, 'mailing.contacts shows one opted out' );
is( lc $oo->{rows}[0]{email}, $addr{ann}, 'ann' );
ok( $oo->{rows}[0]{lists}[0]{opt_out} && $oo->{rows}[0]{lists}[0]{since}, 'opted out, since a time' );
$L = run_op( 'mailing.lists', name => $stamp )->{rows}[0];
is_deeply( [ @$L{qw(contacts subscribed opted_out reachable)} ], [ 5, 4, 1, 4 ], 'the list counts follow' );

my ( $bplan, $bres ) = go( 'mailing.blacklist', email => $addr{bob}, reason => 'asked to stop (live test)' );
is_deeply( $bplan->buckets, { add => 1 }, 'bob is blacklisted' );
ok( $bres->ok, 'applied' ) or diag explain [ failed_lines($bres) ];
my $bl = run_op( 'mailing.contacts', list => $lname, blacklisted => 1 );
is( $bl->{matching}, 1, 'mailing.contacts: one blacklisted' );
is( lc $bl->{rows}[0]{email}, $addr{bob}, 'bob' );
is_deeply( run_op( 'mailing.subscribe', list => $lname, records => [ { email => $addr{bob} } ] )->buckets, { blacklisted => 1 }, 'subscribing a blacklisted address is held' );
my $blrow = $odoo->model('mail.blacklist')->search_read( [ [ 'email', '=', $addr{bob} ] ], [ 'id', 'message_ids' ] )->[0];
ok( $blrow && @{ $blrow->{message_ids} }, 'the reason is on the blacklist row\'s thread' );

my $subj2 = "$stamp second";
( $plan, $res ) = go( 'mailing.create', subject => $subj2, lists => $lname, body_file => $html_file );
my $mid2 = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
push @mailings, $mid2;
( undef, $res ) = go( 'mailing.test', mailing => $mid2, to => $test_to );
ok( $res->ok, 'the second mailing tested' );
$sp = run_op( 'mailing.send', mailing => $mid2, now => 1 );
ok( ( grep { /to 3 address\(es\): 5 subscription\(s\), 1 opted out, 1 blacklisted/ } @{ $sp->to_hash->{notes} } ), 'the plan counts who will be mailed: three' ) or diag explain $sp->to_hash->{notes};
$res = apply($sp);
ok( $res->ok, 'sent' );
$c = counters($mid2);
is_deeply( [ @$c{qw(state sent canceled expected)} ], [ 'done', 3, 2, 5 ], 'three sent, two cancelled' );
my %fail = map { $_->{email} => $_->{failure_type} } grep { $_->{status} eq 'cancel' } @{ status( $mid2, traces => 1 )->{traces} };
is_deeply( \%fail, { $addr{ann} => 'mail_optout', $addr{bob} => 'mail_bl' }, 'the opted-out and the blacklisted are cancelled with their reasons' );
is( scalar @{ catch( $subj2, count => 4 ) }, 4, 'four messages: three recipients and the test' );

# --- queued without now: Odoo's own cron worker answers the trigger the queueing made -----------------------------
( $plan, $res ) = go( 'mailing.create', subject => "$stamp by the cron", lists => $lname, body_file => $html_file );
my $mid5 = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
push @mailings, $mid5;
$sp = run_op( 'mailing.send', mailing => $mid5, require_test => 0 );
ok( ( grep { /one-off cron trigger/ } @{ $sp->to_hash->{notes} } ), 'the plan tells how the queue moves' );
$res = apply($sp);
ok( $res->ok, 'queued (the state read straight after may be in_queue, sending or done)' ) or diag explain [ failed_lines($res) ];
{
    my $state = '';
    for ( 1 .. 30 ) {
        $state = counters($mid5)->{state};
        last if $state eq 'done';
        select undef, undef, undef, 1;
    }
    is( $state, 'done', 'the cron worker sent it without anyone pushing the queue' );
    is( counters($mid5)->{sent}, 3, 'to the three who can be mailed' );
    is( scalar @{ catch( "$stamp by the cron", count => 3 ) }, 3, 'three messages, no recipient twice' );
}

# --- a queued mailing is cancelled; one whose schedule has passed is pushed -------------------------------------
my $later = do { my @g = gmtime( time + 5 * 86400 ); sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] };
( $plan, $res ) = go( 'mailing.create', subject => "$stamp queued", lists => $lname, body_file => $html_file, schedule => $later );
my $mid3 = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
push @mailings, $mid3;
( $plan, $res ) = go( 'mailing.send', mailing => $mid3, require_test => 0 );
ok( $res->ok, 'queued without a test (require_test off)' );
select undef, undef, undef, 6;    # a running cron worker would have taken a due mailing by now
$st = status($mid3);
is( $st->{rows}[0]{state}, 'in_queue', 'a mailing scheduled ahead stays in_queue' );
ok( $st->{rows}[0]{queue_due}, 'status explains why: queue_due' );
ok( scalar( grep { $_ eq $later } @{ $st->{queue_due}{mass_mailing}{triggers} // [] } ), 'the one-off trigger at its schedule date is listed' );
( $plan, $res ) = go( 'mailing.cancel', mailing => $mid3 );
ok( $res->ok && $res->verified == 1, 'cancelled and verified' );
is( counters($mid3)->{state}, 'draft', 'back to draft' );
$e = refused { run_op( 'mailing.cancel', mailing => $mid3 ) };
ok( $e && $e->code eq 'not-queued', 'a draft cannot be cancelled' );

( $plan, $res ) = go( 'mailing.create', subject => "$stamp pushed", lists => $lname, body_file => $html_file, schedule => $later );
my $mid4 = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
push @mailings, $mid4;
( undef, $res ) = go( 'mailing.send', mailing => $mid4, require_test => 0 );
ok( $res->ok, 'queued for the future' );
$odoo->model('mailing.mailing')->write( $mid4, { schedule_date => '2026-01-01 00:00:00' } );    # due now, but nothing triggers the cron
select undef, undef, undef, 5;
is( counters($mid4)->{state}, 'in_queue', 'due, but nobody has triggered the cron: still in_queue' );
my $pp = run_op( 'mailing.process', mailing => $mid4 );
ok( ( grep { /takes every queued mailing.*mailing $mid4/ } @{ $pp->to_hash->{notes} } ), 'the plan names the mailing the job will take' );
$res = apply($pp);
ok( $res->ok, 'mailing.process applied' ) or diag explain [ failed_lines($res) ];
$c = counters($mid4);
is( $c->{state}, 'done', 'the cron job ran in the request: done as soon as the call returned' );
is( $c->{sent}, 3, 'three sent' );
is( scalar @{ catch( "$stamp pushed", count => 3 ) }, 3, 'and three messages in the catcher' );

# --- the revert of the blacklist add, then the list is as it should be ---------------------------------------------
{
    my $rev = Odoo::Ops::Runner->revert_plan( ctx(), $bres->to_hash->{journal} );
    my $rres = apply($rev);
    ok( $rres->ok, 'the blacklist add is reverted' );
    ok( !$odoo->model('mail.blacklist')->read_one( $blrow->{id}, ['active'] )->{active}, 'the row is archived' );
    is( run_op( 'mailing.contacts', list => $lname, blacklisted => 1 )->{matching}, 0, 'and the contact reads not blacklisted' );
}

# --- the contact side of the record stays as the plans left it -------------------------------------------------------
{
    my $lm = run_op( 'mailing.lists', name => $stamp )->{rows}[0];
    is( $lm->{mailings}, scalar @mailings, 'the list knows the mailings that use it' );
}

# --- clean up what the stamp made -------------------------------------------------------------------------------------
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
        my $cm = $odoo->model('mailing.contact');
        my $cs = $cm->search( [ [ 'email', 'like', $stamp ] ] );
        $cm->unlink($cs) if @$cs;
        my $ls = $odoo->model('mailing.list')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
        $odoo->model('mailing.list')->unlink($ls) if @$ls;
        my $bs = $odoo->model('mail.blacklist')->search( [ [ 'email', 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
        $odoo->model('mail.blacklist')->unlink($bs) if @$bs;
        my $ts = $odoo->model('res.partner.category')->search( [ [ 'name', 'like', $stamp ] ] );
        $odoo->model('res.partner.category')->unlink($ts) if @$ts;
        my $tr = $odoo->model('ir.cron.trigger')->search( [ [ 'id', '>', $trig_base // 0 ], [ 'call_at', '>', time_now_odoo() ] ] );
        $odoo->model('ir.cron.trigger')->unlink($tr) if @$tr;
    };
    diag("cleanup: $@") if $@;
    # the catcher's copies of this stamp's mail
    eval {
        my $q = qq(subject:"$stamp");
        ( my $enc = $q ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
        $http->request( 'DELETE', "$catcher/api/v1/search?query=$enc" );
    };
}
sub time_now_odoo () { my @g = gmtime time; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }

# what is left under the stamp, after the cleanup has run
done_testing;
