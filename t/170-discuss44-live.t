use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# Live, on a disposable Odoo 16, 18 or 19 (docs/specs/discuss-44.md): a stamped open channel and a stamped group are made with
# members, joined, left, pinned and reverted, and what Odoo posts for each is read from the instance. One stamped internal user
# adds itself to the open channel and leaves both (a login with no more than the internal group). Removes every channel, the
# user and the partners it made at the end.
# Gated twice: an ops config with allow_writes = 1 (the administrator over its key), and ODOO_OOM_LIVE_DISCUSS=1.
# ODOO_OOM_STAMP names the stamp (default: a fresh one).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_DISCUSS=1 to run the live discuss tests' if ( $ENV{ODOO_OOM_LIVE_DISCUSS} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $ADMIN = Odoo::Ops::Context->new( config => $cfg );
my $odoo = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
        transport => $cfg->get('transport') // 'jsonrpc', retries => [0] )
    : Odoo::Client->new( %http, db => $cfg->get('db'), transport => $ADMIN->guard->{inner}, retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 260 ) }
sub spew ( $path, $text, $mode = 0600 ) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path }
sub rand_pw () { open my $r, '<', '/dev/urandom' or die; read $r, my $raw, 14; close $r; return 'Dc-' . unpack( 'H*', $raw ) }

my $reg = Odoo::Ops::Registry->new;
my $CH  = $series >= 17 ? 'discuss.channel'        : 'mail.channel';
my $MEM = $series >= 17 ? 'discuss.channel.member' : 'mail.channel.member';
ok( $odoo->uid, "signed in on Odoo $series" );

if ( !grep { $series == $_ } 16, 18, 19 ) {
    for my $op ( [ 'discuss.channel_create', name => 'x' ], [ 'discuss.members', channel => 1, add => 'x' ], [ 'discuss.pin', channel => 1, message => 1 ], [ 'discuss.leave', channel => 1 ] ) {
        my ( $name, %p ) = @$op;
        my $e = caught { $reg->class_for($name)->new( ctx => $ADMIN, params => \%p )->run };
        is( ref $e && $e->can('code') ? $e->code : '', 'series', "$name is refused by name on $series" );
    }
    diag "the discuss verbs are probed on 16, 18 and 19; $series is not probed";
    done_testing;
    exit;
}

my $stamp = $ENV{ODOO_OOM_STAMP} // 'd44-' . substr( time, -6 );
mkdir 'tmp' if !-d 'tmp';
my $work = tempdir( 'discuss44-XXXX', DIR => 'tmp', CLEANUP => 1 );
chmod 0700, $work;

# one internal user, no other group, and two partners with no login
my ($gu) = map { $_->{res_id} } @{ $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_user' ] ], ['res_id'] ) };
my $groups_field = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
my $login = lc("$stamp-u") . '@oom.example';
my $pw    = rand_pw();
my $uid   = $odoo->model('res.users')->create( { name => "OOM $stamp u", login => $login, email => $login, password => $pw, $groups_field => [ [ 6, 0, [$gu] ] ] } );
spew( "$work/u.pw", "$pw\n" );
spew( "$work/u.conf", join( "\n", ( map { defined $cfg->get($_) ? "$_ = " . $cfg->get($_) : () } qw(url db ssl_ca_file runs_dir name) ),
    'allow_writes = 1', "login = $login", 'credential = password', "password_file = $work/u.pw" ) . "\n" );
my $upartner = $odoo->model('res.users')->read_one( $uid, ['partner_id'] )->{partner_id}[0];
my ( $pa, $pb ) = map { $odoo->model('res.partner')->create( { name => "OOM $stamp $_" } ) } qw(a b);
my $me = $odoo->model('res.users')->read_one( $odoo->uid, ['partner_id'] )->{partner_id}[0];

sub ctx_of ($who) { $who eq 'admin' ? $ADMIN : Odoo::Ops::Context->new( config => Odoo::Ops::Config->load("$work/u.conf") ) }
sub run_as ( $who, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of($who), params => \%p )->run }
sub apply_as ( $who, $plan ) {
    my $dir = tempdir( 'run-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx_of($who), $plan, dir => $dir );
}
sub revert_as ( $who, $res ) { Odoo::Ops::Runner->revert_plan( ctx_of($who), $res->to_hash->{journal} ) }
sub failure ($r) { my $f = $r->to_hash->{failed_changes}[0]; $f ? $f->{message} =~ s/\s+/ /gr : '' }
sub members_of ($cid) { [ sort { $a <=> $b } map { $_->{partner_id}[0] } @{ $odoo->model($MEM)->search_read( [ [ 'channel_id', '=', $cid ] ], ['partner_id'] ) } ] }
sub bodies ( $cid, $after = 0 ) {
    [ map { $_->{body} =~ s/<[^>]*>//gr } @{ $odoo->model('mail.message')->search_read( [ [ 'model', '=', $CH ], [ 'res_id', '=', $cid ], [ 'id', '>', $after ] ], ['body'], order => 'id' ) } ]
}
sub newest ($cid) { my $r = $odoo->model('mail.message')->search_read( [ [ 'model', '=', $CH ], [ 'res_id', '=', $cid ] ], ['id'], order => 'id desc', limit => 1 ); @$r ? $r->[0]{id} : 0 }
sub sorted (@a) { [ sort { $a <=> $b } @a ] }

my @channels;
my $ok = eval {
    # --- discuss.channel_create: an open channel with one member ----------------------------------------------------
    my $name_a = "$stamp open";
    my $p = run_as( admin => 'discuss.channel_create', name => $name_a, members => $pa, description => "$stamp description" );
    is_deeply( $p->buckets, { create => 1 }, 'the plan is one create' );
    like( $p->changes->[0]{line}, qr/members Odoo adds: the creator \(partner $me\), OOM \Q$stamp\E a \($pa\); no message is posted/, 'the plan names the creator and the member' );
    my $r = apply_as( admin => $p );
    ok( $r->ok, 'the create applies' ) or diag failure($r);
    my ($cj) = grep { $_->{action} eq 'create' } @{ ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] };
    my $cid = $cj->{id};
    push @channels, $cid;
    is_deeply( members_of($cid), sorted( $me, $pa ), 'Odoo made a member row for the creator and the member' );
    is( scalar( grep { $_->{model} eq $MEM } @{ $cj->{created} // [] } ), 2, 'the journal names the two member rows' );
    is_deeply( bodies($cid), [], 'the create posted no message' );
    my $row = $odoo->model($CH)->read_one( $cid, [qw(name channel_type description)] );
    is_deeply( [ @$row{qw(channel_type description)} ], [ 'channel', "$stamp description" ], 'type and description are stored' );
    is_deeply( run_as( admin => 'discuss.channel_create', name => $name_a )->buckets, { exists => 1 }, 'the same again is skipped' );

    # --- discuss.members: add as the administrator, and the notice Odoo posts ----------------------------------------
    my $gpub = $odoo->model($CH)->read_one( $cid, ['group_public_id'] )->{group_public_id};
    my $n0 = newest($cid);
    $p = run_as( admin => 'discuss.members', channel => $cid, add => "$login,$pa" );
    is_deeply( $p->buckets, { add => 1, 'already-member' => 1 }, 'u is added, pa is a member already' );
    my $ra = apply_as( admin => $p );
    ok( $ra->ok, 'the add applies' ) or diag failure($ra);
    is_deeply( members_of($cid), sorted( $me, $pa, $upartner ), 'u is a member' );
    my $said = bodies( $cid, $n0 );
    if ( $series >= 19 ) { is_deeply( $said, [], 'Odoo 19 posted nothing for a join on a channel' ) }
    else { is_deeply( $said, ["invited " . ( $series >= 18 ? '@' : '' ) . "OOM $stamp u to the channel"], "Odoo $series posted the invitation" ) or diag explain $said }
    like( $ra->to_hash->{custom}[0]{returned}{says}, $series >= 19 ? qr/added partner $upartner to channel $cid; Odoo posted no message/ : qr/added partner $upartner to channel $cid; Odoo posted message \d+/, 'the journal says what Odoo posted' );
    my $rev = revert_as( admin => $ra );
    is_deeply( $rev->buckets, { 'undo-add' => 1 }, 'the revert is a remove' );
    ok( apply_as( admin => $rev )->ok, '... and applies' );
    is_deeply( members_of($cid), sorted( $me, $pa ), 'u is out again' );
    # a partner with no login: Odoo refuses a member outside the channel's group, in its words, where the channel has one
    my $rb = apply_as( admin => run_as( admin => 'discuss.members', channel => $cid, add => $pb ) );
    if ( $series == 16 && $gpub ) {
        ok( !$rb->ok, 'Odoo 16 refuses a partner outside the channel\'s group' );
        like( failure($rb), qr/only accepts members of group ".+?"\. Forbidden for: OOM \Q$stamp\E b/, '... in its words' ) or diag failure($rb);
    }
    else {
        ok( $rb->ok, $series == 16 ? 'a channel with no group takes a partner with no login' : "Odoo $series checks no group in add_members: a partner with no login joins" ) or diag failure($rb);
        ok( apply_as( admin => revert_as( admin => $rb ) )->ok, '... and the revert takes it out' );
    }
    is_deeply( members_of($cid), sorted( $me, $pa ), 'pb is not a member' );

    # --- remove and the revert (u is added again first) ----------------------------------------------------------
    ok( apply_as( admin => run_as( admin => 'discuss.members', channel => $cid, add => $login ) )->ok, 'u is added again' );
    $p = run_as( admin => 'discuss.members', channel => $cid, remove => $login );
    is_deeply( $p->buckets, { remove => 1 }, 'a remove is planned' );
    my $n1 = newest($cid);
    my $rr = apply_as( admin => $p );
    ok( $rr->ok, 'the administrator takes the member row' ) or diag failure($rr);
    is_deeply( members_of($cid), sorted( $me, $pa ), 'u is out' );
    is_deeply( bodies( $cid, $n1 ), [], 'a remove posts nothing' );
    ok( apply_as( admin => revert_as( admin => $rr ) )->ok, 'the revert adds u again' );
    is_deeply( members_of($cid), sorted( $me, $pa, $upartner ), 'u is back' );

    # --- a login with only the internal group leaves the open channel and joins it again ----------------------------
    my $n3 = newest($cid);
    $p = run_as( u => 'discuss.leave', channel => $cid );
    is_deeply( $p->buckets, { leave => 1 }, 'u plans to leave' );
    my $rl0 = apply_as( u => $p );
    ok( $rl0->ok, 'u leaves the open channel' ) or diag failure($rl0);
    is_deeply( members_of($cid), sorted( $me, $pa ), 'the member row is gone' );
    my $lb = bodies( $cid, $n3 );
    if ( $series >= 19 ) { is_deeply( $lb, [], 'Odoo 19 posted nothing for a leave on a channel' ) }
    else { is_deeply( $lb, ["left the channel"], "Odoo $series posted 'left the channel'" ) or diag explain $lb }
    my $lrev = revert_as( u => $rl0 );
    is_deeply( $lrev->buckets, { irreversible => 1 }, 'a leave has no revert' );
    is_deeply( run_as( u => 'discuss.leave', channel => $cid )->buckets, { 'not-a-member' => 1 }, 'leaving again is skipped' );
    my $n2 = newest($cid);
    $p = run_as( u => 'discuss.members', channel => $cid, add => $login );
    is_deeply( $p->buckets, { add => 1 }, 'u plans to add itself' );
    my $rj = apply_as( u => $p );
    ok( $rj->ok, 'u adds itself to an open channel' ) or diag failure($rj);
    is_deeply( members_of($cid), sorted( $me, $pa, $upartner ), 'u is a member' );
    my $jb = bodies( $cid, $n2 );
    if ( $series >= 19 ) { is_deeply( $jb, [], 'Odoo 19 posted nothing for u joining a channel' ) }
    else { is_deeply( $jb, ["joined the channel"], "Odoo $series posted 'joined the channel'" ) or diag explain $jb }

    # --- pin ------------------------------------------------------------------------------------------------------------------
    my $post = apply_as( admin => run_as( admin => 'discuss.post', channel => $cid, body => "$stamp pin me" ) );
    my $mid = $post->to_hash->{custom}[0]{returned}{message_id};
    ok( $mid, "a message $mid to pin is posted" );
    if ( $series == 16 ) {
        my $e = caught { run_as( admin => 'discuss.pin', channel => $cid, message => $mid ) };
        is( $e && $e->can('code') ? $e->code : '', 'series', 'Odoo 16 refuses a pin by name' );
        my $e2 = caught { $odoo->execute_kw( $CH, 'set_message_pin', [ [$cid] ], { message_id => $mid, pinned => 1 } ) };
        like( msg($e2), qr/set_message_pin|has no attribute|Invalid method|not.*exist/i, 'Odoo 16 has no set_message_pin' );
    }
    else {
        $p = run_as( admin => 'discuss.pin', channel => $cid, message => $mid );
        is_deeply( $p->buckets, { pin => 1 }, 'a pin is planned' );
        my $n4 = newest($cid);
        my $rp = apply_as( admin => $p );
        ok( $rp->ok, 'the pin applies' ) or diag failure($rp);
        ok( $odoo->model('mail.message')->read_one( $mid, ['pinned_at'] )->{pinned_at}, 'pinned_at is set' );
        my $pb4 = bodies( $cid, $n4 );
        is( scalar @$pb4, 1, 'Odoo posted one notification' );
        like( $pb4->[0], qr/pinned a message to this channel/, '... saying so' ) or diag explain $pb4;
        is_deeply( run_as( admin => 'discuss.pin', channel => $cid, message => $mid )->buckets, { 'already-pinned' => 1 }, 'a second pin is skipped' );
        my $n5 = newest($cid);
        my $ru = apply_as( admin => revert_as( admin => $rp ) );
        ok( $ru->ok, 'the revert unpins' ) or diag failure($ru);
        ok( !$odoo->model('mail.message')->read_one( $mid, ['pinned_at'] )->{pinned_at}, 'pinned_at is clear' );
        is_deeply( bodies( $cid, $n5 ), [], 'an unpin posts nothing' );
    }

    # --- a group: members by login and partner, join and leave post on every series ----------------------------
    my $name_b = "$stamp group";
    $p = run_as( admin => 'discuss.channel_create', name => $name_b, type => 'group', members => "$login,$pb" );
    my $rg = apply_as( admin => $p );
    ok( $rg->ok, 'a group is made with a login and a partner' ) or diag failure($rg);
    my ($gj) = grep { $_->{action} eq 'create' } @{ ( Odoo::Ops::Journal->read( $rg->to_hash->{journal} ) )[1] };
    my $gid = $gj->{id};
    push @channels, $gid;
    is_deeply( members_of($gid), sorted( $me, $upartner, $pb ), 'the group has the creator, u and pb' );
    is( $odoo->model($CH)->read_one( $gid, ['channel_type'] )->{channel_type}, 'group', 'its type is group' );
    my $n6 = newest($gid);
    my $rl = apply_as( u => run_as( u => 'discuss.leave', channel => $gid ) );
    ok( $rl->ok, 'u leaves the group' ) or diag failure($rl);
    is_deeply( bodies( $gid, $n6 ), ["left the channel"], 'Odoo posted \'left the channel\' on the group, on every series' );
    like( $rl->to_hash->{custom}[0]{returned}{says}, qr/left channel $gid/, 'the journal says what happened' );
    my $n7 = newest($gid);
    my $rj2 = apply_as( admin => run_as( admin => 'discuss.members', channel => $gid, add => $login ) );
    ok( $rj2->ok, 'the administrator adds u back to the group' ) or diag failure($rj2);
    is_deeply( bodies( $gid, $n7 ), ["invited " . ( $series >= 18 ? '@' : '' ) . "OOM $stamp u to the channel"], "Odoo posted the invitation on the group, on every series" ) or diag explain bodies( $gid, $n7 );

    # --- the revert of a create ---------------------------------------------------------------------------------------
    my $ru2 = apply_as( admin => revert_as( admin => $rg ) );
    ok( $ru2->ok, 'the revert of the group create unlinks the channel' ) or diag failure($ru2);
    is_deeply( $odoo->model($CH)->search( [ [ 'id', '=', $gid ] ] ), [], 'the group is gone' );
    pop @channels;
    1;
};
my $err = $@;
ok( $ok, 'the run went through' ) or diag msg($err);

# --- clean up --------------------------------------------------------------------------------------------------------
eval { my @ids = map { $_->{id} } @{ $odoo->model($CH)->search_read( [ [ 'name', 'like', $stamp ] ], ['id'], context => { active_test => JSON::PP::false } ) }; $odoo->model($CH)->unlink( \@ids ) if @ids };
eval { $odoo->model('res.users')->unlink( [$uid] ) };
eval { $odoo->model('res.partner')->unlink( [ $upartner, $pa, $pb ] ) };
is_deeply( $odoo->model($CH)->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } ), [], 'the stamped channels are removed' );
is_deeply( $odoo->model('res.users')->search( [ [ 'login', 'like', lc($stamp) ] ] ), [], 'the stamped user is removed' );
is_deeply( $odoo->model('res.partner')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } ), [], 'and the stamped partners' );

done_testing;
