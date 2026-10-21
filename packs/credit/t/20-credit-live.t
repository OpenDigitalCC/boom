use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Temp qw(tempdir);
use JSON::PP ();
use HTTP::Tiny;
use MIME::Base64 ();
use Time::Piece ();
use Time::Seconds ();
use lib 't/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

# The credit pack (packs/credit, docs/specs/credit-1.md) live on a disposable Odoo 16 or 18 with account, partner_statement
# and a mail catcher behind the outgoing mail server. Under a fresh stamp four customers (addresses at example.invalid) are
# made with posted invoices at several ages, a partial payment, an unapplied payment, a fully paid invoice and a credit limit,
# and a mail.template on res.partner. Then:
#
#   1. credit.aged against figures worked out by hand (the buckets, the limit and how far over it, the date filter, other
#      bucket bounds, paging);
#   2. credit.items for one customer (the payment applied, the totals, the invoice PDF) and credit.followup (overdue totals,
#      oldest due date, thresholds, the three orders, unapplied credit);
#   3. credit.note: a note, a call, a promise with an activity and a note on an invoice, read back by credit.followup;
#   4. credit.remind: the plan as the dry run, the holds, one customer with the overdue invoices attached and one without,
#      the rows form, the mail and its PDFs found in the catcher, the line in the chatter and credit.followup's last contact;
#   5. credit.statement: the statement Odoo renders (partner_statement), checked as text, sent to the catcher; the activity
#      statement; a PDF the caller supplies;
#   6. everything the stamp made is removed, and the outgoing server a run made is removed even if the test dies.
#
# FACT lines are what the run saw, for MAPPER-SPEC and the test record. Gated: ODOO_OOM_LIVE_REPORT_CONF is a password
# config (live-proof.sh sets it), ODOO_OOM_LIVE_CREDIT=1, ODOO_OOM_MAILCATCHER the catcher (default http://127.0.0.1:8025).

my $conf_path = $ENV{ODOO_OOM_LIVE_REPORT_CONF} // '';
plan skip_all => 'set ODOO_OOM_LIVE_REPORT_CONF to a password ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_CREDIT=1 to run the credit pack live' if ( $ENV{ODOO_OOM_LIVE_CREDIT} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;
use Odoo::Test::HelpdeskMail;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $catcher = $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';

my $tmp = tempdir( 'credit-XXXX', DIR => $runs, CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'] );
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'run-XXXX', DIR => $tmp );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub journal ($res) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return @$ch }
sub failed ($res) { return grep { ( $_->{outcome} // '' ) eq 'failed' } journal($res) }
sub hold ( $plan, $bucket ) { return ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh; $path }

my %conn = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file);
$conn{api_key_file} //= $cfg->get('password_file');
my $odoo = Odoo::Client->new(%conn);
my $series = $odoo->server_series;
plan skip_all => "the credit pack is met on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
ok( $odoo->uid, "signed in on Odoo $series" );
my $have = sub ($name) { scalar @{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ], ['name'] ) } };
plan skip_all => 'account, mail and partner_statement are needed' if !( $have->('account') && $have->('mail') && $have->('partner_statement') );

my $stamp = 'CR1' . substr( time, -6 ) . 'x' . $series;
my $T = JSON::PP::true;
my $F = JSON::PP::false;
my $today = Time::Piece::localtime()->ymd;
sub ago ($days) { return ( Time::Piece->strptime( $today, '%Y-%m-%d' ) - $days * Time::Seconds::ONE_DAY )->ymd }
sub ahead ($days) { return ago( -$days ) }
my ( %P, @invoices, @payments, @templates, $server, @left, @mailpit );
sub gone ( $model, $id ) { return !@{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) } }
sub read1 ( $model, $id, @f ) { return $odoo->model($model)->read_one( $id, [@f] ) }

my $cleanup = sub {
    local $@;
    my @partners = grep { $_ } values %P;
    my @lines = @partners ? @{ $odoo->model('account.move.line')->search( [ [ 'partner_id', 'in', \@partners ] ] ) } : ();
    eval { $odoo->execute_kw( 'account.move.line', 'remove_move_reconcile', [ \@lines ] ) } if @lines;
    for my $p ( reverse @payments ) {
        next if gone( 'account.payment', $p );
        eval { $odoo->execute_kw( 'account.payment', 'action_draft', [ [$p] ] ) };
        eval { $odoo->execute_kw( 'account.payment', 'action_cancel', [ [$p] ] ) };
        eval { $odoo->model('account.payment')->unlink( [$p] ) };
        push @left, "account.payment $p" if !gone( 'account.payment', $p );
    }
    for my $mv ( reverse @invoices ) {
        next if gone( 'account.move', $mv );
        eval { $odoo->execute_kw( 'account.move', 'button_draft', [ [$mv] ] ) };
        eval { $odoo->execute_kw( 'account.move', 'button_cancel', [ [$mv] ] ) };
        eval { $odoo->model('account.move')->unlink( [$mv] ) };
        push @left, "account.move $mv" if !gone( 'account.move', $mv );
    }
    for my $t (@templates) {
        eval { $odoo->model('mail.template')->unlink( [$t] ) } if !gone( 'mail.template', $t );
        push @left, "mail.template $t" if !gone( 'mail.template', $t );
    }
    for my $p (@partners) {
        eval { $odoo->model('res.partner')->unlink( [$p] ) };
        if ( !gone( 'res.partner', $p ) ) {
            eval { $odoo->model('res.partner')->write( [$p], { active => $F } ) };
            push @left, "res.partner $p (archived)";
        }
    }
    Odoo::Test::HelpdeskMail::remove( $odoo, $server ) if $server;
    if (@mailpit) {
        my $http = HTTP::Tiny->new( timeout => 10 );
        $http->request( 'DELETE', "$catcher/api/v1/messages", { headers => { 'Content-Type' => 'application/json' }, content => JSON::PP::encode_json( { IDs => \@mailpit } ) } );
    }
    %P = ();
};
END { $cleanup->() if $cleanup && %P }

my ( $up, $srv ) = Odoo::Test::HelpdeskMail::prepare( $odoo, $catcher, $stamp );
$server = $srv;
plan skip_all => 'the mail catcher does not answer' if !$up;

# --- the fixture ---------------------------------------------------------------------------------------------------------
my $co = $odoo->model('res.company')->read_one( $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0], [ 'currency_id', 'name' ] );
for my $k (qw(A B C D)) {
    $P{$k} = $odoo->model('res.partner')->create( { name => "OOM credit $k $stamp", email => lc("$k-$stamp") . '@example.invalid' } );
}
$odoo->model('res.partner')->write( [ $P{A} ], { use_partner_credit_limit => $T, credit_limit => 250 } );
my $sale_journal = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ] ], limit => 1 )->[0];
my $bank_journal = $odoo->model('account.journal')->search( [ [ 'type', '=', 'bank' ] ], limit => 1 )->[0];
# an invoice of a stated amount (no tax), dated 30 days before it falls due, posted
sub new_invoice ( $who, $amount, $due ) {
    my $date = Time::Piece->strptime( $due, '%Y-%m-%d' ) - 30 * Time::Seconds::ONE_DAY;
    my $id = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $P{$who}, journal_id => $sale_journal, invoice_date => $date->ymd, invoice_date_due => $due,
        invoice_line_ids => [ [ 0, 0, { name => "$stamp $who line", quantity => 1, price_unit => $amount, tax_ids => [ [ 6, 0, [] ] ] } ] ] } );
    push @invoices, $id;
    $odoo->execute_kw( 'account.move', 'action_post', [ [$id] ] );
    return $id;
}
sub new_payment ( $who, $amount, $date ) {
    my $id = $odoo->model('account.payment')->create( { payment_type => 'inbound', partner_type => 'customer', partner_id => $P{$who}, amount => $amount, date => $date, journal_id => $bank_journal } );
    push @payments, $id;
    $odoo->execute_kw( 'account.payment', 'action_post', [ [$id] ] );
    return $id;
}
sub rcv ( $model, $id ) {
    my $mv = $model eq 'account.payment' ? read1( $model, $id, 'move_id' )->{move_id}[0] : $id;
    return $odoo->model('account.move.line')->search_read( [ [ 'move_id', '=', $mv ], [ 'account_id.account_type', '=', 'asset_receivable' ] ], [ 'id', 'amount_residual' ] )->[0]{id};
}
sub settle ( $inv, $pay ) { $odoo->execute_kw( 'account.move.line', 'reconcile', [ [ rcv( 'account.move', $inv ), rcv( 'account.payment', $pay ) ] ] ) }

my %inv;
$inv{A1} = new_invoice( 'A', 100, ahead(15) );
$inv{A2} = new_invoice( 'A', 200, ago(10) );
$inv{A3} = new_invoice( 'A', 300, ago(45) );
settle( $inv{A3}, new_payment( 'A', 100, ago(5) ) );
$inv{B1} = new_invoice( 'B', 400, ago(75) );
$inv{B2} = new_invoice( 'B', 500, ago(130) );
$inv{C1} = new_invoice( 'C', 150, ago(30) );
new_payment( 'C', 50, ago(5) );
$inv{D1} = new_invoice( 'D', 80, ago(20) );
settle( $inv{D1}, new_payment( 'D', 80, ago(18) ) );
my $due1 = read1( 'account.move.line', rcv( 'account.move', $inv{C1} ), 'date_maturity' )->{date_maturity};
is( $due1, ago(30), 'the invoice item falls due on the date asked' );
my $bal = sub ($who) { read1( 'res.partner', $P{$who}, 'credit' )->{credit} };
is_deeply( [ map { $bal->($_) + 0 } qw(A B C D) ], [ 500, 900, 100, 0 ], "seeded under stamp $stamp: Odoo's own balances are 500, 900, 100 and 0" );
my @all = ( $P{A}, $P{B}, $P{C}, $P{D} );
fact( 'today', $today );

# === 1. credit.aged ===============================================================================================================
my %by_name;
{
    my $e = refused { run_op( 'credit.aged', as_at => '2026-13-40' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /as_at/, 'credit.aged: a date that is not one is a usage error' );
    $e = refused { run_op( 'credit.aged', buckets => '60,30' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /rising order/, '... buckets out of order likewise' );
    my $r = run_op( 'credit.aged', partners => \@all, as_at => $today );
    is( $r->{count}, 3, 'customers with open items: A, B and C (D is paid in full)' ) or diag explain $r;
    is_deeply( [ map { $_->{label} } @{ $r->{buckets} } ], [ 'current', '1-30', '31-60', '61-90', 'over 90' ], '... the default buckets' );
    %by_name = map { $_->{partner} => $_ } @{ $r->{rows} };
    my $amt = sub ($who) { $by_name{ $P{$who} }{currencies}[0]{amounts} };
    is_deeply( $amt->('A'), { current => 100, '1-30' => 200, '31-60' => 200, '61-90' => 0, 'over 90' => 0 }, 'A: 100 current, 200 at 10 days, 200 at 45 days (300 less the 100 paid)' ) or diag explain $amt->('A');
    is_deeply( $amt->('B'), { current => 0, '1-30' => 0, '31-60' => 0, '61-90' => 400, 'over 90' => 500 }, 'B: 400 at 75 days and 500 at 130' ) or diag explain $amt->('B');
    is_deeply( $amt->('C'), { current => 0, '1-30' => 100, '31-60' => 0, '61-90' => 0, 'over 90' => 0 }, 'C: 150 at exactly 30 days less the unapplied 50 (dated 5 days ago) is 100 in 1-30' ) or diag explain $amt->('C');
    is_deeply( [ map { $by_name{ $P{$_} }{currencies}[0]{total} } qw(A B C) ], [ 500, 900, 100 ], '... the totals' );
    is_deeply( [ map { $by_name{ $P{$_} }{balance} } qw(A B C) ], [ 500, 900, 100 ], '... equal Odoo\'s own credit of each customer' );
    is( $by_name{ $P{A} }{open_total}, 500, '... and the company-currency sum of the items' );
    is( $by_name{ $P{A} }{currencies}[0]{currency}, $r->{currency}, '... in the company currency' );
    is_deeply( [ @{ $by_name{ $P{A} } }{qw(credit_limit limit_used over_limit)} ], [ 250, 1, 250 ], 'A: a credit limit of 250 in use, the balance 500 is over it by 250' );
    is_deeply( [ @{ $by_name{ $P{B} } }{qw(limit_used over_limit)} ], [ 0, 0 ], 'B: no limit in use, none over' );
    is( $by_name{ $P{A} }{name}, "OOM credit A $stamp", '... the name' );
    fact( 'row keys', join( ',', sort keys %{ $by_name{ $P{A} } } ) );
    fact( 'A payment term', $by_name{ $P{A} }{payment_term_name} // '' );

    my $past = run_op( 'credit.aged', partners => \@all, as_at => ago(12) );
    my %pa = map { $_->{partner} => $_ } @{ $past->{rows} };
    is_deeply( $pa{ $P{A} }{currencies}[0]{amounts}, { current => 300, '1-30' => 0, '31-60' => 200, '61-90' => 0, 'over 90' => 0 }, 'as at 12 days ago: A2 is not yet due, A3 is 33 days past due' ) or diag explain $pa{ $P{A} }{currencies}[0]{amounts};
    is_deeply( $pa{ $P{C} }{currencies}[0]{amounts}{'1-30'}, 150, '... and C\'s unapplied payment (dated later) is left out' );

    my $other = run_op( 'credit.aged', partners => \@all, as_at => $today, buckets => '15,45' );
    is_deeply( [ map { $_->{label} } @{ $other->{buckets} } ], [ 'current', '1-15', '16-45', 'over 45' ], 'other bounds: 15,45' );
    my %oa = map { $_->{partner} => $_->{currencies}[0]{amounts} } @{ $other->{rows} };
    is_deeply( $oa{ $P{A} }, { current => 100, '1-15' => 200, '16-45' => 200, 'over 45' => 0 }, '... A: the 45-day item is in 16-45' );
    is_deeply( $oa{ $P{C} }, { current => 0, '1-15' => -50, '16-45' => 150, 'over 45' => 0 }, '... C: the unapplied credit is a negative amount in the 1-15 bucket' );

    my $p1 = run_op( 'credit.aged', partners => \@all, as_at => $today, limit => 2 );
    is_deeply( [ $p1->{count}, $p1->{more} ], [ 2, 1 ], 'paging: two customers and more follow' );
    my $p2 = run_op( 'credit.aged', partners => \@all, as_at => $today, limit => 2, offset => 2 );
    is_deeply( [ $p2->{count}, $p2->{more} ], [ 1, 0 ], '... the last page holds the third' );
    is_deeply( [ map { $_->{partner} } @{ $p1->{rows} }, @{ $p2->{rows} } ], [ $P{A}, $P{B}, $P{C} ], '... in the order of their names, none twice' );
    my $one = run_op( 'credit.aged', partners => [ $P{B} ], as_at => $today );
    is( $one->{count}, 1, 'one customer asked for: one row' );
    my $none = run_op( 'credit.aged', partners => [ $P{D} ], as_at => $today );
    is_deeply( [ $none->{count}, scalar @{ $none->{rows} } ], [ 0, 0 ], 'a customer with nothing open: no row' );
    my $everyone = run_op( 'credit.aged', as_at => $today, limit => 500 );
    ok( ( grep { $_->{partner} == $P{A} } @{ $everyone->{rows} } ), 'no customer named: every customer with open items, ours among them' );
}

# === 2. credit.items, credit.followup ==============================================================================================
{
    my $r = run_op( 'credit.items', partner => $P{A}, as_at => $today );
    is( $r->{total}, 3, 'credit.items A: three open items' ) or diag explain $r;
    is_deeply( [ map { $_->{name} ne '' ? 1 : 0 } @{ $r->{rows} } ], [ 1, 1, 1 ], '... each with its entry' );
    my @rows = @{ $r->{rows} };
    is_deeply( [ map { $_->{due} } @rows ], [ ago(45), ago(10), ahead(15) ], '... oldest due first' );
    is_deeply( [ map { $_->{days_past_due} } @rows ], [ 45, 10, 0 ], '... days past due' );
    is_deeply( [ map { $_->{age_days} } @rows ], [ 75, 40, 15 ], '... age since the invoice date' );
    is_deeply( [ @{ $rows[0] }{qw(original paid residual)} ], [ 300, 100, 200 ], 'A3: 300, 100 paid, 200 left' );
    is( scalar @{ $rows[0]{payments} }, 1, '... one payment applied' );
    is_deeply( [ @{ $rows[0]{payments}[0] }{qw(amount date)} ], [ 100, ago(5) ], '... of 100 on its date' );
    is( $rows[0]{payments}[0]{journal}, read1( 'account.journal', $bank_journal, 'name' )->{name}, '... through the journal it was made in' );
    is_deeply( [ @{ $rows[1] }{qw(original paid residual)} ], [ 200, 0, 200 ], 'A2: nothing paid' );
    is( scalar @{ $rows[1]{payments} }, 0, '... no payments' );
    is( $rows[0]{pdf}{report}, 'account.account_invoices', 'the invoice PDF: the report to print it with' );
    is( $rows[0]{pdf}{available}, 1, '... available' );
    is_deeply( $r->{totals}, [ { currency => $r->{totals}[0]{currency}, residual => 500, overdue => 400 } ], 'totals over the customer: 500 open, 400 of it past due' ) or diag explain $r->{totals};
    my $page = run_op( 'credit.items', partner => $P{A}, as_at => $today, limit => 2 );
    is_deeply( [ $page->{count}, $page->{total}, $page->{more} ], [ 2, 3, 1 ], 'paged: two of three, more follow' );
    my $c = run_op( 'credit.items', partner => $P{C}, as_at => $today );
    is_deeply( [ map { $_->{residual} } @{ $c->{rows} } ], [ 150, -50 ], 'C: the invoice item and the unapplied payment as a negative item' ) or diag explain $c->{rows};
    my $e = refused { run_op( 'credit.items', partner => 999999991 ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'unknown-partner', 'a customer that is not there: refused unknown-partner' );
    is( $r->{partner_statement}, 1, 'partner_statement is reported installed' );

    my $f = run_op( 'credit.followup', partners => \@all, as_at => $today );
    is( $f->{total}, 3, 'credit.followup: A, B and C have overdue items' ) or diag explain $f;
    is_deeply( [ map { $_->{partner} } @{ $f->{rows} } ], [ $P{B}, $P{A}, $P{C} ], '... oldest due date first: B, A, C' );
    my %fr = map { $_->{partner} => $_ } @{ $f->{rows} };
    is_deeply( [ @{ $fr{ $P{A} } }{qw(overdue_total oldest_due days_past_due overdue_count)} ], [ 400, ago(45), 45, 2 ], 'A: 400 overdue (the item not yet due is not), oldest 45 days ago' );
    is_deeply( [ @{ $fr{ $P{B} } }{qw(overdue_total oldest_due days_past_due overdue_count)} ], [ 900, ago(130), 130, 2 ], 'B: 900, oldest 130 days ago' );
    is_deeply( [ @{ $fr{ $P{C} } }{qw(overdue_total oldest_due overdue_count unapplied_credit)} ], [ 150, ago(30), 1, 50 ], 'C: 150 overdue, one item, 50 of unapplied credit' );
    is( $fr{ $P{A} }{balance}, 500, 'A: the balance beside the overdue total' );
    is_deeply( [ map { $_->{residual} } @{ $fr{ $P{A} }{items} } ], [ 200, 200 ], '... its overdue items, oldest first' );
    is( $fr{ $P{A} }{last_sent}, undef, 'nothing sent yet: no last contact' );
    is_deeply( $fr{ $P{A} }{notes}, [], '... no notes' );
    is_deeply( [ map { $_->{partner} } @{ run_op( 'credit.followup', partners => \@all, as_at => $today, order => 'amount' )->{rows} } ], [ $P{B}, $P{A}, $P{C} ], 'order amount: 900, 400, 150' );
    is_deeply( [ map { $_->{partner} } @{ run_op( 'credit.followup', partners => \@all, as_at => $today, order => 'name' )->{rows} } ], [ $P{A}, $P{B}, $P{C} ], 'order name: A, B, C' );
    is_deeply( [ map { $_->{partner} } @{ run_op( 'credit.followup', partners => \@all, as_at => $today, min_amount => '500' )->{rows} } ], [ $P{B} ], 'min_amount 500: B alone' );
    my $m31 = run_op( 'credit.followup', partners => \@all, as_at => $today, min_days => 31 );
    is_deeply( [ map { "$_->{partner}:$_->{overdue_total}" } @{ $m31->{rows} } ], [ "$P{B}:900", "$P{A}:200" ], 'min_days 31: B 900 and A 200 (C\'s item is 30 days past due)' );
    my $m0 = run_op( 'credit.followup', partners => [ $P{A} ], as_at => ahead(15), min_days => 0 );
    is( $m0->{rows}[0]{overdue_total}, 500, 'min_days 0 as at the day A1 falls due: it counts, 500' );
    my $lim = run_op( 'credit.followup', partners => \@all, as_at => $today, limit => 2 );
    is_deeply( [ $lim->{count}, $lim->{total}, $lim->{more} ], [ 2, 3, 1 ], 'paged: two of three' );
    my $noitems = run_op( 'credit.followup', partners => \@all, as_at => $today, with_items => 0 );
    ok( !exists $noitems->{rows}[0]{items}, 'with_items 0: no item lists' );
    my $e2 = refused { run_op( 'credit.followup', order => 'random' ) };
    ok( $e2 && $e2->kind eq 'usage', 'an order off the list: usage' );
    $e2 = refused { run_op( 'credit.followup', templates => ['mail.no_such_template'] ) };
    ok( $e2 && $e2->kind eq 'refused' && $e2->code eq 'unknown-template', 'a template that is not there: refused' );
    my $all = run_op( 'credit.followup', as_at => $today, limit => 200 );
    ok( ( grep { $_->{partner} == $P{B} } @{ $all->{rows} } ), 'no customers named: B is among the customers with overdue items' );
}

# === 3. credit.note ==================================================================================================================
my $note_res;
{
    my $e = refused { run_op( 'credit.note', partner => $P{A}, kind => 'shout' ) };
    ok( $e && $e->kind eq 'usage', 'credit.note: a kind off the list is usage' );
    $e = refused { run_op( 'credit.note', partner => $P{A}, kind => 'promise', note => 'x' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /promise_date/, '... a promise without date and amount likewise' );
    ok( hold( run_op( 'credit.note', partner => 999999991, note => 'x' ), 'unknown-partner' ), 'an unknown customer is held' );
    ok( hold( run_op( 'credit.note', partner => $P{A} ), 'empty' ), 'nothing to say and no activity is held empty' );
    ok( hold( run_op( 'credit.note', partner => $P{A}, note => 'x', invoice => $inv{B1} ), 'unknown-invoice' ), 'an invoice of another customer is held' );
    my ( $plan, $res ) = go( 'credit.note', partner => $P{A}, note => "Spoke to accounts.\nThey will check the invoice." );
    ok( $res->ok, 'a note is logged' ) or diag explain $res->to_hash->{failed_changes};
    $note_res = $res;
    my ( $plan2, $res2 ) = go( 'credit.note', partner => $P{A}, kind => 'call', note => 'Called, no answer.' );
    ok( $res2->ok, 'a call is logged' );
    my $due = ahead(7);
    my ( $plan3, $res3 ) = go( 'credit.note', partner => $P{A}, kind => 'promise', promise_date => $due, promise_amount => '200', note => 'Pays after the board meeting.', activity_due => $due, activity_summary => "Chase $stamp" );
    is_deeply( $plan3->buckets, { note => 1, activity => 1 }, 'a promise with an activity: two changes' ) or diag explain $plan3->buckets;
    ok( $res3->ok, '... both made' ) or diag explain $res3->to_hash->{failed_changes};
    my ( undef, $res4 ) = go( 'credit.note', partner => $P{A}, note => 'On the invoice.', invoice => $inv{A2} );
    ok( $res4->ok, 'a note on one of the customer\'s invoices' );
    my $f = run_op( 'credit.followup', partners => [ $P{A} ], as_at => $today );
    my $r = $f->{rows}[0];
    is( scalar @{ $r->{notes} }, 4, 'credit.followup reads four notes back, newest first' ) or diag explain $r->{notes};
    is_deeply( [ map { $_->{kind} } @{ $r->{notes} } ], [qw(note promise call note)], '... the kinds' );
    my ($prom) = grep { $_->{kind} eq 'promise' } @{ $r->{notes} };
    is_deeply( [ @$prom{qw(promise_date promise_amount)} ], [ $due, 200 ], '... the promise: its date and amount' );
    like( $prom->{text}, qr/Pays after the board meeting/, '... and its text' );
    is( $prom->{by_name}, read1( 'res.partner', read1( 'res.users', $odoo->uid, 'partner_id' )->{partner_id}[0], 'name' )->{name}, '... by the login\'s partner' );
    ok( $prom->{date} =~ /^\d{4}-\d\d-\d\d/, '... dated' );
    my ($on_inv) = grep { $_->{on} eq 'account.move' } @{ $r->{notes} };
    is( $on_inv->{record}, $inv{A2}, 'the note on the invoice is found, naming the invoice' );
    is( scalar @{ $r->{activities} }, 1, 'the scheduled activity is listed' );
    is_deeply( [ @{ $r->{activities}[0] }{qw(summary due)} ], [ "Chase $stamp", $due ], '... with its summary and due date' );
    my $lim = run_op( 'credit.followup', partners => [ $P{A} ], as_at => $today, max_notes => 2 );
    is( scalar @{ $lim->{rows}[0]{notes} }, 2, 'max_notes 2: the two newest' );
    my ( $rp, $rr ) = revert($res);
    ok( $rr->ok, 'a note is taken back by revert' );
    is( scalar @{ run_op( 'credit.followup', partners => [ $P{A} ], as_at => $today )->{rows}[0]{notes} }, 3, '... and followup reads three' );
    my ( undef, $ares ) = go( 'credit.note', partner => $P{C}, activity_due => ahead(3), activity_summary => "Temp $stamp" );
    my $act = sub { scalar @{ $odoo->model('mail.activity')->search( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $P{C} ], [ 'summary', '=', "Temp $stamp" ] ] ) } };
    is( $act->(), 1, 'an activity alone is made' );
    revert($ares);
    is( $act->(), 0, '... and revert removes it' );
}

# === the mail templates ================================================================================================================
my $partner_model = $odoo->model('ir.model')->search( [ [ 'model', '=', 'res.partner' ] ], limit => 1 )->[0];
sub new_template ($name) {
    my $t = $odoo->model('mail.template')->create( { name => "OOM credit $name $stamp", model_id => $partner_model, subject => "Your account $stamp: $name for {{ object.name }}",
        body_html => qq(<p>Dear <t t-out="object.name"/>,</p><p>$name: please look at your account ($stamp).</p>), email_from => '"OOM credit test" <accounts@example.invalid>',
        partner_to => '{{ object.id }}', auto_delete => $T } );
    push @templates, $t;
    return $t;
}
my $t_rem = new_template('Reminder');
my $t_sta = new_template('Statement');
my $mails = sub ( $who, $re ) { Odoo::Test::HelpdeskMail::mail_to( $catcher, lc("$who-$stamp") . '@example.invalid', subject => $re, wait => 20 ) };
my $mail_detail = sub ($m) {
    push @mailpit, $m->{ID};
    my $r = HTTP::Tiny->new( timeout => 10 )->get("$catcher/api/v1/message/$m->{ID}");
    return JSON::PP::decode_json( $r->{content} );
};
my $part = sub ( $detail, $att ) { HTTP::Tiny->new( timeout => 20 )->get("$catcher/api/v1/message/$detail->{ID}/part/$att->{PartID}")->{content} };
my $pdf_text = sub ($bytes) {
    my $f = "$tmp/text-" . int( rand 1e9 ) . '.pdf';
    spew( $f, $bytes );
    my $t = `pdftotext -layout $f -`;
    return $t;
};

# === 4. credit.remind =================================================================================================================
my %sent;
{
    my $e = refused { run_op( 'credit.remind', partners => [ $P{A} ] ) };
    ok( $e && $e->kind eq 'usage' || ( run_op( 'credit.remind', partners => [ $P{A} ] )->{changes}[0]{bucket} // '' ) eq 'invalid', 'a reminder with no template is not planned as a mail' );
    $e = refused { run_op( 'credit.remind', template => $t_rem ) };
    ok( $e && $e->kind eq 'usage', 'no customer named: usage' );
    my $plan = run_op( 'credit.remind', partners => [ $P{A}, $P{B} ], template => $t_rem );
    is_deeply( $plan->buckets, { mail => 2, log => 2 }, 'credit.remind: a mail and a chatter line for each of two customers' ) or diag explain $plan->buckets;
    is( $plan->input_count, 2, '... counted as two rows' );
    my $text = join "\n", @{ $plan->notes };
    like( $text, qr/subject: Your account \Q$stamp\E: Reminder for OOM credit A/, 'the plan is the dry run: the rendered subject' );
    like( $text, qr/to: OOM credit A \Q$stamp\E <\Q@{[ lc("A-$stamp") ]}\E\@example\.invalid>/, '... the recipient and address' );
    like( $text, qr/body: Dear OOM credit B/, '... the body as text' );
    my @sent_before = $mails->( 'A', qr/Reminder/ );
    is( scalar @sent_before, 0, 'nothing is sent by planning' );

    # holds
    ok( hold( run_op( 'credit.remind', partners => [ $P{A} ], template => 'mail.no_such_template' ), 'unknown-template' ), 'an unknown template is held' );
    ok( hold( run_op( 'credit.remind', partners => [999999991], template => $t_rem ), 'unknown-record' ), 'an unknown customer is held' );
    ok( hold( run_op( 'credit.remind', partners => [ $P{D} ], template => $t_rem, attach => 1, as_at => $today ), 'nothing-to-attach' ), 'attach for a customer with no overdue invoice: held nothing-to-attach' );
    my $wrong = $odoo->model('mail.template')->search( [ [ 'model', '=', 'account.move' ] ], limit => 1 )->[0];
    ok( hold( run_op( 'credit.remind', partners => [ $P{A} ], template => $wrong ), 'template-model' ), 'a template made for invoices is held template-model' );

    # B with the overdue invoices attached, A without
    my $with = run_op( 'credit.remind', partners => [ $P{B} ], template => $t_rem, attach => 1, as_at => $today, report_source => 'render' );
    like( join( "\n", @{ $with->notes } ), qr/attachments: .*\.pdf, .*\.pdf/, 'attach: the plan lists the two overdue invoices\' PDFs' ) or diag explain $with->notes;
    my ( $p1, $r1 ) = go( 'credit.remind', partners => [ $P{A} ], template => $t_rem );
    ok( $r1->ok && !failed($r1), 'a reminder to A is applied' ) or diag explain $r1->to_hash->{failed_changes};
    my ($c1) = grep { ( $_->{action} // '' ) eq 'custom' } journal($r1);
    my ($mn) = @{ $c1->{returned}{notifications} // [] };
    is( $mn->{status}, 'sent', 'Odoo reports the mail sent' ) or diag explain $c1->{returned};
    my ( $p2, $r2 ) = go( 'credit.remind', partners => [ $P{B} ], template => $t_rem, attach => 1, as_at => $today, report_source => 'render' );
    ok( $r2->ok && !failed($r2), 'a reminder to B with the invoices attached is applied' ) or diag explain $r2->to_hash->{failed_changes};
    my ($ma) = $mails->( 'A', qr/Reminder/ );
    ok( $ma, 'the mail for A is in the catcher' ) or BAIL_OUT('no mail');
    my $da = $mail_detail->($ma);
    like( $da->{Subject}, qr/Your account \Q$stamp\E: Reminder for OOM credit A/, '... with the rendered subject' );
    is( scalar @{ $da->{Attachments} // [] }, 0, '... and no attachment' );
    my ($mb) = $mails->( 'B', qr/Reminder/ );
    ok( $mb, 'the mail for B is in the catcher' );
    my $db = $mail_detail->($mb);
    is( scalar @{ $db->{Attachments} // [] }, 2, '... with two attachments' ) or diag explain $db->{Attachments};
    ok( !( grep { $_->{ContentType} !~ m{pdf} } @{ $db->{Attachments} } ), '... both PDFs' );
    my @texts = map { $pdf_text->( $part->( $db, $_ ) ) } @{ $db->{Attachments} };
    my $names = join ' ', map { read1( 'account.move', $inv{$_}, 'name' )->{name} } qw(B1 B2);
    like( join( ' ', @texts ), qr/\b\Q@{[ ( split ' ', $names )[0] ]}\E\b/, '... the PDFs are the invoices (first one found by its number)' );
    fact( 'B mail attachments', join( ', ', map { "$_->{FileName} ($_->{Size} bytes)" } @{ $db->{Attachments} } ) );

    # the chatter line, read by followup
    my $f = run_op( 'credit.followup', partners => \@all, as_at => $today, templates => [$t_rem] );
    my %fr = map { $_->{partner} => $_ } @{ $f->{rows} };
    is_deeply( [ @{ $fr{ $P{A} }{last_sent} }{qw(kind template template_name)} ], [ 'reminder', $t_rem, "OOM credit Reminder $stamp" ], 'credit.followup: A\'s last reminder is the template named' ) or diag explain $fr{ $P{A} };
    like( $fr{ $P{A} }{last_sent}{date}, qr/^\d{4}-\d\d-\d\d/, '... dated' );
    is( $fr{ $P{A} }{last_sent}{by_name}, read1( 'res.partner', read1( 'res.users', $odoo->uid, 'partner_id' )->{partner_id}[0], 'name' )->{name}, '... by the login' );
    ok( $fr{ $P{B} }{last_sent}, 'B too' );
    is( $fr{ $P{C} }{last_sent}, undef, 'C was not written to: no last contact' );
    my $other = run_op( 'credit.followup', partners => [ $P{A} ], as_at => $today, templates => [$t_sta] );
    is( $other->{rows}[0]{last_sent}, undef, 'asked about another template: no last contact' );
    is( run_op( 'credit.followup', partners => [ $P{A} ], as_at => $today )->{rows}[0]{last_sent}{template}, $t_rem, 'no template named: the last the pack sent' );
    my $inbox = $odoo->model('mail.message')->search_read( [ [ 'model', '=', 'res.partner' ], [ 'res_id', '=', $P{A} ], [ 'subject', '=like', 'Credit reminder sent:%' ] ], [ 'subject', 'is_internal', 'message_type' ] );
    is( scalar @$inbox, 1, 'the chatter of A holds the line the pack logged' );
    ok( $inbox->[0]{is_internal}, '... an internal note' );

    # the rows form
    my $rows = "$tmp/remind.jsonl";
    spew( $rows, JSON::PP::encode_json( { partner => $P{C}, template => $t_rem } ) . "\n" . JSON::PP::encode_json( { partner => $P{B}, template => $t_rem, also => [ $P{A} ] } ) . "\n" );
    my $rp = run_op( 'credit.remind', rows => $rows );
    is_deeply( $rp->buckets, { mail => 2, log => 2 }, 'rows: two customers, each with its own preview' ) or diag explain $rp->buckets;
    like( join( "\n", @{ $rp->notes } ), qr/to: OOM credit B \Q$stamp\E <.*>, OOM credit A/, '... the extra recipient beside the template\'s' );
    my $bad = "$tmp/bad.jsonl";
    spew( $bad, JSON::PP::encode_json( { template => $t_rem } ) . "\n" );
    ok( hold( run_op( 'credit.remind', rows => $bad ), 'invalid' ), 'a row with no customer is held invalid' );
    my $items = run_op( 'credit.remind', items => [ { partner => $P{C} } ], template => $t_rem );
    is_deeply( $items->buckets, { mail => 1, log => 1 }, 'items: the same in a program, with the top-level template as the default' );
    my ( $pr, $rr ) = go( 'credit.remind', rows => $rows );
    ok( $rr->ok && !failed($rr), 'the rows are applied' ) or diag explain $rr->to_hash->{failed_changes};
    my ($mc) = $mails->( 'C', qr/Reminder/ );
    ok( $mc, 'C\'s mail is in the catcher' ) and push @mailpit, $mc->{ID};
    my @mbs = $mails->( 'B', qr/Reminder/ );
    is( scalar @mbs, 2, 'B has a second mail' );
    push @mailpit, map { $_->{ID} } @mbs;
    my @mas = $mails->( 'A', qr/Reminder/ );
    is( scalar @mas, 2, 'A, an extra recipient of the second, has the mail to B too' );
    push @mailpit, map { $_->{ID} } @mas;
    my ( $rev, $rrev ) = revert($r1);
    is( scalar grep( { $_->{action} eq 'hold' } @{ $rev->changes } ), 1, 'revert of a reminder: the mail is held irreversible' ) or diag explain $rev->changes;
}

# === 5. credit.statement ===================================================================================================================
{
    my $plan = run_op( 'credit.statement', partners => [ $P{B} ], template => $t_sta, as_at => $today );
    is_deeply( $plan->buckets, { mail => 1, log => 1 }, 'credit.statement: a mail with the statement and a chatter line' ) or diag explain $plan->buckets;
    like( join( "\n", @{ $plan->notes } ), qr/attachments: .*\.pdf/, 'the plan shows the statement PDF' ) or diag explain $plan->notes;
    my ($c) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    my $att = $c->{vals}{attachments}[0];
    my $bytes = MIME::Base64::decode_base64( $att->{datas} );
    like( $bytes, qr/\A%PDF-/, '... a PDF Odoo rendered' );
    my $text = $pdf_text->($bytes);
    like( $text, qr/OOM credit B \Q$stamp\E/, 'the statement is the customer\'s' );
    my $n1 = read1( 'account.move', $inv{B1}, 'name' )->{name};
    my $n2 = read1( 'account.move', $inv{B2}, 'name' )->{name};
    like( $text, qr/\Q$n1\E.*400\.00/s, '... shows the first invoice and its 400.00' );
    like( $text, qr/\Q$n2\E.*500\.00/s, '... the second and its 500.00' );
    like( $text, qr/900\.00/, '... the amount due, 900.00' );
    fact( 'statement text lines', scalar( () = $text =~ /\n/g ) );
    my ( $p, $res ) = go( 'credit.statement', partners => [ $P{B} ], template => $t_sta, as_at => $today );
    ok( $res->ok && !failed($res), 'the statement mail is applied' ) or diag explain $res->to_hash->{failed_changes};
    my ($m) = $mails->( 'B', qr/Statement/ );
    ok( $m, 'the statement mail is in the catcher' ) or BAIL_OUT('no statement mail');
    my $d = $mail_detail->($m);
    is( scalar @{ $d->{Attachments} }, 1, '... with the statement attached' );
    like( $d->{Attachments}[0]{ContentType}, qr/pdf/, '... a PDF' );
    like( $pdf_text->( $part->( $d, $d->{Attachments}[0] ) ), qr/900\.00/, '... the one Odoo rendered' );
    fact( 'statement attachment', "$d->{Attachments}[0]{FileName} ($d->{Attachments}[0]{Size} bytes)" );
    my $f = run_op( 'credit.followup', partners => [ $P{B} ], as_at => $today, templates => [$t_sta] );
    is_deeply( [ @{ $f->{rows}[0]{last_sent} }{qw(kind template)} ], [ 'statement', $t_sta ], 'credit.followup reads the statement as the last contact for its template' );

    # the activity statement
    my $act = run_op( 'credit.statement', partners => [ $P{C} ], template => $t_sta, kind => 'activity', date_start => ago(90), as_at => $today );
    my ($ac) = grep { $_->{action} eq 'custom' } @{ $act->changes };
    my $atext = $pdf_text->( MIME::Base64::decode_base64( $ac->{vals}{attachments}[0]{datas} ) );
    my $nc = read1( 'account.move', $inv{C1}, 'name' )->{name};
    like( $atext, qr/\Q$nc\E/, 'the activity statement shows C\'s invoice' );
    my $e = refused { run_op( 'credit.statement', partners => [ $P{C} ], template => $t_sta, kind => 'activity' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /date_start/, 'an activity statement without date_start: usage' );
    $e = refused { run_op( 'credit.statement', partners => [ $P{C} ], template => $t_sta, kind => 'yearly' ) };
    ok( $e && $e->kind eq 'usage', 'a kind off the list: usage' );
    ok( hold( run_op( 'credit.statement', partners => [999999991], template => $t_sta ), 'unknown-record' ), 'an unknown customer is held' );
    ok( hold( run_op( 'credit.statement', partners => [ $P{C} ], template => 'mail.no_such_template' ), 'unknown-template' ), 'an unknown template is held' );

    # the rows form and a PDF the caller supplies
    my $file = "$tmp/own.pdf";
    spew( $file, $bytes );
    my $rows = "$tmp/statement.jsonl";
    spew( $rows, JSON::PP::encode_json( { partner => $P{A}, template => $t_sta } ) . "\n" . JSON::PP::encode_json( { partner => $P{C}, template => $t_sta, file => $file } ) . "\n" );
    my $rp = run_op( 'credit.statement', rows => $rows, as_at => $today );
    is_deeply( $rp->buckets, { mail => 2, log => 2 }, 'rows: two customers, each with its own preview' ) or diag explain $rp->buckets;
    my ($ca) = grep { $_->{action} eq 'custom' && $_->{id} == $P{C} } @{ $rp->changes };
    is( $ca->{vals}{attachments}[0]{name}, 'own.pdf', 'C\'s mail carries the PDF the caller supplied, as it is' );
    my ($cb) = grep { $_->{action} eq 'custom' && $_->{id} == $P{A} } @{ $rp->changes };
    isnt( $cb->{vals}{attachments}[0]{name}, 'own.pdf', 'A\'s carries the statement Odoo rendered' );
    my ( $pa, $ra ) = go( 'credit.statement', rows => $rows, as_at => $today );
    ok( $ra->ok && !failed($ra), 'the rows are applied' ) or diag explain $ra->to_hash->{failed_changes};
    my ($mca) = $mails->( 'C', qr/Statement/ );
    ok( $mca, 'C\'s mail is in the catcher' );
    my $dc = $mail_detail->($mca);
    is( $dc->{Attachments}[0]{FileName}, 'own.pdf', '... with the supplied file' );
    push @mailpit, map { $_->{ID} } $mails->( 'A', qr/Statement/ ), $mails->( 'B', qr/Statement/ );
    $e = refused { run_op( 'credit.statement', partners => [ $P{C} ], template => $t_sta, file => "$tmp/missing.pdf" ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /cannot read/, 'a file that is not there: usage' );
    spew( "$tmp/notpdf.pdf", "hello" );
    $e = refused { run_op( 'credit.statement', partners => [ $P{C} ], template => $t_sta, file => "$tmp/notpdf.pdf" ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /not a PDF/, 'a file that is no PDF: usage' );
}

# === 6. what the stamp made is removed ================================================================================================
$cleanup->();
is_deeply( \@left, [], 'everything the stamp made is removed' ) or diag explain \@left;
is( scalar @{ $odoo->model('res.partner')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => $F } ) }, 0, '... no partner is left' );
is( scalar @{ $odoo->model('mail.template')->search( [ [ 'name', 'like', $stamp ] ] ) }, 0, '... no template' );
done_testing;
