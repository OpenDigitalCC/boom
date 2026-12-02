package Odoo::Pack::Shop::Addresses;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Addresses - shop.addresses: the signed-in customer's own addresses, and the ones Odoo would choose for a new order

=head1 DESCRIPTION

The addresses C<shop.address> accepts as the customer's own: their partner, their company's commercial partner, and the active
children of either of type C<invoice>, C<delivery> or C<other>. The set is found by that domain and then passed through the rule
C<shop.address> itself applies (C<Odoo::Pack::Shop::Common/own_address>, which is Odoo::Ops::Acting's C<own> on the partner's
commercial partner), so a partner the rule refuses is not listed and the two operations cannot disagree.

Per address: C<id>, C<type>, C<name>, C<street>, C<street2>, C<city>, C<zip>, C<country> (C<code> and C<name>, or null), C<state>
(its name), C<email>, C<phone>, C<is_company>, and C<default_invoice> and C<default_delivery>: whether it is the invoice or the
delivery address Odoo gives a new order of this customer (the C<partner_invoice_id> and C<partner_shipping_id> of Odoo's own
C<onchange> of a new C<sale.order>, which is what a basket made by C<shop.line> gets). The person is the session's, never a
parameter. Nothing is kept. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.addresses' }
sub summary ($class) { 'The signed-in customer\'s own addresses, with the invoice and delivery address Odoo would choose for a new order' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return { website => { type => 'int', help => 'the website; default the first' } };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( 'price', { 'res.partner' => [ 'read', 'search_read' ], 'res.country' => ['read'] } );
}
sub fields ($class) { [ { name => 'rows', meaning => 'one row per address: the customer, their company, and the invoice, delivery and other addresses of either' } ] }

sub report ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $web = $C->website($self);
    my $p   = $self->person;
    my %seen;
    my @mine = grep { !$seen{$_}++ } grep { defined } @{$p}{qw(partner_id commercial_partner_id)};
    my @types = $C->address_types;
    my $cands = $self->client->model('res.partner')->search_read(
        [ '|', [ 'id', 'in', \@mine ], '&', [ 'parent_id', 'in', \@mine ], [ 'type', 'in', \@types ] ],
        [qw(name type street street2 city zip country_id state_id email phone is_company)], order => 'id' );
    my %ok = map { $_ => 1 } $C->own_addresses( $self, [ map { $_->{id} } @$cands ] );
    my @rows = grep { $ok{ $_->{id} } } @$cands;
    # the customer first, then their company, then the rest as Odoo orders them (id)
    my %rank = ( ( map { $mine[$_] => $_ } 0 .. $#mine ) );
    @rows = sort { ( $rank{ $a->{id} } // 99 ) <=> ( $rank{ $b->{id} } // 99 ) || $a->{id} <=> $b->{id} } @rows;
    my %code;
    if ( my @cid = do { my %s; grep { !$s{$_}++ } map { Odoo::Pack::Shop::Common::id_of( $_->{country_id} ) // () } @rows } ) {
        $code{ $_->{id} } = $_->{code} for @{ $self->client->model('res.country')->read( \@cid, ['code'] ) };
    }
    my $def = @rows ? $self->_defaults( $p->{partner_id} ) : {};
    my @out = map {
        my $r = $_;
        my $c = Odoo::Pack::Shop::Common::id_of( $r->{country_id} );
        +{
            id => $r->{id}, type => Odoo::Pack::Shop::Common::text( $r->{type} ), name => Odoo::Pack::Shop::Common::text( $r->{name} ),
            street => Odoo::Pack::Shop::Common::text( $r->{street} ), street2 => Odoo::Pack::Shop::Common::text( $r->{street2} ),
            city => Odoo::Pack::Shop::Common::text( $r->{city} ), zip => Odoo::Pack::Shop::Common::text( $r->{zip} ),
            country => $c ? { code => Odoo::Pack::Shop::Common::text( $code{$c} ), name => Odoo::Pack::Shop::Common::name_of( $r->{country_id} ) // '' } : undef,
            state => Odoo::Pack::Shop::Common::name_of( $r->{state_id} ) // '',
            email => Odoo::Pack::Shop::Common::text( $r->{email} ), phone => Odoo::Pack::Shop::Common::text( $r->{phone} ),
            is_company => Odoo::Pack::Shop::Common::flag( $r->{is_company} ),
            default_invoice => ( $def->{invoice} // 0 ) == $r->{id} ? 1 : 0, default_delivery => ( $def->{delivery} // 0 ) == $r->{id} ? 1 : 0,
        }
    } @rows;
    return { count => scalar(@out), website => { id => $web->{id}, name => $web->{name} }, rows => \@out, live => 1 };
}

# what Odoo gives a new order of the partner: its own onchange of a new sale.order, nothing written (the answer a basket made for this
# customer carries). 16 answers a many2one as [ id, name ], 18 as the id alone.
sub _defaults ( $self, $partner ) {
    my $C = 'Odoo::Pack::Shop::Common';
    my $S = $C->series($self);
    my $spec = $C->spec( $S, { partner_id => '1', partner_invoice_id => '1', partner_shipping_id => '1' } );
    my $r = $self->service_client->execute_kw( 'sale.order', 'onchange', [ [], { partner_id => $partner }, [], $spec ], {} );
    my $v = ref $r eq 'HASH' ? $r->{value} : {};
    return { invoice => Odoo::Pack::Shop::Common::id_of( $v->{partner_invoice_id} ), delivery => Odoo::Pack::Shop::Common::id_of( $v->{partner_shipping_id} ) };
}

1;
