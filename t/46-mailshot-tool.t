use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use Scalar::Util qw(blessed);
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::MailingFixture;
use Odoo::Tools::Mailshot;

# oom-mailshot's library on the mailing fixture (the fake Odoo 16 t/42 uses):
# prepare finds its own draft, the test-before-send rule and its override,
# the three ways an approval is given (approval = self, --yes, neither),
# test with and without a catcher, watch against a queue that moves, status,
# open-check through a fake catcher and a fake instance, cleanup keeping a
# sent mailing, and the bin's help and error shapes. Since the third try-out
# (docs/specs/mailshot-4.md): the named test address (--to, --to me), one line
# for a bad option value, cleanup --check and the records and catcher mails it
# names, the refusal of a repeat prepare after a send, click-check, the reasons
# for no mail, watch on a done mailing, status --archived, and the errors in the
# tool's words.

my $tmp = tempdir( CLEANUP => 1 );
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );    # the injected clock
my $n   = 0;
my ( $runs, $fake, $fx );

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
sub rows ($model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub by ($model, $field, $value) { ( grep { ( $_->{$field} // '' ) eq $value } @{ rows($model) } )[0] }

# --- the fake catcher (Mailpit's JSON API) and the fake instance --------------------------------------
{
    package FakeCatcher;
    sub new ($c, %a) { bless { gets => [], %a }, $c }
    sub _unesc ($s) { $s =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ger }
    sub get ($self, $url) {
        push @{ $self->{gets} }, $url;
        my $fx = $self->{fx};
        if ( $url =~ m{/api/v1/search\?query=(.*?)(?:&limit=\d+)?\z} ) {
            my $q = _unesc($1);
            my ($subj) = $q =~ /subject:"([^"]*)"/;
            my ($to)   = $q =~ /to:"([^"]*)"/;
            # Mailpit matches a quoted value as a substring, either case: so does the fake. A caller that names a
            # subject and a recipient (the tool's own test and open-check reads) wants both to match.
            my $has = sub ( $hay, $needle ) { index( lc $hay, lc $needle ) >= 0 };
            my @m;
            my $i = 0;
            for my $t ( @{ $fx->{tested} // [] } ) {
                $i++;
                next if $self->{deleted}{"test-$i"};
                push @m, { ID => "test-$i", Subject => $t->{subject}, To => [ { Address => $t->{to} } ] }
                    if ( !defined $subj || $has->( $t->{subject}, $subj ) ) && ( !defined $to || $has->( $t->{to}, $to ) );
            }
            my %subj_sent = map { $_->{subject} => 1 } grep { $_->{state} eq 'done' } @{ main::rows('mailing.mailing') };
            for my $addr ( @{ $fx->{delivered} // [] } ) {
                next if $self->{deleted}{"sent-$addr"};
                for my $sub ( grep { !defined $subj || $has->( $_, $subj ) } sort keys %subj_sent ) {
                    push @m, { ID => "sent-$addr", Subject => $sub, To => [ { Address => $addr } ] } if !defined $to || $has->( $addr, $to );
                }
            }
            return { success => 1, status => 200, content => JSON::PP::encode_json( { messages => \@m, messages_count => scalar @m } ) };
        }
        if ( $url =~ m{/api/v1/message/(test-\d+|sent-(.+))\z} ) {
            my ( $id, $addr ) = ( $1, $2 );
            my $track = '';
            if ($addr) {
                my ($tr) = grep { $_->{email} eq $addr } @{ main::rows('mailing.trace') };
                $track = qq(<img src="https://odoo.example/mail/track/$tr->{id}/tok/blank.gif"/>);
            }
            my $html = qq(<p>Hello</p><a href="https://odoo.example/mailing/1/confirm_unsubscribe?res_id=0&amp;email=x&amp;token=SECRETTOKEN">Unsubscribe</a>$track);
            return { success => 1, status => 200, content => JSON::PP::encode_json( {
                ID => $id, Subject => 'caught', From => { Address => 'news@example.com' }, HTML => $html,
                Text => "Hello\n\nAutumn news line one\nUnsubscribe: https://odoo.example/unsubscribe_from_list\n" } ) };
        }
        return { success => 0, status => 404, content => '' };
    }
    # DELETE /api/v1/messages with {"IDs": [...]}: the ones the tool lists and nothing else
    sub request ($self, $method, $url, $opt = {}) {
        push @{ $self->{requests} }, [ $method, $url, $opt ];
        return { success => 0, status => 405, content => '' } if $method ne 'DELETE' || $url !~ m{/api/v1/messages\z};
        $self->{deleted}{$_} = 1 for @{ JSON::PP::decode_json( $opt->{content} )->{IDs} };
        return { success => 1, status => 200, content => 'ok' };
    }
    package FakeInstance;
    sub new ($c, %a) { bless { gets => [], %a }, $c }
    sub get ($self, $url) {
        push @{ $self->{gets} }, $url;
        # a click: the link tracker counts it and the trace is clicked and, as in Odoo, opened
        if ( $url =~ m{/r/(\w+)/m/(\d+)\z} ) {
            my ( $code, $tid ) = ( $1, $2 );
            return { success => 0, status => $self->{click_status} } if $self->{click_status};
            my $t = $self->{fake}{data}{'mailing.trace'}{$tid} or return { success => 0, status => 404 };
            $t->{links_click_datetime} = '2026-10-15 12:06:00';
            @$t{qw(trace_status open_datetime)} = ( 'open', '2026-10-15 12:06:00' ) if ( $t->{trace_status} // '' ) ne 'open';
            $_->{count}++ for grep { $_->{short_url} =~ m{/r/\Q$code\E\z} } values %{ $self->{fake}{data}{'link.tracker'} // {} };
            Odoo::Test::MailingFixture::recompute( $self->{fake} );
            return { success => 1, status => 301 };
        }
        if ( $url =~ m{/mail/track/(\d+)/} ) {
            my $t = $self->{fake}{data}{'mailing.trace'}{$1};
            @$t{qw(trace_status open_datetime)} = ( 'open', '2026-10-15 12:05:00' );
            Odoo::Test::MailingFixture::recompute( $self->{fake} );
            return { success => 1, status => 200 };
        }
        return { success => 0, status => 404 };
    }
}

sub fresh () {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $ENV{OOM_MAILING_FAKE_SERIES} // 16 );
    $fx->{now} = stamp($T);
}

sub tl (%o) { return (tool(%o))[0] }

sub cfg (%o) {
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', actor => 'tester', runs_dir => $runs,
        allow_writes => 1, approval => 'self', mailcatcher => 'http://catcher.test', %o );
}

# a tool over the fake; its output is in ${ $r->{buf} }
sub tool (%o) {
    my $cfg = delete $o{config} // cfg( %{ delete $o{conf} // {} } );
    my $buf = '';
    open my $fh, '>', \$buf;
    my $vt = 0;
    my $t = Odoo::Tools::Mailshot->new(
        config => $cfg, conf => '/etc/ops.conf', out => $fh,
        context => sub { Odoo::Ops::Context->new( config => $cfg, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } ) },
        http => FakeCatcher->new( fx => $fx ), instance_http => FakeInstance->new( fake => $fake ),
        sleep => sub ($s) { $vt += $s; ( $o{on_sleep} // sub { } )->($vt) }, clock => sub { $vt }, now => sub { $T },
        %o,
    );
    return ( $t, \$buf );
}

my $csv  = 'docs/examples/mailing/contacts.csv';
my $html = 'docs/examples/mailing/newsletter.html';
my @args = ( list => 'Autumn', contacts => $csv, subject => 'Autumn news', body => $html );

# --- help and errors need no config -------------------------------------------------------------------------
{
    my $out = `$^X -Ilib bin/oom-mailshot --help 2>&1`;
    is( $? >> 8, 0, 'oom-mailshot --help exits 0' );
    like( $out, qr/audience.*prepare.*test.*send.*watch.*status.*open-check.*cleanup/s, 'and lists every command' );
    for my $c (qw(audience prepare test send watch status open-check click-check cleanup)) {
        my $h = `$^X -Ilib bin/oom-mailshot $c --help 2>&1`;
        ok( $? >> 8 == 0 && $h =~ /oom-mailshot $c/, "$c --help needs no config" );
    }
    my $e = `$^X -Ilib bin/oom-mailshot send --conf /nonexistent 2>&1`;
    is( $? >> 8, 2, 'a missing --mailing is a usage error (exit 2)' );
    like( $e, qr/oom-mailshot: usage: send: --mailing is required\nfix: oom-mailshot send --help/, 'printed as kind: message and a fix line' );
    my $j = `$^X -Ilib bin/oom-mailshot send --conf /nonexistent --mailing 3 --json 2>&1`;
    is( $? >> 8, 2, 'an unreadable config is exit 2' );
    my $d = eval { JSON::PP::decode_json($j) };
    is_deeply( [ sort keys %{ $d->{error} // {} } ], [qw(code fix kind message)], 'and with --json is { error: { kind, code, message, fix } }' ) or diag $j;
    is( $d->{error}{kind}, 'config', 'of kind config' );
    my $cmd = `$^X -Ilib bin/oom-mailshot frobnicate 2>&1`;
    is( $? >> 8, 2, 'an unknown command is exit 2' );
}

# --- the config keys -------------------------------------------------------------------------------------------
{
    is( cfg( approval => 'self' )->approval, 'self', 'approval = self is a config value' );
    like( caught { cfg( approval => 'maybe' ) }->message, qr/required, self or none/, 'any other is refused by name' );
    like( caught { cfg( mailcatcher => 'ftp://x' ) }->message, qr/mailcatcher must be an http/, 'a catcher that is not a URL is refused' );
    my $f = "$tmp/c.conf";
    open my $fh, '>', $f or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = l\napproval = self\nmailcatcher = http://127.0.0.1:8025\n";
    close $fh;
    is( Odoo::Ops::Config->load($f)->get('mailcatcher'), 'http://127.0.0.1:8025', 'both keys load from a file' );
}

# --- audience, prepare (approval = self) -----------------------------------------------------------------------------
fresh();
my ( $mid, $list_id );
{
    my ( $t, $out ) = tool();
    my $e = caught { $t->audience( list => 'Autumn' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /no list 'Autumn'/ && $e->fix =~ /mailing\.lists/, 'audience of a list that does not exist is a usage error with a fix' );

    is( $t->prepare(@args), 0, 'prepare exits 0' );
    my $r = $t->result;
    $mid     = $r->{ids}{mailing};
    $list_id = $r->{ids}{list};
    ok( $mid && $list_id, 'prepare reports the mailing and the list it made' );
    is( scalar @{ $r->{ids}{contacts} }, 5, 'and five contacts' );
    is( $r->{audience}{reachable}, 5, 'and the reachable audience' );
    like( $$out, qr/ids: list $list_id, contacts \d+ \d+ \d+ \d+ \d+, mailing $mid/, 'the ids are printed' );
    like( $$out, qr/audience: 5 reachable address\(es\) of 5 subscription\(s\); 0 opted out, 0 blacklisted/, 'with the audience' );
    like( $$out, qr/will write\s+\d+\s+contact-create: 5\s+list-create: 1/, 'the plan is shown as oom-ops shows it' );
    like( $$out, qr{then: oom-mailshot test --conf /etc/ops.conf --mailing $mid --to}, 'and the next command' );
    is( by( 'mailing.mailing', subject => 'Autumn news' )->{state}, 'draft', 'a draft in the fake Odoo' );
    is( scalar @{ rows('mailing.contact') }, 5, 'five contacts in the fake Odoo' );

    my @rs = $t->{runs}->list( op => 'mailing.subscribe' );
    is( scalar @rs, 1, 'one subscribe run' );
    is( $rs[0]{state}, 'applied', 'applied' );
    is( $rs[0]{approval}{by}, 'tester', 'approved by the actor' );
    like( $rs[0]{approval}{note}, qr/oom-mailshot prepare: contacts/, 'with a note that names the command' );

    # again: the same subject and list finds the draft
    my ( $t2, $out2 ) = tool();
    is( $t2->prepare(@args), 0, 'a second prepare exits 0' );
    like( $$out2, qr/the draft already exists: mailing $mid; updating it in place/, 'it says it found the draft' );
    like( $$out2, qr/mailing $mid already reads as asked/, 'and that nothing differs' );
    is( $t2->result->{existing}, $mid, 'existing is in the result' );
    is( scalar @{ rows('mailing.mailing') }, 1, 'no second mailing' );
    like( $$out2, qr/already-subscribed: 5/, 'the contacts were already on the list' );
    my @runs_after = $t2->{runs}->list;
    is( scalar @runs_after, 2, 'steps with nothing to apply leave no run folder (subscribe and create only)' );

    my ( $t3, $out3 ) = tool();
    $t3->prepare( @args, reply_to => 'reply@example.com' );
    like( $$out3, qr/updating it in place/, 'a changed reply-to updates the same draft' );
    is( $fake->record( 'mailing.mailing', $mid )->{reply_to}, 'reply@example.com', 'the draft changed' );
    is( scalar @{ rows('mailing.mailing') }, 1, 'still one mailing' );

    my ( $t4, $out4 ) = tool( json => 1 );
    is( $t4->audience( list => 'Autumn' ), 0, 'audience' );
    my $d = JSON::PP::decode_json($$out4);
    is( $d->{list}{reachable}, 5, 'audience --json: the list row' );
    is( scalar @{ $d->{people} }, 5, 'and the people' );
    is( $d->{people}[0]{state}, 'subscribed', 'with their state' );
    my ( $t5, $out5 ) = tool();
    $t5->audience( list => $list_id );
    like( $$out5, qr/subscriptions 5, subscribed 5, opted out 0, blacklisted 0, reachable 5/, 'audience by id prints the counts' );
    like( $$out5, qr/name\s+email\s+state/, 'and a table' );

    my ( $t6, $out6 ) = tool( json => 1 );
    $t6->prepare( @args, subject => 'Another' );
    my $pj = JSON::PP::decode_json($$out6);
    is( $pj->{command}, 'prepare', 'prepare --json: one object' );
    ok( $pj->{ids}{mailing} && $pj->{ids}{mailing} != $mid, 'with a second mailing for a second subject' );
    is( scalar @{ $pj->{steps} }, 2, 'and the steps it took' );

    # a body with no unsubscribe anchor is held
    my ( $t7, $out7 ) = tool();
    open my $bf, '>', "$tmp/nolink.html" or die;
    print {$bf} '<p>hi</p>';
    close $bf;
    is( $t7->prepare( list => 'Autumn', subject => 'Nolink', body => "$tmp/nolink.html" ), 1, 'a held mailing is exit 1' );
    like( $$out7, qr/no-unsubscribe-link/, 'with the reason' );
}

# --- test: with the catcher, and without ---------------------------------------------------------------------------------
{
    my ( $t, $out ) = tool();
    is( $t->test( mailing => $mid, to => 'me@example.com' ), 0, 'test exits 0' );
    like( $$out, qr/as the catcher at http:\/\/catcher\.test holds it/, 'it says it read the catcher' );
    like( $$out, qr/subject: caught/, 'the subject' );
    like( $$out, qr/from:\s+news\@example\.com/, 'the sender' );
    like( $$out, qr/Autumn news line one/, 'the first lines of the text part' );
    like( $$out, qr{unsubscribe link: https://odoo\.example/mailing/1/confirm_unsubscribe\?res_id=0&email=x&token=<signed>}, 'the unsubscribe link, with its token elided' );
    unlike( $$out, qr/SECRETTOKEN/, 'the token is not printed' );
    is( $t->result->{mail}{source}, 'catcher', 'source: catcher' );
    like( $$out, qr{^then: oom-mailshot send --conf /etc/ops\.conf --mailing $mid$}m, 'the next command is the send' );
    like( $$out, qr/^send --now pushes the mails left in Odoo's queue, which reads mail\.mail; without --now Odoo's cron worker sends the mailing$/m, 'and the line says what --now reads' );
    is( $fx->{tested}[-1]{to}, 'me@example.com', 'the fake Odoo was asked to test to the address' );
    my $run = $t->{runs}->find( op => 'mailing.test', param => { mailing => $mid }, state => 'applied', ok => 1 );
    ok( $run, 'the registry holds the applied test run' );

    my ( $t2, $out2 ) = tool( conf => { mailcatcher => undef } );
    delete $t2->{config}{mailcatcher};
    is( $t2->test( mailing => $mid, to => 'you@example.com' ), 0, 'test without a catcher exits 0' );
    like( $$out2, qr/no mailcatcher key: oom-mailshot test shows mailing\.preview's rendering instead; on a development cluster add `mailcatcher = http:\/\/127\.0\.0\.1:8025`/, 'and says plainly it used the preview, in the words doctor uses' );
    if ( ( $ENV{OOM_MAILING_FAKE_SERIES} // 16 ) == 16 ) {
        is( $t2->result->{mail}{source}, 'preview', 'source: preview' );
        like( $$out2, qr/unsubscribe link: .*confirm_unsubscribe.*token=<signed>/, 'the preview carries the unsubscribe link with the token elided' );
    }
    else {
        is( $t2->result->{mail}{source}, 'none', 'source: none (Odoo 18 renders no preview)' );
        like( $$out2, qr/no preview either: this Odoo has no public renderer for a mass mail/, 'and the tool says why' );
    }
}

# --- send: the untested rule ------------------------------------------------------------------------------------------------
{
    my ( $t, $out ) = tool();
    # the second mailing, never tested
    my $m2 = by( 'mailing.mailing', subject => 'Another' )->{id};
    my $e = caught { $t->send( mailing => $m2, now => 1 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'untested', 'send of an untested mailing is refused untested' );
    like( $e->fix, qr{oom-mailshot test --conf /etc/ops.conf --mailing $m2}, 'the fix names the test command' );
    like( $e->fix, qr/--force-untested/, 'and the override' );
    is( $fake->record( 'mailing.mailing', $m2 )->{state}, 'draft', 'nothing was sent' );
    is( scalar( $t->{runs}->list( op => 'mailing.send' ) ), 0, 'and no send run was made' );

    # forced
    my ( $tf, $outf ) = tool();
    is( $tf->send( mailing => $m2, now => 1, force_untested => 1 ), 0, '--force-untested sends' );
    like( $$outf, qr/NOT TESTED: sending anyway/, 'and says so' );
    my ($run) = $tf->{runs}->list( op => 'mailing.send' );
    like( $run->{approval}{note}, qr/--force-untested: sent with no applied mailing\.test/, 'the approval note records the override' );
    is( $fake->record( 'mailing.mailing', $m2 )->{state}, 'done', 'it went' );

    # over max
    my ( $tm, $outm ) = tool();
    $e = caught { $tm->send( mailing => $mid, now => 1, max => 3 ) };
    ok( $e && $e->code eq 'over-max' && $e->fix =~ /--max/, 'over max is refused with a fix' );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'draft', 'nothing was sent' );

    # tested, then sent now
    my ( $ts, $outs ) = tool();
    is( $ts->send( mailing => $mid, now => 1 ), 0, 'a tested mailing is sent' );
    like( $$outs, qr/tested by run \S+-mailing\.test/, 'the test run is named' );
    like( $$outs, qr/to 5 address\(es\): 5 subscription\(s\), 0 opted out, 0 blacklisted/, 'the plan\'s audience note is printed' );
    like( $$outs, qr/a send cannot be taken back/, 'and the warning' );
    like( $$outs, qr/mailing $mid: done; recipients 5, expected 5, sent 5/, 'the counters after' );
    like( $$outs, qr/then: oom-mailshot status .*--traces/, 'then status' );
    my ($srun) = grep { $_->{params}{mailing} == $mid } $ts->{runs}->list( op => 'mailing.send' );
    like( $srun->{approval}{note}, qr/tested by run/, 'the approval note names the test run' );
    is( $srun->{state}, 'applied', 'applied' );
    is( $srun->{result}{ok}, 1, 'ok' );

    $e = caught { tl()->send( mailing => $mid ) };
    ok( $e && $e->code eq 'not-draft' && $e->fix =~ /oom-mailshot status/, 'a sent mailing is refused not-draft, with a fix' ) or diag $e;
}

# --- the test is stale once the mailing is written -------------------------------------------------------------------------------
fresh();
{
    my ( $t ) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    tl()->test( mailing => $id, to => 'me@example.com' );
    $T += 60;
    $fx->{now} = stamp($T);
    my ($t2) = tool();
    $t2->prepare( @args, reply_to => 'later@example.com' );    # writes the mailing after the test
    my $e = caught { tl()->send( mailing => $id, now => 1 ) };
    ok( $e && $e->code eq 'untested', 'a test older than the last write of the mailing does not count' );
    like( $e->message, qr/since it was last written \(2026-10-15 12:01:00\)/, 'the message names the write' );
    tl()->test( mailing => $id, to => 'me@example.com' );
    $T += 5;
    is( tl()->send( mailing => $id, now => 1 ), 0, 'tested again, it sends' );
}

# --- the approval modes ----------------------------------------------------------------------------------------------------------
fresh();
{
    # neither self nor --yes: plan and stop
    my ( $t, $out ) = tool( conf => { approval => 'required' } );
    is( $t->prepare(@args), 0, 'without approval prepare stops after planning (exit 0)' );
    like( $$out, qr{then: oom-ops approve --conf /etc/ops.conf --plan \S+/plan\.json\n\s+oom-ops apply\s+--conf /etc/ops.conf --plan \S+/plan\.json}, 'and prints the approve and apply lines' );
    ok( $t->result->{pending}, 'pending in the result' );
    is( scalar @{ rows('mailing.list') }, 0, 'nothing was written' );
    my ($r) = $t->{runs}->list( op => 'mailing.subscribe' );
    is( $r->{state}, 'planned', 'the run is planned, awaiting a person' );

    # --yes against the gate
    my ( $ty, $outy ) = tool( conf => { approval => 'required' }, yes => 1 );
    is( $ty->prepare(@args), 0, '--yes plans, approves and applies' );
    my $id = $ty->result->{ids}{mailing};
    ok( $id, 'the mailing was made' );
    my ($ra) = grep { $_->{state} eq 'applied' } $ty->{runs}->list( op => 'mailing.create' );
    is( $ra->{approval}{by}, 'tester', 'approved by the actor' );

    # approval = none: no approval line is needed or made
    fresh();
    my ( $tn, $outn ) = tool( conf => { approval => 'none' } );
    is( $tn->prepare(@args), 0, 'approval = none applies' );
    my ($rn) = $tn->{runs}->list( op => 'mailing.subscribe' );
    ok( !$rn->{approval}, 'with no approval line (the gate is off)' );

    # a config that does not allow writes
    fresh();
    my ( $tw ) = tool( conf => { allow_writes => 0 } );
    my $e = caught { $tw->prepare(@args) };
    ok( $e && $e->kind eq 'refused' && $e->fix =~ /allow_writes = 1/, 'allow_writes off is a refusal with a fix' );

    # cleanup needs a tool that may approve
    fresh();
    tl()->prepare(@args);    # something for a cleanup to do
    my ( $tc ) = tool( conf => { approval => 'required' } );
    $e = caught { $tc->cleanup( stamp => 'Autumn' ) };
    ok( $e && $e->code eq 'needs-approval' && $e->fix =~ /--yes/, 'cleanup without approval is refused' );
}

# --- send queued, watch ------------------------------------------------------------------------------------------------------------
fresh();
{
    my ($t) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    tl()->test( mailing => $id, to => 'me@example.com' );
    my ( $ts, $outs ) = tool();
    is( $ts->send( mailing => $id ), 0, 'send without --now queues' );
    is( $fake->record( 'mailing.mailing', $id )->{state}, 'in_queue', 'in_queue' );
    like( $$outs, qr/then: oom-mailshot watch .*--until done/, 'the next command is watch' );

    # Odoo's cron worker takes it after two waits
    my ( $tw, $outw ) = tool( on_sleep => sub ($vt) { Odoo::Test::MailingFixture::_send( $fake, $id ) if $vt >= 6 } );
    is( $tw->watch( mailing => $id, until => 'done', timeout => 60, interval => 3 ), 0, 'watch reaches done: exit 0' );
    like( $$outw, qr/\[\+0s\] mailing $id: in_queue/, 'it printed the first status' );
    like( $$outw, qr/\[\+6s\] mailing $id: done; recipients 5, expected 5, sent 5/, 'and the change' );
    like( $$outw, qr/reached: done/, 'and said it was reached' );
    my $lines = () = $$outw =~ /^\[\+/mg;
    is( $lines, 2, 'one line per change, not per poll' );

    # a mailing that never moves times out
    my ( $t2 ) = tool();
    $t2->prepare( @args, subject => 'Stuck' );
    my $stuck = $t2->result->{ids}{mailing};
    tl()->test( mailing => $stuck, to => 'me@example.com' );
    tl()->send( mailing => $stuck );
    my ( $tt, $outt ) = tool();
    is( $tt->watch( mailing => $stuck, timeout => 10, interval => 4 ), 1, 'watch times out: exit 1' );
    like( $$outt, qr/timed out after 10s, still in_queue.*mailing\.process/, 'with the last state and what moves it' );
    like( $$outt, qr/then: oom-ops run mailing\.process/, 'and the next command' );
    like( caught { tl()->watch( mailing => $stuck, until => 'never' ) }->message, qr/--until must be done or sent/, 'a bad --until is refused' );
    my ( $tu, $outu ) = tool( on_sleep => sub ($vt) { Odoo::Test::MailingFixture::_send( $fake, $stuck ) } );
    is( $tu->watch( mailing => $stuck, until => 'sent', timeout => 30 ), 0, '--until sent: reached once some mail has gone' );
}

# --- status ---------------------------------------------------------------------------------------------------------------------------
{
    my $id = by( 'mailing.mailing', subject => 'Autumn news' )->{id};
    my ( $t, $out ) = tool();
    is( $t->status( mailing => $id, traces => 1, queue => 1 ), 0, 'status' );
    like( $$out, qr/mailing $id: done;/, 'the counters' );
    like( $$out, qr/trace\s+email\s+status\s+sent/, 'the traces table' );
    is( scalar( () = $$out =~ /\bsent\s+2026-10-15 12:\d\d:\d\d/g ), 5, 'five recipients, each with its time' );
    like( $$out, qr/mail queue: empty/, 'the queue' );
    my ( $tj, $outj ) = tool( json => 1 );
    $tj->status( mailing => $id, traces => 1 );
    is( scalar @{ JSON::PP::decode_json($$outj)->{mailing}{traces} }, 5, 'status --json carries the traces' );
    my $e = caught { tl()->status( mailing => 9999 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'unknown-mailing' && $e->message eq 'status: no mailing 9999' && $e->fix =~ /^oom-ops run mailing\.status --conf \/etc\/ops\.conf lists the mailings\z/, 'an unknown mailing is refused unknown-mailing in the tool\'s words, with a fix that finds ids' ) or diag $e;
    like( caught { tl()->status( mailing => 'abc' ) }->message, qr/--mailing must be an id/, 'a non-numeric id is refused' );
}

# --- open-check ---------------------------------------------------------------------------------------------------------------------------
{
    my $id = by( 'mailing.mailing', subject => 'Autumn news' )->{id};
    my ( $t, $out ) = tool();
    is( $t->open_check( mailing => $id, email => 'alex@example.com' ), 0, 'open-check exits 0 when opened moves' );
    like( $$out, qr{fetched the tracking image of the mail to alex\@example\.com through https://odoo\.example: HTTP 200}, 'it says what it fetched' );
    like( $$out, qr/opened: 0 -> 1/, 'and the counter moving' );
    like( $$out, qr/that recipient's trace: open, opened 2026-10-15 12:05:00/, 'and the trace' );
    like( $t->{instance_http}{gets}[0], qr{^https://odoo\.example/mail/track/\d+/tok/blank\.gif\z}, 'through the instance\'s own address' );
    my ( $t2, $out2 ) = tool();
    is( $t2->open_check( mailing => $id, email => 'alex@example.com' ), 1, 'the same recipient again: the counter does not move, exit 1' );
    my $e = caught { tl()->open_check( mailing => $id, email => 'nobody@example.com' ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-recipient' && $e->message eq "nobody\@example.com is not a recipient of mailing $id: no trace" && $e->fix =~ /--traces/,
        'an address with no trace is refused not-recipient, before the catcher is looked at' ) or diag $e;
    my ($tc) = tool();
    caught { $tc->open_check( mailing => $id, email => 'nobody@example.com' ) };
    is( scalar( grep { m{/api/v1/search} } @{ $tc->{http}{gets} } ), 0, 'and the catcher was not asked' );
    my ( $tg, $outg ) = tool();
    $tg->{http}{deleted}{'sent-blake@example.com'} = 1;
    $e = caught { $tg->open_check( mailing => $id, email => 'blake@example.com' ) };
    ok( $e && $e->code eq 'no-mail' && $e->message =~ /blake\@example\.com is a recipient of mailing $id, but the catcher holds no mail/, 'a traced address with no caught mail is no-mail, naming the catcher' ) or diag $e;
    my ($t3) = tool();
    delete $t3->{config}{mailcatcher};
    $e = caught { $t3->open_check( mailing => $id, email => 'alex@example.com' ) };
    ok( $e && $e->kind eq 'config' && $e->fix =~ /mailcatcher = /, 'without a catcher in the config it says what to add' );
}

# --- cleanup ----------------------------------------------------------------------------------------------------------------------------------
fresh();
{
    my $stamp = 'OOMX1234';
    my %own = ( list => "$stamp News", subject => "$stamp Autumn", body => $html, contacts => $csv );
    my ($t) = tool();
    $t->prepare(%own);
    my $sent_id = $t->result->{ids}{mailing};
    tl()->test( mailing => $sent_id, to => 'me@example.com' );
    tl()->send( mailing => $sent_id, now => 1 );
    ($t) = tool();
    $t->prepare( %own, subject => "$stamp Draft only" );
    my $draft_id = $t->result->{ids}{mailing};
    ($t) = tool();
    $t->prepare( %own, subject => "$stamp Queued" );
    my $queued_id = $t->result->{ids}{mailing};
    tl()->test( mailing => $queued_id, to => 'me@example.com' );
    tl()->send( mailing => $queued_id );
    # a blacklist row the stamp made
    my $bl = Odoo::Ops::Registry->new->class_for('mailing.blacklist');
    my ($tb) = tool();
    my $bctx = Odoo::Ops::Context->new( config => cfg(), credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
    my $bplan = $bl->new( ctx => $bctx, params => $bl->check_params( { email => "x.\L$stamp\E\@example.com" } ) )->run;
    my $bdir = $bctx->run_dir('mailing.blacklist');
    $bplan->save("$bdir/plan.json");
    Odoo::Ops::Runs->index_plan( $bdir, $bplan, now => $T, by => 'tester' );
    Odoo::Ops::Runs->approve_plan( $bdir, $bplan, by => 'tester', now => $T );
    Odoo::Ops::Runner->apply( $bctx, $bplan, dir => $bdir );
    $fake->insert( 'mailing.contact', { name => 'Stamped', email => "x.\L$stamp\E\@example.com" } );
    Odoo::Test::MailingFixture::recompute($fake);
    # a blacklist row with no contact at all (cleanup used to find a row only through a contact), and a list nobody made through subscribe
    $fake->insert( 'mail.blacklist', { email => "nobody.\L$stamp\E\@example.com", active => 1 } );
    my $orphan = $fake->insert( 'mailing.list', { name => "$stamp Orphans" } );
    # another record that must not be touched
    my $other = $fake->insert( 'mailing.list', { name => 'Keep me' } );

    # --check (items 4, 5, 15): lists it all, changes and records nothing
    {
        my $before = { map { $_ => scalar @{ rows($_) } } qw(mailing.mailing mailing.list mailing.contact mail.blacklist) };
        my $nruns  = scalar( () = $t->{runs}->list );
        my ( $tk, $outk ) = tool( conf => { approval => 'required' } );
        is( $tk->cleanup( stamp => $stamp, check => 1 ), 0, 'cleanup --check exits 0, with no approval' );
        like( $$outk, qr/^cleanup --check: what a cleanup of the stamp 'OOMX1234' would do; nothing is changed or recorded$/m, 'it says what it is' );
        like( $$outk, qr/^  would delete mailing $draft_id \(OOMX1234 Draft only\)$/m, 'a draft it would delete' );
        like( $$outk, qr/^  would cancel mailing $queued_id \(OOMX1234 Queued\)$/m, 'a queued mailing it would cancel' );
        like( $$outk, qr/^  would delete mailing $queued_id \(OOMX1234 Queued\)$/m, 'and delete' );
        like( $$outk, qr/^  would archive mailing $sent_id \(OOMX1234 Autumn\)$/m, 'a sent one it would archive' );
        like( $$outk, qr/^  would keep mailing $sent_id \(OOMX1234 Autumn\): done: the record of what went out/m, 'and what stays' );
        like( $$outk, qr/^  would unblacklist x\.oomx1234\@example\.com$/m, 'a blacklist row' );
        like( $$outk, qr/^  would unblacklist nobody\.oomx1234\@example\.com$/m, 'one with no contact' );
        like( $$outk, qr/^  would revert \S+-mailing\.subscribe \(mailing\.subscribe\)$/m, 'the revert, by run' );
        like( $$outk, qr/^      list \d+ "OOMX1234 News"$/m, 'and the list it would undo, by id and name' );
        like( $$outk, qr/^      contacts 1 "alex\@example\.com" \(made by this run\) 2 "blake\@example\.com" \(made by this run\) 3 /m, 'the contacts a run made, by id and address, in id order' );
        like( $$outk, qr/^      tags 1 "newsletter" \(made by this run\) 2 "trade" \(made by this run\)$/m, 'the tags a run made that carry no stamp, marked' );
        like( $$outk, qr/^  would delete contact x\.oomx1234\@example\.com outright/m, 'what is deleted outright' );
        like( $$outk, qr/^  would delete list $orphan \(OOMX1234 Orphans\) outright/m, 'a list nobody made through subscribe' );
        like( $$outk, qr{^  catcher at http://catcher\.test: would remove (\d+) mail\(s\) whose subject or recipient carries 'OOMX1234':$}m, 'the catcher\'s mails that match' );
        like( $$outk, qr/^    \d+\s+OOMX1234 Autumn$/m, 'by subject' );
        is_deeply( { map { $_ => scalar @{ rows($_) } } qw(mailing.mailing mailing.list mailing.contact mail.blacklist) }, $before, 'nothing in the fake Odoo changed' );
        is( scalar( () = $t->{runs}->list ), $nruns, 'and no run was recorded' );
        ok( !$tk->{http}{requests}, 'and nothing was deleted from the catcher' );
        is( $tk->result->{then}[0], 'oom-mailshot cleanup --conf /etc/ops.conf --stamp OOMX1234 --yes', 'it ends with the command that does it' );
        ok( $tk->result->{check} && @{ $tk->result->{would} } > 6, '--json carries the list' );
        # reading a revert plan's records leaves the plan as it was (a slice under grep once added keys to the before-image)
        {
            my ($sub_run) = $t->_subscribe_runs($stamp);
            my ( undef, $rplan ) = $t->_revert_of($sub_run);
            my $json = JSON::PP->new->canonical;
            my $snap = $json->encode( $rplan->changes );
            Odoo::Tools::Mailshot::_revert_records( $rplan, $stamp );
            is( $json->encode( $rplan->changes ), $snap, 'listing the records does not touch the plan' );
        }
        # the plan-only mode without --yes prints the same listing, then refuses
        my ( $tn, $outn ) = tool( conf => { approval => 'required' } );
        my $e = caught { $tn->cleanup( stamp => $stamp ) };
        ok( $e && $e->code eq 'needs-approval' && $e->fix =~ /--yes/, 'without --yes and without --check it refuses needs-approval' );
        like( $$outn, qr/^cleanup \(not approved\): what a cleanup of the stamp 'OOMX1234' would do/m, 'after listing what is at stake' );
        like( $$outn, qr/^  would archive mailing $sent_id /m, 'the same listing' );
    }

    my $caught_before = scalar grep { index( lc $_->{subject}, lc $stamp ) >= 0 } map { +{ subject => $_->{subject} } } @{ $fx->{tested} };
    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' );
    my $d = $tc->result;
    # items 5 and 15: the removed block names records; the catcher's mails of the stamp go too
    like( $$outc, qr/^removed:\n(?:  .*\n|    .*\n)*  revert \S+-mailing\.subscribe\n    list \d+ "OOMX1234 News"\n    contacts 1 "alex\@example\.com" \(made by this run\) .*\n    tags 1 "newsletter" \(made by this run\) 2 "trade" \(made by this run\)\n/m, 'removed: names the revert\'s lists, contacts and tags by id and name' );
    is( scalar @{ $d->{removed_records}[0]{records} }, 1 + 5 + 2, '--json lists the records too' );
    like( $$outc, qr/^catcher: removed (\d+)$/m, 'the catcher\'s mails of the stamp are removed' );
    ok( $d->{catcher}{removed} > 0 && @{ $d->{catcher}{subjects} }, 'and counted, with their subjects, in --json' );
    is( scalar @{ $tc->{http}{requests} }, 1, 'by one DELETE' );
    is( $tc->{http}{requests}[0][0], 'DELETE', 'a DELETE' );
    like( $tc->{http}{requests}[0][1], qr{^http://catcher\.test/api/v1/messages\z}, 'of the messages' );
    my $gone_ids = JSON::PP::decode_json( $tc->{http}{requests}[0][2]{content} )->{IDs};
    is( scalar @$gone_ids, $d->{catcher}{removed}, 'naming exactly the ids it listed' );
    ok( !by( 'mailing.mailing', id => $draft_id ), 'the draft is deleted' );
    ok( !by( 'mailing.mailing', id => $queued_id ), 'the queued mailing is cancelled and deleted' );
    my $kept = $fake->record( 'mailing.mailing', $sent_id );
    ok( $kept, 'the sent mailing is still there' );
    ok( !$kept->{active}, 'archived' );
    is( scalar( () = grep { $_->{mass_mailing_id} == $sent_id } @{ rows('mailing.trace') } ), 5, 'with its traces' );
    is( scalar @{ rows('mailing.list') }, 1, 'the stamped list is gone (the other list stays)' );
    is( $fake->record( 'mailing.list', $other )->{name}, 'Keep me', 'untouched' );
    ok( !( grep { $_->{email_normalized} =~ /example\.com/ && $_->{name} ne 'Stamped' } @{ rows('mailing.contact') } ), 'the contacts the subscribe run made are gone' );
    my $bld = by( 'mail.blacklist', email => "x.\L$stamp\E\@example.com" );
    ok( $bld && !$bld->{active}, 'the blacklist row is archived (the unblacklist)' );
    like( $$outc, qr/removed:.*delete mailing $draft_id/s, 'removed lists the draft' );
    like( $$outc, qr/^applied \S+-revert: ok, undone \d+, verified \d+, not verified 0 \(undo-create \d+/m, 'a revert prints its counts and buckets as a delete does' );
    like( $$outc, qr/stayed:.*mailing $sent_id .*the record of what went out/s, 'stayed says why the sent mailing stays' );
    ok( !by( 'mailing.contact', name => 'Stamped' ), 'the contact no run of this registry made is deleted outright' );
    like( $$outc, qr/removed:.*delete contact x\.oomx1234\@example\.com outright/si, 'and the report names it as deleted outright' );
    my $nb = by( 'mail.blacklist', email => "nobody.\L$stamp\E\@example.com" );
    ok( $nb && !$nb->{active}, 'a stamped blacklist row with no contact is taken off too' );
    like( $$outc, qr/unblacklist nobody\.oomx1234\@example\.com/i, 'and the report says so' );
    ok( !$fake->record( 'mailing.list', $orphan ), 'a stamped list no subscribe run made is deleted outright' );
    like( $$outc, qr/delete list $orphan \(OOMX1234 Orphans\) outright/, 'named in the report' );
    is( scalar( grep { $_->{what} =~ /^mailing $sent_id/ } @{ $d->{stayed} } ), 1, 'the result lists it too' );

    # again: nothing left to do
    my ( $tc2, $outc2 ) = tool();
    is( $tc2->cleanup( stamp => $stamp ), 0, 'a second cleanup is quiet' );
    unlike( $$outc2, qr/removed:\n\s+(?:delete|archive|revert)/, 'and removes nothing' );

    like( caught { tl()->cleanup( stamp => 'ab' ) }->message, qr/fewer than 4/, 'a short stamp is refused' );

    # item 13 of the fourth try-out: nothing to do offers no --yes and refuses nothing
    for my $mode ( [ 'check', check => 1 ], [ 'plain, without approval', ] ) {
        my ( $label, @o ) = @$mode;
        my ( $tn, $outn ) = tool( conf => { approval => 'required' } );
        is( $tn->cleanup( stamp => 'NONE5678', @o ), 0, "cleanup of a stamp that matches nothing ($label) exits 0, no needs-approval" );
        like( $$outn, qr/^  would do nothing$/m, "$label: it says would do nothing" );
        unlike( $$outn, qr/^then:/m, "$label: and offers no then: line" );
        is_deeply( $tn->result->{then}, [], "$label: the result carries no then" );
    }
}

# --- the second try-out: a repeat after a send, a list in use, the fix lines ---------------------------------------
fresh();
{
    my ($t) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    tl()->test( mailing => $id, to => 'me@example.com' );
    tl()->send( mailing => $id, now => 1 );

    # item 3 (0.14), then item 6 (0.15): an approved prepare after the send stops; --new-draft is the second mailing
    my ( $t1, $out1 ) = tool();
    my $stop = caught { $t1->prepare(@args) };
    ok( $stop && $stop->kind eq 'refused' && $stop->code eq 'sent-before', 'an approved prepare after the send is refused sent-before' ) or diag $stop;
    like( $stop->message, qr/^prepare: sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject and these lists/, 'the message is the note' );
    is( $stop->fix, "pass --new-draft to make another mailing under this subject, or oom-mailshot status --conf /etc/ops.conf --mailing $id", 'the fix names --new-draft and the status of that mailing' );
    like( $$out1, qr/^  sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject/m, 'the plan with the note is printed before the refusal' );
    like( $$out1, qr/plan \(not recorded\)/, 'and no run was recorded for it' );
    is( scalar @{ rows('mailing.mailing') }, 1, 'no second mailing was made' );
    is( scalar( grep { $_->{state} eq 'planned' } $t1->{runs}->list( op => 'mailing.create' ) ), 0, 'and no planned run is left behind' );
    {
        # without approval the plan is shown as before, with the note, and nothing is applied
        my ( $tp, $outp ) = tool( conf => { approval => 'required' } );
        is( $tp->prepare(@args), 0, 'without approval the plan is shown (exit 0)' );
        like( $$outp, qr/^  sent before: mailing $id /m, 'with the note' );
        ok( $tp->result->{pending}, 'and stops for a person' );
        is( scalar @{ rows('mailing.mailing') }, 1, 'nothing was applied' );
    }
    my ( $t2, $out2 ) = tool();
    is( $t2->prepare( @args, new_draft => 1 ), 0, '--new-draft applies it' );
    my $new_id = $t2->result->{ids}{mailing};
    ok( $new_id && $new_id != $id, 'and makes a new draft' );
    like( $$out2, qr/^  sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject and these lists; this plan makes a new draft$/m, 'the create plan notes the sent mailing with its state and date' );
    like( $$out2, qr/^ids: .*\n(?:audience: .*\n)?sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject/m, 'prepare prints the note under ids:' );
    like( $$out2, qr{then: oom-mailshot test --conf /etc/ops.conf --mailing $new_id --to}, 'and its then: line is still the test' );
    like( $t2->result->{sent_before}[0], qr/^sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject and these lists; this plan makes a new draft\z/, 'the note is in --json too' );
    # a draft of the same subject is not a sent mailing: the exists hold, as before, and no refusal
    my ( $t3, $out3 ) = tool();
    is( $t3->prepare(@args), 0, 'a prepare that updates the draft is not refused' );
    unlike( $$out3, qr/sent before/, 'a plan that updates a draft carries no sent-before note' );

    # item 8: audience of a list a mailing used leads to that mailing
    my ( $ta, $outa ) = tool();
    is( $ta->audience( list => 'Autumn' ), 0, 'audience of a used list' );
    is( $ta->result->{then}[0], "oom-mailshot status --conf /etc/ops.conf --mailing $new_id", 'ends with status of the newest mailing that uses it' );
    like( $$outa, qr/this list is used by mailing $new_id \(draft\); a new prepare with a subject makes a new draft/, 'and says a new prepare makes a new draft' );
    unlike( $$outa, qr/then: oom-mailshot prepare/, 'not prepare' );
    my ( $tb, $outb ) = tool();
    $tb->prepare( list => 'Fresh List', contacts => $csv, subject => 'Fresh', body => $html );
    my ( $tc, $outc ) = tool();
    $tc->audience( list => $tb->result->{ids}{list} );
    is( $tc->result->{then}[0] =~ /^oom-mailshot status/ ? 1 : 0, 1, 'a list its own prepare made a draft for also leads to status' );
    my ( $td, $outd ) = tool();
    $fake->insert( 'mailing.list', { name => 'Never used' } );
    Odoo::Test::MailingFixture::recompute($fake);
    $td->audience( list => 'Never used' );
    like( $td->result->{then}[0], qr/^oom-mailshot prepare/, 'a list no mailing uses still leads to prepare' );
}

# every then: and fix: line the tool prints names a command that runs: the first word, the subcommand and the
# required options are checked against the two programs' own command lists
{
    my %sub;
    for my $prog (qw(oom-ops oom-mailshot)) {
        my $help = `$^X -Ilib bin/$prog --help 2>&1`;
        $sub{$prog}{$1} = 1 while $help =~ /^  ([a-z][\w-]*)\s{2,}\S/mg;
    }
    my %need = (
        'oom-ops'      => { run => [qw(--conf)], approve => [qw(--conf --plan)], apply => [qw(--conf --plan)], runs => [qw(--conf)], show => [qw(--conf)], withdraw => [qw(--conf --run)], revert => [qw(--conf --journal)], doctor => [qw(--conf)] },
        'oom-mailshot' => { audience => [qw(--conf --list)], prepare => [qw(--conf --list --subject --body)], test => [qw(--conf --mailing)], send => [qw(--conf --mailing)],
            watch => [qw(--conf --mailing)], status => [qw(--conf --mailing)], 'open-check' => [qw(--conf --mailing --email)], 'click-check' => [qw(--conf --mailing --email)], cleanup => [qw(--conf --stamp)] },
    );
    my $runs_ok = Odoo::Ops::Registry->new;
    my $check = sub ( $line, $where, $quiet = 0 ) {
        return 1 if $line !~ /^oom-(?:ops|mailshot)\s/;    # prose fixes ('pass --yes') name no command
        my @w = split ' ', $line;
        my ( $prog, $cmd ) = @w[ 0, 1 ];
        my $ok = $sub{$prog}{$cmd} ? 1 : 0;
        my %have = map { $_ => 1 } grep { /^--[\w-]+\z/ } @w;
        if ( !$have{'--help'} ) {
            for my $o ( @{ $need{$prog}{$cmd} // [] } ) { $ok = 0 if !$have{$o} }
        }
        if ( $prog eq 'oom-ops' && $cmd =~ /^(?:run|describe)\z/ && @w > 2 && $w[2] !~ /^--/ && $w[2] !~ /^</ && $w[2] !~ /\.\.\./ ) {
            $ok = 0 if !eval { $runs_ok->class_for( $w[2] ); 1 };
        }
        diag("$where: '$line' does not name a command that runs") if !$ok && !$quiet;
        return $ok;
    };
    my @lines;
    fresh();
    my ($t) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    my @provoked = (
        sub { tl()->status( mailing => 99999 ) },
        sub { tl()->status( mailing => 'abc' ) },
        sub { tl()->audience( list => 'No such list' ) },
        sub { tl()->send( mailing => $id, now => 1 ) },
        sub { tl()->open_check( mailing => $id, email => 'a@example.com' ) },
        sub { tl()->status() },
        sub { tl()->watch( mailing => $id, until => 'never' ) },
        sub { tl( conf => { mailcatcher => undef } )->open_check( mailing => $id, email => 'a@example.com' ) },
        sub { tl()->test( mailing => $id ) },
        sub { tl()->click_check( mailing => $id, email => 'a@example.com' ) },
        sub { tl()->open_check( mailing => $id, email => 'nobody@example.com' ) },
    );
    for my $p (@provoked) {
        my $e = caught { $p->() };
        push @lines, $e->fix if $e && blessed($e) && defined $e->fix;
    }
    my ($tt) = tool();
    $tt->status( mailing => $id );
    push @lines, @{ $tt->result->{then} };
    ($tt) = tool();
    $tt->audience( list => 'Autumn' );
    push @lines, @{ $tt->result->{then} };
    ($tt) = tool();
    $tt->test( mailing => $id, to => 'me@example.com' );
    push @lines, @{ $tt->result->{then} };
    ($tt) = tool();
    $tt->cleanup( stamp => 'Autumn', check => 1 );
    push @lines, @{ $tt->result->{then} };
    cmp_ok( scalar(@lines), '>=', 8, 'the provoked errors and the then: lines gave lines to parse' );
    my $bad = grep { !$check->( $_, 'tool' ) } @lines;
    is( $bad, 0, 'every then: and fix: line the tool prints names a command that runs' );
    ok( scalar( grep { /^oom-ops run mailing\.status --conf \/etc\/ops\.conf lists the mailings\z/ } @lines ) >= 2, 'and the no-mailing fix is among them' );
    # the checker itself rejects a line that cannot run
    ok( !$check->( 'oom-mailshot status --conf C', 'probe', 1 ), 'a line that omits a required option (status without --mailing) is rejected' );
    ok( !$check->( 'oom-ops frobnicate --conf C', 'probe', 1 ), 'and one with a subcommand that does not exist' );
    ok( !$check->( 'oom-ops run mailing.nope --conf C', 'probe', 1 ), 'and one naming an operation that does not exist' );
}

# --- --keep-sent -------------------------------------------------------------------------------------------------------------------------------------
fresh();
{
    my %own = ( list => 'KEEP9876 News', subject => 'KEEP9876 Autumn', body => $html, contacts => $csv );
    my ($t) = tool();
    $t->prepare(%own);
    my $id = $t->result->{ids}{mailing};
    tl()->test( mailing => $id, to => 'me@example.com' );
    tl()->send( mailing => $id, now => 1 );
    my ( $tc, $outc ) = tool();
    $tc->cleanup( stamp => 'KEEP9876', keep_sent => 1 );
    ok( $fake->record( 'mailing.mailing', $id )->{active}, '--keep-sent leaves the sent mailing live' );
    like( $$outc, qr/kept live \(--keep-sent\)/, 'and says so' );
}

# --- the third try-out (0.15): the test address is named, one line for a bad value ----------------------------------------------------
fresh();
{
    my ($t) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    my ( $tn, $outn ) = tool();
    my $e = caught { $tn->test( mailing => $id ) };
    ok( $e && $e->kind eq 'usage' && $e->message eq 'test: --to is required: name the address the test mail goes to', 'item 1: test without --to is a usage error' ) or diag $e;
    is( $e->fix, "oom-mailshot test --conf /etc/ops.conf --mailing $id --to <address>, or --to me for the connected user's own address", 'the fix names --to <address> and --to me' );
    is( scalar @{ $fx->{tested} // [] }, 0, 'and nothing was sent' );
    ok( caught { tl()->test( mailing => $id, to => '  ' ) }, 'a blank --to is the same refusal' );
    my ( $tm, $outm ) = tool();
    is( $tm->test( mailing => $id, to => 'me' ), 0, '--to me sends on purpose' );
    like( $$outm, qr/^   to tester\@ours\.example \(the connected user\)$/m, 'and the line printed says whose address it is' );
    is( $fx->{tested}[-1]{to}, 'tester@ours.example', 'the connected user\'s address was mailed' );
    is( $tm->result->{to}, 'tester@ours.example', 'it is in --json too' );
    my ( $ta, $outa ) = tool();
    $ta->test( mailing => $id, to => 'a@example.com' );
    unlike( $$outa, qr/the connected user/, 'a named address is not described as the connected user' );

    # the bin: a refusal is exit 2 with a fix line (nothing reads Odoo before it)
    my $f = "$tmp/bare.conf";
    open my $fh, '>', $f or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = l\nrecords_dir = x\nruns_dir = $tmp/barer\n" =~ s/records_dir = x\n//r;
    close $fh;
    my $out = `$^X -Ilib bin/oom-mailshot test --conf $f --mailing 3 2>&1`;
    is( $? >> 8, 2, 'bin: test with no --to is exit 2' );
    like( $out, qr/\Aoom-mailshot: usage: test: --to is required: name the address the test mail goes to\nfix: oom-mailshot test --conf \Q$f\E --mailing 3 --to <address>, or --to me for the connected user's own address\n\z/, 'printed as one line and its fix' ) or diag $out;
}
{
    # item 3: Getopt's warning and the synopsis become one line, for every numeric option of every command
    my %cases = (
        'test --mailing abc --to a@x.example'  => 'test: mailing must be a number, got abc',
        'test -m abc --to a@x.example'         => 'test: mailing must be a number, got abc',
        'send --mailing 3x'                    => 'send: mailing must be a number, got 3x',
        'send --mailing 3 --max lots'          => 'send: max must be a number, got lots',
        'watch --mailing 3 --timeout soon'     => 'watch: timeout must be a number, got soon',
        'watch --mailing 3 --interval x'       => 'watch: interval must be a number, got x',
        'audience --list L --limit many'       => 'audience: limit must be a number, got many',
        'status --mailing x'                   => 'status: mailing must be a number, got x',
        'open-check --mailing x --email a@x.example'  => 'open-check: mailing must be a number, got x',
        'click-check --mailing x --email a@x.example' => 'click-check: mailing must be a number, got x',
        'test --mailing 3 --bogus'             => 'test: unknown option --bogus',
        'test --mailing'                       => 'test: --mailing needs a value',
    );
    for my $c ( sort keys %cases ) {
        my ( $sub, $rest ) = split ' ', $c, 2;
        my $out = `$^X -Ilib bin/oom-mailshot $sub --conf /nonexistent $rest 2>&1`;
        is( $? >> 8, 2, "bin: '$c' is exit 2" );
        is( $out, "oom-mailshot: usage: $cases{$c}\nfix: oom-mailshot " . ( split ' ', $c )[0] . " --help\n", '...with one line and the help named' );
    }
}

# --- ids: the contacts named even when applied earlier (item of the seven sentences) ------------------------------------------------
fresh();
{
    my ($t) = tool();
    $t->prepare(@args);
    my ( $t2, $out2 ) = tool();
    $t2->prepare( @args, subject => 'Autumn again' );
    like( $$out2, qr/^ids: list \d+, contacts 1 2 3 4 5 \(already subscribed\), mailing \d+$/m, 'ids: names the contacts applied by an earlier call' );
    is_deeply( $t2->result->{ids}{contacts_already}, [ 1 .. 5 ], '--json: contacts_already' );
    is_deeply( $t2->result->{ids}{contacts}, [ 1 .. 5 ], 'and contacts holds them all' );
    # a file with one new address: made now, plus the five already there
    open my $in, '<', $csv or die;
    my $five = do { local $/; <$in> };
    close $in;
    open my $fh, '>', "$tmp/six.csv" or die;
    print {$fh} $five, "Fran Example,fran\@example.com,,newsletter\n";
    close $fh;
    my ( $t3, $out3 ) = tool();
    $t3->prepare( list => 'Autumn', contacts => "$tmp/six.csv", subject => 'Autumn six', body => $html );
    like( $$out3, qr/^ids: list \d+, contacts 6, contacts 1 2 3 4 5 \(already subscribed\), mailing \d+$/m, 'a mixed file: the new one and the earlier ones, each said' );
}

# --- watch on a mailing that already holds the state (item 13) ------------------------------------------------------------------
{
    my $id = by( 'mailing.mailing', subject => 'Autumn again' )->{id};
    tl()->test( mailing => $id, to => 'me@example.com' );
    tl()->send( mailing => $id, now => 1 );
    my ( $t, $out ) = tool();
    is( $t->watch( mailing => $id, until => 'done' ), 0, 'watch of a done mailing exits 0' );
    like( $$out, qr/\Amailing $id: done; recipients \d+, expected \d+, sent \d+.*cancelled 0, failed 0 \(already\)\nreached: done\n/, 'it says (already) and reached, with no [+Ns] prefix' );
    unlike( $$out, qr/\[\+/, 'no wait is implied' );
    ok( $t->result->{already}, '--json: already' );
    my ( $t2, $out2 ) = tool();
    is( $t2->watch( mailing => $id, until => 'sent' ), 0, '--until sent too' );
    like( $$out2, qr/\(already\)\nreached: sent\n/, 'the same for sent' );
}

# --- an archived mailing, and the errors in the tool's words (items 2, 16) ------------------------------------------------------------
fresh();
{
    my %own = ( list => 'ARCH4321 News', subject => 'ARCH4321 Autumn', body => $html, contacts => $csv );
    my ($t) = tool();
    $t->prepare(%own);
    my $id = $t->result->{ids}{mailing};
    tl()->test( mailing => $id, to => 'me@example.com' );
    tl()->send( mailing => $id, now => 1 );
    tl()->cleanup( stamp => 'ARCH4321' );
    ok( !$fake->record( 'mailing.mailing', $id )->{active}, 'the sent mailing is archived' );
    my $e = caught { tl()->status( mailing => $id ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'archived', 'status of an archived mailing is refused archived' ) or diag $e;
    is( $e->message, "status: mailing $id is archived; pass --archived to read it", 'in the tool\'s words, naming the flag' );
    is( $e->fix, "oom-mailshot status --conf /etc/ops.conf --mailing $id --archived", 'the fix is the command that works' );
    my ( $ts, $outs ) = tool();
    is( $ts->status( mailing => $id, archived => 1 ), 0, 'status --archived reads it' );
    like( $$outs, qr/mailing $id: done; recipients 0, expected 5, sent 5/, 'with the record of what went out' );
    is( $ts->result->{then}[0], "oom-mailshot status --conf /etc/ops.conf --mailing $id --traces --archived", 'and its then: line keeps the flag' );
    $e = caught { tl()->watch( mailing => $id, until => 'done' ) };
    ok( $e && $e->code eq 'archived' && $e->message =~ /^watch: mailing $id is archived; oom-mailshot status --archived reads it/, 'another command names itself and points at status --archived' ) or diag $e;
    # a missing record names the command that was run, not the primitive
    for my $cmd (qw(test send status watch open-check click-check)) {
        ( my $m = $cmd ) =~ s/-/_/;
        my $err = caught { tl()->$m( mailing => 999999, to => 'a@example.com', email => 'a@example.com' ) };
        ok( $err && $err->kind eq 'refused' && $err->code eq 'unknown-mailing' && $err->message eq "$cmd: no mailing 999999", "$cmd of an unknown mailing: refused/unknown-mailing, '$cmd: no mailing 999999'" ) or diag $err;
        unlike( $err->message, qr/mailing\.(?:status|preview)/, '...and names no operation' );
    }
    # the primitive's own new wording (primitives-3) is kept as it is
    my ($tp) = tool();
    $tp->{cmd} = 'status';
    my $own = $tp->_own( Odoo::Error->new( kind => 'refused', code => 'unknown-mailing', message => 'mailing.status: no mailing 7', fix => 'oom-ops run mailing.status --conf <conf> lists the mailings' ) );
    is( $own->code, 'unknown-mailing', 'a primitive that already refuses unknown-mailing passes through' );
    is( $own->message, 'status: no mailing 7', 'in the tool\'s words' );
}

# --- the stamp that is in the names: plain ids, and --keep-mail, and no catcher ---------------------------------------------------------
fresh();
{
    my $stamp = 'TAGS7777';
    open my $fh, '>', "$tmp/stamped.csv" or die;
    print {$fh} "name,email,company,tags\n", ( map { "Person $_,p$_.\L$stamp\E\@example.com,,\L$stamp\E;trade\n" } 1 .. 2 );
    close $fh;
    my ($t) = tool();
    $t->prepare( list => "$stamp List", contacts => "$tmp/stamped.csv", subject => "$stamp Hello", body => $html );
    my $draft = $t->result->{ids}{mailing};
    tl()->test( mailing => $draft, to => 'me@example.com' );
    my ( $tk, $outk ) = tool();
    $tk->cleanup( stamp => $stamp, check => 1 );
    like( $$outk, qr/^      list \d+ "TAGS7777 List"$/m, 'a list: id and name' );
    like( $$outk, qr/^      contacts 1 2$/m, 'contacts whose address carries the stamp: ids only' );
    like( $$outk, qr/^      tags 1 "tags7777" 2 "trade" \(made by this run\)$/m, 'tags: the stamped one plain, the other marked' );
    my ( $tm, $outm ) = tool();
    is( $tm->cleanup( stamp => $stamp, keep_mail => 1 ), 0, 'cleanup --keep-mail' );
    like( $$outm, qr/^catcher: kept (\d+)$/m, 'says it left the mails' );
    ok( !$tm->{http}{requests}, 'and deleted none' );
    is( $tm->result->{catcher}{kept} > 0 ? 1 : 0, 1, 'in --json' );
    like( $$outm, qr/^    tags 1 "tags7777" 2 "trade" \(made by this run\)$/m, 'the applied block carries the same record lines' );
    # a second cleanup now removes the mail it left
    my ( $tr, $outr ) = tool();
    $tr->cleanup( stamp => $stamp );
    like( $$outr, qr/^catcher: removed (\d+)$/m, 'a later cleanup removes them' );
    # with no catcher in the config the catcher is not mentioned at all
    fresh();
    my ($t0) = tool( conf => { mailcatcher => undef } );
    delete $t0->{config}{mailcatcher};
    $t0->prepare( list => "$stamp List", contacts => "$tmp/stamped.csv", subject => "$stamp Hello", body => $html );
    for my $mode ( [ check => 1 ], [] ) {
        my ( $tz, $outz ) = tool();
        delete $tz->{config}{mailcatcher};
        $tz->cleanup( stamp => $stamp, @$mode );
        unlike( $$outz, qr/catcher/i, 'without a catcher in the config cleanup' . ( @$mode ? ' --check' : '' ) . ' says nothing of one' );
    }
}

# --- click-check (item 11) and the reasons for no mail (item 14) -------------------------------------------------------------------------
fresh();
{
    my ($t) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    # an address on the blacklist before the send gets a cancelled trace and no mail
    $fake->insert( 'mail.blacklist', { email => 'drew@example.com', active => 1 } );
    Odoo::Test::MailingFixture::recompute($fake);
    tl()->test( mailing => $id, to => 'me@example.com' );
    tl()->send( mailing => $id, now => 1 );
    my $e = caught { tl()->click_check( mailing => $id, email => 'alex@example.com' ) };
    ok( $e && $e->code eq 'no-tracked-link' && $e->kind eq 'refused', 'a mailing with no tracked link is refused no-tracked-link' ) or diag $e;
    like( $e->message, qr/^mailing $id has no tracked link/, 'saying so' );
    $fake->insert( 'link.tracker', { mass_mailing_id => $id, url => 'https://example.com/autumn', short_url => 'https://odoo.example/r/AbC', count => 0 } );
    $fake->insert( 'link.tracker', { mass_mailing_id => $id, url => 'https://example.com/winter', short_url => 'https://odoo.example/r/WxY', count => 0 } );

    $e = caught { tl()->click_check( mailing => $id, email => 'nobody@example.com' ) };
    ok( $e && $e->code eq 'not-recipient' && $e->message eq "nobody\@example.com is not a recipient of mailing $id: no trace", 'an address with no trace is not-recipient' ) or diag $e;
    $e = caught { tl()->click_check( mailing => $id, email => 'drew@example.com' ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'no-mail' && $e->message eq "mailing $id made no mail for drew\@example.com: its trace is cancel (blacklisted)", 'a cancelled trace says why' ) or diag $e;
    $e = caught { tl()->open_check( mailing => $id, email => 'drew@example.com' ) };
    ok( $e && $e->code eq 'no-mail' && $e->message =~ /its trace is cancel \(blacklisted\)/, 'open-check says the same for it' ) or diag $e;
    $e = caught { tl()->click_check( mailing => $id, email => 'alex@example.com', link => 'https://example.com/nowhere' ) };
    ok( $e && $e->code eq 'no-tracked-link' && $e->message =~ /no tracked link https:\/\/example\.com\/nowhere \(it has: https:\/\/example\.com\/autumn, https:\/\/example\.com\/winter\)/, '--link that is not one of them is refused naming them' ) or diag $e;

    my ( $tc, $outc ) = tool( instance_http => FakeInstance->new( fake => $fake ) );
    is( $tc->click_check( mailing => $id, email => 'alex@example.com' ), 0, 'click-check exits 0 when clicked moves' ) or diag $$outc;
    like( $tc->{instance_http}{gets}[0], qr{^https://odoo\.example/r/AbC/m/\d+\z}, 'it GETs <short_url>/m/<trace id> through the instance, the first link' );
    like( $$outc, qr{followed the tracked link https://example\.com/autumn for the trace of alex\@example\.com \(trace \d+\) through https://odoo\.example: HTTP 301}, 'says what it followed' );
    like( $$outc, qr/^clicked: 0 -> 1$/m, 'and the counter moving' );
    like( $$outc, qr/^that recipient's trace: open, clicked 2026-10-15 12:06:00, opened 2026-10-15 12:06:00$/m, 'and the trace' );
    like( $$outc, qr/^a click also marks the trace opened: opened 0 -> 1$/m, 'and that opened moved too' );
    ok( $tc->result->{also_opened}, '--json: also_opened' );
    my ($count) = map { $_->{count} } grep { $_->{short_url} =~ /AbC/ } values %{ $fake->{data}{'link.tracker'} };
    is( $count, 1, 'Odoo\'s link tracker counted it' );
    my ($tl) = tool( instance_http => FakeInstance->new( fake => $fake ) );
    is( $tl->click_check( mailing => $id, email => 'blake@example.com', link => 'https://example.com/winter' ), 0, '--link picks the second' );
    like( $tl->{instance_http}{gets}[0], qr{/r/WxY/m/\d+\z}, 'and follows it' );
    my ($ts) = tool( instance_http => FakeInstance->new( fake => $fake ) );
    is( $ts->click_check( mailing => $id, email => 'alex@example.com' ), 1, 'the same recipient again: the counter does not move, exit 1' );
    # the GET failing names the status and where the CA comes from
    my ($tf) = tool( instance_http => FakeInstance->new( fake => $fake, click_status => 599 ) );
    $e = caught { $tf->click_check( mailing => $id, email => 'casey@example.com' ) };
    ok( $e && $e->kind eq 'transport' && $e->code eq 'click-failed' && $e->message =~ /^click-check: GET https:\/\/odoo\.example\/r\/AbC\/m\/\d+ failed: HTTP 599/, 'a failed GET is transport/click-failed naming the status' ) or diag $e;
    like( $e->fix, qr/trusts the CA in its ssl_ca_file/, 'and the CA the config names' );
    $e = caught { tl()->click_check( mailing => $id ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /click-check needs --email/, 'no --email is a usage error' );
    # no catcher is needed
    my ($tz) = tool( instance_http => FakeInstance->new( fake => $fake ) );
    delete $tz->{config}{mailcatcher};
    is( $tz->click_check( mailing => $id, email => 'emery@example.com' ), 0, 'click-check works with no catcher in the config' );
}

# --- a tags column for a user who may not create tags (docs/specs/mailing-7.md item 2) --------------------------------------------
# The eighth try-out: prepare failed on tag-create after the list was made. Now the rows that need a new tag are held at
# plan time, the others are linked to the tags that exist, and nothing fails.
{
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( operator => 1, series => $ENV{OOM_MAILING_FAKE_SERIES} // 16 );
    $fx->{now} = stamp($T);
    $fake->insert( 'res.partner.category', { name => 'newsletter' } );
    my ( $t, $out ) = tool();
    is( $t->prepare( list => 'Held tags', contacts => $csv, subject => 'Tags news', body => $html ), 0, 'tags: a prepare whose tag cannot be made is held, not failed (exit 0)' ) or diag $$out;
    unlike( $$out, qr/FAILED/, 'no change failed' );
    like( $$out, qr/^held: 2 tag-not-allowed \(alex\@example\.com, casey\@example\.com\)$/m, 'the two rows that need the tag trade are held, with their addresses' );
    like( $$out, qr/^  alex\@example\.com names the tag 'trade', which does not exist: this user may not create partner tags \(Odoo's access check says no\): make the tag with a config that may, or leave the tags column empty$/m, 'each with the reason the hold wrote' );
    is( scalar @{ $t->result->{ids}{contacts} }, 3, 'the three rows whose tag exists are subscribed' );
    is( scalar( grep { $_->{name} eq 'trade' } @{ rows('res.partner.category') } ), 0, 'and no tag was made' );
    ok( $t->result->{ids}{mailing}, 'the mailing was made' );
}

# --- as a mailing operator: no ir.model.data, ir.cron or outgoing-server rights (docs/specs/mailing-4.md) ----------------------------
# The marketing filing: for a user who is not an access-rights administrator, status by id and test faulted on the
# queue_due lookup. The fake refuses those models (and the field over account.move) to this user; the tool runs.
{
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( operator => 1, series => $ENV{OOM_MAILING_FAKE_SERIES} // 16 );
    $fx->{now} = stamp($T);
    # the file the guide's example uses, without its tags column: an operator may not make a tag (docs/specs/mailing-7.md item 2)
    open my $nt, '>', "$tmp/notags.csv" or die;
    print {$nt} "name,email,company\nAlex Example,alex\@example.com,Example Garden Centre\nBlake Example,blake\@example.com,Example Nurseries\nCasey Example,casey\@example.com,\nDrew Example,drew\@example.com,Example Landscapes\nEmery Example,emery\@example.com,\n";
    close $nt;
    my @oargs = ( list => 'Autumn', contacts => "$tmp/notags.csv", subject => 'Autumn news', body => $html );
    my ($t) = tool();
    is( $t->prepare(@oargs), 0, 'operator: prepare works' );
    my $id = $t->result->{ids}{mailing};

    my ( $tt, $outt ) = tool();
    is( $tt->test( mailing => $id, to => 'me@example.com' ), 0, 'operator: test works (it reads the mailing\'s status, which no longer needs ir.model.data)' ) or diag $$outt;
    like( $$outt, qr/subject: caught/, 'and shows the mail' );
    like( $$outt, qr{^then: oom-mailshot send --conf /etc/ops\.conf --mailing $id$}m, 'operator: the test names send' );
    ok( !exists $tt->result->{send_now}, 'and --json carries no send_now' );

    my ( $ts, $outs ) = tool();
    is( $ts->send( mailing => $id ), 0, 'operator: send queues' ) or diag $$outs;
    is( $fake->record( 'mailing.mailing', $id )->{state}, 'in_queue', 'in_queue' );
    like( $$outs, qr/next scheduled call not readable by this user \(ir\.model\.data needs Administration\/Access Rights\)/, 'the plan says the next cron call is not readable, and carries on' );

    my ( $tw, $outw ) = tool( on_sleep => sub ($vt) { Odoo::Test::MailingFixture::_send( $fake, $id ) if $vt >= 3 } );
    is( $tw->watch( mailing => $id, until => 'done', timeout => 30, interval => 3 ), 0, 'operator: watch reaches done' ) or diag $$outw;
    like( $$outw, qr/mailing $id: done; recipients 5, expected 5, sent 5/, 'with the counters' );

    my ( $tst, $outst ) = tool();
    is( $tst->status( mailing => $id, traces => 1, queue => 1 ), 0, 'operator: status by id, with traces and queue' ) or diag $$outst;
    like( $$outst, qr/mailing $id: done;/, 'prints the counters' );
    like( $$outst, qr/mail queue: queue not readable by this user \(mail\.mail needs Administration\/Settings\)/, 'and says the mail queue is not readable, in the place the queue would be' );
    my ( $tj, $outj ) = tool( json => 1 );
    $tj->status( mailing => $id );
    my $row = JSON::PP::decode_json($$outj)->{mailing};
    is( $row->{state}, 'done', 'status --json reads the mailing' );

    my $to = ( map { $_->{email_normalized} } grep { $_->{email_normalized} } @{ rows('mailing.contact') } )[0];
    my ( $to2, $outo ) = tool();
    is( $to2->open_check( mailing => $id, email => $to ), 0, 'operator: open-check works' ) or diag $$outo;
    # item 1: send --now as the operator. The send is made; the push reads mail.mail, which Odoo refuses, and that is not a failure.
    {
        my ($t2) = tool();
        $t2->prepare( @oargs[ 0 .. 3 ], subject => 'Second news', body => $html );
        my $id2 = $t2->result->{ids}{mailing};
        tl()->test( mailing => $id2, to => 'me@example.com' );
        my ( $tn, $outn ) = tool();
        is( $tn->send( mailing => $id2, now => 1 ), 0, 'operator: send --now is applied, exit 0' ) or diag $$outn;
        is( $fake->record( 'mailing.mailing', $id2 )->{state}, 'done', 'the mailing was sent' );
        unlike( $$outn, qr/FAILED/, 'and nothing is reported as failed' );
        like( $$outn, qr/^applied \S+mailing\.send\S*: done 1, verified 0, not verified 1$/m, 'the change is done but not verified' );
        like( $$outn, qr/^   note: the push of the mails left outgoing not readable by this user \(mail\.mail needs Administration\/Settings\)/m, 'with a note naming mail.mail and its group' );
        my ($run) = grep { $_->{op} eq 'mailing.send' && ( $_->{params}{mailing} // 0 ) == $id2 } $tn->{runs}->list;
        is( $run && $run->{state}, 'applied', 'the run reads applied' );
        is( $run && $run->{result}{counts}{failed}, 0, 'with no failed change' ) or diag explain $run;
        # Odoo refusing the send itself is the change's failure
        my $id3;
        {
            my ($t3) = tool();
            $t3->prepare( @oargs[ 0 .. 3 ], subject => 'Third news', body => $html );
            $id3 = $t3->result->{ids}{mailing};
            tl()->test( mailing => $id3, to => 'me@example.com' );
        }
        $fake->{fail}{'mailing.mailing.action_send_mail'} = Odoo::Error->new( kind => 'fault', message => "You are not allowed to access 'Mass Mailing' (mailing.mailing) records.", fault_class => 'odoo.exceptions.AccessError' );
        my ( $tf, $outf ) = tool();
        is( $tf->send( mailing => $id3, now => 1 ), 3, 'a send Odoo refuses is the change failed, exit 3' );
        like( $$outf, qr/^   FAILED send send:mailing $id3: /m, 'and says FAILED' );
        like( $$outf, qr/^   fix: remove the cause, then plan the rest: oom-ops resume --journal \S+ --conf \/etc\/ops\.conf$/m, 'with the fix line oom-ops apply prints' );
        like( $$outf, qr/^then: oom-ops resume --conf \/etc\/ops\.conf --journal \S+$/m, 'and the way on as a then: line' );
        delete $fake->{fail}{'mailing.mailing.action_send_mail'};
    }

    is_deeply( [ grep { /^mailing\./ } @{ $fake->fieldless } ], [], 'and no read of the pack let Odoo choose its fields' );
}

# --- the seventh try-out, item 12: prepare says what it held ----------------------------------------------------------------------------------
fresh();
{
    open my $cf, '>', "$tmp/held.csv" or die;
    print {$cf} "name,email\nAnn,ann\@example.com\nBea,bea\@example.com\nCid,t7-1016-c\@example.com\n";
    close $cf;
    $fake->insert( 'mail.blacklist', { email => 't7-1016-c@example.com', active => 1 } );
    my ( $t, $out ) = tool();
    is( $t->prepare( list => 'T7 List', contacts => "$tmp/held.csv", subject => 'T7 news', body => $html ), 0, 'a held row is not a failure: prepare exits 0' );
    like( $$out, qr/^held: 1 blacklisted \(t7-1016-c\@example\.com\)\n  t7-1016-c\@example\.com is on the blacklist: Odoo never mails it, so subscribing it would only look done; run mailing\.blacklist mode=remove first if that is wanted$/m, 'prepare names the held kind, its count and address, then the reason the hold wrote' );
    like( $$out, qr/^held: .*\n(?:.*\n)*?ids: list \d+, contacts \d+ \d+, mailing \d+$/m, 'before the ids line' );
    my $h = $t->result->{held};
    is_deeply( [ map { @$_{qw(kind count addresses)} } @$h ], [ 'blacklisted', 1, ['t7-1016-c@example.com'] ], '--json carries it as held' );
    is( scalar @{ $t->result->{ids}{contacts} }, 2, 'and the list has the two contacts' );
    my ( $t2, $out2 ) = tool();
    $t2->prepare( list => 'Clean List', contacts => $csv, subject => 'Clean news', body => $html );
    unlike( $$out2, qr/^held:/m, 'a prepare that held nothing prints no held line' );
    ok( !exists $t2->result->{held}, 'and --json has no held' );
}

# --- the seventh try-out, item 14: cleanup finds a subscribe run by what it touched --------------------------------------------------------------
fresh();
{
    my $stamp = 'OOMY9876';
    my $lid = $fake->insert( 'mailing.list', { name => "$stamp List" } );
    open my $cf, '>', "$tmp/touch.csv" or die;
    print {$cf} "name,email\nPat,oomy9876-c\@example.com\n";
    close $cf;
    # the run names the list by id, so the stamp is nowhere in its parameters
    my ($t) = tool();
    $t->_step( 'contacts', 'mailing.subscribe', { list => $lid, rows => "$tmp/touch.csv" } );
    my ($run) = $t->{runs}->list( op => 'mailing.subscribe', state => 'applied' );
    ok( $run && $run->{params}{list} !~ /oomy9876/i, 'the subscribe run carries no stamp in its parameters' );
    $fake->insert( 'mailing.contact', { name => 'By hand', email => 'oomy9876-d@example.com' } );

    my ( $tk, $outk ) = tool( conf => { approval => 'required' } );
    is( $tk->cleanup( stamp => $stamp, check => 1 ), 0, 'cleanup --check exits 0' );
    like( $$outk, qr/^  would revert \S+-mailing\.subscribe \(mailing\.subscribe\)$/m, 'it finds the run by the records it touched' );
    unlike( $$outk, qr/contact oomy9876-c\@example\.com/, 'and does not delete the contact the run made outright' );
    like( $$outk, qr/^  would delete contact oomy9876-d\@example\.com outright \(no revert of this cleanup undoes it\)$/m, 'a contact no run touched: the reason says so' );

    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' );
    like( $$outc, qr/^removed:\n(?:.*\n)*?  revert \S+-mailing\.subscribe\n/m, 'the run is reverted like the others' );
    ok( !by( 'mailing.contact', email => 'oomy9876-c@example.com' ), 'the contact it made is gone' );
    ok( !by( 'mailing.contact', email => 'oomy9876-d@example.com' ), 'and the one by hand' );
}

# --- the eighth try-out, items 3, 4 and 8: a failed apply says what to do; cleanup after a failed prepare -------------------------------------
fresh();
{
    my $stamp = 'OOMT8001';
    open my $cf, '>', "$tmp/t8.csv" or die;
    print {$cf} "name,email,tags\nPat,oomt8001-a\@example.com,$stamp\nQuin,oomt8001-b\@example.com,$stamp\n";
    close $cf;
    open my $cn, '>', "$tmp/t8-notags.csv" or die;
    print {$cn} "name,email\nPat,oomt8001-a\@example.com\nQuin,oomt8001-b\@example.com\n";
    close $cn;
    # the try-out's first prepare: the tag is refused after the list was made
    $fake->{fail}{'res.partner.category.create'} = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError',
        message => "You are not allowed to create 'Partner Tags' (res.partner.category) records." );
    my ( $tp, $outp ) = tool();
    is( $tp->prepare( list => "$stamp List", contacts => "$tmp/t8.csv", subject => "$stamp news", body => $html ), 3, 'a prepare whose tag is refused exits 3' );
    like( $$outp, qr/^   FAILED tag-create tag:/m, 'it says FAILED' );
    like( $$outp, qr{^   fix: remove the cause, then plan the rest: oom-ops resume --journal \S+/journal\.jsonl --conf /etc/ops\.conf$}m, 'with the fix line oom-ops apply prints (item 3)' );
    like( $$outp, qr{^then: oom-ops resume --conf /etc/ops\.conf --journal \S+/journal\.jsonl$}m, 'and the way on' );
    is_deeply( [ map { $_->{op} } grep { $_->{state} eq 'partly-applied' } $tp->{runs}->list ], ['mailing.subscribe'], 'the run reads partly-applied' );
    my $lid = by( 'mailing.list', name => "$stamp List" )->{id};
    ok( $lid, 'and the list it made is there' );
    delete $fake->{fail}{'res.partner.category.create'};

    # the try-out's way on: the same prepare with an empty tags column, two mailings, both sent
    my ($t2) = tool();
    $t2->prepare( list => "$stamp List", contacts => "$tmp/t8-notags.csv", subject => "$stamp news", body => $html );
    my $m1 = $t2->result->{ids}{mailing};
    tl()->test( mailing => $m1, to => 'me@example.com' );
    tl()->send( mailing => $m1, now => 1 );
    my ($t3) = tool();
    $t3->prepare( list => "$stamp List", contacts => "$tmp/t8-notags.csv", subject => "$stamp news", body => $html, new_draft => 1 );
    my $m2 = $t3->result->{ids}{mailing};
    tl()->test( mailing => $m2, to => 'me@example.com' );
    tl()->send( mailing => $m2 );

    my ( $tk, $outk ) = tool( conf => { approval => 'required' } );
    is( $tk->cleanup( stamp => $stamp, check => 1 ), 0, 'cleanup --check exits 0' );
    like( $$outk, qr/^  would revert \S+-mailing\.subscribe \(mailing\.subscribe\)$/m, 'it finds the partly-applied run by what it touched' );
    like( $$outk, qr/^      list $lid "\Q$stamp\E List"$/m, 'and the list it made' );
    unlike( $$outk, qr/delete list $lid/, 'the list is not announced as deleted outright' );
    unlike( $$outk, qr/would hold list/, 'and nothing is held' );

    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' ) or diag $$outc;
    ok( !by( 'mailing.list', name => "$stamp List" ), 'the list is gone' ) or diag $$outc;
    unlike( $$outc, qr/^stayed:\n  list/m, 'and nothing says it stayed' );
    is( $fake->record( 'mailing.mailing', $m1 )->{active}, 0, 'the sent mailing is archived, kept' );
}

fresh();
{
    my $stamp = 'OOMT8002';
    my $mk = sub (%v) { $fake->insert( 'mailing.mailing', { state => 'done', active => 1, mailing_model_id => 1, write_date => stamp($T), body_html => '<p>x</p>', %v } ) };
    # two lists no run made, each named by a sent mailing the cleanup archives; one is also named by a mailing without the stamp
    my $lone = $fake->insert( 'mailing.list', { name => "$stamp Lone" } );
    my $m1 = $mk->( subject => "$stamp sent", contact_list_ids => [$lone] );
    my $shared = $fake->insert( 'mailing.list', { name => "$stamp Shared" } );
    my $m2 = $mk->( subject => "$stamp also sent", contact_list_ids => [$shared] );
    my $m3 = $mk->( subject => 'Somebody else\'s mailing', contact_list_ids => [$shared] );
    Odoo::Test::MailingFixture::recompute($fake);

    my ( $tk, $outk ) = tool( conf => { approval => 'required' } );
    is( $tk->cleanup( stamp => $stamp, check => 1 ), 0, 'check exits 0' );
    like( $$outk, qr/^  would delete list $lone \(\Q$stamp\E Lone\) outright \(no revert of this cleanup undoes it\)$/m, 'check: a list no run made is planned for deletion' ) or diag $$outk;
    like( $$outk, qr/^  would delete list $shared \(\Q$stamp\E Shared\) outright \(no revert of this cleanup undoes it\)$/m, 'check: so is the other, with no prediction of Odoo\'s answer' );
    unlike( $$outk, qr/would hold|in-use/, 'check: nothing is predicted held' );
    ok( !exists $tk->result->{would_hold}, 'and --json has no would_hold' );
    ok( by( 'mailing.list', name => "$stamp Lone" ), 'check changed nothing' );

    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 1, 'cleanup exits 1: mailing.delete held the lists' ) or diag $$outc;
    is( $fake->record( 'mailing.mailing', $m1 )->{active}, 0, 'the sent mailing is archived, as the rest of the cleanup goes on' );
    ok( by( 'mailing.list', name => "$stamp Lone" ), 'the list an archived mailing names stays' );
    ok( by( 'mailing.list', name => "$stamp Shared" ), 'and so does the other' );
    like( $$outc, qr/^stayed:\n(?:.*\n)*?  delete list $lone \(\Q$stamp\E Lone\) outright .*: in-use: list $lone .* is named by mailing $m1 /m, 'the report gives the hold mailing.delete gave' ) or diag $$outc;
    like( $$outc, qr/in-use: list $shared .*mailing $m3 /m, 'naming the mailing without the stamp' );
    like( $$outc, qr/in-use: list $shared .*mailing $m2 /m, 'and the stamped one' );
    ok( ( grep { $_->{refused} } @{ $tc->result->{stayed} } ), '--json marks them refused' );
}

# The run an operator left is the operator's to revert (a journal is bound to the login that wrote it). With a config that
# is not an administrator's the runner refuses; cleanup prints the refusal and its fix, carries on, and exits 1.
fresh();
{
    my $stamp = 'OOMT8003';
    open my $cf, '>', "$tmp/t83.csv" or die;
    print {$cf} "name,email,tags\nPat,oomt8003-a\@example.com,$stamp\n";
    close $cf;
    $fake->{fail}{'res.partner.category.create'} = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError',
        message => "You are not allowed to create 'Partner Tags' (res.partner.category) records." );
    my ($top) = tool( conf => { login => 'operator@oom.example' } );
    is( $top->prepare( list => "$stamp List", contacts => "$tmp/t83.csv", subject => "$stamp news", body => $html ), 3, 'the operator\'s prepare fails on the tag' );
    delete $fake->{fail}{'res.partner.category.create'};
    my $lid = by( 'mailing.list', name => "$stamp List" )->{id};
    my ($top2) = tool( conf => { login => 'operator@oom.example' } );
    $top2->prepare( list => "$stamp List", subject => "$stamp news", body => $html );
    my $mid = $top2->result->{ids}{mailing};

    my ( $tk, $outk ) = tool( conf => { approval => 'required' } );
    is( $tk->cleanup( stamp => $stamp, check => 1 ), 0, 'cleanup --check as another login exits 0' ) or diag $$outk;
    like( $$outk, qr/^  would keep revert \S+-mailing\.subscribe: journal was written against a different instance than this config$/m, 'it gives the runner\'s refusal' );
    like( $$outk, qr/^      fix: the run was made by operator\@oom\.example: revert it with operator\@oom\.example's config, or with an administrator's config/m, 'and its fix' );
    like( $$outk, qr/^  would delete list $lid \(\Q$stamp\E List\) outright \(no revert of this cleanup undoes it\)$/m, 'and plans the list for deletion' ) or diag $$outk;
    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 1, 'cleanup exits 1: the revert was refused' ) or diag $$outc;
    ok( !by( 'mailing.list', name => "$stamp List" ), 'the list is gone' );
    ok( !by( 'mailing.mailing', subject => "$stamp news" ), 'and the draft' );
    like( $$outc, qr/^stayed:\n(?:.*\n)*?  revert \S+-mailing\.subscribe: journal was written against a different instance than this config\n      fix: the run was made by operator\@oom\.example/m, 'the report says the run stays, with the fix' );
}

# docs/specs/runner-4.md: with an administrator's config the same run is reverted, not kept with its owner's name.
fresh();
{
    my $stamp = 'OOMT8004';
    open my $cf, '>', "$tmp/t84.csv" or die;
    print {$cf} "name,email,tags\nPat,oomt8004-a\@example.com,$stamp\n";
    close $cf;
    $fake->{fail}{'res.partner.category.create'} = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError',
        message => "You are not allowed to create 'Partner Tags' (res.partner.category) records." );
    my ($top) = tool( conf => { login => 'operator@oom.example' } );
    is( $top->prepare( list => "$stamp List", contacts => "$tmp/t84.csv", subject => "$stamp news", body => $html ), 3, 'the operator\'s prepare fails on the tag' );
    delete $fake->{fail}{'res.partner.category.create'};
    my $lid = by( 'mailing.list', name => "$stamp List" )->{id};
    my ($op_run) = grep { $_->{state} eq 'partly-applied' } Odoo::Ops::Runs->new( dir => $runs )->list( op => 'mailing.subscribe' );
    ok( $op_run, 'the operator left a partly-applied run' );

    $fake->{methods}{'res.users.has_group'} = sub ( $fk, $args, $kw ) { ( ref $args->[0] eq '' && $args->[0] eq 'base.group_system' ) ? JSON::PP::true : JSON::PP::false };
    my ( $tk, $outk ) = tool( conf => { approval => 'required' } );
    is( $tk->cleanup( stamp => $stamp, check => 1 ), 0, 'cleanup --check as an administrator exits 0' ) or diag $$outk;
    like( $$outk, qr/^  would revert \Q$op_run->{id}\E \(mailing\.subscribe\)$/m, 'it would revert the operator\'s run' ) or diag $$outk;
    unlike( $$outk, qr/would keep revert/, 'and does not keep it with the owner\'s name' );
    unlike( $$outk, qr/delete list $lid/, 'the list is not deleted outright' );
    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' ) or diag $$outc;
    ok( !by( 'mailing.list', name => "$stamp List" ), 'the list is gone' );
    like( $$outc, qr/this run was applied by operator\@oom\.example; you revert it as an administrator \(tester\)/, 'the plan says whose run it was' ) or diag $$outc;
    unlike( $$outc, qr/^stayed:\n(?:.*\n)*?  revert /m, 'and nothing says the run stays' );
    is( Odoo::Ops::Runs->new( dir => $runs )->get( $op_run->{id} )->{state}, 'reverted', 'the operator\'s run reads reverted' );
    my ($rv) = grep { ( $_->{reverts} // '' ) eq $op_run->{id} } Odoo::Ops::Runs->new( dir => $runs )->list( op => 'revert' );
    is( $rv && $rv->{reverted_for}, 'operator@oom.example', 'the revert\'s run record carries reverted_for' );
    delete $fake->{methods}{'res.users.has_group'};
}

# --- the old name still loads, once warned --------------------------------------------------------------------------------------------------------
{
    my @w;
    local $SIG{__WARN__} = sub { push @w, @_ };
    my $out = `$^X -Ilib -e 'use Odoo::Accounts; print Odoo::Accounts->can("provision") ? "ok" : "no"' 2>&1`;
    like( $out, qr/Odoo::Accounts is now Odoo::Tools::Accounts.*\nok\z/s, 'Odoo::Accounts warns once and still provides the class' );
}

done_testing;
