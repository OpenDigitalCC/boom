package Odoo::Pack::Pay::Settle;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Pack::Pay::Record';
use Odoo::Error;
use Odoo::Pack::Pay::Common;

=head1 NAME

Odoo::Pack::Pay::Settle - pay.settle: record a payment the provider confirmed, with no customer session

=head1 DESCRIPTION

C<pay.record> for a payment confirmed by the provider's signed event, when no customer is signed in (docs/specs/pay-51.md). It
is a separate operation so that the audit and the operator always see that a payment was recorded with no person: a person-bound
call and a person-less one are never one call with a flag.

It runs as the service credential alone (C<act_as_conf> in-process, C<act_as> through oomd), for no person: it declares
C<service_only>, never C<acts_for>, so it never asks for a person, and a request that carries a session is accepted and the person
is not used. Every call to Odoo goes through the service login, and every audit line names it, with C<person: none> and the reason
C<provider-confirmed>. Without a service credential it is C<refused/no-service-credential>. A config may turn it off,
C<pay_settle = off> (default C<on>): the operation is then C<refused/not-permitted>, naming the key, at plan and again at apply.

Its parameters are C<pay.record>'s and one more, C<access_token>, the order's customer access token (the one C<pay.payable> took
for the order). The token binds the call to the order: an order that is not there and a token that does not match are one
C<refused/not-found>, with one message, and the token is compared in constant time (C<Odoo::Util::const_eq>). It is proved when the
plan is made, after the idempotency rule, and is in no plan, journal, audit line, note or answer.

The rules, the refusals and the answer are C<pay.record>'s, in the same order: idempotent on (provider, PaymentIntent) first, so a
retry after a success is C<recorded> even when the token has since been regenerated, then the provider, the version, the amount,
the payable reasons and the postings. A transaction that an earlier attempt made and did not get to write done (the answer to the
write was lost, a timeout where Odoo may have acted) is finished by the retry, never made twice. See F<packs/pay/README.md>.

=cut

sub op_name ($class) { 'pay.settle' }
sub summary ($class) { 'Record a card payment the provider confirmed with no customer session, as the service login; Odoo\'s cron posts it' }
sub acts_for ($class) { 0 }
sub service_only ($class) { 1 }
sub service_reason ($class) { 'provider-confirmed' }
sub settle ($class) { 1 }

sub params ($class) {
    my $p = $class->SUPER::params;
    $p->{access_token} = { type => 'str', required => 1, help => 'the order\'s customer access token: the one pay.payable took for this order (proved, never kept)' };
    return $p;
}

# pay_settle = off: the operation is not permitted on this instance (read at plan and again at apply)
sub apply_gate ( $class, $ctx ) {
    return 1 if ( $ctx->config->get('pay_settle') // 'on' ) ne 'off';
    Odoo::Error->throw( kind => 'refused', code => 'not-permitted',
        message => 'pay.settle is off on this instance: the config key pay_settle is off, so no payment is recorded with no customer session',
        fix => 'remove pay_settle = off from the config (or set it to on) if this instance may record a confirmed payment with no person' );
}

sub plan ($self) {
    $self->apply_gate( $self->ctx );
    return $self->SUPER::plan;
}

1;
