use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Test::HelpdeskFixture;

# docs/specs/helpdesk-1.md offline: the operator operations of the helpdesk pack on a fake that holds the helpdesk_mgmt models
# as the profiles map them (t/lib/Odoo/Test/HelpdeskFixture.pm), on 16 and on 18, and the refusal of every other series. What
# Odoo computes (numbers, stages from teams, SLA) is the live test's (t/130-helpdesk-live.t).

$ENV{OOM_STRICT_CALLS} = 1;
my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; $m }
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", cache => 0, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub apply ( $fake, $plan ) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub held ($plan) { [ grep { $_->{action} eq 'hold' } @{ $plan->changes } ] }
sub hb ($plan) { join ',', map { $_->{bucket} } @{ held($plan) } }

my @ops = qw(teams stages categories tags tickets ticket create update assign stage close reopen reply note my_tickets my_ticket raise my_reply my_close);
ok( $reg->class_for("helpdesk.$_"), "helpdesk.$_ is registered" ) for @ops;
is( $reg->class_for('helpdesk.raise')->acts_for, 1, 'the operations that need the service login act for a person' ) for 1;
ok( ( grep { $reg->class_for("helpdesk.$_")->acts_for } qw(raise my_reply my_close my_ticket) ) == 4 && !( grep { $reg->class_for("helpdesk.$_")->acts_for } qw(my_tickets tickets create reply) ), '... and my_tickets and the operator operations do not' );

# ---- every other series is refused not-applicable, by name ------------------------------------------------------------------------
for my $s ( 17, 19 ) {
    my $fake = Odoo::Test::HelpdeskFixture->new( series => 16 );
    $fake->{series} = $s;
    my $e = caught { run_op( $fake, 'helpdesk.teams' ) };
    is( code_of($e), 'refused/not-applicable', "series $s: helpdesk.teams is refused not-applicable" );
    like( msg($e), qr/probed on Odoo 16 and 18, and this server is Odoo $s/, '... naming the series' );
}

for my $series ( 16, 18 ) {
    diag "Odoo $series";
    my $fake = Odoo::Test::HelpdeskFixture->new( series => $series );

    # ---- reads --------------------------------------------------------------------------------------------------------------------
    my $t = run_op( $fake, 'helpdesk.teams' );
    is( $t->{count}, 2, "$series: helpdesk.teams reads two teams" );
    is_deeply( [ map { $_->{name} } @{ $t->{rows}[0]{members} } ], ['Ann Agent'], '... the members are named' );
    is( $t->{rows}[0]{alias}, 'help', '... the alias name' );
    is( run_op( $fake, 'helpdesk.teams', text => 'bill' )->{count}, 1, '... a text filter' );
    my $s = run_op( $fake, 'helpdesk.stages' );
    my %st = map { $_->{name} => $_ } @{ $s->{rows} };
    is_deeply( [ map { $_->{label} } @{ $st{Checked}{requires} } ], [ 'Category', 'Tags' ], "$series: helpdesk.stages: the validating stage lists its fields by their labels" );
    ok( $st{Done}{closed} && $st{Done}{close_from_portal}, '... Done is closed and may be closed from the portal' );
    is( $st{Done}{template}, 'Helpdesk Closed Ticket Notification Email', '... and names its template' );
    is_deeply( [ map { $_->{name} } @{ run_op( $fake, 'helpdesk.stages', team => 'Support' )->{rows} } ], [ 'New', 'In Progress', 'Done', 'Checked' ], '... a team\'s stages leave out another team\'s' );
    my $e = caught { run_op( $fake, 'helpdesk.stages', team => 'Nope' ) };
    is( code_of($e), 'refused/unknown-record', '... an unknown team is refused' );
    like( msg($e), qr/team 'Nope'/, '... by name' );
    is( run_op( $fake, 'helpdesk.categories' )->{rows}[0]{name}, 'Hardware', 'helpdesk.categories' );
    is( run_op( $fake, 'helpdesk.tags' )->{count}, 2, 'helpdesk.tags' );
    my $all = run_op( $fake, 'helpdesk.tickets' );
    is( $all->{total}, 3, 'helpdesk.tickets: three tickets' );
    is( run_op( $fake, 'helpdesk.tickets', state => 'open' )->{total}, 2, '... two open' );
    is_deeply( [ map { $_->{number} } @{ run_op( $fake, 'helpdesk.tickets', team => 'Support', state => 'closed' )->{rows} } ], ['HT00002'], '... a closed ticket of a team' );
    is( run_op( $fake, 'helpdesk.tickets', text => 'invoice' )->{total}, 1, '... text in the subject' );
    is( run_op( $fake, 'helpdesk.tickets', priority => 'Very High' )->{rows}[0]{number}, 'HT00003', '... a priority by its label' );
    is_deeply( run_op( $fake, 'helpdesk.tickets', tag => 'urgent' )->{rows}[0]{tags}, ['urgent'], '... a tag by name, shown by name' );
    is( run_op( $fake, 'helpdesk.tickets', unassigned => 1 )->{total}, 2, '... unassigned' );
    is( run_op( $fake, 'helpdesk.tickets', limit => 1, offset => 1 )->{count}, 1, '... paged' );
    is( code_of( caught { run_op( $fake, 'helpdesk.tickets', order => 'sideways' ) } ), 'usage/', '... a bad order is refused' );
    is( code_of( caught { run_op( $fake, 'helpdesk.tickets', stage => 'Nope' ) } ), 'refused/unknown-record', '... an unknown stage is refused' );
    my $one = run_op( $fake, 'helpdesk.ticket', ticket => 'HT00002' )->{rows}[0];
    is( $one->{id}, 2, 'helpdesk.ticket reads one by number' );
    is( $one->{stage}, 'Done', '... with its fields' );
    is( code_of( caught { run_op( $fake, 'helpdesk.ticket', ticket => 'HT99999' ) } ), 'refused/unknown-record', '... a ticket not there is refused' );

    # ---- create --------------------------------------------------------------------------------------------------------------------
    my $p = run_op( $fake, 'helpdesk.create', title => 'New printer', description => "two\nlines <b>", partner => 'cora@acme.example', team => 'Support', category => 'Hardware',
        tags => 'urgent,printer', priority => 'High', channel => 'Phone', files => [ { name => 'a.txt', bytes => "hi\n" } ] );
    is_deeply( $p->buckets, { create => 1, attach => 1 }, "$series: helpdesk.create: a ticket and its file" );
    my ($c) = grep { $_->{action} eq 'create' && $_->{model} eq 'helpdesk.ticket' } @{ $p->changes };
    is( $c->{vals}{partner_id}, 11, '... the partner found by its email' );
    is( $c->{vals}{partner_email}, 'cora@acme.example', '... and its address on the ticket' );
    is( $c->{vals}{priority}, '2', '... the priority label as the value' );
    is_deeply( $c->{vals}{tag_ids}, [ [ 6, 0, [ 1, 2 ] ] ], '... the tags as ids' );
    is( $c->{vals}{description}, "<p>two<br>lines &lt;b&gt;</p>", '... a plain description as an escaped paragraph' );
    my ($a1) = grep { $_->{model} eq 'ir.attachment' } @{ $p->changes };
    is_deeply( $a1->{vals}{res_id}, { '$ref' => $c->{ref} }, '... the file follows the ticket' );
    ok( $a1->{support}, '... as a support row' );
    is( hb( run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', team => 'Nope' ) ), 'unknown-team', 'an unknown team is held' );
    is( hb( run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', category => 'Nope' ) ), 'unknown-category', '... category' );
    is( hb( run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', tags => 'urgent,nope' ) ), 'unknown-tag', '... tag' );
    is( hb( run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', partner => 'Nobody' ) ), 'unknown-partner', '... partner' );
    is( hb( run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', priority => 'Urgentest' ) ), 'invalid', '... priority' );
    is( hb( run_op( $fake, 'helpdesk.create', title => 'x' ) ), 'invalid', '... a missing description' );
    my $nm = run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', team => 'Support', user => 'bob@support.example' );
    is( hb($nm), 'not-a-member', '... a user outside the team' );
    like( held($nm)->[0]{reason}, qr/bob\@support\.example.*Support.*Ann Agent/, '... naming the user, the team and its members' );
    my $sender = run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', sender_email => 'una@new.example', sender_name => 'Una' );
    my ($sc) = grep { $_->{action} eq 'create' } @{ $sender->changes };
    ok( !exists $sc->{vals}{partner_id} && $sc->{vals}{partner_email} eq 'una@new.example' && $sc->{vals}{partner_name} eq 'Una', '... an unknown sender keeps its name and address, with no partner' );
    like( $sc->{reason}, qr/mail gateway/, '... and the plan says why' );
    my $known = run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', sender_email => 'cora@acme.example' );
    is( ( grep { $_->{action} eq 'create' } @{ $known->changes } )[0]{vals}{partner_id}, 11, '... a sender whose address a partner holds is that partner' );
    my $rows = run_op( $fake, 'helpdesk.create', rows => [ { title => 'r1', description => 'd1', team => 'Support' }, { title => 'r2', description => 'd2' }, { title => 'r3' } ] );
    is_deeply( $rows->buckets, { create => 2, invalid => 1 }, '... rows: two made, one held' );
    like( held($rows)->[0]{reason}, qr/\Arow 3: /, '... the hold names its row' );
    is( code_of( caught { run_op( $fake, 'helpdesk.create', title => 'x', description => 'y', rows => [ { title => 'z', description => 'z' } ] ) } ), 'usage/', 'rows and the parameters of one ticket together are refused' );

    # ---- update --------------------------------------------------------------------------------------------------------------------
    my $u = run_op( $fake, 'helpdesk.update', ticket => 'HT00001', priority => 'Very High', category => 'Hardware', tags => 'urgent' );
    is_deeply( $u->buckets, { update => 1 }, "$series: helpdesk.update" );
    my ($uc) = @{ $u->changes };
    is_deeply( $uc->{before}, { priority => '1', category_id => undef, tag_ids => [] }, '... the before-image holds what the ticket held' );
    is( $uc->{vals}{category_id}, 1, '... the category by name' );
    is_deeply( run_op( $fake, 'helpdesk.update', ticket => 'HT00002', priority => 'High', category => 'Hardware', tags => 'urgent' )->buckets, { unchanged => 1 }, '... a ticket that holds the values is unchanged' );
    my $clr = run_op( $fake, 'helpdesk.update', ticket => 'HT00002', category => '', tags => [] );
    is_deeply( $clr->changes->[0]{vals}, { category_id => undef, tag_ids => [ [ 6, 0, [] ] ] }, '... an empty category and an empty tag list clear them' );
    is( hb( run_op( $fake, 'helpdesk.update', ticket => 'HT99999', priority => 'Low' ) ), 'unknown-ticket', '... unknown ticket held' );
    is( hb( run_op( $fake, 'helpdesk.update', ticket => 'HT00001' ) ), 'invalid', '... nothing to change held' );
    is( hb( run_op( $fake, 'helpdesk.update', rows => [ { ticket => 'HT00001', priority => 'Low' }, { ticket => '1', priority => 'High' } ] ) ), 'invalid', '... a ticket named twice is held' );
    my ($res) = ( apply( $fake, $u ) );
    ok( $res->ok, '... applies' );
    is( $fake->record( 'helpdesk.ticket', 1 )->{priority}, '3', '... and the fake holds it' );

    # ---- assign --------------------------------------------------------------------------------------------------------------------
    is( hb( run_op( $fake, 'helpdesk.assign', ticket => 'HT00001', user => 'nobody' ) ), 'unknown-user', "$series: helpdesk.assign: unknown user held" );
    my $nm2 = run_op( $fake, 'helpdesk.assign', ticket => 'HT00001', user => 'bob@support.example' );
    is( hb($nm2), 'not-a-member', '... a non-member held' );
    like( held($nm2)->[0]{reason}, qr/'Support'/, '... naming the team' );
    my $as = run_op( $fake, 'helpdesk.assign', ticket => 'HT00001', user => 'Ann Agent' );
    is_deeply( $as->buckets, { assign => 1 }, '... a member by name' );
    is_deeply( $as->changes->[0]{context}, { mail_auto_subscribe_no_notify => 1 }, '... without the assignment mail' );
    ok( !( run_op( $fake, 'helpdesk.assign', ticket => 'HT00001', user => 'ann@support.example', notify => 1 )->changes->[0]{context} // {} )->{mail_auto_subscribe_no_notify}, '... with it when asked'  );
    is_deeply( run_op( $fake, 'helpdesk.assign', ticket => 'HT00002', user => 'ann@support.example' )->buckets, { unchanged => 1 }, '... a ticket that has the user is unchanged' );
    is( $fake->record( 'helpdesk.ticket', 2 )->{user_id}, 3, '(fixture check)' );
    my $un = run_op( $fake, 'helpdesk.assign', ticket => 'HT00002', unassign => 1 );
    is_deeply( $un->changes->[0]{vals}, { user_id => undef }, '... unassign clears the user' );
    my $tm = run_op( $fake, 'helpdesk.assign', ticket => 'HT00003', team => 'Support', user => 'ann@support.example' );
    is_deeply( $tm->changes->[0]{vals}, { team_id => 1, user_id => 3 }, '... a team and a user of that team together' );
    is( hb( run_op( $fake, 'helpdesk.assign', ticket => 'HT00003', team => 'Nope' ) ), 'unknown-team', '... an unknown team' );
    is( hb( run_op( $fake, 'helpdesk.assign', ticket => 'HT00003' ) ), 'invalid', '... neither held' );
    my $ar = run_op( $fake, 'helpdesk.assign', rows => [ { ticket => 'HT00001', user => 'ann@support.example' }, { ticket => 'HT00003', user => 'ann@support.example' } ] );
    is_deeply( $ar->buckets, { assign => 1, 'not-a-member' => 1 }, '... rows: HT00003 is in Billing, which Ann is not in' );

    # ---- stage, close, reopen -------------------------------------------------------------------------------------------------------
    my $sg = run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'In Progress' );
    is_deeply( $sg->buckets, { stage => 1 }, "$series: helpdesk.stage" );
    is_deeply( run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'New' )->buckets, { unchanged => 1 }, '... already there' );
    @{ $fake->record( 'helpdesk.ticket', 1 ) }{qw(category_id tag_ids)} = ( 0, [] );
    my $mf = run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'Checked' );
    is( hb($mf), 'missing-fields', '... a stage that requires fields the ticket lacks is held' );
    is( held($mf)->[0]{reason} =~ s/ \(helpdesk_mgmt_stage_validation.*\z//r, "ticket Printer jams can't be moved to the stage Checked until the following fields are set: Category, Tags.", '... in the module\'s words' );
    $fake->record( 'helpdesk.ticket', 1 )->{category_id} = 1;
    like( held( run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'Checked' ) )->[0]{reason}, qr/set: Tags\./, '... only the fields still empty' );
    $fake->record( 'helpdesk.ticket', 1 )->{tag_ids} = [1];
    is_deeply( run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'Checked' )->buckets, { stage => 1 }, '... with the fields set the move is planned' );
    my $doneplan = run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'Done' );
    like( $doneplan->changes->[0]{reason}, qr/Odoo mails the template 'Helpdesk Closed Ticket Notification Email'/, '... a stage with a template says Odoo mails it' );
    is( hb( run_op( $fake, 'helpdesk.stage', ticket => 'HT00001', stage => 'Nope' ) ), 'unknown-stage', '... unknown stage' );
    my $cl = run_op( $fake, 'helpdesk.close', ticket => 'HT00001,HT00002' );
    is_deeply( $cl->buckets, { close => 1, unchanged => 1 }, "$series: helpdesk.close: one closed, one already" );
    is( $cl->changes->[0]{vals}{stage_id}, 3, '... to the first closed stage the team may use' );
    is( hb( run_op( $fake, 'helpdesk.close', ticket => 'HT00001', stage => 'In Progress' ) ), 'wrong-stage', '... a named stage that is open is held' );
    my $ro = run_op( $fake, 'helpdesk.reopen', ticket => 'HT00002' );
    is_deeply( $ro->buckets, { reopen => 1 }, 'helpdesk.reopen' );
    is( $ro->changes->[0]{vals}{stage_id}, 1, '... to the first open stage' );
    is_deeply( run_op( $fake, 'helpdesk.reopen', ticket => 'HT00001' )->buckets, { unchanged => 1 }, '... an open ticket is unchanged' );
    my $ct = run_op( $fake, 'helpdesk.close', ticket => 'HT00003' );
    is( $ct->changes->[0]{vals}{stage_id}, 3, '... another team\'s ticket' );

    # ---- reply, note ----------------------------------------------------------------------------------------------------------------
    my $rp = run_op( $fake, 'helpdesk.reply', ticket => 'HT00001', body => 'We have a fix <soon>' );
    is_deeply( $rp->buckets, { reply => 1 }, "$series: helpdesk.reply" );
    is_deeply( $rp->changes->[0]{vals}{partners}, [11], '... the ticket\'s partner is a recipient' );
    ok( !exists run_op( $fake, 'helpdesk.reply', ticket => 'HT00001', body => 'x', to_customer => 0 )->changes->[0]{vals}{partners}, '... not when to_customer is off' );
    my ($rres) = apply( $fake, $rp );
    ok( $rres->ok, '... applies' );
    my $post = $fake->{posts}[-1];
    is( $post->{kw}{subtype_xmlid}, 'mail.mt_comment', '... as a comment' );
    is_deeply( $post->{kw}{partner_ids}, [11], '... to the customer' );
    is( $post->{kw}{body}, '<p>We have a fix &lt;soon&gt;</p>', '... the body as escaped HTML' );
    if ( $series == 18 ) { ok( $post->{kw}{body_is_html}, '18: sent with body_is_html' ) } else { ok( !exists $post->{kw}{body_is_html}, '16: no HTML flag' ) }
    my $irr = Odoo::Ops::Runner->revert_plan( ctx_for( $fake, allow_writes => 1 ), $rres->to_hash->{journal} );
    is_deeply( $irr->buckets, { irreversible => 1 }, '... a revert holds it irreversible' );
    my $nt = run_op( $fake, 'helpdesk.note', ticket => 'HT00001', body => 'ring back' );
    my ($nres) = apply( $fake, $nt );
    ok( $nres->ok, 'helpdesk.note applies' );
    $post = $fake->{posts}[-1];
    is( $post->{kw}{subtype_xmlid}, 'mail.mt_note', '... as a note' );
    ok( !exists $post->{kw}{partner_ids}, '... to no one' );
    is( hb( run_op( $fake, 'helpdesk.note', ticket => 'HT00001' ) ), 'invalid', '... no body held' );
    is( hb( run_op( $fake, 'helpdesk.reply', ticket => 'HT99999', body => 'x' ) ), 'unknown-ticket', 'a reply on a ticket not there is held' );

    # ---- the plans run under the scope they declare ----------------------------------------------------------------------------------
    is( scalar( grep { $_ } map { $reg->class_for("helpdesk.$_")->pack ne 'helpdesk' } @ops ), 0, 'every operation is of the helpdesk pack' );
}

done_testing;
