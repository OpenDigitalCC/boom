package Odoo::Test::CreditFixture;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Time::Piece ();
use Time::Seconds ();
use Odoo::Test::MailFixture;

# A fake Odoo 16 or 18 for the credit pack: customers with posted invoices, receivable items with their residuals, payments,
# the chatter, activities, mail templates on res.partner and the mail composer (Odoo::Test::MailFixture) under it. The
# residuals are stated by the test, as Odoo would have computed them, so a figure in a test is worked out by hand.
#
#   my ($fake, $fx) = Odoo::Test::CreditFixture->fake( series => 16 );
#   my $a = $fx->partner( 'A', limit => 250 );
#   my $inv = $fx->invoice( $a, 'INV/1', 300, due => '2026-09-06', paid => [ { amount => 100, date => '2026-10-16' } ] );
#   $fx->unapplied( $a, 50, '2026-10-16' );          # a payment with no invoice: a negative open item
#   $fx->settle;                                      # each customer's credit (Odoo's balance) from its open items

my $c    = sub { { type => 'char', store => 1 } };
my $t    = sub { { type => 'text', store => 1 } };
my $bool = sub { { type => 'boolean', store => 1 } };
my $sel  = sub { { type => 'selection', store => 1 } };
my $int  = sub { { type => 'integer', store => 1 } };
my $flt  = sub { { type => 'float', store => 1 } };
my $dat  = sub { { type => 'date', store => 1 } };
my $m2o  = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };

sub fake ($class, %o) {
    my $series = $o{series} // 16;
    my ( $fake, $mx ) = Odoo::Test::MailFixture->fake( series => $series, fx => $o{fx} );
    my $f = $fake->{fields};
    %{ $f->{'res.partner'} } = ( %{ $f->{'res.partner'} }, active => $bool->(), credit => $flt->(), credit_limit => $flt->(), use_partner_credit_limit => $bool->(),
        property_payment_term_id => $m2o->('account.payment.term'), ( $series >= 18 ? ( days_sales_outstanding => $flt->() ) : () ) );
    $f->{'account.payment.term'} = { id => $int->(), name => $c->() };
    $f->{'res.currency'} = { id => $int->(), name => $c->(), decimal_places => $int->(), active => $bool->() };
    $f->{'res.company'} = { id => $int->(), name => $c->(), currency_id => $m2o->('res.currency') };
    $f->{'res.users'} = { id => $int->(), name => $c->(), company_id => $m2o->('res.company'), partner_id => $m2o->('res.partner'), login => $c->() };
    %{ $f->{'account.move'} } = ( %{ $f->{'account.move'} }, ref => $c->(), invoice_date => $dat->(), move_type => $sel->(), payment_state => $sel->(), commercial_partner_id => $m2o->('res.partner'),
        invoice_payments_widget => { type => 'binary', store => 0 } );
    $f->{'account.move.line'} = { id => $int->(), move_id => $m2o->('account.move'), partner_id => $m2o->('res.partner'), date => $dat->(), date_maturity => $dat->(), amount_residual => $flt->(),
        amount_residual_currency => $flt->(), amount_currency => $flt->(), currency_id => $m2o->('res.currency'), parent_state => $sel->(), account_type => $sel->(), reconciled => $bool->(), name => $c->() };
    %{ $f->{'ir.attachment'} } = ( %{ $f->{'ir.attachment'} }, create_date => $c->() );
    %{ $f->{'mail.message'} } = ( %{ $f->{'mail.message'} }, subtype_id => $m2o->('mail.message.subtype'), is_internal => $bool->(), date => $c->(), author_id => $m2o->('res.partner') );
    $f->{'mail.message.subtype'} = { id => $int->(), name => $c->(), internal => $bool->() };
    $f->{'mail.activity.type'} = { id => $int->(), name => $c->() };
    $f->{'ir.model'} = { id => $int->(), model => $c->(), name => $c->() };
    $f->{'mail.activity'} = { id => $int->(), res_model => $c->(), res_model_id => $m2o->('ir.model'), res_id => $int->(), activity_type_id => $m2o->('mail.activity.type'), summary => $c->(), note => $t->(),
        date_deadline => $dat->(), user_id => $m2o->('res.users') };
    $_->{id} //= $int->() for values %$f;

    my $fx = bless { %$mx, fake => $fake, series => $series, partners => {}, today => $o{today} // '2026-10-21' }, 'Odoo::Test::CreditFixture::Fx';
    $fake->insert( 'res.currency', { id => 1, name => 'USD', decimal_places => 2, active => 1 } );
    $fake->insert( 'res.currency', { id => 2, name => 'EUR', decimal_places => 2, active => 1 } );
    # what Odoo fills in when a message or an activity is made: the author and the time, the model of the activity
    $fake->{methods}{'mail.message.create'} = sub ( $fk, $args, $kw ) { $fk->_create( 'mail.message', { author_id => 900, date => '2026-10-21 10:00:00', %{ $args->[0] } } ) };
    $fake->{methods}{'mail.activity.create'} = sub ( $fk, $args, $kw ) { $fk->_create( 'mail.activity', { res_model => 'res.partner', %{ $args->[0] } } ) };
    $fx->{usd} = 1;
    $fx->{eur} = 2;
    $fake->insert( 'res.company', { id => 1, name => 'Example Ltd', currency_id => 1 } );
    $fake->insert( 'res.partner', { id => 900, name => 'Test Operator', email => 'operator@example.invalid' } );
    $fake->insert( 'res.users', { id => 2, name => 'Test Operator', company_id => 1, partner_id => 900, login => 'tester' } );
    $fx->{net30} = $fake->insert( 'account.payment.term', { name => '30 Days' } );
    $fx->{subtype_note} = $fake->insert( 'mail.message.subtype', { name => 'Note', internal => 1 } );
    $fake->insert( 'ir.model.data', { module => 'mail', name => 'mt_note', model => 'mail.message.subtype', res_id => $fx->{subtype_note} } );
    $fx->{type_todo} = $fake->insert( 'mail.activity.type', { name => 'To Do' } );
    $fake->insert( 'ir.model.data', { module => 'mail', name => 'mail_activity_data_todo', model => 'mail.activity.type', res_id => $fx->{type_todo} } );
    $fx->{model_partner} = $fake->insert( 'ir.model', { model => 'res.partner', name => 'Contact' } );
    $fx->{ps} = $fake->insert( 'ir.module.module', { name => 'partner_statement', state => 'installed' } );
    $fx->{report_out} = $fake->insert( 'ir.actions.report', { name => 'Outstanding Statement', report_name => 'partner_statement.outstanding_statement', model => 'res.partner' } );
    $fake->insert( 'ir.model.data', { module => 'partner_statement', name => 'action_print_outstanding_statement', model => 'ir.actions.report', res_id => $fx->{report_out} } );
    $fx->{report_act} = $fake->insert( 'ir.actions.report', { name => 'Activity Statement', report_name => 'partner_statement.activity_statement', model => 'res.partner' } );
    $fake->insert( 'ir.model.data', { module => 'partner_statement', name => 'action_print_activity_statement', model => 'ir.actions.report', res_id => $fx->{report_act} } );
    $fx->{tpl_remind} = $fake->insert( 'mail.template', { name => 'Overdue reminder', model => 'res.partner', subject => 'Overdue', attachment_ids => [],
        ( $series == 16 ? ( report_template => 0 ) : ( report_template_ids => [] ) ) } );
    $fx->{tpl_statement} = $fake->insert( 'mail.template', { name => 'Statement', model => 'res.partner', subject => 'Statement', attachment_ids => [],
        ( $series == 16 ? ( report_template => 0 ) : ( report_template_ids => [] ) ) } );
    $fake->insert( 'ir.model.data', { module => 'credit_test', name => 'tpl_remind', model => 'mail.template', res_id => $fx->{tpl_remind} } );
    return ( $fake, $fx );
}

package Odoo::Test::CreditFixture::Fx;

sub partner ($fx, $name, %o) {
    my $id = $fx->{fake}->insert( 'res.partner', { name => "Customer $name", display_name => "Customer $name", email => lc($name) . '@example.invalid', credit => 0,
        credit_limit => $o{limit} // 0, use_partner_credit_limit => $o{limit} ? 1 : 0, ( $o{term} ? ( property_payment_term_id => $fx->{net30} ) : () ),
        ( $fx->{series} >= 18 ? ( days_sales_outstanding => $o{dso} // 0 ) : () ) } );
    $fx->{partners}{$id} = $name;
    return $id;
}

# a posted invoice: one receivable item of the amount (or amount less payments), due on a date. cur: a currency id with its
# own amount (amount is then in that currency and rate gives the company amount per unit)
sub invoice ($fx, $partner, $name, $amount, %o) {
    my $fake = $fx->{fake};
    my $due = $o{due};
    my $date = $o{invoice_date} // ( Time::Piece->strptime( $due, '%Y-%m-%d' ) - 30 * Time::Seconds::ONE_DAY )->ymd;
    my @paid = @{ $o{paid} // [] };
    my $paid = 0;
    $paid += $_->{amount} for @paid;
    my $left = $amount - $paid;
    my $rate = $o{rate} // 1;
    my $widget = @paid ? { title => 'Less Payment', outstanding => 0, content => [ map { +{ date => $_->{date}, amount => $_->{amount}, ref => "PAY/$name", journal_name => 'Bank', payment_method_name => 'Manual', move_id => 5000 + $_->{amount}, account_payment_id => 7000 + $_->{amount} } } @paid ] } : JSON::PP::false;
    my $mid = $fake->insert( 'account.move', { name => $name, display_name => $name, state => 'posted', partner_id => $partner, commercial_partner_id => $partner, ref => $o{ref} // '', invoice_date => $date,
        move_type => $o{move_type} // 'out_invoice', payment_state => !@paid ? 'not_paid' : $left == 0 ? 'paid' : 'partial', invoice_payments_widget => $widget } );
    my $lid = $fake->insert( 'account.move.line', { move_id => $mid, partner_id => $partner, date => $date, date_maturity => $due, name => $name, parent_state => 'posted',
        account_type => 'asset_receivable', reconciled => $left == 0 ? 1 : 0, currency_id => $o{cur} // $fx->{usd}, amount_currency => 0 + $amount, amount_residual_currency => 0 + $left,
        amount_residual => 0 + sprintf( '%.2f', $left * $rate ) } );
    return wantarray ? ( $mid, $lid ) : $mid;
}

# a payment that matches no invoice yet: a negative open item
sub unapplied ($fx, $partner, $amount, $date) {
    my $fake = $fx->{fake};
    my $mid = $fake->insert( 'account.move', { name => "PAY/$partner/$date", display_name => "PAY/$partner/$date", state => 'posted', partner_id => $partner, commercial_partner_id => $partner, move_type => 'entry', invoice_date => 0, ref => '', payment_state => 'not_paid' } );
    return $fake->insert( 'account.move.line', { move_id => $mid, partner_id => $partner, date => $date, date_maturity => $date, name => 'payment', parent_state => 'posted', account_type => 'asset_receivable',
        reconciled => 0, currency_id => $fx->{usd}, amount_currency => -$amount, amount_residual_currency => -$amount, amount_residual => -$amount } );
}

# Odoo's credit of each customer: the sum of their open receivable items in the company currency
sub settle ($fx) {
    my $fake = $fx->{fake};
    my %sum;
    for my $l ( values %{ $fake->{data}{'account.move.line'} } ) {
        next if $l->{reconciled} || ( $l->{account_type} // '' ) ne 'asset_receivable';
        $sum{ $l->{partner_id} } += $l->{amount_residual};
    }
    $fake->{data}{'res.partner'}{$_}{credit} = 0 + sprintf( '%.2f', $sum{$_} // 0 ) for keys %{ $fx->{partners} };
    return $fx;
}

1;
