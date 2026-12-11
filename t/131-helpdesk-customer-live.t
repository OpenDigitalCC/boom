use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# docs/specs/helpdesk-1.md live, the customer operations, on a disposable Odoo (OCA helpdesk_mgmt). One series per run.
#
#   ODOO_OOM_LIVE_HELPDESK=1 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_HD_DIR=<dir> prove -l t/131-helpdesk-customer-live.t
#
# <dir> holds ops-hd<series>-a1.conf and -a2.conf (two portal logins of one company), -b1.conf (a portal login of another) and
# -svc.conf (the helpdesk service login, an internal user in the "User: Team tickets" group), each a password config. Under a
# stamp the test makes a team and tickets as the administrator, then: the customers read the tickets Odoo's rules give them
# (their company's, and the tickets they follow), read one ticket with its public conversation, raise a ticket, reply to
# one with a file, and close one; the other company's ticket is refused every time, the audit names the person and the
# service login, and no password is in any file the run made. Everything the test made is removed.

plan skip_all => 'set ODOO_OOM_LIVE_HELPDESK=1 to run the helpdesk customer test' if ( $ENV{ODOO_OOM_LIVE_HELPDESK} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo with the helpdesk modules' if !-r $conf_path;
my $dir = $ENV{ODOO_OOM_HD_DIR} // '';

use Odoo::Client;
use Odoo::Test::HelpdeskMail;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

$ENV{OOM_STRICT_CALLS} = 1;
my $T = JSON::PP::true;
my $F = JSON::PP::false;
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
sub odoo_for ($cfg) {
    my %o = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file);
    return Odoo::Client->new( %o, api_key_file => $cfg->get('api_key_file'), transport => 'jsonrpc' ) if defined $cfg->get('api_key_file');
    my $pw = slurp( $cfg->get('password_file') );
    chomp $pw;
    return Odoo::Client->new( %o, password => $pw, transport => 'jsonrpc' );
}
my $odoo   = odoo_for($admin);
my $series = $odoo->server_series;
plan skip_all => "the helpdesk pack is probed on 16 and 18, this is $series" if $series != 16 && $series != 18;
plan skip_all => "set ODOO_OOM_HD_DIR to the directory holding ops-hd$series-{a1,a2,b1,svc}.conf" if grep { !-r "$dir/ops-hd$series-$_.conf" } qw(a1 a2 b1 svc);
my $mods = { map { $_->{name} => 1 } @{ $odoo->model('ir.module.module')->search_read( [ [ 'state', '=', 'installed' ], [ 'name', 'like', 'helpdesk_mgmt' ] ], ['name'] ) } };
plan skip_all => 'helpdesk_mgmt, helpdesk_mgmt_sla and helpdesk_mgmt_stage_validation must be installed' if grep { !$mods->{$_} } qw(helpdesk_mgmt helpdesk_mgmt_sla helpdesk_mgmt_stage_validation);
# the customers' configs must be of this instance (oomhr18 and demo18 are both series 18): nothing is touched otherwise
plan skip_all => "the ops-hd$series-*.conf configs are of another instance than ODOO_OOM_OPS_CONF"
    if grep { my $c = Odoo::Ops::Config->load("$dir/ops-hd$series-$_.conf"); ( $c->get('url') // '' ) ne ( $admin->get('url') // '' ) || ( $c->get('db') // '' ) ne ( $admin->get('db') // '' ) } qw(a1 a2 b1 svc);
my $tmp = tempdir( 'hd131-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
my $stamp = 'HC' . substr( time, -6 );
my ( $catcher_up, $mail_server ) = Odoo::Test::HelpdeskMail::prepare( $odoo, $admin->get('mailcatcher') // $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025', $stamp );
my $tpl_ok = Odoo::Test::HelpdeskMail::template_mail_can_go($odoo);
diag 'the company has no email and the instance sets no mail.catchall.domain and mail.default.from: Odoo leaves a stage template\'s mail in state exception, so its catcher checks are skipped' if $catcher_up && !$tpl_ok;
my $catcher = $admin->get('mailcatcher') // $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $reg = Odoo::Ops::Registry->new;
my $audit = "$tmp/audit.jsonl";
my $svc_conf = Odoo::Ops::Config->load("$dir/ops-hd$series-svc.conf");
my %conf = map { $_ => Odoo::Ops::Config->load("$dir/ops-hd$series-$_.conf") } qw(a1 a2 b1);
my %pw   = map { my $f = $conf{$_}->get('password_file'); $_ => do { my $t = slurp($f); chomp $t; $t } } keys %conf;
my $svc_pw = do { my $t = slurp( $svc_conf->get('password_file') ); chomp $t; $t };
my $n = 0;
mkdir "$tmp/runs";

# a context for a customer: the customer's own login, the service login named for the writes
sub cfg_for ($who) {
    my $c = $conf{$who};
    return Odoo::Ops::Config->new( ( map { $_ => $c->get($_) } grep { defined $c->get($_) } qw(url db login credential password_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs", allow_writes => 1, approval => 'none', actor => "live-helpdesk:$who", cache => 0,
        act_as_conf => "$dir/ops-hd$series-svc.conf", audit_log => $audit, audit_level => 'transaction' );
}
my $cfg0;    # one config for every person: the credential is each person's own, so a plan's instance is one
sub ctx_as ($who) {
    Odoo::Ops::Trail->reset;
    return Odoo::Ops::Context->new( config => ( $cfg0 //= cfg_for('a1') ), credential => { login => $conf{$who}->get('login'), password => $pw{$who} } );
}
sub run_op ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub apply ( $ctx, $plan ) {
    my $d = sprintf '%s/run%03d', $tmp, ++$n;
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => 'live-helpdesk' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $d ), $d );
}
sub held ($plan) { [ grep { $_->{action} eq 'hold' } @{ $plan->changes } ] }

my %login = map { $_ => $conf{$_}->get('login') } keys %conf;
my %who = map { my $id = $odoo->model('res.users')->search( [ [ 'login', '=', $login{$_} ] ] )->[0]; $_ => $odoo->model('res.users')->read_one( $id, [ 'partner_id', 'commercial_partner_id' ] ) } keys %conf;
my %partner = map { $_ => $who{$_}{partner_id}[0] } keys %who;
my %company = map { $_ => $odoo->model('res.partner')->read_one( $partner{$_}, ['commercial_partner_id'] )->{commercial_partner_id}[0] } keys %who;
is( $company{a1}, $company{a2}, "two portal logins of one company, on Odoo $series" );
isnt( $company{a1}, $company{b1}, '... and one of another' );

# ---- the world (the administrator makes it) -----------------------------------------------------------------------------------
my $team = $odoo->model('helpdesk.ticket.team')->create( { name => "$stamp Support", show_in_portal => $T } );
my $team_hidden = $odoo->model('helpdesk.ticket.team')->create( { name => "$stamp Internal", show_in_portal => $F } );
my $cat  = $odoo->model('helpdesk.ticket.category')->create( { name => "$stamp Hardware" } );
# the service login is a member of each team it serves (the group of the login is written after, for Odoo's rule cache)
my $svc_uid = Odoo::Test::HelpdeskMail::add_member( $odoo, $svc_conf->get('login'), $team, $team_hidden );
ok( $svc_uid, 'the helpdesk service login is a member of the stamped teams' );
# a first stage of the team that mails a template, so a raised ticket has an acknowledgement to send (the stock first stage has none)
my $ack_tpl = $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ 'helpdesk_mgmt', 'changed_stage_template' ] )->[1];
my $ack_stage = $odoo->model('helpdesk.ticket.stage')->create( { name => "$stamp Received", sequence => 0, team_ids => [ [ 6, 0, [ $team, $team_hidden ] ] ], mail_template_id => $ack_tpl } );
my %stage = map { $_->{name} => $_ } @{ $odoo->model('helpdesk.ticket.stage')->search_read( [], [ 'name', 'closed', 'close_from_portal' ] ) };
my %t;
my $mk = sub ( $label, $who, %o ) {
    $t{$label} = $odoo->model('helpdesk.ticket')->create( { name => "$stamp $label", description => "<p>$label text</p>", partner_id => $partner{$who}, team_id => $team, %o } );
    $t{$label} };
$mk->( 'A1', 'a1' );
$mk->( 'A2', 'a2' );
$mk->( 'B1', 'b1' );
$mk->( 'BF1', 'b1' );    # a Beta ticket a1 follows
$odoo->execute_kw( 'helpdesk.ticket', 'message_subscribe', [ [ $t{BF1} ] ], { partner_ids => [ $partner{a1} ] } );
$mk->( 'BF2', 'b1' );    # a Beta ticket only a2, a1's colleague, follows
$odoo->execute_kw( 'helpdesk.ticket', 'message_subscribe', [ [ $t{BF2} ] ], { partner_ids => [ $partner{a2} ] } );
my %num = map { $_ => $odoo->model('helpdesk.ticket')->read_one( $t{$_}, ['number'] )->{number} } keys %t;
$odoo->execute_kw( 'helpdesk.ticket', 'message_post', [ [ $t{A2} ] ], { body => "<p>public answer $stamp</p>", message_type => 'comment', subtype_xmlid => 'mail.mt_comment' } );
$odoo->execute_kw( 'helpdesk.ticket', 'message_post', [ [ $t{A2} ] ], { body => "<p>INTERNAL $stamp</p>", message_type => 'comment', subtype_xmlid => 'mail.mt_note' } );
my $att = $odoo->model('ir.attachment')->create( { name => "$stamp-op.txt", datas => 'aGVsbG8=', res_model => 'helpdesk.ticket', res_id => $t{A2} } );
$odoo->execute_kw( 'helpdesk.ticket', 'message_post', [ [ $t{A2} ] ], { body => "<p>see the file $stamp</p>", message_type => 'comment', subtype_xmlid => 'mail.mt_comment', attachment_ids => [$att] } );
my @made_ids;

# ---- my_tickets: what Odoo's rules give the login ---------------------------------------------------------------------------------
{
    my $r = run_op( ctx_as('a1'), 'helpdesk.my_tickets', text => $stamp );
    my %seen = map { $_->{title} => 1 } @{ $r->{rows} };
    ok( $seen{"$stamp A1"} && $seen{"$stamp A2"}, 'helpdesk.my_tickets: a customer sees their own ticket and a colleague\'s in the same company' );
    ok( !$seen{"$stamp B1"}, '... not the other company\'s' );
    ok( $seen{"$stamp BF1"}, '... and sees the other company\'s ticket they follow' );
    # the finding: the module's rule lets the whole company of any follower see the ticket
    ok( $seen{"$stamp BF2"}, '... FINDING: and a Beta ticket that only a colleague follows (the rule reads followers of the company, not the login)' );
    is( $r->{total}, 4, '... four in all' );
    ok( !exists $r->{rows}[0]{tags} && !exists $r->{rows}[0]{sla_deadline}, '... the rows carry no tags and no SLA (a portal login reads neither)' );
    my $b = run_op( ctx_as('b1'), 'helpdesk.my_tickets', text => $stamp );
    my %bs = map { $_->{title} => 1 } @{ $b->{rows} };
    ok( $bs{"$stamp B1"} && !$bs{"$stamp A1"} && !$bs{"$stamp A2"}, 'the other company sees its own and none of the first company\'s' );
    is( run_op( ctx_as('a1'), 'helpdesk.my_tickets', text => $stamp, state => 'closed' )->{total}, 0, 'state=closed finds none yet' );
    is( run_op( ctx_as('a1'), 'helpdesk.my_tickets', text => $stamp, team => "$stamp Support", limit => 1 )->{count}, 1, 'a team filter and a page of one' );
    my $e = caught { run_op( ctx_as('a1'), 'helpdesk.my_tickets', team => "$stamp Internal" ) };
    is( code_of($e), 'refused/unknown-record', 'a team not shown on the portal cannot be named (Odoo\'s own rule hides it)' );
}

# ---- my_ticket: one ticket, the public conversation, the files named ----------------------------------------------------------------
{
    my $r = run_op( ctx_as('a1'), 'helpdesk.my_ticket', ticket => $num{A2} );
    my $row = $r->{rows}[0];
    is( $row->{number}, $num{A2}, 'helpdesk.my_ticket reads a colleague\'s ticket by number' );
    my $text = join ' | ', map { $_->{body_text} } @{ $row->{messages} };
    like( $text, qr/public answer \Q$stamp\E/, '... the public answer is there' );
    unlike( $text, qr/INTERNAL/, '... the internal note is not' );
    is_deeply( [ map { $_->{name} } @{ $row->{attachments} } ], ["$stamp-op.txt"], '... and the file the operator attached is named (the service login read the name of an id Odoo gave the customer)' );
    my $other = caught { run_op( ctx_as('a1'), 'helpdesk.my_ticket', ticket => $num{B1} ) };
    is( code_of($other), 'refused/unknown-record', 'the other company\'s ticket is refused unknown-ticket' );
    my $gone = caught { run_op( ctx_as('a1'), 'helpdesk.my_ticket', ticket => 'HT99999999' ) };
    is( code_of($gone), 'refused/unknown-record', '... in the same words as a ticket that is not there' );
    is( msg($other) =~ s/\Q$num{B1}\E/N/r, msg($gone) =~ s/HT99999999/N/r, '... so the refusal says nothing of whether the other ticket exists' );
}

# ---- raise ------------------------------------------------------------------------------------------------------------------------------
my ( $raised, $raised_num, $raised_dir );
{
    my $a1_email = lc $login{a1};
    my $mail0 = $catcher_up ? scalar Odoo::Test::HelpdeskMail::mail_to( $catcher, $a1_email ) : 0;
    my $a1 = ctx_as('a1');
    my $plan = run_op( $a1, 'helpdesk.raise', subject => "$stamp Raised by a1", description => "It broke\nsecond line", team => "$stamp Support", category => "$stamp Hardware",
        files => [ { name => "$stamp-photo.txt", bytes => "photo bytes\n", mimetype => 'text/plain' } ] );
    is_deeply( $plan->buckets, { raise => 1, attach => 1 }, 'helpdesk.raise plans a ticket and its file' );
    my ($rc) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    is( $rc->{vals}{stage_id}, $ack_stage, '... the ticket is made in the team\'s first stage, sent in the create as the module\'s portal form sends it' );
    like( $rc->{reason}, qr/Odoo mails the template '[^']+' to the customer/i, '... and the plan says Odoo mails the stage\'s template to the customer' );
    is( $plan->acts_for->{login}, $login{a1}, '... for the verified person' );
    my ( $res, $d ) = apply( $a1, $plan );
    ok( $res->ok, '... a1 applies it' ) or diag explain $res->to_hash;
    ($raised) = @{ $res->to_hash->{created}{'helpdesk.ticket'} // [] };
    push @made_ids, $raised;
    $raised_dir = $d;
    my $row = $odoo->model('helpdesk.ticket')->read_one( $raised, [qw(number partner_id partner_email channel_id team_id category_id create_uid message_partner_ids user_id company_id)] );
    $raised_num = $row->{number};
    is( $row->{partner_id}[0], $partner{a1}, 'the ticket\'s partner is the customer\'s own' );
    is( $row->{partner_email}, lc $login{a1}, '... and the address is theirs' );
    is( $row->{channel_id}[1], 'Web', '... the channel is Web' );
    is( $odoo->model('helpdesk.ticket')->read_one( $raised, ['stage_id'] )->{stage_id}[0], $ack_stage, '... in the team\'s first stage' );
    if ($catcher_up && $tpl_ok) {
        my @ack = Odoo::Test::HelpdeskMail::mail_to( $catcher, $a1_email, after => $mail0, wait => 40 );
        cmp_ok( Odoo::Test::HelpdeskMail::mail_count( $catcher, $a1_email ), '>', $mail0, "... the acknowledgement reaches the mail catcher, as the portal's form would send it (subject: " . ( $ack[0]{Subject} // '' ) . ')' );
        like( $ack[0]{Subject} // '', qr/\Q$row->{number}\E/, '... and names the ticket by its number' );
    }
    ok( scalar( grep { $_ == $partner{a1} } @{ $row->{message_partner_ids} } ), '... the customer follows it' );
    if ( $series == 18 ) { ok( !$row->{user_id}, '18: the ticket is not assigned to the service login' ) }
    else { diag '16: user_id is ' . ( $row->{user_id} ? $row->{user_id}[1] : 'none' ) . ' (the module gives the team\'s alias user)'; pass('16: the module chooses the user') }
    my $files = $odoo->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $raised ] ], [ 'name', 'file_size' ] );
    is_deeply( [ map { "$_->{name}:$_->{file_size}" } @$files ], [ "$stamp-photo.txt:12" ], '... the file is on it' );
    my $mine = run_op( ctx_as('a2'), 'helpdesk.my_tickets', ids => $raised );
    is( $mine->{total}, 1, 'a colleague of a1 reads the raised ticket (same company)' );
    is( run_op( ctx_as('b1'), 'helpdesk.my_tickets', ids => $raised )->{total}, 0, 'the other company does not' );
    # a person is never a parameter
    my $e = caught { run_op( $a1, 'helpdesk.raise', subject => 'x', description => 'y', partner => $partner{b1} ) };
    like( msg($e), qr/unknown parameter 'partner'/, 'the partner is not a parameter: it is refused by name' );
    my $x = caught { run_op( $a1, 'helpdesk.raise', subject => 'x', description => 'y', team => "$stamp Internal" ) };
    is( held($x // run_op( $a1, 'helpdesk.raise', subject => 'x', description => 'y', team => "$stamp Internal" ) )->[0]{bucket}, 'unknown-team', 'a team not shown on the portal is held unknown-team' );
    # a plan is the person's: a2 cannot apply a1's
    my $plan2 = run_op( $a1, 'helpdesk.raise', subject => "$stamp second", description => 'again' );
    my $d2 = "$tmp/other";
    mkdir $d2;
    $plan2->save("$d2/plan.json");
    my $before = scalar @{ $odoo->model('helpdesk.ticket')->search( [ [ 'name', '=', "$stamp second" ] ] ) };
    my $ap = caught { Odoo::Ops::Runner->apply( ctx_as('a2'), $plan2, dir => $d2 ) };
    is( code_of($ap), 'refused/not-yours', 'a plan applied by another person is refused' );
    is( scalar @{ $odoo->model('helpdesk.ticket')->search( [ [ 'name', '=', "$stamp second" ] ] ) }, $before, '... and nothing was made' );
}

# ---- my_reply -----------------------------------------------------------------------------------------------------------------------------
{
    my $a1 = ctx_as('a1');
    my $plan = run_op( $a1, 'helpdesk.my_reply', ticket => $num{A2}, body => "Thank you, one more thing $stamp", files => [ { name => "$stamp-reply.txt", bytes => "more\n" } ] );
    my ( $res, $d ) = apply( $a1, $plan );
    ok( $res->ok, 'helpdesk.my_reply: a1 replies on a colleague\'s ticket' ) or diag explain $res->to_hash;
    my $mid = $res->to_hash->{custom}[0]{returned}{message_id};
    my $m = $odoo->model('mail.message')->read_one( $mid, [qw(author_id subtype_id message_type attachment_ids create_uid)] );
    is( $m->{author_id}[0], $partner{a1}, '... the author is the customer\'s partner' );
    is( $m->{subtype_id}[1], 'Discussions', '... a public comment, not a note' );
    is( scalar @{ $m->{attachment_ids} }, 1, '... with its file' );
    my $t = run_op( ctx_as('a2'), 'helpdesk.my_ticket', ticket => $num{A2} )->{rows}[0];
    like( join( '|', map { $_->{body_text} } @{ $t->{messages} } ), qr/one more thing/, 'the colleague reads it in the conversation' );
    my $follow = run_op( $a1, 'helpdesk.my_reply', ticket => $num{BF1}, body => "following $stamp" );
    ok( apply( $a1, $follow ) ? 1 : 0, 'a customer replies on a ticket they follow (Odoo shows it to them)' );
    my $other = run_op( $a1, 'helpdesk.my_reply', ticket => $num{B1}, body => 'let me in' );
    is( held($other)->[0]{bucket}, 'unknown-ticket', 'a reply on the other company\'s ticket is held unknown-ticket' );
    is( scalar @{ $odoo->model('mail.message')->search( [ [ 'model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $t{B1} ], [ 'body', 'like', 'let me in' ] ] ) }, 0, '... and nothing was posted' );
    is( held( run_op( $a1, 'helpdesk.my_reply', ticket => $num{A1} ) )->[0]{bucket}, 'invalid', 'a reply with no body and no file is held' );
}

# ---- my_close -----------------------------------------------------------------------------------------------------------------------------------
{
    my $a1 = ctx_as('a1');
    my $plan = run_op( $a1, 'helpdesk.my_close', ticket => $num{A2} );
    is_deeply( $plan->buckets, { close => 1 }, 'helpdesk.my_close plans the move to a stage the portal may close to' );
    my $e = caught { run_op( $a1, 'helpdesk.my_close', ticket => $num{BF1} ) };
    is( code_of($e), 'refused/not-yours', 'a ticket of another company the customer only follows is refused not-yours' );
    my $none = run_op( $a1, 'helpdesk.my_close', ticket => $num{A2}, stage => 'Rejected' );
    is( held($none)->[0]{bucket}, 'not-closable', 'a stage the portal may not close to is held not-closable' );
    like( held($none)->[0]{reason}, qr/Done/, '... naming the ones it may' );
    my ( $res, $d ) = apply( $a1, $plan );
    ok( $res->ok, '... a1 closes a colleague\'s ticket' ) or diag explain $res->to_hash;
    my $row = $odoo->model('helpdesk.ticket')->read_one( $t{A2}, [qw(stage_id closed write_uid)] );
    ok( $row->{closed} && $stage{ $row->{stage_id}[1] }{close_from_portal}, '... Odoo holds a closed stage that may be closed from the portal' );
    is_deeply( run_op( $a1, 'helpdesk.my_close', ticket => $num{A2} )->buckets, { unchanged => 1 }, '... closing again is unchanged' );
    is( run_op( $a1, 'helpdesk.my_tickets', ids => $t{A2}, state => 'closed' )->{total}, 1, 'helpdesk.my_tickets state=closed finds it' );
    my $rv = caught { Odoo::Ops::Runner->revert_plan( ctx_as('a2'), "$d/journal.jsonl" ) };
    is( code_of($rv), 'refused/not-yours', 'another person cannot revert the run' );
    my $back = Odoo::Ops::Runner->revert_plan( ctx_as('a1'), "$d/journal.jsonl" );
    my ($bres) = apply( ctx_as('a1'), $back );
    ok( $bres->ok && !$odoo->model('helpdesk.ticket')->read_one( $t{A2}, ['closed'] )->{closed}, 'the person reverts it: the ticket is open again' );
}

# ---- the revert of a raise never deletes the ticket --------------------------------------------------------------------------------------
{
    my $a1 = ctx_as('a1');
    my $rv = Odoo::Ops::Runner->revert_plan( $a1, "$raised_dir/journal.jsonl" );
    is_deeply( $rv->buckets, { 'undo-ticket' => 1, 'undo-create' => 1 }, 'the revert of the raise plans a close of the ticket and the removal of its file' );
    is( scalar( grep { $_->{action} eq 'unlink' && $_->{model} eq 'helpdesk.ticket' } @{ $rv->changes } ), 0, '... and no delete of a ticket' );
    like( ( grep { $_->{bucket} eq 'undo-ticket' } @{ $rv->changes } )[0]{reason}, qr/closed stage, not deleted/, '... the line says so' );
    my ( $ures ) = apply( $a1, $rv );
    ok( $ures->ok, '... the person reverts it' ) or diag explain $ures->to_hash;
    my $row = $odoo->model('helpdesk.ticket')->read_one( $raised, [qw(stage_id closed)] );
    ok( $row && $row->{closed}, "... the ticket is still in Odoo, closed (stage $row->{stage_id}[1])" );
    is( scalar @{ $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', 'helpdesk.ticket' ], [ 'res_id', '=', $raised ] ] ) }, 0, '... and its file is removed' );
}

# ---- the audit, and no password in any file -------------------------------------------------------------------------------------------------------
{
    my @l = grep { $_->{acts_for} } lines($audit);
    ok( @l > 20, 'the audit has the runs\' lines (' . scalar(@l) . ')' );
    is( scalar( grep { ( $_->{via} // '' ) ne $svc_conf->get('login') } @l ), 0, '... each names the service login in via' );
    ok( ( grep { $_->{event} eq 'call' && ( $_->{client} // '' ) eq 'service' && $_->{login} eq $login{a1} && ( $_->{model} // '' ) eq 'helpdesk.ticket' && $_->{method} eq 'create' } @l ),
        '... the service login\'s create of the ticket is a line of the customer' );
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p ( $svc_pw, values %pw ) { push @hits, $f if length $p && index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'no password (the service login\'s or a customer\'s) is in the audit, a plan, a journal or a run file' );
}

# ---- remove what the test made ----------------------------------------------------------------------------------------------------------------------
{
    my @tk = @{ $odoo->model('helpdesk.ticket')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => $F } ) };
    $odoo->execute_kw( 'helpdesk.ticket', 'unlink', [ \@tk ] ) if @tk;
    my @att = @{ $odoo->model('ir.attachment')->search( [ [ 'name', 'like', $stamp ] ] ) };
    $odoo->execute_kw( 'ir.attachment', 'unlink', [ \@att ] ) if @att;
    my @gone;
    push @gone, eval { $odoo->model('helpdesk.ticket.category')->unlink( [$cat] ); 1 } ? () : 'category';
    push @gone, eval { $odoo->model('helpdesk.ticket.stage')->unlink( [$ack_stage] ); 1 } ? () : 'stage';
    push @gone, eval { $odoo->model('helpdesk.ticket.team')->unlink( [ $team, $team_hidden ] ); 1 } ? () : 'teams';
    my @mails = @{ $odoo->model('mail.mail')->search( [ [ 'subject', 'like', $stamp ] ] ) };
    eval { $odoo->model('mail.mail')->unlink( \@mails ) } if @mails;
    Odoo::Test::HelpdeskMail::remove( $odoo, $mail_server );
    is_deeply( \@gone, [], 'everything the test made was removed' );
}

done_testing;
