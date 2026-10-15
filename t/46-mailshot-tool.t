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
# sent mailing, and the bin's help and error shapes.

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
        if ( $url =~ m{/api/v1/search\?query=(.*)\z} ) {
            my $q = _unesc($1);
            my ($subj) = $q =~ /subject:"([^"]*)"/;
            my ($to)   = $q =~ /to:"([^"]*)"/;
            my @m;
            my $i = 0;
            for my $t ( @{ $fx->{tested} // [] } ) {
                $i++;
                push @m, { ID => "test-$i", Subject => $t->{subject}, To => [ { Address => $t->{to} } ] }
                    if $t->{subject} eq $subj && ( !$to || $t->{to} eq $to );
            }
            my %subj_sent = map { $_->{subject} => 1 } grep { $_->{state} eq 'done' } @{ main::rows('mailing.mailing') };
            for my $addr ( @{ $fx->{delivered} // [] } ) {
                push @m, { ID => "sent-$addr", Subject => $subj, To => [ { Address => $addr } ] } if $subj_sent{$subj} && ( !$to || $to eq $addr );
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
    package FakeInstance;
    sub new ($c, %a) { bless { gets => [], %a }, $c }
    sub get ($self, $url) {
        push @{ $self->{gets} }, $url;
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
    ( $fake, $fx ) = Odoo::Test::MailingFixture->fake;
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
        sleep => sub ($s) { $vt += $s; ( $o{on_sleep} // sub { } )->($vt) }, clock => sub { $vt },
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
    for my $c (qw(audience prepare test send watch status open-check cleanup)) {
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
    like( $$out, qr{then: oom-mailshot send --conf /etc/ops.conf --mailing $mid --now}, 'the next command is the send' );
    is( $fx->{tested}[-1]{to}, 'me@example.com', 'the fake Odoo was asked to test to the address' );
    my $run = $t->{runs}->find( op => 'mailing.test', param => { mailing => $mid }, state => 'applied', ok => 1 );
    ok( $run, 'the registry holds the applied test run' );

    my ( $t2, $out2 ) = tool( conf => { mailcatcher => undef } );
    delete $t2->{config}{mailcatcher};
    is( $t2->test( mailing => $mid, to => 'you@example.com' ), 0, 'test without a catcher exits 0' );
    like( $$out2, qr/no mailcatcher key: oom-mailshot test shows mailing\.preview's rendering instead; on a development cluster add `mailcatcher = http:\/\/127\.0\.0\.1:8025`/, 'and says plainly it used the preview, in the words doctor uses' );
    is( $t2->result->{mail}{source}, 'preview', 'source: preview' );
    like( $$out2, qr/unsubscribe link: .*confirm_unsubscribe.*token=<signed>/, 'the preview carries the unsubscribe link with the token elided' );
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
    ok( $e && $e->kind eq 'usage' && $e->message =~ /no mailing 9999/ && $e->fix =~ /^oom-ops run mailing\.status --conf \/etc\/ops\.conf lists the mailings\z/, 'an unknown mailing is a usage error with a fix that finds ids' );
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
    ok( $e && $e->code eq 'no-mail' && $e->fix, 'a recipient with no caught mail is a refusal with a fix' );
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
    Odoo::Ops::Runs->approve_plan( $bdir, $bplan, by => 'tester' );
    Odoo::Ops::Runner->apply( $bctx, $bplan, dir => $bdir );
    $fake->insert( 'mailing.contact', { name => 'Stamped', email => "x.\L$stamp\E\@example.com" } );
    Odoo::Test::MailingFixture::recompute($fake);
    # a blacklist row with no contact at all (cleanup used to find a row only through a contact), and a list nobody made through subscribe
    $fake->insert( 'mail.blacklist', { email => "nobody.\L$stamp\E\@example.com", active => 1 } );
    my $orphan = $fake->insert( 'mailing.list', { name => "$stamp Orphans" } );
    # another record that must not be touched
    my $other = $fake->insert( 'mailing.list', { name => 'Keep me' } );

    my ( $tc, $outc ) = tool();
    is( $tc->cleanup( stamp => $stamp ), 0, 'cleanup exits 0' );
    my $d = $tc->result;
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
}

# --- the second try-out: a repeat after a send, a list in use, the fix lines ---------------------------------------
fresh();
{
    my ($t) = tool();
    $t->prepare(@args);
    my $id = $t->result->{ids}{mailing};
    tl()->test( mailing => $id, to => 'me@example.com' );
    tl()->send( mailing => $id, now => 1 );

    # item 3: the second prepare says the first was sent, under ids:
    my ( $t2, $out2 ) = tool();
    is( $t2->prepare(@args), 0, 'a prepare after the send exits 0' );
    my $new_id = $t2->result->{ids}{mailing};
    ok( $new_id && $new_id != $id, 'and makes a new draft' );
    like( $$out2, qr/^  sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject and these lists; this plan makes a new draft$/m, 'the create plan notes the sent mailing with its state and date' );
    like( $$out2, qr/^ids: .*\n(?:audience: .*\n)?sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject/m, 'prepare prints the note under ids:' );
    like( $$out2, qr{then: oom-mailshot test --conf /etc/ops.conf --mailing $new_id --to}, 'and its then: line is still the test' );
    like( $t2->result->{sent_before}[0], qr/^sent before: mailing $id \(done, 2026-10-15 12:\d\d\) has this subject and these lists; this plan makes a new draft\z/, 'the note is in --json too' );
    # a draft of the same subject is not a sent mailing: the exists hold, as before
    my ( $t3, $out3 ) = tool();
    $t3->prepare(@args);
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
            watch => [qw(--conf --mailing)], status => [qw(--conf --mailing)], 'open-check' => [qw(--conf --mailing --email)], cleanup => [qw(--conf --stamp)] },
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

# --- the old name still loads, once warned --------------------------------------------------------------------------------------------------------
{
    my @w;
    local $SIG{__WARN__} = sub { push @w, @_ };
    my $out = `$^X -Ilib -e 'use Odoo::Accounts; print Odoo::Accounts->can("provision") ? "ok" : "no"' 2>&1`;
    like( $out, qr/Odoo::Accounts is now Odoo::Tools::Accounts.*\nok\z/s, 'Odoo::Accounts warns once and still provides the class' );
}

done_testing;
