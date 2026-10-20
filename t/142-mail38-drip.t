use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Fcntl qw(:flock);
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Test::MailingFixture;
use Odoo::Tools::Mailshot;

# oom-mailshot drip on the mailing fixture, Odoo 16 and 18: chunks of 10 of 25 with a spacing, --once for a
# caller's timer, the lock and the last-chunk record in drip/, the stop on traces still outgoing, a mailing in
# the queue, the untested rule, the pending approval, and the usage errors.

my $tmp = tempdir( CLEANUP => 1 );
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );
my $n   = 0;
my ( $runs, $fake, $fx, $vt );

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
sub rows ($model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub cfg (%o) {
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', actor => 'tester', runs_dir => $runs,
        allow_writes => 1, approval => 'self', %o );
}
sub tool (%o) {
    my $cfg = delete $o{config} // cfg();
    my $buf = '';
    open my $fh, '>', \$buf;
    my $t = Odoo::Tools::Mailshot->new(
        config => $cfg, conf => '/etc/ops.conf', out => $fh,
        context => sub { Odoo::Ops::Context->new( config => $cfg, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } ) },
        sleep => sub ($s) { push @{ $o{slept} }, $s; $vt += $s }, clock => sub { $vt }, now => sub { $T },
    );
    return ( $t, \$buf );
}

my $html = 'docs/examples/mailing/newsletter.html';

# a list of 25, the mailing prepared and (by default) tested
sub seed ($series, %o) {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $series );
    $fx->{now} = stamp($T);
    $vt = 1_000_000;
    open my $cf, '>', "$tmp/people$n.csv" or die;
    print {$cf} "name,email\n", map { sprintf( "C%02d,c%02d\@example.com\n", $_, $_ ) } 1 .. 25;
    close $cf;
    my ( $t, $out ) = tool();
    is( $t->prepare( list => 'News', contacts => "$tmp/people$n.csv", subject => 'Autumn news', body => $html ), 0, "Odoo $series: prepared" ) or diag $$out;
    my ($mid) = @{ $fake->all_ids('mailing.mailing') };
    if ( !$o{untested} ) {
        ( $t, $out ) = tool();
        is( $t->test( mailing => $mid, to => 'me@example.com' ), 0, "Odoo $series: tested" ) or diag $$out;
    }
    return $mid;
}
sub drip ($mid, %a) {
    my ( $t, $out ) = tool( slept => ( $a{slept} //= [] ) );
    my $rc = eval { $t->drip( mailing => $mid, chunk => 10, every => 30, %a ) } // do { my $e = $@; $a{error} = $e; undef };
    return ( $rc, $t->result, $$out, $a{error} );
}

for my $series ( 16, 18 ) {
    my $label = "Odoo $series";

    # --- --once: one chunk, then not due, then due again -----------------------------------------------------------------
    my $mid = seed( $series, untested => 1 );
    my ( $rc, $r, $out, $e ) = drip( $mid, once => 1 );
    ok( $e && $e->code eq 'untested', "$label: the first chunk of an untested draft is refused untested" ) or diag $e;
    is( scalar @{ $fx->{delivered} }, 0, "$label: nothing went" );
    ( $rc, $r, $out, $e ) = drip( $mid, once => 1, force_untested => 1 );
    is( $rc, 0, "$label: --force-untested sends" ) or diag $out;
    is( scalar @{ $fx->{delivered} }, 10, "$label: ten mails out" );
    seed_done: {
        ( $rc, $r, $out ) = drip( $mid, once => 1 );
        is( $rc, 0, "$label: --once straight after exits 0" );
        ok( $r->{not_due}, "$label: it is not due" );
        like( $out, qr/not due: the last chunk of mailing $mid went at .*the next is due at .* \(every 30 minutes\); nothing sent/, "$label: and says when the next is" );
        is( scalar @{ $fx->{delivered} }, 10, "$label: nothing was sent" );
    }

    $mid = seed($series);
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    is( $rc, 0, "$label: chunk 1 (--once) exits 0" ) or diag $out;
    is( $r->{chunks}[0]{traces_made}, 10, "$label: ten traces made" );
    is( $r->{chunks}[0]{remaining}, 15, "$label: fifteen remain" );
    ok( !$r->{finished}, "$label: not finished" );
    like( $out, qr/chunk 1: 10 traces made \(10 sent\); 15 recipient\(s\) remain/, "$label: the line says so" );
    like( $out, qr/then: oom-mailshot drip .*--chunk 10 --every 30 --once/, "$label: and names the next call" );
    ok( -e "$runs/drip/mailing-$mid.json", "$label: the time of the chunk is kept in drip/" );
    is( scalar @{ $fx->{delivered} }, 10, "$label: ten out" );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'done', "$label: the mailing is done between chunks" );
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    ok( $r->{not_due}, "$label: at once again: not due" );
    $vt += 29 * 60;
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    ok( $r->{not_due}, "$label: 29 minutes later: still not due" );
    is( scalar @{ $fx->{delivered} }, 10, "$label: still ten" );
    $vt += 61;
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    is( $r->{chunks}[0]{remaining}, 5, "$label: 30 minutes on: chunk 2, five remain" );
    is( scalar @{ $fx->{delivered} }, 20, "$label: twenty out" );

    # --- the status says remaining --------------------------------------------------------------------------------------------
    { my ( $t, $o ) = tool(); $t->status( mailing => $mid ); like( $$o, qr/remaining: 5 recipient\(s\) have no trace yet/, "$label: status names the five" ) }

    # --- a lock held elsewhere: refused ---------------------------------------------------------------------------------------------
    open my $held, '>>', "$runs/drip/mailing-$mid.lock" or die;
    flock( $held, LOCK_EX ) or die;
    ( $rc, $r, $out, $e ) = drip( $mid, once => 1 );
    ok( $e && $e->kind eq 'refused' && $e->code eq 'drip-busy', "$label: a drip while another holds the lock is refused drip-busy" ) or diag $e;
    is( scalar @{ $fx->{delivered} }, 20, "$label: nothing was sent" );
    close $held;

    # --- the last chunk finishes it ----------------------------------------------------------------------------------------------------
    $vt += 31 * 60;
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    ok( $r->{finished}, "$label: chunk 3 finishes it" );
    is( $r->{chunks}[0]{traces_made}, 5, "$label: with five" );
    is( scalar @{ $fx->{delivered} }, 25, "$label: twenty-five out" );
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    ok( $r->{finished} && !@{ $r->{chunks} }, "$label: a further call finds none remain, sends nothing" );
    like( $out, qr/no recipient remains/, "$label: and says so" );

    # --- without --once: waits between chunks and ends when none remain ----------------------------------------------------------
    $mid = seed($series);
    my $slept = [];
    my $stamps = [];
    ( $rc, $r, $out ) = drip( $mid, slept => $slept );
    is( $rc, 0, "$label: the loop exits 0" ) or diag $out;
    is( scalar @{ $r->{chunks} }, 3, "$label: three chunks" );
    is_deeply( [ map { $_->{traces_made} } @{ $r->{chunks} } ], [ 10, 10, 5 ], "$label: 10, 10 and 5" );
    ok( $r->{finished}, "$label: finished" );
    is( scalar @$slept, 2, "$label: it waited twice" );
    ok( ( !grep { $_ < 1800 - 1 } @$slept ), "$label: each wait is the spacing" ) or diag explain $slept;
    is( scalar @{ $fx->{delivered} }, 25, "$label: twenty-five out" );

    # --- a second caller waits for the spacing too -----------------------------------------------------------------------------
    $mid = seed($series);
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    $vt += 100;
    $slept = [];
    ( $rc, $r, $out ) = drip( $mid, once => 1, slept => $slept );
    ok( $r->{not_due}, "$label: a --once 100 s later sends nothing" );
    ( $rc, $r, $out ) = drip( $mid, slept => $slept );
    ok( $slept->[0] >= 1700 - 1 && $slept->[0] <= 1700 + 1, "$label: a waiting drip waits out the 1700 s that are left" ) or diag explain $slept;

    # --- traces still outgoing stop it ----------------------------------------------------------------------------------------------------
    $mid = seed($series);
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    my @tr = sort { $a->{id} <=> $b->{id} } grep { $_->{mass_mailing_id} == $mid } @{ rows('mailing.trace') };
    $fake->{data}{'mailing.trace'}{ $_->{id} }{trace_status} = 'outgoing' for @tr[ 8, 9 ];
    $vt += 31 * 60;
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    is( $rc, 1, "$label: with two traces outgoing the drip stops, exit 1" );
    is( $r->{stopped}, 'outgoing', "$label: stopped: outgoing" );
    like( $out, qr/stopped: 2 trace\(s\) of mailing $mid are still outgoing.*outgoing 2: c\d\d\@example\.com/s, "$label: it names them" );
    like( $out, qr/mailing\.process/, "$label: and the way to push them" );
    is( scalar @{ $fx->{delivered} }, 10, "$label: no chunk was sent" );
    ( $rc, $r, $out ) = drip( $mid, once => 1, despite_outgoing => 1 );
    is( $rc, 0, "$label: --despite-outgoing goes on" );
    is( scalar @{ $r->{chunks} }, 1, "$label: and sends the chunk" );
    # gone: the traces are sent
    $fake->{data}{'mailing.trace'}{ $_->{id} }{trace_status} = 'sent' for @tr[ 8, 9 ];
    Odoo::Test::MailingFixture::recompute($fake);
    $vt += 31 * 60;
    ( $rc, $r, $out ) = drip( $mid, once => 1 );
    is( $rc, 0, "$label: once they have gone, the drip goes on" );
    ok( $r->{finished}, "$label: and finishes" );

    # --- a queued mailing is refused --------------------------------------------------------------------------------------------------------
    $mid = seed($series);
    { my ( $t, $o ) = tool(); is( $t->send( mailing => $mid ), 0, "$label: send without --now queues it" ) }
    ( $rc, $r, $out, $e ) = drip( $mid, once => 1 );
    ok( $e && $e->code eq 'queued' && $e->fix =~ /mailing\.cancel/, "$label: an in_queue mailing is refused queued" ) or diag $e;

    # --- without an approval that asks no person the first chunk is planned and stops ---------------------------------------------------------
    $mid = seed($series);
    my ( $t, $o ) = tool( config => cfg( approval => 'required' ) );
    is( $t->drip( mailing => $mid, chunk => 10, every => 30, once => 1 ), 0, "$label: without approval the plan is shown" );
    ok( $t->result->{pending}, "$label: and it stops for a person" );
    is( scalar @{ $fx->{delivered} }, 0, "$label: nothing was sent" );
}

# --- usage -----------------------------------------------------------------------------------------------------------------------------
{
    my $mid = seed(18);
    for my $bad ( [ chunk => undef ], [ chunk => 0 ], [ every => undef ], [ every => 0 ], [ until => 'sent' ] ) {
        my ( $t, $o ) = tool();
        my %a = ( mailing => $mid, chunk => 10, every => 30, once => 1, $bad->[0] => $bad->[1] );
        my $e = caught { $t->drip(%a) };
        ok( $e && $e->kind eq 'usage', "drip with $bad->[0] => " . ( $bad->[1] // 'undef' ) . ' is a usage error' ) or diag $e;
    }
    my $h = `$^X -Ilib bin/oom-mailshot drip --help 2>&1`;
    ok( $? >> 8 == 0 && $h =~ /--chunk/ && $h =~ /--every/ && $h =~ /--once/ && $h =~ /--despite-outgoing/, 'drip --help needs no config' );
    like( `$^X -Ilib bin/oom-mailshot --help 2>&1`, qr/^  drip\s+send the mailing in chunks/m, 'the top help lists drip' );
}

done_testing;
