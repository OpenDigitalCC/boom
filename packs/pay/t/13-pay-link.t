use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib', 'packs/pay/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Test::PayFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

# pay-62 (docs/specs/shop-62.md, piece 4) offline: pay.link answers the address of the site's pay page for an order, with the order's access token. The
# order must be payable as pay.payable decides it, the website must have a domain, the values are URL-encoded, an order with no token is given one when the
# plan is applied (a random UUID), and neither the url nor the token is in any file the run writes. It runs as the service login, never as a visitor's.
# Run from the repository root: ./scripts/run-tests.sh --pack pay

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::PayFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
my $n = 0;
spew( "$tmp/svc.key", "$K{paysvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = paysvc\napi_key_file = $tmp/svc.key\n" );
sub cfg (%o) {
    $n++;
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, service_only_allow => 'pay.link', %o );
}
sub person ( $fake, $login ) {
    my $cfg = cfg();
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
sub link_plan ( $ctx, %p ) { $reg->class_for('pay.link')->new( ctx => $ctx, params => \%p )->run }
my $m = 0;
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%04d', $tmp, ++$m;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'test' );
    my $r = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    $r->save("$dir/result.json");
    return ( $r, $dir );
}
sub go ( $ctx, %p ) { my $plan = link_plan( $ctx, %p ); my ( $r, $dir ) = apply( $ctx, $plan ); return ( $plan, $r, $dir ) }
sub ret ($res) { $res->custom->[0]{returned} }
sub files_under (@dirs) {
    my @f;
    File::Find::find( { no_chdir => 1, wanted => sub { push @f, $File::Find::name if -f } }, grep { -d } @dirs );
    return sort @f;
}

# ---- the operation ---------------------------------------------------------------------------------------------------------------
{
    my $c = $reg->class_for('pay.link');
    my %packs = $reg->packs;
    is( $packs{pay}{version}, '1.4.0', 'pay is 1.4.0' );
    is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/pay') ], [], 'only the public contract is used' );
    ok( $c->writes && !$c->acts_for && $c->service_only, 'pay.link writes (the token), and runs as the service credential alone: service_only, no person' );
    is( $c->service_reason, 'staff-pay-link', '... for the reason staff-pay-link' );
    is_deeply( [ sort keys %{ $c->params } ], [qw(order path website)], 'it takes order, path and website' );
    ok( $c->params->{order}{required} && $c->params->{path}{required} && !$c->params->{website}{required}, '... order and path are required' );
    is_deeply( $c->secret_fields, [ 'url', 'access_token' ], 'url and access_token are its secret fields' );
}

my $f   = Odoo::Test::PayFixture->world();
my $svc = sub { person( $f, 'paysvc' ) };
my $token_of = sub ($id) { $f->record( 'sale.order', $id )->{access_token} };

# ---- an order that holds its token ----------------------------------------------------------------------------------------------
{
    my ( $plan, $res ) = go( $svc->(), order => 'S00001', path => '/pay' );
    ok( $res->ok, 'a payable order with a token: the plan applies' ) or diag( JSON::PP->new->canonical->encode( $res->to_hash->{failed_changes} ) );
    is( ret($res)->{url}, 'https://shop.example/pay?order=S00001&access_token=TOK-ALICE-ONE', '... the url is the website\'s domain, the path, the order and the token' );
    is( ret($res)->{access_token}, 'TOK-ALICE-ONE', '... and the token is in the answer' );
    is( $token_of->(1), 'TOK-ALICE-ONE', '... the order\'s token is as it was' );
    is_deeply( [ map { $_->{bucket} } @{ $plan->changes } ], ['link'], '... one change, in the bucket link' );
    unlike( JSON::PP->new->canonical->encode( $plan->to_hash ), qr/TOK-ALICE-ONE|shop\.example\/pay\?/, '... the plan holds neither the token nor the url' );
    like( $plan->changes->[0]{line}, qr{make the pay link for S00001 at shop\.example/pay(?:; revert: none)?\z}, '... it says what it will make' );
}

# ---- an order with no token gets one, a random UUID, when the plan is applied ---------------------------------------------------
{
    my $plan = link_plan( $svc->(), order => 'S00012', path => '/pay' );
    like( $plan->changes->[0]{line}, qr/no access token, one is made when this is applied/, 'an order with none: the plan says one is made at the apply' );
    ok( !defined $f->record( 'sale.order', 12 )->{access_token}, '... and the plan made none' );
    my ($res) = apply( $svc->(), $plan );
    ok( $res->ok, '... the apply works' );
    my $tok = $token_of->(12);
    like( $tok, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, '... a random version 4 UUID, as the shop pack makes a basket\'s' );
    is( ret($res)->{access_token}, $tok, '... which is the one in the answer' );
    is( ret($res)->{url}, "https://shop.example/pay?order=S00012&access_token=$tok", '... and in the url' );
    my ( undef, $again ) = go( $svc->(), order => 'S00012', path => '/pay' );
    is( ret($again)->{access_token}, $tok, '... asked again the same token is used, none is made' );
}

# ---- encoding ---------------------------------------------------------------------------------------------------------------------
{
    $f->insert( 'sale.order', { id => 40, name => "S 99/\x{e9}&=", partner_id => 70, state => 'draft', currency_id => 1, amount_total => 5, amount_untaxed => 5, amount_tax => 0, website_id => 1,
        access_token => 'a b+c/d~e_f.g-h', order_line => [], write_date => '2026-11-30 09:00:00' } );
    my ( undef, $res ) = go( $svc->(), order => "S 99/\x{e9}&=", path => '/pay/here' );
    is( ret($res)->{url}, 'https://shop.example/pay/here?order=S%2099%2F%C3%A9%26%3D&access_token=a%20b%2Bc%2Fd~e_f.g-h', 'the values are URL-encoded (UTF-8, unreserved characters kept), the path as given' );
}

# ---- the website's domain ----------------------------------------------------------------------------------------------------------
{
    my ( undef, $r3 ) = go( $svc->(), order => 'S00001', path => '/pay', website => 3 );
    is( ret($r3)->{url}, 'https://third.example/pay?order=S00001&access_token=TOK-ALICE-ONE', 'a domain Odoo holds with its scheme and a slash is the host: https://<domain><path>' );
    my $e = caught { link_plan( $svc->(), order => 'S00001', path => '/pay', website => 2 ) };
    is( code_of($e), 'refused/no-domain', 'a website with no domain is refused/no-domain' );
    like( msg($e), qr/website Second has no domain/, '... naming the website' );
    is( code_of( caught { link_plan( $svc->(), order => 'S00001', path => '/pay', website => 99 ) } ), 'refused/no-website', 'a website that is not there is refused/no-website' );
}

# ---- the path ----------------------------------------------------------------------------------------------------------------------
for my $bad ( 'pay', '', '/pay?x=1', '/pay#top', '/pay now', "/pay\n", 'https://evil.example/pay', '/' . ( 'a' x 600 ) ) {
    ( my $shown = $bad ) =~ s/\n/\\n/g;
    $shown = substr( $shown, 0, 20 );
    is( code_of( caught { link_plan( $svc->(), order => 'S00001', path => $bad ) } ), 'usage/', "path '$shown' is usage" );
}
is( code_of( caught { link_plan( $svc->(), order => '', path => '/pay' ) } ), 'usage/', 'an empty order is usage' );

# ---- the order must be payable as pay.payable decides it ---------------------------------------------------------------------------
for my $case ( [ S00002 => 'cancelled' ], [ S00003 => 'already-paid' ], [ S00004 => 'expired' ], [ S00005 => 'nothing-to-pay' ], [ S00006 => 'not-a-quotation' ], [ S00007 => 'already-paid' ] ) {
    my ( $name, $why ) = @$case;
    my $e = caught { link_plan( $svc->(), order => $name, path => '/pay' ) };
    is( code_of($e), "refused/$why", "$name is refused/$why, as pay.payable says" );
    my $p = $reg->class_for('pay.payable')->new( ctx => person( $f, 'alice@x.example' ), params => { order => $name, access_token => $f->record( 'sale.order', $name =~ /(\d+)/ && $1 + 0 )->{access_token} } )->run;
    is( $p->{refusal}, $why, '... the same word pay.payable gives' );
}
is( code_of( caught { link_plan( $svc->(), order => 'S99999', path => '/pay' ) } ), 'refused/not-found', 'an order that is not there is refused/not-found' );
{
    # an order that was payable when planned and is not when applied is refused at the apply
    my $plan = link_plan( $svc->(), order => 'S00011', path => '/pay' );
    $f->record( 'sale.order', 11 )->{state} = 'cancel';
    my $e = caught { apply( $svc->(), $plan ) };
    like( msg($e), qr/plan is stale.*state: sent -> cancel/, 'an order cancelled between the plan and the apply: the runner refuses the stale plan' );
    $f->record( 'sale.order', 11 )->{state} = 'sent';
}

# ---- who may run it: the service credential alone; the request's own credential, a portal login's included, is accepted and not used -----------------------
for my $who ( 'alice@x.example', 'carol@y.example' ) {
    my $plan = link_plan( person( $f, $who ), order => 'S00001', path => '/pay' );
    is( $plan->acts_for->{person}, 'none', "a request as $who runs it for no person" );
    is( $plan->acts_for->{reason}, 'staff-pay-link', '... with the reason staff-pay-link' );
    unlike( JSON::PP->new->canonical->encode( $plan->to_hash ), qr/TOK-/, '... and the plan holds no token' );
    my ($res) = apply( person( $f, $who ), $plan );
    ok( $res->ok, '... and applies with the service credential' );
    is( ret($res)->{url}, 'https://shop.example/pay?order=S00001&access_token=TOK-ALICE-ONE', '... the same url' );
}
{
    my $mk = sub (%o) { my $c = cfg(%o); Odoo::Ops::Trail->reset; mkdir $c->get('runs_dir'); Odoo::Ops::Context->new( config => $c, credential => { login => 'alice@x.example', api_key => $K{'alice@x.example'} }, transport => $f, retries => [0], service_args => { transport => $f, retries => [0] } ) };
    my $e = caught { link_plan( $mk->( service_only_allow => undef ), order => 'S00001', path => '/pay' ) };
    is( code_of($e), 'refused/not-permitted', 'without service_only_allow it is refused/not-permitted' );
    like( msg($e), qr/service_only_allow/, '... naming the key' );
    is( code_of( caught { link_plan( $mk->( service_only_allow => 'shop.abandoned' ), order => 'S00001', path => '/pay' ) } ), 'refused/not-permitted', '... and when the list names other operations only' );
    is( code_of( caught { link_plan( $mk->( act_as_conf => undef ), order => 'S00001', path => '/pay' ) } ), 'refused/no-service-credential', 'without a service credential it is refused/no-service-credential' );
    my $plan = link_plan( $svc->(), order => 'S00001', path => '/pay' );
    $e = caught { apply( $mk->( service_only_allow => undef ), $plan ) };
    is( code_of($e), 'refused/not-permitted', 'an apply under a config that does not allow it is refused/not-permitted' );
}

# ---- the secret: in the caller's answer only ---------------------------------------------------------------------------------------
{
    my $f2 = Odoo::Test::PayFixture->world();
    local $Odoo::Test::PayFixture::FAKE = $f2;
    my $dir = "$tmp/secret";
    mkdir $dir;
    my $ctx = person( $f2, 'paysvc' );
    my $plan = link_plan( $ctx, order => 'S00012', path => '/pay' );
    my ( $res, $rdir ) = apply( $ctx, $plan );
    my $tok = $f2->record( 'sale.order', 12 )->{access_token};
    my $url = ret($res)->{url};
    ok( $tok && $url, 'the answer carries the url and the token' );
    my @files = files_under($tmp);
    my @hits  = grep { my $t = slurp($_); index( $t, $tok ) >= 0 || index( $t, 'access_token=' ) >= 0 } @files;
    is_deeply( \@hits, [], '... and neither is in any file the run wrote (plan, journal, result, audit, run records): ' . scalar(@files) . ' files searched' );
    ok( scalar( grep { /journal\.jsonl\z/ } @files ) && scalar( grep { /result\.json\z/ } @files ), '... the journal and result were among them' );
}

done_testing;
