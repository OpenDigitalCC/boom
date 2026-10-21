package Odoo::Test::ReconLive;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use File::Temp qw(tempdir);
use JSON::PP ();

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;

# The stamped fixture the live tests of the recon pack build on a disposable Odoo 16 or 18 with accounting: a bank journal, about 60
# statement lines over three months with repeated labels (a card processor's settlements, bank charges, a standing order for rent,
# an insurance direct debit, customer payments quoting invoice numbers), the invoices those payments are for, and a counterparty
# with invoices, a payment and a partial. Everything made is recorded and removed by cleanup. It builds through the client the test
# holds (OOM has no delete operation, and the fixture is the test's); the reconciling is OOM's (recon.apply).

my $T = JSON::PP::true;
my $F = JSON::PP::false;

sub new ($class, %o) {
    my $cfg = Odoo::Ops::Config->load( $o{conf} );
    my %conn = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file);
    $conn{api_key_file} //= $cfg->get('password_file');
    my $odoo = Odoo::Client->new(%conn);
    my $stamp = $o{stamp} // ( 'RC1' . substr( time, -5 ) );
    my $self = bless {
        cfg => $cfg, odoo => $odoo, stamp => $stamp, series => $odoo->server_series, reg => Odoo::Ops::Registry->new,
        made => { map { $_ => [] } qw(account.bank.statement.line account.move account.payment account.reconcile.model res.partner account.account account.journal) },
        runs => $cfg->get('runs_dir'),
    }, $class;
    return $self;
}

sub odoo ($s)   { $s->{odoo} }
sub series ($s) { $s->{series} }
sub stamp ($s)  { $s->{stamp} }
sub cfg ($s)    { $s->{cfg} }
sub ctx ($s)    { Odoo::Ops::Context->new( config => $s->{cfg} ) }
sub note ($s, $model, $id) { push @{ $s->{made}{$model} }, $id; return $id }

# ---- operations -------------------------------------------------------------------------------------------------

sub run_op ($s, $op, %params) { return $s->{reg}->class_for($op)->new( ctx => $s->ctx, params => \%params )->run }
sub apply ($s, $plan) {
    my $dir = tempdir( 'recon-XXXX', DIR => $s->{runs} );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $s->ctx, $plan, dir => $dir );
}
sub go ($s, $op, %params) { my $plan = $s->run_op( $op, %params ); return ( $plan, $s->apply($plan) ) }
sub revert ($s, $res) { my $p = Odoo::Ops::Runner->revert_plan( $s->ctx, $res->to_hash->{journal} ); return ( $p, $s->apply($p) ) }
sub journal ($s, $res) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return @$ch }
sub failed ($s, $res) { return grep { ( $_->{outcome} // '' ) eq 'failed' } $s->journal($res) }

# ---- the fixture ------------------------------------------------------------------------------------------------

my @MON = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);

sub account ($s, $suffix, $name, $type, %extra) {
    my $o = $s->{odoo};
    my $code = '9' . substr( $s->{stamp}, -4 ) . $suffix;
    my $id = $o->model('account.account')->create( { code => $code, name => "$name $s->{stamp}", account_type => $type, %extra } );
    $s->note( 'account.account', $id );
    $s->{acct}{$suffix} = $id;
    return $id;
}

# builds accounts, customers, journal, invoices and the statement lines of July and August 2026 (September's are for month3)
sub build ($s) {
    my $o = $s->{odoo};
    my $st = $s->{stamp};
    $s->account( 1, 'Card processor clearing', 'asset_current' );
    $s->account( 2, 'Bank charges', 'expense' );
    $s->account( 3, 'Rent', 'expense' );
    $s->account( 4, 'Insurance', 'expense' );
    $s->account( 5, 'Sundry expenses', 'expense' );
    $s->{partner}{$_} = $s->note( 'res.partner', $o->model('res.partner')->create( { name => "OOM recon $st customer $_", email => "c$_.$st\@example.invalid" } ) ) for 1 .. 3;
    $s->{journal} = $s->note( 'account.journal', $o->model('account.journal')->create( { name => "OOM recon $st", code => substr( $st, -5 ), type => 'bank', sequence => 900 } ) );
    my $jr = $o->model('account.journal')->read_one( $s->{journal}, ['default_account_id'] );
    $s->{bank_account} = $jr->{default_account_id}[0];
    $s->{sale_journal} = $o->model('account.journal')->search( [ [ 'type', '=', 'sale' ] ], limit => 1 )->[0];

    my $n = 0;
    for my $m ( 7, 8, 9 ) {
        my $mm = $MON[ $m - 1 ];
        my $month = sprintf '2026-%02d', $m;
        my @lines;
        # card processor settlements
        my @card = ( 312.40, 187.15, 456.80, 249.00 );
        push @lines, { kind => 'card', date => "$month-" . sprintf( '%02d', 3 + 7 * $_ ), amount => $card[$_] + $m / 100, label => sprintf( 'STRIPE PAYOUT 2026-%02d-%02d PO%05d', $m, 3 + 7 * $_, 40000 + $m * 100 + $_ ) } for 0 .. 3;
        # bank charges
        push @lines, { kind => 'charges', date => "$month-28", amount => -15.00, label => "BANK CHARGES ACCOUNT FEE $mm" },
            { kind => 'charges', date => "$month-27", amount => -6.30 - $m / 100, label => sprintf( 'BANK CHARGES CARD TRANSACTIONS %d TXNS', 40 + $m ) },
            { kind => 'charges', date => "$month-26", amount => -3.50, label => "BANK CHARGES PAPER STATEMENT $mm" },
            { kind => 'charges', date => "$month-29", amount => -2.10 - $m / 100, label => "BANK CHARGES INTEREST $mm" };
        push @lines, { kind => 'rent', date => "$month-01", amount => -1200.00, label => "STANDING ORDER RENT UNIT 4 $mm" };
        push @lines, { kind => 'insurance', date => "$month-15", amount => -85.50, label => sprintf( 'DIRECT DEBIT AXA INSURANCE POLICY %d', 770000 + $m ) };
        # customer payments quoting invoice numbers
        # (eight quote the invoice number and name the partner; two are anonymous, so no matching engine finds them)
        for my $i ( 1 .. 10 ) {
            my $cust = $s->{partner}{ 1 + $i % 3 };
            my $day = sprintf '%02d', 2 + $i * 2;
            my $inv = $s->invoice( $cust, "$month-01", 80 + 17 * $i + $m );
            push @lines, $i <= 8
                ? { kind => 'payment', date => "$month-$day", amount => $inv->{total}, label => "PAYMENT $inv->{number} THANK YOU", partner => $cust, invoice => $inv }
                : { kind => 'payment', date => "$month-$day", amount => $inv->{total}, label => sprintf( 'FASTER PAYMENT REF %d%d', $m, $i ), invoice => $inv };
        }
        $s->{lines}{$m} = \@lines;
        next if $m == 9;
        $s->create_lines($m);
    }
    return $s;
}

sub invoice ($s, $partner, $date, $price) {
    my $o = $s->{odoo};
    my $id = $o->model('account.move')->create( { move_type => 'out_invoice', partner_id => $partner, journal_id => $s->{sale_journal}, invoice_date => $date,
        invoice_line_ids => [ [ 0, 0, { name => "OOM recon $s->{stamp} line", quantity => 1, price_unit => $price } ] ] } );
    $s->note( 'account.move', $id );
    $o->execute_kw( 'account.move', 'action_post', [ [$id] ] );
    my $mv = $o->model('account.move')->read_one( $id, [ 'name', 'amount_total' ] );
    my $item = $o->model('account.move.line')->search_read( [ [ 'move_id', '=', $id ], [ 'account_id.account_type', '=', 'asset_receivable' ] ], ['id'] )->[0]{id};
    return { id => $id, number => $mv->{name}, total => $mv->{amount_total} + 0, item => $item, partner => $partner };
}

# the statement lines of a month, made through the client (months 7 and 8) so they exist before the history is read
sub create_lines ($s, $m) {
    my $o = $s->{odoo};
    for my $l ( @{ $s->{lines}{$m} } ) {
        $l->{id} = $s->note( 'account.bank.statement.line', $o->model('account.bank.statement.line')->create( $s->line_vals($l) ) );
    }
    return;
}

sub line_vals ($s, $l) {
    return { journal_id => $s->{journal}, date => $l->{date}, payment_ref => $l->{label}, amount => 0 + sprintf( '%.2f', $l->{amount} ), ( $l->{partner} ? ( partner_id => $l->{partner} ) : () ) };
}

# the records core.import takes for a month
sub import_records ($s, $m) {
    return [ map { { payment_ref => $_->{label}, date => $_->{date}, amount => 0 + sprintf( '%.2f', $_->{amount} ), journal_id => $s->{journal}, ( $_->{partner} ? ( partner_id => $_->{partner} ) : () ) } } @{ $s->{lines}{$m} } ];
}

# imports a month through core.import (so the module that applies models, if any, sees the lines created); records the ids made
sub import_month ($s, $m) {
    my ( $plan, $res ) = $s->go( 'core.import', model => 'account.bank.statement.line', key => [ 'payment_ref', 'date' ], records => $s->import_records($m), lookup => { journal_id => 'id', partner_id => 'id' } );
    my %by = map { ( $_->{label} . '|' . $_->{date} ) => $_ } @{ $s->{lines}{$m} };
    my $ids = $s->{odoo}->model('account.bank.statement.line')->search_read( [ [ 'journal_id', '=', $s->{journal} ], [ 'date', '>=', sprintf( '2026-%02d-01', $m ) ], [ 'date', '<=', sprintf( '2026-%02d-%02d', $m, $m == 9 ? 30 : 31 ) ] ], [ 'id', 'payment_ref', 'date' ] );
    for my $r (@$ids) {
        my $l = $by{ $r->{payment_ref} . '|' . $r->{date} } or next;
        $l->{id} = $r->{id};
        $s->note( 'account.bank.statement.line', $r->{id} );
    }
    return ( $plan, $res );
}

# the rows recon.apply is given to reconcile a month as an accountant would. $exception: a charges line sent to sundry expenses
sub accountant_rows ($s, $m, %o) {
    my @rows;
    my $exception_done = 0;
    for my $l ( @{ $s->{lines}{$m} } ) {
        next if !$l->{id};
        if    ( $l->{kind} eq 'card' )      { push @rows, { line => $l->{id}, account => $s->{acct}{1}, label => 'Card processor settlement' } }
        elsif ( $l->{kind} eq 'charges' ) {
            if ( $o{exception} && !$exception_done && $l->{label} =~ /INTEREST/ ) { $exception_done = 1; push @rows, { line => $l->{id}, account => $s->{acct}{5}, label => 'Sundry' }; next }
            push @rows, { line => $l->{id}, account => $s->{acct}{2}, label => 'Bank charges' };
        }
        elsif ( $l->{kind} eq 'rent' )      { push @rows, { line => $l->{id}, account => $s->{acct}{3}, label => 'Rent' } }
        elsif ( $l->{kind} eq 'insurance' ) { push @rows, { line => $l->{id}, account => $s->{acct}{4}, label => 'Insurance' } }
        elsif ( $l->{kind} eq 'payment' )   { push @rows, { line => $l->{id}, items => "$l->{invoice}{item}" } }
    }
    return \@rows;
}

# a counterparty: a customer with invoices, a payment that settles one and a payment that settles part of another, and two invoices open.
# Returns the partner and, by name, the invoices and payments with the amounts Odoo gave them (a sale tax makes 100 into 115 on a demo 16).
sub counterparty ($s) {
    my $o = $s->{odoo};
    my $st = $s->{stamp};
    my $p = $s->note( 'res.partner', $o->model('res.partner')->create( { name => "OOM recon $st counterparty", email => "cp.$st\@example.invalid" } ) );
    my %x = ( partner => $p );
    $x{inv1} = $s->invoice( $p, '2026-06-10', 200 );
    $x{inv2} = $s->invoice( $p, '2026-07-05', 300 );
    $x{inv3} = $s->invoice( $p, '2026-08-02', 150 );
    $x{inv4} = $s->invoice( $p, '2026-09-01', 80 );
    $x{pay1} = $s->payment( $p, '2026-06-20', $x{inv1}{total} );
    $x{pay2} = $s->payment( $p, '2026-07-20', 120 );
    $s->go( 'account.reconcile', lines => [ $x{pay1}{item}, $x{inv1}{item} ] );
    $s->go( 'account.reconcile', lines => [ $x{pay2}{item}, $x{inv2}{item} ] );
    $s->{cp} = \%x;
    return \%x;
}

sub payment ($s, $partner, $date, $amount) {
    my $o = $s->{odoo};
    my $id = $o->model('account.payment')->create( { payment_type => 'inbound', partner_type => 'customer', partner_id => $partner, amount => $amount, journal_id => $s->{journal}, date => $date } );
    $s->note( 'account.payment', $id );
    $o->execute_kw( 'account.payment', 'action_post', [ [$id] ] );
    my $mv = $o->model('account.payment')->read_one( $id, [ 'move_id', 'name' ] );
    my $item = $o->model('account.move.line')->search_read( [ [ 'move_id', '=', $mv->{move_id}[0] ], [ 'account_id.account_type', '=', 'asset_receivable' ] ], ['id'] )->[0]{id};
    return { id => $id, number => $mv->{name}, item => $item, total => $amount };
}

# the statement lines of the fixture still unreconciled
sub unreconciled ($s) {
    return { map { $_ => 1 } @{ $s->{odoo}->model('account.bank.statement.line')->search( [ [ 'journal_id', '=', $s->{journal} ], [ 'is_reconciled', '=', $F ] ] ) } };
}

# everything the stamp made, found by name, for a cleanup after a run that died: the journal, partners, accounts, models and what hangs on them
sub adopt ($s) {
    my $o  = $s->{odoo};
    my $st = $s->{stamp};
    my $m  = $s->{made};
    my %seen;
    my $add = sub ($model, @ids) { push @{ $m->{$model} }, grep { !$seen{"$model $_"}++ } @ids };
    $add->( 'account.journal', @{ $o->model('account.journal')->search( [ [ 'name', 'like', "OOM recon $st" ] ] ) } );
    $add->( 'res.partner', @{ $o->model('res.partner')->search( [ [ 'name', 'like', "OOM recon $st" ] ], context => { active_test => $F } ) } );
    $add->( 'account.account', @{ $o->model('account.account')->search( [ [ 'name', 'like', " $st" ] ] ) } );
    $add->( 'account.reconcile.model', @{ $o->model('account.reconcile.model')->search( [ [ 'name', 'like', " $st" ] ], context => { active_test => $F } ) } );
    $add->( 'account.bank.statement.line', @{ $o->model('account.bank.statement.line')->search( [ [ 'journal_id', 'in', $m->{'account.journal'} ] ] ) } ) if @{ $m->{'account.journal'} };
    $add->( 'account.move', @{ $o->model('account.move')->search( [ [ 'partner_id', 'in', $m->{'res.partner'} ], [ 'move_type', '!=', 'entry' ] ] ) } ) if @{ $m->{'res.partner'} };
    $add->( 'account.payment', @{ $o->model('account.payment')->search( [ [ 'partner_id', 'in', $m->{'res.partner'} ] ] ) } ) if @{ $m->{'res.partner'} };
    return $s;
}

# ---- cleanup ----------------------------------------------------------------------------------------------------

sub gone ($s, $model, $id) { return !@{ $s->{odoo}->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) } }

# removes everything the stamp made; returns what is left
sub cleanup ($s) {
    my $o = $s->{odoo};
    my @left;
    local $@;
    eval { $s->adopt };
    my $m = $s->{made};
    # reconciliations first: the statement lines are put back through OOM, then everything that points at the entries goes
    my @lines = grep { !$s->gone( 'account.bank.statement.line', $_ ) } @{ $m->{'account.bank.statement.line'} };
    if (@lines) {
        my $rec = eval { $o->model('account.bank.statement.line')->search( [ [ 'id', 'in', \@lines ], [ 'is_reconciled', '=', $T ] ] ) } // [];
        if (@$rec) {
            eval { $s->go( 'account.statement_undo', lines => $rec ) };
            eval { $o->execute_kw( 'account.bank.statement.line', 'action_undo_reconciliation', [$rec] ) } if @{ $o->model('account.bank.statement.line')->search( [ [ 'id', 'in', $rec ], [ 'is_reconciled', '=', $T ] ] ) };
        }
    }
    my $items = eval { $o->model('account.move.line')->search( [ [ 'partner_id', 'in', $m->{'res.partner'} ], [ 'reconciled', '=', $T ] ] ) } // [];
    eval { $o->execute_kw( 'account.move.line', 'remove_move_reconcile', [$items] ) } if @$items;
    for my $id ( reverse @{ $m->{'account.bank.statement.line'} } ) {
        next if $s->gone( 'account.bank.statement.line', $id );
        eval { $o->model('account.bank.statement.line')->unlink( [$id] ) };
        push @left, "account.bank.statement.line $id" if !$s->gone( 'account.bank.statement.line', $id );
    }
    for my $id ( reverse @{ $m->{'account.payment'} } ) {
        next if $s->gone( 'account.payment', $id );
        eval { $o->execute_kw( 'account.payment', 'action_draft', [ [$id] ] ) };
        eval { $o->execute_kw( 'account.payment', 'action_cancel', [ [$id] ] ) };
        eval { $o->model('account.payment')->unlink( [$id] ) };
        push @left, "account.payment $id" if !$s->gone( 'account.payment', $id );
    }
    for my $id ( reverse @{ $m->{'account.move'} } ) {
        next if $s->gone( 'account.move', $id );
        eval { $o->execute_kw( 'account.move', 'button_draft', [ [$id] ] ) };
        eval { $o->execute_kw( 'account.move', 'button_cancel', [ [$id] ] ) };
        eval { $o->model('account.move')->unlink( [$id] ) };
        push @left, "account.move $id" if !$s->gone( 'account.move', $id );
    }
    for my $id ( reverse @{ $m->{'account.reconcile.model'} } ) {
        next if $s->gone( 'account.reconcile.model', $id );
        eval { $o->model('account.reconcile.model')->unlink( [$id] ) };
        push @left, "account.reconcile.model $id" if !$s->gone( 'account.reconcile.model', $id );
    }
    for my $id ( reverse @{ $m->{'account.journal'} } ) {
        next if $s->gone( 'account.journal', $id );
        my $acct = eval { $o->model('account.journal')->read_one( $id, ['default_account_id'] )->{default_account_id} };
        eval { $o->model('account.journal')->unlink( [$id] ) };
        push @left, "account.journal $id" if !$s->gone( 'account.journal', $id );
        push @{ $m->{'account.account'} }, $acct->[0] if ref $acct eq 'ARRAY' && $s->gone( 'account.journal', $id );
    }
    for my $id ( reverse @{ $m->{'account.account'} } ) {
        next if $s->gone( 'account.account', $id );
        eval { $o->model('account.account')->unlink( [$id] ) };
        push @left, "account.account $id" if !$s->gone( 'account.account', $id );
    }
    for my $id ( reverse @{ $m->{'res.partner'} } ) {
        next if $s->gone( 'res.partner', $id );
        eval { $o->model('res.partner')->unlink( [$id] ) };
        if ( !$s->gone( 'res.partner', $id ) ) {
            eval { $o->model('res.partner')->write( [$id], { active => $F } ) };
            push @left, "res.partner $id (archived)";
        }
    }
    return \@left;
}

1;
