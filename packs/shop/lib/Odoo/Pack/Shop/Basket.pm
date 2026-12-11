package Odoo::Pack::Shop::Basket;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Basket - shop.basket: the customer's current basket

=head1 DESCRIPTION

The person's newest draft quotation of the shop's website for their own partner, with its lines (price, band and
whether each can still be ordered), the addresses, the delivery method, the totals and the credit warning Odoo computes on a
draft order (reported, never acted on), and its C<version>, the value C<pay.payable> gives for the same order (L<Odoo::Ops::OrderVersion>). None is C<count> 0. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.basket' }
sub summary ($class) { 'The customer\'s current basket: their newest draft website quotation, or none' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        website => { type => 'int', help => 'the website; default the first' },
        order   => { type => 'int', help => 'with access_token: the guest\'s basket (the order the token is of)' },
        access_token => { type => 'str', help => 'a guest\'s basket: the order\'s access token (shop.guest_basket gave it), for a request as the visitor login, in place of the customer\'s own; with order' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( qw(stock basket price visitor), { 'res.partner' => ['read'] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'the basket as one row, with its lines' } ] }

sub view ($class, $op, $o) {
    my $C = 'Odoo::Pack::Shop::Common';
    my $lines = $C->lines( $op, $o->{id} );
    my $st = $C->stock( $op, [ grep { $_ } map { $_->{variant} } grep { !$_->{is_delivery} } @$lines ] );
    for my $l (@$lines) {
        my $s = $l->{is_delivery} ? undef : $st->{ $l->{variant} };
        $l->{band} = $s ? $s->{band} : undef;
        $l->{orderable} = $s ? $s->{orderable} : 1;
        $l->{reason} = $s && $s->{reason} ? $s->{reason} : '';
    }
    my $n = 0;
    $n += $_->{quantity} for grep { !$_->{is_delivery} } @$lines;
    return {
        order => $o->{id}, name => Odoo::Pack::Shop::Common::text( $o->{name} ), state => $o->{state}, quantity => $n, version => $C->version( $op, $o ),
        invoice_address => $C->address( $op, Odoo::Pack::Shop::Common::id_of( $o->{partner_invoice_id} ) ), delivery_address => $C->address( $op, Odoo::Pack::Shop::Common::id_of( $o->{partner_shipping_id} ) ),
        pricelist => Odoo::Pack::Shop::Common::name_of( $o->{pricelist_id} ), carrier => Odoo::Pack::Shop::Common::id_of( $o->{carrier_id} ) ? { id => Odoo::Pack::Shop::Common::id_of( $o->{carrier_id} ), name => Odoo::Pack::Shop::Common::name_of( $o->{carrier_id} ) } : undef,
        amount_untaxed => Odoo::Pack::Shop::Common::num( $o->{amount_untaxed} ), amount_tax => Odoo::Pack::Shop::Common::num( $o->{amount_tax} ), amount_delivery => Odoo::Pack::Shop::Common::num( $o->{amount_delivery} ), amount_total => Odoo::Pack::Shop::Common::num( $o->{amount_total} ),
        credit_warning => Odoo::Pack::Shop::Common::text( $o->{partner_credit_warning} ), currency => $C->currency( $op, Odoo::Pack::Shop::Common::id_of( $o->{currency_id} ) ),
        lines => $lines,
    };
}

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $token = $self->param('access_token');
    Odoo::Error->throw( kind => 'usage', message => 'shop.basket: order goes with access_token and means nothing without it', fix => 'omit order for the customer\'s current basket' )
        if defined $self->param('order') && !defined $token;
    my $o = defined $token ? $C->target( $self, $self->param('order'), $token ) : $C->basket($self);
    return { count => 0, rows => [], live => 1 } if !$o;
    return { count => 1, rows => [ $self->view( $self, $o ) ], live => 1 };
}

1;
