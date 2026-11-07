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

# docs/specs/discuss-1.md (Odoo 16; t/64-discuss-series.t does 18 and 19): discuss.channels, discuss.messages, discuss.post, discuss.seen and
# discuss.delete on a fake that does Odoo 16's Discuss as its source does it (see
# t/lib/Odoo/Test/DiscussFixture.pm), as several logins.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
my $audit = "$tmp/audit.jsonl";
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ( $path, $text ) { open my $fh, '>:raw', $path or die $!; print {$fh} $text; close $fh }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub lines ($path) { return () if !-e $path; open my $fh, '<', $path or die; my @l = map { JSON::PP->new->decode($_) } <$fh>; close $fh; @l }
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
sub msgs ($fake, $ch) { [ map { $_->{id} } $fake->_messages($ch) ] }

mkdir "$tmp/runs";
ok( $reg->class_for($_), "$_ is registered" ) for qw(discuss.channels discuss.messages discuss.post discuss.seen discuss.delete);
is_deeply( [ map { $reg->class_for($_)->pack } qw(discuss.channels discuss.post) ], [ 'discuss', 'discuss' ], 'the pack is discuss' );
ok( $reg->class_for($_)->writes, "$_ writes" ) for qw(discuss.post discuss.seen discuss.delete);
ok( !$reg->class_for($_)->writes, "$_ only reads" ) for qw(discuss.channels discuss.messages);

# ---- discuss.channels ------------------------------------------------------------------------------------------
my $fake = Odoo::Test::DiscussFixture->new;
{
    my $r = run_op( $fake, 'ann', 'discuss.channels' );
    is( $r->{count}, 2, 'ann belongs to two channels' );
    my %by = map { $_->{name} => $_ } rows($r);
    is_deeply( [ @{ $by{general} }{qw(id type members unread last_message seen)} ], [ 1, 'channel', 2, 1, 3, 2 ], 'general: id, type, members, unread (message 3), last message, seen' );
    is_deeply( [ @{ $by{'ann-bob'} }{qw(type unread last_message seen)} ], [ 'chat', 0, undef, undef ], 'the chat has no message and nothing seen' );
    is_deeply( [ map { $_->{name} } rows($r) ], [qw(ann-bob general)], 'by name' );
    ok( $r->{fields}{unread}, 'the descriptors come with the rows' );
    is( run_op( $fake, 'ann', 'discuss.channels', type => 'chat' )->{count}, 1, 'type keeps one channel type' );
    is( run_op( $fake, 'cy', 'discuss.channels' )->{count}, 0, 'a login in no channel has none' );
    is( run_op( $fake, 'bob', 'discuss.channels' )->{rows}[1]{unread}, 0, 'bob has read general' );
    is_deeply( $fake->fieldless, [], 'every read named its fields' );
}

# ---- discuss.messages ------------------------------------------------------------------------------------------
{
    my $r = run_op( $fake, 'ann', 'discuss.messages', channel => 1 );
    is( $r->{channel}{name}, 'general', 'the channel is named' );
    is_deeply( [ map { $_->{id} } rows($r) ], [ 3, 2, 1 ], 'newest first' );
    my %m = map { $_->{id} => $_ } rows($r);
    is( $m{2}{body_text}, "Done & dusted\nsee file", 'the body as text: break, paragraph and entity' );
    is( $m{2}{body_html}, '<p>Done &amp; dusted<br>see file</p>', 'and as Odoo holds it' );
    is( $m{2}{author}, 'Bob', 'the author by name' );
    is( $m{2}{author_id}, 102, 'and by id' );
    is( $m{2}{parent_id}, 1, 'the message replied to' );
    is( $m{1}{parent_id}, undef, 'none for the first' );
    is_deeply( $m{2}{attachments}, ['count.txt'], 'attachments by name' );
    is( $m{3}{type}, 'notification', 'the message type' );
    is_deeply( [ map { $m{$_}{seen} ? 1 : 0 } 1, 2, 3 ], [ 1, 1, 0 ], 'seen is read against the login\'s seen message (2)' );
    is_deeply( [ map { $_->{id} } rows( run_op( $fake, 'ann', 'discuss.messages', channel => 1, since => 1 ) ) ], [ 3, 2 ], 'since keeps the messages after an id' );
    is_deeply( [ map { $_->{id} } rows( run_op( $fake, 'ann', 'discuss.messages', channel => 1, limit => 1 ) ) ], [3], 'limit caps the count' );
    my $cy = run_op( $fake, 'cy', 'discuss.messages', channel => 1 );
    is( $cy->{count}, 3, 'a public channel reads for a login that is no member' );
    ok( !( grep { $_->{seen} } rows($cy) ), '... and nothing is seen there' );
    $fake->insert( 'mail.message', { model => 'mail.channel', res_id => 1, author_id => 101, body => 'system', message_type => 'user_notification', attachment_ids => [], partner_ids => [] } );
    is( run_op( $fake, 'ann', 'discuss.messages', channel => 1 )->{count}, 3, 'a user_notification is left out' );
    delete $fake->{data}{'mail.message'}{4};
    my $e = caught { run_op( $fake, 'ann', 'discuss.messages', channel => 99 ) };
    like( msg($e), qr/no channel 99/, 'a channel it cannot read is named' );
    like( $e->fix, qr/discuss\.channels/, '... with the fix' );
    like( msg( caught { run_op( $fake, 'ann', 'discuss.messages', channel => 1, limit => 0 ) } ), qr/limit/, 'a limit under 1 is refused' );
}

# ---- discuss.post: the plan ------------------------------------------------------------------------------------
{
    my $plan = run_op( $fake, 'ann', 'discuss.post', channel => 1, body => "a < b\nsecond line", reply_to => 2, mentions => 'bob,103' );
    is_deeply( $plan->buckets, { post => 1 }, 'one post' );
    my $c = change($plan);
    is( $c->{vals}{body}, '<p>a &lt; b<br>second line</p>', 'plain text is escaped and kept in lines' );
    is( $c->{vals}{reply_to}, 2, 'the reply target' );
    is_deeply( $c->{vals}{mentions}, [ 102, 103 ], 'a login and an id become partners' );
    like( $c->{line}, qr/mail\.channel 1 \(general\): "a < b second line"/, 'the line names the channel and the text' );
    like( $c->{line}, qr/reply to message 2 by Bob; mentions bob, Cy/, '... the reply target and the mentions' );
    is( change( run_op( $fake, 'ann', 'discuss.post', channel => 1, body => '<b>x</b>', html => 1 ) )->{vals}{body}, '<b>x</b>', 'html passes as it is' );
    my $long = run_op( $fake, 'ann', 'discuss.post', channel => 1, body => 'w' x 300 );
    like( change($long)->{line}, qr/\.\.\. \(300 characters\)/, 'a long text is cut in the line and the plan holds all of it' );
    is( length( change($long)->{vals}{body} ), 300 + 7, 'the plan holds the whole body' );

    my $held = sub ( $bucket, %p ) {
        my $pl = run_op( $fake, 'ann', 'discuss.post', channel => 1, body => 'hi', %p );
        is_deeply( $pl->buckets, { $bucket => 1 }, "held: $bucket" ) or diag explain $pl->buckets;
        return $pl->changes->[0]{reason};
    };
    like( $held->( 'unknown-channel', channel => 99 ), qr/no channel 99/, 'unknown channel' );
    like( $held->( 'unknown-message', reply_to => 99 ), qr/message 99/, 'unknown reply target' );
    $fake->insert( 'mail.message', { id => 50, model => 'mail.channel', res_id => 2, author_id => 101, body => 'elsewhere', message_type => 'comment', attachment_ids => [], partner_ids => [] } );
    like( $held->( 'reply-elsewhere', reply_to => 50 ), qr/channel 2, not on channel 1.*without a parent/, 'a reply to another channel is held, with Odoo\'s behaviour' );
    $fake->insert( 'mail.message', { id => 51, model => 'res.partner', res_id => 101, author_id => 101, body => 'chatter', message_type => 'comment', attachment_ids => [], partner_ids => [] } );
    like( $held->( 'reply-elsewhere', reply_to => 51 ), qr/not on a channel/, 'and to a record\'s chatter' );
    like( $held->( 'unknown-mention', mentions => 'nobody' ), qr/no user with login nobody/, 'unknown login' );
    like( $held->( 'unknown-mention', mentions => '999' ), qr/no partner 999/, 'unknown partner' );
    like( $held->( 'file-missing', attachments => "$tmp/none.pdf" ), qr/none\.pdf/, 'missing file' );
    spew( "$tmp/big.bin", 'x' x 50 );
    like( $held->( 'too-large', attachments => "$tmp/big.bin", max_bytes => 40 ), qr/50 bytes.*max_bytes/, 'too large' );
    my $e = caught { run_op( $fake, 'ann', 'discuss.post', channel => 1 ) };
    like( msg($e), qr/give a body or an attachment/, 'nothing to post is a usage error' );
    like( $e->fix, qr/body|attachments/, '... with a fix' );
    is( scalar @{ $fake->all_ids('mail.message') }, 5, 'planning wrote nothing' );
}

# ---- discuss.post: apply, threading, read-back, audit ---------------------------------------------------------
my $posted;
{
    spew( "$tmp/count.pdf", "%PDF count" );
    my $plan = run_op( $fake, 'ann', 'discuss.post', channel => 1, body => 'secret-body-text-77', reply_to => 2, mentions => 'bob', attachments => "$tmp/count.pdf" );
    like( Odoo::Ops::json()->encode( $plan->to_hash ), qr/secret-body-text-77/, 'the plan holds the text' );
    unlike( Odoo::Ops::json()->encode( $plan->to_hash ), qr/%PDF count|JVBER/, 'and never the file\'s bytes' );
    is( change($plan)->{vals}{files}[0]{mimetype}, 'application/pdf', 'the type from the extension, as core.attach does' );
    my $r = apply( $fake, 'ann', $plan );
    ok( $r->ok, 'applied' ) or diag explain $r->to_hash->{failed_changes};
    is( $r->verified, 1, 'read back' );
    my $mid = $r->to_hash->{written}{'mail.channel'}[0] ? $r->to_hash->{custom}[0]{returned}{message_id} : undef;
    $posted = $mid;
    my $m = $fake->record( 'mail.message', $mid );
    is_deeply( [ @$m{qw(res_id author_id parent_id message_type)} ], [ 1, 101, 2, 'comment' ], 'on the channel, as ann, a reply to message 2, a comment' );
    is_deeply( $m->{partner_ids}, [102], 'bob is a recipient' );
    my ($att) = @{ $m->{attachment_ids} };
    is_deeply( [ @{ $fake->record( 'ir.attachment', $att ) }{qw(name res_model res_id)} ], [ 'count.pdf', 'mail.channel', 1 ], 'the file is on the channel and on the message' );
    is( $fake->member( 1, 101 )->{seen_message_id}, $mid, 'ann has read her own message' );
    is( $fake->member( 1, 102 )->{message_unread_counter}, 1, 'bob has it unread' );
    my ( undef, $jl ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} );
    my ($done) = grep { ( $_->{handler} // '' ) eq 'discuss.post' } @$jl;
    is( $done->{created}[0]{model}, 'mail.message', 'the journal names the message made' );
    is( $done->{created}[0]{id}, $mid, '... by id' );
    my @made = Odoo::Ops::PlanPrint::journal_made_lines( $r->to_hash->{journal} );
    like( join( "\n", @made ), qr/made: mail\.message $mid \(general, comment\)/, 'oom-ops show says made: mail.message N' );
    unlike( slurp( $r->to_hash->{journal} ), qr/JVBER|%PDF count/, 'the journal holds no file bytes' );

    my @l = lines($audit);
    my ($act) = grep { $_->{event} eq 'action' && ( $_->{op} // '' ) eq 'discuss.post' } @l;
    ok( $act, 'the audit has an action line' );
    is_deeply( [ $act->{model}, $act->{ids} ], [ 'mail.channel', [1] ], 'it names the channel' );
    like( $act->{answer}, qr/message $mid to channel 1/, 'and the message' );
    is_deeply( $act->{created}, [ { model => 'mail.message', id => $mid, name => 'general', state => 'comment' } ], 'and what was made' );
    my ($ap) = grep { $_->{event} eq 'apply' && ( $_->{op} // '' ) eq 'discuss.post' } @l;
    ok( ( grep { $_ eq 'mail.channel:1' } @{ $ap->{touched} } ), 'the apply line touches the channel' );
    unlike( slurp($audit), qr/secret-body-text-77/, 'no body reaches the audit' );
}

# ---- discuss.post: a change since planning, a refusal from Odoo -----------------------------------------------
{
    spew( "$tmp/f.txt", 'one' );
    my $plan = run_op( $fake, 'ann', 'discuss.post', channel => 1, body => 'with file', attachments => "$tmp/f.txt" );
    spew( "$tmp/f.txt", 'two' );
    my $before = scalar @{ $fake->all_ids('ir.attachment') };
    my $r = apply( $fake, 'ann', $plan );
    ok( !$r->ok, 'a file that changed is not posted' );
    like( $r->to_hash->{failed_changes}[0]{message}, qr/checksum/, 'the failure says why' );
    is( scalar @{ $fake->all_ids('ir.attachment') }, $before, 'and no attachment was left' );

    # cy is no member of the chat: Odoo refuses the post, and the attachment made for it goes
    spew( "$tmp/g.txt", 'three' );
    my $p2 = run_op( $fake, 'cy', 'discuss.post', channel => 2, body => 'let me in', attachments => "$tmp/g.txt" );
    is_deeply( $p2->buckets, { post => 1 }, 'the plan does not predict Odoo\'s refusal' ) or diag explain $p2->buckets;
    my $r2 = apply( $fake, 'cy', $p2 );
    ok( !$r2->ok, 'Odoo refuses the post' );
    like( $r2->to_hash->{failed_changes}[0]{message}, qr/not allowed to access/, 'in Odoo\'s words' );
    is( scalar @{ $fake->all_ids('ir.attachment') }, $before, 'the attachment made for it is removed' );
}

# ---- revert of a post -----------------------------------------------------------------------------------------
{
    my $plan = run_op( $fake, 'bob', 'discuss.post', channel => 1, body => 'to be unsent' );
    my $r = apply( $fake, 'bob', $plan );
    my $mid = $r->to_hash->{custom}[0]{returned}{message_id};
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'bob' ), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { 'undo-post' => 1 }, 'the revert is a discuss.delete of the message' );
    my $c = change($undo);
    is_deeply( [ @$c{qw(handler id)} ], [ 'discuss.delete', $mid ], 'handler and message' );
    like( $c->{line}, qr/Odoo keeps the message record/, 'the plan says what Odoo leaves' );
    unlike( join( ' ', @{ $undo->notes } ), qr/Odoo made/, 'and does not say Odoo made the message the revert removes' );
    my $u = Odoo::Ops::Runner->apply( ctx_for( $fake, 'bob', allow_writes => 1, approval => 'none' ), $undo, dir => tempdir( DIR => $tmp ) );
    ok( $u->ok, 'the revert applies' ) or diag explain $u->to_hash->{failed_changes};
    my $m = $fake->record( 'mail.message', $mid );
    is_deeply( [ $m->{body}, $m->{attachment_ids}, $m->{res_id} ], [ '', [], 1 ], 'the message is emptied and the record stays' );
}

# ---- discuss.seen ----------------------------------------------------------------------------------------------
{
    my $held = sub ( $login, $bucket, %p ) {
        my $pl = run_op( $fake, $login, 'discuss.seen', %p );
        is_deeply( $pl->buckets, { $bucket => 1 }, "seen: $bucket" ) or diag explain $pl->buckets;
        return $pl->changes->[0]{reason};
    };
    like( $held->( 'ann', 'unknown-channel', channel => 99 ), qr/no channel 99/, 'unknown channel' );
    like( $held->( 'ann', 'unknown-message', channel => 1, message => 99 ), qr/message 99/, 'unknown message' );
    like( $held->( 'ann', 'message-elsewhere', channel => 1, message => 50 ), qr/on channel 2, not on channel 1/, 'a message of another channel' );
    $fake->insert( 'mail.channel', { id => 3, name => 'empty', channel_type => 'channel', member_count => 1 } );
    $fake->insert( 'mail.channel.member', { id => 9, channel_id => 3, partner_id => 101, message_unread_counter => 0 } );
    like( $held->( 'ann', 'no-messages', channel => 3 ), qr/no message/, 'a channel with no message' );
    like( $held->( 'ann', 'already-seen', channel => 1, message => 2 ), qr/read up to message \d+ of channel 1/, 'already read to there' );
    # ann posted the newest message, so she has read it: put her back at message 2
    $fake->member( 1, 101 )->{seen_message_id} = 2;
    $fake->_recount(1);
    my $pl = run_op( $fake, 'ann', 'discuss.seen', channel => 1 );
    is_deeply( $pl->buckets, { seen => 1 }, 'ann has unread messages' );
    my $c = change($pl);
    my $newest_id = ( $fake->_messages(1) )[-1]{id};
    is( $c->{action}, 'route', 'the change is a web route' );
    is( $c->{params}{last_message_id}, $newest_id, 'the default is the newest message' );
    is( ( values %{ $c->{precondition}{fields} } )[0], 2, 'and the plan says where she was (the precondition)' );
    is( ( values %{ $c->{verify}{fields} } )[0], $newest_id, '... and where she will be (the verify)' );
    is( $c->{model}, 'mail.channel.member', 'the member row is the record' );
    like( $c->{line}, qr/mark channel 1 \(general\) read up to message $newest_id \(read up to 2 now\); \d+ unread/, 'the line' );
    my $r = apply( $fake, 'ann', $pl );
    ok( $r->ok, 'applied over the web route' ) or diag explain $r->to_hash->{failed_changes};
    is( $r->verified, 1, 'the seen message is read back' );
    is( $fake->member( 1, 101 )->{seen_message_id}, $newest_id, 'ann has read to the newest' );
    is( $fake->member( 1, 101 )->{message_unread_counter}, 0, 'nothing unread' );
    is_deeply( $fake->{routes}[-1], [ '/mail/channel/set_last_seen_message', 11 ], 'the route was called as ann' );
    my ($act) = grep { $_->{event} eq 'action' && ( $_->{op} // '' ) eq 'discuss.seen' } lines($audit);
    like( $act->{answer}, qr{web route /mail/channel/set_last_seen_message answered; read back as planned}, 'the audit names the route and the read-back' );
    is( $act->{model}, 'mail.channel.member', '... and the member row' );

    # the revert is held: Odoo moves a seen message forward only
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'ann' ), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'a revert of seen is held' );
    like( $undo->changes->[0]{reason}, qr/no inverse: Odoo moves the seen message forward only/, 'saying why' );

    # a plan that went stale: the member moved on before apply
    $fake->member( 1, 101 )->{seen_message_id} = 2;
    my $stale = run_op( $fake, 'ann', 'discuss.seen', channel => 1 );
    $fake->member( 1, 101 )->{seen_message_id} = 3;
    my $sr = apply( $fake, 'ann', $stale );
    ok( !$sr->ok, 'a stale plan is refused' );
    like( $sr->to_hash->{failed_changes}[0]{message}, qr/planned for records that have changed since.*nothing was sent/, 'by its precondition, nothing sent' );
    is( scalar( grep { $_->[1] == 11 } @{ $fake->{routes} } ), 1, '... no second route call' );

    # a login that is no member: planned with a note, Odoo's answer comes back
    my $np = run_op( $fake, 'cy', 'discuss.seen', channel => 1 );
    is_deeply( $np->buckets, { seen => 1 }, 'a non-member is planned' );
    like( join( ' ', @{ $np->notes } ), qr/no membership row in channel 1/, 'with a note' );
    my $nr = apply( $fake, 'cy', $np );
    ok( !$nr->ok, 'Odoo refuses' );
    like( $nr->to_hash->{failed_changes}[0]{message}, qr/404: Not Found.*no member of the channel/s, 'its 404, then what the change says it means (fault_note)' );

    # a config that cannot open a web session says so and names the fix
    my $ctx = ctx_for( $fake, 'ann', allow_writes => 1, approval => 'none' );
    $fake->member( 1, 101 )->{seen_message_id} = 2;
    my $pw = run_op( $fake, 'ann', 'discuss.seen', channel => 1 );
    $ctx->client->uid;
    delete $fake->{keys}{ann};
    my $res = Odoo::Ops::Runner->apply( $ctx, $pw, dir => tempdir( DIR => $tmp ) );
    ok( !$res->ok, 'no web session, no mark' );
    like( $res->to_hash->{failed_changes}[0]{message}, qr/needs a web session as the login, and none could be opened: authentication failed/, 'the failure names the cause' );
    my $we = caught { Odoo::Ops::Discuss::Common::web_call( ctx_for( $fake, 'ann' )->client, '/mail/channel/set_last_seen_message', {} ) };
    like( $we->fix, qr/credential = password/, '... and the fix' );
    $fake->add_key( 'ann', 'key-ann' );
}

# ---- discuss.delete --------------------------------------------------------------------------------------------
{
    my $held = sub ( $login, $bucket, %p ) {
        my $pl = run_op( $fake, $login, 'discuss.delete', %p );
        is_deeply( $pl->buckets, { $bucket => 1 }, "delete: $bucket" ) or diag explain $pl->buckets;
        return $pl->changes->[0]{reason};
    };
    like( $held->( 'ann', 'unknown-message', message => 999 ), qr/message 999/, 'unknown message' );
    like( $held->( 'ann', 'series', message => 51 ), qr/Only logged notes can have their content updated on model 'res.partner'/, 'a comment on a record\'s chatter is held on 16, in Odoo\'s words' );

    my $plan = run_op( $fake, 'ann', 'discuss.delete', message => 2 );
    my $c = change($plan);
    like( $c->{line}, qr/empty message 2 of channel 1 \(general\), written by Bob, type comment: body and 1 attachment \(count\.txt\) removed for good; the message record stays/, 'the plan says what goes and what stays' );
    is_deeply( [ sort keys %{ $c->{before} } ], [qw(attachment_ids body)], 'with a before-image' );

    # ann did not write message 2: Odoo's route answers, the plan did not predict it
    my $r = apply( $fake, 'ann', $plan );
    ok( !$r->ok, 'Odoo refuses a login that did not write the message' );
    like( $r->to_hash->{failed_changes}[0]{message}, qr/404: Not Found.*neither|no member of the channel, or when it did not write the message and is no administrator/s, 'in Odoo\'s words' );
    is( $fake->record( 'mail.message', 2 )->{body}, '<p>Done &amp; dusted<br>see file</p>', 'nothing was emptied' );

    # bob wrote it
    my $bp = run_op( $fake, 'bob', 'discuss.delete', message => 2 );
    my $br = apply( $fake, 'bob', $bp );
    ok( $br->ok, 'the author deletes' ) or diag explain $br->to_hash->{failed_changes};
    is( $br->verified, 1, 'read back' );
    my $m = $fake->record( 'mail.message', 2 );
    is_deeply( [ $m->{body}, $m->{attachment_ids}, $m->{res_id}, $m->{parent_id}, $m->{author_id} ], [ '', [], 1, 1, 102 ], 'body and attachments gone; channel, parent and author stay' );
    ok( !$fake->record( 'ir.attachment', 1 ), 'the attachment record is deleted' );
    my ( undef, $jl ) = Odoo::Ops::Journal->read( $br->to_hash->{journal} );
    my ($done) = grep { ( $_->{handler} // '' ) eq 'discuss.delete' } @$jl;
    is( $done->{returned}{says}, 'message 2 of channel 1: body and attachments removed; the message record stays', 'said in Odoo\'s terms' );
    is( $done->{returned}{left}{record}, JSON::PP::true, 'the record stays' );
    my ($act) = grep { $_->{event} eq 'action' && ( $_->{op} // '' ) eq 'discuss.delete' && $_->{ids}[0] == 2 } lines($audit);
    is_deeply( [ $act->{model}, $act->{ids} ], [ 'mail.message', [2] ], 'the audit names the message' );
    like( $act->{answer}, qr/message 2 of channel 1/, '... and the channel' );

    # again: nothing left to empty
    is_deeply( run_op( $fake, 'bob', 'discuss.delete', message => 2 )->buckets, { 'already-empty' => 1 }, 'an emptied message is skipped' );

    # an administrator may empty another's message
    my $rp = run_op( $fake, 'root', 'discuss.delete', message => 1 );
    ok( apply( $fake, 'root', $rp )->ok, 'an administrator deletes ann\'s message' );
    is( $fake->record( 'mail.message', 1 )->{body}, '', 'emptied' );

    # a notification is not a comment: Odoo's words
    my $np = run_op( $fake, 'bob', 'discuss.delete', message => 3 );
    is_deeply( $np->buckets, { delete => 1 }, 'the plan leaves the decision to Odoo' );
    like( $np->changes->[0]{line}, qr/type notification/, 'and names the type' );
    my $nr = apply( $fake, 'bob', $np );
    ok( !$nr->ok, 'refused' );
    like( $nr->to_hash->{failed_changes}[0]{message}, qr/Only messages type comment can have their content updated/, 'in Odoo\'s words' );

    # the revert of a delete is held
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, 'bob' ), $br->to_hash->{journal} );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'a revert of delete is held' );
    like( $undo->changes->[0]{reason}, qr/removed its body and deleted its attachments for good/, 'saying what is gone' );
}

# ---- the series gate -------------------------------------------------------------------------------------------
{
    my $f17 = Odoo::Test::DiscussFixture->new( series => 17 );
    for my $op (qw(discuss.channels discuss.messages discuss.post discuss.seen discuss.delete)) {
        my %p = $op eq 'discuss.delete' ? ( message => 1 ) : $op eq 'discuss.channels' ? () : ( channel => 1, ( $op eq 'discuss.post' ? ( body => 'x' ) : () ) );
        my $e = caught { run_op( $f17, 'ann', $op, %p ) };
        is( ref $e && $e->can('code') ? $e->code : '', 'series', "$op: 17 is refused by name" );
        like( msg($e), qr/not probed on Odoo 17.*probed on Odoo 16, 18 and 19 only/, '... saying why' ) if $op eq 'discuss.channels';
    }
}

# ---- the profile matches the fake the way it matches Odoo ----------------------------------------------------
{
    my $ctx = ctx_for( $fake, 'ann' );
    my $v = $ctx->profile('discuss')->validate( $ctx->client );
    ok( $v->{ok}, 'the discuss profile validates against the fake' ) or diag explain $v->{missing};
}

done_testing;
