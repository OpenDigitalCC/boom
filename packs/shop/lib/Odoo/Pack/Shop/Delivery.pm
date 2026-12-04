package Odoo::Pack::Shop::Delivery;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Delivery - shop.delivery: set the basket's delivery method in one call

=head1 DESCRIPTION

Sets one of the delivery methods C<shop.delivery_methods> lists on the customer's basket, with Odoo's own wizard and its steps
inside this operation: the wizard's price is read (as the wizard's form reads it), the wizard is made with that price, and its
C<button_confirm> adds the delivery line at that price, replacing an earlier one. A method Odoo does not offer for the basket is
C<refused/carrier-unavailable>. The price is read again when the change is applied and the line is made at the price Odoo then
gives; the result says both. There is no revert. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.delivery' }
sub summary ($class) { 'Set the basket\'s delivery method (Odoo\'s delivery wizard, in one call)' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        carrier => { type => 'int', required => 1, help => 'the delivery.carrier id (one shop.delivery_methods lists)' },
        order   => { type => 'int', help => 'the basket (the customer\'s own draft quotation); default their current basket' },
        website => { type => 'int', help => 'the website; default the first' },
        access_token => { type => 'str', help => 'a guest\'s basket: the order\'s access token (shop.guest_basket gave it), for a request as the visitor login, in place of the customer\'s own; with order' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( 'basket', 'price', 'visitor', { 'choose.delivery.carrier' => ['onchange'], 'delivery.carrier' => ['read'] } );
}
sub write_scope ($class) { { 'choose.delivery.carrier' => [ 'create', 'button_confirm', 'onchange' ] } }
sub buckets ($class) { [ { name => 'delivery', meaning => 'the delivery method is set and its line is added to the basket at the price Odoo\'s wizard reads' } ] }

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $o = $C->target( $self, $self->param('order'), $self->param('access_token') );
    Odoo::Error->throw( kind => 'refused', code => 'no-basket', message => 'the customer has no basket to set a delivery method on', fix => 'make the basket first (shop.basket_from or shop.line)' ) if !$o;
    my ($car) = grep { $_->{carrier} == $self->param('carrier') } @{ $C->carriers( $self, $o->{id} ) };
    Odoo::Error->throw( kind => 'refused', code => 'carrier-unavailable', message => 'delivery method ' . $self->param('carrier') . ' is not available for this basket',
        fix => 'shop.delivery_methods lists the methods Odoo offers for it' ) if !$car;
    my $plan = $self->new_plan( $C->plan_args($self) );
    $plan->add( bucket => 'delivery', action => 'custom', kind => 'delivery', handler => 'shop.delivery', model => 'sale.order', id => $o->{id}, key => "order:$o->{id}",
        vals => { carrier_id => $car->{carrier}, price => $car->{price} }, before => { state => 'draft' },
        calls => [ [ 'choose.delivery.carrier', 'onchange' ], [ 'choose.delivery.carrier', 'create' ], [ 'choose.delivery.carrier', 'button_confirm' ], [ 'choose.delivery.carrier', 'read' ],
            [ 'sale.order.line', 'search_read' ], [ 'sale.order', 'read' ] ],
        line => "set delivery $car->{name} on the basket at $car->{price} (Odoo's wizard)" );
    $plan->note( "delivery $car->{name}: $car->{message}" ) if length $car->{message};
    return $plan;
}

sub apply_custom ($class, $client, $c) {
    my $order = $c->{id};
    my $car   = $c->{vals}{carrier_id};
    my $now   = Odoo::Pack::Shop::Common->delivery_price( $client, $order, $car );
    my $wiz   = $client->model('choose.delivery.carrier')->create( { order_id => $order, carrier_id => $car, delivery_price => $now->{price} }, context => { default_order_id => $order } );
    $client->model('choose.delivery.carrier')->call( 'button_confirm', [ [$wiz] ] );
    my ($o) = @{ $client->model('sale.order')->read( [$order], [qw(carrier_id)] ) };
    my $lines = $client->model('sale.order.line')->search_read( [ [ 'order_id', '=', $order ], [ 'is_delivery', '=', JSON::PP::true ] ], [qw(name price_unit)], order => 'id' );
    my $got = Odoo::Pack::Shop::Common::id_of( $o->{carrier_id} );
    return {
        id => $order, after => { carrier_id => $got },
        returned => { carrier => $car, price => $now->{price}, price_planned => $c->{vals}{price}, lines => [ map { { id => $_->{id}, price_unit => $_->{price_unit} } } @$lines ] },
        created => [ map { { model => 'sale.order.line', id => $_->{id}, name => Odoo::Pack::Shop::Common::text( $_->{name} ) } } @$lines ],
    };
}

1;
