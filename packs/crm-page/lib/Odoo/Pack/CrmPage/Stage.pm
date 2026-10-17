package Odoo::Pack::CrmPage::Stage;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;

=head1 NAME

Odoo::Pack::CrmPage::Stage - crm-page.stage: move one lead to a stage by its name

=head1 DESCRIPTION

Plans one C<write> of C<stage_id>, with the lead's before-image. A lead that
cannot be read is held C<lead-gone>, a stage name no stage has is held
C<no-stage>, a lead already there is C<unchanged>.

=cut

sub op_name ($class) { 'crm-page.stage' }
sub summary ($class) { 'Move one CRM lead to a stage, by stage name' }
sub params ($class) {
    return {
        id    => { type => 'int', required => 1, help => 'the lead id' },
        stage => { type => 'str', required => 1, help => 'the stage name' },
    };
}
sub read_scope  ($class) { { 'crm.lead' => ['search_read'], 'crm.stage' => ['search_read'] } }
sub write_scope ($class) { { 'crm.lead' => ['write'] } }
sub buckets ($class) {
    return [
        { name => 'move', meaning => 'the lead moves to the stage' },
        { name => 'unchanged', meaning => 'the lead is already in that stage' },
    ];
}
sub holds ($class) {
    return [
        { name => 'lead-gone', meaning => 'the lead cannot be read' },
        { name => 'no-stage', meaning => 'no stage has that name' },
    ];
}

sub plan ($self) {
    my $id   = $self->param('id');
    my $plan = $self->new_plan( input_count => 1 );
    my ($lead) = @{ $self->client->model('crm.lead')->search_read( [ [ 'id', '=', $id ] ], [qw(id stage_id)], limit => 1 ) };
    if ( !$lead ) { $plan->add( bucket => 'lead-gone', action => 'hold', key => "lead:$id", reason => 'lead not readable' ); return $plan }
    my ($st) = @{ $self->client->model('crm.stage')->search_read( [ [ 'name', '=', $self->param('stage') ] ], [qw(id name)], limit => 1 ) };
    if ( !$st ) { $plan->add( bucket => 'no-stage', action => 'hold', key => "lead:$id", reason => 'no stage named ' . $self->param('stage') ); return $plan }
    my $have = ref $lead->{stage_id} eq 'ARRAY' ? $lead->{stage_id}[0] : 0;
    if ( $have == $st->{id} ) { $plan->add( bucket => 'unchanged', action => 'skip', key => "lead:$id", id => $id ); return $plan }
    $plan->add( bucket => 'move', action => 'write', model => 'crm.lead', id => $id, key => "lead:$id",
        vals => { stage_id => $st->{id} }, before => { stage_id => $lead->{stage_id} } );
    return $plan;
}

1;
