use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::DiscussFixture;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Discuss::Common;
use Odoo::Ops::Journal;
use Odoo::Ops::PlanPrint;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# docs/specs/discuss-2.md: the five discuss operations on Odoo 18 and 19, where the channel models are
# discuss.channel and discuss.channel.member, as the 18.0 and 19.0 sources do them (see
# t/lib/Odoo/Test/DiscussFixture.pm): a str body is escaped unless body_is_html is set, mark_as_read
# ignores a login with no member row, an emptied message keeps Odoo's edited marker, and 19 takes the
# new content as update_data, answers a post as a list of ids and clears the parent of an emptied
# message. 17 is refused by name. t/64-discuss.t holds the 16 cases.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
my $audit = "$tmp/audit.jsonl";
mkdir "$tmp/runs";
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; $m }
sub ctx_for ( $fake, $login, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => $login, runs_dir => "$tmp/runs", audit_log => $audit, %conf ),
        credential => $fake->credential($login), transport => $fake, retries => [0] );
}
sub run_op ( $fake, $login, $op, %params ) { $reg->class_for($op)->new( ctx => ctx_for( $fake, $login ), params => \%params )->run }
sub apply ( $fake, $login, $plan ) {
    Odoo::Ops::Runner->apply( ctx_for( $fake, $login, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) );
}
sub rows ($report) { @{ $report->{rows} } }
sub change ($plan) { ( grep { $_->{action} =~ /\A(?:custom|route)\z/ } @{ $plan->changes } )[0] }
sub said ( $res, $handler ) { my ( undef, $jl ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); ( grep { ( $_->{handler} // '' ) eq $handler || $handler eq 'discuss.seen' && $_->{action} eq 'route' } @$jl )[0]{returned}{says} }

for my $series ( 18, 19 ) {
    subtest "Odoo $series" => sub {
        my $fake = Odoo::Test::DiscussFixture->new( series => $series );
        my $CH   = 'discuss.channel';
        my $MEM  = 'discuss.channel.member';
        my $ctx  = ctx_for( $fake, 'ann' );
        my $v    = $ctx->profile('discuss')->validate( $ctx->client );
        ok( $v->{ok}, "the discuss profile for $series validates against the fake" ) or diag explain $v->{missing};
        is( $ctx->profile('discuss')->series, $series, 'it is the profile of this series' );
        is( $ctx->profile('discuss')->model_name('channel'), $CH, 'the channel model is discuss.channel' );

        # reads
        my %by = map { $_->{name} => $_ } rows( run_op( $fake, 'ann', 'discuss.channels' ) );
        is_deeply( [ @{ $by{general} }{qw(id type members unread last_message seen)} ], [ 1, 'channel', 2, 1, 3, 2 ], 'discuss.channels' );
        my $r = run_op( $fake, 'ann', 'discuss.messages', channel => 1 );
        is_deeply( [ map { $_->{id} } rows($r) ], [ 3, 2, 1 ], 'discuss.messages: newest first' );
        is( ( rows($r) )[1]{body_text}, "Done & dusted\nsee file", '... body as text' );

        # post: HTML goes as HTML, the reply is threaded, the new id is found whatever Odoo answers
        my $plan = run_op( $fake, 'ann', 'discuss.post', channel => 1, body => "a < b\nsecond", reply_to => 2, mentions => 'bob' );
        like( change($plan)->{line}, qr/\Q$CH\E 1 \(general\): "a < b second".*reply to message 2 by Bob; mentions bob/, 'the plan names the channel model' );
        my $res = apply( $fake, 'ann', $plan );
        ok( $res->ok, 'posted' ) or diag explain $res->to_hash->{failed_changes};
        is( $res->verified, 1, 'read back' );
        my $mid = $res->to_hash->{custom}[0]{returned}{message_id};
        like( $mid, qr/^\d+$/, 'the message id is a number' );
        my $m = $fake->record( 'mail.message', $mid );
        is( $m->{body}, '<p>a &lt; b<br>second</p>', 'the body is stored as the HTML the plan made, not escaped twice' );
        is_deeply( [ @$m{qw(model res_id author_id parent_id message_type)} ], [ $CH, 1, 101, 2, 'comment' ], 'a comment on the channel as ann, threaded' );
        is_deeply( $m->{partner_ids}, [102], 'bob is a recipient' );
        like( join( "\n", Odoo::Ops::PlanPrint::journal_made_lines( $res->to_hash->{journal} ) ), qr/made: mail\.message $mid \(general, comment\)/, 'show says made: mail.message N' );
        my $html = apply( $fake, 'ann', run_op( $fake, 'ann', 'discuss.post', channel => 1, body => '<b>x</b>', html => 1 ) );
        is( $fake->record( 'mail.message', $html->to_hash->{custom}[0]{returned}{message_id} )->{body}, '<b>x</b>', 'html => 1 stays HTML' );

        # seen
        $fake->member( 1, 101 )->{seen_message_id} = 2;
        $fake->_recount(1);
        my $sp = run_op( $fake, 'ann', 'discuss.seen', channel => 1 );
        is( change($sp)->{model}, $MEM, 'seen: the member row is a discuss.channel.member' );
        my $sr = apply( $fake, 'ann', $sp );
        ok( $sr->ok, 'seen applies' ) or diag explain $sr->to_hash->{failed_changes};
        is( $sr->verified, 1, '... and is read back' );
        is_deeply( $fake->{routes}[-1], [ '/discuss/channel/mark_as_read', 11 ], 'it called the mark_as_read route as ann' );
        is( $fake->member( 1, 101 )->{message_unread_counter}, 0, 'nothing unread' );
        my $undo = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'ann' ), $sr->to_hash->{journal} );
        is_deeply( $undo->buckets, { irreversible => 1 }, 'a revert of seen is held' );
        my $np = run_op( $fake, 'cy', 'discuss.seen', channel => 1 );
        my $nr = apply( $fake, 'cy', $np );
        ok( $nr->ok, 'a login with no member row: Odoo answers nothing, so apply does not fail' );
        like( said( $nr, 'discuss.seen' ), qr{web route /discuss/channel/mark_as_read answered$}, '... and says the route answered, with no read-back to claim' );
        isnt( $nr->verified, 1, '... and does not call it verified' );

        # delete: the shape the series takes, the marker, the parent
        my $dp = run_op( $fake, 'bob', 'discuss.delete', message => 2 );
        my $dr = apply( $fake, 'bob', $dp );
        ok( $dr->ok, 'the author deletes' ) or diag explain $dr->to_hash->{failed_changes};
        is( $dr->verified, 1, 'read back although the body holds the edited marker' );
        my $d = $fake->record( 'mail.message', 2 );
        like( $d->{body}, qr/o-mail-Message-edited/, 'Odoo left its marker' );
        ok( Odoo::Ops::Discuss::Common::emptied( $d->{body} ), 'which counts as empty' );
        is_deeply( [ $d->{attachment_ids}, $d->{res_id}, $d->{parent_id} ], [ [], 1, $series == 19 ? undef : 1 ], 'attachments gone, channel stays, parent ' . ( $series == 19 ? 'cleared' : 'kept' ) );
        my $says = said( $dr, 'discuss.delete' );
        like( $says, qr/^message 2 of channel 1: body and attachments removed; the message record stays/, 'said in Odoo\'s terms' );
        if ( $series == 19 ) { like( $says, qr/; Odoo also cleared its parent \(message 1\)$/, '19 says it cleared the parent' ) }
        else                 { unlike( $says, qr/cleared its parent/, '18 keeps it and says nothing of it' ) }
        is_deeply( run_op( $fake, 'bob', 'discuss.delete', message => 2 )->buckets, { 'already-empty' => 1 }, 'the marker counts as empty: a second delete is skipped' );
        my $ar = apply( $fake, 'bob', run_op( $fake, 'bob', 'discuss.delete', message => 3 ) );
        ok( !$ar->ok, 'a notification is refused' );
        like( $ar->to_hash->{failed_changes}[0]{message}, qr/Only messages type comment can have their content updated on model '\Q$CH\E'/, 'in Odoo\'s words' );
        my $other = apply( $fake, 'cy', run_op( $fake, 'cy', 'discuss.delete', message => 1 ) );
        ok( !$other->ok, 'a login that did not write the message is refused by Odoo' );
        ok( apply( $fake, 'root', run_op( $fake, 'root', 'discuss.delete', message => 1 ) )->ok, 'an administrator deletes another\'s message' );
        my $ud = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'bob' ), $dr->to_hash->{journal} );
        is_deeply( $ud->buckets, { irreversible => 1 }, 'a revert of delete is held' );

        # revert of a post
        my $rv = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'ann' ), $res->to_hash->{journal} );
        is_deeply( $rv->buckets, { 'undo-post' => 1 }, 'the revert of a post is a discuss.delete' );
        ok( Odoo::Ops::Runner->apply( ctx_for( $fake, 'ann', allow_writes => 1, approval => 'none' ), $rv, dir => tempdir( DIR => $tmp ) )->ok, 'it applies' );
        ok( Odoo::Ops::Discuss::Common::emptied( $fake->record( 'mail.message', $mid )->{body} ), 'the unsent message is emptied' );
        is_deeply( $fake->fieldless, [], 'every read named its fields' );
    };
}

# 17 was not probed
{
    my $f17 = Odoo::Test::DiscussFixture->new( series => 17 );
    for my $op (qw(discuss.channels discuss.messages discuss.post discuss.seen discuss.delete)) {
        my %p = $op eq 'discuss.delete' ? ( message => 1 ) : $op eq 'discuss.channels' ? () : ( channel => 1, ( $op eq 'discuss.post' ? ( body => 'x' ) : () ) );
        my $e = caught { run_op( $f17, 'ann', $op, %p ) };
        is( ref $e && $e->can('code') ? $e->code : '', 'series', "$op: 17 is refused by name" );
        like( msg($e), qr/not probed on Odoo 17.*probed on Odoo 16, 18 and 19 only/, '... saying why' ) if $op eq 'discuss.channels';
    }
}

done_testing;
