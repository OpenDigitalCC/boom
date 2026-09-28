package Odoo::Ops::CRM::Assign;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Odoo::Error;
use Odoo::Ops::CRM::Select;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::CRM::Assign - set stage, sales team or salesperson on selected leads

=head1 DESCRIPTION

C<crm.assign>: names are resolved against what exists - a stage, team
or salesperson that does not exist is an error, never created. Leads
already carrying the value are C<unchanged>.

=cut

sub op_name ($class) { 'crm.assign' }
sub summary ($class) { 'Set stage / team / salesperson on selected leads' }
sub pack    ($class) { 'crm' }
sub params ($class) {
    +{  Odoo::Ops::CRM::Select->params,
        stage       => { type => 'str', help => 'stage name' },
        team        => { type => 'str', help => 'sales team name' },
        salesperson => { type => 'str', help => 'user login or name' },
    };
}
sub read_scope ($class) {
    {   lead        => ['search_read'],
        tag         => ['search_read'],
        stage       => ['search_read'],
        team        => ['search_read'],
        'res.users' => ['search_read'],
    };
}
sub write_scope ($class) { { lead => ['write'] } }

sub plan ($self) {
    my $p = $self->profile;
    my %set;
    for my $lf (qw(stage team salesperson)) {
        my $name = $self->param($lf) // next;
        $set{ $p->field( lead => $lf ) } = $self->_id_for( $lf, $name );
    }
    Odoo::Error->throw( kind => 'usage', message => 'crm.assign needs stage, team or salesperson' ) if !%set;

    my $leads = $self->model('lead')->all( Odoo::Ops::CRM::Select->domain_for($self), [ sort keys %set ] );
    my $plan  = $self->new_plan( input_count => scalar @$leads );
    for my $lead (@$leads) {
        my %vals = map { $_ => $set{$_} }
            grep { ( ref $lead->{$_} eq 'ARRAY' ? $lead->{$_}[0] : 0 ) != $set{$_} } keys %set;
        if (%vals) {
            $plan->add( bucket => 'assign', action => 'write', model => $p->model_name('lead'),
                id => $lead->{id}, vals => \%vals,
                before => { map { $_ => $lead->{$_} } keys %vals } );
        }
        else {
            $plan->add( bucket => 'unchanged', action => 'skip', id => $lead->{id} );
        }
    }
    return $plan;
}

sub _id_for ($self, $lf, $name) {
    if ( $lf eq 'salesperson' ) {
        my $u = $self->model('res.users')->search_read(
            [ '|', [ 'login', '=ilike', $name ], [ 'name', '=ilike', $name ] ], ['login'] );
        Odoo::Error->throw( kind => 'usage', message => "salesperson '$name' matches " . scalar(@$u) . ' users' )
            if @$u != 1;
        return $u->[0]{id};
    }
    my $p      = $self->profile;
    my $name_f = $p->field( $lf => 'name' );
    my $rows   = $self->model($lf)->search_read( [ [ $name_f, '=ilike', $name ] ], [$name_f] );
    Odoo::Error->throw( kind => 'usage', message => "$lf '$name' matches " . scalar(@$rows) . ' records' )
        if @$rows != 1;
    return $rows->[0]{id};
}

1;
