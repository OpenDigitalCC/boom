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
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# docs/specs/chatter-45.md on the discuss fixture (t/lib/Odoo/Test/DiscussFixture.pm), which does what the 16.0, 18.0 and
# 19.0 sources do: discuss.delete on a note on a record's chatter (C-2), the message_post revert (C-3), and the series
# differences C-1 records (16 empties a logged note only; 17 to 19 any comment; the author or an administrator on all).

$ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops';
my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ( $fake, $login, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => $login, runs_dir => "$tmp/runs", audit_log => "$tmp/audit.jsonl", %conf ),
        credential => $fake->credential($login), transport => $fake, retries => [0] );
}
sub run_op ( $fake, $login, $op, %params ) { $reg->class_for($op)->new( ctx => ctx_for( $fake, $login ), params => \%params )->run }
sub apply ( $fake, $login, $plan ) {
    Odoo::Ops::Runner->apply( ctx_for( $fake, $login, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) );
}
sub revert ( $fake, $login, $res ) { Odoo::Ops::Runner->revert_plan( ctx_for( $fake, $login ), $res->to_hash->{journal} ) }
sub jl ($res) { my ( undef, $l ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); $l }
sub row ( $fake, $id ) { $fake->{data}{'mail.message'}{$id} }
sub gone ($body) { !length( $body // '' ) || $body =~ m{\A<span class="o-mail-Message-edited"></span>\z} }
sub post ( $fake, $login, %p ) {
    my $res = apply( $fake, $login, run_op( $fake, $login, 'test.postnote', model => 'res.partner', id => 103, %p ) );
    die "post failed: " . join( '; ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } ) if !$res->ok;
    my ($mid) = map { ref $_->{returned} eq 'ARRAY' ? $_->{returned}[0] : $_->{returned} } grep { $_->{action} eq 'call' } @{ jl($res) };
    return ( $res, $mid );
}

for my $series ( 16, 18, 19 ) {
    subtest "Odoo $series" => sub {
        my $fake = Odoo::Test::DiscussFixture->new( series => $series );
        ok( ctx_for( $fake, 'ann' )->profile('discuss')->validate( ctx_for( $fake, 'ann' )->client )->{ok}, 'the profile validates, with the subtype, tracking and record fields' );

        # ---- C-2: the author empties a note on a record ----
        my ( $pres, $note ) = post( $fake, 'ann', body => '<p>scorecard</p>' );
        like( $note, qr/\A\d+\z/, 'the journal of the call holds the id of the message' );
        my $pl = run_op( $fake, 'ann', 'discuss.delete', message => $note );
        is_deeply( $pl->buckets, { delete => 1 }, 'the author plans the delete' );
        my $line = $pl->changes->[0]{line};
        like( $line, qr/empty message $note on res\.partner 103 \(Cy\), written by Ann, type comment, subtype Note, dated 2026-10-17 11:00:00/, 'the plan names the record, author, subtype and date' );
        like( $line, qr/the record's history shows it removed; it has no revert/, '... and says what it does and that it has no revert' );
        my $res = apply( $fake, 'ann', $pl );
        ok( $res->ok, 'the delete applies' ) or diag explain $res->to_hash->{failed_changes};
        ok( gone( row( $fake, $note )->{body} ), 'the body reads empty on read-back' );
        ok( row( $fake, $note ), '... and the message record stays' );
        like( ( map { $_->{returned}{says} } grep { ref $_->{returned} eq 'HASH' } @{ jl($res) } )[0], qr/message $note on res\.partner 103: body and attachments removed/, 'the journal says it on the record' );
        is_deeply( run_op( $fake, 'ann', 'discuss.delete', message => $note )->buckets, { 'already-empty' => 1 }, 'a second plan finds it empty' );
        my $rv = revert( $fake, 'ann', $res );
        is_deeply( $rv->buckets, { irreversible => 1 }, 'the revert of the delete holds, as a channel one does' );

        # ---- C-3: the revert of message_post ----
        ( $pres, $note ) = post( $fake, 'ann', body => '<p>second</p>' );
        $rv = revert( $fake, 'ann', $pres );
        is_deeply( $rv->buckets, { 'undo-post' => 1 }, 'a message_post call reverts' );
        my $ch = $rv->changes->[0];
        is( $ch->{handler}, 'discuss.delete', '... by discuss.delete' );
        is( $ch->{id}, $note, '... of the message it made' );
        like( $ch->{reason}, qr/undo message_post on res\.partner 103: message $note is emptied/, '... and the reason says so' );
        my $ap = Odoo::Ops::Runner->apply( ctx_for( $fake, 'ann', allow_writes => 1, approval => 'none' ), $rv, dir => tempdir( DIR => $tmp ) );
        ok( $ap->ok, 'the revert applies' ) or diag explain $ap->to_hash->{failed_changes};
        ok( gone( row( $fake, $note )->{body} ), '... and the body reads empty' );

        # a run from before 0.45 recorded no id
        ( $pres, $note ) = post( $fake, 'ann' );
        my $jpath = $pres->to_hash->{journal};
        open my $in, '<', $jpath or die;
        my @lines = <$in>;
        close $in;
        s/,?"returned":(?:\d+|\[\d+\])// for @lines;
        open my $out, '>', $jpath or die;
        print {$out} @lines;
        close $out;
        $rv = eval { revert( $fake, 'ann', $pres ) };
        if ($rv) {
            is_deeply( $rv->buckets, { irreversible => 1 }, 'a journal with no message id holds' );
            like( $rv->changes->[0]{reason}, qr/did not record the id of the message it made/, '... saying the id was not recorded' );
        }
        else { fail('the stripped journal reads'); diag "$@" }

        # ---- not the author ----
        ( $pres, $note ) = post( $fake, 'ann' );
        $pl = run_op( $fake, 'bob', 'discuss.delete', message => $note );
        is_deeply( $pl->buckets, { 'not-author' => 1 }, 'another login is held not-author' );
        like( $pl->changes->[0]{reason}, qr/message $note on res\.partner 103 \(Cy\) was written by Ann and this login is not an administrator/, '... naming the author' );
        is_deeply( run_op( $fake, 'root', 'discuss.delete', message => $note )->buckets, { delete => 1 }, 'an administrator may' );
        is_deeply( revert( $fake, 'root', $pres )->buckets, { 'undo-post' => 1 }, '... and may revert' );

        # ---- a comment that is not a note ----
        ( $pres, $note ) = post( $fake, 'ann', note => 0 );
        $pl = run_op( $fake, 'ann', 'discuss.delete', message => $note );
        if ( $series == 16 ) {
            is_deeply( $pl->buckets, { series => 1 }, '16 holds a comment that is not a note' );
            like( $pl->changes->[0]{reason}, qr/Odoo 16 refuses: Only logged notes can have their content updated on model 'res\.partner'.*'Discussions' message/, '... in Odoo\'s words' );
            is_deeply( revert( $fake, 'ann', $pres )->buckets, { series => 1 }, '... and so does the revert' );
        }
        else {
            is_deeply( $pl->buckets, { delete => 1 }, "$series empties a comment as well as a note" );
            ok( apply( $fake, 'ann', $pl )->ok, '... and applies' );
            ok( gone( row( $fake, $note )->{body} ), '... to an empty body' );
        }

        # ---- a channel message still goes the old way ----
        $pl = run_op( $fake, 'bob', 'discuss.delete', message => 2 );
        is_deeply( $pl->buckets, { delete => 1 }, 'a channel message still plans as before' );
        like( $pl->changes->[0]{line}, qr/empty message 2 of channel 1 \(general\), written by Bob, type comment: /, '... with the channel line' );
    };
}

done_testing;
