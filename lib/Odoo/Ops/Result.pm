package Odoo::Ops::Result;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::JSON ();

use Odoo::Error;

=head1 NAME

Odoo::Ops::Result - what an apply actually did

=head1 DESCRIPTION

Always C<< applied => 1 >>, so it cannot be read as a plan. Outcome
counts - C<done skipped held failed not_attempted> - must sum to the
number of changes in the plan; the constructor refuses otherwise.
C<not_verified> counts the done changes that were not read back (a
call with no C<verify>, an unlink), so a zero C<verified> beside a zero
C<failed> can never mean "verified and none matched". C<verified>
counts the done creates and writes whose rows were read
back from the server afterwards.

What was made is in the result so the next step needs no journal:
C<created>, C<written> and C<unlinked> are C<< { model => [ids] } >> in
the order the journal has them, and C<custom> is C<< [ { key, kind,
returned, created } ] >> for every custom change that was done (what its handler
returned: a mailing's send state, a user's new id; C<created>, C<< [ { model, id, name, state } ] >>,
is there when the change made records as a side effect, see L<Odoo::Ops::Core::Action>, and for the picking of every
C<stock.transfer>, whose id is also in C<created> as C<< { 'stock.picking' => [id] } >>). The journal holds the
same facts line by line; the result gathers them. C<failed_changes> is
C<< [ { seq, key, action, model, id, message } ] >> for every change that
failed, with Odoo's message, so a screen can say why without the journal. An apply
that stops on a failed change carries them in every form of its answer: this
object (C<failed_changes>), the C<--json> of C<oom-ops apply>, and the result an
C<oomd> request answers. C<message> is Odoo's own text, as the journal holds it
(the journal's C<error> carries its C<kind>, C<category> and, for a refusal, its
C<code> as well).
C<unknown_changes> is the same list, with a C<reason>, for a write whose request
was sent and whose answer never came (a read timeout, a connection closed after
sending): Odoo may have made it, so it is not C<failed>. The counts carry
C<unknown> beside C<failed> when there is one (the key is absent otherwise), the
run stops there as for a failure, and C<resume> reads Odoo before it repeats the change. A fault
Odoo answered is always C<failed>.
C<held_changes> is C<< [ { seq, key, bucket, hold, reason } ] >> for every change
that apply held because it needed a choice only the caller can make (a validation
that opened the backorder wizard with no C<backorder> chosen: C<hold> is
C<backorder-choice>, the reason names the short moves).

=cut

my @OUTCOMES = qw(done skipped held failed not_attempted);

sub new ($class, %args) {
    my %counts = map { $_ => $args{counts}{$_} // 0 } @OUTCOMES;
    # unknown is there only when a change was left unknown: the counts of a run without one keep their shape
    $counts{unknown} = $args{counts}{unknown} if $args{counts}{unknown};
    my $sum    = 0;
    $sum += $_ for values %counts;
    Odoo::Error->throw(
        kind    => 'usage',
        message => "result outcomes sum to $sum but the plan has $args{total} changes",
    ) if $sum != $args{total};
    return bless {
        applied          => 1,
        op               => $args{op},
        plan_fingerprint => $args{plan_fingerprint},
        total            => $args{total},
        counts           => \%counts,
        by_bucket        => $args{by_bucket} // {},
        verified         => $args{verified} // 0,
        not_verified     => $args{not_verified} // 0,
        journal          => $args{journal},
        started          => $args{started},
        finished         => $args{finished},
        stopped_by       => $args{stopped_by},
        created          => $args{created} // {},
        written          => $args{written} // {},
        unlinked         => $args{unlinked} // {},
        custom           => $args{custom} // [],
        failed_changes   => $args{failed_changes} // [],
        unknown_changes  => $args{unknown_changes} // [],
        held_changes     => $args{held_changes} // [],
        invariants       => $args{invariants} // [],
        invariants_failed => $args{invariants_failed} // 0,
    }, $class;
}

sub applied    ($self) { 1 }
sub counts     ($self) { $self->{counts} }
sub total      ($self) { $self->{total} }
sub verified     ($self) { $self->{verified} }
sub not_verified ($self) { $self->{not_verified} }
sub stopped_by ($self) { $self->{stopped_by} }
sub created    ($self) { $self->{created} }
sub written    ($self) { $self->{written} }
sub unlinked   ($self) { $self->{unlinked} }
sub custom     ($self) { $self->{custom} }
sub invariants        ($self) { $self->{invariants} }
sub failed_changes    ($self) { $self->{failed_changes} }
sub unknown_changes   ($self) { $self->{unknown_changes} }
sub invariants_failed ($self) { $self->{invariants_failed} }
sub ok         ($self) { !$self->{counts}{failed} && !$self->{counts}{unknown} && !$self->{counts}{not_attempted} && !$self->{invariants_failed} }

sub to_hash ($self) { return { %$self } }

# the hash a file keeps: a custom entry's secret keys (an order's access token) are in the answer to the caller only, never on disk
sub to_hash_kept ($self) {
    my $h = { %$self };
    $h->{custom} = [ map { my $c = $_; ref $c->{secret} eq 'ARRAY' && ref $c->{returned} eq 'HASH'
        ? do { my %r = %{ $c->{returned} }; delete @r{ @{ $c->{secret} } }; +{ %$c, returned => \%r } } : $c } @{ $h->{custom} } ];
    return $h;
}

sub save ($self, $path) {
    open my $fh, '>', $path
        or Odoo::Error->throw( kind => 'config', message => "cannot write result $path: $!" );
    print {$fh} Odoo::JSON->new( pretty => 1 )->encode( $self->to_hash_kept );
    close $fh;
    return $path;
}

1;
