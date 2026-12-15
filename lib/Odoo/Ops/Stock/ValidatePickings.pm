package Odoo::Ops::Stock::ValidatePickings;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Profile;
use Odoo::Ops::Stock::Pickings;
use Odoo::Ops::Stock::Validate;
use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Stock::ValidatePickings - validate existing pickings by id, answering only the wizards the plan decided

=head1 SYNOPSIS

    oom-ops run stock.validate --conf ops.conf --set pickings=12,13
    oom-ops run stock.validate --conf ops.conf --set pickings=14 --set backorder=create
    oom-ops run stock.validate --conf ops.conf --set pickings=15 --set allow_expired=1

=head1 DESCRIPTION

C<stock.validate> validates pickings that already exist and are reserved
(C<assigned>), what C<stock.transfer> with C<stop: reserved> leaves. What is
reserved is what is validated: on 16 the reserved quantity of each move line is
staged as its done quantity first (a line that already has one is left as it
is), on 17 and later Odoo picks the reserved lines itself.

The two decisions Odoo may ask for are the caller's, passed to
L<Odoo::Ops::Stock::Validate> exactly: C<backorder> (C<create>: the remainder
becomes a backorder; C<cancel>: it is closed) and C<allow_expired> (a lot past
its expiry may be validated). Nothing else is answered.

One change is planned per picking, in bucket C<validate>. A picking that
cannot be validated as asked is a hold that names it, and nothing is written
for it:

    not-found      no picking has that id
    already-done   the picking is done
    cancelled      the picking is cancelled
    not-reserved   the picking is in a state other than assigned (the
                   state is named: confirmed, waiting, draft)
    backorder      a move is reserved short, Odoo will ask what to do with
                   the remainder, and the plan has no backorder choice
    expiry         a reserved lot is past its expiry, Odoo will ask, and the
                   plan has no allow_expired

The last two are read from the picking as it stands; if Odoo asks at apply
what the plan did not expect, the change is held then (the staged quantities
are put back), never answered for the caller. The answer, per picking, is the
state after, the backorder it made (id and name) and the wizards answered.
The backorder is also reported as C<touched>, so the invariant
C<lot-totals-internal> reads its lines with the picking's.

A validated picking is undone by a return, which is a separate operation: the
revert of this one is refused, saying so.

Series: 16, 18 and 19 have a profile; another series is refused by name until
it is probed.

=cut

sub op_name ($class) { 'stock.validate' }
sub summary ($class) { 'Plan validating existing reserved pickings by id; backorder and allow_expired are the caller\'s decisions' }
sub pack    ($class) { 'stock' }
sub params ($class) {
    {   pickings      => { type => 'list', required => 1, help => 'the picking ids, comma separated (or a JSON list), e.g. 12,13' },
        backorder     => { type => 'str',  help => 'create or cancel: the answer to Odoo\'s backorder question for a picking reserved short; without it such a picking is held' },
        allow_expired => { type => 'bool', default => 0, help => '1 answers Odoo\'s expiry question yes for a reserved lot past its expiry; without it such a picking is held' },
    };
}
sub buckets ($class) {
    [ { name => 'validate', meaning => 'a reserved picking that is validated through Odoo\'s own button_validate, the wizards the plan decided answered' } ];
}
sub holds ($class) {
    [
        { name => 'not-found',    meaning => 'no picking has this id' },
        { name => 'already-done', meaning => 'the picking is done' },
        { name => 'cancelled',    meaning => 'the picking is cancelled' },
        { name => 'not-reserved', meaning => 'the picking is not assigned; its state is named' },
        { name => 'backorder',    meaning => 'a move is reserved short and the plan has no backorder choice; the setting that answers it is named' },
        { name => 'expiry',       meaning => 'a reserved lot is past its expiry and the plan has no allow_expired; the setting that answers it is named' },
    ];
}
sub read_scope ($class) {
    {   picking   => [qw(search_read read)],
        move      => [qw(search_read read)],
        move_line => [qw(search_read read)],
        lot       => [qw(search_read read)],
    };
}
sub write_scope ($class) { { picking => [qw(button_validate read)] } }

# what the apply makes: the stage (16), the validation, the wizards the plan decided, the read-back
sub calls ($class, %o) {
    return (
        ( map { [ 'stock.picking', $_ ] } qw(read search_read button_validate) ),
        [ 'stock.move', 'search_read' ],
        ( map { [ 'stock.move.line', $_ ] } qw(search_read write) ),
        ( $o{backorder} ? ( map { [ 'stock.backorder.confirmation', $_ ] } 'create', $o{backorder} eq 'create' ? 'process' : 'process_cancel_backorder' ) : () ),
        ( $o{allow_expired} ? ( map { [ 'expiry.picking.confirmation', $_ ] } qw(create process) ) : () ),
    );
}
sub scope_for ($self, $phase) {
    my $s = $self->SUPER::scope_for($phase);
    if ( $phase eq 'apply' ) {
        my %add = (
            $self->physical_model('picking')   => [qw(search_read read button_validate)],
            $self->physical_model('move')      => ['search_read'],
            $self->physical_model('move_line') => [qw(search_read write)],
            $self->physical_model('backorder_wizard') => [qw(create process process_cancel_backorder)],
            'expiry.picking.confirmation' => [qw(create process)],
        );
        for my $m ( keys %add ) { $s->{$m} = [ sort keys %{ { map { $_ => 1 } @{ $s->{$m} // [] }, @{ $add{$m} } } } ] }
    }
    return $s;
}

sub models_touched ($class, $c) { ( $c->{model}, qw(stock.move stock.move.line stock.quant) ) }

sub plan ($self) {
    my $p = $self->profile;
    my $v = $p->validate( $self->client );
    Odoo::Error->throw( kind => 'refused', code => 'profile', message => 'stock profile does not match this server: ' . join( '; ', @{ $v->{missing} } ) ) if !$v->{ok};
    my $backorder = $self->param('backorder');
    Odoo::Error->throw( kind => 'usage', message => "stock.validate: backorder is 'create' or 'cancel', got '$backorder'" )
        if defined $backorder && $backorder !~ /\A(?:create|cancel)\z/;
    my $allow = $self->param('allow_expired') ? 1 : 0;
    my @ids   = Odoo::Ops::Stock::Pickings->ids( $self->op_name, $self->param('pickings') );
    my $have  = Odoo::Ops::Stock::Pickings->read( $self->client, $p, @ids );
    my $now   = Odoo::Ops::iso_time( $self->{ctx}->now ) =~ s/T/ /r =~ s/Z\z//r;
    my $plan  = $self->new_plan( input_count => scalar @ids );
    for my $id (@ids) {
        my $pk = $have->{$id};
        my %at = ( key => "validate:$id" );
        if ( !$pk ) {
            $plan->add( bucket => 'not-found', action => 'hold', %at, reason => "no picking has id $id" );
            next;
        }
        my $label = "picking $pk->{name} (id $id)";
        my $st    = $pk->{state};
        if    ( $st eq 'done' )   { $plan->add( bucket => 'already-done', action => 'hold', %at, reason => "$label is already done" ); next }
        elsif ( $st eq 'cancel' ) { $plan->add( bucket => 'cancelled',    action => 'hold', %at, reason => "$label is cancelled" ); next }
        elsif ( $st ne 'assigned' ) {
            $plan->add( bucket => 'not-reserved', action => 'hold', %at,
                reason => "$label is $st, not assigned (reserved); stock.validate works from assigned" );
            next;
        }
        my $moves = Odoo::Ops::Stock::Pickings->moves( $self->client, $p, $id );
        my $short = Odoo::Ops::Stock::Pickings->short_text($moves);
        if ( length $short && !defined $backorder ) {
            $plan->add( bucket => 'backorder', action => 'hold', %at,
                reason => "$label is reserved short ($short): Odoo will open the stock.backorder.confirmation wizard, which this plan did not decide; "
                    . 'give backorder=create (the remainder becomes a backorder) or backorder=cancel (the remainder is closed)' );
            next;
        }
        if ( !$allow && $p->has_field( lot => 'expiration' ) ) {
            my %lot = map { $_ => 1 } map { @{ $_->{lots} } } @$moves;
            my $expired = [];
            if (%lot) {
                my $ef = $p->field( lot => 'expiration' );
                my $rows = $self->model('lot')->search_read( [ [ 'id', 'in', [ sort { $a <=> $b } keys %lot ] ] ], [ 'id', $p->field( lot => 'name' ), $ef ] );
                $expired = [ grep { ref $_->{$ef} ? 0 : defined $_->{$ef} && $_->{$ef} ne '' && $_->{$ef} le $now } @$rows ];
                my $nf = $p->field( lot => 'name' );
                if (@$expired) {
                    $plan->add( bucket => 'expiry', action => 'hold', %at,
                        reason => "$label holds a lot past its expiry (" . join( ', ', map { "$_->{$nf} expired " . substr( $_->{$ef}, 0, 10 ) } @$expired )
                            . '): Odoo will open the expiry.picking.confirmation wizard, which this plan did not decide; give allow_expired=1 to validate it' );
                    next;
                }
            }
        }
        $plan->add( %{ $self->change( id => $id, name => $pk->{name}, backorder => $backorder, allow_expired => $allow, short => $short ) } );
    }
    $plan->note( scalar(@ids) . ' picking(s) named' . ( defined $backorder ? "; backorder=$backorder" : '' ) . ( $allow ? '; allow_expired' : '' ) );
    return $plan;
}

=head2 change($class, %picking)

The change that validates one picking.

=cut

sub change ($class, %p) {
    return {
        bucket => 'validate', action => 'custom', handler => 'stock.validate', kind => 'validate',
        model  => 'stock.picking', id => $p{id}, key => "validate:$p{id}",
        reason => "validate picking $p{name} (id $p{id})" . ( length( $p{short} // '' ) ? " reserved short ($p{short}); the remainder is " . ( $p{backorder} eq 'create' ? 'a backorder' : 'closed' ) : '' )
            . ( $p{allow_expired} ? '; an expired lot is allowed' : '' ),
        before => { state => 'assigned' },
        vals   => { picking => $p{id}, name => $p{name}, ( defined $p{backorder} ? ( backorder => $p{backorder} ) : () ), allow_expired => ( $p{allow_expired} ? JSON::PP::true : JSON::PP::false ) },
        irreversible => 'a validated picking is undone by a return, which is a separate operation',
        calls  => [ $class->calls( backorder => $p{backorder}, allow_expired => $p{allow_expired} ) ],
    };
}

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "stock.validate cannot apply kind '$c->{kind}'" ) if ( $c->{kind} // '' ) ne 'validate';
    my $p   = Odoo::Ops::Profile->load( pack => 'stock', series => $client->server_series );
    my $v   = $c->{vals};
    my $pid = $v->{picking};
    my $f   = sub ( $lm, $lf ) { $p->field( $lm => $lf ) };
    my $now = Odoo::Ops::Stock::Pickings->read( $client, $p, $pid )->{$pid};
    Odoo::Error->throw( kind => 'refused', code => 'not-found', message => "picking $pid is gone: there is nothing to validate" ) if !$now;
    Odoo::Error->throw( kind => 'refused', code => 'not-reserved', message => "picking $now->{name} (id $pid) is $now->{state} now, not assigned: planned again, it would be held" )
        if $now->{state} ne 'assigned';

    # 16: Odoo validates what has a done quantity, and a picking with none opens the immediate-transfer wizard,
    # which fills it from the reservation as a guess. Validating what is reserved is what this operation is asked,
    # so the reservation is staged as the done quantity, line by line, and put back if the validation is held.
    my @staged;
    if ( !$p->has_field( move_line => 'picked' ) && $p->has_field( move_line => 'reserved' ) ) {
        my ( $held, $done ) = ( $f->( move_line => 'reserved' ), $f->( move_line => 'done' ) );
        my $line = $client->model( $p->model_name('move_line') );
        for my $l ( @{ $line->search_read( [ [ $f->( move_line => 'picking' ), '=', $pid ] ], [ 'id', $held, $done ] ) } ) {
            next if ( $l->{$done} // 0 ) > 0 || ( $l->{$held} // 0 ) <= 0;
            $line->write( $l->{id}, { $done => $l->{$held} } );
            push @staged, $l->{id};
        }
    }
    my $wizards = eval { Odoo::Ops::Stock::Validate->run( $client, $p, $pid, ( defined $v->{backorder} ? ( backorder => $v->{backorder} ) : () ), allow_expired => $v->{allow_expired} ? 1 : 0, hold_expiry => 1 ) };
    if ( my $err = $@ ) {
        eval { $client->model( $p->model_name('move_line') )->write( $_, { $f->( move_line => 'done' ) => 0 } ) for @staged };
        die $err;
    }
    my $after = Odoo::Ops::Stock::Pickings->read( $client, $p, $pid )->{$pid};
    my $bos = $client->model( $p->model_name('picking') )->search_read( [ [ $f->( picking => 'backorder' ), '=', $pid ] ], [ 'id', $f->( picking => 'name' ) ], order => 'id' );
    my @bo = map { { id => $_->{id}, name => $_->{ $f->( picking => 'name' ) } } } @$bos;
    my $ok = $after && $after->{state} eq 'done';
    my %answer = ( picking => $pid, name => $now->{name}, state => $after ? $after->{state} : undef, backorders => \@bo, wizards => $wizards );
    # the backorders are pickings this apply brought into being: the invariants' crossings read them with the one it names
    my $pm = $p->model_name('picking');
    return { id => $pid, after => $ok ? { name => $after->{name}, state => $after->{state}, backorders => \@bo, wizards => $wizards } : undef, returned => \%answer,
        ( @bo ? ( touched => [ map { +{ model => $pm, id => $_->{id}, name => $_->{name} } } @bo ] ) : () ) };
}

=head2 undo_custom($journal_entry)

Always C<(undef, $reason)>: a validated picking is undone by a return, a
separate operation, so the revert is refused and says so.

=cut

sub undo_custom ($class, $entry) {
    return ( undef, 'stock.validate cannot be reverted: picking ' . ( $entry->{vals}{name} // $entry->{id} // '?' )
        . ' is validated, and a validated picking is undone by a return, which is a separate operation (not part of this one)' );
}

1;
