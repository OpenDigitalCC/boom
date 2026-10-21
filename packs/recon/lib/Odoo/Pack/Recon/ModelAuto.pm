package Odoo::Pack::Recon::ModelAuto;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Recon::Common;
use Odoo::Pack::Recon::ModelTest;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::ModelAuto - recon.model_auto: set or clear auto_reconcile on a model, with the evidence at the decision

=head1 DESCRIPTION

Sets or clears C<auto_reconcile> on a reconciliation model. The plan carries the model's counts from C<recon.model_test>, replayed when the plan is made over the journal and dates
given (default: the model's own journals, all history): lines selected, agreeing, disagreeing, missed (with C<lines>), and how many lines
already name the model. It also says what applies the model on this instance. The operation decides nothing: whether those counts are enough is the operator's.

Turning auto on makes no line change by itself. Where something applies models (OCA C<account_reconcile_oca> at statement-line creation, or
Enterprise's reconciliation screen) it will reconcile the lines the model selects without asking; where nothing does (the plan says so), the flag is stored
and a caller applies the model with C<recon.apply>. Revert puts the flag back.

=cut

sub op_name ($class) { 'recon.model_auto' }
sub summary ($class) { 'Set or clear auto_reconcile on a reconciliation model; the plan carries the model\'s latest model_test counts and what applies models here' }
sub params ($class) {
    return {
        model     => { type => 'int',  required => 1, help => 'the account.reconcile.model (id)' },
        auto      => { type => 'bool', required => 1, help => '1 to turn auto_reconcile on, 0 to turn it off' },
        journal   => { type => 'int',  help => 'test over this journal only (default the model\'s journals, else all)' },
        date_from => { type => 'str',  help => 'test over history dated on or after this day (YYYY-MM-DD)' },
        date_to   => { type => 'str',  help => 'test over history dated on or before this day (YYYY-MM-DD)' },
        lines     => { type => 'list', help => 'the statement lines of the model\'s group, to count the missed' },
        max_lines => { type => 'int',  default => 5000, help => 'most history lines read for the test' },
    };
}
sub buckets ($class) {
    return [
        { name => 'auto-on',   meaning => 'auto_reconcile is turned on' },
        { name => 'auto-off',  meaning => 'auto_reconcile is turned off' },
        { name => 'unchanged', meaning => 'the model already has the flag asked' },
    ];
}
sub holds ($class) { return [ { name => 'unknown-model', meaning => 'no reconciliation model has that id' } ] }
sub read_scope ($class) { return Odoo::Pack::Recon::ModelTest->read_scope }
sub write_scope ($class) { return { 'account.reconcile.model' => ['write'] } }

sub plan ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my $id     = $self->param('model');
    my $plan   = $self->new_plan( input_count => 1 );
    my $cur    = $C->by_ids( $self, 'account.reconcile.model', [$id], [qw(id name rule_type auto_reconcile)] )->[0];
    my $key    = "model $id";
    if ( !$cur ) { $plan->add( bucket => 'unknown-model', action => 'hold', key => $key, reason => "there is no reconciliation model $id" ); return $plan }
    my $want = $self->param('auto') ? 1 : 0;
    my $test = Odoo::Pack::Recon::ModelTest->new( ctx => $self->ctx, params => {
        model => $id, queue => 0, max_lines => $self->param('max_lines'),
        ( map { defined $self->param($_) ? ( $_ => $self->param($_) ) : () } qw(journal date_from date_to lines) ),
    } )->report;
    my $c = $test->{counts};
    my $words = "test over " . $test->{history}{lines} . ' reconciled line(s)' . ( $test->{history}{truncated} ? " of " . $test->{history}{history_lines} . ' (cut at max_lines)' : '' )
        . ": selected $c->{selected}, agreeing $c->{agreeing}, disagreeing $c->{disagreeing}"
        . ( defined $c->{missed} ? ", missed $c->{missed}, selected outside the group $c->{selected_outside}" : '' ) . "; $c->{applied_with_model} line(s) already name the model";
    $plan->note("model $id '" . text( $cur->{name} ) . "' ($cur->{rule_type}): $words");
    $plan->note( $test->{applies}{words} );
    $plan->note('auto_reconcile on: whatever applies the model reconciles the lines it selects without asking; the test above is the evidence, whether it is enough is the operator\'s') if $want;
    if ( ( $cur->{auto_reconcile} ? 1 : 0 ) == $want ) {
        $plan->add( bucket => 'unchanged', action => 'skip', key => $key, reason => "model $id already has auto_reconcile " . ( $want ? 'on' : 'off' ) );
        return $plan;
    }
    $plan->add(
        bucket => $want ? 'auto-on' : 'auto-off', action => 'write', model => 'account.reconcile.model', id => $id, key => $key,
        vals => { auto_reconcile => $want ? JSON::PP::true : JSON::PP::false }, before => { auto_reconcile => $cur->{auto_reconcile} ? JSON::PP::true : JSON::PP::false },
        line => "turn auto_reconcile " . ( $want ? 'ON' : 'off' ) . " for model $id '" . text( $cur->{name} ) . "' ($words)",
        reason => $test->{applies}{words},
    );
    return $plan;
}

1;
