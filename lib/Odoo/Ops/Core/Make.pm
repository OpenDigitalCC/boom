package Odoo::Ops::Core::Make;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Odoo::Error;
use Odoo::Ops::Modules;
use Odoo::Ops::Core::OneRecord;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::Make - create one record, its fields typed from fields_get

=head1 SYNOPSIS

    oom-ops run core.make --conf ops.conf --set model=crm.lead --set set.name='Expo enquiry' --set set.type=opportunity
    oom-ops apply --conf ops.conf --plan <run>/plan.json

=head1 DESCRIPTION

C<core.make> creates one record. The parameters are C<model> and one
C<set.E<lt>fieldE<gt>> per field, typed as C<core.set> types them (see
L<Odoo::Ops::Core::Set>). The plan holds one C<create> change. A required,
stored field that the pairs do not set and that C<default_get> gives no value
is a usage error at plan naming every such field.

The apply creates the record once, reads the fields back, journals the
change and names the record (C<created: crm.lead: 41>, and C<made: crm.lead 41>
on the C<oom-ops apply> screen); C<revert> removes it. Nothing about the new
record is guessed: a field the pairs leave out is Odoo's default, and a lead
made this way is judged by no rule of the CRM pack (its
C<probability-manual> invariant judges the pack's own writes).

A pair for a state field of a model whose state Odoo changes through its own
action is held C<state-field>, as C<core.set> holds it.

=cut

sub op_name ($class) { 'core.make' }
sub summary ($class) { 'Plan creating one record, each set.<field> typed from fields_get; required fields without a default are refused by name' }
sub pack    ($class) { undef }
sub params ($class) {
    {   model         => { type => 'str', required => 1, help => 'physical model, e.g. crm.lead' },
        'set.<field>' => { type => 'str', help => 'one per field of the new record: --set set.name=Acme --set set.type=opportunity (the value is typed from fields_get)' },
    };
}
sub check_params ($class, $raw) {
    my $set  = Odoo::Ops::Core::OneRecord->set_params( $class->op_name, $raw );
    my %rest = map { $_ => $raw->{$_} } grep { !/\Aset\./ } keys %$raw;
    my $out  = $class->SUPER::check_params( \%rest );
    $out->{"set.$_"} = $set->{$_} for keys %$set;
    return $out;
}
sub buckets ($class) { [ { name => 'make', meaning => 'one record is created' } ] }
sub holds ($class) {
    [ { name => 'state-field', meaning => 'the pair sets the state of a model whose state Odoo changes through its own action; the operation that does it is named' } ];
}
sub read_scope  ($class) { {} }    # built per run from the model
sub write_scope ($class) { {} }
sub writes      ($class) { 1 }

sub scope_for ($self, $phase) {
    my $m = $self->param('model');
    return {} if !defined $m;
    return { $m => $phase eq 'apply' ? [qw(create read search_read)] : [qw(default_get search_read)] };
}

# fields Odoo fills itself, never asked of the caller
my %MAGIC = map { $_ => 1 } qw(id create_uid create_date write_uid write_date display_name __last_update);

sub plan ($self) {
    my $model = $self->param('model');
    Odoo::Error->throw( kind => 'usage', message => "core.make: model must be a physical model name (with a dot), got '$model'" ) if $model !~ /\./;
    my $all = $self->all_params;
    my $set = { map { substr( $_, 4 ) => $all->{$_} } grep { /\Aset\./ } keys %$all };
    Odoo::Error->throw( kind => 'usage', message => 'core.make: no field to set', fix => 'give one or more --set set.<field>=<value>' ) if !%$set;

    my $m = $self->client->model($model);
    my $f = eval { $m->fields } || Odoo::Ops::Modules->absent_model( $self->ctx, 'core.make', $model, $@ );
    my $vals = Odoo::Ops::Core::OneRecord->typed_values( 'core.make', $model, $f, $set );

    my $plan = $self->new_plan( input_count => 1 );
    my $key  = "$model:new";
    if ( my $why = Odoo::Ops::Core::OneRecord->state_hold( $self->ctx, $model, $vals ) ) {
        $plan->add( bucket => 'state-field', action => 'hold', key => $key, model => $model, reason => $why );
        return $plan;
    }
    # a required, stored field that nothing gives a value: Odoo would refuse the create, and says which only one at a time
    my @required = grep { !$MAGIC{$_} && !exists $vals->{$_} && $f->{$_}{required} && ( $f->{$_}{store} // 1 ) && !$f->{$_}{readonly} } sort keys %$f;
    if (@required) {
        my $defaults = eval { $m->default_get( \@required ) };
        $defaults = {} if ref $defaults ne 'HASH';
        @required = grep { !exists $defaults->{$_} } @required;
    }
    Odoo::Error->throw( kind => 'usage',
        message => "core.make: $model needs " . join( ', ', @required ) . ' (required, and Odoo gives no default)',
        fix => 'add ' . join( ' ', map { "--set set.$_=..." } @required ) ) if @required;

    my @line = map { "$_ " . Odoo::Ops::Core::OneRecord->shown( $vals->{$_} ) } sort keys %$vals;
    $plan->add(
        bucket => 'make', action => 'create', key => $key, model => $model, vals => $vals,
        line   => "$model new: " . join( '; ', @line ), reason => "creates one $model",
    );
    return $plan;
}

1;
