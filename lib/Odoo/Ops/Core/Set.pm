package Odoo::Ops::Core::Set;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Digest::SHA ();
use JSON::PP ();
use MIME::Base64 qw(decode_base64);

use Odoo::Error;
use Odoo::Ops::Modules;
use Odoo::Ops::Runner;
use Odoo::Ops::Chatter;
use Odoo::Ops::Core::Import;
use Odoo::Ops::Core::OneRecord;
use Odoo::Ops::File;
use Odoo::Ops::Quiet ();

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::Set - write fields of one record, typed from fields_get

=head1 SYNOPSIS

    oom-ops run core.set --conf ops.conf --set model=crm.lead --set id=12 --set set.stage_id=3 --set set.priority=2
    oom-ops apply --conf ops.conf --plan <run>/plan.json

=head1 DESCRIPTION

C<core.set> writes some fields of one record. The parameters are C<model>,
C<id> and one C<set.E<lt>fieldE<gt>> per field, every one a string or an
integer, so a page binding can feed them from a request. Each value is typed
from the model's C<fields_get>: integer and many2one_reference (a whole number),
float and monetary (a number),
boolean (C<1 0 true false yes no>), date (C<YYYY-MM-DD>), datetime
(C<YYYY-MM-DD HH:MM:SS>), selection (the key), many2one (an id), many2many, char, text and
html. An empty value clears a char, text, html, date, datetime, selection or
many2one field; C<false> clears a many2one too (it is never the id 0).

A many2many field takes a list: C<--set 'set.category_id=[3,4]'> (ids),
C<--set 'set.category_id=["Sales","HR"]'> (names; a JSON number is an id, a string a
name) or C<--set set.category_id=3,4> (a whole number is an id, anything else a
name). It replaces the field's set: the plan holds Odoo's replace command and the
before-image (the ids the record has), so C<revert> puts the old set back. A name is
looked up by the related model's C<name>, without case, as C<core.import> looks it
up; one that no record has, or several have, is a usage error. An empty value, C<[]> or
C<false> clears the field. A field already holding exactly the ids is unchanged.

The plan holds one C<write> change with the values and the before-image of
the same fields, and a line per field with its before and after (a value over
40 characters is cut for the line; the plan holds it whole). A field already
holding the value is left out; when every field already holds its value the
record is skipped C<unchanged>. The apply is checked against the before-image
(a record changed since is C<stale>), reads the fields back and journals the
change, so C<revert> restores it.

A binary field takes a file: C<set.E<lt>fieldE<gt>> is a file value (C<< { name,
bytes, mimetype? } >>, see L<Odoo::Ops::File>) in a program, and
C<--file set.E<lt>fieldE<gt>=PATH> on the command line. It is planned as its own
change: the plan shows the name, size, SHA-256 and type, the bytes wait in the
run's blob store and are checked by digest at apply, and the apply reads the
field back and compares its digest (the journal holds the digest and size, never
the content). A binary field is written whatever it holds, since comparing would
read the old content; OOM keeps no copy of the content it replaces, so C<revert>
holds that change as C<irreversible> and restores the other fields.

A usage error names the field and carries a fix line: a field the model does not
have, a value that is not the field's type, a one2many field (core.import loads
one) or a reference, json or properties field (not set here). A record the search
does not show is read once: when Odoo refuses that read the answer is
C<refused/access> with Odoo's text, and only a record that is not there is held
C<unknown-record>. Held:

    unknown-record   no record has that id
    state-field      the pair sets the state of a model whose state Odoo changes through its own action; the operation is named

C<quiet> (default off) sends the quiet context of L<Odoo::Ops::Quiet> (no
tracking message, no follower, no assignment mail) joined with the
C<suppress: { context: ... }> that the model's behaviour file records for a write
of the fields set, as C<core.make> and C<core.action> do. The plan line names the
keys sent and the effect silenced (C<crm.lead> C<user_id>: the assignment mail);
when no recorded effect applies it says so, and the shared context is sent all
the same. The context rides on the planned write only; a revert is planned
without it.

C<note> (a text) posts an internal note on the record after its write, in the
same plan: a C<call> of the record's C<message_post> with the subtype Note (no
follower notified, no mail; L<Odoo::Ops::Chatter>), a support change in bucket
C<note> that the runner makes only when the write was done. A record skipped
C<unchanged> or held gets no note. A model without a chatter is refused
C<refused/no-chatter> unless C<note_optional> is on: then the plan says so and
the write goes ahead without a note.

Odoo's own rules (a required field, a constraint) are Odoo's to refuse.

=cut

sub op_name ($class) { 'core.set' }
sub summary ($class) { 'Plan writing fields of one record, each set.<field> typed from fields_get; the plan shows before and after' }
sub pack    ($class) { undef }
sub params ($class) {
    {   model         => { type => 'str', required => 1, help => 'physical model, e.g. crm.lead' },
        id            => { type => 'int', required => 1, help => 'the record id' },
        note          => { type => 'str', help => 'an internal note posted on the record after its write, in the same plan (no mail); a skipped or held record gets none' },
        note_optional => { type => 'bool', default => 0, help => 'a model without a chatter: write without the note (the plan says so) instead of refusing' },
        quiet         => { type => 'bool', default => 0, help => 'send the quiet context (no tracking, no chatter, no assignment mail) and whatever the behaviour file records as silencing this write (an assignee: mail_auto_subscribe_no_notify); the plan names the keys and the effect, or says no recorded effect applies' },
        'set.<field>' => { type => 'str', help => 'one per field to write: --set set.stage_id=3 --set set.priority=2 (the value is typed from fields_get; a many2many takes ids or names, [] clears it); a binary field takes a file: --file set.image_1920=PATH' },
    };
}
sub check_params ($class, $raw) {
    my $set  = Odoo::Ops::Core::OneRecord->set_params( $class->op_name, $raw );
    my %rest = map { $_ => $raw->{$_} } grep { !/\Aset\./ } keys %$raw;
    my $out  = $class->SUPER::check_params( \%rest );
    $out->{"set.$_"} = $set->{$_} for keys %$set;
    return $out;
}
sub buckets ($class) {
    [   { name => 'set',       meaning => 'the record is written with the fields that differ' },
        { name => 'unchanged', meaning => 'every field already holds the value' },
        { name => 'note',      meaning => 'the internal note posted after the write (note=; a support change, made only when the write was done)' },
    ];
}
sub holds ($class) {
    [   { name => 'unknown-record', meaning => 'no record has that id' },
        { name => 'state-field',    meaning => 'the pair sets the state of a model whose state Odoo changes through its own action; the operation that does it is named' },
    ];
}
sub read_scope  ($class) { {} }    # built per run from the model
sub write_scope ($class) { {} }
sub writes      ($class) { 1 }

sub scope_for ($self, $phase) {
    my $m = $self->param('model');
    return {} if !defined $m;
    my $s = { $m => $phase eq 'apply' ? [qw(read search_read write)] : [qw(read search_read)] };    # read: tells a refusal from a missing record
    if ( $phase eq 'apply' && _wants_note( $self->param('note') ) ) {
        my %n = Odoo::Ops::Chatter::scope($m);
        $s->{$_} = [ sort keys %{ { map { $_ => 1 } @{ $s->{$_} // [] }, @{ $n{$_} } } } ] for keys %n;
    }
    return $s;
}

sub _wants_note ($note) { return defined $note && !ref $note && $note =~ /\S/ ? 1 : 0 }

# a name in a many2many value is looked up as core.import looks it up, in the related model
sub _resolver ($self) {
    return sub ( $relation, $name ) {
        return $self->ctx->guard->with_scope( { %{ $self->scope_for('plan') }, $relation => ['search_read'] }, $self->op_name,
            sub { Odoo::Ops::Core::Import::lookup( $self, $relation, 'name', $name ) } );
    };
}

sub _sets ($self) {
    my $all = $self->all_params;
    return { map { substr( $_, 4 ) => $all->{$_} } grep { /\Aset\./ } keys %$all };
}

sub plan ($self) {
    my ( $model, $id ) = ( $self->param('model'), $self->param('id') );
    Odoo::Error->throw( kind => 'usage', message => "core.set: model must be a model name such as res.partner or website, got '$model'" ) if !$self->is_model_name($model);
    Odoo::Error->throw( kind => 'usage', message => 'core.set: id must be a whole number above 0' ) if $id < 1;
    my $set = $self->_sets;
    Odoo::Error->throw( kind => 'usage', message => 'core.set: no field to set', fix => 'give one or more --set set.<field>=<value>' ) if !%$set;

    my $m = $self->client->model($model);
    my $f = eval { $m->fields } || Odoo::Ops::Modules->absent_model( $self->ctx, 'core.set', $model, $@ );
    my $vals = Odoo::Ops::Core::OneRecord->typed_values( 'core.set', $model, $f, $set, resolver => $self->_resolver );
    my $note = $self->_note_for( $model, $f );

    my $plan = $self->new_plan( input_count => 1 );
    $plan->note( 'note: ' . Odoo::Ops::Chatter::no_chatter_words($model) . '; the write goes ahead without it (note_optional)' )
        if _wants_note( $self->param('note') ) && !defined $note;
    my $key  = "$model:$id";
    if ( my $why = Odoo::Ops::Core::OneRecord->state_hold( $self->ctx, $model, $vals ) ) {
        $plan->add( bucket => 'state-field', action => 'hold', key => $key, model => $model, id => $id, reason => $why );
        return $plan;
    }
    # a binary field is a file: planned as its own change, never read here (that would read the old content)
    my @file_names = sort grep { Odoo::Ops::File->is_value( $vals->{$_} ) } keys %$vals;
    my %is_file = map { $_ => 1 } @file_names;
    my @names = sort grep { !$is_file{$_} } keys %$vals;
    my ($row) = @{ $m->search_read( [ [ 'id', '=', $id ] ], [ 'id', @names, ( defined $note ? 'display_name' : () ) ], limit => 1, context => { active_test => JSON::PP::false } ) };
    if ( !$row ) {
        Odoo::Ops::Core::OneRecord->refused_or_missing( 'core.set', $m, $model, $id );
        $plan->add( bucket => 'unknown-record', action => 'hold', key => $key, model => $model, id => $id, reason => "core.set: $model has no record with id $id" );
        return $plan;
    }
    my ( %new, %before, @line );
    for my $n (@names) {
        my $d = $f->{$n};
        # an html field is compared as the text it shows: Odoo re-writes the markup
        my $type = $d->{type} // '';
        my $same = $type eq 'html'    ? Odoo::Ops::Core::Import::_text( $row->{$n} ) eq Odoo::Ops::Core::Import::_text( $vals->{$n} )
                 : $type eq 'boolean' ? ( $row->{$n} ? 1 : 0 ) == ( $vals->{$n} ? 1 : 0 )
                 : $type eq 'many2many' ? join( ',', sort { $a <=> $b } @{ $row->{$n} // [] } ) eq join( ',', sort { $a <=> $b } @{ $vals->{$n}[0][2] } )
                 :                      !Odoo::Ops::Runner::_diffs( { $n => $vals->{$n} }, $row );
        next if $same;
        $new{$n}    = $vals->{$n};
        $before{$n} = $row->{$n};
        push @line, "$n " . Odoo::Ops::Core::OneRecord->shown( $row->{$n}, $type ) . ' -> ' . Odoo::Ops::Core::OneRecord->shown( $vals->{$n}, $type );
    }
    if ( !%new && !@file_names ) {
        $plan->add( bucket => 'unchanged', action => 'skip', key => $key, model => $model, id => $id, reason => "$model $id already holds every value" );
        return $plan;
    }
    # quiet: the shared context and the behaviour file's silencing context for the fields written (Odoo::Ops::Quiet)
    my $q = $self->param('quiet') ? Odoo::Ops::Quiet::quiet_for( $self->ctx->behaviour($model), 'write', [ sort( keys %new ), @file_names ] ) : undef;
    my $last;    # the last change of the record, which its note follows
    $last = $plan->add(
        bucket => 'set', action => 'write', key => $key, model => $model, id => $id, vals => \%new, before => \%before,
        ( $q ? ( context => $q->{context} ) : () ),
        line   => "$model $id: " . join( '; ', @line ) . ( $q ? "; $q->{words}" : '' ), reason => "$model $id: " . join( ', ', sort keys %new ) . ( $q ? ', quiet' : '' ),
    ) if %new;
    my $first = %new ? 0 : 1;    # the plan counts the record once: the changes after the first are support
    for my $n (@file_names) {
        my $s = Odoo::Ops::File->slim( $vals->{$n} );
        $last = $plan->add(
            ( $first-- > 0 ? () : ( support => 1 ) ),
            bucket => 'set', action => 'custom', handler => 'core.set', kind => 'set-binary', key => $key, model => $model, id => $id + 0,
            calls => [ [ $model, 'write' ], [ $model, 'read' ] ],
            ( $q ? ( context => $q->{context} ) : () ),
            vals => { $n => $plan->blob_value( Odoo::Ops::File->base64( $vals->{$n} ) ) },
            file => { field => $n, name => $s->{name}, bytes => $s->{bytes}, sha256 => $s->{sha256}, mimetype => $s->{mimetype} },
            line => "$model $id: $n <- $s->{name} ($s->{bytes} bytes, sha256 $s->{sha256}, $s->{mimetype})" . ( $q ? "; $q->{words}" : '' ),
            reason => "$model $id: $n, held once in the run folder (blobs/) and checked by digest at apply",
        );
    }
    my $name = defined $row->{display_name} && !ref $row->{display_name} ? $row->{display_name} : undef;
    $plan->add( Odoo::Ops::Chatter::note_change( $self, model => $model, id => $id, name => $name, body => $note, key => "note:$key",
        follows => $last, support => 1 ) ) if defined $note;
    return $plan;
}

# the note's HTML when one is asked for and the model has a chatter; a model without one is refused unless note_optional
sub _note_for ($self, $model, $f) {
    my $text = $self->param('note');
    return undef if !_wants_note($text);
    return Odoo::Ops::Chatter::body_html($text) if Odoo::Ops::Chatter::has_chatter($f);
    return undef if $self->param('note_optional');
    Odoo::Error->throw( kind => 'refused', code => 'no-chatter', message => $self->op_name . ': ' . Odoo::Ops::Chatter::no_chatter_words($model),
        fix => 'leave note out, or pass --set note_optional=1 to write without the note' );
}


=head2 apply_custom($class, $client, $change)

Writes a binary field from the blob the runner has read back, reads the field
back and compares its SHA-256 with the plan's. The journal gets the field's
digest and size, never its content.

=cut

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "core.set cannot apply kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'set-binary';
    my $f = $c->{file};
    my $m = $client->model( $c->{model} );
    my $b64 = $c->{vals}{ $f->{field} };
    Odoo::Error->throw( kind => 'refused', code => 'blob', message => "the bytes for $c->{model}.$f->{field} are not the file that was planned (digest differs)",
        fix => 'plan again with oom-ops run core.set' ) if Digest::SHA::sha256_hex( decode_base64($b64) ) ne $f->{sha256};
    $m->write( $c->{id}, { $f->{field} => $b64 }, ( $c->{context} ? ( context => $c->{context} ) : () ) );
    my $row = $m->read_one( $c->{id}, [ $f->{field} ] );
    my $got = ref $row eq 'HASH' && defined $row->{ $f->{field} } && !ref $row->{ $f->{field} } ? decode_base64( $row->{ $f->{field} } ) : undef;
    my $ok  = defined $got && Digest::SHA::sha256_hex($got) eq $f->{sha256} && length($got) == $f->{bytes};
    my $facts = { field => $f->{field}, name => $f->{name}, bytes => $f->{bytes}, sha256 => $f->{sha256} };
    return { id => $c->{id}, returned => $facts, after => ( $ok ? { id => $c->{id}, %$facts } : undef ) };
}

=head2 undo_custom($class, $entry)

None: OOM keeps no copy of the content a file replaced, so the revert holds the
change and says so.

=cut

sub undo_custom ($class, $entry) {
    my $f = ref $entry->{returned} eq 'HASH' ? $entry->{returned}{field} : undef;
    return ( undef, "$entry->{model} $entry->{id}" . ( defined $f ? " field $f" : '' ) . ' was replaced by a file; OOM keeps no copy of the content it replaced, so it cannot put it back' );
}

1;
