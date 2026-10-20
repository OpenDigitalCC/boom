use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use Time::Local qw(timegm);
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::MailingFixture;

# mailing.send chunk=N and mailing.status remaining=1, on the fake Odoo 16 and the fake Odoo 18: the next N of
# the mailing's remaining recipients (its domain's contacts less those with a trace), sent through
# action_send_mail(res_ids); the mailing is done between chunks, so the mass-mailing queue job (in_queue and
# sending only) does not take the rest; the refusals (queued, nothing-remaining, ab-testing, over-max,
# unreadable-domain, a stale plan); the order of Odoo's calls.

my $tmp = tempdir( CLEANUP => 1 );
my $T   = timegm( 0, 0, 12, 15, 9, 2026 );
my $reg = Odoo::Ops::Registry->new;
my ( $runs, $n ) = ( undef, 0 );

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T } );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub go ($fake, $op, %params) {
    my $plan = run_op( $fake, $op, %params );
    my $dir  = sprintf '%s/%04d-%s', $runs, ++$n, $op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $T, by => 'tester' );
    return ( $plan, Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir ), $dir );
}
sub apply_plan ($fake, $plan) {
    my $dir = sprintf '%s/%04d-apply', $runs, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $T, by => 'tester' );
    return Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
}
sub rows ($fake, $model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub stamp ($t) { my @g = gmtime $t; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
sub traces ($fake, $mid) { [ grep { $_->{mass_mailing_id} == $mid } @{ rows( $fake, 'mailing.trace' ) } ] }

my $html = '<p>Hello</p><p><a href="/unsubscribe_from_list">Unsubscribe</a></p>';

# 25 contacts on one list, a mailing made by mailing.create, tested
sub setup ($series, %o) {
    $runs = sprintf '%s/runs%d', $tmp, ++$n;
    mkdir $runs;
    my ( $fake, $fx ) = Odoo::Test::MailingFixture->fake( series => $series );
    $fx->{now} = stamp($T);
    my $sub = $fx->{sub_model};
    my $list = $fake->insert( 'mailing.list', { name => 'News' } );
    my @c = map { $fake->insert( 'mailing.contact', { name => sprintf( 'C%02d', $_ ), email => sprintf( 'c%02d@example.com', $_ ) } ) } 1 .. ( $o{contacts} // 25 );
    $fake->insert( $sub, { contact_id => $_, list_id => $list, opt_out => 0 } ) for @c;
    Odoo::Test::MailingFixture::recompute($fake);
    my ( undef, $res ) = go( $fake, 'mailing.create', subject => 'Autumn', lists => 'News', body => $html );
    my ($mid) = @{ $fake->all_ids('mailing.mailing') };
    go( $fake, 'mailing.test', mailing => $mid, to => 'me@example.com' );
    return ( $fake, $fx, $mid, \@c, $list );
}

for my $series ( 16, 18 ) {
    my ( $fake, $fx, $mid, $c ) = setup($series);
    my $label = "Odoo $series";

    # remaining is read before anything is sent
    my $st = run_op( $fake, 'mailing.status', mailing => $mid, remaining => 1 )->{rows}[0];
    is( $st->{remaining}, 25, "$label: status remaining=1 on a draft: all 25" );
    ok( !exists run_op( $fake, 'mailing.status', mailing => $mid )->{rows}[0]{remaining}, "$label: without remaining=1 the row has none" );

    # --- the plan names the chunk and what remains ------------------------------------------------------------------
    my $plan = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    is_deeply( { map { $_->{bucket} => 1 } @{ $plan->changes } }, { send => 1 }, "$label: one send change" );
    my ($ch) = @{ $plan->changes };
    is( $ch->{vals}{chunk}, 10, "$label: the plan carries the chunk" );
    is( scalar @{ $ch->{vals}{res_ids} }, 10, "$label: and its ten recipients" );
    is_deeply( $ch->{vals}{res_ids}, [ @$c[ 0 .. 9 ] ], "$label: the first ten by contact id" );
    my $notes = join "\n", @{ $plan->to_hash->{notes} };
    like( $notes, qr/a chunk of 10 of its 25 recipient\(s\); 25 remain now, 15 will remain after/, "$label: the plan names the chunk and the remaining count" );
    like( $notes, qr/queue job takes in_queue and sending mailings only/, "$label: and says why the rest stays unsent" );
    is( scalar @{ rows( $fake, 'mailing.trace' ) }, 0, "$label: planning made no trace" );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'draft', "$label: and left the draft" );

    # --- chunk 1 ------------------------------------------------------------------------------------------------------
    my ( undef, $res ) = go( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    ok( $res->ok, "$label: chunk 1 applied" ) or diag explain $res->to_hash->{failed_changes};
    is( $res->to_hash->{verified}, 1, "$label: and was verified (state done, ten traces read back)" );
    my $ret = $res->to_hash->{custom}[0]{returned};
    is_deeply( [ @$ret{qw(chunk traces_made remaining state)} ], [ 10, 10, 15, 'done' ], "$label: it reports ten sent, fifteen remaining, done" );
    is_deeply( $ret->{traces_by_status}, { sent => 10 }, "$label: by status" );
    is( scalar @{ traces( $fake, $mid ) }, 10, "$label: ten traces" );
    is( scalar @{ $fx->{delivered} }, 10, "$label: ten mails reached the server" );
    ok( ( grep { $_ eq "send_mail $mid for 10" } @{ $fx->{log} } ), "$label: action_send_mail was given exactly the ten" );
    ok( !( grep { /^put_in_queue|^cron_trigger/ } @{ $fx->{log} } ), "$label: the mailing was not put in the queue" );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'done', "$label: Odoo set it done" );
    is( run_op( $fake, 'mailing.status', mailing => $mid, remaining => 1 )->{rows}[0]{remaining}, 15, "$label: status says fifteen remain" );

    # --- Odoo's queue job and mail queue run between the chunks: nothing else leaves -----------------------------------
    my $cron = $fake->all_ids('ir.cron');
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'ir.cron', 'method_direct_trigger', [ [19] ], {} );
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'mail.mail', 'process_email_queue', [], {} );
    is( scalar @{ $fx->{delivered} }, 10, "$label: after the queue job and the mail queue ran, still ten mails out" );
    is( scalar @{ traces( $fake, $mid ) }, 10, "$label: and ten traces" );

    # --- chunk 2, from done -----------------------------------------------------------------------------------------------
    $plan = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    like( join( "\n", @{ $plan->to_hash->{notes} } ), qr/a chunk of 10 of its 25 recipient\(s\); 15 remain now, 5 will remain after/, "$label: the second plan: fifteen remain, five will" );
    is_deeply( $plan->changes->[0]{vals}{res_ids}, [ @$c[ 10 .. 19 ] ], "$label: the next ten" );
    ( undef, $res ) = go( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    ok( $res->ok && $res->to_hash->{verified} == 1, "$label: chunk 2 applied and verified" );
    is( $res->to_hash->{custom}[0]{returned}{remaining}, 5, "$label: five remain" );
    is( scalar @{ $fx->{delivered} }, 20, "$label: twenty mails out" );

    # --- chunk 3: the last five, asked as ten -----------------------------------------------------------------------------
    ( $plan, $res ) = go( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    is( scalar @{ $plan->changes->[0]{vals}{res_ids} }, 5, "$label: a chunk larger than what remains sends what remains" );
    like( join( "\n", @{ $plan->to_hash->{notes} } ), qr/a chunk of 5 of its 25 recipient\(s\); 5 remain now, 0 will remain after/, "$label: and the plan says five" );
    ok( $res->ok, "$label: chunk 3 applied" );
    is( $res->to_hash->{custom}[0]{returned}{remaining}, 0, "$label: none remain" );
    is( scalar @{ $fx->{delivered} }, 25, "$label: twenty-five mails out" );
    is( scalar @{ traces( $fake, $mid ) }, 25, "$label: twenty-five traces" );
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'done', "$label: the mailing ends done" );
    is( run_op( $fake, 'mailing.status', mailing => $mid, remaining => 1 )->{rows}[0]{remaining}, 0, "$label: status remaining 0" );
    my $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'nothing-remaining', "$label: another chunk is refused nothing-remaining" ) or diag $e;
    is( scalar( () = map { $_->{email_to} } @{ rows( $fake, 'mail.mail' ) } ), 0, "$label: no mail is left outgoing" );
    my %seen;
    $seen{$_}++ for @{ $fx->{delivered} };
    is( scalar( grep { $_ > 1 } values %seen ), 0, "$label: no address was mailed twice" );

    # --- the refusals -------------------------------------------------------------------------------------------------------
    ( $fake, $fx, $mid, $c ) = setup($series);
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, chunk => 0 ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /at least 1/, "$label: chunk=0 is a usage error" );
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, chunk => 600 ) };
    ok( $e && $e->code eq 'over-max', "$label: a chunk over max is refused" );
    is( scalar @{ run_op( $fake, 'mailing.send', mailing => $mid, chunk => 600, max => 1000 )->changes->[0]{vals}{res_ids} }, 25, "$label: max raises it, and the chunk is what remains" );
    go( $fake, 'mailing.send', mailing => $mid, now => 0 );    # put in the queue
    is( $fake->record( 'mailing.mailing', $mid )->{state}, 'in_queue', "$label: queued" );
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 ) };
    ok( $e && $e->code eq 'queued' && $e->fix =~ /mailing\.cancel/, "$label: an in_queue mailing is refused queued, and the fix is cancel" );
    go( $fake, 'mailing.cancel', mailing => $mid );
    $fake->{data}{'mailing.mailing'}{$mid}{ab_testing_enabled} = 1;
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 ) };
    ok( $e && $e->code eq 'ab-testing', "$label: an A/B test is refused" );
    $fake->{data}{'mailing.mailing'}{$mid}{ab_testing_enabled} = 0;
    my $keep = $fake->{data}{'mailing.mailing'}{$mid}{mailing_domain};
    $fake->{data}{'mailing.mailing'}{$mid}{mailing_domain} = "[('name', 'ilike', self.name)]";
    $e = caught { run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 ) };
    ok( $e && $e->code eq 'unreadable-domain', "$label: a domain OOM cannot read is refused unreadable-domain" );
    my $row = run_op( $fake, 'mailing.status', mailing => $mid, remaining => 1 )->{rows}[0];
    ok( !defined $row->{remaining} && $row->{remaining_note} =~ /cannot read/, "$label: status gives remaining null with a note" );
    $fake->{data}{'mailing.mailing'}{$mid}{mailing_domain} = $keep;

    # --- a plan that is applied twice, or after another chunk, sends nobody twice ------------------------------------------
    my $p1 = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    my $p2 = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 10 );
    ok( apply_plan( $fake, $p1 )->ok, "$label: the first plan applied" );
    $e = caught { apply_plan( $fake, $p2 ) };
    ok( $e && $e->message =~ /plan is stale.*state: draft -> done/, "$label: the second plan, made before the first, is refused as stale" ) or diag $e;
    is( scalar @{ $fx->{delivered} }, 10, "$label: ten mails out, not twenty" );
    # two plans made from done: the second sees traces for its recipients
    my $q1 = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 5 );
    my $q2 = run_op( $fake, 'mailing.send', mailing => $mid, chunk => 5 );
    ok( apply_plan( $fake, $q1 )->ok, "$label: a plan from done applied" );
    my $r2 = apply_plan( $fake, $q2 );
    ok( !$r2->ok, "$label: a second plan for the same five is refused at apply" );
    my ($failed) = @{ $r2->to_hash->{failed_changes} // [] };
    like( $failed->{error} // $failed->{message} // '', qr/already have a trace|stale/, "$label: it says the recipients have traces" ) or diag explain $r2->to_hash->{failed_changes};
    is( scalar @{ $fx->{delivered} }, 15, "$label: fifteen mails out" );

    # --- a contact opted out is a cancelled trace in its chunk, and no longer remains ----------------------------------------
    ( $fake, $fx, $mid, $c, my $list ) = setup( $series, contacts => 6 );
    my ($sub) = grep { $_->{contact_id} == $c->[1] } @{ rows( $fake, $fx->{sub_model} ) };
    $fake->{data}{ $fx->{sub_model} }{ $sub->{id} }{opt_out} = 1;
    ( $plan, $res ) = go( $fake, 'mailing.send', mailing => $mid, chunk => 3 );
    like( join( "\n", @{ $plan->to_hash->{notes} } ), qr/Odoo mails 2 address\(es\) of them and cancels the opted-out \(1\)/, "$label: the plan counts the opted-out contact of the chunk" );
    is_deeply( $res->to_hash->{custom}[0]{returned}{traces_by_status}, { sent => 2, cancel => 1 }, "$label: two sent and one cancelled" );
    is( $res->to_hash->{custom}[0]{returned}{remaining}, 3, "$label: the cancelled contact has a trace, so three remain" );
    is( scalar @{ $fx->{delivered} }, 2, "$label: two mails out" );
}

# the plan without chunk is what it was
{
    my ( $fake, $fx, $mid ) = setup(18);
    my $plan = run_op( $fake, 'mailing.send', mailing => $mid, now => 1 );
    ok( !exists $plan->changes->[0]{vals}{chunk}, 'without chunk the send is the whole mailing' );
    my ( undef, $res ) = go( $fake, 'mailing.send', mailing => $mid, now => 1 );
    ok( $res->ok, 'applied' );
    is( scalar @{ $fx->{delivered} }, 25, 'all twenty-five went at once' );
}

done_testing;
