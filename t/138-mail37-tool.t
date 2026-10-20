use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Test::MailingFixture;
use Odoo::Tools::Mailshot;

# oom-mailshot on the mailing fixture for mail-37: prepare with a country filter or a part of a parts
# file, partition (and its --check), the several lists of a part, watch and status on a done mailing
# whose mail is still to go.

my $tmp = tempdir( CLEANUP => 1 );
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );
my $n   = 0;
my ( $runs, $fake, $fx );

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
sub rows ($model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub by ($model, $field, $value) { ( grep { ( $_->{$field} // '' ) eq $value } @{ rows($model) } )[0] }
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }

sub fresh () {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $ENV{OOM_MAILING_FAKE_SERIES} // 16 );
    $fx->{now} = stamp($T);
}
sub tl (%o) { return (tool(%o))[0] }
sub cfg (%o) {
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', actor => 'tester', runs_dir => $runs,
        allow_writes => 1, approval => 'self', %o );
}
sub tool (%o) {
    my $cfg = delete $o{config} // cfg();
    my $buf = '';
    open my $fh, '>', \$buf;
    my $vt = 0;
    my $t = Odoo::Tools::Mailshot->new(
        config => $cfg, conf => '/etc/ops.conf', out => $fh,
        context => sub { Odoo::Ops::Context->new( config => $cfg, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } ) },
        sleep => sub ($s) { $vt += $s; ( $o{on_sleep} // sub { } )->($vt) }, clock => sub { $vt }, now => sub { $T },
        %o,
    );
    return ( $t, \$buf );
}

my $html = 'docs/examples/mailing/newsletter.html';
my %country = ( ann => 'AU', bob => 'JP', cat => 'US', dan => 'GB', fay => 'DE', hal => 'AU', ivy => 'SG' );
my @people  = qw(ann bob cat dan eve fay gus hal ivy);

# the contacts and their countries, through the tool's own library (a subscribe, then the country in bulk)
sub seed () {
    fresh();
    open my $cf, '>', "$tmp/people.csv" or die;
    print {$cf} "name,email\n", map { ucfirst($_) . ",$_\@example.com\n" } @people;
    close $cf;
    my ( $t, $out ) = tool();
    $t->_step( 'contacts', 'mailing.subscribe', { list => 'News', rows => "$tmp/people.csv" } );
    open my $kf, '>', "$tmp/countries.csv" or die;
    print {$kf} "email,country\n", map { "$_\@example.com,$country{$_}\n" } sort keys %country;
    close $kf;
    my $s = $t->_step( 'countries', 'mailing.contact_country', { rows => "$tmp/countries.csv" } );
    die 'seed failed' if !$s->{ok};
}

my @parts = (
    { name => 'apac', country_in => [qw(AU JP SG MY)] },
    { name => 'americas', country_in => [qw(US CA BR BM BZ)] },
    { name => 'emea', country_not_in => [qw(AU JP SG MY US CA BR BM BZ)] },
);
spew( "$tmp/parts.json", JSON::PP::encode_json( \@parts ) );
spew( "$tmp/gap.json", JSON::PP::encode_json( [ @parts[ 0, 1 ] ] ) );

# --- help --------------------------------------------------------------------------------------------------
{
    my $out = `$^X -Ilib bin/oom-mailshot --help 2>&1`;
    like( $out, qr/^  partition\s+check that the country-filtered parts/m, 'the top help lists partition' );
    my $h = `$^X -Ilib bin/oom-mailshot partition --help 2>&1`;
    ok( $? >> 8 == 0 && $h =~ /--parts/ && $h =~ /--check/, 'partition --help needs no config' );
    $h = `$^X -Ilib bin/oom-mailshot prepare --help 2>&1`;
    like( $h, qr/--country-in.*--country-not-in.*--parts.*--part\b/s, 'prepare --help has the filter options' );
}

# --- partition ---------------------------------------------------------------------------------------------
seed();
{
    my ( $t, $out ) = tool();
    is( $t->partition( list => 'News', parts => "$tmp/parts.json" ), 0, 'partition exits 0' );
    like( $$out, qr/part apac: 4 contact\(s\) \(contact's own country is one of .*Australia \(AU\)/, 'each part with its contacts' );
    like( $$out, qr/part emea: 4 contact\(s\).*or the contact has no country/, 'the part with no country' );
    like( $$out, qr/whole: 9 contact\(s\) of the lists, 0 blacklisted, 9 recipient\(s\); in no part 0; in more than one part 0; addresses in different parts 0/, 'the lists\' totals' );
    like( $$out, qr/the parts cover every contact of the lists once/, 'and the verdict' );
    ok( $t->result->{partition}{ok}, 'and it is in the result' );

    ( $t, $out ) = tool();
    is( $t->partition( list => 'News', parts => "$tmp/gap.json" ), 0, 'a gap without --check is information: exit 0' );
    like( $$out, qr/in no part 4/, 'it names the count' );
    like( $$out, qr/in no part: dan\@example\.com, eve\@example\.com, fay\@example\.com, gus\@example\.com/, 'and the addresses' );
    ( $t, $out ) = tool();
    my $e = caught { $t->partition( list => 'News', parts => "$tmp/gap.json", check => 1 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-a-partition' && $e->message =~ /^partition: the parts are not a partition of the lists: 4 contact\(s\) in no part/, 'with --check it is refused not-a-partition, in the tool\'s words' ) or diag $e;
    $e = caught { tl()->partition( parts => "$tmp/parts.json" ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /partition needs --list/, 'a missing --list is usage' );
}

# --- prepare: a filter, a part, several lists ----------------------------------------------------------------------
{
    my ( $t, $out ) = tool();
    is( $t->prepare( list => 'News', subject => 'Autumn news', body => $html, country_in => 'AU,JP' ), 0, 'prepare with --country-in exits 0' );
    my $m1 = by( 'mailing.mailing', subject => 'Autumn news' );
    like( $m1->{mailing_domain}, qr/'country_id', 'in', \[\d+, \d+\]\)\]\z/, 'the draft has the filter in its domain' );
    like( $$out, qr/audience: Odoo counts 3 contact\(s\) for the mailing's domain \(lists News\); country in AU,JP/, 'the audience is Odoo\'s count for the domain, not the list\'s' );
    like( $$out, qr/domain: \[\('list_ids', 'in', \[1\]\), \('country_id', 'in'/, 'and the domain is printed' );
    like( $$out, qr/country filter: contact's own country is one of Australia \(AU\), Japan \(JP\)/, 'the plan\'s notes carry the filter in words' );
    unlike( $$out, qr/ids: list/, 'not the list\'s own counts' );
    is( $t->result->{audience}{recipients}, 3, 'recipients in the result' );

    # a part from the file: the partition is read first, and the part is its own draft though subject and lists are the same
    ( $t, $out ) = tool();
    is( $t->prepare( list => 'News', subject => 'Autumn news', body => $html, parts => "$tmp/parts.json", part => 'emea' ), 0, 'prepare --parts --part exits 0' );
    like( $$out, qr/== partition \(mailing\.partition\).*the parts cover every contact of the lists once.*== mailing \(mailing\.create\)/s, 'the partition is read before the mailing is planned' );
    is( scalar @{ rows('mailing.mailing') }, 2, 'a second draft, not the first updated' );
    like( $$out, qr/audience: Odoo counts 4 contact\(s\)/, 'emea reaches 4' );
    is( $t->result->{partition}{ok}, JSON::PP::true, 'the partition is in the result' );
    unlike( $$out, qr/the draft already exists/, 'it did not find the first part as its draft' );
    ( $t, $out ) = tool();
    is( $t->prepare( list => 'News', subject => 'Autumn news', body => $html, parts => "$tmp/parts.json", part => 'emea' ), 0, 'the same part again' );
    like( $$out, qr/the draft already exists: mailing \d+; updating it in place/, 'finds its own draft' );
    is( scalar @{ rows('mailing.mailing') }, 2, 'and makes no third' );

    # once a part has gone out, another part is not a repeat of it
    my $id1 = $m1->{id};
    ( $t, $out ) = tool();
    $t->_step( 'send', 'mailing.send', { mailing => $id1, now => 1 } );
    is( by( 'mailing.mailing', id => $id1 )->{state}, 'done', 'part 1 went' );
    ( $t, $out ) = tool();
    is( $t->prepare( list => 'News', subject => 'Autumn news', body => $html, parts => "$tmp/parts.json", part => 'americas' ), 0, 'the third part after the first was sent is not refused sent-before' );
    ( $t, $out ) = tool();
    my $e = caught { $t->prepare( list => 'News', subject => 'Autumn news', body => $html, country_in => 'AU,JP' ) };
    ok( $e && $e->code eq 'sent-before', 'the same part again is' ) or diag $e;

    # a parts file that is not a partition makes nothing
    my $before = @{ rows('mailing.mailing') };
    ( $t, $out ) = tool();
    $e = caught { $t->prepare( list => 'News', subject => 'Gap', body => $html, parts => "$tmp/gap.json", part => 'apac' ) };
    ok( $e && $e->code eq 'not-a-partition' && $e->message =~ /^prepare: the parts are not a partition/, 'a gap refuses the part: not-a-partition' ) or diag $e;
    is( scalar @{ rows('mailing.mailing') }, $before, 'and no mailing is made' );
    like( $$out, qr/in no part 4/, 'after the partition is printed' );

    for my $bad (
        [ [ country_in => 'AU', country_not_in => 'JP' ], qr/not both/ ], [ [ parts => "$tmp/parts.json" ], qr/--parts and --part go together/ ],
        [ [ parts => "$tmp/parts.json", part => 'apac', country_in => 'AU' ], qr/do not give --country-in/ ], [ [ parts => "$tmp/parts.json", part => 'nope' ], qr/no part 'nope' \(it has 'apac', 'americas', 'emea'\)/ ],
        [ [ list => 'News,Other', contacts => 'x.csv' ], qr/--contacts goes with one list/ ],
    ) {
        my ( $args, $re ) = @$bad;
        $e = caught { tl()->prepare( list => 'News', subject => 'Bad', body => $html, @$args ) };
        ok( $e && $e->kind eq 'usage' && $e->message =~ $re, "usage: $re" ) or diag $e;
    }

    # several lists
    $fake->_create( 'mailing.list', { name => 'Other', active => 1 } );
    ( $t, $out ) = tool();
    is( $t->prepare( list => 'News,Other', subject => 'Two lists', body => $html ), 0, 'prepare names two lists' );
    like( $$out, qr/audience: Odoo counts 9 contact\(s\) for the mailing's domain \(lists News, Other\)/, 'and is counted by Odoo for the mailing' );
}

# --- watch and status on a done mailing with mail still to go -------------------------------------------------------
{
    seed();
    my ( $t, $out ) = tool();
    $t->prepare( list => 'News', subject => 'Done', body => $html );
    my $mid = by( 'mailing.mailing', subject => 'Done' )->{id};
    $t->_step( 'send', 'mailing.send', { mailing => $mid, now => 1 } );
    my @tr = sort { $a->{id} <=> $b->{id} } @{ rows('mailing.trace') };
    sub strand ($tr) { @{ $_ }{qw(trace_status sent_datetime)} = ( 'outgoing', undef ) for @$tr[ 0, 1 ]; @{ $tr->[2] }{qw(trace_status failure_type sent_datetime)} = ( 'error', 'mail_smtp', undef ); Odoo::Test::MailingFixture::recompute($fake) }
    strand( \@tr );
    $fake->_create( 'mail.mail', { mailing_id => $mid, state => 'exception', email_to => 'x@example.com' } );

    ( $t, $out ) = tool();
    is( $t->status( mailing => $mid ), 0, 'status of a done mailing with mail to go' );
    like( $$out, qr/mailing $mid: done;.*; still to go: 2 outgoing, 1 error, 1 exception/, 'the counters line says what is still to go' );
    like( $$out, qr/  outgoing 2: \Q$tr[0]{email}\E, \Q$tr[1]{email}\E/, 'with the first addresses' );
    like( $$out, qr/  error 1: \Q$tr[2]{email}\E \(mail_smtp 1\)/, 'and the failure type' );
    like( $$out, qr/  exception 1: x\@example\.com/, 'and the mail in exception' );
    like( $$out, qr/Odoo calls this mailing done, but 2 outgoing, 1 error, 1 exception are still to go/, 'and the note' );

    ( $t, $out ) = tool();
    is( $t->watch( mailing => $mid, until => 'done', timeout => 10, interval => 4 ), 1, 'watch --until done does not call it reached while mail is outgoing: exit 1' );
    like( $$out, qr/timed out after 10s: Odoo calls mailing $mid done, but 2 trace\(s\) are still outgoing/, 'it says why it stopped' );
    like( $$out, qr/then: oom-ops run mailing\.process --conf \/etc\/ops\.conf --set mailing=$mid/, 'and what moves it' );
    unlike( $$out, qr/reached: done/, 'not reached' );
    is( $t->result->{status}{still_to_go}{outgoing}{count}, 2, 'the status is in the result' );

    # the mail queue runs while watch waits: reached, with the failed mail told
    ( $t, $out ) = tool( on_sleep => sub ($vt) {
        return if $vt < 4;
        for my $x ( grep { $_->{trace_status} eq 'outgoing' } @{ rows('mailing.trace') } ) { @$x{qw(trace_status sent_datetime)} = ( 'sent', '2026-10-15 12:05:00' ) }
        Odoo::Test::MailingFixture::recompute($fake);
    } );
    is( $t->watch( mailing => $mid, until => 'done', timeout => 60, interval => 4 ), 0, 'once no trace is outgoing, watch reaches done: exit 0' );
    like( $$out, qr/reached: done/, 'reached' );
    like( $$out, qr/  error 1: .*\(mail_smtp 1\)/, 'the trace in error is told' );
    like( $$out, qr/\[\+\d+s\] mailing $mid: done;.*still to go: 1 error, 1 exception/, 'and the counters line followed the wait' );

    # a clean mailing says nothing of it
    ( $t, $out ) = tool();
    $t->prepare( list => 'News', subject => 'Clean', body => $html );
    my $cid = by( 'mailing.mailing', subject => 'Clean' )->{id};
    $t->_step( 'send', 'mailing.send', { mailing => $cid, now => 1 } );
    ( $t, $out ) = tool();
    $t->status( mailing => $cid );
    unlike( $$out, qr/still to go/, 'a done mailing with every mail gone says nothing of it' );
    ( $t, $out ) = tool();
    is( $t->watch( mailing => $cid, until => 'done' ), 0, 'and watch reaches it' );
}

done_testing;
