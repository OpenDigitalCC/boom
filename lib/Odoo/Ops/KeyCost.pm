package Odoo::Ops::KeyCost;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Time::HiRes ();

# a clock a test replaces
our $NOW = sub { Time::HiRes::time() };

# milliseconds over the floor above which a key check is said to pay a password hash. The hash is 600 000 rounds of
# pbkdf2-sha512 (about 0.9 to 1.5 s measured on 16 to 19, perf-52); a check that does not pay it measured 20 to 400 ms
# over the same floor on a busy host. Half a second is between the two.
use constant SLOW_MS => 500;

=head1 NAME

Odoo::Ops::KeyCost - what one uncached key check costs on this server, measured

=head1 SYNOPSIS

    my $m = Odoo::Ops::KeyCost->measure( $client, $login, $key );
    # { floor_ms, check_ms => [a, b], extra_ms, slow }

=head1 DESCRIPTION

Odoo checks an API key given as the password of an RPC call by first verifying the user's own password hash (600 000
rounds, about a second) and only then the key (docs/MAPPER-SPEC.md section 9, perf-51 and perf-52). The answer is kept
in each worker for a while, so a call that reaches a worker without it pays the hash again. Whether the login holds a
password is not readable over the public API (the field reads as empty), so the cost is measured: C<common.version>
(a call that asks Odoo nothing: the floor of this host and proxy), then C<common.authenticate> twice with the key,
which is never cached. C<extra_ms> is the faster of the two less the floor; C<slow> is true when it is over
C<SLOW_MS>. A login whose password check is skipped (two-factor on, so Odoo accepts only keys over RPC) or that has no
password checks in tens of milliseconds.

The figures are a measure of one moment on one host, not a property of the login: the host's load moves them, which is
why the floor is taken in the same run and the faster of two checks is used. The key is sent to Odoo as for any call
and is never returned or printed.

=head1 METHODS

=head2 measure($client, $login, $key)

Returns C<< { floor_ms, check_ms, extra_ms, slow } >> or C<undef> when the key does not authenticate (the caller says
that itself). Dies with the transport's error when the server cannot be reached.

=cut

sub measure ($class, $client, $login, $key) {
    my $t = $NOW->();
    $client->version( fresh => 1 );
    my $floor = ( $NOW->() - $t ) * 1000;
    my @ms;
    for ( 1 .. 2 ) {
        $t = $NOW->();
        my $uid = $client->verify_credentials( $login, $key );
        push @ms, ( $NOW->() - $t ) * 1000;
        return undef if !$uid;
    }
    my ($fast) = sort { $a <=> $b } @ms;
    my $extra = $fast - $floor;
    $extra = 0 if $extra < 0;
    return { floor_ms => $floor, check_ms => \@ms, extra_ms => $extra, slow => $extra > SLOW_MS ? 1 : 0 };
}

=head2 describe($m)

One sentence for a report: the figures, rounded.

=cut

sub describe ($class, $m) {
    return sprintf( 'two checks took %.0f and %.0f ms against %.0f ms for a call that asks Odoo nothing', @{ $m->{check_ms} }, $m->{floor_ms} );
}

1;
