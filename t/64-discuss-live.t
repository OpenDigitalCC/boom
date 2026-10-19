use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# Discuss live, on a disposable Odoo 16, 18 or 19 (docs/specs/discuss-1.md, discuss-2.md): three stamped internal users
# (ann and bob in a stamped channel, cy in none), the five operations run as each of them over
# their own web session (credential = password), and as the config's administrator over its key,
# where the web routes open a session from the login and the key (the local cluster's key is the
# password). A message is posted, replied to with a file and a mention, read as the other user,
# marked read, and deleted; what Odoo answers to a login that may not is checked in its words;
# what remains of a deleted message is read back. Removes the channel, the users, their partners,
# the files and the config copies at the end.
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_DISCUSS=1.
# ODOO_OOM_STAMP names the stamp (default: a fresh one).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_DISCUSS=1 to run the live discuss test' if ( $ENV{ODOO_OOM_LIVE_DISCUSS} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Discuss::Common;
use Odoo::Ops::Journal;
use Odoo::Ops::PlanPrint;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Transport::Session;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
# a password config has no key to give a client of its own: the checks ride the admin context's session
my $ADMIN = Odoo::Ops::Context->new( config => $cfg );
my $odoo = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
        transport => $cfg->get('transport') // 'jsonrpc', retries => [0] )
    : Odoo::Client->new( %http, db => $cfg->get('db'), transport => $ADMIN->guard->{inner}, retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub one ($r) { ref $r eq 'ARRAY' ? $r->[0] : $r }    # 19 answers the posted recordset as a list of ids
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text, $mode = 0600 ) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 260 ) }

my $reg = Odoo::Ops::Registry->new;
my $CH  = $series >= 17 ? 'discuss.channel'        : 'mail.channel';
my $MEM = $series >= 17 ? 'discuss.channel.member' : 'mail.channel.member';
my $private_seen = $series == 16 ? '_channel_seen' : '_mark_as_read';
my $seen_route = $series == 16 ? '/mail/channel/set_last_seen_message' : '/discuss/channel/mark_as_read';

ok( $odoo->uid, "signed in on Odoo $series" );

if ( !grep { $series == $_ } 16, 18, 19 ) {
    for my $op (qw(discuss.channels discuss.messages discuss.post discuss.seen discuss.delete)) {
        my %p = $op eq 'discuss.delete' ? ( message => 1 ) : $op eq 'discuss.channels' ? () : ( channel => 1, ( $op eq 'discuss.post' ? ( body => 'x' ) : () ) );
        my $e = caught { $reg->class_for($op)->new( ctx => Odoo::Ops::Context->new( config => $cfg ), params => \%p )->run };
        is( ref $e && $e->can('code') ? $e->code : '', 'series', "$op is refused by name on $series" );
    }
    diag "Discuss is probed on 16, 18 and 19; $series is not probed";
    done_testing;
    exit;
}

my $stamp = $ENV{ODOO_OOM_STAMP} // 'd2-1018-' . substr( time, -5 );
mkdir 'tmp' if !-d 'tmp';
my $work = tempdir( 'discuss-XXXX', DIR => 'tmp', CLEANUP => 1 );
chmod 0700, $work;
sub rand_pw () { open my $r, '<', '/dev/urandom' or die; read $r, my $raw, 14; close $r; return 'Dc-' . unpack( 'H*', $raw ) }

# --- three internal users, no other group; a channel with two of them as members ------------------------------------
my ($gu) = map { $_->{res_id} } @{ $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_user' ] ], ['res_id'] ) };
my $groups_field = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
my %u;
for my $k (qw(ann bob cy)) {
    my $login = lc("$stamp-$k") . '@oom.example';
    my $pw    = rand_pw();
    my $id    = $odoo->model('res.users')->create( { name => "OOM $stamp $k", login => $login, email => $login, password => $pw, $groups_field => [ [ 6, 0, [$gu] ] ] } );
    my $pf    = "$work/$k.pw";
    spew( $pf, "$pw\n" );
    my $cf = "$work/$k.conf";
    spew( $cf, join( "\n", ( map { defined $cfg->get($_) ? "$_ = " . $cfg->get($_) : () } qw(url db ssl_ca_file runs_dir name) ),
        'allow_writes = 1', "login = $login", 'credential = password', "password_file = $pf" ) . "\n" );
    $u{$k} = { login => $login, id => $id, conf => $cf, partner => $odoo->model('res.users')->read_one( $id, ['partner_id'] )->{partner_id}[0] };
}
my $cid = $odoo->model($CH)->create( { name => $stamp, channel_type => 'channel',
    channel_member_ids => [ map { [ 0, 0, { partner_id => $u{$_}{partner} } ] } qw(ann bob) ] } );
my $nid = one $odoo->execute_kw( $CH, 'message_post', [ [$cid] ], { body => "<p>$stamp notice</p>", message_type => 'notification' } );
ok( $cid && $nid, "the stamped channel $cid is made, with a system notification $nid" );

my %ctx_cache;
sub ctx_of ($who) {
    return $ADMIN if $who eq 'admin';
    return Odoo::Ops::Context->new( config => Odoo::Ops::Config->load( $u{$who}{conf} ) );
}
sub run_as ( $who, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of($who), params => \%p )->run }
sub apply_as ( $who, $plan ) {
    my $dir = tempdir( 'run-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx_of($who), $plan, dir => $dir );
}
sub change_of ($plan) { ( grep { $_->{action} eq 'route' } @{ $plan->changes } )[0] }
sub change ($plan) { ( grep { $_->{action} eq 'custom' } @{ $plan->changes } )[0] }
sub posted_id ($r) { $r->to_hash->{custom}[0]{returned}{message_id} }
sub failure ($r) { my $f = $r->to_hash->{failed_changes}[0]; $f ? $f->{message} =~ s/\s+/ /gr : '' }
sub msgrow ($id) { $odoo->model('mail.message')->read_one( $id, [qw(body attachment_ids res_id model parent_id author_id partner_ids message_type)] ) }

my @cleanup_atts;
my $ok = eval {
    # --- the channels each login belongs to ---------------------------------------------------------------------
    my $ch = run_as( ann => 'discuss.channels' );
    my ($mine) = grep { $_->{id} == $cid } @{ $ch->{rows} };
    ok( $mine, 'ann is a member of the stamped channel' );
    is_deeply( [ @$mine{qw(name type members)} ], [ $stamp, 'channel', 3 ], 'name, type and member count (the administrator who made it is a member)' ) or diag explain $mine;
    ok( !( grep { $_->{id} == $cid } @{ run_as( cy => 'discuss.channels' )->{rows} } ), 'cy is not a member' );

    # --- post as ann ---------------------------------------------------------------------------------------------
    my $plan = run_as( ann => 'discuss.post', channel => $cid, body => "Stock count is done\nsecond & line" );
    is_deeply( $plan->buckets, { post => 1 }, 'the plan is one post' );
    like( change($plan)->{line}, qr/\Q($stamp)\E/, 'the plan names the channel' );
    my $r1 = apply_as( ann => $plan );
    ok( $r1->ok, 'ann posts' ) or diag explain $r1->to_hash->{failed_changes};
    is( $r1->verified, 1, 'the message is read back' );
    my $m1 = posted_id($r1);
    my $row1 = msgrow($m1);
    is_deeply( [ @$row1{qw(res_id model message_type)} ], [ $cid, $CH, 'comment' ], 'a comment on the channel' );
    is( $row1->{body}, "<p>Stock count is done<br>second &amp; line</p>", 'the text, escaped, with its break' );
    is( $row1->{author_id}[0], $u{ann}{partner}, 'ann is the author: it is posted as the login' );
    like( join( "\n", Odoo::Ops::PlanPrint::journal_made_lines( $r1->to_hash->{journal} ) ),
        qr/made: mail\.message $m1 \(\Q$stamp\E, comment\)/, 'show says made: mail.message N' );

    # --- read as bob, reply with a file and a mention ----------------------------------------------------------
    my $bm = run_as( bob => 'discuss.messages', channel => $cid );
    my ($seen_m1) = grep { $_->{id} == $m1 } @{ $bm->{rows} };
    is( $seen_m1->{author}, "OOM $stamp ann", 'bob reads ann\'s message with its author' );
    is( $seen_m1->{body_text}, "Stock count is done\nsecond & line", 'as text' );
    ok( !$seen_m1->{seen}, 'bob has not read it' );
    ok( !( grep { $_->{type} eq 'user_notification' } @{ $bm->{rows} } ), 'no system-only message' );
    my ($bob_ch) = grep { $_->{id} == $cid } @{ run_as( bob => 'discuss.channels' )->{rows} };
    cmp_ok( $bob_ch->{unread}, '>=', 1, 'the channel shows unread for bob' );
    is( $bob_ch->{last_message}, $m1, 'its last message is ann\'s' );

    my $file = "$work/count.txt";
    spew( $file, "stock count\n", 0644 );
    my $rp = run_as( bob => 'discuss.post', channel => $cid, body => 'Thanks, see the file', reply_to => $m1, mentions => $u{ann}{login}, attachments => $file );
    like( change($rp)->{line}, qr/reply to message $m1 by OOM \Q$stamp\E ann; mentions \Q$u{ann}{login}\E; 1 file \(count\.txt\)/, 'the plan shows the reply target, the mention and the file' );
    my $rr = apply_as( bob => $rp );
    ok( $rr->ok, 'bob replies' ) or diag explain $rr->to_hash->{failed_changes};
    my $m2 = posted_id($rr);
    my $row2 = msgrow($m2);
    is( $row2->{parent_id}[0], $m1, 'it is threaded under ann\'s message' );
    is_deeply( $row2->{partner_ids}, [ $u{ann}{partner} ], 'ann is a recipient' );
    is( scalar @{ $row2->{attachment_ids} }, 1, 'one attachment' );
    my $att = $odoo->model('ir.attachment')->read_one( $row2->{attachment_ids}[0], [qw(name res_model res_id file_size)] );
    is_deeply( [ @$att{qw(name res_model res_id file_size)} ], [ 'count.txt', $CH, $cid, 12 ], 'the file is on the channel with its size' );
    is( $att->{res_id}, $cid, 'on the channel' );

    # a reply to a message of another channel: held, because Odoo would post it unthreaded
    my $other = ( @{ $odoo->model('mail.message')->search_read( [ [ 'model', '=', $CH ], [ 'res_id', '!=', $cid ] ], ['id'], limit => 1 ) } )[0];
    if ($other) {
        is_deeply( run_as( ann => 'discuss.post', channel => $cid, body => 'x', reply_to => $other->{id} )->buckets, { 'reply-elsewhere' => 1 }, 'a reply to another channel\'s message is held' );
        my $raw = one $odoo->execute_kw( $CH, 'message_post', [ [$cid] ], { body => '<p>stray</p>', message_type => 'comment', subtype_xmlid => 'mail.mt_comment', parent_id => $other->{id} } );
        is( msgrow($raw)->{parent_id}, undef, 'Odoo does drop that parent without a word (message_post, live)' );
    }
    else { pass('no message on another channel to reply to here'); pass('(skipped)') }

    # --- ann reads, marks read -----------------------------------------------------------------------------------
    my $am = run_as( ann => 'discuss.messages', channel => $cid, limit => 5 );
    my ($reply) = grep { $_->{id} == $m2 } @{ $am->{rows} };
    is_deeply( [ @$reply{qw(parent_id attachments)} ], [ $m1, ['count.txt'] ], 'ann reads the reply: parent and attachment name' );
    ok( !$reply->{seen}, 'not read yet' );
    my $sp = run_as( ann => 'discuss.seen', channel => $cid );
    is_deeply( $sp->buckets, { seen => 1 }, 'ann has something to mark' );
    my $sr = apply_as( ann => $sp );
    ok( $sr->ok, 'seen applies over ann\'s web session' ) or diag explain $sr->to_hash->{failed_changes};
    is( $sr->verified, 1, 'the member row is read back' );
    my ($ann_ch) = grep { $_->{id} == $cid } @{ run_as( ann => 'discuss.channels' )->{rows} };
    is( $ann_ch->{unread}, 0, 'nothing unread' );
    is( $ann_ch->{seen}, $ann_ch->{last_message}, 'seen is the last message' );
    ok( ( grep { $_->{id} == $m2 && $_->{seen} } @{ run_as( ann => 'discuss.messages', channel => $cid )->{rows} } ), 'the message reads as seen' );
    is_deeply( run_as( ann => 'discuss.seen', channel => $cid )->buckets, { 'already-seen' => 1 }, 'again: already seen' );
    is_deeply( run_as( ann => 'discuss.seen', channel => $cid, message => $m1 )->buckets, { 'already-seen' => 1 }, 'an earlier message: already seen' );
    # Odoo's own route, asked for an earlier message, leaves the seen message where it was
    {
        my $web = Odoo::Transport::Session->new( url => $cfg->get('url'), ssl_ca_file => $cfg->get('ssl_ca_file') );
        my $pw = slurp("$work/ann.pw");
        chomp $pw;
        $web->authenticate( $cfg->get('db'), $u{ann}{login}, $pw );
        my $before = $odoo->model($MEM)->search_read( [ [ 'channel_id', '=', $cid ], [ 'partner_id', '=', $u{ann}{partner} ] ], ['seen_message_id'] )->[0]{seen_message_id}[0];
        my $answer = $web->route( $seen_route, { channel_id => $cid, last_message_id => $m1 } );
        my $after = $odoo->model($MEM)->search_read( [ [ 'channel_id', '=', $cid ], [ 'partner_id', '=', $u{ann}{partner} ] ], ['seen_message_id'] )->[0]{seen_message_id}[0];
        is( $after, $before, 'Odoo moves the seen message forward only (the route ignores an earlier message)' );
        diag "$seen_route for message $m1 answered " . ( $answer // 'nothing' ) . "; seen stayed $after";
        $web->destroy;
    }
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_of('ann'), $sr->to_hash->{journal} );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'the revert of seen is held' );
    like( $undo->changes->[0]{reason}, qr/forward only/, 'saying why' );

    # --- what Odoo says to cy, who is no member of the channel ----------------------------------------------------
    my $cym = run_as( cy => 'discuss.messages', channel => $cid );
    ok( scalar @{ $cym->{rows} }, 'a public channel reads for a login that is no member' );
    ok( !( grep { $_->{seen} } @{ $cym->{rows} } ), '... and nothing is read there' );
    my $cs = apply_as( cy => run_as( cy => 'discuss.seen', channel => $cid ) );
    if ( $series == 16 ) {
        ok( !$cs->ok, 'cy cannot mark a channel read' );
        like( failure($cs), qr/404: Not Found.*no member of the channel/, 'Odoo answers 404 Not Found' ) or diag failure($cs);
    }
    else {
        # 18 and 19 return without a word for a login with no member row
        ok( $cs->ok, 'cy marks a channel read: Odoo answers nothing' ) or diag failure($cs);
        is( scalar @{ $odoo->model($MEM)->search( [ [ 'channel_id', '=', $cid ], [ 'partner_id', '=', $u{cy}{partner} ] ] ) }, 0, '... and makes no member row' );
        like( ( ( grep { ( $_->{action} // '' ) eq 'route' } ( Odoo::Ops::Journal->read( $cs->to_hash->{journal} ) )[1] ->@* )[0]{returned}{says} // '' ), qr/web route \Q$seen_route\E answered$/, 'apply says the route answered, with no read-back to claim' );
    }
    my $cd = apply_as( cy => run_as( cy => 'discuss.delete', message => $m2 ) );
    ok( !$cd->ok, 'cy cannot delete bob\'s message' );
    like( failure($cd), qr/404: Not Found/, 'Odoo answers 404 Not Found' );

    # --- delete -------------------------------------------------------------------------------------------------
    my $ad = apply_as( ann => run_as( ann => 'discuss.delete', message => $m2 ) );
    ok( !$ad->ok, 'ann did not write bob\'s reply: Odoo refuses' );
    like( failure($ad), qr/404: Not Found/, 'in its words' );
    ok( length( msgrow($m2)->{body} ), 'the reply is untouched' );

    my $dp = run_as( bob => 'discuss.delete', message => $m2 );
    like( change($dp)->{line}, qr/empty message $m2 of channel $cid \(\Q$stamp\E\), written by OOM \Q$stamp\E bob, type comment: body and 1 attachment \(count\.txt\) removed for good; the message record stays/, 'the plan says what goes and what stays' );
    my $dr = apply_as( bob => $dp );
    ok( $dr->ok, 'bob deletes his reply' ) or diag explain $dr->to_hash->{failed_changes};
    is( $dr->verified, 1, 'read back' );
    my $left = msgrow($m2);
    ok( Odoo::Ops::Discuss::Common::emptied( $left->{body} ), 'the body is empty' . ( $left->{body} ne '' ? ' (Odoo leaves only its edited marker)' : '' ) );
    # Odoo 19 clears the parent of a message it empties (16 and 18 keep it)
    my $kept_parent = $left->{parent_id} ? 1 : 0;
    is_deeply( [ $left->{attachment_ids}, $left->{res_id}, $kept_parent, $left->{author_id}[0] ], [ [], $cid, $series == 19 ? 0 : 1, $u{bob}{partner} ],
        'the record stays on the channel with its author; body and attachments are gone, and the parent link ' . ( $series == 19 ? 'is cleared (19)' : 'stays' ) );
    like( ( ( grep { ( $_->{handler} // '' ) eq 'discuss.delete' } @{ ( Odoo::Ops::Journal->read( $dr->to_hash->{journal} ) )[1] } )[0]{returned}{says} // '' ), ( $series == 19 ? qr/Odoo also cleared its parent \(message $m1\)/ : qr/stays$/ ), 'apply says whether the parent stayed' );
    is( scalar @{ $odoo->model('ir.attachment')->search_read( [ [ 'id', '=', $att->{id} ] ], ['id'] ) }, 0, 'the attachment record is deleted' );
    my ( undef, $jl ) = Odoo::Ops::Journal->read( $dr->to_hash->{journal} );
    like( ( grep { ( $_->{handler} // '' ) eq 'discuss.delete' } @$jl )[0]{returned}{says}, qr/body and attachments removed; the message record stays/, 'said in Odoo\'s terms' );
    ok( ( grep { $_->{id} == $m2 && $_->{body_text} eq '' } @{ run_as( ann => 'discuss.messages', channel => $cid )->{rows} } ), 'it reads as an empty message' );
    is_deeply( run_as( bob => 'discuss.delete', message => $m2 )->buckets, { 'already-empty' => 1 }, 'a second delete: already empty' );
    my $ur = Odoo::Ops::Runner->revert_plan( ctx_of('bob'), $dr->to_hash->{journal} );
    is_deeply( $ur->buckets, { irreversible => 1 }, 'the revert of delete is held' );

    # the administrator, over the key config (a web session opened from the login and the key), may empty another's message
    my $adm = apply_as( admin => run_as( admin => 'discuss.delete', message => $m1 ) );
    ok( $adm->ok, 'an administrator deletes ann\'s message over the key config' ) or diag failure($adm);
    ok( Odoo::Ops::Discuss::Common::emptied( msgrow($m1)->{body} ), 'emptied' );

    # a system notification is not a comment: Odoo's words
    my $np = run_as( admin => 'discuss.delete', message => $nid );
    is_deeply( $np->buckets, { delete => 1 }, 'the plan leaves the decision to Odoo' );
    my $nr = apply_as( admin => $np );
    ok( !$nr->ok, 'Odoo refuses a notification' );
    like( failure($nr), qr/Only messages type comment can have their content updated/, 'in its words' );
    is_deeply( run_as( admin => 'discuss.delete', message => 999999999 )->buckets, { 'unknown-message' => 1 }, 'an unknown message is held' );

    # --- revert of a post ----------------------------------------------------------------------------------------
    my $pp = apply_as( ann => run_as( ann => 'discuss.post', channel => $cid, body => 'to be unsent' ) );
    my $m3 = posted_id($pp);
    my $rv = Odoo::Ops::Runner->revert_plan( ctx_of('ann'), $pp->to_hash->{journal} );
    is_deeply( $rv->buckets, { 'undo-post' => 1 }, 'the revert of a post is a discuss.delete' );
    like( change($rv)->{line}, qr/Odoo keeps the message record/, 'its plan says what Odoo leaves' );
    my $rdir = tempdir( 'run-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $rdir, $rv, by => 'live-test' );
    my $rapp = Odoo::Ops::Runner->apply( ctx_of('ann'), $rv, dir => $rdir );
    ok( $rapp->ok, 'the revert applies' ) or diag explain $rapp->to_hash->{failed_changes};
    my $gone = msgrow($m3);
    ok( Odoo::Ops::Discuss::Common::emptied( $gone->{body} ) && $gone->{res_id} == $cid, 'the unsent message is empty and the record stays' );

    # --- lab-36 O-28: a seen plan made, then another client of ann's marks the channel read first: the route change's
    # precondition (the member's seen message, read again at apply) refuses it stale, and the route is not called
    {
        my $nm   = posted_id( apply_as( bob => run_as( bob => 'discuss.post', channel => $cid, body => 'for the stale check' ) ) );
        my $sp2  = run_as( ann => 'discuss.seen', channel => $cid );
        my $rc   = change_of($sp2);
        is( $rc->{action}, 'route', 'the seen plan holds a route change' );
        is( $rc->{path}, $seen_route, "... of $seen_route" );
        my $web = Odoo::Transport::Session->new( url => $cfg->get('url'), ssl_ca_file => $cfg->get('ssl_ca_file') );
        my $pw  = slurp("$work/ann.pw");
        chomp $pw;
        $web->authenticate( $cfg->get('db'), $u{ann}{login}, $pw );
        $web->route( $seen_route, { channel_id => $cid, last_message_id => $nm } );
        $web->destroy;
        my $st = apply_as( ann => $sp2 );
        ok( !$st->ok, 'the plan is stale: the change fails' );
        like( failure($st), qr/planned for records that have changed since: \Q$MEM\E \d+: seen_message_id was planned as \d+ and reads $nm; nothing was sent/, 'refused stale, with what changed' ) or diag failure($st);
        my ( undef, $jl ) = Odoo::Ops::Journal->read( $st->to_hash->{journal} );
        is( $jl->[0]{error}{code}, 'stale', 'the journal holds code stale' );
    }

    # --- the facts the survey states --------------------------------------------------------------------------------
    my $e = caught { $odoo->execute_kw( $series == 16 ? $CH : $MEM, $private_seen, [ [ $series == 16 ? $cid : $odoo->model($MEM)->search( [ [ 'channel_id', '=', $cid ] ], limit => 1 )->[0] ] ], { last_message_id => $m1 } ) };
    like( msg($e), qr/Private methods.*\Q$private_seen\E.*cannot be called remotely/, "$private_seen is private: Odoo refuses it over RPC" );
    $e = caught { $odoo->execute_kw( $CH, '_message_update_content', [ [$cid] ], {} ) };
    like( msg($e), qr/Private methods.*_message_update_content.*cannot be called remotely/, '_message_update_content is private too' );
    1;
};
my $err = $@;
ok( $ok, 'the run went through' ) or diag msg($err);

# --- clean up --------------------------------------------------------------------------------------------------------
eval { $odoo->model($CH)->unlink( [$cid] ) };
eval { my @ids = map { $_->{id} } @{ $odoo->model($CH)->search_read( [ [ 'name', 'like', $stamp ] ], ['id'] ) }; $odoo->model($CH)->unlink( \@ids ) if @ids };
eval { $odoo->model('ir.attachment')->unlink( $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', $CH ], [ 'res_id', '=', $cid ] ] ) ) };
for my $k (qw(ann bob cy)) {
    eval { $odoo->model('res.users')->unlink( [ $u{$k}{id} ] ) };
    eval { $odoo->model('res.partner')->unlink( [ $u{$k}{partner} ] ) };
}
is_deeply( $odoo->model('res.users')->search( [ [ 'login', 'like', lc($stamp) ] ] ), [], 'the stamped users are removed' );
is_deeply( $odoo->model($CH)->search( [ [ 'name', 'like', $stamp ] ] ), [], 'and the channel' );

done_testing;
