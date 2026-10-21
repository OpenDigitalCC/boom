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

# The series of the fake: 16 by default; t/140-mail38.t runs this file against the 18 shapes
# (mailing.subscription, subscription_ids, opt_out_datetime, no public renderer).
my $SERIES = $ENV{OOM_MAILING_FAKE_SERIES} // 16;
my $S16    = $SERIES == 16;
my ( $SUB, $SUBF, $SINCE ) = $S16 ? ( 'mailing.contact.subscription', 'subscription_list_ids', 'unsubscription_date' ) : ( 'mailing.subscription', 'subscription_ids', 'opt_out_datetime' );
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
sub wr ($fake, $model, $ids, $v) { @{ $fake->record( $model, $_ ) }{ keys %$v } = values %$v for @$ids }
sub rows ($fake, $model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub by ($fake, $model, $field, $value) { ( grep { ( $_->{$field} // '' ) eq $value } @{ rows( $fake, $model ) } )[0] }
sub buckets ($plan) { my %b; $b{ $_->{bucket} }++ for grep { !$_->{support} } @{ $plan->changes }; \%b }
sub held ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket } @{ $plan->changes } )[0] }
sub contacts_of ($fake, $listname) {
    my $l = by( $fake, 'mailing.list', name => $listname ) or return {};
    return { map { lc( $fake->record( 'mailing.contact', $_->{contact_id} )->{email} ) => $_ }
        grep { $_->{list_id} == $l->{id} } @{ rows( $fake, $SUB ) } };
}

sub fresh (%o) {
    $runs = sprintf q(%s/runs%d), $tmp, ++$n;
    mkdir $runs;
    my ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $SERIES, %o );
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

# --- the pack is registered, and 17 and 19 are refused by name (16 and 18 have profiles; t/140 runs 18) ---------------------------------------
{
    my @mine = grep { /^mailing\./ } $reg->names;
    is_deeply( \@mine, [qw(mailing.archive mailing.blacklist mailing.blacklisted mailing.cancel mailing.contact_country mailing.contacts mailing.create mailing.delete mailing.lists mailing.partition mailing.preview mailing.process mailing.send mailing.status mailing.subscribe mailing.test)],
        'the mailing operations are registered' );
    is( $reg->class_for($_)->pack, 'mailing', "$_ speaks the mailing pack" ) for @mine;
    for my $series ( 17, 19 ) {
        my ($fake) = fresh( series => $series );
        for my $op ( 'mailing.lists', 'mailing.subscribe', 'mailing.send', 'mailing.preview', 'mailing.delete', 'mailing.archive' ) {
            my %p = $op eq 'mailing.subscribe' ? ( list => 'X', rows => "$tmp/people.csv" ) : $op =~ /^mailing\.(?:send|preview|delete|archive)\z/ ? ( mailing => 1 ) : ();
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
    is_deeply( buckets($plan), { 'contact-create' => 3 }, 'three new contacts' );
    is( $plan->{input_count}, 3, 'input_count is the rows of the file' );
    is( scalar( grep { $_->{support} && $_->{bucket} eq 'list-create' } @{ $plan->changes } ), 1, 'the new list is a support change, outside the rows' );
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
    $fake->insert( $SUB, { contact_id => $_, list_id => $news, opt_out => 0 } ) for $ann, $old;
    $fake->insert( $SUB, { contact_id => $out, list_id => $news, opt_out => 1 } );
    $fake->insert( $SUB, { contact_id => $other, list_id => $lst2, opt_out => 0 } );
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
    ok( $c2->{'ann@example.com'}{$SINCE}, 'with the date Odoo stamps' );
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
    # item 13 of the seventh try-out: the row is under created (made) or written (brought back), not only in custom
    {
        my $h = $res->to_hash;
        my $arch = by( $fake, 'mail.blacklist', email => 'archived@example.com' );
        is_deeply( $h->{created}, { 'mail.blacklist' => [ $new->{id} ] }, 'an address Odoo made is under created' );
        is_deeply( $h->{written}, { 'mail.blacklist' => [ $arch->{id} ] }, 'an archived row made active again is under written' );
        is_deeply( [ map { $_->{returned} } @{ $h->{custom} } ], [ $new->{id}, $arch->{id} ], 'and the custom line stays' );
    }
    ok( $new && $new->{active}, 'the address is on the blacklist' );
    ok( by( $fake, 'mail.blacklist', email => 'archived@example.com' )->{active}, 'an archived row is brought back' );
    my @msgs = grep { $_->{model} eq 'mail.blacklist' } @{ rows( $fake, 'mail.message' ) };
    is( scalar @msgs, 2, 'the reason is written on each row\'s thread' );
    like( $msgs[0]{body}, qr/^Blacklisting Reason: asked to stop/, 'in the words Odoo uses' );
    my $rm = run_op( $fake, 'mailing.blacklist', email => 'new@example.com', mode => 'remove', reason => 'back' );
    is_deeply( buckets($rm), { remove => 1 }, 'removal' );
    my ( undef, $rmres, $rmdir ) = go( $fake, 'mailing.blacklist', email => 'new@example.com', mode => 'remove', reason => 'back' );
    ok( $rmres->ok && !by( $fake, 'mail.blacklist', email => 'new@example.com' )->{active}, 'a removal archives the row' );
    is_deeply( $rmres->to_hash->{written}, { 'mail.blacklist' => [ by( $fake, 'mail.blacklist', email => 'new@example.com' )->{id} ] }, 'and names the row it archived under written' );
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
    $fake->insert( $SUB, { contact_id => $_, list_id => $news, opt_out => 0 } ) for @ppl;
    Odoo::Test::MailingFixture::recompute($fake);
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'October', state => 'draft', body_html => $html, mailing_model_id => 1,
        contact_list_ids => [$news], schedule_type => 'now', email_from => 'news@example.com', write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);

    # whether it was tested is the mailshot tool's rule, not this operation's: it plans untested
    my $e = caught { run_op( $fake, 'mailing.send', mailing => $mid ) };
    ok( !$e, 'a send plans with no test run: the test-before-send rule left the pack' ) or diag $e;
    is_deeply( buckets( run_op( $fake, 'mailing.send', mailing => $mid ) ), { send => 1 }, 'one send change' );
    {
        my $untested = run_op( $fake, 'mailing.send', mailing => $mid );
        my @n = grep { /no applied mailing\.test of mailing $mid since it was last written is in this registry \(oom-mailshot send refuses to send untested; this primitive does not\)/ } @{ $untested->to_hash->{notes} };
        is( scalar @n, 1, 'an untested send is planned with the note, not a hold' ) or diag explain $untested->to_hash->{notes};
        is_deeply( buckets($untested), { send => 1 }, 'and still one send change: the rule lives in the tool' );
    }
    like( caught { run_op( $fake, 'mailing.send', mailing => $mid, require_test => 0 ) }->message, qr/unknown parameter 'require_test'/, 'require_test is no longer a parameter' );
    my $rd = Odoo::Ops::Runs->new( dir => $runs );
    ok( !$rd->find( op => 'mailing.test', param => { mailing => $mid }, state => 'applied' ), 'Runs->find: no test run yet' );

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
    ok( ( grep { $_ eq "to tester\@ours.example: the connected user's own mailbox, a real one on a real instance; pass to= for a test address" } @{ $dflt->to_hash->{notes} } ),
        'without to the plan says the address is the connected user\'s real mailbox' ) or diag explain $dflt->to_hash->{notes};
    ok( !( grep { /own mailbox/ } @{ $tp->to_hash->{notes} } ), 'with to= there is no such note' );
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
    ok( !( grep { /no applied mailing\.test/ } @{ $sp->to_hash->{notes} } ), 'and no untested note once an applied test is in the registry' ) or diag explain $sp->to_hash->{notes};
    my ($sc) = @{ $sp->changes };
    is( $sc->{before}{state}, 'draft', 'the before-image carries the state' );
    is( $sc->{before}{total}, 5, 'and what Odoo says it addresses' );

    # what the mailshot tool asks the registry: a successful test of this mailing since it was last written
    my $written = $fake->record( 'mailing.mailing', $mid )->{write_date};
    my $test = $rd->find( op => 'mailing.test', param => { mailing => $mid }, since => $written, state => 'applied', ok => 1 );
    ok( $test && $test->{op} eq 'mailing.test', 'Runs->find: the applied test run of this mailing since it was written' );
    ok( !$rd->find( op => 'mailing.test', param => { mailing => $mid + 1 }, state => 'applied' ), 'not another mailing\'s' );
    ok( !$rd->find( op => 'mailing.test', param => { mailing => $mid }, state => 'planned' ), 'nor in a state it is not in' );
    $T += 60;
    $fake->{mailing_fx}{now} = stamp($T);
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'mailing.mailing', 'write', [ [$mid], { subject => 'October!' } ], {} );
    $written = $fake->record( 'mailing.mailing', $mid )->{write_date};
    ok( !$rd->find( op => 'mailing.test', param => { mailing => $mid }, since => $written, state => 'applied' ), 'Runs->find: a mailing edited after its test has none since' );
    $T += 60;
    go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com' );
    ok( $rd->find( op => 'mailing.test', param => { mailing => $mid }, since => $written, state => 'applied', ok => 1 ), 'and has one again after a new test' );
    ok( !$rd->find( op => 'mailing.send', since => 0 ), 'an op with no runs finds nothing' );

    # refusals
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, max => 4 ) };
    ok( $e && $e->code eq 'over-max' && $e->message =~ /5 addresses.*max=4/, 'over-max' );
    $e = caught { run_op( $fake, 'mailing.send', mailing => 999 ) };
    like( $e->message, qr/no mailing 999/, 'an unknown mailing' );
    my $empty = $fake->insert( 'mailing.list', { name => 'Empty' } );
    my $emid = $fake->insert( 'mailing.mailing', { subject => 'None', state => 'draft', mailing_model_id => 1, contact_list_ids => [$empty], write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    $e = caught { run_op( $fake, 'mailing.send', mailing => $emid ) };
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
    is( $st->{rows}[0]{recipients_now}, 5, 'recipients_now is the contacts of the lists today' );
    ok( ( grep { $_->{name} eq 'recipients_now' } @{ $reg->class_for('mailing.status')->fields } ), 'and is in the declared fields' );
    # a repeat of a sent mailing: the create plan names it (second try-out, item 3)
    {
        my $subj = $fake->record( 'mailing.mailing', $mid )->{subject};
        my $again = run_op( $fake, 'mailing.create', subject => $subj, lists => 'News', body => $html );
        my ($note) = grep { /^sent before:/ } @{ $again->notes };
        like( $note, qr/^sent before: mailing $mid \(done, 2026-\d\d-\d\d \d\d:\d\d\) has this subject and these lists; this plan makes a new draft\z/, 'a repeat of a sent mailing says so in a plan note' );
        is_deeply( buckets($again), { 'mailing-create' => 1 }, 'and still plans the new draft' );
        $fake->insert( 'mailing.list', { name => 'Other' } );
        ok( !( grep { /^sent before:/ } @{ run_op( $fake, 'mailing.create', subject => $subj, lists => 'Other', body => $html )->notes } ), 'other lists: not the same mailing, no note' );
        ok( !( grep { /^sent before:/ } @{ run_op( $fake, 'mailing.create', subject => 'Never sent', lists => 'News', body => $html )->notes } ), 'another subject: no note' );
        like( caught { run_op( $fake, 'mailing.status', mailing => 999 ) }->fix, qr/^oom-ops run mailing\.status --conf <conf> lists the mailings\z/, 'no mailing carries a fix that finds ids' );
    }
    my $row = $st->{rows}[0];
    ok( !exists $st->{traces} && !exists $st->{queue}, 'one shape: no map beside the rows, traces and queue live in the mailing\'s row' );
    is( scalar @{ $row->{traces} }, 5, 'a row per recipient' );
    is( $row->{traces_total}, 5, 'with the total' );
    is_deeply( [ sort keys %{ { map { $_->{status} => 1 } @{ $row->{traces} } } } ], ['sent'], 'every trace is sent' );
    ok( $row->{traces}[0]{sent}, 'with its time' );
    ok( !exists $row->{traces}[0]{opened}, 'and no open time it does not have' );
    ok( $row->{traces}[0]{id} && $row->{traces}[0]{contact_id}, 'a trace carries its id and the contact it is of' );
    is_deeply( [ map { $_->{contact_id} } @{ $row->{traces} } ], [ map { $_->{res_id} } @{ rows( $fake, 'mailing.trace' ) } ], 'the contact is res_id of the trace' );
    ok( !exists $row->{traces}[0]{mail_id}, 'no mail_id once Odoo deleted the delivered mail' );
    is_deeply( $row->{queue}, [], 'the queue read: delivered mass mail leaves no row' );
    is( $st->{queue_due}{mass_mailing}{every}, '1 days', 'queue_due: the mass-mailing cron runs daily' );
    is( $st->{queue_due}{mail}{every}, '1 hours', 'and the mail queue hourly' );
    ok( !exists $st->{rows}[0]{queue_due}, 'a finished mailing row carries no queue_due' );
    is( scalar @{ run_op( $fake, 'mailing.status' )->{rows} }, 2, 'with no selector, the latest mailings' );
    is( scalar @{ run_op( $fake, 'mailing.status', subject => 'octob' )->{rows} }, 1, 'a part of the subject finds it' );
    like( caught { run_op( $fake, 'mailing.status', mailing => 999 ) }->message, qr/no mailing 999/, 'an unknown mailing' );

    # a mailing to partners keeps a list it once had; its domain names a partner field that mailing.contact has not
    {
        my $pm = $fake->insert( 'mailing.mailing', { subject => 'partners', state => 'done', mailing_model_id => 2,
            contact_list_ids => [ rows( $fake, 'mailing.list' )->[0]{id} ], mailing_domain => q{[('parent_name', 'ilike', 'cronus')]} } );
        my $all = run_op( $fake, 'mailing.status', remaining => 1 );
        my ($prow) = grep { $_->{id} == $pm } @{ $all->{rows} };
        ok( $prow, 'with no selector, a mailing to partners is read with the others' );
        ok( !defined $prow->{recipients_now}, '... recipients_now is null for it' );
        like( $prow->{recipients_now_note}, qr/a mailing to res\.partner, not to mailing lists/, '... with the note naming its model' );
        ok( !exists $prow->{remaining}, '... and it has no remaining' );
        delete $fake->{data}{'mailing.mailing'}{$pm};
    }

    # a leftover mail shows in the queue read, with its reason
    $fake->insert( 'mail.mail', { mailing_id => $mid, state => 'exception', email_to => 'x@example.com', failure_reason => 'Connection refused' } );
    my $q = run_op( $fake, 'mailing.status', mailing => $mid, queue => 1 )->{rows}[0]{queue};
    is_deeply( $q, [ { state => 'exception', count => 1, failure_reason => 'Connection refused' } ], 'a failed mail is counted by state, with its failure_reason' );
}

# --- the queue path: send without now, status while queued, cancel, process ---------------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my @ppl = map { $fake->insert( 'mailing.contact', { name => $_, email => lc($_) . q(@example.com) } ) } qw(Ann Bob Cat);
    $fake->insert( $SUB, { contact_id => $_, list_id => $news, opt_out => 0 } ) for @ppl;
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'Queued', state => 'draft', mailing_model_id => 1, contact_list_ids => [$news],
        schedule_type => 'scheduled', schedule_date => '2026-10-20 08:00:00', write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    like( caught { run_op( $fake, 'mailing.cancel', mailing => $mid ) }->message, qr/draft, not in_queue/, 'cancel of a draft is refused by name' );
    my $sp = run_op( $fake, 'mailing.send', mailing => $mid );
    ok( ( grep { /one-off cron trigger/ } @{ $sp->to_hash->{notes} } ), 'the plan note tells how the queue moves' );
    my ( undef, $res ) = go( $fake, 'mailing.send', mailing => $mid );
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


# --- email= on subscribe (item 8) --------------------------------------------------------------------------
( $fake, $fx ) = fresh();
{
    my $ann = $fake->insert( 'mailing.contact', { name => 'Ann Example', email => 'ann@example.com' } );
    my $bob = $fake->insert( 'mailing.contact', { name => 'Bob Example', email => 'bob@example.com' } );
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    $fake->insert( $SUB, { contact_id => $_, list_id => $news, opt_out => 0 } ) for $ann, $bob;
    Odoo::Test::MailingFixture::recompute($fake);

    # subscribe: an address on its own makes a contact named from the local part
    my $sub = run_op( $fake, 'mailing.subscribe', list => 'News', email => ' New.Person@Example.com , ann@example.com, nonsense' );
    is_deeply( buckets($sub), { 'contact-create' => 1, 'already-subscribed' => 1, 'invalid-email' => 1 }, 'email= in subscribe mode: three addresses, three buckets' ) or diag explain buckets($sub);
    is( $sub->{input_count}, 3, 'one row per address' );
    my ($mk) = grep { $_->{bucket} eq 'contact-create' } @{ $sub->changes };
    is( $mk->{vals}{name}, 'new.person', 'named from the local part of the normalised address' );
    ok( ( grep { /named from the address.*new\.person\@example\.com as 'new\.person'/ } @{ $sub->to_hash->{notes} } ), 'and the plan note says so' );
    is_deeply( buckets( run_op( $fake, 'mailing.subscribe', list => 'News', email => 'ann@example.com', mode => 'subscribe' ) ), { 'already-subscribed' => 1 }, 'an existing contact keeps its name (no update from an address alone)' );
    # names= beside email=: one per address, in order
    my $named = run_op( $fake, 'mailing.subscribe', list => 'News', email => 'dee@example.com, eli@example.com', names => 'Dee Smith, Eli Jones' );
    is_deeply( [ map { $_->{vals}{name} } grep { $_->{bucket} eq 'contact-create' } @{ $named->changes } ], [ 'Dee Smith', 'Eli Jones' ], 'names= names the contacts, in the order of email=' );
    ok( !( grep { /named from the address/ } @{ $named->to_hash->{notes} } ), 'and no naming-from-the-address note' );
    my $short = caught { run_op( $fake, 'mailing.subscribe', list => 'News', email => 'dee@example.com, eli@example.com', names => 'Dee Smith' ) };
    ok( $short && $short->kind eq 'usage' && $short->message =~ /names has 1 name\(s\) for 2 address\(es\)/ && $short->fix, 'a count that differs is usage, with a fix' ) or diag $short;
    my $alone = caught { run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/people.csv", names => 'X' ) };
    ok( $alone && $alone->kind eq 'usage' && $alone->message =~ /names goes with email/, 'names without email is usage' ) or diag $alone;
    like( $reg->class_for('mailing.subscribe')->params->{names}{help}, qr/local part/, 'describe says what happens without names' );

    my ( undef, $sres ) = go( $fake, 'mailing.subscribe', list => 'News', email => 'new.person@example.com' );
    ok( $sres->ok && by( $fake, 'mailing.contact', name => 'new.person' ), 'applied: the contact has that name' );

    # unsubscribe and remove only need to match
    my $un = run_op( $fake, 'mailing.subscribe', list => 'News', email => 'ann@example.com,nobody@example.com', mode => 'unsubscribe' );
    is_deeply( buckets($un), { unsubscribe => 1, 'not-subscribed' => 1 }, 'email= in unsubscribe mode' );
    my ( undef, $ures ) = go( $fake, 'mailing.subscribe', list => 'News', email => 'ann@example.com', mode => 'unsubscribe' );
    ok( $ures->ok && contacts_of( $fake, 'News' )->{'ann@example.com'}{opt_out}, 'Ann is opted out by address alone' );
    my $rm = run_op( $fake, 'mailing.subscribe', list => 'News', email => 'bob@example.com', mode => 'remove' );
    is_deeply( buckets($rm), { remove => 1 }, 'email= in remove mode' );
    ok( !( grep { /named from the address/ } @{ $rm->to_hash->{notes} } ), 'and no naming note when nothing is created' );

    # one way in only, named
    my $both = caught { run_op( $fake, 'mailing.subscribe', list => 'News', email => 'a@example.com', rows => "$tmp/people.csv" ) };
    ok( $both && $both->kind eq 'usage' && $both->message =~ /exactly one of rows, records, mapping, email \(got rows email\)|exactly one of .*email.*\(got email rows\)/, 'rows and email together are refused by name' ) or diag $both;
    my $three = caught { run_op( $fake, 'mailing.subscribe', list => 'News', email => 'a@example.com', rows => "$tmp/people.csv", records => [] ) };
    like( $three->message, qr/got (?:rows records email|email rows records)/, 'rows, records and email together are refused by name' );
    like( caught { run_op( $fake, 'mailing.subscribe', list => 'News' ) }->message, qr/exactly one of rows, records, mapping, email/, 'with none, the refusal names all four' );
}

# --- mailing.create: the text-part note (item 10) --------------------------------------------------------------
( $fake, $fx ) = fresh();
{
    $fake->insert( 'mailing.list', { name => 'News' } );
    my $plan = run_op( $fake, 'mailing.create', subject => 'Note', lists => 'News', body => $html );
    my @tp = grep { /text part's unsubscribe link (?:will 404|will not work).*HTML part and the List-Unsubscribe header work.*fault 001/ } @{ $plan->to_hash->{notes} };
    is( scalar @tp, 1, 'the create plan carries the one line: the text part\'s unsubscribe link will 404, the HTML part and the header work' );
    is_deeply( buckets($plan), { 'mailing-create' => 1 }, 'and holds nothing for it' );
}

# --- mailing.preview (item 9) -------------------------------------------------------------------------------------
( $fake, $fx ) = fresh();
my ( $PM, $PN, @PC );
{
    $PN = $fake->insert( 'mailing.list', { name => 'News' } );
    @PC = map { $fake->insert( 'mailing.contact', { name => $_, email => lc($_) . q(@example.com) } ) } qw(Ann Bob Cat);
    $fake->insert( $SUB, { contact_id => $PC[0], list_id => $PN, opt_out => 1 } );    # Ann opted out
    $fake->insert( $SUB, { contact_id => $_, list_id => $PN, opt_out => 0 } ) for @PC[ 1, 2 ];
    my $body = '<p>Hello <t t-out="object.name"/></p><p><a href="/offers">Offers</a> <a href="https://example.com/x?a=1&amp;b=2">Elsewhere</a></p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>';
    $PM = $fake->insert( 'mailing.mailing', { subject => 'Preview me', state => 'draft', body_html => $body, mailing_model_id => 1, contact_list_ids => [$PN],
        schedule_type => 'now', email_from => 'news@example.com', reply_to => 'reply@example.com', reply_to_mode => 'new', write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);

    if ($S16) {
        my $before_mails = scalar @{ rows( $fake, 'mail.mail' ) };
        my $r = run_op( $fake, 'mailing.preview', mailing => $PM );
        is( $r->{rendered_by}, 'odoo', 'rendered by Odoo (the composer\'s public get_mail_values)' );
        is( $r->{recipient}{email}, 'bob@example.com', 'default recipient: the first reachable subscription (Ann is opted out)' );
        is( $r->{subject}, 'Preview me', 'subject' );
        is( $r->{from}, 'news@example.com', 'from' );
        is( $r->{reply_to}, 'reply@example.com', 'reply_to' );
        like( $r->{html}, qr{<p>Hello Bob</p>}, 'the body is rendered for that recipient' );
        like( $r->{html}, qr{href="https://odoo\.example/offers"}, 'relative links are absolute' );
        like( $r->{html}, qr{o_layout}, 'inside the mass-mailing layout' );
        like( $r->{unsubscribe_url}, qr{^https://odoo\.example/mailing/$PM/confirm_unsubscribe\?res_id=$PC[1]&email=bob%40example\.com&token=TOKEN-SIGNED-BY-ODOO-AT-SEND\z}, 'the unsubscribe URL has the real shape with a placeholder token' );
        like( $r->{html}, qr{href="\Q$r->{unsubscribe_url}\E"|href="[^"]*confirm_unsubscribe\?res_id=$PC[1]&amp;email=bob%40example\.com&amp;token=TOKEN}, 'the anchor in the HTML is rewritten' );
        unlike( $r->{html}, qr{/unsubscribe_from_list}, 'no raw anchor left in the HTML' );
        like( $r->{text}, qr{Hello Bob}, 'the text part reads the body' );
        like( $r->{text}, qr{Offers \[1\]}, 'links become footnotes' );
        like( $r->{text}, qr{https://odoo\.example/unsubscribe_from_list}, 'the text part keeps the raw unsubscribe URL, as Odoo\'s send does (item 10)' );
        is( $r->{text_derived_by}, 'oom', 'and says the text is derived here' );
        ok( scalar @{ $r->{placeholders} }, 'what the preview does not carry is listed' );
        ok( !$r->{tracking} && !@{ $r->{tracked_links} }, 'before a send: no trace, no tracked links' );
        is( scalar @{ rows( $fake, 'mail.mail' ) }, $before_mails, 'nothing was mailed' );
        is( scalar @{ rows( $fake, 'mailing.trace' ) }, 0, 'and no trace was made' );
        ok( $r->{fields}{rendered_by}, 'the fields block explains the report' );

        my $e = run_op( $fake, 'mailing.preview', mailing => $PM, email => 'CAT@example.com' );
        is( $e->{recipient}{contact_id}, $PC[2], 'email= picks the contact' );
        like( $e->{html}, qr{Hello Cat}, 'and renders for it' );
        my $c = run_op( $fake, 'mailing.preview', mailing => $PM, contact => $PC[0] );
        like( $c->{html}, qr{Hello Ann}, 'contact= renders for a contact even if opted out' );
        like( caught { run_op( $fake, 'mailing.preview', mailing => $PM, email => 'nobody@example.com' ) }->message, qr/no contact has the address nobody\@example\.com/, 'an unknown address is refused by name' );
        like( caught { run_op( $fake, 'mailing.preview', mailing => $PM, email => 'a@example.com', contact => 1 ) }->message, qr/email or contact, not both/, 'email and contact together are refused' );
        like( caught { run_op( $fake, 'mailing.preview', mailing => 999 ) }->message, qr/no mailing 999/, 'an unknown mailing' );
        {
            my $ex = caught { run_op( $fake, 'mailing.preview', mailing => 999 ) };
            ok( $ex->kind eq 'refused' && $ex->code eq 'unknown-mailing' && $ex->fix =~ /mailing\.status/, 'an unknown mailing is a refusal, code unknown-mailing, with a fix' );
            my $uc = caught { run_op( $fake, 'mailing.preview', mailing => $PM, contact => 9999 ) };
            ok( $uc->kind eq 'refused' && $uc->code eq 'unknown-contact', 'an unknown contact id is a refusal, code unknown-contact' );
            my $ue = caught { run_op( $fake, 'mailing.preview', mailing => $PM, email => 'nobody@example.com' ) };
            ok( $ue->kind eq 'refused' && $ue->code eq 'unknown-contact', 'so is an address no contact has' );
            my $ub = caught { run_op( $fake, 'mailing.preview', mailing => $PM, html => 'maybe' ) };
            ok( $ub->kind eq 'usage' && $ub->fix =~ /oom-ops describe mailing\.preview/, 'a bad html value stays a usage error, with the describe fix' );
        }
        my $lone = $fake->insert( 'mailing.list', { name => 'Lone' } );
        $fake->insert( $SUB, { contact_id => $PC[0], list_id => $lone, opt_out => 1 } );
        my $nm = $fake->insert( 'mailing.mailing', { subject => 'Nobody', state => 'draft', body_html => $body, mailing_model_id => 1, contact_list_ids => [$lone], write_date => stamp($T) } );
        Odoo::Test::MailingFixture::recompute($fake);
        my $ne = caught { run_op( $fake, 'mailing.preview', mailing => $nm ) };
        ok( $ne && $ne->code eq 'no-recipients', 'a mailing nobody can be mailed for is refused as no-recipients' );
        my $nb = $fake->insert( 'mailing.mailing', { subject => 'No link', state => 'draft', body_html => '<p>Hello</p>', mailing_model_id => 1, contact_list_ids => [$PN], write_date => stamp($T) } );
        my $nl = run_op( $fake, 'mailing.preview', mailing => $nb );
        ok( !defined $nl->{unsubscribe_url} && ( grep { /no way to opt out/ } @{ $nl->{placeholders} } ), 'a body with no unsubscribe anchor has no unsubscribe_url and says so' );

        # after a send: the trace, the mail while it exists, and the tracked links Odoo made
        $fake->insert( 'link.tracker', { mass_mailing_id => $PM, url => 'https://example.com/x?a=1&b=2', short_url => 'https://odoo.example/r/abc', count => 0 } );
        $fx->{mail_server_down} = 1;
        go( $fake, 'mailing.send', mailing => $PM, now => 1 );
        my $ptrace = by( $fake, 'mailing.trace', email => 'bob@example.com' );
        my $after = run_op( $fake, 'mailing.preview', mailing => $PM, email => 'bob@example.com' );
        is( $after->{tracking}{trace_id}, $ptrace->{id}, 'after a send: the recipient\'s trace' );
        ok( !exists $after->{tracking}{mail_id} || !defined $after->{tracking}{mail_id}, 'no mail id once the mail is gone' ) or diag explain $after->{tracking};
        is( $after->{tracked_links}[0]{short_url}, 'https://odoo.example/r/abc', 'the tracked links Odoo made' );
        my $mail = $fake->insert( 'mail.mail', { mailing_id => $PM, state => 'outgoing', email_to => 'cat@example.com' } );
        $fake->record( 'mailing.trace', by( $fake, 'mailing.trace', email => 'cat@example.com' )->{id} )->{mail_mail_id} = $mail;
        my $live = run_op( $fake, 'mailing.preview', mailing => $PM, email => 'cat@example.com' );
        is( $live->{tracking}{mail_id}, $mail, 'while the mail exists, its id' );
        like( $live->{tracking}{path}, qr{^/mail/track/$mail/<token>/blank\.gif\z}, 'and the tracking path, token left out' );
        my $st = run_op( $fake, 'mailing.status', mailing => $PM, traces => 1 );
        my ($ct) = grep { $_->{email} eq 'cat@example.com' } @{ $st->{rows}[0]{traces} };
        is( $ct->{mail_id}, $mail, 'mailing.status carries the trace\'s mail_id while the mail exists' );
    }
    else {
        # Odoo 18 has no public renderer: the report says so and gives what a read knows
        my $r = run_op( $fake, 'mailing.preview', mailing => $PM );
        is( $r->{rendered_by}, 'none', 'preview on 18: nothing is rendered' );
        is( $r->{recipient}{email}, 'bob@example.com', 'default recipient: the first reachable subscription (Ann is opted out)' );
        ok( !exists $r->{subject} && !exists $r->{html} && !exists $r->{from} && !exists $r->{unsubscribe_url}, '... and there is no subject, from, html or unsubscribe url' );
        like( $r->{text}, qr{^Hello\s+Offers \[1\]\s+Elsewhere \[2\]\s+Unsubscribe \[3\]}m, 'but the text part is derived from the stored body (18)' ) or diag $r->{text};
        like( $r->{text_basis}, qr/stored body_html, unpersonalised/, 'and says what it was derived from' );
        is_deeply( [ map { $_->{verdict} } @{ $r->{text_links} } ], [qw(ok ok unsubscribe-placeholder)], 'text_links: the unsubscribe link is the placeholder, the others ok' );
        is( $r->{text_links}[0]{url}, 'https://odoo.example/offers', 'a local link is made absolute with the base URL, as Odoo does' );
        like( $r->{text_links}[2]{answers}, qr/^301 to \/mailing\/my, a page that needs a login/, 'on 18 the placeholder redirects to a login page' );
        like( $r->{text_links}[2]{fault}, qr/001-mass-mailing-text-part-unsubscribe-404/, 'and cites the fault' );
        ok( ( grep { /text part's unsubscribe link (?:will 404|will not work)/ } @{ $r->{placeholders} } ), 'and the placeholders carry the one line' );
        like( join( ' ', @{ $r->{placeholders} } ), qr/no public method that renders a mass mail.*mailing\.test/s, 'the placeholders say why and name mailing.test' );
        is( $r->{state}, 'draft', 'the state is read' );
        ok( !$r->{tracking} && !@{ $r->{tracked_links} }, 'before a send: no trace, no tracked links' );
        is( scalar @{ rows( $fake, 'mailing.trace' ) }, 0, 'a preview makes no trace' );
        is( run_op( $fake, 'mailing.preview', mailing => $PM, email => 'CAT@example.com' )->{recipient}{contact_id}, $PC[2], 'email= picks the contact' );
        is( run_op( $fake, 'mailing.preview', mailing => $PM, contact => $PC[0] )->{recipient}{contact_id}, $PC[0], 'contact= picks one even if opted out' );
        ok( $r->{fields}{rendered_by}, 'the fields block explains the report' );
        is_deeply( [ grep { /get_mail_values/ } @{ $fx->{log} } ], [], 'no render was asked of Odoo' );
    }
}

# --- the preview's sender, shape and the unknown-record kinds (third try-out items 2, 9, 10, 16) ---------------------------
if ($S16) {
    my $pe = sub { run_op( $fake, 'mailing.preview', mailing => $PM, email => 'bob@example.com', @_ ) };
    my $setp = sub ($key, $val) {
        my ($row) = grep { $_->{key} eq $key } @{ rows( $fake, 'ir.config_parameter' ) };
        if ($row) { wr( $fake, 'ir.config_parameter', [ $row->{id} ], { value => $val } ) }
        else { $fake->insert( 'ir.config_parameter', { key => $key, value => $val } ) }
    };
    my ( $mfrom, $mrow ) = ( 'Newsroom <news@example.com>', undef );
    wr( $fake, 'mailing.mailing', [$PM], { email_from => $mfrom } );
    $fake->insert( 'ir.mail_server', { name => 'catcher', sequence => 10, from_filter => '', active => 1 } );
    $setp->( 'mail.default.from', 'notifications' );
    $setp->( 'mail.catchall.domain', 'example.org' );

    my $r = $pe->();
    is( $r->{from}, $mfrom, 'from is the mailing\'s email_from, unchanged' );
    is( $r->{sent_from}, '"Newsroom" <notifications@example.org>', 'sent_from: a server with no filter, default sender from the two parameters; the author\'s name stays' );
    like( $r->{from_note}, qr/has none.*default sender notifications\@example\.org/, 'from_note names the case' );

    $setp->( 'mail.default.from', 'alerts@example.org' );
    is( $pe->()->{sent_from}, '"Newsroom" <alerts@example.org>', 'a default.from with an @ is the sender as it stands' );

    $fake->insert( 'ir.mail_server', { name => 'own', sequence => 5, from_filter => 'example.com', active => 1 } );
    $r = $pe->();
    is( $r->{sent_from}, $mfrom, 'a server whose from_filter covers the author\'s domain: no rewrite' );
    like( $r->{from_note}, qr/no rewrite: server 'own' has a from_filter for the domain example\.com/, '... and says which server' );

    wr( $fake, 'ir.mail_server', [ ( grep { $_->{name} eq 'own' } @{ rows( $fake, 'ir.mail_server' ) } )[0]{id} ], { from_filter => 'news@example.com' } );
    is( $pe->()->{sent_from}, $mfrom, 'a from_filter of exactly the author: no rewrite' );

    wr( $fake, 'ir.mail_server', [ ( grep { $_->{name} eq 'own' } @{ rows( $fake, 'ir.mail_server' ) } )[0]{id} ], { from_filter => 'example.org' } );
    $r = $pe->();
    is( $r->{sent_from}, '"Newsroom" <alerts@example.org>', 'a server covering the default sender takes the mail, sent as the default sender' );
    like( $r->{from_note}, qr/server 'own' covers the default sender alerts\@example\.org/, '... and says so' );

    wr( $fake, 'ir.mail_server', [ ( grep { $_->{name} eq 'own' } @{ rows( $fake, 'ir.mail_server' ) } )[0]{id} ], { active => 0 } );
    wr( $fake, 'mailing.mailing', [$PM], { email_from => 'news@example.com' } );
    is( $pe->()->{sent_from}, '"news" <alerts@example.org>', 'a bare address: the local part is the name, as Odoo does' );
    wr( $fake, 'mailing.mailing', [$PM], { email_from => 'alerts@example.org' } );
    is( $pe->()->{sent_from}, 'alerts@example.org', 'an author that is already the default sender: no rewrite' );

    # html=0 and html=inner, and text before html in what oom-ops prints
    wr( $fake, 'mailing.mailing', [$PM], { email_from => 'news@example.com' } );
    my $h0 = $pe->( html => 0 );
    ok( !exists $h0->{html} && $h0->{text} && $h0->{unsubscribe_url} && exists $h0->{tracked_links}, 'html=0: no html string; text, links and the rest stay' );
    my $hi = $pe->( html => 'inner' );
    unlike( $hi->{html}, qr/o_layout/, 'html=inner: no layout wrapper' );
    like( $hi->{html}, qr{href="https://odoo\.example/offers"}, '... local links made absolute' );
    unlike( $hi->{html}, qr{/unsubscribe_from_list}, '... the unsubscribe anchor rewritten' );
    like( $hi->{html}, qr{<p>Hello <t t-out="object\.name"/></p>}, '... the body as the mailing holds it (not rendered per recipient)' );
    like( $hi->{fields}{html}{string}, qr/html=inner.*without the layout wrapper/s, 'the fields block says what inner is' );
    like( $pe->( html => 1 )->{html}, qr/o_layout/, 'html=1 is the default full rendering' );
}

# --- the unknown-record kinds across the pack (item 2, 16) ----------------------------------------------------------------
{
    my $kind = sub ($op, %p) { my $e = caught { run_op( $fake, $op, %p ) }; $e };
    for my $op (qw(mailing.status mailing.preview mailing.test mailing.send mailing.cancel mailing.process mailing.archive mailing.delete)) {
        my %p = $op eq 'mailing.test' ? ( mailing => 9999, to => 'a@example.com' ) : $op eq 'mailing.process' ? ( mailing => 9999 ) : ( mailing => 9999 );
        my $e = $kind->( $op, %p );
        ok( $e && ref $e && $e->kind eq 'refused' && ( $e->code // '' ) eq 'unknown-mailing' && length( $e->fix // '' ), "$op: an id with no mailing is refused, unknown-mailing, with a fix" ) or diag "$op: " . ( $e // 'no error' );
    }
    my $arch = by( $fake, 'mailing.mailing', subject => 'Preview me' );
    wr( $fake, 'mailing.mailing', [ $arch->{id} ], { active => 0 } );
    for my $op (qw(mailing.status mailing.preview)) {
        my $e = $kind->( $op, mailing => $arch->{id} );
        ok( $e && $e->kind eq 'refused' && $e->code eq 'archived' && $e->fix =~ /archived=1/ && $e->message =~ /archived; pass archived=1/, "$op: an archived mailing is refused, code archived, with the fix" );
    }
    wr( $fake, 'mailing.mailing', [ $arch->{id} ], { active => 1 } );
    my $ul = $kind->( 'mailing.contacts', list => 99999 );
    ok( $ul->kind eq 'refused' && $ul->code eq 'unknown-list', 'mailing.contacts: a list id with no row is unknown-list' );
    my $us = $kind->( 'mailing.subscribe', list => 99999, rows => "$tmp/people.csv" );
    ok( $us->kind eq 'refused' && $us->code eq 'unknown-list', 'mailing.subscribe: so is a list id on subscribe' );
    # a parameter mistake stays usage, and its fix is the describe line
    my $ex = $kind->( 'mailing.blacklist', rows => "$tmp/people.csv", email => 'a@example.com' );
    ok( $ex->kind eq 'usage' && $ex->fix eq 'oom-ops describe mailing.blacklist lists the parameters' && $ex->message =~ /give exactly one of .*\(got (?:email rows|rows email)\)/, 'two exclusive parameters: usage, and the fix is the describe line' ) or diag "$ex";
    my $ed = $kind->( 'mailing.delete', mailing => 1, list => 1 );
    ok( $ed->kind eq 'usage' && $ed->fix =~ /oom-ops describe mailing\.delete/, 'mailing.delete: the same for its exclusive parameters' ) or diag "$ed";
}

# --- mailing.archive and mailing.delete ------------------------------------------------------------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my @ppl = map { $fake->insert( 'mailing.contact', { name => $_, email => lc($_) . q(@example.com) } ) } qw(Ann Bob);
    $fake->insert( $SUB, { contact_id => $_, list_id => $news, opt_out => 0 } ) for @ppl;
    Odoo::Test::MailingFixture::recompute($fake);
    my $draft = $fake->insert( 'mailing.mailing', { subject => 'Draft one', state => 'draft', body_html => $html, body_arch => $html, mailing_model_id => 1,
        contact_list_ids => [$news], schedule_type => 'now', email_from => 'news@example.com', reply_to => 'r@example.com', reply_to_mode => 'new', write_date => stamp($T) } );
    my $sent = $fake->insert( 'mailing.mailing', { subject => 'Sent one', state => 'draft', body_html => $html, mailing_model_id => 1, contact_list_ids => [$news], write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    go( $fake, 'mailing.send', mailing => $sent, now => 1 );
    is( $fake->record( 'mailing.mailing', $sent )->{state}, 'done', 'one mailing sent' );

    # delete: a draft goes, with a before-image; a sent one is kept and the hold names who was mailed
    my $dp = run_op( $fake, 'mailing.delete', mailing => $draft );
    is_deeply( buckets($dp), { delete => 1 }, 'a draft is planned for deletion' );
    is( ( @{ $dp->changes } )[0]{before}{state}, 'draft', 'with a before-image' );
    my $hold = run_op( $fake, 'mailing.delete', mailing => $sent );
    is_deeply( buckets($hold), { 'sent-kept' => 1 }, 'a sent mailing holds as sent-kept' );
    my $why = held( $hold, 'sent-kept' )->{reason};
    like( $why, qr/kept as the record of what went out; archive it with mailing\.archive/, 'the hold says why and what to do' );
    like( $why, qr/ann\@example\.com \(trace \d+, contact $ppl[0], sent\).*bob\@example\.com/, 'and names the traces and the contacts they point at' );
    $fake->record( 'mailing.mailing', $draft )->{state} = 'in_queue';
    is_deeply( buckets( run_op( $fake, 'mailing.delete', mailing => $draft ) ), { 'sent-kept' => 1 }, 'a queued mailing holds too' );
    $fake->record( 'mailing.mailing', $draft )->{state} = 'draft';
    like( caught { run_op( $fake, 'mailing.delete', mailing => 999 ) }->message, qr/no mailing 999/, 'an unknown mailing' );

    my ( undef, $dres, $ddir ) = go( $fake, 'mailing.delete', mailing => $draft );
    ok( $dres->ok && $dres->verified == 1, 'deleted, and the absence read back' );
    ok( !$fake->record( 'mailing.mailing', $draft ), 'the draft is gone' );
    my ( $rplan, $rres ) = revert_of( $fake, $ddir );
    is_deeply( buckets($rplan), { 'undo-delete' => 1 }, 'the revert plans a recreate' );
    ok( $rres->ok, 'and applies' );
    my $back = by( $fake, 'mailing.mailing', subject => 'Draft one' );
    ok( $back && $back->{id} != $draft, 'the recreated mailing has a new id' );
    is( $back->{state}, 'draft', 'a draft again' );
    is( $back->{body_html}, $html, 'with its body' );
    is( $back->{email_from}, 'news@example.com', 'sender' );
    is_deeply( $back->{contact_list_ids}, [$news], 'and its lists' );

    # archive and restore
    my $ap = run_op( $fake, 'mailing.archive', mailing => $sent );
    is_deeply( buckets($ap), { archive => 1 }, 'archive is planned for a sent mailing' );
    is( ( @{ $ap->changes } )[0]{before}{active}, 1, 'with a before-image' );
    my ( undef, $ares, $adir ) = go( $fake, 'mailing.archive', mailing => $sent );
    ok( $ares->ok && $ares->verified == 1, 'archived and read back' );
    ok( !$fake->record( 'mailing.mailing', $sent )->{active}, 'inactive' );
    is_deeply( buckets( run_op( $fake, 'mailing.archive', mailing => $sent ) ), { unchanged => 1 }, 'archiving it again is unchanged' );
    my $dels = run_op( $fake, 'mailing.delete', mailing => $sent );
    is_deeply( buckets($dels), { 'sent-kept' => 1 }, 'an archived sent mailing is still kept' );
    my $miss = caught { run_op( $fake, 'mailing.status', mailing => $sent ) };
    like( $miss->message, qr/archived; pass archived=1/, 'status names an archived mailing as archived' );
    my $with = run_op( $fake, 'mailing.status', archived => 1 );
    ok( ( grep { $_->{id} == $sent && !$_->{active} } @{ $with->{rows} } ), 'archived=1 includes it, flagged inactive' );
    ok( !( grep { $_->{id} == $sent } @{ run_op( $fake, 'mailing.status' )->{rows} } ), 'and it is out of the default list' );
    like( caught { run_op( $fake, 'mailing.preview', mailing => $sent ) }->message, qr/archived; pass archived=1/, 'preview of an archived mailing asks for archived=1' );
    ok( run_op( $fake, 'mailing.preview', mailing => $sent, archived => 1 )->{ $S16 ? 'subject' : 'recipient' }, 'and allows it with archived=1' );
    my $rp = run_op( $fake, 'mailing.archive', mailing => $sent, active => 1 );
    is_deeply( buckets($rp), { restore => 1 }, 'active=1 restores' );
    my ( undef, $rsres ) = go( $fake, 'mailing.archive', mailing => $sent, active => 1 );
    ok( $rsres->ok && $fake->record( 'mailing.mailing', $sent )->{active}, 'restored' );
    my ( undef, undef, $adir2 ) = go( $fake, 'mailing.archive', mailing => $sent );
    ok( !$fake->record( 'mailing.mailing', $sent )->{active}, 'archived again' );
    my ( undef, $undo ) = revert_of( $fake, $adir2 );
    ok( $undo->ok && $fake->record( 'mailing.mailing', $sent )->{active}, 'the revert of an archive writes the before-image back' );
    $fake->record( 'mailing.mailing', $sent )->{state} = 'in_queue';
    ok( ( grep { /no longer take it|not sent/ } @{ run_op( $fake, 'mailing.archive', mailing => $sent )->to_hash->{notes} } ), 'archiving a queued mailing says the queue will not take it' );
    like( caught { run_op( $fake, 'mailing.archive', mailing => 999 ) }->message, qr/no mailing 999/, 'an unknown mailing' );
}

# --- third pass: write_date on status rows, the blacklist read, deleting contacts and lists --------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my $old  = $fake->insert( 'mailing.list', { name => 'Old' } );
    my $twin1 = $fake->insert( 'mailing.list', { name => 'Twin' } );
    my $twin2 = $fake->insert( 'mailing.list', { name => 'Twin' } );
    my %c = map { $_ => $fake->insert( 'mailing.contact', { name => ucfirst $_, email => "$_\@example.com", company_name => "$_ Ltd" } ) } qw(ann bob cat);
    my $dup = $fake->insert( 'mailing.contact', { name => 'Ann again', email => 'ANN@Example.com' } );
    $fake->insert( $SUB, { contact_id => $c{ann}, list_id => $news, opt_out => 0 } );
    $fake->insert( $SUB, { contact_id => $c{ann}, list_id => $old, opt_out => 1 } );
    $fake->insert( $SUB, { contact_id => $c{bob}, list_id => $news, opt_out => 1 } );
    $fake->insert( $SUB, { contact_id => $c{cat}, list_id => $news, opt_out => 0 } );
    $fake->insert( $SUB, { contact_id => $dup, list_id => $old, opt_out => 0 } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $m = $fake->insert( 'mailing.mailing', { subject => 'To news', state => 'draft', body_html => $html, mailing_model_id => 1, contact_list_ids => [$news], create_date => '2026-10-01 08:00:00', write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);

    # write_date and create_date are on the status row, and described
    my $st = run_op( $fake, 'mailing.status', mailing => $m );
    is( $st->{rows}[0]{write_date}, stamp($T), 'mailing.status carries write_date' );
    is( $st->{rows}[0]{create_date}, '2026-10-01 08:00:00', 'and create_date, as Odoo\'s UTC text' );
    is( $st->{fields}{write_date}{portable_type}, 'datetime', 'both are described in the fields block' );
    ok( $st->{fields}{create_date}, 'create_date too' );
    ok( ( grep { $_->{name} eq 'write_date' } @{ $reg->class_for('mailing.status')->fields } ), 'and in the declared fields' );

    # the blacklist read
    $fake->insert( 'mail.blacklist', { email => 'ann@example.com', active => 1, create_date => '2026-10-02 09:00:00' } );
    $fake->insert( 'mail.blacklist', { email => 'nobody@example.com', active => 1, create_date => '2026-10-03 09:00:00' } );
    $fake->insert( 'mail.blacklist', { email => 'gone@example.com', active => 0, create_date => '2026-10-04 09:00:00' } );
    go( $fake, 'mailing.blacklist', email => 'later@example.com', reason => 'asked by phone <b>& wrote</b>' );
    Odoo::Test::MailingFixture::recompute($fake);
    my $bl = run_op( $fake, 'mailing.blacklisted' );
    is_deeply( [ map { $_->{email} } @{ $bl->{rows} } ], [qw(ann@example.com nobody@example.com later@example.com)], 'active rows only by default' );
    is_deeply( [ $bl->{matching}, $bl->{shown} ], [ 3, 3 ], 'matching and shown' );
    my %by = map { $_->{email} => $_ } @{ $bl->{rows} };
    is_deeply( $by{'ann@example.com'}{contacts}, [ { id => $c{ann}, name => 'Ann' }, { id => $dup, name => 'Ann again' } ], 'a row names every contact with that normalised address' );
    is_deeply( $by{'nobody@example.com'}{contacts}, [], 'a row with no contact is still read' );
    is( $by{'ann@example.com'}{created}, '2026-10-02 09:00:00', 'created is the create date' );
    ok( !exists $by{'ann@example.com'}{reason}, 'no reason when none was written' );
    is( $by{'later@example.com'}{reason}, 'asked by phone <b>& wrote</b>', 'the reason is the text of the note on the row\'s thread, prefix off' );
    ok( $by{'later@example.com'}{active}, 'active is true' );
    my $all = run_op( $fake, 'mailing.blacklisted', archived => 1 );
    is( scalar @{ $all->{rows} }, 4, 'archived=1 includes the removed row' );
    ok( !( grep { $_->{email} eq 'gone@example.com' } @{ $all->{rows} } )[0]{active}, 'flagged inactive' );
    go( $fake, 'mailing.blacklist', email => 'later@example.com', mode => 'remove', reason => 'back on' );
    is( ( grep { $_->{email} eq 'later@example.com' } @{ run_op( $fake, 'mailing.blacklisted', archived => 1 )->{rows} } )[0]{reason}, 'back on', 'the last reason wins' );
    is_deeply( [ map { $_->{email} } @{ run_op( $fake, 'mailing.blacklisted', email => ' ANN@example.com , nobody@example.com ' )->{rows} } ], [qw(ann@example.com nobody@example.com)], 'email is matched on the normalised address' );
    is_deeply( [ map { $_->{email} } @{ run_op( $fake, 'mailing.blacklisted', contains => 'BODY@' )->{rows} } ], ['nobody@example.com'], 'contains is a substring, any case' );
    my $lim = run_op( $fake, 'mailing.blacklisted', limit => 1 );
    is_deeply( [ $lim->{matching}, $lim->{shown} ], [ 2, 1 ], 'a cut-off is never silent' );
    like( caught { run_op( $fake, 'mailing.blacklisted', limit => 0 ) }->message, qr/limit must be 1 or more/, 'limit 0 is refused' );
    ok( $bl->{fields}{reason}, 'fields are described' );

    # delete: one of four
    for my $both ( [ mailing => 1, contact => 1 ], [ contact => 1, list => 'News' ], [ email => 'a@b.example', list => 'News' ] ) {
        like( caught { run_op( $fake, 'mailing.delete', @$both ) }->message, qr/exactly one of mailing, contact, email, list \(got \w+ and \w+\)/, 'two of them together: ' . join( '+', @$both[ 0, 2 ] ) );
    }
    like( caught { run_op( $fake, 'mailing.delete' ) }->message, qr/got none/, 'none is refused' );
    like( caught { run_op( $fake, 'mailing.delete', contact => $c{ann}, force => 1 ) }->message, qr/force applies to list only/, 'force is for lists' );
    like( caught { run_op( $fake, 'mailing.delete', contact => 'ann' ) }->message, qr/contact takes ids/, 'contact takes ids' );

    # traces point at a contact: mail the news list, then delete Cat
    $fake->record( 'mailing.mailing', $m )->{state} = 'draft';
    go( $fake, 'mailing.send', mailing => $m, now => 1 );
    my $dp = run_op( $fake, 'mailing.delete', contact => "$c{cat},999" );
    is_deeply( buckets($dp), { delete => 1, 'unknown-contact' => 1 }, 'a contact deletes and an unknown id holds' );
    like( held( $dp, 'unknown-contact' )->{reason}, qr/no mailing contact 999/, 'the hold names the id' );
    my ($dc) = grep { $_->{action} eq 'custom' } @{ $dp->changes };
    is( $dc->{kind}, 'delete-contact', 'a custom change (the runner does not recreate a plain unlink)' );
    is( $dc->{before}{name}, 'Cat', 'with a before-image' );
    is( scalar @{ $dc->{before}{$SUBF} }, 1, 'that includes the subscriptions' );
    like( $dc->{reason}, qr/its 1 subscription\(s\) go with it \(News\)/, 'the reason says what cascades' );
    my $eff = $dp->effects->{'mailing.contact'};
    ok( ( grep { $_->{effect} =~ /^1 trace of mailing $m keeps its id and email; the contact is gone/ } @$eff ), 'the effects say what the traces keep and lose' ) or diag explain $eff;
    ok( ( grep { $_->{effect} =~ /subscriptions go with it/ } @$eff ), 'and what cascades (the behaviour file)' );
    is( scalar @{ rows( $fake, 'mailing.contact' ) }, 4, 'planning deleted nothing' );

    # by address: both Anns, once; an unknown and an invalid address hold
    my $ep = run_op( $fake, 'mailing.delete', email => 'ann@example.com,ANN@example.com,zed@example.com,nope' );
    is_deeply( buckets($ep), { delete => 2, 'unknown-email' => 2 }, 'every contact with the address, the address once' );
    is_deeply( [ sort map { $_->{id} } grep { $_->{action} eq 'custom' } @{ $ep->changes } ], [ sort $c{ann}, $dup ], 'both contacts' );
    is( $ep->{input_count}, 4, 'input_count is what the plan sorts' );
    like( join( ' ', map { $_->{reason} } grep { $_->{action} eq 'hold' } @{ $ep->changes } ), qr/zed\@example\.com.*'nope' is not an email address/s, 'the holds name the address' );

    # apply, then the revert restores the memberships
    my $now_before = run_op( $fake, 'mailing.status', mailing => $m )->{rows}[0]{recipients_now};
    my ( undef, $res, $dir ) = go( $fake, 'mailing.delete', email => 'ann@example.com' );
    ok( $res->ok && $res->verified == 2, 'deleted, and the absence read back' );
    ok( !$fake->record( 'mailing.contact', $c{ann} ), 'the contact is gone' );
    cmp_ok( run_op( $fake, 'mailing.status', mailing => $m )->{rows}[0]{recipients_now}, '<', $now_before, 'recipients_now follows the lists: it falls when their contacts are deleted' );
    ok( !( grep { $_->{contact_id} == $c{ann} } @{ rows( $fake, $SUB ) } ), 'its subscriptions went with it' );
    ok( $fake->record( 'mailing.list', $old ) && $fake->record( 'mailing.list', $news ), 'the lists stay' );
    my ( $rplan, $rres ) = revert_of( $fake, $dir );
    is_deeply( buckets($rplan), { 'undo-delete' => 2 }, 'the revert plans two recreates' );
    ok( $rres->ok, 'and applies' );
    my ($ann) = grep { $_->{name} eq 'Ann' } @{ rows( $fake, 'mailing.contact' ) };
    ok( $ann && $ann->{id} != $c{ann}, 'Ann is back with a new id' );
    is( $ann->{company_name}, 'ann Ltd', 'with her company' );
    my %mem = map { $fake->record( 'mailing.list', $_->{list_id} )->{name} => $_->{opt_out} ? 1 : 0 } grep { $_->{contact_id} == $ann->{id} } @{ rows( $fake, $SUB ) };
    is_deeply( \%mem, { News => 0, Old => 1 }, 'the memberships are back, opted out where she was' );
    ok( ( grep { $_->{name} eq 'Ann again' && $_->{email} eq 'ANN@Example.com' } @{ rows( $fake, 'mailing.contact' ) } ), 'the other contact with the address is back too' );
    is( $ann->{is_blacklisted}, 1, 'and the blacklist row, which delete never touches, still applies' );

    # lists
    my $lp = run_op( $fake, 'mailing.delete', list => 'News' );
    is_deeply( buckets($lp), { 'in-use' => 1 }, 'a list a mailing still names is held' );
    like( held( $lp, 'in-use' )->{reason}, qr/list $news \('News'\) is named by mailing $m \('To news', done\).*force=1/, 'naming the mailing and the way out' );
    my $fp = run_op( $fake, 'mailing.delete', list => "$news", force => 1 );
    is_deeply( buckets($fp), { delete => 1 }, 'force=1 plans it' );
    ok( ( grep { $_->{effect} =~ /^mailing $m loses the list/ } @{ $fp->effects->{'mailing.list'} } ), 'and says the mailing will lose the list' ) or diag explain $fp->effects;
    ok( ( grep { $_->{effect} =~ /^3 subscription row\(s\) go with the list; the contacts stay/ } @{ $fp->effects->{'mailing.list'} } ), 'and what cascades' ) or diag explain $fp->effects;
    my ($fc) = grep { $_->{action} eq 'custom' } @{ $fp->changes };
    is( $fc->{kind}, 'delete-list', 'a custom change' );
    my $ol = run_op( $fake, 'mailing.delete', list => 'Old,Nothing,Twin' );
    is_deeply( buckets($ol), { delete => 1, 'unknown-list' => 1, 'ambiguous-list' => 1 }, 'an unused list deletes; unknown and shared names hold' );
    like( held( $ol, 'ambiguous-list' )->{reason}, qr/'Twin' names 2 lists \(ids $twin1, $twin2\); give the id/, 'the shared name says which ids' );

    my ( undef, $lres, $ldir ) = go( $fake, 'mailing.delete', list => 'Old' );
    ok( $lres->ok && !$fake->record( 'mailing.list', $old ), 'the unused list is deleted' );
    is( scalar( grep { $_->{list_id} == $old } @{ rows( $fake, $SUB ) } ), 0, 'its subscriptions went' );
    ok( by( $fake, 'mailing.contact', name => 'Ann again' ), 'the contacts stay' );
    my ( undef, $lrev ) = revert_of( $fake, $ldir );
    ok( $lrev->ok, 'the revert applies' );
    my $oldback = by( $fake, 'mailing.list', name => 'Old' );
    ok( $oldback && $oldback->{id} != $old, 'the list is back with a new id' );
    my %who = map { $fake->record( 'mailing.contact', $_->{contact_id} )->{name} => $_->{opt_out} ? 1 : 0 } grep { $_->{list_id} == $oldback->{id} } @{ rows( $fake, $SUB ) };
    is_deeply( \%who, { Ann => 1, 'Ann again' => 0 }, 'with its subscriptions, opt-outs kept' ) or diag explain \%who;

    my ( undef, $fres, $fdir ) = go( $fake, 'mailing.delete', list => "$news", force => 1 );
    ok( $fres->ok && !$fake->record( 'mailing.list', $news ), 'a forced delete applies' );
    is_deeply( $fake->record( 'mailing.mailing', $m )->{contact_list_ids}, [], 'the mailing lost the list and stays' );
    is( $fake->record( 'mailing.mailing', $m )->{state}, 'done', 'with its state' );
    my ( undef, $frev ) = revert_of( $fake, $fdir );
    ok( $frev->ok, 'its revert applies' );
    my $newsback = by( $fake, 'mailing.list', name => 'News' );
    is( scalar( grep { $_->{list_id} == $newsback->{id} } @{ rows( $fake, $SUB ) } ), 3, 'the list is back with its three subscriptions' );
    is_deeply( $fake->record( 'mailing.mailing', $m )->{contact_list_ids}, [], 'the mailing does not get the list back (the effect said so)' );
    for my $series ( 17, 19 ) {
        my ($f2) = fresh( series => $series );
        my $e = caught { run_op( $f2, 'mailing.blacklisted' ) };
        ok( $e && $e->kind eq 'refused' && $e->code eq 'series', "mailing.blacklisted on $series is refused as not probed" );
    }
}

# --- stale: the lists change between plan and apply --------------------------------------------------------
( $fake, $fx ) = fresh();
{
    my $news = $fake->insert( 'mailing.list', { name => 'News' } );
    my $c1 = $fake->insert( 'mailing.contact', { name => 'A', email => 'a@example.com' } );
    $fake->insert( $SUB, { contact_id => $c1, list_id => $news, opt_out => 0 } );
    my $mid = $fake->insert( 'mailing.mailing', { subject => 'S', state => 'draft', mailing_model_id => 1, contact_list_ids => [$news], write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $plan = run_op( $fake, 'mailing.send', mailing => $mid, now => 1 );
    my $c3 = $fake->insert( 'mailing.contact', { name => 'B', email => 'b@example.com' } );
    $fake->insert( $SUB, { contact_id => $c3, list_id => $news, opt_out => 0 } );
    Odoo::Test::MailingFixture::recompute($fake);
    my $dir = "$runs/stale";
    mkdir $dir;
    $plan->save("$dir/plan.json");
    my $e = caught { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ) };
    ok( $e && $e->code eq 'stale', 'a list that grew between plan and apply makes the send stale' ) or diag $e;
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'draft', 'and nothing was sent' );
}

# --- as a mailing operator (docs/specs/mailing-4.md, the marketing filing of 2026-10-16) ----------------------------
# The fixture's fake refuses every field-less read (require_fields) and faults for sale_invoiced_amount, the
# computed field mass_mailing_sale adds over account.move: all of this file ran under it already, and the
# blocks below prove it bites and what each read does for a user without administration rights.
{
    my ( $f1, $fx1 ) = fresh( operator => 1 );
    my $ll = $f1->insert( 'mailing.list', { name => 'Ops' } );
    my $cc = $f1->insert( 'mailing.contact', { name => 'Ann', email => 'ann@example.com' } );
    $f1->insert( $SUB, { contact_id => $cc, list_id => $ll, opt_out => 0 } );
    my $q = $f1->insert( 'mailing.mailing', { subject => 'Queued', state => 'in_queue', mailing_model_id => 1, contact_list_ids => [$ll], write_date => stamp($T),
        body_html => '<p>a &middot; b&nbsp;c &amp; d &#169; &#xe9; &lt;b&gt; &eacute;t&eacute;</p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>',
        email_from => 'news@example.com', reply_to_mode => 'update' } );
    my $d = $f1->insert( 'mailing.mailing', { subject => 'Draft', state => 'draft', mailing_model_id => 1, contact_list_ids => [$ll], write_date => stamp($T), body_html => '<p>x</p>' } );
    my $mm1 = $f1->insert( 'mail.mail', { mailing_id => $q, state => 'outgoing', email_to => 'ann@example.com' } );
    $f1->insert( 'mailing.trace', { mass_mailing_id => $q, email => 'ann@example.com', res_id => $cc, model => 'mailing.contact', mail_mail_id => $mm1, trace_status => 'outgoing' } );
    Odoo::Test::MailingFixture::recompute($f1);

    # the gate bites: a read with no fields faults, and so does the field that reads account.move
    my $none = caught { $f1->call( 'object', 'execute_kw', 'd', 2, 'k', 'mailing.mailing', 'search_read', [ [] ], {} ) };
    like( $none, qr/with no fields \(require_fields\)/, 'the strict fake refuses a read that names no fields' );
    my $acct = caught { $f1->call( 'object', 'execute_kw', 'd', 2, 'k', 'mailing.mailing', 'search_read', [ [] ], { fields => [qw(subject sale_invoiced_amount)] } ) };
    like( $acct, qr/You are not allowed to access 'Journal Entry' \(account\.move\) records/, 'and the computed field over account.move faults for this user' );

    @{ $f1->fieldless } = ();    # the deliberate field-less call above is not the pack's

    # 1: the first fault - status reads the mailing beside that field
    my $all = run_op( $f1, 'mailing.status' );
    is( scalar @{ $all->{rows} }, 2, 'mailing.status reads the mailings beside the field this user may not compute' );
    my $one = run_op( $f1, 'mailing.status', mailing => $q, traces => 1, queue => 1 );
    is( $one->{rows}[0]{subject}, 'Queued', 'and by id, with traces and queue' );
    ok( ( run_op( $f1, 'mailing.lists' ) && run_op( $f1, 'mailing.contacts', list => 'Ops' ) && run_op( $f1, 'mailing.blacklisted' ) ), 'lists, contacts and blacklisted read as well' );
    is_deeply( [ sort grep { /^mailing\./ } @{ $f1->fieldless } ], [], 'no read of the pack asked Odoo to choose the fields' );

    # 2: the second - queue_due degrades to null and a note, the counters stay
    ok( exists $one->{queue_due} && !defined $one->{queue_due}, 'queue_due is null when ir.model.data is refused' );
    is( $one->{queue_due_note}, q(queue_due not readable by this user (ir.model.data needs Administration/Access Rights); the counters are Odoo's own), 'with the note saying which model needs which group' );
    ok( exists $one->{rows}[0]{queue_due} && !defined $one->{rows}[0]{queue_due} && $one->{rows}[0]{queue_due_note}, 'the in_queue row carries queue_due null and the note too' );
    # the queue= read is mail.mail, an administration model too: null and a note, the traces and counters stay
    ok( exists $one->{rows}[0]{queue} && !defined $one->{rows}[0]{queue}, 'queue=1: the row\'s queue is null when mail.mail is refused' );
    is( $one->{rows}[0]{queue_note}, q(queue not readable by this user (mail.mail needs Administration/Settings); scheduled, sent and failed above are Odoo's own counters), 'with the note naming the model and the group' );
    is( $one->{queue_note}, $one->{rows}[0]{queue_note}, 'also at the top of the report' );
    is( scalar @{ $one->{rows}[0]{traces} }, 1, 'and traces=1 beside it still reads' );
    is( $one->{rows}[0]{recipients}, 1, 'and the mailing\'s own counters are there' );
    ok( !exists $all->{rows}[1]{queue_due} || $all->{rows}[1]{state} ne 'draft', 'a draft row has no queue_due' );

    # only ir.cron refused: the same degradation, naming the model that was refused
    my ($f2) = fresh();
    $f2->refuse_model( 'ir.cron', 'Scheduled Actions', 'Administration/Settings' );
    my $ll2 = $f2->insert( 'mailing.list', { name => 'Ops' } );
    my $q2 = $f2->insert( 'mailing.mailing', { subject => 'Queued', state => 'in_queue', mailing_model_id => 1, contact_list_ids => [$ll2], write_date => stamp($T) } );
    Odoo::Test::MailingFixture::recompute($f2);
    like( run_op( $f2, 'mailing.status', mailing => $q2 )->{queue_due_note}, qr/^queue_due not readable by this user \(ir\.cron needs Administration\/Settings\)/, 'a refused ir.cron is named as such' );

    # a fault that is not an access refusal is still a fault
    my ($f3) = fresh();
    $f3->{fail}{'ir.model.data.search_read'} = Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' );
    like( caught { run_op( $f3, 'mailing.status' ) }->message, qr/boom/, 'a fault that is not an access refusal is not swallowed' );

    # the plan note of mailing.send drops the next call and says why
    my $sp = run_op( $f1, 'mailing.send', mailing => $d );
    ok( ( grep { /next scheduled call not readable by this user \(ir\.model\.data needs Administration\/Access Rights\)/ } @{ $sp->notes } ), 'mailing.send plans for an operator, its note saying the next call is not readable' ) or diag join "\n", @{ $sp->notes };

    # a tags column (docs/specs/mailing-7.md item 2): a tag that would have to be made is held for a user who may not make it
    {
        $f1->insert( 'res.partner.category', { name => 'known' } );
        my $sub = run_op( $f1, 'mailing.subscribe', list => 'Ops', records => [
            { name => 'Bo', email => 'bo@example.com', tags => 'known' },
            { name => 'Cy', email => 'cy@example.com', tags => 'known;fresh' },
            { name => 'Di', email => 'di@example.com' } ] );
        my $s = $sub->summary;
        is_deeply( $s->{by_group}{hold}, { 'tag-not-allowed' => 1 }, 'operator: the row that needs a new tag is held tag-not-allowed' ) or diag explain $s->{by_group};
        is( $s->{will_write}, 2, 'and the others are planned' );
        like( $s->{held}[0]{reason}, qr/^cy\@example\.com names the tag 'fresh', which does not exist: this user may not create partner tags \(Odoo's access check says no\): make the tag with a config that may, or leave the tags column empty$/, 'with the reason a person acts on' );
        ok( !( grep { ( $_->{bucket} // '' ) eq 'tag-create' } @{ $sub->changes } ), 'and no tag is planned' );
        my ($f5) = fresh();
        $f5->insert( 'mailing.list', { name => 'Ops' } );
        my $ok = run_op( $f5, 'mailing.subscribe', list => 'Ops', records => [ { name => 'Cy', email => 'cy@example.com', tags => 'fresh' } ] );
        is_deeply( $ok->summary->{by_group}{will_write}, { 'contact-create' => 1, 'tag-create' => 1 }, 'a user who may make the tag plans it as before' ) or diag explain $ok->summary->{by_group};
    }

    # send --now as the operator (docs/specs/mailing-7.md item 1): the push of leftover mails reads mail.mail and is refused;
    # the send was made, so the change is applied, not failed, and says so
    {
        my ( undef, $nres, $ndir ) = go( $f1, 'mailing.send', mailing => $d, now => 1 );
        ok( $nres->ok, 'operator: send --now is applied, not failed' ) or diag explain $nres->to_hash->{failed_changes};
        is( $f1->record( 'mailing.mailing', $d )->{state}, 'done', 'and the mailing was sent' );
        is_deeply( [ $nres->to_hash->{verified}, $nres->to_hash->{not_verified} ], [ 0, 1 ], 'the change is not verified' );
        like( $nres->to_hash->{custom}[0]{returned}{note}, qr/^the push of the mails left outgoing not readable by this user \(mail\.mail needs Administration\/Settings\); the mailing was sent/, 'with a note naming mail.mail and its group' );
        is( $nres->to_hash->{custom}[0]{returned}{state}, 'done', 'the after-image is still read' );
        is_deeply( [ grep { /^send_mail/ } map { s/ .*//r } @{ $fx1->{log} } ], ['send_mail'], 'the send itself was made' );
        # Odoo refusing the send itself is still the change's failure
        my $d2 = $f1->insert( 'mailing.mailing', { subject => 'Draft 2', state => 'draft', mailing_model_id => 1, contact_list_ids => [$ll], write_date => stamp($T), body_html => '<p>x</p>' } );
        $f1->{fail}{'mailing.mailing.action_send_mail'} = Odoo::Error->new( kind => 'fault', message => "You are not allowed to access 'Mass Mailing' (mailing.mailing) records.", fault_class => 'odoo.exceptions.AccessError' );
        my ( undef, $fres ) = go( $f1, 'mailing.send', mailing => $d2, now => 1 );
        ok( !$fres->ok && $fres->to_hash->{counts}{failed} == 1, 'a send Odoo refuses fails the change' );
        delete $f1->{fail}{'mailing.mailing.action_send_mail'};
        # an administrator's --now still pushes and is verified
        my ($f4) = fresh();
        my $l4 = $f4->insert( 'mailing.list', { name => 'Ops' } );
        my $c4 = $f4->insert( 'mailing.contact', { name => 'Ann', email => 'ann@example.com' } );
        $f4->insert( $SUB, { contact_id => $c4, list_id => $l4, opt_out => 0 } );
        my $d4 = $f4->insert( 'mailing.mailing', { subject => 'Draft', state => 'draft', mailing_model_id => 1, contact_list_ids => [$l4], write_date => stamp($T), body_html => '<p>x</p>' } );
        Odoo::Test::MailingFixture::recompute($f4);
        my ( undef, $ares ) = go( $f4, 'mailing.send', mailing => $d4, now => 1 );
        is_deeply( [ $ares->to_hash->{verified}, $ares->to_hash->{not_verified} ], [ 1, 0 ], 'a user who may read mail.mail gets a verified send' );
        ok( !defined $ares->to_hash->{custom}[0]{returned}{note}, 'and no note' );
    }

    # the preview: sent_from is a note, not a fault; entities decode (Odoo 16; 18 renders none)
    my $pv = run_op( $f1, 'mailing.preview', mailing => $q );
    if ($S16) {
        like( $pv->{from_note}, qr/^the outgoing mail servers and the sender parameters not readable by this user \(ir\.mail_server needs Administration\/Settings\); the rewrite is not worked out/, 'preview: sent_from degrades with the group named' );
        is( $pv->{sent_from}, 'news@example.com', 'and is the From as written' );
        is( $pv->{tracking}{mail_id}, $mm1, 'preview: the trace\'s mail is named though mail.mail cannot be read' );
        like( $pv->{tracking}{note}, qr/^whether the mail still exists not readable by this user \(mail\.mail needs Administration\/Settings\); mail_id is the trace's own record/, '... with a note that it is unchecked' );
        # 3: the third - the derived text decodes entities
        like( $pv->{text}, qr/^a \x{b7} b\x{a0}c & d \x{a9} \x{e9} <b> \x{e9}t\x{e9}$/m, 'preview: &middot; &nbsp; &amp; &#169; &#xe9; &lt; &eacute; read as their characters, a no-break space kept as Odoo keeps it' ) or diag $pv->{text};
        unlike( $pv->{text}, qr/&(?:middot|nbsp|amp|eacute|#)/, 'no entity is left in the text' );
        is( $pv->{text_derived_by}, 'oom', 'and the text is still said to be derived by oom' );
    }
    else {
        is( $pv->{rendered_by}, 'none', 'preview as the operator on 18: nothing rendered, no fault' );
        is( $pv->{tracking}{mail_id}, $mm1, 'the trace\'s mail is named though mail.mail cannot be read' );
        like( $pv->{tracking}{note}, qr/^whether the mail still exists not readable by this user \(mail\.mail needs Administration\/Settings\); mail_id is the trace's own record/, '... with a note that it is unchecked' );
    }
}

# --- a refused read names the field and reads the rest (docs/specs/mailing-5.md) ---------------------------------------
# 0.19 named every field and mailing.status still faulted on office.example.com: total is computed by searching the
# mailing's target model with its domain, and a mailing on partners filtered by invoices reaches account.move.
{
    my @groups = ( 'Purchase/User', 'Accounting/Billing', 'Sales/User: Own Documents Only', 'Sales/User: Own Documents Only' );
    my ( $f1, $fx1 ) = fresh( operator => 1 );
    my $ll = $f1->insert( 'mailing.list', { name => 'Ops' } );
    my @ids = map { $f1->insert( 'mailing.mailing', { subject => $_, state => 'draft', mailing_model_id => 1, contact_list_ids => [$ll], write_date => stamp($T), body_html => '<p>x</p>' } ) } qw(One Partners Three);
    Odoo::Test::MailingFixture::recompute($f1);
    $f1->unreadable_field( 'mailing.mailing', 'total', 'Journal Entry', 'account.move', @groups );
    $f1->unreadable_rows( 'mailing.mailing', 'total', $ids[1] );
    @{ $f1->fieldless } = ();

    my $ctx = ctx_for($f1);
    my $all = $reg->class_for('mailing.status')->new( ctx => $ctx, params => {} )->run;
    is( scalar @{ $all->{rows} }, 3, 'refused total: mailing.status returns three rows and no fault' );
    my %by = map { $_->{subject} => $_ } @{ $all->{rows} };
    ok( exists $by{Partners}{recipients} && !defined $by{Partners}{recipients}, 'the partner-domain mailing has recipients null, not 0' );
    is_deeply( $by{Partners}{unreadable},
        { recipients => 'recipients not readable by this user: its compute reads account.move (needs Purchase/User or Accounting/Billing or Sales/User: Own Documents Only)' },
        'and unreadable says which model and which groups' );
    ok( defined $by{Partners}{recipients_now}, 'recipients_now, counted from the subscriptions, is still given' );
    is_deeply( [ map { $by{$_}{recipients} } qw(One Three) ], [ undef, undef ], 'a refused field is null on every row' );
    is_deeply( $by{One}{unreadable}, $by{Partners}{unreadable}, 'with Odoo\'s text on every row' );
    is_deeply( $all->{unreadable_fields}, ['recipients'], 'the report lists unreadable_fields' );
    is( $by{Partners}{sent}, 0, 'the counters of the same row are there' );
    my $solo = $reg->class_for('mailing.status')->new( ctx => ctx_for($f1), params => { mailing => $ids[1] } )->run;
    ok( !defined $solo->{rows}[0]{recipients} && $solo->{rows}[0]{unreadable}, 'named alone, the row is the same' );

    # the audit: fields on every read, refused_fields on the refused one, and the retries as usual
    my @rd = grep { ( $_->{method} // '' ) =~ /^(?:search_read|read)\z/ && ( $_->{model} // '' ) ne 'res.users' } @{ $ctx->audit->records };
    is( scalar( grep { !exists $_->{fields} } @rd ), 0, 'every read line of the audit carries fields' );
    my @ref = grep { exists $_->{refused_fields} } @rd;
    is( scalar @ref, 1, 'exactly one line carries refused_fields' );
    is_deeply( $ref[0]{refused_fields}, ['total'], 'the refused one, naming total' );
    is_deeply( [ $ref[0]{outcome}, $ref[0]{fault_category}, $ref[0]{method}, $ref[0]{model} ], [ 'fault', 'access', 'search_read', 'mailing.mailing' ], 'and it is the first read, the access fault' );
    ok( ( grep { $_ eq 'total' } @{ $ref[0]{fields} } ) && ( grep { $_ eq 'subject' } @{ $ref[0]{fields} } ), 'whose fields are the list asked' );
    ok( scalar( grep { $_->{outcome} eq 'answered' && $_->{method} eq 'read' && $_->{model} eq 'mailing.mailing' } @rd ) >= 2, 'the retry reads are written as usual' );

    # a refused subject cannot be done without: the fault stands, with the fix
    $f1->unreadable_field( 'mailing.mailing', 'subject', 'Journal Entry', 'account.move', @groups );
    my $e = caught { $reg->class_for('mailing.status')->new( ctx => ctx_for($f1), params => {} )->run };
    ok( $e && $e->is_access_denied, 'a refused subject is still a fault' ) or diag $e;
    like( $e->fix, qr/^this user may not read account\.move \(needs Purchase\/User or Accounting\/Billing or Sales\/User: Own Documents Only\); the call was mailing\.mailing\.search_read fields .*subject.*; ask the administrator/, 'with a fix naming the model, the groups and the read' );

    # the other reads that name a computed field: lists (counts), contacts (blacklisted), send (total in the before-image)
    {
        my ($g) = fresh();
        $g->{fields}{'mailing.list'}{$_}{store} = 0 for qw(contact_count_blacklisted contact_count_email);
        $g->{fields}{'mailing.contact'}{is_blacklisted}{store} = 0;
        my @l = map { $g->insert( 'mailing.list', { name => $_ } ) } qw(Alpha Beta);
        my $c = $g->insert( 'mailing.contact', { name => 'Ann', email => 'ann@example.com' } );
        $g->insert( $SUB, { contact_id => $c, list_id => $l[0], opt_out => 0 } );
        my $mid = $g->insert( 'mailing.mailing', { subject => 'S', state => 'draft', mailing_model_id => 1, mailing_model_real => 'mailing.contact', contact_list_ids => [ $l[0] ], write_date => stamp($T), body_html => $html } );
        Odoo::Test::MailingFixture::recompute($g);
        $g->unreadable_field( 'mailing.list', 'contact_count_blacklisted', 'Contact', 'res.partner', 'Contact Creation' );
        $g->unreadable_rows( 'mailing.list', 'contact_count_blacklisted', $l[1] );
        my $ls = run_op( $g, 'mailing.lists' );
        my %lb = map { $_->{name} => $_ } @{ $ls->{rows} };
        ok( !defined $lb{Alpha}{blacklisted} && $lb{Alpha}{unreadable}{blacklisted} =~ /^blacklisted not readable by this user: its compute reads res\.partner/, 'lists: a refused count is null on every list, with the note' );
        is_deeply( $lb{Beta}{unreadable}, $lb{Alpha}{unreadable}, 'lists: the same note on the other list' );
        is_deeply( $ls->{unreadable_fields}, ['blacklisted'], 'lists: unreadable_fields' );
        $g->unreadable_field( 'mailing.contact', 'is_blacklisted', 'Contact', 'res.partner', 'Contact Creation' );
        my $cs = run_op( $g, 'mailing.contacts' );
        ok( !defined $cs->{rows}[0]{blacklisted} && $cs->{rows}[0]{unreadable}{blacklisted}, 'contacts: a refused blacklisted is null with the note' );
        is( $cs->{rows}[0]{email}, 'ann@example.com', 'and the rest of the row is read' );
        delete $g->{unreadable}{'mailing.contact'};    # the send needs the contacts' own fields
        $g->unreadable_field( 'mailing.mailing', 'total', 'Journal Entry', 'account.move', 'Accounting/Billing' );
        my $sp = run_op( $g, 'mailing.send', mailing => $mid );
        ok( !exists $sp->changes->[0]{before}{total}, 'send: a refused total is left out of the before-image, not a fault' ) or diag explain $sp->changes->[0]{before};
    }

    # an access fault from any op carries a fix
    my ($f2) = fresh();
    $f2->refuse_model( 'mailing.list', 'Mailing List', 'Marketing/User' );
    my $e2 = caught { run_op( $f2, 'mailing.lists' ) };
    ok( $e2 && $e2->is_access_denied, 'mailing.lists as a user who may not read mailing.list is an access fault' ) or diag $e2;
    like( $e2->fix, qr/^this user may not read mailing\.list \(needs Marketing\/User\); the call was mailing\.list\.search_read fields /, 'its fix names the model, the group and the read' );
    my $plain = Odoo::Error->new( kind => 'fault', message => "You are not allowed to create 'X' (x.y) records.", fault_class => 'odoo.exceptions.AccessError' );
    like( $plain->fix, qr/^this user may not create x\.y; ask the administrator/, 'an access fault the guard never saw still has a fix' );
    is( Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' )->fix, undef, 'a fault that is not an access refusal has none made up' );
    is( Odoo::Error->new( kind => 'fault', message => 'x', fault_class => 'odoo.exceptions.AccessError', fix => 'mine' )->fix, 'mine', 'and a fix a caller set stands' );
}


done_testing;
