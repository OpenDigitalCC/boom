package Odoo::Ops::Core::Note;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::Ops::Chatter;
use Odoo::Ops::Modules;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::Note - an internal note on records of any model with a chatter

=head1 SYNOPSIS

    oom-ops run core.note --conf ops.conf --set model=stock.picking --set id=12 --set body="Receipt corrected on the supplier's call"
    oom-ops run core.note --conf ops.conf --set model=stock.picking --set ids=12,13 --set body="..."
    oom-ops apply --conf ops.conf --plan <run>/plan.json

=head1 DESCRIPTION

C<core.note> posts an internal note on each record named, through the
model's own C<message_post> with the subtype C<mail.mt_note>: no follower is
notified and no mail is sent (L<Odoo::Ops::Chatter>). The records are named
by C<id> or by C<ids> (comma-separated). C<body> is plain text, put in one
paragraph with its markup escaped and its new lines as breaks, or HTML when
C<html> is on.

The plan names each record and the body, one change per record in bucket
C<note>; C<apply> posts them, in order, and reads each message back (a
C<comment> on that record). A model without a chatter (it does not inherit
C<mail.thread>) is refused when planning, C<refused/no-chatter>, naming the
model. A record that is not there is held C<unknown-record>. Odoo refuses a
note from a login with no email address on 16, 17 and 18, in its own words at
apply. The revert of a note empties the message, as C<discuss.delete> does.

The same note rides on a write: C<core.set> and C<core.import> take C<note>
and plan it after each record they write.

=cut

sub op_name ($class) { 'core.note' }
sub summary ($class) { 'Plan an internal note (no mail) on records of any model with a chatter, through its message_post' }
sub pack    ($class) { undef }
sub params ($class) {
    {   model => { type => 'str',  required => 1, help => 'physical model with a chatter, e.g. stock.picking' },
        id    => { type => 'int',  help => 'one record id' },
        ids   => { type => 'list', help => 'comma-separated record ids (instead of id)' },
        body  => { type => 'str',  required => 1, help => 'the note; plain text unless html is on' },
        html  => { type => 'bool', default => 0, help => 'body is already HTML' },
    };
}
sub buckets ($class) { [ { name => 'note', meaning => 'an internal note is posted on the record; no follower is notified and no mail is sent' } ] }
sub holds   ($class) { [ { name => 'unknown-record', meaning => 'no record has that id' } ] }
sub read_scope  ($class) { {} }    # built per run from the model
sub write_scope ($class) { {} }
sub writes      ($class) { 1 }

sub scope_for ($self, $phase) {
    my $m = $self->param('model');
    return {} if !defined $m;
    return { $m => ['search_read'] } if $phase ne 'apply';
    my %s = Odoo::Ops::Chatter::scope($m);
    return { %s, $m => [ 'message_post', 'search_read' ] };
}

sub plan ($self) {
    my $me    = $self->op_name;
    my $model = $self->param('model');
    Odoo::Error->throw( kind => 'usage', message => "$me: model must be a model name such as stock.picking, got '$model'" ) if !$self->is_model_name($model);
    my ( $one, $ids ) = ( $self->param('id'), $self->param('ids') );
    my $have_ids = $ids && @$ids;
    Odoo::Error->throw( kind => 'usage', message => "$me: give exactly one of id and ids", fix => 'name one record with --set id=N, or several with --set ids=N,M' )
        if ( defined $one ? 1 : 0 ) + ( $have_ids ? 1 : 0 ) != 1;
    my @want = defined $one ? ($one) : @$ids;
    my @bad = grep { !/\A[1-9][0-9]*\z/ } @want;
    Odoo::Error->throw( kind => 'usage', message => "$me: ids must be whole numbers above 0, got '$bad[0]'" ) if @bad;
    my $body = $self->param('body');
    Odoo::Error->throw( kind => 'usage', message => "$me: body is empty", fix => 'give the note as --set body=TEXT' ) if !defined $body || $body !~ /\S/;

    my $m = $self->client->model($model);
    my $f = eval { $m->fields } || Odoo::Ops::Modules->absent_model( $self->ctx, $me, $model, $@ );
    Odoo::Error->throw( kind => 'refused', code => 'no-chatter', message => "$me: " . Odoo::Ops::Chatter::no_chatter_words($model),
        fix => 'name a model with a chatter (one that inherits mail.thread)' ) if !Odoo::Ops::Chatter::has_chatter($f);

    my %seen;
    @want = grep { !$seen{$_}++ } map { 0 + $_ } @want;
    my %row = map { $_->{id} => $_ } @{ $m->search_read( [ [ 'id', 'in', \@want ] ], [ 'id', 'display_name' ], context => { active_test => JSON::PP::false } ) };
    my $html = Odoo::Ops::Chatter::body_html( $body, $self->param('html') );
    my $plan = $self->new_plan( input_count => scalar @want );
    for my $id (@want) {
        my $key = "$model:$id";
        my $r = $row{$id};
        if ( !$r ) {
            $plan->add( bucket => 'unknown-record', action => 'hold', key => $key, model => $model, id => $id, reason => "$me: no $model has id $id" );
            next;
        }
        my $name = defined $r->{display_name} && !ref $r->{display_name} ? $r->{display_name} : undef;
        $plan->add( Odoo::Ops::Chatter::note_change( $self, model => $model, id => $id, name => $name, body => $html, key => $key ) );
    }
    return $plan;
}

1;
