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
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# docs/specs/discuss-44.md: the behaviour files of the channel models (C-1), the four verbs discuss.channel_create,
# discuss.members, discuss.pin and discuss.leave on 16, 18 and 19 (C-2), and id_ref on a call (C-3), on the discuss
# fixture (t/lib/Odoo/Test/DiscussFixture.pm), which does what the 16.0, 18.0 and 19.0 sources do.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
mkdir "$tmp/runs";
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; $m }
sub ctx_for ( $fake, $login, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => $login, runs_dir => "$tmp/runs", audit_log => "$tmp/audit.jsonl", %conf ),
        credential => $fake->credential($login), transport => $fake, retries => [0] );
}
sub run_op ( $fake, $login, $op, %params ) { $reg->class_for($op)->new( ctx => ctx_for( $fake, $login ), params => \%params )->run }
sub apply ( $fake, $login, $plan ) {
    Odoo::Ops::Runner->apply( ctx_for( $fake, $login, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) );
}
sub revert ( $fake, $login, $res ) { Odoo::Ops::Runner->revert_plan( ctx_for( $fake, $login, allow_writes => 1, approval => 'none' ), $res->to_hash->{journal} ) }
sub jl ($res) { my ( undef, $l ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); $l }
sub says ($res) { join ' | ', grep {defined} map { $_->{returned}{says} } grep { ref $_->{returned} eq 'HASH' } @{ jl($res) } }
sub msgs ( $fake, $cid ) { [ map { $_->{body} } $fake->_messages($cid) ] }
sub mem ( $fake, $cid ) { [ sort { $a <=> $b } map { $_->{partner_id} } grep { $_->{channel_id} == $cid } values %{ $fake->{data}{ $fake->{MEM} } } ] }
sub nmsg ( $fake, $cid ) { scalar( () = $fake->_messages($cid) ) }
sub chan ( $fake, $name ) { ( grep { $_->{name} eq $name } values %{ $fake->{data}{ $fake->{CH} } } )[0] }

for my $series ( 16, 18, 19 ) {
    subtest "Odoo $series" => sub {
        my $fake = Odoo::Test::DiscussFixture->new( series => $series );
        my $CH   = $fake->{CH};
        my $ctx  = ctx_for( $fake, 'ann' );
        ok( $ctx->profile('discuss')->validate( $ctx->client )->{ok}, 'the profile validates, with the new fields' );

        # ---- C-1: the behaviour file ----
        my $b = $ctx->behaviour($CH);
        ok( $b->known, "$CH has a behaviour file" );
        is( $b->series, $series, '... of this series' );
        ok( $b->action($_), "... listing $_" ) for qw(add_members action_unfollow channel_pin channel_rename action_archive);
        is( !!$b->action('set_message_pin'), $series >= 17 ? 1 : '', $series >= 17 ? '... and set_message_pin' : '... and no set_message_pin (16 has no pinned messages)' );
        is_deeply( [ map { $_->{model} } $b->creates( $b->action('add_members') ) ], [ $fake->{MEM}, 'mail.message' ], '... add_members: the member rows and the notice' );
        is_deeply( [ map { $_->{model} } $b->creates( $b->action('action_unfollow') ) ], ['mail.message'], '... action_unfollow: the notice' );
        is_deeply( [ map { $_->{model} } $b->side_creates ], [ $fake->{MEM} ], '... a create makes member rows' );
        my $pl = run_op( $fake, 'ann', 'core.action', model => $CH, record => 1, method => 'action_unfollow' );
        is( ( grep { $_->{action} eq 'call' || $_->{action} eq 'custom' } @{ $pl->changes } ) ? 1 : 0, 1, 'core.action plans the method now' );
        like( ( grep { defined } map { $_->{line} } @{ $pl->changes } )[0] // '', qr/creates: mail\.message/, '... naming the notice it makes' );

        # ---- discuss.channel_create ----
        my $e = caught { run_op( $fake, 'ann', 'discuss.channel_create', name => 'x', type => 'chat' ) };
        like( msg($e), qr/type 'chat' is not channel or group/, 'a chat is refused by name' );
        $e = caught { run_op( $fake, 'ann', 'discuss.channel_create', name => '  ' ) };
        like( msg($e), qr/give a name/, 'a blank name is a usage error' );
        my $bad = run_op( $fake, 'ann', 'discuss.channel_create', name => 'Proj', members => 'nobody' );
        is_deeply( $bad->buckets, { 'unknown-member' => 1 }, 'a login that is no user is held' );
        like( $bad->changes->[0]{reason}, qr/no user with login nobody/, '... by name' );
        $bad = run_op( $fake, 'ann', 'discuss.channel_create', name => 'Proj', members => '999' );
        like( $bad->changes->[0]{reason}, qr/no partner 999/, 'a partner id that is none is held' );
        my $p = run_op( $fake, 'ann', 'discuss.channel_create', name => 'Proj', type => 'group', members => 'bob,103,bob,ann', description => 'Launch' );
        is_deeply( $p->buckets, { create => 1 }, 'a new channel is one create' );
        my $line = $p->changes->[0]{line};
        like( $line, qr/make the group 'Proj' \(Launch\); members Odoo adds: the creator \(partner 101\), bob, Cy \(103\); no message is posted/, 'the plan names the members, the creator first, once each' );
        is_deeply( $p->changes->[0]{vals}{channel_partner_ids}, [ [ 4, 101, 0 ], [ 4, 102, 0 ], [ 4, 103, 0 ] ], 'members go as link commands, the creator among them (Odoo faults on command 6)' );
        like( $p->effects->{$CH}[0]{effect}, qr/creating user becomes a member/, 'the behaviour file annotates the create' );
        my $r = apply( $fake, 'ann', $p );
        ok( $r->ok, 'the create applies' ) or diag explain $r->to_hash->{failed_changes};
        my $new = chan( $fake, 'Proj' );
        is( $new->{channel_type}, 'group', 'a group was made' );
        is_deeply( mem( $fake, $new->{id} ), [ 101, 102, 103 ], 'Odoo made a member row for the creator and each member' );
        is( nmsg( $fake, $new->{id} ), 0, 'the create posted no message' );
        my ($made) = grep { ref $_->{created} eq 'ARRAY' } @{ jl($r) };
        is( scalar( grep { $_->{model} eq $fake->{MEM} } @{ $made->{created} // [] } ), 3, 'the journal names the three member rows Odoo made' );
        is_deeply( run_op( $fake, 'ann', 'discuss.channel_create', name => 'Proj', type => 'group' )->buckets, { exists => 1 }, 'the same channel again is skipped' );
        is_deeply( run_op( $fake, 'ann', 'discuss.channel_create', name => 'Proj' )->buckets, { create => 1 }, '... a channel of the same name and another type is new' );
        my $undo = revert( $fake, 'ann', $r );
        is_deeply( $undo->buckets, { 'undo-create' => 1 }, 'the revert unlinks the channel' );
        ok( apply( $fake, 'ann', $undo )->ok, '... and applies' );
        ok( !chan( $fake, 'Proj' ), 'the channel is gone' );

        # ---- discuss.members ----
        $e = caught { run_op( $fake, 'ann', 'discuss.members', channel => 1 ) };
        like( msg($e), qr/give add or remove/, 'neither add nor remove is a usage error' );
        $e = caught { run_op( $fake, 'ann', 'discuss.members', channel => 1, add => 'cy', remove => '103' ) };
        like( msg($e), qr/is in both add and remove/, 'one person in both is a usage error' );
        is_deeply( run_op( $fake, 'ann', 'discuss.members', channel => 99, add => 'cy' )->buckets, { 'unknown-channel' => 1 }, 'an unknown channel is held' );
        like( run_op( $fake, 'ann', 'discuss.members', channel => 1, add => 'zed' )->changes->[0]{reason}, qr/no user with login zed/, 'an unknown login is held by name' );
        $p = run_op( $fake, 'root', 'discuss.members', channel => 1, add => 'bob,cy', remove => 'root' );
        is_deeply( $p->buckets, { 'already-member' => 1, add => 1, 'not-a-member' => 1 }, 'bob is a member already, cy is added, root is no member' );
        like( ( grep { $_->{bucket} eq 'already-member' } @{ $p->changes } )[0]{reason}, qr/bob is a member of channel 1 \(general, channel\) already/, 'the plan says who is already a member' );
        my $join_line = ( grep { $_->{bucket} eq 'add' } @{ $p->changes } )[0]{line};
        like( $join_line, $series >= 19 ? qr/Odoo posts no message on a channel of this type/ : qr/Odoo posts a message on the channel saying so/, 'the line says whether a message is posted' );
        $r = apply( $fake, 'root', $p );
        ok( $r->ok, 'the add applies' ) or diag explain $r->to_hash->{failed_changes};
        is_deeply( mem( $fake, 1 ), [ 101, 102, 103 ], 'cy is a member' );
        my $before_n = 3;
        my @posted = @{ msgs( $fake, 1 ) }[ $before_n .. $#{ msgs( $fake, 1 ) } ];
        if ( $series >= 19 ) { is( scalar @posted, 0, 'Odoo 19 posted nothing for a join on a channel' ) }
        else { is_deeply( \@posted, ['<div class="o_mail_notification">invited Cy to the channel</div>'], "Odoo $series posted 'invited Cy to the channel'" ) }
        like( says($r), $series >= 19 ? qr/added partner 103 to channel 1; Odoo posted no message/ : qr/added partner 103 to channel 1; Odoo posted message \d+/, 'the journal says what was posted' );
        $undo = revert( $fake, 'root', $r );
        is_deeply( $undo->buckets, { 'undo-add' => 1 }, 'the revert of an add is a remove' );
        ok( apply( $fake, 'root', $undo )->ok, '... and applies' );
        is_deeply( mem( $fake, 1 ), [ 101, 102 ], 'cy is out again' );
        # self join: "joined the channel"
        my $selfjoin = apply( $fake, 'cy', run_op( $fake, 'cy', 'discuss.members', channel => 1, add => 'cy' ) );
        ok( $selfjoin->ok, 'a login adds itself to a channel' ) or diag explain $selfjoin->to_hash->{failed_changes};
        $series >= 19 ? 1 : like( ( $fake->_messages(1) )[-1]{body}, qr/joined the channel/, "the self join reads 'joined the channel'" );
        $series >= 19 ? pass('(19: no notice on a channel)') : 1;
        # a group chat: 19 posts there too
        $fake->{caller_uid} = 11;
        my $gid = $fake->_create_channel( { name => 'grp', channel_type => 'group', channel_partner_ids => [ [ 4, 101, 0 ] ] } );
        my $gm = apply( $fake, 'ann', run_op( $fake, 'ann', 'discuss.members', channel => $gid, add => 'bob' ) );
        ok( $gm->ok, 'bob is added to a group' );
        is( scalar @{ msgs( $fake, $gid ) }, 1, 'a group gets the notice on every series' );
        # remove: another member's row needs an administrator
        $p = run_op( $fake, 'ann', 'discuss.members', channel => $gid, remove => 'bob' );
        is_deeply( $p->buckets, { remove => 1 }, 'a remove is planned for a member' );
        my $rr = apply( $fake, 'ann', $p );
        ok( !$rr->ok, "Odoo refuses ann taking bob's row" );
        like( msg( join ' ', map { $_->{message} // '' } @{ $rr->to_hash->{failed_changes} } ), qr/not allowed to modify|AccessError|Channel Member/i, '... in its words' );
        is_deeply( mem( $fake, $gid ), [ 101, 102 ], 'bob is still a member' );
        $rr = apply( $fake, 'root', run_op( $fake, 'root', 'discuss.members', channel => $gid, remove => 'bob' ) );
        ok( $rr->ok, 'an administrator takes the row' ) or diag explain $rr->to_hash->{failed_changes};
        is_deeply( mem( $fake, $gid ), [101], 'bob is out' );
        is( scalar @{ msgs( $fake, $gid ) }, 1, 'a remove posts no message' );
        $undo = revert( $fake, 'root', $rr );
        is_deeply( $undo->buckets, { 'undo-remove' => 1 }, 'the revert of a remove is an add' );
        ok( apply( $fake, 'root', $undo )->ok, '... and applies' );
        is_deeply( mem( $fake, $gid ), [ 101, 102 ], 'bob is back' );
        is_deeply( run_op( $fake, 'ann', 'discuss.members', channel => $gid, remove => 'cy' )->buckets, { 'not-a-member' => 1 }, 'removing a non-member is skipped' );

        # ---- discuss.pin ----
        if ( $series == 16 ) {
            $e = caught { run_op( $fake, 'ann', 'discuss.pin', channel => 1, message => 1 ) };
            is( ref $e && $e->can('code') ? $e->code : '', 'series', 'Odoo 16 refuses a pin by name' );
            like( msg($e), qr/no pinned messages/, '... saying why' );
        }
        else {
            is_deeply( run_op( $fake, 'ann', 'discuss.pin', channel => 99, message => 1 )->buckets, { 'unknown-channel' => 1 }, 'an unknown channel is held' );
            is_deeply( run_op( $fake, 'ann', 'discuss.pin', channel => 1, message => 99 )->buckets, { 'unknown-message' => 1 }, 'an unknown message is held' );
            is_deeply( run_op( $fake, 'ann', 'discuss.pin', channel => 2, message => 1 )->buckets, { 'message-elsewhere' => 1 }, 'a message of another channel is held' );
            is_deeply( run_op( $fake, 'ann', 'discuss.pin', channel => 1, message => 1, pinned => 0 )->buckets, { 'already-unpinned' => 1 }, 'unpinning an unpinned message is skipped' );
            $p = run_op( $fake, 'ann', 'discuss.pin', channel => 1, message => 1 );
            is_deeply( $p->buckets, { pin => 1 }, 'a pin is planned' );
            like( $p->changes->[0]{line}, qr/Odoo posts a notification on the channel naming the person who pinned/, '... saying what Odoo posts' );
            my $n0 = nmsg( $fake, 1 );
            $r = apply( $fake, 'ann', $p );
            ok( $r->ok, 'the pin applies' ) or diag explain $r->to_hash->{failed_changes};
            ok( $fake->record( 'mail.message', 1 )->{pinned_at}, 'pinned_at is set' );
            is( nmsg( $fake, 1 ), $n0 + 1, 'Odoo posted the notification' );
            like( says($r), qr/pinned message 1 on channel 1; Odoo posted message \d+/, 'the journal names it' );
            is_deeply( run_op( $fake, 'ann', 'discuss.pin', channel => 1, message => 1 )->buckets, { 'already-pinned' => 1 }, 'a second pin is skipped' );
            $undo = revert( $fake, 'ann', $r );
            is_deeply( $undo->buckets, { 'undo-pin' => 1 }, 'the revert is an unpin' );
            ok( apply( $fake, 'ann', $undo )->ok, '... and applies' );
            ok( !$fake->record( 'mail.message', 1 )->{pinned_at}, 'pinned_at is clear' );
            is( nmsg( $fake, 1 ), $n0 + 1, 'an unpin posts nothing' );
        }

        # ---- discuss.leave ----
        is_deeply( run_op( $fake, 'ann', 'discuss.leave', channel => 99 )->buckets, { 'unknown-channel' => 1 }, 'an unknown channel is held' );
        is_deeply( run_op( $fake, 'root', 'discuss.leave', channel => 1 )->buckets, { 'not-a-member' => 1 }, 'a non-member is skipped' );
        $p = run_op( $fake, 'ann', 'discuss.leave', channel => 1 );
        is_deeply( $p->buckets, { leave => 1 }, 'a member leaves' );
        like( $p->changes->[0]{line}, $series >= 19 ? qr/posts no message when a member leaves a channel of this type/ : qr/posts 'left the channel'/, 'the line names the notice' );
        my $n1 = nmsg( $fake, 1 );
        $r = apply( $fake, 'ann', $p );
        ok( $r->ok, 'the leave applies' ) or diag explain $r->to_hash->{failed_changes};
        ok( !$fake->member( 1, 101 ), 'the member row is gone' );
        is( nmsg( $fake, 1 ) - $n1, $series >= 19 ? 0 : 1, $series >= 19 ? 'Odoo 19 posted nothing for a leave on a channel' : "Odoo $series posted 'left the channel'" );
        $undo = revert( $fake, 'ann', $r );
        is_deeply( $undo->buckets, { irreversible => 1 }, 'a leave has no revert' );
        like( $undo->changes->[0]{reason}, qr/leaving has no inverse for the member; plan discuss\.members with add/, '... and the revert says how to bring the person back' );
        like( $p->changes->[0]{reason}, qr/there is no revert/, 'the plan says so' );
        $fake->{caller_uid} = 11;
        my $g2 = $fake->_create_channel( { name => 'grp2', channel_type => 'group', channel_partner_ids => [ [ 4, 101, 0 ], [ 4, 102, 0 ] ] } );
        $r = apply( $fake, 'bob', run_op( $fake, 'bob', 'discuss.leave', channel => $g2 ) );
        ok( $r->ok, 'bob leaves a group' );
        is( scalar @{ msgs( $fake, $g2 ) }, 1, 'a group gets the notice on every series' );
        like( says($r), qr/left channel $g2; Odoo posted message \d+/, 'the journal names it' );
    };
}

# ---- 17 is refused by name ----
{
    my $fake = Odoo::Test::DiscussFixture->new( series => 17 );
    for my $op ( [ 'discuss.channel_create', name => 'x' ], [ 'discuss.members', channel => 1, add => 'bob' ], [ 'discuss.pin', channel => 1, message => 1 ], [ 'discuss.leave', channel => 1 ] ) {
        my ( $name, %p ) = @$op;
        my $e = caught { run_op( $fake, 'ann', $name, %p ) };
        is( ref $e && $e->can('code') ? $e->code : '', 'series', "$name is refused by name on 17" );
    }
    my $b = Odoo::Ops::Behaviour->load( model => 'discuss.channel', series => 17 );
    ok( $b->known && $b->action('set_message_pin'), 'the 17 behaviour file exists, from source' );
}

# ---- C-3: id_ref on a call ----
{
    my $fake = Odoo::Test::DiscussFixture->new( series => 18 );
    my $CH = 'discuss.channel';
    my $plan = Odoo::Ops::Plan->new( op => 'hand', instance => ctx_for( $fake, 'ann' )->instance );
    $plan->add( bucket => 'make', action => 'create', model => $CH, ref => 'chan', key => 'chan', vals => { name => 'Chained', channel_type => 'group' }, readback => ['name'] );
    $plan->add( bucket => 'members', action => 'call', model => $CH, id_ref => 'chan', method => 'add_members', kwargs => { partner_ids => [ 102, 103 ] }, key => 'members' );
    ok( !defined $plan->changes->[1]{id}, 'the call names the record by id_ref, with no id' );
    my $e = caught { Odoo::Ops::Plan->new( op => 'hand', instance => {} )->add( bucket => 'm', action => 'call', model => $CH, id_ref => 'nothing', method => 'add_members' ) };
    like( msg($e), qr/id_ref 'nothing' is not created by an earlier change/, 'an id_ref no earlier change makes is refused for a call too' );
    $plan->set_scope( { $CH => [ 'create', 'add_members', 'read' ], 'discuss.channel.member' => ['search_read'], 'res.partner' => ['read'] } );
    $plan->finalize;
    my $res = apply( $fake, 'ann', $plan );
    ok( $res->ok, 'the plan applies' ) or diag explain $res->to_hash->{failed_changes};
    my $id = ( grep { $_->{name} eq 'Chained' } values %{ $fake->{data}{$CH} } )[0]{id};
    ok( $id, 'the channel was made' );
    is_deeply( mem( $fake, $id ), [ 101, 102, 103 ], 'the call added the members to the channel made one change earlier' );
    my ($call) = grep { $_->{action} eq 'call' } @{ jl($res) };
    is( $call->{id}, $id, 'the journal entry of the call carries the id it resolved' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'ann', allow_writes => 1, approval => 'none' ), $res->to_hash->{journal} );
    ok( ( grep { $_->{bucket} eq 'irreversible' } @{ $undo->changes } ), 'the revert holds the call (no inverse) and unlinks the create' );
}

done_testing;
