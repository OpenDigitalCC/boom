use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use JSON::PP ();
use lib 't/lib', 'packs/recon/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

# The recon pack live (docs/specs/recon-1.md) on a disposable Odoo 16 or 18 with accounting. Under a fresh stamp it builds a bank journal,
# 60 statement lines over three months with repeated labels (a card processor's payouts, bank charges, a standing order for rent, an
# insurance direct debit, customer payments quoting invoice numbers, and two anonymous payments), the invoices, and a counterparty; then:
#
#   1. July and August are reconciled as an accountant would with recon.apply (the OCA path on a 16 that has account_reconcile_oca, Odoo's own calls
#      otherwise), and the queue is empty of them;
#   2. recon.trace of one line of each kind (matched, part paid, written off, made by a model), the matching key and Odoo's own text for it;
#   3. recon.evidence of the two months: the groups, the signatures and shares, the exception, the draft model;
#   4. recon.model_test of the drafts, recon.model_save of four, recon.model_test by id, recon.model_auto on two (the plan carries the counts);
#   5. September's 20 lines are imported with core.import: with account_reconcile_oca on 16 the auto models are applied at creation; on 18
#      nothing applies them, the models are stored and recon.apply applies them; recon.model_test lists the queue lines each model selects and
#      what it proposes; one apply is reverted;
#   6. the counterparty: recon.partner_items and recon.partner_compare with a supplied statement that lacks one item and differs on another;
#   7. everything the stamp made is removed (accounts, journal, lines, entries, partners, models) and what is left is reported.
#
# FACT lines are what the run saw. Gated: an ops config with allow_writes = 1 (ODOO_OOM_OPS_CONF) and ODOO_OOM_LIVE_RECON=1. Run it by
# ./scripts/live-proof.sh 16 packs/recon/t/20-recon-live.t

my $conf = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf;
plan skip_all => 'set ODOO_OOM_LIVE_RECON=1 to run the live recon proof' if ( $ENV{ODOO_OOM_LIVE_RECON} // '' ) ne '1';

use Odoo::Test::ReconLive;
my $fx = Odoo::Test::ReconLive->new( conf => $conf );
plan skip_all => 'the config does not set allow_writes = 1' if !$fx->cfg->allow_writes;
my $series = $fx->series;
plan skip_all => "recon is met on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
my $have_oca = @{ $fx->odoo->model('ir.module.module')->search( [ [ 'name', '=', 'account_reconcile_oca' ], [ 'state', '=', 'installed' ] ] ) } ? 1 : 0;
my $T = JSON::PP::true;
my $F = JSON::PP::false;
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub custom ($res) { return grep { ( $_->{action} // '' ) eq 'custom' } $fx->journal($res) }
my $JSON = JSON::PP->new->canonical;
my $left;
END { $left = $fx->cleanup if $fx && !$left }

ok( $fx->odoo->uid, "signed in on Odoo $series (account_reconcile_oca " . ( $have_oca ? 'installed' : 'not installed' ) . ')' );
fact( 'stamp', $fx->stamp );
$fx->build;
my @all = map { @{ $fx->{lines}{$_} } } 7, 8, 9;
my $made = grep { $_->{id} } @all;
is( $made, 40, 'July and August: 40 statement lines made under the stamp (September\'s 20 are for the import)' );
my $un = $fx->unreconciled;
my $auto = 40 - keys %$un;
fact( 'lines reconciled at creation', $auto . ( $auto ? ' (by the instance\'s own stock model "Invoices/Bills Perfect Match", auto_reconcile on, applied by account_reconcile_oca when the line is created)' : '' ) );

# === 1. reconcile July and August as an accountant would =========================================================================
my $q0 = $fx->run_op( 'recon.queue', journal => $fx->{journal}, limit => 100 );
is( $q0->{count}, scalar keys %$un, 'recon.queue: the unreconciled lines of the journal' );
is( $q0->{journals}[0]{count}, $q0->{count}, '... a count per journal' );
is( $q0->{series}, $series, '... the series' );
my @rows = grep { $un->{ $_->{line} } } map { @{ $fx->accountant_rows( $_, exception => ( $_ == 8 ) ) } } 7, 8;
my ( $plan, $res ) = $fx->go( 'recon.apply', rows => \@rows );
my $path = $have_oca && $series == 16 ? 'oca' : 'community';
like( join( ' ', @{ $plan->notes } ), $path eq 'oca' ? qr/path: OCA account_reconcile_oca/ : qr/path: Odoo's own calls/, "recon.apply: the plan names the path ($path)" );
is_deeply( $plan->buckets, { reconcile => scalar @rows }, '... one reconcile per row' ) or diag explain $plan->buckets;
ok( $res->ok && $res->verified == @rows, '... ' . scalar(@rows) . ' lines reconciled, each verified' ) or diag explain [ $fx->failed($res) ];
is( scalar keys %{ $fx->unreconciled }, 0, '... nothing of July and August is left unreconciled' );
my ($c1) = custom($res);
fact( 'recon.apply read-back of the first line', $JSON->encode( { outcome => $c1->{returned}{outcome}, partials => scalar @{ $c1->{returned}{partials} }, counterparts => scalar @{ $c1->{returned}{counterparts} } } ) );

# === 2. trace ====================================================================================================================
my %by = map { $_->{label} => $_ } @{ $fx->{lines}{7} };
my ($pay_line) = grep { $_->{kind} eq 'payment' && $_->{label} =~ /^PAYMENT INV/ } @{ $fx->{lines}{7} };
my ($anon_line) = grep { $_->{label} =~ /^FASTER/ } @{ $fx->{lines}{7} };
my ($chg_line) = grep { $_->{kind} eq 'charges' } @{ $fx->{lines}{7} };
my ($card_line) = grep { $_->{kind} eq 'card' } @{ $fx->{lines}{7} };
my $tr = $fx->run_op( 'recon.trace', lines => [ map { $_->{id} } $pay_line, $anon_line, $chg_line, $card_line ] );
is( $tr->{count}, 4, 'recon.trace: four lines' );
my %t = map { $_->{line} => $_ } @{ $tr->{rows} };
my $tp = $t{ $pay_line->{id} };
is( $tp->{counterparts}[0]{kind}, 'matched', '... a payment: its counterpart is matched' );
is( $tp->{counterparts}[0]{partials}[0]{document}{number}, $pay_line->{invoice}{number}, '... to the invoice whose number its label quotes' );
is( $tp->{counterparts}[0]{partials}[0]{document}{type}, 'invoice', '... of type invoice' );
like( $tp->{counterparts}[0]{matching}{key}, qr/\A[FP]\d+\z/, '... one matching key' );
fact( 'matching_number raw and key', "raw '" . ( $tp->{counterparts}[0]{matching}{raw} // '' ) . "' key '" . $tp->{counterparts}[0]{matching}{key} . "' full_reconcile " . $JSON->encode( $tp->{counterparts}[0]{matching}{full_reconcile} ) );
if ( $series == 16 ) { like( $tp->{counterparts}[0]{matching}{raw}, qr/\AA\d+\z|\AP\z/, '... 16: the raw text is the full reconcile\'s name' ) }
else                 { like( $tp->{counterparts}[0]{matching}{raw}, qr/\A\d+\z|\AP\d+\z/, '... 18: the raw text is an id' ) }
my $tc = $t{ $chg_line->{id} };
is( $tc->{counterparts}[0]{kind}, 'writeoff', 'a bank charge: written off' );
is( $tc->{counterparts}[0]{account}{id}, $fx->{acct}{2}, '... to the bank charges account' );
is_deeply( $tc->{counterparts}[0]{partials}, [], '... with no partial' );
is( $tc->{signature}, 'writeoff@' . $tc->{counterparts}[0]{account}{code}, '... the signature' );

# === 3. evidence =================================================================================================================
my $ev = $fx->run_op( 'recon.evidence', journal => $fx->{journal}, date_from => '2026-07-01', date_to => '2026-08-31' );
is( $ev->{lines}, 40, 'recon.evidence: the 40 reconciled lines of July and August' );
my %g = map { $_->{key} => $_ } @{ $ev->{groups} };
fact( 'evidence groups', join( '; ', map { "$_->{key} n=$_->{count} dominant=$_->{dominant}" } @{ $ev->{groups} } ) );
is_deeply( [ sort keys %g ], [ 'in | faster payment', 'in | payment inv', 'in | stripe payout', 'out | bank charges', 'out | direct debit', 'out | standing order' ], '... six groups: the payments, the payouts, the charges, the rent, the insurance' );
is( $g{'in | stripe payout'}{count}, 8, '... eight card payouts' );
is( $g{'in | payment inv'}{count}, 16, '... sixteen payments that quote an invoice' );
is( $g{'in | payment inv'}{dominant}, 'match@121000', '... all matched to receivable items' );
my $bc = $g{'out | bank charges'};
is( $bc->{count}, 8, '... eight bank charges' );
is( scalar @{ $bc->{signatures} }, 2, '... in two signatures' );
is( $bc->{signatures}[0]{share}, 0.875, '... 87.5% to the bank charges account' );
is( $bc->{exceptions}{count}, 1, '... one exception, the interest line sent to sundry expenses' );
is( $bc->{signatures}[0]{elements}[0]{account}{id}, $fx->{acct}{2}, '... the dominant account is the bank charges account' );
my $d = $bc->{draft};
is( $d->{match_label_param}, '[^a-z0-9]*bank[^a-z0-9]+charges', '... the draft\'s label pattern' );
is( $d->{match_nature}, 'amount_paid', '... paid' );
is( $d->{line_ids}[0]{account_id}, $fx->{acct}{2}, '... one write-off line to the bank charges account' );
fact( 'bank charges draft', $JSON->encode($d) );
my $ev_tok = $fx->run_op( 'recon.evidence', journal => $fx->{journal}, by => 'label', label_mode => 'tokens' );
ok( scalar @{ $ev_tok->{groups} }, 'the same history grouped by token sets' );
my $ev_band = $fx->run_op( 'recon.evidence', journal => $fx->{journal}, by => 'sign,label,amount', amount_band => 100 );
ok( ( grep { $_->{draft} && $_->{draft}{match_amount} && $_->{draft}{match_amount} eq 'between' } @{ $ev_band->{groups} } ), 'grouped with an amount band: the draft states the band' );

# === 4. model_test, model_save, model_test by id, model_auto =====================================================================
my %m;
for my $k ( 'out | bank charges', 'in | stripe payout', 'out | standing order', 'out | direct debit' ) {
    my $g = $g{$k};
    my %draft = %{ $g->{draft} };
    $draft{name} = "$draft{name} " . $fx->stamp;
    my $t = $fx->run_op( 'recon.model_test', draft => \%draft, lines => $g->{line_ids}, queue => 0 );
    fact( "model_test draft '$k'", $JSON->encode( $t->{counts} ) );
    my $want_dis = $k eq 'out | bank charges' ? 1 : 0;
    is_deeply( [ @{ $t->{counts} }{qw(selected agreeing disagreeing missed selected_outside)} ], [ $g->{count}, $g->{count} - $want_dis, $want_dis, 0, 0 ], "recon.model_test '$k': selected, agreeing, disagreeing, missed" );
    my ( $sp, $sr ) = $fx->go( 'recon.model_save', draft => \%draft );
    ok( $sr->ok, "recon.model_save '$k' applied" ) or diag explain [ $fx->failed($sr) ];
    my ($cr) = grep { ( $_->{action} // '' ) eq 'create' } $fx->journal($sr);
    $m{$k} = $cr->{id};
    $fx->note( 'account.reconcile.model', $cr->{id} );
    my $rec = $fx->odoo->model('account.reconcile.model')->read_one( $cr->{id}, [ 'auto_reconcile', 'rule_type', 'line_ids' ] );
    is( $rec->{auto_reconcile} ? 1 : 0, 0, '... stored with auto_reconcile off' );
    my $t2 = $fx->run_op( 'recon.model_test', model => $cr->{id}, lines => $g->{line_ids}, queue => 0 );
    is_deeply( $t2->{counts}, $t->{counts}, '... and by id the counts are the same' );
}
my $again = $fx->run_op( 'recon.model_save', draft => { %{ $g{'out | bank charges'}{draft} }, name => $g{'out | bank charges'}{draft}{name} . ' ' . $fx->stamp } );
ok( ( grep { $_->{bucket} eq 'name-exists' } @{ $again->changes } ), 'the same name again is held name-exists' );
my ( $up, $ur ) = $fx->go( 'recon.model_save', id => $m{'out | bank charges'}, draft => { match_amount => 'lower', match_amount_max => 100 } );
ok( $ur->ok && $up->buckets->{update}, 'recon.model_save with an id updates the fields named' ) or diag explain $up->changes;
is( $fx->odoo->model('account.reconcile.model')->read_one( $m{'out | bank charges'}, ['match_amount'] )->{match_amount}, 'lower', '... read back' );
for my $k ( 'out | bank charges', 'in | stripe payout' ) {
    my $ap = $fx->run_op( 'recon.model_auto', model => $m{$k}, auto => 1, journal => $fx->{journal}, lines => $g{$k}{line_ids} );
    my $notes = join ' | ', @{ $ap->notes };
    like( $notes, qr/selected \d+, agreeing \d+, disagreeing \d+, missed 0/, "recon.model_auto '$k': the plan carries the model_test counts" );
    like( $notes, $have_oca && $series == 16 ? qr/OCA account_reconcile_oca/ : qr/neither Enterprise accounting nor OCA/, '... and what applies models here' );
    fact( "model_auto plan '$k'", $ap->changes->[0]{line} );
    my ( undef, $ar ) = $fx->go( 'recon.model_auto', model => $m{$k}, auto => 1, journal => $fx->{journal} );
    ok( $ar->ok, '... applied' );
    is( $fx->odoo->model('account.reconcile.model')->read_one( $m{$k}, ['auto_reconcile'] )->{auto_reconcile} ? 1 : 0, 1, '... auto_reconcile is on' );
}

# === 5. September: import the lines, what applies the auto models ==================================================================
my ( $ip, $ir ) = $fx->import_month(9);
ok( $ir->ok, 'core.import: September\'s 20 statement lines' ) or diag explain [ $fx->failed($ir) ];
is( scalar( grep { $_->{id} } @{ $fx->{lines}{9} } ), 20, '... all 20 found' );
my $q9 = $fx->run_op( 'recon.queue', journal => $fx->{journal}, limit => 100 );
my %left9 = map { $_->{line} => 1 } @{ $q9->{rows} };
my @auto9 = grep { !$left9{ $_->{id} } } @{ $fx->{lines}{9} };
# reads reconcile nothing: trace every line the queue holds, test the models against it, read the queue again
{
    my @qids = map { $_->{line} } @{ $q9->{rows} };
    if (@qids) {
        $fx->run_op( 'recon.trace', lines => [ @qids[ 0 .. ( $#qids < 199 ? $#qids : 199 ) ] ] );
        $fx->run_op( 'recon.queue', journal => $fx->{journal}, tokens => 1, text => 'a', limit => 100 );
        my $qb = $fx->run_op( 'recon.queue', journal => $fx->{journal}, limit => 100 );
        is( $qb->{count}, $q9->{count}, 'reads reconcile nothing: the queue of ' . $q9->{count} . ' lines is the same after recon.trace and recon.queue on every line' );
    }
    else { pass('the queue is empty after the import: nothing to read') }
}
fact( 'September lines reconciled at creation', scalar(@auto9) . ' of 20: ' . join( '; ', map { $_->{label} } @auto9 ) );
if ( $series == 16 && $have_oca ) {
    my %kinds = map { $_->{kind} => 1 } @auto9;
    ok( $kinds{card} && $kinds{charges}, 'Odoo 16 with account_reconcile_oca: the card payouts and the bank charges were reconciled when the lines were created' );
    is( scalar( grep { $_->{kind} eq 'card' } @auto9 ), 4, '... all four payouts' );
    is( scalar( grep { $_->{kind} eq 'charges' } @auto9 ), 4, '... and all four charges (the model\'s amount band is not an obstacle: they are under 100)' );
    ok( !grep( { $_->{kind} =~ /^(?:rent|insurance)$/ } @auto9 ), '... and the rent and the insurance, whose models are not auto, were left' );
    my $ev9 = $fx->run_op( 'recon.evidence', journal => $fx->{journal}, date_from => '2026-09-01', date_to => '2026-09-30' );
    my %g9 = map { $_->{key} => $_ } @{ $ev9->{groups} };
    is_deeply( [ map { $_->{id} } @{ $g9{'out | bank charges'}{models} } ], [ $m{'out | bank charges'} ], 'recon.evidence names the model on the written-off items it made' );
    is( $g9{'out | bank charges'}{models}[0]{lines}, 4, '... for four lines' );
    my $t9 = $fx->run_op( 'recon.model_test', model => $m{'out | bank charges'}, queue => 1 );
    is( $t9->{counts}{applied_with_model}, 4, 'recon.model_test: four lines already name the model' );
    is( $fx->run_op( 'recon.queue', journal => $fx->{journal}, limit => 100 )->{count}, $q9->{count}, '... and reading the queue lines through it reconciled none of them' );
    is( $t9->{applies}{applies}, 'oca', '... and says OCA applies models here' );
    fact( 'OCA version', $t9->{applies}{oca_version} );
}
else {
    is( scalar @auto9, 0, "Odoo $series: nothing applies a model on import; every September line waits in the queue" );
    my $t9 = $fx->run_op( 'recon.model_test', model => $m{'out | bank charges'}, queue => 1 );
    is( $t9->{applies}{applies}, 'neither', 'recon.model_test says no model is applied on this instance' );
    is( $t9->{queue}{selected}, 4, '... and lists the four September charges the stored model selects' );
    is( $t9->{queue}{proposals}[0]{proposal}[0]{account}, $fx->{acct}{2}, '... with the proposal, an item on the bank charges account' );
    is( $fx->run_op( 'recon.queue', journal => $fx->{journal}, limit => 100 )->{count}, $q9->{count}, '... and recon.model_test with a queue reconciled none of them' );
}

# the rest, by the models' proposals and by the items the caller names
my $still = $fx->run_op( 'recon.queue', journal => $fx->{journal}, limit => 100 );
my %todo = map { $_->{line} => $_ } @{ $still->{rows} };
my @apply;
for my $k ( 'out | bank charges', 'in | stripe payout', 'out | standing order', 'out | direct debit' ) {
    my $t = $fx->run_op( 'recon.model_test', model => $m{$k}, journal => $fx->{journal}, queue => 1 );
    push @apply, map { { line => $_->{line}, model => $m{$k} } } grep { $todo{ $_->{line} } && $_->{proposal} } @{ $t->{queue}{proposals} };
}
my $im = $fx->run_op( 'recon.model_test', draft => $g{'in | payment inv'}{draft}, journal => $fx->{journal}, queue => 1, candidates_for => 30 );
for my $p ( @{ $im->{queue}{proposals} } ) {
    next if !$todo{ $p->{line} };
    my ($c) = grep { grep { $_ eq 'reference in label' } @{ $_->{why} } } @{ $p->{candidates} // [] };
    push @apply, { line => $p->{line}, items => $c->{item} } if $c;
}
my %taken = map { $_->{line} => 1 } @apply;
for my $l ( grep { $_->{label} =~ /^FASTER/ && $todo{ $_->{id} } } @{ $fx->{lines}{9} } ) { push @apply, { line => $l->{id}, items => $l->{invoice}{item} } }
fact( 'rows for recon.apply in September', scalar(@apply) . ' (' . scalar( grep { $_->{model} } @apply ) . ' by a model, ' . scalar( grep { $_->{items} } @apply ) . ' by items)' );
my ( $ap, $ar ) = $fx->go( 'recon.apply', rows => \@apply );
ok( $ar->ok && $ar->verified == @apply, 'recon.apply: ' . scalar(@apply) . ' September lines reconciled, each verified' ) or diag explain [ $fx->failed($ar) ];
is( $fx->run_op( 'recon.queue', journal => $fx->{journal} )->{count}, 0, '... the queue is empty' );
my @cs = custom($ar);
my ($model_cs) = grep { ( $_->{vals}{writeoffs}[0]{model} // 0 ) } @cs;
my $mi = $fx->odoo->model('account.move.line')->read_one( $model_cs->{returned}{counterparts}[0], [ 'reconcile_model_id', 'account_id' ] );
is( ref $mi->{reconcile_model_id} eq 'ARRAY' ? $mi->{reconcile_model_id}[0] : 0, $model_cs->{vals}{writeoffs}[0]{model}, '... the write-off item made from a model names the model' );
my ( $rp, $rr ) = $fx->revert($ar);
ok( $rr->ok, 'the revert of recon.apply applied' ) or diag explain [ $fx->failed($rr) ];
is( $fx->run_op( 'recon.queue', journal => $fx->{journal} )->{count}, scalar @apply, '... every line it reconciled is back in the queue' );
like( $rp->changes->[0]{line}, $path eq 'oca' ? qr/unreconcile_bank_line/ : qr/action_undo_reconciliation/, '... by the path\'s own undo' );
my $e = caught { $fx->run_op( 'recon.apply', rows => [ { line => $apply[0]{line} } ] ) };
ok( !$e, 'a row naming nothing is a hold, not an error' );
my $hold = $fx->run_op( 'recon.apply', rows => [ { line => $apply[0]{line} } ] );
ok( ( grep { $_->{bucket} eq 'nothing-named' } @{ $hold->changes } ), '... nothing-named' );

# a write-off with a tax: the amount includes the tax, Odoo's compute_all splits it
{
    my $tax = $fx->odoo->model('account.tax')->search_read( [ [ 'type_tax_use', '=', 'purchase' ], [ 'amount_type', '=', 'percent' ], [ 'price_include', '=', $F ], [ 'amount', '=', 15 ] ], [ 'id', 'name' ], limit => 1 )->[0];
    SKIP: {
        skip 'no 15% purchase tax on this instance', 8 if !$tax;
        my $vat = $fx->note( 'account.bank.statement.line', $fx->odoo->model('account.bank.statement.line')->create( { journal_id => $fx->{journal}, date => '2026-09-25', payment_ref => 'MERCHANT SERVICE FEE', amount => -23 } ) );
        my @row = ( { line => $vat, account => $fx->{acct}{2}, taxes => $tax->{id}, label => 'Bank charges with VAT' } );
        my $p = $fx->run_op( 'recon.apply', rows => \@row );
        like( $p->changes->[0]{line}, qr/write off 20\.00 to \d+ Bank charges.*; tax 3\.00 to .*\(\Q$tax->{name}\E\); nothing left on suspense/, 'a write-off of 23 with a 15% purchase tax: the plan shows base 20.00 and tax 3.00' ) or diag $p->changes->[0]{line};
        my ( undef, $r, $d ) = $fx->go( 'recon.apply', rows => \@row );
        ok( $r->ok && $r->verified == 1, '... applied and verified' ) or diag explain [ $fx->failed($r) ];
        my $items = $fx->odoo->model('account.move.line')->search_read( [ [ 'move_id', '=', $fx->odoo->model('account.bank.statement.line')->read_one( $vat, ['move_id'] )->{move_id}[0] ] ], [qw(account_id balance tax_ids tax_line_id tax_repartition_line_id name)], order => 'id' );
        my ($base) = grep { $_->{account_id}[0] == $fx->{acct}{2} } @$items;
        my ($tx)   = grep { ref $_->{tax_line_id} eq 'ARRAY' } @$items;
        is( $base->{balance}, 20, '... the base item is 20' );
        is_deeply( $base->{tax_ids}, [ $tax->{id} ], '... and carries the tax' );
        is( $tx->{balance}, 3, '... the tax item is 3' );
        is( $tx->{tax_line_id}[0], $tax->{id}, '... and names the tax' );
        my $tt = $fx->run_op( 'recon.trace', lines => [$vat] );
        is_deeply( [ sort map { $_->{kind} } @{ $tt->{rows}[0]{counterparts} } ], [ 'tax', 'writeoff' ], 'recon.trace: a write-off item and a tax item' );
        like( $tt->{rows}[0]{signature}, qr/\Awriteoff\@\d+\+tax:$tax->{id}\z/, '... the signature carries the tax' );
        fact( 'write-off with a tax', $JSON->encode( [ map { { account => $_->{account_id}[1], balance => $_->{balance}, tax_ids => $_->{tax_ids}, tax_line => $_->{tax_line_id} } } @$items ] ) );
    }
}

# === 6. the counterparty ==========================================================================================================
my $cp = $fx->counterparty;
my $pi = $fx->run_op( 'recon.partner_items', partner => $cp->{partner}, kind => 'receivable', date_from => '2026-07-01', date_to => '2026-09-30' );
is( $pi->{opening_balance}, 0, 'recon.partner_items: the June invoice and its payment net to nothing before the range' );
is_deeply( [ map { $_->{number} } @{ $pi->{rows} } ], [ $cp->{inv2}{number}, $cp->{pay2}{number}, $cp->{inv3}{number}, $cp->{inv4}{number} ], '... the items in the range, by date' );
my %pr = map { $_->{number} => $_ } @{ $pi->{rows} };
is( $pr{ $cp->{inv2}{number} }{residual}, $cp->{inv2}{total} - 120, '... the part-paid invoice owes the rest' );
is( $pr{ $cp->{inv2}{number} }{matching}{group_items}[0]{number}, $cp->{pay2}{number}, '... and is matched with the payment' );
like( $pr{ $cp->{inv2}{number} }{matching}{key}, qr/\AP\d+\z/, '... in a partial group' );
fact( 'partner_items matching of a part-paid invoice', $JSON->encode( { key => $pr{ $cp->{inv2}{number} }{matching}{key}, raw => $pr{ $cp->{inv2}{number} }{matching}{raw}, partials => $pr{ $cp->{inv2}{number} }{matching}{partials} } ) );
is( $pr{ $cp->{inv3}{number} }{matching}{key}, undef, '... an open invoice has no group' );
is( $pi->{open}{count}, 3, '... three items open at the end' );
my $inv_open = $cp->{inv2}{total} - 120 + $cp->{inv3}{total} + $cp->{inv4}{total};
cmp_ok( abs( $pi->{open}{amount} - $inv_open ), '<', 0.005, '... for what they owe' );

my $stmt = sprintf "date,reference,amount\n%s,%s,%.2f\n%s,%s,%.2f\n%s,%s,%.2f\n2026-08-20,INV/9999,12.50\n", '2026-07-05', $cp->{inv2}{number}, $cp->{inv2}{total}, '2026-07-21', $cp->{pay2}{number}, -120,
    '2026-08-02', $cp->{inv3}{number}, $cp->{inv3}{total} - 10;
my $cmp = $fx->run_op( 'recon.partner_compare', partner => $cp->{partner}, kind => 'receivable', date_from => '2026-07-01', date_to => '2026-09-30', tolerance => '0.01', window => 3,
    file => { name => 'statement.csv', bytes => $stmt } );
is_deeply( $cmp->{counts}, { items => 4, rows => 4, matched => 2, amount_differences => 1, date_differences => 0, only_odoo => 1, only_theirs => 1, unreadable => 0, out_of_range => 0 }, 'recon.partner_compare of a CSV: two matched, one amount difference, one item missing on their statement, one row not in Odoo' ) or diag explain $cmp->{counts};
is( $cmp->{amount_differences}[0]{item}{number}, $cp->{inv3}{number}, '... the amount difference is the August invoice' );
is( $cmp->{amount_differences}[0]{amount_difference}, 10, '... by 10' );
is( $cmp->{only_odoo}[0]{number}, $cp->{inv4}{number}, '... the missing item is the September invoice' );
is( $cmp->{balances}{unexplained}, 0, '... the difference of the balances is explained by those lists' );
fact( 'balances', $JSON->encode( $cmp->{balances} ) );

# === 7. remove it all =============================================================================================================
$left = $fx->cleanup;
fact( 'left after cleanup', @$left ? join( '; ', @$left ) : 'nothing' );
ok( !@$left, 'everything the stamp made is removed' ) or diag explain $left;

done_testing;
