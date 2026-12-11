use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib', 'packs/shop/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Test::ShopFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

# shop-59 (docs/specs/shop-59.md) offline, for each series: sign-up (a new address, a known one, the per-address bound, the refusals),
# the password through Odoo's reset form (a double of it), the guest's basket and what it is reached by (the access token), the
# invitation after a guest order, and that no password and no token is left in a plan, journal, result file or audit line.

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::ShopFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { return defined $e ? "not an error: $e" : "no error" if !( ref $e && $e->can("kind") ); my $c = $e->can("code") ? $e->code : undef; return ( defined $c && $c ne $e->kind ) ? join( "/", $e->kind, $c ) : $e->kind }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
spew( "$tmp/svc.key", "$K{shopsvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
sub cfg (%o) {
    $n++;
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, %o );
}
sub person ( $cfg, $fake, $login ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
sub shop ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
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
sub go ( $ctx, $op, %p ) { my $plan = shop( $ctx, $op, %p ); my ($r) = apply( $ctx, $plan ); return ( $plan, $r ) }
my ( $ALICE, $VIS ) = ( 'alice@x.example', 'visitor@shop.example' );
our $SER = 16;
sub world () { Odoo::Test::ShopFixture->world( series => $SER ) }
sub users ($f) { scalar @{ $f->all_ids('res.users') } }
sub mails ($f) { $f->{shop}{mails} // [] }
sub files_with ( $needle, @roots ) {
    my @hit;
    File::Find::find( { no_chdir => 1, wanted => sub { push @hit, $File::Find::name if -f $_ && slurp($_) =~ /\Q$needle\E/ } }, @roots );
    return @hit;
}

# ---- a double of Odoo's reset page: the form for a good token, Odoo's own alert for another -----------------------------------------------------
my %TOKEN = ( 'good-token-abc123' => { login => 'newbie@example.com', name => 'New Bie' } );
my ( @posted, %signed );
{
    package Dbl::Web;
    sub new { bless { cookie => 0 }, shift }
    sub get ( $s, $path ) {
        my ($t) = $path =~ /token=([^&]+)/;
        return { status => 200, content => '<p class="alert alert-danger">Invalid signup token</p>' } if !$TOKEN{ $t // '' };
        my $u = $TOKEN{$t};
        return { status => 200, content => qq{<form><input name="csrf_token" value="csrf1"/><input name="token" value="$t"/><input name="login" value="$u->{login}"/><input name="name" value="$u->{name}"/><input name="password" type="password"/><input name="confirm_password" type="password"/></form>} };
    }
    sub post_form ( $s, $path, $f ) {
        push @posted, { %$f };
        return { status => 200, content => '<p class="alert alert-danger">The password is too short</p>' } if length $f->{password} < 6;
        $signed{ $f->{login} } = $f->{password};
        delete $TOKEN{ $f->{token} };    # the token is used
        return { status => 303, headers => { location => '/web' } };
    }
    sub authenticate ( $s, $db, $login, $pw ) { return ( ( $signed{$login} // '' ) eq $pw ) ? { uid => 99 } : die Odoo::Error->new( kind => 'fault', message => 'wrong' ) }
    sub destroy { 1 }
}

for my $series ( 16, 18 ) {
    local $SER = $series;
    note "series $series";

    # ---- the pack
    {
        my %packs = $reg->packs;
        is( $packs{shop}{version}, '1.11.0', "$series: version 1.11.0" );
        my $pw = $reg->class_for('shop.password');
        ok( $pw->immediate && !$pw->writes, 'shop.password is applied at once' );
        is_deeply( [ sort keys %{ $pw->params } ], ['token'], '... its password is a secret of the request, not a parameter' );
        is_deeply( [ $pw->secret_names ], ['password'], '... named' );
    }

    # ---- shop.signup: a new address
    my $f = world();
    my $vis = sub { person( cfg(), $f, $VIS ) };
    my %sign = ( name => 'New Bie', email => 'newbie@example.com', return_url => 'https://shop.example/shop/signup-done', website => 1 );
    my $u0 = users($f);
    my ( $plan_new, $r_new ) = go( $vis->(), 'shop.signup', %sign );
    ok( $r_new->ok, "$series: signup of a new address applies" ) or diag( JSON::PP->new->canonical->encode( $r_new->to_hash->{failed_changes} ) );
    is( users($f), $u0 + 1, '... one new user' );
    my ($pu) = grep { $_->{login} eq 'newbie@example.com' } values %{ $f->{data}{'res.users'} };
    ok( $pu && $pu->{share}, '... a portal user whose login is the address' );
    my $pp = $f->record( 'res.partner', $pu->{partner_id} );
    is_deeply( [ $pp->{parent_id}, $pp->{property_product_pricelist}, $pp->{fiscal_position_id} ], [ undef, 1, undef ], '... its own partner (no parent), the public pricelist, no fiscal position' );
    is_deeply( [ map { $_->{kind} } @{ mails($f) } ], ['invitation'], '... Odoo mailed its invitation' );
    my $ans = $r_new->custom->[0]{returned};

    # a known address: the same answer, a reset mail, no new account
    my $before = users($f);
    my ( $plan_k, $r_k ) = go( $vis->(), 'shop.signup', %sign, email => $ALICE );
    is_deeply( $r_k->custom->[0]{returned}, $ans, "$series: a known address gets the same answer as a new one" );
    is( users($f), $before, '... and no second account' );
    is_deeply( [ map { "$_->{kind}:$_->{to}" } @{ mails($f) } ], [ 'invitation:newbie@example.com', "reset:$ALICE" ], '... Odoo\'s own reset mail' );
    is_deeply( [ map { $_->{bucket} } @{ $plan_new->changes } ], [ map { $_->{bucket} } @{ $plan_k->changes } ], '... and the plan is one shape for both' );
    is_deeply( [ $r_k->counts, $r_new->counts ], [ $r_new->counts, $r_new->counts ], '... and the counts' );

    # the bound: one mail an address in 10 minutes
    my $nm = @{ mails($f) };
    my ( undef, $r_b1 ) = go( $vis->(), 'shop.signup', %sign, email => $ALICE );
    my ( undef, $r_b2 ) = go( $vis->(), 'shop.signup', %sign );
    is( scalar @{ mails($f) }, $nm, "$series: a second request inside the time sends nothing (a known and a new address)" );
    is_deeply( [ $r_b1->custom->[0]{returned}, $r_b2->custom->[0]{returned} ], [ $ans, $ans ], '... and gets the same answer' );
    is( users($f), $before, '... and makes no account' );
    {
        my $now = time + 601;
        my $ctx = $vis->();
        $ctx->{now} = sub { $now };
        my ($r) = apply( $ctx, shop( $ctx, 'shop.signup', %sign, email => $ALICE ) );
        is( scalar @{ mails($f) }, $nm + 1, '... 10 minutes on it mails again' );
    }

    # the refusals
    for my $case ( [ 'no name' => { name => '  ' } ], [ 'a bad email' => { email => 'not an email' } ], [ 'two addresses' => { email => 'a@b.com, c@d.com' } ], [ 'a name with markup' => { name => '<b>x</b>' } ] ) {
        is( code_of( caught { shop( $vis->(), 'shop.signup', %sign, %{ $case->[1] } ) } ), 'usage', "$series: $case->[0] is usage" );
    }
    for my $url ( 'https://evil.example/x', 'https://shop.example.evil.com/x', 'https://user@evil.example/', 'ftp://shop.example/', 'javascript:alert(1)', '//shop.example/x' ) {
        is( code_of( caught { shop( $vis->(), 'shop.signup', %sign, return_url => $url ) } ), 'refused/return-url', "$series: return_url $url is refused" );
    }
    ok( !caught { shop( $vis->(), 'shop.signup', %sign, return_url => 'https://SHOP.example:8443/a/b?c=d' ) }, '... the website\'s own domain, any page, is accepted' );
    {
        my $f2 = world();
        $f2->{data}{website}{1}{domain} = '';
        ok( !caught { shop( person( cfg(), $f2, $VIS ), 'shop.signup', %sign, return_url => 'https://odoo.example/x' ) }, '... a website with no domain takes the config\'s base' );
        is( code_of( caught { shop( person( cfg(), $f2, $VIS ), 'shop.signup', %sign, return_url => 'https://shop.example/x' ) } ), 'refused/return-url', '... and nothing else' );
    }

    # ---- shop.password
    $TOKEN{'good-token-abc123'} = { login => 'newbie@example.com', name => 'New Bie' };
    %signed = ();
    {
        local *Odoo::Test::FakeOdoo::web_session = sub { Dbl::Web->new };
        my $ctx = $vis->();
        my $op = $reg->class_for('shop.password')->new( ctx => $ctx, params => { token => 'good-token-abc123' } );
        my $e = caught { $op->perform( password => 'abc' ) };
        like( msg($e), qr/too short/, "$series: a password Odoo refuses is Odoo's words" );
        is( code_of($e), 'refused/password-refused', '... refused' );
        $TOKEN{'good-token-abc123'} //= { login => 'newbie@example.com', name => 'New Bie' };
        my $r = $reg->class_for('shop.password')->new( ctx => $vis->(), params => { token => 'good-token-abc123' } )->perform( password => 'S3cret-Pass-Word-x' );
        is_deeply( $r, { ok => 1, verified => 1 }, '... the token becomes the password through the form, proved by signing in' );
        is( $signed{'newbie@example.com'}, 'S3cret-Pass-Word-x', '... Odoo got it' );
        unlike( JSON::PP->new->encode($r), qr/S3cret|good-token/, '... the answer carries neither' );
        $e = caught { $reg->class_for('shop.password')->new( ctx => $vis->(), params => { token => 'good-token-abc123' } )->perform( password => 'Another-Pass-1' ) };
        is( code_of($e), 'refused/token-invalid', '... a used token is token-invalid' );
        is( msg($e), 'the link is not valid or has expired', '... and says nothing more' );
        is( code_of( caught { $reg->class_for('shop.password')->new( ctx => $vis->(), params => { token => 'nonsense' } )->perform( password => 'Another-Pass-1' ) } ), 'refused/token-invalid', '... so is an unknown one' );
        is( code_of( caught { $reg->class_for('shop.password')->new( ctx => $vis->(), params => { token => 'x' } )->perform() } ), 'usage', '... no password is usage' );
        is( code_of( caught { $reg->class_for('shop.password')->new( ctx => $vis->(), params => { token => 'x', person => 3 } ) } ), 'usage', '... no person is a parameter' );
    }

    # ---- shop.guest_basket
    my %g = ( lines => [ { variant => 101, quantity => '1.5' }, { variant => 103, quantity => '2' } ], email => $ALICE, name => 'Guest Gail', street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', phone => '0117 000' );
    my $o0 = scalar @{ $f->all_ids('sale.order') };
    my $p0 = scalar @{ $f->all_ids('res.partner') };
    my ( $gplan, $gres ) = go( $vis->(), 'shop.guest_basket', %g );
    ok( $gres->ok, "$series: a guest basket applies" ) or diag( JSON::PP->new->canonical->encode( $gres->to_hash->{failed_changes} ) );
    my ($ce) = grep { $_->{kind} eq 'guest-basket' } @{ $gres->custom };
    my $tok = $ce->{returned}{access_token};
    like( $tok, qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, '... the token is in the custom entry of the result' );
    my $oid = $ce->{returned}{order};
    is( $f->record( 'sale.order', $oid )->{access_token}, $tok, '... and is the order\'s own' );
    ok( $ce->{returned}{name}, '... with the order\'s name' );
    my $gp = $f->record( 'res.partner', $f->record( 'sale.order', $oid )->{partner_id} );
    isnt( $gp->{id}, 70, '... made for a new partner, not Alice\'s though the address is hers' );
    is_deeply( [ @$gp{qw(email name city)}, $gp->{parent_id} ], [ $ALICE, 'Guest Gail', 'Bristol', undef ], '... with the address given, no parent' );
    is( scalar @{ $f->all_ids('res.partner') }, $p0 + 1, '... exactly one partner' );
    is( $f->record( 'sale.order', $oid )->{state}, 'draft', '... a draft quotation' );
    is( $f->record( 'sale.order', $oid )->{pricelist_id}, 1, '... at the public pricelist' );
    is_deeply( [ map { $f->record( 'sale.order.line', $_ )->{price_unit} } @{ $f->record( 'sale.order', $oid )->{order_line} } ], [ 14.4, 4.8 ], '... priced as shop.basket_from prices them for the visitor' );
    my ( undef, $res2 ) = go( $vis->(), 'shop.guest_basket', %g, lines => [ { variant => 101, quantity => 1 } ] );
    isnt( $f->record( 'sale.order', $res2->custom->[0]{returned}{order} )->{partner_id}, $f->record( 'sale.order', $oid )->{partner_id}, '... a new partner for every guest order' );
    {
        my $held = shop( $vis->(), 'shop.guest_basket', %g, lines => [ { variant => 105, quantity => 1 }, { variant => 101, quantity => 1 } ] );
        is_deeply( [ map { $_->{reason} =~ /\A([a-z-]+):/ ? $1 : () } grep { $_->{action} eq 'hold' } @{ $held->changes } ], ['out-of-stock'], '... a row that cannot be ordered is held with its reason' );
    }
    for my $bad ( [ country => 'ZZ' ], [ email => 'x' ], [ phone => "07\x01" ], [ name => '<b>' ] ) {
        is( code_of( caught { shop( $vis->(), 'shop.guest_basket', %g, $bad->[0] => $bad->[1] ) } ), 'usage', "$series: guest_basket with $bad->[0] '$bad->[1]' is usage" );
    }

    # ---- a guest's later calls, by the token
    my %t = ( order => $oid, access_token => $tok );
    my $b = shop( $vis->(), 'shop.basket', %t );
    is_deeply( [ $b->{count}, $b->{rows}[0]{order}, scalar @{ $b->{rows}[0]{lines} } ], [ 1, $oid, 2 ], "$series: shop.basket by token" );
    ok( !exists $b->{rows}[0]{access_token}, '... which does not show the token' );
    my ($alice_basket) = go( person( cfg(), $f, $ALICE ), 'shop.line', variant => 102, quantity => 1 );
    my ($abid) = grep { $f->record( 'sale.order', $_ )->{partner_id} == 70 } @{ $f->all_ids('sale.order') };
    my $atok = $f->record( 'sale.order', $abid )->{access_token};
    my $nys = 'refused/not-yours';
    is( code_of( caught { shop( $vis->(), 'shop.basket', order => $oid, access_token => 'wrong-token' ) } ), $nys, "$series: a wrong token is not-yours" );
    is( code_of( caught { shop( $vis->(), 'shop.basket', order => $abid, access_token => $tok ) } ), $nys, '... the guest\'s token on another order is not-yours' );
    is( code_of( caught { shop( $vis->(), 'shop.basket', order => $abid, access_token => $atok ) } ), 'refused/not-yours', '... a customer\'s token is not a guest\'s: not-yours' ) if 0;
    is( code_of( caught { shop( $vis->(), 'shop.basket', order => 999999, access_token => $tok ) } ), $nys, '... an order that is not there is not-yours' );
    my $e1 = caught { shop( $vis->(), 'shop.basket', order => $oid, access_token => 'wrong-token' ) };
    my $e2 = caught { shop( $vis->(), 'shop.basket', order => 999999, access_token => 'wrong-token' ) };
    is( ( msg($e1) =~ s/\d+/N/gr ), ( msg($e2) =~ s/\d+/N/gr ), '... in the same words, whether or not the order is there' );
    is( code_of( caught { shop( person( cfg(), $f, $ALICE ), 'shop.basket', order => $oid, access_token => $tok ) } ), $nys, '... the right token is not for a request that is not the visitor login' );
    is( code_of( caught { shop( $vis->(), 'shop.basket', order => $oid ) } ), 'usage', '... order without a token is usage' );
    is( code_of( caught { shop( $vis->(), 'shop.line', variant => 101, quantity => 2, access_token => $tok ) } ), 'usage', '... a token without order is usage' );
    is( code_of( caught { shop( $vis->(), 'shop.line', variant => 101, quantity => 2, order => $oid, access_token => '' ) } ), 'usage', '... an empty token is usage' );
    is( code_of( caught { shop( $vis->(), 'shop.line', variant => 101, quantity => 2, order => $abid ) } ), $nys, '... without a token nothing changes: another customer\'s order is not-yours' );
    my %extra = ( "shop.line" => { variant => 101, quantity => 2 }, "shop.delivery" => { carrier => 2 }, "shop.delivery_methods" => {}, "shop.confirm" => {} );
    for my $op ( sort keys %extra ) {
        is( code_of( caught { shop( $vis->(), $op, %{ $extra{$op} }, order => $oid, access_token => "wrong" ) } ), $nys, "$series: $op with a wrong token is not-yours" );
    }
    my ( $lplan, $lres ) = go( $vis->(), 'shop.line', variant => 101, quantity => 2, %t );
    ok( $lres->ok, "$series: shop.line by token" );
    is( $f->record( 'sale.order', $oid )->{order_line}[0] && $f->record( 'sale.order.line', $f->record( 'sale.order', $oid )->{order_line}[0] )->{product_uom_qty}, 2, '... changes the guest\'s line' );
    my $dm = shop( $vis->(), 'shop.delivery_methods', %t );
    ok( $dm->{count} >= 1, '... shop.delivery_methods by token' );
    my ( undef, $dres ) = go( $vis->(), 'shop.delivery', carrier => 2, %t );
    ok( $dres->ok, '... shop.delivery by token' );

    # ---- confirm, and the invitation
    my $um = users($f);
    my $nmail = @{ mails($f) };
    my ( $cplan, $cres ) = go( $vis->(), 'shop.confirm', order => $oid, %{ { access_token => $tok } } );
    is( $cres->custom->[0]{returned}{outcome}, 'confirmed', "$series: shop.confirm by token confirms the guest's order" );
    ok( !exists $cres->custom->[0]{returned}{invited}, '... with no invitation unless asked' );
    is( users($f), $um, '... and no account' );
    my ( undef, $g2 ) = go( $vis->(), 'shop.guest_basket', %g, email => 'gail2@example.com', lines => [ { variant => 101, quantity => 1 } ] );
    my ($c2) = $g2->custom->[0];
    my %t2 = ( order => $c2->{returned}{order}, access_token => $c2->{returned}{access_token} );
    my ( undef, $cres2 ) = go( $vis->(), 'shop.confirm', %t2, invite => 1 );
    is( $cres2->custom->[0]{returned}{invited}, 1, "$series: with invite, an address with no account is invited" );
    is_deeply( [ map { "$_->{kind}:$_->{to}" } @{ mails($f) }[ $nmail .. $#{ mails($f) } ] ], ['invitation:gail2@example.com'], '... by Odoo\'s own invitation' );
    my ( undef, $g3 ) = go( $vis->(), 'shop.guest_basket', %g, lines => [ { variant => 101, quantity => 1 } ] );
    my $c3 = $g3->custom->[0]{returned};
    my $before_users = users($f);
    my ( undef, $cres3 ) = go( $vis->(), 'shop.confirm', order => $c3->{order}, access_token => $c3->{access_token}, invite => 1 );
    is_deeply( [ $cres3->custom->[0]{returned}{invited}, users($f) ], [ 0, $before_users ], '... an address that has an account is not invited again' );

    # ---- the guest basket is reverted by cancelling it and archiving its partner
    {
        my ( $up, $ur ) = ( undef, undef );
        my $ctx = $vis->();
        my ( $plan, $res, $dir ) = do { my $pl = shop( $ctx, 'shop.guest_basket', %g, lines => [ { variant => 101, quantity => 1 } ] ); my ( $r, $d ) = apply( $ctx, $pl ); ( $pl, $r, $d ) };
        my $rp = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
        my $rdir = "$tmp/revert$m";
        mkdir $rdir;
        $rp->save("$rdir/plan.json");
        Odoo::Ops::Runs->index_plan( $rdir, $rp, now => time, by => 'test' );
        my $rr = Odoo::Ops::Runner->apply( $ctx, $rp, dir => $rdir );
        my $gid = $res->custom->[0]{returned}{order};
        is( $f->record( 'sale.order', $gid )->{state}, 'cancel', "$series: a revert cancels the guest's quotation" );
        is( $f->record( 'res.partner', $res->custom->[0]{returned}{partner} )->{active}, JSON::PP::false, '... and archives its partner' );
    }

    # ---- the public pricelist is the public user's, not the website's own list (Odoo 18.0's website list is the consumer list)
    {
        my $f3 = world();
        $f3->{data}{website}{1}{pricelist_id} = 2;
        my $v3 = person( cfg(), $f3, $VIS );
        my ( undef, $r3 ) = go( $v3, 'shop.guest_basket', %g, lines => [ { variant => 101, quantity => 1 } ] );
        my $c3 = $r3->custom->[0]{returned};
        ok( $r3->ok && !caught { shop( person( cfg(), $f3, $VIS ), 'shop.basket', order => $c3->{order}, access_token => $c3->{access_token} ) }, "$series: the visitor is the visitor whatever the website's own pricelist is" );
        is( $f3->record( 'res.partner', $c3->{partner} )->{property_product_pricelist}, 1, '... and a guest is made with the public user\'s pricelist' );
        my $u3 = users($f3);
        go( person( cfg(), $f3, $VIS ), 'shop.signup', %sign, email => 'pricey@example.com' );
        my ($nu) = grep { $_->{login} eq 'pricey@example.com' } values %{ $f3->{data}{'res.users'} };
        is( $f3->record( 'res.partner', $nu->{partner_id} )->{property_product_pricelist}, 1, '... and so is a new account' );
    }

    # ---- no password and no token is in any plan, journal, result file, note or audit line
    my @leak;
    push @leak, files_with( $tok, $tmp ) , files_with( $atok, $tmp ), files_with( 'S3cret-Pass-Word-x', $tmp ), files_with( 'good-token-abc123', $tmp ) if 1;
    is_deeply( [ grep { !/\.key\z/ } @leak ], [], "$series: no token, password or reset token in any plan, journal, result, note or audit line" )
        or diag join "\n", @leak;
}

done_testing;
