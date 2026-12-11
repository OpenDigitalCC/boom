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

A visitor buys without an account, as Odoo's own shop lets them: with an email address or a phone number, and later a delivery address
(C<shop.guest_address>). At least one of C<email> and C<phone> is required (C<usage> otherwise); the name and the address fields are optional, and the
partner is made with what is given (a missing name is the email, else the phone, since Odoo has no partner without one). The person is never a
parameter, so the guest's order is reached through what Odoo itself gives a guest, the order's C<access_token>. This makes a new
partner for the guest (a new partner for every guest order, even when the address belongs to an existing customer; never linked to
another customer's account, and nothing of an existing customer is read or shown), the quotation for that partner with the lines
priced as C<shop.basket_from> prices them (the public pricelist: the public user's), and its token. The answer is C<order>, C<name> and the
C<access_token>, in the custom entry of the result for the page to keep in the guest's session only; the token is made when the
change is applied, so it is in no plan, journal or note. A row that cannot be ordered is held as in C<shop.basket_from>.

The caller may give the token itself (C<access_token>: at least 32 characters of C<[A-Za-z0-9_-]>, C<usage> otherwise), so that a page can keep it before it
asks. The quotation then carries that token. A repeat with the same token finds the quotation it names (the same website, a guest's partner with the same
email address, else the same phone number) and answers it, C<order>, C<name> and C<partner>, without the token, and makes nothing; a token that is on any
other order is C<refused/token-in-use>, in words that name no order. A caller-supplied token is the caller's own value, and Odoo must be given it, so it is in
the plan and the journal of that run, which a token OOM makes is not. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.guest_basket' }
sub summary ($class) { 'A guest\'s basket: a new partner and a draft quotation for them, reached by the order\'s access token' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        lines   => { type => 'rows', required => 1, max => 50, row => { variant => 'int', quantity => 'str' },
            help => 'the browser basket: rows of variant (product.product id) and quantity (a number), at most 50' },
        email   => { type => 'str', help => 'the guest\'s email address; at least one of email and phone is required' },
        phone   => { type => 'str', help => 'the guest\'s phone; at least one of email and phone is required' },
        name    => { type => 'str', help => 'the guest\'s name; default the email, else the phone' },
        street  => { type => 'str', help => 'the delivery address (optional; shop.guest_address sets it later)' },
        street2 => { type => 'str', help => 'the delivery address, second line' },
        city    => { type => 'str', help => 'the delivery address' },
        zip     => { type => 'str', help => 'the delivery address' },
        country => { type => 'str', help => 'the ISO code of the country (GB)' },
        access_token => { type => 'str', help => 'the quotation\'s access token, chosen by the caller: at least 32 characters of A-Za-z0-9_- ; a repeat with it finds the same quotation and answers it without the token' },
        website => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'stock', 'basket', 'visitor', { 'res.country' => ['search_read'], 'res.partner' => ['read'] } ) }
sub write_scope ($class) {
    return { 'res.partner' => [ 'create', 'write' ], 'sale.order' => [ 'create', 'action_cancel' ], 'sale.order.line' => [ 'create', 'write' ] };
}
sub buckets ($class) {
    return [
        { name => 'basket', meaning => 'a new partner is made for the guest and a draft quotation for them' },
        { name => 'add', meaning => 'a line is made for the variant' },
        { name => 'existing', meaning => 'the access token already names this guest\'s quotation: it is answered and nothing is made' },
    ];
}
sub holds ($class) {
    return [ { name => 'unavailable', meaning => 'the variant cannot be ordered: the reason says whether it is no longer available, out of stock, more than is free, or a quantity off the unit\'s precision' } ];
}

sub _text ( $v ) { $v = '' if !defined $v || ref $v; $v =~ s/\A\s+|\s+\z//g; return $v }

# the guest's own fields, trimmed; a field given is checked here (the same rules for shop.guest_address): returns the hash, the empty ones empty
sub guest_fields ( $class, $op, $params ) {
    my $name = $op->op_name;
    my %g = map { $_ => _text( $params->{$_} ) } qw(email phone name street street2 city zip country);
    for my $k (qw(name street street2 city zip country phone)) {
        Odoo::Error->throw( kind => 'usage', message => "$name: $k is not valid" ) if length $g{$k} > 128 || $g{$k} =~ /[\x00-\x08\x0b-\x1f\x7f<>]/;
    }
    Odoo::Error->throw( kind => 'usage', message => "$name: email is not an email address", fix => 'give one address, such as someone@example.com' )
        if length $g{email} && ( length $g{email} > 254 || $g{email} !~ /\A[^@\s<>",;:\\()\[\]]+\@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+\z/ );
    return \%g;
}

# the ISO code of a country the guest gave, as Odoo's own record; usage for one Odoo does not know
sub country_of ( $class, $op, $code ) {
    $code = uc $code;
    my ($country) = @{ $op->service_client->model('res.country')->search_read( [ [ 'code', '=', $code ] ], ['name'], limit => 1 ) };
    Odoo::Error->throw( kind => 'usage', message => $op->op_name . ": country '$code' is not an ISO code Odoo knows", fix => 'give the two-letter code, such as GB' ) if !$country;
    return $country;
}

sub _in_use ($class) {
    Odoo::Error->throw( kind => 'refused', code => 'token-in-use', message => 'that access token is already in use',
        fix => 'make a new token: at least 32 characters of A-Za-z0-9_- that no other order carries' );
}

# the quotation a caller-supplied token already names, when it is this guest's own: ( order row ) or undef when no order carries the token;
# a token on any other order (another website, another guest, a customer's) is refused/token-in-use, in words that name nothing
sub existing ( $class, $op, $client, $token, $web, $g ) {
    my $rows = $client->model('sale.order')->search_read( [ [ 'access_token', '=', $token ] ], [qw(name state partner_id website_id)], order => 'id', limit => 2 );
    return undef if !@$rows;
    $class->_in_use if @$rows > 1;
    my ($o) = @$rows;
    $class->_in_use if ( Odoo::Pack::Shop::Common::id_of( $o->{website_id} ) // 0 ) != $web->{id};
    my $pid = Odoo::Pack::Shop::Common::id_of( $o->{partner_id} );
    my ($p) = $pid ? @{ $client->model('res.partner')->read( [$pid], [qw(email phone parent_id website_id)] ) } : ();
    $class->_in_use if !$p || Odoo::Pack::Shop::Common::id_of( $p->{parent_id} ) || !Odoo::Pack::Shop::Common::id_of( $p->{website_id} );
    my $has_login = $client->model('res.users')->search_read( [ [ 'partner_id', '=', $pid ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], ['partner_id'], limit => 1 );
    $class->_in_use if @$has_login;
    my $same = length $g->{email} ? lc _text( $p->{email} ) eq lc $g->{email} : length $g->{phone} ? _text( $p->{phone} ) eq $g->{phone} : 0;
    $class->_in_use if !$same;
    return $o;
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $g = $self->guest_fields( $self, $self->all_params );
    Odoo::Error->throw( kind => 'usage', message => 'shop.guest_basket: give an email address or a phone number', fix => 'a guest gives at least one of email and phone' )
        if !length $g->{email} && !length $g->{phone};
    my $token = $self->param('access_token');
    Odoo::Error->throw( kind => 'usage', message => 'shop.guest_basket: access_token must be at least 32 characters of A-Za-z0-9_- (and at most 128)', fix => 'make one with a random generator, such as a UUID without its dashes doubled' )
        if defined $token && $token !~ /\A[A-Za-z0-9_-]{32,128}\z/;
    my $rows = Odoo::Pack::Shop::BasketFrom->rows( $self, $self->param('lines') );
    my $country = length $g->{country} ? $self->country_of( $self, $g->{country} ) : undef;
    my $web = $C->website($self);
    my $plan = $self->new_plan( $C->plan_args($self) );
    # a token the caller chose: a repeat of the same request finds the quotation it made and answers it
    if ( defined $token ) {
        my $o = $self->existing( $self, $self->service_client, $token, $web, $g );
        if ($o) {
            $plan->add( bucket => 'existing', action => 'custom', kind => 'guest-basket-found', handler => $self->op_name, model => 'sale.order', id => $o->{id}, key => "order:$o->{id}",
                vals => { order => $o->{id} }, calls => [ [ 'sale.order', 'read' ], [ 'sale.order', 'search_read' ], [ 'res.partner', 'read' ], [ 'res.users', 'search_read' ] ],
                line => "the access token already names this guest's quotation (order $o->{id}): it is answered, nothing is made" );
            return $plan;
        }
    }
    my $st  = $C->stock( $self, [ map { $_->{variant} } @$rows ], bands => 0 );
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
    my $who = length $g->{name} ? $g->{name} : length $g->{email} ? $g->{email} : $g->{phone};
    $plan->add( bucket => 'basket', action => 'custom', kind => 'guest-basket', handler => $self->op_name, model => 'sale.order', key => 'basket', ref => 'basket', support => 1,
        vals => { partner => { name => $who, ( length $g->{email} ? ( email => $g->{email} ) : () ), type => 'contact', website_id => $web->{id},
                ( map { length $g->{$_} ? ( $_ => $g->{$_} ) : () } qw(street street2 city zip phone) ), ( $country ? ( country_id => $country->{id} ) : () ),
                ( $C->public_pricelist($self) ? ( property_product_pricelist => $C->public_pricelist($self) ) : () ) },
            order => { website_id => $web->{id}, warehouse_id => $web->{warehouse_id}, ( $web->{team_id} ? ( team_id => $web->{team_id} ) : () ), ( defined $token ? ( access_token => $token ) : () ) } },
        calls => [ [ 'res.partner', 'create' ], [ 'res.partner', 'read' ], [ 'sale.order', 'create' ], [ 'sale.order', 'read' ], [ 'sale.order', 'search_read' ] ],
        line => "make a new partner for the guest $who and a basket for them on $web->{name}, in $web->{warehouse}; the guest holds it by its token" );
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
    if ( ( $c->{kind} // '' ) eq 'guest-basket-found' ) {
        my ($o) = @{ $client->model('sale.order')->read( [ $c->{id} ], [qw(name state partner_id)] ) };
        Odoo::Error->throw( kind => 'fault', message => "sale.order $c->{id} is not there", fix => 'plan again' ) if !$o;
        return { id => $c->{id}, after => { state => $o->{state} },
            returned => { order => $c->{id}, name => Odoo::Pack::Shop::Common::text( $o->{name} ), partner => Odoo::Pack::Shop::Common::id_of( $o->{partner_id} ), existing => 1 } };
    }
    Odoo::Error->throw( kind => 'usage', message => "shop.guest_basket: cannot apply a change of kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'guest-basket';
    # a token the caller chose is on no other order, asked again now that the order is about to be made (a second call of the same request may have made it since the plan)
    if ( defined $v->{order}{access_token} ) {
        my $have = $client->model('sale.order')->search_read( [ [ 'access_token', '=', $v->{order}{access_token} ] ], ['name'], limit => 1 );
        $class->_in_use if @$have;
    }
    my $pid = $client->model('res.partner')->create( $v->{partner} );
    my $p   = $client->model('res.partner')->read_one( $pid, [qw(name email parent_id)] )
        // Odoo::Error->throw( kind => 'fault', message => "read-back found no record $pid on res.partner" );
    my $m   = $client->model('sale.order');
    # the order's portal token, made as Odoo's _portal_ensure_token does, here at apply so that it is in no plan, journal or note (the caller's own token is in the order values)
    my $token = $v->{order}{access_token} // Odoo::Pack::Shop::Common->new_token;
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
    return { action => 'skip', bucket => 'unchanged', key => "undo:sale.order $entry->{id}", model => 'sale.order', id => $entry->{id},
        reason => "the access token already named sale.order $entry->{id} and nothing was made: there is nothing to undo" } if ( $entry->{kind} // '' ) eq 'guest-basket-found' && $entry->{id};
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
