package Odoo::Pack::CrmPage::Lead;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::CrmPage::Text;

=head1 NAME

Odoo::Pack::CrmPage::Lead - crm_page.lead: one lead or opportunity by id, for a detail page

=head1 DESCRIPTION

Composes C<core.get> with the fields a detail page shows, and gives the
description as text. A lead that cannot be read is C<count> 0 with no rows, not
a refusal. Its notes and messages are C<crm_page.messages>.

=cut

sub op_name ($class) { 'crm_page.lead' }
sub summary ($class) { 'One CRM lead by id, for a detail page' }
sub params ($class) { { id => { type => 'int', required => 1, help => 'the lead id' } } }
sub read_scope ($class) { { 'crm.lead' => ['search_read', 'read'] } }
sub fields ($class) { [ { name => 'rows', meaning => 'the lead, as one row (none when it cannot be read)' } ] }

my $FIELDS = join ',', qw(name type partner_name contact_name email_from phone website description stage_id user_id team_id
    expected_revenue probability priority date_deadline source_id create_date write_date);

sub report ($self) {
    my $got = eval { Odoo::Ops::Pack->read( $self, 'core.get', model => 'crm.lead', id => $self->param('id'), fields => $FIELDS ) };
    if ( my $e = $@ ) {
        die $e if !( ref $e && $e->can('code') && ( $e->code // '' ) eq 'missing' );
        return { count => 0, rows => [], fields => {} };
    }
    my ( $rows, $schema ) = Odoo::Pack::CrmPage::Text::for_page( $got->{rows}, $got->{fields} );
    return { count => 1, rows => $rows, fields => $schema };
}

1;
