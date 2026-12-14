package Odoo::Ops::Chatter;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Ops::Discuss::Common ();

=head1 NAME

Odoo::Ops::Chatter - an internal note on a record's chatter, as a planned change

=head1 SYNOPSIS

    use Odoo::Ops::Chatter;

    my $f = $client->model('stock.picking')->fields;
    Odoo::Ops::Chatter::has_chatter($f) or ...;
    $plan->add( Odoo::Ops::Chatter::note_change( $op,
        model => 'stock.picking', id => 12, body => Odoo::Ops::Chatter::body_html( $text, 0 ),
        key => 'note:stock.picking:12', bucket => 'note' ) );

=head1 DESCRIPTION

How OOM posts an internal note on a record, shared by C<core.note>, the C<note>
parameter of C<core.set> and C<core.import>, and the C<message_post> route of
C<crm.note>. The note is a C<call> change of the record's own C<message_post>
with C<message_type> C<comment> and the subtype C<mail.mt_note>: Odoo notifies
no follower (the subtype is internal and no follower is subscribed to it by
default) and the call names no partner, so no mail is made. 17, 18 and 19 escape
a body given as a string unless C<body_is_html> is true (source 17.0, 18.0, 19.0
C<mail_thread.py>); 16 reads a string body as HTML and has no such argument, so
the flag is sent from 17 on. The call is read back: the message Odoo returns must
be a C<comment> on that record. The revert of a C<message_post> call empties the
message (L<Odoo::Ops::Runner>), as C<discuss.delete> does.

Odoo refuses a note from a login with no email address on 16 to 18 (in its own
words, at apply); C<crm.note>, C<crm_page.note> and C<credit.note> create the
C<mail.message> directly for that reason and keep doing so.

=head2 has_chatter(\%fields)

True when the model's C<fields_get> shows the chatter of C<mail.thread>
(C<message_ids>), the mixin whose C<message_post> a note goes through.

=cut

sub has_chatter ($fields) { return ref $fields eq 'HASH' && $fields->{message_ids} ? 1 : 0 }

=head2 no_chatter_words($model)

The words a plan uses for a model without a chatter.

=cut

sub no_chatter_words ($model) { return "$model has no chatter (it does not inherit mail.thread), so a note cannot be posted on its records" }

=head2 body_html($text, $html)

The HTML of a note: C<$text> as given when C<$html> is on, else the plain text
escaped, its new lines as breaks, in one paragraph.

=cut

sub body_html ( $text, $html = 0 ) { return $html ? $text : Odoo::Ops::Discuss::Common::text_html($text) }

=head2 note_change($op, %a)

The change that posts the note, for C<< $plan->add >>: C<model>, C<id> (or
C<id_ref>, the record an earlier change of the plan makes), C<body> (HTML),
C<key>, C<bucket> (default C<note>), and optionally C<follows> (the C<seq> of
the change the note is about: the runner posts it only when that change was
done), C<support>, C<name> (how the plan line names the record) and C<line>.

=cut

sub note_change ( $op, %a ) {
    my $series = $op->client->server_series;
    my $text = Odoo::Ops::Discuss::Common::html_text( $a{body} );
    ( my $flat = $text ) =~ s{\s*\n\s*}{ }g;
    my $shown = length $flat > 120 ? substr( $flat, 0, 120 ) . '... (' . length($flat) . ' characters)' : $flat;
    my $on = defined $a{id} ? "$a{model} $a{id}" : "$a{model} " . ( $a{name} // "made by this plan" );
    $on .= " ($a{name})" if defined $a{id} && length( $a{name} // '' );
    my %verify = ( model => $a{model}, message_type => 'comment', ( defined $a{id} ? ( res_id => 0 + $a{id} ) : ( res_id => { '$ref' => $a{id_ref} } ) ) );
    return (
        bucket => $a{bucket} // 'note', action => 'call', model => $a{model},
        ( defined $a{id} ? ( id => 0 + $a{id} ) : ( id_ref => $a{id_ref} ) ),
        method => 'message_post', key => $a{key},
        kwargs => { body => $a{body}, message_type => 'comment', subtype_xmlid => 'mail.mt_note', ( $series >= 17 ? ( body_is_html => JSON::PP::true ) : () ) },
        verify => { model => 'mail.message', fields => \%verify },
        ( defined $a{follows} ? ( follows => $a{follows} ) : () ),
        ( $a{support} ? ( support => 1 ) : () ),
        line   => $a{line} // "internal note on $on: \"$shown\"",
        reason => "an internal note on $on (subtype Note: no follower is notified, no mail is sent)",
    );
}

=head2 scope($model)

The calls a note on C<$model> makes at apply: its C<message_post> and the read
of the message back.

=cut

sub scope ($model) { return ( $model => ['message_post'], 'mail.message' => ['read'] ) }

1;
