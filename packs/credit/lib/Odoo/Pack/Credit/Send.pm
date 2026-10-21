package Odoo::Pack::Credit::Send;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use MIME::Base64 ();

use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Credit::Common qw(text id_of date add_days ids boolean open_items scope need company template note_subtype html module_installed rows);

=head1 NAME

Odoo::Pack::Credit::Send - what credit.remind and credit.statement share: the rows, the mail and the line in the chatter

=head1 DESCRIPTION

Each row is one customer. The mail is C<core.mail>'s own change on the customer (a C<mail.template> made for
C<res.partner>), planned through L<Odoo::Ops::Pack> C<mail>, so its holds, its rendered preview, its apply and its
read-back are core's. When the mail is planned, a support change follows it: an internal note in the customer's chatter
(subject C<Credit reminder sent: TEMPLATE [ID]> or C<Credit statement sent: ...>) that C<credit.followup> reads as the
last contact. The note is logged after the mail is sent, and a run that stopped before the mail leaves none.

=cut

# what both operations declare to read and write
sub scope_read () {
    return scope(
        need( 'core.mail', model => 'res.partner', report_model => 'account.move' )->{read},
        { 'account.move.line' => ['search_read'], 'ir.module.module' => ['search_read'], 'res.users' => [ 'read', 'search_read' ], 'res.company' => [ 'read', 'search_read' ],
            'res.currency' => ['search_read'], 'ir.actions.report' => ['search_read'], 'ir.model.data' => ['search_read'], 'ir.attachment' => [ 'search_read', 'read' ] },
    );
}
sub scope_write () { return scope( need( 'core.mail', model => 'res.partner' )->{write}, { 'mail.message' => ['create'] } ) }

# the rows asked for: rows or items when given, else one row per customer named, each with the top-level values as defaults
sub rows_of ( $op, @keys ) {
    my $who = $op->op_name;
    my @rows = rows( $who, $op->param('rows'), $op->param('items') );
    if (@rows) {
        Odoo::Error->throw( kind => 'usage', message => "$who: give rows or items, or partner or partners, not both" )
            if defined $op->param('partner') || @{ $op->param('partners') // [] };
    }
    else {
        my @p = ( ( defined $op->param('partner') ? ( $op->param('partner') ) : () ), ids( $who, 'partners', $op->param('partners') ) );
        Odoo::Error->throw( kind => 'usage', message => "$who: give partner, partners, rows or items", fix => 'oom-ops describe ' . $who . ' lists the parameters' ) if !@p;
        @rows = map { +{ partner => $_ } } @p;
    }
    my %default = map { $_ => $op->param($_) } grep { defined $op->param($_) } @keys;
    return map { +{ %default, %$_ } } @rows;
}

# add the mail of one customer (and its line in the chatter) to the plan; answers the rows it accounted for
sub mail_row ( $op, $plan, $row, %o ) {
    my $who = $op->op_name;
    my $pid = $row->{partner};
    my $key = 'partner:' . ( $pid // '' );
    if ( !defined $pid || $pid !~ /\A[1-9]\d*\z/ ) { $plan->add( bucket => 'invalid', action => 'hold', key => $key, reason => "$who: the row names no customer (partner is a res.partner id)" ); return 1 }
    if ( !defined $row->{template} || $row->{template} eq '' ) { $plan->add( bucket => 'invalid', action => 'hold', key => $key, reason => "$who: the row names no template" ); return 1 }
    my @also = ids( $who, 'also', $row->{also} );
    my $t = template( $op, $row->{template} );
    my $before = @{ $plan->changes };
    my $n = Odoo::Ops::Pack->mail( $op, $plan, model => 'res.partner', record => $pid, template => $row->{template}, partners => \@also,
        ( @{ $o{reports} // [] } ? ( reports => $o{reports}, report_source => $o{report_source} ) : () ),
        ( @{ $o{documents} // [] } ? ( documents => $o{documents} ) : () ) );
    my ($made) = grep { $_->{action} eq 'custom' && $_->{bucket} eq 'mail' } @{ $plan->changes }[ $before .. $#{ $plan->changes } ];
    return $n if !$made || !$t;
    my $what = $o{kind} eq 'statement' ? 'statement' : 'reminder';
    $plan->add( bucket => 'log', action => 'create', model => 'mail.message', support => 1, key => "res.partner:$pid:log:$t->{id}",
        vals => { model => 'res.partner', res_id => 0 + $pid, message_type => 'comment', subtype_id => $op->{note_subtype} //= note_subtype($op), is_internal => JSON::PP::true,
            subject => "Credit $what sent: $t->{name} [$t->{id}]", body => html( $o{log} // "A $what was sent with the template $t->{name}." ) },
        readback => [qw(model res_id subject)], reason => "log the $what in the chatter of res.partner $pid" );
    return $n;
}

1;
