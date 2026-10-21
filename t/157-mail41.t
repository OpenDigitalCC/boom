use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Mailing::Common;
use Odoo::Test::MailingFixture;
use Odoo::Tools::Mailshot;

# mail-41 (docs/specs/mail-41.md) on the mailing fixture: slices of one part, each scheduled in Odoo's queue.
# S-1 mailing.partition slices (cut points, open first and last bounds, the note and its headroom, an address in
# two slices), S-2 mailing.create slice (the domain written, the plan in words, the read-back, the refusals),
# S-3 oom-mailshot prepare --slices --first --every (one plan, a draft per slice, --yes queues each) and the
# status that groups the slices of a part.

my $tmp  = tempdir( CLEANUP => 1 );
my $runs;
my $reg = Odoo::Ops::Registry->new;
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );
my $n   = 0;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub go ($fake, $op, %params) {
    my $plan = run_op( $fake, $op, %params );
    my $dir  = sprintf '%s/%04d-%s', $runs, ++$n, $op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $T, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return ( $plan, $res, $dir );
}
sub rows ($fake, $model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub by ($fake, $model, $field, $value) { ( grep { ( $_->{$field} // '' ) eq $value } @{ rows( $fake, $model ) } )[0] }
sub buckets ($plan) { my %b; $b{ $_->{bucket} }++ for grep { !$_->{support} } @{ $plan->changes }; \%b }
sub notes ($plan) { join "\n", @{ $plan->summary->{notes} } }
sub cid ($fake, $code) { by( $fake, 'res.country', code => $code )->{id} }
sub contact ($fake, $email) { by( $fake, 'mailing.contact', email_normalized => lc $email ) }
sub count ($fake, $dom) { scalar( () = $fake->_search( 'mailing.contact', Odoo::Ops::Mailing::Common::parse_domain($dom) ) ) }

sub fresh (%o) {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    my ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $ENV{OOM_MAILING_FAKE_SERIES} // 16, %o );
    $fx->{now} = stamp($T);
    return ( $fake, $fx );
}

my $html = '<p>Hello</p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>';
# twelve contacts in id order; eve and gus have no country
my @people  = qw(ann bob cat dan eve fay gus hal ivy jon kim lee);
my %country = ( ann => 'AU', bob => 'JP', cat => 'US', dan => 'GB', fay => 'DE', hal => 'AU', ivy => 'SG', jon => 'JP', kim => 'US', lee => 'GB' );
sub seed ($fake) {
    go( $fake, 'mailing.subscribe', list => 'News', records => [ map { +{ name => ucfirst, email => "$_\@example.com" } } @people ] );
    go( $fake, 'mailing.contact_country', records => [ map { +{ email => "$_\@example.com", country => $country{$_} } } sort keys %country ] );
}
my @parts = (
    { name => 'apac',     country_in     => [qw(AU JP SG MY)] },
    { name => 'americas', country_in     => [qw(US CA BR BM BZ)] },
    { name => 'emea',     country_not_in => [qw(AU JP SG MY US CA BR BM BZ)] },
);
sub ids_of ($fake, @who) { map { contact( $fake, "$_\@example.com" )->{id} } @who }

# --- the id-range helpers -------------------------------------------------------------------------------------
{
    is( Odoo::Ops::Mailing::Common::slice_domain( "[('list_ids', 'in', [1])]", 5, 9 ), "[('list_ids', 'in', [1]), ('id', '>=', 5), ('id', '<', 9)]", 'slice_domain adds both bounds after the rest' );
    is( Odoo::Ops::Mailing::Common::slice_domain( "[('list_ids', 'in', [1])]", undef, 9 ), "[('list_ids', 'in', [1]), ('id', '<', 9)]", 'and either alone' );
    is( Odoo::Ops::Mailing::Common::slice_domain( '[]', 5, undef ), "[('id', '>=', 5)]", 'an empty domain takes the bound alone' );
    is( Odoo::Ops::Mailing::Common::slice_words( 1, 4812 ), 'contacts with id 1 or more and below 4,812', 'the range in words, with thousands commas' );
    like( Odoo::Ops::Mailing::Common::slice_words( 4812, undef ), qr/4,812 or more \(no upper bound\)/, 'an open end is said' );
    like( Odoo::Ops::Mailing::Common::slice_words( undef, 7 ), qr/below 7 \(no lower bound\)/, 'and an open start' );
}

# --- S-1: mailing.partition slices ----------------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my @id = ids_of( $fake, @people );
    my $r = run_op( $fake, 'mailing.partition', lists => 'News', slices => 5 );
    is( scalar @{ $r->{parts} }, 1, 'slices with no parts: the whole of the lists is one part' );
    my $p = $r->{parts}[0];
    is( $p->{name}, 'all', 'named all' );
    is( $p->{contacts}, 12, 'of twelve contacts' );
    my @s = @{ $p->{slices} };
    is( scalar @s, 3, 'twelve cut every five are three slices' );
    is_deeply( [ map { $_->{count} } @s ], [ 5, 5, 2 ], 'of five, five and two' );
    is_deeply( [ map { $_->{n} } @s ], [ 1, 2, 3 ], 'numbered from 1' );
    ok( !defined $s[0]{from_id} && !defined $s[-1]{before_id}, 'the first has no from_id and the last no before_id' );
    is( $s[0]{before_id}, $id[5], 'the first ends where the sixth contact begins' );
    is( $s[1]{from_id}, $s[0]{before_id}, 'the next starts at the cut point (one point, so no contact lies between or in two)' );
    is( $s[1]{before_id}, $id[10], 'the second ends at the eleventh' );
    is( $s[2]{from_id}, $id[10], 'and the last starts there' );
    is_deeply( [ $s[0]{first_email}, $s[0]{last_email}, $s[2]{first_email}, $s[2]{last_email} ], [ 'ann@example.com', 'eve@example.com', 'kim@example.com', 'lee@example.com' ], 'the first and last address of a slice' );
    like( $p->{slices_note}, qr/3 slices of at most 5 contact\(s\), cut by contact id/, 'slices_note says how' );
    like( $p->{slices_note}, qr/the first has no from_id and the last no before_id.*one made before the send falls in slice 3/, 'and where a later contact falls' );
    like( $p->{slices_note}, qr/slice 3 holds 2 now, headroom 3: contacts added before the send can take it over 5/, 'and the last slice\'s headroom' );
    is( $r->{ok}, JSON::PP::true, 'ok: the whole is a partition of itself' );
    is( $p->{domain}, "[('list_ids', 'in', [" . by( $fake, 'mailing.list', name => 'News' )->{id} . '])]', 'the part\'s domain is the lists\' default' );

    # the count of a slice is what Odoo gives for the part's domain and that range
    for my $sl (@s) {
        my $dom = Odoo::Ops::Mailing::Common::slice_domain( $p->{domain}, $sl->{from_id}, $sl->{before_id} );
        is( count( $fake, $dom ), $sl->{count}, "slice $sl->{n}: Odoo's own count for its range is $sl->{count}" );
    }

    # a contact made after planning is in the last slice and in no other
    go( $fake, 'mailing.subscribe', list => 'News', records => [ { name => 'Zed', email => 'zed@example.com' } ] );
    my $last = Odoo::Ops::Mailing::Common::slice_domain( $p->{domain}, $s[2]{from_id}, undef );
    is( count( $fake, $last ), 3, 'the last slice has no upper bound, so a later contact is in it' );
    is( count( $fake, Odoo::Ops::Mailing::Common::slice_domain( $p->{domain}, $s[1]{from_id}, $s[1]{before_id} ) ), 5, 'and the others are as they were' );
    my $total = 0;
    $total += count( $fake, Odoo::Ops::Mailing::Common::slice_domain( $p->{domain}, @$_{qw(from_id before_id)} ) ) for @s;
    is( $total, 13, 'every contact, the new one too, is in exactly one slice' );

    # an exact multiple leaves no headroom
    $r = run_op( $fake, 'mailing.partition', lists => 'News', slices => 13 );
    is( scalar @{ $r->{parts}[0]{slices} }, 1, 'one slice when everything fits' );
    ok( !defined $r->{parts}[0]{slices}[0]{from_id} && !defined $r->{parts}[0]{slices}[0]{before_id}, 'which is open at both ends' );
    like( $r->{parts}[0]{slices_note}, qr/one slice of at most 13.*holds 13 now, no headroom/, 'full, so no headroom' );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', slices => 100 );
    like( $r->{parts}[0]{slices_note}, qr/headroom 87/, 'and room to grow when it does not' );

    # with parts
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts, slices => 2 );
    is_deeply( [ map { scalar @{ $_->{slices} } } @{ $r->{parts} } ], [ 3, 1, 3 ], 'apac 5 in three slices, americas 2 in one, emea 5 + zed in three' );
    is_deeply( [ map { $_->{count} } @{ $r->{parts}[0]{slices} } ], [ 2, 2, 1 ], 'apac: two, two and one' );
    my ($apac) = @{ $r->{parts} };
    is_deeply( [ map { $_->{first_email} } @{ $apac->{slices} } ], [ 'ann@example.com', 'hal@example.com', 'jon@example.com' ], 'a part\'s slices are its own contacts in id order' );
    is( $r->{ok}, JSON::PP::true, 'the parts still cover the lists once' );
    ok( !exists run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts )->{parts}[0]{slices}, 'without slices the parts are as before' );

    # a blacklisted contact is still a contact of its slice (Odoo's domain gives it; it is cancelled at send)
    go( $fake, 'mailing.blacklist', email => 'bob@example.com' );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', slices => 5 );
    is_deeply( [ map { $_->{count} } @{ $r->{parts}[0]{slices} } ], [ 5, 5, 3 ], 'the cut is over the contacts Odoo\'s domain gives' );

    # input
    for ( [ [ slices => 0 ], qr/slices must be a whole number of at least 1, not 0/ ], [ [ slices => -3 ], qr/not -3/ ], [ [], qr/give the parts/ ] ) {
        my ( $args, $re ) = @$_;
        my $e = caught { run_op( $fake, 'mailing.partition', lists => 'News', @$args ) };
        ok( $e && $e->kind eq 'usage' && $e->message =~ $re, "usage: $re" ) or diag $e;
    }
}

# --- S-1: an address in two slices ----------------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my $lid = by( $fake, 'mailing.list', name => 'News' )->{id};
    # ann's address again on the last contact: contact 13 is far from contact 1
    my $twin = $fake->_create( 'mailing.contact', { name => 'Ann twin', email => 'ann@example.com', email_normalized => 'ann@example.com', country_id => cid( $fake, 'AU' ) } );
    $fake->_create( ( $ENV{OOM_MAILING_FAKE_SERIES} // 16 ) == 18 ? 'mailing.subscription' : 'mailing.contact.subscription', { contact_id => $twin, list_id => $lid, opt_out => 0 } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts );
    is( $r->{ok}, JSON::PP::true, 'in one part and with no slices the repeated address is one mail (Odoo drops it within a mailing)' );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts, slices => 2 );
    is_deeply( $r->{whole}{addresses_in_several_parts}{emails}, ['ann@example.com'], 'with slices an address on contacts of two slices is named' );
    is( $r->{whole}{in_several_parts}{count}, 0, 'though no contact is in two parts' );
    is( $r->{ok}, JSON::PP::false, 'which is not ok: it gets a mail from each slice' );
    my $e = caught { run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts, slices => 2, check => 1 ) };
    ok( $e && $e->code eq 'not-a-partition' && $e->message =~ /1 address\(es\) in different parts or slices \(ann\@example\.com\)/ && $e->fix =~ /repeated contact/, 'check refuses, naming it' ) or diag $e;
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts, slices => 50 );
    is( $r->{ok}, JSON::PP::true, 'in one slice it is one mail again' );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', slices => 3 );
    is( $r->{whole}{addresses_in_several_parts}{count}, 1, 'and for the whole of the lists as one part' );
}

# --- S-2: mailing.create slice ---------------------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my $lid = by( $fake, 'mailing.list', name => 'News' )->{id};
    my @id  = ids_of( $fake, @people );
    my %base = ( subject => 'Slice news', lists => 'News', body => $html );

    my $plan = run_op( $fake, 'mailing.create', %base, slice => { from_id => $id[3], before_id => $id[8] } );
    is_deeply( buckets($plan), { 'mailing-create' => 1 }, 'a slice plans one draft' );
    my $c = $plan->changes->[-1];
    is( $c->{vals}{mailing_domain}, "[('list_ids', 'in', [$lid]), ('id', '>=', $id[3]), ('id', '<', $id[8])]", 'the domain is the lists\' default and the id range' );
    is_deeply( $c->{compare}, ['mailing_domain'], 'compared with the read-back' );
    my $notes = notes($plan);
    like( $notes, qr/slice: contacts with id $id[3] or more and below $id[8] of the lists; mailing_domain /, 'the plan states the range in words' );
    like( $notes, qr/Odoo's own domain gives 5 contact\(s\) now/, 'and the number of contacts Odoo\'s own domain gives' );
    like( $notes, qr/audience now in the filtered part: 5 reachable address\(es\)/, 'and the audience of the slice' );
    is( scalar @{ $fake->all_ids('mailing.mailing') }, 0, 'planning wrote nothing' );
    my ( undef, $res ) = go( $fake, 'mailing.create', %base, slice => { from_id => $id[3], before_id => $id[8] } );
    ok( $res->ok, 'applied' );
    is( $res->to_hash->{not_verified}, 0, 'the domain read back as written' );
    my $m1 = by( $fake, 'mailing.mailing', subject => 'Slice news' );
    is( $m1->{mailing_domain}, $c->{vals}{mailing_domain}, 'Odoo holds the domain written' );
    is( $m1->{total}, 5, 'and its total is the contacts of the slice' );

    # open ends
    $plan = run_op( $fake, 'mailing.create', %base, slice => { before_id => $id[3] } );
    is( $plan->changes->[-1]{vals}{mailing_domain}, "[('list_ids', 'in', [$lid]), ('id', '<', $id[3])]", 'before_id alone' );
    like( notes($plan), qr/contacts with id below $id[3] \(no lower bound\).* gives 3 contact\(s\)/, 'is the first slice' );
    $plan = run_op( $fake, 'mailing.create', %base, slice => { from_id => $id[8] } );
    is( $plan->changes->[-1]{vals}{mailing_domain}, "[('list_ids', 'in', [$lid]), ('id', '>=', $id[8])]", 'from_id alone' );
    like( notes($plan), qr/\(no upper bound\).* gives 4 contact\(s\)/, 'is the last, which a later contact joins' );

    # with a country filter: the lists, the country clause, then the range
    my ($au_jp) = map { cid( $fake, $_ ) } qw(AU);
    my @ctry = sort { $a <=> $b } map { cid( $fake, $_ ) } qw(AU JP SG MY);
    $plan = run_op( $fake, 'mailing.create', subject => 'Apac slice', lists => 'News', body => $html, country_in => 'AU,JP,SG,MY', slice => { from_id => $id[2], before_id => $id[9] } );
    $c = $plan->changes->[-1];
    is( $c->{vals}{mailing_domain}, "[('list_ids', 'in', [$lid]), ('country_id', 'in', [" . join( ', ', @ctry ) . "]), ('id', '>=', $id[2]), ('id', '<', $id[9])]", 'the country clause comes before the range' );
    $notes = notes($plan);
    like( $notes, qr/country filter: contact's own country is one of .*; slice: contacts with id $id[2] or more and below $id[9] of the part; mailing_domain/, 'the plan gives both in words' );
    like( $notes, qr/Odoo's own domain gives 2 contact\(s\) now/, 'and Odoo\'s count of the slice of the part (hal, ivy)' );
    $plan = run_op( $fake, 'mailing.create', subject => 'Emea slice', lists => 'News', body => $html, country_not_in => 'AU,JP,SG,MY,US', slice => { before_id => $id[6] } );
    like( $plan->changes->[-1]{vals}{mailing_domain}, qr/\['\|', |'\|', \('country_id', '=', False\), \('country_id', 'not in', \[[\d, ]+\]\), \('id', '<', $id[6]\)\]\z/, 'country_not_in keeps its either-or and the range follows' );
    like( notes($plan), qr/gives 3 contact\(s\) now/, 'dan, eve and fay: the contacts with no country count' );

    # the slices of one message are different drafts; the same slice again is the same draft
    is_deeply( buckets( run_op( $fake, 'mailing.create', %base, slice => { from_id => $id[8] } ) ), { 'mailing-create' => 1 }, 'another range under the subject is a new draft, not exists' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', %base, slice => { from_id => $id[3], before_id => $id[8] } ) ), { exists => 1 }, 'the same range again is exists' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', %base ) ), { 'mailing-create' => 1 }, 'and no range is another draft' );

    # a slice is counted by send as the mailing's audience, and one slice sent is not another sent
    my $sp = run_op( $fake, 'mailing.send', mailing => $m1->{id}, max => 5 );
    like( notes($sp), qr/to 5 address\(es\)/, 'send counts the slice, not the lists' );
    my $e = caught { run_op( $fake, 'mailing.send', mailing => $m1->{id}, max => 4 ) };
    ok( $e && $e->code eq 'over-max' && $e->message =~ /would mail 5 addresses/, 'over-max is about the slice' );
    my ( undef, $sent ) = go( $fake, 'mailing.send', mailing => $m1->{id}, now => 1 );
    ok( $sent->ok, 'the slice is sent' );
    is_deeply( [ sort @{ $fx->{delivered} } ], [ map { "$_\@example.com" } sort qw(dan eve fay gus hal) ], 'to the contacts of its range' );
    my $next = run_op( $fake, 'mailing.create', %base, slice => { from_id => $id[8] } );
    unlike( notes($next), qr/sent before/, 'the next slice is not sent before' );
    like( notes( run_op( $fake, 'mailing.create', %base, slice => { from_id => $id[3], before_id => $id[8] } ) ), qr/sent before: mailing $m1->{id}/, 'the same slice is' );

    # a contact made after planning reaches the slice with no upper bound
    my ( undef, $lastres ) = go( $fake, 'mailing.create', %base, slice => { from_id => $id[8] } );
    my ($lastm) = grep { ( $_->{mailing_domain} // '' ) =~ /'id', '>=', $id[8]\)\]\z/ } @{ rows( $fake, 'mailing.mailing' ) };
    is( $lastm->{total}, 4, 'the last slice reaches four contacts' );
    go( $fake, 'mailing.subscribe', list => 'News', records => [ { name => 'Zed', email => 'zed@example.com' } ] );
    Odoo::Test::MailingFixture::recompute($fake);
    is( by( $fake, 'mailing.mailing', id => $lastm->{id} )->{total}, 5, 'a contact made after the draft is in its total' );
    is( run_op( $fake, 'mailing.status', mailing => $lastm->{id} )->{rows}[0]{recipients_now}, 5, 'and in recipients_now' );

    # an update: a slice on an existing draft
    my ( undef, $d ) = go( $fake, 'mailing.create', subject => 'Draft', lists => 'News', body => $html );
    my $draft = by( $fake, 'mailing.mailing', subject => 'Draft' );
    $plan = run_op( $fake, 'mailing.create', mailing => $draft->{id}, slice => { from_id => $id[1], before_id => $id[4] } );
    is_deeply( buckets($plan), { 'mailing-update' => 1 }, 'a slice on a draft is an update' );
    is_deeply( [ sort keys %{ $plan->changes->[-1]{vals} } ], ['mailing_domain'], 'which writes the domain only' );
    is( $plan->changes->[-1]{before}{mailing_domain}, $draft->{mailing_domain}, 'with the domain it had as before-image' );
    go( $fake, 'mailing.create', mailing => $draft->{id}, slice => { from_id => $id[1], before_id => $id[4] } );
    is( by( $fake, 'mailing.mailing', id => $draft->{id} )->{total}, 3, 'the draft now reaches three contacts' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', mailing => $draft->{id}, slice => { from_id => $id[1], before_id => $id[4] } ) ), { unchanged => 1 }, 'the same slice again is unchanged' );
    $plan = run_op( $fake, 'mailing.create', mailing => $draft->{id}, schedule => '2026-12-08 10:00:00' );
    ok( !exists $plan->changes->[-1]{vals}{mailing_domain}, 'a change of schedule leaves the domain alone' );
    go( $fake, 'mailing.create', mailing => $draft->{id}, country_in => 'AU' );
    $plan = run_op( $fake, 'mailing.create', mailing => $draft->{id}, slice => { before_id => $id[4] } );
    like( notes($plan), qr/the slice replaces the filter the mailing has now/, 'a slice written over a filtered draft says it replaces the filter' );
        my $other = $fake->_create( 'mailing.list', { name => 'Other', active => 1 } );
    go( $fake, 'mailing.create', mailing => $draft->{id}, slice => { from_id => $id[1], before_id => $id[4] } );
    $plan = run_op( $fake, 'mailing.create', mailing => $draft->{id}, lists => 'Other' );
    like( notes($plan), qr/changing the lists makes Odoo recompute the mailing's domain: the filter it has now .*is lost; pass country_in, country_not_in or slice again/, 'changing the lists of a sliced draft says the slice is lost' );
    go( $fake, 'mailing.create', mailing => $draft->{id}, lists => 'News,Other', slice => { from_id => $id[1], before_id => $id[4] } );
    like( by( $fake, 'mailing.mailing', id => $draft->{id} )->{mailing_domain}, qr/'id', '<', $id[4]\)\]\z/, 'lists and a slice in one update keep the slice' );

    # Odoo stores the domain other than written: told, not hidden
    $fx->{rewrite_domain} = "[('list_ids', 'in', [$lid])]";
    my ( undef, $rw ) = go( $fake, 'mailing.create', subject => 'Rewritten', lists => 'News', body => $html, slice => { from_id => $id[1] } );
    my $h = $rw->to_hash;
    is( $h->{not_verified}, 1, 'a domain Odoo rewrote is not verified' );
    my ($note) = grep { ( $_->{kind} // '' ) eq 'read-back differs' } @{ $h->{custom} };
    ok( $note && $note->{returned}{rewritten}{mailing_domain}{now} eq $fx->{rewrite_domain}, 'and the result lists what Odoo stored' ) or diag explain $h->{custom};
    delete $fx->{rewrite_domain};

    # refusals
    for (
        [ { from_id => $id[5], before_id => $id[5] }, qr/slice from_id $id[5] is not below before_id $id[5]/ ],
        [ { from_id => $id[6], before_id => $id[2] }, qr/is not below before_id/ ],
        [ {}, qr/slice must be a map|give slice from_id, before_id or both/ ],
        [ { from_id => undef, before_id => undef }, qr/give slice from_id, before_id or both/ ],
        [ { from => 3 }, qr/slice must be a map with from_id and\/or before_id/ ],
        [ { from_id => 'x' }, qr/slice from_id must be a contact id .* not 'x'/ ],
        [ { before_id => 0 }, qr/slice before_id must be a contact id/ ],
        [ { from_id => 1.5 }, qr/slice from_id must be a contact id/ ],
        [ [ 1, 2 ], qr/slice must be a map/ ],
    ) {
        my ( $slice, $re ) = @$_;
        my $err = caught { run_op( $fake, 'mailing.create', %base, subject => 'Other', slice => $slice ) };
        ok( $err && $err->kind eq 'usage' && $err->message =~ $re && $err->fix, "usage: $re" ) or diag $err;
    }
    my $pm = $fake->_create( 'mailing.mailing', { subject => 'Partners', state => 'draft', mailing_model_id => 2, contact_list_ids => [], body_html => 'x' } );
    Odoo::Test::MailingFixture::recompute($fake);
    $e = caught { run_op( $fake, 'mailing.create', mailing => $pm, slice => { from_id => 1 } ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-a-list-mailing', 'a mailing to another model has no list contacts to slice' ) or diag $e;
    ok( ( grep { $_ eq 'slice' } keys %{ $reg->class_for('mailing.create')->params } ), 'slice is a declared parameter' );
}

# --- S-3: oom-mailshot prepare --slices -----------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my $lid = by( $fake, 'mailing.list', name => 'News' )->{id};
    my @id  = ids_of( $fake, @people );
    spew( "$tmp/parts.json", JSON::PP::encode_json( \@parts ) );
    my $body = 'docs/examples/mailing/newsletter.html';
    my $tool = sub (%o) {
        my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', actor => 'tester', runs_dir => $runs, allow_writes => 1, approval => ( delete $o{approval} // 'self' ) );
        my $buf = '';
        open my $fh, '>', \$buf;
        my $t = Odoo::Tools::Mailshot->new( config => $cfg, conf => '/etc/ops.conf', out => $fh, clock => sub { $T }, sleep => sub { },
            context => sub { Odoo::Ops::Context->new( config => $cfg, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } ) }, %o );
        return ( $t, \$buf );
    };
    my @base = ( list => 'News', subject => 'Autumn news', body => $body );
    my @cut = ( slices => 2, first => '2026-12-08 10:00:00', every => 60 );

    # usage
    {
        my ($t) = $tool->();
        for (
            [ [ @base, slices => 2, every => 60 ], qr/--slices needs --first/ ],
            [ [ @base, slices => 2, first => '2026-12-08 10:00:00' ], qr/--slices needs --every/ ],
            [ [ @base, first => '2026-12-08 10:00:00' ], qr/--first, --every and --max go with --slices/ ],
            [ [ @base, @cut, slices => 0 ], qr/--slices must be a whole number of at least 1, not '0'/ ],
            [ [ @base, @cut, first => 'tomorrow' ], qr/--first must be a UTC datetime/ ],
            [ [ @base, @cut, every => 0 ], qr/--every must be a number of minutes above 0/ ],
            [ [ @base, @cut, schedule => '2026-12-09 10:00:00' ], qr/--schedule is each slice's own time/ ],
            [ [ @base, @cut, contacts => 'docs/examples/mailing/contacts.csv' ], qr/--contacts goes with one draft/ ],
            [ [ @base, @cut, country_in => 'AU' ], qr/takes the filter from --parts and --part/ ],
            [ [ @base, @cut, parts => "$tmp/parts.json" ], qr/--parts and --part go together/ ],
            [ [ @base, @cut, parts => "$tmp/parts.json", part => 'nope' ], qr/the parts file has no part 'nope' \(it has 'apac', 'americas', 'emea'\)/ ],
        ) {
            my ( $args, $re ) = @$_;
            my $e = caught { $t->prepare(@$args) };
            ok( $e && $e->kind eq 'usage' && $e->message =~ $re && $e->fix, "usage: $re" ) or diag $e;
        }
        is( scalar @{ $fake->all_ids('mailing.mailing') }, 0, 'no usage error made a draft' );
    }

    # the parts must cover the lists once: nothing is made otherwise
    {
        spew( "$tmp/gap.json", JSON::PP::encode_json( [ @parts[ 0, 1 ] ] ) );
        my ($t) = $tool->();
        my $e = caught { $t->prepare( @base, @cut, parts => "$tmp/gap.json", part => 'apac' ) };
        ok( $e && $e->code eq 'not-a-partition', 'a gap in the parts is refused not-a-partition' ) or diag $e;
        is( scalar @{ $fake->all_ids('mailing.mailing') }, 0, 'and nothing is made' );
    }

    # approval = self: the drafts are made, one plan, and the send lines are printed
    my ( @mids, $buf_out );
    {
        my ( $t, $buf ) = $tool->();
        is( $t->prepare( @base, @cut, parts => "$tmp/parts.json", part => 'apac' ), 0, 'prepare --parts --part --slices exits 0' );
        my $r = $t->result;
        $buf_out = $$buf;
        like( $$buf, qr/== partition \(mailing\.partition\)/, 'it read the partition first' );
        like( $$buf, qr/slice 1 of 3: 2 contact\(s\), contacts with id below \d+ \(no lower bound\)/, 'and printed the cut points' );
        like( $$buf, qr/== slices of part apac \(mailing\.create, 3 draft\(s\)\)/, 'then one plan for all the slices' );
        like( $$buf, qr/cut into 3 slice\(s\) of at most 2; the first goes at 2026-12-08 10:00:00 UTC, then one every 60 minute\(s\); max 500 per slice/, 'with the schedule rule and the max' );
        like( $$buf, qr/slice 1 of 3: 2 contact\(s\), contacts with id below \d+ \(no lower bound\) \(ann\@example\.com \.\. bob\@example\.com\); mails 2 address\(es\); at 2026-12-08 10:00:00\n/, 'each slice: its range in words, the addresses it mails, its time' );
        like( $$buf, qr/slice 3 of 3: 1 contact\(s\), contacts with id \d+ or more \(no upper bound\) \(jon\@example\.com \.\. jon\@example\.com\); mails 1 address\(es\); at 2026-12-08 12:00:00\n/, 'the last has no upper bound and goes two intervals later' );
        my $planpos = index( $$buf, '== slices of part' );
        my $firststep = index( $$buf, '== mailing [part apac, slice 1 of 3]' );
        ok( $planpos >= 0 && $firststep > $planpos, 'the plan is printed before the first draft is made' );
        like( $$buf, qr/== mailing \[part apac, slice 2 of 3\] \(mailing\.create\)/, 'each slice is named in the tool\'s record' );
        @mids = @{ $r->{ids}{mailing} };
        is( scalar @mids, 3, 'three drafts' );
        my @m = map { by( $fake, 'mailing.mailing', id => $_ ) } @mids;
        is_deeply( [ map { $_->{subject} } @m ], [ ('Autumn news') x 3 ], 'all with the subject the recipient sees, unchanged' );
        is_deeply( [ map { $_->{state} } @m ], [ ('draft') x 3 ], 'drafts: nothing is queued without --yes' );
        is_deeply( [ map { $_->{schedule_date} } @m ], [ '2026-12-08 10:00:00', '2026-12-08 11:00:00', '2026-12-08 12:00:00' ], 'each at its own time' );
        is_deeply( [ map { $_->{schedule_type} } @m ], [ ('scheduled') x 3 ], 'as scheduled mailings' );
        my @ctry = sort { $a <=> $b } map { cid( $fake, $_ ) } qw(AU JP SG MY);
        my $pre = "[('list_ids', 'in', [$lid]), ('country_id', 'in', [" . join( ', ', @ctry ) . '])';
        my @apac = ids_of( $fake, qw(ann bob hal ivy jon) );
        is( $m[0]{mailing_domain}, "$pre, ('id', '<', $apac[2])]", 'slice 1: the part\'s filter and the range with no lower bound' );
        is( $m[1]{mailing_domain}, "$pre, ('id', '>=', $apac[2]), ('id', '<', $apac[4])]", 'slice 2: between the cut points' );
        is( $m[2]{mailing_domain}, "$pre, ('id', '>=', $apac[4])]", 'slice 3: no upper bound' );
        is_deeply( [ map { $_->{total} } @m ], [ 2, 2, 1 ], 'the totals Odoo gives are the partition\'s counts' );
        is( $r->{slices}[0]{mailing}, $mids[0], 'the result lists each slice with its mailing' );
        is_deeply( $r->{then}, [
            "oom-mailshot test --conf /etc/ops.conf --mailing $mids[0] --to <your address>  (the slices share a body)",
            map { "oom-ops run mailing.send --conf /etc/ops.conf --set mailing=$mids[$_] --set max=500   (slice " . ( $_ + 1 ) . ' of 3, at ' . $m[$_]{schedule_date} . ')' } 0 .. 2 ], 'the then: lines are the mailing.send of each slice' );
        like( $$buf, qr/then: oom-mailshot test/, 'printed' );
    }

    # again: each draft exists, and is updated in place
    {
        my ( $t, $buf ) = $tool->();
        is( $t->prepare( @base, @cut, parts => "$tmp/parts.json", part => 'apac' ), 0, 'a second prepare exits 0' );
        like( $$buf, qr/the draft already exists: mailing $mids[0]; updating it in place/, 'it finds the draft of each slice' );
        is( scalar( grep { $_->{subject} eq 'Autumn news' } @{ rows( $fake, 'mailing.mailing' ) } ), 3, 'and makes no more' );
        is_deeply( $t->result->{ids}{mailing}, \@mids, 'with the same ids' );
    }

    # status of any slice shows the part
    {
        my ( $t, $buf ) = $tool->();
        is( $t->status( mailing => $mids[1] ), 0, 'status of a slice' );
        like( $$buf, qr/part: this mailing is slice 2 of 3 of one message/, 'says which slice it is' );
        like( $$buf, qr/slice 1  mailing $mids[0]  draft  scheduled for 2026-12-08 10:00:00  recipients 2  sent 0\n/, 'and lists the slices' );
        like( $$buf, qr/slice 2  mailing $mids[1]  draft.*\(this one\)/, 'marking this one' );
        like( $$buf, qr/slice 3  mailing $mids[2]  draft  scheduled for 2026-12-08 12:00:00  recipients 1  sent 0\n/, 'to the last' );
        unlike( $$buf, qr/do not meet|no lower bound|has an upper bound/, 'with no gap to report' );
        is( scalar @{ $t->result->{part}{slices} }, 3, 'the result holds them' );
        my ( $t2, $b2 ) = $tool->();
        $t2->status( mailing => $mids[0] );
        unlike( $$b2, qr/part: this mailing is slice 1 of 3 of one message.*american/s, 'the part is the message\'s slices, not another part' );
        # another part of the same message is not a slice of this part
        my ( $t3, $b3 ) = $tool->();
        $t3->prepare( @base, @cut, slices => 3, parts => "$tmp/parts.json", part => 'americas' );
        my $am = $t3->result->{ids}{mailing};
        is( scalar @$am, 1, 'a part that fits is one slice' );
        my ( $t4, $b4 ) = $tool->();
        $t4->status( mailing => $mids[0] );
        like( $$b4, qr/this mailing is slice 1 of 3 of one message/, 'and the other part is not counted with this one' );
        # a mailing with no range has no part
        my ( $t5, $b5 ) = $tool->();
        $t5->prepare( list => 'News', subject => 'Plain', body => $body );
        $t5->status( mailing => $t5->result->{ids}{mailing} );
        unlike( $$b5, qr/part: this mailing is slice/, 'a mailing with no range is shown as before' );
        # a gap is said
        my $odd = by( $fake, 'mailing.mailing', id => $mids[1] );
        $odd->{mailing_domain} =~ s/'id', '<', \d+/'id', '<', 999/;
        my ( $t6, $b6 ) = $tool->();
        $t6->status( mailing => $mids[0] );
        like( $$b6, qr/slices 1 and 2 do not meet|slices 2 and 3 do not meet/, 'ranges that do not meet are said' );
    }

    # small-42 K-2: more than 100 mailings of one subject are all in the group, and a read the limit cuts says so
    {
        my $row0 = by( $fake, 'mailing.mailing', id => $mids[0] );
        ( my $pre = $row0->{mailing_domain} ) =~ s/, \('id', '<', \d+\)\]\z//;
        for my $k ( 1 .. 105 ) {
            my %c = %$row0;
            delete $c{id};
            my $from = 100_000 + 2 * $k;
            $c{mailing_domain} = "$pre, ('id', '>=', $from), ('id', '<', " . ( $from + 1 ) . ')]';
            $fake->insert( 'mailing.mailing', \%c );
        }
        is( scalar( grep { $_->{subject} eq 'Autumn news' } @{ rows( $fake, 'mailing.mailing' ) } ), 109, 'the fake holds 109 mailings of the subject (108 slices and the americas part)' );
        my ( $t7, $b7 ) = $tool->();
        is( $t7->status( mailing => $mids[0] ), 0, 'status of a slice among more than 100' );
        my $part = $t7->result->{part};
        is( scalar @{ $part->{slices} }, 108, 'the group holds every slice, past the 100 rows a filtered read gives by default' );
        ok( !$part->{note}, 'and has no note: nothing was cut' );
        unlike( $$b7, qr/slices of older mailings can be missing/, 'none is printed' );
        my ( $t8, $b8 ) = $tool->();
        {
            local $Odoo::Tools::Mailshot::SLICE_READ_LIMIT = 50;
            $t8->status( mailing => $mids[2] );
        }
        like( $t8->result->{part}{note}, qr/newest 50 mailings of this subject and more may exist/, 'a group the limit cut says so in a note' );
        like( $$b8, qr/slices of older mailings can be missing/, 'and the note is printed' );
        # the operation: the default read is cut at 100, a limit is honoured and says so, a bad one is usage
        my $dflt = run_op( $fake, 'mailing.status', subject => 'Autumn news' );
        is( $dflt->{count}, 100, 'mailing.status with a subject reads 100 rows by default' );
        ok( !exists $dflt->{limit_note}, 'with no note when no limit was given' );
        my $all = run_op( $fake, 'mailing.status', subject => 'Autumn news', limit => 500 );
        is( $all->{count}, 109, 'limit raises it' );
        ok( !exists $all->{limit_note}, 'and says nothing when fewer rows than the limit came back' );
        my $few = run_op( $fake, 'mailing.status', subject => 'Autumn news', limit => 3 );
        is( $few->{count}, 3, 'limit lowers it' );
        like( $few->{limit_note}, qr/newest 3 mailing\(s\) that match/, 'and says older ones are not in rows' );
        for my $bad ( 0, -1 ) {
            my $e = caught { run_op( $fake, 'mailing.status', limit => $bad ) };
            ok( $e && $e->kind eq 'usage' && $e->message =~ /limit must be a whole number of at least 1/ && $e->fix, "limit $bad is usage" ) or diag $e;
        }
        my $ex = caught { run_op( $fake, 'mailing.status', limit => 'x' ) };
        ok( $ex && $ex->kind eq 'usage', 'a limit that is no number is usage' ) or diag $ex;
    }
}

# --- S-3: --yes queues each slice with mailing.send, no now ----------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my $body = 'docs/examples/mailing/newsletter.html';
    spew( "$tmp/parts.json", JSON::PP::encode_json( \@parts ) );
    my $tool = sub (%o) {
        my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', actor => 'tester', runs_dir => $runs, allow_writes => 1, approval => ( delete $o{approval} // 'self' ) );
        my $buf = '';
        open my $fh, '>', \$buf;
        my $t = Odoo::Tools::Mailshot->new( config => $cfg, conf => '/etc/ops.conf', out => $fh, clock => sub { $T }, sleep => sub { },
            context => sub { Odoo::Ops::Context->new( config => $cfg, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } ) }, %o );
        return ( $t, \$buf );
    };
    my @base = ( list => 'News', subject => 'Queued news', body => $body, parts => "$tmp/parts.json", part => 'emea' );

    # a slice over max is refused before any draft is made
    my ( $t0, $b0 ) = $tool->( yes => 1 );
    my $e = caught { $t0->prepare( @base, slices => 3, first => '2026-12-08 10:00:00', every => 60, max => 2 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'over-max' && $e->message =~ /slice 1 of 2 would mail 3 addresses, over max=2; no draft was made/ && $e->fix =~ /--slices/, 'with --yes a slice over --max is refused over-max' ) or diag $e;
    like( $$b0, qr/mails 3 address\(es\); at 2026-12-08 10:00:00; OVER max=2/, 'and the plan marks it' );
    is( scalar @{ $fake->all_ids('mailing.mailing') }, 0, 'before any draft' );
    my ( $t01, $b01 ) = $tool->();
    is( $t01->prepare( @base, slices => 3, first => '2026-12-08 10:00:00', every => 60, max => 2 ), 0, 'without --yes the same plan only marks it' );
    like( $$b01, qr/OVER max=2/, 'as a line of the plan' );
    $fake->{data}{'mailing.mailing'} = {};

    # a first time in the past is said
    my ( $t1, $b1 ) = $tool->();
    $t1->prepare( @base, slices => 3, first => '2026-10-15 11:00:00', every => 30 );
    like( $$b1, qr/at 2026-10-15 11:00:00; in the past, so Odoo sends it as soon as it is queued/, 'a slice dated before now is said to go as soon as it is queued' );
    $fake->{data}{'mailing.mailing'} = {};

    # --yes: the drafts, then each queued with mailing.send and no now
    my ( $t, $buf ) = $tool->( yes => 1 );
    is( $t->prepare( @base, slices => 3, first => '2026-12-08 10:00:00', every => 90 ), 0, 'prepare --slices --yes exits 0' );
    my $r = $t->result;
    my @mids = @{ $r->{ids}{mailing} };
    is( scalar @mids, 2, 'emea (5 contacts, slices of 3): two slices' );
    my @m = map { by( $fake, 'mailing.mailing', id => $_ ) } @mids;
    is_deeply( [ map { $_->{state} } @m ], [ ('in_queue') x 2 ], 'each is in Odoo\'s queue' );
    is_deeply( [ map { $_->{schedule_date} } @m ], [ '2026-12-08 10:00:00', '2026-12-08 11:30:00' ], 'at its own time, every 90 minutes' );
    is( scalar @{ $fx->{delivered} // [] }, 0, 'and nothing was sent: Odoo\'s cron sends them at their time' );
    like( $$buf, qr/== send slice 1 of 2 \(mailing\.send\)/, 'each queued by mailing.send' );
    like( $$buf, qr/the mailing is put in the queue\. Odoo makes a one-off cron trigger/, 'with no now' );
    is_deeply( [ map { $_->{queued} } @{ $r->{slices} } ], [ 1, 1 ], 'the result says which are queued' );
    like( $$buf, qr/then: oom-mailshot status --conf \/etc\/ops\.conf --mailing $mids[0]/, 'and the then: line is the status of the part' );

    # status groups them, with their schedule and state
    my ( $ts, $bs ) = $tool->();
    is( $ts->status( mailing => $mids[0] ), 0, 'status of the first slice' );
    like( $$bs, qr/part: this mailing is slice 1 of 2 of one message/, 'shows the part' );
    like( $$bs, qr/slice 2  mailing $mids[1]  in_queue  scheduled for 2026-12-08 11:30:00/, 'with each slice\'s state and schedule' );

    # mailing.cancel returns a slice to draft: nothing is sent
    my ( undef, $cr ) = go( $fake, 'mailing.cancel', mailing => $mids[1] );
    ok( $cr->ok, 'a queued slice is cancelled' );
    is( by( $fake, 'mailing.mailing', id => $mids[1] )->{state}, 'draft', 'back to draft' );

    # a repeat after the slices are queued is refused, not queued twice
    $fake->{data}{'mailing.mailing'} = {};
    my ( $tq, $bq ) = $tool->( yes => 1 );
    my @args = ( @base, slices => 3, first => '2026-12-08 10:00:00', every => 60 );
    $tq->prepare(@args);
    my @ids2 = @{ $tq->result->{ids}{mailing} };
    my ( $tr, $br ) = $tool->( yes => 1 );
    $e = caught { $tr->prepare(@args) };
    ok( $e && $e->code eq 'sent-before' && $e->message =~ /sent before: mailing $ids2[0] \(in_queue/, 'a repeat prepare --yes is refused sent-before: the slice is queued already' ) or diag $e;
    is( scalar @{ $fake->all_ids('mailing.mailing') }, 2, 'and makes no more drafts' );

    # a slice that cannot be queued is said and the others still are
    $fake->{data}{'mailing.mailing'} = {};
    go( $fake, 'mailing.blacklist', email => $_ ) for 'gus@example.com', 'lee@example.com';
    my ( $tb, $bb ) = $tool->( yes => 1 );
    is( $tb->prepare(@args), 1, 'one slice with no one to mail makes the call exit 1' );
    like( $$bb, qr/slice 2 \(mailing \d+\) was not queued: mailing \d+ has no one to mail/, 'and is said not queued, with Odoo\'s reason' );
    my @ids3 = @{ $tb->result->{ids}{mailing} };
    is_deeply( [ map { by( $fake, 'mailing.mailing', id => $_ )->{state} } @ids3 ], [ 'in_queue', 'draft' ], 'the other is queued' );
    is_deeply( [ map { $_->{queued} } @{ $tb->result->{slices} } ], [ 1, 0 ], 'as the result says' );

    # without approval nothing is made: the approve and apply lines are printed for each slice
    $fake->{data}{'mailing.mailing'} = {};
    my ( $tn, $bn ) = $tool->( approval => 'required' );
    is( $tn->prepare( @base, slices => 3, first => '2026-12-08 10:00:00', every => 60 ), 0, 'with no approval the call plans' );
    my $rn = $tn->result;
    ok( $rn->{pending}, 'pending' );
    is( scalar @{ $rn->{then} }, 4, 'with an approve and an apply for each of two slices' );
    like( $rn->{then}[0], qr/^oom-ops approve --conf \/etc\/ops\.conf --plan /, 'approve first' );
    is( scalar @{ $fake->all_ids('mailing.mailing') }, 0, 'and no draft was made' );

    # the whole of the lists as one part
    my ( $tw, $bw ) = $tool->();
    is( $tw->prepare( list => 'News', subject => 'Whole news', body => $body, slices => 5, first => '2026-12-08 10:00:00', every => 60 ), 0, 'prepare --slices with no --parts cuts the whole of the lists' );
    like( $$bw, qr/== slices of part all \(mailing\.create, 3 draft\(s\)\)/, 'the part is all' );
    my @w = map { by( $fake, 'mailing.mailing', id => $_ ) } @{ $tw->result->{ids}{mailing} };
    is_deeply( [ map { $_->{total} } @w ], [ 5, 5, 2 ], 'in slices of five, five and two' );
    like( $w[0]{mailing_domain}, qr/^\[\('list_ids', 'in', \[\d+\]\), \('id', '<', \d+\)\]\z/, 'with no country clause' );

    # the json carries the plan
    my ( $tj, $bj ) = $tool->( json => 1 );
    $tj->partition( list => 'News', slices => 5 );
    my $j = JSON::PP::decode_json($$bj);
    is( scalar @{ $j->{partition}{parts}[0]{slices} }, 3, 'partition --slices --json carries the slices' );
    my ( $tp, $bp ) = $tool->();
    is( $tp->partition( list => 'News', parts => "$tmp/parts.json", slices => 2, check => 1 ), 0, 'oom-mailshot partition --slices --check' );
    like( $$bp, qr/slice 3 of 3: 1 contact\(s\), contacts with id \d+ or more \(no upper bound\)/, 'prints the cut points' );
    like( $$bp, qr/headroom 1/, 'and the note with the headroom' );
    $e = caught { $tp->partition( list => 'News', slices => 0 ) };
    ok( $e && $e->kind eq 'usage', 'a bad --slices is a usage error' );
    $e = caught { $tp->partition( list => 'News' ) };
    ok( $e && $e->message =~ /partition needs --parts \(or --slices/, 'and no parts without slices is' );
}

# the bin: help and flags
{
    my $h = `$^X -Ilib bin/oom-mailshot prepare --help 2>&1`;
    is( $? >> 8, 0, 'prepare --help exits 0' );
    like( $h, qr/--slices.*\n.*--first.*\n.*--every.*--max/s, 'and lists --slices, --first, --every and --max' );
    my $p = `$^X -Ilib bin/oom-mailshot partition --help 2>&1`;
    like( $p, qr/--slices/, 'partition --help lists --slices' );
    spew( "$tmp/c.conf", "url = https://odoo.example\ndb = d\nlogin = l\nruns_dir = $tmp\napproval = self\n" );
    my $e = `$^X -Ilib bin/oom-mailshot prepare --conf $tmp/c.conf --list L --subject S --body b.html --slices 2 2>&1`;
    is( $? >> 8, 2, 'prepare --slices with no --first is a usage error (exit 2)' );
    like( $e, qr/oom-mailshot: usage: prepare: --slices needs --first/, 'in one line' );
}

done_testing;
