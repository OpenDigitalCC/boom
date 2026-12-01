use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 ();
use lib 't/lib', 'packs/credit/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::Report;
use Odoo::Test::CreditFixture;

# The credit pack (packs/credit, docs/specs/credit-1.md) offline, on a fake Odoo 16 and 18 (packs/credit/t/lib): the age
# buckets and the followup facts against figures worked out by hand, the items, the notes read back, the reminders and
# statements as plans and applies, the rows forms, every hold and refusal. core.report is stubbed (Odoo renders a PDF; the
# live test reads real ones), and records what it was asked, the options of a statement included.
# Run from the repository root: ./scripts/run-tests.sh --pack credit

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
my $AS = '2026-10-21';
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub put ( $path, $text ) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh; $path }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
my $n = 0;
sub apply ($fake, $plan) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return wantarray ? ( $res, $dir ) : $res;
}
sub go ($fake, $op, %p) { my $plan = run_op( $fake, $op, %p ); my ($res) = apply( $fake, $plan ); return ( $plan, $res ) }
sub hold ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub journal ($dir) { my ( undef, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return @$ch }

# core.report is Odoo's render; here it answers a PDF for each record and notes what it was asked
my @asked;
{
    no warnings 'redefine';
    *Odoo::Ops::Core::Report::report = sub ($self) {
        my %p = %{ $self->all_params };
        push @asked, \%p;
        Odoo::Error->throw( kind => 'refused', code => 'unknown-report', message => "core.report: no report '$p{report}'" ) if $p{report} =~ /no_such/;
        return { rows => [ map { { name => "$p{report}-$_.pdf", mimetype => 'application/pdf', bytes => 9, pages => 2, content_base64 => MIME::Base64::encode_base64( "%PDF-fake $p{report} $_", '' ) } } @{ $p{ids} } ] };
    };
}

# --- the pack
{
    is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/credit') ], [], 'the pack passes the lint: it uses the contract and nothing else' );
    my $m = Odoo::Ops::Pack->manifest('packs/credit');
    is( $m->{name}, 'credit', 'the manifest' );
    is_deeply( $m->{series}, [ 16, 18 ], '... series 16 and 18' );
    my @ops = sort grep { /^credit\./ } $reg->names;
    is_deeply( \@ops, [qw(credit.aged credit.followup credit.items credit.note credit.remind credit.statement)], 'six operations' );
    is_deeply( [ map { $reg->class_for($_)->writes ? 1 : 0 } @ops ], [ 0, 0, 0, 1, 1, 1 ], '... aged, followup and items read; note, remind and statement write' );
    ok( !$reg->class_for($_)->can('acts_for') || !$reg->class_for($_)->acts_for, "$_ runs as the login, acts for no one" ) for @ops;
}

for my $series ( 16, 18 ) {
    note "=== series $series";
    my ( $fake, $fx ) = Odoo::Test::CreditFixture->fake( series => $series );
    my $A = $fx->partner( 'A', limit => 250, term => 1, dso => 31 );
    my $B = $fx->partner('B');
    my $C = $fx->partner('C');
    my $D = $fx->partner('D');
    my $E = $fx->partner('E');
    my $F = $fx->partner('F');
    my ( $a1, $a2, $a3 ) = (
        scalar $fx->invoice( $A, 'INV/A1', 100, due => '2026-11-05', ref => 'PO-1' ),
        scalar $fx->invoice( $A, 'INV/A2', 200, due => '2026-10-11' ),
        scalar $fx->invoice( $A, 'INV/A3', 300, due => '2026-09-06', paid => [ { amount => 100, date => '2026-10-16' } ] ),
    );
    my ( $b1, $b2 ) = ( scalar $fx->invoice( $B, 'INV/B1', 400, due => '2026-08-07' ), scalar $fx->invoice( $B, 'INV/B2', 500, due => '2026-06-13' ) );
    my $c1 = $fx->invoice( $C, 'INV/C1', 150, due => '2026-09-21' );
    $fx->unapplied( $C, 50, '2026-10-16' );
    $fx->invoice( $D, 'INV/D1', 80, due => '2026-10-01', paid => [ { amount => 80, date => '2026-10-02' } ] );
    $fx->invoice( $E, 'INV/E1', 100, due => '2026-10-01', cur => $fx->{eur}, rate => 1.1 );
    $fx->invoice( $E, 'INV/E2', 40, due => '2026-10-01' );
    $fx->settle;
    my @all = ( $A, $B, $C, $D, $E );

    # ===== credit.aged
    my $r = run_op( $fake, 'credit.aged', partners => \@all, as_at => $AS );
    is( $r->{count}, 4, 'credit.aged: A, B, C and E have open items, D is paid in full' ) or diag explain $r;
    is( $r->{currency}, 'USD', '... in the company currency' );
    is_deeply( [ map { $_->{label} } @{ $r->{buckets} } ], [ 'current', '1-30', '31-60', '61-90', 'over 90' ], '... the default buckets' );
    my %row = map { $_->{partner} => $_ } @{ $r->{rows} };
    my $amt = sub ($id, $i = 0) { $row{$id}{currencies}[$i]{amounts} };
    is_deeply( $amt->($A), { current => 100, '1-30' => 200, '31-60' => 200, '61-90' => 0, 'over 90' => 0 }, 'A by hand: 100 current, 200 at 10 days, 300 less 100 paid at 45 days' );
    is_deeply( $amt->($B), { current => 0, '1-30' => 0, '31-60' => 0, '61-90' => 400, 'over 90' => 500 }, 'B by hand: 400 at 75 days, 500 at 130' );
    is_deeply( $amt->($C), { current => 0, '1-30' => 100, '31-60' => 0, '61-90' => 0, 'over 90' => 0 }, 'C by hand: 150 at exactly 30 days less 50 unapplied: 100 in 1-30' );
    is_deeply( [ map { $row{$_}{currencies}[0]{total} } $A, $B, $C ], [ 500, 900, 100 ], '... totals' );
    is_deeply( [ map { $row{$_}{balance} } $A, $B, $C ], [ 500, 900, 100 ], '... equal to the balance Odoo holds' );
    is_deeply( [ map { "$_->{currency}:$_->{total}" } @{ $row{$E}{currencies} } ], [ 'EUR:100', 'USD:40' ], 'E is owed in two currencies: one line each, in the item\'s own currency' );
    is_deeply( [ @{ $row{$E} }{qw(balance open_total)} ], [ 150, 150 ], '... and 150 in the company currency (100 EUR at 1.1 and 40)' );
    is_deeply( [ @{ $row{$A} }{qw(credit_limit limit_used over_limit)} ], [ 250, 1, 250 ], 'A: a limit of 250 in use, over it by 250' );
    is_deeply( [ @{ $row{$B} }{qw(credit_limit limit_used over_limit)} ], [ 0, 0, 0 ], 'B: no limit' );
    is_deeply( [ @{ $row{$A} }{qw(payment_term payment_term_name)} ], [ $fx->{net30}, '30 Days' ], 'A: the payment term' );
    if ( $series >= 18 ) { is( $row{$A}{days_sales_outstanding}, 31, '18: days sales outstanding' ) }
    else { ok( !exists $row{$A}{days_sales_outstanding}, '16: no days sales outstanding' ) }
    my $past = run_op( $fake, 'credit.aged', partners => \@all, as_at => '2026-10-09' );
    my %pa = map { $_->{partner} => $_ } @{ $past->{rows} };
    is_deeply( $pa{$A}{currencies}[0]{amounts}, { current => 300, '1-30' => 0, '31-60' => 200, '61-90' => 0, 'over 90' => 0 }, 'as at 12 days ago: A2 is not yet due; A3 is 33 days past due' );
    is( $pa{$C}{currencies}[0]{amounts}{'1-30'}, 150, '... the payment dated later is left out' );
    my $other = run_op( $fake, 'credit.aged', partners => [ $A, $C ], as_at => $AS, buckets => '15,45' );
    is_deeply( $other->{rows}[0]{currencies}[0]{amounts}, { current => 100, '1-15' => 200, '16-45' => 200, 'over 45' => 0 }, 'bounds 15,45: A' );
    is_deeply( $other->{rows}[1]{currencies}[0]{amounts}, { current => 0, '1-15' => -50, '16-45' => 150, 'over 45' => 0 }, '... C: the unapplied credit is negative in 1-15' );
    my $p1 = run_op( $fake, 'credit.aged', partners => \@all, as_at => $AS, limit => 3 );
    is_deeply( [ $p1->{count}, $p1->{more} ], [ 3, 1 ], 'paging: three customers, more follow' );
    my $p2 = run_op( $fake, 'credit.aged', partners => \@all, as_at => $AS, limit => 3, offset => 3 );
    is_deeply( [ $p2->{count}, $p2->{more}, $p2->{rows}[0]{partner} ], [ 1, 0, $E ], '... the last page holds E' );
    is( run_op( $fake, 'credit.aged', partners => [$D], as_at => $AS )->{count}, 0, 'D: nothing open, no row' );
    my $every = run_op( $fake, 'credit.aged', as_at => $AS );
    is( $every->{count}, 4, 'no customer named: every customer with open items' );
    my $e = caught { run_op( $fake, 'credit.aged', as_at => '2026-02-30' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /as_at/, 'a date that does not exist: usage' );
    $e = caught { run_op( $fake, 'credit.aged', buckets => '30,30' ) };
    ok( $e && $e->kind eq 'usage', 'buckets that do not rise: usage' );
    $e = caught { run_op( $fake, 'credit.aged', limit => 0 ) };
    ok( $e && $e->kind eq 'usage', 'limit 0: usage' );
    $e = caught { run_op( $fake, 'credit.aged', partners => 'x' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /record ids/, 'a customer that is no id: usage' );

    # ===== credit.items
    my $it = run_op( $fake, 'credit.items', partner => $A, as_at => $AS );
    is( $it->{total}, 3, 'credit.items A: three open items' );
    my @rows = @{ $it->{rows} };
    is_deeply( [ map { $_->{name} } @rows ], [qw(INV/A3 INV/A2 INV/A1)], '... oldest due first' );
    is_deeply( [ map { $_->{days_past_due} } @rows ], [ 45, 10, 0 ], '... days past due' );
    is_deeply( [ map { $_->{age_days} } @rows ], [ 75, 40, 15 ], '... age since the invoice date (dated 30 days before it falls due)' );
    is_deeply( [ @{ $rows[0] }{qw(original paid residual residual_company currency)} ], [ 300, 100, 200, 200, 'USD' ], 'A3: 300 less 100 paid is 200' );
    is_deeply( [ map { "$_->{date}:$_->{amount}:$_->{journal}" } @{ $rows[0]{payments} } ], ['2026-10-16:100:Bank'], '... the payment applied, from the invoice\'s payments widget' );
    is_deeply( $rows[1]{payments}, [], 'A2: no payments' );
    is( $rows[2]{ref}, 'PO-1', 'A1: the reference' );
    is_deeply( [ @{ $rows[0]{pdf} }{qw(report available stored)} ], [ 'account.account_invoices', 1, undef ], 'the invoice PDF: the report, available, none stored' );
    is_deeply( $it->{totals}, [ { currency => 'USD', residual => 500, overdue => 400 } ], 'totals over the customer: 500, of which 400 past due' );
    is( $it->{partner_statement}, 1, 'partner_statement is installed' );
    my $stored = $fake->insert( 'ir.attachment', { name => 'INV_A3.pdf', mimetype => 'application/pdf', res_model => 'account.move', res_id => $a3, type => 'binary' } );
    is( run_op( $fake, 'credit.items', partner => $A, as_at => $AS )->{rows}[0]{pdf}{stored}, $stored, 'a stored PDF is reported by its attachment id' );
    my $pg = run_op( $fake, 'credit.items', partner => $A, as_at => $AS, limit => 2, offset => 2 );
    is_deeply( [ $pg->{count}, $pg->{total}, $pg->{more} ], [ 1, 3, 0 ], 'paged: the last item' );
    my $ci = run_op( $fake, 'credit.items', partner => $C, as_at => $AS );
    is_deeply( [ map { $_->{residual} } @{ $ci->{rows} } ], [ 150, -50 ], 'C: the invoice and the unapplied payment as a negative item' );
    $e = caught { run_op( $fake, 'credit.items', partner => 999 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'unknown-partner', 'an unknown customer is refused unknown-partner' );

    # ===== credit.followup
    my $f = run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS );
    is( $f->{total}, 4, 'credit.followup: A, B, C and E are overdue' );
    is_deeply( [ map { $_->{partner} } @{ $f->{rows} } ], [ $B, $A, $C, $E ], '... oldest due first: B, A, C, E' );
    my %fr = map { $_->{partner} => $_ } @{ $f->{rows} };
    is_deeply( [ @{ $fr{$A} }{qw(overdue_total oldest_due days_past_due overdue_count)} ], [ 400, '2026-09-06', 45, 2 ], 'A by hand: 200 + 200 overdue, oldest due 45 days ago, A1 is not due' );
    is_deeply( [ @{ $fr{$B} }{qw(overdue_total oldest_due days_past_due)} ], [ 900, '2026-06-13', 130 ], 'B by hand: 900, oldest 130 days' );
    is_deeply( [ @{ $fr{$C} }{qw(overdue_total oldest_due overdue_count unapplied_credit)} ], [ 150, '2026-09-21', 1, 50 ], 'C: 150, one item, 50 unapplied' );
    is_deeply( [ map { "$_->{currency}:$_->{overdue}" } @{ $fr{$E}{currencies} } ], [ 'EUR:100', 'USD:40' ], 'E: the overdue amount per currency' );
    is( $fr{$E}{overdue_total}, 150, '... and 150 in the company currency' );
    is_deeply( [ map { $_->{name} } @{ $fr{$A}{items} } ], [qw(INV/A3 INV/A2)], 'A: the overdue items' );
    is( $fr{$A}{last_sent}, undef, 'nothing sent: no last contact' );
    is_deeply( [ $fr{$A}{notes}, $fr{$A}{activities}, $fr{$A}{sent} ], [ [], [], [] ], '... no notes, activities or sent lines' );
    is( $fr{$A}{balance}, 500, 'A: the balance' );
    is_deeply( [ map { $_->{partner} } @{ run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS, order => 'amount' )->{rows} } ], [ $B, $A, $C, $E ], 'order amount: 900, 400, 150 (C before E by id)' );
    is_deeply( [ map { $_->{partner} } @{ run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS, order => 'name' )->{rows} } ], [ $A, $B, $C, $E ], 'order name' );
    is_deeply( [ map { $_->{partner} } @{ run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS, min_amount => '500' )->{rows} } ], [$B], 'min_amount 500: B alone' );
    is_deeply( [ map { "$_->{partner}:$_->{overdue_total}" } @{ run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS, min_days => 31 )->{rows} } ], [ "$B:900", "$A:200" ], 'min_days 31: B 900 and A 200' );
    is( run_op( $fake, 'credit.followup', partners => [$A], as_at => '2026-11-05', min_days => 0 )->{rows}[0]{overdue_total}, 500, 'min_days 0 on the day A1 falls due: it counts' );
    my $pgf = run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS, limit => 3, offset => 2 );
    is_deeply( [ $pgf->{count}, $pgf->{total}, $pgf->{more} ], [ 2, 4, 0 ], 'paged: the last two' );
    ok( !exists run_op( $fake, 'credit.followup', partners => [$A], as_at => $AS, with_items => 0 )->{rows}[0]{items}, 'with_items 0: no item lists' );
    $e = caught { run_op( $fake, 'credit.followup', order => 'random' ) };
    ok( $e && $e->kind eq 'usage', 'an order off the list: usage' );
    $e = caught { run_op( $fake, 'credit.followup', min_amount => 'lots' ) };
    ok( $e && $e->kind eq 'usage', 'min_amount that is no number: usage' );
    $e = caught { run_op( $fake, 'credit.followup', templates => ['credit_test.no_such'] ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'unknown-template', 'a template that is not there: refused unknown-template' );

    # ===== credit.note
    ok( hold( run_op( $fake, 'credit.note', partner => 999, note => 'x' ), 'unknown-partner' ), 'credit.note: an unknown customer is held' );
    ok( hold( run_op( $fake, 'credit.note', partner => $A ), 'empty' ), '... nothing to say: held empty' );
    ok( hold( run_op( $fake, 'credit.note', partner => $A, note => 'x', invoice => $b1 ), 'unknown-invoice' ), '... an invoice of another customer: held' );
    $e = caught { run_op( $fake, 'credit.note', partner => $A, kind => 'shout', note => 'x' ) };
    ok( $e && $e->kind eq 'usage', '... a kind off the list: usage' );
    $e = caught { run_op( $fake, 'credit.note', partner => $A, kind => 'promise', note => 'x' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /promise_date/, '... a promise needs date and amount' );
    $e = caught { run_op( $fake, 'credit.note', partner => $A, kind => 'promise', promise_date => $AS, promise_amount => '0' ) };
    ok( $e && $e->kind eq 'usage', '... a promise of nothing: usage' );
    my ( $np, $nr ) = go( $fake, 'credit.note', partner => $A, note => "Spoke to accounts.\nThey will check." );
    is_deeply( $np->buckets, { note => 1 }, '... a note is one change' );
    ok( $nr->ok, '... applied' ) or diag explain $nr->to_hash->{failed_changes};
    my ( undef, $cr ) = go( $fake, 'credit.note', partner => $A, kind => 'call', note => 'Called, no answer.' );
    my ( $pp, $pr ) = go( $fake, 'credit.note', partner => $A, kind => 'promise', promise_date => '2026-10-28', promise_amount => '200', note => 'After the board.', activity_due => '2026-10-28', activity_summary => 'Chase A' );
    is_deeply( $pp->buckets, { note => 1, activity => 1 }, 'a promise with an activity: two changes' );
    is( $pp->input_count, 2, '... counted as two' );
    ok( $pr->ok, '... applied' ) or diag explain $pr->to_hash->{failed_changes};
    my ($subject) = map { $_->{subject} } grep { ( $_->{subject} // '' ) =~ /promise/ } values %{ $fake->{data}{'mail.message'} };
    is( $subject, 'Credit promise: 200.00 USD by 2026-10-28', 'the promise\'s subject states date and amount' );
    my ( undef, $ir ) = go( $fake, 'credit.note', partner => $A, note => 'On the invoice.', invoice => $a2 );
    ok( $ir->ok, 'a note on the customer\'s own invoice' );
    my ( $ap, $ar ) = go( $fake, 'credit.note', partner => $A, activity_due => '2026-11-01' );
    is_deeply( $ap->buckets, { activity => 1 }, 'an activity alone' );
    ok( $ar->ok, '... applied' );
    my ($made) = grep { ( $_->{summary} // '' ) eq 'Credit follow-up' } values %{ $fake->{data}{'mail.activity'} };
    is_deeply( [ @$made{qw(res_id date_deadline user_id)} ], [ $A, '2026-11-01', 2 ], '... on the customer, due then, for the login' );
    ok( hold( run_op( $fake, 'credit.note', partner => $A, activity_due => '2026-11-01', activity_type => 'mail.no_such_type' ), 'unknown-activity-type' ), 'an unknown activity type is held' );
    my $fn = run_op( $fake, 'credit.followup', partners => [$A], as_at => $AS );
    my $notes = $fn->{rows}[0]{notes};
    is_deeply( [ map { $_->{kind} } @$notes ], [qw(note promise call note)], 'credit.followup reads the notes back, newest first' ) or diag explain $notes;
    my ($prom) = grep { $_->{kind} eq 'promise' } @$notes;
    is_deeply( [ @$prom{qw(promise_date promise_amount promise_currency on record)} ], [ '2026-10-28', 200, 'USD', 'res.partner', $A ], '... the promise: date, amount, currency' );
    like( $prom->{text}, qr/After the board/, '... its text' );
    is( $prom->{by_name}, 'Test Operator', '... by the login' );
    is( ( grep { $_->{on} eq 'account.move' } @$notes )[0]{record}, $a2, 'the note on the invoice names the invoice' );
    is( $fn->{rows}[0]{activities}[0]{summary}, 'Chase A', 'the activity is listed' ) or diag explain $fn->{rows}[0]{activities};
    is( scalar @{ run_op( $fake, 'credit.followup', partners => [$A], as_at => $AS, max_notes => 2 )->{rows}[0]{notes} }, 2, 'max_notes 2: the two newest' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), ( apply( $fake, run_op( $fake, 'credit.note', partner => $B, note => 'to undo' ) ) )[1] . '/journal.jsonl' );
    my ($rres) = apply( $fake, $rev );
    ok( $rres->ok, 'a note is taken back by revert' );
    is_deeply( run_op( $fake, 'credit.followup', partners => [$B], as_at => $AS )->{rows}[0]{notes}, [], '... and followup reads none' );

    # ===== credit.remind
    my $T = $fx->{tpl_remind};
    my $plan = run_op( $fake, 'credit.remind', partners => [ $A, $B ], template => $T );
    is_deeply( $plan->buckets, { mail => 2, log => 2 }, 'credit.remind: a mail and a chatter line for each customer' ) or diag explain $plan->buckets;
    is( $plan->input_count, 2, '... two rows' );
    my $text = join "\n", @{ $plan->notes };
    like( $text, qr/subject: Reminder for Customer A/, 'the plan shows the rendered subject' );
    like( $text, qr/to: Customer A <a\@example\.invalid>/, '... the recipient' );
    like( $text, qr/attachments: none/, '... no attachment' );
    ok( ( grep { $_->{action} eq 'create' && $_->{support} } @{ $plan->changes } ) == 2, '... the lines are support changes (outside the count)' );
    ok( hold( run_op( $fake, 'credit.remind', partners => [$A], template => 'credit_test.no_such' ), 'unknown-template' ), 'an unknown template is held' );
    ok( hold( run_op( $fake, 'credit.remind', partners => [999], template => $T ), 'unknown-record' ), 'an unknown customer is held' );
    ok( hold( run_op( $fake, 'credit.remind', partners => [$D], template => $T, attach => 1, as_at => $AS ), 'nothing-to-attach' ), 'attach for a customer with nothing overdue: held' );
    ok( hold( run_op( $fake, 'credit.remind', partners => [$A], template => $fx->{template} ), 'template-model' ), 'an invoice template is held template-model' );
    $e = caught { run_op( $fake, 'credit.remind', template => $T ) };
    ok( $e && $e->kind eq 'usage', 'no customer: usage' );
    $e = caught { run_op( $fake, 'credit.remind', partners => [$A], template => $T, report_source => 'fetch' ) };
    ok( $e && $e->kind eq 'usage', 'report_source off the list: usage' );
    $e = caught { run_op( $fake, 'credit.remind', partners => [$A], rows => "$tmp/none.jsonl", template => $T ) };
    ok( $e && $e->kind eq 'usage', 'rows and customers together: usage' );
    @asked = ();
    my $with = run_op( $fake, 'credit.remind', partners => [$B], template => $T, attach => 1, as_at => $AS, report_source => 'render' );
    is_deeply( [ map { "$_->{report}:@{ $_->{ids} }" } @asked ], [ "account.account_invoices:$b2", "account.account_invoices:$b1" ], 'attach: the overdue invoices are printed, oldest due first' ) or diag explain \@asked;
    is_deeply( [ map { $_->{source} } @asked ], [ 'render', 'render' ], '... as the report_source says' );
    is( $asked[0]{model}, undef, '... each of the invoice report\'s own model' );
    like( join( "\n", @{ $with->notes } ), qr/attachments: account\.account_invoices-\d+\.pdf, account\.account_invoices-\d+\.pdf/, '... both in the plan' );
    my ($wm) = grep { $_->{action} eq 'create' } @{ $with->changes };
    like( $wm->{vals}{body}, qr/invoices \d+, \d+ attached/, 'the chatter line says which invoices were attached' );
    @asked = ();
    my $own = run_op( $fake, 'credit.remind', partners => [$B], template => $T, attach => 1, invoices => [$b1], as_at => $AS );
    is_deeply( [ map { "@{ $_->{ids} }" } @asked ], [$b1], 'invoices named: those are attached, not the overdue ones' );

    my ( $rp, $rr ) = go( $fake, 'credit.remind', partners => [$A], template => $T );
    ok( $rr->ok && $rr->verified == 2, 'a reminder to A is applied: the mail and the line in the chatter, both read back' ) or diag explain $rr->to_hash->{failed_changes};
    is( scalar( () = grep { ( $_->{subject} // '' ) eq 'Reminder for Customer A' && ( $_->{model} // '' ) eq 'res.partner' } values %{ $fake->{data}{'mail.message'} } ), 1, '... the comment Odoo posted is on the customer' );
    my ($log) = grep { ( $_->{subject} // '' ) =~ /^Credit reminder sent/ } values %{ $fake->{data}{'mail.message'} };
    is_deeply( [ map { ref $_ && Odoo::JSON::is_bool($_) ? ( $_ ? 1 : 0 ) : $_ } @$log{qw(model res_id subject is_internal subtype_id)} ], [ 'res.partner', $A, "Credit reminder sent: Overdue reminder [$T]", 1, $fx->{subtype_note} ], 'the line in the chatter: internal note, template named by name and id' );
    my $fl = run_op( $fake, 'credit.followup', partners => \@all, as_at => $AS, templates => [$T] );
    my %fl = map { $_->{partner} => $_ } @{ $fl->{rows} };
    is_deeply( [ @{ $fl{$A}{last_sent} }{qw(kind template template_name by_name)} ], [ 'reminder', $T, 'Overdue reminder', 'Test Operator' ], 'credit.followup: the last reminder, its template and who' );
    like( $fl{$A}{last_sent}{date}, qr/\d/, '... dated' ) if $fl{$A}{last_sent}{date};
    is( $fl{$B}{last_sent}, undef, 'B was not written to' );
    is( run_op( $fake, 'credit.followup', partners => [$A], as_at => $AS, templates => [ $fx->{tpl_statement} ] )->{rows}[0]{last_sent}, undef, 'asked about another template: none' );
    is( scalar @{ $fl{$A}{sent} }, 1, 'sent lists the last of each template' );
    is( scalar @{ $fl{$A}{notes} }, 4, 'the sent line is no note' );

    # rows
    my $rows = put( "$tmp/remind$series.jsonl", JSON::PP::encode_json( { partner => $C, template => $T } ) . "\n" . JSON::PP::encode_json( { partner => $B, template => $T, also => [$A] } ) . "\n" );
    my $rpl = run_op( $fake, 'credit.remind', rows => $rows );
    is_deeply( $rpl->buckets, { mail => 2, log => 2 }, 'rows: two customers, each previewed' );
    like( join( "\n", @{ $rpl->notes } ), qr/to: Customer B <b\@example\.invalid>, Customer A/, '... the extra recipient beside the template\'s' );
    my $csv = put( "$tmp/remind$series.csv", "partner,template,attach\n$B,$T,0\n$C,$T,\n" );
    is_deeply( run_op( $fake, 'credit.remind', rows => $csv )->buckets, { mail => 2, log => 2 }, 'a csv rows file' );
    is_deeply( run_op( $fake, 'credit.remind', items => [ { partner => $C }, { partner => $B } ], template => $T )->buckets, { mail => 2, log => 2 }, 'items: the top-level template is the default' );
    my $bad = put( "$tmp/bad$series.jsonl", JSON::PP::encode_json( { template => $T } ) . "\n" . JSON::PP::encode_json( { partner => $C } ) . "\n" );
    my $bp = run_op( $fake, 'credit.remind', rows => $bad );
    is_deeply( $bp->buckets, { invalid => 2 }, 'a row with no customer, and a row with no template: held invalid' );
    is( $bp->input_count, 2, '... counted' );
    $e = caught { run_op( $fake, 'credit.remind', rows => put( "$tmp/x.txt", 'x' ) ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /\.jsonl, \.json or \.csv/, 'a rows file of another kind: usage' );
    my ($rrp, $rrr) = go( $fake, 'credit.remind', rows => $rows );
    ok( $rrr->ok && $rrr->verified == 4, 'the rows are applied' ) or diag explain $rrr->to_hash->{failed_changes};
    my ($revp) = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $rrr->to_hash->{journal} );
    is( scalar( grep { $_->{action} eq 'hold' } @{ $revp->changes } ), 2, 'revert holds each mail irreversible' ) or diag explain $revp->changes;
    is( scalar( grep { $_->{action} eq 'unlink' && $_->{model} eq 'mail.message' } @{ $revp->changes } ), 2, '... and removes each chatter line' );

    # ===== credit.statement
    @asked = ();
    my $S = $fx->{tpl_statement};
    my $sp = run_op( $fake, 'credit.statement', partners => [$B], template => $S, as_at => $AS );
    is_deeply( $sp->buckets, { mail => 1, log => 1 }, 'credit.statement: a mail and a chatter line' );
    is( scalar @asked, 1, 'the statement is rendered once, at planning' );
    my $o = $asked[0];
    is_deeply( [ @$o{qw(report model inline source)} ], [ 'partner_statement.action_print_outstanding_statement', 'res.partner', 1, 'render' ], '... by the outstanding statement\'s action, of the customer' );
    is_deeply( $o->{ids}, [$B], '... for the customer' );
    my %opt = %{ $o->{options} };
    is_deeply( [ @opt{qw(date_end company_id account_type aging_type)} ], [ $AS, 1, 'asset_receivable', 'days' ], 'the options are the wizard\'s data: date, company, receivable, aged by days' );
    is_deeply( $opt{partner_ids}, [$B], '... the customer' );
    ok( $opt{is_outstanding} && $opt{show_aging_buckets} && !$opt{show_only_overdue} && !$opt{filter_non_due_partners} && !$opt{filter_negative_balances}, '... the outstanding flavour, buckets shown' );
    is_deeply( $opt{excluded_accounts_ids}, [], '... nothing excluded' );
    like( join( "\n", @{ $sp->notes } ), qr/attachments: partner_statement\.action_print_outstanding_statement-\d+\.pdf/, 'the plan shows the statement attached' );
    my ($sc) = grep { $_->{action} eq 'custom' } @{ $sp->changes };
    like( MIME::Base64::decode_base64( $sc->{vals}{attachments}[0]{datas} ), qr/\A%PDF-fake/, '... the PDF Odoo rendered' );
    my ($slog) = grep { $_->{action} eq 'create' } @{ $sp->changes };
    like( $slog->{vals}{body}, qr/Outstanding statement as at 2026-10-21 \(2 pages\)/, 'the chatter line says what was sent' );
    @asked = ();
    run_op( $fake, 'credit.statement', partners => [$C], template => $S, kind => 'activity', date_start => '2026-07-01', as_at => $AS, aging => 'months', buckets => 0, only_overdue => 1 );
    $o = $asked[0];
    is( $o->{report}, 'partner_statement.action_print_activity_statement', 'activity: the activity statement\'s action' );
    ok( $o->{options}{is_activity} && !exists $o->{options}{is_outstanding}, '... its flavour' );
    is_deeply( [ @{ $o->{options} }{qw(date_start aging_type)} ], [ '2026-07-01', 'months' ], '... the range start and aging by months' );
    ok( !$o->{options}{show_aging_buckets} && $o->{options}{show_only_overdue}, '... buckets off, only overdue' );
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S, kind => 'activity' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /date_start/, 'activity without date_start: usage' );
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S, kind => 'activity', date_start => '2026-12-01', as_at => $AS ) };
    ok( $e && $e->kind eq 'usage', 'a range that starts after it ends: usage' );
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S, kind => 'yearly' ) };
    ok( $e && $e->kind eq 'usage', 'a kind off the list: usage' );
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S, aging => 'weeks' ) };
    ok( $e && $e->kind eq 'usage', 'aging off the list: usage' );
    ok( hold( run_op( $fake, 'credit.statement', partners => [999], template => $S ), 'unknown-record' ), 'an unknown customer is held' );
    ok( hold( run_op( $fake, 'credit.statement', partners => [$C], template => 'credit_test.no_such' ), 'unknown-template' ), 'an unknown template is held' );
    my ( $sap, $sar ) = go( $fake, 'credit.statement', partners => [$B], template => $S, as_at => $AS );
    ok( $sar->ok && $sar->verified == 2, 'the statement mail is applied' ) or diag explain $sar->to_hash->{failed_changes};
    my ($posted) = grep { ( $_->{model} // '' ) eq 'res.partner' && $_->{res_id} == $B && @{ $_->{attachment_ids} // [] } } values %{ $fake->{data}{'mail.message'} };
    is( scalar @{ $posted->{attachment_ids} }, 1, '... with the statement attached' );
    my $sl = run_op( $fake, 'credit.followup', partners => [$B], as_at => $AS, templates => [$S] );
    is_deeply( [ @{ $sl->{rows}[0]{last_sent} }{qw(kind template_name)} ], [ 'statement', 'Statement' ], 'credit.followup reads the statement as the last contact for its template' );

    # a PDF the caller supplies, and a rows file that mixes both
    my $pdf = put( "$tmp/own.pdf", "%PDF-1.4\nown statement\n" );
    @asked = ();
    my $fp = run_op( $fake, 'credit.statement', partners => [$C], template => $S, file => $pdf );
    is( scalar @asked, 0, 'file: no statement is rendered' );
    my ($fc) = grep { $_->{action} eq 'custom' } @{ $fp->changes };
    is( $fc->{vals}{attachments}[0]{name}, 'own.pdf', '... the caller\'s PDF is attached as it is' );
    like( MIME::Base64::decode_base64( $fc->{vals}{attachments}[0]{datas} ), qr/own statement/, '... its bytes' );
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S, file => "$tmp/missing.pdf" ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /cannot read/, 'a file that is not there: usage' );
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S, file => put( "$tmp/notpdf.pdf", 'hello' ) ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /not a PDF/, 'a file that is no PDF: usage' );
    my $srows = put( "$tmp/st$series.jsonl", JSON::PP::encode_json( { partner => $A, template => $S } ) . "\n" . JSON::PP::encode_json( { partner => $C, template => $S, file => $pdf } ) . "\n" );
    @asked = ();
    my $srp = run_op( $fake, 'credit.statement', rows => $srows, as_at => $AS );
    is_deeply( $srp->buckets, { mail => 2, log => 2 }, 'rows: two customers, one rendered and one supplied' );
    is( scalar @asked, 1, '... one render' );

    # without partner_statement
    $fake->{data}{'ir.module.module'}{ $fx->{ps} }{state} = 'uninstalled';
    $e = caught { run_op( $fake, 'credit.statement', partners => [$C], template => $S ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'needs-partner-statement' && $e->message =~ /partner_statement/, 'without partner_statement: refused, saying so' );
    like( $e->fix, qr/give file/, '... and the fix names the file parameter' ) if $e;
    is_deeply( run_op( $fake, 'credit.statement', partners => [$C], template => $S, file => $pdf )->buckets, { mail => 1, log => 1 }, '... a supplied PDF still goes' );
    is( run_op( $fake, 'credit.items', partner => $A, as_at => $AS )->{partner_statement}, 0, 'credit.items says partner_statement is not installed' );
    $e = caught { run_op( $fake, 'credit.statement', rows => $srows, as_at => $AS ) };
    ok( $e && $e->code eq 'needs-partner-statement', 'a rows file with a customer that has no file: refused as well' );
    $fake->{data}{'ir.module.module'}{ $fx->{ps} }{state} = 'installed';
}

# core.mail documents, which the statement stands on (core.report options: t/48-core-report.t)
{
    my ( $fake, $fx ) = Odoo::Test::CreditFixture->fake( series => 16 );
    my $A = $fx->partner('A');
    my $docs = [ { name => 'x.pdf', mimetype => 'application/pdf', content_base64 => MIME::Base64::encode_base64( '%PDF-x', '' ) } ];
    my $p = run_op( $fake, 'core.mail', model => 'res.partner', record => $A, template => $fx->{tpl_remind}, documents => $docs );
    like( join( "\n", @{ $p->notes } ), qr/attachments: x\.pdf/, 'core.mail documents: the plan lists the caller\'s file' );
    my $bad = run_op( $fake, 'core.mail', model => 'res.partner', record => $A, template => $fx->{tpl_remind}, documents => [ { name => 'x' } ] );
    ok( hold( $bad, 'invalid' ), '... a document with no content is held invalid' );
}

done_testing;
