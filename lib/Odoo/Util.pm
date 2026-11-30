package Odoo::Util;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Encode ();

=head1 NAME

Odoo::Util - small helpers that more than one part of OOM needs

=head1 DESCRIPTION

=head2 const_eq($left, $right)

1 when the two texts are the same bytes (as UTF-8), else 0, in a time that depends on the length of the longer one and not on
where they first differ. Meant for a secret compared with one a caller sent (a portal access token): a plain C<eq> stops at the
first different byte and so tells a caller how much of a guess was right. An undefined or empty side is never equal (so an order
that holds no token matches no token), and the comparison still reads every byte of the other side.

=cut

sub const_eq ($left, $right) {
    my $x = Encode::encode( 'UTF-8', defined $left ? "$left" : '' );
    my $y = Encode::encode( 'UTF-8', defined $right ? "$right" : '' );
    my $n = length $x > length $y ? length $x : length $y;
    my $diff = length($x) ^ length($y);
    for my $i ( 0 .. $n - 1 ) {
        my $p = $i < length $x ? ord substr( $x, $i, 1 ) : 0;
        my $q = $i < length $y ? ord substr( $y, $i, 1 ) : 0;
        $diff |= $p ^ $q;
    }
    return ( $diff == 0 && defined $left && defined $right && length $x ) ? 1 : 0;
}

1;
