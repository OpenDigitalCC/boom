package Odoo::Pack::CrmPage::Note;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::CrmPage::Text;

=head1 NAME

Odoo::Pack::CrmPage::Note - crm-page.note: log one internal note on a lead

=head1 DESCRIPTION

An internal note (subtype Note) on the lead's chatter, as the person signed
in. It is a C<mail.message> created directly, the way C<crm.note> logs a note
on every series: the lead's C<message_post> refuses an author with no email
address on 16 and 18, and on 19 it escapes a body given as a string, so a note
posted that way would show its own tags. The note is text; it is sent as HTML
with the tags escaped. Because the note is a create, C<revert> removes it.

=cut

sub op_name ($class) { 'crm-page.note' }
sub summary ($class) { 'Log an internal note on one CRM lead' }
sub params ($class) {
    return {
        id   => { type => 'int', required => 1, help => 'the lead id' },
        body => { type => 'str', required => 1, help => 'the note, plain text' },
    };
}
sub read_scope  ($class) { { 'crm.lead' => ['search_read'], 'mail.message.subtype' => ['search_read'] } }
sub write_scope ($class) { { 'mail.message' => ['create'] } }
sub buckets ($class) { [ { name => 'note', meaning => 'a note is logged on the lead' } ] }
sub holds ($class) {
    return [
        { name => 'lead-gone', meaning => 'the lead cannot be read' },
        { name => 'empty', meaning => 'the note is empty' },
    ];
}

sub plan ($self) {
    my $id   = $self->param('id');
    my $body = $self->param('body') // '';
    my $plan = $self->new_plan( input_count => 1 );
    if ( $body !~ /\S/ ) { $plan->add( bucket => 'empty', action => 'hold', key => "lead:$id", reason => 'the note is empty' ); return $plan }
    my ($lead) = @{ $self->client->model('crm.lead')->search_read( [ [ 'id', '=', $id ] ], ['id'], limit => 1 ) };
    if ( !$lead ) { $plan->add( bucket => 'lead-gone', action => 'hold', key => "lead:$id", reason => 'lead not readable' ); return $plan }
    my ($note) = @{ $self->client->model('mail.message.subtype')->search_read( [ [ 'name', '=', 'Note' ], [ 'internal', '=', JSON::PP::true ] ], ['id'], limit => 1 ) };
    Odoo::Error->throw( kind => 'usage', message => 'crm-page.note: no internal "Note" message subtype found',
        fix => 'the server has no mail subtype named Note; the lead\'s chatter cannot take an internal note' ) if !$note;
    $plan->add( bucket => 'note', action => 'create', model => 'mail.message', key => "lead:$id",
        vals => {
            model => 'crm.lead', res_id => $id, message_type => 'comment', subtype_id => $note->{id}, is_internal => JSON::PP::true,
            body => Odoo::Pack::CrmPage::Text::to_html($body),
        },
        readback => [qw(model res_id message_type)] );
    return $plan;
}

1;
