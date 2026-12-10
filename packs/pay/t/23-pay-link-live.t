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

# pay-62 live on an Odoo 18.0 shop instance (shop18), docs/specs/shop-62.md piece 4: pay.link as the service login. The run makes a website of its own
# (oom-test-<stamp>, with a domain), and a quotation on it for the consumer with no access token; the link's plan is read, nothing is written until the apply;
# the apply gives the order a token (read by the harness as the administrator, and equal to the one in the answer) and the url is the website's domain, the
# path, the order and the token, encoded. A website with no domain, a cancelled order, and a request as the visitor and the consumer are refused. No file the
# run wrote holds the token or the url. The token is never printed: its length and a hash prefix only.
#
#   ODOO_OOM_LIVE_PAY=1 ODOO_OOM_OPS_CONF=<administrator ops config> ODOO_OOM_SHOP_NAME=shop18 ODOO_OOM_PAY_DIR=<dir with the ops-shop18-*.conf role files>
#   prove -l packs/pay/t/23-pay-link-live.t
#
# Run from the repository root. What the run made (the order, the website) is cancelled and removed at the end by the harness.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }
$ENV{OOM_STRICT_CALLS} = 1;

plan skip_all => 'set ODOO_OOM_LIVE_PAY=1 to run the pay-62 live test' if ( $ENV{ODOO_OOM_LIVE_PAY} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $name = $ENV{ODOO_OOM_SHOP_NAME} // 'shop18';
plan skip_all => "set ODOO_OOM_OPS_CONF to the administrator ops config of $name" if !-r $conf_path;
my $dir = $ENV{ODOO_OOM_PAY_DIR} // $ENV{ODOO_OOM_SHOP_DIR} // '';
plan skip_all => "set ODOO_OOM_PAY_DIR to the directory holding the $name role configs" if !-r "$dir/ops-$name-service.conf" || !-r "$dir/ops-$name-visitor.conf" || !-r "$dir/ops-$name-consumer.conf";

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $tmp = tempdir( 'pay62-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
mkdir "$tmp/runs-$_" for qw(service visitor consumer);
my $reg = Odoo::Ops::Registry->new( pack_dirs => [ Cwd::abs_path('packs') ] );

sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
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
my $stamp = 'P62' . substr( time, -6 );
diag "stamp $stamp, tmp $tmp";

my $audit = "$tmp/audit.jsonl";
my %cfg   = map { $_ => Odoo::Ops::Config->load("$dir/ops-$name-$_.conf") } qw(service visitor consumer);
my @secrets = grep { length } secret($admin), map { secret( $cfg{$_} ) } sort keys %cfg;

sub role_cfg ($role) {
    my $c = $cfg{$role};
    return Odoo::Ops::Config->new( ( map { $_ => $c->get($_) } grep { defined $c->get($_) } qw(url db login credential password_file api_key_file ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs-$role", allow_writes => 1, approval => 'none', actor => "live-pay62:$role", cache => 0,
        act_as_conf => "$dir/ops-$name-service.conf", audit_log => $audit, audit_level => 'transaction' );
}
sub ctx_of ($role) {
    Odoo::Ops::Trail->reset;
    my $c = $cfg{$role};
    my %cred = defined $c->get('password_file') ? ( login => $c->get('login'), password => secret($c) ) : ( login => $c->get('login'), api_key => secret($c) );
    return Odoo::Ops::Context->new( config => role_cfg($role), credential => {%cred} );
}
my $n = 0;
sub plan_as ( $role, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of($role), params => \%p )->run }
sub go_as ( $role, $op, %p ) {
    my $ctx  = ctx_of($role);
    my $plan = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    my $d    = sprintf '%s/runs-%s/run%03d', $tmp, $role, ++$n;
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => "live-pay62:$role" );
    my $r = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $d );
    $r->save("$d/result.json");
    return ( $plan, $r );
}

my ( $site, $site2, $oid, $oname );
my ($prod) = @{ $odoo->model('product.product')->search_read( [ [ 'default_code', '=', 'SHP-ALM-KG' ] ], ['name'] ) };
ok( $prod, 'a stocked, published product is there' );
my ($cust_user) = @{ $odoo->model('res.users')->search_read( [ [ 'login', '=', $cfg{consumer}->get('login') ] ], [ 'partner_id' ] ) };
ok( $cust_user, 'the consumer\'s partner is read (the harness)' );
$site  = $odoo->model('website')->create( { name => "oom-test-$stamp", domain => "oom62-$stamp.localhost" } );
$site2 = $odoo->model('website')->create( { name => "oom-test-$stamp-nodomain" } );
$oid   = $odoo->model('sale.order')->create( { partner_id => $cust_user->{partner_id}[0], website_id => $site, order_line => [ [ 0, 0, { product_id => $prod->{id}, product_uom_qty => 1 } ] ] } );
my ($row) = @{ $odoo->model('sale.order')->read( [$oid], [ 'name', 'access_token' ] ) };
$oname = $row->{name};
diag "order $oname on website $site";
ok( !$row->{access_token}, 'the order the harness made holds no access token' );

# ---- plan, then apply ------------------------------------------------------------------------------------------------------------------
my $plan = plan_as( 'service', 'pay.link', order => $oname, path => '/pay', website => $site );
is_deeply( [ map { $_->{bucket} } @{ $plan->changes } ], ['link'], 'pay.link plans one change, bucket link, as the service login' );
like( $plan->changes->[0]{line}, qr/no access token, one is made when this is applied/, '... saying a token is made at the apply' );
ok( !$odoo->model('sale.order')->read( [$oid], ['access_token'] )->[0]{access_token}, '... and the plan wrote none' );
my ( undef, $res ) = go_as( 'service', 'pay.link', order => $oname, path => '/pay', website => $site );
ok( $res->ok, 'the apply works' ) or diag JSON::PP->new->canonical->encode( $res->to_hash );
my $ret   = $res->custom->[0]{returned};
my $held  = $odoo->model('sale.order')->read( [$oid], ['access_token'] )->[0]{access_token} // '';
push @secrets, $held, $ret->{url} // '';
ok( length $held, 'Odoo now holds a token on the order' );
like( $held, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, '... a version 4 UUID' );
is( $ret->{access_token}, $held, '... the one in the answer' );
is( $ret->{url}, "https://oom62-$stamp.localhost/pay?order=$oname&access_token=$held", '... and the url is the website\'s domain, the path, the order and the token' );
fact( 'token', tag($held) . ' (not shown)' );

# ---- asked again: the token stays ----------------------------------------------------------------------------------------------------------
my ( undef, $again ) = go_as( 'service', 'pay.link', order => $oname, path => '/pay', website => $site );
is( $again->custom->[0]{returned}{access_token}, $held, 'asked again the order\'s token is the same' );

# ---- the facts pay.payable decides ---------------------------------------------------------------------------------------------------------------
is( code_of( caught { plan_as( 'service', 'pay.link', order => $oname, path => '/pay', website => $site2 ) } ), 'refused/no-domain', 'a website with no domain is refused/no-domain' );
is( code_of( caught { plan_as( 'service', 'pay.link', order => 'S99999999', path => '/pay', website => $site ) } ), 'refused/not-found', 'an order that is not there is refused/not-found' );
is( code_of( caught { plan_as( 'service', 'pay.link', order => $oname, path => 'pay', website => $site ) } ), 'usage/', 'a path with no leading slash is usage' );
is( code_of( caught { plan_as( 'visitor', 'pay.link', order => $oname, path => '/pay', website => $site ) } ), 'refused/service-only', 'a request as the visitor login is refused/service-only' );
is( code_of( caught { plan_as( 'consumer', 'pay.link', order => $oname, path => '/pay', website => $site ) } ), 'refused/service-only', 'a request as the consumer is refused/service-only' );
$odoo->execute_kw( 'sale.order', 'action_cancel', [ [$oid] ], { context => { disable_cancel_warning => 1 } } );
is( code_of( caught { plan_as( 'service', 'pay.link', order => $oname, path => '/pay', website => $site ) } ), 'refused/cancelled', 'a cancelled order is refused/cancelled' );

# ---- no file the run wrote holds the token or the url ---------------------------------------------------------------------------------------------------
{
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p ( grep { length } @secrets, 'access_token=' ) { push @hits, $f if index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'no password, key, access token or url is in any of the ' . scalar(@files) . ' files the run wrote (plans, journals, results, audit log)' );
    ok( scalar( grep { /journal\.jsonl\z/ } @files ), '... the journal was among them' );
}

END {
    local $@;
    return if !$odoo || !$stamp;
    if ($oid) {
        my $s = eval { $odoo->model('sale.order')->read( [$oid], ['state'] )->[0]{state} } // 'cancel';
        eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$oid] ], { context => { disable_cancel_warning => 1 } } ) } if $s ne 'cancel';
    }
    eval { $odoo->model('website')->unlink( [ grep { $_ } $site, $site2 ] ) };
    diag "LEFT websites: $@" if $@;
    diag "stamp $stamp: " . ( $oname // '-' ) . ' cancelled and the websites removed by the harness';
}

done_testing;
