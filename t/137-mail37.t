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

# mail-37 (docs/specs/mail-37.md) on the mailing fixture: a list mailing to one region of its lists
# (mailing.create country_in / country_not_in and the domain it writes), the contacts' country in bulk
# (mailing.contact_country), the check that the parts cover every contact once (mailing.partition),
# the audience and over-max of a filtered mailing (mailing.send), the domain and recipients_now in
# mailing.status, and a done mailing's mail still to go (still_to_go).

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
sub revert_of ($fake, $dir) {
    my $plan = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    my $rdir = sprintf '%s/%04d-revert', $runs, ++$n;
    mkdir $rdir;
    $plan->save("$rdir/plan.json");
    return ( $plan, Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $rdir ) );
}
sub rows ($fake, $model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub by ($fake, $model, $field, $value) { ( grep { ( $_->{$field} // '' ) eq $value } @{ rows( $fake, $model ) } )[0] }
sub buckets ($plan) { my %b; $b{ $_->{bucket} }++ for grep { !$plan->can('changes') || !$_->{support} } @{ $plan->changes }; \%b }
sub notes ($plan) { join "\n", @{ $plan->summary->{notes} } }
sub cid ($fake, $code) { by( $fake, 'res.country', code => $code )->{id} }
sub contact ($fake, $email) { by( $fake, 'mailing.contact', email_normalized => lc $email ) }

sub fresh (%o) {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    my ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $ENV{OOM_MAILING_FAKE_SERIES} // 16, %o );
    $fx->{now} = stamp($T);
    return ( $fake, $fx );
}

my $html = '<p>Hello</p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>';
my %country = ( ann => 'AU', bob => 'JP', cat => 'US', dan => 'GB', fay => 'DE', hal => 'AU', ivy => 'SG' );
my @people  = ( qw(ann bob cat dan eve fay gus hal ivy) );    # eve and gus get no country
sub seed ($fake) {
    go( $fake, 'mailing.subscribe', list => 'News', records => [ map { +{ name => ucfirst, email => "$_\@example.com" } } @people ] );
    go( $fake, 'mailing.contact_country', records => [ map { +{ email => "$_\@example.com", country => $country{$_} } } sort keys %country ] );
}

# --- the domain texts and their reading --------------------------------------------------------------------------------------
{
    my ($fake) = fresh();
    my $op = $reg->class_for('mailing.status')->new( ctx => ctx_for($fake), params => {} );
    is( Odoo::Ops::Mailing::Common::list_domain( $op, [ 8, 3 ] ), "[('list_ids', 'in', [3, 8])]", 'the default domain, ids sorted' );
    is( Odoo::Ops::Mailing::Common::country_domain( $op, [1], 'in', [ 13, 3 ] ), "[('list_ids', 'in', [1]), ('country_id', 'in', [3, 13])]", 'country in' );
    is( Odoo::Ops::Mailing::Common::country_domain( $op, [1], 'not_in', [ 13, 3 ] ),
        "[('list_ids', 'in', [1]), '|', ('country_id', '=', False), ('country_id', 'not in', [3, 13])]", 'country not in takes the contacts with no country' );
    my $j = JSON::PP->new->canonical;
    is( $j->encode( Odoo::Ops::Mailing::Common::parse_domain("[('list_ids', 'in', [1]), '|', ('country_id', '=', False), ('country_id', 'not in', [3, 13])]") ),
        '[["list_ids","in",[1]],"|",["country_id","=",false],["country_id","not in",[3,13]]]', 'a Python-literal domain reads into the client form' );
    is( $j->encode( Odoo::Ops::Mailing::Common::parse_domain('[["a","=","it\'s"]]') ), '[["a","=","it\'s"]]', 'and a JSON one' );
    ok( !defined Odoo::Ops::Mailing::Common::parse_domain($_), "'$_' is not a domain this reads" ) for "[('a', '=', 1", 'garbage', "[('a', '=')]", '';
    ok( Odoo::Ops::Mailing::Common::same_domain( "[('a',  'in', [1])]", "[('a','in',[1])]" ), 'domains compare but for white space' );
}

# --- mailing.contact_country (M-2) ------------------------------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    go( $fake, 'mailing.subscribe', list => 'News', records => [ map { +{ name => ucfirst, email => "$_\@example.com" } } @people ] );
    my @rec = (
        ( map { +{ email => uc("$_\@example.com"), country => $country{$_} } } qw(ann cat dan fay hal ivy) ),
        { email => 'bob@example.com', country => 'jp' },
        { email => 'gus@example.com', country => 'ZZ' },
        { email => 'nobody@example.com', country => 'AU' },
        { email => 'ann@example.com', country => 'US' },
        { email => 'not an address', country => 'AU' },
        { email => 'eve@example.com', country => '' },
    );
    my $plan = run_op( $fake, 'mailing.contact_country', records => \@rec );
    is_deeply( buckets($plan), { set => 7, 'unknown-country' => 1, 'no-contact' => 1, 'duplicate-in-input' => 1, 'invalid-email' => 1, 'invalid-row' => 1 }, 'the buckets of a first run' );
    is( $plan->{input_count}, scalar @rec, 'every row is in a bucket' );
    like( ( grep { $_->{bucket} eq 'unknown-country' } @{ $plan->changes } )[0]{reason}, qr/'ZZ' is not a country code res\.country holds/, 'the unknown code is named' );
    is( scalar( () = $fake->all_ids('res.country') ) > 0 ? ( contact( $fake, 'ann@example.com' )->{country_id} // 0 ) : -1, 0, 'planning wrote nothing' );
    my ( undef, $res, $dir ) = go( $fake, 'mailing.contact_country', records => \@rec );
    ok( $res->ok, 'applied' );
    is( contact( $fake, 'ann@example.com' )->{country_id}, cid( $fake, 'AU' ), 'ann is in Australia' );
    is( contact( $fake, 'bob@example.com' )->{country_id}, cid( $fake, 'JP' ), 'a lower-case code and an upper-case address are matched' );
    ok( !contact( $fake, 'eve@example.com' )->{country_id}, 'a row with no country wrote nothing' );
    ok( !contact( $fake, 'gus@example.com' )->{country_id}, 'an unknown code wrote nothing' );
    is( $res->to_hash->{verified}, 7, 'each write was read back' );

    $plan = run_op( $fake, 'mailing.contact_country', records => [ grep { $_->{email} !~ /ann|bob|gus|nobody|not an|eve/ } @rec ] );
    is_deeply( buckets($plan), { same => 6 }, 'a second run plans same throughout' );
    $plan = run_op( $fake, 'mailing.contact_country', records => [ { email => 'ann@example.com', country => 'NZ' } ] );
    is_deeply( buckets($plan), { 'unknown-country' => 1 }, 'a code the fake has no country for is held' );
    is_deeply( buckets( run_op( $fake, 'mailing.contact_country', records => [ { email => 'ann@example.com', country => 'US' } ] ) ), { set => 1 }, 'a different country is set' );

    # one address on two contacts
    my $twin = $fake->_create( 'mailing.contact', { name => 'Ann twin', email => 'Ann@Example.com', email_normalized => 'ann@example.com', country_id => cid( $fake, 'GB' ) } );
    Odoo::Test::MailingFixture::recompute($fake);
    $plan = run_op( $fake, 'mailing.contact_country', records => [ { email => 'ann@example.com', country => 'AU' } ] );
    is_deeply( buckets($plan), { ambiguous => 1 }, 'an address on contacts of different countries is held' );
    like( $plan->changes->[0]{reason}, qr/Australia.*United Kingdom|United Kingdom.*Australia/, 'and names each contact with its country' );
    $fake->record( 'mailing.contact', $twin )->{country_id} = cid( $fake, 'AU' );
    is_deeply( buckets( run_op( $fake, 'mailing.contact_country', records => [ { email => 'ann@example.com', country => 'AU' } ] ) ), { same => 1 }, 'contacts that agree and already have it are same' );
    $fake->record( 'mailing.contact', $_ )->{country_id} = 0 for $twin, contact( $fake, 'ann@example.com' )->{id};
    $plan = run_op( $fake, 'mailing.contact_country', records => [ { email => 'ann@example.com', country => 'AU' } ] );
    is_deeply( buckets($plan), { set => 1 }, 'contacts that agree on none are one row' );
    is( scalar( grep { $_->{action} eq 'write' } @{ $plan->changes } ), 2, 'with a write for each contact' );
    is( scalar( grep { $_->{support} } @{ $plan->changes } ), 1, 'the second as a change of the same row, outside the bucket count' );

    # the revert puts back what each contact had
    my ($rp, $rr) = revert_of( $fake, $dir );
    ok( $rr->ok, 'the revert applied' );
    ok( !contact( $fake, 'bob@example.com' )->{country_id}, 'bob has no country again' );
    my $e = caught { run_op( $fake, 'mailing.contact_country', records => [ { email => 'a@b.c' } ], rows => 'x.csv' ) };
    ok( $e && $e->kind eq 'usage', 'two ways in are a usage error' );
    spew( "$tmp/countries.csv", "email,country\nbob\@example.com,JP\n" );
    is_deeply( buckets( run_op( $fake, 'mailing.contact_country', rows => "$tmp/countries.csv" ) ), { set => 1 }, 'a CSV file is read' );
    for my $series ( 17, 19 ) {
        my ($f2) = fresh( series => $series );
        $e = caught { run_op( $f2, 'mailing.contact_country', records => [ { email => 'a@b.c', country => 'AU' } ] ) };
        ok( $e && $e->code eq 'series', "series $series is refused as not probed" );
    }
}

# --- mailing.create with a country filter (M-1) -----------------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my $lid = by( $fake, 'mailing.list', name => 'News' )->{id};
    my @all = map { cid( $fake, $_ ) } qw(AU JP);

    my %base = ( subject => 'Part 1', lists => 'News', body => $html );
    my $plan = run_op( $fake, 'mailing.create', %base, country_in => [ 'au', 'JP' ] );
    is_deeply( buckets($plan), { 'mailing-create' => 1 }, 'a filtered create plans one draft' );
    my $c = $plan->changes->[-1];
    is( $c->{vals}{mailing_domain}, "[('list_ids', 'in', [$lid]), ('country_id', 'in', [" . join( ', ', sort { $a <=> $b } @all ) . "])]", 'the domain is the default for the lists and the country clause' );
    is_deeply( $c->{compare}, ['mailing_domain'], 'the domain is compared with the read-back' );
    my $notes = notes($plan);
    like( $notes, qr/country filter: contact's own country is one of Australia \(AU\), Japan \(JP\)/, 'the plan states the filter in words' );
    like( $notes, qr/Odoo's own domain gives 3 contact\(s\) now/, 'and the number of contacts Odoo\'s domain gives' );
    like( $notes, qr/audience now in the filtered part: 3 reachable address\(es\)/, 'and the audience of that part' );
    is( scalar @{ $fake->all_ids('mailing.mailing') }, 0, 'planning wrote nothing' );

    my ( undef, $res ) = go( $fake, 'mailing.create', %base, country_in => 'AU,JP' );
    ok( $res->ok, 'applied' );
    is( $res->to_hash->{not_verified}, 0, 'the domain read back as written' );
    my $m1 = by( $fake, 'mailing.mailing', subject => 'Part 1' );
    is( $m1->{mailing_domain}, $c->{vals}{mailing_domain}, 'Odoo holds the domain written' );
    is( $m1->{total}, 3, 'and its total is the contacts of the domain' );

    # the other parts are other drafts, not the same draft again
    $plan = run_op( $fake, 'mailing.create', subject => 'Part 1', lists => 'News', body => $html, country_not_in => 'AU,JP,US' );
    is_deeply( buckets($plan), { 'mailing-create' => 1 }, 'the same subject and lists with another filter is a new draft, not exists' );
    like( notes($plan), qr/Odoo's own domain gives 5 contact\(s\) now/, 'not in AU, JP, US: gb, de, sg and the two with no country' );
    like( $plan->changes->[-1]{vals}{mailing_domain}, qr/'\|', \('country_id', '=', False\), \('country_id', 'not in'/, 'the domain takes the contacts with no country' );
    my ( undef, $res2 ) = go( $fake, 'mailing.create', subject => 'Part 1', lists => 'News', body => $html, country_not_in => 'AU,JP,US' );
    my $m2 = by( $fake, 'mailing.mailing', id => ( sort { $b <=> $a } @{ $fake->all_ids('mailing.mailing') } )[0] );
    is( $m2->{total}, 5, 'its total is 5' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', subject => 'Part 1', lists => 'News', body => $html, country_in => 'AU,JP' ) ), { exists => 1 }, 'the same filter again is exists' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', subject => 'Part 1', lists => 'News', body => $html ) ), { 'mailing-create' => 1 }, 'and no filter is a third draft' );

    # the audience of a filtered mailing, in send and in status
    my $sp = run_op( $fake, 'mailing.send', mailing => $m1->{id}, max => 3 );
    like( notes($sp), qr/to 3 address\(es\)/, 'send counts the part, not the lists' );
    like( notes($sp), qr/its own domain, .*the counts are of the contacts it gives/, 'and says the mailing has its own domain' );
    my $e = caught { run_op( $fake, 'mailing.send', mailing => $m1->{id}, max => 2 ) };
    ok( $e && $e->code eq 'over-max' && $e->message =~ /would mail 3 addresses/, 'over-max is about the part' );
    is( run_op( $fake, 'mailing.preview', mailing => $m2->{id} )->{recipient}{email}, 'dan@example.com', 'a preview with no recipient named is of a contact of the part (not the first of the lists)' );
    my ( undef, $whole ) = go( $fake, 'mailing.create', subject => 'Whole', lists => 'News', body => $html );
    is( run_op( $fake, 'mailing.preview', mailing => by( $fake, 'mailing.mailing', subject => 'Whole' )->{id} )->{recipient}{email}, 'ann@example.com', 'and of the first of the lists without a filter' );
    my $st = run_op( $fake, 'mailing.status', mailing => $m1->{id} )->{rows}[0];
    is( $st->{domain}, $m1->{mailing_domain}, 'status shows the domain' );
    is( $st->{recipients}, 3, 'recipients is Odoo\'s total for the domain' );
    is( $st->{recipients_now}, 3, 'recipients_now counts the contacts of the domain today' );
    Odoo::Test::MailingFixture::recompute($fake);
    contact( $fake, 'ann@example.com' )->{country_id} = cid( $fake, 'US' );
    $st = run_op( $fake, 'mailing.status', mailing => $m1->{id} )->{rows}[0];
    is( $st->{recipients_now}, 2, 'a contact whose country changed leaves the part' );
    contact( $fake, 'ann@example.com' )->{country_id} = cid( $fake, 'AU' );

    # a send of one part is not a send of the next
    my ( undef, $sent ) = go( $fake, 'mailing.send', mailing => $m1->{id}, now => 1 );
    ok( $sent->ok, 'part 1 sent' );
    is( scalar @{ $fx->{delivered} }, 3, 'three addresses were mailed, the contacts of the domain' );
    my $p3 = run_op( $fake, 'mailing.create', subject => 'Part 1', lists => 'News', body => $html, country_in => 'US' );
    unlike( notes($p3), qr/sent before/, 'another part of the message is not sent before' );
    like( notes( run_op( $fake, 'mailing.create', subject => 'Part 1', lists => 'News', body => $html, country_in => 'AU,JP' ) ), qr/sent before: mailing $m1->{id}/, 'the same part is' );

    # usage
    for ( [ [ country_in => 'AU', country_not_in => 'JP' ], qr/not both/ ], [ [ country_in => 'XX,AU' ], qr/unknown country code 'XX'/ ],
          [ [ country_not_in => 'AU,QQ,ZZ' ], qr/unknown country codes 'QQ', 'ZZ'/ ], [ [ country_in => [] ], qr/at least one country code/ ] ) {
        my ( $args, $re ) = @$_;
        my $err = caught { run_op( $fake, 'mailing.create', %base, subject => 'Other', @$args ) };
        ok( $err && $err->kind eq 'usage' && $err->message =~ $re, "usage: $re" ) or diag $err;
    }

    # an update: the filter changes, the lists change
    my ( undef, $d ) = go( $fake, 'mailing.create', subject => 'Draft', lists => 'News', body => $html );
    my $draft = by( $fake, 'mailing.mailing', subject => 'Draft' );
    like( $draft->{mailing_domain}, qr/^\[\('list_ids', 'in', \[\d+\]\)\]\z/, 'a draft with no filter has the default domain' );
    $plan = run_op( $fake, 'mailing.create', mailing => $draft->{id}, country_in => 'SG' );
    is_deeply( buckets($plan), { 'mailing-update' => 1 }, 'a filter on an existing draft is an update' );
    my $u = $plan->changes->[-1];
    is_deeply( [ sort keys %{ $u->{vals} } ], ['mailing_domain'], 'which writes the domain only' );
    is( $u->{before}{mailing_domain}, $draft->{mailing_domain}, 'with the domain it had as before-image' );
    go( $fake, 'mailing.create', mailing => $draft->{id}, country_in => 'SG' );
    is( by( $fake, 'mailing.mailing', subject => 'Draft' )->{total}, 1, 'the draft now reaches Singapore' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', mailing => $draft->{id}, country_in => 'SG' ) ), { unchanged => 1 }, 'the same filter again is unchanged' );
    my $other = $fake->_create( 'mailing.list', { name => 'Other', active => 1 } );
    $plan = run_op( $fake, 'mailing.create', mailing => $draft->{id}, lists => 'Other' );
    like( notes($plan), qr/changing the lists makes Odoo recompute the mailing's domain: the filter it has now/, 'changing the lists of a filtered draft says the filter is lost' );
    go( $fake, 'mailing.create', mailing => $draft->{id}, lists => 'Other' );
    like( by( $fake, 'mailing.mailing', subject => 'Draft' )->{mailing_domain}, qr/^\[\('list_ids', 'in', \[$other\]\)\]\z/, 'and Odoo recomputed it' );
    go( $fake, 'mailing.create', mailing => $draft->{id}, lists => 'News,Other', country_in => 'AU' );
    like( by( $fake, 'mailing.mailing', subject => 'Draft' )->{mailing_domain}, qr/'country_id', 'in', \[\d+\]\)\]\z/, 'lists and a filter in one update keep the filter' );

    # Odoo stores the domain other than written: told, not hidden
    $fx->{rewrite_domain} = "[('list_ids', 'in', [$lid])]";
    my ( undef, $rw ) = go( $fake, 'mailing.create', subject => 'Rewritten', lists => 'News', body => $html, country_in => 'AU' );
    my $h = $rw->to_hash;
    is( $h->{not_verified}, 1, 'a domain Odoo rewrote is not verified' );
    my ($note) = grep { ( $_->{kind} // '' ) eq 'read-back differs' } @{ $h->{custom} };
    ok( $note && $note->{returned}{rewritten}{mailing_domain}{now} eq $fx->{rewrite_domain} && $note->{returned}{note} =~ /Odoo stored mailing_domain as/, 'and the result lists what Odoo stored' ) or diag explain $h->{custom};
    delete $fx->{rewrite_domain};

    # a mailing to partners has no list contacts to filter
    my $pm = $fake->_create( 'mailing.mailing', { subject => 'Partners', state => 'draft', mailing_model_id => 2, contact_list_ids => [], body_html => 'x' } );
    Odoo::Test::MailingFixture::recompute($fake);
    $e = caught { run_op( $fake, 'mailing.create', mailing => $pm, country_in => 'AU' ) };
    ok( $e && $e->code eq 'not-a-list-mailing', 'a mailing to another model has no list contacts to filter' ) or diag $e;
}

# --- mailing.partition (M-3) --------------------------------------------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh();
    seed($fake);
    my @parts = (
        { name => 'apac', country_in => [qw(AU JP SG MY)] },
        { name => 'americas', country_in => [qw(US CA BR BM BZ)] },
        { name => 'emea', country_not_in => [qw(AU JP SG MY US CA BR BM BZ)] },
    );
    my $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts );
    is( $r->{whole}{contacts}, 9, 'nine contacts of the lists' );
    is_deeply( [ map { $_->{contacts} } @{ $r->{parts} } ], [ 4, 1, 4 ], 'apac 4 (ann, bob, hal, ivy), americas 1, emea 4 (dan, fay, and eve and gus with no country)' );
    is( $r->{ok}, JSON::PP::true, 'ok: every contact once' );
    is( $r->{whole}{in_no_part}{count} + $r->{whole}{in_several_parts}{count}, 0, 'none in no part or in two' );
    like( $r->{parts}[2]{filter}, qr/not one of .*or the contact has no country/, 'the filter in words' );
    like( $r->{parts}[0]{domain}, qr/^\[\('list_ids', 'in', \[\d+\]\), \('country_id', 'in', /, 'and the domain' );
    is( $r->{parts}[0]{recipients}, 4, 'recipients are the contacts not blacklisted' );

    # blacklisted contacts are after the blacklist, not counted as problems
    go( $fake, 'mailing.blacklist', email => 'gus@example.com' );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts );
    is( $r->{whole}{blacklisted}, 1, 'one blacklisted' );
    is( $r->{whole}{recipients}, 8, 'eight recipients after the blacklist' );
    is( $r->{parts}[2]{contacts}, 4, 'Odoo\'s count for the part still has the blacklisted contact (it is what the mailing\'s total reads)' );
    is( $r->{parts}[2]{recipients}, 3, 'and recipients do not' );

    # a gap: the third part leaves out the contacts with no country and Germany
    my @gap = ( @parts[ 0, 1 ], { name => 'emea', country_in => [qw(GB FR)] } );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@gap );
    is( $r->{ok}, JSON::PP::false, 'a gap is not ok' );
    is_deeply( $r->{whole}{in_no_part}{emails}, [ 'eve@example.com', 'fay@example.com' ], 'the contacts in no part are named (the blacklisted one is not a problem)' );
    my $e = caught { run_op( $fake, 'mailing.partition', lists => 'News', parts => \@gap, check => 1 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'not-a-partition' && $e->message =~ /2 contact\(s\) in no part \(eve\@example\.com, fay\@example\.com\)/ && $e->fix, 'check refuses, naming them' ) or diag $e;
    $e = caught { run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts, check => 1 ) };
    ok( !$e, 'check passes a partition' );

    # an overlap
    my @over = ( @parts[ 0, 2 ], { name => 'americas', country_in => [qw(US CA BR BM BZ AU)] } );
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@over );
    is_deeply( $r->{whole}{in_several_parts}{emails}, [ 'ann@example.com', 'hal@example.com' ], 'a contact in two parts is named' );
    is( $r->{whole}{addresses_in_several_parts}{count}, 2, 'and so are the addresses that would get two mails' );

    # one address on two contacts in different parts
    my $twin = $fake->_create( 'mailing.contact', { name => 'Ann twin', email => 'ann@example.com', email_normalized => 'ann@example.com', country_id => cid( $fake, 'US' ) } );
    $fake->_create( ( $ENV{OOM_MAILING_FAKE_SERIES} // 16 ) == 18 ? 'mailing.subscription' : 'mailing.contact.subscription', { contact_id => $twin, list_id => by( $fake, 'mailing.list', name => 'News' )->{id}, opt_out => 0 } );
    Odoo::Test::MailingFixture::recompute($fake);
    $r = run_op( $fake, 'mailing.partition', lists => 'News', parts => \@parts );
    is( $r->{whole}{in_several_parts}{count}, 0, 'no contact is in two parts' );
    is_deeply( $r->{whole}{addresses_in_several_parts}{emails}, ['ann@example.com'], 'but an address on contacts of two parts is' );
    is( $r->{ok}, JSON::PP::false, 'which is not ok' );

    # input
    spew( "$tmp/parts.json", JSON::PP::encode_json( \@parts ) );
    is( run_op( $fake, 'mailing.partition', lists => 'News', parts_file => "$tmp/parts.json" )->{parts}[0]{name}, 'apac', 'a parts file is read' );
    for ( [ [ parts => [ { name => 'a', country_in => ['QQ'] } ] ], qr/unknown country code 'QQ'/ ], [ [ parts => [ { country_in => ['AU'] } ] ], qr/has no name/ ],
          [ [ parts => [ { name => 'a' } ] ], qr/needs country_in or country_not_in/ ], [ [ parts => [ { name => 'a', country_in => ['AU'], country_not_in => ['JP'] } ] ], qr/not both/ ],
          [ [ parts => [ { name => 'a', country_in => ['AU'] }, { name => 'a', country_in => ['JP'] } ] ], qr/two parts are named 'a'/ ], [ [], qr/give the parts/ ] ) {
        my ( $args, $re ) = @$_;
        $e = caught { run_op( $fake, 'mailing.partition', lists => 'News', @$args ) };
        ok( $e && $e->kind eq 'usage' && $e->message =~ $re, "usage: $re" ) or diag $e;
    }
    $e = caught { run_op( $fake, 'mailing.partition', lists => 'Nope', parts => \@parts ) };
    ok( $e && $e->code eq 'unknown-list', 'an unknown list is refused' );
    is_deeply( $reg->class_for('mailing.partition')->write_scope, {}, 'a read: it declares no write scope' );
}

# --- a done mailing's mail still to go (M-4) ----------------------------------------------------------------------------------
for my $operator ( 0, 1 ) {
    my ( $fake, $fx ) = fresh( operator => $operator );
    seed($fake);
    my ( undef, $cr ) = go( $fake, 'mailing.create', subject => 'Done', lists => 'News', body => $html );
    my $mid = by( $fake, 'mailing.mailing', subject => 'Done' )->{id};
    go( $fake, 'mailing.send', mailing => $mid, now => 1 );
    my $label = $operator ? 'operator' : 'admin';
    my $row = run_op( $fake, 'mailing.status', mailing => $mid )->{rows}[0];
    is( $row->{state}, 'done', "$label: done" );
    is( $row->{still_to_go}{outgoing}{count}, 0, "$label: nothing outgoing after a clean send" );
    ok( !defined $row->{still_to_go}{note}, "$label: and no note" );
    # what the filing saw: the queue run ended, so some traces stay outgoing, some failed, some mail is in exception
    my @tr = sort { $a->{id} <=> $b->{id} } @{ rows( $fake, 'mailing.trace' ) };
    @{ $tr[$_] }{qw(trace_status sent_datetime)} = ( 'outgoing', undef ) for 0, 1;
    @{ $tr[2] }{qw(trace_status failure_type sent_datetime)} = ( 'error', 'mail_smtp', undef );
    $fake->_create( 'mail.mail', { mailing_id => $mid, state => 'exception', email_to => 'x@example.com' }) unless $operator;
    $fake->{data}{'mail.mail'}{ ++$fake->{next_id}{'mail.mail'} } = { id => $fake->{next_id}{'mail.mail'}, mailing_id => $mid, state => 'exception', email_to => 'y@example.com' } if $operator;
    Odoo::Test::MailingFixture::recompute($fake);
    $row = run_op( $fake, 'mailing.status', mailing => $mid )->{rows}[0];
    my $s = $row->{still_to_go};
    is( $row->{state}, 'done', "$label: Odoo still calls it done" );
    is( $s->{outgoing}{count}, 2, "$label: two traces outgoing" );
    is_deeply( $s->{outgoing}{emails}, [ map { $_->{email} } @tr[ 0, 1 ] ], "$label: the first addresses are named" );
    is( $s->{error}{count}, 1, "$label: one in error" );
    is_deeply( $s->{error}{failure_types}, { mail_smtp => 1 }, "$label: with its failure type" );
    if ($operator) {
        ok( !defined $s->{exception} && $s->{exception_note} =~ /mail in exception not readable by this user/, "$label: mail in exception is null with the reason" ) or diag explain $s;
    }
    else {
        is_deeply( $s->{exception}, { count => 1, emails => ['x@example.com'] }, "$label: one mail in exception" );
    }
    like( $s->{note}, qr/Odoo calls this mailing done, but 2 outgoing, 1 error.* still to go: done means every recipient has a trace, not that every mail has gone/, "$label: the note says it in words" );
    like( $s->{note}, qr/mailing\.process --set mailing=$mid/, "$label: and what moves it" );
    ok( ( grep { $_->{name} eq 'still_to_go' } @{ $reg->class_for('mailing.status')->fields } ), "$label: still_to_go is a declared field" );
    my $draft = by( $fake, 'mailing.mailing', subject => 'Done' );
    my $nd = run_op( $fake, 'mailing.status' );
    ok( !grep( { exists $_->{still_to_go} } grep { $_->{state} ne 'done' } @{ $nd->{rows} } ), "$label: only a done mailing carries it" );
}

done_testing;
