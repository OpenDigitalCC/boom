package Odoo::Pack::Recon::Apply;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Recon::Common;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::Apply - recon.apply: reconcile statement lines as the caller names

=head1 SYNOPSIS

    oom-ops run recon.apply --conf ops.conf --set 'rows=[{"line":12,"items":"55,56"},{"line":13,"account":601,"label":"Bank charges"},{"line":14,"model":7}]'

=head1 DESCRIPTION

Reconciles chosen unreconciled statement lines as the caller names, one row per line:

=over 4

=item C<items>

journal items (C<account.move.line> ids, comma-separated) to match the line to: an invoice's or a bill's receivable or payable item, a payment's outstanding item. The line's
amount is spread over the items in the order given; an item larger than what is left is reconciled in part (a partial), an item of the other sign (a credit note) is taken whole.

=item C<account>, C<label>, C<amount>, C<taxes>, C<partner>

a write-off item: what is left of the line after the items (or the C<amount> given, which must not be more) goes to this account, with this label, for this partner. With C<taxes> (one tax id) the amount includes the tax: the base item and the tax item are made as Odoo's C<account.tax> C<compute_all> works them out with C<force_price_include>, as a reconciliation model does it.

=item C<model>

a reconciliation model, whose counterpart lines make the write-off items as Odoo's C<_get_write_off_move_lines_dict> allots them (C<percentage> and
C<fixed> lines; the items name the model). Not together with C<account>.

=back

Anything left of the line after both stays on its suspense item, and the line reads as partly reconciled. A line whose entry already has items beyond its liquidity and suspense items
is held (C<has-counterparts>): the operation starts from a line as the bank made it.

The path is named in the plan. With OCA C<account_reconcile_oca> installed on Odoo 16 (and C<via> C<auto> or C<oca>) the line is reconciled through the module's
own reconcile path: the counterparts are written to the line's C<reconcile_data_info> and its C<reconcile_bank_line> runs, so the journal's reconcile mode (edit or keep) is the module's. Otherwise (Odoo 18, 16 without the module, or C<via=community>)
by Odoo's own calls: the statement entry is put back to draft, its suspense item replaced by the counterpart items, posted, and each counterpart item reconciled with its journal item by C<reconcile()>.
If a reconcile fails after the entry was changed, the line is put back to liquidity plus suspense (C<action_undo_reconciliation>) and the failure is reported.

Revert undoes the line's reconciliation (C<action_undo_reconciliation>; on the OCA path C<unreconcile_bank_line>), which puts it back as the bank made it.

Series 16 and 18. Lines or items in a currency other than the entry's liquidity item's are not covered (C<currency> hold).

=cut

sub op_name ($class) { 'recon.apply' }
sub summary ($class) { 'Reconcile statement lines as named: to journal items and/or a write-off (account, label, amount) or a reconciliation model\'s counterpart; the path (OCA or Odoo\'s own reconcile) is named in the plan; revert undoes the reconciliation' }
sub params ($class) {
    return {
        rows => { type => 'rows', required => 1, max => 200, row => {
            line => 'int', items => 'str?', account => 'int?', label => 'str?', amount => 'str?', taxes => 'str?', model => 'int?', partner => 'int?',
        } },
        via => { type => 'str', default => 'auto', help => 'auto (OCA account_reconcile_oca on Odoo 16 when installed, else Odoo\'s own calls), oca or community' },
    };
}
sub buckets ($class) {
    return [ { name => 'reconcile', meaning => 'the statement line is reconciled to the items and write-off named; the plan says the path and what is left on suspense' } ];
}
sub holds ($class) {
    return [
        { name => 'unknown-line',       meaning => 'no statement line has that id' },
        { name => 'already-reconciled', meaning => 'the line is already reconciled' },
        { name => 'has-counterparts',   meaning => 'the line\'s entry already holds items beyond liquidity and suspense (a partly reconciled line); undo it first' },
        { name => 'no-suspense',        meaning => 'the line\'s entry has no single suspense item to replace' },
        { name => 'nothing-named',      meaning => 'the row names no item, account or model' },
        { name => 'unknown-item',       meaning => 'no journal item has an id the row names' },
        { name => 'item-unavailable',   meaning => 'an item is reconciled, not posted, on an account that does not allow reconciliation, or has nothing left' },
        { name => 'bad-account',        meaning => 'the write-off account does not exist or is the line\'s own liquidity or suspense account' },
        { name => 'unknown-model',      meaning => 'no reconciliation model has that id' },
        { name => 'model-unsupported',  meaning => 'the model has no line, or a line Odoo works out from the statement line (percentage of the line, amount read from its label)' },
        { name => 'account-and-model',  meaning => 'a row names a write-off account and a model: one or the other' },
        { name => 'no-remainder',       meaning => 'nothing is left of the line after the items, so there is nothing to write off' },
        { name => 'amount-over',        meaning => 'the write-off amount is more than what is left of the line, or its sign is wrong' },
        { name => 'currency',           meaning => 'the line, its items or the write-off are in a currency other than the entry\'s own; not covered' },
        { name => 'unknown-tax',        meaning => 'no tax has an id the row names' },
        { name => 'taxes',              meaning => 'taxes need a write-off account, and one tax when the amount includes its tax' },
        { name => 'overlap',            meaning => 'two rows name the same line, or the same item' },
    ];
}
sub read_scope ($class) {
    return Odoo::Pack::Recon::Common::scope( Odoo::Pack::Recon::Common::S_LINES(), Odoo::Pack::Recon::Common::S_ITEMS(), Odoo::Pack::Recon::Common::S_PARTIALS(),
        Odoo::Pack::Recon::Common::S_MODELS(), { 'account.move' => ['read'], 'res.partner' => ['search_read'], 'account.tax' => [qw(search_read compute_all)] } );
}
sub write_scope ($class) {
    return {
        'account.bank.statement.line' => [qw(write reconcile_bank_line unreconcile_bank_line action_undo_reconciliation)],
        'account.move'      => [qw(button_draft write action_post)],
        'account.move.line' => ['reconcile'],
    };
}

my $CENT = 100;
sub _c ($x) { return int( ( $x * $CENT ) + ( $x < 0 ? -0.5 : 0.5 ) ) }
sub _m ($c) { return 0 + sprintf( '%.2f', $c / $CENT ) }
sub _f ($c) { return sprintf( '%.2f', $c / $CENT ) }

# the plan --------------------------------------------------------------------------------------------------------------

sub plan ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my $rows   = $self->param('rows');
    my $via    = $self->param('via');
    Odoo::Error->throw( kind => 'usage', message => "recon.apply: via is auto, oca or community, not '$via'", fix => 'oom-ops describe recon.apply lists the parameters' ) if $via !~ /\A(?:auto|oca|community)\z/;
    my $app = $C->appliers($self);
    my ( $path, $plan_note_unknown );
    if ( $via eq 'oca' ) {
        Odoo::Error->throw( kind => 'refused', code => 'oca-missing', message => $series == 16 ? 'recon.apply via oca: account_reconcile_oca is not installed on this server' : "recon.apply via oca: account_reconcile_oca is not available for Odoo $series",
            fix => 'use via=community or via=auto' ) if $series != 16 || ( defined $app->{oca} && !$app->{oca} );
        $path = 'oca';
    }
    else { $path = $via eq 'auto' && $series == 16 && $app->{oca} ? 'oca' : 'community' }
    $plan_note_unknown = $app->{applies} eq 'unknown' ? ' (the installed modules cannot be read by this login, so auto takes Odoo\'s own calls; via=oca forces the module\'s)' : '';
    my $plan = $self->new_plan( input_count => scalar @$rows );
    $plan->note( $path eq 'oca'
        ? "path: OCA account_reconcile_oca " . ( $app->{oca_version} // '' ) . ": each line is reconciled through the module's own reconcile_bank_line (its reconcile mode decides whether the entry is edited or kept)"
        : "path: Odoo's own calls: the statement entry is put back to draft, its suspense item replaced by the counterparts, posted, and each counterpart reconciled with its item by reconcile()"
            . ( $app->{enterprise} ? '; account_accountant is installed and its screen is not probed with this path' : '' ) . ( $plan_note_unknown // '' ) );
    my %seen_line;
    my %seen_item;
    my $n = 0;
    for my $r (@$rows) {
        $n++;
        $self->_row( $plan, $n, $r, $series, $path, \%seen_line, \%seen_item );
    }
    return $plan;
}

sub _hold ($plan, $bucket, $key, $reason) { $plan->add( bucket => $bucket, action => 'hold', key => $key, reason => $reason ); return }

sub _row ($self, $plan, $n, $r, $series, $path, $seen_line, $seen_item) {
    my $C   = 'Odoo::Pack::Recon::Common';
    my $key = "recon.apply:line $r->{line}";
    my $bad = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "recon.apply: row $n: $why", fix => 'oom-ops describe recon.apply lists the parameters' ) };
    $bad->('line must be a statement line id above 0') if $r->{line} < 1;
    my @item_ids;
    if ( defined $r->{items} && length $r->{items} ) {
        for my $x ( split /\s*,\s*/, $r->{items} ) {
            $bad->("items are journal item ids (whole numbers), got '$x'") if $x !~ /\A[1-9]\d*\z/;
            push @item_ids, 0 + $x;
        }
    }
    @item_ids = uniq(@item_ids);
    if ( defined $r->{amount} && length $r->{amount} ) { $bad->("amount is a number, got '$r->{amount}'") if $r->{amount} !~ /\A-?\d+(?:\.\d+)?\z/ }
    return _hold( $plan, 'overlap', $key, "line $r->{line} is named by an earlier row" ) if $seen_line->{ $r->{line} }++;
    my @dup = grep { $seen_item->{$_}++ } @item_ids;
    return _hold( $plan, 'overlap', $key, 'item ' . join( ', ', @dup ) . ' is named by an earlier row' ) if @dup;
    return _hold( $plan, 'nothing-named', $key, 'the row names no item, no write-off account and no model' ) if !@item_ids && !defined $r->{account} && !defined $r->{model};
    return _hold( $plan, 'account-and-model', $key, 'the row names a write-off account and a model: give one' ) if defined $r->{account} && defined $r->{model};
    my @tax_ids;
    if ( defined $r->{taxes} && length $r->{taxes} ) {
        for my $x ( split /\s*,\s*/, $r->{taxes} ) {
            $bad->("taxes are account.tax ids (whole numbers), got '$x'") if $x !~ /\A[1-9]\d*\z/;
            push @tax_ids, 0 + $x;
        }
        @tax_ids = uniq(@tax_ids);
        return _hold( $plan, 'taxes', $key, 'taxes are the tax of a write-off account; the row names none' ) if !defined $r->{account};
        return _hold( $plan, 'taxes', $key, 'a write-off amount that includes its tax is worked out by Odoo for one tax: give one tax' ) if @tax_ids > 1;
    }

    my $st = $C->by_ids( $self, 'account.bank.statement.line', [ $r->{line} ], [ $C->st_fields($series) ] )->[0]
        or return _hold( $plan, 'unknown-line', $key, "no statement line has id $r->{line}" );
    my $row = $C->st_row( $st, $series );
    return _hold( $plan, 'already-reconciled', $key, "statement line $r->{line} ($row->{label}) is already reconciled" ) if $row->{reconciled};
    return _hold( $plan, 'currency', $key, "statement line $r->{line} has a foreign currency ($row->{currency}); only entries in the journal's own currency are covered" ) if idof( $st->{foreign_currency_id} );
    my $aj = $C->journal_accounts( $self, [ $row->{journal} ] )->{ $row->{journal} };
    my $entry = $C->items_of_moves( $self, [ $row->{move} ] )->{ $row->{move} } // [];
    my $sp = $C->split_items( $entry, $aj );
    return _hold( $plan, 'has-counterparts', $key, "statement line $r->{line} already has " . ( @{ $sp->{other} } + @{ $sp->{tax} } ) . ' counterpart item(s) on its entry; undo its reconciliation first (account.statement_undo)' )
        if @{ $sp->{other} } || @{ $sp->{tax} };
    return _hold( $plan, 'no-suspense', $key, "the entry of statement line $r->{line} holds " . scalar( @{ $sp->{suspense} } ) . ' suspense item(s), not one' ) if @{ $sp->{suspense} } != 1 || @{ $sp->{liquidity} } != 1;
    my ( $liq, $susp ) = ( $sp->{liquidity}[0], $sp->{suspense}[0] );
    my $cur = idof( $liq->{currency_id} // $susp->{currency_id} );   # the entry's currency, as its liquidity item carries it

    # the items named
    my @items;
    if (@item_ids) {
        my $found = $C->by_ids( $self, 'account.move.line', \@item_ids, [ $C->ml_fields, 'parent_state', 'company_id' ] );
        my %f = map { $_->{id} => $_ } @$found;
        my @gone = grep { !$f{$_} } @item_ids;
        return _hold( $plan, 'unknown-item', $key, 'no journal item has id ' . join( ', ', @gone ) ) if @gone;
        my $accts = $C->by_ids( $self, 'account.account', [ uniq( map { idof( $_->{account_id} ) } @$found ) ], [qw(id code name reconcile account_type)] );
        my %ac = map { $_->{id} => $_ } @$accts;
        my @why;
        for my $id (@item_ids) {
            my $l = $f{$id};
            my $a = $ac{ idof( $l->{account_id} ) // 0 } // {};
            my $name = "journal item $id" . ( labelof( $l->{move_id} ) ? ' (' . labelof( $l->{move_id} ) . ')' : '' );
            push @why, "$name: You can only reconcile posted entries." if ( $l->{parent_state} // '' ) ne 'posted';
            push @why, "$name: You are trying to reconcile some entries that are already reconciled." if $l->{reconciled};
            push @why, "$name: Account " . text( $a->{code} ) . ' ' . text( $a->{name} ) . ' does not allow reconciliation. First change the configuration of this account to allow it.'
                if !$a->{reconcile} && ( $a->{account_type} // '' ) !~ /\A(?:asset_cash|liability_credit_card)\z/;
            push @why, "$name has nothing left to reconcile (residual 0)" if !$l->{reconciled} && is_zero( $l->{amount_residual} );
            return _hold( $plan, 'currency', $key, "$name is in a currency other than the entry's" ) if ( idof( $l->{currency_id} ) // 0 ) != ( $cur // 0 );
        }
        return _hold( $plan, 'item-unavailable', $key, join( '; ', @why ) ) if @why;
        @items = map { $f{$_} } @item_ids;
    }

    # the write-off
    my ( $wo_account, $wo_model, @wo_lines );
    if ( defined $r->{account} ) {
        my $a = $C->by_ids( $self, 'account.account', [ $r->{account} ], [qw(id code name)] )->[0];
        return _hold( $plan, 'bad-account', $key, "no account has id $r->{account}" ) if !$a;
        return _hold( $plan, 'bad-account', $key, "account $a->{code} is the liquidity or suspense account of the line's journal" ) if grep { defined && $_ == $a->{id} } $aj->{liquidity}, $aj->{suspense};
        $wo_account = $a;
    }
    if ( defined $r->{model} ) {
        $wo_model = $C->model_view( $self, $series, $r->{model} ) or return _hold( $plan, 'unknown-model', $key, "no reconciliation model has id $r->{model}" );
        return _hold( $plan, 'model-unsupported', $key, "model $r->{model} has no counterpart line" ) if !@{ $wo_model->{line_ids} };
    }

    # the allocation, in cents. Q is what the counterpart items must still add up to (minus the statement amount)
    my $amount = _c( $row->{amount} );
    my $q = -$amount;
    my @cps;
    for my $l (@items) {
        my $res = _c( $l->{amount_residual} );
        my $b = -$res;
        if ( $q == 0 ) { return _hold( $plan, 'amount-over', $key, 'journal item ' . $l->{id} . ' has nothing of the statement line left to take: the items before it use the whole amount' ) }
        if ( ( $b > 0 ) == ( $q > 0 ) && abs($b) > abs($q) ) { $b = $q }
        push @cps, { kind => 'match', item => $l->{id}, number => text( labelof( $l->{move_id} ) ), account => idof( $l->{account_id} ), account_name => text( labelof( $l->{account_id} ) ),
            partner => idof( $l->{partner_id} ), label => text( $l->{name} ) || $row->{label}, balance => $b, residual => $res, after => $res + $b, full => ( $res + $b == 0 ? 1 : 0 ) };
        $q -= $b;
    }
    my @wos;
    my $sign0 = $q < 0 ? -1 : 1;
    if ($wo_account) {
        my $w;
        if ( defined $r->{amount} && length $r->{amount} ) {
            $w = _c( abs $r->{amount} ) * ( $q < 0 ? -1 : 1 );
            return _hold( $plan, 'no-remainder', $key, 'nothing is left of the line after the items, so there is nothing to write off' ) if $q == 0;
            return _hold( $plan, 'amount-over', $key, "the write-off $r->{amount} is more than the " . _f( abs $q ) . ' left of the line' ) if abs($w) > abs($q);
        }
        else { $w = $q }
        if ( $w != 0 ) {
            my $got = $self->_writeoff_items( account => $wo_account->{id}, account_name => "$wo_account->{code} $wo_account->{name}", partner => $r->{partner} // $row->{partner},
                label => ( defined $r->{label} && length $r->{label} ? $r->{label} : $row->{label} ), balance => $w, taxes => \@tax_ids, force => 1 );
            return _hold( $plan, $got->{hold}[0], $key, $got->{hold}[1] ) if $got->{hold};
            push @wos, @{ $got->{items} };
            $q -= $got->{total};
        }
        elsif ( $q == 0 ) { return _hold( $plan, 'no-remainder', $key, 'nothing is left of the line after the items, so there is nothing to write off' ) }
    }
    if ($wo_model) {
        my $p = $C->proposal( $wo_model, -_m($q) );
        return _hold( $plan, 'model-unsupported', $key, "model $r->{model}: $p->{unsupported}" ) if $p->{unsupported};
        return _hold( $plan, 'no-remainder', $key, 'nothing is left of the line after the items, so the model makes no item' ) if !@{ $p->{lines} };
        for my $pl ( @{ $p->{lines} } ) {
            my $acct = $C->accounts( $self, [ $pl->{account} ] )->{ $pl->{account} } // {};
            my $got = $self->_writeoff_items( account => $pl->{account}, account_name => text( $acct->{code} ) . ' ' . text( $acct->{name} ), partner => $r->{partner} // $row->{partner},
                label => length $pl->{label} ? $pl->{label} : $row->{label}, balance => _c( $pl->{amount} ), taxes => $pl->{taxes}, force => $pl->{force_tax_included} ? 1 : 0,
                model => $r->{model}, model_line => $pl->{line} );
            return _hold( $plan, $got->{hold}[0] eq 'taxes' ? 'model-unsupported' : $got->{hold}[0], $key, "model $r->{model}: $got->{hold}[1]" ) if $got->{hold};
            push @wos, @{ $got->{items} };
            $q -= $got->{total};
        }
        return _hold( $plan, 'amount-over', $key, "model $r->{model} makes more than the " . _f( abs( -$amount ) ) . ' to be counterparted (its items and their tax are past what is left)' ) if $q != 0 && ( $q < 0 ? -1 : 1 ) != $sign0;
    }
    my $left = $q;
    my $words = join '; ', ( map { sprintf( 'match %s (item %d): take %s of %s', $_->{number} || "item $_->{item}", $_->{item}, _f( abs $_->{balance} ), _f( abs $_->{residual} ) ) . ( $_->{full} ? ' (cleared)' : ' (a partial: ' . _f( abs $_->{after} ) . ' stays open)' ) } @cps ),
        ( map { $_->{kind} eq 'tax' ? sprintf( 'tax %s to %s (%s)', _f( abs $_->{balance} ), $_->{account_name}, $_->{tax_name} ) : sprintf( 'write off %s to %s%s', _f( abs $_->{balance} ), $_->{account_name}, $_->{model} ? " (model $_->{model})" : '' ) } @wos ),
        ( $left ? 'leave ' . _f( abs $left ) . ' on the suspense item' : 'nothing left on suspense' );
    $plan->add(
        bucket => 'reconcile', action => 'custom', handler => $self->op_name, kind => 'apply', key => $key, model => 'account.bank.statement.line', id => $r->{line},
        calls => _calls($path),
        vals => {
            line => $r->{line}, move => $row->{move}, path => $path, series => $series, journal => $row->{journal}, amount => _m($amount), label => $row->{label},
            liquidity_item => $liq->{id}, suspense_item => $susp->{id}, suspense_balance => _c( $susp->{balance} ), suspense_account => idof( $susp->{account_id} ),
            currency => $cur, counterparts => \@cps, writeoffs => \@wos, left => $left, entry_items => [ map { $_->{id} } @$entry ],
            snapshot => { map { $_->{item} => $_->{residual} } @cps },
        },
        line => "reconcile statement line $r->{line} ($row->{label}, " . $row->{amount} . ") by $path: $words",
        reason => "statement line $r->{line}: $words",
    );
    return;
}

# the items a write-off of $o{balance} (cents) makes: one, or with taxes the base item and Odoo's own tax items (account.tax compute_all, with
# force_price_include when the balance includes its tax, as the reconcile model does it). Answers { items, total } or { hold => [ bucket, reason ] }
sub _writeoff_items ($self, %o) {
    my $C = 'Odoo::Pack::Recon::Common';
    my @taxes = @{ $o{taxes} // [] };
    my %base = ( kind => 'writeoff', account => $o{account}, account_name => $o{account_name}, partner => $o{partner}, label => $o{label}, model => $o{model}, model_line => $o{model_line} );
    return { items => [ { %base, balance => $o{balance} } ], total => $o{balance} } if !@taxes;
    my $found = $self->client->model('account.tax')->search_read( [ [ 'id', 'in', \@taxes ] ], [qw(id name type_tax_use)] );
    my %t = map { $_->{id} => $_ } @$found;
    my @gone = grep { !$t{$_} } @taxes;
    return { hold => [ 'unknown-tax', 'no tax has id ' . join( ', ', @gone ) ] } if @gone;
    return { hold => [ 'taxes', 'a write-off amount that includes its tax is worked out by Odoo for one tax; the model line has several' ] } if $o{force} && @taxes > 1;
    my $bal = $o{balance} / $CENT;
    my $type = $t{ $taxes[0] }{type_tax_use} // '';
    my $refund = ( $type eq 'sale' && $bal < 0 ) || ( $type eq 'purchase' && $bal > 0 ) ? JSON::PP::true : JSON::PP::false;
    my $res = $self->client->execute_kw( 'account.tax', 'compute_all', [ $o{force} ? [ $taxes[0] ] : \@taxes, $bal, undef, 1.0, undef, undef, $refund ], { context => $o{force} ? { force_price_include => JSON::PP::true } : {} } );
    my @trs = grep { _c( $_->{amount} ) != 0 } @{ ref $res eq 'HASH' ? $res->{taxes} // [] : [] };
    my $accts = $C->accounts( $self, [ grep { $_ } map { $_->{account_id} } @trs ] );
    my ( @items, $tax_total );
    $tax_total = 0;
    for my $tr (@trs) {
        my $acct = $tr->{account_id} ? $accts->{ $tr->{account_id} } : undef;
        my $amt = _c( $tr->{amount} );
        push @items, { kind => 'tax', account => $acct ? $acct->{id} : $o{account}, account_name => $acct ? "$acct->{code} $acct->{name}" : $o{account_name},
            partner => $o{partner}, label => join( ' ', grep { length } $o{label}, text( $tr->{name} ) ), balance => $amt, repartition => ( $tr->{tax_repartition_line_id} || undef ),
            tags => [ @{ $tr->{tag_ids} // [] } ], tax_ids => [ @{ $tr->{tax_ids} // [] } ], tax => $tr->{id}, tax_name => text( $tr->{name} ), model => $o{model} };
        $tax_total += $amt;
    }
    return { items => [ { %base, balance => $o{force} ? $o{balance} - $tax_total : $o{balance}, taxes => \@taxes, tags => [ @{ ref $res eq 'HASH' ? $res->{base_tags} // [] : [] } ] }, @items ],
        total => $o{force} ? $o{balance} : $o{balance} + $tax_total };
}

sub _calls ($path) {
    return [
        [ 'account.bank.statement.line', 'read' ], [ 'account.move.line', 'read' ], [ 'account.move.line', 'search_read' ], [ 'account.partial.reconcile', 'search_read' ],
        $path eq 'oca' ? ( [ 'account.bank.statement.line', 'write' ], [ 'account.bank.statement.line', 'reconcile_bank_line' ] )
                       : ( [ 'account.move', 'button_draft' ], [ 'account.move', 'write' ], [ 'account.move', 'action_post' ], [ 'account.move.line', 'reconcile' ], [ 'account.bank.statement.line', 'action_undo_reconciliation' ] ),
    ];
}
sub _undo_calls ($path) {
    return [ [ 'account.bank.statement.line', 'read' ], [ 'account.move.line', 'read' ],
        $path eq 'oca' ? [ 'account.bank.statement.line', 'unreconcile_bank_line' ] : [ 'account.bank.statement.line', 'action_undo_reconciliation' ] ];
}

# the apply --------------------------------------------------------------------------------------------------------------

sub apply_custom ($class, $client, $c) {
    my $kind = $c->{kind} // '';
    return $class->_apply_undo( $client, $c ) if $kind eq 'undo';
    Odoo::Error->throw( kind => 'usage', message => "recon.apply cannot apply kind '$kind'" ) if $kind ne 'apply';
    my $v = $c->{vals};
    my $line = $v->{line};
    my $st = $client->model('account.bank.statement.line')->read( [$line], [qw(is_reconciled amount_residual move_id amount)] )->[0]
        or Odoo::Error->throw( kind => 'refused', code => 'stale', message => "recon.apply: statement line $line is gone since the plan was made", fix => 'plan it again' );
    my @stale;
    push @stale, "statement line $line is reconciled now" if $st->{is_reconciled};
    my $now = $client->model('account.move.line')->read( [ map { $_->{item} } @{ $v->{counterparts} } ], [qw(id amount_residual reconciled)] );
    my %now = map { $_->{id} => $_ } @$now;
    for my $cp ( @{ $v->{counterparts} } ) {
        my $n = $now{ $cp->{item} };
        if    ( !$n ) { push @stale, "journal item $cp->{item} is gone" }
        elsif ( $n->{reconciled} || _c( $n->{amount_residual} ) != $cp->{residual} ) { push @stale, "journal item $cp->{item}: residual " . _m( $cp->{residual} ) . ' -> ' . _m( _c( $n->{amount_residual} ) ) . ( $n->{reconciled} ? ' (reconciled)' : '' ) }
    }
    my $entry = $client->model('account.move.line')->search_read( [ [ 'move_id', '=', $v->{move} ] ], [qw(id)], order => 'id' );
    push @stale, 'the entry of the statement line has other items now' if join( ',', map { $_->{id} } @$entry ) ne join( ',', @{ $v->{entry_items} } );
    Odoo::Error->throw( kind => 'refused', code => 'stale', message => 'recon.apply: ' . join( '; ', @stale ) . ' since the plan was made', fix => 'plan it again: oom-ops run recon.apply with the same rows' ) if @stale;

    my $max = max_partial($client);
    my @made;
    if ( $v->{path} eq 'oca' ) { @made = $class->_via_oca( $client, $v ) }
    else                       { @made = $class->_via_community( $client, $v ) }
    my $after = $class->_read_back( $client, $v, $max, \@made );
    my $ok = $after->{verified};
    delete $after->{verified};
    return { id => undef, returned => $after, after => $ok ? { is_reconciled => $after->{line}{is_reconciled}, residual => $after->{line}{residual} } : undef };
}

sub max_partial ($client) {
    my $r = $client->model('account.partial.reconcile')->search_read( [], ['id'], order => 'id desc', limit => 1 );
    return @$r ? $r->[0]{id} : 0;
}

sub _vals_for ($cp) {
    my $b = $cp->{balance};
    my %tax = ( $cp->{kind} // '' ) eq 'writeoff' && @{ $cp->{taxes} // [] } ? ( tax_ids => [ [ 6, 0, $cp->{taxes} ] ], tax_tag_ids => [ [ 6, 0, $cp->{tags} // [] ] ] )
        : ( $cp->{kind} // '' ) eq 'tax' ? ( tax_repartition_line_id => $cp->{repartition}, tax_tag_ids => [ [ 6, 0, $cp->{tags} // [] ] ], ( @{ $cp->{tax_ids} // [] } ? ( tax_ids => [ [ 6, 0, $cp->{tax_ids} ] ] ) : () ) )
        : ();
    return { %tax, name => $cp->{label}, account_id => $cp->{account}, ( $cp->{partner} ? ( partner_id => $cp->{partner} ) : () ), ( $cp->{model} ? ( reconcile_model_id => $cp->{model} ) : () ), debit => $b > 0 ? _m($b) : 0, credit => $b < 0 ? _m( -$b ) : 0 };
}

sub _via_community ($class, $client, $v) {
    my $move = $v->{move};
    my @specs = ( @{ $v->{counterparts} }, @{ $v->{writeoffs} } );
    my @cmd;
    if ( $v->{left} == 0 ) { push @cmd, [ 2, $v->{suspense_item}, 0 ] }
    else {
        my $b = $v->{left};
        push @cmd, [ 1, $v->{suspense_item}, { debit => $b > 0 ? _m($b) : 0, credit => $b < 0 ? _m( -$b ) : 0 } ];
    }
    push @cmd, map { [ 0, 0, _vals_for($_) ] } @specs;
    my %old = map { $_ => 1 } @{ $v->{entry_items} };
    $client->execute_kw( 'account.move', 'button_draft', [ [$move] ] );
    my $ok = eval {
        $client->execute_kw( 'account.move', 'write', [ [$move], { line_ids => \@cmd } ] );
        $client->execute_kw( 'account.move', 'action_post', [ [$move] ] );
        1;
    };
    if ( !$ok ) {
        my $err = $@;
        # the entry is as it was: back to posted so the line is not left in draft
        eval { $client->execute_kw( 'account.move', 'action_post', [ [$move] ] ) };
        die $err;
    }
    my $now = $client->model('account.move.line')->search_read( [ [ 'move_id', '=', $move ] ], [qw(id account_id balance partner_id)], order => 'id' );
    my @new = grep { !$old{ $_->{id} } } @$now;
    my %used;
    my @ids;
    for my $s (@specs) {
        my ($hit) = grep { !$used{ $_->{id} } && ( idof( $_->{account_id} ) // 0 ) == $s->{account} && abs( _c( $_->{balance} ) - $s->{balance} ) <= 1 } @new;
        Odoo::Error->throw( kind => 'fault', message => "recon.apply: the entry of statement line $v->{line} was changed but the item for account $s->{account_name} cannot be found; the entry is as Odoo left it" ) if !$hit;
        $used{ $hit->{id} } = 1;
        $s->{made} = $hit->{id};
        push @ids, $hit->{id};
    }
    for my $cp ( @{ $v->{counterparts} } ) {
        my $done = eval { $client->execute_kw( 'account.move.line', 'reconcile', [ [ $cp->{made}, $cp->{item} ] ] ); 1 };
        if ( !$done ) {
            my $err = $@;
            my $msg = ref $err && $err->can('message') ? $err->message : "$err";
            eval { $client->execute_kw( 'account.bank.statement.line', 'action_undo_reconciliation', [ [ $v->{line} ] ] ) };
            Odoo::Error->throw( kind => 'fault', message => "recon.apply: Odoo refused to reconcile journal item $cp->{item} with the counterpart made for statement line $v->{line}: $msg. The line was put back to liquidity plus suspense." );
        }
    }
    return @ids;
}

sub _via_oca ($class, $client, $v) {
    my $cur = $v->{currency};
    my @data;
    my @cps = ( @{ $v->{counterparts} }, @{ $v->{writeoffs} } );
    for my $s (@cps) {
        my $b = $s->{balance};
        my ( $debit, $credit ) = ( $b > 0 ? _m($b) : 0, $b < 0 ? _m( -$b ) : 0 );
        push @data, {
            id => JSON::PP::false, kind => 'other', account_id => [ $s->{account}, $s->{account_name} ], partner_id => $s->{partner} ? [ $s->{partner}, '' ] : JSON::PP::false,
            name => $s->{label}, amount => _m($b), debit => $debit, credit => $credit, currency_id => $cur, line_currency_id => $cur, currency_amount => _m($b),
            tax_ids => [], tax_tag_ids => [], analytic_distribution => JSON::PP::false, date => JSON::PP::false,
            ( ( $s->{kind} // '' ) eq 'writeoff' && @{ $s->{taxes} // [] } ? ( tax_ids => [ [ 6, 0, $s->{taxes} ] ], tax_tag_ids => [ [ 6, 0, $s->{tags} // [] ] ] ) : () ),
            ( ( $s->{kind} // '' ) eq 'tax' ? ( tax_repartition_line_id => $s->{repartition}, tax_tag_ids => [ [ 6, 0, $s->{tags} // [] ] ], tax_ids => [ [ 6, 0, $s->{tax_ids} // [] ] ] ) : () ),
            ( $s->{kind} eq 'match' ? ( counterpart_line_ids => [ $s->{item} ] ) : () ),
            ( $s->{model} ? ( reconcile_model_id => $s->{model} ) : () ),
        };
    }
    if ( $v->{left} != 0 ) {
        my $b = $v->{left};
        push @data, { id => JSON::PP::false, kind => 'suspense', account_id => [ $v->{suspense_account}, '' ], partner_id => JSON::PP::false, name => $v->{label}, amount => _m($b),
            debit => $b > 0 ? _m($b) : 0, credit => $b < 0 ? _m( -$b ) : 0, currency_id => $cur, line_currency_id => $cur, currency_amount => _m($b), tax_ids => [], tax_tag_ids => [] };
    }
    my $info = { data => \@data, counterparts => [ map { $_->{item} } @{ $v->{counterparts} } ], can_reconcile => ( $v->{left} == 0 ? JSON::PP::true : JSON::PP::false ), manual_reference => JSON::PP::false, reconcile_auxiliary_id => scalar(@data) + 1 };
    $client->execute_kw( 'account.bank.statement.line', 'write', [ [ $v->{line} ], { reconcile_data_info => $info } ] );
    my $done = eval { $client->execute_kw( 'account.bank.statement.line', 'reconcile_bank_line', [ [ $v->{line} ] ] ); 1 };
    if ( !$done ) {
        my $err = $@;
        my $msg = ref $err && $err->can('message') ? $err->message : "$err";
        eval { $client->execute_kw( 'account.bank.statement.line', 'write', [ [ $v->{line} ], { reconcile_data => JSON::PP::false } ] ) };
        Odoo::Error->throw( kind => 'fault', message => "recon.apply: account_reconcile_oca refused statement line $v->{line}: $msg" );
    }
    my $now = $client->model('account.move.line')->search_read( [ [ 'move_id', '=', $v->{move} ] ], [qw(id)], order => 'id' );
    my %old = map { $_ => 1 } @{ $v->{entry_items} };
    return map { $_->{id} } grep { !$old{ $_->{id} } } @$now;
}

# what Odoo holds now: the line, the items, the partials made
sub _read_back ($class, $client, $v, $max, $made) {
    my $st = $client->model('account.bank.statement.line')->read( [ $v->{line} ], [qw(is_reconciled amount_residual move_id)] )->[0];
    my @item_ids = map { $_->{item} } @{ $v->{counterparts} };
    my $items = @item_ids ? $client->model('account.move.line')->read( \@item_ids, [qw(id reconciled amount_residual matching_number full_reconcile_id)] ) : [];
    my @all = ( @item_ids, @$made );
    my $parts = @all ? $client->model('account.partial.reconcile')->search_read( [ '&', [ 'id', '>', $max ], '|', [ 'debit_move_id', 'in', \@all ], [ 'credit_move_id', 'in', \@all ] ],
        [qw(id debit_move_id credit_move_id amount max_date full_reconcile_id)], order => 'id' ) : [];
    my %now = map { $_->{id} => $_ } @$items;
    my $verified = 1;
    for my $cp ( @{ $v->{counterparts} } ) {
        my $n = $now{ $cp->{item} } or do { $verified = 0; next };
        $verified = 0 if abs( _c( $n->{amount_residual} ) - $cp->{after} ) > 1;
    }
    my $res = _c( $st->{amount_residual} );
    $verified = 0 if $v->{left} == 0 ? !$st->{is_reconciled} : ( $st->{is_reconciled} || abs( abs($res) - abs( $v->{left} ) ) > 1 );
    return {
        verified => $verified, path => $v->{path},
        line => { id => $v->{line}, is_reconciled => $st->{is_reconciled} ? JSON::PP::true : JSON::PP::false, residual => _m($res) },
        outcome => $st->{is_reconciled} ? 'reconciled' : @$parts ? 'partial' : 'unchanged',
        counterparts => [ sort { $a <=> $b } @$made ],
        items => [ map { +{ id => $_->{id}, reconciled => $_->{reconciled} ? JSON::PP::true : JSON::PP::false, residual => _m( _c( $_->{amount_residual} ) ),
            matching_number => ( $_->{matching_number} ? "$_->{matching_number}" : undef ), full_reconcile_id => idof( $_->{full_reconcile_id} ) } } sort { $a->{id} <=> $b->{id} } @$items ],
        partials => [ map { +{ id => $_->{id}, debit => idof( $_->{debit_move_id} ), credit => idof( $_->{credit_move_id} ), amount => money( $_->{amount} ), date => text( $_->{max_date} ) } } @$parts ],
        left => _m( abs $v->{left} ),
    };
}

# the undo -----------------------------------------------------------------------------------------------------------------

sub undo_custom ($class, $entry) {
    return ( undef, "$entry->{handler} cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'apply';
    my $v = $entry->{vals};
    my $r = ref $entry->{returned} eq 'HASH' ? $entry->{returned} : {};
    return ( undef, "recon.apply left statement line $v->{line} unreconciled, so there is nothing to undo" ) if !ref $r->{line} || ( $r->{outcome} // '' ) eq 'unchanged';
    return {
        action => 'custom', handler => 'recon.apply', kind => 'undo', bucket => 'undo-reconcile', model => 'account.bank.statement.line', id => $v->{line},
        key => "undo:recon.apply:line $v->{line}", calls => _undo_calls( $v->{path} ),
        vals => { line => $v->{line}, move => $v->{move}, path => $v->{path}, series => $v->{series}, items => [ map { $_->{item} } @{ $v->{counterparts} } ] },
        line => "undo the reconciliation of statement line $v->{line} (" . ( $v->{path} eq 'oca' ? 'unreconcile_bank_line' : 'action_undo_reconciliation' ) . "): its counterpart items are removed and it reads liquidity plus suspense again",
        reason => "the reconciliation recon.apply made for statement line $v->{line} is undone",
    };
}

sub _apply_undo ($class, $client, $c) {
    my $v = $c->{vals};
    my $st = $client->model('account.bank.statement.line')->read( [ $v->{line} ], [qw(is_reconciled amount_residual)] )->[0]
        or Odoo::Error->throw( kind => 'refused', code => 'stale', message => "recon.apply: statement line $v->{line} is gone", fix => 'nothing to undo' );
    $client->execute_kw( 'account.bank.statement.line', $v->{path} eq 'oca' ? 'unreconcile_bank_line' : 'action_undo_reconciliation', [ [ $v->{line} ] ] );
    my $now = $client->model('account.bank.statement.line')->read( [ $v->{line} ], [qw(is_reconciled amount_residual)] )->[0];
    my $items = @{ $v->{items} } ? $client->model('account.move.line')->read( $v->{items}, [qw(id reconciled amount_residual)] ) : [];
    my $ok = !$now->{is_reconciled};
    return { id => undef, returned => { line => { id => $v->{line}, is_reconciled => $now->{is_reconciled} ? JSON::PP::true : JSON::PP::false, residual => money( $now->{amount_residual} ) },
        items => [ map { +{ id => $_->{id}, reconciled => $_->{reconciled} ? JSON::PP::true : JSON::PP::false, residual => money( $_->{amount_residual} ) } } @$items ] },
        after => $ok ? { is_reconciled => JSON::PP::false } : undef };
}

1;
