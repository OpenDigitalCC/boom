package Odoo::Pack::Shop::Address;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Address - shop.address: the basket's invoice and delivery address, and a new address for the customer

=head1 DESCRIPTION

Sets the invoice address (C<invoice>) and the delivery address (C<delivery>) of the customer's basket from addresses of
their own (C<own> says each belongs to their company or to them: C<refused/not-yours>), and adds an address to the customer
(C<add>: a child contact of their commercial partner, as Odoo's own shop makes it) which becomes the basket's address of that
kind. With no basket, an address is still added. Odoo works the fiscal position out again from the delivery address when the order
is written. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.address' }
sub summary ($class) { 'Set the basket\'s invoice and delivery address from the customer\'s own, or add an address' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        order    => { type => 'int', help => 'the basket to change (the customer\'s own draft quotation); default their current basket' },
        invoice  => { type => 'int', help => 'a res.partner id of the customer\'s own addresses, for the invoice address' },
        delivery => { type => 'int', help => 'a res.partner id of the customer\'s own addresses, for the delivery address' },
        add      => { type => 'str', help => 'add an address: invoice, delivery or other; it becomes the basket\'s invoice or delivery address' },
        name     => { type => 'str', help => 'for add: the name on the address' },
        street   => { type => 'str', help => 'for add' },
        street2  => { type => 'str', help => 'for add' },
        city     => { type => 'str', help => 'for add' },
        zip      => { type => 'str', help => 'for add' },
        country  => { type => 'str', help => 'for add: the ISO code of the country (GB)' },
        phone    => { type => 'str', help => 'for add' },
        website  => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) {
    Odoo::Pack::Shop::Common->scope( 'stock', 'basket', { 'res.partner' => ['read'], 'res.country' => ['search_read'] } );
}
sub write_scope ($class) { { 'res.partner' => ['create'], 'sale.order' => [ 'create', 'write' ] } }
sub buckets ($class) {
    return [
        { name => 'new-address', meaning => 'an address is added to the customer: a child contact of their commercial partner' },
        { name => 'set', meaning => 'the basket\'s invoice or delivery address is set' },
        { name => 'unchanged', meaning => 'the basket already has that address' },
    ];
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $add = $self->param('add');
    my ( $inv, $del ) = ( $self->param('invoice'), $self->param('delivery') );
    Odoo::Error->throw( kind => 'usage', message => 'shop.address: give invoice, delivery or add', fix => 'oom-ops describe shop.address lists the parameters' ) if !defined $inv && !defined $del && !defined $add;
    if ( defined $add ) {
        Odoo::Error->throw( kind => 'usage', message => "shop.address: add is invoice, delivery or other, not '$add'" ) if $add !~ /\A(?:invoice|delivery|other)\z/;
        for my $k (qw(name street city zip country)) {
            Odoo::Error->throw( kind => 'usage', message => "shop.address: add needs $k" ) if !length( $self->param($k) // '' );
        }
        Odoo::Error->throw( kind => 'usage', message => "shop.address: add $add and $add given together; give one" )
            if ( $add eq 'invoice' && defined $inv ) || ( $add eq 'delivery' && defined $del );
    }
    my $o = $C->target( $self, $self->param('order') );
    Odoo::Error->throw( kind => 'refused', code => 'no-basket', message => 'the customer has no basket to set an address on', fix => 'make the basket first (shop.basket_from or shop.line)' )
        if !$o && ( defined $inv || defined $del || ( defined $add && $add ne 'other' && defined $self->param('order') ) );
    for my $pair ( [ invoice => $inv ], [ delivery => $del ] ) {
        next if !defined $pair->[1];
        $self->own( model => 'res.partner', ids => [ $pair->[1] ], field => 'commercial_partner_id' );
    }
    my $plan = $self->new_plan;
    my %set;
    my $p = $self->person;
    if ( defined $add ) {
        my $code = uc $self->param('country');
        my ($c) = @{ $self->service_client->model('res.country')->search_read( [ [ 'code', '=', $code ] ], ['name'], limit => 1 ) };
        Odoo::Error->throw( kind => 'usage', message => "shop.address: country '$code' is not an ISO code Odoo knows", fix => 'give the two-letter code, such as GB' ) if !$c;
        $plan->add( bucket => 'new-address', action => 'create', model => 'res.partner', key => "address:$add", ref => 'address',
            vals => { parent_id => $p->{commercial_partner_id}, type => $add, name => $self->param('name'), street => $self->param('street'), city => $self->param('city'),
                zip => $self->param('zip'), country_id => $c->{id}, ( map { length( $self->param($_) // '' ) ? ( $_ => $self->param($_) ) : () } qw(street2 phone) ) },
            readback => [qw(parent_id type name)], line => "add the $add address " . $self->param('name') . ', ' . $self->param('street') . ", $code, to the customer" );
        $set{ $add eq 'invoice' ? 'partner_invoice_id' : 'partner_shipping_id' } = { '$ref' => 'address' } if $add ne 'other';
    }
    $set{partner_invoice_id}  = $inv if defined $inv;
    $set{partner_shipping_id} = $del if defined $del;
    if ( $o && %set ) {
        my %before = map { $_ => Odoo::Pack::Shop::Common::id_of( $o->{$_} ) } keys %set;
        my %now = map { $_ => $set{$_} } grep { ref $set{$_} || ( $before{$_} // 0 ) != $set{$_} } keys %set;
        if (%now) {
            $plan->add( bucket => 'set', action => 'write', model => 'sale.order', id => $o->{id}, key => "order:$o->{id}", vals => \%now,
                before => { map { $_ => $before{$_} } keys %now }, line => 'set the basket\'s ' . join( ' and ', map { $_ eq 'partner_invoice_id' ? 'invoice address' : 'delivery address' } sort keys %now ) );
        }
        else {
            $plan->add( bucket => 'unchanged', action => 'skip', key => "order:$o->{id}", reason => 'the basket already has those addresses', line => 'the basket already has those addresses' );
        }
    }
    return $plan;
}

1;
