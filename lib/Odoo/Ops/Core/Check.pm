package Odoo::Ops::Core::Check;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::Check - connection, identity and profile check

=head1 DESCRIPTION

C<core.check>: the first thing to run against a new instance. Reports
the server version and series, who the configured login is, and - with
C<pack> - whether that pack's profile matches the live schema (every
mapped field present), naming anything missing. Needs no rights beyond
reading one's own user and C<fields_get>.

=cut

sub op_name ($class) { 'core.check' }
sub summary ($class) { 'Server version, identity, and profile validation for a pack' }
sub params ($class) {
    { pack => { type => 'str', help => 'profile pack to validate (e.g. crm)' } };
}

sub report ($self) {
    my $client = $self->client;
    my $me     = $client->whoami;
    my %r      = (
        server_version => $client->version->{server_version},
        series         => $client->server_series,
        uid            => $client->uid,
        login          => $me->{login},
        user_name      => $me->{name},
    );
    if ( my $pack = $self->param('pack') ) {
        my $p = $self->ctx->profile($pack);
        $r{profile} = {
            pack             => $p->pack,
            series           => $p->series,
            requested_series => $p->requested_series,
            path             => $p->path,
            warnings         => $p->warnings,
            validation       => $p->validate($client),
        };
    }
    return \%r;
}

1;
