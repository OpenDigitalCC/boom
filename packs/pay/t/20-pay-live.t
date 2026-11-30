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
# service login holds (Sales User and Billing, nothing more); and S-0.1 as a regression: the login cannot create a payment.transaction.
# Everything is made and read through the service login or the consumer's own: the administrator's config is used for one read, the id of
# the provider, and nothing is written with it. Stripe is never called: nothing here makes a transaction, and any PaymentIntent id would be
# made up under the stamp. The quotations are cancelled at the end (the login deletes none).
#
#   ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=/srv/projects/odoo/oom/tmp/ops-shop18.conf [ODOO_OOM_PAY_DIR=<dir with ops-shop18-service.conf and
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
        runs_dir => "$tmp/runs-consumer", allow_writes => 0, approval => 'none', actor => 'live-pay:consumer', cache => 0,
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
    ok( !defined $r->{providers}, 'the service login cannot read providers on 18.0 (Settings only): providers is null' );
    like( $r->{providers_reason} // '', qr/Payment Provider/, '... and the reason is Odoo\'s refusal' );
    fact( 'choices', scalar( @{ $r->{journals} } ) . ' journals (' . join( ', ', map { "$_->{id} $_->{name}" } @{ $r->{journals} } ) . '), ' . scalar( @{ $r->{method_lines} } ) . ' method lines, providers null: ' . ( $r->{providers_reason} // '' ) );
}

# ---- the rights the login uses: Sales User and Billing, no more --------------------------------------------------------------------
{
    my %want = (
        'payment.transaction' => [ 1, 1, 1, 0 ], 'payment.provider' => [ 0, 0, 0, 0 ], 'payment.method' => [ 1, 0, 0, 0 ], 'payment.token' => [ 1, 0, 0, 0 ],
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

# ---- S-0.1 holds: the login cannot make a payment.transaction ----------------------------------------------------------------------
{
    my $a = odoo_for($admin);
    my ($provider) = @{ $a->model('payment.provider')->search_read( [ [ 'code', '=', 'stripe' ] ], [ 'name', 'state' ] ) };
    my ($method) = @{ $a->model('payment.method')->search_read( [ [ 'code', '=', 'card' ] ], ['name'], context => { active_test => $F }, limit => 1 ) };
    SKIP: {
        skip 'no Stripe provider or card method on this instance', 2 if !$provider || !$method;
        fact( 'the provider', "Stripe is $provider->{state} (this test never changes it)" );
        my $A2 = read_order( $so{A} );
        my $before = scalar @{ $svc->model('payment.transaction')->search( [ [ 'sale_order_ids', 'in', [ $so{A} ] ] ] ) };
        my $e = caught { $svc->model('payment.transaction')->create( { provider_id => $provider->{id}, payment_method_id => $method->{id}, reference => "$stamp-S01",
            amount => $A2->{amount_total}, currency_id => $A2->{currency_id}[0], partner_id => $partner, provider_reference => "pi_MADEUP_$stamp", sale_order_ids => [ [ 6, 0, [ $so{A} ] ] ] } ) };
        ok( $e, 'S-0.1: the service login cannot create a payment.transaction' );
        like( msg($e), qr/not allowed to access 'Payment Provider' \(payment\.provider\)/, '... Odoo\'s refusal names the provider model' );
        is( scalar @{ $svc->model('payment.transaction')->search( [ [ 'sale_order_ids', 'in', [ $so{A} ] ] ] ) }, $before, '... and nothing was made' );
        fact( 'S-0.1', ( msg($e) =~ s/\s+/ /gr ) );
        # what the order's payable answer says of it: no transaction
        is_deeply( payable( order => $A2->{name}, access_token => "tok-$stamp-A" )->{transactions}, [], 'the order has no transaction' );
    }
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
        eval { $svc->model('sale.order')->call( 'action_cancel', [ [ $so{$k} ] ] ) };
        diag "LEFT sale.order $so{$k} ($k): $@" if $@;
    }
    diag "stamp $stamp: quotations cancelled";
}

done_testing;
