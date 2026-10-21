use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::ReconFixture;

# acct-40 G-3: account.reconcile, account.unreconcile and account.statement_undo on a fake Odoo 16 and 18 that keeps the
# rules of the source (t/lib/Odoo/Test/ReconFixture.pm): the plan and its holds (in Odoo's words), the apply and what it
# reads back (the partials made, the full reconcile, matching_number as each series has it), the revert, a plan made stale,
# and the refusal of a series that is not 16 or 18.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $n   = 0;
my $reg = Odoo::Ops::Registry->new;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub go ($fake, $op, %params) {
    my $plan = run_op( $fake, $op, %params );
    return ( $plan, apply( $fake, $plan, $op ) );
}
sub apply ($fake, $plan, $tag = 'plan') {
    my $dir = sprintf '%s/runs/%04d-%s', $tmp, ++$n, $tag;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return wantarray ? ( $res, $dir ) : $res;
}
sub revert_of ($fake, $dir) {
    my $plan = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    return ( $plan, scalar apply( $fake, $plan, 'revert' ) );
}
sub hold ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub journal ($dir) { my ( undef, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return @$ch }
sub custom ($dir) { ( grep { ( $_->{action} // '' ) eq 'custom' } journal($dir) )[0] }
sub failed ($dir) { return grep { ( $_->{outcome} // '' ) eq 'failed' } journal($dir) }

# --- the three are registered, declared and described ------------------------------------------------------------------
{
    my %known = map { $_ => 1 } $reg->names;
    my %want = ( 'account.reconcile' => 'reconcile', 'account.unreconcile' => 'unreconcile', 'account.statement_undo' => 'undo' );
    for my $op ( sort keys %want ) {
        ok( $known{$op}, "$op is registered" );
        my $c = $reg->class_for($op);
        is_deeply( [ map { $_->{name} } @{ $c->buckets } ], [ $want{$op} ], "$op: one bucket, $want{$op}" );
        ok( $c->writes, "$op is a write operation" );
        is( $c->pack, 'account', '... of the account pack' );
        ok( $c->params->{lines}{required}, '... lines is required' );
        ok( scalar @{ $c->holds }, '... and declares its holds: ' . join( ', ', map { $_->{name} } @{ $c->holds } ) );
    }
    ok( ( grep { $_->{name} eq 'different-account' } @{ $reg->class_for('account.reconcile')->holds } ), 'account.reconcile declares different-account' );
}

# --- the profiles and behaviours ---------------------------------------------------------------------------------------
for my $series ( 16, 18 ) {
    my $p = Odoo::Ops::Profile->load( pack => 'account', series => $series );
    ok( !@{ $p->warnings }, "account profile for $series is its own" );
    is( $p->model_name($_), { move_line => 'account.move.line', partial => 'account.partial.reconcile', full => 'account.full.reconcile', statement_line => 'account.bank.statement.line' }->{$_}, "... maps $_" ) for qw(move_line partial full statement_line);
    is( $p->has_field( full => 'name' ) ? 1 : 0, $series == 16 ? 1 : 0, '... the full reconcile has a name on 16 only' );
    is( $p->has_field( statement_line => 'to_check' ) ? 1 : 0, $series == 16 ? 1 : 0, '... the check flag is to_check on 16' );
    is( $p->has_field( statement_line => 'checked' ) ? 1 : 0, $series == 18 ? 1 : 0, '... and checked on 18' );
    for my $model ( 'account.move.line', 'account.bank.statement.line' ) {
        my $b = Odoo::Ops::Behaviour->load( model => $model, series => $series );
        ok( $b->known && !@{ $b->warnings }, "$model $series: a behaviour of its own" );
        ok( ( grep { ( $_->{method} // '' ) =~ /reconcil/ } @{ $b->effects } ), '... naming the reconciliation methods' );
    }
}

for my $series ( 16, 18 ) {
    note "=== series $series";
    my ( $fake, $fx ) = Odoo::Test::ReconFixture->fake( series => $series );
    my $full_key = sub ($id) { $series == 16 ? "A$id" : "$id" };

    # --- account.reconcile: the plan and its holds
    my $inv = $fx->item( debit => 115 );
    my $pay = $fx->item( credit => 115 );
    my $p = run_op( $fake, 'account.reconcile', lines => [ $pay, $inv ] );
    is_deeply( $p->buckets, { reconcile => 1 }, 'account.reconcile: one change, bucket reconcile' ) or diag explain $p->buckets;
    my $c = $p->changes->[0];
    is_deeply( $c->{vals}{lines}, [ $inv, $pay ], '... the lines in id order, once each' );
    is( $c->{kind}, 'reconcile', '... a custom change of kind reconcile' );
    like( join( "\n", @{ $p->notes } ), qr/journal item $inv \(MOVE\/\d+\): account 121000 Account Receivable, partner OOM Buyer Ltd, residual 115\.00/, '... each item shown: entry, account, partner, residual' );
    like( join( "\n", @{ $p->notes } ), qr/expected outcome - full: the residuals net to zero/, '... the expected outcome' );
    is( $fx->line($inv)->{reconciled}, 0, '... planning wrote nothing' );
    is_deeply( [ grep { /reconcile\(/ } @{ $fx->{log} } ], [], '... and called nothing' );
    my $dup = run_op( $fake, 'account.reconcile', lines => [ $inv, $inv, $pay ] );
    is_deeply( $dup->changes->[0]{vals}{lines}, [ $inv, $pay ], 'an id given twice is one item' );
    my $e = caught { run_op( $fake, 'account.reconcile', lines => [] ) };
    ok( $e && $e->kind eq 'usage', 'no lines: usage' );
    $e = caught { run_op( $fake, 'account.reconcile', lines => ['x1'] ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /whole numbers/, 'an id that is no number: usage' );

    my $h = hold( run_op( $fake, 'account.reconcile', lines => [ $inv, 9999 ] ), 'unknown-line' );
    like( $h->{reason}, qr/no journal item has id 9999/, 'unknown-line names the id' );
    my $draft = $fx->item( credit => 5, state => 'draft' );
    $h = hold( run_op( $fake, 'account.reconcile', lines => [ $inv, $draft ] ), 'not-posted' );
    like( $h->{reason}, qr/You can only reconcile posted entries\./, 'not-posted: Odoo\'s words' );
    my $sale = $fx->item( credit => 5, account => $fx->{sales} );
    my $two = run_op( $fake, 'account.reconcile', lines => [ $inv, $sale ] );
    $h = hold( $two, 'not-reconcilable' );
    like( $h->{reason}, qr/Account 400000 Product Sales does not allow reconciliation\. First change the configuration/, 'not-reconcilable: Odoo\'s words' );
    like( $h->{reason}, qr/Entries are not from the same account: 121000 Account Receivable != 400000 Product Sales/, '... with every fact that stops it' );
    my $other_co = $fx->item( credit => 5, company => $fx->{company2} );
    $h = hold( run_op( $fake, 'account.reconcile', lines => [ $inv, $other_co ] ), 'different-company' );
    like( $h->{reason}, qr/Entries doesn't belong to the same company: My Company != Other Company/, 'different-company: Odoo\'s words' );
    my $usd = $fx->item( credit => 5, currency => $fx->{usd} );
    my $mixed = run_op( $fake, 'account.reconcile', lines => [ $inv, $usd ] );
    like( join( "\n", @{ $mixed->notes } ), qr/different currencies: the outcome follows the exchange rate/, 'two currencies: the plan says the outcome is read back' );
    is_deeply( $mixed->buckets, { reconcile => 1 }, '... and is not held (Odoo decides)' );
    my $pt = run_op( $fake, 'account.reconcile', lines => [ $inv, $fx->item( credit => 100 ) ] );
    like( join( "\n", @{ $pt->notes } ), qr/partial: 15\.00 is left open on the debit side/, 'a partial outcome says the amount and the side' );

    # --- the full reconcile
    my ( $pl, $res, $dir ) = do { my $pl = run_op( $fake, 'account.reconcile', lines => [ $inv, $pay ] ); my ( $r, $d ) = apply( $fake, $pl, 'reconcile' ); ( $pl, $r, $d ) };
    ok( $res->ok && $res->verified == 1, 'account.reconcile applied and verified' ) or diag explain [ failed($dir) ];
    my $ret = custom($dir)->{returned};
    is( $ret->{outcome}, 'full', '... outcome full' );
    is( scalar @{ $ret->{partials} }, 1, '... one partial' );
    is_deeply( [ @{ $ret->{partials}[0] }{qw(debit credit amount)} ], [ $inv, $pay, 115 ], '... which joins the two items for the whole amount' );
    my $fid = $ret->{full_reconcile}[0]{id};
    ok( $fid, '... the full reconcile is named' );
    if ( $series == 16 ) { is( $ret->{full_reconcile}[0]{name}, "A$fid", '16: with its name' ) }
    else                 { ok( !exists $ret->{full_reconcile}[0]{name}, '18: no name' ) }
    is_deeply( [ map { $_->{matching_number} } @{ $ret->{lines} } ], [ ( $full_key->($fid) ) x 2 ], '... matching_number is ' . ( $series == 16 ? 'the full reconcile\'s name' : 'the full reconcile\'s id as text' ) );
    ok( !( grep { !$_->{reconciled} } @{ $ret->{lines} } ), '... both items read reconciled' );
    is( $ret->{residual_left}, 0, '... nothing left' );
    is( $fx->line($inv)->{amount_residual}, 0, '... Odoo\'s item has no residual' );
    ok( ( grep { /account\.move\.line\.reconcile\(/ } @{ $fx->{log} } ), '... Odoo\'s own reconcile() was called' );
    my $again = run_op( $fake, 'account.reconcile', lines => [ $inv, $pay ] );
    $h = hold( $again, 'already-reconciled' );
    like( $h->{reason}, qr/journal item $inv.*You are trying to reconcile some entries that are already reconciled\./, 'the same items again: already-reconciled' );

    # --- the revert takes the partials the run made back
    my ( $rp, $rres ) = revert_of( $fake, $dir );
    is_deeply( $rp->buckets, { 'undo-reconcile' => 1 }, 'the revert plans one change' ) or diag explain $rp->buckets;
    ok( $rres->ok, '... and applies' );
    is( $fx->line($inv)->{reconciled}, 0, '... the invoice item is open' );
    is( $fx->line($inv)->{amount_residual}, 115, '... with its residual back' );
    is( $fake->all_ids('account.full.reconcile')->@*, 0, '... the full reconcile is gone' );
    is( $fx->line($inv)->{matching_number}, 0, '... no matching number' );

    # --- a partial, and a revert that leaves an earlier partial alone
    my $ia = $fx->item( debit => 100 );
    my $ib = $fx->item( credit => 30 );
    my $cc = $fx->item( credit => 80 );
    my ( $r1, $d1 ) = apply( $fake, run_op( $fake, 'account.reconcile', lines => [ $ia, $ib ] ), 'partial1' );
    my $x1 = custom($d1)->{returned};
    is( $x1->{outcome}, 'partial', 'a smaller payment: outcome partial' );
    is( $x1->{residual_left}, 70, '... 70 left open' );
    my $first_p = $x1->{partials}[0]{id};
    is_deeply( [ map { $_->{matching_number} } @{ $x1->{lines} } ], [ ( $series == 16 ? 'P' : "P$first_p" ) x 2 ], '... matching_number ' . ( $series == 16 ? 'is the literal P' : "is P and the group's smallest partial" ) );
    is( $fx->line($ia)->{amount_residual}, 70, '... the invoice item\'s residual' );
    my ( $r2, $d2 ) = apply( $fake, run_op( $fake, 'account.reconcile', lines => [ $ia, $cc ] ), 'partial2' );
    my $x2 = custom($d2)->{returned};
    is( $x2->{outcome}, 'partial', 'a second payment of 80 against 70: the invoice item is cleared, the payment keeps 10' ) or diag explain $x2;
    is( $x2->{residual_left}, 10, '... 10 left open' );
    my ( undef, $rr2 ) = revert_of( $fake, $d2 );
    ok( $rr2->ok, 'the revert of the second reconcile applies' );
    is( $fx->line($ia)->{amount_residual}, 70, '... the invoice item is back at 70' );
    is_deeply( $fx->line($ia)->{matched_credit_ids}, [$first_p], '... the earlier partial is still there' );
    is( $fx->line($cc)->{reconciled}, 0, '... and the second payment is open' );

    # --- a plan that goes stale
    my $sp = run_op( $fake, 'account.reconcile', lines => [ $ia, $cc ] );
    $fx->line($cc)->{amount_residual} = $fx->line($cc)->{amount_residual_currency} = -10;
    my ( $sres, $sdir ) = apply( $fake, $sp, 'stale' );
    ok( !$sres->ok, 'a plan whose items changed meanwhile does not apply' );
    my ($sf) = failed($sdir);
    is( $sf->{error}{code}, 'stale', '... refused stale' );
    like( $sf->{error}{message}, qr/journal item $cc: residual -80\.00 -> -10\.00/, '... naming the item and the residuals' ) or diag explain $sf;
    $fx->line($cc)->{amount_residual} = $fx->line($cc)->{amount_residual_currency} = -80;

    # --- Odoo refuses: its words come back
    my $closed_acct = $fx->item( credit => 50 );
    my $plan_ok = run_op( $fake, 'account.reconcile', lines => [ $ia, $closed_acct ] );
    $fx->line($closed_acct)->{parent_state} = 'posted';
    $fake->{data}{'account.account'}{ $fx->{receivable} }{reconcile} = 0;
    $fake->{data}{'account.account'}{ $fx->{receivable} }{account_type} = 'income';
    my ( $fres, $fdir ) = apply( $fake, $plan_ok, 'refused' );
    ok( !$fres->ok, 'an account closed to reconciliation after the plan: the apply fails' );
    my ($ff) = failed($fdir);
    like( $ff->{error}{message}, qr/does not allow reconciliation/, '... in Odoo\'s own words' );
    $fake->{data}{'account.account'}{ $fx->{receivable} }{reconcile} = 1;
    $fake->{data}{'account.account'}{ $fx->{receivable} }{account_type} = 'asset_receivable';

    # --- account.unreconcile
    my $u1 = $fx->item( debit => 60 );
    my $u2 = $fx->item( credit => 25 );
    my $u3 = $fx->item( credit => 35 );
    apply( $fake, run_op( $fake, 'account.reconcile', lines => [ $u1, $u2, $u3 ] ), 'u' );
    is( $fx->line($u1)->{reconciled}, 1, 'three items reconciled in full (a group)' );
    my $up = run_op( $fake, 'account.unreconcile', lines => [$u1] );
    is_deeply( $up->buckets, { unreconcile => 1 }, 'account.unreconcile: one change' ) or diag explain $up->buckets;
    my $notes = join "\n", @{ $up->notes };
    my @named = $notes =~ /partial reconcile (\d+):/g;
    is( scalar @named, 2, '... the plan names both partials of the item' ) or diag $notes;
    like( $notes, qr/full reconcile \d+ is dissolved/, '... and the full reconcile it dissolves' );
    like( $notes, qr/released as well \(not named\): .*journal item $u2.*journal item $u3/s, '... and the items it releases without being named' );
    my ( $ures, $udir ) = apply( $fake, $up, 'unreconcile' );
    ok( $ures->ok && $ures->verified == 1, 'it applies and is verified' ) or diag explain [ failed($udir) ];
    my $ur = custom($udir)->{returned};
    is_deeply( [ sort { $a <=> $b } @{ $ur->{removed} } ], [ sort { $a <=> $b } @named ], '... removed exactly the partials the plan named' );
    is( scalar @{ $ur->{full_reconcile_dissolved} }, 1, '... the full reconcile dissolved' );
    is_deeply( [ map { $_->{id} } @{ $ur->{lines} } ], [ $u1, $u2, $u3 ], '... all three items read back' );
    ok( !( grep { $_->{reconciled} } @{ $ur->{lines} } ), '... open again' );
    ok( ( grep { /account\.move\.line\.remove_move_reconcile\(/ } @{ $fx->{log} } ), '... through Odoo\'s remove_move_reconcile' );
    $h = hold( run_op( $fake, 'account.unreconcile', lines => [$u1] ), 'not-reconciled' );
    like( $h->{reason}, qr/journal item $u1 holds no partial reconcile/, 'an item with no partial: not-reconciled' );
    ok( hold( run_op( $fake, 'account.unreconcile', lines => [ $u1, 9999 ] ), 'unknown-line' ), 'an unknown id: unknown-line' );
    my ( $urp, $urr ) = revert_of( $fake, $udir );
    is_deeply( $urp->buckets, { 'undo-unreconcile' => 1 }, 'the revert of the unreconcile plans a reconcile' ) or diag explain $urp->buckets;
    ok( $urr->ok, '... and applies' );
    is( $fx->line($u1)->{reconciled}, 1, '... the items are reconciled again' );
    # unreconcile of a stale plan
    my $us = run_op( $fake, 'account.unreconcile', lines => [$u1] );
    apply( $fake, run_op( $fake, 'account.unreconcile', lines => [$u1] ), 'u2' );
    my ( $usr, $ustd ) = apply( $fake, $us, 'ustale' );
    ok( !$usr->ok, 'an unreconcile planned and then done meanwhile does not apply' );
    is( ( failed($ustd) )[0]{error}{code}, 'stale', '... refused stale' );

    # --- account.statement_undo
    ok( hold( run_op( $fake, 'account.statement_undo', lines => [9999] ), 'unknown-line' ), 'statement_undo: an unknown id is unknown-line' );
    my $plain = $fx->statement_line( label => 'plain' );
    $h = hold( run_op( $fake, 'account.statement_undo', lines => [$plain] ), 'not-reconciled' );
    like( $h->{reason}, qr/bank statement line $plain: the entry holds only its liquidity and suspense lines and no payment/, 'a line with liquidity and suspense only: not-reconciled' );
    my $against = $fx->item( debit => 100 );
    my $st = $fx->statement_line( label => 'Customer payment', reconciled => 1, against => $against, payments => 1 );
    my $sup = run_op( $fake, 'account.statement_undo', lines => [$st] );
    is_deeply( $sup->buckets, { undo => 1 }, 'a reconciled statement line plans the undo' ) or diag explain $sup->buckets;
    my $snotes = join "\n", @{ $sup->notes };
    like( $snotes, qr/bank statement line $st \(Customer payment\): amount 100\.00, partner OOM Buyer Ltd, \Q@{[ $series == 16 ? 'to_check not flagged to check' : 'checked not checked' ]}\E/, '... names the line and its flag' );
    like( $snotes, qr/removed: journal item \d+, account 121000 Account Receivable, partner OOM Buyer Ltd, balance -100\.00, matching number/, '... each counterpart that goes' );
    like( $snotes, qr/removed: payment \d+ \(PAY\/1\), amount 100\.00, state posted/, '... each payment that goes' );
    like( $snotes, qr/partial reconciles removed: \d+/, '... and the partials' );
    like( $snotes, qr/cannot be reverted/, '... and says it cannot be reverted' );
    my ( $sures, $sudir ) = apply( $fake, $sup, 'statement' );
    ok( $sures->ok && $sures->verified == 1, 'statement_undo applies and is verified' ) or diag explain [ failed($sudir) ];
    my $sr = custom($sudir)->{returned};
    is( scalar @{ $sr->{removed_lines} }, 1, '... one counterpart line removed' );
    is( scalar @{ $sr->{payments_removed} }, 1, '... one payment removed' );
    is( scalar @{ $sr->{partials_removed} }, 1, '... one partial removed' );
    is( scalar @{ $sr->{remaining_lines} }, 2, '... the entry holds liquidity and suspense again' );
    ok( !$sr->{statement_lines}[0]{is_reconciled}, '... the statement line reads unreconciled' );
    my $flag = $series == 16 ? 'to_check' : 'checked';
    ok( exists $sr->{statement_lines}[0]{$flag}, "... and the check flag is read under Odoo's name for it ($flag)" );
    is( $fx->line($against)->{reconciled}, 0, '... the invoice item it was matched with is open' );
    my ( $surp, $surr ) = revert_of( $fake, $sudir );
    is_deeply( $surp->buckets, { irreversible => 1 }, 'the revert is held irreversible' ) or diag explain $surp->buckets;
    like( $surp->changes->[0]{reason}, qr/Odoo deleted the counterpart line.*payment.*OOM does not recreate them/, '... saying what was deleted' );
    my $st2 = $fx->statement_line( label => 'stale', reconciled => 1, payments => 0 );
    my $stale_plan = run_op( $fake, 'account.statement_undo', lines => [$st2] );
    apply( $fake, run_op( $fake, 'account.statement_undo', lines => [$st2] ), 'statement2' );
    my ( $ssr, $ssd ) = apply( $fake, $stale_plan, 'statement-stale' );
    ok( !$ssr->ok && ( failed($ssd) )[0]{error}{code} eq 'stale', 'a statement undo planned and then done meanwhile is refused stale' );
}

# --- a series that is not 16 or 18 ---------------------------------------------------------------------------------------
{
    my ( $fake ) = Odoo::Test::ReconFixture->fake( series => 16 );
    $fake->{series} = 19;
    for my $op (qw(account.reconcile account.unreconcile account.statement_undo)) {
        my $e = caught { run_op( $fake, $op, lines => [1] ) };
        ok( $e && $e->kind eq 'refused' && $e->code eq 'series' && $e->message =~ /not probed on Odoo 19/, "$op on 19: refused by series, saying so" );
    }
}

done_testing;
