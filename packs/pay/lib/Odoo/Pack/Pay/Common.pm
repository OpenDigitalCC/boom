package Odoo::Pack::Pay::Common;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Digest::SHA ();
use Encode ();
use Odoo::Error;
use Odoo::Util;

=head1 NAME

Odoo::Pack::Pay::Common - what the pay operations share (not an operation)

=head1 DESCRIPTION

Helpers of the C<pay.*> operations (docs/specs/pay-48.md). Nothing here chooses a posting: a journal, a payment method line or an
account is never read from a default, a config or a guess; where a later operation needs one, the caller gives it.

=cut

# the one series the pack is for (the owner's ruling of 30/11/2026): 16, 17 and 19 are not probed
my $SERIES = 18;

# what the pack stands on: a model and a field it brings (fields_get is Odoo's own answer; the service login may not read
# ir.module.module, so the modules are not asked for by name)
my @STANDS_ON = (
    [ payment         => 'payment.transaction',            'provider_reference' ],
    [ sale            => 'payment.transaction',            'sale_order_ids' ],
    [ account_payment => 'account.payment.method.line',    'payment_provider_id' ],
    [ website_sale    => 'sale.order',                     'website_id' ],
);
my %GATE;    # "url|db" => time the server was last seen to hold them

=head2 need($op, $client)

Refuses C<refused/not-applicable> unless the server is Odoo 18 and holds what the pack stands on. C<$client> is the one the
operation reads with (the service login's for an operation that acts for a person, the operation's own for one that does not).
Asked once in five minutes.

=cut

# Common is not an operation. The operations that call it declare acts_for, and the pack lint reads this file for the calls it
# makes on their behalf (person, service_client), so it declares the same.
sub acts_for ($class) { 1 }

sub need ( $class, $op, $client ) {
    my $series = $client->server_series;
    Odoo::Error->throw( kind => 'refused', code => 'not-applicable',
        message => $op->op_name . " is not applicable here: the pay pack is proved on Odoo $SERIES and this server is $series",
        fix => "run the pay pack against an Odoo $SERIES server" ) if $series != $SERIES;
    my $cfg = $op->ctx->config;
    my $key = join '|', map { $cfg->get($_) // '' } qw(url db);
    return 1 if ( $GATE{$key} // 0 ) > time - 300;
    my @lack;
    for my $c (@STANDS_ON) {
        my ( $module, $model, $field ) = @$c;
        my $f = eval { $client->model($model)->fields };
        push @lack, $module if !$f || !$f->{$field};
    }
    my %seen;
    @lack = grep { !$seen{$_}++ } @lack;
    Odoo::Error->throw( kind => 'refused', code => 'not-applicable',
        message => $op->op_name . ' is not applicable here: the module' . ( @lack > 1 ? 's ' : ' ' ) . join( ', ', @lack ) . ( @lack > 1 ? ' are' : ' is' ) . ' not installed',
        fix => 'install ' . join( ', ', @lack ) . ' on the Odoo server' ) if @lack;
    return $GATE{$key} = time;
}

# a many2one as read: [ id, name ], or false
sub id_of ($v) { return ref $v eq 'ARRAY' ? $v->[0] : ( ref $v || !$v ? undef : $v ) }
sub name_of ($v) { return ref $v eq 'ARRAY' ? $v->[1] : undef }
sub text ($v) { return ( ref $v || !defined $v || $v eq '0' || $v eq '' ) ? '' : "$v" }
sub flag ($v) { return $v ? 1 : 0 }
sub num ($v) { return defined $v && !ref $v ? 0 + $v : 0 }

=head2 scope(\%more)

The read scope of an operation that reads an order: the order, its lines, its transactions, the currency and the website.

=cut

sub scope ( $class, %more ) {
    my %s = (
        'sale.order'          => [ 'read', 'search_read' ],
        'sale.order.line'     => ['search_read'],
        'payment.transaction' => ['search_read'],
        'res.currency'        => ['read'],
        'website'             => ['search_read'],
        %more,
    );
    return \%s;
}

# the fields of an order the pack reads. carrier_id is the delivery module's: asked for only where the server has it.
my @ORDER_FIELDS = qw(name state partner_id currency_id pricelist_id fiscal_position_id amount_untaxed amount_tax amount_total
    validity_date access_token order_line website_id);
my @LINE_FIELDS = qw(product_id product_uom_qty product_uom price_unit discount tax_id price_subtotal price_total display_type is_delivery);

sub order_fields ( $class, $client ) {
    my $f = eval { $client->model('sale.order')->fields } // {};
    return [ @ORDER_FIELDS, ( $f->{carrier_id} ? ('carrier_id') : () ) ];
}

=head2 website($op)

The website a basket is of: the operation's C<website> parameter, else the first by sequence. C<refused/no-website> when there is none.

=cut

sub website ( $class, $op ) {
    my $id = $op->param('website');
    my ($w) = @{ $op->service_client->model('website')->search_read( ( defined $id ? [ [ 'id', '=', $id ] ] : [] ), ['name'], order => 'sequence, id', limit => 1 ) };
    Odoo::Error->throw( kind => 'refused', code => 'no-website', message => defined $id ? "website $id is not there" : 'the server has no website',
        fix => 'make the website in Odoo (the website_sale module), or name one with the website parameter' ) if !$w;
    return $w->{id};
}

=head2 basket($op)

The person's newest draft quotation of the website for their own partner (the shop pack's basket rule), or undef.

=cut

sub basket ( $class, $op ) {
    my $web = $class->website($op);
    my $svc = $op->service_client;
    my ($o) = @{ $svc->model('sale.order')->search_read(
        [ [ 'partner_id', '=', $op->person->{partner_id} ], [ 'state', '=', 'draft' ], [ 'website_id', '=', $web ] ],
        $class->order_fields($svc), order => 'id desc', limit => 1 ) };
    return $o;
}

=head2 named($op, $name, $token)

The order called C<$name> whose C<access_token> is C<$token>, or undef. The token is compared in constant time
(C<Odoo::Util::const_eq>) with the order's own, and a missing order, an order with no token and a wrong token are the same undef,
so a caller cannot tell which it was.

=cut

sub named ( $class, $op, $name, $token ) {
    my $svc = $op->service_client;
    my ($o) = @{ $svc->model('sale.order')->search_read( [ [ 'name', '=', $name ] ], $class->order_fields($svc), order => 'id', limit => 1 ) };
    return undef if !$o;
    return Odoo::Util::const_eq( $token, text( $o->{access_token} ) ) ? $o : undef;
}

=head2 service_only($client, $op_name)

Refuses C<refused/service-only> unless the credential C<$client> holds is not a portal or public login: C<pay.link> runs as the service login itself
and is never run by a visitor or a signed-in customer. Odoo's own answer is asked, the login's C<res.users> C<share> flag read as that login; a
login that cannot be read is refused the same, since it cannot be shown to be staff.

=cut

sub service_only ( $class, $client, $name ) {
    my ($u) = eval { @{ $client->model('res.users')->read( [ $client->uid ], ['share'] ) } };
    Odoo::Error->throw( kind => 'refused', code => 'service-only', message => "$name runs as the service login: a visitor's or a customer's login may not run it",
        fix => 'run it from the site\'s server or its operator page with the service credential' ) if !$u || flag( $u->{share} );
    return 1;
}

=head2 new_token

A fresh order access token: a random version 4 UUID from /dev/urandom, the form Odoo's C<_portal_ensure_token> makes (the shop pack makes a
basket's the same way).

=cut

sub new_token ($class) {
    open my $r, '<:raw', '/dev/urandom' or Odoo::Error->throw( kind => 'config', message => "cannot read /dev/urandom: $!" );
    read( $r, my $b, 16 ) == 16 or Odoo::Error->throw( kind => 'config', message => 'short read from /dev/urandom' );
    close $r;
    substr( $b, 6, 1 ) = chr( ( ord( substr $b, 6, 1 ) & 0x0f ) | 0x40 );
    substr( $b, 8, 1 ) = chr( ( ord( substr $b, 8, 1 ) & 0x3f ) | 0x80 );
    return join '-', unpack 'H8 H4 H4 H4 H12', $b;
}

=head2 site($client, $id)

The website C<$id>, else the first by sequence, as C<< { id, name, domain } >> (C<domain> as Odoo holds it: a host, or a host with a scheme). C<refused/no-website> when there is none.

=cut

sub site ( $class, $client, $id ) {
    my ($w) = @{ $client->model('website')->search_read( ( defined $id ? [ [ 'id', '=', $id ] ] : [] ), [qw(name domain)], order => 'sequence, id', limit => 1 ) };
    Odoo::Error->throw( kind => 'refused', code => 'no-website', message => defined $id ? "website $id is not there" : 'the server has no website',
        fix => 'make the website in Odoo (the website_sale module), or name one with the website parameter' ) if !$w;
    return { id => $w->{id}, name => text( $w->{name} ), domain => text( $w->{domain} ) };
}

=head2 by_name($op, $name)

The order called C<$name>, whatever its token (C<pay.record> names an order it was told of by the caller that holds the token), or undef.

=cut

sub by_name ( $class, $op, $name ) {
    my $svc = $op->service_client;
    my ($o) = @{ $svc->model('sale.order')->search_read( [ [ 'name', '=', $name ] ], $class->order_fields($svc), order => 'id', limit => 1 ) };
    return $o;
}

=head2 as($client)

An object that answers C<service_client> with C<$client>, for the helpers above where an apply (which holds a client and no operation) runs them.

=cut

sub as ( $class, $client ) { return bless { c => $client }, 'Odoo::Pack::Pay::AsClient' }

package Odoo::Pack::Pay::AsClient;

sub service_client { $_[0]{c} }
sub param { undef }

package Odoo::Pack::Pay::Common;

=head2 lines($op, $order)

The order's lines, by id, as read.

=cut

sub lines ( $class, $op, $o ) {
    my $ids = $o->{order_line} // [];
    return [] if !@$ids;
    my $rows = $op->service_client->model('sale.order.line')->search_read( [ [ 'order_id', '=', $o->{id} ] ], [ @LINE_FIELDS, 'id' ], order => 'id' );
    return $rows;
}

=head2 transactions($op, $order_id)

The order's payment transactions as C<< { id, state } >>, by id.

=cut

sub transactions ( $class, $op, $id ) {
    my $rows = $op->service_client->model('payment.transaction')->search_read( [ [ 'sale_order_ids', 'in', [$id] ] ], [qw(state)], order => 'id' );
    return [ map { +{ id => $_->{id}, state => text( $_->{state} ) } } @$rows ];
}

=head2 currency($op, $id)

C<< { code, places } >>: the ISO code of the currency and its decimal places, as Odoo holds them.

=cut

sub currency ( $class, $op, $id ) {
    my ($c) = @{ $op->service_client->model('res.currency')->read( [$id], [qw(name decimal_places)] ) };
    return { code => text( $c->{name} ), places => defined $c->{decimal_places} ? 0 + $c->{decimal_places} : 2 };
}

=head2 decimal($number, $places)

A decimal string of C<$number> to C<$places> places (C<14.4> to 2 places is C<14.40>).

=cut

sub decimal ( $class, $n, $places = 2 ) { return sprintf( '%.*f', $places, num($n) ) }

=head2 today

The date today in UTC, C<YYYY-MM-DD>.

=cut

sub today ($class) {
    my @t = gmtime;
    return sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
}

=head2 version($op, $order, $lines)

The quotation's version: C<v1:> and the hex SHA-256 of a canonical JSON document (keys sorted) of what the customer is asked to pay for. The order's
C<write_date> cannot stand for it: a line written on its own does not move the order's (docs/MAPPER-SPEC.md section 9).

=over 4

=item * the order: C<currency> (id), C<pricelist> (id), C<fiscal_position> (id), C<carrier> (id; null on a server with no
delivery module), C<amount_untaxed>, C<amount_tax>, C<amount_total>;

=item * its lines, by id: C<product> (id), C<quantity>, C<uom> (id), C<price_unit>, C<discount>, C<taxes> (ids, sorted),
C<subtotal>, C<total>, C<display_type> (text, empty for a product line) and C<delivery> (1 or 0).

=back

A number is written as the number Odoo returned, with no trailing zeros (C<2.0> is C<2>), so the same quotation gives the same
version over JSON-RPC and XML-RPC. Changing this list changes every version, and so changes the C<v1> before the hash.

=cut

sub version ( $class, $op, $o, $lines ) {
    my $n = sub ($v) { return 0 + num($v) };
    my $doc = {
        currency => id_of( $o->{currency_id} ), pricelist => id_of( $o->{pricelist_id} ), fiscal_position => id_of( $o->{fiscal_position_id} ),
        carrier => id_of( $o->{carrier_id} ), amount_untaxed => $n->( $o->{amount_untaxed} ), amount_tax => $n->( $o->{amount_tax} ), amount_total => $n->( $o->{amount_total} ),
        lines => [ map { +{
            product => id_of( $_->{product_id} ), quantity => $n->( $_->{product_uom_qty} ), uom => id_of( $_->{product_uom} ), price_unit => $n->( $_->{price_unit} ),
            discount => $n->( $_->{discount} ), taxes => [ sort { $a <=> $b } map { 0 + $_ } @{ $_->{tax_id} // [] } ], subtotal => $n->( $_->{price_subtotal} ),
            total => $n->( $_->{price_total} ), display_type => text( $_->{display_type} ), delivery => flag( $_->{is_delivery} ),
        } } sort { $a->{id} <=> $b->{id} } @$lines ],
    };
    return 'v1:' . Digest::SHA::sha256_hex( _canon($doc) );
}

=head2 verdict($order, $transactions)

The reason an order cannot be paid, as C<< ( refusal, facts ) >>: the first of C<cancelled> (the order is cancelled), C<already-paid>
(a transaction of the order is C<done> or C<authorized>), C<not-a-quotation> (a state other than draft and sent), C<expired>
(C<validity_date> before today, in UTC) and C<nothing-to-pay> (the total is zero); undef when none holds. Each is a fact read
from Odoo, and the same facts are reported beside it.

=cut

sub verdict ( $class, $o, $txs ) {
    my $state = text( $o->{state} );
    return 'cancelled' if $state eq 'cancel';
    return 'already-paid' if grep { $_->{state} eq 'done' || $_->{state} eq 'authorized' } @$txs;
    return 'not-a-quotation' if $state ne 'draft' && $state ne 'sent';
    my $valid = text( $o->{validity_date} );
    return 'expired' if length $valid && $valid lt $class->today;
    return 'nothing-to-pay' if abs( num( $o->{amount_total} ) ) < 1e-9;
    return undef;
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
