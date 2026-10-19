package Odoo::Pack::CrmPage::Stages;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::CrmPage::Text;

=head1 NAME

Odoo::Pack::CrmPage::Stages - crm_page.stages: the pipeline's stages in order, with a count

=head1 DESCRIPTION

Each stage, in sequence order, with how many open opportunities it holds. The
stages are read through C<core.read>; the counts are one C<read_group>.

=cut

sub op_name ($class) { 'crm_page.stages' }
sub summary ($class) { 'The CRM stages in order, with a count of opportunities in each' }
sub params ($class) { {} }
sub read_scope ($class) { { 'crm.stage' => ['search_read'], 'crm.lead' => ['read_group'] } }
sub fields ($class) { [ { name => 'rows', meaning => 'one row per stage, with count (the opportunities in it)' } ] }

sub report ($self) {
    my $got = Odoo::Ops::Pack->read( $self, 'core.read', model => 'crm.stage', fields => 'name,sequence,is_won,fold',
        order => 'sequence, id', limit => 200 );
    my $groups = $self->client->model('crm.lead')->read_group( [ [ 'type', '=', 'opportunity' ] ], ['stage_id'], ['stage_id'] );
    my %n = map { ( ref $_->{stage_id} eq 'ARRAY' ? $_->{stage_id}[0] : 0 ) => $_->{stage_id_count} } @{ $groups // [] };
    my ( $rows, $schema ) = Odoo::Pack::CrmPage::Text::for_page( $got->{rows}, $got->{fields} );
    $_->{count} = $n{ $_->{id} } // 0 for @$rows;
    $schema->{count} = { type => 'integer', string => 'Opportunities', portable_type => 'integer' };
    return { count => scalar @$rows, rows => $rows, fields => $schema };
}

1;
