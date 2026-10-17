package Odoo::Pack::CrmPage::Messages;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::CrmPage::Text;

=head1 NAME

Odoo::Pack::CrmPage::Messages - crm-page.messages: a lead's notes and messages as text

=head1 DESCRIPTION

The lead's chatter (comments and emails), newest first, the body as plain text.
Composes C<core.read>.

=cut

sub op_name ($class) { 'crm-page.messages' }
sub summary ($class) { "A lead's notes and messages, newest first" }
sub params ($class) {
    return {
        id    => { type => 'int', required => 1, help => 'the lead id' },
        limit => { type => 'int', default => 20, help => 'most messages (1-100)' },
    };
}
sub read_scope ($class) { { 'mail.message' => ['search_read'] } }
sub fields ($class) { [ { name => 'rows', meaning => 'one row per message' } ] }

sub report ($self) {
    my $limit = $self->param('limit');
    $limit = 20 if $limit < 1 || $limit > 100;
    my $got = Odoo::Ops::Pack->read( $self, 'core.read', model => 'mail.message',
        domain => [ [ 'model', '=', 'crm.lead' ], [ 'res_id', '=', $self->param('id') ], [ 'message_type', 'in', [ 'comment', 'email' ] ] ],
        fields => 'date,author_id,body,subtype_id,message_type', limit => $limit, order => 'date desc, id desc' );
    my ( $rows, $schema ) = Odoo::Pack::CrmPage::Text::for_page( $got->{rows}, $got->{fields} );
    return { count => scalar @$rows, rows => $rows, fields => $schema };
}

1;
