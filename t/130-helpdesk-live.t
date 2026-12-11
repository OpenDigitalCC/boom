use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use HTTP::Tiny;
use JSON::PP ();
use Scalar::Util qw(blessed);
use lib 't/lib';

# docs/specs/helpdesk-1.md live, the operator operations, on a disposable Odoo (OCA helpdesk_mgmt with helpdesk_mgmt_sla
# and helpdesk_mgmt_stage_validation). One series per run, one run at a time.
#
#   ODOO_OOM_LIVE_HELPDESK=1 ODOO_OOM_OPS_CONF=<administrator ops config> prove -l t/130-helpdesk-live.t
#
# Under a stamp: a team (with SLA), a member, a category, tags, a stage that requires fields and an SLA rule are made, and
# a stamped customer; then a ticket is made with a file, read, updated, assigned, replied to (the mail reaches the
# cluster's catcher), noted, moved through a validated stage (held first, then with the fields set), closed and reopened,
# its SLA deadline is read against the rule, three tickets are made, assigned and moved from rows, and the run is reverted.
# Everything the test made is removed at the end.

plan skip_all => 'set ODOO_OOM_LIVE_HELPDESK=1 to run the helpdesk live test' if ( $ENV{ODOO_OOM_LIVE_HELPDESK} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo with the helpdesk modules' if !-r $conf_path;

use Odoo::Client;
use Odoo::Test::HelpdeskMail;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

$ENV{OOM_STRICT_CALLS} = 1;    # an apply makes only the calls its change declared
my $T = JSON::PP::true;
my $F = JSON::PP::false;

my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $tmp = tempdir( 'hd130-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

sub odoo_for ($cfg) {
    my %o = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file);
    return Odoo::Client->new( %o, api_key_file => $cfg->get('api_key_file'), transport => 'jsonrpc' ) if defined $cfg->get('api_key_file');
    open my $fh, '<', $cfg->get('password_file') or die "cannot read the password file: $!";
    chomp( my $pw = <$fh> );
    return Odoo::Client->new( %o, password => $pw, transport => 'jsonrpc' );
}
my $odoo   = odoo_for($admin);
my $series = $odoo->server_series;
plan skip_all => "the helpdesk pack is probed on 16 and 18, this is $series" if $series != 16 && $series != 18;
my $mods = { map { $_->{name} => 1 } @{ $odoo->model('ir.module.module')->search_read( [ [ 'state', '=', 'installed' ], [ 'name', 'like', 'helpdesk_mgmt' ] ], ['name'] ) } };
plan skip_all => 'helpdesk_mgmt, helpdesk_mgmt_sla and helpdesk_mgmt_stage_validation must be installed' if grep { !$mods->{$_} } qw(helpdesk_mgmt helpdesk_mgmt_sla helpdesk_mgmt_stage_validation);
ok( $odoo->uid, "signed in on Odoo $series" );
diag "series $series, tmp $tmp";
my $stamp = 'HD' . substr( time, -6 );

my $n = 0;
sub ctx_for ($cfg) { Odoo::Ops::Trail->reset; return Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%03d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'live-helpdesk' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir );
}
sub admin_cfg (%o) {
    return Odoo::Ops::Config->new( ( map { $_ => $admin->get($_) } grep { defined $admin->get($_) } qw(url db login credential password_file api_key_file transport ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs", allow_writes => 1, approval => 'none', actor => 'live-helpdesk', cache => 0, %o );
}
mkdir "$tmp/runs";
sub actx () { ctx_for( admin_cfg() ) }
sub held ($plan) { [ grep { $_->{action} eq 'hold' } @{ $plan->changes } ] }
sub bucket_of ($plan) { join ',', map { "$_->{bucket}" } grep { $_->{action} ne 'skip' || 1 } @{ $plan->changes } }

# ---- the mail catcher: an outgoing server that points at it, made for the run when the instance has none ------------------
my $catcher = $admin->get('mailcatcher') // $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 10 );
my ( $catcher_up, $server ) = Odoo::Test::HelpdeskMail::prepare( $odoo, $catcher, $stamp );
my $tpl_ok = Odoo::Test::HelpdeskMail::template_mail_can_go($odoo);
diag 'the company has no email and the instance sets no mail.catchall.domain and mail.default.from: Odoo leaves a stage template\'s mail in state exception, so its catcher checks are skipped' if $catcher_up && !$tpl_ok;
diag 'the mail catcher does not answer: mail goes to a refusing server and the catcher checks are skipped' if !$catcher_up;
sub caught_mail ( $to, %o ) {
    return () if !$catcher_up;
    my $json = JSON::PP->new;
    for ( 1 .. ( $o{wait} // 12 ) ) {
        my $res = $http->get( "$catcher/api/v1/search?query=" . ( "to:$to" =~ s/([^A-Za-z0-9._~-])/sprintf '%%%02X', ord $1/ger ) );
        if ( $res->{success} ) {
            my @m = grep { !defined $o{subject} || ( $_->{Subject} // '' ) =~ $o{subject} } @{ $json->decode( $res->{content} )->{messages} // [] };
            return @m if @m;
        }
        select undef, undef, undef, 0.5;
    }
    return ();
}
my @mail_ids;

# ---- the world: a team with a member, a category, tags, a validating stage, an SLA rule, a stamped customer ---------------
my $gid = sub ($x) { $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ 'helpdesk_mgmt', $x ] )->[1] };
my $op_login = lc("$stamp-op") . '@hd.example';
my $op_user = $odoo->model('res.users')->create( { name => "$stamp Operator", login => $op_login, email => $op_login, groups_id => [ [ 6, 0, [ $gid->('group_helpdesk_user') ] ] ] }, context => { no_reset_password => 1 } );
my $team = $odoo->model('helpdesk.ticket.team')->create( { name => "$stamp Support", use_sla => $T, user_ids => [ [ 6, 0, [$op_user] ] ] } );
my $team2 = $odoo->model('helpdesk.ticket.team')->create( { name => "$stamp Billing" } );
my $cat   = $odoo->model('helpdesk.ticket.category')->create( { name => "$stamp Hardware" } );
my $tag1  = $odoo->model('helpdesk.ticket.tag')->create( { name => "$stamp urgent" } );
my $tag2  = $odoo->model('helpdesk.ticket.tag')->create( { name => "$stamp printer" } );
my %stage = map { $_->{name} => $_->{id} } @{ $odoo->model('helpdesk.ticket.stage')->search_read( [], ['name'] ) };
my @fields = map { $odoo->model('ir.model.fields')->search( [ [ 'model', '=', 'helpdesk.ticket' ], [ 'name', '=', $_ ] ], limit => 1 )->[0] } qw(category_id tag_ids);
my $vstage = $odoo->model('helpdesk.ticket.stage')->create( { name => "$stamp Checked", sequence => 90, validate_field_ids => [ [ 6, 0, \@fields ] ] } );
my $sla_vals = $series == 16 ? { stage_ids => [] } : { stage_id => $stage{Done} };
my $sla = $odoo->model('helpdesk.sla')->create( { name => "$stamp 4h", team_ids => [ [ 6, 0, [$team] ] ], hours => 4, days => 0, %$sla_vals } );
my $cust_email = lc("cust.$stamp") . '@hd.example';
my $cust = $odoo->model('res.partner')->create( { name => "$stamp Customer", email => $cust_email } );
ok( $team && $vstage && $sla && $cust, "a stamped team, a member, a category, two tags, a stage that requires Category and Tags, an SLA rule of 4 hours and a customer made on $series" );
# the helpdesk service login (User: Team tickets) is a member of the teams the test makes, as the live setup has it
my $hd_dir = $ENV{ODOO_OOM_HD_DIR} // '';
my ( $svc_cfg, $svc_uid );
if ( -r "$hd_dir/ops-hd$series-svc.conf" ) {
    my $c = Odoo::Ops::Config->load("$hd_dir/ops-hd$series-svc.conf");
    if ( ( $c->get('url') // '' ) eq ( $admin->get('url') // '' ) && ( $c->get('db') // '' ) eq ( $admin->get('db') // '' ) ) {
        $svc_cfg = $c;
        $svc_uid = Odoo::Test::HelpdeskMail::add_member( $odoo, $c->get('login'), $team, $team2 );
    }
}
my @made_tickets;
my ( $ack_stage, $team_ack );

# ---- the reads of the reference lists ---------------------------------------------------------------------------------
{
    my $ctx = actx();
    my $t = run_op( $ctx, 'helpdesk.teams', text => $stamp );
    is( $t->{count}, 2, 'helpdesk.teams finds the two stamped teams' );
    my ($row) = grep { $_->{id} == $team } @{ $t->{rows} };
    is_deeply( [ sort map { $_->{name} } @{ $row->{members} } ], [ sort "$stamp Operator", ( $svc_uid ? $odoo->model('res.users')->read_one( $svc_uid, ['name'] )->{name} : () ) ], '... the members of the team are named (the service login is one)' );
    is( $row->{use_sla}, 1, '... use_sla reads' );
    ok( defined $row->{calendar}, '... so does the working-hours calendar' );
    my $s = run_op( $ctx, 'helpdesk.stages', team => "$stamp Support" );
    my %by = map { $_->{name} => $_ } @{ $s->{rows} };
    ok( $by{Done}{closed} && $by{Done}{close_from_portal} && $by{Done}{template}, '... helpdesk.stages: Done is closed, may be closed from the portal and mails a template' );
    ok( !$by{Rejected}{close_from_portal}, '... Rejected is not closable from the portal' );
    is_deeply( [ map { $_->{label} } @{ $by{"$stamp Checked"}{requires} } ], [ 'Category', 'Tags' ], '... the validating stage lists the fields it requires, with their labels' );
    my $all = run_op( $ctx, 'helpdesk.stages' );
    cmp_ok( $all->{count}, '>=', $s->{count}, '... without a team, every stage' );
    my $c = run_op( $ctx, 'helpdesk.categories', text => $stamp );
    is( $c->{rows}[0]{name}, "$stamp Hardware", 'helpdesk.categories finds the stamped category' );
    my $g = run_op( $ctx, 'helpdesk.tags', text => $stamp );
    is( $g->{count}, 2, 'helpdesk.tags finds the two tags' );
    my $e = caught { run_op( $ctx, 'helpdesk.stages', team => "$stamp no such team" ) };
    is( code_of($e), 'refused/unknown-record', 'a team that does not exist is refused by name' );
    like( msg($e), qr/team '\Q$stamp\E no such team'/, '... naming it' );
}

# ---- create a ticket with a file ----------------------------------------------------------------------------------------
my ( $tid, $tnum );
{
    my $ctx  = actx();
    my $bytes = "hello from the stamped file $stamp\n";
    my $plan = run_op( $ctx, 'helpdesk.create', title => "$stamp Printer jams", description => "Tray 2 jams\nsee the file", partner => "cust.$stamp\@hd.example",
        team => "$stamp Support", category => "$stamp Hardware", tags => [ "$stamp urgent", "$stamp printer" ], priority => 'High',
        channel => 'Phone', files => [ { name => "$stamp.txt", bytes => $bytes, mimetype => 'text/plain' } ] );
    is_deeply( $plan->buckets, { create => 1, attach => 1 }, 'helpdesk.create plans a ticket and its file' );
    is_deeply( held($plan), [], '... nothing held' );
    my ( $res, $dir ) = apply( $ctx, $plan );
    ok( $res->ok, '... the plan applies' ) or diag explain $res->to_hash;
    ($tid) = @{ $res->to_hash->{created}{'helpdesk.ticket'} // [] };
    push @made_tickets, $tid;
    my $row = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(number name partner_id team_id category_id tag_ids priority channel_id stage_id partner_email partner_name)] );
    $tnum = $row->{number};
    like( $tnum, qr/\AHT\d{5}\z/, "... Odoo gave it a number ($tnum)" );
    is( $row->{partner_id}[0], $cust, '... the customer is the ticket\'s partner' );
    is( $row->{partner_email}, $cust_email, '... and the address is on the ticket' );
    is( $row->{team_id}[0], $team, '... the team' );
    is( $row->{priority}, '2', '... priority High is the value 2' );
    is( $row->{channel_id}[1], 'Phone', '... the channel' );
    is( scalar @{ $row->{tag_ids} }, 2, '... the two tags' );
    my $att = $odoo->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $tid ] ], [ 'name', 'file_size' ] );
    is_deeply( [ map { "$_->{name}:$_->{file_size}" } @$att ], [ "$stamp.txt:" . length $bytes ], '... the file is on the ticket, byte for byte its size' );
    my ($made) = grep { ( $_->{model} // '' ) eq 'helpdesk.ticket' } @{ $res->to_hash->{custom} // $res->to_hash->{changes} // [] };
    my ( undef, $entries ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
    my ($e1) = grep { ( $_->{model} // '' ) eq 'helpdesk.ticket' } @$entries;
    like( join( ' ', map { ref $_ ? '' : $_ } grep { defined } values %{ $e1->{returned} // $e1->{after} // {} } ), qr/\Q$tnum\E/, '... the journal reads the ticket back with its number' );
    # an unknown team is held, naming it
    my $hold = run_op( $ctx, 'helpdesk.create', title => 'x', description => 'y', team => "$stamp no team" );
    is( held($hold)->[0]{bucket}, 'unknown-team', 'a ticket for a team that does not exist is held unknown-team' );
    like( held($hold)->[0]{reason}, qr/no team/, '... with the cause' );
    my $m = run_op( $ctx, 'helpdesk.create', title => 'x', description => 'y', team => "$stamp Support", user => 'admin' );
    is( held($m)->[0]{bucket}, 'not-a-member', 'a user who is not in the team is held not-a-member' );
    like( held($m)->[0]{reason}, qr/\Q$stamp\E Operator/, '... naming the team\'s members' );
    # an unknown sender keeps its name and address
    my $s = run_op( $ctx, 'helpdesk.create', title => "$stamp Unknown sender", description => 'who am I', sender_email => "una.$stamp\@hd.example", sender_name => "Una $stamp", team => "$stamp Support" );
    my ( $sres ) = apply( $ctx, $s );
    my ($sid) = @{ $sres->to_hash->{created}{'helpdesk.ticket'} // [] };
    push @made_tickets, $sid;
    my $sr = $odoo->model('helpdesk.ticket')->read_one( $sid, [qw(partner_id partner_name partner_email)] );
    ok( !$sr->{partner_id} && $sr->{partner_name} eq "Una $stamp" && $sr->{partner_email} eq "una.$stamp\@hd.example", 'a sender Odoo knows no partner for keeps the name and the address, with no partner' );
}

# ---- read: tickets, ticket ------------------------------------------------------------------------------------------------
{
    my $ctx = actx();
    my $r = run_op( $ctx, 'helpdesk.tickets', text => $stamp, order => 'oldest' );
    is( $r->{total}, 2, 'helpdesk.tickets finds the two stamped tickets by text' );
    is( $r->{rows}[0]{number}, $tnum, '... oldest first' );
    is_deeply( [ sort @{ $r->{rows}[0]{tags} } ], [ "$stamp printer", "$stamp urgent" ], '... tags by name' );
    is( $r->{rows}[0]{priority_name}, 'High', '... the priority label' );
    is( run_op( $ctx, 'helpdesk.tickets', team => "$stamp Support", state => 'open', priority => 'High' )->{total}, 1, '... team, state and priority filters' );
    is( run_op( $ctx, 'helpdesk.tickets', partner => $cust_email )->{total}, 1, '... by partner email' );
    is( run_op( $ctx, 'helpdesk.tickets', text => $stamp, limit => 1, offset => 1 )->{count}, 1, '... a page of one' );
    is( run_op( $ctx, 'helpdesk.tickets', tag => "$stamp urgent" )->{total}, 1, '... by tag' );
    my $e = caught { run_op( $ctx, 'helpdesk.tickets', stage => "$stamp no stage" ) };
    is( code_of($e), 'refused/unknown-record', '... a stage that does not exist is refused by name' );
    my $t = run_op( $ctx, 'helpdesk.ticket', ticket => $tnum )->{rows}[0];
    is( $t->{number}, $tnum, 'helpdesk.ticket reads one by its number' );
    like( $t->{description_text}, qr/Tray 2 jams\nsee the file|Tray 2 jams\s*see the file/, '... the description as text' );
    is( scalar @{ $t->{attachments} }, 1, '... the file' );
    is( $t->{attachments}[0]{name}, "$stamp.txt", '... named' );
    ok( scalar @{ $t->{messages} } >= 1, '... and the conversation starts with what Odoo recorded' );
    my $gone = caught { run_op( $ctx, 'helpdesk.ticket', ticket => 'HT99999999' ) };
    is( code_of($gone), 'refused/unknown-record', 'a ticket that is not there is refused unknown-ticket' );
}

# ---- update, assign -------------------------------------------------------------------------------------------------------
{
    my $ctx = actx();
    my $plan = run_op( $ctx, 'helpdesk.update', ticket => $tnum, priority => 'Very High', title => "$stamp Printer jams badly" );
    is_deeply( $plan->buckets, { update => 1 }, 'helpdesk.update plans the changed fields' );
    my ($res) = apply( $ctx, $plan );
    ok( $res->ok, '... applies' );
    my $r = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(priority name)] );
    is_deeply( [ $r->{priority}, $r->{name} ], [ '3', "$stamp Printer jams badly" ], '... Odoo holds the new values' );
    is_deeply( run_op( $ctx, 'helpdesk.update', ticket => $tnum, priority => '3' )->buckets, { unchanged => 1 }, '... a second plan finds nothing to change' );
    # the before-image: a plan made, then the ticket changed by another, is refused stale at apply
    my $stale = run_op( $ctx, 'helpdesk.update', ticket => $tnum, priority => 'Low' );
    $odoo->model('helpdesk.ticket')->write( [$tid], { priority => '2' } );
    my ($sres) = eval { apply( $ctx, $stale ) };
    ok( !$sres || !$sres->ok, 'a plan made before another change to the ticket is refused at apply (the before-image)' );
    is( $odoo->model('helpdesk.ticket')->read_one( $tid, ['priority'] )->{priority}, '2', '... and the other change stands' );
    my $bad = run_op( $ctx, 'helpdesk.update', ticket => $tnum, priority => 'Urgentest' );
    is( held($bad)->[0]{bucket}, 'invalid', 'a priority Odoo has not is held' );
    my $nt = run_op( $ctx, 'helpdesk.update', ticket => $tnum, tags => ["$stamp no tag"] );
    is( held($nt)->[0]{bucket}, 'unknown-tag', 'a tag that does not exist is held' );

    my $unk = run_op( $ctx, 'helpdesk.assign', ticket => $tnum, user => 'nobody.like.that' );
    is( held($unk)->[0]{bucket}, 'unknown-user', 'helpdesk.assign holds an unknown user' );
    my $non = run_op( $ctx, 'helpdesk.assign', ticket => $tnum, user => 'admin' );
    is( held($non)->[0]{bucket}, 'not-a-member', '... and a user who is not in the team, naming them' );
    like( held($non)->[0]{reason}, qr/admin.*\Q$stamp\E Support.*\Q$stamp\E Operator/s, '... and the team and its members' );
    my $ok = run_op( $ctx, 'helpdesk.assign', ticket => $tnum, user => $op_login );
    my ($ares) = apply( $ctx, $ok );
    ok( $ares->ok, '... a member is assigned' );
    my $r2 = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(user_id assigned_date)] );
    is( $r2->{user_id}[0], $op_user, '... Odoo holds the user' );
    ok( $r2->{assigned_date}, '... and set assigned_date' );
    is_deeply( run_op( $ctx, 'helpdesk.assign', ticket => $tnum, user => $op_login )->buckets, { unchanged => 1 }, '... a second plan is unchanged' );
    my ($ures) = apply( $ctx, run_op( $ctx, 'helpdesk.assign', ticket => $tnum, unassign => 1 ) );
    ok( $ures->ok && !$odoo->model('helpdesk.ticket')->read_one( $tid, ['user_id'] )->{user_id}, '... unassign clears the user' );
    apply( $ctx, run_op( $ctx, 'helpdesk.assign', ticket => $tnum, user => $op_login ) );
}

# ---- reply, note -----------------------------------------------------------------------------------------------------------
{
    my $ctx = actx();
    my $plan = run_op( $ctx, 'helpdesk.reply', ticket => $tnum, body => "We are sending a new tray $stamp", files => [ { name => "$stamp-reply.txt", bytes => "reply file\n" } ] );
    my ( $res, $dir ) = apply( $ctx, $plan );
    ok( $res->ok, 'helpdesk.reply applies' ) or diag explain $res->to_hash;
    my $mid = $res->to_hash->{custom}[0]{returned}{message_id};
    my $m = $odoo->model('mail.message')->read_one( $mid, [qw(subtype_id message_type partner_ids attachment_ids body)] );
    is( $m->{subtype_id}[1], 'Discussions', '... the message has the comment subtype' );
    ok( scalar( grep { $_ == $cust } @{ $m->{partner_ids} } ), '... and names the customer as a recipient' );
    is( scalar @{ $m->{attachment_ids} }, 1, '... the file is on the message' );
    like( $m->{body}, qr/<p>We are sending a new tray \Q$stamp\E<\/p>/, '... the body is a paragraph, not escaped markup' );
    my ($mail) = caught_mail( $cust_email, subject => qr/\Q$tnum\E|Printer jams/ );
    ok( $mail, '... the mail reaches the catcher' ) if $catcher_up;
    push @mail_ids, map { $_->{ID} } caught_mail( $cust_email, wait => 1 ) if $catcher_up;
    my ( undef, $entries ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} );
    my $undo = Odoo::Ops::Runner->revert_plan( actx(), "$dir/journal.jsonl" );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'the revert holds the message irreversible' ) or diag explain $undo->buckets;
    # a note: no mail to the customer
    my $before = scalar caught_mail( $cust_email, wait => 1 );
    my $np = run_op( $ctx, 'helpdesk.note', ticket => $tnum, body => "internal: ring the customer back $stamp" );
    my ($nres) = apply( $ctx, $np );
    ok( $nres->ok, 'helpdesk.note applies' ) or diag explain $nres->to_hash;
    my $notes = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $tid ], [ 'body', 'like', 'ring the customer back' ] ], [ 'subtype_id', 'partner_ids' ] );
    is( $notes->[0]{subtype_id}[1], 'Note', '... the subtype is Note' );
    is( scalar @{ $notes->[0]{partner_ids} }, 0, '... no recipient' );
    if ($catcher_up) { select undef, undef, undef, 2; is( scalar caught_mail( $cust_email, wait => 1 ), $before, '... and the customer got no mail' ) }
    my $t = run_op( $ctx, 'helpdesk.ticket', ticket => $tnum )->{rows}[0];
    my %kind = map { $_->{kind} => 1 } @{ $t->{messages} };
    ok( $kind{reply} && $kind{note}, 'helpdesk.ticket tells a reply from a note in the conversation' );
    my ($reply) = grep { $_->{kind} eq 'reply' } @{ $t->{messages} };
    is_deeply( $reply->{attachments}, ["$stamp-reply.txt"], '... and names the reply\'s file' );
    my $empty = run_op( $ctx, 'helpdesk.reply', ticket => $tnum );
    is( held($empty)->[0]{bucket}, 'invalid', 'a reply with no body and no file is held' );
}

# ---- the first stage at create: an operator-made ticket gets the stage's acknowledgement ----------------------------------------
{
    # a first stage of a team of its own that mails a template (the stock first stage has none), so the operator's ticket has an acknowledgement to send
    $team_ack = $odoo->model("helpdesk.ticket.team")->create( { name => "$stamp Ackdesk" } );
    my $ack_tpl = $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ 'helpdesk_mgmt', 'changed_stage_template' ] )->[1];
    $ack_stage = $odoo->model('helpdesk.ticket.stage')->create( { name => "$stamp Received", sequence => 0, team_ids => [ [ 6, 0, [$team_ack] ] ], mail_template_id => $ack_tpl } );
    my $ctx = actx();
    my $mail0 = $catcher_up ? scalar Odoo::Test::HelpdeskMail::mail_to( $catcher, $cust_email ) : 0;
    my $plan = run_op( $ctx, 'helpdesk.create', title => "$stamp Acknowledged", description => 'the first stage is sent in the create', partner => $cust_email, team => "$stamp Ackdesk" );
    my ($pc) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    is( $pc->{vals}{stage_id}, $ack_stage, 'helpdesk.create sends the team\'s first stage in the create' );
    like( $pc->{reason}, qr/Odoo mails the template '[^']+' to the customer \(the portal's acknowledgement\)/, '... and the plan says Odoo mails the stage\'s template' );
    my ( $res, $dir ) = apply( $ctx, $plan );
    ok( $res->ok, '... applies' ) or diag explain $res->to_hash;
    my ($aid) = @{ $res->to_hash->{created}{'helpdesk.ticket'} // [] };
    push @made_tickets, $aid;
    is( $odoo->model('helpdesk.ticket')->read_one( $aid, ['stage_id'] )->{stage_id}[0], $ack_stage, '... Odoo made the ticket in that stage' );
    if ( $catcher_up && $tpl_ok ) {
        my @ack = Odoo::Test::HelpdeskMail::mail_to( $catcher, $cust_email, after => $mail0, wait => 40 );
        cmp_ok( Odoo::Test::HelpdeskMail::mail_count( $catcher, $cust_email ), '>', $mail0, '... the acknowledgement reaches the mail catcher (subject: ' . ( $ack[0]{Subject} // '' ) . ')' );
        push @mail_ids, map { $_->{ID} } @ack;
    }
    # a stage the caller names is used instead of the first
    my $np = run_op( $ctx, 'helpdesk.create', title => "$stamp Named stage", description => 'x', team => "$stamp Ackdesk", stage => 'Done' );
    is( ( grep { $_->{action} eq 'custom' } @{ $np->changes } )[0]{vals}{stage_id}, $stage{Done}, 'a stage named by the caller is sent instead' );
}

# ---- stage validation, close, reopen ----------------------------------------------------------------------------------------
{
    my $ctx = actx();
    # clear the category and tags so the validating stage's rule has something to say
    apply( $ctx, run_op( $ctx, 'helpdesk.update', ticket => $tnum, category => '', tags => [] ) );
    my $r = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(category_id tag_ids)] );
    ok( !$r->{category_id} && !@{ $r->{tag_ids} }, 'helpdesk.update clears the category and the tags' );
    my $plan = run_op( $ctx, 'helpdesk.stage', ticket => $tnum, stage => "$stamp Checked" );
    my $h = held($plan)->[0];
    is( $h->{bucket}, 'missing-fields', 'helpdesk.stage holds a move to a stage whose fields are empty' );
    like( $h->{reason}, qr/can't be moved to the stage \Q$stamp\E Checked until the following fields are set: Category, Tags\./, '... in the module\'s words, naming the fields' );
    # Odoo's own refusal says the same
    my $e = caught { $odoo->model('helpdesk.ticket')->write( [$tid], { stage_id => $vstage } ) };
    my ($odoo_fields) = msg($e) =~ /following fields are set: ([^.]+)\./;
    like( $h->{reason}, qr/\Q$odoo_fields\E/, '... the same fields Odoo itself names when the write is made' );
    is( $odoo->model('helpdesk.ticket')->read_one( $tid, ['stage_id'] )->{stage_id}[0], $stage{New}, '... and the ticket did not move' );
    apply( $ctx, run_op( $ctx, 'helpdesk.update', ticket => $tnum, category => "$stamp Hardware", tags => [ "$stamp urgent" ] ) );
    my $ok = run_op( $ctx, 'helpdesk.stage', ticket => $tnum, stage => "$stamp Checked" );
    is_deeply( $ok->buckets, { stage => 1 }, 'with the fields set the move is planned' );
    my ($sres) = apply( $ctx, $ok );
    ok( $sres->ok, '... and applies' );
    is( $odoo->model('helpdesk.ticket')->read_one( $tid, ['stage_id'] )->{stage_id}[0], $vstage, '... Odoo holds the stage' );
    is_deeply( run_op( $ctx, 'helpdesk.stage', ticket => $tnum, stage => "$stamp Checked" )->buckets, { unchanged => 1 }, '... a second plan is unchanged' );
    is( held( run_op( $ctx, 'helpdesk.stage', ticket => $tnum, stage => 'No such stage' ) )->[0]{bucket}, 'unknown-stage', 'an unknown stage is held' );

    # close: the first closed stage; Odoo mails the template to the customer
    my $mails0 = scalar @{ $odoo->model('mail.mail')->search( [ [ 'model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $tid ] ] ) };
    my $cm0 = $catcher_up ? scalar Odoo::Test::HelpdeskMail::mail_to( $catcher, $cust_email ) : 0;
    my $cp = run_op( $ctx, 'helpdesk.close', ticket => $tnum );
    is_deeply( $cp->buckets, { close => 1 }, 'helpdesk.close plans the move to a closed stage' );
    like( ( grep { $_->{action} eq 'write' } @{ $cp->changes } )[0]{reason} // '', qr/mails the template/, '... and says Odoo mails the stage\'s template' );
    my ( $cres, $cdir ) = apply( $ctx, $cp );
    ok( $cres->ok, '... applies' );
    my $c = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(stage_id closed closed_date)] );
    is_deeply( [ $c->{stage_id}[1], $c->{closed} ? 1 : 0 ], [ 'Done', 1 ], '... Odoo holds a closed stage (Done)' );
    ok( $c->{closed_date}, '... and closed_date' );
    my $mails1 = scalar @{ $odoo->model('mail.mail')->search( [ [ 'model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $tid ] ] ) };
    cmp_ok( $mails1, '>', $mails0, '... the stage\'s email went to the customer (a mail.mail made)' );
    if ($catcher_up && $tpl_ok) {
        my @cm = Odoo::Test::HelpdeskMail::mail_to( $catcher, $cust_email, after => $cm0, wait => 40 );
        cmp_ok( Odoo::Test::HelpdeskMail::mail_count( $catcher, $cust_email ), '>', $cm0, '... and the close email reached the mail catcher (the customer\'s address)' );
        push @mail_ids, map { $_->{ID} } @cm;
    }
    is_deeply( run_op( $ctx, 'helpdesk.close', ticket => $tnum )->buckets, { unchanged => 1 }, '... closing again is unchanged' );
    my $re = run_op( $ctx, 'helpdesk.reopen', ticket => $tnum );
    is_deeply( $re->buckets, { reopen => 1 }, 'helpdesk.reopen plans the move back' );
    my ($rres) = apply( $ctx, $re );
    my $o = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(stage_id closed closed_date)] );
    is_deeply( [ $o->{stage_id}[1], $o->{closed} ? 1 : 0 ], [ 'New', 0 ], '... the ticket is in the team\'s first open stage' );
    is( $o->{closed_date}, $c->{closed_date}, '... and Odoo left closed_date as it was' );
    my $wrong = run_op( $ctx, 'helpdesk.close', ticket => $tnum, stage => 'In Progress' );
    is( held($wrong)->[0]{bucket}, 'wrong-stage', 'a close to an open stage is held wrong-stage' );
    # the revert of a close puts the stage back
    my $c2 = run_op( $ctx, 'helpdesk.close', ticket => $tnum, stage => 'Cancelled' );
    my ( $c2res, $c2dir ) = apply( $ctx, $c2 );
    ok( $c2res->ok, 'closing to a named stage' );
    my $undo = Odoo::Ops::Runner->revert_plan( actx(), "$c2dir/journal.jsonl" );
    my ($ures) = apply( $ctx, $undo );
    is( $odoo->model('helpdesk.ticket')->read_one( $tid, ['stage_id'] )->{stage_id}[1], 'New', 'the revert of the close puts the stage back' );
}

# ---- a change of team: what the series does with the stage and the user ---------------------------------------------------------
{
    my $ctx = actx();
    apply( $ctx, run_op( $ctx, 'helpdesk.stage', ticket => $tnum, stage => 'In Progress' ) );
    apply( $ctx, run_op( $ctx, 'helpdesk.assign', ticket => $tnum, user => $op_login ) );
    my $plan = run_op( $ctx, 'helpdesk.update', ticket => $tnum, team => "$stamp Billing" );
    ok( ( $plan->effects->{'helpdesk.ticket'} // [] )->[0], 'the plan of a team change carries the effects of the series' ) or diag explain $plan->effects;
    my ($res) = apply( $ctx, $plan );
    ok( $res->ok, 'helpdesk.update moves the ticket to another team' );
    my $r = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(stage_id user_id team_id)] );
    if ( $series == 16 ) {
        is( $r->{stage_id}[1], 'New', '16: the stage is computed from the team: the ticket is back in the new team\'s first stage' );
        is( $r->{user_id}[0], $op_user, '16: and the user stays, though not in the new team' );
    }
    else {
        is( $r->{stage_id}[1], 'In Progress', '18: the stage stays' );
        ok( !$r->{user_id}, '18: a user who is not in the new team is removed' );
    }
    apply( $ctx, run_op( $ctx, 'helpdesk.update', ticket => $tnum, team => "$stamp Support" ) );
    apply( $ctx, run_op( $ctx, 'helpdesk.stage', ticket => $tnum, stage => 'New' ) );
}

# ---- the SLA, read against the rule------------------------------------------------------------------------------------------
{
    my $ctx = actx();
    if ( $series == 16 ) {
        my $t0 = $odoo->model('helpdesk.ticket')->read_one( $tid, [ 'sla_deadline', 'create_date' ] );
        my $before = $t0->{sla_deadline};
        # the SLA cron (every 5 minutes on 16) may have run since the ticket was made: then the deadline is its work
        my ($cron) = @{ $odoo->model('ir.cron')->search_read( [ [ 'code', 'like', 'check_sla' ] ], ['lastcall'] ) };
        my $cron_ran = $cron && $cron->{lastcall} && $cron->{lastcall} ge $t0->{create_date};
        ok( !$before || $cron_ran, '16: a ticket made after its rule holds no deadline until the cron runs' )
            or diag "deadline $before, ticket made $t0->{create_date}, cron last ran " . ( $cron ? $cron->{lastcall} // 'never' : 'not found' );
        diag "16: the SLA cron ran after the ticket was made ($cron->{lastcall}), so the deadline is already set" if $before && $cron_ran;
        my $plan = run_op( $ctx, 'core.action', model => 'helpdesk.sla', method => 'check_sla' );
        my ($res) = apply( $ctx, $plan );
        ok( $res->ok, '16: core.action helpdesk.sla check_sla (the cron body) applies' ) or diag explain $res->to_hash;
    }
    else {
        my ($res) = apply( $ctx, run_op( $ctx, 'core.action', model => 'helpdesk.ticket', record => $tid, method => 'refresh_sla' ) );
        ok( $res->ok, '18: core.action refresh_sla makes the ticket\'s SLA row' ) or diag explain $res->to_hash;
    }
    my $row = $odoo->model('helpdesk.ticket')->read_one( $tid, [qw(sla_deadline sla_expired create_date)] );
    ok( $row->{sla_deadline}, 'the ticket holds an SLA deadline' );
    my $t = run_op( $ctx, 'helpdesk.ticket', ticket => $tnum )->{rows}[0];
    is( $t->{sla}{deadline}, $row->{sla_deadline}, 'helpdesk.ticket reports the deadline Odoo holds' );
    is( $t->{sla}{expired}, $row->{sla_expired} ? 1 : 0, '... and whether it expired' );
    my ( $cd, $dd ) = map { my @p = $_ =~ /(\d+)-(\d+)-(\d+) (\d+):(\d+):(\d+)/; require Time::Local; Time::Local::timegm( $p[5], $p[4], $p[3], $p[2], $p[1] - 1, $p[0] ) } @{$row}{qw(create_date sla_deadline)};
    ok( $dd > $cd && $dd - $cd <= 4 * 3600 + 4 * 86400, "... the deadline is after the ticket was made, by 4 working hours (at most 4 hours and a weekend: " . int( ( $dd - $cd ) / 60 ) . ' minutes)' );
    if ( $series == 18 ) {
        is( scalar @{ $t->{sla}{rows} }, 1, '18: the ticket reports its SLA row' );
        is_deeply( [ $t->{sla}{rows}[0]{name}, $t->{sla}{rows}[0]{hours}, $t->{sla}{rows}[0]{state} ], [ "$stamp 4h", 4, 'in_progress' ], '... the rule, its hours and the state' );
        is( $t->{sla}{rows}[0]{deadline}, $row->{sla_deadline}, '... the row\'s deadline is the ticket\'s' );
    }
    my $future = '2999-01-01 00:00:00';
    ok( scalar( grep { $_->{id} == $tid } @{ run_op( $ctx, 'helpdesk.tickets', sla_due_before => $future )->{rows} } ), 'helpdesk.tickets sla_due_before a far date finds the ticket' );
    ok( !scalar( grep { $_->{id} == $tid } @{ run_op( $ctx, 'helpdesk.tickets', sla_due_before => '2000-01-01' )->{rows} } ), '... and an old date does not' );
}

# ---- rows: three tickets made, assigned and moved in one plan each --------------------------------------------------------------
my @rows_ids;
{
    my $ctx = actx();
    my $rows = [ map { { title => "$stamp Row $_", description => "row $_ text", partner => $cust_email, team => "$stamp Support", priority => ( $_ == 2 ? 'Low' : 'Medium' ) } } 1 .. 3 ];
    my $plan = run_op( $ctx, 'helpdesk.create', rows => $rows );
    is_deeply( $plan->buckets, { create => 3 }, 'helpdesk.create rows: a plan of three tickets' );
    my ( $res, $dir ) = apply( $ctx, $plan );
    ok( $res->ok, '... applies' );
    @rows_ids = @{ $res->to_hash->{created}{'helpdesk.ticket'} // [] };
    push @made_tickets, @rows_ids;
    is( scalar @rows_ids, 3, '... three tickets' );
    my @nums = map { $_->{number} } @{ $odoo->model('helpdesk.ticket')->read( \@rows_ids, ['number'] ) };
    my $ap = run_op( $ctx, 'helpdesk.assign', rows => [ map { { ticket => $_, user => $op_login } } @nums ] );
    is_deeply( $ap->buckets, { assign => 3 }, 'helpdesk.assign rows: three tickets to the member in one plan' );
    my ( $ares, $adir ) = apply( $ctx, $ap );
    ok( $ares->ok, '... applies' );
    my $sp = run_op( $ctx, 'helpdesk.stage', rows => [ map { { ticket => $nums[$_], stage => 'In Progress' } } 0 .. 1 ], );
    is_deeply( $sp->buckets, { stage => 2 }, 'helpdesk.stage rows: two tickets to In Progress' );
    my ( $sres, $sdir ) = apply( $ctx, $sp );
    ok( $sres->ok, '... applies' );
    my $up = run_op( $ctx, 'helpdesk.update', rows => [ map { { ticket => $nums[$_], priority => 'High' } } 0 .. 2 ] );
    is_deeply( $up->buckets, { update => 3 }, 'helpdesk.update rows: three tickets' );
    my ( $upres, $updir ) = apply( $ctx, $up );
    ok( $upres->ok, '... applies' );
    is_deeply( [ map { $_->{priority} } @{ $odoo->model('helpdesk.ticket')->read( \@rows_ids, ['priority'] ) } ], [ ('2') x 3 ], '... Odoo holds High on all three' );
    my $mix = run_op( $ctx, 'helpdesk.stage', rows => [ { ticket => $nums[0], stage => "$stamp Checked" }, { ticket => 'HT99999999', stage => 'Done' } ] );
    is_deeply( $mix->buckets, { 'missing-fields' => 1, 'unknown-ticket' => 1 }, 'a rows plan holds what cannot be done, each with its cause' );
    my $both = caught { run_op( $ctx, 'helpdesk.assign', ticket => $nums[0], user => $op_login, rows => [ { ticket => $nums[1], user => $op_login } ] ) };
    is( code_of($both), 'usage/', 'rows and a ticket together are refused' );

    # the revert of the runs, last first: the update, the stage, the assign, then the run that made the three tickets
    my $read = sub { $odoo->model('helpdesk.ticket')->read( \@rows_ids, [qw(priority stage_id user_id)] ) };
    for my $step ( [ update => $updir ], [ stage => $sdir ], [ assign => $adir ] ) {
        my $undo = Odoo::Ops::Runner->revert_plan( actx(), "$step->[1]/journal.jsonl" );
        my ($ures) = eval { apply( $ctx, $undo ) };
        ok( $ures && $ures->ok, "the revert of the $step->[0] run applies" ) or diag explain( $ures ? $ures->to_hash : $@ );
    }
    my $back = $read->();
    is_deeply( [ map { $_->{priority} } @$back ], [ '1', '0', '1' ], '... priorities, stages and users are as they were made' )
        or diag explain $back;
    is_deeply( [ map { $_->{stage_id}[1] } @$back ], [ ('New') x 3 ], '... all three back in New' );
    ok( !grep( { $_->{user_id} && $_->{user_id}[0] == $op_user } @$back ), '... and the member is no longer their user' );
    my $undo = Odoo::Ops::Runner->revert_plan( actx(), "$dir/journal.jsonl" );
    my ($ures) = eval { apply( $ctx, $undo ) };
    ok( $ures && $ures->ok, 'the revert of the run that made the three tickets applies' ) or diag explain( $ures ? $ures->to_hash : $@ );
    is_deeply( [ map { $_->{closed} ? 1 : 0 } @{ $odoo->model('helpdesk.ticket')->read( \@rows_ids, ['closed'] ) } ], [ (1) x 3 ], '... and the tickets are closed, not deleted: the revert of a create never deletes a ticket' );
}

# ---- a helpdesk user's own login (not the administrator) ----------------------------------------------------------------------------
SKIP: {
    my $dir = $ENV{ODOO_OOM_HD_DIR} // '';
    skip 'set ODOO_OOM_HD_DIR (the directory holding ops-hd<series>-svc.conf of this instance) to run the operator-login block', 15 if !-r "$dir/ops-hd$series-svc.conf" || !$svc_uid;
    my $svc = Odoo::Ops::Config->load("$dir/ops-hd$series-svc.conf");
    my $cfg = Odoo::Ops::Config->new( ( map { $_ => $svc->get($_) } grep { defined $svc->get($_) } qw(url db login credential password_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-svc", allow_writes => 1, approval => 'none', actor => 'live-helpdesk:svc', cache => 0 );
    mkdir "$tmp/runs-svc";
    my $ctx = ctx_for($cfg);
    my $r = run_op( $ctx, 'helpdesk.tickets', text => $stamp );
    ok( $r->{total} >= 1, 'a helpdesk user\'s own login reads the tickets (helpdesk.tickets)' );
    my $np = run_op( $ctx, 'helpdesk.note', ticket => $tnum, body => "note by the user's own login $stamp" );
    my ($nres) = apply( $ctx, $np );
    ok( $nres->ok, '... and posts a note as that login' ) or diag explain $nres->to_hash;
    my $m = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $tid ], [ 'body', 'like', "own login $stamp" ] ], ['author_id'] );
    like( $m->[0]{author_id}[1], qr/Helpdesk Service/, '... the note\'s author is that login\'s partner' );
    # the rights: "User: Team tickets" (a member of the teams), not "User"; Odoo refuses it a delete
    my $so = odoo_for($svc);
    my %gx = map { $_ => $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ 'helpdesk_mgmt', $_ ] )->[1] } qw(group_helpdesk_user_team group_helpdesk_user);
    my $sg = $odoo->model('res.users')->read_one( $svc_uid, ['groups_id'] )->{groups_id};
    ok( ( grep { $_ == $gx{group_helpdesk_user_team} } @$sg ) && !( grep { $_ == $gx{group_helpdesk_user} } @$sg ), 'the service login holds "User: Team tickets" and not "User"' );
    my $mine = $so->model('helpdesk.ticket')->search( [ [ 'id', '=', $tid ] ] );
    is_deeply( $mine, [$tid], '... and, a member of the team, sees its tickets (the record rule sees the membership once a group of the user was written)' );
    my $nope = caught { $so->model('helpdesk.ticket')->unlink( [$tid] ) };
    like( msg($nope), qr/not allowed|Access|access/i, '... Odoo refuses it a delete' );
    ok( scalar @{ $odoo->model('helpdesk.ticket')->search( [ [ 'id', '=', $tid ] ] ) }, '... and the ticket is still there' );
    # the record-rule cache: membership added to a team is not seen by the user until a group of the user is written
    my $team3 = $odoo->model('helpdesk.ticket.team')->create( { name => "$stamp Cache" } );
    my $t3 = $odoo->model('helpdesk.ticket')->create( { name => "$stamp Cache ticket", description => '<p>x</p>', team_id => $team3 } );
    $odoo->model('helpdesk.ticket.team')->write( [$team3], { user_ids => [ [ 4, $svc_uid ] ] } );
    my $seen_before = scalar @{ $so->model('helpdesk.ticket')->search( [ [ 'id', '=', $t3 ] ] ) };
    $odoo->model('res.users')->write( [$svc_uid], { groups_id => [ [ 4, $gx{group_helpdesk_user_team} ] ] } );
    my $seen_after = scalar @{ $so->model('helpdesk.ticket')->search( [ [ 'id', '=', $t3 ] ] ) };
    is( $seen_after, 1, 'a member of a team sees its tickets once a group of the user was written' );
    # before the write it depends on the worker that answers: one that has the user's rules cached does not see the new
    # membership, one that has not computes them fresh and does (a pool of several workers gave both, 17 November), so it
    # is recorded, not asserted; what holds everywhere is that the group write makes every worker see it
    diag "FACT record-rule cache on $series: the member saw the team's ticket before the group write: $seen_before (depends on the worker's cache); after: $seen_after";
    $odoo->model('helpdesk.ticket')->unlink( [$t3] );
    $odoo->model('helpdesk.ticket.team')->unlink( [$team3] );
    # a ticket the service login makes: its revert closes it
    my $cp = run_op( $ctx, 'helpdesk.create', title => "$stamp By the service login", description => 'made by the user of the team', team => "$stamp Support" );
    my ( $cres, $cdir ) = apply( $ctx, $cp );
    ok( $cres->ok, 'helpdesk.create as the service login applies' ) or diag explain $cres->to_hash;
    my ($sid) = @{ $cres->to_hash->{created}{'helpdesk.ticket'} // [] };
    push @made_tickets, $sid;
    my $undo = Odoo::Ops::Runner->revert_plan( $ctx, "$cdir/journal.jsonl" );
    is_deeply( $undo->buckets, { 'undo-ticket' => 1 }, '... its revert plans a close of the ticket' );
    like( ( grep { $_->{bucket} eq 'undo-ticket' } @{ $undo->changes } )[0]{reason}, qr/closed stage, not deleted/, '... and says the ticket is closed, not deleted' );
    my ( $ures ) = apply( $ctx, $undo );
    ok( $ures->ok, '... the revert applies as the service login' ) or diag explain $ures->to_hash;
    my $after = $odoo->model('helpdesk.ticket')->read_one( $sid, [qw(stage_id closed)] );
    ok( $after && $after->{closed}, "... the ticket is still there, closed (stage $after->{stage_id}[1])" );
}

# ---- remove what the test made -------------------------------------------------------------------------------------------------------------
{
    my @tk = @{ $odoo->model('helpdesk.ticket')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => $F } ) };
    $odoo->execute_kw( 'helpdesk.ticket', 'unlink', [ \@tk ] ) if @tk;
    my @att = @{ $odoo->model('ir.attachment')->search( [ [ 'name', 'like', $stamp ] ] ) };
    $odoo->execute_kw( 'ir.attachment', 'unlink', [ \@att ] ) if @att;
    my @gone;
    push @gone, eval { $odoo->model('helpdesk.sla')->unlink( [$sla] ); 1 } ? () : 'sla';
    push @gone, eval { $odoo->model('helpdesk.ticket.stage')->unlink( [$vstage] ); 1 } ? () : 'stage';
    push @gone, eval { $odoo->model("helpdesk.ticket.stage")->unlink( [$ack_stage] ); 1 } ? () : "ack stage" if $ack_stage;
    push @gone, eval { $odoo->model('helpdesk.ticket.category')->unlink( [$cat] ); 1 } ? () : 'category';
    push @gone, eval { $odoo->model('helpdesk.ticket.tag')->unlink( [ $tag1, $tag2 ] ); 1 } ? () : 'tags';
    push @gone, eval { $odoo->model('helpdesk.ticket.team')->unlink( [ $team, $team2, ( $team_ack ? $team_ack : () ) ] ); 1 } ? () : 'teams';
    push @gone, eval { $odoo->model('res.partner')->unlink( [ $cust, @{ $odoo->model('res.partner')->search( [ [ 'name', 'like', "Una $stamp" ] ] ) } ] ); 1 } ? () : 'partners';
    eval { $odoo->model('res.users')->write( [$op_user], { active => $F } ); 1 };
    Odoo::Test::HelpdeskMail::remove( $odoo, $server );
    my @mails = @{ $odoo->model('mail.mail')->search( [ [ 'subject', 'like', $stamp ] ] ) };
    eval { $odoo->model('mail.mail')->unlink( \@mails ) } if @mails;
    is_deeply( \@gone, [], 'everything the test made was removed (the operator user is archived)' );
    if ($catcher_up) {
        my @ids = map { $_->{ID} } map { caught_mail( $_, wait => 1 ) } ( $cust_email, "una.$stamp\@hd.example" );
        $http->request( 'DELETE', "$catcher/api/v1/messages", { headers => { 'content-type' => 'application/json' }, content => JSON::PP->new->encode( { IDs => [ grep {defined} @ids, @mail_ids ] } ) } ) if @ids || @mail_ids;
    }
}

done_testing;
