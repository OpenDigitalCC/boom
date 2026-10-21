package Odoo::Test::ReconWorld;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;
use Odoo::Test::ReconFixture;

# The recon pack's fake Odoo 16 or 18: Odoo::Test::ReconFixture (journal items, partials, full reconciles, statement lines, the
# rules of reconcile / remove_move_reconcile / action_undo_reconciliation) with the fields the pack reads, reconciliation models, taxes,
# and the calls recon.apply makes on a statement entry (button_draft, a write of line_ids commands, action_post) and, for a world
# with OCA's account_reconcile_oca, its reconcile_data_info, reconcile_bank_line and unreconcile_bank_line.
#
#   my $w = Odoo::Test::ReconWorld->world( series => 16, oca => 1 );
#   my $inv = $w->invoice( partner => $w->{a}, amount => 115, number => 'INV/2026/0001', date => '2026-09-01' );   # { move, item }
#   my $st  = $w->st( label => 'PAYMENT INV/2026/0001', amount => 115, date => '2026-09-05' );                      # an unreconciled line
#   $w->done( $st, [ { against => $inv->{item} } ] );                                                               # reconciled to the invoice
#   $w->done( $st2, [ { account => $w->{acct}{charges}, name => 'Bank charges' } ] );                               # a write-off

my $c    = sub { { type => 'char', store => 1 } };
my $num  = sub { { type => 'float', store => 1 } };
my $bool = sub { { type => 'boolean', store => 1 } };
my $sel  = sub { { type => 'selection', store => 1 } };
my $date = sub { { type => 'date', store => 1 } };
my $m2o  = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
my $m2m  = sub ($rel) { { type => 'many2many', relation => $rel, store => 1 } };
my $o2m  = sub ($rel, $back) { { type => 'one2many', relation => $rel, relation_field => $back, store => 1 } };

sub extra_fields ($series) {
    return {
        'account.bank.statement.line' => {
            date => $date->(), narration => $c->(), ref => $c->(), partner_name => $c->(), account_number => $c->(), transaction_type => $c->(),
            currency_id => $m2o->('res.currency'), foreign_currency_id => $m2o->('res.currency'), reconcile_data => $c->(), reconcile_data_info => $c->(),
        },
        'account.move' => { ref => $c->(), date => $date->(), amount_total => $num->() },
        'account.move.line' => {
            tax_ids => $m2m->('account.tax'), tax_line_id => $m2o->('account.tax'), reconcile_model_id => $m2o->('account.reconcile.model'), payment_id => $m2o->('account.payment'),
            date_maturity => $date->(), tax_tag_ids => $m2m->('account.tax'), tax_repartition_line_id => { type => 'integer', store => 1 }, ref => $c->(), journal_id => $m2o->('account.journal'), amount_currency => $num->(), debit => $num->(), credit => $num->(),
        },
        'account.account' => {},
        'account.tax' => { name => $c->(), type_tax_use => $sel->(), amount => $num->(), price_include => $bool->() },
        'res.partner' => { category_id => $m2m->('res.partner.category') },
        'res.partner.category' => { name => $c->() },
        'ir.module.module' => { latest_version => $c->(), installed_version => $c->() },
        'account.reconcile.model' => {
            name => $c->(), rule_type => $sel->(), auto_reconcile => $bool->(), to_check => $bool->(), matching_order => $sel->(), match_journal_ids => $m2m->('account.journal'),
            match_nature => $sel->(), match_amount => $sel->(), match_amount_min => $num->(), match_amount_max => $num->(), match_label => $sel->(), match_label_param => $c->(),
            match_note => $sel->(), match_note_param => $c->(), match_transaction_type => $sel->(), match_transaction_type_param => $c->(), match_partner => $bool->(),
            match_partner_ids => $m2m->('res.partner'), match_partner_category_ids => $m2m->('res.partner.category'), match_same_currency => $bool->(), past_months_limit => { type => 'integer', store => 1 },
            allow_payment_tolerance => $bool->(), payment_tolerance_type => $sel->(), payment_tolerance_param => $num->(), match_text_location_label => $bool->(),
            match_text_location_note => $bool->(), match_text_location_reference => $bool->(), sequence => { type => 'integer', store => 1 }, company_id => $m2o->('res.company'),
            line_ids => $o2m->( 'account.reconcile.model.line', 'model_id' ), partner_mapping_line_ids => $o2m->( 'account.reconcile.model.partner.mapping', 'model_id' ),
            ( $series == 18 ? ( counterpart_type => $sel->() ) : () ),
        },
        'account.reconcile.model.line' => {
            model_id => $m2o->('account.reconcile.model'), sequence => { type => 'integer', store => 1 }, account_id => $m2o->('account.account'), label => $c->(),
            amount_type => $sel->(), amount_string => $c->(), tax_ids => $m2m->('account.tax'), force_tax_included => $bool->(), analytic_distribution => { type => 'json', store => 1 },
        },
        'account.reconcile.model.partner.mapping' => { model_id => $m2o->('account.reconcile.model'), partner_id => $m2o->('res.partner'), payment_ref_regex => $c->(), narration_regex => $c->() },
    };
}

sub uniq_ids (@l) { my %s; return grep { !$s{$_}++ } @l }
sub _cents ($x) { return int( ( ( $x // 0 ) * 100 ) + ( ( $x // 0 ) < 0 ? -0.5 : 0.5 ) ) }

sub world ($class, %o) {
    my $series = $o{series} // 16;
    my ( $fake, $fx ) = Odoo::Test::ReconFixture->fake( series => $series, extra_fields => extra_fields($series) );
    my $w = bless { fake => $fake, fx => $fx, series => $series, n => 0, oca => $o{oca} ? 1 : 0 }, $class;
    my $ins = sub ($model, $vals) { $fake->insert( $model, $vals ) };
    $w->{acct} = {
        receivable => $fx->{receivable}, payable => $ins->( 'account.account', { code => '211000', name => '211000 Account Payable', reconcile => 1, account_type => 'liability_payable' } ),
        charges => $ins->( 'account.account', { code => '628000', name => '628000 Bank charges', reconcile => 0, account_type => 'expense' } ),
        rent    => $ins->( 'account.account', { code => '613000', name => '613000 Rent', reconcile => 0, account_type => 'expense' } ),
        sundry  => $ins->( 'account.account', { code => '659000', name => '659000 Sundry', reconcile => 0, account_type => 'expense' } ),
        clearing => $ins->( 'account.account', { code => '499000', name => '499000 Card clearing', reconcile => 0, account_type => 'asset_current' } ),
        bank => $fx->{bank}, suspense => $fx->{suspense},
    };
    $w->{journal} = $fx->{journal};
    $w->{journal2} = $ins->( 'account.journal', { name => 'Bank 2', default_account_id => $ins->( 'account.account', { code => '101500', name => '101500 Bank 2', reconcile => 0, account_type => 'asset_cash' } ), suspense_account_id => $fx->{suspense} } );
    $w->{a} = $fx->{partner};
    $w->{b} = $ins->( 'res.partner', { name => 'Brook & Sons', email => 'b@example.invalid' } );
    $w->{c} = $ins->( 'res.partner', { name => 'Carter Supplies', email => 'c@example.invalid' } );
    $w->{acct}{vat} = $ins->( 'account.account', { code => '411000', name => '411000 VAT recoverable', reconcile => 0, account_type => 'asset_current' } );
    $w->{tax} = $ins->( 'account.tax', { name => 'VAT 20%', type_tax_use => 'purchase', amount => 20, price_include => 0 } );
    $w->{tax2} = $ins->( 'account.tax', { name => 'Levy 5%', type_tax_use => 'purchase', amount => 5, price_include => 0 } );
    $ins->( 'ir.module.module', { name => 'account', state => 'installed' } );
    $ins->( 'ir.module.module', { name => 'account_reconcile_oca', state => 'installed', latest_version => '16.0.2.5.1', installed_version => '16.0.2.5.1' } ) if $w->{oca};
    $w->_methods;
    return $w;
}

sub fake ($w) { $w->{fake} }
sub fx ($w)   { $w->{fx} }
sub data ($w, $model) { $w->{fake}{data}{$model} }
sub rec ($w, $model, $id) { $w->{fake}{data}{$model}{$id} }
sub log ($w) { $w->{fx}{log} }

# ---- builders ----------------------------------------------------------------------------------------------------

sub _item ($w, %o) {
    my $fx = $w->{fx};
    my $b = $o{balance};
    return $w->{fake}->insert( 'account.move.line', {
        move_id => $o{move}, account_id => $o{account}, partner_id => $o{partner} // 0, parent_state => $o{state} // 'posted', reconciled => 0,
        amount_residual => $o{residual} // $b, amount_residual_currency => $o{residual} // $b, balance => $b, debit => $b > 0 ? $b : 0, credit => $b < 0 ? -$b : 0,
        amount_currency => $b, currency_id => $o{currency} // $fx->{eur}, company_id => $fx->{company}, matching_number => 0, full_reconcile_id => 0,
        matched_debit_ids => [], matched_credit_ids => [], name => $o{name} // 'item', date => $o{date} // '2026-09-01', date_maturity => $o{due} // $o{date} // '2026-09-01',
        tax_ids => $o{taxes} // [], tax_line_id => $o{tax_line} // 0, reconcile_model_id => $o{model} // 0, payment_id => $o{payment} // 0, ref => $o{ref} // '', journal_id => $o{journal} // 0,
    } );
}

# an invoice (a posted move of a number, with its receivable or payable item): { move, item }
sub invoice ($w, %o) {
    my $amount = $o{amount} // 115;
    my $account = $o{account} // $w->{acct}{receivable};
    my $mv = $w->{fake}->insert( 'account.move', { name => $o{number} // ( 'INV/2026/' . sprintf( '%04d', ++$w->{n} ) ), state => 'posted', partner_id => $o{partner} // $w->{a},
        move_type => $o{type} // 'out_invoice', ref => $o{ref} // '', date => $o{date} // '2026-09-01', amount_total => abs($amount) } );
    my $item = $w->_item( move => $mv, account => $account, partner => $o{partner} // $w->{a}, balance => $amount, date => $o{date}, due => $o{due}, name => $o{number} // 'invoice', ref => $o{ref},
        currency => $o{currency}, journal => $w->{journal} );
    return { move => $mv, item => $item };
}

# a payment, as the partner's receivable item it leaves (a credit) and its number
sub payment ($w, %o) {
    my $pay = $w->{fake}->insert( 'account.payment', { name => $o{number} // 'PAY/2026/0001', amount => $o{amount}, state => 'posted' } );
    my $mv = $w->{fake}->insert( 'account.move', { name => $o{number} // 'PAY/2026/0001', state => 'posted', partner_id => $o{partner} // $w->{a}, move_type => 'entry', date => $o{date} // '2026-09-02', amount_total => $o{amount} } );
    my $item = $w->_item( move => $mv, account => $o{account} // $w->{acct}{receivable}, partner => $o{partner} // $w->{a}, balance => -$o{amount}, date => $o{date} // '2026-09-02', name => 'payment', payment => $pay );
    return { move => $mv, item => $item, payment => $pay };
}

# an unreconciled bank statement line: the entry with its liquidity and suspense items. Options: label amount date partner journal note ref type
sub st ($w, %o) {
    my $fx = $w->{fx};
    my $j = $o{journal} // $w->{journal};
    my $jr = $w->rec( 'account.journal', $j );
    my $amount = $o{amount};
    my $date = $o{date} // '2026-09-05';
    my $n = ++$w->{stn};
    my $mv = $w->{fake}->insert( 'account.move', { name => sprintf( 'BNK1/2026/%05d', $n ), state => 'posted', partner_id => $o{partner} // 0, move_type => 'entry', date => $date, ref => $o{ref} // '', amount_total => abs($amount) } );
    $w->_item( move => $mv, account => $jr->{default_account_id}, partner => $o{partner}, balance => $amount, residual => 0, date => $date, name => $o{label}, journal => $j );
    $w->_item( move => $mv, account => $jr->{suspense_account_id}, partner => 0, balance => -$amount, date => $date, name => $o{label}, journal => $j );
    my $id = $w->{fake}->insert( 'account.bank.statement.line', {
        move_id => $mv, is_reconciled => 0, amount => $amount, amount_residual => -$amount, payment_ref => $o{label}, partner_id => $o{partner} // 0, journal_id => $j, payment_ids => [],
        date => $date, narration => $o{note} // '', ref => $o{ref} // '', partner_name => $o{partner_name} // '', account_number => $o{account_number} // '', transaction_type => $o{type} // '',
        currency_id => $fx->{eur}, foreign_currency_id => 0, ( $w->{series} == 16 ? ( to_check => $o{to_check} ? 1 : 0 ) : ( checked => $o{to_check} ? 0 : 1 ) ),
    } );
    return $id;
}

# the entry's items of a statement line
sub entry ($w, $st) {
    my $mv = $w->rec( 'account.bank.statement.line', $st )->{move_id};
    return [ map { $w->rec( 'account.move.line', $_ ) } grep { ( $w->rec( 'account.move.line', $_ )->{move_id} // 0 ) == $mv } @{ $w->{fake}->all_ids('account.move.line') } ];
}

sub _suspense ($w, $st) {
    my $s = $w->rec( 'account.bank.statement.line', $st );
    my $jr = $w->rec( 'account.journal', $s->{journal_id} );
    return grep { $_->{account_id} == $jr->{suspense_account_id} } @{ $w->entry($st) };
}

# recompute the statement line's residual and flag from its entry, as Odoo does
sub _refresh ($w, $st) {
    my $s = $w->rec( 'account.bank.statement.line', $st );
    my @sus = $w->_suspense($st);
    my $sum = 0;
    $sum += $_->{amount_residual} for @sus;
    $s->{amount_residual} = $sum;
    $s->{is_reconciled} = !@sus || abs($sum) < 5e-3 ? 1 : 0;
    return;
}

# a statement line reconciled as history: its suspense item replaced by counterparts. Each counterpart: { account, name, partner, taxes, model, against, balance }
# (against: a journal item to reconcile it with; balance defaults to the whole line)
sub done ($w, $st, $cps) {
    my $s = $w->rec( 'account.bank.statement.line', $st );
    my ($sus) = $w->_suspense($st);
    delete $w->data('account.move.line')->{ $sus->{id} } if $sus;
    my $total = 0;
    my @made;
    for my $i ( 0 .. $#$cps ) {
        my $cp = $cps->[$i];
        my $bal = $cp->{balance} // ( @$cps == 1 ? -$s->{amount} : die "done: a balance for each of several counterparts\n" );
        my $item = $w->_item( move => $s->{move_id}, account => $cp->{account} // $w->{acct}{receivable}, partner => exists $cp->{partner} ? $cp->{partner} : $s->{partner_id}, balance => $bal, name => $cp->{name} // $s->{payment_ref},
            date => $s->{date}, taxes => $cp->{taxes}, model => $cp->{model}, tax_line => $cp->{tax_line}, journal => $s->{journal_id} );
        push @made, $item;
        if ( $cp->{against} ) { $w->{fake}{methods}{'account.move.line.reconcile'}->( $w->{fake}, [ [ $item, $cp->{against} ] ], {} ) }
    }
    $w->_refresh($st);
    return \@made;
}

# a reconciliation model: { name, rule_type, match_*, lines => [ { account, label, type, amount, taxes } ] }
sub model ($w, %o) {
    my $lines = delete $o{lines} // [];
    my $mid = $w->{fake}->insert( 'account.reconcile.model', {
        rule_type => 'writeoff_suggestion', auto_reconcile => 0, match_nature => 'both', match_journal_ids => [], match_partner_ids => [], match_partner_category_ids => [], match_partner => 0, to_check => 0,
        matching_order => 'old_first', sequence => 10, company_id => $w->{fx}{company}, %o,
    } );
    my $i = 0;
    $w->{fake}->insert( 'account.reconcile.model.line', { model_id => $mid, sequence => ++$i, account_id => $_->{account}, label => $_->{label} // '', amount_type => $_->{type} // 'percentage', amount_string => $_->{amount} // '100',
        tax_ids => $_->{taxes} // [], force_tax_included => $_->{force} ? 1 : 0 } ) for @$lines;
    my $m = $w->rec( 'account.reconcile.model', $mid );
    $m->{line_ids} = [ sort { $a <=> $b } grep { ( $w->rec( 'account.reconcile.model.line', $_ )->{model_id} // 0 ) == $mid } @{ $w->{fake}->all_ids('account.reconcile.model.line') } ];
    return $mid;
}

# ---- the calls recon.apply makes on an entry -----------------------------------------------------------------------

sub _methods ($w) {
    my $fake = $w->{fake};
    my $m    = $fake->{methods};
    my $log  = $w->{fx}{log};
    my $logit = sub ($model, $meth, $ids) { push @$log, "$model.$meth(" . join( ',', ref $ids ? @$ids : () ) . ')' };
    my $series = $w->{series};

    $m->{'account.move.button_draft'} = sub ( $fk, $args, $kw ) {
        $logit->( 'account.move', 'button_draft', $args->[0] );
        for my $id ( @{ $args->[0] } ) {
            my $mv = $fk->{data}{'account.move'}{$id} or Odoo::Test::ReconFixture::_fault( 'MissingError', "move $id gone" );
            Odoo::Test::ReconFixture::_fault( 'UserError', 'You cannot reset to draft a journal entry with reconciled items' ) if grep { $_->{reconciled} } grep { ( $_->{move_id} // 0 ) == $id } values %{ $fk->{data}{'account.move.line'} };
            $mv->{state} = 'draft';
            $_->{parent_state} = 'draft' for grep { ( $_->{move_id} // 0 ) == $id } values %{ $fk->{data}{'account.move.line'} };
        }
        return JSON::PP::true;
    };
    $m->{'account.move.action_post'} = sub ( $fk, $args, $kw ) {
        $logit->( 'account.move', 'action_post', $args->[0] );
        for my $id ( @{ $args->[0] } ) {
            my $mv = $fk->{data}{'account.move'}{$id} or Odoo::Test::ReconFixture::_fault( 'MissingError', "move $id gone" );
            my @lines = grep { ( $_->{move_id} // 0 ) == $id } values %{ $fk->{data}{'account.move.line'} };
            my $sum = 0;
            $sum += $_->{balance} for @lines;
            Odoo::Test::ReconFixture::_fault( 'UserError', 'Cannot create unbalanced journal entry.' ) if abs($sum) > 5e-3;
            $mv->{state} = 'posted';
            $_->{parent_state} = 'posted' for @lines;
            my ($st) = grep { ( $fk->{data}{'account.bank.statement.line'}{$_}{move_id} // 0 ) == $id } @{ $fk->all_ids('account.bank.statement.line') };
            $w->_refresh($st) if $st;
        }
        return JSON::PP::true;
    };
    my $orig_write = $m->{'account.move.write'};
    $m->{'account.move.write'} = sub ( $fk, $args, $kw ) {
        my ( $ids, $vals ) = @$args;
        $logit->( 'account.move', 'write', $ids );
        my %rest = %$vals;
        my $cmds = delete $rest{line_ids};
        for my $id (@$ids) {
            my $mv = $fk->{data}{'account.move'}{$id} or Odoo::Test::ReconFixture::_fault( 'MissingError', "move $id gone" );
            Odoo::Test::ReconFixture::_fault( 'UserError', 'You cannot modify the following readonly fields on a posted move: line_ids' ) if $cmds && $mv->{state} eq 'posted';
            $fk->_assign( 'account.move', $mv, \%rest ) if %rest;
            for my $cmd ( @{ $cmds // [] } ) {
                my ( $op, $lid, $v ) = @$cmd;
                if ( $op == 2 ) { delete $fk->{data}{'account.move.line'}{$lid} }
                elsif ( $op == 1 ) {
                    my $l = $fk->{data}{'account.move.line'}{$lid} or Odoo::Test::ReconFixture::_fault( 'MissingError', "item $lid gone" );
                    my %u = %$v;
                    if ( exists $u{debit} || exists $u{credit} ) {
                        my $b = ( $u{debit} // 0 ) - ( $u{credit} // 0 );
                        @$l{qw(balance debit credit amount_currency amount_residual amount_residual_currency)} = ( $b, $u{debit} // 0, $u{credit} // 0, $b, $b, $b );
                        delete @u{qw(debit credit)};
                    }
                    $fk->_assign( 'account.move.line', $l, \%u ) if %u;
                }
                elsif ( $op == 0 ) {
                    my %u = %$v;
                    for my $f (qw(tax_ids tax_tag_ids)) { $u{$f} = $u{$f}[0][2] if ref $u{$f} eq 'ARRAY' && ref $u{$f}[0] eq 'ARRAY' }
                    my $b = ( delete $u{debit} // 0 ) - ( delete $u{credit} // 0 );
                    my $acct = $fk->{data}{'account.account'}{ $u{account_id} };
                    my $res = $acct && $acct->{reconcile} ? $b : 0;
                    $fk->insert( 'account.move.line', { tax_ids => [], tax_tag_ids => [], %u, move_id => $id, parent_state => $mv->{state}, reconciled => 0, balance => $b, debit => $b > 0 ? $b : 0, credit => $b < 0 ? -$b : 0, amount_currency => $b,
                        amount_residual => $res, amount_residual_currency => $res, currency_id => $w->{fx}{eur}, company_id => $w->{fx}{company}, matching_number => 0, full_reconcile_id => 0,
                        matched_debit_ids => [], matched_credit_ids => [], date => $mv->{date}, tax_line_id => 0, payment_id => 0, reconcile_model_id => $u{reconcile_model_id} // 0 } );
                }
            }
        }
        return JSON::PP::true;
    };

    # account.tax compute_all: percent taxes, a price-included amount when the context says force_price_include (one tax)
    $m->{'account.tax.compute_all'} = sub ( $fk, $args, $kw ) {
        my ( $ids, $price ) = @$args;
        push @$log, 'account.tax.compute_all(' . join( ',', @$ids ) . ')';
        my $force = $kw->{context} && $kw->{context}{force_price_include};
        my @out;
        my $base = $price;
        if ($force) { my $r = $fk->{data}{'account.tax'}{ $ids->[0] }{amount}; $base = sprintf( '%.2f', $price / ( 1 + $r / 100 ) ) }
        for my $tid (@$ids) {
            my $t = $fk->{data}{'account.tax'}{$tid};
            my $amt = $force ? sprintf( '%.2f', $price - $base ) : sprintf( '%.2f', $price * $t->{amount} / 100 );
            push @out, { id => $tid, name => $t->{name}, amount => 0 + $amt, base => 0 + $base, account_id => $w->{acct}{vat}, tax_repartition_line_id => 70 + $tid, tag_ids => [], tax_ids => [], group => undef, price_include => 0, sequence => 1 };
        }
        return { taxes => \@out, base_tags => [], total_excluded => 0 + $base, total_included => 0 + $base + ( $force ? 0 : 0 ) };
    };

    # a line made or removed on its own shows in its model's one2many, as Odoo keeps it
    for my $child ( [ 'account.reconcile.model.line', 'line_ids' ], [ 'account.reconcile.model.partner.mapping', 'partner_mapping_line_ids' ] ) {
        my ( $cm, $field ) = @$child;
        $m->{"$cm.create"} = sub ( $fk, $args, $kw ) {
            my $ids = ref $args->[0] eq 'ARRAY' ? [ map { $fk->_create( $cm, $_ ) } @{ $args->[0] } ] : [ $fk->_create( $cm, $args->[0] ) ];
            for my $cid (@$ids) {
                my $mid = $fk->{data}{$cm}{$cid}{model_id} or next;
                my $parent = $fk->{data}{'account.reconcile.model'}{$mid} or next;
                $parent->{$field} = [ sort { $a <=> $b } uniq_ids( @{ $parent->{$field} // [] }, $cid ) ];
            }
            return ref $args->[0] eq 'ARRAY' ? $ids : $ids->[0];
        };
        $m->{"$cm.unlink"} = sub ( $fk, $args, $kw ) {
            for my $cid ( @{ $args->[0] } ) {
                my $r = $fk->{data}{$cm}{$cid} or next;
                my $parent = $fk->{data}{'account.reconcile.model'}{ $r->{model_id} // 0 };
                $parent->{$field} = [ grep { $_ != $cid } @{ $parent->{$field} } ] if $parent;
                delete $fk->{data}{$cm}{$cid};
            }
            return JSON::PP::true;
        };
    }

    # OCA account_reconcile_oca (16): the data a line is reconciled with, and its reconcile and unreconcile paths
    $m->{'account.bank.statement.line.write'} = sub ( $fk, $args, $kw ) {
        my ( $ids, $vals ) = @$args;
        $logit->( 'account.bank.statement.line', 'write', $ids );
        my %v = %$vals;
        my $info = delete $v{reconcile_data_info};
        for my $id (@$ids) {
            my $r = $fk->{data}{'account.bank.statement.line'}{$id} or Odoo::Test::ReconFixture::_fault( 'MissingError', "line $id gone" );
            $r->{reconcile_data} = JSON::PP->new->canonical->encode($info) if defined $info;
            $fk->_assign( 'account.bank.statement.line', $r, \%v ) if %v;
        }
        return JSON::PP::true;
    };
    $m->{'account.bank.statement.line.reconcile_bank_line'} = sub ( $fk, $args, $kw ) {
        $logit->( 'account.bank.statement.line', 'reconcile_bank_line', $args->[0] );
        Odoo::Test::ReconFixture::_fault( 'AttributeError', "'account.bank.statement.line' object has no attribute 'reconcile_bank_line'" ) if !$w->{oca};
        for my $id ( @{ $args->[0] } ) {
            my $st = $fk->{data}{'account.bank.statement.line'}{$id};
            my $info = JSON::PP->new->decode( $st->{reconcile_data} || '{"data":[]}' );
            my ($sus) = $w->_suspense($id);
            delete $fk->{data}{'account.move.line'}{ $sus->{id} } if $sus;
            my @pairs;
            for my $d ( @{ $info->{data} } ) {
                next if $d->{kind} eq 'liquidity';
                my $b = ( $d->{debit} // 0 ) - ( $d->{credit} // 0 );
                my $acct = $fk->{data}{'account.account'}{ $d->{account_id}[0] };
                my $res = $acct && $acct->{reconcile} ? $b : 0;
                my $pid = ref $d->{partner_id} eq 'ARRAY' ? $d->{partner_id}[0] : 0;
                my $item = $w->_item( move => $st->{move_id}, account => $d->{account_id}[0], partner => $pid, balance => $b, residual => $res, name => $d->{name}, date => $st->{date},
                    model => $d->{reconcile_model_id}, journal => $st->{journal_id}, taxes => ( ref $d->{tax_ids} eq 'ARRAY' && @{ $d->{tax_ids} } ? $d->{tax_ids}[0][2] : [] ) );
                $fk->{data}{'account.move.line'}{$item}{tax_repartition_line_id} = $d->{tax_repartition_line_id} if $d->{tax_repartition_line_id};
                push @pairs, [ $item, @{ $d->{counterpart_line_ids} } ] if @{ $d->{counterpart_line_ids} // [] };
            }
            $st->{reconcile_data} = 0;
            $fk->{methods}{'account.move.line.reconcile'}->( $fk, [$_], {} ) for @pairs;
            $w->_refresh($id);
        }
        return undef;
    };
    $m->{'account.bank.statement.line.unreconcile_bank_line'} = sub ( $fk, $args, $kw ) {
        $logit->( 'account.bank.statement.line', 'unreconcile_bank_line', $args->[0] );
        Odoo::Test::ReconFixture::_fault( 'AttributeError', "'account.bank.statement.line' object has no attribute 'unreconcile_bank_line'" ) if !$w->{oca};
        return $fk->{methods}{'account.bank.statement.line.action_undo_reconciliation'}->( $fk, $args, $kw );
    };
    my $undo = $m->{'account.bank.statement.line.action_undo_reconciliation'};
    $m->{'account.bank.statement.line.action_undo_reconciliation'} = sub ( $fk, $args, $kw ) {
        my $r = $undo->( $fk, $args, $kw );
        $w->_refresh($_) for @{ $args->[0] };
        return $r;
    };
    return;
}

1;
