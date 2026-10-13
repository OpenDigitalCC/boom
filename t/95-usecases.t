use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use MIME::Base64 qw(encode_base64);
use JSON::PP ();

# Headless-ERP use cases, live, on a disposable Odoo with the crm, sale,
# account, hr_expense, contacts and portal modules installed. Every
# record is created here, through the mapper (and through the session
# transport where a person is involved). Needs `usecases = 1` in the
# live config so it never runs against a real instance by accident.

my $conf_path = $ENV{ODOO_OOM_TEST_CONF} // 'tmp/live-test.conf';
plan skip_all => "no live config at $conf_path" if !-r $conf_path;
my %conf;
{
    open my $fh, '<', $conf_path or plan skip_all => "cannot read $conf_path: $!";
    while ( my $line = <$fh> ) {
        chomp $line;
        next if $line =~ /^\s*(#|\z)/;
        my ( $k, $v ) = split /\s*=\s*/, $line, 2;
        $conf{$k} = $v;
    }
    close $fh;
}
plan skip_all => 'config does not set usecases = 1' if ( $conf{usecases} // '' ) ne '1';
plan skip_all => 'config does not set allow_writes = 1' if ( $conf{allow_writes} // '' ) ne '1';

use Odoo::Client;
use Odoo::Commands qw(:all);
use Odoo::Transport::Session;
use Odoo::Error;

my %http = ( url => $conf{url}, ssl_ca_file => $conf{ssl_ca_file} );
my $odoo = Odoo::Client->new( %http, db => $conf{db}, login => $conf{login},
    api_key_file => $conf{api_key_file}, transport => $conf{transport} // 'jsonrpc', retries => [0] );

my $stamp = 'oom-usecase-' . time;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($err) { ref $err && $err->isa('Odoo::Error') ? ( $err->fault_category // $err->kind ) . ': ' . $err->message : "$err" }

# a 1x1 PNG, as a scanned business card or receipt would arrive
my $png_b64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

# xmlid -> id, the way a consumer finds a group or a product category
sub xmlid ($module, $name) {
    my $r = $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', $module ], [ 'name', '=', $name ] ], ['res_id'], limit => 1 );
    return $r->[0]{res_id};
}

# find or create, so re-runs reuse their seed
sub ensure ($model, $domain, $vals) {
    my $m = $odoo->model($model);
    my $found = $m->search( $domain, limit => 1 );
    return $found->[0] if @$found;
    return $m->create($vals);
}

ok( $odoo->uid, "signed in as $conf{login} on " . $odoo->version->{server_version} );
my $series = $odoo->server_series;

# --- modules present? ----------------------------------------------------------
{
    my $mods = $odoo->model('ir.module.module')->search_read(
        [ [ 'name', 'in', [qw(crm sale_management account hr_expense contacts portal)] ], [ 'state', '=', 'installed' ] ], ['name'] );
    my %have = map { $_->{name} => 1 } @$mods;
    my @missing = grep { !$have{$_} } qw(crm sale_management account hr_expense contacts portal);
    plan skip_all => "modules not installed on the target: @missing" if @missing;
    pass('crm, sale_management, account, hr_expense, contacts, portal installed');
}

# --- seed: company chart, products, a customer --------------------------------------
my ( $product_id, $service_id, $customer_id );
subtest 'seed data through the mapper' => sub {
    my $company = $odoo->model('res.company');
    my $cfields = $company->fields;
    # 17+: res.company.chart_template (a code); 16: chart_template_id (a record)
    my $cf      = $cfields->{chart_template} ? 'chart_template' : 'chart_template_id';
    my $me      = $company->read_one( $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0], [ 'name', $cf ] );
    ok( $me->{name}, "company: $me->{name}" );
    if ( !$me->{$cf} ) {
        # a fresh database has no chart of accounts; invoicing needs one
        my $err;
        if ( $cf eq 'chart_template' ) {
            $err = caught { $odoo->model('account.chart.template')->call( 'try_loading', ['generic_coa'], company => $me->{id}, install_demo => JSON::PP::false ) };
        }
        else {
            my $tid = xmlid( 'l10n_generic_coa', 'configurable_chart_template' );
            if ( !$tid ) {
                # the generic chart is a module on 16: enable it over RPC
                # (the registry reloads), as a deployment would
                my $mod = $odoo->model('ir.module.module')->search( [ [ 'name', '=', 'l10n_generic_coa' ] ], limit => 1 );
                $err = caught { $odoo->model('ir.module.module')->call( 'button_immediate_install', [$mod] ) } if @$mod;
                ok( !$err && @$mod, 'l10n_generic_coa installed over RPC' ) or diag why($err);
                $tid = xmlid( 'l10n_generic_coa', 'configurable_chart_template' );
                # on 16 installing it loads the chart for a company without one
                $me = $company->read_one( $me->{id}, [ 'name', $cf ] );
            }
            $err = $me->{$cf} ? undef
                 : $tid ? caught { $odoo->model('account.chart.template')->call( 'try_loading', [ [$tid] ], company => $me->{id}, install_demo => JSON::PP::false ) }
                 : 'no generic chart template (l10n_generic_coa) on this database';
        }
        ok( !$err, "generic chart of accounts loaded (series $series, via $cf)" ) or diag why($err);
    }
    else { pass('chart of accounts already present') }

    my $pfields = $odoo->model('product.product')->fields;
    my %kind = $pfields->{detailed_type} ? ( detailed_type => 'consu' ) : ( type => 'consu' );
    $product_id = ensure( 'product.product', [ [ 'default_code', '=', 'OOM-WIDGET' ] ],
        { name => 'OOM Widget', default_code => 'OOM-WIDGET', list_price => 25, %kind, sale_ok => JSON::PP::true } );
    ok( $product_id, "product OOM Widget $product_id" );
    $service_id = ensure( 'product.product', [ [ 'default_code', '=', 'OOM-SETUP' ] ],
        { name => 'OOM Setup Service', default_code => 'OOM-SETUP', list_price => 100, ( $pfields->{detailed_type} ? ( detailed_type => 'service' ) : ( type => 'service' ) ), sale_ok => JSON::PP::true } );
    ok( $service_id, "service OOM Setup $service_id" );
    $customer_id = ensure( 'res.partner', [ [ 'email', '=', 'buyer@oom.example' ] ],
        { name => 'OOM Buyer Ltd', email => 'buyer@oom.example', is_company => JSON::PP::true, street => '1 Test Way', city => 'Testville' } );
    ok( $customer_id, "customer $customer_id" );
};

# --- CRM: a lead with a scanned business card ---------------------------------------
subtest 'CRM: new lead from an event, business card attached' => sub {
    my $lead  = $odoo->model('crm.lead');
    my $id    = $lead->create( {
        name         => "$stamp: met at the Open Digital event",
        type         => 'lead',
        contact_name => 'Alex Cardholder',
        partner_name => 'Cardholder Ltd',
        email_from   => "alex\@$stamp.example",
        phone        => '+44 20 7946 0000',
        description  => '<p>Interested in the timesheet module; follow up next week.</p>',
    } );
    like( $id, qr/^\d+$/, "lead $id created" );
    my $att = $odoo->model('ir.attachment')->create( {
        name => 'business-card.png', datas => $png_b64, mimetype => 'image/png',
        res_model => 'crm.lead', res_id => $id,
    } );
    like( $att, qr/^\d+$/, "attachment $att on the lead" );
    my $back = $odoo->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'crm.lead' ], [ 'res_id', '=', $id ] ], [ 'name', 'mimetype', 'file_size' ] );
    is( scalar @$back, 1, 'one attachment on the lead' );
    is( $back->[0]{mimetype}, 'image/png', 'kept as an image' );
    ok( $back->[0]{file_size} > 0, "$back->[0]{file_size} bytes stored" );
    my $rec = $lead->browse($id);
    is( $rec->contact_name, 'Alex Cardholder', 'record accessor reads the lead' );
    # the backoffice sees it in the pipeline as a lead; converting is Odoo's
    ok( $lead->count( [ [ 'email_from', '=', "alex\@$stamp.example" ] ] ) == 1, 'found by email' );
    # a note on the chatter, as an event follow-up would leave
    my $msg = caught { $lead->call( 'message_post', [$id], body => 'Card scanned at the stand; qualify by Friday.', message_type => 'comment', subtype_xmlid => 'mail.mt_note' ) };
    ok( !$msg, 'internal note posted' ) or diag why($msg);
};

# --- e-commerce: basket -> quotation -> order -> invoice -> payment -----------------
subtest 'e-commerce: basket to paid order' => sub {
    my $so = $odoo->model('sale.order');
    my $id = $so->create( {
        partner_id => $customer_id,
        order_line => [ x2m_create( { product_id => $product_id, product_uom_qty => 2 } ) ],
    } );
    like( $id, qr/^\d+$/, "basket (draft quotation) $id" );
    ok( $so->write( $id, { order_line => [ x2m_create( { product_id => $service_id, product_uom_qty => 1 } ) ] } ), 'second item added to the basket' );
    my $q = $so->read_one( $id, [ 'name', 'state', 'amount_total', 'order_line' ] );
    is( $q->{state}, 'draft', "$q->{name} is a draft quotation" );
    is( scalar @{ $q->{order_line} }, 2, 'two lines' );
    cmp_ok( $q->{amount_total}, '>=', 150, "amount $q->{amount_total} (2 x 25 + 100, plus tax if any)" );

    my $err = caught { $so->call( 'action_confirm', [$id] ) };
    ok( !$err, 'order placed (action_confirm)' ) or diag why($err);
    is( $so->read_one( $id, ['state'] )->{state}, 'sale', 'state is sale' );

    # invoicing through Odoo's own wizard (the public path; _create_invoices is private)
    my $wiz = $odoo->model('sale.advance.payment.inv');
    my $wid = eval { $wiz->create( { advance_payment_method => 'delivered', sale_order_ids => [ x2m_set( [$id] ) ] }, context => { active_model => 'sale.order', active_ids => [$id], active_id => $id } ) };
    ok( $wid, 'invoice wizard created' ) or diag why($@);
    $err = caught { $wiz->call( 'create_invoices', [$wid], context => { active_model => 'sale.order', active_ids => [$id], active_id => $id } ) };
    ok( !$err, 'invoice created from the delivered services' ) or diag why($err);
    my $inv = $odoo->model('account.move')->search_read( [ [ 'invoice_origin', '=', $q->{name} ] ], [ 'name', 'state', 'amount_residual', 'payment_state' ] );
  SKIP: {
        skip 'no invoice (consumables invoice on delivery; see diag)', 4 if !@$inv;
        my $i = $inv->[0];
        $err = caught { $odoo->model('account.move')->call( 'action_post', [ $i->{id} ] ) };
        ok( !$err, 'invoice posted' ) or diag why($err);
        # payment: the headless flow records what an external PSP confirmed
        my $reg = $odoo->model('account.payment.register');
        my $ctx = { active_model => 'account.move', active_ids => [ $i->{id} ] };
        my $rid = eval { $reg->create( {}, context => $ctx ) };
        ok( $rid, 'payment register wizard' ) or diag why($@);
        $err = caught { $reg->call( 'action_create_payments', [$rid], context => $ctx ) };
        ok( !$err, 'payment registered' ) or diag why($err);
        my $after = $odoo->model('account.move')->read_one( $i->{id}, [ 'payment_state', 'amount_residual' ] );
        like( $after->{payment_state}, qr/^(paid|in_payment)$/, "invoice $after->{payment_state}" );
    }
};

# --- expenses: a receipt photo straight into an expense ------------------------------
subtest 'expenses: receipt photo to a submitted expense' => sub {
    my $emp = $odoo->model('hr.employee');
    my $eid = ensure( 'hr.employee', [ [ 'user_id', '=', $odoo->uid ] ], { name => 'OOM Employee', user_id => $odoo->uid } );
    ok( $eid, "employee $eid for the signed-in user" );
    my $cat = $odoo->model('product.product')->search( [ [ 'can_be_expensed', '=', JSON::PP::true ] ], limit => 1 );
    ok( @$cat, 'an expense category exists' ) or return;
    my $ex = $odoo->model('hr.expense');
    my $ef = $ex->fields;
    my %amount = $ef->{total_amount_currency} ? ( total_amount_currency => 42.5 ) : ( total_amount => 42.5 );
    my $xid = $ex->create( { name => "$stamp taxi to the event", product_id => $cat->[0], employee_id => $eid, %amount, ( $ef->{quantity} ? ( quantity => 1 ) : () ) } );
    like( $xid, qr/^\d+$/, "expense $xid" );
    my $att = $odoo->model('ir.attachment')->create( { name => 'receipt.png', datas => $png_b64, mimetype => 'image/png', res_model => 'hr.expense', res_id => $xid } );
    ok( $att, "receipt attached ($att)" );
    my $r = $ex->read_one( $xid, [ 'state', 'total_amount', ( $ef->{attachment_number} ? 'attachment_number' : () ) ] );
    is( $r->{attachment_number}, 1, 'one attachment counted by Odoo' ) if exists $r->{attachment_number};
    cmp_ok( $r->{total_amount}, '>', 0, "total $r->{total_amount}" );
    # submit. To 18 an expense travels in a report (hr.expense.sheet);
    # 19 removed the sheet and the expense is submitted itself.
    my $has_sheet = eval { $odoo->model('hr.expense.sheet')->fields; 1 };
    if ($has_sheet) {
        my $sheet = $odoo->model('hr.expense.sheet');
        my $sid = eval { $sheet->create( { name => "$stamp report", employee_id => $eid, expense_line_ids => [ x2m_set( [$xid] ) ] } ) };
        ok( $sid, "expense report $sid (series $series has sheets)" ) or diag why($@);
        if ($sid) {
            my $err = caught { $sheet->call( 'action_submit_sheet', [$sid] ) };
            ok( !$err, 'report submitted' ) or diag why($err);
            is( $sheet->read_one( $sid, ['state'] )->{state}, 'submit', 'report state submit' );
        }
    }
    else {
        my $err = caught { $ex->call( 'action_submit', [$xid] ) };    # 19: action_submit on the expense itself
        ok( !$err, "expense submitted directly (series $series has no expense sheet)" ) or diag why($err);
        # 19 keeps the approval in approval_state; an approver submitting
        # their own expense is auto-validated to approved
        my $st = $ex->read_one( $xid, [ 'state', ( $ef->{approval_state} ? 'approval_state' : () ) ] );
        like( $st->{approval_state} // $st->{state}, qr/^(submitted|approved)$/,
            'expense is submitted (approval ' . ( $st->{approval_state} // $st->{state} ) . ')' );
    }
};

# --- portal: a customer signs in and maintains their own details ---------------------
subtest 'portal self-service over the session transport' => sub {
    my $users = $odoo->model('res.users');
    my $uf    = $users->fields;
    my $gfield = $uf->{group_ids} ? 'group_ids' : 'groups_id';
    my $portal_gid = xmlid( 'base', 'group_portal' );
    ok( $portal_gid, "portal group $portal_gid" ) or return;
    my $login = "portal-$stamp\@oom.example";
    my $pw    = "Pw-$stamp";
    my $pid   = $odoo->model('res.partner')->create( { name => "Portal Person $stamp", email => $login, parent_id => $customer_id } );
    my $uid   = $users->create( { login => $login, name => "Portal Person $stamp", partner_id => $pid, password => $pw, $gfield => [ x2m_set( [$portal_gid] ) ] }, context => { no_reset_password => JSON::PP::true } );
    like( $uid, qr/^\d+$/, "portal user $uid" );
    is( $users->read_one( $uid, ['share'] )->{share}, JSON::PP::true, 'is a portal (shared) user' );

    my $t  = Odoo::Transport::Session->new(%http);
    my $id = $t->authenticate( $conf{db}, $login, $pw );
    is( $id->{uid}, $uid, 'portal person signed in over the web session' );
    my $me = Odoo::Client->new( %http, db => $conf{db}, transport => Odoo::Transport::Session->new( %http, session => $t->session_id ), retries => [0] );
    my $mine = $me->model('res.partner')->read_one( $pid, [ 'name', 'street', 'city' ] );
    is( $mine->{name}, "Portal Person $stamp", 'reads their own contact' );
    # Odoo's portal lets a person edit their address through its own
    # controller, which writes with elevated rights after checking it is
    # theirs; over RPC a portal user has no write on res.partner. The
    # headless app does the same: it verifies the session identity and
    # applies the change through its service connection.
    my $err = caught { $me->model('res.partner')->write( $pid, { street => '22 Portal Street' } ) };
    ok( $err && ref $err && $err->isa('Odoo::Error') && $err->is_access_denied,
        'a direct write on their contact over RPC is refused (access), as on the portal without its controller' ) or diag why($err);
    my $identity = $me->session_identity;
    is( $identity->{partner_id}, $pid, 'the session identity names their contact, so the app can check ownership' );
    ok( $odoo->model('res.partner')->write( $pid, { street => '22 Portal Street', city => 'Selfserve', zip => 'SS1 1AA' } ),
        'the app applies the change through its service connection' );
    is( $me->model('res.partner')->read_one( $pid, ['street'] )->{street}, '22 Portal Street', 'the person reads their new address back' );
    $err = caught { $me->model('crm.lead')->search_read( [], ['name'], limit => 1 ) };
    ok( $err && ref $err && $err->isa('Odoo::Error') && $err->is_fault && $err->fault_category =~ /^(access|other)$/,
        'cannot read the pipeline (' . ( $err ? $err->fault_category // 'n/a' : 'no error!' ) . ')' );
    my $others = $me->model('res.partner')->search_read( [ [ 'email', '=', 'buyer@oom.example' ] ], ['name'] );
    ok( ref $others eq 'ARRAY', 'sees ' . scalar(@$others) . ' partner(s) for the parent company (portal rules decide)' );
    ok( $t->destroy, 'signed out' );
};

done_testing;
