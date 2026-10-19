package Odoo::Pack::CrmPage::Leads;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::CrmPage::Text;

=head1 NAME

Odoo::Pack::CrmPage::Leads - crm_page.leads: the pipeline list for a page

=head1 DESCRIPTION

Opportunities, newest first, optionally one stage, a search text, or only the
caller's own. Plain parameters, so a lazysite binding can map each from a
request. Composes C<core.read>.

=cut

sub op_name ($class) { 'crm_page.leads' }
sub summary ($class) { 'List CRM opportunities for a page: by stage, search text, or mine' }
sub params ($class) {
    return {
        kind  => { type => 'str',  default => 'opportunity', help => 'opportunity (the pipeline) or lead (to qualify)' },
        stage => { type => 'str',  help => 'stage name; empty for every stage' },
        q     => { type => 'str',  help => 'text found in the name, contact, company or email' },
        mine  => { type => 'bool', default => 0, help => 'only those assigned to the caller' },
        limit => { type => 'int',  default => 50, help => 'most rows returned (1-200)' },
    };
}
sub read_scope ($class) { { 'crm.lead' => ['search_read'] } }
sub fields ($class) { [ { name => 'rows', meaning => 'one row per opportunity' } ] }

my $FIELDS = join ',', qw(name partner_name contact_name email_from phone stage_id user_id expected_revenue probability priority create_date);

sub report ($self) {
    my @dom = ( [ 'type', '=', ( ( $self->param('kind') // '' ) eq 'lead' ? 'lead' : 'opportunity' ) ] );
    if ( length( my $s = $self->param('stage') // '' ) ) { push @dom, [ 'stage_id.name', '=', $s ] }
    if ( length( my $q = $self->param('q') // '' ) ) {
        push @dom, '|', '|', '|', [ 'name', 'ilike', $q ], [ 'contact_name', 'ilike', $q ],
            [ 'partner_name', 'ilike', $q ], [ 'email_from', 'ilike', $q ];
    }
    push @dom, [ 'user_id', '=', $self->client->uid ] if $self->param('mine');
    my $limit = $self->param('limit');
    $limit = 50 if $limit < 1 || $limit > 200;
    my $got = Odoo::Ops::Pack->read( $self, 'core.read', model => 'crm.lead', domain => \@dom, fields => $FIELDS,
        limit => $limit, order => 'create_date desc, id desc' );
    my ( $rows, $schema ) = Odoo::Pack::CrmPage::Text::for_page( $got->{rows}, $got->{fields} );
    return { count => scalar @$rows, rows => $rows, fields => $schema };
}

1;
