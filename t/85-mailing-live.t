use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Basename ();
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
# pushed by mailing.process in the request; mailing.preview renders the mail
# for one recipient before and after the send and is compared with the mail
# the catcher holds; email= opts a contact out; a click path is built from
# the status and preview reads alone; a stamped draft is deleted (and the
# revert recreates it with a new id), a sent mailing is held as sent-kept and
# archived and restored; and everything the stamp made is removed. Gated twice, like t/94: an ops config with allow_writes = 1 and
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
my $S16 = $series == 16;
# the subscription model: 16 mailing.contact.subscription, 18 mailing.subscription
my $submodel = $S16 ? 'mailing.contact.subscription' : 'mailing.subscription';
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'mass_mailing is not installed' if !@$mods;
ok( $odoo->uid, "signed in on Odoo $series" );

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

# --- an id with no row is a refusal, not a usage error (third try-out item 2) ------------------------------------------
{
    my $max = $odoo->model('mailing.mailing')->search( [ [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], order => 'id desc', limit => 1 )->[0] // 0;
    my $nowhere = $max + 100000;
    for my $op (qw(mailing.status mailing.preview)) {
        my $e = refused { run_op( $op, mailing => $nowhere ) };
        ok( $e && $e->kind eq 'refused' && $e->code eq 'unknown-mailing' && $e->fix =~ /mailing\.status/, "$op: no mailing $nowhere is refused, unknown-mailing, with a fix" ) or diag $e;
    }
    my $e = refused { run_op( 'mailing.contacts', list => $nowhere ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'unknown-list', 'mailing.contacts: no list ' . $nowhere . ' is unknown-list' ) or diag $e;
}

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

# --- the test-before-send rule is the mailshot tool's, so the send plans untested --------------------------------------
my $e = refused { run_op( 'mailing.send', mailing => $mid, now => 1 ) };
ok( !$e, 'mailing.send plans with no test run: the rule left the pack' ) or diag $e;
{
    my $untested = run_op( 'mailing.send', mailing => $mid, now => 1 );
    ok( ( grep { /^no applied mailing\.test of mailing $mid since it was last written is in this registry \(oom-mailshot send refuses to send untested; this primitive does not\)\z/ } @{ $untested->to_hash->{notes} } ),
        'the untested send carries the note that no applied test is in the registry' ) or diag explain $untested->to_hash->{notes};
    is_deeply( $untested->buckets, { send => 1 }, '... a note, not a hold' );
}
$res = apply($upd);
ok( $res->ok, 'the update applied' );
my $runs_reg = Odoo::Ops::Runs->new( dir => $runs );
ok( !$runs_reg->find( op => 'mailing.test', param => { mailing => $mid }, state => 'applied', ok => 1 ), 'Runs->find: no test run of this mailing yet' );

# --- the preview of a draft, rendered by Odoo for one recipient, sends nothing -------------------------------------
# Odoo 18 has no public renderer: the preview says so (rendered_by none) and gives what a read knows
my $pre = run_op( 'mailing.preview', mailing => $mid, email => $addr{eve} );
if ($S16) {
    is( $pre->{rendered_by}, 'odoo', 'preview: rendered by Odoo (the composer\'s public get_mail_values)' );
    is( $pre->{recipient}{email}, $addr{eve}, 'for the contact asked for' );
    is( $pre->{subject}, $subject, 'the subject' );
    like( $pre->{from}, qr/\@/, 'a sender' );
    like( $pre->{html}, qr{<h1>Autumn news</h1>}, 'the body in HTML' );
    unlike( $pre->{html}, qr{/unsubscribe_from_list"}, 'the unsubscribe anchor is rewritten' );
    like( $pre->{unsubscribe_url}, qr{/mailing/$mid/confirm_unsubscribe\?res_id=\d+&email=eve\.}i, 'the unsubscribe URL names the mailing, the contact and the address' );
    like( $pre->{text}, qr/Autumn news/, 'a text part' );
    like( $pre->{text}, qr{/unsubscribe_from_list}, 'which keeps the raw unsubscribe URL, as the sent mail does' );
    is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 0, 'a preview makes no trace' );
    is( $odoo->model('link.tracker')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 0, 'and no tracked link' );
    my $def = run_op( 'mailing.preview', mailing => $mid );
    ok( $def->{recipient}{email}, 'the default recipient is a reachable subscription' );
}
else {
    is( $pre->{rendered_by}, 'none', 'preview on 18: nothing is rendered' );
    is( $pre->{recipient}{email}, $addr{eve}, 'for the contact asked for' );
    ok( !exists $pre->{subject} && !exists $pre->{html} && !exists $pre->{from}, '... and there is no subject, from or html' );
    like( $pre->{text}, qr/Autumn news/, '... but a text part, derived from the stored body' );
    ok( ( grep { $_->{verdict} eq 'unsubscribe-placeholder' } @{ $pre->{text_links} } ), '... whose unsubscribe link is the placeholder' );
    like( join( ' ', @{ $pre->{placeholders} } ), qr/no public method that renders a mass mail.*mailing\.test/s, 'the placeholders say why and name mailing.test' );
    is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 0, 'a preview makes no trace' );
    my $def = run_op( 'mailing.preview', mailing => $mid );
    ok( $def->{recipient}{email}, 'the default recipient is a reachable subscription' );
}

# --- the test, found in the catcher ----------------------------------------------------------------------
{
    my $own = run_op( 'mailing.test', mailing => $mid );
    ok( ( grep { /^to \S+: the connected user's own mailbox, a real one on a real instance; pass to= for a test address\z/ } @{ $own->to_hash->{notes} } ),
        'a test without to= notes that the address is the connected user\'s own mailbox' ) or diag explain $own->to_hash->{notes};
    ok( !( grep { /own mailbox/ } @{ run_op( 'mailing.test', mailing => $mid, to => $test_to )->to_hash->{notes} } ), '... and with to= there is no such note' );
}
( $plan, $res ) = go( 'mailing.test', mailing => $mid, to => $test_to );
ok( $res->ok, 'the test applied' ) or diag explain [ failed_lines($res) ];
my $got = catch( $subject, to => $test_to );
is( scalar @$got, 1, 'the test mail is in the catcher, under the mailing\'s own subject' );
is( $got->[0]{To}[0]{Address}, $test_to, 'to the address asked for' );
my $tbody = body_of( $got->[0] );
if ($S16) {
    unlike( $tbody, qr{href="/unsubscribe_from_list"}, 'the anchor is no longer the bare path' );
    like( $tbody, qr{/mailing/$mid/confirm_unsubscribe\?}, 'Odoo rewrote it to the unsubscribe page of this mailing' );
}
else {
    # Odoo 18 sends a test mail with mailing_test_mail in the context: the generic link stays (mail.mail._prepare_outgoing_list)
    like( $tbody, qr{href="https?://[^"]*/unsubscribe_from_list"}, 'on 18 the test mail keeps the generic unsubscribe link (no recipient to sign it for)' );
    unlike( $tbody, qr{confirm_unsubscribe}, '... and carries no per-recipient link' );
}
is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 0, 'a test makes no trace' );

# --- send now ------------------------------------------------------------------------------------------------
my $sp = run_op( 'mailing.send', mailing => $mid, now => 1 );
is_deeply( $sp->buckets, { send => 1 }, 'after the test the send plans' );
ok( !( grep { /no applied mailing\.test/ } @{ $sp->to_hash->{notes} } ), '... and without the untested note: an applied test of this mailing is in the registry' ) or diag explain $sp->to_hash->{notes};
my $test_run = $runs_reg->find( op => 'mailing.test', param => { mailing => $mid }, state => 'applied', ok => 1,
    since => $odoo->model('mailing.mailing')->read_one( $mid, ['create_date'] )->{create_date} );
ok( $test_run, 'Runs->find: the applied test run of this mailing, found in the registry' );
$res = apply($sp);
ok( $res->ok && $res->verified == 1, 'the send applied and was verified' ) or diag explain [ failed_lines($res) ];
my $c = counters($mid);
is( $c->{state}, 'done', 'done' );
is( $c->{sent}, 5, 'sent is 5' );
is( $c->{expected}, 5, 'expected is 5' );
$st = status( $mid, traces => 1, queue => 1 );
my @tr = @{ $st->{rows}[0]{traces} };
is( scalar @tr, 5, 'a trace per recipient, inside the mailing\'s row' );
is_deeply( [ sort keys %{ { map { $_->{status} => 1 } @tr } } ], ['sent'], 'every trace is sent' );
is_deeply( [ sort map { $_->{email} } @tr ], [ sort values %addr ], 'to the five addresses' );
ok( !( grep { !$_->{id} || !$_->{contact_id} } @tr ), 'each trace carries its id and the contact it is of' );
my %cid = map { $_->{id} => lc $_->{email} } @{ $odoo->model('mailing.contact')->search_read( [ [ 'email', 'like', $stamp ] ], ['email'] ) };
is_deeply( { map { $_->{email} => $cid{ $_->{contact_id} } } @tr }, { map { $_ => $_ } values %addr }, 'and contact_id is the contact with that address' );
is_deeply( $st->{rows}[0]{queue}, [], 'no mail left in the queue' );
my %caught;
for my $who (@who) {
    my $r = catch( $subject, to => $addr{$who} );
    $caught{$who} = $r->[0];
}
is( scalar( grep { $_ } values %caught ), 5, 'five messages in the catcher, one per recipient' );
my $all = catch( $subject, count => 6 );
is( scalar @$all, 6, 'six in all: five recipients and the test' );
like( body_of( $caught{ann} ), $S16 ? qr{/mailing/$mid/confirm_unsubscribe\?res_id=\d+&amp;email=ann\.}i : qr{/mailing/$mid/confirm_unsubscribe\?document_id=\d+&(?:amp;)?email=ann\.[^"]*hash_token=}i, 'each carries its own unsubscribe link' );
$e = refused { run_op( 'mailing.send', mailing => $mid ) };
ok( $e && $e->code eq 'not-draft', 'a sent mailing cannot be sent again' );

# --- the preview after the send, against the mail the catcher holds -----------------------------------------------
# (Odoo 18 renders no preview: its report gives the tracking and the tracked links, asserted after the block)
if ($S16) {
    my $after = run_op( 'mailing.preview', mailing => $mid, email => $addr{bob} );
    my $msg = $caught{bob};
    is( $after->{subject}, $msg->{Subject}, 'preview: the subject is the caught mail\'s' );
    # the sender: the preview's sent_from is what the caught mail's From header reads (Odoo's rewrite, worked out from the
    # outgoing servers' from_filter and mail.default.from / mail.catchall.domain; item 9 of the third try-out)
    {
        my $f = $msg->{From};
        my ( $name, $addr ) = $after->{sent_from} =~ /\A"?(.*?)"?\s*<([^>]+)>\z/ ? ( $1, $2 ) : ( '', $after->{sent_from} );
        is( lc $f->{Address}, lc $addr, "sent_from predicts the caught From address: $after->{sent_from} (from was $after->{from})" ) or diag explain $f;
        is( $f->{Name}, $name, 'and the name Odoo keeps' ) if length $name;
        isnt( lc( ( $after->{from} =~ /<([^>]+)>/ ? $1 : $after->{from} ) ), lc $f->{Address}, 'on demo16 this is a rewrite: the author is not the sender' ) if $after->{from} ne $after->{sent_from};
        like( $after->{from_note}, qr/\S/, "from_note: $after->{from_note}" );
        my $tm = $got->[0]{From};
        is( lc $tm->{Address}, lc $f->{Address}, 'the test mail left from the same address' );
    }
    my $nohtml = run_op( 'mailing.preview', mailing => $mid, email => $addr{bob}, html => 0 );
    ok( !exists $nohtml->{html} && length $nohtml->{text} && $nohtml->{unsubscribe_url} && ref $nohtml->{tracked_links} eq 'ARRAY', 'html=0: no html string, the rest stays' );
    my $inner = run_op( 'mailing.preview', mailing => $mid, email => $addr{bob}, html => 'inner' );
    like( $inner->{html}, qr{<h1>Autumn news</h1>}, 'html=inner: the mailing body' );
    unlike( $inner->{html}, qr{/unsubscribe_from_list"}, '... with the unsubscribe anchor rewritten' );
    ok( length $inner->{html} < length $after->{html}, '... and shorter than the full rendering: no layout wrapper' );
    my $sent = body_of($msg);
    ( my $norm = $sent ) =~ s{<img src="[^"]*/mail/track/[^"]+/blank\.gif"\s*/>}{}g;
    $norm =~ s{href="https?://[^"]*/mailing/$mid/confirm_unsubscribe[^"]*"}{href="UNSUB"}g;
    $norm =~ s{href="https?://[^"]*/r/[^"/]+/m/\d+"}{href="LINK"}g;
    ( my $mine = $after->{html} ) =~ s{href="https?://[^"]*/mailing/$mid/confirm_unsubscribe[^"]*"}{href="UNSUB"}g;
    $mine =~ s{href="https://example\.com/autumn"}{href="LINK"}g;
    # attribute order carries no meaning and Odoo's two renderings differ in it (the xmlns attributes of <html> came out
    # in another order on 17 November): each start tag's attributes are sorted before the comparison
    for ( $norm, $mine ) {
        s{<([A-Za-z][\w:-]*)((?:\s+[^\s=/>]+="[^"]*")+)(\s*/?)>}{ my ( $t, $a, $e ) = ( $1, $2, $3 ); '<' . $t . join( '', map { " $_" } sort $a =~ /([^\s=\/>]+="[^"]*")/g ) . $e . '>' }ge;
    }
    s/\s+//g for $norm, $mine;
    is( $mine, $norm, 'the previewed HTML is the sent HTML but for the unsubscribe token, the tracked links and the tracking image' );
    my ($sent_unsub) = $sent =~ m{href="(https?://[^"]*/mailing/$mid/confirm_unsubscribe[^"]*)"};
    ( my $pre_unsub = $after->{unsubscribe_url} ) =~ s{&token=.*}{};
    ok( index( $sent_unsub =~ s/&amp;/&/gr, $pre_unsub ) == 0, 'and the unsubscribe URL is the sent one up to the token' ) or diag "$sent_unsub vs $pre_unsub";
    ok( $after->{tracking}{trace_id}, 'after a send, tracking names the recipient\'s trace' );
    ok( !$after->{tracking}{mail_id}, 'the delivered mass mail is deleted, so there is no mail id' );
    is( scalar @{ $after->{tracked_links} }, 1, 'the one tracked link Odoo made' );
    like( $after->{tracked_links}[0]{short_url}, qr{/r/[^/]+\z}, 'with its short URL' );
}
else {
    my $after = run_op( 'mailing.preview', mailing => $mid, email => $addr{bob} );
    is( $after->{rendered_by}, 'none', 'preview on 18 after the send: still nothing rendered' );
    ok( $after->{tracking}{trace_id}, 'after a send, tracking names the recipient\'s trace' );
    is( scalar @{ $after->{tracked_links} }, 1, 'the one tracked link Odoo made' );
    like( $after->{tracked_links}[0]{short_url}, qr{/r/[^/]+\z}, 'with its short URL' );
}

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
    # the click path is built from the tool's own reads: the preview's short_url and the status read's trace id
    my $links = run_op( 'mailing.preview', mailing => $mid, email => $addr{bob} )->{tracked_links};
    my $bob_trace = ( grep { lc $_->{email} eq $addr{bob} } @{ status( $mid, traces => 1 )->{rows}[0]{traces} } )[0]{id};
    my $built = $links->[0]{short_url} . "/m/$bob_trace";
    ( my $in_mail = $click ) =~ s{^https?://[^/]+}{};
    ( my $mine = $built ) =~ s{^https?://[^/]+}{};
    is( $mine, $in_mail, 'the click path built from preview and status is the link in the caught mail' );
    my $k = $go->($built);
    is( $k->{status}, 301, 'the tracked link redirects' );
    $c = counters($mid);
    is( $c->{opened}, 1, 'opened becomes 1' );
    is( $c->{clicked}, 1, 'clicked becomes 1' );
    is( run_op( 'mailing.preview', mailing => $mid, email => $addr{bob} )->{tracked_links}[0]{clicks}, 1, 'the preview\'s tracked link counts the click' );
    my ($tr) = grep { $_->{status} eq 'open' } @{ status( $mid, traces => 1 )->{rows}[0]{traces} };
    is( $tr->{email}, $addr{bob}, 'on the right recipient\'s trace' );
    ok( $tr->{opened} && $tr->{clicked}, 'with its times' );
}

# --- names= beside email=: the contacts are named as given, not by the local part -------------------------
{
    my @em = map { lc("$_.$stamp") . '@example.com' } qw(dee eli);
    my ( $np, $nr ) = go( 'mailing.subscribe', list => $lname, email => join( ',', @em ), names => "Dee $stamp, Eli $stamp" );
    is_deeply( $np->buckets, { 'contact-create' => 2 }, 'two new addresses' );
    ok( $nr->ok, 'applied' ) or diag explain [ failed_lines($nr) ];
    my %nm = map { lc $_->{email} => $_->{name} } @{ $odoo->model('mailing.contact')->search_read( [ [ 'email', 'in', \@em ] ], [ 'email', 'name' ] ) };
    is_deeply( [ @nm{@em} ], [ "Dee $stamp", "Eli $stamp" ], 'Odoo holds the names as given, in the order of email=' );
    my $bad = refused { run_op( 'mailing.subscribe', list => $lname, email => join( ',', @em ), names => "Dee $stamp" ) };
    ok( $bad && $bad->kind eq 'usage', 'a count that differs is usage' );
    # the two are not wanted on the list for the counts that follow
    my ( undef, $rm ) = go( 'mailing.subscribe', list => $lname, email => join( ',', @em ), mode => 'remove' );
    ok( $rm->ok, 'and removed again, so the counts below stand' );
}

# --- opt one out, blacklist another; a second mailing shows the cancelled traces ------------------------
( $plan, $res ) = go( 'mailing.subscribe', list => $lname, email => uc( $addr{ann} ), mode => 'unsubscribe' );
is_deeply( $plan->buckets, { unsubscribe => 1 }, 'ann opts out by email= alone' );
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
# item 13 of the seventh try-out: the row Odoo made is under created, where the guide says ids are
is_deeply( $bres->to_hash->{created}, { 'mail.blacklist' => [ $blrow->{id} ] }, 'the blacklist row is under created' );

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
my %fail = map { $_->{email} => $_->{failure_type} } grep { $_->{status} eq 'cancel' } @{ status( $mid2, traces => 1 )->{rows}[0]{traces} };
is_deeply( \%fail, { $addr{ann} => 'mail_optout', $addr{bob} => 'mail_bl' }, 'the opted-out and the blacklisted are cancelled with their reasons' );
is( scalar @{ catch( $subj2, count => 4 ) }, 4, 'four messages: three recipients and the test' );

# --- queued without now: Odoo's own cron worker answers the trigger the queueing made -----------------------------
( $plan, $res ) = go( 'mailing.create', subject => "$stamp by the cron", lists => $lname, body_file => $html_file );
my $mid5 = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
push @mailings, $mid5;
$sp = run_op( 'mailing.send', mailing => $mid5, );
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
( $plan, $res ) = go( 'mailing.send', mailing => $mid3, );
ok( $res->ok, 'queued (no test needed: that rule is the mailshot tool\'s)' );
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
( undef, $res ) = go( 'mailing.send', mailing => $mid4, );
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

# --- delete a draft, keep a sent mailing, archive and restore ---------------------------------------------------------
{
    ( $plan, $res ) = go( 'mailing.create', subject => "$stamp doomed", lists => $lname, body_file => $html_file );
    my $doomed = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
    my $dp = run_op( 'mailing.delete', mailing => $doomed );
    is_deeply( $dp->buckets, { delete => 1 }, 'a stamped draft is planned for deletion' );
    my $dres = apply($dp);
    ok( $dres->ok && $dres->verified == 1, 'deleted, absence read back' ) or diag explain [ failed_lines($dres) ];
    is( $odoo->model('mailing.mailing')->count( [ [ 'id', '=', $doomed ] ] ), 0, 'the draft is gone from Odoo' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx(), $dres->to_hash->{journal} );
    my $rres = apply($rev);
    ok( $rres->ok, 'the revert recreates it' ) or diag explain [ failed_lines($rres) ];
    my $again = $odoo->model('mailing.mailing')->search_read( [ [ 'subject', '=', "$stamp doomed" ] ], [ 'state', 'contact_list_ids', 'body_html' ] );
    is( scalar @$again, 1, 'one mailing with that subject again' );
    ok( $again->[0]{id} != $doomed, 'with a new id' );
    push @mailings, $again->[0]{id};
    is( $again->[0]{state}, 'draft', 'a draft' );
    like( $again->[0]{body_html}, qr{/unsubscribe_from_list}, 'with the body' );

    my $hold = run_op( 'mailing.delete', mailing => $mid );
    is_deeply( $hold->buckets, { 'sent-kept' => 1 }, 'a sent mailing is held: sent-kept' );
    my ($h) = grep { $_->{bucket} eq 'sent-kept' } @{ $hold->changes };
    like( $h->{reason}, qr/archive it with mailing\.archive/, 'the hold says what to do' );
    like( $h->{reason}, qr/\Q$addr{bob}\E \(trace \d+, contact \d+, /i, 'and names a trace and its contact' );

    my $ap = run_op( 'mailing.archive', mailing => $mid );
    is_deeply( $ap->buckets, { archive => 1 }, 'archive is planned' );
    $res = apply($ap);
    ok( $res->ok && $res->verified == 1, 'archived and read back' );
    my $arch = $odoo->model('mailing.mailing')->search_read( [ [ 'id', '=', $mid ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], ['active'] )->[0];
    ok( $arch && !$arch->{active}, 'active is false in Odoo' );
    is( scalar( grep { $_->{id} == $mid } @{ run_op( 'mailing.status' )->{rows} } ), 0, 'out of the default status list' );
    my $incl = run_op( 'mailing.status', archived => 1, mailing => $mid );
    ok( !$incl->{rows}[0]{active} && $incl->{rows}[0]{sent} == 5, 'archived=1 reads it, counters intact' );
    is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ), 5, 'its traces are kept' );
    $e = refused { run_op( 'mailing.status', mailing => $mid ) };
    like( $e && $e->message, qr/archived; pass archived=1/, 'status names it as archived' );
    ok( $e && $e->kind eq 'refused' && $e->code eq 'archived' && $e->fix =~ /archived=1/, 'a refusal, code archived, with the fix (third try-out item 16)' );
    $res = apply( run_op( 'mailing.archive', mailing => $mid, active => 1 ) );
    ok( $res->ok, 'restored' );
    is( status($mid)->{rows}[0]{active} ? 1 : 0, 1, 'active again' );
}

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

# --- series fact: Odoo 16 lets a sent mailing be unlinked, and its traces go with it (why mailing.delete holds it) ----------
{
    my $n = $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid4 ] ] );
    is( $n, 5, 'the pushed mailing has its five traces (three sent, two cancelled)' );
    my $ok = eval { $odoo->model('mailing.mailing')->unlink( [$mid4] ); 1 };
    ok( $ok, 'Odoo 16 unlinks a done mailing' ) or diag $@;
    is( $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid4 ] ] ), 0, 'and its traces are deleted with it (ondelete cascade)' );
}

# --- third pass: write_date, the blacklist read, deleting contacts and lists (series 16, demo16) -------------------------
{
    # status rows carry Odoo's own write_date and create_date
    my $row = status($mid)->{rows}[0];
    my $raw = $odoo->model('mailing.mailing')->read_one( $mid, [qw(write_date create_date)] );
    is( $row->{write_date}, $raw->{write_date}, 'mailing.status write_date is Odoo\'s write_date' );
    is( $row->{create_date}, $raw->{create_date}, 'and create_date' );
    like( $row->{write_date}, qr/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\z/, 'in Odoo\'s UTC form' );

    # the blacklist read: a row with no contact is found, and the reason is a note on the row's thread
    my $solo = lc("solo.$stamp") . '@example.com';
    my ( $sp, $sres ) = go( 'mailing.blacklist', email => $solo, reason => 'no contact has this (live)' );
    ok( $sres->ok, 'an address with no contact is blacklisted' );
    my $bk = run_op( 'mailing.blacklisted', contains => $stamp );
    my ($srow) = grep { $_->{email} eq $solo } @{ $bk->{rows} };
    ok( $srow && $srow->{active}, 'mailing.blacklisted finds it' );
    is_deeply( $srow->{contacts}, [], 'with no contact' );
    is( $srow->{reason}, 'no contact has this (live)', 'and its reason' );
    like( $srow->{created}, qr/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\z/, 'created is Odoo\'s create_date' );
    my $msgs = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'mail.blacklist' ], [ 'res_id', '=', $srow->{id} ] ], [qw(body message_type subtype_id)] );
    is( scalar @$msgs, 2, 'the row\'s thread holds two messages: Odoo\'s own "created" notification and the reason' );
    my ($note) = grep { $_->{message_type} eq 'comment' } @$msgs;
    like( $note->{body}, qr/Blacklisting Reason: no contact has this \(live\)/, 'the reason lives as a comment on the row\'s thread (a mail.message, the only place it is kept)' );
    ok( ( grep { $_->{message_type} eq 'notification' && $_->{body} =~ /Mail Blacklist created/ } @$msgs ), 'beside the creation notification, which the read ignores' );
    ok( !( grep { $_->{email} eq lc $addr{bob} } @{ $bk->{rows} } ), 'bob (removed earlier) is not in the default read' );
    my $arch = run_op( 'mailing.blacklisted', contains => $stamp, archived => 1 );
    my ($brow) = grep { $_->{email} eq lc $addr{bob} } @{ $arch->{rows} };
    ok( $brow && !$brow->{active}, 'archived=1 reads the removed row, inactive' );
    is( $brow->{reason}, 'asked to stop (live test)', 'with the reason it was added with' );
    is( scalar @{ $brow->{contacts} }, 1, 'and the contact with that address' );
    like( $brow->{contacts}[0]{name}, qr/^Bob\b/, 'by name' );
    is_deeply( [ map { $_->{email} } @{ run_op( 'mailing.blacklisted', email => uc $solo )->{rows} } ], [$solo], 'email matches on the normalised address' );
    $res = apply( run_op( 'mailing.blacklist', email => $solo, mode => 'remove', reason => 'done (live)' ) );
    ok( $res->ok, 'taken off again' );
    is_deeply( $res->to_hash->{written}, { 'mail.blacklist' => [ $srow->{id} ] }, 'the removal names the row it archived under written' );
    {
        my $back = apply( run_op( 'mailing.blacklist', email => $solo ) );
        is_deeply( $back->to_hash->{written}, { 'mail.blacklist' => [ $srow->{id} ] }, 'an archived row made active again is under written, not created' );
        is_deeply( $back->to_hash->{created}, {}, 'and nothing is created' );
        apply( run_op( 'mailing.blacklist', email => $solo, mode => 'remove' ) );
    }
    is( scalar( grep { $_->{email} eq $solo } @{ run_op( 'mailing.blacklisted', contains => $stamp )->{rows} } ), 0, 'out of the default read' );
    is( ( grep { $_->{email} eq $solo } @{ run_op( 'mailing.blacklisted', contains => $stamp, archived => 1 )->{rows} } )[0]{reason}, 'done (live)', 'and its last reason is the removal\'s' );

    # contacts: one that traces point at (dan), then one on two lists, opted out of one
    my $dan = $odoo->model('mailing.contact')->search_read( [ [ 'email', '=ilike', $addr{dan} ] ], ['id'] )->[0]{id};
    my $tq = [ [ 'res_id', '=', $dan ], [ 'model', '=', 'mailing.contact' ] ];
    my $dtraces = $odoo->model('mailing.trace')->count($tq);
    cmp_ok( $dtraces, '>', 0, "dan has $dtraces trace(s) pointing at his contact" );
    my $dp = run_op( 'mailing.delete', contact => $dan );
    is_deeply( $dp->buckets, { delete => 1 }, 'a contact with traces is planned for deletion' );
    ok( ( grep { $_->{effect} =~ /traces? of mailing \d+ keeps? its id and email; the contact is gone/ } @{ $dp->effects->{'mailing.contact'} } ), 'the effects say what the traces keep and lose' );
    my $subs_before = $odoo->model($submodel)->count( [ [ 'contact_id', '=', $dan ] ] );
    is( $subs_before, 1, 'dan has one subscription' );
    $res = apply($dp);
    ok( $res->ok && $res->verified == 1, 'deleted, absence read back' ) or diag explain [ failed_lines($res) ];
    is( $odoo->model($submodel)->count( [ [ 'contact_id', '=', $dan ] ] ), 0, 'his subscription went with him (cascade)' );
    is( $odoo->model('mailing.list')->count( [ [ 'name', '=', $lname ] ] ), 1, 'the list stays' );
    is( $odoo->model('mailing.trace')->count($tq), $dtraces, 'the traces stay, still pointing at the id the contact had' );
    ok( !( grep { lc( $_->{email} // '' ) ne lc $addr{dan} } @{ $odoo->model('mailing.trace')->search_read( $tq, ['email'] ) } ), 'and keep his email' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} );
    my $rres = apply($rev);
    ok( $rres->ok, 'the revert recreates him' ) or diag explain [ failed_lines($rres) ];
    my $back = $odoo->model('mailing.contact')->search_read( [ [ 'email', '=ilike', $addr{dan} ] ], [qw(name list_ids)] )->[0];
    ok( $back && $back->{id} != $dan, 'with a new id' );
    is( scalar @{ $back->{list_ids} }, 1, 'and his membership back' );
    is( $odoo->model('mailing.trace')->count($tq), $dtraces, 'the traces still point at the old id: a revert does not re-attach them' );

    # two lists, one opted out; a draft names the first
    my ( $la, $lb ) = ( "$stamp DelA", "$stamp DelB" );
    my ( $xa, $xb ) = map { lc("$_.$stamp") . '@example.com' } qw(xa xb);
    ( undef, $res ) = go( 'mailing.subscribe', list => $la, records => [ { name => "Xa $stamp", email => $xa }, { name => "Xb $stamp", email => $xb } ] );
    ok( $res->ok, 'two contacts on a first list' );
    ( undef, $res ) = go( 'mailing.subscribe', list => $lb, records => [ { email => $xa } ] );
    ok( $res->ok, 'one of them on a second' );
    ( undef, $res ) = go( 'mailing.subscribe', list => $lb, email => $xa, mode => 'unsubscribe' );
    ok( $res->ok, 'and opted out of it' );
    ( undef, $res ) = go( 'mailing.create', subject => "$stamp Del draft", lists => $la, body_file => $html_file );
    my $ddraft = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($res) )[0]{id};
    push @mailings, $ddraft;
    my $xid = $odoo->model('mailing.contact')->search_read( [ [ 'email', '=', $xa ] ], ['id'] )->[0]{id};
    is( $odoo->model($submodel)->count( [ [ 'contact_id', '=', $xid ] ] ), 2, 'xa has two subscriptions' );

    my $xp = run_op( 'mailing.delete', email => uc $xa );
    is_deeply( $xp->buckets, { delete => 1 }, 'by address, matched on the normalised address' );
    $res = apply($xp);
    ok( $res->ok, 'deleted' );
    is( $odoo->model($submodel)->count( [ [ 'contact_id', '=', $xid ] ] ), 0, 'both subscriptions cascaded' );
    is( $odoo->model('mailing.list')->count( [ [ 'name', 'in', [ $la, $lb ] ] ] ), 2, 'the lists stay' );
    is( $odoo->model('mailing.contact')->count( [ [ 'email', '=', $xb ] ] ), 1, 'the other contact stays' );
    $rres = apply( Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ) );
    ok( $rres->ok, 'the revert recreates xa' ) or diag explain [ failed_lines($rres) ];
    my $xnew = $odoo->model('mailing.contact')->search_read( [ [ 'email', '=', $xa ] ], ['id'] )->[0]{id};
    ok( $xnew && $xnew != $xid, 'with a new id' );
    my %mem = map { ( ( $_->{list_id}[1] =~ s/ \(\d+\)\z//r ) => $_->{opt_out} ? 1 : 0 ) }
        @{ $odoo->model($submodel)->search_read( [ [ 'contact_id', '=', $xnew ] ], [qw(list_id opt_out)] ) };
    is_deeply( \%mem, { $la => 0, $lb => 1 }, 'the revert restored the memberships, opted out where it was' ) or diag explain \%mem;

    # lists: held while a mailing names one; forced, the mailing loses it; a revert recreates it with its subscriptions
    my $lp = run_op( 'mailing.delete', list => $la );
    is_deeply( $lp->buckets, { 'in-use' => 1 }, 'a list a mailing names is held' );
    like( ( grep { $_->{bucket} eq 'in-use' } @{ $lp->changes } )[0]{reason}, qr/named by mailing $ddraft \('\Q$stamp\E Del draft', draft\)/, 'naming the mailing' );
    my $fp = run_op( 'mailing.delete', list => $la, force => 1 );
    is_deeply( $fp->buckets, { delete => 1 }, 'force=1 plans it' );
    ok( ( grep { $_->{effect} =~ /^mailing $ddraft loses the list/ } @{ $fp->effects->{'mailing.list'} } ), 'saying the mailing loses the list' );
    $res = apply($fp);
    ok( $res->ok && $res->verified == 1, 'deleted' ) or diag explain [ failed_lines($res) ];
    is( $odoo->model('mailing.list')->count( [ [ 'name', '=', $la ] ] ), 0, 'the list is gone' );
    is( $odoo->model('mailing.contact')->count( [ [ 'email', 'in', [ $xa, $xb ] ] ] ), 2, 'its contacts stay' );
    is( $odoo->model($submodel)->count( [ [ 'contact_id', 'in', [ $xnew ] ] ] ), 1, 'only the subscription to the other list is left on xa' );
    my $dm = $odoo->model('mailing.mailing')->read_one( $ddraft, [qw(contact_list_ids state)] );
    is_deeply( $dm->{contact_list_ids}, [], 'the draft stays and has lost the list' );
    $rres = apply( Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ) );
    ok( $rres->ok, 'the revert recreates the list' ) or diag explain [ failed_lines($rres) ];
    my $lnew = $odoo->model('mailing.list')->search_read( [ [ 'name', '=', $la ] ], ['id'] )->[0]{id};
    my %who = map { ( lc( $_->{contact_id}[1] ) => $_->{opt_out} ? 1 : 0 ) } @{ $odoo->model($submodel)->search_read( [ [ 'list_id', '=', $lnew ] ], [qw(contact_id opt_out)] ) };
    is( scalar keys %who, 2, 'with its two subscriptions back' );
    is_deeply( [ sort values %who ], [ 0, 0 ], 'neither opted out (xa was opted out of the other list only)' );
    is_deeply( $odoo->model('mailing.mailing')->read_one( $ddraft, ['contact_list_ids'] )->{contact_list_ids}, [], 'the draft does not get the list back (the plan said so)' );

    # nothing to find
    is_deeply( run_op( 'mailing.delete', contact => '999999999' )->buckets, { 'unknown-contact' => 1 }, 'an unknown contact id holds' );
    is_deeply( run_op( 'mailing.delete', email => "nobody.$stamp\@example.com" )->buckets, { 'unknown-email' => 1 }, 'an unknown address holds' );
    is_deeply( run_op( 'mailing.delete', list => "$stamp Nowhere" )->buckets, { 'unknown-list' => 1 }, 'an unknown list holds' );
}

# --- as a mailing operator (docs/specs/mailing-4.md; series 16, demo16) -----------------------------------------------------
# The marketing filing of 2026-10-16 ran this pack as a user with the mass-mailing group and none of an administrator's,
# an accountant's or an access-rights administrator's. The demo instances have only administrators, which is why nothing
# showed: a user is made here through core.user under the stamp, signs in with a password, and reads what the stamp made.
SKIP: {
    my $opconf = $ENV{ODOO_OOM_LIVE_MAILOP_CONF} // '';
    skip 'ODOO_OOM_LIVE_MAILOP_CONF is not set (./scripts/live-proof.sh sets it)', 42 if !length $opconf;
    require Odoo::Test::MailOperator;
    require Odoo::Ops::Core::Doctor;
    my $op = Odoo::Test::MailOperator->make( cfg => $cfg, odoo => $odoo, stamp => $stamp, conf => $opconf );
    my $groups = $op->groups;
    ok( ( grep { $_ eq 'mass_mailing.group_mass_mailing_user' } @$groups ), 'the operator holds the mass-mailing group' );
    is_deeply( [ grep { /^(?:base\.group_system|base\.group_erp_manager|account\.group_account_user|account\.group_account_invoice|account\.group_account_manager|sales_team\.group_sale_salesman)\z/ } @$groups ], [],
        'and none of an administrator\'s, an accountant\'s or a salesman\'s' ) or diag "@$groups";
    my $ocfg = $op->config;
    my $octx = sub { Odoo::Ops::Context->new( config => $ocfg ) };
    my $as_op = sub ($opn, %p) { $reg->class_for($opn)->new( ctx => $octx->(), params => \%p )->run };

    my $oc = $op->client;
    # the facts the filing rests on, on this instance: what this user may not read
    my $denied = sub ($model) { eval { $oc->model($model)->search_read( [], ['id'], limit => 1 ); 1 } ? 0 : 1 };
    ok( $denied->('ir.model.data'), 'the operator may not read ir.model.data' );
    ok( $denied->('account.move') || !$odoo->model('ir.module.module')->search( [ [ 'name', '=', 'account' ], [ 'state', '=', 'installed' ] ] )->[0], 'nor account.move' );
    my $sale = $odoo->model('ir.module.module')->search( [ [ 'name', '=', 'mass_mailing_sale' ], [ 'state', '=', 'installed' ] ] )->[0];
    diag 'mass_mailing_sale is ' . ( $sale ? 'installed' : 'not installed' ) . ' on this instance; sale_invoiced_amount exists: ' . ( $odoo->model('mailing.mailing')->fields->{sale_invoiced_amount} ? 'yes' : 'no' );

    # which models the pack's reads touch this user can read: recorded for MAPPER-SPEC section 9
    diag 'operator, search_read: ' . join( '; ', map { $_ . ' ' . ( $denied->($_) ? 'refused' : 'readable' ) }
        qw(mailing.mailing mailing.list mailing.contact mailing.trace mail.blacklist link.tracker mailing.mailing.test ir.mail_server ir.model.data ir.cron ir.cron.trigger ir.config_parameter mail.mail account.move) );

    # what a read that names no fields does for this user on this instance (the filing's first fault): recorded, not assumed
    my $blind = eval { $oc->model('mailing.mailing')->search_read( [], undef, limit => 1 ); 1 } ? 'answers' : 'faults: ' . ( split /\n/, "$@" )[0];
    diag "a search_read of mailing.mailing with no field list, as the operator, $blind";
    my $named = eval { $oc->model('mailing.mailing')->search_read( [], [qw(subject state sale_invoiced_amount crm_lead_count)], limit => 1 ); 1 } ? 'answers' : 'faults: ' . ( split /\n/, "$@" )[0];
    diag "... naming sale_invoiced_amount and crm_lead_count: $named";

    # the reproduction of docs/specs/mailing-5.md (the marketing filing of 2026-10-16): a mailing on partners whose domain
    # reaches invoices makes Odoo's total search account.move, which this user may not read. The stamped mailing is deleted by
    # the cleanup below; mailing.status with no filter has it among its rows.
    {
        my $pmodel = $odoo->model('ir.model')->search( [ [ 'model', '=', 'res.partner' ] ] )->[0];
        my $pm = $odoo->model('mailing.mailing')->create( { subject => "$stamp partner domain", mailing_model_id => $pmodel,
            mailing_domain => "[('invoice_ids.state', '=', 'posted')]", body_html => '<p>x</p>' } );
        my $why = eval { $oc->model('mailing.mailing')->read( [$pm], ['total'] ); 1 } ? '' : ( split /\n/, "$@" )[0];
        my @bad = grep { !eval { $oc->model('mailing.mailing')->read( [$pm], [$_] ); 1 } } qw(subject state total expected sent opened clicked bounced received_ratio opened_ratio);
        diag length $why ? "reproduced on this instance: reading total of the partner-domain mailing faults ($why); the fields that fault, read one at a time: @bad"
                         : 'NOT reproduced on this instance: total of the partner-domain mailing reads for the operator; the helper is proved with the fake only';
        my $rs = $as_op->('mailing.status');
        my ($pr) = grep { $_->{id} == $pm } @{ $rs->{rows} };
        ok( $pr, 'mailing.status with no filter, as the operator, has the partner-domain mailing among its rows and no fault' ) or diag explain $rs->{rows};
        if ( length $why ) {
            ok( $pr && !defined $pr->{recipients}, 'its recipients is null' );
            like( $pr->{unreadable}{recipients} // '', qr/^recipients not readable by this user: its compute reads account\.move \(needs /, 'with unreadable naming the model and the groups' );
            is_deeply( $rs->{unreadable_fields}, ['recipients'], 'and the report lists unreadable_fields' );
            ok( $pr && !defined $pr->{recipients_now} && ( $pr->{recipients_now_note} // '' ) =~ /a mailing to res\.partner/, 'recipients_now is null for a mailing to partners, with the note naming its model' );
            is_deeply( \@bad, ['total'], 'total is the one field that faults' );
        }
        else {
            ok( $pr && defined $pr->{recipients}, 'its recipients is read' );
            ok( !$pr->{unreadable}, 'with no unreadable note' );
            is_deeply( $rs->{unreadable_fields}, [], 'and unreadable_fields is empty' );
            ok( $pr && !defined $pr->{recipients_now} && ( $pr->{recipients_now_note} // '' ) =~ /a mailing to res\.partner/, 'recipients_now is null for a mailing to partners, with the note naming its model' );
            ok( 1, 'nothing faulted to name' );
        }
        my $solo = $as_op->( 'mailing.status', mailing => $pm )->{rows}[0];
        is( $solo->{id}, $pm, 'mailing.status mailing=<id> of it, as the operator, is read as well' );
    }

    # 1 and 2: the reads
    my $all = $as_op->('mailing.status');
    ok( $all->{count} >= 1, 'mailing.status as the operator reads the mailings' ) or diag explain $all;
    my $one = $as_op->( 'mailing.status', mailing => $mid, traces => 1, queue => 1 );
    my $r1  = $one->{rows}[0];
    is( $r1->{id}, $mid, 'mailing.status mailing=<id> as the operator' );
    is_deeply( [ @$r1{qw(state sent expected)} ], [ 'done', 5, 5 ], 'with Odoo\'s own counters, the same as the administrator reads' );
    is( scalar @{ $r1->{traces} }, 5, 'and the traces' );
    ok( exists $one->{queue_due} && !defined $one->{queue_due}, 'queue_due is null for this user' );
    like( $one->{queue_due_note}, qr/^queue_due not readable by this user \(ir\.model\.data needs Administration\/Access Rights\); the counters are Odoo's own\z/, 'with the note naming the model and the group' );
    my $admin_row = status($mid)->{rows}[0];
    ok( ref $admin_row && defined status($mid)->{queue_due}, 'the administrator still reads queue_due' );
    is_deeply( [ @$admin_row{qw(state sent expected recipients)} ], [ @$r1{qw(state sent expected recipients)} ], 'and the same counters' );

    # 3: the preview, and its JSON as a program reads it
    my $pv = $as_op->( 'mailing.preview', mailing => $mid );
    if ($S16) {
        ok( length $pv->{text} && $pv->{subject}, 'mailing.preview as the operator' ) or diag explain $pv;
        unlike( $pv->{text}, qr/&(?:#?\w+);|\x{fffd}/, 'its derived text holds no entity and no replacement character' );
        ok( defined $pv->{sent_from} && length( $pv->{from_note} // '' ), 'sent_from is there, with a note whether or not the servers could be read' );
        like( $pv->{from_note}, qr/not readable by this user \(ir\.mail_server needs Administration\/Settings\)/, 'and the note names the model and the group' )
            if $denied->('ir.mail_server');
        my $json = `$^X -Ilib bin/oom-ops run mailing.preview --check --conf \Q$opconf\E --set mailing=$mid --set html=inner --json 2>/dev/null`;
        is( $? >> 8, 0, 'oom-ops run mailing.preview --json as the operator exits 0' ) or diag substr( $json, 0, 300 );
        my $doc = eval { JSON::PP->new->utf8->decode($json) };
        ok( $doc && $doc->{html}, 'its output is one strict JSON document with the html string' ) or diag substr( $json, 0, 300 );
        unlike( $json, qr/Wide character|[\x00-\x08\x0b-\x1f]/, 'no Wide character and no raw control character' );
    }
    else {
        is( $pv->{rendered_by}, 'none', 'mailing.preview as the operator on 18: nothing rendered, no fault' ) or diag explain $pv;
        ok( $pv->{recipient}{email}, '... with the recipient' );
    }

    # docs/specs/mailing-7.md item 1: send --now as the operator. The push of the leftover mails reads mail.mail, which this
    # user may not; the send itself is theirs. 0.21 recorded the run as failed though the mail had gone.
    {
        my ( undef, $cres ) = go( 'mailing.create', subject => "$stamp operator now", lists => $lname, body_file => $html_file );
        my $nmid = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($cres) )[0]{id};
        push @mailings, $nmid;
        my $nplan = $as_op->( 'mailing.send', mailing => $nmid, now => 1 );
        my $ndir = tempdir( 'mailing-op-XXXX', DIR => $runs );
        Odoo::Ops::Runs->approve_plan( $ndir, $nplan, by => 'live-test-operator' );
        my $nres = Odoo::Ops::Runner->apply( $octx->(), $nplan, dir => $ndir );
        ok( $nres->ok && !@{ $nres->to_hash->{failed_changes} // [] }, 'mailing.send now=1 as the operator is applied, not failed' ) or diag explain $nres->to_hash->{failed_changes};
        my $nh = $nres->to_hash;
        is_deeply( [ @$nh{qw(verified not_verified)} ], [ 0, 1 ], 'the change is not verified' ) or diag explain $nh;
        like( $nh->{custom}[0]{returned}{note} // '', qr/mail\.mail needs Administration\/Settings\)/, 'with a note naming mail.mail and its group' );
        is( $nh->{custom}[0]{returned}{state}, 'done', 'the mailing reads done' );
        is( counters($nmid)->{sent}, $nplan->changes->[0]{vals}{reachable}, 'and sent to everyone the plan counted' );
        my ($run) = grep { $_->{id} eq File::Basename::basename($ndir) } Odoo::Ops::Runs->new( dir => $runs )->list( op => 'mailing.send' );
        is( $run && $run->{state}, 'applied', 'the run reads applied' );
    }

    # docs/specs/runner-4.md: the operator's subscribe run is the operator's, and the administrator's config may undo it
    {
        my $oname = "$stamp OpList";
        my $splan = $as_op->( 'mailing.subscribe', list => $oname, records => [ { name => "Op $stamp", email => lc("op.$stamp") . '@example.com' } ] );
        my $sdir  = tempdir( 'mailing-opsub-XXXX', DIR => $runs );
        Odoo::Ops::Runs->approve_plan( $sdir, $splan, by => 'live-test-operator' );
        my $sres = Odoo::Ops::Runner->apply( $octx->(), $splan, dir => $sdir );
        ok( $sres->ok, 'the operator makes a subscribe run under the stamp' ) or diag explain $sres->to_hash->{failed_changes};
        my $reg_runs = Odoo::Ops::Runs->new( dir => $runs );
        is( $reg_runs->get( File::Basename::basename($sdir) )->{state}, 'applied', 'it reads applied' );
        my $own = refused { Odoo::Ops::Runner->revert_plan( ctx(), "$sdir/journal.jsonl" ) };
        ok( !$own, 'the administrator config plans its revert' ) or diag $own;
        my $rplan = Odoo::Ops::Runner->revert_plan( ctx(), "$sdir/journal.jsonl" );
        my ($note) = grep { /^this run was applied by / } @{ $rplan->notes };
        is( $note, 'this run was applied by ' . $op->login . '; you revert it as an administrator (' . $cfg->get('login') . ')', 'the plan says whose run it was' );
        my $rdir = tempdir( 'mailing-oprev-XXXX', DIR => $runs );
        $rplan->save("$rdir/plan.json");
        Odoo::Ops::Runs->index_plan( $rdir, $rplan, reverts => File::Basename::basename($sdir) );
        Odoo::Ops::Runs->approve_plan( $rdir, $rplan, by => 'live-test' );
        my $rres = Odoo::Ops::Runner->apply( ctx(), $rplan, dir => $rdir );
        ok( $rres->ok, 'and applies it' ) or diag explain $rres->to_hash->{failed_changes};
        is( $reg_runs->get( File::Basename::basename($sdir) )->{state}, 'reverted', 'the operator\'s run reads reverted' );
        is( $reg_runs->get( File::Basename::basename($rdir) )->{reverted_for}, $op->login, 'the revert\'s run record carries reverted_for' );
        is( scalar @{ $odoo->model('mailing.list')->search( [ [ 'name', '=', $oname ] ] ) }, 0, 'and the list is gone' );
    }

    # the doctor's rights lines
    my $dr = Odoo::Ops::Core::Doctor->examine($opconf);
    my %chk = map { $_->{name} => $_ } @{ $dr->{checks} };
    is( $chk{'probe.rights:ir.model.data'}{status}, 'info', 'doctor as the operator: probe.rights:ir.model.data is information' ) or diag explain [ map { "$_->{name}=$_->{status}" } @{ $dr->{checks} } ];
    like( $chk{'probe.rights:ir.model.data'}{detail}, qr/Administration\/Access Rights/, '... with Odoo text naming the group' );
    is( ( grep { $_->{status} eq 'fail' } @{ $dr->{checks} } ) ? 'fail' : 'no fail', 'no fail', 'and no check fails' );

    # mail-38: a chunk as the operator. The push of what a down server left outgoing reads mail.mail, which this user may
    # not, so the chunk is applied and not verified, with the note; the traces, the state and what remains are read
    {
        my ( undef, $cres ) = go( 'mailing.create', subject => "$stamp operator chunk", lists => $lname, body_file => $html_file );
        my $cmid = ( grep { ( $_->{bucket} // '' ) eq 'mailing-create' } journal($cres) )[0]{id};
        push @mailings, $cmid;
        my $cplan = $as_op->( 'mailing.send', mailing => $cmid, chunk => 2 );
        my $cdir = tempdir( 'mailing-op-XXXX', DIR => $runs );
        Odoo::Ops::Runs->approve_plan( $cdir, $cplan, by => 'live-test-operator' );
        my $cres2 = Odoo::Ops::Runner->apply( $octx->(), $cplan, dir => $cdir );
        ok( $cres2->ok && !@{ $cres2->to_hash->{failed_changes} // [] }, 'mailing.send chunk=2 as the operator is applied, not failed' ) or diag explain $cres2->to_hash->{failed_changes};
        my $ch = $cres2->to_hash->{custom}[0]{returned};
        is_deeply( [ @$ch{qw(chunk traces_made state)} ], [ 2, 2, 'done' ], 'two traces made, the mailing done' ) or diag explain $ch;
        like( $ch->{note} // '', qr/mail\.mail needs Administration\/Settings\)/, 'with the note naming mail.mail and its group' );
        my $ostat = $as_op->( 'mailing.status', mailing => $cmid, remaining => 1 )->{rows}[0];
        is( $ostat->{remaining}, $ch->{remaining}, 'mailing.status remaining=1 as the operator says the same' );
        ok( $ostat->{remaining} > 0, 'and some remain' );
    }

    my $note = $op->remove;
    diag "operator cleanup: $note" if $note;
    ok( !-e $opconf, 'the operator\'s config copy is removed' );
    is( scalar @{ $odoo->model('res.users')->search( [ [ 'login', '=', $op->login ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ] ) }, 0, 'and the user is gone' ) or diag 'it was archived or kept';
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
