package Odoo::Pack::Shop::GuestAddress;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::Shop::Common;
use Odoo::Pack::Shop::GuestBasket;

=head1 NAME

Odoo::Pack::Shop::GuestAddress - shop.guest_address: the address a guest gives later, set on the guest's own partner

=head1 DESCRIPTION

A guest's quotation can be made from an email address or a phone number alone (C<shop.guest_basket>); this sets the name, the address and the contact
details once the guest gives them. The order is named with its C<access_token> as C<shop.line> names a guest's basket (a request as the visitor login, the
token compared in constant time, C<refused/not-yours> otherwise), and it must still be a draft quotation (C<refused/not-a-basket>). The fields are set on the
order's own partner, which must be a guest's (no parent, no login: C<refused/not-a-guest> otherwise, so a customer's partner, which C<shop.guest_match>
leaves on the order, is never written). Only the fields given are written, none of them empty, and at least one is required (C<usage>). The order is then
written with its own invoice and delivery partner again, which makes Odoo work out the fiscal position, the pricelist and the taxes from the new address as
a changed address does; the answer carries the fiscal position and the order's totals as Odoo now holds them. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.guest_address' }
sub summary ($class) { 'Set the name, address and contact details on a guest\'s own partner, while the order is a draft quotation' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        order        => { type => 'int', required => 1, help => 'the guest\'s order' },
        access_token => { type => 'str', required => 1, help => 'the order\'s access token (shop.guest_basket gave it); proved in constant time' },
        name    => { type => 'str', help => 'the guest\'s name' },
        street  => { type => 'str', help => 'the address' },
        street2 => { type => 'str', help => 'the address, second line' },
        city    => { type => 'str', help => 'the address' },
        zip     => { type => 'str', help => 'the address' },
        country => { type => 'str', help => 'the ISO code of the country (GB)' },
        phone   => { type => 'str', help => 'the guest\'s phone' },
        email   => { type => 'str', help => 'the guest\'s email address' },
        website => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'basket', 'visitor', { 'res.partner' => ['read'], 'res.country' => ['search_read'] } ) }
sub write_scope ($class) { return { 'res.partner' => ['write'], 'sale.order' => ['write'] } }
sub buckets ($class) { [ { name => 'set', meaning => 'the fields given are set on the guest\'s own partner and Odoo works the order out again from the address' } ] }
sub holds ($class) { [] }

my @FIELDS = qw(name street street2 city zip country phone email);

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $g = Odoo::Pack::Shop::GuestBasket->guest_fields( $self, $self->all_params );
    my %set = map { $_ => $g->{$_} } grep { length $g->{$_} } @FIELDS;
    for my $k (@FIELDS) {
        Odoo::Error->throw( kind => 'usage', message => "shop.guest_address: $k must not be empty", fix => 'leave a field out to leave it as it is' )
            if defined $self->param($k) && !length $g->{$k};
    }
    Odoo::Error->throw( kind => 'usage', message => 'shop.guest_address: give at least one of ' . join( ', ', @FIELDS ), fix => 'oom-ops describe shop.guest_address lists the parameters' ) if !%set;
    my $country = delete $set{country};
    $set{country_id} = Odoo::Pack::Shop::GuestBasket->country_of( $self, $country )->{id} if defined $country;
    my $o = $C->guest_order( $self, $self->param('order'), $self->param('access_token') );
    my $web = $C->website($self);
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $o->{id} is not an order of $web->{name}", fix => 'name the website the basket was made on' )
        if ( Odoo::Pack::Shop::Common::id_of( $o->{website_id} ) // 0 ) != $web->{id};
    my $pid = Odoo::Pack::Shop::Common::id_of( $o->{partner_id} );
    my ($p) = $pid ? @{ $self->service_client->model('res.partner')->read( [$pid], [qw(parent_id website_id)] ) } : ();
    my $user = $pid ? $self->service_client->model('res.users')->search_read( [ [ 'partner_id', '=', $pid ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], ['partner_id'], limit => 1 ) : [];
    Odoo::Error->throw( kind => 'refused', code => 'not-a-guest', message => "the partner of sale.order $o->{id} is not a guest's: it has a parent or holds a login",
        fix => 'shop.guest_address is for the order of a guest, which shop.guest_basket made' ) if !$p || Odoo::Pack::Shop::Common::id_of( $p->{parent_id} ) || @$user;
    my $plan = $self->new_plan( $C->plan_args($self) );
    $plan->add( bucket => 'set', action => 'custom', kind => 'guest-address', handler => $self->op_name, model => 'res.partner', id => $pid, key => "partner:$pid",
        vals => { order => $o->{id}, partner => $pid, set => \%set },
        calls => [ [ 'sale.order', 'read' ], [ 'res.partner', 'read' ], [ 'res.partner', 'write' ], [ 'sale.order', 'write' ], [ 'res.users', 'search_read' ] ],
        line => 'set ' . join( ', ', sort map { $_ eq 'country_id' ? 'country' : $_ } keys %set ) . " on the guest's own partner of order $o->{id}; Odoo works the order's fiscal position, pricelist and taxes out again from the address" );
    return $plan;
}

my @READ = qw(name street street2 city zip country_id phone email);

sub apply_custom ($class, $client, $c) {
    my $v = $c->{vals};
    if ( ( $c->{kind} // '' ) eq 'restore-guest-address' ) {
        $client->model('res.partner')->write( [ $v->{partner} ], $v->{previous} );
        $class->_recompute( $client, $v->{order}, $v->{partner} );
        return { id => $v->{partner}, after => { partner => $v->{partner} }, returned => { order => $v->{order}, restored => 1 } };
    }
    Odoo::Error->throw( kind => 'usage', message => "shop.guest_address: cannot apply a change of kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'guest-address';
    my ($o) = @{ $client->model('sale.order')->read( [ $v->{order} ], [qw(state partner_id)] ) };
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $v->{order} is " . ( $o ? $o->{state} : 'gone' ) . ', not a draft quotation', fix => 'an address is set while the order is a draft quotation' )
        if !$o || $o->{state} ne 'draft';
    Odoo::Error->throw( kind => 'fault', message => "sale.order $v->{order} changed since the plan: its partner is not the guest's", fix => 'plan again' )
        if ( Odoo::Pack::Shop::Common::id_of( $o->{partner_id} ) // 0 ) != $v->{partner};
    my ($before) = @{ $client->model('res.partner')->read( [ $v->{partner} ], \@READ ) };
    my %previous = map { $_ => ( $_ eq 'country_id' ? Odoo::Pack::Shop::Common::id_of( $before->{$_} ) : Odoo::Pack::Shop::Common::text( $before->{$_} ) ) } keys %{ $v->{set} };
    $previous{$_} //= JSON::PP::false for keys %previous;
    $previous{$_} = JSON::PP::false for grep { !length( $previous{$_} ) } keys %previous;
    $client->model('res.partner')->write( [ $v->{partner} ], $v->{set} );
    my ($after) = @{ $client->model('res.partner')->read( [ $v->{partner} ], \@READ ) };
    my @bad = grep { my $want = $v->{set}{$_}; $_ eq 'country_id' ? ( Odoo::Pack::Shop::Common::id_of( $after->{$_} ) // 0 ) != $want : Odoo::Pack::Shop::Common::text( $after->{$_} ) ne $want } keys %{ $v->{set} };
    Odoo::Error->throw( kind => 'fault', message => 'shop.guest_address: Odoo did not keep ' . join( ', ', sort @bad ) . " on res.partner $v->{partner}", fix => 'check the partner in Odoo' ) if @bad;
    my $r = $class->_recompute( $client, $v->{order}, $v->{partner} );
    return { id => $v->{partner}, after => { map { $_ => $v->{set}{$_} } keys %{ $v->{set} } },
        returned => { order => $v->{order}, partner => $v->{partner}, fiscal_position => $r->{fiscal_position}, pricelist => $r->{pricelist},
            amount_untaxed => $r->{amount_untaxed}, amount_tax => $r->{amount_tax}, amount_total => $r->{amount_total}, previous => \%previous } };
}

# Odoo works the fiscal position, pricelist and taxes out from the order's partners when they are written (a changed address does the same): the order is
# written with its own partner as invoice and delivery address, which Odoo's own computes follow, and what Odoo now holds is read back
sub _recompute ( $class, $client, $order, $partner ) {
    $client->model('sale.order')->write( [$order], { partner_invoice_id => $partner, partner_shipping_id => $partner } );
    my ($o) = @{ $client->model('sale.order')->read( [$order], [qw(fiscal_position_id pricelist_id amount_untaxed amount_tax amount_total)] ) };
    return { fiscal_position => Odoo::Pack::Shop::Common::id_of( $o->{fiscal_position_id} ), pricelist => Odoo::Pack::Shop::Common::id_of( $o->{pricelist_id} ),
        map { $_ => Odoo::Pack::Shop::Common::num( $o->{$_} ) } qw(amount_untaxed amount_tax amount_total) };
}

# the revert: the fields as they were
sub undo_custom ($class, $entry) {
    return ( undef, "cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'guest-address' || !$entry->{id};
    my $r = ref $entry->{returned} eq 'HASH' ? $entry->{returned} : {};
    return ( undef, 'the apply recorded no previous values' ) if ref $r->{previous} ne 'HASH';
    return {
        action => 'custom', handler => $entry->{handler}, kind => 'restore-guest-address', bucket => 'undo-set', model => 'res.partner', id => $entry->{id}, key => "undo:res.partner $entry->{id}",
        vals => { order => $r->{order}, partner => $entry->{id}, previous => $r->{previous} },
        calls => [ [ 'res.partner', 'write' ], [ 'sale.order', 'write' ], [ 'sale.order', 'read' ] ],
        line => "put the guest's address on res.partner $entry->{id} back as it was",
        reason => "res.partner $entry->{id} has the address it had before shop.guest_address",
    };
}

1;
