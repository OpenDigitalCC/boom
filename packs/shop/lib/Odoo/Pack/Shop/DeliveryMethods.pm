package Odoo::Pack::Shop::DeliveryMethods;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::DeliveryMethods - shop.delivery_methods: the delivery methods for the basket, with their prices

=head1 DESCRIPTION

The delivery methods Odoo offers for the customer's basket (its delivery address and weight decide) that are published on the
website, each with the price Odoo's delivery wizard reads for it. Nothing is written: the wizard is asked in memory. No basket is
C<count> 0. Setting one is C<shop.delivery>. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.delivery_methods' }
sub summary ($class) { 'The delivery methods available for the basket, with their prices' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        order   => { type => 'int', help => 'the basket (the customer\'s own draft quotation); default their current basket' },
        website => { type => 'int', help => 'the website; default the first' },
        access_token => { type => 'str', help => 'a guest\'s basket: the order\'s access token (shop.guest_basket gave it), for a request as the visitor login, in place of the customer\'s own; with order' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( 'basket', 'price', 'visitor', { 'choose.delivery.carrier' => ['onchange'], 'delivery.carrier' => ['read'] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'one row per delivery method' } ] }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $o = $C->target( $self, $self->param('order'), $self->param('access_token') );
    return { count => 0, rows => [], live => 1 } if !$o;
    my $rows = $C->carriers( $self, $o->{id} );
    return { count => scalar @$rows, order => $o->{id}, rows => $rows, currency => $C->currency( $self, Odoo::Pack::Shop::Common::id_of( $o->{currency_id} ) ), live => 1 };
}

1;
