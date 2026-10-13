---
title: "Odoo as a headless ERP"
subtitle: "Four business flows driven from Perl through the mapper, proven on Odoo 16 and 19"
brand: plain
---

# Purpose

An application in front of Odoo - a website, a portal, a field app - that never shows Odoo's own screens. The application captures the event (a card, a basket, a receipt, an address change) and Odoo keeps the books. Four flows were built and run on 13 October 2026 against the local Odoo 16 and 19 instances with crm, sale_management, account, hr_expense, contacts and portal installed; `t/95-usecases.t` is the executable record (7 of 7 on each series). Code below is from that test, trimmed.

::: widebox
Odoo's public paths - the models' own methods, its wizards, its chatter - are reachable over RPC and behave as the screens do. Where Odoo differs by series, the mapper reads `fields_get` and the application branches on what is there, not on a version number.
:::

# Setting up

```perl
my $odoo = Odoo::Client->new(
    url => $conf{url}, db => $conf{db}, login => $conf{login},
    api_key_file => $conf{api_key_file}, ssl_ca_file => $conf{ssl_ca_file},
);
```

A fresh database has no chart of accounts, and invoicing needs one. On 17+ it is a template to load (`account.chart.template.try_loading('generic_coa', company => $id)`); on 16 the generic chart is a module (`l10n_generic_coa`) whose installation loads the chart. `core.configure` with `company: { chart: generic }` does either; the test does it inline to show the branch.

# CRM: a lead from an event, with the business card

```perl
my $lead = $odoo->model('crm.lead');
my $id = $lead->create( {
    name => 'Met at the Open Digital event', type => 'lead',
    contact_name => 'Alex Cardholder', partner_name => 'Cardholder Ltd',
    email_from => 'alex@cardholder.example', phone => '+44 20 7946 0000',
    description => '<p>Interested in the timesheet module; follow up next week.</p>',
} );
$odoo->model('ir.attachment')->create( {
    name => 'business-card.png', datas => $png_base64, mimetype => 'image/png',
    res_model => 'crm.lead', res_id => $id,
} );
$lead->call( 'message_post', [$id],
    body => 'Card scanned at the stand; qualify by Friday.',
    message_type => 'comment', subtype_xmlid => 'mail.mt_note' );
```

The scanned card is an `ir.attachment` on the lead (Odoo counts it and shows it on the form); the follow-up is an internal note on the chatter. The back office sees a lead in the pipeline; converting it to an opportunity is Odoo's own step. Loading many such leads with matching and holds is `crm.import` (see the CRM note).

The card does not have to be a bare `create`: `core.attach` puts a file on any record named by id or by a key (`{"model":"crm.lead","record":42,"file":"business-card.png"}`), planning the path and checksum instead of the bytes, refusing a file that changed before apply, and reading back size and checksum; `crm.attach` is the same for a selected lead, and `core.fetch` writes a record's attachments back out as 0600 files.

# E-commerce: basket to paid order

```perl
my $so = $odoo->model('sale.order');
my $id = $so->create( {
    partner_id => $customer_id,
    order_line => [ x2m_create( { product_id => $widget, product_uom_qty => 2 } ) ],
} );
$so->write( $id, { order_line => [ x2m_create( { product_id => $setup, product_uom_qty => 1 } ) ] } );
$so->call( 'action_confirm', [$id] );                    # the order is placed

my $ctx = { active_model => 'sale.order', active_ids => [$id], active_id => $id };
my $wiz = $odoo->model('sale.advance.payment.inv');
my $wid = $wiz->create( { advance_payment_method => 'delivered',
    sale_order_ids => [ x2m_set( [$id] ) ] }, context => $ctx );
$wiz->call( 'create_invoices', [$wid], context => $ctx );
my ($inv) = @{ $odoo->model('account.move')->search_read(
    [ [ 'invoice_origin', '=', $so->read_one( $id, ['name'] )->{name} ] ], ['id'] ) };
$odoo->model('account.move')->call( 'action_post', [ $inv->{id} ] );

my $pay = { active_model => 'account.move', active_ids => [ $inv->{id} ] };
my $reg = $odoo->model('account.payment.register');
my $rid = $reg->create( {}, context => $pay );
$reg->call( 'action_create_payments', [$rid], context => $pay );
```

basket
: a draft quotation; lines are added and removed with the x2many commands (`x2m_create`, `x2m_delete`); `amount_total` is Odoo's.

order
: `action_confirm`; the state is `sale`.

invoice
: through Odoo's own wizard (`sale.advance.payment.inv` + `create_invoices`), the public path; `_create_invoices` is private and is not called.

payment
: the application records what its payment provider confirmed, through the register wizard; the invoice reads back `paid` or `in_payment`.

Both series ran this to `paid`.

# Expenses: a receipt photo to a submitted expense

```perl
my $ex = $odoo->model('hr.expense');
my $ef = $ex->fields;
my %amount = $ef->{total_amount_currency} ? ( total_amount_currency => 42.5 ) : ( total_amount => 42.5 );
my $xid = $ex->create( { name => 'Taxi to the event', product_id => $category,
    employee_id => $employee, %amount, ( $ef->{quantity} ? ( quantity => 1 ) : () ) } );
$odoo->model('ir.attachment')->create( { name => 'receipt.png', datas => $png_base64,
    mimetype => 'image/png', res_model => 'hr.expense', res_id => $xid } );

if ( eval { $odoo->model('hr.expense.sheet')->fields; 1 } ) {       # to 18: a report
    my $sheet = $odoo->model('hr.expense.sheet');
    my $sid = $sheet->create( { name => 'October', employee_id => $employee,
        expense_line_ids => [ x2m_set( [$xid] ) ] } );
    $sheet->call( 'action_submit_sheet', [$sid] );
}
else {                                                              # 19: the expense itself
    $ex->call( 'action_submit', [$xid] );
}
```

The amount field and the submit path differ by series; the application asks `fields` and whether the sheet model exists. On 19 the result is in `approval_state`, and an approver submitting their own expense is approved at once.

# Portal: a customer maintains their own details

```perl
my $t = Odoo::Transport::Session->new( url => $url, ssl_ca_file => $ca );
my $identity = $t->authenticate( $db, $login, $password );        # once
my $me = Odoo::Client->new( url => $url, db => $db,
    transport => Odoo::Transport::Session->new( url => $url, session => $t->session_id ) );

$me->model('res.partner')->read_one( $identity->{partner_id}, [ 'name', 'street' ] );   # theirs: allowed
$me->model('res.partner')->write( $identity->{partner_id}, { street => '22 Portal Street' } );  # REFUSED (access)
```

A portal user signs in over the web session and is attributed every call. Reading their own contact works; writing it over RPC is refused on 16 and 19 alike - Odoo's portal lets a person edit their address through its own controller, which checks ownership and writes with elevated rights. The headless application does the same:

```perl
die 'not yours' if $requested_partner != $me->session_identity->{partner_id};
$service->model('res.partner')->write( $requested_partner, { street => '22 Portal Street' } );
```

`$service` is the application's own connection. The person then reads the new address back over their session. They cannot read the pipeline (`crm.lead` is refused), and what they see of other partners is what the portal rules give. `$t->destroy` signs them out.

A portal user whose sign-in is refused is one of two cases the application should tell apart. A wrong password is category `credential`. An account with two-factor authentication on is accepted by Odoo and given no session: `$err->is_no_session` is true and the category is `second_factor`, so the application can say that this account needs a second factor that a password sign-in cannot give, without reading the message (live on 16, 18 and 19, 2026-10-13). For presentation the application may also ask `$me->session_groups_report`: for a portal user Odoo refuses the read of the group names on 16, 18 and 19, and the answer is the empty list with `groups_readable` 0, not a fault.

The portal user itself is made by `core.user` rather than by hand: `{"action":"create","kind":"portal","login":"cara@client.example","partner":"ref=C001"}` goes through Odoo's portal wizard (`portal.wizard.user.action_grant_access`), so Odoo's invitation rules apply and its invitation email is sent, and `{"action":"password","password_file":...}` sets the password from a 0600 file without the value reaching the plan or the journal (`t/35-core-user-live.t` runs the sign-in above on 16, 18 and 19).

A web session needs the password: Odoo refuses an API key at `/web/session/authenticate` on both series. A key minted as the user does authenticate over RPC - the service connection's way in.

# Series differences met

```datatable
columns: Where | 16 | 19
widths: 4cm | X | X
bold: 1
---
Chart of accounts | module `l10n_generic_coa` loads it | `account.chart.template.try_loading('generic_coa')`
Product kind | `detailed_type` on `product.product` | `type`
Expense amount | `total_amount` | `total_amount_currency`
Expense submit | `hr.expense.sheet` + `action_submit_sheet` | `hr.expense.action_submit`; `approval_state`
`copy` return | one id | a list of ids (`Model->copy` normalises)
html written as text | verbatim | wrapped in `<p>`
```

Every row is `live` in MAPPER-SPEC section 9 with its date.
