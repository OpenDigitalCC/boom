package Odoo::Pack::Pay::Payable;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Pay::Common;

=head1 NAME

Odoo::Pack::Pay::Payable - pay.payable: whether an order can be paid now, for how much, and the quotation's version

=head1 DESCRIPTION

For a quotation named with the portal access token its customer holds, or for the signed-in customer's current basket: whether
it can be paid (C<payable>), the reason when it cannot (C<refusal>) with the facts Odoo holds beside it, the order's name, the
amount and currency, the partner's name and the quotation's version (C<v1:> and a SHA-256 of the order's totals and lines; see
L<Odoo::Pack::Pay::Common/version>). The token is compared in constant time, and a wrong token is C<refused/not-found>, the same
answer as an order that is not there. Nothing is written. See F<packs/pay/README.md>.

=cut

sub op_name ($class) { 'pay.payable' }
sub summary ($class) { 'Whether an order can be paid now: the amount, the reason when it cannot, and the quotation\'s version' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        order        => { type => 'str', help => 'the quotation\'s name (S00042); omitted for the signed-in customer\'s current basket' },
        access_token => { type => 'str', help => 'the portal token of the order the customer holds; required with order, refused without it' },
        website      => { type => 'int', help => 'the website a basket is of; default the first (a basket call only)' },
    };
}
sub read_scope ($class) { Odoo::Pack::Pay::Common->scope }
# the basket path's order token is a secret: it is in the caller's answer only, never in report.json or an audit line (docs/specs/pay-54.md)
sub secret_fields ($class) { ['access_token'] }
sub fields ($class) {
    return [ { name => 'payable', meaning => '1 when the order can be paid now' }, { name => 'refusal', meaning => 'the reason when it cannot (absent when payable)' },
        { name => 'order', meaning => 'the order\'s name, when an order was found' }, { name => 'version', meaning => 'the quotation\'s version, v1: and a hash' },
        { name => 'access_token', meaning => 'the basket\'s order token, basket path only, when payable and the order holds one; a secret: for the basket\'s owner, kept server-side' } ];
}

sub report ($self) {
    my $C = 'Odoo::Pack::Pay::Common';
    my $name = $self->param('order');
    my $token = $self->param('access_token');
    Odoo::Error->throw( kind => 'usage', message => 'pay.payable: parameter \'access_token\' is required with \'order\'',
        fix => 'give the portal token the customer holds, or omit order for the signed-in customer\'s current basket' ) if defined $name && !( defined $token && length $token );
    Odoo::Error->throw( kind => 'usage', message => 'pay.payable: parameter \'access_token\' goes with \'order\' and means nothing without it',
        fix => 'omit access_token for a basket' ) if !defined $name && defined $token;
    Odoo::Error->throw( kind => 'usage', message => 'pay.payable: parameter \'order\' must not be empty', fix => 'name the quotation (S00042), or omit order for the basket' )
        if defined $name && !length $name;
    $C->need( $self, $self->service_client );
    my $o;
    if ( defined $name ) {
        $o = $C->named( $self, $name, $token );
        # one answer for an order that is not there, one with no token and a token that is wrong: the token cannot be used to find which orders exist
        Odoo::Error->throw( kind => 'refused', code => 'not-found', message => 'no such order for that token',
            fix => 'check the order\'s name and the access token the customer holds' ) if !$o;
    }
    else {
        $o = $C->basket($self);
        return { payable => 0, refusal => 'not-found', live => 1 } if !$o;
    }
    my $txs   = $C->transactions( $self, $o->{id} );
    my $lines = $C->lines( $self, $o );
    my $cur   = $C->currency( $self, Odoo::Pack::Pay::Common::id_of( $o->{currency_id} ) );
    my $why   = $C->verdict( $o, $txs );
    return {
        payable => $why ? 0 : 1, ( $why ? ( refusal => $why ) : () ),
        order => Odoo::Pack::Pay::Common::text( $o->{name} ), state => Odoo::Pack::Pay::Common::text( $o->{state} ),
        validity_date => Odoo::Pack::Pay::Common::text( $o->{validity_date} ), transactions => $txs,
        amount => $C->decimal( $o->{amount_total}, $cur->{places} ), currency => $cur->{code}, partner_name => Odoo::Pack::Pay::Common::name_of( $o->{partner_id} ) // '',
        version => $C->version( $self, $o, $lines ), live => 1,
        # the basket path (no order given) hands the found order's token to its owner; an order named with its token already has it held.
        # Only a token the order holds is returned: this read makes none (the shop pack gives a basket its token when it makes it)
        ( !defined $name && !$why && length Odoo::Pack::Pay::Common::text( $o->{access_token} ) ? ( access_token => Odoo::Pack::Pay::Common::text( $o->{access_token} ) ) : () ),
    };
}

1;
