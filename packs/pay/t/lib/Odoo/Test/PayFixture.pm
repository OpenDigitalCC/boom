package Odoo::Test::PayFixture;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Test::FakeOdoo;

# A small Odoo 18.0 for the pay pack's offline tests (packs/pay/t): quotations with their lines, the transactions of a payment
# provider, the journals and payment method lines a site may select from, and the provider a Billing login cannot read (Odoo gives
# payment.provider to base.group_system only: OCB 18.0 addons/payment/security/ir.model.access.csv). The models and fields are
# those read on shop18 (docs/MAPPER-SPEC.md section 9, the pay-48 rows). Strict like the rest of the fake: only what is modelled.
#
#   uid 2  tester (the administrator)   uid 3  paysvc (the service login, partner 90)
#   uid 7  alice (consumer, partner 70) uid 9  carol (partner 72)    uid 12 dave (partner 74, no order)
#
#   order 1  S00001  alice  draft     a payable quotation, token TOK-ALICE-ONE (two product lines and a delivery line)
#   order 2  S00002  alice  cancel
#   order 3  S00003  alice  sale      with a transaction in state done
#   order 4  S00004  alice  sent      validity_date passed
#   order 5  S00005  alice  draft     total 0
#   order 6  S00006  alice  done      (locked) with no transaction
#   order 7  S00007  alice  draft     with a transaction in state authorized
#   order 8  S00008  carol  draft     carol's basket
#   order 9  S00009  alice  draft     her newest basket (the basket rule takes the highest id)
#   order 10 S00010  alice  sent      with a transaction in state draft and one cancelled (neither is a payment)
#   order 11 S00011  alice  sent      validity_date today or later
#   order 12 S00012  alice  sent      holds no access token at all

our %KEY = ( tester => 'KEY-TESTER-0002', paysvc => 'KEY-SVC-SECRET-0003', 'alice@x.example' => 'KEY-ALICE-0007', 'carol@y.example' => 'KEY-CAROL-0009', 'dave@z.example' => 'KEY-DAVE-0012' );
our $FAKE;

sub world ($class = __PACKAGE__, %o) {
    my $c    = sub { { type => 'char', store => 1 } };
    my $num  = sub { { type => 'float', store => 1 } };
    my $int  = sub { { type => 'integer', store => 1 } };
    my $bool = sub { { type => 'boolean', store => 1 } };
    my $m2o  = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
    my $m2m  = sub ($rel) { { type => 'many2many', relation => $rel, store => 1 } };
    my $o2m  = sub ( $rel, $f ) { { type => 'one2many', relation => $rel, relation_field => $f, store => 1 } };
    my $sel  = sub { { type => 'selection', store => 1 } };
    my $far  = '2099-12-31';
    my $f = Odoo::Test::FakeOdoo->new(
        series  => $o{series} // 18,
        secrets => { tester => 'pw' },
        fields  => {
            'res.users'    => { login => $c->(), name => $c->(), partner_id => $m2o->('res.partner'), active => $bool->(), share => $bool->() },
            'res.partner'  => { name => $c->(), commercial_partner_id => $m2o->('res.partner'), active => $bool->() },
            'res.currency' => { name => $c->(), decimal_places => $int->() },
            'website'      => { name => $c->(), domain => $c->(), sequence => $int->() },
            'sale.order'   => {
                name => $c->(), state => $sel->(), partner_id => $m2o->('res.partner'), currency_id => $m2o->('res.currency'), pricelist_id => $m2o->('product.pricelist'),
                fiscal_position_id => $m2o->('account.fiscal.position'), carrier_id => $m2o->('delivery.carrier'), amount_untaxed => $num->(), amount_tax => $num->(), amount_total => $num->(),
                validity_date => $c->(), access_token => $c->(), website_id => $m2o->('website'), order_line => $o2m->( 'sale.order.line', 'order_id' ),
                transaction_ids => $m2m->('payment.transaction'), client_order_ref => $c->(), write_date => $c->(),
            },
            'sale.order.line' => {
                order_id => $m2o->('sale.order'), product_id => $m2o->('product.product'), product_uom_qty => $num->(), product_uom => $m2o->('uom.uom'), price_unit => $num->(),
                discount => $num->(), tax_id => $m2m->('account.tax'), price_subtotal => $num->(), price_total => $num->(), display_type => $c->(), is_delivery => $bool->(),
                name => $c->(), sequence => $int->(),
            },
            'product.pricelist' => { name => $c->() }, 'account.fiscal.position' => { name => $c->() }, 'delivery.carrier' => { name => $c->() },
            'product.product' => { name => $c->() }, 'uom.uom' => { name => $c->() }, 'account.tax' => { name => $c->() },
            'payment.provider' => { name => $c->(), code => $c->(), state => $sel->(), journal_id => $m2o->('account.journal'), payment_method_ids => $m2m->('payment.method') },
            'payment.method' => { name => $c->(), code => $c->(), active => $bool->() },
            'account.payment' => { journal_id => $m2o->('account.journal'), payment_method_line_id => $m2o->('account.payment.method.line'), amount => $num->(), state => $sel->(), payment_transaction_id => $m2o->('payment.transaction') },
            'payment.transaction' => {
                provider_id => $m2o->('payment.provider'), reference => $c->(), provider_reference => $c->(), amount => $num->(), currency_id => $m2o->('res.currency'),
                partner_id => $m2o->('res.partner'), state => $sel->(), sale_order_ids => $m2m->('sale.order'), payment_method_id => $m2o->('payment.method'),
                operation => $sel->(), is_post_processed => $bool->(), payment_id => $m2o->('account.payment'), state_message => $c->(), last_state_change => $c->(),
            },
            'account.journal' => { name => $c->(), type => $sel->(), sequence => $int->(), inbound_payment_method_line_ids => $m2m->('account.payment.method.line') },
            'account.payment.method.line' => { name => $c->(), journal_id => $m2o->('account.journal'), payment_provider_id => $m2o->('payment.provider'), payment_type => $sel->() },
        },
        records => {
            'res.currency' => [ { id => 1, name => 'GBP', decimal_places => 2 }, { id => 2, name => 'JPY', decimal_places => 0 } ],
            'website'      => [ { id => 1, name => 'My Website', domain => 'shop.example', sequence => 1 }, { id => 2, name => 'Second', sequence => 2 }, { id => 3, name => 'Third', domain => 'https://third.example/', sequence => 3 } ],
            'product.pricelist' => [ { id => 1, name => 'Public' }, { id => 2, name => 'Consumer' } ],
            'account.fiscal.position' => [ { id => 1, name => 'Business' } ],
            'delivery.carrier' => [ { id => 2, name => 'Standard courier' }, { id => 3, name => 'Parcel' } ],
            'product.product' => [ map { { id => $_, name => "Product $_" } } 101 .. 104, 900 ],
            'uom.uom' => [ { id => 1, name => 'Units' }, { id => 12, name => 'kg' } ],
            'account.tax' => [ { id => 10, name => 'VAT 20%' }, { id => 11, name => 'VAT 5%' } ],
            'res.partner' => [
                { id => 70, name => 'Alice Consumer', commercial_partner_id => 70 }, { id => 72, name => 'Carol Other', commercial_partner_id => 72 },
                { id => 74, name => 'Dave Nobasket', commercial_partner_id => 74 }, { id => 90, name => 'Pay Service', commercial_partner_id => 90 },
            ],
            'res.users' => [
                { id => 2, login => 'tester', name => 'Tester', partner_id => 90, active => 1, share => 0 }, { id => 3, login => 'paysvc', name => 'Pay Service', partner_id => 90, active => 1, share => 0 },
                { id => 7, login => 'alice@x.example', name => 'Alice', partner_id => 70, active => 1, share => 1 }, { id => 9, login => 'carol@y.example', name => 'Carol', partner_id => 72, active => 1, share => 1 },
                { id => 12, login => 'dave@z.example', name => 'Dave', partner_id => 74, active => 1, share => 1 },
            ],
            'account.journal' => [
                { id => 6, name => 'Bank', type => 'bank', sequence => 10, inbound_payment_method_line_ids => [ 1, 5 ] },
                { id => 7, name => 'Cash', type => 'cash', sequence => 20, inbound_payment_method_line_ids => [4] },
                { id => 8, name => 'Customer Invoices', type => 'sale', sequence => 5 },
                { id => 9, name => 'Miscellaneous', type => 'general', sequence => 6 },
            ],
            'payment.provider' => [ { id => 14, name => 'Stripe', code => 'stripe', state => 'test', journal_id => 6, payment_method_ids => [42] }, { id => 15, name => 'Other', code => 'custom', state => 'test', journal_id => 7 } ],
            'payment.method' => [ { id => 42, name => 'Card', code => 'card', active => 1 }, { id => 43, name => 'Bank', code => 'bank_transfer', active => 1 } ],
            'account.payment.method.line' => [
                { id => 1, name => 'Manual Payment', journal_id => 6, payment_provider_id => undef, payment_type => 'inbound' },
                { id => 2, name => 'Manual Payment', journal_id => 6, payment_provider_id => undef, payment_type => 'outbound' },
                { id => 3, name => 'Manual Payment', journal_id => 7, payment_provider_id => undef, payment_type => 'outbound' },
                { id => 4, name => 'Manual Payment', journal_id => 7, payment_provider_id => undef, payment_type => 'inbound' },
                { id => 5, name => 'Stripe', journal_id => 6, payment_provider_id => 14, payment_type => 'inbound' },
                { id => 6, name => 'Sales journal method', journal_id => 8, payment_provider_id => undef, payment_type => 'inbound' },
            ],
            'sale.order' => [
                _order( 1,  'S00001', 70, 'draft',  14.4,  token => 'TOK-ALICE-ONE', validity => $far, lines => [ 11, 12, 13 ] ),
                _order( 2,  'S00002', 70, 'cancel', 5,     token => 'TOK-ALICE-TWO', lines => [ 21 ] ),
                _order( 3,  'S00003', 70, 'sale',   9.6,   token => 'TOK-ALICE-THREE', lines => [ 31 ], tx => [ 1 ] ),
                _order( 4,  'S00004', 70, 'sent',   7.2,   token => 'TOK-ALICE-FOUR', validity => '2020-01-31', lines => [ 41 ] ),
                _order( 5,  'S00005', 70, 'draft',  0,     token => 'TOK-ALICE-FIVE', lines => [ 51 ] ),
                _order( 6,  'S00006', 70, 'done',   3.6,   token => 'TOK-ALICE-SIX', lines => [ 61 ] ),
                _order( 7,  'S00007', 70, 'draft',  4.8,   token => 'TOK-ALICE-SEVEN', lines => [ 71 ], tx => [ 2 ] ),
                _order( 8,  'S00008', 72, 'draft',  8,     token => 'TOK-CAROL-EIGHT', lines => [ 81 ] ),
                _order( 9,  'S00009', 70, 'draft',  2.4,   token => 'TOK-ALICE-NINE', lines => [ 91 ] ),
                _order( 10, 'S00010', 70, 'sent',   6,     token => 'TOK-ALICE-TEN', lines => [ 101 ], tx => [ 3, 4 ] ),
                _order( 11, 'S00011', 70, 'sent',   1.2,   token => 'TOK-ALICE-ELEVEN', validity => $far, lines => [ 111 ] ),
                { id => 12, name => 'S00012', partner_id => 70, state => 'sent', amount_untaxed => 1, amount_tax => 0, amount_total => 1, currency_id => 1, website_id => 1, order_line => [] },    # no token at all
            ],
            'sale.order.line' => [
                # order 1: a product line with two taxes, a second product line with a discount, a delivery line
                { id => 11, order_id => 1, product_id => 101, product_uom_qty => 2, product_uom => 12, price_unit => 5, discount => 0, tax_id => [ 10, 11 ], price_subtotal => 10, price_total => 12, display_type => undef, is_delivery => 0, sequence => 10 },
                { id => 12, order_id => 1, product_id => 102, product_uom_qty => 1, product_uom => 1, price_unit => 2, discount => 10, tax_id => [10], price_subtotal => 1.8, price_total => 2.16, display_type => undef, is_delivery => 0, sequence => 20 },
                { id => 13, order_id => 1, product_id => 900, product_uom_qty => 1, product_uom => 1, price_unit => 0.24, discount => 0, tax_id => [], price_subtotal => 0.24, price_total => 0.24, display_type => undef, is_delivery => 1, sequence => 30 },
                ( map { { id => $_, order_id => int( $_ / 10 ), product_id => 101, product_uom_qty => 1, product_uom => 1, price_unit => 1, discount => 0, tax_id => [], price_subtotal => 1, price_total => 1, display_type => undef, is_delivery => 0, sequence => 10 } }
                    ( 21, 31, 41, 51, 61, 71, 81, 91 ) ),
                { id => 101, order_id => 10, product_id => 101, product_uom_qty => 1, product_uom => 1, price_unit => 5, discount => 0, tax_id => [], price_subtotal => 5, price_total => 6, display_type => undef, is_delivery => 0, sequence => 10 },
                { id => 111, order_id => 11, product_id => 101, product_uom_qty => 1, product_uom => 1, price_unit => 1, discount => 0, tax_id => [], price_subtotal => 1, price_total => 1.2, display_type => undef, is_delivery => 0, sequence => 10 },
            ],
            'payment.transaction' => [
                { id => 1, provider_id => 14, reference => 'S00003', provider_reference => 'pi_TEST_1', amount => 9.6, currency_id => 1, partner_id => 70, state => 'done', is_post_processed => 1, sale_order_ids => [3] },
                { id => 2, provider_id => 14, reference => 'S00007', provider_reference => 'pi_TEST_2', amount => 4.8, currency_id => 1, partner_id => 70, state => 'authorized', sale_order_ids => [7] },
                { id => 3, provider_id => 14, reference => 'S00010', provider_reference => '', amount => 6, currency_id => 1, partner_id => 70, state => 'draft', sale_order_ids => [10] },
                { id => 4, provider_id => 14, reference => 'S00010-1', provider_reference => '', amount => 6, currency_id => 1, partner_id => 70, state => 'cancel', sale_order_ids => [10] },
            ],
        },
    );
    # payment.transaction create, as Odoo's: it reads the provider (an AccessError for a login that cannot), makes the reference from the
    # sale orders' names (S00001, then S00001-1), starts in draft, and refuses a row that lacks a required field
    $f->{methods}{'payment.transaction.create'} = sub ( $fk, $margs, $kw ) {
        my $v = { %{ $margs->[0] } };
        $fk->_access_fault( 'Payment Provider', 'payment.provider', ['Administration/Settings'] ) if $fk->{refused}{'payment.provider'};
        for my $req (qw(provider_id payment_method_id amount currency_id partner_id)) { Odoo::Test::FakeOdoo->_fault("null value in column \"$req\" of relation \"payment_transaction\" violates not-null constraint") if !defined $v->{$req} }
        if ( !$v->{reference} ) {
            my @n = map { $fk->{data}{'sale.order'}{$_}{name} } map { @{ $_->[2] } } grep { $_->[0] == 6 } @{ $v->{sale_order_ids} // [] };
            my $pre = join '-', @n;
            my %have = map { $_->{reference} => 1 } values %{ $fk->{data}{'payment.transaction'} // {} };
            my ( $ref, $k ) = ( $pre, 0 );
            $ref = $pre . '-' . ++$k while $have{$ref};
            $v->{reference} = $ref;
        }
        $v->{state} //= 'draft';
        $v->{is_post_processed} //= 0;
        $v->{last_state_change} //= '2026-11-30 09:00:00';
        local $fk->{methods}{'payment.transaction.create'};
        return $fk->call( 'object', 'execute_kw', 'd', $fk->{caller_uid}, 'k', 'payment.transaction', 'create', [$v], $kw );
    };
    # the order's amounts follow its lines where the fixture says so is not computed: each order is seeded with the figures it holds
    $f->add_key( $_ => $KEY{$_} ) for keys %KEY;
    # Odoo's payment.provider belongs to base.group_system alone: a Billing login's read is an AccessError, in Odoo's words
    $f->refuse_model( 'payment.provider', 'Payment Provider', 'Administration/Settings' ) if !$o{providers_readable};
    return $FAKE = $f;
}

sub _order ( $id, $name, $partner, $state, $total, %o ) {
    return {
        id => $id, name => $name, partner_id => $partner, state => $state, currency_id => 1, pricelist_id => 2, fiscal_position_id => undef, carrier_id => undef,
        amount_untaxed => $total / 1.2 > 0 ? sprintf( '%.2f', $total / 1.2 ) + 0 : 0, amount_tax => $total ? sprintf( '%.2f', $total - sprintf( '%.2f', $total / 1.2 ) ) + 0 : 0, amount_total => $total,
        validity_date => $o{validity} // undef, access_token => $o{token}, website_id => 1, order_line => $o{lines} // [], transaction_ids => $o{tx} // [], client_order_ref => undef,
        write_date => '2026-11-30 09:00:00',
    };
}

# Odoo's post-processing cron (payment.cron_post_process_payment_tx), as the test harness runs it: for each transaction in state done that is not
# post-processed, the payment on the provider's journal and its inbound method line (account_payment's _create_payment), the order confirmed
# (sale's _post_process), is_post_processed set. OOM never does this; the test calls it where the cron would have run.
sub cron ( $class, $f ) {
    my $n = 0;
    for my $id ( @{ $f->all_ids('payment.transaction') } ) {
        my $t = $f->{data}{'payment.transaction'}{$id};
        next if $t->{state} ne 'done' || $t->{is_post_processed};
        my $p = $f->{data}{'payment.provider'}{ $t->{provider_id} };
        my ($line) = grep { ( $_->{payment_provider_id} // 0 ) == $p->{id} && $_->{journal_id} == $p->{journal_id} && $_->{payment_type} eq 'inbound' } values %{ $f->{data}{'account.payment.method.line'} };
        my $pay = $f->insert( 'account.payment', { journal_id => $p->{journal_id}, payment_method_line_id => $line ? $line->{id} : undef, amount => $t->{amount}, state => 'posted', payment_transaction_id => $id } );
        $t->{payment_id} = $pay;
        $t->{is_post_processed} = 1;
        $f->{data}{'sale.order'}{$_}{state} = 'sale' for grep { $f->{data}{'sale.order'}{$_}{state} =~ /\A(?:draft|sent)\z/ } @{ $t->{sale_order_ids} // [] };
        $n++;
    }
    return $n;
}

sub context_args ($class, %o) { return ( transport => $FAKE, retries => [0] ) }

1;
