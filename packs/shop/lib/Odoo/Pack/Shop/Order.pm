package Odoo::Pack::Shop::Order;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Order - shop.order: one of the customer's own orders, with lines, delivery state and invoices

=head1 DESCRIPTION

One order as the customer sees it, read as the customer: Odoo's record rules decide, so an order that is not theirs (or that
is not there) is C<count> 0 and says nothing of whose it is. The lines, the delivery state and the invoices (name, state,
payment state, total) are Odoo's. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.order' }
sub summary ($class) { 'One of the customer\'s own orders: lines, delivery state, invoices (as the customer)' }
sub acts_for ($class) { 1 }
sub params ($class) { { order => { type => 'int', required => 1, help => 'the sale.order id' } } }
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( { 'sale.order' => ['read'], 'sale.order.line' => ['search_read'], 'account.move' => ['read'] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'the order as one row, with its lines and invoices' } ] }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $cl = $self->client;
    my $o = eval { ( @{ $cl->model('sale.order')->read( [ $self->param('order') ], [qw(name state date_order amount_untaxed amount_tax amount_total currency_id delivery_status invoice_status invoice_ids order_line carrier_id)] ) } )[0] };
    if ( my $e = $@ ) {
        die $e if !( ref $e && $e->can('is_missing') && $e->is_missing ) && !( ref $e && ( $e->fault_category // '' ) =~ /\A(?:access|missing)\z/ );
        return { count => 0, rows => [], live => 1 };
    }
    return { count => 0, rows => [], live => 1 } if !$o;
    my $lines = $cl->model('sale.order.line')->search_read( [ [ 'order_id', '=', $o->{id} ] ], [ Odoo::Pack::Shop::Common->line_fields, 'qty_delivered' ], order => 'sequence, id' );
    my @inv = @{ $o->{invoice_ids} // [] };
    my $invs = @inv ? $cl->model('account.move')->read( \@inv, [qw(name state payment_state amount_total invoice_date move_type)] ) : [];
    return { count => 1, live => 1, rows => [ {
        order => $o->{id}, name => Odoo::Pack::Shop::Common::text( $o->{name} ), state => $o->{state}, date => Odoo::Pack::Shop::Common::text( $o->{date_order} ),
        amount_untaxed => Odoo::Pack::Shop::Common::num( $o->{amount_untaxed} ), amount_tax => Odoo::Pack::Shop::Common::num( $o->{amount_tax} ), amount_total => Odoo::Pack::Shop::Common::num( $o->{amount_total} ),
        currency => Odoo::Pack::Shop::Common::name_of( $o->{currency_id} ) // '', delivery_status => Odoo::Pack::Shop::Common::text( $o->{delivery_status} ),
        invoice_status => Odoo::Pack::Shop::Common::text( $o->{invoice_status} ), carrier => Odoo::Pack::Shop::Common::name_of( $o->{carrier_id} ),
        lines => [ map { +{
            id => $_->{id}, variant => Odoo::Pack::Shop::Common::id_of( $_->{product_id} ), name => Odoo::Pack::Shop::Common::text( $_->{name} ), quantity => Odoo::Pack::Shop::Common::num( $_->{product_uom_qty} ),
            delivered => Odoo::Pack::Shop::Common::num( $_->{qty_delivered} ), uom => Odoo::Pack::Shop::Common::name_of( $_->{product_uom} ) // '', price_unit => Odoo::Pack::Shop::Common::num( $_->{price_unit} ),
            price_subtotal => Odoo::Pack::Shop::Common::num( $_->{price_subtotal} ), price_total => Odoo::Pack::Shop::Common::num( $_->{price_total} ), is_delivery => Odoo::Pack::Shop::Common::flag( $_->{is_delivery} ),
        } } grep { !Odoo::Pack::Shop::Common::text( $_->{display_type} ) } @$lines ],
        invoices => [ map { +{ id => $_->{id}, name => Odoo::Pack::Shop::Common::text( $_->{name} ), state => $_->{state}, payment_state => Odoo::Pack::Shop::Common::text( $_->{payment_state} ),
            amount_total => Odoo::Pack::Shop::Common::num( $_->{amount_total} ), date => Odoo::Pack::Shop::Common::text( $_->{invoice_date} ) } } @$invs ],
    } ] };
}

1;
