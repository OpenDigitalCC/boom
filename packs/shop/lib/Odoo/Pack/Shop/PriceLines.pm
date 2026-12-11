package Odoo::Pack::Shop::PriceLines;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;
use Odoo::Pack::Shop::BasketFrom;

=head1 NAME

Odoo::Pack::Shop::PriceLines - shop.price_lines: what rows of variant and quantity would cost the visitor, with no order made

=head1 DESCRIPTION

Prices the rows as C<shop.basket_from> prices them for the person the request is for (the visitor login's partner: the same pricelist, fiscal position and
taxes), by Odoo's own C<onchange> of a new order, in memory: no order, partner or line is made and nothing is written. Each priced row answers C<variant>,
C<quantity>, C<unit_price>, C<subtotal> (untaxed), C<tax>, C<total>, and the totals are summed beside them. A variant the shop does not sell (archived,
not for sale, not published, or not in the catalogue) is a row with an C<error> (C<code> C<no-longer-available>, C<message>) and no price, and the other rows
are priced. Stock does not stop a price: C<orderable> and C<reason> say what C<shop.basket_from> would hold the row for. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.price_lines' }
sub summary ($class) { 'What rows of variant and quantity cost the visitor, priced as shop.basket_from prices them; no order is made' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        lines   => { type => 'rows', required => 1, max => 50, row => { variant => 'int', quantity => 'str' },
            help => 'rows of variant (product.product id) and quantity (a number), at most 50, as shop.basket_from takes them' },
        website => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'stock', 'price' ) }
sub fields ($class) {
    return [ { name => 'rows', meaning => 'the rows as given (a variant twice is one row of the summed quantity), each priced or with an error' },
        { name => 'totals', meaning => 'untaxed, tax and total of the priced rows, and the currency and pricelist Odoo priced them under' } ];
}

sub _round ( $x, $places ) { return 0 + sprintf( '%.*f', $places, $x ) }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $rows = Odoo::Pack::Shop::BasketFrom->rows( $self, $self->param('lines') );
    my $st   = $C->stock( $self, [ map { $_->{variant} } @$rows ], bands => 0 );
    my ( @out, @priced );
    for my $r (@$rows) {
        my $s = $st->{ $r->{variant} };
        my $row = { variant => $r->{variant}, quantity => $r->{quantity} };
        if ( !$s || ( $s->{reason} // '' ) eq 'no-longer-available' ) {
            $row->{error} = { code => 'no-longer-available', message => ( $s ? $s->{name} : "variant $r->{variant}" ) . ' is not sold on the website' };
        }
        else {
            my $why = $C->reason_of( $self, $s, $r->{quantity}, $r->{quantity} );
            @$row{qw(name orderable reason)} = ( $s->{name}, $why ? 0 : 1, $why ? $why->{code} : undef );
            push @priced, $row;
        }
        push @out, $row;
    }
    my $price = $C->price( $self, $self->person->{partner_id}, [ map { { product_id => $_->{variant}, qty => $_->{quantity} } } @priced ] );
    my $places = $price->{currency} ? $price->{currency}{places} : 2;
    my ( $sub, $tax, $tot ) = ( 0, 0, 0 );
    for my $i ( 0 .. $#priced ) {
        my $l = $price->{lines}[$i];
        my $row = $priced[$i];
        @$row{qw(unit_price subtotal tax total discount tax_included)} = ( $l->{price_unit}, $l->{price_subtotal}, _round( $l->{price_total} - $l->{price_subtotal}, $places ), $l->{price_total}, $l->{discount}, $l->{tax_included} );
        $sub += $l->{price_subtotal};
        $tot += $l->{price_total};
    }
    $tax = $tot - $sub;
    return { count => scalar @out, rows => \@out, live => 1,
        totals => { untaxed => _round( $sub, $places ), tax => _round( $tax, $places ), total => _round( $tot, $places ), currency => $price->{currency}, pricelist => $price->{pricelist} } };
}

1;
