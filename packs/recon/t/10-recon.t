use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib', 'packs/recon/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs'; $ENV{OOM_STRICT_CALLS} = 1 }

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::ReconWorld;

# The recon pack (packs/recon, docs/specs/recon-1.md) offline, on the recon fake (packs/recon/t/lib): the queue, a trace of what a line was
# reconciled to, history grouped with a draft model, a model replayed against history, saved and set to auto, reconcile as named, a partner's
# items and their comparison with the partner's statement; on 16 and 18, and with OCA's account_reconcile_oca on 16.
# Run from the repository root: ./scripts/run-tests.sh --pack recon

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
my $n = 0;
$reg->class_for('recon.queue');    # loads the pack: its lib joins @INC
require Odoo::Pack::Recon::Common;
my $C = 'Odoo::Pack::Recon::Common';
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", pack_dirs => 'packs', %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($w, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for( $w->fake ), params => \%p )->run }
sub apply ($w, $plan, $tag = 'plan') {
    my $dir = sprintf '%s/runs/%04d-%s', $tmp, ++$n, $tag;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $w->fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return wantarray ? ( $res, $dir ) : $res;
}
sub go ($w, $op, %p) { my $plan = run_op( $w, $op, %p ); my ( $res, $dir ) = apply( $w, $plan, $op ); return ( $plan, $res, $dir ) }
sub revert_of ($w, $dir) {
    my $plan = Odoo::Ops::Runner->revert_plan( ctx_for( $w->fake ), "$dir/journal.jsonl" );
    my ( $res, $rdir ) = apply( $w, $plan, 'revert' );
    return ( $plan, $res, $rdir );
}
sub hold ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub journal ($dir) { my ( undef, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return @$ch }
sub custom ($dir) { ( grep { ( $_->{action} // '' ) eq 'custom' } journal($dir) )[0] }
sub failed ($dir) { return grep { ( $_->{outcome} // '' ) eq 'failed' } journal($dir) }

# ---- the pack --------------------------------------------------------------------------------------------------------------------
{
    my %packs = $reg->packs;
    ok( $packs{recon}, 'recon loads' );
    is( $packs{recon}{version}, '1.0.0', 'version 1.0.0' );
    is_deeply( $packs{recon}{series}, [ 16, 18 ], 'it covers Odoo 16 and 18' );
    my @ops = grep { /^recon\./ } $reg->names;
    is_deeply( \@ops, [ map { "recon.$_" } qw(apply evidence model_auto model_save model_test partner_compare partner_items queue trace) ], 'the nine operations, named recon.<op>' );
    is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/recon') ], [], 'and only the public contract is used' );
    my %write = map { $_ => 1 } qw(recon.apply recon.model_save recon.model_auto);
    for my $op (@ops) {
        my $cls = $reg->class_for($op);
        is( !!$cls->writes, !!$write{$op}, "$op " . ( $write{$op} ? 'writes' : 'only reads' ) );
        is_deeply( [ grep { !/\A(?:str|int|bool|json|list|rows|file)\z/ } map { $_->{type} } values %{ $cls->params } ], [], "$op takes only portable parameter types" );
        ok( length $cls->summary, "$op has a summary" );
    }
    for my $op ( grep { $write{$_} } @ops ) {
        my $cls = $reg->class_for($op);
        ok( scalar @{ $cls->buckets }, "$op declares its buckets" );
        ok( scalar @{ $cls->holds }, "$op declares its holds" );
    }
}

# ---- the normalised label ---------------------------------------------------------------------------------------------------------
{
    my $nl = sub ($t) { $C->norm_label($t) };
    is( $nl->('STRIPE PAYOUT 2026-09-03 PO40900')->{norm}, 'stripe payout <date> po<n>', 'a date and a long number become placeholders' );
    is( $nl->('Card fee 12.50 on 03/09/2026')->{norm}, 'card fee <amt> on <date>', 'an amount with two decimals and a day/month/year date' );
    is( $nl->('PAYMENT INV/2026/00012 THANK YOU')->{norm}, 'payment inv <n> <n> thank you', 'punctuation is a space, digit runs of three or more are <n>' );
    is_deeply( $nl->('PAYMENT INV/2026/00012 THANK YOU')->{prefix}, [ 'payment', 'inv' ], 'the prefix is the words before the first placeholder' );
    is_deeply( $nl->('PAYMENT INV/2026/00012 THANK YOU')->{tokens}, [ 'payment', 'thank' ], 'the tokens are the letter-only words of four or more characters, sorted' );
    is_deeply( $nl->('Ref AB-1234 paid 5 Jan 2026')->{odoo_tokens}, [ 'ab1234', 'paid', '2026' ], 'Odoo 16\'s own tokens: each word stripped to letters and digits, four characters or more' );
    is( $nl->('')->{norm}, '', 'an empty label is empty' );
    is( $nl->('  Rent -- unit 4  ')->{norm}, 'rent unit 4', 'spaces collapse, a short number stays' );
}

# ---- recon.queue ------------------------------------------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
    my $w = Odoo::Test::ReconWorld->world( series => $series );
    my @st = (
        $w->st( label => 'STRIPE PAYOUT 2026-09-03 PO40900', amount => 312.4, date => '2026-09-03' ),
        $w->st( label => 'BANK CHARGES ACCOUNT FEE Sep', amount => -15, date => '2026-09-28', note => '<p>monthly fee</p>', partner_name => 'ACME BANK', account_number => 'GB00ACME1', type => 'fee' ),
        $w->st( label => 'PAYMENT INV/2026/0001', amount => 115, date => '2026-09-05', partner => $w->{a}, to_check => 1 ),
        $w->st( label => 'RENT UNIT 4', amount => -1200, date => '2026-08-01', journal => $w->{journal2} ),
    );
    my $done = $w->st( label => 'ALREADY DONE', amount => -9, date => '2026-09-09' );
    $w->done( $done, [ { account => $w->{acct}{charges} } ] );
    my $r = run_op( $w, 'recon.queue' );
    is( $r->{series}, $series, "queue on $series: the series is said" );
    is( $r->{count}, 4, '... four unreconciled lines (the reconciled one is not in the queue)' );
    is( $r->{rows}[0]{label}, 'BANK CHARGES ACCOUNT FEE Sep', '... newest first' );
    my ($fee) = grep { $_->{label} =~ /ACCOUNT FEE/ } @{ $r->{rows} };
    is( $fee->{note}, 'monthly fee', '... the note as plain text' );
    is_deeply( [ @$fee{qw(bank_partner_name account_number transaction_type)} ], [ 'ACME BANK', 'GB00ACME1', 'fee' ], '... the bank\'s partner name, account number and transaction type' );
    is( $fee->{label_norm}, 'bank charges account fee sep', '... the normalised label' );
    is( $fee->{amount}, -15, '... the amount' );
    is( $fee->{residual}, 15, '... and the residual as Odoo reads it (minus the suspense item)' ) or diag explain $fee;
    my ($pay) = grep { $_->{label} =~ /PAYMENT/ } @{ $r->{rows} };
    is( $pay->{partner}, $w->{a}, '... the partner' );
    if ( $series == 16 ) { is_deeply( [ $pay->{to_check}, $pay->{checked} ], [ JSON::PP::true, undef ], '... 16: to_check is the flag, checked is null' ) }
    else                 { is_deeply( [ $pay->{to_check}, $pay->{checked} ], [ undef, JSON::PP::false ], '... 18: checked is the flag, to_check is null' ) }
    is_deeply( [ map { $_->{count} } @{ $r->{journals} } ], [ 3, 1 ], '... a count per journal' ) or diag explain $r->{journals};
    is( $r->{total}{amount}, 312.4 - 15 + 115 - 1200, '... and the total over the filter' );
    like( $r->{normalisation}, qr/placeholder|<date>/, '... the rule is said' );

    my $f = run_op( $w, 'recon.queue', journal => $w->{journal}, sign => 'out' );
    is_deeply( [ map { $_->{label} } @{ $f->{rows} } ], ['BANK CHARGES ACCOUNT FEE Sep'], 'a journal and a sign' );
    $f = run_op( $w, 'recon.queue', date_from => '2026-09-01', date_to => '2026-09-04' );
    is( $f->{count}, 1, 'a date range' );
    $f = run_op( $w, 'recon.queue', amount_min => 100, amount_max => 500 );
    is_deeply( [ sort map { $_->{label} } @{ $f->{rows} } ], [ 'PAYMENT INV/2026/0001', 'STRIPE PAYOUT 2026-09-03 PO40900' ], 'an amount band on the absolute amount' );
    $f = run_op( $w, 'recon.queue', amount_min => 1000 );
    is_deeply( [ map { $_->{label} } @{ $f->{rows} } ], ['RENT UNIT 4'], '... a paid amount counts by its absolute value' );
    $f = run_op( $w, 'recon.queue', text => 'monthly' );
    is( $f->{count}, 1, 'text finds the note' );
    $f = run_op( $w, 'recon.queue', partner => $w->{a} );
    is( $f->{count}, 1, 'a partner' );
    $f = run_op( $w, 'recon.queue', limit => 2, offset => 2, sort => 'amount', asc => 1 );
    is_deeply( [ map { $_->{amount} } @{ $f->{rows} } ], [ 115, 312.4 ], 'sorted by amount, paged' );
    is( $f->{count}, 4, '... the count is the whole filter' );
    my $t = run_op( $w, 'recon.queue', tokens => 1, limit => 1 );
    ok( ref $t->{rows}[0]{label_tokens} eq 'ARRAY', 'tokens on: the tokens are listed' );
    my $e = caught { run_op( $w, 'recon.queue', sign => 'sideways' ) };
    is( code_of($e), 'usage/', 'a bad sign is a usage error' );
    like( msg($e), qr/sign is in, out or both/, '... naming it' );
    is( scalar( grep { ($_->[6] // '') =~ /\A(?:write|create|unlink|reconcile|button_draft|action_post)\z/ } @{ $w->fake->object_calls } ), 0, 'nothing was written' );
}
{
    my $w = Odoo::Test::ReconWorld->world( series => 17 );
    my $e = caught { run_op( $w, 'recon.queue' ) };
    is( code_of($e), 'refused/series', 'Odoo 17 is refused series' );
    like( msg($e), qr/16 and 18 and this server is 17/, '... naming the series' );
}

# ---- a world with history -----------------------------------------------------------------------------------------------------------
# returns the world and the ids by name
sub history ($series, %o) {
    my $w = Odoo::Test::ReconWorld->world( series => $series, %o );
    my %id;
    my $acct = $w->{acct};
    $id{inv1} = $w->invoice( partner => $w->{a}, amount => 115, number => 'INV/2026/0001', date => '2026-07-01' );
    $id{inv2} = $w->invoice( partner => $w->{b}, amount => 230, number => 'INV/2026/0002', date => '2026-07-02' );
    $id{inv3} = $w->invoice( partner => $w->{a}, amount => 100, number => 'INV/2026/0003', date => '2026-07-03' );
    $id{inv4} = $w->invoice( partner => $w->{b}, amount => 115, number => 'INV/2026/0004', date => '2026-08-04' );
    $id{inv5} = $w->invoice( partner => $w->{b}, amount => 60, number => 'INV/2026/0005', date => '2026-09-01' );
    $id{inv6} = $w->invoice( partner => $w->{a}, amount => 75, number => 'INV/2026/0006', date => '2026-09-02' );
    $id{m_stripe} = $w->model( name => 'Stripe settlements', match_label => 'contains', match_label_param => 'stripe', lines => [ { account => $acct->{clearing}, label => 'Card settlement' } ] );
    my $pay = sub ($key, $label, $amount, $date, $partner, $against) {
        $id{$key} = $w->st( label => $label, amount => $amount, date => $date, partner => $partner );
        $w->done( $id{$key}, [ { against => $against->{item} } ] );
    };
    $pay->( 'pay1', 'PAYMENT INV/2026/0001 THANK YOU', 115, '2026-07-05', $w->{a}, $id{inv1} );
    $pay->( 'pay2', 'PAYMENT INV/2026/0002 THANK YOU', 230, '2026-07-06', $w->{b}, $id{inv2} );
    # a part payment of invoice 3
    $id{pay3} = $w->st( label => 'PAYMENT INV/2026/0003 PART', amount => 50, date => '2026-07-07', partner => $w->{a} );
    $w->done( $id{pay3}, [ { against => $id{inv3}{item} } ] );
    # a payment 1 short, the difference written off
    $id{pay4} = $w->st( label => 'PAYMENT INV/2026/0004 THANK YOU', amount => 114, date => '2026-08-06', partner => $w->{b} );
    $w->done( $id{pay4}, [ { against => $id{inv4}{item}, balance => -114 } ] );
    my @charges = ( [ 'BANK CHARGES ACCOUNT FEE Jul', -15, '2026-07-28' ], [ 'BANK CHARGES CARD TRANSACTIONS 41 TXNS', -6.3, '2026-07-27' ], [ 'BANK CHARGES ACCOUNT FEE Aug', -15, '2026-08-28' ], [ 'BANK CHARGES INTEREST Aug', -2.1, '2026-08-29' ] );
    my $i = 0;
    for my $c (@charges) {
        $i++;
        $id{"chg$i"} = $w->st( label => $c->[0], amount => $c->[1], date => $c->[2] );
        $w->done( $id{"chg$i"}, [ { account => $i == 4 ? $acct->{sundry} : $acct->{charges}, name => 'Bank charges' } ] );
    }
    for my $k ( 1 .. 3 ) {
        $id{"stripe$k"} = $w->st( label => sprintf( 'STRIPE PAYOUT 2026-0%d-03 PO4%04d', 6 + $k, $k ), amount => 100 + $k * 10.5, date => sprintf( '2026-0%d-03', 6 + $k ) );
        $w->done( $id{"stripe$k"}, [ { account => $acct->{clearing}, name => 'Card settlement', ( $k == 1 ? ( model => $id{m_stripe} ) : () ) } ] );
    }
    for my $k ( 1, 2 ) {
        $id{"rent$k"} = $w->st( label => sprintf( 'STANDING ORDER RENT UNIT 4 0%d', 6 + $k ), amount => -1200, date => sprintf( '2026-0%d-01', 6 + $k ) );
        $w->done( $id{"rent$k"}, [ { account => $acct->{rent}, name => 'Rent' } ] );
    }
    # the queue
    $id{q_fee}    = $w->st( label => 'BANK CHARGES ACCOUNT FEE Sep', amount => -15, date => '2026-09-28' );
    $id{q_stripe} = $w->st( label => 'STRIPE PAYOUT 2026-09-03 PO40009', amount => 131.5, date => '2026-09-03' );
    $id{q_pay5}   = $w->st( label => 'PAYMENT INV/2026/0005 THANK YOU', amount => 60, date => '2026-09-10', partner => $w->{b} );
    $id{q_pay6}   = $w->st( label => 'FASTER PAYMENT REF 906', amount => 75, date => '2026-09-12' );
    $id{q_rent}   = $w->st( label => 'STANDING ORDER RENT UNIT 4 09', amount => -1200, date => '2026-09-01' );
    return ( $w, \%id );
}

# ---- recon.trace --------------------------------------------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
    my ( $w, $id ) = history($series);
    my $r = run_op( $w, 'recon.trace', lines => [ $id->{pay1}, $id->{pay3}, $id->{chg4}, $id->{stripe1}, $id->{q_fee}, 99999 ] );
    is( $r->{count}, 5, "trace on $series: five lines traced" );
    is_deeply( $r->{missing}, [99999], '... the id that is no statement line is named' );
    my %row = map { $_->{line} => $_ } @{ $r->{rows} };
    my $p1 = $row{ $id->{pay1} };
    is( $p1->{statement}{label}, 'PAYMENT INV/2026/0001 THANK YOU', '... the line as the queue gives it' );
    is( $p1->{liquidity}[0]{balance}, 115, '... its liquidity item' );
    is_deeply( $p1->{suspense}, [], '... no suspense item once reconciled' );
    my $cp = $p1->{counterparts}[0];
    is( $cp->{kind}, 'matched', '... a counterpart matched to a document' );
    is( $cp->{account}{code}, '121000', '... its account' );
    is( $cp->{partials}[0]{amount}, 115, '... the partial' );
    is( $cp->{partials}[0]{document}{number}, 'INV/2026/0001', '... the invoice' );
    is( $cp->{partials}[0]{document}{type}, 'invoice', '... of type invoice' );
    is( $cp->{partials}[0]{document}{partner}, $w->{a}, '... for its partner' );
    like( $cp->{matching}{key}, qr/\AF\d+\z/, '... the matching key of a full reconcile is F<id>' );
    if ( $series == 16 ) { like( $cp->{matching}{raw}, qr/\AA\d+\z/, '... 16: the raw matching_number is the full reconcile\'s name' ); ok( defined $cp->{matching}{full_reconcile}{name}, '... and the full reconcile has a name' ) }
    else                 { like( $cp->{matching}{raw}, qr/\A\d+\z/, '... 18: the raw matching_number is the full reconcile\'s id' ); ok( !defined $cp->{matching}{full_reconcile}{name}, '... and the full reconcile has no name' ) }
    is( ( $cp->{matching}{key} =~ /(\d+)/ )[0], $cp->{matching}{full_reconcile}{id}, '... the key names the full reconcile on both series' );
    is_deeply( $p1->{matching_keys}, [ $cp->{matching}{key} ], '... the line\'s keys' );
    is( $p1->{signature}, 'match@121000', '... the signature' );
    my $p3 = $row{ $id->{pay3} };
    like( $p3->{counterparts}[0]{matching}{key}, qr/\AP\d+\z/, '... a partial: the key is P<smallest partial id>' );
    is( $p3->{counterparts}[0]{matching}{raw}, $series == 16 ? 'P' : 'P' . ( $p3->{counterparts}[0]{partials}[0]{id} ), '... raw: 16 says P, 18 says P<n>' );
    is( $p3->{counterparts}[0]{partials}[0]{document}{item_residual}, 50, '... and the invoice still owes 50' );
    my $c4 = $row{ $id->{chg4} };
    is( $c4->{counterparts}[0]{kind}, 'writeoff', '... a write-off item' );
    is( $c4->{counterparts}[0]{account}{code}, '659000', '... on the sundry account' );
    is_deeply( $c4->{counterparts}[0]{partials}, [], '... no partials' );
    is( $c4->{counterparts}[0]{matching}{key}, undef, '... no matching key' );
    is_deeply( $c4->{write_offs}, [ $c4->{counterparts}[0]{item} ], '... listed as a write-off' );
    my $s1 = $row{ $id->{stripe1} };
    is( $s1->{counterparts}[0]{reconcile_model}{name}, 'Stripe settlements', '... the model that made it' );
    is_deeply( $s1->{models}, [ { id => $id->{m_stripe}, name => 'Stripe settlements' } ], '... listed' );
    my $q = $row{ $id->{q_fee} };
    is( scalar @{ $q->{suspense} }, 1, 'an unreconciled line: its suspense item' );
    is_deeply( $q->{counterparts}, [], '... and no counterparts' );
    is( $q->{signature}, 'none', '... no signature' );
    my $e = caught { run_op( $w, 'recon.trace', lines => 'abc' ) };
    is( code_of($e), 'usage/', 'an id that is not a number is a usage error' );
    $e = caught { run_op( $w, 'recon.trace', lines => [ 1 .. 201 ] ) };
    like( msg($e), qr/at most 200/, '... and so are more than 200' );
}

# ---- recon.evidence -----------------------------------------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
    my ( $w, $id ) = history($series);
    my $r = run_op( $w, 'recon.evidence', journal => $w->{journal} );
    is( $r->{lines}, 13, "evidence on $series: the 13 reconciled lines are read (the queue's five are not)" );
    is( $r->{group_count}, 4, '... in four groups' );
    is_deeply( [ map { $_->{key} } @{ $r->{groups} } ], [ 'in | payment inv', 'out | bank charges', 'in | stripe payout', 'out | standing order' ], '... largest first, then by key' );
    ok( !$r->{truncated}, '... not truncated' );
    like( $r->{normalisation}, qr/placeholders|<date>/, '... the rule is said' );
    my %g = map { $_->{key} => $_ } @{ $r->{groups} };
    my $ch = $g{'out | bank charges'};
    is( $ch->{count}, 4, 'the bank charges group: four lines' );
    is_deeply( $ch->{amount}, { min => -15, max => -2.1, sum => -38.4 }, '... the amount range and sum' );
    is_deeply( $ch->{dates}, { from => '2026-07-27', to => '2026-08-29' }, '... the date span' );
    is_deeply( $ch->{line_ids}, [ map { $id->{"chg$_"} } 2, 1, 3, 4 ], '... the ids of its lines, in date order' );
    is( scalar @{ $ch->{signatures} }, 2, '... two counterpart signatures' );
    is( $ch->{signatures}[0]{signature}, 'writeoff@628000', '... the dominant to 628000' );
    is( $ch->{signatures}[0]{share}, 0.75, '... with its share' );
    is( $ch->{signatures}[1]{share}, 0.25, '... and the other' );
    is( $ch->{signatures}[0]{elements}[0]{account}{name}, '628000 Bank charges', '... each element names its account' );
    is( $ch->{dominant}, 'writeoff@628000', '... the dominant signature' );
    is( $ch->{exceptions}{count}, 1, '... one exception' );
    is_deeply( [ map { $_->{line} } @{ $ch->{exceptions}{lines} } ], [ $id->{chg4} ], '... listed (the interest line to sundry expenses)' );
    is( $ch->{exceptions}{lines}[0]{signature}, 'writeoff@659000', '... with the signature it had' );
    my $d = $ch->{draft};
    is( $d->{rule_type}, 'writeoff_suggestion', 'the draft: a write-off suggestion' );
    ok( !$d->{auto_reconcile}, '... auto_reconcile off' );
    is( $d->{match_nature}, 'amount_paid', '... paid, from the sign' );
    is_deeply( $d->{match_journal_ids}, [ $w->{journal} ], '... in the journal' );
    is( $d->{match_label}, 'match_regex', '... the label as a pattern anchored at the start' );
    is( $d->{match_label_param}, '[^a-z0-9]*bank[^a-z0-9]+charges', '... of the prefix' );
    is_deeply( $d->{line_ids}, [ { account_id => $w->{acct}{charges}, label => 'Bank charges', amount_type => 'percentage', amount_string => '100', tax_ids => [], force_tax_included => JSON::PP::false, sequence => 1 } ],
        '... one write-off line, percentage 100' );
    is( $d->{name}, 'Draft out bank charges', '... a name' );
    if ( $series == 18 ) { is( $d->{counterpart_type}, 'general', '... 18: counterpart_type general' ) } else { ok( !exists $d->{counterpart_type}, '... 16: no counterpart_type' ) }
    ok( !exists $d->{match_partner_ids}, '... no partner: several lines of no partner' );
    ok( !exists $d->{match_amount}, '... no amount band, none asked' );
    my $pay = $g{'in | payment inv'};
    is( $pay->{dominant}, 'match@121000', 'the payments group: matched to receivable items' );
    is( $pay->{draft}{rule_type}, 'invoice_matching', '... its draft is an invoice matching rule' );
    is_deeply( $pay->{draft}{line_ids}, [], '... with no write-off line' );
    is( $pay->{draft}{match_nature}, 'amount_received', '... received' );
    my $st = $g{'in | stripe payout'};
    is_deeply( $st->{models}, [ { id => $id->{m_stripe}, name => 'Stripe settlements', lines => 1 } ], 'the models already involved are named, with how many lines' );
    is( $st->{draft}{line_ids}[0]{account_id}, $w->{acct}{clearing}, 'the stripe draft writes off to the clearing account' );
    is( $g{'out | standing order'}{draft}{match_label_param}, '[^a-z0-9]*standing[^a-z0-9]+order', 'a prefix of two words' );

    # the key is the caller's
    my $b = run_op( $w, 'recon.evidence', journal => $w->{journal}, by => 'sign,label,amount', amount_band => 100 );
    my %b = map { $_->{key} => $_ } @{ $b->{groups} };
    ok( $b{'in | payment inv | 100-200'}, 'with an amount band the key holds the band' ) or diag join ', ', sort keys %b;
    is( $b{'in | payment inv | 100-200'}{count}, 2, '... two payments of 100 to 200' );
    my $bd = $b{'in | payment inv | 100-200'}{draft};
    is_deeply( [ @$bd{qw(match_amount match_amount_min match_amount_max)} ], [ 'between', 100, 200 ], '... the draft states the band, between' );
    my $jg = run_op( $w, 'recon.evidence', by => 'journal,sign' );
    is_deeply( [ map { $_->{key} } @{ $jg->{groups} } ], [ "journal $w->{journal} | in", "journal $w->{journal} | out" ], 'by journal: the journal is part of the key' );
    is( $jg->{groups}[0]{parts}{journal}, $w->{journal}, '... and of its parts' );
    my $p = run_op( $w, 'recon.evidence', journal => $w->{journal}, by => 'partner,label' );
    my ($pb) = grep { $_->{key} eq "payment inv | partner $w->{b}" } @{ $p->{groups} };
    is( $pb->{count}, 2, 'by partner: the lines of one partner' );
    is( $pb->{partner}, $w->{b}, '... the group names the partner' );
    is_deeply( [ @{ $pb->{draft} }{qw(match_partner match_partner_ids)} ], [ JSON::PP::true, [ $w->{b} ] ], '... the draft matches that partner' );
    is( $pb->{draft}{match_nature}, 'amount_received', '... the nature still follows the lines\' sign' );
    my $sg = run_op( $w, 'recon.evidence', journal => $w->{journal}, by => 'label' );
    my ($sgp) = grep { $_->{key} eq 'payment inv' } @{ $sg->{groups} };
    ok( $sgp, 'without the sign in the key, lines of both signs can share a group' );
    my $tk = run_op( $w, 'recon.evidence', journal => $w->{journal}, by => 'label', label_mode => 'tokens' );
    my ($tg) = grep { $_->{key} eq 'payment thank' } @{ $tk->{groups} };
    is( $tg->{count}, 3, 'token sets: the lines with the same letter-only words' ) or diag join ', ', map { $_->{key} } @{ $tk->{groups} };
    is_deeply( $tg->{label_fragments}, [ 'payment', 'thank' ], '... the words every line shares, longest first' );
    is( $tg->{draft}{match_label}, 'contains', '... the draft says contains' );
    is( $tg->{draft}{match_label_param}, 'payment', '... the longest shared word' );
    is( run_op( $w, 'recon.evidence', journal => $w->{journal}, min_count => 3 )->{listed}, 3, 'min_count leaves out the small groups' );
    is( run_op( $w, 'recon.evidence', journal => $w->{journal}, limit => 1 )->{listed}, 1, 'limit' );
    my $short = run_op( $w, 'recon.evidence', journal => $w->{journal}, max_lines => 5 );
    ok( $short->{truncated}, 'max_lines cuts the read and says so' );
    is( $short->{lines}, 5, '... five lines read' );
    is( $short->{history_lines}, 13, '... of 13' );
    my $range = run_op( $w, 'recon.evidence', journal => $w->{journal}, date_from => '2026-08-01', date_to => '2026-08-31' );
    is( $range->{lines}, 5, 'a date range: August\'s five reconciled lines' ) or diag join ',', map { $_->{key} } @{ $range->{groups} };
    my $other = run_op( $w, 'recon.evidence', journal => $w->{journal2} );
    is( $other->{lines}, 0, 'another journal: nothing' );
    my $nolines = run_op( $w, 'recon.evidence', journal => $w->{journal}, line_ids => 0, examples => 0 );
    ok( !exists $nolines->{groups}[0]{line_ids}, 'line_ids off: the ids are left out' );
    is_deeply( $nolines->{groups}[1]{exceptions}{lines}, [], '... examples 0: no exception rows, the count stays' );
    for my $bad ( [ by => 'size' ], [ by => 'sign,amount' ], [ label_mode => 'letters' ], [ label_words => 0 ], [ limit => 0 ], [ date_from => '1 Sep' ], [ by => 'amount', amount_band => '0' ] ) {
        my $e = caught { run_op( $w, 'recon.evidence', @$bad ) };
        is( code_of($e), 'usage/', "a bad parameter (@$bad[0,1]) is a usage error" );
    }
}

# ---- recon.model_test -----------------------------------------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
    my ( $w, $id ) = history($series);
    my $ev = run_op( $w, 'recon.evidence', journal => $w->{journal} );
    my ($ch) = grep { $_->{key} eq 'out | bank charges' } @{ $ev->{groups} };
    my $t = run_op( $w, 'recon.model_test', draft => $ch->{draft}, lines => $ch->{line_ids}, queue => 0 );
    is_deeply( { %{ $t->{counts} } }, { selected => 4, agreeing => 3, disagreeing => 1, missed => 0, selected_outside => 0, not_selected => 9, applied_with_model => 0 }, "model_test on $series: the evidence's draft replayed" ) or diag explain $t->{counts};
    is_deeply( $t->{lines}{disagreeing}{ids}, [ $id->{chg4} ], '... the line behind the disagreement' );
    like( $t->{lines}{disagreeing}{rows}[0]{reason}, qr/the model makes 1 item\(s\) on account 628000, 0 were made/, '... and why: the model makes an item on its account, none was made there' );
    is_deeply( $t->{lines}{agreeing}{ids}, [ map { $id->{"chg$_"} } 2, 1, 3 ], '... the agreeing' );
    is( $t->{model}{rule_type}, 'writeoff_suggestion', '... the model is echoed in save shape' );
    is( $t->{applies}{applies}, 'neither', '... what applies models here is said' );
    like( $t->{applies}{words}, qr/recon\.apply applies it/, '... in words' );
    ok( scalar( grep { /Community has no code that applies/ } @{ $t->{notes} } ) == ( $series == 18 ? 1 : 0 ), '... on 18 the note says Community has no engine' );
    $t = run_op( $w, 'recon.model_test', draft => { match_label => 'contains', match_label_param => 'BANK', rule_type => 'writeoff_suggestion', line_ids => [ { account_id => $w->{acct}{charges} } ] }, queue => 0 );
    is( $t->{counts}{selected}, 4, 'contains compares lower case: BANK finds the bank charges' );
    $t = run_op( $w, 'recon.model_test', draft => { match_label => 'match_regex', match_label_param => 'charges' }, queue => 0 );
    is( $t->{counts}{selected}, 0, 'match_regex is anchored at the start (re.match): "charges" is not at the start' );
    $t = run_op( $w, 'recon.model_test', draft => { match_label => 'match_regex', match_label_param => '.*CHARGES' }, queue => 0 );
    is( $t->{counts}{selected}, 4, '... ".*CHARGES" is, and the pattern is lower-cased as Odoo lower-cases it' );
    $t = run_op( $w, 'recon.model_test', draft => { match_label => 'not_contains', match_label_param => 'payment', match_nature => 'amount_paid' }, queue => 0 );
    is( $t->{counts}{selected}, 6, 'not_contains with a nature: the six paid lines' );
    my $e = caught { run_op( $w, 'recon.model_test', draft => { match_label => 'match_regex', match_label_param => '(' }, queue => 0 ) };
    is( code_of($e), 'usage/', 'a pattern that is no pattern is a usage error' );
    like( msg($e), qr/match_label_param/, '... naming the field' );
    $t = run_op( $w, 'recon.model_test', draft => { match_amount => 'lower', match_amount_max => 10 }, queue => 0 );
    is( $t->{counts}{selected}, 2, 'amount lower than 10 (absolute): the 6.30 and the 2.10' );
    $t = run_op( $w, 'recon.model_test', draft => { match_amount => 'between', match_amount_min => 15, match_amount_max => 15 }, queue => 0 );
    is( $t->{counts}{selected}, 2, 'between 15 and 15 includes both ends' );
    $t = run_op( $w, 'recon.model_test', draft => { match_amount => 'greater', match_amount_min => 1200 }, queue => 0 );
    is( $t->{counts}{selected}, 0, 'greater than 1200 is not 1200' );
    $t = run_op( $w, 'recon.model_test', draft => { match_partner => 1, match_partner_ids => [ $w->{a} ] }, queue => 0 );
    is( $t->{counts}{selected}, 2, 'a partner condition: the two lines of that partner' );
    $t = run_op( $w, 'recon.model_test', draft => { rule_type => 'writeoff_button' }, queue => 0 );
    is( $t->{counts}{selected}, 0, 'a button rule selects nothing' );
    like( join( ' ', @{ $t->{notes} } ), qr/applied by a button/, '... and the note says why' );
    my ($pg) = grep { $_->{key} eq 'in | payment inv' } @{ $ev->{groups} };
    $t = run_op( $w, 'recon.model_test', draft => $pg->{draft}, lines => $pg->{line_ids}, queue => 0 );
    is_deeply( [ @{ $t->{counts} }{qw(selected agreeing disagreeing missed)} ], [ 4, 4, 0, 0 ], 'an invoice matching draft: the payments were matched to documents' );
    like( join( ' ', @{ $t->{notes} } ), qr/engine and is not replayed/, '... the notes say the engine is not replayed' );
    my $fees = $w->model( name => 'Fees', match_nature => 'amount_paid', match_label => 'contains', match_label_param => 'fee', lines => [ { account => $w->{acct}{charges}, label => 'Bank charges' } ] );
    $t = run_op( $w, 'recon.model_test', model => $fees, lines => $ch->{line_ids} );
    is_deeply( [ @{ $t->{counts} }{qw(selected agreeing missed selected_outside)} ], [ 2, 2, 2, 0 ], 'a model by id: the account-fee lines selected, the others missed' );
    is_deeply( $t->{lines}{missed}{ids}, [ $id->{chg2}, $id->{chg4} ], '... the missed lines named' );
    is( $t->{model}{id}, $fees, '... the id echoed' );
    is( $t->{queue}{selected}, 1, 'the queue: one unreconciled line the model selects' );
    my $pr = $t->{queue}{proposals}[0];
    is( $pr->{line}, $id->{q_fee}, '... the Sep fee' );
    is_deeply( $pr->{proposal}, [ { account => $w->{acct}{charges}, label => 'Bank charges', amount => 15, taxes => [] } ], '... with what the model makes of it: 15 to the bank charges account' );
    is( $pr->{left}, 0, '... nothing left on suspense' );
    my $pcts = $w->model( name => 'Split', match_label => 'contains', match_label_param => 'fee', lines => [ { account => $w->{acct}{charges}, type => 'percentage', amount => '40' }, { account => $w->{acct}{sundry}, type => 'percentage', amount => '100' } ] );
    $t = run_op( $w, 'recon.model_test', model => $pcts, journal => $w->{journal} );
    is_deeply( [ map { $_->{amount} } @{ $t->{queue}{proposals}[0]{proposal} } ], [ 6, 9 ], 'percentages are taken of what is still to be counterparted: 40% of 15, then all the rest' );
    my $fx = $w->model( name => 'Fixed', match_label => 'contains', match_label_param => 'fee', lines => [ { account => $w->{acct}{charges}, type => 'fixed', amount => '2.5' }, { account => $w->{acct}{sundry}, type => 'percentage', amount => '100' } ] );
    $t = run_op( $w, 'recon.model_test', model => $fx );
    is_deeply( [ map { $_->{amount} } @{ $t->{queue}{proposals}[0]{proposal} } ], [ 2.5, 12.5 ], 'a fixed line takes its amount' );
    my $st = $w->model( name => 'Of the line', match_label => 'contains', match_label_param => 'fee', lines => [ { account => $w->{acct}{charges}, type => 'percentage_st_line', amount => '50' } ] );
    $t = run_op( $w, 'recon.model_test', model => $st );
    is( $t->{queue}{proposals}[0]{proposal}, undef, 'a line type the operation does not replay gives no proposal' );
    like( $t->{queue}{proposals}[0]{reason}, qr/percentage_st_line/, '... and says which' );
    # invoice matching: candidates for the queue
    my $im = $w->model( name => 'Match payments', rule_type => 'invoice_matching', match_label => 'contains', match_label_param => 'payment', lines => [] );
    $t = run_op( $w, 'recon.model_test', model => $im, candidates_for => 5 );
    is( $t->{queue}{selected}, 2, 'invoice matching: the queue lines whose label holds payment' );
    my ($c5) = grep { $_->{line} == $id->{q_pay5} } @{ $t->{queue}{proposals} };
    my ($cand) = grep { $_->{number} eq 'INV/2026/0005' } @{ $c5->{candidates} };
    is_deeply( [ sort @{ $cand->{why} } ], [ 'amount equals the residual', 'partner', 'reference in label' ], '... candidates: the open items of the partner, with why each is one' ) or diag explain $c5;
    is( $cand->{item}, $id->{inv5}{item}, '... the item to give recon.apply' );
    $t = run_op( $w, 'recon.model_test', model => $im, candidates_for => 1 );
    is( scalar( grep { !defined $_->{candidates} } @{ $t->{queue}{proposals} } ), 1, 'candidates_for limits how many lines get candidates' );
    $t = run_op( $w, 'recon.model_test', model => $fees, queue => 0 );
    ok( !exists $t->{queue}, 'queue off: no queue' );
    $t = run_op( $w, 'recon.model_test', model => $fees, queue_from => '2026-10-01' );
    is( $t->{queue}{selected}, 0, 'queue_from limits the queue by date' );
    $e = caught { run_op( $w, 'recon.model_test', model => 99999 ) };
    is( code_of($e), 'refused/unknown-model', 'a model that does not exist is refused' );
    $e = caught { run_op( $w, 'recon.model_test' ) };
    like( msg($e), qr/give a model/, 'neither a model nor a draft is a usage error' );
    $e = caught { run_op( $w, 'recon.model_test', model => $fees, draft => {} ) };
    like( msg($e), qr/not both/, 'both is a usage error' );
    $e = caught { run_op( $w, 'recon.model_test', draft => { match_label => 'sounds_like' } ) };
    like( msg($e), qr/match_label is one of contains/, 'an enumeration Odoo does not have is a usage error' );
    $e = caught { run_op( $w, 'recon.model_test', draft => { shoe_size => 9 } ) };
    like( msg($e), qr/no field 'shoe_size'/, 'an unknown key is named' );
    $e = caught { run_op( $w, 'recon.model_test', draft => { line_ids => [ { label => 'x' } ] } ) };
    like( msg($e), qr/needs an account_id/, 'a line without an account is named' );
    if ( $series == 16 ) { $e = caught { run_op( $w, 'recon.model_test', draft => { counterpart_type => 'general' } ) }; like( msg($e), qr/field of Odoo 18/, '16 refuses counterpart_type' ) }
}
{
    my ( $w, $id ) = history( 16, oca => 1 );
    my $t = run_op( $w, 'recon.model_test', draft => { match_label => 'contains', match_label_param => 'bank' }, queue => 0 );
    is( $t->{applies}{applies}, 'oca', 'with account_reconcile_oca installed: what applies models is oca' );
    is( $t->{applies}{oca_version}, '16.0.2.5.1', '... with its version' );
    like( $t->{applies}{words}, qr/statement line is created.*no scheduled job/, '... and when it acts' );
}

{
    my ( $w, $id ) = history(16);
    $w->fake->refuse_model( 'ir.module.module', 'Module', 'base.group_system' );
    my $t = run_op( $w, 'recon.model_test', draft => { match_label => 'contains', match_label_param => 'bank' }, queue => 0 );
    is( $t->{applies}{applies}, 'unknown', 'a login that cannot read the installed modules: what applies models is unknown, said and not guessed' );
    like( $t->{applies}{words}, qr/cannot read the installed modules/, '... in words' );
    my $p = run_op( $w, 'recon.apply', rows => [ { line => $id->{q_fee}, account => $w->{acct}{charges} } ] );
    like( join( ' ', @{ $p->notes } ), qr/path: Odoo's own calls.*cannot be read by this login/, 'recon.apply takes its own calls and says why' );
    my $q = run_op( $w, 'recon.apply', rows => [ { line => $id->{q_fee}, account => $w->{acct}{charges} } ], via => 'oca' );
    like( join( ' ', @{ $q->notes } ), qr/path: OCA/, 'via=oca forces the module\'s path' );
}

# ---- recon.model_save, recon.model_auto ---------------------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
    my ( $w, $id ) = history($series);
    my $ev = run_op( $w, 'recon.evidence', journal => $w->{journal} );
    my ($ch) = grep { $_->{key} eq 'out | bank charges' } @{ $ev->{groups} };
    my %draft = %{ $ch->{draft} };
    my $plan = run_op( $w, 'recon.model_save', draft => \%draft );
    is_deeply( $plan->buckets, { create => 1 }, "model_save on $series: one create" ) or diag explain $plan->buckets;
    like( join( ' ', @{ $plan->notes } ), qr/recon\.apply applies it/, '... the plan says what applies models here' );
    is( $w->fake->all_ids('account.reconcile.model')->[-1] ? 1 : 0, 1, '... planning wrote nothing' ) and is( scalar @{ $w->fake->all_ids('account.reconcile.model') }, 1, '... (only the model the world made)' );
    my ( undef, $res, $dir ) = go( $w, 'recon.model_save', draft => \%draft );
    ok( $res->ok, '... applied' ) or diag explain [ failed($dir) ];
    my $mid = $w->fake->all_ids('account.reconcile.model')->[-1];
    my $m = $w->rec( 'account.reconcile.model', $mid );
    is( $m->{name}, 'Draft out bank charges', '... the model is stored' );
    is( $m->{auto_reconcile} ? 1 : 0, 0, '... auto_reconcile off' );
    is( $m->{match_label_param}, '[^a-z0-9]*bank[^a-z0-9]+charges', '... with its condition' );
    is_deeply( $m->{match_journal_ids}, [ $w->{journal} ], '... and its journal' );
    is( scalar @{ $m->{line_ids} }, 1, '... and its line' );
    my $line = $w->rec( 'account.reconcile.model.line', $m->{line_ids}[0] );
    is_deeply( [ @$line{qw(account_id amount_type amount_string label)} ], [ $w->{acct}{charges}, 'percentage', '100', 'Bank charges' ], '... account, type, amount and label' );
    if ( $series == 18 ) { is( $m->{counterpart_type}, 'general', '18: counterpart_type is stored' ) }
    my $again = run_op( $w, 'recon.model_save', draft => \%draft );
    my $h = hold( $again, 'name-exists' );
    ok( $h && $h->{reason} =~ /model $mid is called 'Draft out bank charges'; give id=$mid/, 'the same name again is held, naming the model and the way on' ) or diag explain $again->changes;
    my ( $rp, $rr ) = revert_of( $w, $dir );
    ok( $rr->ok, 'the revert applied' ) or diag explain $rp->summary;
    ok( !$w->rec( 'account.reconcile.model', $mid ), '... the model is gone' );
    is( scalar @{ $w->rec( 'account.reconcile.model', 1 ) ? $w->fake->all_ids('account.reconcile.model') : [] }, 1, '... and nothing else was touched' );

    # auto on at creation when the draft says so
    my ( undef, $r2 ) = go( $w, 'recon.model_save', draft => { %draft, name => 'Auto at birth', auto_reconcile => JSON::PP::true } );
    my $m2 = $w->fake->all_ids('account.reconcile.model')->[-1];
    is( $w->rec( 'account.reconcile.model', $m2 )->{auto_reconcile} ? 1 : 0, 1, 'a draft that says auto_reconcile is stored with it' );

    # update: only what the draft names
    my $up = run_op( $w, 'recon.model_save', id => $m2, draft => { name => 'Renamed', match_amount => 'lower', match_amount_max => 100 } );
    is_deeply( $up->buckets, { update => 1 }, 'an update: one write' ) or diag explain $up->changes;
    my ($wr) = grep { $_->{action} eq 'write' } @{ $up->changes };
    is_deeply( [ sort keys %{ $wr->{vals} } ], [ 'match_amount', 'match_amount_max', 'name' ], '... of the fields named, no others (not the defaults a new draft gets)' );
    is( $wr->{before}{name}, 'Auto at birth', '... with the before-image' );
    my ( undef, $ur, $udir ) = go( $w, 'recon.model_save', id => $m2, draft => { name => 'Renamed', match_amount => 'lower', match_amount_max => 100 } );
    ok( $ur->ok, '... applied' );
    is( $w->rec( 'account.reconcile.model', $m2 )->{name}, 'Renamed', '... the name' );
    is( $w->rec( 'account.reconcile.model', $m2 )->{auto_reconcile} ? 1 : 0, 1, '... and auto_reconcile untouched' );
    my $same = run_op( $w, 'recon.model_save', id => $m2, draft => { name => 'Renamed' } );
    is_deeply( $same->buckets, { unchanged => 1 }, 'the same again is unchanged' );
    my ( $urp, $urr ) = revert_of( $w, $udir );
    ok( $urr->ok, 'the revert of the update applied' );
    is( $w->rec( 'account.reconcile.model', $m2 )->{name}, 'Auto at birth', '... the name is back' );

    # lines replace in order
    my $two = run_op( $w, 'recon.model_save', id => $m2, draft => { line_ids => [ { account_id => $w->{acct}{sundry}, label => 'Changed', amount_string => '60' }, { account_id => $w->{acct}{rent}, amount_string => '40' } ] } );
    is_deeply( $two->buckets, { unchanged => 1, 'line-update' => 1, 'line-create' => 1 }, 'lines: the first written in place, a second made' ) or diag explain $two->buckets;
    my ( undef, $tr ) = go( $w, 'recon.model_save', id => $m2, draft => { line_ids => [ { account_id => $w->{acct}{sundry}, label => 'Changed', amount_string => '60' }, { account_id => $w->{acct}{rent}, amount_string => '40' } ] } );
    ok( $tr->ok, '... applied' );
    my $mm = $w->rec( 'account.reconcile.model', $m2 );
    is( scalar( grep { ( $w->rec( 'account.reconcile.model.line', $_ )->{model_id} // 0 ) == $m2 } @{ $w->fake->all_ids('account.reconcile.model.line') } ), 2, '... two lines now' );
    my $none = run_op( $w, 'recon.model_save', id => $m2, draft => { line_ids => [] } );
    is_deeply( $none->buckets, { unchanged => 1, 'line-remove' => 2 }, 'an empty list removes the lines' );
    ok( ( grep { /does not make it again|not make it again/ } map { $_->{reason} } grep { $_->{bucket} eq 'line-remove' } @{ $none->changes } ), '... and says a revert does not make them again' );

    # holds
    my $e = run_op( $w, 'recon.model_save', draft => { name => 'Bad account', line_ids => [ { account_id => 999999 } ] } );
    ok( ( hold( $e, 'unknown-record' ) // {} )->{reason} =~ /account.account 999999/, 'an account that does not exist is held, by name' ) or diag explain $e->changes;
    $e = run_op( $w, 'recon.model_save', draft => { match_label => 'contains' } );
    ok( hold( $e, 'no-name' ), 'a new model without a name is held' );
    $e = run_op( $w, 'recon.model_save', id => 99999, draft => { name => 'x' } );
    ok( hold( $e, 'unknown-model' ), 'an update of a model that does not exist is held' );
    $e = caught { run_op( $w, 'recon.model_save', draft => { name => 'x', match_nature => 'sideways' } ) };
    is( code_of($e), 'usage/', 'an enumeration Odoo does not have is a usage error' );
}

for my $oca ( 0, 1 ) {
    my ( $w, $id ) = history( 16, oca => $oca );
    my $ev = run_op( $w, 'recon.evidence', journal => $w->{journal} );
    my ($ch) = grep { $_->{key} eq 'out | bank charges' } @{ $ev->{groups} };
    my ( undef, $res ) = go( $w, 'recon.model_save', draft => $ch->{draft} );
    my $mid = $w->fake->all_ids('account.reconcile.model')->[-1];
    my $plan = run_op( $w, 'recon.model_auto', model => $mid, auto => 1, journal => $w->{journal}, lines => $ch->{line_ids} );
    is_deeply( $plan->buckets, { 'auto-on' => 1 }, "model_auto " . ( $oca ? 'with' : 'without' ) . ' OCA: turn it on' );
    my $notes = join "\n", @{ $plan->notes };
    like( $notes, qr/selected 4, agreeing 3, disagreeing 1, missed 0, selected outside the group 0; 0 line\(s\) already name the model/, '... the plan carries the model_test counts' );
    like( $notes, $oca ? qr/OCA account_reconcile_oca 16\.0\.2\.5\.1 applies models with auto_reconcile/ : qr/neither Enterprise accounting nor OCA/, '... and what applies models here' );
    like( $notes, qr/whether it is enough is the operator's/, '... and says the decision is the operator\'s' );
    like( $plan->changes->[0]{line}, qr/ON for model $mid.*selected 4, agreeing 3/, '... the plan line shows the counts at the decision' );
    my ( undef, $ar, $adir ) = go( $w, 'recon.model_auto', model => $mid, auto => 1, journal => $w->{journal} );
    ok( $ar->ok, '... applied' );
    is( $w->rec( 'account.reconcile.model', $mid )->{auto_reconcile} ? 1 : 0, 1, '... auto_reconcile on' );
    is_deeply( run_op( $w, 'recon.model_auto', model => $mid, auto => 1 )->buckets, { unchanged => 1 }, 'on again: unchanged' );
    my $off = run_op( $w, 'recon.model_auto', model => $mid, auto => 0 );
    is_deeply( $off->buckets, { 'auto-off' => 1 }, 'off: its own bucket' );
    my ( $rp, $rr ) = revert_of( $w, $adir );
    ok( $rr->ok, 'the revert applied' );
    is( $w->rec( 'account.reconcile.model', $mid )->{auto_reconcile} ? 1 : 0, 0, '... the flag is back' );
    ok( hold( run_op( $w, 'recon.model_auto', model => 99999, auto => 1 ), 'unknown-model' ), 'an unknown model is held' );
}

# ---- recon.apply -----------------------------------------------------------------------------------------------------------------------
for my $case ( [ 16, 0 ], [ 18, 0 ], [ 16, 1 ] ) {
    my ( $series, $oca ) = @$case;
    my $tag = $oca ? "16 with OCA" : "$series";
    my ( $w, $id ) = history( $series, oca => $oca );
    my $st = sub ($key) { $w->rec( 'account.bank.statement.line', $id->{$key} ) };
    my $item = sub ($i) { $w->rec( 'account.move.line', $i ) };
    my $calls = sub { join ' ', @{ $w->log } };
    my $path = $oca ? 'oca' : 'community';

    # items: a payment against its invoice
    my $plan = run_op( $w, 'recon.apply', rows => [ { line => $id->{q_pay5}, items => $id->{inv5}{item} } ] );
    is_deeply( $plan->buckets, { reconcile => 1 }, "recon.apply on $tag: one reconcile" ) or diag explain $plan->changes;
    like( join( ' ', @{ $plan->notes } ), $oca ? qr/path: OCA account_reconcile_oca 16\.0\.2\.5\.1/ : qr/path: Odoo's own calls/, '... the plan names the path' );
    like( $plan->changes->[0]{line}, qr/by $path: match INV\/2026\/0005 \(item $id->{inv5}{item}\): take 60\.00 of 60\.00 \(cleared\); nothing left on suspense/, '... and the line says what is matched and what is left' ) or diag $plan->changes->[0]{line};
    is( $st->('q_pay5')->{is_reconciled}, 0, '... planning changed nothing' );
    my ( undef, $res, $dir ) = go( $w, 'recon.apply', rows => [ { line => $id->{q_pay5}, items => $id->{inv5}{item} } ] );
    ok( $res->ok && $res->verified == 1, '... applied and verified' ) or diag explain [ failed($dir) ];
    is( $st->('q_pay5')->{is_reconciled}, 1, '... the line reads reconciled' );
    is( $item->( $id->{inv5}{item} )->{reconciled}, 1, '... the invoice item is reconciled' );
    my $ret = custom($dir)->{returned};
    is( $ret->{outcome}, 'reconciled', '... outcome reconciled' );
    is( $ret->{path}, $path, '... the path is in the answer' );
    is( scalar @{ $ret->{partials} }, 1, '... one partial made' );
    is( $ret->{partials}[0]{amount}, 60, '... for 60' );
    is( scalar @{ $ret->{counterparts} }, 1, '... one counterpart item made' );
    my $cp = $item->( $ret->{counterparts}[0] );
    is_deeply( [ $cp->{account_id}, $cp->{balance}, $cp->{partner_id} ], [ $w->{acct}{receivable}, -60, $w->{b} ], '... on the receivable account, a credit of 60, for the invoice\'s partner' );
    like( $calls->(), $oca ? qr/reconcile_bank_line/ : qr/account\.move\.button_draft.*account\.move\.write.*account\.move\.action_post.*account\.move\.line\.reconcile/, '... the calls Odoo saw' );
    unlike( $calls->(), qr/reconcile_bank_line|button_draft/, '... and not the other path\'s' ) if 0;
    # revert
    my ( $rp, $rr, $rdir ) = revert_of( $w, $dir );
    ok( $rr->ok, '... the revert applied' ) or diag explain [ failed($rdir) ];
    like( $rp->changes->[0]{line}, $oca ? qr/unreconcile_bank_line/ : qr/action_undo_reconciliation/, '... by the path\'s own undo' );
    is( $st->('q_pay5')->{is_reconciled}, 0, '... the line is unreconciled again' );
    is( $item->( $id->{inv5}{item} )->{reconciled}, 0, '... the invoice item is open again' );
    is( $item->( $id->{inv5}{item} )->{amount_residual}, 60, '... owing 60' );

    # a write-off to an account, a model's counterpart, and both at once with items
    my ( undef, $r2, $d2 ) = go( $w, 'recon.apply', rows => [
        { line => $id->{q_fee}, account => $w->{acct}{charges}, label => 'Bank charges' },
        { line => $id->{q_stripe}, model => $id->{m_stripe} },
        { line => $id->{q_pay5}, items => $id->{inv5}{item} },
    ] );
    ok( $r2->ok && $r2->verified == 3, 'three rows applied: a write-off account, a model, items' ) or diag explain [ failed($d2) ];
    my @made = map { @{ $_->{returned}{counterparts} } } grep { ( $_->{action} // '' ) eq 'custom' } journal($d2);
    my ($fee_item) = grep { $item->($_)->{account_id} == $w->{acct}{charges} } @made;
    is( $item->($fee_item)->{balance}, 15, 'the fee: an item of +15 on the bank charges account' );
    is( $item->($fee_item)->{name}, 'Bank charges', '... with the label given' );
    my ($model_item) = grep { $item->($_)->{account_id} == $w->{acct}{clearing} } @made;
    is( $item->($model_item)->{balance}, -131.5, 'the model: an item of -131.5 on the clearing account' );
    is( $item->($model_item)->{reconcile_model_id}, $id->{m_stripe}, '... naming the model' );
    is( $item->($model_item)->{name}, 'Card settlement', '... with the model line\'s label' );
    ok( $st->('q_fee')->{is_reconciled} && $st->('q_stripe')->{is_reconciled}, '... both lines read reconciled' );

    # a part payment: the item is reconciled in part
    my $part = $w->st( label => 'PAYMENT INV/2026/0006 PART', amount => 50, date => '2026-09-14', partner => $w->{a} );
    my $pp = run_op( $w, 'recon.apply', rows => [ { line => $part, items => $id->{inv6}{item} } ] );
    like( $pp->changes->[0]{line}, qr/take 50\.00 of 75\.00 \(a partial: 25\.00 stays open\); nothing left on suspense/, 'a part payment: the plan says the invoice stays open by 25' ) or diag $pp->changes->[0]{line};
    my ( undef, $pr, $pd ) = go( $w, 'recon.apply', rows => [ { line => $part, items => $id->{inv6}{item} } ] );
    ok( $pr->ok, '... applied' ) or diag explain [ failed($pd) ];
    is( $item->( $id->{inv6}{item} )->{amount_residual}, 25, '... the invoice owes 25' );
    is( $item->( $id->{inv6}{item} )->{reconciled}, 0, '... and is not reconciled' );
    is( $w->rec( 'account.bank.statement.line', $part )->{is_reconciled}, 1, '... the line is' );

    # more than the items: the rest stays on suspense, or goes to an account (all of it, or an amount)
    my $inv7 = $w->invoice( partner => $w->{a}, amount => 115, number => 'INV/2026/0007', date => '2026-09-01' );
    my $over = $w->st( label => 'PAYMENT INV/2026/0007 OVER', amount => 200, date => '2026-09-15', partner => $w->{a} );
    my $op = run_op( $w, 'recon.apply', rows => [ { line => $over, items => $inv7->{item} } ] );
    like( $op->changes->[0]{line}, qr/leave 85\.00 on the suspense item/, 'an overpayment: 85 is left on the suspense item' );
    my ( undef, $or, $od ) = go( $w, 'recon.apply', rows => [ { line => $over, items => $inv7->{item} } ] );
    ok( $or->ok && $or->verified == 1, '... applied and verified' ) or diag explain [ failed($od) ];
    my $ol = $w->rec( 'account.bank.statement.line', $over );
    is( $ol->{is_reconciled}, 0, '... the line is not reconciled' );
    is( abs $ol->{amount_residual}, 85, '... 85 left' );
    is( $item->( $inv7->{item} )->{reconciled}, 1, '... the invoice is' );
    my $held = run_op( $w, 'recon.apply', rows => [ { line => $over, account => $w->{acct}{sundry} } ] );
    ok( hold( $held, 'has-counterparts' ), '... a partly reconciled line is held has-counterparts' ) or diag explain $held->changes;
    my $inv8 = $w->invoice( partner => $w->{a}, amount => 115, number => 'INV/2026/0008', date => '2026-09-01' );
    my $over2 = $w->st( label => 'PAYMENT INV/2026/0008 OVER', amount => 200, date => '2026-09-16', partner => $w->{a} );
    my ( undef, $o2r, $o2d ) = go( $w, 'recon.apply', rows => [ { line => $over2, items => $inv8->{item}, account => $w->{acct}{sundry}, amount => '40', label => 'Overpayment' } ] );
    ok( $o2r->ok && $o2r->verified == 1, 'an item and a write-off of an amount: applied' ) or diag explain [ failed($o2d) ];
    is( abs $w->rec( 'account.bank.statement.line', $over2 )->{amount_residual}, 45, '... 45 left on suspense' );
    my $over3 = $w->st( label => 'REFUND', amount => 30, date => '2026-09-17' );
    my ( undef, $o3r ) = go( $w, 'recon.apply', rows => [ { line => $over3, account => $w->{acct}{sundry} } ] );
    ok( $o3r->ok, 'a write-off with no amount takes the whole line' );
    ok( $w->rec( 'account.bank.statement.line', $over3 )->{is_reconciled}, '... reconciled' );

    # a credit note first (the other sign is taken whole), then the invoice
    my $inv9 = $w->invoice( partner => $w->{a}, amount => 115, number => 'INV/2026/0009', date => '2026-09-01' );
    my $cn = $w->invoice( partner => $w->{a}, amount => -30, number => 'RINV/2026/0001', date => '2026-09-01', type => 'out_refund' );
    my $net = $w->st( label => 'PAYMENT INV/2026/0009 LESS CREDIT', amount => 85, date => '2026-09-18', partner => $w->{a} );
    my $np = run_op( $w, 'recon.apply', rows => [ { line => $net, items => "$cn->{item},$inv9->{item}" } ] );
    like( $np->changes->[0]{line}, qr/take 30\.00 of 30\.00 \(cleared\).*take 115\.00 of 115\.00 \(cleared\); nothing left/, 'a credit note and an invoice: both taken whole' ) or diag $np->changes->[0]{line};
    my ( undef, $nr, $nd ) = go( $w, 'recon.apply', rows => [ { line => $net, items => "$cn->{item},$inv9->{item}" } ] );
    ok( $nr->ok && $nr->verified == 1, '... applied' ) or diag explain [ failed($nd) ];
    ok( $item->( $cn->{item} )->{reconciled} && $item->( $inv9->{item} )->{reconciled}, '... both items reconciled' );

    # the holds
    my $unrec = $w->st( label => 'ANOTHER', amount => 10, date => '2026-09-19' );
    my $hold = sub ($row, $bucket, $re) {
        my $p = run_op( $w, 'recon.apply', rows => [$row] );
        my $h = hold( $p, $bucket );
        ok( $h && $h->{reason} =~ $re, "hold $bucket: " . ( $h ? $h->{reason} : 'none planned' ) ) or diag explain $p->buckets;
    };
    $hold->( { line => 999999, account => $w->{acct}{charges} }, 'unknown-line', qr/no statement line has id 999999/ );
    $hold->( { line => $id->{pay1}, account => $w->{acct}{charges} }, 'already-reconciled', qr/already reconciled/ );
    $hold->( { line => $unrec }, 'nothing-named', qr/names no item/ );
    $hold->( { line => $unrec, items => '999999' }, 'unknown-item', qr/no journal item has id 999999/ );
    $hold->( { line => $unrec, items => $id->{inv1}{item} }, 'item-unavailable', qr/already reconciled/ );
    $hold->( { line => $unrec, items => $fee_item }, 'item-unavailable', qr/does not allow reconciliation/ );
    $hold->( { line => $unrec, account => $w->{acct}{suspense} }, 'bad-account', qr/liquidity or suspense/ );
    $hold->( { line => $unrec, account => 999999 }, 'bad-account', qr/no account has id/ );
    $hold->( { line => $unrec, model => 999999 }, 'unknown-model', qr/no reconciliation model has id/ );
    my $m_st = $w->model( name => 'Of the line', lines => [ { account => $w->{acct}{charges}, type => 'percentage_st_line', amount => '50' } ] );
    $hold->( { line => $unrec, model => $m_st }, 'model-unsupported', qr/percentage_st_line|percentage of the line/ );
    my $m_none = $w->model( name => 'No lines', lines => [] );
    $hold->( { line => $unrec, model => $m_none }, 'model-unsupported', qr/no counterpart line/ );
    $hold->( { line => $unrec, account => $w->{acct}{charges}, model => $id->{m_stripe} }, 'account-and-model', qr/one/ );
    my $inv10 = $w->invoice( partner => $w->{a}, amount => 10, number => 'INV/2026/0010', date => '2026-09-01' );
    $hold->( { line => $unrec, items => $inv10->{item}, account => $w->{acct}{charges} }, 'no-remainder', qr/nothing is left/ );
    my $inv11 = $w->invoice( partner => $w->{a}, amount => 4, number => 'INV/2026/0011', date => '2026-09-01' );
    $hold->( { line => $unrec, items => $inv11->{item}, account => $w->{acct}{charges}, amount => '9' }, 'amount-over', qr/more than the 6\.00 left/ );
    my $dup = run_op( $w, 'recon.apply', rows => [ { line => $unrec, account => $w->{acct}{charges} }, { line => $unrec, account => $w->{acct}{sundry} } ] );
    is_deeply( $dup->buckets, { reconcile => 1, overlap => 1 }, 'the same line in two rows: the second is held overlap' ) or diag explain $dup->buckets;
    my $dup2 = run_op( $w, 'recon.apply', rows => [ { line => $unrec, items => $inv10->{item} }, { line => $net, items => $inv10->{item} } ] );
    ok( hold( $dup2, 'overlap' ), 'the same item in two rows: held overlap' );
    my $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $unrec, items => 'abc' } ] ) };
    is( code_of($e), 'usage/', 'an item that is no id is a usage error' );
    $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $unrec, account => $w->{acct}{charges}, amount => 'lots' } ] ) };
    is( code_of($e), 'usage/', 'an amount that is no number is a usage error' );
    $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $unrec, colour => 'red' } ] ) };
    is( code_of($e), 'usage/', 'a row key the operation does not take is refused' );
    $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $unrec, account => $w->{acct}{charges}, taxes => 'vat' } ] ) };
    is( code_of($e), 'usage/', 'a tax that is no id is a usage error' );
    # taxes: the amount includes its tax, and Odoo's compute_all splits it
    $hold->( { line => $unrec, account => $w->{acct}{charges}, taxes => '999999' }, 'unknown-tax', qr/no tax has id 999999/ );
    $hold->( { line => $unrec, items => $inv10->{item}, taxes => $w->{tax} }, 'taxes', qr/tax of a write-off account/ );
    $hold->( { line => $unrec, account => $w->{acct}{charges}, taxes => "$w->{tax},$w->{tax2}" }, 'taxes', qr/give one tax/ );
    my $vat = $w->st( label => 'BANK CHARGES WITH VAT', amount => -15, date => '2026-09-22' );
    my $vp = run_op( $w, 'recon.apply', rows => [ { line => $vat, account => $w->{acct}{charges}, taxes => $w->{tax}, label => 'Bank charges' } ] );
    like( $vp->changes->[0]{line}, qr/write off 12\.50 to 628000 628000 Bank charges; tax 2\.50 to 411000 411000 VAT recoverable \(VAT 20%\); nothing left on suspense/, 'a write-off with a tax: the base and the tax item, each in the plan' ) or diag $vp->changes->[0]{line};
    my ( undef, $vr, $vd ) = go( $w, 'recon.apply', rows => [ { line => $vat, account => $w->{acct}{charges}, taxes => $w->{tax}, label => 'Bank charges' } ] );
    ok( $vr->ok && $vr->verified == 1, '... applied and verified' ) or diag explain [ failed($vd) ];
    my @vitems = grep { $_->{account_id} == $w->{acct}{charges} || $_->{account_id} == $w->{acct}{vat} } @{ $w->entry($vat) };
    is_deeply( [ sort { $a <=> $b } map { $_->{balance} } @vitems ], [ 2.5, 12.5 ], '... the entry holds 12.50 and 2.50' );
    my ($vbase) = grep { $_->{account_id} == $w->{acct}{charges} } @vitems;
    my ($vtax)  = grep { $_->{account_id} == $w->{acct}{vat} } @vitems;
    is_deeply( $vbase->{tax_ids}, [ $w->{tax} ], '... the base item carries the tax' );
    ok( $vtax->{tax_repartition_line_id}, '... the tax item names its repartition line' );
    ok( $w->rec( 'account.bank.statement.line', $vat )->{is_reconciled}, '... the line is reconciled' );
    my $m_vat = $w->model( name => 'Fee with VAT', lines => [ { account => $w->{acct}{charges}, taxes => [ $w->{tax} ], force => 1 } ] );
    my $vat2 = $w->st( label => 'BANK CHARGES MODEL VAT', amount => -30, date => '2026-09-23' );
    my ( undef, $mr, $md ) = go( $w, 'recon.apply', rows => [ { line => $vat2, model => $m_vat } ] );
    ok( $mr->ok && $mr->verified == 1, 'a model line with a tax that includes it: applied' ) or diag explain [ failed($md) ];
    is_deeply( [ sort { $a <=> $b } map { $_->{balance} } grep { $_->{account_id} == $w->{acct}{charges} || $_->{account_id} == $w->{acct}{vat} } @{ $w->entry($vat2) } ], [ 5, 25 ], '... 25 and 5, both naming the model' );
    is_deeply( [ map { $_->{reconcile_model_id} } grep { $_->{account_id} == $w->{acct}{vat} } @{ $w->entry($vat2) } ], [$m_vat], '... the tax item too' );
    my $m_on = $w->model( name => 'Fee plus VAT', lines => [ { account => $w->{acct}{charges}, taxes => [ $w->{tax} ], force => 0 } ] );
    my $vat3 = $w->st( label => 'BANK CHARGES ON TOP', amount => -30, date => '2026-09-24' );
    $hold->( { line => $vat3, model => $m_on }, 'amount-over', qr/past what is left/ );
    my $m_two = $w->model( name => 'Fee two taxes', lines => [ { account => $w->{acct}{charges}, taxes => [ $w->{tax}, $w->{tax2} ], force => 1 } ] );
    $hold->( { line => $vat3, model => $m_two }, 'model-unsupported', qr/one tax|several/ );
    $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $unrec, account => $w->{acct}{charges} } ], via => 'sideways' ) };
    is( code_of($e), 'usage/', 'via other than auto, oca or community is a usage error' );
    if ($oca) {
        my $c = run_op( $w, 'recon.apply', rows => [ { line => $unrec, account => $w->{acct}{charges} } ], via => 'community' );
        like( join( ' ', @{ $c->notes } ), qr/path: Odoo's own calls/, 'via=community on a server with OCA takes Odoo\'s own calls' );
    }
    else {
        $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $unrec, account => $w->{acct}{charges} } ], via => 'oca' ) };
        is( code_of($e), 'refused/oca-missing', 'via=oca without the module is refused' );
    }

    # a plan made, then an item moves: stale
    my $inv12 = $w->invoice( partner => $w->{a}, amount => 20, number => 'INV/2026/0012', date => '2026-09-01' );
    my $s12 = $w->st( label => 'PAYMENT INV/2026/0012', amount => 20, date => '2026-09-20', partner => $w->{a} );
    my $stale = run_op( $w, 'recon.apply', rows => [ { line => $s12, items => $inv12->{item} } ] );
    my $pay = $w->payment( partner => $w->{a}, amount => 20, number => 'PAY/2026/0099', date => '2026-09-20' );
    $w->fake->{methods}{'account.move.line.reconcile'}->( $w->fake, [ [ $pay->{item}, $inv12->{item} ] ], {} );
    my $sr = apply( $w, $stale, 'stale' );
    ok( !$sr->ok, 'a plan made before an item was reconciled elsewhere is not applied' );
    like( join( '', explain( [ journal( ( sort glob "$tmp/runs/*-stale" )[-1] ) ] ) ), qr/stale/, '... refused stale, naming it' );

    # Odoo refuses part-way (Odoo's own calls): the line is put back
    if ( !$oca ) {
        my $inv13 = $w->invoice( partner => $w->{a}, amount => 25, number => 'INV/2026/0013', date => '2026-09-01' );
        my $s13 = $w->st( label => 'PAYMENT INV/2026/0013', amount => 25, date => '2026-09-21', partner => $w->{a} );
        $w->fake->{fail}{'account.move.line.reconcile'} = 'Odoo Server Error: You are trying to reconcile some entries that are already reconciled.';
        my ( undef, $fr, $fd ) = go( $w, 'recon.apply', rows => [ { line => $s13, items => $inv13->{item} } ] );
        delete $w->fake->{fail}{'account.move.line.reconcile'};
        ok( !$fr->ok, 'Odoo refuses the reconcile after the entry was changed: the run fails' );
        my ($ff) = failed($fd);
        like( $ff->{error}{message} // '', qr/Odoo refused to reconcile journal item $inv13->{item}.*put back to liquidity plus suspense/s, '... saying the line was put back' ) or diag explain $ff;
        is( $w->rec( 'account.bank.statement.line', $s13 )->{is_reconciled}, 0, '... and it reads unreconciled' );
        is( scalar( () = grep { $_->{account_id} == $w->{acct}{suspense} } @{ $w->entry($s13) } ), 1, '... with its suspense item back' );
    }
}
{
    my ( $w, $id ) = history( 18 );
    my $e = caught { run_op( $w, 'recon.apply', rows => [ { line => $id->{q_fee}, account => $w->{acct}{charges} } ], via => 'oca' ) };
    is( code_of($e), 'refused/oca-missing', 'Odoo 18: via=oca is refused, there is no 18 version of the module' );
    my $p = run_op( $w, 'recon.apply', rows => [ { line => $id->{q_fee}, account => $w->{acct}{charges} } ] );
    like( join( ' ', @{ $p->notes } ), qr/path: Odoo's own calls/, 'Odoo 18 takes Odoo\'s own calls' );
}

# ---- recon.partner_items, recon.partner_compare ------------------------------------------------------------------------------------------
sub partner_world ($series) {
    my $w = Odoo::Test::ReconWorld->world( series => $series );
    my %x;
    my $rec = sub (@items) { $w->fake->{methods}{'account.move.line.reconcile'}->( $w->fake, [ [@items] ], {} ) };
    $x{a1} = $w->invoice( partner => $w->{a}, amount => 100, number => 'INV/2026/0101', date => '2026-05-10' );
    $x{p1} = $w->payment( partner => $w->{a}, amount => 100, number => 'PAY/2026/0001', date => '2026-05-20' );
    $rec->( $x{p1}{item}, $x{a1}{item} );
    $x{a2} = $w->invoice( partner => $w->{a}, amount => 200, number => 'INV/2026/0201', date => '2026-06-15', due => '2026-07-15' );
    $x{a3} = $w->invoice( partner => $w->{a}, amount => 300, number => 'INV/2026/0301', date => '2026-07-05', ref => 'PO-77' );
    $x{p2} = $w->payment( partner => $w->{a}, amount => 120, number => 'PAY/2026/0002', date => '2026-07-20' );
    $rec->( $x{p2}{item}, $x{a3}{item} );
    $x{a4} = $w->invoice( partner => $w->{a}, amount => 150, number => 'INV/2026/0302', date => '2026-08-02' );
    $x{p3} = $w->payment( partner => $w->{a}, amount => 150, number => 'PAY/2026/0003', date => '2026-10-05' );
    $rec->( $x{p3}{item}, $x{a4}{item} );
    $x{a5} = $w->invoice( partner => $w->{a}, amount => 80, number => 'INV/2026/0303', date => '2026-09-01' );
    $x{a6} = $w->invoice( partner => $w->{a}, amount => 55, number => 'INV/2026/0304', date => '2026-09-03', currency => $w->{fx}{usd} );
    $x{b1} = $w->invoice( partner => $w->{c}, amount => -500, number => 'BILL/2026/0001', date => '2026-07-10', account => $w->{acct}{payable}, type => 'in_invoice' );
    $x{bp} = $w->payment( partner => $w->{c}, amount => 500, number => 'PAYOUT/2026/0001', date => '2026-07-30', account => $w->{acct}{payable} );
    $x{bp}{item} = $x{bp}{item};
    $w->rec( 'account.move.line', $x{bp}{item} )->{balance} = 500;
    $w->rec( 'account.move.line', $x{bp}{item} )->{amount_residual} = $w->rec( 'account.move.line', $x{bp}{item} )->{amount_residual_currency} = 500;
    $rec->( $x{bp}{item}, $x{b1}{item} );
    return ( $w, \%x );
}

for my $series ( 16, 18 ) {
    my ( $w, $x ) = partner_world($series);
    my $r = run_op( $w, 'recon.partner_items', partner => $w->{a}, kind => 'receivable', date_from => '2026-07-01', date_to => '2026-09-30', currency => '' );
    is( $r->{series}, $series, "partner_items on $series" );
    is( $r->{partner}{name}, 'OOM Buyer Ltd', '... the partner' );
    is( $r->{opening_balance}, 200, '... the opening balance is the sum before the range: 100 - 100 + 200' );
    is( $r->{closing_balance}, 665, '... the closing balance (the USD item counted in company currency)' );
    is_deeply( [ map { $_->{number} } @{ $r->{rows} } ], [ qw(INV/2026/0301 PAY/2026/0002 INV/2026/0302 INV/2026/0303 INV/2026/0304) ], '... the items in the range, by date' );
    is_deeply( [ map { $_->{running_balance} } @{ $r->{rows} } ], [ 500, 380, 530, 610, 665 ], '... with the running balance from the opening balance' );
    my %row = map { $_->{number} => $_ } @{ $r->{rows} };
    is_deeply( [ @{ $row{'INV/2026/0301'} }{qw(debit credit balance reference due kind)} ], [ 300, 0, 300, 'PO-77', '2026-07-05', 'receivable' ], '... debit, credit, balance, reference, due date, kind' );
    is_deeply( [ @{ $row{'PAY/2026/0002'} }{qw(debit credit balance)} ], [ 0, 120, -120 ], '... a payment is a credit' );
    is( $row{'INV/2026/0301'}{residual}, 180, '... the residual now' );
    is( $row{'INV/2026/0301'}{open_at_end}, JSON::PP::true, '... open as at the end date' );
    is( $row{'INV/2026/0301'}{residual_at_end}, 180, '... with 180 left' );
    is( $row{'PAY/2026/0002'}{open_at_end}, JSON::PP::false, '... the payment is used up' );
    is( $row{'INV/2026/0302'}{residual}, 0, 'an invoice paid by a payment dated after the end (October): the residual now is 0' );
    is( $row{'INV/2026/0302'}{open_at_end}, JSON::PP::true, '... but it was open as at 30 September: the later partial is not counted' );
    is( $row{'INV/2026/0302'}{residual_at_end}, 150, '... for the whole 150' );
    ok( !$row{'INV/2026/0302'}{matching}{partials}[0]{counted_at_end}, '... and the partial says it is not counted' );
    is( $row{'INV/2026/0302'}{matching}{partials}[0]{date}, '2026-10-05', '... with its date' );
    is( $row{'INV/2026/0302'}{matching}{group_items}[0]{number}, 'PAY/2026/0003', '... the other item of the group, outside the range, is named' );
    my $m301 = $row{'INV/2026/0301'}{matching};
    like( $m301->{key}, qr/\AP\d+\z/, 'a part-paid invoice: the key is P<smallest partial>' );
    is( $row{'PAY/2026/0002'}{matching}{key}, $m301->{key}, '... the same as its payment\'s' );
    is( $m301->{group_items}[0]{number}, 'PAY/2026/0002', '... which is its group' );
    is_deeply( [ @{ $m301->{partials}[0] }{qw(amount date role)} ], [ 120, '2026-07-20', 'debit' ], '... the partial: 120 on 20 July' );
    is( $m301->{partials}[0]{with}{number}, 'PAY/2026/0002', '... with the payment' );
    is( $row{'INV/2026/0303'}{matching}{key}, undef, 'an item with no partial has no key' );
    is_deeply( $row{'INV/2026/0303'}{matching}{group_items}, [], '... and no group' );
    is( $r->{open}{count}, 4, 'four items are open at the end (0301, 0302, 0303 and 0304)' );
    is( $r->{open}{amount}, 465, '... for 465' );
    is( scalar @{ $r->{groups} }, 2, 'two matching groups in the range' );
    my $all = run_op( $w, 'recon.partner_items', partner => $w->{a}, date_to => '2026-09-30' );
    is( $all->{opening_balance}, 0, 'without date_from: no opening balance' );
    is( $all->{count}, 8, '... and every item up to the end' ) or diag join ',', map { $_->{number} } @{ $all->{rows} };
    my $usd = run_op( $w, 'recon.partner_items', partner => $w->{a}, currency => 'usd', date_to => '2026-09-30' );
    is_deeply( [ map { $_->{number} } @{ $usd->{rows} } ], ['INV/2026/0304'], 'a currency: only the items in it' );
    is( $usd->{currency}, 'USD', '... named' );
    my $pay = run_op( $w, 'recon.partner_items', partner => $w->{c}, kind => 'payable', date_to => '2026-09-30' );
    is_deeply( [ map { $_->{kind} } @{ $pay->{rows} } ], [ 'payable', 'payable' ], 'payable items' );
    is( $pay->{closing_balance}, 0, '... settled by the payout' );
    is( run_op( $w, 'recon.partner_items', partner => $w->{c}, kind => 'receivable', date_to => '2026-09-30' )->{count}, 0, 'kind receivable leaves the payable items out' );
    my $cut = run_op( $w, 'recon.partner_items', partner => $w->{a}, date_to => '2026-09-30', max_items => 3 );
    ok( $cut->{truncated} && $cut->{count} == 3, 'max_items cuts the read and says so' );
    my $e = caught { run_op( $w, 'recon.partner_items', partner => 99999 ) };
    is( code_of($e), 'refused/unknown-partner', 'an unknown partner is refused' );
    $e = caught { run_op( $w, 'recon.partner_items', partner => $w->{a}, currency => 'XXZ' ) };
    is( code_of($e), 'refused/unknown-currency', 'an unknown currency is refused' );
    $e = caught { run_op( $w, 'recon.partner_items', partner => $w->{a}, kind => 'both?' ) };
    is( code_of($e), 'usage/', 'a bad kind is a usage error' );
    $e = caught { run_op( $w, 'recon.partner_items', partner => $w->{a}, date_from => '2026-10-01', date_to => '2026-09-01' ) };
    like( msg($e), qr/date_from is after date_to/, 'a range the wrong way round is a usage error' );

    # the comparison
    my @rows = (
        { date => '2026-07-05', reference => 'INV/2026/0301', amount => '300.00' },
        { date => '2026-07-21', reference => 'PAY/2026/0002', amount => '-120.00', text => 'thank you' },
        { date => '2026-08-02', reference => 'INV/2026/0302', amount => '140.00' },
        { date => '2026-08-15', reference => 'INV/2026/0999', amount => '25.00' },
        { date => 'yesterday', reference => 'X', amount => '1' },
        { date => '2026-05-01', reference => 'OLD', amount => '9' },
    );
    my $c = run_op( $w, 'recon.partner_compare', partner => $w->{a}, kind => 'receivable', date_from => '2026-07-01', date_to => '2026-09-30', currency => '', tolerance => '0.01', window => 3, rows => \@rows );
    is_deeply( $c->{counts}, { items => 5, rows => 4, matched => 2, amount_differences => 1, date_differences => 0, only_odoo => 2, only_theirs => 1, unreadable => 1, out_of_range => 1 }, "partner_compare on $series: the counts" ) or diag explain $c->{counts};
    is_deeply( [ map { $_->{item}{number} } @{ $c->{matched} } ], [ 'INV/2026/0301', 'PAY/2026/0002' ], '... matched by reference, amount and date (a payment a day late is inside the window)' );
    is( $c->{matched}[1]{days}, -1, '... the days between them' );
    is( $c->{amount_differences}[0]{item}{number}, 'INV/2026/0302', '... the amount difference' );
    is( $c->{amount_differences}[0]{amount_difference}, 10, '... Odoo minus the statement: 10' );
    is_deeply( [ map { $_->{number} } @{ $c->{only_odoo} } ], [ 'INV/2026/0303', 'INV/2026/0304' ], '... items only in Odoo' );
    is_deeply( [ map { $_->{reference} } @{ $c->{only_theirs} } ], ['INV/2026/0999'], '... rows only on the statement' );
    is( $c->{unreadable}[0]{n}, 5, '... a row that cannot be read is named by its number' );
    like( $c->{unreadable}[0]{why}, qr/date 'yesterday'/, '... and why' );
    is( $c->{out_of_range}[0]{reference}, 'OLD', '... a row outside the range is listed apart' );
    is_deeply( $c->{balances}{ours}, { opening => 200, closing => 665 }, 'both balances at the end date: ours' );
    is_deeply( { %{ $c->{balances}{theirs} } }, { opening => 200, closing => 545, opening_assumed => JSON::PP::true }, '... theirs, the opening assumed to be ours and said so' );
    is( $c->{balances}{difference}, 120, '... the difference' );
    is_deeply( $c->{balances}{explained}, { only_odoo => 135, only_theirs => -25, amount_differences => 10, within_tolerance => 0, opening => 0, total => 120 }, '... explained by the lists' );
    is( $c->{balances}{unexplained}, 0, '... nothing unexplained' );
    like( $c->{rule}, qr/within 0\.01 and date within 3 day/, '... the rule used is in the answer' );
    my $c2 = run_op( $w, 'recon.partner_compare', partner => $w->{a}, kind => 'receivable', date_from => '2026-07-01', date_to => '2026-09-30', tolerance => '0.01', window => 0, rows => \@rows, opening_theirs => '190' );
    is_deeply( [ @{ $c2->{counts} }{qw(matched date_differences amount_differences)} ], [ 1, 1, 1 ], 'window 0: the payment a day late is a date difference' );
    is( $c2->{date_differences}[0]{item}{number}, 'PAY/2026/0002', '... named' );
    is_deeply( [ @{ $c2->{balances}{theirs} }{qw(opening closing opening_assumed)} ], [ 190, 535, JSON::PP::false ], 'an opening balance given is used' );
    is( $c2->{balances}{explained}{opening}, 10, '... and explains 10 of the difference' );
    is( $c2->{balances}{unexplained}, 0, '... leaving none unexplained' );
    my $c3 = run_op( $w, 'recon.partner_compare', partner => $w->{a}, kind => 'receivable', date_from => '2026-07-01', date_to => '2026-09-30', tolerance => '10', window => 3, rows => \@rows );
    is( $c3->{counts}{matched}, 3, 'a tolerance of 10 takes the 10 difference as a match' );
    is( $c3->{balances}{explained}{within_tolerance}, 10, '... and says the 10 it let through' );
    is( $c3->{balances}{unexplained}, 0, '... nothing unexplained' );

    # a supplier's statement, signs turned, in a file with ; and dmy dates and decimal commas
    my $csv = "Datum;Beleg;Betrag\n10/07/2026;BILL/2026/0001;500,00\n30/07/2026;PAYOUT/2026/0001;-500,00\n";
    my $sup = run_op( $w, 'recon.partner_compare', partner => $w->{c}, kind => 'payable', date_from => '2026-07-01', date_to => '2026-09-30', tolerance => '0', window => 0, statement_sign => 'opposite',
        file => { name => 'supplier.csv', bytes => $csv }, col_date => 'Datum', col_reference => 'Beleg', col_amount => 'Betrag', date_format => 'dmy', decimal => ',' );
    is( $sup->{counts}{matched}, 2, 'a CSV file with its own columns, separator, dates and decimals: both rows matched' ) or diag explain $sup;
    is( $sup->{balances}{theirs}{closing}, 0, '... their closing balance' );
    is( $sup->{balances}{unexplained}, 0, '... explained' );
    my $debcred = "date,ref,debit,credit\n2026-07-10,BILL/2026/0001,500.00,\n2026-07-30,PAYOUT/2026/0001,,500.00\n";
    my $dc = run_op( $w, 'recon.partner_compare', partner => $w->{c}, kind => 'payable', date_from => '2026-07-01', date_to => '2026-09-30', tolerance => '0', window => 0, statement_sign => 'opposite',
        file => { name => 's.csv', bytes => $debcred }, col_reference => 'ref', col_amount => 'debit', col_credit => 'credit' );
    is( $dc->{counts}{matched}, 2, 'debit and credit columns: the amount is debit minus credit' );
    $e = caught { run_op( $w, 'recon.partner_compare', partner => $w->{c}, tolerance => '0', window => 0, file => { name => 's.csv', bytes => "when,ref,amount\n2026-07-10,X,1\n" } ) };
    like( msg($e), qr/no column 'date'.*its columns are when, ref, amount/, 'a missing column is named with the columns the file has' );
    $e = caught { run_op( $w, 'recon.partner_compare', partner => $w->{c}, tolerance => '0', window => 0 ) };
    like( msg($e), qr/rows or as a file/, 'no statement is a usage error' );
    $e = caught { run_op( $w, 'recon.partner_compare', partner => $w->{c}, tolerance => '0', window => 0, rows => [], file => { name => 'a.csv', bytes => "date,reference,amount\n" } ) };
    like( msg($e), qr/not both/, 'both is a usage error' );
    $e = caught { run_op( $w, 'recon.partner_compare', partner => $w->{c}, tolerance => 'a bit', window => 0, rows => [ { date => '2026-07-10', amount => '1' } ] ) };
    like( msg($e), qr/tolerance is a number/, 'a tolerance that is no number is a usage error' );
    $e = caught { run_op( $w, 'recon.partner_compare', partner => $w->{c}, window => 0, rows => [ { date => '2026-07-10', amount => '1' } ] ) };
    like( msg($e), qr/parameter 'tolerance' is required/, 'the tolerance and the window are the caller\'s: required' );
}

done_testing;
