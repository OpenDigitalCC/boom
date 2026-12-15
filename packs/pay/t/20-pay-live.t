use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Basename ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();

# The pay pack (packs/pay, docs/specs/pay-48.md) live on shop18 (Odoo 18.0): pay.payable for a quotation made under a fresh stamp with its
# token, a wrong token, a missing order, a cancelled order, an expired one and the customer's basket; the version, which a line written on
# its own does not move the order's write_date for; pay.choices as the service login; the audit naming the person and via; the rights the
# service login holds (Sales User, Billing and the read-only group of docs/specs/pay-48.md S-6, nothing more); and pay.record (S-4, S-6): the
# transaction written done, Odoo's cron post-processing it, the retry, the conflict, changed and postings-mismatch refusals, and Refund offered.
# Everything is made and read through the service login or the consumer's own, and OOM never runs the cron. THE TEST HARNESS runs
# Odoo's post-processing cron once, as Odoo's administrator (ir.cron method_direct_trigger), standing in for the ten minutes Odoo waits; the
# administrator's config is used for that and for no other write. Stripe is never called: the provider's keys are placeholders, no refund is
# sent, and every PaymentIntent id is made up under the stamp (pi_MADEUP_...). The quotations are cancelled at the end (the login deletes none).
#
#   ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=/srv/projects/odoo/boom/tmp/ops-shop18.conf [ODOO_OOM_PAY_DIR=<dir with ops-shop18-service.conf and
#   ops-shop18-consumer.conf>] prove -l packs/pay/t/20-pay-live.t
#
# The directory defaults to shop18-secrets beside the ops config. Run from the repository root. FACT lines are what the run saw.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

plan skip_all => 'set ODOO_OOM_LIVE_PAY=1 to run the pay pack live test' if ( $ENV{ODOO_OOM_LIVE_PAY} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to the administrator ops config of shop18' if !-r $conf_path;
my $dir = $ENV{ODOO_OOM_PAY_DIR} // ( File::Basename::dirname($conf_path) . '/shop18-secrets' );
plan skip_all => "set ODOO_OOM_PAY_DIR to the directory holding ops-shop18-service.conf and ops-shop18-consumer.conf ($dir)" if !-r "$dir/ops-shop18-service.conf" || !-r "$dir/ops-shop18-consumer.conf";

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

my $T = JSON::PP::true;
my $F = JSON::PP::false;
my $admin = Odoo::Ops::Config->load($conf_path);
my $tmp = tempdir( 'pay48-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );

sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub odoo_for ($cfg) {
    my %o = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file);
    return Odoo::Client->new( %o, api_key_file => $cfg->get('api_key_file'), transport => 'jsonrpc' ) if defined $cfg->get('api_key_file');
    my $pw = slurp( $cfg->get('password_file') );
    chomp $pw;
    return Odoo::Client->new( %o, password => $pw, transport => 'jsonrpc' );
}

my $svc_cfg = Odoo::Ops::Config->load("$dir/ops-shop18-service.conf");
my $svc     = odoo_for($svc_cfg);
my $series  = $svc->server_series;
plan skip_all => "the pay pack is proved on Odoo 18, this is $series" if $series != 18;
ok( $svc->uid, 'signed in on Odoo 18 as the service login' );
my $stamp = 'PAY' . substr( time, -6 );
diag "stamp $stamp, tmp $tmp";

# ---- a person's context: the consumer's own credential, the service credential from act_as_conf ---------------------------------
my $audit = "$tmp/audit.jsonl";
my $cons  = Odoo::Ops::Config->load("$dir/ops-shop18-consumer.conf");
my $cons_pw = slurp( $cons->get('password_file') );
chomp $cons_pw;
my $svc_pw = defined $svc_cfg->get('password_file') ? slurp( $svc_cfg->get('password_file') ) : '';
chomp $svc_pw;
sub cfg_for (%o) {
    return Odoo::Ops::Config->new( ( map { $_ => $cons->get($_) } grep { defined $cons->get($_) } qw(url db login credential password_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-consumer", allow_writes => 1, approval => 'none', actor => 'live-pay:consumer', cache => 0,
        act_as_conf => "$dir/ops-shop18-service.conf", audit_log => $audit, audit_level => 'transaction', %o );
}
mkdir "$tmp/runs-consumer";
sub ctx () {
    Odoo::Ops::Trail->reset;
    return Odoo::Ops::Context->new( config => cfg_for(), credential => { login => $cons->get('login'), password => $cons_pw } );
}
sub payable (%p) { $reg->class_for('pay.payable')->new( ctx => ctx(), params => \%p )->run }
# pay.choices acts for no one: the login of its configuration is the service login
sub choices () {
    Odoo::Ops::Trail->reset;
    mkdir "$tmp/runs-service";
    my $c = Odoo::Ops::Config->new( ( map { $_ => $svc_cfg->get($_) } grep { defined $svc_cfg->get($_) } qw(url db login credential password_file api_key_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-service", allow_writes => 0, approval => 'none', actor => 'live-pay:service', cache => 0, audit_log => $audit, audit_level => 'transaction' );
    my $creds = defined $svc_cfg->get('api_key_file') ? undef : { login => $svc_cfg->get('login'), password => $svc_pw };
    return $reg->class_for('pay.choices')->new( ctx => Odoo::Ops::Context->new( config => $c, ( $creds ? ( credential => $creds ) : () ) ), params => {} )->run;
}

# ---- the world: the consumer's partner, a product, a website, quotations made by the service login --------------------------------
my ($cu) = @{ $svc->model('res.users')->search_read( [ [ 'login', '=', $cons->get('login') ] ], [ 'partner_id', 'name' ] ) };
my $partner = $cu->{partner_id}[0];
my ($web) = @{ $svc->model('website')->search_read( [], ['name'], order => 'sequence, id', limit => 1 ) };
my ($prod) = @{ $svc->model('product.product')->search_read( [ [ 'sale_ok', '=', $T ], [ 'list_price', '>', 0 ] ], [ 'name', 'list_price' ], order => 'id', limit => 1 ) };
ok( $partner && $web && $prod, 'the consumer, a website and a product are there' );
my %so;
my ( $stripe_id, $postings_json, $recn ) = ( undef, undef, 0 );
sub make ( $key, %o ) {
    my $id = $svc->model('sale.order')->create( { partner_id => $partner, client_order_ref => "$stamp-$key", website_id => $web->{id}, %{ $o{vals} // {} },
        order_line => [ [ 0, 0, { product_id => $prod->{id}, product_uom_qty => $o{qty} // 2 } ] ] } );
    $svc->model('sale.order')->write( [$id], { access_token => "tok-$stamp-$key" } );
    $so{$key} = $id;
    return $id;
}
sub read_order ($id) { $svc->model('sale.order')->read( [$id], [qw(name state amount_total amount_untaxed write_date partner_id currency_id order_line)] )->[0] }
make('A');
make( 'B' );
$svc->model('sale.order')->call( 'action_cancel', [ [ $so{B} ] ] );
make( 'C', vals => { validity_date => '2020-01-31' } );
my $A = read_order( $so{A} );
my $B = read_order( $so{B} );
is( $B->{state}, 'cancel', 'a cancelled quotation is made' );
fact( 'quotations', "A $A->{name} ($A->{state}), B cancelled, C with a validity date in 2020; each carries a stamped access token" );

# ---- pay.payable: the right token --------------------------------------------------------------------------------------------------
my $v1;
{
    my $r = payable( order => $A->{name}, access_token => "tok-$stamp-A" );
    is( $r->{payable}, 1, 'a draft quotation with its token is payable' );
    is( $r->{order}, $A->{name}, '... it names the order' );
    is( $r->{amount}, sprintf( '%.2f', $A->{amount_total} ), '... the amount is Odoo\'s amount_total as a decimal string' );
    is( $r->{currency}, $A->{currency_id}[1], '... the currency is its code' );
    is( $r->{partner_name}, $A->{partner_id}[1], '... the partner\'s name' );
    is_deeply( $r->{transactions}, [], '... no transaction' );
    like( $r->{version}, qr/\Av1:[0-9a-f]{64}\z/, '... and a version' );
    $v1 = $r->{version};
    is( payable( order => $A->{name}, access_token => "tok-$stamp-A" )->{version}, $v1, 'the same quotation gives the same version' );
    fact( 'payable', "amount $r->{amount} $r->{currency}, partner $r->{partner_name}, state $r->{state}, version v1:" . substr( $v1, 3, 12 ) . '...' );
}

# ---- pay.payable: refusals ---------------------------------------------------------------------------------------------------------
{
    my $wrong   = caught { payable( order => $A->{name}, access_token => "tok-$stamp-X" ) };
    my $missing = caught { payable( order => "S9$stamp", access_token => "tok-$stamp-A" ) };
    is( code_of($wrong), 'refused/not-found', 'a wrong token is refused not-found' );
    is( code_of($missing), 'refused/not-found', 'a missing order is refused not-found' );
    is( msg($wrong), msg($missing), '... with the same message: the token cannot be used to find orders' );
    my $b = payable( order => $B->{name}, access_token => "tok-$stamp-B" );
    is_deeply( [ @$b{qw(payable refusal state)} ], [ 0, 'cancelled', 'cancel' ], 'a cancelled order is not payable: cancelled' );
    my $c = payable( order => read_order( $so{C} )->{name}, access_token => "tok-$stamp-C" );
    is_deeply( [ @$c{qw(payable refusal validity_date)} ], [ 0, 'expired', '2020-01-31' ], 'an order past its validity date is not payable: expired' );
    like( code_of( caught { payable( order => $A->{name} ) } ), qr/\Ausage/, 'an order with no token is usage' );
    # a quotation of the same partner, not a draft and not cancelled
    make( 'D', qty => 1 );
    $svc->model('sale.order')->write( [ $so{D} ], { state => 'sent' } );
    my $d = payable( order => read_order( $so{D} )->{name}, access_token => "tok-$stamp-D" );
    fact( 'a sent quotation', "payable $d->{payable}" );
    is( $d->{payable}, 1, 'a sent quotation inside its validity is payable' );
}

# ---- the basket --------------------------------------------------------------------------------------------------------------------
{
    make( 'E', qty => 3 );
    my $E = read_order( $so{E} );
    $svc->model('sale.order')->write( [ $so{D} ], { state => 'cancel' } );
    my $r = payable();
    is( $r->{order}, $E->{name}, 'with no order, the consumer\'s newest draft quotation of the website is the basket, and the report names it' );
    is( $r->{amount}, sprintf( '%.2f', $E->{amount_total} ), '... its amount' );
    like( code_of( caught { payable( access_token => "tok-$stamp-E" ) } ), qr/\Ausage/, 'a token without an order is usage' );
    $svc->model('sale.order')->call( 'action_cancel', [ [ $so{E} ] ] );
    my $after = payable();
    isnt( $after->{order} // '', $E->{name}, 'a cancelled basket is not the basket' );
    fact( 'basket', 'after cancelling it the next basket is ' . ( $after->{order} // 'none' ) . ", payable $after->{payable}" );
}

# ---- the version: a line written alone does not move the order's write_date; the version still follows the lines -------------------
{
    my $o0 = read_order( $so{A} );
    my ($l) = @{ $svc->model('sale.order.line')->read( $o0->{order_line}, [ 'sequence', 'product_uom_qty', 'write_date' ] ) };
    $svc->model('sale.order.line')->write( [ $l->{id} ], { sequence => ( $l->{sequence} // 10 ) + 7 } );
    my $o1 = read_order( $so{A} );
    my ($l1) = @{ $svc->model('sale.order.line')->read( [ $l->{id} ], ['write_date'] ) };
    is( $o1->{write_date}, $o0->{write_date}, 'a line written alone (its sequence) does not move the order\'s write_date' );
    fact( 'write_date', "the line's $l->{write_date} -> $l1->{write_date}; the order's $o0->{write_date} -> $o1->{write_date}" );
    is( payable( order => $A->{name}, access_token => "tok-$stamp-A" )->{version}, $v1, 'and it leaves the version as it was (a sequence is not what the customer pays for)' );
    $svc->model('sale.order.line')->write( [ $l->{id} ], { product_uom_qty => 5 } );
    my $r2 = payable( order => $A->{name}, access_token => "tok-$stamp-A" );
    isnt( $r2->{version}, $v1, 'a line\'s quantity changed: the version changed' );
    is( $r2->{amount}, sprintf( '%.2f', read_order( $so{A} )->{amount_total} ), '... and the amount follows Odoo\'s total' );
    $svc->model('sale.order.line')->write( [ $l->{id} ], { product_uom_qty => 2 } );
    is( payable( order => $A->{name}, access_token => "tok-$stamp-A" )->{version}, $v1, 'put back, the version is the first one again' );
    my $o2 = read_order( $so{A} );
    fact( 'write_date after a quantity change', "the order's write_date moved to $o2->{write_date} (its stored totals were recomputed)" );
}

# ---- pay.choices as the service login -----------------------------------------------------------------------------------------------
{
    my $r = choices();
    ok( @{ $r->{journals} } >= 1, 'pay.choices lists payment journals' );
    is_deeply( [ sort keys %{ $r->{journals}[0] } ], [qw(id name type)], '... as id, name and type' );
    is( scalar( grep { $_->{type} !~ /\A(?:bank|cash)\z/ } @{ $r->{journals} } ), 0, '... of bank and cash only' );
    ok( @{ $r->{method_lines} } >= 1, '... and their inbound method lines' );
    is_deeply( [ sort keys %{ $r->{method_lines}[0] } ], [qw(id journal_id name payment_provider_id)], '... as id, name, journal_id and payment_provider_id' );
    ok( ref $r->{providers} eq 'ARRAY', 'with the read-only group the login reads providers: providers is a list' );
    ok( !exists $r->{providers_reason}, '... with no reason' );
    my ($stripe) = grep { $_->{code} eq 'stripe' } @{ $r->{providers} };
    is_deeply( [ @$stripe{qw(name state)} ], [ 'Stripe', 'test' ], '... Stripe, in test mode (the seed)' );
    ok( ( grep { $_->{payment_provider_id} && $_->{payment_provider_id} == $stripe->{id} && $_->{journal_id} == $stripe->{journal_id} } @{ $r->{method_lines} } ), '... and an inbound method line names it, in its journal' );
    fact( 'choices', scalar( @{ $r->{journals} } ) . ' journals (' . join( ', ', map { "$_->{id} $_->{name}" } @{ $r->{journals} } ) . '), ' . scalar( @{ $r->{method_lines} } ) . ' method lines, providers: ' . join( ', ', map { "$_->{id} $_->{name} $_->{state}" } grep { $_->{code} eq 'stripe' } @{ $r->{providers} } ) );
}

# ---- the rights the login uses: Sales User and Billing, no more --------------------------------------------------------------------
{
    my %want = (
        'payment.transaction' => [ 1, 1, 1, 0 ], 'payment.provider' => [ 1, 0, 0, 0 ], 'payment.method' => [ 1, 0, 0, 0 ], 'payment.token' => [ 1, 0, 0, 0 ],
        'sale.order' => [ 1, 1, 1, 0 ], 'account.payment' => [ 1, 1, 1, 1 ], 'account.journal' => [ 1, 0, 0, 0 ],
    );
    for my $m ( sort keys %want ) {
        my @got = map { $svc->model($m)->call( 'check_access_rights', [ $_, $F ] ) ? 1 : 0 } qw(read write create unlink);
        is_deeply( \@got, $want{$m}, "$m: read/write/create/unlink as the shop's Sales User and Billing give them (@{$want{$m}})" );
    }
    for my $g (qw(base.group_system sale_management.group_sale_manager sales_team.group_sale_manager account.group_account_manager account.group_account_user)) {
        my $has = eval { $svc->model('res.users')->call( 'has_group', [ [ $svc->uid ], $g ] ) };
        $has = eval { $svc->model('res.users')->call( 'has_group', [$g] ) } if $@ && !defined $has;
        is( $has ? 1 : 0, 0, "the login is not in $g" ) if !$@ || defined $has;
        fact( "has_group $g", $@ ? 'not asked: ' . ( ref $@ ? $@->message : $@ ) =~ s/\s+/ /gr : ( $has ? 1 : 0 ) ) if $@;
    }
}

# ---- pay.record: the transaction, Odoo's cron, the retry, the refusals ------------------------------------------------------------------
sub record_ctx () { ctx() }
sub rec ( $order, %o ) {
    my $c = ctx();
    my %p = ( provider => 'stripe', provider_id => $stripe_id, order => $order->{name}, version => $o{version}, amount => $o{amount} // sprintf( '%.2f', $order->{amount_total} ), currency => 'GBP',
        payment_intent => $o{pi}, charge => "ch_MADEUP_$o{pi}", checkout_session => "cs_MADEUP_$o{pi}", balance_transaction => "txn_MADEUP_$o{pi}", fee => '0.46', fee_currency => 'GBP', net => '13.94',
        paid_at => '2026-11-30T09:05:00Z', livemode => 'false', postings => $o{postings} // $postings_json );
    my $plan = $reg->class_for('pay.record')->new( ctx => $c, params => \%p )->run;
    my $dir = sprintf '%s/runs-consumer/rec%03d', $tmp, ++$recn;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'live-pay:consumer' );
    my $res = Odoo::Ops::Runner->apply( $c, $plan, dir => $dir );
    my ($cu) = @{ $res->to_hash->{custom} // [] };
    return ( $plan, $res, $cu ? $cu->{returned} : undef );
}
sub rec_plan ( $order, %o ) { caught { rec( $order, %o ) } }
{
    my ($prov) = @{ $svc->model('payment.provider')->search_read( [ [ 'code', '=', 'stripe' ] ], [qw(name state journal_id)] ) };
    ok( $prov, 'the Stripe provider is readable by the service login' );
    $stripe_id = $prov->{id};
    my ($line) = @{ $svc->model('account.payment.method.line')->search_read( [ [ 'payment_provider_id', '=', $stripe_id ], [ 'payment_type', '=', 'inbound' ] ], [qw(journal_id)] ) };
    $postings_json = JSON::PP->new->canonical->encode( { journal_id => $prov->{journal_id}[0], payment_method_line_id => $line->{id} } );
    fact( 'postings', "the provider's own journal $prov->{journal_id}[0] and its inbound method line $line->{id}" );
    make( 'F', qty => 1 );
    my $Fo = read_order( $so{F} );
    my $pf = payable( order => $Fo->{name}, access_token => "tok-$stamp-F" );
    is( $pf->{payable}, 1, 'a fresh quotation is payable' );
    my $pi = "pi_MADEUP_${stamp}_F";
    my ( $plan, $res, $r ) = rec( $Fo, version => $pf->{version}, pi => $pi );
    ok( $res->ok, 'pay.record applies' ) or diag JSON::PP->new->canonical->encode( $res->to_hash );
    is( $plan->changes->[0]{bucket}, 'record', '... as bucket record' );
    my ($tx) = @{ $svc->model('payment.transaction')->search_read( [ [ 'provider_reference', '=', $pi ] ], [qw(reference state amount currency_id partner_id sale_order_ids is_post_processed payment_id operation payment_method_id state_message last_state_change provider_id)] ) };
    ok( $tx, 'Odoo holds the transaction' );
    is_deeply( [ $tx->{state}, $tx->{provider_id}[0], $tx->{sale_order_ids}[0], $tx->{partner_id}[0] ], [ 'done', $stripe_id, $so{F}, $partner ], '... done, for the provider, the order and its partner' );
    is( $tx->{reference}, $Fo->{name}, '... with Odoo\'s own reference for a sale order, the order\'s name' );
    ok( $tx->{last_state_change}, '... last_state_change is set, which the cron\'s search needs' );
    like( $tx->{state_message}, qr/\Q$pi\E.*ch_MADEUP.*cs_MADEUP.*txn_MADEUP.*fee 0\.46 GBP.*net 13\.94 GBP.*livemode false/, '... Stripe\'s other ids are its note (the transaction has no chatter on 18.0)' );
    ok( !$tx->{is_post_processed} && !$tx->{payment_id}, '... not post-processed yet, no payment' );
    is( $r->{post_processed}, 0, 'the report says post_processed 0' );
    is( read_order( $so{F} )->{state}, 'draft', '... the order is still a draft until the cron runs' );
    fact( 'recorded', "transaction $tx->{reference} (id $r->{transaction}) state $r->{state}, post_processed $r->{post_processed}" );
    # the retry before the cron: recorded, nothing written
    my ( $p2, undef, $r2 ) = rec( $Fo, version => $pf->{version}, pi => $pi );
    is( $p2->changes->[0]{bucket}, 'recorded', 'a retry before the cron plans bucket recorded' );
    is_deeply( [ @$r2{qw(outcome created post_processed transaction)} ], [ 'recorded', 0, 0, $r->{transaction} ], '... and answers recorded with the same transaction, post_processed 0' );
    is( scalar @{ $svc->model('payment.transaction')->search( [ [ 'provider_reference', '=', $pi ] ] ) }, 1, '... one transaction' );
    # THE HARNESS runs Odoo's cron, as the administrator (OOM never does)
    my $adm = odoo_for($admin);
    my ($cron) = @{ $adm->model('ir.cron')->search_read( [ [ 'cron_name', '=', 'Payment: Post-process transactions' ] ], [ 'active', 'cron_name' ] ) };
    ok( $cron && $cron->{active}, 'Odoo\'s post-processing cron is active' );
    diag 'HARNESS: running payment.cron_post_process_payment_tx as the administrator (OOM never does)';
    $adm->model('ir.cron')->call( 'method_direct_trigger', [ [ $cron->{id} ] ] );
    my ($tx2) = @{ $svc->model('payment.transaction')->search_read( [ [ 'provider_reference', '=', $pi ] ], [qw(is_post_processed payment_id state)] ) };
    ok( $tx2->{is_post_processed}, 'the cron post-processed the transaction: is_post_processed true' );
    ok( $tx2->{payment_id}, '... and made a payment' );
    my ($pay) = @{ $svc->model('account.payment')->read( [ $tx2->{payment_id}[0] ], [qw(journal_id payment_method_line_id state amount partner_id payment_transaction_id amount_available_for_refund payment_type)] ) };
    is_deeply( [ $pay->{journal_id}[0], $pay->{payment_method_line_id}[0], $pay->{state}, $pay->{payment_type} ], [ $prov->{journal_id}[0], $line->{id}, 'in_process', 'inbound' ], '... on the provider\'s journal and method line, posted (in process: Odoo waits for the bank statement)' );
    is( $pay->{amount}, $Fo->{amount_total}, '... for the order\'s total' );
    is( $pay->{payment_transaction_id}[0], $r->{transaction}, '... and linked to OOM\'s transaction' );
    is( read_order( $so{F} )->{state}, 'sale', 'the order is confirmed' );
    # the retry after the cron: recorded, post_processed now true
    my ( undef, undef, $r3 ) = rec( $Fo, version => $pf->{version}, pi => $pi );
    is_deeply( [ @$r3{qw(outcome created post_processed journal order_state)} ], [ 'recorded', 0, 1, $prov->{journal_id}[0], 'sale' ], 'a retry answers recorded with post_processed 1, the payment\'s journal and the order confirmed' );
    ok( $r3->{payment}, '... and the payment\'s id' );
    my $already = payable( order => $Fo->{name}, access_token => "tok-$stamp-F" );
    is_deeply( [ @$already{qw(payable refusal)} ], [ 0, 'already-paid' ], 'pay.payable now says already-paid' );
    is_deeply( [ map { $_->{state} } @{ $already->{transactions} } ], ['done'], '... with the transaction done' );
    # Refund is offered: Odoo's wizard reads the payment and says what the provider and method support; no refund is sent
    my $amount_avail = $svc->model('account.payment')->read( [ $pay->{id} ], ['amount_available_for_refund'] )->[0]{amount_available_for_refund};
    is( $amount_avail, $Fo->{amount_total}, 'Odoo offers Refund: the payment has its whole amount available for refund' );
    my $wiz = $svc->model('payment.refund.wizard')->create( {}, context => { active_id => $pay->{id}, active_model => 'account.payment' } );
    my ($w) = @{ $svc->model('payment.refund.wizard')->read( [$wiz], [qw(support_refund amount_to_refund has_pending_refund transaction_id)] ) };
    is_deeply( [ $w->{support_refund}, $w->{has_pending_refund}, $w->{transaction_id}[0] ], [ 'partial', 0, $r->{transaction} ], 'the refund wizard supports a partial refund of OOM\'s transaction, none pending' );
    is( $w->{amount_to_refund}, $Fo->{amount_total}, '... for the whole amount' );
    ok( !( grep { $_->{reference} } @{ $svc->model('payment.transaction')->search_read( [ [ 'source_transaction_id', '=', $r->{transaction} ] ], ['reference'] ) } ), 'no refund transaction exists: none was sent (that is a request to Stripe)' );
    fact( 'refund', "offered (amount available $amount_avail, wizard support $w->{support_refund}); the refund transaction and its source_transaction_id are made by Odoo only when the request goes to Stripe, which this test never does" );

    # the refusals
    my $e = rec_plan( $Fo, version => $pf->{version}, pi => $pi, amount => '99.00' );
    is( code_of($e), 'refused/conflict', 'the same PaymentIntent with another amount is refused conflict' );
    like( msg($e), qr/field amount/, '... naming amount' );
    make( 'G', qty => 1 );
    my $Go = read_order( $so{G} );
    my $pg = payable( order => $Go->{name}, access_token => "tok-$stamp-G" );
    $e = rec_plan( $Go, version => $pg->{version}, pi => $pi );
    is( code_of($e), 'refused/conflict', 'the same PaymentIntent for another order is refused conflict' );
    like( msg($e), qr/field order/, '... naming order' );
    $svc->model('sale.order.line')->write( [ $Go->{order_line}[0] ], { product_uom_qty => 4 } );
    $e = rec_plan( read_order( $so{G} ), version => $pg->{version}, pi => "pi_MADEUP_${stamp}_G" );
    is( code_of($e), 'refused/changed', 'a line changed since the version: refused changed' );
    my $pg2 = payable( order => $Go->{name}, access_token => "tok-$stamp-G" );
    like( msg($e), qr/\Q$pg2->{version}\E/, '... the message gives the new version' );
    $e = rec_plan( read_order( $so{G} ), version => $pg2->{version}, pi => "pi_MADEUP_${stamp}_G", postings => JSON::PP->new->canonical->encode( { journal_id => $prov->{journal_id}[0] + 1, payment_method_line_id => $line->{id} } ) );
    is( code_of($e), 'refused/postings-mismatch', 'postings that are not the provider\'s own: refused postings-mismatch' );
    like( msg($e), qr/journal_id: given \d+, the provider's journal is $prov->{journal_id}[0]/, '... naming both values' );
    $e = rec_plan( read_order( $so{G} ), version => $pg2->{version}, pi => "pi_MADEUP_${stamp}_G", amount => '1.00' );
    is( code_of($e), 'refused/amount-mismatch', 'another amount than the order\'s total: refused amount-mismatch' );
    is( scalar @{ $svc->model('payment.transaction')->search( [ [ 'sale_order_ids', 'in', [ $so{G} ] ] ] ) }, 0, 'the refused calls made no transaction' );
    fact( 'refusals', 'conflict (amount, order), changed (with the new version), postings-mismatch, amount-mismatch' );
}

# ---- the audit names the person and the service login ------------------------------------------------------------------------------
{
    my @l = lines($audit);
    ok( @l > 10, 'the audit has the run\'s lines (' . scalar(@l) . ')' );
    my @acting = grep { ( $_->{op} // '' ) eq 'pay.payable' || $_->{acts_for} } @l;
    ok( scalar(@acting) > 10, '... pay.payable\'s carry acts_for (' . scalar(@acting) . ')' );
    is( scalar( grep { ( $_->{login} // '' ) ne $cons->get('login') } grep { $_->{acts_for} } @l ), 0, '... each names the consumer as the person' );
    is( scalar( grep { ( $_->{via} // '' ) ne $svc_cfg->get('login') } grep { $_->{acts_for} && $_->{event} ne 'call' } @l ), 0, '... and the service login in via' );
    ok( ( grep { ( $_->{client} // '' ) eq 'service' && ( $_->{model} // '' ) eq 'sale.order' } @acting ), '... the order was read by the service client' );
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p ( grep { length } $svc_pw, $cons_pw, "tok-$stamp-A" ) { push @hits, $f if index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'no password and no access token is in the audit' );
}

END {
    local $@;
    return if !$svc || !%so;
    for my $k ( sort keys %so ) {
        my $o = eval { $svc->model('sale.order')->read_one( $so{$k}, ['state'] ) } or next;
        next if $o->{state} eq 'cancel';
        # with the context that stops Odoo's confirmation wizard: without it a confirmed order (F) answers the wizard and stays confirmed
        eval { $svc->model('sale.order')->call( 'action_cancel', [ [ $so{$k} ] ], context => { disable_cancel_warning => $T } ) };
        diag "LEFT sale.order $so{$k} ($k): $@" if $@;
        my $s = eval { $svc->model('sale.order')->read_one( $so{$k}, ['state'] )->{state} } // '?';
        diag "LEFT sale.order $so{$k} ($k): state $s" if $s ne 'cancel';
    }
    diag "stamp $stamp: quotations cancelled";
}

done_testing;
