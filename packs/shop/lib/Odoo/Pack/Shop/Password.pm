package Odoo::Pack::Shop::Password;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;

=head1 NAME

Odoo::Pack::Shop::Password - shop.password: the token from the mailed link becomes the visitor's password, set through Odoo's own form

=head1 DESCRIPTION

C<core.user>'s C<reset-take> as the shop needs it. The token is Odoo's, from the link C<shop.signup> had Odoo mail; the password is
the visitor's choice. Odoo's own reset form is read with the token and submitted with the password (L<Odoo::Ops::Pack/take_reset>),
and the password is proved by signing in with it where the form names the login, so the account is then usable to sign in.

It is an operation applied at once, as C<core.credential> is: nothing is planned, so the password is in no plan; no run folder or
journal is made, so it is in none; and the answer and the audit never carry it. The password is given as a secret of the request (the
key C<password> beside the parameters, or the next line of standard input to C<oom-ops>), never as a declared parameter. It runs for
a person (the request's credential must be a person Odoo knows) and needs no service credential: Odoo's reset page is a public route.
An unknown, used or expired token is C<refused/token-invalid>, and the answer says nothing more. See F<packs/shop/README>.

=cut

sub op_name   ($class) { 'shop.password' }
sub summary   ($class) { 'Set the password of an account by the token in the mailed link, through Odoo\'s own form, at once' }
sub pack      ($class) { undef }
sub acts_for  ($class) { 1 }
sub immediate ($class) { 1 }
sub writes    ($class) { 0 }
sub params ($class) {
    return { token => { type => 'str', required => 1, help => 'the token of the link Odoo mailed (the password goes beside the parameters, as a secret of the request)' } };
}

=head2 secret_names($params)

The secrets C<perform> takes: C<password>.

=cut

sub secret_names ($class, $params = {}) { return ('password') }

=head2 read_secrets($params, $fh)

The password from a handle, its first line; refused by name when there is none.

=cut

sub read_secrets ($class, $params, $fh) {
    my $line = scalar <$fh>;
    Odoo::Error->throw( kind => 'usage', message => 'shop.password: the password is missing from standard input', fix => 'give the password on standard input, its first line' ) if !defined $line;
    chomp $line;
    return ( password => $line );
}

sub run ($self) {
    Odoo::Error->throw( kind => 'usage', message => 'shop.password is applied at once and keeps nothing: it has no plan or report',
        fix => 'send the request with the password as a secret, or run it with the password on standard input' );
}

=head2 perform(%secrets)

Sets the password and answers C<< { ok =E<gt> 1, verified =E<gt> 1|0 } >>. The request's credential must be a person Odoo knows
(C<refused/no-person> otherwise). The password is used and not kept.

=cut

sub perform ($self, %secret) {
    my $pw = $secret{password};
    my $out = eval {
        $self->person;
        Odoo::Error->throw( kind => 'usage', message => 'shop.password: the password is missing', fix => 'give the new password' ) if !defined $pw || !length $pw;
        my $r = Odoo::Ops::Pack->take_reset( $self, token => $self->param('token'), password => $pw );
        { ok => 1, verified => $r->{verified} ? 1 : 0 };
    };
    my $err = $@;
    $secret{$_} = undef for keys %secret;
    $pw = undef;
    die $err if $err;
    return $out;
}

1;
