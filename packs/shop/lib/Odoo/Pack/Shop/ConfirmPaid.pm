package Odoo::Pack::Shop::ConfirmPaid;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Util;
use Odoo::Pack::Shop::Common;
use Odoo::Pack::Shop::Confirm;

=head1 NAME

Odoo::Pack::Shop::ConfirmPaid - shop.confirm_paid: an order the customer has paid for, confirmed (or found confirmed), by the site's payment hand-off

=head1 DESCRIPTION

For the site's hand-off after its payment provider says paid, which acts for no person and may run after Odoo's own post-processing cron has already
confirmed the order. The order is named (C<order>, its name) and proved by its C<access_token> (compared in constant time with the order's own; a missing
order, an order with no token and a wrong token are one answer, C<refused/not-yours>), and must be an order of the website in state C<draft>, C<sent> or
C<sale> (anything else is C<refused/not-a-basket>).

A C<draft> or C<sent> order is confirmed by Odoo's own C<action_confirm>, once, and answered as C<shop.confirm> with C<paid>. A C<sale> order is never
confirmed again: what Odoo reserved is read as it stands. The answer is C<confirmed> or C<oversold> (the lines short, the staff To Do activity assigned in
the order of C<shop.confirm>, C<flagged>), with C<confirmed_now> 1 when this call confirmed the order and 0 when it was confirmed already. C<notify> sends
Odoo's confirmation mail only when this call confirmed the order (an order the cron confirmed has had whatever mail Odoo sends then). A repeat on an order
already flagged makes no second activity: the open one this operation made (its summary on the order) is looked for first, and the answer says
C<already_flagged>. Nothing is ever refunded, voided or cancelled.

It runs as the service credential alone, for no person (C<service_only>, reason C<payment-handoff>); the config's C<service_only_allow> must name it. See
F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.confirm_paid' }
sub summary ($class) { 'Confirm an order the customer has paid for, or read it as Odoo has confirmed it; short lines are flagged, never cancelled (the site\'s payment hand-off)' }
sub acts_for ($class) { 0 }
sub service_only ($class) { 1 }
sub service_reason ($class) { 'payment-handoff' }
sub params ($class) {
    return {
        order        => { type => 'str', required => 1, help => 'the order\'s name (S00042)' },
        access_token => { type => 'str', required => 1, help => 'the order\'s access token (proved in constant time, kept in no plan)' },
        website      => { type => 'int', help => 'the website; default the first' },
        assign_to    => { type => 'str', help => 'the login of an internal user the oversold activity is assigned to, before the order\'s salesperson, the sales team\'s leader and the service login; usage for an unknown, archived or non-internal login' },
        notify       => { type => 'bool', help => 'send Odoo\'s own order confirmation mail when this call confirmed the order; default off' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Shop::Common->scope( 'stock', 'basket', { 'stock.move' => ['search_read'], 'stock.move.line' => ['search_read'], 'res.users' => ['search_read'], 'crm.team' => ['read'], 'mail.activity' => ['search_read'] } );
}
sub write_scope ($class) {
    return { 'sale.order' => [ 'action_confirm', 'action_quotation_send', 'message_post_with_template', 'activity_schedule' ], 'mail.template' => ['send_mail'] };
}
sub buckets ($class) { [ { name => 'confirm', meaning => 'the order is confirmed (or found confirmed); a short line stays confirmed and is flagged for staff' } ] }
sub holds ($class) { [] }

our $SUMMARY = 'Oversold: paid order short of stock';

sub plan ($self) {
    my $C      = 'Odoo::Pack::Shop::Common';
    my $client = $self->service_client;
    $C->need( $self, $client );
    my ( $name, $tok ) = ( $self->param('order'), $self->param('access_token') );
    Odoo::Error->throw( kind => 'usage', message => 'shop.confirm_paid: order must not be empty', fix => 'name the order (S00042)' ) if !defined $name || !length $name;
    Odoo::Error->throw( kind => 'usage', message => 'shop.confirm_paid: access_token must not be empty', fix => 'give the token the order was made with' ) if !defined $tok || !length $tok;
    my $web = $C->site( $client, $self->param('website') );
    my ($o) = @{ $client->model('sale.order')->search_read( [ [ 'name', '=', $name ] ], [qw(name state website_id access_token)], order => 'id', limit => 1 ) };
    # compared even when there is nothing to compare with, so the time does not say whether the order is there
    my $have = $o ? Odoo::Pack::Shop::Common::text( $o->{access_token} ) : '';
    my $same = Odoo::Util::const_eq( $tok, $have ) ? 1 : 0;
    $C->not_yours( 'sale.order', $name ) if !$o || !length $have || !$same;
    my $state = Odoo::Pack::Shop::Common::text( $o->{state} );
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $name is " . ( length $state ? $state : 'in no state' ) . ", not a draft, sent or confirmed order of $web->{name}",
        fix => 'a paid order is confirmed while it is a quotation, or found confirmed' ) if $state !~ /\A(?:draft|sent|sale)\z/ || ( Odoo::Pack::Shop::Common::id_of( $o->{website_id} ) // 0 ) != $web->{id};
    my $assign = $self->param('assign_to');
    my $assignee;
    if ( defined $assign && length $assign ) {
        my ($u) = @{ $client->model('res.users')->search_read( [ [ 'login', '=', $assign ], [ 'active', '=', JSON::PP::true ] ], ['share'], limit => 1 ) };
        Odoo::Error->throw( kind => 'usage', message => 'shop.confirm_paid: assign_to is not the login of an internal user', fix => 'give the login of an active internal (not portal or public) user' )
            if !$u || Odoo::Pack::Shop::Common::flag( $u->{share} );
        $assignee = $u->{id};
    }
    my $plan = $self->new_plan( $C->plan_args($self) );
    $plan->add( bucket => 'confirm', action => 'custom', kind => 'confirm-paid', handler => $self->op_name, model => 'sale.order', id => $o->{id}, key => "order:$o->{id}",
        vals => { order => $o->{id}, ( $self->param('notify') ? ( notify => 1 ) : () ), ( $assignee ? ( assign_to => $assignee ) : () ) },
        calls => [ [ 'sale.order', 'read' ], [ 'sale.order.line', 'search_read' ], [ 'product.product', 'read' ], [ 'sale.order', 'action_confirm' ], [ 'stock.move', 'search_read' ], [ 'stock.move.line', 'search_read' ],
            [ 'sale.order', 'activity_schedule' ], [ 'crm.team', 'read' ], [ 'mail.activity', 'search_read' ],
            ( $self->param('notify') ? ( [ 'sale.order', 'action_quotation_send' ], [ 'sale.order', 'message_post_with_template' ], [ 'mail.template', 'send_mail' ] ) : () ) ],
        line => 'the customer has paid for ' . ( Odoo::Pack::Shop::Common::text( $o->{name} ) || "order $o->{id}" ) . ' (now ' . $state . '): ' . ( $state eq 'sale' ? 'it is confirmed already, so what Odoo reserved is read as it stands' : 'confirm it with Odoo\'s own action' )
            . '; if any line is not fully reserved it stays confirmed, is flagged for staff with one activity and the answer is oversold' );
    return $plan;
}

sub apply_custom ($class, $client, $c) {
    my $id = $c->{id};
    my ($o) = @{ $client->model('sale.order')->read( [$id], [qw(state warehouse_id name partner_id user_id team_id)] ) };
    Odoo::Error->throw( kind => 'refused', code => 'not-a-basket', message => "sale.order $id is " . ( $o ? $o->{state} : 'gone' ) . ', not a draft, sent or confirmed order', fix => 'a paid order is confirmed while it is a quotation, or found confirmed' )
        if !$o || $o->{state} !~ /\A(?:draft|sent|sale)\z/;
    my $was = $o->{state};
    my $wh  = Odoo::Pack::Shop::Common::id_of( $o->{warehouse_id} );
    my ( $lines, $p, $free_before ) = Odoo::Pack::Shop::Confirm->preread( $client, $id, $wh );
    # an order Odoo has confirmed already (its cron) is never confirmed again
    $client->model('sale.order')->call( 'action_confirm', [ [$id] ] ) if $was ne 'sale';
    my ( $out, $short ) = Odoo::Pack::Shop::Confirm->reserved( $client, $lines, $p, $free_before );
    my ($after) = @{ $client->model('sale.order')->read( [$id], [qw(state)] ) };
    my $notified;
    $notified = Odoo::Pack::Shop::Common->send_confirmation( $client, $id ) ? 1 : 0 if $c->{vals}{notify} && $was ne 'sale' && $after->{state} =~ /\A(?:sale|done)\z/;
    my ( $flagged, $flag_note, $already );
    if ($short) {
        my $open = $client->model('mail.activity')->search_read( [ [ 'res_model', '=', 'sale.order' ], [ 'res_id', '=', $id ], [ 'summary', '=', $SUMMARY ] ], ['id'], limit => 1 );
        if (@$open) { ( $flagged, $already ) = ( 1, 1 ) }
        else { ( $flagged, $flag_note ) = Odoo::Pack::Shop::Confirm->flag_oversold( $client, $o, $out, $c->{vals}{assign_to} ) }
    }
    return {
        id => $id, after => { state => $after->{state} },
        returned => { outcome => $short ? 'oversold' : 'confirmed', order => $id, name => Odoo::Pack::Shop::Common::text( $o->{name} ), state => $after->{state}, was => $was,
            confirmed_now => $was ne 'sale' ? 1 : 0, cancelled => 0, fully_reserved => $short ? 0 : 1, lines => $out,
            ( $short ? ( flagged => $flagged, ( $already ? ( already_flagged => 1 ) : () ), ( defined $flag_note ? ( flag_note => $flag_note ) : () ) ) : () ), ( defined $notified ? ( notified => $notified ) : () ) },
    };
}

1;
