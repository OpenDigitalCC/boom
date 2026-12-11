package Odoo::Pack::Shop::GuestMatch;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Util;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::GuestMatch - shop.guest_match: a guest's order, moved to the existing customer who holds the same email address

=head1 DESCRIPTION

The site calls it for a guest's order only after it has confirmed the guest's email address itself (a code mailed to it, say); OOM takes that
on the site's word. The order is named with its C<access_token> (the guest holds it; compared in constant time with the order's own, a wrong
one is C<refused/not-yours>). The customers the guest's address could be are the active C<res.partner> records other than the guest's own
whose C<email>, trimmed and compared without case, equals the guest partner's, reduced to their C<commercial_partner_id>. Exactly one distinct
commercial partner is a match; none is C<none> and more than one is C<ambiguous>, and then nothing is written.

A match makes the order's C<partner_id> and C<partner_invoice_id> the customer, and the guest's partner a delivery address of the customer
(C<parent_id> the customer, C<type> C<delivery>), which stays the order's C<partner_shipping_id>: the address the guest typed is kept and
nothing is archived. The customer follows the order, as a basket's customer does. Odoo itself works out the pricelist and the fiscal position
again from the new partner when the order is written.

The order must be a draft or sent quotation, or a confirmed order, of the website. The partner must be a guest's: a partner that has a parent
or holds a login is an account holder's, and is refused C<refused/not-a-guest>. The answer is C<outcome> (C<matched>, C<none>, C<ambiguous>),
C<order> and, when matched, C<partner> (the customer's id). It never carries the customer's name or email, in the answer, the plan or the
journal: a guest must not learn who holds an address. It runs as the service credential alone, for no person (it declares C<service_only>:
C<act_as> or C<act_as_conf>, C<person: none> and the reason C<guest-email-confirmed> in every audit line), and the config's C<service_only_allow>
must name it, else it is C<refused/not-permitted>; the request's own credential, a portal login's included, is accepted and not used. The revert puts the order's partners and the guest partner's parent and type back as they were. See
F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.guest_match' }
sub acts_for ($class) { 0 }
sub service_only ($class) { 1 }
sub service_reason ($class) { 'guest-email-confirmed' }
sub summary ($class) { 'Move a guest\'s order to the one existing customer who holds the guest\'s email address (the site has confirmed the address)' }
sub params ($class) {
    return {
        order        => { type => 'int', required => 1, help => 'the guest\'s order' },
        access_token => { type => 'str', required => 1, help => 'the order\'s access token (shop.guest_basket gave it); proved in constant time, kept in no plan' },
        website      => { type => 'int', help => 'the website; default the first' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Shop::Common->scope( { 'sale.order' => ['read'], 'res.partner' => [ 'read', 'search_read' ], 'res.users' => [ 'search', 'search_read' ] } );
}
sub write_scope ($class) { return { 'sale.order' => ['write'], 'res.partner' => ['write'] } }
sub buckets ($class) { [ { name => 'match', meaning => 'the order moves to the one customer who holds the guest\'s email address; nothing is written when there is none or more than one' } ] }
sub holds ($class) { [] }

sub _id ($v) { Odoo::Pack::Shop::Common::id_of($v) }
sub _ctext ($v) { Odoo::Pack::Shop::Common::text($v) }
sub _text ($v) { $v = '' if !defined $v || ref $v; $v =~ s/\A\s+|\s+\z//g; return $v }

# the customer a guest partner's address names: ( outcome, commercial partner id )
sub find ($class, $client, $guest, $email) {
    my $addr = lc _text($email);
    return ('none') if !length $addr;
    my $rows = $client->model('res.partner')->search_read( [ [ 'email', 'ilike', $addr ], [ 'id', '!=', $guest ] ], [qw(email commercial_partner_id website_id parent_id)], order => 'id' );
    my @same = grep { lc _text( $_->{email} ) eq $addr } @$rows;
    # a guest partner is the shape shop.guest_basket makes (website set, no parent, no login, active); a leftover one from an earlier unmatched order is not a customer
    # and must not make a returning guest ambiguous. A partner made by shop.signup has a login, and a customer staff made has no website: both still count.
    my %has_login;
    if ( my @maybe = map { $_->{id} } grep { Odoo::Pack::Shop::Common::id_of( $_->{website_id} ) && !Odoo::Pack::Shop::Common::id_of( $_->{parent_id} ) } @same ) {
        $has_login{ Odoo::Pack::Shop::Common::id_of( $_->{partner_id} ) } = 1
            for @{ $client->model('res.users')->search_read( [ [ 'partner_id', 'in', \@maybe ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], ['partner_id'] ) };
    }
    my %c;
    for my $r (@same) {
        next if Odoo::Pack::Shop::Common::id_of( $r->{website_id} ) && !Odoo::Pack::Shop::Common::id_of( $r->{parent_id} ) && !$has_login{ $r->{id} };
        my $cp = Odoo::Pack::Shop::Common::id_of( $r->{commercial_partner_id} ) // $r->{id};
        next if $cp == $guest;
        $c{$cp} = 1;
    }
    my @c = sort { $a <=> $b } map { 0 + $_ } keys %c;    # numbers: a hash key is a string, and Odoo wants an integer id in a command
    return ('none') if !@c;
    return ('ambiguous') if @c > 1;
    return ( 'matched', $c[0] );
}

sub _order ($class, $client, $id) {
    my ($o) = @{ $client->model('sale.order')->read( [$id], [qw(state partner_id partner_invoice_id partner_shipping_id website_id access_token)] ) };
    return $o;
}

sub _guest ($class, $client, $order) {
    my $pid = Odoo::Pack::Shop::Common::id_of( $order->{partner_id} );
    my ($p) = $pid ? @{ $client->model('res.partner')->read( [$pid], [qw(email parent_id type)] ) } : ();
    Odoo::Error->throw( kind => 'refused', code => 'not-a-guest', message => "sale.order $order->{id} has no partner", fix => 'name a guest\'s order' ) if !$p;
    my $user = $client->model('res.users')->search( [ [ 'partner_id', '=', $pid ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], limit => 1 );
    Odoo::Error->throw( kind => 'refused', code => 'not-a-guest', message => "the partner of sale.order $order->{id} is not a guest's: it has a parent or holds a login",
        fix => 'shop.guest_match is for the order of a guest, which shop.guest_basket made' ) if Odoo::Pack::Shop::Common::id_of( $p->{parent_id} ) || @$user;
    return $p;
}

sub plan ($self) {
    my $C      = 'Odoo::Pack::Shop::Common';
    my $client = $self->service_client;
    $C->need( $self, $client );
    my $web = $C->site( $client, $self->param('website') );
    my $id  = $self->param('order');
    my $tok = $self->param('access_token');
    Odoo::Error->throw( kind => 'usage', message => 'shop.guest_match: access_token must not be empty', fix => 'give the token the guest\'s basket was made with' ) if !length $tok;
    my $o = $self->_order( $client, $id );
    # compared even when there is nothing to compare with, so the time does not say whether the order is there
    my $have = $o ? _ctext( $o->{access_token} ) : '';
    my $same = Odoo::Util::const_eq( $tok, $have ) ? 1 : 0;
    $C->not_yours( 'sale.order', $id ) if !$o || !length $have || !$same;
    my $state = _ctext( $o->{state} );
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $id is " . ( length $state ? $state : 'in no state' ) . ", not a draft, sent or confirmed order of $web->{name}",
        fix => 'a guest is matched while the order is a quotation or confirmed' ) if $state !~ /\A(?:draft|sent|sale)\z/ || ( _id( $o->{website_id} ) // 0 ) != $web->{id};
    my $g = $self->_guest( $client, $o );
    my ( $outcome, $cust ) = $self->find( $client, $o->{partner_id}[0], $g->{email} );
    my $plan = $self->new_plan( $C->plan_args($self) );
    $plan->note("planning found: $outcome" . ( $outcome eq 'matched' ? ' (one customer holds the address)' : '; nothing will be written' ));
    $plan->add( bucket => 'match', action => 'custom', kind => 'guest-match', handler => $self->op_name, model => 'sale.order', id => $id, key => "order:$id",
        vals => { order => $id, guest => $o->{partner_id}[0] },
        calls => [ [ 'sale.order', 'read' ], [ 'res.partner', 'read' ], [ 'res.partner', 'search_read' ], [ 'res.users', 'search' ], [ 'res.users', 'search_read' ], [ 'res.partner', 'write' ], [ 'sale.order', 'write' ] ],
        line => "match the guest of order $id to the one existing customer who holds the guest's email address, if there is exactly one (the guest's address stays the delivery address; nothing is archived)" );
    return $plan;
}

sub apply_custom ($class, $client, $c) {
    my $kind = $c->{kind} // '';
    my $id = $c->{id};
    return $class->undo_apply( $client, $c ) if $kind eq 'unmatch-guest';
    Odoo::Error->throw( kind => 'usage', message => "shop.guest_match: cannot apply a change of kind '$kind'" ) if $kind ne 'guest-match';
    my $o = $class->_order( $client, $id ) // Odoo::Error->throw( kind => 'fault', message => "sale.order $id is not there" );
    Odoo::Error->throw( kind => 'fault', message => "sale.order $id changed since the plan: its partner is not the guest the plan was made for", fix => 'plan again' )
        if ( _id( $o->{partner_id} ) // 0 ) != $c->{vals}{guest};
    my $g = $class->_guest( $client, $o );
    my ( $outcome, $cust ) = $class->find( $client, $c->{vals}{guest}, $g->{email} );
    return { id => $id, after => { partner_id => $c->{vals}{guest} }, returned => { outcome => $outcome, order => $id } } if $outcome ne 'matched';
    my $prev = { partner_id => $c->{vals}{guest}, partner_invoice_id => _id( $o->{partner_invoice_id} ), partner_shipping_id => _id( $o->{partner_shipping_id} ),
        guest_parent => _id( $g->{parent_id} ), guest_type => _ctext( $g->{type} ) };
    my $guest = $c->{vals}{guest};
    $client->model('res.partner')->write( [$guest], { parent_id => $cust, type => 'delivery' } );
    # the shipping address is named in the same write: Odoo works it out again from the new partner otherwise, and the guest's own address would be lost
    $client->model('sale.order')->write( [$id], { partner_id => $cust, partner_invoice_id => $cust, partner_shipping_id => $guest, message_partner_ids => [ [ 4, $cust ] ] } );
    my $back = $class->_order( $client, $id );
    my ($gp) = @{ $client->model('res.partner')->read( [$guest], [qw(parent_id type)] ) };
    my @bad;
    push @bad, 'partner_id' if ( _id( $back->{partner_id} ) // 0 ) != $cust;
    push @bad, 'partner_invoice_id' if ( _id( $back->{partner_invoice_id} ) // 0 ) != $cust;
    push @bad, 'partner_shipping_id' if ( _id( $back->{partner_shipping_id} ) // 0 ) != $guest;
    push @bad, 'the guest partner\'s parent' if ( _id( $gp->{parent_id} ) // 0 ) != $cust;
    push @bad, 'the guest partner\'s type' if _ctext( $gp->{type} ) ne 'delivery';
    Odoo::Error->throw( kind => 'fault', message => "shop.guest_match: Odoo did not keep " . join( ', ', @bad ) . " on sale.order $id", fix => 'check the order in Odoo' ) if @bad;
    return { id => $id, after => { partner_id => $cust, partner_invoice_id => $cust, partner_shipping_id => $guest },
        returned => { outcome => 'matched', order => $id, partner => $cust, previous => $prev } };
}

# the revert: the order's partners and the guest partner's parent and type as they were
sub undo_custom ($class, $entry) {
    return ( undef, "cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'guest-match' || !$entry->{id};
    my $r = ref $entry->{returned} eq 'HASH' ? $entry->{returned} : {};
    return { action => 'skip', bucket => 'unchanged', key => "undo:sale.order $entry->{id}", model => 'sale.order', id => $entry->{id},
        reason => "the match of sale.order $entry->{id} found " . ( $r->{outcome} // 'nothing' ) . ' and wrote nothing: there is nothing to undo' } if ( $r->{outcome} // '' ) ne 'matched' || ref $r->{previous} ne 'HASH';
    return {
        action => 'custom', handler => $entry->{handler}, kind => 'unmatch-guest', bucket => 'undo-match', model => 'sale.order', id => $entry->{id}, key => "undo:sale.order $entry->{id}",
        vals => { order => $entry->{id}, customer => $r->{partner}, previous => $r->{previous} },
        calls => [ [ 'sale.order', 'read' ], [ 'res.partner', 'read' ], [ 'res.partner', 'write' ], [ 'sale.order', 'write' ] ],
        line => "put the partners of sale.order $entry->{id} and the guest partner's parent and type back as they were",
        reason => "sale.order $entry->{id} goes back to the guest's partner; the guest partner is no longer an address of the customer",
    };
}

sub undo_apply ($class, $client, $c) {
    my $C = 'Odoo::Pack::Shop::Common';
    my ( $id, $v ) = ( $c->{id}, $c->{vals} );
    my $p = $v->{previous};
    my $o = $class->_order( $client, $id ) // Odoo::Error->throw( kind => 'fault', message => "sale.order $id is not there" );
    Odoo::Error->throw( kind => 'fault', message => "sale.order $id was changed since the match: its partner is not the customer it was moved to", fix => 'check the order in Odoo' )
        if ( _id( $o->{partner_id} ) // 0 ) != $v->{customer};
    my $none = JSON::PP::false;
    $client->model('sale.order')->write( [$id], { partner_id => $p->{partner_id}, partner_invoice_id => $p->{partner_invoice_id} // $p->{partner_id}, partner_shipping_id => $p->{partner_shipping_id} // $p->{partner_id} } );
    $client->model('res.partner')->write( [ $p->{partner_id} ], { parent_id => ( $p->{guest_parent} // $none ), type => ( length( $p->{guest_type} // '' ) ? $p->{guest_type} : 'contact' ) } );
    my $back = $class->_order( $client, $id );
    Odoo::Error->throw( kind => 'fault', message => "sale.order $id: Odoo did not put the partner back", fix => 'check the order in Odoo' ) if ( _id( $back->{partner_id} ) // 0 ) != $p->{partner_id};
    return { id => $id, after => { partner_id => $p->{partner_id} }, returned => { order => $id, outcome => 'unmatched' } };
}

1;
