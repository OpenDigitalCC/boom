package Odoo::Pack::Credit::Items;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text num id_of round date open_items scope need currencies items module_installed);

=head1 NAME

Odoo::Pack::Credit::Items - credit.items: one customer's open receivable items

=head1 DESCRIPTION

The open receivable items of one customer as at a date, oldest due first: for each its entry, dates, age and days past
due, the original amount, what has been paid and what is left (in the item's currency and the company's), the payments
applied (Odoo's C<invoice_payments_widget>) and the invoice PDF that can be sent. The totals per currency are Odoo's
C<core.group> sums over the whole customer, not over the page. See F<packs/credit/README.md>.

=cut

sub op_name ($class) { 'credit.items' }
sub summary ($class) { 'One customer\'s open receivable items with age, due date, residual, payments applied and the invoice PDF' }
sub params ($class) {
    return {
        partner => { type => 'int', required => 1, help => 'the customer (res.partner id)' },
        as_at   => { type => 'str', help => 'the date ages are counted at, YYYY-MM-DD (default today)' },
        limit   => { type => 'int', default => 200, help => 'items in the answer (1-500)' },
        offset  => { type => 'int', default => 0, help => 'items to skip, oldest due first' },
    };
}
sub read_scope ($class) {
    return scope(
        need( 'core.group', model => 'account.move.line' )->{read},
        need( 'core.read', model => 'account.move.line', total => 1 )->{read},
        need( 'core.read', model => 'account.move' )->{read},
        need( 'core.read', model => 'res.partner' )->{read},
        { 'res.currency' => ['search_read'], 'ir.attachment' => ['search_read'], 'ir.module.module' => ['search_read'] },
    );
}
sub fields ($class) {
    return [
        { name => 'partner',  meaning => 'the customer: id and name' },
        { name => 'as_at',    meaning => 'the date the ages are counted at' },
        { name => 'balance',  meaning => 'the customer\'s receivable balance (Odoo\'s credit), in the company currency' },
        { name => 'totals',   meaning => 'per currency: residual (all open items) and overdue (those past due), over the whole customer' },
        { name => 'total',    meaning => 'open items in all, count the ones in this answer' },
        { name => 'more',     meaning => '1 when items follow this page' },
        { name => 'rows',     meaning => 'the items, oldest due first' },
    ];
}

sub report ($self) {
    my $who = $self->op_name;
    my $pid = $self->param('partner');
    my $as_at = date( $who, 'as_at', $self->param('as_at') );
    my ( $limit, $offset ) = ( $self->param('limit'), $self->param('offset') // 0 );
    Odoo::Error->throw( kind => 'usage', message => "$who: limit is 1 to 500 items and offset 0 or more" ) if $limit < 1 || $limit > 500 || $offset < 0;
    my $pr = Odoo::Ops::Pack->page( $self, model => 'res.partner', ids => [$pid], fields => 'name,credit', limit => 1, archived => 1 );
    Odoo::Error->throw( kind => 'refused', code => 'unknown-partner', message => "$who: no res.partner has id $pid", fix => 'give the id of a customer on the instance' ) if !@{ $pr->{rows} };
    my $p = $pr->{rows}[0];
    my @dom = open_items( $as_at, $pid );

    my $got = Odoo::Ops::Pack->page( $self, model => 'account.move.line', domain => \@dom, fields => $Odoo::Pack::Credit::Common::LINE_FIELDS,
        order => 'date_maturity, id', limit => $limit, offset => $offset, total => 1 );
    my $rows = items( $self, $got->{rows}, $as_at, payments => 1, pdf => 1 );

    my $tot = Odoo::Ops::Pack->group( $self, model => 'account.move.line', domain => \@dom, groupby => 'currency_id', fields => 'amount_residual_currency:sum', limit => 100 );
    my $due = Odoo::Ops::Pack->group( $self, model => 'account.move.line', domain => [ @dom, [ 'date_maturity', '<', $as_at ] ], groupby => 'currency_id', fields => 'amount_residual_currency:sum', limit => 100 );
    my $cur = currencies( $self, map { id_of( $_->{currency_id} ) } @{ $tot->{rows} } );
    my %totals;
    for my $r ( @{ $tot->{rows} } ) {
        my $c = id_of( $r->{currency_id} ) // 0;
        $totals{$c} = { currency => $cur->{$c}{name} // '', residual => round( num( $r->{amount_residual_currency} ), $cur->{$c}{places} // 2 ), overdue => 0 };
    }
    for my $r ( @{ $due->{rows} } ) {
        my $c = id_of( $r->{currency_id} ) // 0;
        $totals{$c}{overdue} = round( num( $r->{amount_residual_currency} ), $cur->{$c}{places} // 2 ) if $totals{$c};
    }
    return {
        partner => { id => 0 + $pid, name => text( $p->{name} ) }, as_at => $as_at, balance => num( $p->{credit} ),
        total => 0 + ( $got->{total} // 0 ), count => scalar @$rows, more => ( $offset + @$rows < ( $got->{total} // 0 ) ? 1 : 0 ),
        totals => [ map { $totals{$_} } sort { $totals{$a}{currency} cmp $totals{$b}{currency} } keys %totals ],
        partner_statement => module_installed( $self, 'partner_statement' ), rows => $rows,
    };
}

1;
