use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();

# pay.settle (packs/pay, docs/specs/pay-51.md) live on an Odoo 18.0 lab instance (lab18): a quotation made by the consumer with the shop
# pack, its version from pay.payable and its access token, recorded with pay.settle as the service login alone (the call is made with the
# visitor login's credential, which is never used: no customer is signed in), then retried, refused with a wrong token, retried after the
# token was regenerated, and posted by Odoo's own cron (THE HARNESS runs it once, as Odoo's administrator, in place of the ten minutes
# Odoo waits; OOM never does). The transaction is Odoo's, created by the service login; the audit says person none and provider-confirmed.
# Stripe is never called: the provider is in test state with placeholder keys and every PaymentIntent id is made up (pi_MADEUP_...).
# The order is cancelled at the end as the service login (action_cancel with disable_cancel_warning, as the shop pack cancels), and in
# END when the run stops early, so no confirmed order is left holding stock.
#
#   ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_SHOP_NAME=lab18 ODOO_OOM_SHOP_DIR=<dir with
#   ops-lab18-consumer.conf, ops-lab18-visitor.conf and ops-lab18-service.conf> prove -l packs/pay/t/21-pay-settle-live.t
#
# The shop name defaults to lab18. Run from the repository root. FACT lines are what the run saw. No password, key or token is printed.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }
$ENV{OOM_STRICT_CALLS} = 1;    # an apply makes only the calls its change declared

plan skip_all => 'set ODOO_OOM_LIVE_PAY=1 to run the pay.settle live test' if ( $ENV{ODOO_OOM_LIVE_PAY} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $name = $ENV{ODOO_OOM_SHOP_NAME} // 'lab18';
plan skip_all => "set ODOO_OOM_OPS_CONF to the administrator ops config of $name" if !-r $conf_path;
my $dir = $ENV{ODOO_OOM_SHOP_DIR} // '';
plan skip_all => "set ODOO_OOM_SHOP_DIR to the directory holding the $name role configs" if !-r "$dir/ops-$name-service.conf" || !-r "$dir/ops-$name-consumer.conf";

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

my $T = JSON::PP::true;
my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $tmp = tempdir( 'pay51-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
mkdir "$tmp/runs-$_" for qw(consumer settle);
my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );

sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub secret ($cfg) {
    my $f = $cfg->get('password_file') // $cfg->get('api_key_file');
    return '' if !defined $f;
    my $t = slurp($f);
    chomp $t;
    return $t;
}
sub odoo_for ($cfg) {
    my %o = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file);
    return Odoo::Client->new( %o, api_key_file => $cfg->get('api_key_file'), transport => 'jsonrpc' ) if defined $cfg->get('api_key_file');
    return Odoo::Client->new( %o, password => secret($cfg), transport => 'jsonrpc' );
}

my $odoo   = odoo_for($admin);
my $series = $odoo->server_series;
plan skip_all => "the pay pack is proved on Odoo 18, this is $series" if $series != 18;
ok( $odoo->uid, 'signed in on Odoo 18 as the administrator (the harness and ground truth only)' );
my $stamp = 'PS' . substr( time, -6 );
diag "stamp $stamp, tmp $tmp";

my $audit = "$tmp/audit.jsonl";
my $svc_cfg  = Odoo::Ops::Config->load("$dir/ops-$name-service.conf");
my $cons_cfg = Odoo::Ops::Config->load("$dir/ops-$name-consumer.conf");
my $svc  = odoo_for($svc_cfg);
my $svc_uid = $svc->uid;
my @secrets = grep { length } secret($admin), secret($svc_cfg), secret($cons_cfg);

# ---- the consumer, with the shop pack: a quotation -------------------------------------------------------------------------------------
sub person_cfg ( $c, $role ) {
    return Odoo::Ops::Config->new( ( map { $_ => $c->get($_) } grep { defined $c->get($_) } qw(url db login credential password_file api_key_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-$role", allow_writes => 1, approval => 'none', actor => "live-pay51:$role", cache => 0,
        act_as_conf => "$dir/ops-$name-service.conf", audit_log => $audit, audit_level => 'transaction' );
}
sub ctx_of ( $c, $role ) {
    Odoo::Ops::Trail->reset;
    my %cred = defined $c->get('password_file') ? ( login => $c->get('login'), password => secret($c) ) : ( login => $c->get('login'), api_key => secret($c) );
    return Odoo::Ops::Context->new( config => person_cfg( $c, $role ), credential => {%cred} );
}
my $n = 0;
sub apply_in ( $ctx, $plan, $role ) {
    my $d = sprintf '%s/runs-%s/run%03d', $tmp, $role, ++$n;
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => "live-pay51:$role" );
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $d );
}
sub consumer_run ( $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of( $cons_cfg, 'consumer' ), params => \%p )->run }
sub consumer_go ( $op, %p ) {
    my $ctx  = ctx_of( $cons_cfg, 'consumer' );
    my $plan = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    return apply_in( $ctx, $plan, 'consumer' );
}

my ($cu) = @{ $odoo->model('res.users')->search_read( [ [ 'login', '=', $cons_cfg->get('login') ] ], [ 'partner_id' ] ) };
my $partner = $cu->{partner_id}[0];
my ($prod) = @{ $odoo->model('product.product')->search_read( [ [ 'default_code', '=', 'SHP-ALM-KG' ] ], [ 'name', 'list_price' ] ) };
ok( $partner && $prod, 'the consumer and a stocked, published product are there' );
my $basket0 = consumer_run('shop.basket');
diag 'the consumer has ' . ( $basket0->{count} ? 'a basket already: ' . $basket0->{rows}[0]{name} : 'no basket to start with' );
my $res_line = consumer_go( 'shop.line', variant => $prod->{id}, quantity => '2' );
ok( $res_line->ok, 'the consumer puts two kilos in a quotation with shop.line' ) or diag JSON::PP->new->canonical->encode( $res_line->to_hash );
my $basket = consumer_run('shop.basket');
my $oid    = $basket->{rows}[0]{order};
my $oname  = $basket->{rows}[0]{name};
ok( $oid, "the quotation is $oname" );
my $order_total = sprintf '%.2f', $basket->{rows}[0]{amount_total};
# the order's customer access token, as Odoo's portal holds it: made here if the order has none yet (the portal makes it when it sends the link)
my ($tok0) = map { $_->{access_token} } @{ $odoo->model('sale.order')->read( [$oid], ['access_token'] ) };
my $token = $tok0 || do { my $t = "pay51-$stamp-" . join( '', map { sprintf '%04x', int rand 65536 } 1 .. 6 ); $odoo->model('sale.order')->write( [$oid], { access_token => $t } ); $t };
push @secrets, $token;
fact( 'order', "$oname, total $order_total GBP, the order " . ( $tok0 ? 'already held' : 'had no' ) . ' token (not shown)' );

# ---- pay.payable as the consumer: the version ----------------------------------------------------------------------------------------------
my $pay = consumer_run( 'pay.payable', order => $oname, access_token => $token );
is( $pay->{payable}, 1, 'pay.payable: the quotation is payable' );
is( $pay->{amount}, $order_total, '... for the order\'s total' );
like( $pay->{version}, qr/\Av1:[0-9a-f]{64}\z/, '... with a version' );
my $version = $pay->{version};

# ---- the provider ------------------------------------------------------------------------------------------------------------------------
my ($prov) = @{ $svc->model('payment.provider')->search_read( [ [ 'code', '=', 'stripe' ] ], [qw(name state journal_id)] ) };
ok( $prov, 'the Stripe provider is readable by the service login' );
is( $prov->{state}, 'test', '... in test state (placeholder keys: nothing calls Stripe)' );
my ($line) = @{ $svc->model('account.payment.method.line')->search_read( [ [ 'payment_provider_id', '=', $prov->{id} ], [ 'payment_type', '=', 'inbound' ] ], ['journal_id'] ) };
my $postings = JSON::PP->new->canonical->encode( { journal_id => $prov->{journal_id}[0], payment_method_line_id => $line->{id} } );
my $pi = "pi_MADEUP_${stamp}_S";

# ---- pay.settle, as the service login alone -----------------------------------------------------------------------------------------------
# the caller's own credential is the visitor's where there is one (no customer is signed in); it is never used
my $caller_cfg = -r "$dir/ops-$name-visitor.conf" ? Odoo::Ops::Config->load("$dir/ops-$name-visitor.conf") : $svc_cfg;
push @secrets, grep { length } secret($caller_cfg);
sub settle_params (%o) {
    return ( provider => 'stripe', provider_id => $prov->{id}, order => $oname, access_token => $token, version => $version, amount => $order_total, currency => 'GBP', payment_intent => $pi,
        charge => "ch_MADEUP_$stamp", checkout_session => "cs_MADEUP_$stamp", balance_transaction => "txn_MADEUP_$stamp", fee => '0.46', fee_currency => 'GBP', net => '13.94',
        paid_at => '2026-12-01T09:05:00Z', livemode => 'false', postings => $postings, %o );
}
sub settle_plan_ctx (%o) {
    my $ctx = ctx_of( $caller_cfg, 'settle' );
    return ( $ctx, $reg->class_for('pay.settle')->new( ctx => $ctx, params => { settle_params(%o) } )->run );
}
sub settle (%o) {
    my ( $ctx, $plan ) = settle_plan_ctx(%o);
    my $res = apply_in( $ctx, $plan, 'settle' );
    my ($c) = @{ $res->to_hash->{custom} // [] };
    return ( $plan, $res, $c ? $c->{returned} : undef );
}
sub txs () { $odoo->model('payment.transaction')->search_read( [ [ 'provider_reference', '=', $pi ] ], [qw(reference state amount provider_id partner_id sale_order_ids is_post_processed payment_id state_message create_uid operation)] ) }
{
    my ( $plan, $res, $r ) = settle();
    is( $plan->changes->[0]{bucket}, 'record', 'the plan is bucket record' );
    is( $plan->acts_for->{person}, 'none', '... made for no person' );
    is( $plan->acts_for->{login}, $svc_cfg->get('login'), '... by the service login' );
    ok( $res->ok, 'pay.settle applies' ) or diag JSON::PP->new->canonical->encode( $res->to_hash );
    my @tx = @{ txs() };
    is( scalar @tx, 1, 'Odoo holds one transaction for the PaymentIntent' );
    my ($tx) = @tx;
    is_deeply( [ $tx->{state}, $tx->{provider_id}[0], $tx->{sale_order_ids}[0], $tx->{partner_id}[0] ], [ 'done', $prov->{id}, $oid, $partner ], '... done, for the provider, the order and its partner' );
    is( $tx->{create_uid}[0], $svc_uid, '... created by the service login (not the visitor, not the consumer)' );
    is( $tx->{reference}, $oname, '... with Odoo\'s own reference for a sale order' );
    like( $tx->{state_message}, qr/recorded without a customer session \(pay\.settle\)/, '... noted as recorded without a customer session' );
    like( $tx->{state_message}, qr/\Q$pi\E.*ch_MADEUP.*cs_MADEUP.*txn_MADEUP.*fee 0\.46 GBP.*livemode false/, '... beside the provider\'s ids' );
    ok( !$tx->{is_post_processed} && !$tx->{payment_id}, '... not post-processed yet' );
    is_deeply( [ @$r{qw(outcome created state post_processed order order_state)} ], [ 'recorded', 1, 'done', 0, $oname, 'draft' ], 'the answer: recorded, created, done, the order still a draft until the cron runs' );
    fact( 'settled', "transaction $r->{reference} (id $r->{transaction}) state $r->{state}, created by uid $tx->{create_uid}[0] (the service login), post_processed $r->{post_processed}" );

    # the retry before the cron
    my ( $p2, $res2, $r2 ) = settle();
    is( $p2->changes->[0]{bucket}, 'recorded', 'a retry plans bucket recorded' );
    ok( $res2->ok, '... applies' );
    is_deeply( [ @$r2{qw(outcome created post_processed transaction)} ], [ 'recorded', 0, 0, $r->{transaction} ], '... and answers recorded with the same transaction' );
    is( scalar @{ txs() }, 1, '... still one transaction' );

    # a wrong token on a first record is not-found, the same answer as an order that is not there
    my $e1 = caught { settle_plan_ctx( payment_intent => "${pi}_X", access_token => 'wrong-token-' . $stamp ) };
    my $e2 = caught { settle_plan_ctx( payment_intent => "${pi}_X", order => "S9$stamp" ) };
    is( code_of($e1), 'refused/not-found', 'a wrong token is refused not-found' );
    is( code_of($e2), 'refused/not-found', 'an order that is not there is refused not-found' );
    is( msg($e1), msg($e2), '... with the same message' );
    is( scalar @{ $odoo->model('payment.transaction')->search( [ [ 'provider_reference', 'like', "${pi}_X" ] ] ) }, 0, '... and no transaction was made' );
    my $e3 = caught { settle_plan_ctx( amount => '99.00', payment_intent => "${pi}_Y" ) };
    is( code_of($e3), 'refused/amount-mismatch', 'another amount is refused amount-mismatch' );
    my $e4 = caught { settle_plan_ctx( amount => '99.00' ) };
    is( code_of($e4), 'refused/conflict', 'the recorded PaymentIntent with another amount is refused conflict' );
    like( msg($e4), qr/field amount/, '... naming amount' );

    # the token is regenerated: the retry of the recorded payment is still recorded
    my $new = "pay51-$stamp-regenerated";
    $odoo->model('sale.order')->write( [$oid], { access_token => $new } );
    push @secrets, $new;
    my ( $p3, undef, $r3 ) = settle();
    is( $p3->changes->[0]{bucket}, 'recorded', 'with the token since regenerated, the retry is still recorded' );
    is( $r3->{outcome}, 'recorded', '... and answers recorded' );
    is( code_of( caught { settle_plan_ctx( payment_intent => "${pi}_Z" ) } ), 'refused/not-found', 'a first record with the old token is refused not-found' );
    $odoo->model('sale.order')->write( [$oid], { access_token => $token } );

    # Odoo's cron (THE HARNESS, as the administrator; OOM never does)
    my ($cron) = @{ $odoo->model('ir.cron')->search_read( [ [ 'cron_name', '=', 'Payment: Post-process transactions' ] ], [ 'active', 'cron_name' ] ) };
    ok( $cron && $cron->{active}, 'Odoo\'s post-processing cron is active' );
    diag 'HARNESS: running payment.cron_post_process_payment_tx as the administrator (OOM never does)';
    $odoo->model('ir.cron')->call( 'method_direct_trigger', [ [ $cron->{id} ] ] );
    my ($tx2) = @{ txs() };
    ok( $tx2->{is_post_processed}, 'the cron post-processed the transaction' );
    ok( $tx2->{payment_id}, '... and made a payment' );
    my ($payment) = @{ $svc->model('account.payment')->read( [ $tx2->{payment_id}[0] ], [qw(journal_id payment_method_line_id state amount payment_type)] ) };
    is_deeply( [ $payment->{journal_id}[0], $payment->{payment_method_line_id}[0], $payment->{payment_type} ], [ $prov->{journal_id}[0], $line->{id}, 'inbound' ], '... on the provider\'s journal and method line' );
    is( sprintf( '%.2f', $payment->{amount} ), $order_total, '... for the order\'s total' );
    my ($order) = @{ $svc->model('sale.order')->read( [$oid], ['state'] ) };
    is( $order->{state}, 'sale', 'the order is confirmed' );
    my ( undef, undef, $r4 ) = settle();
    is_deeply( [ @$r4{qw(outcome created post_processed journal order_state)} ], [ 'recorded', 0, 1, $prov->{journal_id}[0], 'sale' ], 'a retry after the cron answers recorded with post_processed 1, the payment\'s journal, the order confirmed' );
    ok( $r4->{payment}, '... and the payment\'s id' );
    my $already = consumer_run( 'pay.payable', order => $oname, access_token => $token );
    is_deeply( [ @$already{qw(payable refusal)} ], [ 0, 'already-paid' ], 'pay.payable now says already-paid' );
    fact( 'posted', "payment $r4->{payment} ($r4->{payment_state}) on journal $r4->{journal}, order $r4->{order} $r4->{order_state}" );
}

# ---- the audit ---------------------------------------------------------------------------------------------------------------------------
{
    my @l = lines($audit);
    my @settle = grep { ( $_->{op} // '' ) eq 'pay.settle' } @l;
    ok( scalar(@settle) > 10, 'the audit holds the pay.settle lines (' . scalar(@settle) . ')' );
    is_deeply( [ grep { ( $_->{person} // '' ) ne 'none' } @settle ], [], 'every line says person: none' );
    is_deeply( [ grep { ( $_->{reason} // '' ) ne 'provider-confirmed' } @settle ], [], '... with the reason provider-confirmed' );
    is_deeply( [ grep { ( $_->{login} // '' ) ne $svc_cfg->get('login') } @settle ], [], '... naming the service login' );
    is_deeply( [ grep { exists $_->{acts_for} } @settle ], [], '... and no acts_for' );
    ok( ( grep { ( $_->{model} // '' ) eq 'payment.transaction' && ( $_->{method} // '' ) eq 'create' && ( $_->{client} // '' ) eq 'service' } @settle ), 'the create of the transaction is in the audit, made by the service client' );
    fact( 'audit', scalar(@settle) . ' pay.settle lines, each login ' . $svc_cfg->get('login') . ', person none, reason provider-confirmed' );
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p (@secrets) { push @hits, $f if index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'no password, key or access token is in any plan, journal, run folder or audit line' );
}

# ---- clean up: the order is cancelled, so it holds no stock (it is paid; the transaction and the payment stay as Odoo made them) ---------
my $cancelled;
sub cancel_ours () {
    return if $cancelled || !$svc || !$oid;
    $cancelled = 1;
    my $o = eval { $svc->model('sale.order')->read_one( $oid, ['state'] ) } or return;
    return $o->{state} if $o->{state} eq 'cancel';
    eval { $svc->model('sale.order')->call( 'action_cancel', [ [$oid] ], context => { disable_cancel_warning => $T } ) };
    diag "LEFT sale.order $oid ($oname): $@" if $@;
    return eval { $svc->model('sale.order')->read_one( $oid, ['state'] )->{state} } // '?';
}
is( cancel_ours(), 'cancel', "the order $oname is cancelled at the end (no confirmed test order is left)" );

END {
    local $@;
    return if !$odoo || !$oid;
    my $state = cancel_ours();
    diag "stamp $stamp: $oname cancelled at the end of a run that stopped early: " . ( $state // '?' ) if defined $state;
}

done_testing;
