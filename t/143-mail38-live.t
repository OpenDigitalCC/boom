use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use HTTP::Tiny;

# mail-38 live: a mailing sent in chunks, on a disposable Odoo 16 or 18 with mass_mailing and a mail catcher
# (Mailpit) behind its outgoing mail server. Under a fresh stamp 25 contacts are on a list and a mailing is
# made and tested. mailing.send chunk=10 sends ten, and the catcher holds ten; Odoo's own mass-mailing queue job
# and the mail queue are run (mailing.process) and nothing else leaves: the catcher still holds ten and the traces
# are still ten. The same for the second ten. The third chunk, asked as ten, sends the five that remain; the
# mailing ends done with none remaining and the catcher holds all twenty-five. The queue job's search
# (state in_queue or sending) is read from the instance for a done mailing: it is not in it. A second mailing is
# sent by oom-mailshot drip, three chunks with a wait between, and each wait is at least the spacing. Everything
# the stamp made is removed. Gated like t/85: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_MAILING=1;
# ODOO_OOM_MAILCATCHER (default http://127.0.0.1:8025) is the catcher's address.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live mailing pack' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Tools::Mailshot;

my $base_cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$base_cfg->allow_writes;
my $runs = $base_cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $catcher = $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 15 );
plan skip_all => "no mail catcher at $catcher" if !$http->get("$catcher/api/v1/info")->{success};

my $reg = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $base_cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'mail38-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ($op, %params) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }

my $odoo = Odoo::Client->new( map { $_ => $base_cfg->get($_) } grep { defined $base_cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => 'mass_mailing is not installed' if !@{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] ) };
plan skip_all => "the mailing pack is probed on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'M38C' . substr( time, -5 );
my $lname = "$stamp News";
my @n     = map { sprintf '%02d', $_ } 1 .. 25;
my %addr  = map { $_ => lc("c$_.$stamp") . '@example.com' } @n;
my %is_addr = map { $_ => 1 } values %addr;
my $test_to = lc("test.$stamp") . '@example.com';
my $html_file = File::Spec->catfile( 'docs', 'examples', 'mailing', 'newsletter.html' );
my $trig_base = do { my $t = $odoo->model('ir.cron.trigger')->search( [], order => 'id desc', limit => 1 ); $t->[0] // 0 };
my @subjects;

# the catcher's messages with the subject, as the addresses they went to
sub caught_to ($subject) {
    ( my $enc = qq(subject:"$subject") ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
    my $r = $http->get("$catcher/api/v1/search?query=$enc&limit=200");
    my $d = $r->{success} ? JSON::PP::decode_json( $r->{content} ) : { messages => [] };
    return [ sort map { lc $_->{To}[0]{Address} } grep { $is_addr{ lc $_->{To}[0]{Address} } } @{ $d->{messages} } ];
}
# wait until the catcher holds at least $want, then a moment more so that a mail that should not be there shows
sub settle ($subject, $want) {
    my $got;
    for ( 1 .. 30 ) { $got = caught_to($subject); last if @$got >= $want; select undef, undef, undef, 0.5 }
    select undef, undef, undef, 1.5;
    return caught_to($subject);
}
sub traces ($mid) { $odoo->model('mailing.trace')->count( [ [ 'mass_mailing_id', '=', $mid ] ] ) }
sub mailing ($mid) { run_op( 'mailing.status', mailing => $mid, remaining => 1 )->{rows}[0] }

my ( $plan, $res ) = go( 'mailing.subscribe', list => $lname, records => [ map { +{ name => "C$_ $stamp", email => $addr{$_} } } @n ] );
ok( $res->ok, 'a list of 25 contacts' ) or diag explain $res->to_hash->{failed_changes};

sub make_mailing ($subject, %extra) {
    my ( undef, $cres ) = go( 'mailing.create', subject => $subject, lists => $lname, body_file => $html_file, %extra );
    my ($mid) = @{ $odoo->model('mailing.mailing')->search( [ [ 'subject', '=', $subject ] ] ) };
    push @subjects, $subject;
    my ( undef, $tres ) = go( 'mailing.test', mailing => $mid, to => $test_to );
    ok( $tres->ok, "mailing $mid made and tested" );
    return $mid;
}
my $subject = "$stamp Chunked news";
my $mid = make_mailing($subject);
is( mailing($mid)->{remaining}, 25, 'twenty-five recipients remain' );

# --- the chunks ------------------------------------------------------------------------------------------------------------------
my $queue_job_takes = sub { scalar @{ $odoo->model('mailing.mailing')->search( [ [ 'id', '=', $mid ], [ 'state', 'in', [ 'in_queue', 'sending' ] ] ] ) } };
my @expect = ( [ 10, 10, 15 ], [ 10, 20, 5 ], [ 10, 25, 0 ] );
for my $i ( 0 .. 2 ) {
    my ( $ask, $total, $left ) = @{ $expect[$i] };
    my $plan = run_op( 'mailing.send', mailing => $mid, chunk => $ask );
    my $sent_now = $total - ( $i ? $expect[ $i - 1 ][1] : 0 );
    like( join( "\n", @{ $plan->to_hash->{notes} } ), qr/a chunk of $sent_now of its 25 recipient\(s\); \d+ remain now, $left will remain after/, "chunk " . ( $i + 1 ) . ": the plan says $sent_now now and $left after" );
    my $r = apply($plan);
    ok( $r->ok && $r->to_hash->{verified} == 1, "chunk " . ( $i + 1 ) . ' applied and verified' ) or diag explain $r->to_hash->{failed_changes};
    my $ret = $r->to_hash->{custom}[0]{returned};
    is_deeply( [ @$ret{qw(traces_made remaining state)} ], [ $sent_now, $left, 'done' ], 'it reports the traces made, what remains and done' ) or diag explain $ret;
    my $got = settle( $subject, $total );
    is( scalar @$got, $total, "the catcher holds $total mails of the mailing" ) or diag "@$got";
    is( traces($mid), $total, "and the mailing has $total traces" );
    my %once;
    $once{$_}++ for @$got;
    is( scalar( grep { $_ > 1 } values %once ), 0, 'each address once' );
    ok( !$queue_job_takes->(), "the mailing is done: Odoo's queue job (in_queue and sending) does not take it" );
    # Odoo's mass-mailing queue job and the mail queue, run now: nothing else leaves
    my ( $pplan, $pres ) = go( 'mailing.process', mailing => $mid );
    ok( $pres->ok, 'the queue job and the mail queue ran' ) or diag explain $pres->to_hash->{failed_changes};
    $got = settle( $subject, $total );
    is( scalar @$got, $total, "after them the catcher still holds $total" );
    is( traces($mid), $total, '... and the traces are still ' . $total );
    is( mailing($mid)->{remaining}, $left, "status remaining is $left" );
}
my $row = mailing($mid);
is( $row->{state}, 'done', 'the mailing ends done' );
is_deeply( [ sort @{ caught_to($subject) } ], [ sort values %addr ], 'and the catcher holds one mail to each of the 25 addresses' );
my $e = refused { run_op( 'mailing.send', mailing => $mid, chunk => 10 ) };
ok( $e && $e->code eq 'nothing-remaining', 'another chunk is refused nothing-remaining' ) or diag $e;
is_deeply( [ map { $_->{trace_status} } @{ $odoo->model('mailing.trace')->search_read( [ [ 'mass_mailing_id', '=', $mid ] ], ['trace_status'] ) } ] , [ ('sent') x 25 ], 'every trace is sent' );

# --- a queued mailing is refused ------------------------------------------------------------------------------------------------
{
    # scheduled a day ahead, so that Odoo's cron worker does not take it while this is asked
    my @g = gmtime( time + 86400 );
    my $m2 = make_mailing( "$stamp Queued news", schedule => sprintf( '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] ) );
    go( 'mailing.send', mailing => $m2 );    # put in the queue
    my $e2 = refused { run_op( 'mailing.send', mailing => $m2, chunk => 10 ) };
    ok( $e2 && $e2->code eq 'queued', 'an in_queue mailing is refused queued' ) or diag $e2;
    go( 'mailing.cancel', mailing => $m2 );
    is( mailing($m2)->{state}, 'draft', 'cancelled back to draft' );
}

# --- oom-mailshot drip, in the loop mode ------------------------------------------------------------------------------------------
{
    my $dsub = "$stamp Dripped news";
    # the list is the same, so a second mailing mails the same 25: the part is the contacts that have no trace of it
    my $m3 = make_mailing($dsub);
    my $cfg = Odoo::Ops::Config->new( %$base_cfg, approval => 'self', actor => 'live-test' );
    my $buf = '';
    open my $fh, '>', \$buf;
    my @slept;
    my $t = Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh, sleep => sub ($s) { push @slept, $s; Time::HiRes::sleep($s) } );
    is( $t->drip( mailing => $m3, chunk => 10, every => 0.1 ), 0, 'drip exits 0' ) or diag $buf;
    is( scalar @{ $t->result->{chunks} }, 3, 'three chunks' );
    is_deeply( [ map { $_->{traces_made} } @{ $t->result->{chunks} } ], [ 10, 10, 5 ], '10, 10 and 5' );
    ok( $t->result->{finished}, 'finished' );
    # how often drip sleeps depends on how long its status reads take (not at all when they take the whole interval on a slow
    # Odoo, docs/notes/ctr1-differences-2026-12-11.md); the spacing the chunks went at, checked next, is what drip promises
    note 'drip slept ' . scalar(@slept) . ' time(s)';
    # the chunks' own times (whole seconds, as reported) are at least the spacing apart, less the second the rounding costs
    require Odoo::Ops::Mailing::Common;
    my @at = map { Odoo::Ops::Mailing::Common::epoch( $_->{at} ) } @{ $t->result->{chunks} };
    ok( $at[1] - $at[0] >= 5 && $at[2] - $at[1] >= 5, 'the chunks went at least the spacing (6 s) apart' ) or diag "@at";
    my $got = settle( $dsub, 25 );
    is( scalar @$got, 25, 'the catcher holds 25 of the dripped mailing' );
    is( mailing($m3)->{remaining}, 0, 'none remain' );
    ok( -e File::Spec->catfile( $runs, 'drip', "mailing-$m3.json" ), 'the time of the last chunk is kept in drip/' );
    is( $t->drip( mailing => $m3, chunk => 10, every => 0.1, once => 1 ) , 0, 'a further --once finishes at once' );
    ok( $t->result->{finished} && !@{ $t->result->{chunks} }, 'and sends nothing' );
}

# --- clean up what the stamp made -------------------------------------------------------------------------------------------------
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
            for my $id (@ids) { unlink File::Spec->catfile( $runs, 'drip', "mailing-$id.json" ), File::Spec->catfile( $runs, 'drip', "mailing-$id.lock" ) }
        }
        my $cm = $odoo->model('mailing.contact');
        my $cs = $cm->search( [ [ 'email', 'like', $stamp ] ] );
        $cm->unlink($cs) if @$cs;
        my $ls = $odoo->model('mailing.list')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
        $odoo->model('mailing.list')->unlink($ls) if @$ls;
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
