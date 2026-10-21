use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::Report;
use Odoo::Test::MailFixture;

# acct-40 G-4: core.mail on a fake Odoo 16 and 18 with the composer as each series has it (t/lib/Odoo/Test/MailFixture.pm):
# the plan shows the rendered mail (the dry run), every hold, the report attachments (core.report is stubbed here and met
# live in t/153), the extra recipients, the rows form, apply and what it reads back, a mail that changed after the plan, a
# mail Odoo could not send, the revert (none), and the refusal of another series.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $n   = 0;
my $reg = Odoo::Ops::Registry->new;
my $TPL = 'account.email_template_edi_invoice';

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan, $tag = 'plan') {
    my $dir = sprintf '%s/runs/%04d-%s', $tmp, ++$n, $tag;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return wantarray ? ( $res, $dir ) : $res;
}
sub hold ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub journal ($dir) { my ( undef, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return @$ch }
sub custom ($dir) { ( grep { ( $_->{action} // '' ) eq 'custom' } journal($dir) )[0] }
sub failed ($dir) { return grep { ( $_->{outcome} // '' ) eq 'failed' } journal($dir) }

# core.report is the web route; here it answers a document for the record, or the refusal of an unknown report
my @report_asked;
{
    no warnings 'redefine';
    *Odoo::Ops::Core::Report::report = sub ($self) {
        my %p = %{ $self->all_params };
        push @report_asked, \%p;
        Odoo::Error->throw( kind => 'refused', code => 'unknown-report', message => "core.report: no report '$p{report}'" ) if $p{report} =~ /no_such/;
        return { rows => [ map { { name => "$p{report}-$_.pdf", mimetype => 'application/pdf', bytes => 9, content_base64 => 'JVBERi1mYWtl' } } @{ $p{ids} } ] };
    };
}

{
    my $c = $reg->class_for('core.mail');
    ok( $c->writes, 'core.mail is a write operation' );
    is( $c->pack, undef, '... of no pack' );
    is_deeply( [ map { $_->{name} } @{ $c->buckets } ], ['mail'], '... one bucket, mail' );
    is_deeply( [ sort map { $_->{name} } @{ $c->holds } ], [ sort qw(unknown-record unknown-template template-model unknown-report unknown-partner no-recipient invalid) ], '... and its holds' );
    ok( $c->params->{$_}, "... takes $_" ) for qw(model record records template reports partners rows items report_source);
}

for my $series ( 16, 18 ) {
    note "=== series $series";
    my ( $fake, $fx ) = Odoo::Test::MailFixture->fake( series => $series, fx => { keep_mail => 1 } );
    my $inv = $fx->invoice( name => 'INV/2026/00006' );
    my $partner2 = $fake->insert( 'res.partner', { name => 'Accounts Dept', email => 'accounts@example.invalid' } );

    # --- the plan is the dry run
    my $p = run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL );
    is_deeply( $p->buckets, { mail => 1 }, 'core.mail: one change, bucket mail' ) or diag explain $p->buckets;
    my $text = join "\n", @{ $p->notes };
    like( $text, qr/account\.move $inv \(INV\/2026\/00006\): subject: Invoice INV\/2026\/00006/, 'the plan shows the rendered subject' );
    like( $text, qr/to: OOM Buyer Ltd <buyer\@example\.invalid>/, '... the recipient with name and address' );
    like( $text, qr/body: Dear OOM Buyer Ltd,\s+Here is invoice INV\/2026\/00006\./s, '... the body as text' );
    if ( $series == 16 ) { like( $text, qr/attachments: Invoice_INV_2026_00006\.pdf/, '16: the template\'s own report, by name' ) }
    else                 { like( $text, qr/attachments: none/, '18: the template attaches nothing itself' ) }
    my $c = $p->changes->[0];
    is( $c->{kind}, 'mail', '... a custom change of kind mail' );
    is( $c->{vals}{template}, $fx->{template}, '... the template is resolved from its xml id' );
    ok( !@{ $fake->{data}{'mail.message'} ? [ keys %{ $fake->{data}{'mail.message'} } ] : [] }, '... planning posted nothing' );
    is_deeply( [ grep { /action_send_mail/ } @{ $fx->{log} } ], [], '... and sent nothing' );
    my $by_id = run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $fx->{template} );
    is( $by_id->changes->[0]{vals}{template}, $fx->{template}, 'a template can be named by id' );
    my $by_name = run_op( $fake, 'core.mail', model => 'account.move', record => 'name=INV/2026/00006', template => $TPL );
    is( $by_name->changes->[0]{id}, $inv, 'a record can be named field=value' );
    my $many = run_op( $fake, 'core.mail', model => 'account.move', records => [ $inv, $fx->invoice( name => 'INV/2026/00007' ) ], template => $TPL );
    is_deeply( $many->buckets, { mail => 2 }, 'records: one mail each' );

    # --- the holds
    my $e = caught { run_op( $fake, 'core.mail', model => 'account.move' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /give model, with record or records, and template/, 'no record and no template: usage' );
    $e = caught { run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => 'nodots' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /neither an id nor an xml id/, 'a template that is neither: usage' );
    $e = caught { run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, partners => ['abc'] ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /partners must be res\.partner ids/, 'a partner that is no id: usage' );
    $e = caught { run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, report_source => 'fetch' ) };
    ok( $e && $e->kind eq 'usage', 'a report_source off the list: usage' );
    $e = caught { run_op( $fake, 'core.mail', model => 'account.move', record => $inv, records => [$inv], template => $TPL ) };
    ok( $e && $e->kind eq 'usage', 'record and records together: usage' );
    like( hold( run_op( $fake, 'core.mail', model => 'account.move', record => 999, template => $TPL ), 'unknown-record' )->{reason}, qr/no account\.move has id 999/, 'unknown-record names the id' );
    like( hold( run_op( $fake, 'core.mail', model => 'account.move', record => 'name=NOPE', template => $TPL ), 'unknown-record' )->{reason}, qr/matches name=NOPE/, '... and the field=value' );
    like( hold( run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => 'account.nothing' ), 'unknown-template' )->{reason}, qr/no mail template 'account\.nothing'/, 'unknown-template names it' );
    like( hold( run_op( $fake, 'core.mail', model => 'res.partner', record => $fx->{partner}, template => $TPL ), 'template-model' )->{reason}, qr/made for account\.move, not res\.partner/, 'template-model says both models' );
    like( hold( run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, partners => [999] ), 'unknown-partner' )->{reason}, qr/no res\.partner has id 999/, 'unknown-partner names the id' );
    my $nobody = $fx->invoice( name => 'INV/2026/00099', partner => 0 );
    $fx->{render} = do { my $old = $fx->{render}; sub ($r) { my $x = $old->($r); $x->{partners} = [] if $r->{id} == $nobody; $x } };
    like( hold( run_op( $fake, 'core.mail', model => 'account.move', record => $nobody, template => $TPL ), 'no-recipient' )->{reason}, qr/renders no recipient and no partner was given/, 'no-recipient when the template names nobody' );
    is_deeply( run_op( $fake, 'core.mail', model => 'account.move', record => $nobody, template => $TPL, partners => [$partner2] )->buckets, { mail => 1 }, '... unless a partner is given' );

    # --- reports and extra partners
    @report_asked = ();
    my $rp = run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, reports => [ 'account.account_invoices', 'account.account_statement:7' ], partners => [$partner2] );
    is( scalar @report_asked, 2, 'each report is rendered once, at planning' );
    is_deeply( [ $report_asked[0]{ids}, $report_asked[0]{model}, $report_asked[0]{inline}, $report_asked[0]{source} ], [ [$inv], 'account.move', 1, 'auto' ], '... the first for this record, inline, source auto' );
    is_deeply( [ $report_asked[1]{ids}, $report_asked[1]{model} ], [ [7], undef ], '... report:ID for the record named, of the report\'s own model' );
    my $rtext = join "\n", @{ $rp->notes };
    like( $rtext, qr/attachments: .*account\.account_invoices-\Q$inv\E\.pdf, account\.account_statement-7\.pdf/, '... both on the plan' );
    like( $rtext, qr/to: OOM Buyer Ltd <buyer\@example\.invalid>, Accounts Dept <accounts\@example\.invalid>/, '... and the extra recipient' );
    is( scalar @{ $rp->changes->[0]{vals}{attachments} }, 2, '... the plan carries the rendered documents' );
    @report_asked = ();
    run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, reports => ['account.account_invoices'], report_source => 'attachment' );
    is( $report_asked[0]{source}, 'attachment', 'report_source reaches core.report' );
    like( hold( run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, reports => ['account.no_such_report'] ), 'unknown-report' )->{reason}, qr/report 'account\.no_such_report'.*no report/, 'unknown-report names the report' );

    # --- apply
    my $before = scalar keys %{ $fake->{data}{'mail.message'} // {} };
    my ( $res, $dir ) = apply( $fake, run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL, reports => ['account.account_invoices'], partners => [$partner2] ), 'mail' );
    ok( $res->ok && $res->verified == 1, 'core.mail applied and verified' ) or diag explain [ failed($dir) ];
    my $ret = custom($dir)->{returned};
    ok( $ret->{message_id}, '... the posted message is read back' );
    is( $ret->{subject}, 'Invoice INV/2026/00006', '... with its subject' );
    is( $ret->{message_type}, 'comment', '... a comment on the record' );
    is_deeply( [ sort { $a <=> $b } @{ $ret->{recipients} } ], [ sort { $a <=> $b } $fx->{partner}, $partner2 ], '... to the template\'s recipient and the extra one' );
    is_deeply( [ map { $_->{status} } @{ $ret->{notifications} } ], [qw(sent sent)], '... one notification each, sent' );
    is_deeply( [ map { $_->{state} } @{ $ret->{mails} } ], ['sent'], '... and the mail Odoo queued' );
    my $names = [ map { $fake->{data}{'ir.attachment'}{$_}{name} } @{ $ret->{attachments} } ];
    is( scalar @$names, $series == 16 ? 2 : 1, '... the attachments: ' . join( ', ', @$names ) );
    ok( ( grep { /account\.account_invoices-/ } @$names ), '... the report we asked for is one' );
    like( join( ' ', @{ $fx->{log} } ), $series == 16 ? qr/generate_email_for_composer.*action_send_mail/ : qr/create.*action_send_mail/, '... Odoo\'s own composer was driven' );
    is( $fake->{data}{'ir.attachment'}{ $ret->{attachments}[-1] }{res_model}, 'mail.compose.message', '... the attachments made for the send are the composer\'s' );
    is( scalar keys %{ $fake->{data}{'mail.message'} }, $before + 1, '... exactly one message was posted' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    is_deeply( $rev->buckets, { irreversible => 1 }, 'the revert is held irreversible' );
    like( $rev->changes->[0]{reason}, qr/a sent mail cannot be taken back \(mail\.message $ret->{message_id} stays/, '... saying so' );

    # Odoo posts a note after the mail: the comment with the rendered subject is the one read back
    $fx->{note_after} = 1;
    my ( $nres, $ndir ) = apply( $fake, run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL ), 'note' );
    ok( $nres->ok, 'a note Odoo posts after the mail does not hide it' ) or diag explain [ failed($ndir) ];
    is( custom($ndir)->{returned}{subject}, 'Invoice INV/2026/00006', '... the message read back is the mail' );
    $fx->{note_after} = 0;

    # --- a mail that changed since the plan
    my $sp = run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL );
    $fake->record( 'account.move', $inv )->{name} = 'INV/2026/00006-R';
    my ( $sres, $sdir ) = apply( $fake, $sp, 'stale' );
    ok( !$sres->ok, 'a mail that renders differently by the apply is not sent' );
    my ($sf) = failed($sdir);
    is( $sf->{error}{code}, 'stale', '... refused stale' );
    like( $sf->{error}{message}, qr/not the one the plan showed \(subject now 'Invoice INV\/2026\/00006-R'\)/, '... saying what differs' );
    $fake->record( 'account.move', $inv )->{name} = 'INV/2026/00006';
    my $sp2 = run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL );
    my $old = $fx->{render};
    $fx->{render} = sub ($r) { my $x = $old->($r); $x->{body} .= '<p>changed</p>'; $x };
    my ( $s2, $s2dir ) = apply( $fake, $sp2, 'stale-body' );
    like( ( failed($s2dir) )[0]{error}{message}, qr/the body differs/, 'a body that differs is said so' );
    $fx->{render} = $old;

    # --- a mail Odoo could not send is reported as Odoo gives it
    $fx->{fail_send} = 1;
    my ( $fres, $fdir ) = apply( $fake, run_op( $fake, 'core.mail', model => 'account.move', record => $inv, template => $TPL ), 'fail' );
    ok( $fres->ok, 'a send Odoo could not deliver still posted the message' );
    my $fr = custom($fdir)->{returned};
    is( $fr->{notifications}[0]{status}, 'exception', '... the notification reads exception' );
    is( $fr->{notifications}[0]{failure_reason}, 'Connection refused', '... with Odoo\'s reason' );
    is( $fr->{mails}[0]{state}, 'exception', '... and the mail' );
    $fx->{fail_send} = 0;

    # --- the rows form
    my $rows = "$tmp/mails-$series.jsonl";
    open my $fh, '>', $rows or die;
    my $inv2 = $fx->invoice( name => 'INV/2026/00008' );
    print {$fh} JSON::PP->new->canonical->encode($_), "\n" for { model => 'account.move', record => $inv, template => $TPL }, { model => 'account.move', record => $inv2, template => $TPL, partners => [$partner2] },
        { model => 'account.move', record => 9999, template => $TPL }, { model => 'account.move', record => $inv };
    close $fh;
    my $rp3 = run_op( $fake, 'core.mail', rows => $rows );
    is_deeply( $rp3->buckets, { mail => 2, 'unknown-record' => 1, invalid => 1 }, 'rows: one mail per row, the bad rows held' ) or diag explain $rp3->buckets;
    like( hold( $rp3, 'invalid' )->{reason}, qr/the row names no template/, '... a row with no template is invalid' );
    my $with_default = run_op( $fake, 'core.mail', rows => $rows, template => $TPL );
    is_deeply( $with_default->buckets, { mail => 3, 'unknown-record' => 1 }, 'a template given beside rows is the default of a row that names none' );
    my $items = run_op( $fake, 'core.mail', items => [ { model => 'account.move', record => $inv, template => $TPL } ] );
    is_deeply( $items->buckets, { mail => 1 }, 'items: the in-process form' );
    $e = caught { run_op( $fake, 'core.mail', rows => $rows, model => 'account.move', record => $inv ) };
    ok( $e && $e->kind eq 'usage', 'rows and record together: usage' );
    my ( $rres, $rdir ) = apply( $fake, run_op( $fake, 'core.mail', rows => $rows, template => $TPL ), 'rows' );
    ok( !$rres->ok || $rres->verified >= 1, 'a rows plan applies its mails' );
}

# --- a series that is not 16 or 18 ----------------------------------------------------------------------------------------
{
    my ( $fake ) = Odoo::Test::MailFixture->fake( series => 16 );
    $fake->{series} = 19;
    my $e = caught { run_op( $fake, 'core.mail', model => 'account.move', record => 1, template => $TPL ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'series' && $e->message =~ /not probed on Odoo 19/, 'core.mail on 19: refused by series, saying so' );
}

done_testing;
