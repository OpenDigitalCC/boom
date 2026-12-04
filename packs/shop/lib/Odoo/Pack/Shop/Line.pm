package Odoo::Pack::Shop::Line;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Line - shop.line: set the quantity of a variant on the basket

=head1 DESCRIPTION

Sets the quantity of one variant on the customer's basket: more or less of a line they have, a new line, or C<0> to remove it.
The basket is the one named by C<order> (which C<own> must say is the customer's) or their current basket, and there is a new one
when they have none. The shop's rules are applied here and refused as errors, because they are a customer's one request:
C<refused/no-longer-available>, C<refused/out-of-stock>, C<refused/insufficient-stock> and C<refused/quantity>; removing a
line is never refused. Odoo prices the line when it is made or changed. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.line' }
sub summary ($class) { 'Set a variant\'s quantity on the customer\'s basket (0 removes the line)' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        variant  => { type => 'int', required => 1, help => 'the product.product id' },
        quantity => { type => 'str', required => 1, help => 'the quantity wanted on the basket; 0 removes the line' },
        order    => { type => 'int', help => 'the basket to change (must be the customer\'s own draft quotation); default their current basket' },
        website  => { type => 'int', help => 'the website; default the first' },
        access_token => { type => 'str', help => 'a guest\'s basket: the order\'s access token (shop.guest_basket gave it), for a request as the visitor login, in place of the customer\'s own; with order' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'stock', 'basket', 'visitor' ) }
sub write_scope ($class) { { 'sale.order' => [ 'create', 'action_cancel' ], 'sale.order.line' => [ 'create', 'write', 'unlink' ] } }
sub buckets ($class) {
    return [
        { name => 'basket', meaning => 'the customer has no basket: a draft quotation is made for them' },
        { name => 'add', meaning => 'a line is made for the variant' },
        { name => 'change', meaning => 'the quantity of the line is changed' },
        { name => 'remove', meaning => 'the line is removed (a second line of the same variant, which Odoo\'s own shop never makes, goes with it)' },
        { name => 'unchanged', meaning => 'the basket already holds that quantity, or has no line of the variant to remove' },
    ];
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $v = $self->param('variant');
    my $q = $C->quantity( $self, $self->param('quantity') );
    my $o = $C->target( $self, $self->param('order'), $self->param('access_token') );
    my @mine = $o ? grep { !$_->{is_delivery} && $_->{variant} == $v } @{ $C->lines( $self, $o->{id} ) } : ();
    my $plan = $self->new_plan( $C->plan_args($self) );
    my ($line) = @mine;
    if ( $q == 0 ) {
        if ( !@mine ) {
            $plan->add( bucket => 'unchanged', action => 'skip', key => "variant:$v", reason => "the basket has no line of variant $v", line => "nothing to remove: no line of variant $v" );
            return $plan;
        }
        $plan->add( bucket => 'remove', action => 'unlink', model => 'sale.order.line', id => $_->{id}, key => "variant:$v", before => { product_uom_qty => $_->{quantity} },
            line => "remove $_->{name} ($_->{quantity})" ) for @mine;
        return $plan;
    }
    my $s = $C->stock( $self, [$v], bands => 0 )->{$v};
    Odoo::Error->throw( kind => 'refused', code => 'no-longer-available', message => "variant $v is no longer available", fix => 'offer the product\'s alternatives (shop.product)' ) if !$s;
    $C->refuse_unorderable( $self, $s, $q, $q );
    if ( $line && abs( $line->{quantity} - $q ) < 1e-9 && @mine == 1 ) {
        $plan->add( bucket => 'unchanged', action => 'skip', key => "variant:$v", reason => "the basket already holds $q", line => "the basket already holds $q of $s->{name}" );
        return $plan;
    }
    if ($line) {
        $plan->add( bucket => 'change', action => 'write', model => 'sale.order.line', id => $line->{id}, key => "variant:$v", vals => { product_uom_qty => $q },
            before => { product_uom_qty => $line->{quantity} }, line => "set $s->{name} from $line->{quantity} to $q" );
        $plan->add( bucket => 'remove', action => 'unlink', model => 'sale.order.line', id => $_->{id}, key => "variant:$v", before => { product_uom_qty => $_->{quantity} },
            line => "remove the second line of $s->{name} ($_->{quantity})" ) for @mine[ 1 .. $#mine ];
        return $plan;
    }
    $C->add_basket( $self, $plan ) if !$o;
    $plan->add( bucket => 'add', action => 'create', model => 'sale.order.line', key => "variant:$v",
        vals => { order_id => ( $o ? $o->{id} : { '$ref' => 'basket' } ), product_id => $v, product_uom_qty => $q },
        readback => [qw(order_id product_id product_uom_qty price_unit)], line => "add $q x $s->{name} at the price Odoo gives the customer" );
    return $plan;
}

sub apply_custom ($class, $client, $c) { Odoo::Pack::Shop::Common->apply_custom( $client, $c ) }
sub undo_custom ($class, $entry) { Odoo::Pack::Shop::Common->undo_custom($entry) }

1;
