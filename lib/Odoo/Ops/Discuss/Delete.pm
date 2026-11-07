package Odoo::Ops::Discuss::Delete;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Discuss::Common;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Discuss::Delete - delete a channel message the way Odoo's client does

=head1 SYNOPSIS

    oom-ops run discuss.delete --conf ops.conf --set message=120

=head1 DESCRIPTION

C<discuss.delete>: removes what a message says, on a channel or on a record's chatter. Odoo's own client does
not unlink the record: it empties the body and removes the attachments, at the
web route C</mail/message/update_content> (the same on 16, 18 and 19; 19 takes
the new content as C<update_data>, which the profile's C<empty_shape> names).
The method behind it, C<_message_update_content>, is private, so apply runs over a web session as the
login; see L<Odoo::Ops::Discuss::Common>). The message record stays on the
channel, with its author, date and parent; its body reads empty and its
attachments are deleted for good. On Odoo 18 and 19 the body is left holding
Odoo's edited marker only (a span with no text), which counts as empty. Odoo
19 also clears the message's parent link; apply reads the parent back and says
so when a parent that was set is gone. Apply reads the message back and says that in
Odoo's terms: C<body and attachments removed; the message record stays>.

Odoo's own rule decides who may: the route answers 404 Not Found unless the
login wrote the message or is an administrator (Access Rights). A plain RPC
C<unlink> or C<write> of a channel message is allowed by Odoo to any internal
user who can reach the channel, so it is not the path used here. Odoo also
refuses a message that is not a C<comment> (a join or a leave notification),
in its words. The plan names the message's author and type and leaves the
decision to Odoo.

    delete             the body and attachments are removed
    already-empty      the message has no body and no attachment - skipped
    unknown-message    this login can read no message with that id - held
    not-author     a message on a record's chatter that the login did not write, the login being no administrator - held
    series         a message on a record's chatter that this series does not empty (16 empties a logged note only) - held

A message on a record's chatter (a note posted with C<message_post>) is emptied by the same
route, so the record's history shows it removed. The plan names the record (model, id and
name), the message's author, subtype and date, and says it has no revert. Odoo's rule differs by
series: 16 empties a comment of subtype note only ("Only logged notes can have their content
updated"), 17 to 19 any comment without tracking values; on every series the route answers
404 unless the login wrote the message or is an administrator. The plan holds a message the
login did not write (C<not-author>, naming the author) and, on 16, a comment that is not a
note (C<series>), in Odoo's words.

It is irreversible: a revert holds it, saying the body and attachments are gone.
The revert of C<discuss.post> uses this operation, and so does the revert of a C<message_post>
call (see L<Odoo::Ops::Runner>). Series: 16, 18 and 19
(profiles C<profiles/discuss/>); 17 is refused by name as not probed.

=cut

sub op_name ($class) { 'discuss.delete' }
sub summary ($class) { 'Delete a Discuss channel message (empties it, as Odoo\'s client does)' }
sub pack    ($class) { 'discuss' }
sub buckets ($class) {
    return [
        { name => 'delete', meaning => 'the message\'s body and attachments are removed over Odoo\'s own web route; the record stays' },
        { name => 'already-empty', meaning => 'the message has no body and no attachment' },
    ];
}
sub holds ($class) {
    return [
        { name => 'unknown-message', meaning => 'this login can read no message with that id' },
        { name => 'not-author', meaning => 'the message is on a record\'s chatter, the login did not write it and is no administrator' },
        { name => 'series', meaning => 'the message is on a record\'s chatter and this series\' Odoo does not empty it (16: a comment that is not a note)' },
    ];
}

sub params ($class) {
    { message => { type => 'int', required => 1, help => 'the message id (discuss.messages prints it)' } };
}
sub read_scope ($class) {
    { channel => ['search_read'], message => ['search_read'], attachment => ['search_read'], 'ir.model.data' => ['check_object_reference'] };
}
# The write is a web route, not an RPC call, so there is no method to name for it:
# the scope holds the read-back of the message, which makes this a write operation.
sub write_scope ($class) { { message => ['read'] } }

sub plan ($self) {
    my $p = Odoo::Ops::Discuss::Common::ready($self);
    my $f = sub ( $lm, $lf ) { $p->field( $lm => $lf ) };
    my $plan = $self->new_plan( input_count => 1 );
    my $mid  = $self->param('message');
    my $key  = "message:$mid";
    my $hold = sub ( $bucket, $why ) { $plan->add( bucket => $bucket, action => 'hold', key => $key, reason => $why ); return $plan };

    my $m = Odoo::Ops::Discuss::Common::message_row( $self, $mid )
        or return $hold->( 'unknown-message', "message $mid is not readable by this login" );
    my $chatter = !defined $m->{channel};
    my @att = @{ $m->{attachments} };
    my $empty = Odoo::Ops::Discuss::Common::emptied( $m->{body} ) && !@att;
    if ($chatter) {
        require Odoo::Ops::Runner;
        my $where = "$m->{model} $m->{res_id}" . ( length( $m->{record} // '' ) ? " ($m->{record})" : '' );
        my $who = length $m->{author_name} ? $m->{author_name} : 'no author';
        if ( !$empty ) {
            my $me = Odoo::Ops::Discuss::Common::my_partner( $self->client );
            if ( ( $m->{author} // 0 ) != ( $me // -1 ) && !Odoo::Ops::Runner->is_admin( $self->ctx, $self->op_name ) ) {
                return $hold->( 'not-author',
                    "message $mid on $where was written by $who and this login is not an administrator; Odoo's route answers 404 Not Found unless the login wrote the message" );
            }
            if ( my $nid = Odoo::Ops::Discuss::Common::note_subtype($self) ) {
                return $hold->( 'series',
                    "Odoo " . $p->series . " refuses: Only logged notes can have their content updated on model '$m->{model}' "
                    . "(message $mid on $where is " . ( length $m->{subtype_name} ? "a '$m->{subtype_name}' message" : 'not a note' ) . ')' )
                    if ( $m->{subtype} // 0 ) != $nid;
            }
        }
    }
    if ($empty) {
        $plan->add( bucket => 'already-empty', action => 'skip', key => $key, id => $mid + 0, reason => "message $mid has no body and no attachment" );
        return $plan;
    }
    my $names = '';
    if (@att) {
        my $rows = $self->model('attachment')->search_read( [ [ 'id', 'in', \@att ] ], [ $f->( attachment => 'name' ) ] );
        $names = join ', ', map { $_->{ $f->( attachment => 'name' ) } } @$rows;
    }
    my $ch = $chatter ? undef : Odoo::Ops::Discuss::Common::channel_row( $self, $m->{channel} );
    my $where = $chatter ? "$m->{model} $m->{res_id}" . ( length( $m->{record} // '' ) ? " ($m->{record})" : '' ) : undef;
    $plan->add(
        bucket => 'delete', action => 'custom', handler => $self->op_name, kind => 'delete',
        model  => $p->model_name('message'), id => $mid + 0, key => $key,
        before => { $f->( message => 'body' ) => $m->{body}, $f->( message => 'attachments' ) => \@att },
        calls  => [ [ $p->model_name('message'), 'read' ] ],
        vals   => { message => $mid + 0, ( $chatter ? ( model => $m->{model}, res_id => $m->{res_id} + 0 ) : ( channel => $m->{channel} + 0 ) ), parent => $m->{parent} },
        line   => ( $chatter ? "empty message $mid on $where" : "empty message $mid of channel $m->{channel}" . ( $ch ? " ($ch->{name})" : '' ) )
            . ( length $m->{author_name} ? ", written by $m->{author_name}" : '' ) . ", type $m->{type}"
            . ( $chatter ? ", subtype " . ( length $m->{subtype_name} ? $m->{subtype_name} : 'none' ) . ( length( $m->{date} // '' ) ? ", dated $m->{date}" : '' ) : '' ) . ': '
            . 'body' . ( @att ? ' and ' . scalar(@att) . ' attachment' . ( @att == 1 ? '' : 's' ) . " ($names)" : '' )
            . ' removed for good; the message record stays' . ( $chatter ? ", emptied the way Odoo's client empties a note, so the record's history shows it removed; it has no revert" : '' ),
        reason => 'Odoo removes the body and the attachments and keeps the message; Odoo decides whether this login may',
    );
    return $plan;
}

=head2 apply_custom($class, $client, $change)

Called by the runner: the web route as the login, then the message read back.
The read-back holds when the body is empty, no attachment is left and the
message is still on its channel.

=cut

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "discuss.delete cannot apply kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'delete';
    my $p = Odoo::Ops::Discuss::Common::profile_for( $client, 'discuss.delete' );
    my $f = sub ($lf) { $p->field( message => $lf ) };
    my $v = $c->{vals};
    my $empty = { body => '', attachment_ids => [] };
    my $shape = $p->action('empty_shape');
    my $args  = $shape eq 'update_data' ? { message_id => $v->{message}, update_data => $empty }
        : $shape eq 'flat' ? { message_id => $v->{message}, %$empty }
        : Odoo::Error->throw( kind => 'config', message => "profile discuss/" . $p->series . " names empty_shape '$shape'; expected flat or update_data" );
    Odoo::Ops::Discuss::Common::web_call( $client, $p->action('empty_route'), $args );
    my $left = $client->model( $p->model_name('message') )->read_one( $v->{message}, [ map { $f->($_) } qw(model res_id body attachments parent) ] );
    Odoo::Error->throw( kind => 'fault', message => "message $v->{message} is gone after the route answered; Odoo was expected to keep the record" ) if !$left;
    my %after = (
        id => $v->{message}, ( defined $v->{model} ? ( model => $left->{ $f->('model') }, res_id => $left->{ $f->('res_id') } ) : ( channel => $left->{ $f->('res_id') } ) ),
        $f->('body') => $left->{ $f->('body') } // '', $f->('attachments') => [ @{ $left->{ $f->('attachments') } // [] } ],
    );
    my $parent_now = Odoo::Ops::Discuss::Common::id_of( $left->{ $f->('parent') } );
    my $parent_cleared = defined $v->{parent} && !defined $parent_now;
    my $ok = Odoo::Ops::Discuss::Common::emptied( $left->{ $f->('body') } ) && !@{ $after{ $f->('attachments') } }
        && ( $left->{ $f->('res_id') } // 0 ) == ( $v->{channel} // $v->{res_id} );
    return {
        reported => 'write',
        returned => {
            method => 'update_content',
            says   => "message $v->{message} " . ( defined $v->{model} ? "on $v->{model} $v->{res_id}" : "of channel $v->{channel}" ) . ": body and attachments removed; the message record stays"
                . ( $parent_cleared ? "; Odoo also cleared its parent (message $v->{parent})" : '' ),
            left   => { body => '', attachments => 0, record => JSON::PP::true, parent => $parent_now },
        },
        after => $ok ? \%after : undef,
    };
}

=head2 undo_custom($class, $entry)

None: the revert holds the row. Odoo removes the body and deletes the
attachments for good, so there is nothing to put back.

=cut

sub undo_custom ($class, $e) {
    my $mid = ref $e->{vals} eq 'HASH' ? $e->{vals}{message} : undef;
    return ( undef, 'message' . ( defined $mid ? " $mid" : '' ) . ": Odoo removed its body and deleted its attachments for good, so there is nothing to put back (the record stays, emptied)" );
}

1;
