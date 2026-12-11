package Odoo::Pack::Shop::Confirm;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Confirm - shop.confirm: confirm the basket if every line is reserved, else cancel it and say it is short

=head1 DESCRIPTION

For the customer's own draft quotation: the free stock of every line is read for the shop's warehouse, the order is confirmed by
Odoo's own action, and what the confirm reserved is read (per line: the demand, the reserved quantity and the move lines). When
every line that Odoo keeps stock of is fully reserved the answer is C<confirmed>. When any is not, the order is cancelled by Odoo's
own action (which releases the reservation) and the answer is C<short> with the lines. The site voids or captures the card itself;
this pack holds no payment. A line of a product Odoo keeps no stock of is never short. The answer is in the result's custom entry
(C<returned>). With C<paid> on (the customer has paid) a short order is not cancelled: it stays confirmed, the answer is C<oversold> with
the same lines, C<cancelled> is false, and one To Do activity is made on the order for staff (to the salesperson, else the sales team's
leader, else Odoo's default assignee, the service login); nothing is refunded, voided or cancelled. The confirm is not undone by a revert. The credit warning Odoo computes on the draft is a note of the plan, never a
block. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.confirm' }
sub summary ($class) { 'Confirm the customer\'s basket; if any line is short, cancel it and answer short' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        order   => { type => 'int', required => 1, help => 'the basket to confirm (the customer\'s own draft quotation)' },
        website => { type => 'int', help => 'the website; default the first' },
        paid    => { type => 'bool', help => 'the customer has paid (the site calls this after its payment provider says paid): a short order is not cancelled but stays confirmed, the answer is oversold and one To Do activity is made on the order for staff; default off, when a short order is cancelled' },
        assign_to => { type => 'str', help => 'with paid: the login of an internal user the oversold activity is assigned to, before the order\'s salesperson, the sales team\'s leader and the service login; an unknown, archived or non-internal login is usage' },
        notify  => { type => 'bool', help => 'when the order is confirmed (or oversold), send Odoo\'s own order confirmation mail to the order\'s partner (a guest or a customer), the way Odoo\'s shop sends it; default off. A short order that is cancelled sends nothing' },
        invite  => { type => 'bool', help => 'when the order is confirmed and its partner\'s email has no account, send Odoo\'s own invitation for that partner (a guest can then see the order under an account); default off' },
        access_token =>{ type => 'str', help => 'a guest\'s basket: the order\'s access token (shop.guest_basket gave it), for a request as the visitor login, in place of the customer\'s own; with order' },
    };
}
sub read_scope ($class) { Odoo::Pack::Shop::Common->scope( 'stock', 'basket', 'visitor', { 'stock.move' => ['search_read'], 'stock.move.line' => ['search_read'], 'res.partner' => ['read'], 'res.users' => [ 'search', 'search_read' ], 'portal.wizard.user' => ['search_read'], 'crm.team' => ['read'] } ) }
sub write_scope ($class) {
    return { 'portal.wizard' => ['create'], 'portal.wizard.user' => [ 'write', 'action_grant_access' ],
        'sale.order' => [ 'action_confirm', 'action_cancel', 'action_quotation_send', 'message_post_with_template', 'activity_schedule' ],
        'mail.template' => ['send_mail'] };
}
sub buckets ($class) { [ { name => 'confirm', meaning => 'the order is confirmed; if a line is short it is cancelled and the answer says short, or with paid it stays confirmed, is flagged and the answer says oversold' } ] }
sub holds ($class) { [ { name => 'empty', meaning => 'the basket has no lines to confirm' } ] }

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    $C->need($self);
    my $o = $C->target( $self, $self->param('order'), $self->param('access_token') );
    my @lines = grep { !$_->{is_delivery} } @{ $C->lines( $self, $o->{id} ) };
    my $plan = $self->new_plan( $C->plan_args($self) );
    my $assign = $self->param('assign_to');
    my $assignee;
    if ( defined $assign && length $assign ) {
        # an internal user: active, and not a portal or public login (share); checked at the plan so a wrong login is a usage error before anything is confirmed
        my ($u) = @{ $self->service_client->model('res.users')->search_read( [ [ 'login', '=', $assign ], [ 'active', '=', JSON::PP::true ] ], [ 'share' ], limit => 1 ) };
        Odoo::Error->throw( kind => 'usage', message => 'shop.confirm: assign_to is not the login of an internal user', fix => 'give the login of an active internal (not portal or public) user' ) if !$u || Odoo::Pack::Shop::Common::flag( $u->{share} );
        $assignee = $u->{id};
    }
    if ( !@lines ) {
        $plan->add( bucket => 'empty', action => 'hold', key => "order:$o->{id}", reason => 'the basket has no lines to confirm' );
        return $plan;
    }
    my $st = $C->stock( $self, [ map { $_->{variant} } @lines ], bands => 0 );
    my %want;
    $want{ $_->{variant} } += $_->{quantity} for @lines;
    for my $v ( sort { $a <=> $b } keys %want ) {
        my $s = $st->{$v} or next;
        $plan->note( "short now: $s->{name} wants $want{$v}, " . Odoo::Pack::Shop::Common::_n( $s->{free} ) . ' free' ) if $s->{tracked} && $want{$v} > $s->{free} + 1e-9;
    }
    my $warn = Odoo::Pack::Shop::Common::text( $o->{partner_credit_warning} );
    $plan->note("credit warning (Odoo's, not a block): $warn") if length $warn;
    $plan->add( bucket => 'confirm', action => 'custom', kind => 'confirm', handler => 'shop.confirm', model => 'sale.order', id => $o->{id}, key => "order:$o->{id}",
        vals => { order => $o->{id}, ( $self->param('invite') ? ( invite => 1 ) : () ), ( $self->param('notify') ? ( notify => 1 ) : () ), ( $self->param('paid') ? ( paid => 1 ) : () ), ( $assignee && $self->param('paid') ? ( assign_to => $assignee ) : () ) }, before => { state => 'draft' },
        calls => [ [ 'sale.order', 'read' ], [ 'sale.order.line', 'search_read' ], [ 'product.product', 'read' ], [ 'sale.order', 'action_confirm' ], [ 'sale.order', 'action_cancel' ],
            [ 'stock.move', 'search_read' ], [ 'stock.move.line', 'search_read' ],
            ( $self->param('paid') ? ( [ 'sale.order', 'activity_schedule' ], [ 'crm.team', 'read' ] ) : () ),
            ( $self->param('notify') ? ( [ 'sale.order', 'action_quotation_send' ], [ 'sale.order', 'message_post_with_template' ], [ 'mail.template', 'send_mail' ] ) : () ),
            ( $self->param('invite') ? ( [ 'res.partner', 'read' ], [ 'res.users', 'search_read' ], [ 'res.users', 'search' ], [ 'portal.wizard', 'create' ], [ 'portal.wizard.user', 'search_read' ],
                [ 'portal.wizard.user', 'write' ], [ 'portal.wizard.user', 'action_grant_access' ] ) : () ) ],
        line => 'confirm the basket (' . ( Odoo::Pack::Shop::Common::text( $o->{name} ) || "order $o->{id}" ) . ', ' . scalar(@lines) . ' lines); if any line is not fully reserved, ' . ( $self->param('paid') ? 'keep it confirmed, flag it for staff with one activity and answer oversold (the customer has paid)' : 'cancel it and answer short' ) );
    return $plan;
}

my $EPS = 1e-9;

# the order's lines of products and what each could be given now: ( lines, products by id, free quantity before ), read before Odoo confirms
sub preread ($class, $client, $id, $wh) {
    my $S = Odoo::Pack::Shop::Common->series($client);
    # 16 reads the line's own product_qty (its quantity in the product's unit); 18 has no such field on the line (MAPPER-SPEC section 9),
    # so the demand is the quantity of the moves Odoo made for the line, which is in the product's unit, and the line's own quantity when it has none
    my $lines = $client->model('sale.order.line')->search_read( [ [ 'order_id', '=', $id ] ], [ qw(product_id is_delivery display_type name product_uom_qty), ( $S->{line_demand} ? $S->{line_demand} : () ) ], order => 'sequence, id' );
    $lines = [ grep { !Odoo::Pack::Shop::Common::text( $_->{display_type} ) && !Odoo::Pack::Shop::Common::flag( $_->{is_delivery} ) } @$lines ];
    my @pids = do { my %s; grep { !$s{$_}++ } map { Odoo::Pack::Shop::Common::id_of( $_->{product_id} ) } @$lines };
    my %p = map { $_->{id} => $_ } @{ $client->model('product.product')->read( \@pids, [ 'free_qty', @{ $S->{stored} } ], context => { $S->{warehouse} => $wh } ) };
    my %free_before = map { $_ => Odoo::Pack::Shop::Common::num( $p{$_}{free_qty} ) } keys %p;
    return ( $lines, \%p, \%free_before );
}

# what Odoo reserved for each line, from the order's own moves: ( lines detail, 1 when any line is short )
sub reserved ($class, $client, $lines, $p, $free_before) {
    my $S = Odoo::Pack::Shop::Common->series($client);
    my @lid = map { $_->{id} } @$lines;
    my $moves = @lid ? $client->model('stock.move')->search_read( [ [ 'sale_line_id', 'in', \@lid ], [ 'state', '!=', 'cancel' ] ], [qw(sale_line_id product_qty state)] ) : [];
    my $mls = @$moves ? $client->model('stock.move.line')->search_read( [ [ 'move_id', 'in', [ map { $_->{id} } @$moves ] ] ], [ 'move_id', $S->{move_qty}, qw(location_id lot_id) ] ) : [];
    my %moves_of;
    push @{ $moves_of{ Odoo::Pack::Shop::Common::id_of( $_->{sale_line_id} ) } }, $_ for @$moves;
    my %mls_of;
    push @{ $mls_of{ Odoo::Pack::Shop::Common::id_of( $_->{move_id} ) } }, $_ for @$mls;
    my ( @out, $short );
    for my $l (@$lines) {
        my $pid = Odoo::Pack::Shop::Common::id_of( $l->{product_id} );
        my $tracked = Odoo::Pack::Shop::Common::tracked( $S, $p->{$pid} );
        my @mv = @{ $moves_of{ $l->{id} } // [] };
        my @ml = map { @{ $mls_of{ $_->{id} } // [] } } @mv;
        my $reserved = 0;
        $reserved += Odoo::Pack::Shop::Common::num( $_->{ $S->{move_qty} } ) for @ml;
        my $demand = $S->{line_demand} ? Odoo::Pack::Shop::Common::num( $l->{ $S->{line_demand} } )
            : @mv ? do { my $d = 0; $d += Odoo::Pack::Shop::Common::num( $_->{product_qty} ) for @mv; $d } : Odoo::Pack::Shop::Common::num( $l->{product_uom_qty} );
        my $lack = $tracked && $reserved + $EPS < $demand ? $demand - $reserved : 0;
        $short = 1 if $lack;
        my %states = map { $_->{state} => 1 } @mv;
        push @out, {
            line => $l->{id}, variant => $pid, name => Odoo::Pack::Shop::Common::text( $l->{name} ), tracked => $tracked, demand => $demand,
            free_before => $free_before->{$pid}, reserved => $reserved, short => $lack ? $lack : 0, state => ( keys %states == 1 ? ( keys %states )[0] : ( %states ? 'mixed' : '' ) ),
            lines => [ map { { location => Odoo::Pack::Shop::Common::id_of( $_->{location_id} ), lot => Odoo::Pack::Shop::Common::id_of( $_->{lot_id} ), quantity => Odoo::Pack::Shop::Common::num( $_->{ $S->{move_qty} } ) } } @ml ],
        };
    }
    return ( \@out, $short ? 1 : 0 );
}

sub apply_custom ($class, $client, $c) {
    my $id = $c->{id};
    my ($o) = @{ $client->model('sale.order')->read( [$id], [qw(state warehouse_id name partner_id user_id team_id)] ) };
    my $wh = Odoo::Pack::Shop::Common::id_of( $o->{warehouse_id} );
    my $S = Odoo::Pack::Shop::Common->series($client);
    my ( $lines, $p, $free_before ) = $class->preread( $client, $id, $wh );
    $client->model('sale.order')->call( 'action_confirm', [ [$id] ] );
    # what the confirm reserved, per line, from the order's own moves
    my ( $out, $short ) = $class->reserved( $client, $lines, $p, $free_before );
    my @out = @$out;
    # for an order that is not a draft Odoo's cancel opens its confirmation wizard unless the context says not to: the order stays
    # confirmed. So the state is read back, and an order that is short and not cancelled is a failure the caller must see.
    # a paid order is never cancelled: the customer has paid, the order stays confirmed and staff are told (the outcome is oversold)
    my $oversold = $short && $c->{vals}{paid} ? 1 : 0;
    $client->model('sale.order')->call( 'action_cancel', [ [$id] ], context => { disable_cancel_warning => JSON::PP::true } ) if $short && !$oversold;
    my ($after) = @{ $client->model('sale.order')->read( [$id], [qw(state)] ) };
    # Odoo's own invitation for a guest whose address has no account, when the caller asked for it and the order stands confirmed
    my $invited;
    if ( $c->{vals}{invite} && ( !$short || $oversold ) ) {
        $invited = 0;
        my $pid = Odoo::Pack::Shop::Common::id_of( $o->{partner_id} );
        my ($pa) = $pid ? @{ $client->model('res.partner')->read( [$pid], ['email'] ) } : ();
        my $mail = $pa ? Odoo::Pack::Shop::Common::text( $pa->{email} ) : '';
        if ( length $mail && !Odoo::Pack::Shop::Common->account_of( $client, $mail ) ) {
            Odoo::Pack::Shop::Common->grant_portal( $client, $pid, $mail );
            $invited = 1;
        }
    }
    # Odoo's own order confirmation mail, once the order stands confirmed; a mail that fails does not undo the confirm, the answer says `notified` 0
    my $notified;
    $notified = Odoo::Pack::Shop::Common->send_confirmation( $client, $id ) ? 1 : 0 if $c->{vals}{notify} && ( !$short || $oversold ) && $after->{state} =~ /\A(?:sale|done)\z/;
    Odoo::Error->throw( kind => 'fault', message => "shop.confirm: order $o->{name} is short and Odoo did not cancel it (it is $after->{state})",
        fix => 'cancel the order in Odoo before any card is captured: its reservation is still held' ) if $short && !$oversold && $after->{state} ne 'cancel';
    # the flag for staff: one To Do activity on the order, made by Odoo's own activity_schedule; a refusal leaves the order confirmed and says why
    my ( $flagged, $flag_note );
    ( $flagged, $flag_note ) = $class->flag_oversold( $client, $o, \@out, $c->{vals}{assign_to} ) if $oversold;
    return {
        id => $id, after => { state => $after->{state} },
        returned => { outcome => $oversold ? 'oversold' : $short ? 'short' : 'confirmed', order => $id, name => Odoo::Pack::Shop::Common::text( $o->{name} ), state => $after->{state},
            cancelled => $short && !$oversold ? 1 : 0, fully_reserved => $short ? 0 : 1, lines => \@out, ( $oversold ? ( flagged => $flagged, ( defined $flag_note ? ( flag_note => $flag_note ) : () ) ) : () ), ( defined $invited ? ( invited => $invited ) : () ), ( defined $notified ? ( notified => $notified ) : () ) },
    };
}

# a line's own words (Odoo's first line of its description), else the product's id
sub _title ($l) { my ($first) = split /\n/, Odoo::Pack::Shop::Common::text( $l->{name} ); return length( $first // '' ) ? $first : "product $l->{variant}" }
sub _html ($s) { $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; return $s }

# Staff are told of an order that was paid and is short: one To Do activity on the order, assigned to the salesperson, else the sales team's leader,
# else left to Odoo's own default (an activity must have an assignee, so Odoo gives it to the login that makes it). Odoo's own activity_schedule makes it
# (the public method of every record that has activities; it finds the To Do type by its xml id). Answers ( 1 ) or ( 0, why ): a refusal is not an error,
# the order stands confirmed and paid.
sub flag_oversold ($class, $client, $o, $lines, $assignee = undef) {
    my $name = Odoo::Pack::Shop::Common::text( $o->{name} );
    my @short = grep { $_->{short} } @$lines;
    my $note = "<p>Paid order $name is short of stock:</p><ul>" . join( '', map { '<li>' . _html( _title($_) ) . ': short by ' . Odoo::Pack::Shop::Common::_n( $_->{short} )
        . ' (wanted ' . Odoo::Pack::Shop::Common::_n( $_->{demand} ) . ', reserved ' . Odoo::Pack::Shop::Common::_n( $_->{reserved} ) . ')</li>' } @short ) . '</ul>';
    my $ok = eval {
        my $who = $assignee || Odoo::Pack::Shop::Common::id_of( $o->{user_id} );
        if ( !$who ) {
            my $team = Odoo::Pack::Shop::Common::id_of( $o->{team_id} );
            my ($t) = $team ? @{ $client->model('crm.team')->read( [$team], ['user_id'] ) } : ();
            $who = $t ? Odoo::Pack::Shop::Common::id_of( $t->{user_id} ) : undef;
        }
        $client->model('sale.order')->call( 'activity_schedule', [ [ $o->{id} ] ], act_type_xmlid => 'mail.mail_activity_data_todo',
            summary => 'Oversold: paid order short of stock', note => $note, ( $who ? ( user_id => $who ) : () ) );
        1;
    };
    return ( 1 ) if $ok;
    my $why = "$@";
    $why = $@->message if ref $@ && $@->can('message');
    $why =~ s/\s+/ /g;
    return ( 0, length $why > 300 ? substr( $why, 0, 300 ) : $why );
}

1;
