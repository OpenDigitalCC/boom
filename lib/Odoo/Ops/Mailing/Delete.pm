package Odoo::Ops::Mailing::Delete;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Mailing::Common;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Mailing::Delete - delete a draft mailing; a sent one is kept

=head1 SYNOPSIS

    oom-ops run mailing.delete --conf ops.conf --set mailing=7

=head1 DESCRIPTION

The owner's position (2026-10-15, open to change): a sent mailing is the
record of what went out and is kept. So C<mailing.delete> deletes a
mailing in C<draft> (which includes one that C<mailing.cancel> took back
from the queue) and holds any other:

    delete       the draft is unlinked (Odoo 16 allows it; proved on demo16)
    sent-kept    held: the mailing is in_queue, sending or done. The hold names the
                 traces and the contacts they point at, and says to archive it with
                 mailing.archive

A revert recreates a deleted draft from the before-image taken at
planning (subject, body, sender, reply-to, schedule and lists). The
recreated mailing is a new record with a B<new id>: nothing that referred
to the old id follows it, and a draft has no traces, so nothing is lost.

Series: written for Odoo 16; another series is refused by name until its
profile is probed.

=cut

sub op_name ($class) { 'mailing.delete' }
sub summary ($class) { 'Plan deleting a draft mailing (a sent one is kept: archive it instead)' }
sub pack    ($class) { 'mailing' }
sub params ($class) {
    {   mailing => { type => 'int', required => 1, help => 'the mailing id' } };
}
sub buckets ($class) {
    [ { name => 'delete', meaning => 'the draft mailing is unlinked; a revert recreates it with a new id' } ];
}
sub holds ($class) {
    [ { name => 'sent-kept', meaning => 'a sent (or queued, or sending) mailing is kept as the record of what went out; archive it with mailing.archive' } ];
}
sub read_scope ($class) {
    {   mailing => ['read'],
        trace   => [qw(search_read search_count)],
    };
}
sub write_scope ($class) { { mailing => [qw(read search_count unlink create)] } }

sub scope_for ($self, $phase) { Odoo::Ops::Mailing::Common::scope( $self, $phase, $self->SUPER::scope_for($phase) ) }

my @KEEP = qw(subject body_html body_arch email_from reply_to reply_to_mode schedule_type schedule_date);

sub plan ($self) {
    my $p = Odoo::Ops::Mailing::Common::ready($self);
    my $f = sub ($lf) { $p->field( mailing => $lf ) };
    my $id = $self->param('mailing');
    my $m  = $self->model('mailing')->read( [$id], [ map { $f->($_) } qw(state model lists active), @KEEP ] )->[0]
        or Odoo::Error->throw( kind => 'usage', message => "mailing.delete: no mailing $id" );
    my $state = $m->{ $f->('state') };
    my $subject = $m->{ $f->('subject') };
    my $plan = $self->new_plan( input_count => 1 );
    my $key  = "mailing:$id";

    if ( $state ne 'draft' ) {
        my $t = $p->field( trace => 'mailing' );
        my %tf = map { $_ => $p->field( trace => $_ ) } qw(email res_id model status);
        my $tm = $self->model('trace');
        my $n  = $tm->count( [ [ $t, '=', $id ] ] );
        my $rows = $tm->search_read( [ [ $t, '=', $id ] ], [ values %tf ], order => 'id asc', limit => 10 );
        my @who = map {
            my $c = ( $_->{ $tf{model} } // '' ) eq $p->model_name('contact') && $_->{ $tf{res_id} } ? ", contact $_->{$tf{res_id}}" : '';
            "$_->{$tf{email}} (trace $_->{id}$c, $_->{$tf{status}})"
        } @$rows;
        my $about = $n ? "its $n trace(s) point at " . join( '; ', @who ) . ( $n > @who ? "; and " . ( $n - @who ) . ' more' : '' ) : 'it has no traces';
        $plan->add( bucket => 'sent-kept', action => 'hold', key => $key, id => $id,
            reason => "mailing $id ('$subject') is $state: a sent mailing is kept as the record of what went out; archive it with mailing.archive. Deleting it would also delete the record of who was mailed: $about" );
        return $plan;
    }

    my %recreate = (
        ( map { $f->($_) => $m->{ $f->($_) } } grep { my $v = $m->{ $f->($_) }; defined $v && !ref $v && $v ne '0' && $v ne '' } @KEEP ),
        $f->('model') => Odoo::Ops::Mailing::Common::id_of( $m->{ $f->('model') } ),
        $f->('lists') => [ [ 6, 0, $m->{ $f->('lists') } // [] ] ],
        $f->('active') => $m->{ $f->('active') } ? JSON::PP::true : JSON::PP::false,
    );
    $plan->note("mailing $id ('$subject') is a draft; deleting it takes its record away. A revert recreates it from the before-image with a new id");
    $plan->add(
        bucket => 'delete', action => 'custom', handler => $self->op_name, kind => 'delete',
        model => $p->model_name('mailing'), id => $id, key => $key,
        before => { $f->('state') => 'draft', $f->('subject') => $subject },
        vals   => { recreate => \%recreate, state_field => $f->('state') },
        reason => "mailing $id ('$subject') is a draft and is deleted",
    );
    return $plan;
}

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "mailing.delete cannot apply kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'delete';
    my $mm = $client->model( $c->{model} );
    $mm->unlink( $c->{id} );
    # read back absence, archived records included: a delete that left the record is not verified
    my $left = $mm->count( [ [ 'id', '=', $c->{id} ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ] );
    return { id => $c->{id}, returned => { deleted => $c->{id} }, after => $left ? undef : { deleted => JSON::PP::true } };
}

sub undo_custom ($class, $entry) {
    return ( undef, "mailing.delete cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'delete';
    return {
        action => 'create', model => $entry->{model}, bucket => 'undo-delete', vals => { %{ $entry->{vals}{recreate} } },
        reason => "mailing $entry->{id} is recreated as a draft; the new record has a new id",
    };
}

1;
