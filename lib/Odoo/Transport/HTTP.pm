package Odoo::Transport::HTTP;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'HTTP::Tiny';
use Socket qw(IPPROTO_TCP TCP_NODELAY);

our $VERSION = '0.60';

=head1 NAME

Odoo::Transport::HTTP - HTTP::Tiny with Nagle off on every connection

=head1 DESCRIPTION

The client L<Odoo::Transport/http_client> builds. It is HTTP::Tiny in every
respect but one: each connection it opens has C<TCP_NODELAY> set, so a
request's body is not held back waiting for the peer's delayed ACK of the
headers (about 40 ms a call against Odoo).

HTTP::Tiny opens its connections in C<_open_handle>; that method is not
documented, so this class checks for it. Where it is missing the class
changes nothing and the client works as plain HTTP::Tiny does. A socket that
refuses the option is used as it is: the option is a speed-up, never a
reason to fail a call.

=head2 nodelay_set

How many connections have had the option set: for tests.

=cut

my $SET = 0;

sub nodelay_set { $SET }

if ( HTTP::Tiny->can('_open_handle') ) {
    no strict 'refs';
    *{'Odoo::Transport::HTTP::_open_handle'} = sub {
        my $self   = shift;
        my $handle = $self->SUPER::_open_handle(@_);
        my $fh     = ref $handle eq 'HTTP::Tiny::Handle' || eval { $handle->isa('HTTP::Tiny::Handle') } ? $handle->{fh} : undef;
        $SET++ if $fh && setsockopt( $fh, IPPROTO_TCP, TCP_NODELAY, 1 );
        return $handle;
    };
}

1;
