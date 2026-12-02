use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use Digest::SHA ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();

# pay-54 live on an Odoo 18.0 shop instance (shop18): a quotation made by the consumer with the shop pack carries an access token from the moment
# it is made; pay.payable on the basket path returns it (through Odoo::Ops::Service, as oom-ops does, so the run's own files exist); it equals
# the order's own token (read as the administrator, the harness only) and is the one pay.settle accepts: pay.settle is PLANNED with it and
# nothing is applied. No file the run wrote holds the token. The token is never printed: only its length and a hash prefix.
#
#   ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_SHOP_DIR=<dir with
#   ops-shop18-consumer.conf, ops-shop18-visitor.conf and ops-shop18-service.conf> prove -l packs/pay/t/22-pay-token-live.t
#
# Run from the repository root. FACT lines are what the run saw. The basket is cancelled at the end (by the harness, as the administrator).

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }
$ENV{OOM_STRICT_CALLS} = 1;

plan skip_all => 'set ODOO_OOM_LIVE_PAY=1 to run the pay-54 live test' if ( $ENV{ODOO_OOM_LIVE_PAY} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $name = $ENV{ODOO_OOM_SHOP_NAME} // 'shop18';
plan skip_all => "set ODOO_OOM_OPS_CONF to the administrator ops config of $name" if !-r $conf_path;
my $dir = $ENV{ODOO_OOM_SHOP_DIR} // '';
plan skip_all => "set ODOO_OOM_SHOP_DIR to the directory holding the $name role configs" if !-r "$dir/ops-$name-service.conf" || !-r "$dir/ops-$name-consumer.conf";

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Service;
use Odoo::Ops::Trail;

my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $tmp = tempdir( 'pay54-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
mkdir "$tmp/runs-$_" for qw(consumer settle svc);
my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );

sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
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
sub tag ($t) { 'length ' . length($t) . ', sha256 ' . substr( Digest::SHA::sha256_hex($t), 0, 8 ) }

my $odoo   = odoo_for($admin);
my $series = $odoo->server_series;
plan skip_all => "the pay pack is proved on Odoo 18, this is $series" if $series != 18;
ok( $odoo->uid, 'signed in on Odoo 18 as the administrator (the harness and ground truth only)' );
my $stamp = 'P54' . substr( time, -6 );
diag "stamp $stamp, tmp $tmp";

my $audit    = "$tmp/audit.jsonl";
my $svc_cfg  = Odoo::Ops::Config->load("$dir/ops-$name-service.conf");
my $cons_cfg = Odoo::Ops::Config->load("$dir/ops-$name-consumer.conf");
my $svc      = odoo_for($svc_cfg);
my @secrets  = grep { length } secret($admin), secret($svc_cfg), secret($cons_cfg);

sub person_cfg ( $c, $role, %more ) {
    return Odoo::Ops::Config->new( ( map { $_ => $c->get($_) } grep { defined $c->get($_) } qw(url db login credential password_file api_key_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-$role", allow_writes => 1, approval => 'none', actor => "live-pay54:$role", cache => 0,
        act_as_conf => "$dir/ops-$name-service.conf", audit_log => $audit, audit_level => 'transaction', %more );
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
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => "live-pay54:$role" );
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $d );
}
sub consumer_run ( $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of( $cons_cfg, 'consumer' ), params => \%p )->run }
sub consumer_go ( $op, %p ) {
    my $ctx  = ctx_of( $cons_cfg, 'consumer' );
    my $plan = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    return apply_in( $ctx, $plan, 'consumer' );
}

# ---- the consumer's basket, made by the shop pack ---------------------------------------------------------------------------------------
my ($prod) = @{ $odoo->model('product.product')->search_read( [ [ 'default_code', '=', 'SHP-ALM-KG' ] ], [ 'name', 'list_price' ] ) };
ok( $prod, 'a stocked, published product is there' );
my $before = consumer_run('shop.basket');
is( $before->{count}, 0, 'the consumer starts with no basket (a basket from before pack 1.4.0 would have no token)' ) or BAIL_OUT('the consumer holds a basket already; cancel it first');
my $res = consumer_go( 'shop.line', variant => $prod->{id}, quantity => '2' );
ok( $res->ok, 'the consumer puts two kilos in a new quotation with shop.line' ) or diag JSON::PP->new->canonical->encode( $res->to_hash );
my $basket = consumer_run('shop.basket');
my $oid    = $basket->{rows}[0]{order};
my $oname  = $basket->{rows}[0]{name};
ok( $oid, "the basket is $oname" );
my $total = sprintf '%.2f', $basket->{rows}[0]{amount_total};
my ($row) = @{ $odoo->model('sale.order')->read( [$oid], ['access_token'] ) };
my $held = $row->{access_token} // '';
push @secrets, $held if length $held;
ok( length $held, 'the order holds an access token from the moment it was made' );
like( $held, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, '... a version 4 UUID' );
fact( 'order token', "$oname, " . tag($held) . ' (not shown)' );

# ---- pay.payable on the basket path, through the service the way oom-ops runs it -----------------------------------------------------------------
my $svc_run = Odoo::Ops::Service->new( config => person_cfg( $cons_cfg, 'svc' ) );
Odoo::Ops::Trail->reset;
my $out = $svc_run->execute( { op => 'pay.payable', phase => 'run', params => {} } );
is( $out->{kind}, 'report', 'pay.payable on the basket path answers a report' );
my $r = $out->{report};
is( $r->{order}, $oname, '... of the basket' );
is( $r->{payable}, 1, '... payable' );
is( $r->{amount}, $total, '... for the basket\'s total' );
my $got = $r->{access_token} // '';
ok( length $got, '... carrying an access token' );
ok( $got eq $held, '... equal to the order\'s own token' );
fact( 'payable token', tag($got) );
my $named = consumer_run( 'pay.payable', order => $oname, access_token => $held );
ok( !exists $named->{access_token}, 'the order named with its token does not add it' );
my $wrong = caught { consumer_run( 'pay.payable', order => $oname, access_token => 'wrong-' . $stamp ) };
ok( ref $wrong && $wrong->can('code') && $wrong->code eq 'not-found', 'a wrong token is refused not-found' );

# ---- pay.settle accepts it: plan mode, nothing applied -------------------------------------------------------------------------------------------
my ($prov) = @{ $svc->model('payment.provider')->search_read( [ [ 'code', '=', 'stripe' ] ], [qw(name state journal_id)] ) };
ok( $prov, 'the Stripe provider is readable by the service login' );
my ($line) = @{ $svc->model('account.payment.method.line')->search_read( [ [ 'payment_provider_id', '=', $prov->{id} ], [ 'payment_type', '=', 'inbound' ] ], ['journal_id'] ) };
my $postings = JSON::PP->new->canonical->encode( { journal_id => $prov->{journal_id}[0], payment_method_line_id => $line->{id} } );
my $pi = "pi_MADEUP_${stamp}_T";
my $caller_cfg = -r "$dir/ops-$name-visitor.conf" ? Odoo::Ops::Config->load("$dir/ops-$name-visitor.conf") : $svc_cfg;
push @secrets, grep { length } secret($caller_cfg);
my $ctx = ctx_of( $caller_cfg, 'settle' );
my $plan = $reg->class_for('pay.settle')->new( ctx => $ctx, params => {
    provider => 'stripe', provider_id => $prov->{id}, order => $oname, access_token => $got, version => $r->{version}, amount => $total, currency => 'GBP', payment_intent => $pi,
    charge => "ch_MADEUP_$stamp", checkout_session => "cs_MADEUP_$stamp", balance_transaction => "txn_MADEUP_$stamp", fee => '0.46', fee_currency => 'GBP', net => '13.94',
    paid_at => '2026-12-02T09:05:00Z', livemode => 'false', postings => $postings } )->run;
is( $plan->changes->[0]{bucket}, 'record', 'pay.settle accepts the token pay.payable gave: its plan is bucket record' );
is( $plan->acts_for->{person}, 'none', '... made for no person' );
is( scalar @{ $odoo->model('payment.transaction')->search_read( [ [ 'provider_reference', '=', $pi ] ], ['id'] ) }, 0, 'nothing was applied: Odoo holds no transaction for the PaymentIntent' );
my $wplan = caught { $reg->class_for('pay.settle')->new( ctx => ctx_of( $caller_cfg, 'settle' ), params => {
    provider => 'stripe', provider_id => $prov->{id}, order => $oname, access_token => "wrong-$stamp", version => $r->{version}, amount => $total, currency => 'GBP', payment_intent => "${pi}2",
    charge => 'ch_MADEUP', checkout_session => 'cs_MADEUP', balance_transaction => 'txn_MADEUP', fee => '0.46', fee_currency => 'GBP', net => '13.94',
    paid_at => '2026-12-02T09:05:00Z', livemode => 'false', postings => $postings } )->run };
ok( ref $wplan && $wplan->can('code') && $wplan->code eq 'not-found', 'a wrong token is refused by pay.settle too: not-found' );

# ---- no file the run wrote holds the token -------------------------------------------------------------------------------------------------------
{
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p (@secrets) { push @hits, $f if index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'no password, key or access token is in any of the ' . scalar(@files) . ' files the run wrote (report.json, plans, journals, audit log)' );
    my ($rep) = grep { m{/runs-svc/.*report\.json\z} } @files;
    ok( $rep, 'the pay.payable run left its report.json' );
    ok( !exists JSON::PP->new->decode( slurp($rep) )->{access_token}, '... without the secret field' ) if $rep;
}

END {
    local $@;
    return if !$odoo || !$oid;
    eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$oid] ], { context => { disable_cancel_warning => 1 } } ) };    # the harness, as the administrator: the lab basket is cancelled
    diag "stamp $stamp: $oname cancelled by the harness";
}

done_testing;
