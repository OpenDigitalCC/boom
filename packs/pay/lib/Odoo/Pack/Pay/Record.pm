package Odoo::Pack::Pay::Record;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Pay::Common;
use Odoo::Util;

=head1 NAME

Odoo::Pack::Pay::Record - pay.record: record a card payment the provider took outside Odoo, as Odoo's own payment transaction

=head1 DESCRIPTION

After the provider (Stripe's hosted Checkout) took the money, the caller records it. Odoo does the posting: this operation only
creates the C<payment.transaction> in state C<draft> (the provider, the amount, the currency, the order's partner, the order in
C<sale_order_ids>, the PaymentIntent id as C<provider_reference>, and Odoo's own reference for a sale order) and writes its C<state>
C<done>, both public ORM calls through the service login. Odoo's post-processing cron (C<payment.cron_post_process_payment_tx>)
then makes and posts the payment on the provider's journal, confirms the order and sets C<is_post_processed>. OOM never runs the
cron and never calls a private method; until the cron has run the report says C<post_processed> 0, and the same call again (the
same PaymentIntent) answers C<recorded> with the current value, so a caller can poll by retrying.

The postings (C<journal_id> and C<payment_method_line_id>, both required, nothing defaulted) are checked against the provider's own
journal and its inbound method line, read from Odoo: a difference is C<refused/postings-mismatch>. A login that cannot read
C<payment.provider> is C<refused/not-permitted>. The rules run in the order of the spec, so a retry after a success is C<recorded>.
See F<packs/pay/README.md>.

=cut

sub op_name ($class) { 'pay.record' }
sub summary ($class) { 'Record a card payment the provider took outside Odoo as a done payment transaction; Odoo\'s cron posts it' }
sub acts_for ($class) { 1 }
sub params ($class) {
    return {
        provider             => { type => 'str',  required => 1, help => 'the provider\'s code: stripe' },
        provider_id          => { type => 'int',  required => 1, help => 'the Odoo payment.provider id, from the site\'s config' },
        order                => { type => 'str',  required => 1, help => 'the quotation\'s name (S00042)' },
        version              => { type => 'str',  required => 1, help => 'the version pay.payable gave (v1: and a hash)' },
        amount               => { type => 'str',  required => 1, help => 'decimal text, in currency' },
        currency             => { type => 'str',  required => 1, help => 'the ISO code' },
        payment_intent       => { type => 'str',  required => 1, help => 'Stripe\'s PaymentIntent id: the transaction\'s provider_reference' },
        charge               => { type => 'str',  required => 1, help => 'Stripe\'s charge id' },
        checkout_session     => { type => 'str',  required => 1, help => 'Stripe\'s Checkout Session id' },
        balance_transaction  => { type => 'str',  required => 1, help => 'Stripe\'s balance transaction id' },
        fee                  => { type => 'str',  required => 1, help => 'decimal text, in fee_currency' },
        fee_currency         => { type => 'str',  required => 1, help => 'the ISO code of fee and net' },
        net                  => { type => 'str',  required => 1, help => 'decimal text, in fee_currency' },
        paid_at              => { type => 'str',  required => 1, help => 'ISO 8601 in UTC: 2026-11-30T09:05:00Z' },
        livemode             => { type => 'json', required => 1, help => 'a JSON boolean' },
        postings             => { type => 'json', required => 1, help => 'json: journal_id and payment_method_line_id, both the provider\'s own' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Pay::Common->scope(
        'payment.transaction' => [ 'search_read', 'read' ], 'payment.provider' => ['read'], 'payment.method' => ['read'], 'account.payment.method.line' => ['search_read'],
        'account.payment' => ['read'],
    );
}
sub write_scope ($class) { return { 'payment.transaction' => [ 'create', 'write' ] } }
sub buckets ($class) {
    return [ { name => 'record', meaning => 'the payment transaction is made as a draft and written done; Odoo\'s cron posts it' },
        { name => 'recorded', meaning => 'a transaction already holds this PaymentIntent: nothing is written, the answer carries its ids and post_processed' } ];
}
sub fields ($class) { [] }

my $FIELDS = [qw(provider provider_id order version amount currency payment_intent charge checkout_session balance_transaction fee fee_currency net paid_at livemode postings)];

# the operation whose parameters are being checked (pay.settle shares these checks)
our $OP = 'pay.record';

# 1 for an operation that records with no person and proves the order by its token (pay.settle overrides)
sub settle ($class) { 0 }

sub _usage ( $field, $why ) {
    Odoo::Error->throw( kind => 'usage', message => "$OP: parameter '$field' $why", fix => 'oom-ops describe pay.record shows each parameter and its format' );
}

# every format of the spec, refused by field name; returns the checked values
sub formats ( $class, $p, $stored = 0 ) {
    local $OP = $class->op_name;
    my %v = %$p;
    # the token is proved at plan time and is never kept: a stored form has none
    _usage( access_token => 'must not be empty: the order\'s access token pay.payable took' ) if $class->settle && !$stored && !( defined $v{access_token} && length $v{access_token} );
    delete $v{access_token};
    _usage( provider => 'must be stripe (the only provider this pack records)' ) if $v{provider} ne 'stripe';
    _usage( provider_id => 'must be a whole number above 0' ) if $v{provider_id} !~ /\A[1-9]\d*\z/;
    _usage( order => 'must be the quotation\'s name' ) if $v{order} !~ /\A\S{1,64}\z/;
    _usage( version => 'must be v1: and 64 hex digits' ) if $v{version} !~ /\Av1:[0-9a-f]{64}\z/;
    _usage( $_ => 'must be a decimal text such as 14.40 (digits and one point, above 0)' ) for grep { $v{$_} !~ /\A(?:0|[1-9]\d*)(?:\.\d{1,6})?\z/ || $v{$_} == 0 } qw(amount);
    _usage( $_ => 'must be a decimal text such as 0.46 (digits and one point, 0 or more)' ) for grep { $v{$_} !~ /\A(?:0|[1-9]\d*)(?:\.\d{1,6})?\z/ } qw(fee net);
    _usage( $_ => 'must be an ISO currency code such as GBP' ) for grep { $v{$_} !~ /\A[A-Z]{3}\z/ } qw(currency fee_currency);
    _usage( payment_intent => 'must be a Stripe PaymentIntent id (pi_...)' ) if $v{payment_intent} !~ /\Api_[A-Za-z0-9_]{1,200}\z/;
    _usage( $_ => 'must be a Stripe id (letters, digits and _, 1 to 255)' ) for grep { $v{$_} !~ /\A[A-Za-z0-9_]{1,255}\z/ } qw(charge checkout_session balance_transaction);
    _usage( paid_at => 'must be ISO 8601 in UTC, such as 2026-11-30T09:05:00Z' ) if $v{paid_at} !~ /\A\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\dZ\z/;
    # a plan stores the boolean as the text true or false
    if ($stored) { _usage( livemode => 'must be true or false' ) if $v{livemode} !~ /\A(?:true|false)\z/; $v{livemode} = $v{livemode} eq 'true' ? 1 : 0 }
    else { _usage( livemode => 'must be a JSON boolean (true or false)' ) if !( ref $v{livemode} && ref( $v{livemode} ) =~ /Boolean/ ); $v{livemode} = $v{livemode} ? 1 : 0 }
    my $po = $v{postings};
    _usage( postings => 'must be a JSON object with journal_id and payment_method_line_id (OOM defaults neither)' ) if ref $po ne 'HASH';
    for my $k (qw(journal_id payment_method_line_id)) {
        _usage( "postings.$k" => 'is required: the postings come in each call and OOM defaults none' ) if !defined $po->{$k};
        _usage( "postings.$k" => 'must be a whole number above 0' ) if ref $po->{$k} || $po->{$k} !~ /\A[1-9]\d*\z/;
    }
    my @extra = grep { $_ ne 'journal_id' && $_ ne 'payment_method_line_id' } keys %$po;
    _usage( 'postings' => "holds a key Odoo cannot honour: $extra[0]" ) if @extra;
    $v{postings} = { journal_id => 0 + $po->{journal_id}, payment_method_line_id => 0 + $po->{payment_method_line_id} };
    $v{provider_id} += 0;
    return \%v;
}

sub _refuse ( $code, $message, $fix ) { Odoo::Error->throw( kind => 'refused', code => $code, message => $message, fix => $fix ) }

# the comparison of two decimal amounts at the currency's places: the text given may carry no digit past them that is not 0
sub _same_amount ( $given, $have, $places ) {
    return 0 if abs( $given - sprintf( '%.*f', $places, $given ) ) > 1e-9;
    return sprintf( '%.*f', $places, $given ) eq sprintf( '%.*f', $places, $have ) ? 1 : 0;
}

# What every rule of S-4 and S-6 asks of Odoo, in the order of the spec; the same at plan and at apply. $o is an object that answers
# service_client. Returns { existing, order, lines, version, provider, cur, tx_method } and refuses the first rule that fails.
sub check ( $class, $o, $p, %opt ) {
    my $C   = 'Odoo::Pack::Pay::Common';
    my $svc = $o->service_client;
    # 1. idempotent on (provider, payment intent): the transaction that holds it answers recorded, unless it is another payment
    my ($ex) = @{ $svc->model('payment.transaction')->search_read( [ [ 'provider_id', '=', $p->{provider_id} ], [ 'provider_reference', '=', $p->{payment_intent} ] ],
            [qw(reference amount currency_id state is_post_processed payment_id sale_order_ids partner_id)], order => 'id', limit => 1 ) };
    my $order = $C->by_name( $o, $p->{order} );
    if ($ex) {
        my $cur = Odoo::Pack::Pay::Common::name_of( $ex->{currency_id} );
        my $places = $C->currency( $o, Odoo::Pack::Pay::Common::id_of( $ex->{currency_id} ) )->{places};
        _refuse( 'conflict', "the transaction $ex->{reference} already holds payment intent $p->{payment_intent} with another amount: field amount",
            'the same PaymentIntent is one payment: check the amount' ) if !_same_amount( $p->{amount}, $ex->{amount}, $places );
        _refuse( 'conflict', "the transaction $ex->{reference} already holds payment intent $p->{payment_intent} in another currency: field currency",
            'the same PaymentIntent is one payment: check the currency' ) if ( $cur // '' ) ne $p->{currency};
        _refuse( 'conflict', "the transaction $ex->{reference} already holds payment intent $p->{payment_intent} for another order: field order",
            'the same PaymentIntent is one payment: check the order' ) if !$order || !grep { $_ == $order->{id} } @{ $ex->{sale_order_ids} // [] };
        return { existing => $ex, order => $order };
    }
    if ( $class->settle ) {
        # the token is the customer's authority over the order: proved after the idempotency rule, in constant time, and a wrong token,
        # an order that holds none and an order that is not there are one answer (the same as pay.payable's). At apply the token is not
        # held (it is in no plan): it was proved when the plan was made, and the order is read again.
        $order = undef if $order && exists $opt{token} && !Odoo::Util::const_eq( $opt{token}, Odoo::Pack::Pay::Common::text( $order->{access_token} ) );
        _refuse( 'not-found', 'no such order for that token', 'check the order\'s name and the access token the customer holds' ) if !$order;
    }
    _refuse( 'not-found', "no order $p->{order}", 'check the order\'s name' ) if !$order;
    my $lines = $C->lines( $o, $order );
    my $cur   = $C->currency( $o, Odoo::Pack::Pay::Common::id_of( $order->{currency_id} ) );
    # the provider: readable by this login (Odoo gives payment.provider to Settings alone; the operator adds a read-only group), the one named
    my $prov = eval { ( @{ $svc->model('payment.provider')->read( [ $p->{provider_id} ], [qw(name code state journal_id payment_method_ids)] ) } )[0] };
    if ( my $e = $@ ) {
        die $e if !( ref $e && $e->can('is_access_denied') && ( $e->is_access_denied || $e->is_missing ) );
        if ( !$e->is_missing ) {
            _refuse( 'not-permitted', 'the service login cannot read payment.provider (Odoo gives it to Settings alone), and Odoo reads the provider to make a payment transaction',
            'give the login a group with one read-only access row on payment.provider (packs/pay/README.md, "What the operator makes in Odoo")' );
        }
    }
    _refuse( 'no-provider', "payment.provider $p->{provider_id} is not there", 'give the provider id from the site\'s config (pay.choices lists them)' ) if !$prov;
    _refuse( 'no-provider', "payment.provider $p->{provider_id} is a $prov->{code} provider, not stripe", 'give the id of the Stripe provider' ) if ( $prov->{code} // '' ) ne 'stripe';
    # 2. the version, recomputed
    my $ver = $C->version( $o, $order, $lines );
    _refuse( 'changed', "the quotation $p->{order} changed since the version given: its version is now $ver", 'ask pay.payable again, and take the new version and amount to the customer' )
        if $ver ne $p->{version};
    # 3. amount and currency
    my $ok = _same_amount( $p->{amount}, $order->{amount_total}, $cur->{places} ) && $p->{currency} eq $cur->{code};
    _refuse( 'amount-mismatch', "the order's total is " . $C->decimal( $order->{amount_total}, $cur->{places} ) . " $cur->{code}, not $p->{amount} $p->{currency}",
        'the amount recorded is the order\'s total and currency, read from Odoo' ) if !$ok;
    # 4. payable, the S-1 checks
    my $txs = $C->transactions( $o, $order->{id} );
    if ( my $why = $C->verdict( $order, $txs ) ) {
        _refuse( $why, "the order $p->{order} cannot be paid: $why", 'pay.payable gives the facts (state, validity_date, transactions)' );
    }
    # 5. the postings: the provider's own journal and its inbound method line, read from Odoo, checked and never overridden
    _refuse( 'provider-disabled', "the provider $prov->{name} is disabled", 'enable the provider in Odoo (test or enabled): its payments are posted from it' ) if ( $prov->{state} // '' ) eq 'disabled';
    my $pj = Odoo::Pack::Pay::Common::id_of( $prov->{journal_id} );
    my @pl = $pj ? @{ $svc->model('account.payment.method.line')->search_read( [ [ 'payment_provider_id', '=', $prov->{id} ], [ 'journal_id', '=', $pj ], [ 'payment_type', '=', 'inbound' ] ], ['name'], order => 'id' ) } : ();
    my $pl = @pl == 1 ? $pl[0]{id} : undef;
    my @diff;
    push @diff, 'journal_id: given ' . $p->{postings}{journal_id} . ', the provider\'s journal is ' . ( $pj // 'none' ) if !defined $pj || $pj != $p->{postings}{journal_id};
    push @diff, 'payment_method_line_id: given ' . $p->{postings}{payment_method_line_id} . ', the provider\'s inbound method line is ' . ( defined $pl ? $pl : @pl ? 'ambiguous (' . scalar(@pl) . ' lines)' : 'none' )
        if !defined $pl || $pl != $p->{postings}{payment_method_line_id};
    _refuse( 'postings-mismatch', 'the postings differ from the provider\'s own: ' . join( '; ', @diff ),
        'Odoo posts the payment on the provider\'s journal and method line; give those (pay.choices lists them), or change the provider in Odoo' ) if @diff;
    # the transaction's payment method (required by Odoo): the provider's card method
    my $pms = @{ $prov->{payment_method_ids} // [] } ? $svc->model('payment.method')->read( $prov->{payment_method_ids}, [qw(code)] ) : [];
    my ($card) = grep { ( $_->{code} // '' ) eq 'card' } @$pms;
    _refuse( 'no-payment-method', "the provider $prov->{name} has no active card payment method", 'activate the card payment method of the provider in Odoo' ) if !$card;
    return { existing => undef, order => $order, lines => $lines, version => $ver, provider => $prov, cur => $cur, method => $card->{id} };
}

sub plan ($self) {
    my $C = 'Odoo::Pack::Pay::Common';
    my $p = $self->formats( $self->all_params );
    $C->need( $self, $self->service_client );
    my $c = $self->check( $self, $p, ( $self->settle ? ( token => $self->param('access_token') ) : () ) );
    # the plan holds every parameter but the access token
    my $plan = $self->new_plan( $self->settle ? ( params => { map { $_ => $self->param($_) } grep { $_ ne 'access_token' } keys %{ $self->all_params } } ) : () );
    my $op = $self->op_name;
    my @calls = ( [ 'payment.transaction', 'search_read' ], [ 'payment.transaction', 'read' ], [ 'payment.transaction', 'create' ], [ 'payment.transaction', 'write' ],
        [ 'sale.order', 'search_read' ], [ 'sale.order.line', 'search_read' ], [ 'res.currency', 'read' ], [ 'payment.provider', 'read' ], [ 'payment.method', 'read' ],
        [ 'account.payment.method.line', 'search_read' ], [ 'account.payment', 'read' ], [ 'sale.order', 'read' ] );
    my %vals = map { $_ => $p->{$_} } @$FIELDS;
    $vals{livemode} = $p->{livemode} ? 'true' : 'false';    # a plan holds text; the apply reads it back (formats, stored)
    # a transaction an earlier attempt made and did not get to write done (the answer was lost): pay.settle finishes it
    my $unfinished = $c->{existing} && $self->settle && ( $c->{existing}{state} // '' ) eq 'draft';
    if ( $c->{existing} && !$unfinished ) {
        $plan->add( bucket => 'recorded', action => 'custom', kind => 'record', handler => $op, model => 'payment.transaction', id => $c->{existing}{id}, key => "payment_intent:$p->{payment_intent}",
            vals => \%vals, before => { state => $c->{existing}{state} }, calls => \@calls, irreversible => 'a recorded payment is undone in Odoo (a refund), never by OOM',
            line => "payment intent $p->{payment_intent} is already recorded as $c->{existing}{reference}; nothing is written" );
        return $plan;
    }
    $plan->add( bucket => 'record', action => 'custom', kind => 'record', handler => $op, model => 'payment.transaction', key => "payment_intent:$p->{payment_intent}",
        vals => \%vals, calls => \@calls, ( $unfinished ? ( id => $c->{existing}{id}, before => { state => 'draft' } ) : () ),
        irreversible => 'a posted payment is not undone by OOM: Odoo\'s Refund undoes it, and the transaction is cancelled in Odoo',
        line => ( $unfinished ? "finish the transaction $c->{existing}{reference}, which holds payment intent $p->{payment_intent} in draft: write it done" : '' ) || "record $p->{amount} $p->{currency} for $p->{order} (payment intent $p->{payment_intent}) as a done $c->{provider}{name} transaction; Odoo's cron posts the payment on journal $p->{postings}{journal_id}" );
    return $plan;
}

# what the caller reads back: the transaction, the payment it made (none until the cron has run), its journal and the order's state
sub _report ( $client, $id, $created ) {
    my ($t) = @{ $client->model('payment.transaction')->read( [$id], [qw(reference state provider_reference is_post_processed payment_id sale_order_ids amount)] ) };
    my $pay = Odoo::Pack::Pay::Common::id_of( $t->{payment_id} );
    my ( $journal, $pstate );
    if ($pay) {
        my ($ap) = @{ $client->model('account.payment')->read( [$pay], [qw(journal_id state)] ) };
        ( $journal, $pstate ) = ( Odoo::Pack::Pay::Common::id_of( $ap->{journal_id} ), $ap->{state} );
    }
    my ($so) = @{ $t->{sale_order_ids} // [] };
    my ($ord) = $so ? @{ $client->model('sale.order')->read( [$so], [qw(name state)] ) } : ();
    return {
        outcome => 'recorded', created => $created ? 1 : 0, transaction => $t->{id}, reference => $t->{reference}, state => $t->{state}, provider_reference => $t->{provider_reference},
        post_processed => Odoo::Pack::Pay::Common::flag( $t->{is_post_processed} ), payment => $pay, payment_state => $pstate, journal => $journal,
        order => $ord ? $ord->{name} : undef, order_state => $ord ? $ord->{state} : undef,
    };
}

sub apply_custom ( $class, $client, $c ) {
    my $p = $class->formats( { %{ $c->{vals} } }, 1 );
    my $o = Odoo::Pack::Pay::Common->as($client);
    my $k = $class->check( $o, $p );
    my $note = join '; ', ( $class->settle ? ( 'Recorded by OOM pay.settle: recorded without a customer session (pay.settle)', 'the payment was taken by Stripe outside Odoo' ) : ('Recorded by OOM pay.record: the payment was taken by Stripe outside Odoo') ), "payment intent $p->{payment_intent}", "charge $p->{charge}",
        "checkout session $p->{checkout_session}", "balance transaction $p->{balance_transaction}", "fee $p->{fee} $p->{fee_currency}", "net $p->{net} $p->{fee_currency}",
        "paid at $p->{paid_at}", 'livemode ' . ( $p->{livemode} ? 'true' : 'false' );
    if ( my $ex = $k->{existing} ) {
        # pay.settle only: a draft with this PaymentIntent is what an earlier attempt made before its answer was lost; the retry writes it done
        # (the same one public ORM call), never makes a second transaction
        if ( $class->settle && ( $ex->{state} // '' ) eq 'draft' ) {
            $client->model('payment.transaction')->write( [ $ex->{id} ], { state => 'done', state_message => $note } );
        }
        my $r = _report( $client, $ex->{id}, 0 );
        return { id => $ex->{id}, after => { state => $r->{state} }, returned => $r };
    }
    my $order = $k->{order};
    # a draft first, then its state written done: the two public ORM calls. Odoo makes the reference (for a sale order it is the order's name).
    my $id = $client->model('payment.transaction')->create( {
        provider_id => $p->{provider_id}, payment_method_id => $k->{method}, amount => 0 + $p->{amount}, currency_id => Odoo::Pack::Pay::Common::id_of( $order->{currency_id} ),
        partner_id => Odoo::Pack::Pay::Common::id_of( $order->{partner_id} ), sale_order_ids => [ [ 6, 0, [ $order->{id} ] ] ], provider_reference => $p->{payment_intent},
        operation => 'online_redirect',
    } );
    $client->model('payment.transaction')->write( [$id], { state => 'done', state_message => $note } );
    my $r = _report( $client, $id, 1 );
    return {
        id => $id, after => { state => $r->{state} }, returned => $r,
        created => [ { model => 'payment.transaction', id => $id, name => $r->{reference}, state => $r->{state} } ],
    };
}

1;
