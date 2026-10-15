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
use Odoo::Test::MailingFixture;

# The mailing pack on a fake Odoo 16 that keeps the mass_mailing facts the
# pack depends on (see t/lib/Odoo/Test/MailingFixture.pm): mailing.subscribe
# in its three modes and every bucket, mailing.blacklist, mailing.create
# (holds and the update path), mailing.test, mailing.send (every refusal,
# the order of Odoo's calls on the now path), mailing.process,
# mailing.cancel, mailing.status with traces and queue, the reverts, and
# the refusal of a series with no profile.

my $tmp  = tempdir( CLEANUP => 1 );
my $runs;    # one registry per fake: mailing ids repeat from 1
my $reg = Odoo::Ops::Registry->new;
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );    # the injected clock: 2026-10-15 12:00:00 UTC
my $n   = 0;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }

# plan, keep the run folder the way `oom-ops run` does (the registry reads it), apply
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
sub buckets ($plan) { my %b; $b{ $_->{bucket} }++ for grep { !$_->{support} } @{ $plan->changes }; \%b }
sub held ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket } @{ $plan->changes } )[0] }
sub contacts_of ($fake, $listname) {
    my $l = by( $fake, 'mailing.list', name => $listname ) or return {};
    return { map { lc( $fake->record( 'mailing.contact', $_->{contact_id} )->{email} ) => $_ }
        grep { $_->{list_id} == $l->{id} } @{ rows( $fake, 'mailing.contact.subscription' ) } };
}

sub fresh (%o) {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    my ( $fake, $fx ) = Odoo::Test::MailingFixture->fake(%o);
    $fx->{now} = stamp($T);
    return ( $fake, $fx );
}

my $html = '<p>Hello</p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>';
spew( "$tmp/news.html", $html );
spew( "$tmp/people.csv", <<'CSV' );
name,email,company,tags
Ann Example,ann@example.com,Ann Ltd,newsletter;trade
Bob Example,BOB@Example.com,,newsletter
Cat Example,cat@example.com,,
CSV

# --- the pack is registered, and 17 to 19 are refused by name ---------------------------------------
{
    my @mine = grep { /^mailing\./ } $reg->names;
    is_deeply( \@mine, [qw(mailing.blacklist mailing.cancel mailing.contacts mailing.create mailing.lists mailing.process mailing.send mailing.status mailing.subscribe mailing.test)],
        'ten mailing operations are registered' );
    is( $reg->class_for($_)->pack, 'mailing', "$_ speaks the mailing pack" ) for @mine;
    for my $series ( 17, 18, 19 ) {
        my ($fake) = fresh( series => $series );
        for my $op ( 'mailing.lists', 'mailing.subscribe', 'mailing.send' ) {
            my %p = $op eq 'mailing.subscribe' ? ( list => 'X', rows => "$tmp/people.csv" ) : $op eq 'mailing.send' ? ( mailing => 1 ) : ();
            my $e = caught { run_op( $fake, $op, %p ) };
            ok( $e && $e->kind eq 'refused' && $e->code eq 'series' && $e->message =~ /not probed on Odoo $series/, "$op on $series is refused as not probed" )
                or diag $e;
        }
    }
}

# --- mailing.subscribe: a new list, new contacts, tags --------------------------------------------------
my ( $fake, $fx ) = fresh();
{
    my $plan = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/people.csv" );
    is_deeply( buckets($plan), { 'list-create' => 1, 'contact-create' => 3 }, 'a new list and three new contacts' );
    is( $plan->{input_count}, 4, 'input_count is the rows plus the list made' );
    is( scalar( grep { $_->{support} && $_->{bucket} eq 'tag-create' } @{ $plan->changes } ), 2, 'two tags are made as support changes' );
    my ($bob) = grep { ( $_->{key} // '' ) eq 'row:row2' } @{ $plan->changes };
    is_deeply( $bob->{unique_by}, { field => 'email', fold => 1 }, 'a contact create re-checks its address at apply (unique_by)' );
    is( scalar(@{ $fake->all_ids('mailing.list') }), 0, 'planning wrote nothing' );

    my ( undef, $res, $dir ) = go( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/people.csv" );
    ok( $res->ok, 'applied' );
    is( scalar @{ rows( $fake, 'mailing.contact' ) }, 3, 'three contacts exist' );
    my $c = contacts_of( $fake, 'News' );
    is_deeply( [ sort keys %$c ], [qw(ann@example.com bob@example.com cat@example.com)], 'all three are on the list, matched by normalised address' );
    ok( !( grep { $_->{opt_out} } values %$c ), 'none is opted out' );
    my $ann = by( $fake, 'mailing.contact', email => 'ann@example.com' );
    is( scalar @{ $ann->{tag_ids} }, 2, 'tags attached to the contact' );
    is( by( $fake, 'res.partner.category', name => 'newsletter' )->{name}, 'newsletter', 'the tag was made' );

    my $again = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/people.csv" );
    is_deeply( buckets($again), { 'already-subscribed' => 3 }, 'a second run of the same file is already-subscribed throughout' );

    # the revert removes what the run made
    my ( $rplan, $rres ) = revert_of( $fake, $dir );
    ok( $rres->ok, 'the revert applied' );
    is( scalar @{ rows( $fake, 'mailing.contact' ) }, 0, 'the revert removed the contacts' );
    is( scalar @{ rows( $fake, 'mailing.list' ) }, 0, 'and the list' );
}

# --- subscribe mode on a populated list: every bucket ----------------------------------------------------
( $fake, $fx ) = fresh();
{
    my $ann = $fake->insert( 'mailing.contact', { name => 'Ann Example', email => 'ann@example.com', company_name => 'Ann Ltd' } );
    my $old = $fake->insert( 'mailing.contact', { name => 'Old Name', email => 'old@example.com' } );
    my $out = $fake->insert( 'mailing.contact', { name => 'Opted Out', email => 'out@example.com' } );
    my $bl  = $fake->insert( 'mailing.contact', { name => 'Black', email => 'black@example.com' } );
    my $dup1 = $fake->insert( 'mailing.contact', { name => 'Twin', email => 'twin@example.com' } );
    my $dup2 = $fake->insert( 'mailing.contact', { name => 'Twin', email => 'twin@example.com' } );
    my $other = $fake->insert( 'mailing.contact', { name => 'Other', email => 'other@example.com' } );
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my $lst2 = $fake->insert( 'mailing.list', { name => 'Other list' } );
    $fake->insert( 'mailing.contact.subscription', { contact_id => $_, list_id => $news, opt_out => 0 } ) for $ann, $old;
    $fake->insert( 'mailing.contact.subscription', { contact_id => $out, list_id => $news, opt_out => 1 } );
    $fake->insert( 'mailing.contact.subscription', { contact_id => $other, list_id => $lst2, opt_out => 0 } );
    $fake->insert( 'mail.blacklist', { email => 'black@example.com' } );
    Odoo::Test::MailingFixture::recompute($fake);
    spew( "$tmp/mix.json", JSON::PP->new->encode( [
        { name => 'Ann Example', email => 'ann@example.com', company => 'Ann Ltd' },        # already
        { name => 'New Name', email => ' OLD@example.com ', tags => 'vip' },                 # contact-update
        { name => 'Opted Out', email => 'out@example.com' },                                # resubscribe
        { name => 'Other Renamed', email => 'other@example.com' },                          # subscribe (exists, other list) and a support update
        { name => 'Fresh', email => 'fresh@example.com' },                                  # contact-create
        { name => 'Black', email => 'black@example.com' },                                  # blacklisted
        { name => 'Nobody', email => 'nobody' },                                            # invalid-email
        { name => 'Fresh again', email => 'FRESH@example.com' },                            # duplicate-in-input
        { name => 'Twin', email => 'twin@example.com' },                                    # ambiguous
        { _key => 'held-row', email => 'held@example.com', name => 'Held' },
    ] ) );
    my $plan = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/mix.json" );
    is_deeply( buckets($plan), {
        'already-subscribed' => 1, 'contact-update' => 1, resubscribe => 1, subscribe => 1, 'contact-create' => 2,
        blacklisted => 1, 'invalid-email' => 1, 'duplicate-in-input' => 1, ambiguous => 1,
    }, 'every subscribe bucket' ) or diag explain buckets($plan);
    is( $plan->{input_count}, 10, 'buckets sum to the ten rows' );
    like( held( $plan, 'blacklisted' )->{reason}, qr/mailing\.blacklist mode=remove/, 'the blacklist hold names the way out' );
    like( held( $plan, 'duplicate-in-input' )->{reason}, qr/row #5/, 'the duplicate names the earlier row' );
    like( held( $plan, 'ambiguous' )->{reason}, qr/merge them/, 'two contacts with one address are held, not guessed' );
    my ($sup) = grep { $_->{support} && $_->{bucket} eq 'contact-update' } @{ $plan->changes };
    is( $sup->{id}, $other, 'a subscribe that also renames carries the update as a support change of its row' );
    my ($upd) = grep { $_->{bucket} eq 'contact-update' && !$_->{support} } @{ $plan->changes };
    is_deeply( [ sort keys %{ $upd->{vals} } ], [qw(name tag_ids)], 'the update carries the name and the new tag' );
    is( $upd->{before}{name}, 'Old Name', 'with a before-image' );
    my ( undef, $res ) = go( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/mix.json" );
    ok( $res->ok, 'applied' );
    my $c = contacts_of( $fake, 'News' );
    ok( !$c->{'out@example.com'}{opt_out}, 'the opted-out contact is subscribed again' );
    ok( $c->{'other@example.com'} && $c->{'fresh@example.com'}, 'the existing and the new contact are on the list' );
    ok( !$c->{'black@example.com'}, 'the blacklisted address was not subscribed' );
    is( $fake->record( 'mailing.contact', $other )->{name}, 'Other Renamed', 'the support update was applied too' );
    is( by( $fake, 'mailing.contact', email => ' OLD@example.com ' ) ? 1 : $fake->record( 'mailing.contact', $old )->{name}, 'New Name', 'the name was updated' );
    is( scalar( grep { $_->{email_normalized} eq 'fresh@example.com' } @{ rows( $fake, 'mailing.contact' ) } ), 1, 'the repeated address made one contact' );

    # --- unsubscribe mode ---
    spew( "$tmp/leave.csv", join "\n", q(name,email), q(Ann,ann@example.com), q(Ann,ann@example.com), q(Out,out@example.com), q(Nobody,nobody@example.com), q(Other list only,zzz), "" );
    my $u = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/leave.csv", mode => 'unsubscribe' );
    is_deeply( buckets($u), { unsubscribe => 2, 'duplicate-in-input' => 1, 'not-subscribed' => 1, 'invalid-email' => 1 }, 'unsubscribe buckets' ) or diag explain buckets($u);
    my ( undef, $ures, $udir ) = go( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/leave.csv", mode => 'unsubscribe' );
    ok( $ures->ok, 'unsubscribe applied' );
    my $c2 = contacts_of( $fake, 'News' );
    ok( $c2->{'ann@example.com'}{opt_out}, 'Ann is opted out, the subscription stays' );
    ok( $c2->{'ann@example.com'}{unsubscription_date}, 'with the date Odoo stamps' );
    my $u2 = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/leave.csv", mode => 'unsubscribe' );
    is_deeply( buckets($u2), { 'already-unsubscribed' => 2, 'duplicate-in-input' => 1, 'not-subscribed' => 1, 'invalid-email' => 1 }, 'a second unsubscribe is already-unsubscribed' );
    my ( undef, $rv ) = revert_of( $fake, $udir );
    ok( $rv->ok && !contacts_of( $fake, 'News' )->{'ann@example.com'}{opt_out}, 'the revert opts Ann back in' );

    # --- remove mode ---
    my $r = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/leave.csv", mode => 'remove' );
    is_deeply( buckets($r), { remove => 2, 'duplicate-in-input' => 1, 'not-subscribed' => 1, 'invalid-email' => 1 }, 'remove buckets' );
    my ( undef, $rres, $rdir ) = go( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/leave.csv", mode => 'remove' );
    ok( $rres->ok, 'remove applied' );
    ok( !contacts_of( $fake, 'News' )->{'ann@example.com'}, 'the subscription row went' );
    ok( by( $fake, 'mailing.contact', email => 'ann@example.com' ), 'the contact stayed' );
    my ($rrev) = revert_of( $fake, $rdir );
    is( buckets($rrev)->{irreversible}, 2, 'a removal is held as irreversible by the revert' );

    # --- refusals ---
    like( caught { run_op( $fake, 'mailing.subscribe', list => 'Nowhere', rows => "$tmp/leave.csv", mode => 'remove' ) }->message, qr/no list 'Nowhere'/, 'a missing list is refused outside subscribe mode' );
    like( caught { run_op( $fake, 'mailing.subscribe', list => 'Nowhere', rows => "$tmp/leave.csv", create_list => 0 ) }->message, qr/no list 'Nowhere'/, 'and with create_list off' );
    like( caught { run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/leave.csv", mode => 'delete' ) }->message, qr/mode must be/, 'a mode that is not one is refused' );
    like( caught { run_op( $fake, 'mailing.subscribe', list => 'News' ) }->message, qr/exactly one of rows, records, mapping/, 'input is required' );
    my $rec = run_op( $fake, 'mailing.subscribe', list => 'News', records => [ { name => 'R', email => 'rec@example.com' } ] );
    is_deeply( buckets($rec), { 'contact-create' => 1 }, 'records work like rows' );
}

# --- mailing.blacklist ------------------------------------------------------------------------------------
( $fake, $fx ) = fresh();
{
    $fake->insert( 'mail.blacklist', { email => 'listed@example.com' } );
    $fake->insert( 'mail.blacklist', { email => 'archived@example.com', active => 0 } );
    spew( "$tmp/bl.csv", join "\n", q(email), q(new@example.com), q(LISTED@example.com), q(archived@example.com), q(bad), q(new@example.com), "" );
    my $plan = run_op( $fake, 'mailing.blacklist', rows => "$tmp/bl.csv", reason => 'asked to stop' );
    is_deeply( buckets($plan), { add => 2, 'already-listed' => 1, 'invalid-email' => 1, 'duplicate-in-input' => 1 }, 'blacklist add buckets' ) or diag explain buckets($plan);
    my ( undef, $res, $dir ) = go( $fake, 'mailing.blacklist', rows => "$tmp/bl.csv", reason => 'asked to stop' );
    ok( $res->ok, 'applied' );
    my $new = by( $fake, 'mail.blacklist', email => 'new@example.com' );
    ok( $new && $new->{active}, 'the address is on the blacklist' );
    ok( by( $fake, 'mail.blacklist', email => 'archived@example.com' )->{active}, 'an archived row is brought back' );
    my @msgs = grep { $_->{model} eq 'mail.blacklist' } @{ rows( $fake, 'mail.message' ) };
    is( scalar @msgs, 2, 'the reason is written on each row\'s thread' );
    like( $msgs[0]{body}, qr/^Blacklisting Reason: asked to stop/, 'in the words Odoo uses' );
    my $rm = run_op( $fake, 'mailing.blacklist', email => 'new@example.com', mode => 'remove', reason => 'back' );
    is_deeply( buckets($rm), { remove => 1 }, 'removal' );
    my ( undef, $rmres, $rmdir ) = go( $fake, 'mailing.blacklist', email => 'new@example.com', mode => 'remove', reason => 'back' );
    ok( $rmres->ok && !by( $fake, 'mail.blacklist', email => 'new@example.com' )->{active}, 'a removal archives the row' );
    like( ( grep { $_->{model} eq 'mail.blacklist' } @{ rows( $fake, 'mail.message' ) } )[-1]{body}, qr/^Unblacklisting Reason: back/, 'with the unblacklisting reason' );
    is_deeply( buckets( run_op( $fake, 'mailing.blacklist', email => 'new@example.com', mode => 'remove' ) ), { 'not-listed' => 1 }, 'removing it again is not-listed' );
    my ( undef, $back ) = revert_of( $fake, $rmdir );
    ok( $back->ok && by( $fake, 'mail.blacklist', email => 'new@example.com' )->{active}, 'the revert of a removal lists the address again' );
    my ( undef, $undo ) = revert_of( $fake, $dir );
    ok( $undo->ok && !by( $fake, 'mail.blacklist', email => 'new@example.com' )->{active}, 'the revert of an add archives it' );
    like( caught { run_op( $fake, 'mailing.blacklist', email => 'a@b.example', mode => 'purge' ) }->message, qr/mode must be add or remove/, 'a bad mode is refused' );
    like( caught { run_op( $fake, 'mailing.blacklist' ) }->message, qr/exactly one of email/, 'something to list is required' );
}

# --- mailing.create ---------------------------------------------------------------------------------------
( $fake, $fx ) = fresh();
my ( $L1, $L2 );
{
    $L1 = $fake->insert( 'mailing.list', { name => 'News' } );
    $L2 = $fake->insert( 'mailing.list', { name => 'Trade' } );
    my $plan = run_op( $fake, 'mailing.create', subject => 'October', lists => 'News,Trade', body_file => "$tmp/news.html" );
    is_deeply( buckets($plan), { 'mailing-create' => 1 }, 'a mailing is planned' );
    my ($ch) = @{ $plan->changes };
    is( $ch->{vals}{body_html}, $html, 'the body is the file' );
    is( $ch->{vals}{body_arch}, $html, 'kept as the editor keeps it too' );
    is( $ch->{vals}{mailing_model_id}, 1, 'the recipients model is mailing.list' );
    is_deeply( $ch->{vals}{contact_list_ids}, [ [ 6, 0, [ $L1, $L2 ] ] ], 'both lists' );
    ok( !exists $ch->{vals}{email_from}, 'email_from is left to Odoo when not given' );
    ok( ( grep { /audience now: 0 reachable/ } @{ $plan->to_hash->{notes} } ), 'the plan says who would receive it now' );
    my ( undef, $res ) = go( $fake, 'mailing.create', subject => 'October', lists => 'News,Trade', body_file => "$tmp/news.html", from => 'news@example.com', reply_to => 'reply@example.com' );
    ok( $res->ok, 'applied' );
    my $m = by( $fake, 'mailing.mailing', subject => 'October' );
    is( $m->{state}, 'draft', 'a draft' );
    is( $m->{email_from}, 'news@example.com', 'with the sender asked for' );
    is_deeply( $m->{contact_list_ids}, [ $L1, $L2 ], 'and its lists' );
    my $ex = run_op( $fake, 'mailing.create', subject => 'October', lists => 'News,Trade', body => $html );
    is_deeply( buckets($ex), { exists => 1 }, 'the same subject and lists is held' );
    like( held( $ex, 'exists' )->{reason}, qr/mailing $m->{id}.*mailing=$m->{id}/, 'the hold names the id and the way to change it' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', subject => 'October', lists => 'News', body => $html ) ), { 'mailing-create' => 1 }, 'other lists make another mailing' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', subject => 'X', lists => 'News,Nowhere', body => $html ) ), { 'unknown-list' => 1 }, 'an unknown list is held' );
    like( held( run_op( $fake, 'mailing.create', subject => 'X', lists => 'Nowhere', body => $html ), 'unknown-list' )->{reason}, qr/'Nowhere'/, 'by name' );
    my $nu = run_op( $fake, 'mailing.create', subject => 'X', lists => 'News', body => '<p>no link</p>' );
    is_deeply( buckets($nu), { 'no-unsubscribe-link' => 1 }, 'a body without the unsubscribe anchor is held' );
    like( held( $nu, 'no-unsubscribe-link' )->{reason}, qr{/unsubscribe_from_list}, 'naming the anchor' );
    my $al = run_op( $fake, 'mailing.create', subject => 'X', lists => 'News', body => '<p>no link</p>', allow_no_unsubscribe => 1 );
    is_deeply( buckets($al), { 'mailing-create' => 1 }, 'allow_no_unsubscribe lets it through' );
    ok( ( grep { /no way to opt out/ } @{ $al->to_hash->{notes} } ), 'and the plan note says so' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', subject => 'X', lists => 'News', body => '<a href="https://x.example/unsubscribe_from_list">u</a>' ) ), { 'no-unsubscribe-link' => 1 }, 'an anchor to another host is not the anchor Odoo rewrites' );
    like( caught { run_op( $fake, 'mailing.create', lists => 'News', body => $html ) }->message, qr/subject is required/, 'subject is required' );
    like( caught { run_op( $fake, 'mailing.create', subject => 'X', lists => 'News' ) }->message, qr/give a body/, 'a body is required' );
    like( caught { run_op( $fake, 'mailing.create', subject => 'X', body => $html ) }->message, qr/at least one list/, 'a list is required' );
    like( caught { run_op( $fake, 'mailing.create', subject => 'X', lists => 'News', body => $html, body_file => "$tmp/news.html" ) }->message, qr/not both/, 'one body only' );
    my $sch = run_op( $fake, 'mailing.create', subject => 'Later', lists => 'News', body => $html, schedule => '2026-10-20 08:00:00' );
    is( ( @{ $sch->changes } )[0]{vals}{schedule_type}, 'scheduled', 'a schedule makes a scheduled mailing' );
    like( caught { run_op( $fake, 'mailing.create', subject => 'X', lists => 'News', body => $html, schedule => 'tomorrow' ) }->message, qr/UTC datetime/, 'a bad schedule is refused' );

    # the update path
    my $mid = $m->{id};
    my $up = run_op( $fake, 'mailing.create', mailing => $mid, subject => 'October, corrected' );
    is_deeply( buckets($up), { 'mailing-update' => 1 }, 'a draft is updated' );
    is( ( @{ $up->changes } )[0]{before}{subject}, 'October', 'with a before-image' );
    my ( undef, $ures ) = go( $fake, 'mailing.create', mailing => $mid, subject => 'October, corrected', lists => 'News' );
    ok( $ures->ok, 'update applied' );
    is( $fake->record( 'mailing.mailing', $mid )->{subject}, 'October, corrected', 'the subject changed' );
    is_deeply( $fake->record( 'mailing.mailing', $mid )->{contact_list_ids}, [$L1], 'and the lists' );
    is_deeply( buckets( run_op( $fake, 'mailing.create', mailing => $mid, subject => 'October, corrected' ) ), { unchanged => 1 }, 'asking for what is there is unchanged' );
    $fake->record( 'mailing.mailing', $mid )->{state} = 'in_queue';
    my $e = caught { run_op( $fake, 'mailing.create', mailing => $mid, subject => 'Again' ) };
    ok( $e && $e->code eq 'not-draft' && $e->message =~ /in_queue/, 'a mailing that is not a draft is refused by name' );
    like( caught { run_op( $fake, 'mailing.create', mailing => 999, subject => 'Again' ) }->message, qr/no mailing 999/, 'an unknown mailing is refused' );
}

# --- test, send, process, cancel, status -------------------------------------------------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my @ppl = map { $fake->insert( 'mailing.contact', { name => $_, email => lc($_) . q(@example.com) } ) } qw(Ann Bob Cat Dan Eve);
    $fake->insert( 'mailing.contact.subscription', { contact_id => $_, list_id => $news, opt_out => 0 } ) for @ppl;
    Odoo::Test::MailingFixture::recompute($fake);
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'October', state => 'draft', body_html => $html, mailing_model_id => 1,
        contact_list_ids => [$news], schedule_type => 'now', email_from => 'news@example.com', write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);

    # untested
    my $e = caught { run_op( $fake, 'mailing.send', mailing => $mid ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'untested', 'a send with no test run is refused as untested' );
    like( $e->message, qr/mailing\.test --conf .* --set mailing=$mid/, 'the refusal gives the command' );
    is_deeply( buckets( run_op( $fake, 'mailing.send', mailing => $mid, require_test => 0 ) ), { send => 1 }, 'require_test=0 plans it' );

    # the test
    my $tp = run_op( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com, you@example.com' );
    is_deeply( buckets($tp), { 'test-send' => 1 }, 'a test is planned' );
    is_deeply( ( @{ $tp->changes } )[0]{vals}{to}, [ 'me@example.com', 'you@example.com' ], 'to both addresses' );
    my ( undef, $tres, $tdir ) = go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com,you@example.com' );
    ok( $tres->ok, 'the test applied' );
    is_deeply( [ map { $_->{to} } @{ $fx->{tested} } ], [ 'me@example.com', 'you@example.com' ], 'the wizard sent to both' );
    is_deeply( [ map { $_->{subject} } @{ $fx->{tested} } ], [ ('October') x 2 ], 'under the mailing\'s own subject' );
    my ($tj) = grep { ($_->{bucket} // '') eq 'test-send' } map { JSON::PP::decode_json($_) } do { open my $fh, '<', $tdir . '/journal.jsonl'; <$fh> };
    is_deeply( $tj->{returned}{sent_to}, [ 'me@example.com', 'you@example.com' ], 'the journal says who Odoo logged as reached' );
    my ($tr) = revert_of( $fake, $tdir );
    like( held( $tr, 'irreversible' )->{reason}, qr/cannot be recalled/, 'a revert holds a test that went out' );
    my $dflt = run_op( $fake, 'mailing.test', mailing => $mid );
    is_deeply( ( @{ $dflt->changes } )[0]{vals}{to}, ['tester@ours.example'], 'to defaults to the connected user' );
    like( caught { run_op( $fake, 'mailing.test', mailing => $mid, to => 'not-an-address' ) }->message, qr/not an email address/, 'a bad address is refused' );

    # a failing address fails the change
    $fx->{test_fail}{'bad@example.com'} = 'Connection refused';
    my ( undef, $fres ) = go( $fake, 'mailing.test', mailing => $mid, to => 'bad@example.com' );
    ok( !$fres->ok, 'a test Odoo logged as not sent fails the change' );
    my $jf = do { open my $fh, '<', $fres->to_hash->{journal}; join '', <$fh> };
    like( $jf, qr/did not reach bad\@example\.com: bad\@example\.com - Connection refused/, 'and says why' );
    delete $fx->{test_fail};

    # now it is tested: planned, with the counts
    my $sp = run_op( $fake, 'mailing.send', mailing => $mid, now => 1 );
    is_deeply( buckets($sp), { send => 1 }, 'after a test the send plans' );
    ok( ( grep { /to 5 address\(es\)/ } @{ $sp->to_hash->{notes} } ), 'with the audience in a note' );
    ok( ( grep { /tested by run/ } @{ $sp->to_hash->{notes} } ), 'and the test run it found' );
    my ($sc) = @{ $sp->changes };
    is( $sc->{before}{state}, 'draft', 'the before-image carries the state' );
    is( $sc->{before}{total}, 5, 'and what Odoo says it addresses' );

    # editing the mailing after the test makes it untested again
    $T += 60;
    $fake->{mailing_fx}{now} = stamp($T);
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'mailing.mailing', 'write', [ [$mid], { subject => 'October!' } ], {} );
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid ) };
    ok( $e && $e->code eq 'untested', 'a mailing edited after its test is untested again' );
    $T += 60;
    go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com' );
    ok( !caught { run_op( $fake, 'mailing.send', mailing => $mid ) }, 'and tested again by a new test' );

    # refusals
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, max => 4 ) };
    ok( $e && $e->code eq 'over-max' && $e->message =~ /5 addresses.*max=4/, 'over-max' );
    $e = caught { run_op( $fake, 'mailing.send', mailing => 999 ) };
    like( $e->message, qr/no mailing 999/, 'an unknown mailing' );
    my $empty = $fake->insert( 'mailing.list', { name => 'Empty' } );
    my $emid = $fake->insert( 'mailing.mailing', { subject => 'None', state => 'draft', mailing_model_id => 1, contact_list_ids => [$empty], write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    $e = caught { run_op( $fake, 'mailing.send', mailing => $emid, require_test => 0 ) };
    ok( $e && $e->code eq 'no-recipients', 'no-recipients' );
    $e = caught { run_op( $fake, 'mailing.test', mailing => 999 ) };
    like( $e->message, qr/no mailing 999/, 'test of an unknown mailing' );

    # the now path: Odoo's calls in order, the mail server down so the leftover push shows
    $fx->{mail_server_down} = 1;
    my $before = @{ $fx->{log} };
    my ( undef, $sres, $sdir ) = go( $fake, 'mailing.send', mailing => $mid, now => 1 );
    ok( $sres->ok, 'the send applied' );
    my @log = @{ $fx->{log} }[ $before .. $#{ $fx->{log} } ];
    my ($outgoing) = grep { /^process_email_queue/ } @log;
    is_deeply( [ map { s/ .*//r } @log ], [qw(send_mail process_email_queue)], 'now: send_mail then the mail push, and no put_in_queue first (the cron race)' ) or diag explain \@log;
    like( $outgoing, qr/^process_email_queue \d+(,\d+){4}\z/, 'the push names this mailing\'s five mails, not the whole queue' );
    my $m = $fake->record( 'mailing.mailing', $mid );
    is( $m->{state}, 'done', 'the mailing is done' );
    is( $m->{sent}, 5, 'five sent' );
    is( scalar @{ $fx->{delivered} }, 5, 'five mails reached the server' );
    my ($sj) = grep { ($_->{bucket} // '') eq 'send' } map { JSON::PP::decode_json($_) } do { open my $fh, '<', $sdir . '/journal.jsonl'; <$fh> };
    is( $sj->{returned}{sent}, 5, 'the journal has the after-image' );
    is( $sj->{returned}{state}, 'done', 'with the state' );
    is( $sres->verified, 1, 'which was verified' );
    my ($sr) = revert_of( $fake, $sdir );
    like( held( $sr, 'irreversible' )->{reason}, qr/cannot be taken back/, 'a revert holds a send' );
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid ) };
    ok( $e && $e->code eq 'not-draft' && $e->message =~ /done/, 'a sent mailing is not-draft' );

    # status
    my $st = run_op( $fake, 'mailing.status', mailing => $mid, traces => 1, queue => 1 );
    is( $st->{rows}[0]{state}, 'done', 'status: done' );
    is( $st->{rows}[0]{sent}, 5, 'sent as Odoo counts it' );
    is( $st->{rows}[0]{expected}, 5, 'expected is the traces' );
    is( $st->{rows}[0]{recipients}, 5, 'recipients is Odoo\'s total' );
    is( scalar @{ $st->{traces} }, 5, 'a row per recipient' );
    is_deeply( [ sort keys %{ { map { $_->{status} => 1 } @{ $st->{traces} } } } ], ['sent'], 'every trace is sent' );
    ok( $st->{traces}[0]{sent}, 'with its time' );
    ok( !exists $st->{traces}[0]{opened}, 'and no open time it does not have' );
    is_deeply( $st->{queue}{$mid}, { states => {} }, 'the queue read: delivered mass mail leaves no row' );
    is( $st->{queue_due}{mass_mailing}{every}, '1 days', 'queue_due: the mass-mailing cron runs daily' );
    is( $st->{queue_due}{mail}{every}, '1 hours', 'and the mail queue hourly' );
    ok( !exists $st->{rows}[0]{queue_due}, 'a finished mailing row carries no queue_due' );
    is( scalar @{ run_op( $fake, 'mailing.status' )->{rows} }, 2, 'with no selector, the latest mailings' );
    is( scalar @{ run_op( $fake, 'mailing.status', subject => 'octob' )->{rows} }, 1, 'a part of the subject finds it' );
    like( caught { run_op( $fake, 'mailing.status', mailing => 999 ) }->message, qr/no mailing 999/, 'an unknown mailing' );

    # a leftover mail shows in the queue read, with its reason
    $fake->insert( 'mail.mail', { mailing_id => $mid, state => 'exception', email_to => 'x@example.com', failure_reason => 'Connection refused' } );
    my $q = run_op( $fake, 'mailing.status', mailing => $mid, queue => 1 )->{queue}{$mid};
    is_deeply( $q->{states}, { exception => 1 }, 'a failed mail is counted by state' );
    is( $q->{failures}[0]{failure_reason}, 'Connection refused', 'with its failure_reason' );
}

# --- the queue path: send without now, status while queued, cancel, process ---------------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my @ppl = map { $fake->insert( 'mailing.contact', { name => $_, email => lc($_) . q(@example.com) } ) } qw(Ann Bob Cat);
    $fake->insert( 'mailing.contact.subscription', { contact_id => $_, list_id => $news, opt_out => 0 } ) for @ppl;
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'Queued', state => 'draft', mailing_model_id => 1, contact_list_ids => [$news],
        schedule_type => 'scheduled', schedule_date => '2026-10-20 08:00:00', write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    like( caught { run_op( $fake, 'mailing.cancel', mailing => $mid ) }->message, qr/draft, not in_queue/, 'cancel of a draft is refused by name' );
    my $sp = run_op( $fake, 'mailing.send', mailing => $mid, require_test => 0 );
    ok( ( grep { /one-off cron trigger/ } @{ $sp->to_hash->{notes} } ), 'the plan note tells how the queue moves' );
    ok( ( grep { /NOT tested/ } @{ $sp->to_hash->{notes} } ), 'and that it was not tested' );
    my ( undef, $res ) = go( $fake, 'mailing.send', mailing => $mid, require_test => 0 );
    ok( $res->ok, 'queued' );
    is_deeply( $fx->{log}, ["put_in_queue $mid"], 'without now only the queue call is made' );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'in_queue', 'in_queue' );
    my $st = run_op( $fake, 'mailing.status', mailing => $mid );
    is( $st->{rows}[0]{state}, 'in_queue', 'status shows in_queue' );
    ok( $st->{rows}[0]{queue_due}, 'with queue_due on the row' );
    is_deeply( $st->{queue_due}{mass_mailing}{triggers}, ['2026-10-20 08:00:00'], 'and the pending trigger at the schedule date' );

    # process while the schedule is in the future: the job takes nothing
    my $pp = run_op( $fake, 'mailing.process', mailing => $mid );
    is_deeply( buckets($pp), { 'mass-queue' => 1, 'mail-queue' => 1 }, 'process: two changes' );
    ok( ( grep { /takes every queued mailing/ && /mailing $mid/ } @{ $pp->to_hash->{notes} } ), 'the plan names every mailing the job would take' );
    $fx->{log} = [];
    go( $fake, 'mailing.process', mailing => $mid );
    is_deeply( [ map { s/ .*//r } @{ $fx->{log} } ], ['cron_trigger'], 'a mailing whose schedule is not due is left (and no mails to push)' );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'in_queue', 'still queued' );

    # cancel
    my $cp = run_op( $fake, 'mailing.cancel', mailing => $mid );
    is_deeply( buckets($cp), { cancel => 1 }, 'cancel is planned' );
    my ( undef, $cres, $cdir ) = go( $fake, 'mailing.cancel', mailing => $mid );
    ok( $cres->ok && $cres->verified == 1, 'cancelled and verified' );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'draft', 'back to draft' );
    ok( !$fake->record( 'mailing.mailing', $mid )->{schedule_date}, 'with the schedule cleared' );
    my ($cr) = revert_of( $fake, $cdir );
    like( held( $cr, 'irreversible' )->{reason}, qr/no inverse/, 'a revert holds a method call' );

    # now due: the push sends it in the request, and the leftover mails go in the second change
    $fake->record( 'mailing.mailing', $mid )->{state} = 'in_queue';
    $fake->record( 'mailing.mailing', $mid )->{schedule_date} = '2026-10-14 08:00:00';
    $fx->{mail_server_down} = 1;
    $fx->{log} = [];
    my ( $pplan, $pres, $pdir ) = go( $fake, 'mailing.process', mailing => $mid );
    ok( $pres->ok, 'process applied' );
    is_deeply( [ map { s/ .*//r } @{ $fx->{log} } ], [qw(cron_trigger process_email_queue)], 'the cron first, then the mail queue' );
    my @j = map { JSON::PP::decode_json($_) } do { open my $fh, '<', $pdir . '/journal.jsonl'; <$fh> };
    my ($mq) = grep { ( $_->{bucket} // '' ) eq 'mail-queue' } @j;
    is( $mq->{returned}{state}, 'done', 'the read-back: done' );
    is( $mq->{returned}{sent}, 3, 'and three sent' );
    is( scalar @{ $fx->{delivered} }, 3, 'the leftover mails reached the server' );
    my ($pr) = revert_of( $fake, $pdir );
    is( buckets($pr)->{irreversible}, 2, 'a revert holds both pushes' );

    # without a mailing: the counts of the instance
    $fx->{log} = [];
    my ( undef, $all, $alldir ) = go( $fake, 'mailing.process' );
    my @aj = map { JSON::PP::decode_json($_) } do { open my $fh, '<', $alldir . '/journal.jsonl'; <$fh> };
    is_deeply( ( grep { ( $_->{bucket} // '') eq 'mail-queue' } @aj )[0]{returned}, { queued_mailings => 0, outgoing_mails => 0 }, 'process with no mailing reads back the queue counts' );
    like( caught { run_op( $fake, 'mailing.process', mailing => 999 ) }->message, qr/no mailing 999/, 'an unknown mailing' );
}

# --- stale: the lists change between plan and apply --------------------------------------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my $c1 = $fake->insert( 'mailing.contact', { name => 'A', email => 'a@example.com' } );
    $fake->insert( 'mailing.contact.subscription', { contact_id => $c1, list_id => $news, opt_out => 0 } );
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'S', state => 'draft', mailing_model_id => 1, contact_list_ids => [$news], write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $plan = run_op( $fake, 'mailing.send', mailing => $mid, require_test => 0, now => 1 );
    my $c3 = $fake->insert( 'mailing.contact', { name => 'B', email => 'b@example.com' } );
    $fake->insert( 'mailing.contact.subscription', { contact_id => $c3, list_id => $news, opt_out => 0 } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $dir = "$runs/stale";
    mkdir $dir;
    $plan->save("$dir/plan.json");
    my $e = caught { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ) };
    ok( $e && $e->code eq 'stale', 'a list that grew between plan and apply makes the send stale' ) or diag $e;
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'draft', 'and nothing was sent' );
}

done_testing;
