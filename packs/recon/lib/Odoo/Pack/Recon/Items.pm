package Odoo::Pack::Recon::Items;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Recon::Common;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::Items - a partner's receivable and payable items, and what each is matched with

=head1 DESCRIPTION

Not an operation: the read behind C<recon.partner_items> and C<recon.partner_compare>. The items are the posted journal items of the
partner on receivable and/or payable accounts, dated in the range. The opening balance is the sum of the partner's items dated before
the range, read as a grouped read (C<core.group>, Odoo's C<read_group>); the running balance is that opening balance plus each item in
date order. With a currency, the amounts are the items' C<amount_currency> in that currency (only items in it are read); without one, the company currency's C<balance>.

An item's matching: its group (see L<Odoo::Pack::Recon::Common/matching_groups>: the full reconcile, or the partials that join items), the other items in the group,
and its partials with amount and date. Whether an item was open as at the end date counts only the partials dated (C<max_date>, the later of the two items' dates) on or before
it: a partial made later does not settle it.

=cut

sub scope () {
    return Odoo::Pack::Recon::Common::scope(
        Odoo::Pack::Recon::Common::S_ITEMS(), Odoo::Pack::Recon::Common::S_PARTIALS(), Odoo::Pack::Recon::Common::S_DOCS(),
        { 'res.partner' => ['search_read'], 'res.currency' => ['search_read'], 'account.move.line' => ['search_count'] },
        Odoo::Ops::Pack->needs( 'core.group', model => 'account.move.line' )->{read},
    );
}

my @FIELDS = qw(id date date_maturity move_id ref name debit credit balance amount_currency currency_id amount_residual amount_residual_currency reconciled
    matching_number full_reconcile_id account_id payment_id journal_id);

# a date plus nothing: the day today in the run's clock
sub today ($class, $op) {
    my @t = gmtime( $op->ctx->now );
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

sub fetch ($class, $op, %o) {
    my $C   = 'Odoo::Pack::Recon::Common';
    my $who = $op->op_name;
    my $bad = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "$who: $why", fix => "oom-ops describe $who lists the parameters" ) };
    my $series = $C->need($op);
    my $kind = $o{kind} // 'both';
    $bad->('kind is receivable, payable or both') if $kind !~ /\A(?:receivable|payable|both)\z/;
    for my $d (qw(date_from date_to)) { $bad->("$d must be YYYY-MM-DD") if defined $o{$d} && $o{$d} !~ /\A\d{4}-\d{2}-\d{2}\z/ }
    my $to   = $o{date_to} // $class->today($op);
    my $from = $o{date_from};
    $bad->('date_from is after date_to') if defined $from && $from gt $to;
    my $p = $C->by_ids( $op, 'res.partner', [ $o{partner} ], [qw(id name)] )->[0]
        or Odoo::Error->throw( kind => 'refused', code => 'unknown-partner', message => "$who: there is no partner $o{partner}", fix => 'give the id of a partner' );
    my $cur;
    if ( defined $o{currency} && length $o{currency} ) {
        $cur = $op->client->model('res.currency')->search_read( [ [ 'name', '=', uc $o{currency} ] ], [qw(id name)], limit => 1 )->[0]
            or Odoo::Error->throw( kind => 'refused', code => 'unknown-currency', message => "$who: there is no active currency " . uc $o{currency}, fix => 'give the currency code, such as EUR' );
    }
    my @types = $kind eq 'receivable' ? ('asset_receivable') : $kind eq 'payable' ? ('liability_payable') : ( 'asset_receivable', 'liability_payable' );
    my @base = ( [ 'partner_id', '=', $p->{id} ], [ 'parent_state', '=', 'posted' ], [ 'account_id.account_type', 'in', \@types ] );
    push @base, [ 'currency_id', '=', $cur->{id} ] if $cur;
    my $field = $cur ? 'amount_currency' : 'balance';

    my $opening = 0;
    if ( defined $from ) {
        my $g = Odoo::Ops::Pack->group( $op, model => 'account.move.line', domain => [ @base, [ 'date', '<', $from ] ], groupby => 'partner_id', fields => "$field:sum", limit => 5 );
        $opening += num( $_->{$field} ) for @{ $g->{rows} };
    }
    my @dom = ( @base, ( defined $from ? ( [ 'date', '>=', $from ] ) : () ), [ 'date', '<=', $to ] );
    my $max = $o{max_items} // 5000;
    my $total = $op->client->model('account.move.line')->count( \@dom );
    my $rows = $C->all_rows( $op, 'account.move.line', \@dom, \@FIELDS, order => 'date, id', max => $max );
    my $acct = @$rows ? $C->by_ids( $op, 'account.account', [ uniq( map { idof( $_->{account_id} ) } @$rows ) ], [qw(id code name account_type)] ) : [];
    my %acct = map { $_->{id} => $_ } @$acct;

    my $groups = $C->matching_groups( $op, $rows );
    my %have = map { $_->{id} => $_ } @$rows;
    my @outside = grep { !$have{$_} } uniq( map { @{ $_->{items} } } values %{ $groups->{group} } );
    my $out_rows = @outside ? $C->by_ids( $op, 'account.move.line', \@outside, [qw(id date move_id balance amount_currency partner_id)] ) : [];
    my %oth = map { $_->{id} => $_ } @$out_rows;
    my $item_info = sub ($id) {
        my $r = $have{$id} // $oth{$id} // {};
        return { item => $id, number => text( labelof( $r->{move_id} ) ), date => text( $r->{date} ), balance => money( $cur ? $r->{amount_currency} : $r->{balance} ) };
    };
    my %part_by_item;
    for my $pr ( values %{ $groups->{partials} } ) {
        my ( $d, $c ) = ( idof( $pr->{debit_move_id} ), idof( $pr->{credit_move_id} ) );
        push @{ $part_by_item{$d} }, [ $pr, 'debit' ]  if defined $d;
        push @{ $part_by_item{$c} }, [ $pr, 'credit' ] if defined $c;
    }

    my $running = $opening;
    my ( @out, $sum_d, $sum_c, $open_n, $open_amt );
    $sum_d = $sum_c = $open_amt = $open_n = 0;
    for my $r (@$rows) {
        my $bal = $cur ? num( $r->{amount_currency} ) : num( $r->{balance} );
        my ( $debit, $credit ) = $cur ? ( $bal > 0 ? ( $bal, 0 ) : ( 0, -$bal ) ) : ( num( $r->{debit} ), num( $r->{credit} ) );
        $running += $bal;
        $sum_d += $debit;
        $sum_c += $credit;
        my $key = $groups->{key_of}{ $r->{id} };
        my $g   = defined $key ? $groups->{group}{$key} : undef;
        my @pv;
        my $settled = 0;
        for my $pair ( sort { $a->[0]{id} <=> $b->[0]{id} } @{ $part_by_item{ $r->{id} } // [] } ) {
            my ( $pr, $role ) = @$pair;
            my $amt = $cur ? num( $pr->{ $role eq 'debit' ? 'debit_amount_currency' : 'credit_amount_currency' } ) : num( $pr->{amount} );
            my $other = $role eq 'debit' ? idof( $pr->{credit_move_id} ) : idof( $pr->{debit_move_id} );
            my $date = text( $pr->{max_date} );
            my $counts = $date ne '' && $date le $to ? 1 : 0;
            $settled += $amt if $counts;
            push @pv, { id => $pr->{id}, amount => money($amt), date => $date, with => $item_info->($other), role => $role, counted_at_end => bool($counts) };
        }
        my $res_end = $bal > 0 ? $bal - $settled : $bal + $settled;
        my $open = abs($res_end) >= 5e-3 ? 1 : 0;
        $open_n += $open;
        $open_amt += $res_end if $open;
        my $a = $acct{ idof( $r->{account_id} ) // 0 } // {};
        push @out, {
            item => $r->{id}, date => text( $r->{date} ), due => text( $r->{date_maturity} ), number => text( labelof( $r->{move_id} ) ), reference => text( $r->{ref} ), label => text( $r->{name} ),
            kind => ( $a->{account_type} // '' ) eq 'liability_payable' ? 'payable' : 'receivable', account => idof( $r->{account_id} ), journal => idof( $r->{journal_id} ),
            payment => idof( $r->{payment_id} ), currency => text( labelof( $r->{currency_id} ) ), amount_currency => money( $r->{amount_currency} ),
            debit => money($debit), credit => money($credit), balance => money($bal), running_balance => money($running),
            residual => money( $cur ? $r->{amount_residual_currency} : $r->{amount_residual} ), reconciled => bool( $r->{reconciled} ),
            open_at_end => bool($open), residual_at_end => money($res_end),
            matching => {
                key => $key, raw => ( text( $r->{matching_number} ) ne '' ? text( $r->{matching_number} ) : undef ), full_reconcile => idof( $r->{full_reconcile_id} ),
                group_items => $g ? [ map { $item_info->($_) } grep { $_ != $r->{id} } @{ $g->{items} } ] : [], partials => \@pv,
            },
        };
    }
    my @groups = map { my $k = $_; my $g = $groups->{group}{$k}; +{ key => $k, full_reconcile => $g->{full}, items => [ map { $item_info->($_) } @{ $g->{items} } ], partials => [ map { $_->{id} } @{ $g->{partials} } ] } }
        sort keys %{ $groups->{group} };
    return {
        series => 0 + $series, partner => { id => $p->{id}, name => text( $p->{name} ) }, kind => $kind, date_from => $from, date_to => $to, currency => $cur ? $cur->{name} : undef,
        basis => $cur ? "amounts in $cur->{name} (amount_currency); only items in that currency" : 'company currency (balance); an item in another currency shows its own currency and amount_currency',
        opening_balance => money($opening), closing_balance => money($running), debit => money($sum_d), credit => money($sum_c),
        count => scalar @out, items_in_range => 0 + $total, truncated => bool( $total > @out ),
        open => { count => 0 + $open_n, amount => money($open_amt) }, rows => \@out, groups => \@groups,
    };
}

1;
