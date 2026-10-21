package Odoo::Pack::Recon::PartnerItems;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Recon::Items;

=head1 NAME

Odoo::Pack::Recon::PartnerItems - recon.partner_items: a partner's receivable and payable items with what each is matched to

=head1 DESCRIPTION

A partner's posted receivable and/or payable items in a date range (and one currency if asked): date, due date, number, reference,
label, debit, credit, balance, running balance from the opening balance (the sum of the items before the range, a grouped read), residual, and the matching of
each item: the group key (the same on 16 and 18), the other items in the group, the partials with amount and date, and whether the item was open as at the end
date (partials dated after it are not counted). See L<Odoo::Pack::Recon::Items>. Nothing is written.

The items are those of the partner's own id; a company's child contacts are other partners.

=cut

sub op_name ($class) { 'recon.partner_items' }
sub summary ($class) { 'A partner\'s receivable and/or payable items in a date range: debit, credit, running balance from the opening balance, residual, and for each item its matching group, partials and whether it was open at the end date' }
sub params ($class) {
    return {
        partner   => { type => 'int',  required => 1, help => 'the partner (id)' },
        kind      => { type => 'str',  default => 'both', help => 'receivable, payable or both' },
        date_from => { type => 'str',  help => 'items dated on or after this day (YYYY-MM-DD); the balance before it is the opening balance' },
        date_to   => { type => 'str',  help => 'items dated on or before this day, and the day "open" is judged at (YYYY-MM-DD; default today)' },
        currency  => { type => 'str',  help => 'a currency code (EUR): only items in it, in its amounts; without one the company currency' },
        max_items => { type => 'int',  default => 5000, help => 'most items read (the answer says when there were more)' },
    };
}
sub read_scope ($class) { return Odoo::Pack::Recon::Items::scope() }
sub fields ($class) {
    return [
        { name => 'partner',  meaning => 'id and name' },
        { name => 'opening_balance', meaning => 'The sum of the partner\'s items before date_from' },
        { name => 'closing_balance', meaning => 'The opening balance plus the items in range' },
        { name => 'count',    meaning => 'Items in the answer' },
        { name => 'open',     meaning => 'count and amount of the items still open as at date_to' },
        { name => 'rows',     meaning => 'One object per item: item, date, due, number, reference, label, kind, account, journal, payment, currency, amount_currency, debit, credit, balance, running_balance, residual, reconciled, open_at_end, residual_at_end, matching (key, raw, full_reconcile, group_items, partials)' },
        { name => 'groups',   meaning => 'One object per matching group: key, full_reconcile, items, partials' },
    ];
}
sub report ($self) {
    return Odoo::Pack::Recon::Items->fetch( $self, map { $_ => $self->param($_) } qw(partner kind date_from date_to currency max_items) );
}

1;
