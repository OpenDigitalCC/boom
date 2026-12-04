package Odoo::Pack::Shop::GuestBasket;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::Shop::Common;
use Odoo::Pack::Shop::BasketFrom;

=head1 NAME

Odoo::Pack::Shop::GuestBasket - shop.guest_basket: a guest's quotation, made for a new partner, reached by the order's access token

=head1 DESCRIPTION

A visitor buys without an account, as Odoo's own shop lets them: with an email address and a delivery address. The person is never a
parameter, so the guest's order is reached through what Odoo itself gives a guest, the order's C<access_token>. This makes a new
partner for the guest (a new partner for every guest order, even when the address belongs to an existing customer; never linked to
another customer's account, and nothing of an existing customer is read or shown), the quotation for that partner with the lines
priced as C<shop.basket_from> prices them (the public pricelist: the public user's), and its token. The answer is C<order>, C<name> and the
C<access_token>, in the custom entry of the result for the page to keep in the guest's session only; the token is made when the
change is applied, so it is in no plan, journal or note. A row that cannot be ordered is held as in C<shop.basket_from>. See
F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.guest_basket' }
sub summary ($class) { 'A guest\'s basket: a new partner and a draft quotation for them, reached by the order\'s access token' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        lines   => { type => 'rows', required => 1, max => 50, row => { variant => 'int', quantity => 'str' },
            help => 'the browser basket: rows of variant (product.product id) and quantity (a number), at most 50' },
        email   => { type => 'str', required => 1, help => 'the guest\'s email address' },
        name    => { type => 'str', required => 1, help => 'the guest\'s name' },
        street  => { type => 'str', required => 1, help => 'the delivery address' },
        street2 => { type => 'str', help => 'the delivery address, second line' },
        city    => { type => 'str', required => 1, help => 'the delivery address' },
        zip     => { type => 'str', required => 1, help => 'the delivery address' },
        country => { type => 'str', required => 1, help => 'the ISO code of the country (GB)' },
        phone   => { type => 'str', help => 'the guest\'s phone' },
        website => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'stock', 'basket', 'visitor', { 'res.country' => ['search_read'] } ) }
sub write_scope ($class) {
    return { 'res.partner' => [ 'create', 'write' ], 'sale.order' => [ 'create', 'action_cancel' ], 'sale.order.line' => [ 'create', 'write' ] };
}
sub buckets ($class) {
    return [
        { name => 'basket', meaning => 'a new partner is made for the guest and a draft quotation for them' },
        { name => 'add', meaning => 'a line is made for the variant' },
    ];
}
sub holds ($class) {
    return [ { name => 'unavailable', meaning => 'the variant cannot be ordered: the reason says whether it is no longer available, out of stock, more than is free, or a quantity off the unit\'s precision' } ];
}

sub _text ( $v ) { $v = '' if !defined $v || ref $v; $v =~ s/\A\s+|\s+\z//g; return $v }

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my %g = map { $_ => _text( $self->param($_) ) } qw(email name street street2 city zip country phone);
    for my $k (qw(name street city zip country)) {
        Odoo::Error->throw( kind => 'usage', message => "shop.guest_basket: $k is missing", fix => 'a guest gives a name, an email address and a delivery address' ) if !length $g{$k};
        Odoo::Error->throw( kind => 'usage', message => "shop.guest_basket: $k is not valid" ) if length $g{$k} > 128 || $g{$k} =~ /[\x00-\x08\x0b-\x1f\x7f<>]/;
    }
    Odoo::Error->throw( kind => 'usage', message => 'shop.guest_basket: email is missing or not an email address', fix => 'give one address, such as someone@example.com' )
        if length $g{email} > 254 || $g{email} !~ /\A[^@\s<>",;:\\()\[\]]+\@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+\z/;
    my $rows = Odoo::Pack::Shop::BasketFrom->rows( $self, $self->param('lines') );
    my $code = uc $g{country};
    my ($country) = @{ $self->service_client->model('res.country')->search_read( [ [ 'code', '=', $code ] ], ['name'], limit => 1 ) };
    Odoo::Error->throw( kind => 'usage', message => "shop.guest_basket: country '$code' is not an ISO code Odoo knows", fix => 'give the two-letter code, such as GB' ) if !$country;
    my $web = $C->website($self);
    my $st  = $C->stock( $self, [ map { $_->{variant} } @$rows ], bands => 0 );
    my $plan = $self->new_plan;
    my @todo;
    for my $r (@$rows) {
        my $s = $st->{ $r->{variant} };
        my $why = !$s ? { code => 'no-longer-available', message => "variant $r->{variant} is not in the catalogue" } : $C->reason_of( $self, $s, $r->{quantity}, $r->{quantity} );
        if ($why) {
            $plan->add( bucket => 'unavailable', action => 'hold', key => "variant:$r->{variant}", reason => "$why->{code}: $why->{message}" );
            next;
        }
        push @todo, [ $r, $s ];
    }
    return $plan if !@todo;
    $plan->add( bucket => 'basket', action => 'custom', kind => 'guest-basket', handler => $self->op_name, model => 'sale.order', key => 'basket', ref => 'basket', support => 1,
        vals => { partner => { name => $g{name}, email => $g{email}, type => 'contact', website_id => $web->{id}, street => $g{street}, city => $g{city}, zip => $g{zip}, country_id => $country->{id},
                ( length $g{street2} ? ( street2 => $g{street2} ) : () ), ( length $g{phone} ? ( phone => $g{phone} ) : () ),
                ( $C->public_pricelist($self) ? ( property_product_pricelist => $C->public_pricelist($self) ) : () ) },
            order => { website_id => $web->{id}, warehouse_id => $web->{warehouse_id}, ( $web->{team_id} ? ( team_id => $web->{team_id} ) : () ) } },
        calls => [ [ 'res.partner', 'create' ], [ 'res.partner', 'read' ], [ 'sale.order', 'create' ], [ 'sale.order', 'read' ] ],
        line => "make a new partner for the guest $g{name} ($g{email}) and a basket for them on $web->{name}, in $web->{warehouse}; the guest holds it by its token" );
    for my $t (@todo) {
        my ( $r, $s ) = @$t;
        $plan->add( bucket => 'add', action => 'create', model => 'sale.order.line', key => "variant:$r->{variant}",
            vals => { order_id => { '$ref' => 'basket' }, product_id => $r->{variant}, product_uom_qty => $r->{quantity} },
            readback => [qw(order_id product_id product_uom_qty price_unit)],
            line => "add $r->{quantity} x $s->{name} at the price Odoo gives the guest" );
    }
    return $plan;
}

sub apply_custom ($class, $client, $c) {
    my $v = $c->{vals};
    if ( ( $c->{kind} // '' ) eq 'cancel-guest-basket' ) {
        my $r = Odoo::Pack::Shop::Common->apply_cancel_basket( $client, $c );
        $client->model('res.partner')->write( $v->{partner}, { active => JSON::PP::false } ) if $v->{partner};
        return $r;
    }
    Odoo::Error->throw( kind => 'usage', message => "shop.guest_basket: cannot apply a change of kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'guest-basket';
    my $pid = $client->model('res.partner')->create( $v->{partner} );
    my $p   = $client->model('res.partner')->read_one( $pid, [qw(name email parent_id)] )
        // Odoo::Error->throw( kind => 'fault', message => "read-back found no record $pid on res.partner" );
    my $m   = $client->model('sale.order');
    # the order's portal token, made as Odoo's _portal_ensure_token does, here at apply so that it is in no plan, journal or note
    my $token = Odoo::Pack::Shop::Common->new_token;
    my $id  = $m->create( { %{ $v->{order} }, partner_id => $pid, access_token => $token } );
    my $row = $m->read_one( $id, [qw(name partner_id state website_id)] )
        // Odoo::Error->throw( kind => 'fault', message => "read-back found no record $id on sale.order" );
    return {
        id => $id, after => $row, reported => 'create',
        returned => { order => $id, name => Odoo::Pack::Shop::Common::text( $row->{name} ), partner => $pid },
        secret   => { access_token => $token },
        created  => [ { model => 'res.partner', id => $pid, name => Odoo::Pack::Shop::Common::text( $p->{name} ) } ],
    };
}

# the revert: cancel the quotation (never deleted) and archive the partner the guest's order made
sub undo_custom ($class, $entry) {
    return ( undef, "cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'guest-basket' || !$entry->{id};
    my $partner = ref $entry->{returned} eq 'HASH' ? $entry->{returned}{partner} : undef;
    return {
        action => 'custom', handler => $entry->{handler}, kind => 'cancel-guest-basket', bucket => 'undo-basket',
        model => 'sale.order', id => $entry->{id}, key => "undo:sale.order $entry->{id}",
        before => { state => 'draft' }, vals => { order => $entry->{id}, partner => $partner },
        calls => [ [ 'sale.order', 'action_cancel' ], [ 'sale.order', 'read' ], ( $partner ? [ 'res.partner', 'write' ] : () ) ],
        line => "cancel the guest's basket sale.order $entry->{id} (draft -> cancel)" . ( $partner ? " and archive the guest's partner $partner" : '' ) . '; a quotation is cancelled, never deleted',
        reason => "sale.order $entry->{id} is cancelled, not deleted: the shop login holds Sales User, which Odoo does not allow to delete a quotation",
    };
}

1;
