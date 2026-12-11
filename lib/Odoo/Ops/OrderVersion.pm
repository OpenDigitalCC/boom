package Odoo::Ops::OrderVersion;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Digest::SHA ();
use Encode ();

=head1 NAME

Odoo::Ops::OrderVersion - the version of a quotation: what the customer is asked to pay for, as one hash

=head1 DESCRIPTION

The one definition of a quotation's C<version>, used by the pay pack (C<pay.payable>, C<pay.record>, C<pay.settle>) and the shop pack
(C<shop.basket>), so that the two always agree on one order. It is the text C<v1:> and the hex SHA-256 of a canonical JSON document (keys
sorted, no spaces) of what the customer is asked to pay for. The order's C<write_date> cannot stand for it: a line written on its own does not
move the order's (docs/MAPPER-SPEC.md section 9).

=over 4

=item * the order: C<currency> (id), C<pricelist> (id), C<fiscal_position> (id), C<carrier> (id; null on a server with no delivery module),
C<amount_untaxed>, C<amount_tax>, C<amount_total>;

=item * its lines, by id: C<product> (id), C<quantity>, C<uom> (id), C<price_unit>, C<discount>, C<taxes> (ids, sorted), C<subtotal>, C<total>,
C<display_type> (text, empty for a product line) and C<delivery> (1 or 0).

=back

A number is written as the number Odoo returned, with no trailing zeros (C<2.0> is C<2>), so the same quotation gives the same version over
JSON-RPC and XML-RPC. Changing this list changes every version, and so changes the C<v1> before the hash.

=head2 order_fields($has_carrier)

The C<sale.order> fields the version reads, with C<carrier_id> when the server has one.

=head2 line_fields

The C<sale.order.line> fields the version reads (and C<id>, which orders the lines).

=cut

my @ORDER_FIELDS = qw(currency_id pricelist_id fiscal_position_id amount_untaxed amount_tax amount_total);
my @LINE_FIELDS  = qw(product_id product_uom_qty product_uom price_unit discount tax_id price_subtotal price_total display_type is_delivery);

sub order_fields ( $class, $has_carrier = 1 ) { return ( @ORDER_FIELDS, ( $has_carrier ? ('carrier_id') : () ) ) }
sub line_fields ($class) { return ( @LINE_FIELDS, 'id' ) }

sub _id ($v) { return ref $v eq 'ARRAY' ? $v->[0] : ( ref $v || !$v ? undef : $v ) }
sub _text ($v) { return ( ref $v || !defined $v || $v eq '0' || $v eq '' ) ? '' : "$v" }
sub _num ($v) { return defined $v && !ref $v ? 0 + $v : 0 }

=head2 version($order, \@lines)

The version of the order row C<$order> (as read, with the fields of C<order_fields>) and its line rows (as read, with C<line_fields>).

=cut

sub version ( $class, $o, $lines ) {
    my $n = sub ($v) { return 0 + _num($v) };
    my $doc = {
        currency => _id( $o->{currency_id} ), pricelist => _id( $o->{pricelist_id} ), fiscal_position => _id( $o->{fiscal_position_id} ),
        carrier => _id( $o->{carrier_id} ), amount_untaxed => $n->( $o->{amount_untaxed} ), amount_tax => $n->( $o->{amount_tax} ), amount_total => $n->( $o->{amount_total} ),
        lines => [ map { +{
            product => _id( $_->{product_id} ), quantity => $n->( $_->{product_uom_qty} ), uom => _id( $_->{product_uom} ), price_unit => $n->( $_->{price_unit} ),
            discount => $n->( $_->{discount} ), taxes => [ sort { $a <=> $b } map { 0 + $_ } @{ $_->{tax_id} // [] } ], subtotal => $n->( $_->{price_subtotal} ),
            total => $n->( $_->{price_total} ), display_type => _text( $_->{display_type} ), delivery => ( $_->{is_delivery} ? 1 : 0 ),
        } } sort { $a->{id} <=> $b->{id} } @$lines ],
    };
    return 'v1:' . Digest::SHA::sha256_hex( _canon($doc) );
}

# canonical JSON of the version document, written here so that the hash does not depend on which JSON encoder the process loaded:
# keys sorted, no spaces, a number as Perl prints it, a text as UTF-8 with the JSON escapes
sub _canon ($v) {
    return 'null' if !defined $v;
    return '[' . join( ',', map { _canon($_) } @$v ) . ']' if ref $v eq 'ARRAY';
    return '{' . join( ',', map { _canon("$_") . ':' . _canon( $v->{$_} ) } sort keys %$v ) . '}' if ref $v eq 'HASH';
    return "$v" if $v =~ /\A-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?\z/;    # the document holds numbers and the one text display_type, never a number written as text
    ( my $s = "$v" ) =~ s/(["\\])/\\$1/g;
    $s =~ s/([\x00-\x1f])/sprintf( '\\u%04x', ord $1 )/ge;
    return '"' . Encode::encode( 'UTF-8', $s ) . '"';
}

1;
