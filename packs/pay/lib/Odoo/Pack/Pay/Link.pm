package Odoo::Pack::Pay::Link;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Encode ();
use Odoo::Error;
use Odoo::Pack::Pay::Common;

=head1 NAME

Odoo::Pack::Pay::Link - pay.link: the link to the site's pay page for an order, with the order's access token

=head1 DESCRIPTION

For staff tooling or the site's operator page: the address a customer follows to pay an order on the site,
C<https://E<lt>the website's domainE<gt>E<lt>pathE<gt>?order=E<lt>nameE<gt>&access_token=E<lt>tokenE<gt>>, the values URL-encoded. The order is
named as C<pay.payable> takes it (by its name) and must be payable as C<pay.payable> decides it (the same facts: cancelled, already paid, not a
quotation, expired, nothing to pay), else it is refused with that word. A website with no C<domain> is C<refused/no-domain>. An order that holds no
C<access_token> is given one when the plan is applied, as the shop pack gives a basket its own (a random UUID, the form Odoo's
C<_portal_ensure_token> makes): it is in no plan, journal or note. The C<url> and the C<access_token> are in the caller's answer only (the result's
custom entry, never C<result.json> or the audit): the operation declares them C<secret_fields>.

It runs as the service credential alone, for no person (it declares C<service_only>, as C<pay.settle> does: C<act_as> or C<act_as_conf>, C<person: none>
and the reason C<staff-pay-link> in every audit line), and the config's C<service_only_allow> must name it, else it is C<refused/not-permitted>; the
request's own credential, a portal login's included, is accepted and not used. Pay pack, Odoo 18.0. See F<packs/pay/README.md>.

=cut

sub op_name ($class) { 'pay.link' }
sub acts_for ($class) { 0 }
sub service_only ($class) { 1 }
sub service_reason ($class) { 'staff-pay-link' }
sub summary ($class) { 'The link to the site\'s pay page for a payable order, with its access token (made if the order has none)' }
sub params ($class) {
    return {
        order   => { type => 'str', required => 1, help => 'the quotation\'s name (S00042), as pay.payable takes it' },
        path    => { type => 'str', required => 1, help => 'the site\'s pay page path, starting with / (no query, no fragment)' },
        website => { type => 'int', help => 'the website whose domain the link is on; default the first' },
    };
}
sub read_scope ($class) { Odoo::Pack::Pay::Common->scope }
sub write_scope ($class) { return { 'sale.order' => ['write'] } }
# the link and its token are secrets: in the caller's answer only, never in a file the run writes (OPS.md, "Secret report fields")
sub secret_fields ($class) { [ 'url', 'access_token' ] }
sub buckets ($class) { [ { name => 'link', meaning => 'the link is made; the order is given an access token if it has none' } ] }
sub holds ($class) { [] }

sub _refuse ( $code, $message, $fix ) { Odoo::Error->throw( kind => 'refused', code => $code, message => $message, fix => $fix ) }

# the host of a website's domain: Odoo holds a host, or a host with a scheme
sub host_of ($domain) {
    ( my $h = $domain // '' ) =~ s{\A\s+|\s+\z}{}g;
    $h =~ s{\Ahttps?://}{}i;
    $h =~ s{/+\z}{};
    return $h =~ /\A[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?(?::\d{1,5})?\z/ ? $h : '';
}

sub _enc ($v) {
    my $b = Encode::encode( 'UTF-8', "$v" );
    $b =~ s/([^A-Za-z0-9\-._~])/sprintf '%%%02X', ord $1/ge;
    return $b;
}

sub url_for ( $host, $path, $name, $token ) { return "https://$host$path?order=" . _enc($name) . '&access_token=' . _enc($token) }

sub _check_path ($path) {
    Odoo::Error->throw( kind => 'usage', message => "pay.link: parameter 'path' must start with / and hold no query, fragment, space or control character",
        fix => 'give the site\'s pay page path, such as /pay' ) if $path !~ m{\A/} || $path =~ /[?#\s\x00-\x1f\x7f]/ || length $path > 512;
    return 1;
}

# the order and the verdict, as pay.payable decides it (the same facts, read as the service login)
sub _payable ( $class, $client, $name ) {
    my $C  = 'Odoo::Pack::Pay::Common';
    my $as = $C->as($client);
    my $o  = $C->by_name( $as, $name ) or _refuse( 'not-found', "no order $name", 'check the order\'s name' );
    my $why = $C->verdict( $o, $C->transactions( $as, $o->{id} ) );
    _refuse( $why, "the order $name cannot be paid: $why", 'pay.payable gives the facts (state, validity_date, transactions)' ) if $why;
    return $o;
}

sub plan ($self) {
    my $C      = 'Odoo::Pack::Pay::Common';
    my $client = $self->service_client;
    my ( $name, $path ) = ( $self->param('order'), $self->param('path') );
    Odoo::Error->throw( kind => 'usage', message => "pay.link: parameter 'order' must not be empty", fix => 'name the quotation (S00042)' ) if !length $name;
    _check_path($path);
    $C->need( $self, $client );
    my $web  = $C->site( $client, $self->param('website') );
    my $host = host_of( $web->{domain} );
    _refuse( 'no-domain', "website $web->{name} has no domain", 'set the website\'s domain in Odoo (Website settings): the link is on it' ) if !length $host;
    my $o = $self->_payable( $client, $name );
    my $plan = $self->new_plan;
    $plan->add( bucket => 'link', action => 'custom', kind => 'link', handler => $self->op_name, model => 'sale.order', id => $o->{id}, key => "order:$o->{id}",
        vals => { order => $o->{id}, name => $name, path => $path, website => $web->{id} }, before => { state => Odoo::Pack::Pay::Common::text( $o->{state} ) },
        calls => [ [ 'sale.order', 'search_read' ], [ 'sale.order', 'write' ], [ 'sale.order', 'read' ], [ 'payment.transaction', 'search_read' ], [ 'website', 'search_read' ] ],
        line => "make the pay link for $name at $host$path" . ( length Odoo::Pack::Pay::Common::text( $o->{access_token} ) ? '' : '; the order has no access token, one is made when this is applied' ) );
    return $plan;
}

sub apply_custom ( $class, $client, $c ) {
    my $C = 'Odoo::Pack::Pay::Common';
    Odoo::Error->throw( kind => 'usage', message => "pay.link: cannot apply a change of kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'link';
    my $v = $c->{vals};
    _check_path( $v->{path} );
    my $web  = $C->site( $client, $v->{website} );
    my $host = host_of( $web->{domain} );
    _refuse( 'no-domain', "website $web->{name} has no domain", 'set the website\'s domain in Odoo (Website settings): the link is on it' ) if !length $host;
    my $o = $class->_payable( $client, $v->{name} );
    my $token = Odoo::Pack::Pay::Common::text( $o->{access_token} );
    if ( !length $token ) {
        $token = $C->new_token;
        $client->model('sale.order')->write( [ $o->{id} ], { access_token => $token } );
        my ($back) = @{ $client->model('sale.order')->read( [ $o->{id} ], ['access_token'] ) };
        Odoo::Error->throw( kind => 'fault', message => "pay.link: Odoo did not keep the access token on $v->{name}", fix => 'check the order in Odoo' )
            if Odoo::Pack::Pay::Common::text( $back->{access_token} ) ne $token;
    }
    return {
        id => $o->{id}, after => { access_token => 'set' }, returned => { order => $v->{name} },
        secret => { url => url_for( $host, $v->{path}, $v->{name}, $token ), access_token => $token },
    };
}

1;
