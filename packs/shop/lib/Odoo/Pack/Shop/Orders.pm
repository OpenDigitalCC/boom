package Odoo::Pack::Shop::Orders;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Orders - shop.orders: the customer's own orders

=head1 DESCRIPTION

The orders the signed-in customer can see, newest first, read as the customer: Odoo's own record rules say which (the customer
sees an order of theirs once they follow it, which a confirmed order and a basket of this pack are). Draft baskets are not
orders and are left out. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.orders' }
sub summary ($class) { 'The customer\'s own orders, newest first (as the customer)' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        page      => { type => 'int', default => 1, help => 'the page, from 1' },
        page_size => { type => 'int', default => 20, help => 'orders to a page (1-100)' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( { 'sale.order' => [ 'search_read', 'search_count' ] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'one row per order' } ] }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my ( $page, $size ) = ( $self->param('page'), $self->param('page_size') );
    Odoo::Error->throw( kind => 'usage', message => 'shop.orders: page starts at 1 and page_size is 1 to 100' ) if $page < 1 || $size < 1 || $size > 100;
    my $m   = $self->client->model('sale.order');
    my @dom = ( [ 'state', '!=', 'draft' ] );
    my $n   = $m->count( \@dom );
    my $rows = $n ? $m->search_read( \@dom, [qw(name state date_order amount_total currency_id delivery_status invoice_status partner_id)], order => 'date_order desc, id desc', limit => $size, offset => ( $page - 1 ) * $size ) : [];
    return { count => $n, page => 0 + $page, page_size => 0 + $size, pages => $n ? int( ( $n + $size - 1 ) / $size ) : 0, live => 1,
        rows => [ map { +{
            order => $_->{id}, name => Odoo::Pack::Shop::Common::text( $_->{name} ), state => $_->{state}, date => Odoo::Pack::Shop::Common::text( $_->{date_order} ),
            amount_total => Odoo::Pack::Shop::Common::num( $_->{amount_total} ), currency => Odoo::Pack::Shop::Common::name_of( $_->{currency_id} ) // '',
            delivery_status => Odoo::Pack::Shop::Common::text( $_->{delivery_status} ), invoice_status => Odoo::Pack::Shop::Common::text( $_->{invoice_status} ),
        } } @$rows ] };
}

1;
