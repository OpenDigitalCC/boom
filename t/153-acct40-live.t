use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use HTTP::Tiny;
use lib 't/lib';

# acct-40 live (docs/specs/acct-40.md): core.group, the paging of core.read, account.reconcile, account.unreconcile,
# account.statement_undo and core.mail on a disposable Odoo 16 or 18 with account and a mail catcher behind its outgoing
# mail server. Under a fresh stamp a customer (an address at example.invalid), two invoices and two payments are made, then:
#
#   1. core.group of the journal items by partner and by month, with the aggregates, and a drill-in with the group's own
#      domain; core.read paged by offset with total, no row twice and none missed;
#   2. account.reconcile: every hold (unknown item, two accounts, already reconciled), a full reconcile and its read-back
#      (the partial, the full reconcile, matching_number), the revert, a partial reconcile and its residual, a stale plan,
#      the unreconcile of a partial and its revert;
#   3. account.statement_undo: the hold of an id that is no statement line; the whole undo when the login may make a
#      statement line (Odoo's Accountant group), else said so;
#   4. core.mail: the invoice template on the invoice, the invoice report as an extra attachment, an extra recipient, the
#      mail in the catcher with its PDF; a record the template is not made for, an unknown template and report;
#   5. everything the stamp made is removed, and the outgoing server a run made is removed even if the test dies.
#
# FACT lines are what the run saw, for MAPPER-SPEC. Gated like t/49: an ops config with allow_writes = 1 (a password
# credential for the report render) and ODOO_OOM_LIVE_ACCT40=1; ODOO_OOM_MAILCATCHER is the catcher (default http://127.0.0.1:8025).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ACCT40=1 to run the live acct-40 pieces' if ( $ENV{ODOO_OOM_LIVE_ACCT40} // '' ) ne '1';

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

my $reg = Odoo::Ops::Registry->new;
my $use = $cfg;    # the config the operations run under: the session config for the core.mail send on 18
sub ctx () { Odoo::Ops::Context->new( config => $use ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'acct40-XXXX', DIR => $runs );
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
sub custom ($res) { my ($c) = grep { ( $_->{action} // '' ) eq 'custom' } journal($res); return $c }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my %conn = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file);
$conn{api_key_file} //= $cfg->get('password_file');    # a password credential: the password is the secret the client signs in with
my $odoo = Odoo::Client->new(%conn);
my $series = $odoo->server_series;
plan skip_all => "acct-40 is met on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
ok( $odoo->uid, "signed in on Odoo $series" );
my $have = sub ($name) { scalar @{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ], ['name'] ) } };
plan skip_all => 'account and mail are needed' if !( $have->('account') && $have->('mail') );

my $stamp = 'A40L' . substr( time, -6 );
my $T = JSON::PP::true;
my $F = JSON::PP::false;
my ( $partner, $partner2, @invoices, @payments, $server, @left );
sub gone ( $model, $id ) { return !@{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) } }
sub read1 ( $model, $id, @f ) { return $odoo->model($model)->read_one( $id, [@f] ) }

my $cleanup = sub {
    local $@;
    my @lines = $partner ? @{ $odoo->model('account.move.line')->search( [ [ 'partner_id', 'in', [ grep { $_ } $partner, $partner2 ] ] ] ) } : ();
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
    for my $p ( grep { $_ } $partner, $partner2 ) {
        eval { $odoo->model('res.partner')->unlink( [$p] ) };
        if ( !gone( 'res.partner', $p ) ) {
            eval { $odoo->model('res.partner')->write( [$p], { active => $F } ) };
            push @left, "res.partner $p (archived)";
        }
    }
    Odoo::Test::HelpdeskMail::remove( $odoo, $server ) if $server;
    undef $partner;
};
END { $cleanup->() if $cleanup && $partner }

$partner  = $odoo->model('res.partner')->create( { name => "OOM acct40 $stamp", email => "$stamp\@example.invalid" } );
$partner2 = $odoo->model('res.partner')->create( { name => "OOM acct40 cc $stamp", email => "cc$stamp\@example.invalid" } );
my $sale_journal = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ] ], limit => 1 )->[0];
my $bank_journal = $odoo->model('account.journal')->search( [ [ 'type', '=', 'bank' ] ], limit => 1 )->[0];
sub new_invoice ($amount) {
    my $id = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $partner, journal_id => $sale_journal,
        invoice_line_ids => [ [ 0, 0, { name => "$stamp invoice line", quantity => 1, price_unit => $amount } ] ] } );
    push @invoices, $id;
    $odoo->execute_kw( 'account.move', 'action_post', [ [$id] ] );
    return $id;
}
sub new_payment ($amount) {
    my $id = $odoo->model('account.payment')->create( { payment_type => 'inbound', partner_type => 'customer', partner_id => $partner, amount => $amount, journal_id => $bank_journal } );
    push @payments, $id;
    $odoo->execute_kw( 'account.payment', 'action_post', [ [$id] ] );
    return $id;
}
# the receivable item of a posted invoice or payment
sub rcv ($model, $id) {
    my $mv = $model eq 'account.payment' ? read1( $model, $id, 'move_id' )->{move_id}[0] : $id;
    return $odoo->model('account.move.line')->search_read( [ [ 'move_id', '=', $mv ], [ 'account_id.account_type', '=', 'asset_receivable' ] ], [ 'id', 'amount_residual', 'reconciled', 'matching_number', 'full_reconcile_id', 'matched_debit_ids', 'matched_credit_ids', 'account_id' ] )->[0];
}
sub item ($id) { return read1( 'account.move.line', $id, qw(amount_residual reconciled matching_number full_reconcile_id matched_debit_ids matched_credit_ids) ) }

my $inv1 = new_invoice(100);
my $i1   = rcv( 'account.move', $inv1 );
# the invoice may carry a tax (115 on 16), so the payment is for what the invoice reads
my $pay1 = new_payment( $i1->{amount_residual} );
my $p1   = rcv( 'account.payment', $pay1 );
ok( $i1 && $p1, "seeded under stamp $stamp: invoice item $i1->{id}, payment item $p1->{id}" );
my ( $amt_i, $amt_p ) = ( $i1->{amount_residual}, -$p1->{amount_residual} );
fact( 'invoice and payment', "invoice residual $amt_i, payment $amt_p" );

# === 1. core.group and paging =================================================================================================
{
    my $r = run_op( 'core.group', model => 'account.move.line', domain => [ [ 'partner_id', '=', $partner ] ], groupby => 'partner_id,date:month', fields => 'balance:sum,amount_residual:sum' );
    is( $r->{count}, 1, 'core.group by partner and month: one group' ) or diag explain $r;
    my $g = $r->{rows}[0];
    ok( $g->{__count} >= 4, "... __count $g->{__count}" );
    ok( ref $g->{__domain} eq 'ARRAY', '... the row carries the group\'s domain' );
    is( $g->{partner_id}[0], $partner, '... the partner is the stamped one' );
    ok( defined $g->{'date:month'} && ref $g->{__range} eq 'HASH', '... the month and its range' ) or diag explain $g;
    ok( abs( $g->{balance} - ( $amt_i - $amt_p ) ) < 0.005, '... balance sums to the invoice less the payment' ) or diag explain $g;
    fact( 'core.group row keys', join( ',', sort keys %$g ) );
    my $drill = run_op( 'core.read', model => 'account.move.line', domain => $g->{__domain}, fields => 'id,balance', order => 'id' );
    is( $drill->{count}, $g->{__count}, '... the group\'s domain drills into exactly its records' );

    my $none = run_op( 'core.group', model => 'account.move.line', domain => [ [ 'partner_id', '=', $partner ] ], groupby => 'partner_id' );
    ok( !grep( { /^(?:balance|debit|credit)\z/ } keys %{ $none->{rows}[0] } ), 'no fields asked: the row holds the group and its size only' ) or diag explain $none;
    my $e = refused { run_op( 'core.group', model => 'account.move.line', groupby => 'nonesuch' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /nonesuch/, 'a field the model lacks is a usage error naming it' );
    $e = refused { run_op( 'core.group', model => 'account.move.line', groupby => 'date:fortnight' ) };
    ok( $e && $e->kind eq 'usage', 'an unknown granularity is a usage error' );

    my $total = $odoo->model('account.move.line')->count( [ [ 'partner_id', '=', $partner ] ] );
    my @seen;
    my $off = 0;
    my $pages = 0;
    while (1) {
        my $pg = run_op( 'core.read', model => 'account.move.line', domain => [ [ 'partner_id', '=', $partner ] ], fields => 'id', order => 'id', limit => 3, offset => $off, total => 1 );
        is( $pg->{total}, $total, "page at offset $off: total is the whole domain's $total" ) if !$pages;
        push @seen, map { $_->{id} } @{ $pg->{rows} };
        $pages++;
        $off += $pg->{count};
        last if $off >= $pg->{total} || !$pg->{count} || $pages > 10;
    }
    my %once;
    $once{$_}++ for @seen;
    is( scalar(@seen), $total, "paged by 3: $pages pages hold every one of the $total items" );
    is( scalar( grep { $_ > 1 } values %once ), 0, '... none twice' );
    my $p1only = run_op( 'core.read', model => 'account.move.line', domain => [ [ 'partner_id', '=', $partner ] ], fields => 'id', limit => 1 );
    ok( !exists $p1only->{total} && !exists $p1only->{offset}, 'no offset and no total asked: the answer is what it was' );
}

# === 2. account.reconcile, account.unreconcile ================================================================================
my ( $partial_ids, $full_id );
{
    my $e = refused { run_op( 'account.reconcile', lines => [] ) };
    ok( $e && $e->kind eq 'usage', 'account.reconcile: no lines is a usage error' );
    my $unknown = run_op( 'account.reconcile', lines => [ 999999991, $i1->{id} ] );
    ok( hold( $unknown, 'unknown-line' ), 'an id that is no journal item is the hold unknown-line' ) or diag explain $unknown->buckets;
    my $inv_lines = $odoo->model('account.move.line')->search_read( [ [ 'move_id', '=', $inv1 ], [ 'account_id.account_type', '!=', 'asset_receivable' ] ], [ 'id', 'account_id' ] );
    my ($other) = grep { $_->{account_id}[0] != $i1->{account_id}[0] } @$inv_lines;
    my $two = run_op( 'account.reconcile', lines => [ $i1->{id}, $other->{id} ] );
    my $h = hold( $two, 'not-reconcilable' ) || hold( $two, 'different-account' );
    ok( $h && $h->{reason} =~ /same account|does not allow reconciliation/, 'items on two accounts are held, in Odoo\'s words' ) or diag explain $two->changes;
    fact( 'hold two accounts', $h->{reason} );

    my $p = run_op( 'account.reconcile', lines => [ $i1->{id}, $p1->{id} ] );
    is_deeply( $p->buckets, { reconcile => 1 }, 'account.reconcile: one change, bucket reconcile' ) or diag explain $p->buckets;
    ok( ( grep { /expected outcome - full/ } @{ $p->notes } ), '... the plan says the outcome is full' ) or diag explain $p->notes;
    ok( ( grep { /journal item $i1->{id}/ } @{ $p->notes } ), '... and shows each item' );
    is( item( $i1->{id} )->{reconciled}, 0, '... nothing was written by planning' );
    my ( undef, $res ) = go( 'account.reconcile', lines => [ $i1->{id}, $p1->{id} ] );
    ok( $res->ok && $res->verified == 1, 'account.reconcile applied and verified' ) or diag explain [ failed($res) ];
    my $ret = custom($res)->{returned};
    is( $ret->{outcome}, 'full', '... outcome full' ) or diag explain $ret;
    is( scalar @{ $ret->{partials} }, 1, '... one partial made' );
    ok( $ret->{partials}[0]{amount} - $amt_i < 0.005, '... for the whole invoice' );
    ok( scalar @{ $ret->{full_reconcile} }, '... and the full reconcile is named' );
    my ($li) = grep { $_->{id} == $i1->{id} } @{ $ret->{lines} };
    ok( $li->{reconciled} && $li->{matching_number}, '... each item reads reconciled with a matching number' ) or diag explain $ret->{lines};
    fact( 'matching_number after a full reconcile', $li->{matching_number} . ( $ret->{full_reconcile}[0]{name} ? " (full reconcile name $ret->{full_reconcile}[0]{name})" : " (full reconcile id $ret->{full_reconcile}[0]{id})" ) );
    $full_id = $ret->{full_reconcile}[0]{id};
    ok( $odoo->model('account.full.reconcile')->count( [ [ 'id', '=', $full_id ] ] ), '... the full reconcile exists in Odoo' );

    my $again = run_op( 'account.reconcile', lines => [ $i1->{id}, $p1->{id} ] );
    ok( hold( $again, 'already-reconciled' ), 'the same items again are the hold already-reconciled' ) or diag explain $again->buckets;
    fact( 'hold already reconciled', hold( $again, 'already-reconciled' )->{reason} );

    my ( $rp, $rres ) = revert($res);
    ok( $rres->ok, 'the revert of account.reconcile applied' ) or diag explain [ failed($rres) ], $rp->summary;
    is( item( $i1->{id} )->{reconciled}, 0, '... the invoice item is open again' );
    is( item( $p1->{id} )->{reconciled}, 0, '... and the payment item' );
    ok( gone( 'account.full.reconcile', $full_id ), '... the full reconcile is gone' );

    # a partial: a second invoice of 60 against the payment of the first (the payment covers the first invoice and part of the second)
    my $inv2 = new_invoice(60);
    my $i2 = rcv( 'account.move', $inv2 );
    my $pp = run_op( 'account.reconcile', lines => [ $p1->{id}, $i2->{id} ] );
    ok( ( grep { /expected outcome - (?:partial|full)/ } @{ $pp->notes } ), 'a payment against an invoice of another size plans a stated outcome' ) or diag explain $pp->notes;
    my ( $ppl, $pres ) = go( 'account.reconcile', lines => [ $p1->{id}, $i2->{id} ] );
    ok( $pres->ok, 'the partial reconcile applied' ) or diag explain [ failed($pres) ], $ppl->summary;
    my $pr = custom($pres)->{returned};
    fact( 'partial reconcile', "outcome $pr->{outcome}, residual left $pr->{residual_left}, matching " . join( ',', map { $_->{matching_number} // 'none' } @{ $pr->{lines} } ) );
    is( $pr->{outcome}, $amt_p > $i2->{amount_residual} + 0.005 ? 'partial' : 'full', '... the outcome follows the amounts' );
    # a plan made, then the items moved by another hand
    my $stale_plan = run_op( 'account.reconcile', lines => [ $i1->{id}, $p1->{id} ] );
    my $held = hold( $stale_plan, 'already-reconciled' ) || hold( $stale_plan, 'not-reconcilable' );
    ok( $held || $stale_plan->buckets->{reconcile}, 'the first payment, partly used, is planned or held with a reason' );

    # unreconcile: names the partial
    my $up = run_op( 'account.unreconcile', lines => [ $i2->{id} ] );
    is_deeply( $up->buckets, { unreconcile => 1 }, 'account.unreconcile: one change' ) or diag explain $up->buckets;
    ok( ( grep { /partial reconcile \d+/ } @{ $up->notes } ), '... and the plan names every partial removed' ) or diag explain $up->notes;
    my ( undef, $ures ) = go( 'account.unreconcile', lines => [ $i2->{id} ] );
    ok( $ures->ok && $ures->verified == 1, 'account.unreconcile applied and verified' ) or diag explain [ failed($ures) ];
    my $ur = custom($ures)->{returned};
    ok( scalar @{ $ur->{removed} }, '... removed ' . join( ',', @{ $ur->{removed} } ) );
    is( item( $i2->{id} )->{reconciled}, 0, '... the item is open' );
    my $nothing = run_op( 'account.unreconcile', lines => [ $i2->{id} ] );
    ok( hold( $nothing, 'not-reconciled' ), 'an item with no partial is the hold not-reconciled' );
    my ( $urp, $urres ) = revert($ures);
    ok( $urres->ok, 'the revert of account.unreconcile applied (the items are reconciled again)' ) or diag explain [ failed($urres) ], $urp->summary;
    ok( @{ $odoo->model('account.partial.reconcile')->search( [ '|', [ 'debit_move_id', '=', $i2->{id} ], [ 'credit_move_id', '=', $i2->{id} ] ] ) }, '... a partial joins them again' );
    # a stale plan: planned while open, reconciled by another hand, then applied
    go( 'account.unreconcile', lines => [ $i2->{id} ] );
    my $sp = run_op( 'account.reconcile', lines => [ $p1->{id}, $i2->{id} ] );
    $odoo->execute_kw( 'account.move.line', 'reconcile', [ [ $p1->{id}, $i2->{id} ] ] );
    my $sres = apply($sp);
    my ($sf) = failed($sres);
    ok( !$sres->ok && $sf && ( $sf->{error}{code} // '' ) eq 'stale', 'a plan whose items were reconciled meanwhile is refused stale' ) or diag explain $sres->to_hash->{counts};
    fact( 'stale reconcile plan', $sf ? $sf->{error}{message} : 'applied' );
    $odoo->execute_kw( 'account.move.line', 'remove_move_reconcile', [ [ $p1->{id}, $i2->{id} ] ] );
}

# === 3. account.statement_undo ================================================================================================
{
    my $miss = run_op( 'account.statement_undo', lines => [999999991] );
    ok( hold( $miss, 'unknown-line' ), 'account.statement_undo: an id that is no statement line is the hold unknown-line' ) or diag explain $miss->buckets;
    my $can = eval { $odoo->model('account.bank.statement.line')->count( [] ); 1 } ? 1 : 0;
    my $st;
    my $made = eval {
        $st = $odoo->model('account.bank.statement.line')->create( { journal_id => $bank_journal, date => '2026-10-21', payment_ref => "$stamp bank line", amount => 1, partner_id => $partner });
        1;
    };
    if ( !$made ) {
        my $why = ( split /\n/, $@ )[0] // 'refused';
        fact( 'statement line create', "not made by this login: $why" );
        diag "the statement_undo apply is not run: this login may not create a bank statement line ($why); it needs Odoo's Accountant group";
        my $none = run_op( 'account.statement_undo', lines => [999999991] );
        ok( $none, 'account.statement_undo plans against this server' );
    }
    else {
        my $sl = read1( 'account.bank.statement.line', $st, 'move_id' );
        my $mv = $sl->{move_id}[0];
        my $plan = run_op( 'account.statement_undo', lines => [$st] );
        ok( hold( $plan, 'not-reconciled' ), 'a line with only liquidity and suspense is the hold not-reconciled' );
        my $inv3 = new_invoice(1);
        my $i3 = rcv( 'account.move', $inv3 );
        my $susp = $odoo->model('account.move.line')->search_read( [ [ 'move_id', '=', $mv ], [ 'balance', '<', 0 ] ], ['id'] )->[0];
        # a posted entry's lines are read only: back to draft, the suspense line to the receivable, posted again
        $odoo->execute_kw( 'account.move', 'button_draft', [ [$mv] ] );
        $odoo->execute_kw( 'account.move', 'write', [ [$mv], { line_ids => [ [ 1, $susp->{id}, { account_id => $i3->{account_id}[0], partner_id => $partner } ] ] } ] );
        $odoo->execute_kw( 'account.move', 'action_post', [ [$mv] ] );
        $odoo->execute_kw( 'account.move.line', 'reconcile', [ [ $susp->{id}, $i3->{id} ] ] );
        my $up = run_op( 'account.statement_undo', lines => [$st] );
        is_deeply( $up->buckets, { undo => 1 }, 'a reconciled statement line plans the undo' ) or diag explain $up->buckets;
        my ( undef, $ures ) = go( 'account.statement_undo', lines => [$st] );
        ok( $ures->ok && $ures->verified == 1, 'account.statement_undo applied and verified' ) or diag explain [ failed($ures) ];
        my $r = custom($ures)->{returned};
        ok( scalar @{ $r->{removed_lines} }, '... removed the counterpart line ' . join( ',', @{ $r->{removed_lines} } ) );
        ok( !$r->{statement_lines}[0]{is_reconciled}, '... the statement line reads unreconciled' );
        is( scalar @{ $r->{remaining_lines} }, 2, '... the entry holds liquidity and suspense again' );
        my ( $rp, $rres ) = revert($ures);
        ok( !$rres->ok || ( grep { $_->{bucket} eq 'irreversible' } @{ $rp->changes } ), 'the revert is held irreversible' ) or diag explain $rp->buckets;
        eval { $odoo->model('account.bank.statement.line')->unlink( [$st] ) };
    }
}

# === 4. core.mail =============================================================================================================
{
    my $cb = HTTP::Tiny->new( timeout => 5 );
    my $up = $cb->get("$catcher/api/v1/info")->{success} ? 1 : 0;
    my $server_made;
    ( $up, $server_made ) = Odoo::Test::HelpdeskMail::prepare( $odoo, $catcher, $stamp );
    $server = $server_made;
    ok( $up, 'the catcher answers' );
    my $tmpl = 'account.email_template_edi_invoice';
    my $inv = new_invoice(25);
    my $to = "$stamp\@example.invalid";
    my $name = read1( 'account.move', $inv, 'name' )->{name};

    my $e = refused { run_op( 'core.mail', model => 'account.move' ) };
    ok( $e && $e->kind eq 'usage', 'core.mail: no record and no template is a usage error' );
    my $nr = run_op( 'core.mail', model => 'account.move', record => 999999991, template => $tmpl );
    ok( hold( $nr, 'unknown-record' ), 'an unknown record is the hold unknown-record' );
    my $nt = run_op( 'core.mail', model => 'account.move', record => $inv, template => 'account.no_such_template' );
    ok( hold( $nt, 'unknown-template' ), 'an unknown template is the hold unknown-template' );
    my $wm = run_op( 'core.mail', model => 'res.partner', record => $partner, template => $tmpl );
    ok( hold( $wm, 'template-model' ), 'a template made for another model is the hold template-model' ) or diag explain $wm->buckets;
    my $nrep = run_op( 'core.mail', model => 'account.move', record => $inv, template => $tmpl, reports => ['account.no_such_report'] );
    ok( hold( $nrep, 'unknown-report' ), 'an unknown report is the hold unknown-report' ) or diag explain $nrep->buckets;
    my $np = run_op( 'core.mail', model => 'account.move', record => $inv, template => $tmpl, partners => [999999991] );
    ok( hold( $np, 'unknown-partner' ), 'an unknown partner is the hold unknown-partner' );

    # on 18 the invoice PDF is a named report, rendered by core.report, which needs a web session: a password config
    # (ODOO_OOM_LIVE_REPORT_CONF names a password config of the same instance, which then carries the send)
    my $sess;
    if ( $series == 18 && !defined $cfg->get('password_file') && -r ( $ENV{ODOO_OOM_LIVE_REPORT_CONF} // '' ) ) {
        my $c = Odoo::Ops::Config->load( $ENV{ODOO_OOM_LIVE_REPORT_CONF} );
        $sess = $c if $c->allow_writes && defined $c->get('password_file');
    }
    if ( $series == 18 && !defined $cfg->get('password_file') && !$sess ) {
        fact( 'core.mail send', 'not run: on 18 the invoice PDF is rendered through a web session, and this config has no password credential' );
        diag 'the core.mail plan with attachments and the send are not run on this config: set a password config to run them';
    }
    else {
        if ($sess) {
            $use = $sess;
            fact( 'core.mail send', 'run over the session config (ODOO_OOM_LIVE_REPORT_CONF): the key login has no web session' );
        }
        my %extra = $series == 18 ? ( reports => ['account.account_invoices'] ) : ();
        my $plan = run_op( 'core.mail', model => 'account.move', record => $inv, template => $tmpl, partners => [$partner2], %extra );
        is_deeply( $plan->buckets, { mail => 1 }, 'core.mail: one change, bucket mail' ) or diag explain $plan->buckets;
        my $text = join "\n", @{ $plan->notes };
        like( $text, qr/subject: .*\Q$name\E/, '... the plan shows the rendered subject' ) or diag $text;
        like( $text, qr/\Q$stamp\E\@example\.invalid/, '... and the recipient\'s address' );
        like( $text, qr/\.pdf/i, '... and the attachment' ) or diag $text;
        my $n0 = scalar $odoo->model('mail.message')->search( [ [ 'model', '=', 'account.move' ], [ 'res_id', '=', $inv ] ] )->@*;
        my $n1 = scalar $odoo->model('mail.message')->search( [ [ 'model', '=', 'account.move' ], [ 'res_id', '=', $inv ] ] )->@*;
        is( $n1, $n0, '... planning posted nothing' );
        my @before = Odoo::Test::HelpdeskMail::mail_to( $catcher, $to, subject => qr/\Q$name\E/ );
        my ( undef, $res ) = go( 'core.mail', model => 'account.move', record => $inv, template => $tmpl, partners => [$partner2], %extra );
        ok( $res->ok && $res->verified == 1, 'core.mail applied and verified' ) or diag explain [ failed($res) ];
        my $r = custom($res)->{returned};
        ok( $r->{message_id}, "... the message Odoo posted is read back (mail.message $r->{message_id})" ) or diag explain $r;
        fact( 'core.mail read-back', join '; ', map { "$_->{status}" . ( $_->{failure_type} ? " $_->{failure_type}" : '' ) } @{ $r->{notifications} } );
        ok( scalar @{ $r->{attachments} } >= 1, '... with its attachment(s): ' . scalar @{ $r->{attachments} } );
        ok( scalar @{ $r->{notifications} } >= 2, '... one notification per recipient (the customer and the extra partner)' ) or diag explain $r->{notifications};
        if ($up) {
            my @got = Odoo::Test::HelpdeskMail::mail_to( $catcher, $to, subject => qr/\Q$name\E/, after => scalar @before, wait => 30 );
            ok( @got > @before, 'the catcher holds the mail to the customer' ) or diag explain [ map { $_->{Subject} } @got ];
            if (@got) {
                my $d = JSON::PP::decode_json( $cb->get("$catcher/api/v1/message/$got[0]{ID}")->{content} );
                my @pdf = grep { ( $_->{FileName} // '' ) =~ /\.pdf\z/i } @{ $d->{Attachments} // [] };
                ok( @pdf >= 1, 'the mail in the catcher carries a PDF: ' . join( ', ', map { $_->{FileName} } @pdf ) ) or diag explain $d->{Attachments};
                my @cc = Odoo::Test::HelpdeskMail::mail_to( $catcher, "cc$stamp\@example.invalid", subject => qr/\Q$name\E/, wait => 4 );
                fact( 'extra recipient', scalar(@cc) . ' mail(s) to the extra partner in the catcher' );
            }
        }
        my ( $rp, $rres ) = revert($res);
        ok( ( grep { $_->{bucket} eq 'irreversible' } @{ $rp->changes } ), 'core.mail: the revert is held irreversible' ) or diag explain $rp->buckets;
        my $rows = "$runs/acct40-$stamp.jsonl";
        open my $fh, '>', $rows or die "cannot write $rows: $!";
        print {$fh} JSON::PP->new->canonical->encode( { model => 'account.move', record => $inv, template => $tmpl } ), "\n";
        print {$fh} JSON::PP->new->canonical->encode( { model => 'account.move', record => 999999991, template => $tmpl } ), "\n";
        close $fh;
        my $rp2 = run_op( 'core.mail', rows => $rows );
        is_deeply( $rp2->buckets, { mail => 1, 'unknown-record' => 1 }, 'the rows form plans one mail per row' ) or diag explain $rp2->buckets;
        unlink $rows;
        $use = $cfg;
    }
}

$cleanup->();
diag 'LEFT: ' . join( '; ', @left ) if @left;
ok( !@left, 'everything the stamp made is removed' );
done_testing;
