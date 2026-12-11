package Odoo::Pack::Shop::Abandoned;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use JSON::PP ();
use Odoo::Error;
use Odoo::Pack::Shop::Common;

=head1 NAME

Odoo::Pack::Shop::Abandoned - shop.abandoned: cancel the website's quotations nobody has touched or paid for in a while

=head1 DESCRIPTION

The quotations of the website (C<sale.order> with its C<website_id>, state C<draft> or C<sent>) whose C<write_date> is older than C<days>
and that carry no payment, oldest first, at most C<limit>. "No payment" is Odoo's own: no C<payment.transaction> of the order in state
C<pending>, C<authorized> or C<done>, and none that C<pay.settle> leaves behind (a C<draft> transaction that already holds the provider's
reference, which a lost answer leaves for the retry to finish). The plan has one line for each order (the order, its name, the partner's
display name, the total and the last change), in the bucket C<cancel>. The apply is Odoo's own C<action_cancel> for each, with the context
that stops Odoo asking for confirmation, never an C<unlink>. An order that changed between the plan and the apply (its C<write_date>
moved, its state left C<draft> or C<sent>, or it gained a payment) is skipped with a note and is not cancelled. The revert is Odoo's
C<action_draft> on the orders the apply cancelled.

It runs as the service credential alone, for no person (it declares C<service_only>, as C<pay.settle> does): C<act_as> through C<oomd>,
C<act_as_conf> in process, with C<person: none> and the reason C<abandoned-basket> in every audit line. The config's C<service_only_allow> must name
it, else it is C<refused/not-permitted> (at run, apply, revert and resume). The request's own credential, a portal login's included, is accepted
and not used. The site's scheduler calls it, and the pack never runs a job of its own. See F<packs/shop/README>.

=cut

sub op_name ($class) { 'shop.abandoned' }
sub acts_for ($class) { 0 }
sub service_only ($class) { 1 }
sub service_reason ($class) { 'abandoned-basket' }
sub summary ($class) { 'Cancel the website\'s quotations untouched for days and carrying no payment (the site\'s scheduler runs it)' }
sub params ($class) {
    return {
        website => { type => 'int', help => 'the website; default the first' },
        days    => { type => 'int', default => 30, help => 'a quotation not written for more than this many days (at least 1; default 30)' },
        limit   => { type => 'int', default => 200, help => 'at most this many orders, oldest first (1 to 1000; default 200)' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Shop::Common->scope( { 'sale.order' => [ 'read', 'search_read' ], 'payment.transaction' => ['search_read'] } );
}
sub write_scope ($class) { return { 'sale.order' => [ 'action_cancel', 'action_draft' ] } }
sub buckets ($class) { [ { name => 'cancel', meaning => 'an untouched, unpaid quotation is cancelled by Odoo\'s own action (never deleted)' } ] }
sub holds ($class) { [] }

# a quotation's payment, as Odoo and pay.settle leave it: a transaction pending, authorized or done, or a draft one that already holds the provider's reference
my @LIVE_STATES = qw(pending authorized done);

sub paid_orders ($class, $client, $ids) {
    return {} if !@$ids;
    my $tx = $client->model('payment.transaction')->search_read( [ [ 'sale_order_ids', 'in', $ids ] ], [qw(state provider_reference sale_order_ids)], order => 'id' );
    my %paid;
    for my $t (@$tx) {
        my $s = Odoo::Pack::Shop::Common::text( $t->{state} );
        next if !( grep { $s eq $_ } @LIVE_STATES ) && !( $s eq 'draft' && length Odoo::Pack::Shop::Common::text( $t->{provider_reference} ) );
        $paid{$_} = 1 for @{ $t->{sale_order_ids} // [] };
    }
    return \%paid;
}

sub _stamp ($t) {
    my @g = gmtime $t;
    return sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ];
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Shop::Common';
    my $client = $self->service_client;
    $C->need( $self, $client );
    my ( $days, $limit ) = ( $self->param('days'), $self->param('limit') );
    Odoo::Error->throw( kind => 'usage', message => "shop.abandoned: days must be at least 1, got $days", fix => 'give a whole number of days, 1 or more' ) if $days < 1;
    Odoo::Error->throw( kind => 'usage', message => "shop.abandoned: limit must be 1 to 1000, got $limit", fix => 'give a whole number from 1 to 1000' ) if $limit < 1 || $limit > 1000;
    my $web    = $C->site( $client, $self->param('website') );
    my $cutoff = _stamp( $self->ctx->now - $days * 86400 );
    my $plan   = $self->new_plan;
    my ( @take, $offset );
    $offset = 0;
    # the payment test is Odoo's, asked for the page; an order that carries one is passed over, so the page is read again until the limit is met
    while ( @take < $limit ) {
        my $rows = $client->model('sale.order')->search_read(
            [ [ 'website_id', '=', $web->{id} ], [ 'state', 'in', [ 'draft', 'sent' ] ], [ 'write_date', '<', $cutoff ] ],
            [qw(name state partner_id amount_total write_date currency_id)], order => 'write_date, id', limit => $limit, offset => $offset );
        last if !@$rows;
        my $paid = $self->paid_orders( $client, [ map { $_->{id} } @$rows ] );
        push @take, grep { !$paid->{ $_->{id} } } @$rows;
        last if @$rows < $limit;
        $offset += @$rows;
    }
    splice @take, $limit if @take > $limit;
    for my $o (@take) {
        my $partner = Odoo::Pack::Shop::Common::name_of( $o->{partner_id} ) // '';
        my $cur = Odoo::Pack::Shop::Common::name_of( $o->{currency_id} ) // '';
        $plan->add( bucket => 'cancel', action => 'custom', kind => 'cancel-abandoned', handler => $self->op_name, model => 'sale.order', id => $o->{id}, key => "order:$o->{id}",
            vals => { order => $o->{id}, name => Odoo::Pack::Shop::Common::text( $o->{name} ), partner => $partner, amount_total => Odoo::Pack::Shop::Common::num( $o->{amount_total} ),
                write_date => Odoo::Pack::Shop::Common::text( $o->{write_date} ) },
            calls => [ [ 'sale.order', 'read' ], [ 'payment.transaction', 'search_read' ], [ 'sale.order', 'action_cancel' ] ],
            line => 'cancel the quotation ' . ( Odoo::Pack::Shop::Common::text( $o->{name} ) || "order $o->{id}" ) . " (order $o->{id}, $partner, "
                . sprintf( '%.2f', Odoo::Pack::Shop::Common::num( $o->{amount_total} ) ) . ( length $cur ? " $cur" : '' ) . ", last changed $o->{write_date}); a quotation is cancelled, never deleted" );
    }
    $plan->note( "no quotation of $web->{name} untouched for more than $days days and carrying no payment" ) if !@take;
    return $plan;
}

sub _skip ($o, $why) {
    return { id => $o->{id}, after => { state => Odoo::Pack::Shop::Common::text( $o->{state} ) }, returned => { order => $o->{id}, name => Odoo::Pack::Shop::Common::text( $o->{name} ), cancelled => 0, skipped => $why } };
}

sub apply_custom ($class, $client, $c) {
    my $kind = $c->{kind} // '';
    my $id = $c->{id};
    if ( $kind eq 'draft-abandoned' ) {
        $client->model('sale.order')->call( 'action_draft', [ [$id] ] );
        my ($o) = @{ $client->model('sale.order')->read( [$id], [qw(state name)] ) };
        Odoo::Error->throw( kind => 'fault', message => "sale.order $id is " . ( $o ? $o->{state} : 'gone' ) . ' after Odoo\'s action_draft, not a draft', fix => 'set the order to draft in Odoo' )
            if !$o || $o->{state} ne 'draft';
        return { id => $id, after => { state => $o->{state} }, returned => { order => $id, name => Odoo::Pack::Shop::Common::text( $o->{name} ), state => $o->{state} } };
    }
    Odoo::Error->throw( kind => 'usage', message => "shop.abandoned: cannot apply a change of kind '$kind'" ) if $kind ne 'cancel-abandoned';
    my ($o) = @{ $client->model('sale.order')->read( [$id], [qw(state name write_date)] ) };
    return _skip( { id => $id }, 'the order is not there' ) if !$o;
    return _skip( $o, "its state is now $o->{state}" ) if $o->{state} !~ /\A(?:draft|sent)\z/;
    return _skip( $o, "it was written since the plan (its last change is now $o->{write_date})" ) if Odoo::Pack::Shop::Common::text( $o->{write_date} ) ne Odoo::Pack::Shop::Common::text( $c->{vals}{write_date} );
    return _skip( $o, 'it carries a payment now' ) if $class->paid_orders( $client, [$id] )->{$id};
    $client->model('sale.order')->call( 'action_cancel', [ [$id] ], context => { disable_cancel_warning => JSON::PP::true } );
    my ($after) = @{ $client->model('sale.order')->read( [$id], [qw(state)] ) };
    Odoo::Error->throw( kind => 'fault', message => "sale.order $id is " . ( $after ? $after->{state} : 'gone' ) . ' after Odoo\'s cancel, not cancelled', fix => 'cancel the order in Odoo' )
        if !$after || $after->{state} ne 'cancel';
    return { id => $id, after => { state => $after->{state} },
        returned => { order => $id, name => Odoo::Pack::Shop::Common::text( $o->{name} ), cancelled => 1, state => $after->{state}, was => $o->{state} } };
}

# the revert: Odoo's own action_draft on an order this run cancelled; an order the apply skipped has nothing to undo
sub undo_custom ($class, $entry) {
    return ( undef, "cannot undo kind '" . ( $entry->{kind} // '' ) . "'" ) if ( $entry->{kind} // '' ) ne 'cancel-abandoned' || !$entry->{id};
    my $r = ref $entry->{returned} eq 'HASH' ? $entry->{returned} : {};
    return { action => 'skip', bucket => 'skipped', key => "undo:sale.order $entry->{id}", model => 'sale.order', id => $entry->{id},
        reason => "sale.order $entry->{id} was skipped by the apply (" . ( $r->{skipped} // 'not cancelled' ) . '): there is nothing to undo' } if !$r->{cancelled};
    return {
        action => 'custom', handler => $entry->{handler}, kind => 'draft-abandoned', bucket => 'undo-cancel',
        model => 'sale.order', id => $entry->{id}, key => "undo:sale.order $entry->{id}",
        vals => { order => $entry->{id} },
        calls => [ [ 'sale.order', 'action_draft' ], [ 'sale.order', 'read' ] ],
        line => "set the quotation sale.order $entry->{id} to draft again with Odoo's action_draft (cancel -> draft)" . ( ( $r->{was} // '' ) eq 'sent' ? '; it was sent, Odoo gives back a draft' : '' ),
        reason => "sale.order $entry->{id} is a draft again; it was cancelled by shop.abandoned",
    };
}

1;
