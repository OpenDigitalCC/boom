package Odoo::Ops::Stock::Cancel;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;
use Odoo::Ops::Profile;
use Odoo::Ops::Stock::Pickings;
use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Stock::Cancel - cancel existing pickings by id

=head1 SYNOPSIS

    oom-ops run stock.cancel --conf ops.conf --set pickings=12,13

=head1 DESCRIPTION

C<stock.cancel> calls C<action_cancel> on each picking named by id. What the
picking reserved is let go. One change is planned per picking, in bucket
C<cancel>; a picking that cannot or need not be cancelled is a hold that names
it, and nothing is written for it:

    not-found          no picking has that id
    done               the picking is done; Odoo cannot cancel it (a done
                       transfer is undone by a return, a separate operation)
    already-cancelled  the picking is cancelled already: reported, and not
                       an error for the rest of the batch

A cancelled picking is not un-cancelled by Odoo, so the revert of this
operation is refused, saying so. The answer, per picking, is its state after.

The operation is also what C<stock.transfer> with C<stop: reserved> reverts
with: the same change, planned from the journal, and refused with a named reason at apply
when the picking has been done since.

Series: 16, 18 and 19 have a profile; another series is refused by name until
it is probed.

=cut

sub op_name ($class) { 'stock.cancel' }
sub summary ($class) { 'Plan cancelling existing pickings by id (action_cancel); a done picking is held, a cancelled one reported' }
sub pack    ($class) { 'stock' }
sub params ($class) {
    { pickings => { type => 'list', required => 1, help => 'the picking ids, comma separated (or a JSON list), e.g. 12,13' } };
}
sub buckets ($class) {
    [ { name => 'cancel', meaning => 'a picking that is cancelled through Odoo\'s action_cancel; what it reserved is let go' } ];
}
sub holds ($class) {
    [
        { name => 'not-found',         meaning => 'no picking has this id' },
        { name => 'done',              meaning => 'the picking is done: Odoo cannot cancel it, a return undoes it' },
        { name => 'already-cancelled', meaning => 'the picking is cancelled already; reported, not an error for the batch' },
    ];
}
sub read_scope ($class)  { { picking => [qw(search_read read)] } }
sub write_scope ($class) { { picking => [qw(action_cancel read)] } }

=head2 calls

The (model, method) pairs a cancel is applied with.

=cut

sub calls ($class) { ( [ 'stock.picking', 'action_cancel' ], [ 'stock.picking', 'read' ], [ 'stock.picking', 'search_read' ] ) }

sub models_touched ($class, $c) { ( $c->{model} ) }

=head2 change($class, %picking)

The change that cancels one picking (C<id>, C<name>, C<state>), shared with the revert of a transfer that stopped at reserved.

=cut

sub change ($class, %p) {
    return {
        bucket => 'cancel', action => 'custom', handler => 'stock.cancel', kind => 'cancel',
        model  => 'stock.picking', id => $p{id}, key => "cancel:$p{id}",
        reason => $p{reason} // "cancel $p{name} (id $p{id}, $p{state})",
        ( defined $p{state} ? ( before => { state => $p{state} } ) : () ),
        vals   => { picking => $p{id}, name => $p{name}, state_before => $p{state} },
        irreversible => 'Odoo has no un-cancel: a cancelled picking stays cancelled',
        calls  => [ $class->calls ],
    };
}

sub plan ($self) {
    my $p = $self->profile;
    my $v = $p->validate( $self->client );
    Odoo::Error->throw( kind => 'refused', code => 'profile', message => 'stock profile does not match this server: ' . join( '; ', @{ $v->{missing} } ) ) if !$v->{ok};
    my @ids  = Odoo::Ops::Stock::Pickings->ids( $self->op_name, $self->param('pickings') );
    my $have = Odoo::Ops::Stock::Pickings->read( $self->client, $p, @ids );
    my $plan = $self->new_plan( input_count => scalar @ids );
    for my $id (@ids) {
        my $pk = $have->{$id};
        if ( !$pk ) {
            $plan->add( bucket => 'not-found', action => 'hold', key => "cancel:$id", reason => "no picking has id $id" );
            next;
        }
        my $label = "picking $pk->{name} (id $id)";
        if ( $pk->{state} eq 'done' ) {
            $plan->add( bucket => 'done', action => 'hold', key => "cancel:$id",
                reason => "$label is done and Odoo cannot cancel a done picking; a done transfer is undone by a return" );
        }
        elsif ( $pk->{state} eq 'cancel' ) {
            $plan->add( bucket => 'already-cancelled', action => 'hold', key => "cancel:$id", reason => "$label is already cancelled" );
        }
        else {
            $plan->add( %{ $self->change( %$pk ) } );
        }
    }
    $plan->note( scalar(@ids) . ' picking(s) named' );
    return $plan;
}

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "stock.cancel cannot apply kind '$c->{kind}'" ) if ( $c->{kind} // '' ) ne 'cancel';
    my $p   = Odoo::Ops::Profile->load( pack => 'stock', series => $client->server_series );
    my $pid = $c->{vals}{picking};
    my $now = Odoo::Ops::Stock::Pickings->read( $client, $p, $pid )->{$pid};
    Odoo::Error->throw( kind => 'refused', code => 'not-found', message => "picking $pid is gone: there is nothing to cancel" ) if !$now;
    my $label = "picking $now->{name} (id $pid)";
    Odoo::Error->throw( kind => 'refused', code => 'done',
        message => "$label is done and Odoo cannot cancel a done picking",
        fix     => 'a done transfer is undone by a return, which is a separate operation' ) if $now->{state} eq 'done';
    $client->model( $p->model_name('picking') )->call( 'action_cancel', [ [$pid] ] ) if $now->{state} ne 'cancel';
    my $after = Odoo::Ops::Stock::Pickings->read( $client, $p, $pid )->{$pid};
    my $ok    = $after && $after->{state} eq 'cancel';
    return {
        id       => $pid,
        after    => $ok ? { name => $after->{name}, state => $after->{state} } : undef,
        returned => { picking => $pid, name => $now->{name}, state_before => $now->{state}, state => $after ? $after->{state} : undef },
    };
}

=head2 undo_custom($journal_entry)

Always C<(undef, $reason)>: Odoo has no un-cancel, so the revert holds the
change as irreversible and says so.

=cut

sub undo_custom ($class, $entry) {
    return ( undef, "stock.cancel cannot be reverted: Odoo has no un-cancel, so picking " . ( $entry->{vals}{name} // $entry->{id} // '?' )
        . ' stays cancelled; make a new transfer if the move is wanted' );
}

1;
