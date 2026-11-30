package Odoo::Pack::Pay::Choices;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Pay::Common;

=head1 NAME

Odoo::Pack::Pay::Choices - pay.choices: what a site may select its postings from

=head1 DESCRIPTION

The payment journals (bank and cash), their inbound payment method lines with the provider each names, and the payment providers
when the login that runs it may read them (Odoo gives that right to the Settings group only; where it is refused the report says
so and holds C<null>). Ids and names only; nothing is chosen, ranked or defaulted, and OOM holds no choice. It acts for no person:
it runs as the login of the configuration, for a site's settings screen. See F<packs/pay/README.md>.

=cut

sub op_name ($class) { 'pay.choices' }
sub summary ($class) { 'The journals, payment method lines and (where readable) providers a site may select its postings from' }
sub params ($class) { {} }
sub read_scope ($class) {
    return { 'account.journal' => ['search_read'], 'account.payment.method.line' => ['search_read'], 'payment.provider' => ['search_read'] };
}
sub fields ($class) {
    return [ { name => 'journals', meaning => 'list of { id, name, type }' }, { name => 'method_lines', meaning => 'list of { id, name, journal_id, payment_provider_id }' },
        { name => 'providers', meaning => 'list of { id, name, code, state, journal_id }, or null when the login cannot read them' },
        { name => 'providers_reason', meaning => 'Odoo\'s refusal, when providers is null' } ];
}

sub report ($self) {
    my $C = 'Odoo::Pack::Pay::Common';
    my $cl = $self->client;
    $C->need( $self, $cl );
    my $js = $cl->model('account.journal')->search_read( [ [ 'type', 'in', [ 'bank', 'cash' ] ] ], [qw(name type)], order => 'sequence, id' );
    my @jid = map { $_->{id} } @$js;
    my $ls = @jid ? $cl->model('account.payment.method.line')->search_read( [ [ 'journal_id', 'in', \@jid ], [ 'payment_type', '=', 'inbound' ] ], [qw(name journal_id payment_provider_id)], order => 'id' ) : [];
    my $report = {
        journals => [ map { +{ id => $_->{id}, name => Odoo::Pack::Pay::Common::text( $_->{name} ), type => Odoo::Pack::Pay::Common::text( $_->{type} ) } } @$js ],
        method_lines => [ map { +{ id => $_->{id}, name => Odoo::Pack::Pay::Common::text( $_->{name} ), journal_id => Odoo::Pack::Pay::Common::id_of( $_->{journal_id} ),
                payment_provider_id => Odoo::Pack::Pay::Common::id_of( $_->{payment_provider_id} ) } } @$ls ],
        live => 1,
    };
    my $ps = eval { $cl->model('payment.provider')->search_read( [], [qw(name code state journal_id)], order => 'id' ) };
    if ( my $e = $@ ) {
        die $e if !( ref $e && $e->can('is_access_denied') && $e->is_access_denied );
        # Odoo's own words, its first line: the model, and (in the text after it) the group that may read it
        ( my $why = $e->message ) =~ s/\A.*?(You are not allowed[^\n]*).*\z/$1/s;
        @$report{qw(providers providers_reason)} = ( undef, $why );
        return $report;
    }
    $report->{providers} = [ map { +{ id => $_->{id}, name => Odoo::Pack::Pay::Common::text( $_->{name} ), code => Odoo::Pack::Pay::Common::text( $_->{code} ), state => Odoo::Pack::Pay::Common::text( $_->{state} ),
            journal_id => Odoo::Pack::Pay::Common::id_of( $_->{journal_id} ) } } @$ps ];
    return $report;
}

1;
