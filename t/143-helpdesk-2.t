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
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;
use Odoo::Test::HelpdeskFixture;

# docs/specs/helpdesk-2.md offline: the helpdesk service login never deletes a ticket. The revert of a ticket that helpdesk.create or
# helpdesk.raise made moves it to the team's closed stage (Odoo does not let "User: Team tickets" delete one, so nothing may ask),
# and a raised ticket is made in the team's first stage, as the module's portal form makes it, so that Odoo mails that stage's
# template; helpdesk.create sends it too unless a stage is named. What Odoo mails is the live tests' (t/130, t/131).

$ENV{OOM_STRICT_CALLS} = 1;
my $tmp = tempdir( CLEANUP => 1 );
my $T   = JSON::PP::true;
my $reg = Odoo::Ops::Registry->new;
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
spew( "$tmp/svc.key", "svc-key\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = hdsvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
sub ctx_for ($fake, $login = 'tester', $key = 'k') {
    $n++;
    mkdir "$tmp/runs$n";
    Odoo::Ops::Trail->reset;
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none',
        actor => 'caller', cache => 0, act_as_conf => $svc_conf );
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $key }, transport => $fake, retries => [0],
        service_args => { transport => $fake, retries => [0] } );
}
my $m = 0;
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%04d', $tmp, ++$m;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'test' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir );
}
sub run_op ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub undo ( $ctx, $dir ) {
    my $plan = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
    my $udir = sprintf '%s/undo%04d', $tmp, ++$m;
    mkdir $udir;
    return ( $plan, Odoo::Ops::Runner->apply( $ctx, $plan, dir => $udir ) );
}
sub ticket_ids ($fake) { return $fake->all_ids('helpdesk.ticket') }

for my $series ( 16, 18 ) {
    diag "Odoo $series";
    my $fake = Odoo::Test::HelpdeskFixture->new( series => $series );
    # a closed stage of the Billing team, a stage of another company that sorts first, and a mail template on the first stage
    $fake->insert( 'helpdesk.ticket.stage', { id => 6, name => 'Billing closed', sequence => 20, closed => $T, team_ids => [2] } );
    $fake->insert( 'helpdesk.ticket.stage', { id => 7, name => 'Elsewhere', sequence => 0, company_id => 1 } );
    $fake->record( 'helpdesk.ticket.stage', 1 )->{mail_template_id} = 5;
    # keys, so that the person (Cora, a customer), the service login and the operator are three logins
    $fake->{strict_auth} = 1;
    $fake->add_key( tester => 'k' );
    $fake->add_key( 'cora@acme.example' => 'cora-key' );
    $fake->add_key( hdsvc => 'svc-key' );
    $fake->insert( 'res.partner', { id => 15, name => 'Helpdesk Service', commercial_partner_id => 15 } );
    $fake->insert( 'res.users', { id => 5, login => 'cora@acme.example', name => 'Cora Customer', partner_id => 11, company_id => 1, active => 1 } );
    $fake->insert( 'res.users', { id => 6, login => 'hdsvc', name => 'Helpdesk Service', partner_id => 15, company_id => 1, active => 1 } );
    my $ctx = ctx_for($fake);
    my $cust = ctx_for( $fake, 'cora@acme.example', 'cora-key' );

    # ---- helpdesk.create: the revert closes the ticket and removes the file ------------------------------------------------------
    my $plan = run_op( $ctx, 'helpdesk.create', title => 'Never deleted', description => 'x', team => 'Support', files => [ { name => 'a.txt', bytes => "hi\n" } ] );
    my ($made) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    is( $made->{kind}, 'ticket', "$series: helpdesk.create plans the ticket as a change of the operation, not a plain create" );
    is( scalar( grep { $_->{action} eq 'create' && $_->{model} eq 'helpdesk.ticket' } @{ $plan->changes } ), 0, '... no plain create of a ticket' );
    my ( $res, $dir ) = apply( $ctx, $plan );
    ok( $res->ok, '... applies' ) or diag explain $res->to_hash;
    my ($tid) = @{ $res->to_hash->{created}{'helpdesk.ticket'} // [] };
    ok( $tid, '... the result lists the ticket among the records made' );
    ok( !$fake->record( 'helpdesk.ticket', $tid )->{closed}, '... it is open' );
    my $rev = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
    is_deeply( $rev->buckets, { 'undo-ticket' => 1, 'undo-create' => 1 }, '... the revert plans the ticket close and the file\'s removal' );
    is( scalar( grep { $_->{action} eq 'unlink' && $_->{model} eq 'helpdesk.ticket' } @{ $rev->changes } ), 0, '... and no unlink of a ticket' );
    my ($uc) = grep { $_->{bucket} eq 'undo-ticket' } @{ $rev->changes };
    like( $uc->{reason}, qr/closed stage, not deleted/, '... the line says the ticket is closed, not deleted' );
    like( $uc->{reason}, qr/User: Team tickets/, '... and why' );
    my ( $uplan, $ures ) = undo( $ctx, $dir );
    ok( $ures->ok, '... the revert applies' ) or diag explain $ures->to_hash;
    my $row = $fake->record( 'helpdesk.ticket', $tid );
    ok( $row, '... the ticket is still there' );
    is_deeply( [ $row->{stage_id}, $row->{closed} ? 1 : 0 ], [ 3, 1 ], '... in the first closed stage its team may use (Done)' );
    is( scalar( grep { ( $_->{res_model} // '' ) eq 'helpdesk.ticket' && ( $_->{res_id} // 0 ) == $tid } map { $fake->record( 'ir.attachment', $_ ) } @{ $fake->all_ids('ir.attachment') } ), 0, '... and the file is removed' );
    like( ( $ures->to_hash->{custom} // [] )->[0]{returned}{says} // '', qr/closed ticket $tid in stage Done/, '... the result says which stage' );

    # a team with a closed stage of its own is closed there, not in the generic Done
    my ($bp) = run_op( $ctx, 'helpdesk.create', title => 'Billing one', description => 'x', team => 'Billing' );
    my ( $bres, $bdir ) = apply( $ctx, $bp );
    my ($bid) = @{ $bres->to_hash->{created}{'helpdesk.ticket'} // [] };
    my ( undef, $bu ) = undo( $ctx, $bdir );
    ok( $bu->ok, "$series: the revert of a Billing ticket applies" );
    is( $fake->record( 'helpdesk.ticket', $bid )->{stage_id}, 6, '... it is closed in the team\'s own closed stage' );

    # a ticket closed by someone since is left as it is
    my ( $cp ) = run_op( $ctx, 'helpdesk.create', title => 'Closed meanwhile', description => 'x', team => 'Support' );
    my ( $cres, $cdir ) = apply( $ctx, $cp );
    my ($cid) = @{ $cres->to_hash->{created}{'helpdesk.ticket'} // [] };
    $fake->record( 'helpdesk.ticket', $cid )->{stage_id} = 3;
    $fake->record( 'helpdesk.ticket', $cid )->{closed} = $T;
    my ( undef, $cu ) = undo( $ctx, $cdir );
    ok( $cu->ok, '... a ticket closed since is left closed' );
    like( ( $cu->to_hash->{custom} // [] )->[0]{returned}{says} // '', qr/already in a closed stage/, '... and the result says so' );

    # ---- helpdesk.raise: the team's first stage at create, never deleted -----------------------------------------------------------------
    my $rp = run_op( $cust, 'helpdesk.raise', subject => 'Printer jams', description => 'Tray 2', team => 'Support' );
    my ($rc) = grep { $_->{action} eq 'custom' } @{ $rp->changes };
    is( $rc->{kind}, 'ticket', "$series: helpdesk.raise plans the ticket as a change of the operation" );
    is( $rc->{vals}{stage_id}, 1, '... made in the first stage the team may use (a stage of another company that sorts first is not one)' );
    like( $rc->{reason}, qr/Odoo mails the template 'Helpdesk Closed Ticket Notification Email' to the customer \(the portal's acknowledgement\)/, '... and the line says Odoo mails the stage\'s template' );
    my ( $rr, $rdir ) = apply( $cust, $rp );
    ok( $rr->ok, '... applies' ) or diag explain $rr->to_hash;
    my ($rid) = @{ $rr->to_hash->{created}{'helpdesk.ticket'} // [] };
    is( $fake->record( 'helpdesk.ticket', $rid )->{stage_id}, 1, '... the ticket is in that stage' );
    my ($rv) = Odoo::Ops::Runner->revert_plan( $cust, "$rdir/journal.jsonl" );
    is( scalar( grep { $_->{action} eq 'unlink' } @{ $rv->changes } ), 0, '... the revert plans no unlink at all' );
    my ( undef, $rvres ) = undo( $cust, $rdir );
    ok( $rvres->ok, '... the revert applies' );
    is_deeply( [ $fake->record( 'helpdesk.ticket', $rid )->{stage_id}, $fake->record( 'helpdesk.ticket', $rid )->{closed} ? 1 : 0 ], [ 3, 1 ], '... and the ticket is closed in Done, not deleted' );

    # a stage with no template: the line says Odoo mails nothing
    delete $fake->record( 'helpdesk.ticket.stage', 1 )->{mail_template_id};
    my $nt = run_op( $cust, 'helpdesk.raise', subject => 'x', description => 'y', team => 'Support' );
    like( ( grep { $_->{action} eq 'custom' } @{ $nt->changes } )[0]{reason}, qr/which has no mail template: Odoo mails the customer nothing/, '... a first stage with no template: the line says nothing is mailed' );

    # no team and no category: no stage is sent (Odoo's own default applies)
    my $nb = run_op( $cust, 'helpdesk.raise', subject => 'x', description => 'y' );
    ok( !exists( ( grep { $_->{action} eq 'custom' } @{ $nb->changes } )[0]{vals}{stage_id} ), '... no team: no stage is sent' );

    # a category alone: 16's module gives the ticket the category's default team, so the stage is that team's; 18 does not
    $fake->record( 'helpdesk.ticket.category', 1 )->{default_team_id} = 2 if $series == 16;
    my $cat = run_op( $cust, 'helpdesk.raise', subject => 'x', description => 'y', category => 'Hardware' );
    my ($cc) = grep { $_->{action} eq 'custom' } @{ $cat->changes };
    if ( $series == 16 ) { is( $cc->{vals}{stage_id}, 1, '16: a category with a default team: the stage of that team' ) }
    else                 { ok( !exists $cc->{vals}{stage_id}, '18: a category has no default team: no stage is sent' ) }

    # ---- helpdesk.create: the first stage at create too, unless the caller names one ---------------------------------------------------
    $fake->record( 'helpdesk.ticket.stage', 1 )->{mail_template_id} = 5;
    my $cf = run_op( $ctx, 'helpdesk.create', title => 'Ack', description => 'x', team => 'Support', partner => 'cora@acme.example' );
    my ($cfc) = grep { $_->{action} eq 'custom' } @{ $cf->changes };
    is( $cfc->{vals}{stage_id}, 1, "$series: helpdesk.create sends the team's first stage (a stage of another company that sorts first is not one)" );
    like( $cfc->{reason}, qr/Odoo mails the template 'Helpdesk Closed Ticket Notification Email' to the customer \(the portal's acknowledgement\)/, '... and the line names the template' );
    my ( $cfr ) = apply( $ctx, $cf );
    ok( $cfr->ok, '... applies' ) or diag explain $cfr->to_hash;
    my ($cfid) = @{ $cfr->to_hash->{created}{'helpdesk.ticket'} // [] };
    is( $fake->record( 'helpdesk.ticket', $cfid )->{stage_id}, 1, '... the ticket is made in that stage' );
    my $cn = run_op( $ctx, 'helpdesk.create', title => 'Named', description => 'x', team => 'Support', stage => 'Done' );
    is( ( grep { $_->{action} eq 'custom' } @{ $cn->changes } )[0]{vals}{stage_id}, 3, '... a stage the caller names is used instead' );
    my $cx = run_op( $ctx, 'helpdesk.create', title => 'Named', description => 'x', team => 'Support', stage => 'Nope' );
    is( $cx->changes->[0]{bucket}, 'unknown-stage', '... a stage that does not exist is held' );
    delete $fake->record( 'helpdesk.ticket.stage', 1 )->{mail_template_id};
    my $cz = run_op( $ctx, 'helpdesk.create', title => 'No template', description => 'x', team => 'Support' );
    like( ( grep { $_->{action} eq 'custom' } @{ $cz->changes } )[0]{reason}, qr/which has no mail template: Odoo mails the customer nothing/, '... a first stage with no template: the line says nothing is mailed' );
    my $cb = run_op( $ctx, 'helpdesk.create', title => 'No team', description => 'x' );
    ok( !exists( ( grep { $_->{action} eq 'custom' } @{ $cb->changes } )[0]{vals}{stage_id} ), '... no team: no stage is sent' );
}

done_testing;
