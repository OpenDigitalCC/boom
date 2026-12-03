package Odoo::Ops::Stock::Pickings;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;

=head1 NAME

Odoo::Ops::Stock::Pickings - what the operations that act on existing pickings by id share

=head1 DESCRIPTION

C<stock.validate> and C<stock.cancel> take picking ids, and C<stock.transfer>
with C<stop: reserved> reports what Odoo reserved. This module holds the three
things they have in common: the id list, the picking rows read by id, and the
per-move report of what is reserved against what was planned.

=head2 ids($op_name, $value)

The positive integer ids of C<$value> (a list, or the comma separated text of
one), each once and in the order given. An empty list, or an entry that is not
a positive integer, is C<usage>, naming the entry.

=cut

sub ids ($class, $op, $value) {
    my @raw = ref $value eq 'ARRAY' ? @$value : defined $value ? split( /\s*,\s*/, $value ) : ();
    @raw = grep { defined && length } @raw;
    Odoo::Error->throw( kind => 'usage', message => "$op: parameter 'pickings' holds no picking id", fix => 'give one or more picking ids, e.g. --set pickings=12,13' ) if !@raw;
    my ( %seen, @ids );
    for my $r (@raw) {
        Odoo::Error->throw( kind => 'usage', message => "$op: parameter 'pickings': '$r' is not a picking id (a positive whole number)" ) if "$r" !~ /\A[1-9]\d*\z/;
        push @ids, 0 + $r if !$seen{ 0 + $r }++;
    }
    return @ids;
}

=head2 read($client, $profile, @ids)

The pickings among C<@ids> that exist, as C<< { id => { id, name, state } } >>.
An id that is not there is absent from the answer: the caller names it.

=cut

sub read ($class, $client, $p, @ids) {
    my $f = sub ($lf) { $p->field( picking => $lf ) };
    my $rows = $client->model( $p->model_name('picking') )->search_read( [ [ 'id', 'in', \@ids ] ], [ 'id', $f->('name'), $f->('state') ] );
    return { map { $_->{id} => { id => $_->{id}, name => $_->{ $f->('name') }, state => $_->{ $f->('state') } } } @$rows };
}

=head2 moves($client, $profile, $picking_id)

The live moves of a picking (not the cancelled ones) as C<< [ { move, product,
product_name, planned, reserved, short, state, lots } ] >>: C<planned> is the
demand, C<reserved> the quantity its move lines hold (the move line's reserved
quantity on 16, its quantity on 17 and later, where a line that is not picked
holds a reservation), C<short> true when less is reserved than planned. The
quantity is not decided on for the caller: a short reservation is reported.
C<lots> are the lot ids of the lines that hold a reservation.

=cut

sub moves ($class, $client, $p, $pid) {
    my $f = sub ( $lm, $lf ) { $p->field( $lm => $lf ) };
    my $held = $p->has_field( move_line => 'reserved' ) ? $f->( move_line => 'reserved' ) : $f->( move_line => 'done' );
    my @mv = grep { ( $_->{ $f->( move => 'state' ) } // '' ) ne 'cancel' }
        @{ $client->model( $p->model_name('move') )->search_read( [ [ $f->( move => 'picking' ), '=', $pid ] ],
            [ 'id', $f->( move => 'product' ), $f->( move => 'demand' ), $f->( move => 'state' ) ], order => 'id' ) };
    my $lines = $client->model( $p->model_name('move_line') )->search_read( [ [ $f->( move_line => 'picking' ), '=', $pid ] ],
        [ 'id', $f->( move_line => 'move' ), $f->( move_line => 'lot' ), $held ] );
    my ( %got, %lot );
    for my $l (@$lines) {
        my $m = $l->{ $f->( move_line => 'move' ) };
        $m = $m->[0] if ref $m;
        my $q = $l->{$held} // 0;
        next if $q <= 0;
        $got{$m} += $q;
        my $lot = $l->{ $f->( move_line => 'lot' ) };
        push @{ $lot{$m} }, ref $lot ? $lot->[0] : $lot if $lot;
    }
    return [ map {
        my $pr = $_->{ $f->( move => 'product' ) };
        my $planned  = 0 + sprintf( '%.3f', $_->{ $f->( move => 'demand' ) } // 0 );
        my $reserved = 0 + sprintf( '%.3f', $got{ $_->{id} } // 0 );
        { move => $_->{id}, product => ( ref $pr ? $pr->[0] : $pr ), product_name => ( ref $pr ? $pr->[1] : $pr ),
          planned => $planned, reserved => $reserved, short => ( $reserved + 0.001 < $planned ? JSON::PP::true : JSON::PP::false ),
          state => $_->{ $f->( move => 'state' ) }, lots => $lot{ $_->{id} } // [] }
    } @mv ];
}

=head2 short_text($moves)

The moves that are short as one phrase, C<C40 planned 10 reserved 6; ...>, or
the empty string when none is.

=cut

sub short_text ($class, $moves) {
    return join '; ', map { "$_->{product_name} planned $_->{planned} reserved $_->{reserved}" } grep { $_->{short} } @$moves;
}

1;
