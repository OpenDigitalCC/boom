package Odoo::Error;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use overload
    '""'     => sub { $_[0]->{message} },
    fallback => 1;

=head1 NAME

Odoo::Error - exception object for the Odoo mapper

=head1 DESCRIPTION

Every die from Odoo::Client and the transports is an Odoo::Error, so
callers can distinguish a server fault (bad domain, access denied)
from a transport problem (connection refused, proxy page, HTTP 502).
Only transport errors are retried.

Kinds: C<fault> (the server answered with an error), C<transport>
(the request never got a usable answer), C<config> and C<usage>
(caller mistakes, raised before any network traffic).

=cut

sub new ($class, %args) {
    return bless {
        kind    => $args{kind}    // 'error',
        message => $args{message} // 'unknown error',
        code    => $args{code},
    }, $class;
}

sub throw ($class, %args) { die $class->new(%args) }

sub kind    ($self) { $self->{kind} }
sub message ($self) { $self->{message} }
sub code    ($self) { $self->{code} }

sub is_fault     ($self) { $self->{kind} eq 'fault' }
sub is_transport ($self) { $self->{kind} eq 'transport' }

1;
