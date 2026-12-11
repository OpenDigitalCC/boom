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
use Odoo::Ops::OrderVersion;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

# shop-63 (docs/specs/shop-63.md) offline, for each series: shop.confirm_paid (draft, sent and confirmed orders, short and not, a repeat that makes no second
# activity, the token, who may run it), shop.guest_basket from an email or a phone and with the caller's own token, shop.guest_address, the version in
# shop.basket, shop.price_lines against shop.basket_from. The three operations moved onto the service_only path are in 22-shop-62.t and pay's 13-pay-link.t.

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
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf, service_only_allow => 'shop.confirm_paid', %o );
}
sub person ( $cfg, $fake, $login ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
sub svc ($f) { person( cfg(), $f, 'shopsvc' ) }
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
sub go ( $ctx, $op, %p ) { my $plan = shop( $ctx, $op, %p ); my ( $r, $dir ) = apply( $ctx, $plan ); return ( $plan, $r, $dir ) }
sub undo ( $ctx, $dir ) {
    my $plan = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
    my $udir = sprintf '%s/undo%04d', $tmp, ++$m;
    mkdir $udir;
    return ( $plan, Odoo::Ops::Runner->apply( $ctx, $plan, dir => $udir ) );
}
sub files_with ( $needle, @roots ) {
    my @hit;
    File::Find::find( { no_chdir => 1, wanted => sub { push @hit, $File::Find::name if -f $_ && slurp($_) =~ /\Q$needle\E/ } }, @roots );
    return @hit;
}
sub ret ($res) { $res->custom->[0]{returned} }
my ( $ALICE, $VIS, $BEN ) = ( 'alice@x.example', 'visitor@shop.example', 'ben@bramble.example' );
our $SER = 16;
sub _sum (@n) { my $t = 0; $t += $_ for @n; return 0 + sprintf( '%.2f', $t ) }
sub world () { Odoo::Test::ShopFixture->world( series => $SER ) }

# the version is the one the pay pack gave before it moved to the shared module: this value was made by that code (pay 1.3.0) for these rows
{
    my $o = { currency_id => [ 1, 'GBP' ], pricelist_id => [ 2, 'x' ], fiscal_position_id => 0, carrier_id => [ 3, 'c' ], amount_untaxed => 12.5, amount_tax => 2.5, amount_total => 15.0 };
    my $lines = [
        { id => 9, product_id => [ 101, 'p' ], product_uom_qty => 2.0, product_uom => [ 1, 'u' ], price_unit => 7.5, discount => 0, tax_id => [ 12, 10 ], price_subtotal => 15, price_total => 18, display_type => 0, is_delivery => 0 },
        { id => 4, product_id => [ 103, 'q' ], product_uom_qty => 1, product_uom => [ 1, 'u' ], price_unit => 3.84, discount => 5.5, tax_id => [], price_subtotal => 3.84, price_total => 3.84, display_type => 'line_note', is_delivery => JSON::PP::true },
    ];
    is( Odoo::Ops::OrderVersion->version( $o, $lines ), 'v1:0273b6490bfa502579be6b0ca9e230d795228b3464c28a159b16e92697f48696', 'the shared version is byte-identical to the one pay 1.3.0 gave' );
}

for my $series ( 16, 18 ) {
    local $SER = $series;
    note "series $series";

    # ---- the pack
    {
        my %packs = $reg->packs;
        is( $packs{shop}{version}, '1.11.0', "$series: shop is 1.11.0" );
        is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/shop') ], [], '... and only the public contract is used' );
        my $c = $reg->class_for('shop.confirm_paid');
        ok( $c->writes && !$c->acts_for && $c->service_only, 'confirm_paid writes, as the service credential alone' );
        is( $c->service_reason, 'payment-handoff', '... for the reason payment-handoff' );
        ok( $c->params->{access_token}{required} && $c->params->{order}{required}, '... order and access_token are required' );
        is_deeply( [ sort keys %{ $c->params } ], [qw(access_token assign_to notify order website)], '... and it takes assign_to, notify, website' );
        ok( !$reg->class_for('shop.price_lines')->writes && $reg->class_for('shop.price_lines')->acts_for, 'price_lines only reads, for a person' );
        ok( $reg->class_for('shop.guest_address')->writes && $reg->class_for('shop.guest_address')->acts_for, 'guest_address writes, for a person' );
        ok( !$reg->class_for('shop.guest_basket')->params->{$_}{required}, "guest_basket: $_ is optional" ) for qw(email phone name street city zip country access_token);
    }

    # ---- 2. shop.confirm_paid
    {
        my $mkorder = sub ( $f, $qty, %set ) {
            my $bc = person( cfg(), $f, $BEN );
            go( $bc, 'shop.basket_from', lines => qq([{"variant":103,"quantity":$qty}]) );
            my $bo = ( sort { $b <=> $a } grep { ( $f->record( 'sale.order', $_ )->{partner_id} // 0 ) == 71 } @{ $f->all_ids('sale.order') } )[0];
            $f->record( 'sale.order', $bo )->{$_} = $set{$_} for keys %set;
            my $r = $f->record( 'sale.order', $bo );
            return ( $bo, { order => $r->{name}, access_token => $r->{access_token}, website => 1 } );
        };
        my $compete = sub ( $f, $qty = 30 ) {
            my $comp = $f->insert( 'sale.order', { partner_id => 70, state => 'draft', order_line => [] } );
            my $cl   = $f->insert( 'sale.order.line', { order_id => $comp, product_id => 103, product_uom_qty => $qty, ( $series == 16 ? ( product_qty => $qty ) : () ) } );
            $f->record( 'sale.order', $comp )->{order_line} = [$cl];
            $f->call( 'object', 'execute_kw', 'd', 3, 'k', 'sale.order', 'action_confirm', [ [$comp] ], {} );
        };
        my $acts = sub ($f) { [ map { $f->record( 'mail.activity', $_ ) } @{ $f->all_ids('mail.activity') } ] };
        my $confirms = sub ($f) { scalar @{ $f->object_calls('action_confirm') } };

        # a draft order with enough stock is confirmed once
        {
            my $f = world();
            my ( $bo, %t ) = do { my ( $o, $t ) = $mkorder->( $f, 5 ); ( $o, %$t ) };
            my $plan = shop( svc($f), 'shop.confirm_paid', %t );
            is_deeply( [ map { $_->{bucket} } @{ $plan->changes } ], ['confirm'], "$series: confirm_paid plans one change in the bucket confirm" );
            is( $plan->acts_for->{person}, 'none', '... for no person' );
            is( $plan->acts_for->{reason}, 'payment-handoff', '... with the reason payment-handoff' );
            unlike( JSON::PP->new->canonical->encode( $plan->to_hash ), qr/\Q$t{access_token}\E/, '... and the plan holds no token' );
            is( $f->record( 'sale.order', $bo )->{state}, 'draft', '... the plan wrote nothing' );
            my ( $res, $dir ) = apply( svc($f), $plan );
            ok( $res->ok, '... it applies' ) or diag( JSON::PP->new->canonical->encode( $res->to_hash->{failed_changes} ) );
            my $r = ret($res);
            is_deeply( [ @$r{qw(outcome state was confirmed_now cancelled fully_reserved)} ], [ 'confirmed', 'sale', 'draft', 1, 0, 1 ], '... confirmed by this call, fully reserved' );
            ok( !exists $r->{flagged}, '... no flag' );
            is( $confirms->($f), 1, '... through Odoo\'s own action_confirm, once' );
            is( scalar( files_with( $t{access_token}, $tmp ) ), 0, '... and the token is in no file the run wrote' );
        }
        # a sent quotation is confirmed too
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 5, state => 'sent' );
            my ( undef, $res ) = go( svc($f), 'shop.confirm_paid', %$t );
            is( ret($res)->{outcome}, 'confirmed', "$series: a sent quotation is confirmed" );
            is( ret($res)->{was}, 'sent', '... and says it was sent' );
        }
        # an order Odoo has confirmed already (its cron) is never confirmed again; what is reserved is read as it stands
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 5 );
            $f->call( 'object', 'execute_kw', 'd', 3, 'k', 'sale.order', 'action_confirm', [ [$bo] ], {} );
            is( $confirms->($f), 1, "$series: the cron confirmed the order" );
            my ( undef, $res ) = go( svc($f), 'shop.confirm_paid', %$t, notify => 1 );
            my $r = ret($res);
            is_deeply( [ @$r{qw(outcome state was confirmed_now fully_reserved)} ], [ 'confirmed', 'sale', 'sale', 0, 1 ], '... confirmed, by Odoo before the call' );
            is( $confirms->($f), 1, '... action_confirm is not run again' );
            ok( !exists $r->{notified}, '... and notify sends nothing, the order was not confirmed by this call' );
            is_deeply( $f->{shop}{mails} // [], [], '... no mail' );
        }
        # a short order is flagged, never cancelled; the repeat makes no second activity
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 50, user_id => 2 );
            my $plan = shop( svc($f), 'shop.confirm_paid', %$t, notify => 1 );
            $compete->($f);
            my ( $res ) = apply( svc($f), $plan );
            my $r = ret($res);
            is_deeply( [ @$r{qw(outcome cancelled fully_reserved flagged confirmed_now state)} ], [ 'oversold', 0, 0, 1, 1, 'sale' ], "$series: short and paid: oversold, flagged, not cancelled" );
            my ($short) = grep { $_->{short} } @{ $r->{lines} };
            is_deeply( [ @$short{qw(variant demand reserved)} ], [ 103, 50, 25.125 ], '... the lines are the detail shop.confirm gives' );
            is_deeply( $f->object_calls('action_cancel'), [], '... nothing is cancelled' );
            my ($act) = @{ $acts->($f) };
            is_deeply( [ @$act{qw(res_model res_id summary user_id)} ], [ 'sale.order', $bo, 'Oversold: paid order short of stock', 2 ], '... one To Do activity, for the salesperson' );
            is( $r->{notified}, 1, '... and notify, the order confirmed by this call, sends Odoo\'s mail' );
            my ( undef, $again ) = go( svc($f), 'shop.confirm_paid', %$t, notify => 1 );
            my $a = ret($again);
            is_deeply( [ @$a{qw(outcome flagged already_flagged confirmed_now)} ], [ 'oversold', 1, 1, 0 ], "$series: a repeat: still oversold, flagged, already_flagged, not confirmed again" );
            is( scalar @{ $acts->($f) }, 1, '... and no second activity' );
            is( $confirms->($f), 2, '... action_confirm ran for the order once (the competing order made the other)' );
            ok( !exists $a->{notified}, '... and sends no second mail' );
            is( scalar @{ $f->{shop}{mails} }, 1, '... one mail in all' );
        }
        # short on an order Odoo confirmed first
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 50 );
            $compete->($f);
            $f->call( 'object', 'execute_kw', 'd', 3, 'k', 'sale.order', 'action_confirm', [ [$bo] ], {} );
            my ( undef, $res ) = go( svc($f), 'shop.confirm_paid', %$t );
            is_deeply( [ @{ ret($res) }{qw(outcome flagged confirmed_now)} ], [ 'oversold', 1, 0 ], "$series: confirmed first by Odoo and short: oversold, flagged, confirmed_now 0" );
            is( scalar @{ $acts->($f) }, 1, '... one activity' );
        }
        # assign_to
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 50, user_id => 2 );
            my $plan = shop( svc($f), 'shop.confirm_paid', %$t, assign_to => 'shopsvc' );
            $compete->($f);
            apply( svc($f), $plan );
            is( $acts->($f)->[0]{user_id}, 3, "$series: assign_to comes before the salesperson" );
            for my $bad ( 'nobody@example.com', 'carol@y.example' ) {
                is( code_of( caught { shop( svc($f), 'shop.confirm_paid', %$t, assign_to => $bad ) } ), 'usage', "$series: assign_to $bad is usage" );
            }
        }
        # the order, the token, the state, the website
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 5 );
            for my $bad ( [ 'a wrong token' => { access_token => 'nope' } ], [ 'no such order' => { order => 'S99999' } ] ) {
                my $e = caught { shop( svc($f), 'shop.confirm_paid', %$t, %{ $bad->[1] } ) };
                is( code_of($e), 'refused/not-yours', "$series: $bad->[0] is refused/not-yours" );
            }
            is( code_of( caught { shop( svc($f), 'shop.confirm_paid', %$t, access_token => '' ) } ), 'usage', '... an empty token is usage' );
            is( code_of( caught { shop( svc($f), 'shop.confirm_paid', %$t, website => 99 ) } ), 'refused/no-website', '... a website that is not there is refused' );
            for my $state (qw(cancel done)) {
                $f->record( 'sale.order', $bo )->{state} = $state;
                is( code_of( caught { shop( svc($f), 'shop.confirm_paid', %$t ) } ), 'refused/not-a-basket', "$series: a $state order is refused/not-a-basket" );
            }
            $f->record( 'sale.order', $bo )->{state} = 'draft';
            $f->record( 'sale.order', $bo )->{website_id} = 2;
            is( code_of( caught { shop( svc($f), 'shop.confirm_paid', %$t, website => 1 ) } ), 'refused/not-a-basket', '... an order of another website is refused/not-a-basket' );
            $f->record( 'sale.order', $bo )->{website_id} = 1;
            # moved to cancelled between the plan and the apply: refused, nothing confirmed
            my $plan = shop( svc($f), 'shop.confirm_paid', %$t );
            $f->record( 'sale.order', $bo )->{state} = 'cancel';
            my ($res) = apply( svc($f), $plan );
            ok( !$res->ok, "$series: an order cancelled between the plan and the apply is not confirmed" );
            is( $confirms->($f), 0, '... action_confirm never ran' );
        }
        # who may run it
        {
            my $f = world();
            my ( $bo, $t ) = $mkorder->( $f, 5 );
            for my $who ( $VIS, $ALICE ) {
                my $plan = shop( person( cfg(), $f, $who ), 'shop.confirm_paid', %$t );
                is( $plan->acts_for->{person}, 'none', "$series: a request as $who runs it with the service credential, for no person" );
            }
            is( code_of( caught { shop( person( cfg( service_only_allow => undef ), $f, $VIS ), 'shop.confirm_paid', %$t ) } ), 'refused/not-permitted', "$series: without service_only_allow it is refused/not-permitted" );
            is( code_of( caught { shop( person( cfg( act_as_conf => undef ), $f, $VIS ), 'shop.confirm_paid', %$t ) } ), 'refused/no-service-credential', '... without a service credential, refused/no-service-credential' );
            my $plan = shop( svc($f), 'shop.confirm_paid', %$t );
            is( code_of( caught { apply( person( cfg( service_only_allow => undef ), $f, $VIS ), $plan ) } ), 'refused/not-permitted', '... and an apply under a config that does not allow it' );
            is( $f->record( 'sale.order', $bo )->{state}, 'draft', '... confirms nothing' );
        }
    }

    # ---- 3 and 4. shop.guest_basket from an email or a phone, with the caller's own token; shop.guest_address
    {
        my $f   = world();
        my $vis = sub { person( cfg(), $f, $VIS ) };
        my %l   = ( lines => [ { variant => 101, quantity => '1' } ], website => 1 );
        my $p0  = scalar @{ $f->all_ids('res.partner') };
        my ( undef, $r1 ) = go( $vis->(), 'shop.guest_basket', %l, email => 'new@example.com' );
        ok( $r1->ok, "$series: a guest basket from an email alone applies" );
        my $gp = $f->record( 'res.partner', $f->record( 'sale.order', ret($r1)->{order} )->{partner_id} );
        is_deeply( [ @$gp{qw(name email)} ], [ 'new@example.com', 'new@example.com' ], '... the name is the email' );
        ok( !defined $gp->{street} && !defined $gp->{country_id}, '... and the address is empty' );
        my ( undef, $r2 ) = go( $vis->(), 'shop.guest_basket', %l, phone => '0117 000 111' );
        ok( $r2->ok, "$series: a guest basket from a phone alone applies" );
        $gp = $f->record( 'res.partner', $f->record( 'sale.order', ret($r2)->{order} )->{partner_id} );
        is_deeply( [ @$gp{qw(name phone)} ], [ '0117 000 111', '0117 000 111' ], '... the name is the phone' );
        ok( !defined $gp->{email}, '... with no email' );
        my ( undef, $r3 ) = go( $vis->(), 'shop.guest_basket', %l, phone => '0117 1', name => 'Pat', city => 'Bath' );
        $gp = $f->record( 'res.partner', $f->record( 'sale.order', ret($r3)->{order} )->{partner_id} );
        is_deeply( [ @$gp{qw(name city)} ], [ 'Pat', 'Bath' ], '... a name and part of an address given are kept' );
        is( code_of( caught { shop( $vis->(), 'shop.guest_basket', %l ) } ), 'usage', "$series: neither an email nor a phone is usage" );
        is( code_of( caught { shop( $vis->(), 'shop.guest_basket', %l, name => 'Only Name' ) } ), 'usage', '... a name alone is usage' );

        # the caller's token
        my $tok = 'abcdefghijklmnopqrstuvwxyz0123456789_-AB';
        my $o0 = scalar @{ $f->all_ids('sale.order') };
        my ( $tplan, $t1, $tdir ) = go( $vis->(), 'shop.guest_basket', %l, email => 'tok@example.com', access_token => $tok );
        ok( $t1->ok, "$series: a guest basket with the caller's token applies" ) or diag( JSON::PP->new->canonical->encode( $t1->to_hash->{failed_changes} ) );
        my $oid = ret($t1)->{order};
        is( $f->record( 'sale.order', $oid )->{access_token}, $tok, '... the quotation carries that token' );
        is( $t1->custom->[0]{returned}{access_token}, $tok, '... and the answer carries it too' );
        is( scalar @{ $f->all_ids('sale.order') }, $o0 + 1, '... one order' );
        # a repeat finds the same quotation and answers it without the token
        my $p1 = scalar @{ $f->all_ids('res.partner') };
        my ( $rplan, $rep ) = go( $vis->(), 'shop.guest_basket', %l, email => 'TOK@example.com', access_token => $tok );
        ok( $rep->ok, "$series: a repeat with the same token applies" );
        is( $rplan->changes->[0]{bucket}, 'existing', '... planned in the bucket existing' );
        is_deeply( [ @{ ret($rep) }{qw(order existing)} ], [ $oid, 1 ], '... the same quotation, answered' );
        ok( !exists ret($rep)->{access_token}, '... without the token' );
        is( scalar @{ $f->all_ids('sale.order') }, $o0 + 1, '... and no second order' );
        is( scalar @{ $f->all_ids('res.partner') }, $p1, '... nor a second partner' );
        # the same token by another guest, or on an order that is not a guest's: refused, naming no order
        for my $case ( [ 'another guest' => { email => 'else@example.com' } ], [ 'no email, a phone' => { phone => '0117 5' } ] ) {
            my $e = caught { shop( $vis->(), 'shop.guest_basket', %l, %{ $case->[1] }, access_token => $tok ) };
            is( code_of($e), 'refused/token-in-use', "$series: the token with $case->[0] is refused/token-in-use" );
            unlike( msg($e), qr/S\d{5}|order \d|\Q$tok\E/, '... and the words name no order and no token' );
        }
        my ( $bo ) = do { my $bc = person( cfg(), $f, $BEN ); go( $bc, 'shop.basket_from', lines => '[{"variant":103,"quantity":1}]' ); ( sort { $b <=> $a } grep { ( $f->record( 'sale.order', $_ )->{partner_id} // 0 ) == 71 } @{ $f->all_ids('sale.order') } )[0] };
        is( code_of( caught { shop( $vis->(), 'shop.guest_basket', %l, email => 'ben@bramble.example', access_token => $f->record( 'sale.order', $bo )->{access_token} ) } ), 'refused/token-in-use', '... a customer\'s order\'s token is refused/token-in-use' );
        # the token's shape
        for my $bad ( 'short', ( 'x' x 31 ), ( 'x' x 32 ) . '!', ( 'x' x 32 ) . ' ', ( 'x' x 129 ), '' ) {
            is( code_of( caught { shop( $vis->(), 'shop.guest_basket', %l, email => 'z@example.com', access_token => $bad ) } ), 'usage', "$series: token '" . substr( $bad, 0, 12 ) . "' (" . length($bad) . ") is usage" );
        }
        is( code_of( caught { shop( $vis->(), 'shop.guest_basket', %l, email => 'z@example.com', access_token => 'x' x 32 ) } ), 'no error', '... 32 characters are accepted' );
        # the made token is still in no file; the caller's own is in the plan (the apply must give it to Odoo)
        my ( undef, $mk, $mdir ) = go( $vis->(), 'shop.guest_basket', %l, email => 'made@example.com' );
        is( scalar( files_with( $mk->custom->[0]{returned}{access_token}, $tmp ) ), 0, "$series: a token OOM makes is in no file" );

        # ---- shop.guest_address
        my %at = ( order => $oid, access_token => $tok );
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at ) } ), 'usage', "$series: guest_address with nothing to set is usage" );
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, street => '' ) } ), 'usage', '... an empty field is usage' );
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, country => 'ZZ' ) } ), 'usage', '... a country Odoo does not know is usage' );
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, email => 'x' ) } ), 'usage', '... an email that is not one is usage' );
        for my $bad ( [ 'a wrong token' => { access_token => 'nope' } ], [ 'no such order' => { order => 9999 } ] ) {
            is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, street => '5 Quay St', %{ $bad->[1] } ) } ), 'refused/not-yours', "$series: $bad->[0] is refused/not-yours" );
        }
        is( code_of( caught { shop( person( cfg(), $f, $ALICE ), 'shop.guest_address', %at, street => '5 Quay St' ) } ), 'refused/not-yours', '... a customer\'s login is refused/not-yours' );
        my $gpid = $f->record( 'sale.order', $oid )->{partner_id};
        my $plan = shop( $vis->(), 'shop.guest_address', %at, name => 'Tess Tok', street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'gb', phone => '0117 9', email => 'Tok2@Example.com' );
        is_deeply( [ map { $_->{bucket} } @{ $plan->changes } ], ['set'], "$series: guest_address plans one change in the bucket set" );
        unlike( JSON::PP->new->canonical->encode( $plan->to_hash ), qr/\Q$tok\E/, '... the plan holds no token' );
        ok( !defined $f->record( 'res.partner', $gpid )->{street}, '... and wrote nothing' );
        my ( $ares, $adir ) = apply( $vis->(), $plan );
        ok( $ares->ok, '... it applies' ) or diag( JSON::PP->new->canonical->encode( $ares->to_hash->{failed_changes} ) );
        my $g = $f->record( 'res.partner', $gpid );
        is_deeply( [ @$g{qw(name street city zip phone email country_id)} ], [ 'Tess Tok', '5 Quay St', 'Bristol', 'BS1 4AA', '0117 9', 'Tok2@Example.com', 231 ], '... the fields are set on the guest\'s own partner' );
        is( $f->record( 'res.partner', 70 )->{name}, 'Alice Consumer', '... and no other partner is touched' );
        my @owrites = grep { $_->[6] eq 'write' && $_->[5] eq 'sale.order' } @{ $f->object_calls('write') };
        ok( scalar @owrites >= 1, '... the order is written again with its own partners, so Odoo works it out from the address' );
        ok( exists ret($ares)->{amount_total} && exists ret($ares)->{fiscal_position}, '... and the answer carries the fiscal position and the totals Odoo now holds' );
        my ( $uplan2, $ures ) = undo( $vis->(), $adir );
        ok( $ures->ok, "$series: the revert works" ) or diag( JSON::PP->new->canonical->encode( $ures->to_hash->{failed_changes} ) );
        $g = $f->record( 'res.partner', $gpid );
        is_deeply( [ @$g{qw(name city)} ], [ 'tok@example.com', undef ], '... the partner is as it was' );
        # only while the order is a draft quotation
        $f->record( 'sale.order', $oid )->{state} = 'sent';
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, street => 'x' ) } ), 'refused/not-a-basket', "$series: a sent order is refused/not-a-basket" );
        $f->record( 'sale.order', $oid )->{state} = 'draft';
        # never a partner that is not a guest's (what shop.guest_match leaves on the order is the customer's)
        $f->record( 'res.partner', $gpid )->{parent_id} = 72;
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, street => 'x' ) } ), 'refused/not-a-guest', "$series: a partner with a parent is refused/not-a-guest" );
        is( $f->record( 'res.partner', 72 )->{street}, undef, '... and the customer\'s partner is not written' );
        $f->record( 'res.partner', $gpid )->{parent_id} = undef;
        $f->insert( 'res.users', { login => 'tok@example.com', name => 'T', partner_id => $gpid, active => 1, share => 1 } );
        is( code_of( caught { shop( $vis->(), 'shop.guest_address', %at, street => 'x' ) } ), 'refused/not-a-guest', '... and so is one that holds a login' );
    }

    # ---- 5. version in shop.basket
    {
        my $f  = world();
        my $bc = person( cfg(), $f, $BEN );
        go( $bc, 'shop.basket_from', lines => '[{"variant":103,"quantity":2},{"variant":101,"quantity":1.5}]' );
        my $row = shop( $bc, 'shop.basket' )->{rows}[0];
        like( $row->{version}, qr/\Av1:[0-9a-f]{64}\z/, "$series: shop.basket answers a version, v1: and 64 hex digits" );
        my $o = $f->record( 'sale.order', $row->{order} );
        my @lines = map { $f->record( 'sale.order.line', $_ ) } @{ $o->{order_line} };
        is( $row->{version}, Odoo::Ops::OrderVersion->version( $o, \@lines ), '... the shared code\'s value for the order as Odoo holds it' );
        is( shop( $bc, 'shop.basket' )->{rows}[0]{version}, $row->{version}, '... the same each time' );
        go( $bc, 'shop.line', variant => 103, quantity => 3 );
        isnt( shop( $bc, 'shop.basket' )->{rows}[0]{version}, $row->{version}, '... and another once a line changes' );
        # a guest's basket, by its token
        my $vis = person( cfg(), $f, $VIS );
        my ( undef, $g ) = go( $vis, 'shop.guest_basket', lines => [ { variant => 101, quantity => 1 } ], email => 'v@example.com' );
        my $gb = shop( $vis, 'shop.basket', order => ret($g)->{order}, access_token => $g->custom->[0]{returned}{access_token} )->{rows}[0];
        like( $gb->{version}, qr/\Av1:[0-9a-f]{64}\z/, '... a guest\'s basket by its token answers one too' );
    }

    # ---- 6. shop.price_lines
    {
        my $f   = world();
        my $rows = '[{"variant":101,"quantity":"1.5"},{"variant":102,"quantity":2},{"variant":101,"quantity":1}]';
        for my $who ( [ $VIS => 'the visitor' ], [ $ALICE => 'a consumer' ], [ $BEN => 'a business customer' ] ) {
            my $ctx = person( cfg(), $f, $who->[0] );
            my $o0 = scalar @{ $f->all_ids('sale.order') };
            my $p0 = scalar @{ $f->all_ids('res.partner') };
            my $pr = shop( $ctx, 'shop.price_lines', lines => $rows );
            is( scalar @{ $f->all_ids('sale.order') } . '/' . scalar @{ $f->all_ids('res.partner') }, "$o0/$p0", "$series: price_lines for $who->[1] makes no order and no partner" );
            is( scalar( grep { $_->[6] =~ /\A(?:create|write|unlink|action_\w+)\z/ } @{ $f->object_calls } ), 0, '... and calls nothing that writes' ) if $who->[0] eq $VIS;
            is_deeply( [ map { [ @$_{qw(variant quantity)} ] } @{ $pr->{rows} } ], [ [ 101, 2.5 ], [ 102, 2 ] ], '... the rows as basket_from takes them (a variant twice is one row)' );
            go( $ctx, 'shop.basket_from', lines => $rows );
            my $b = shop( $ctx, 'shop.basket' )->{rows}[0];
            my %bl = map { $_->{variant} => $_ } @{ $b->{lines} };
            for my $r ( @{ $pr->{rows} } ) {
                my $l = $bl{ $r->{variant} };
                is_deeply( [ @$r{qw(unit_price subtotal total)} ], [ @$l{qw(price_unit price_subtotal price_total)} ], "... $who->[1]: variant $r->{variant} is priced as the basket's line" );
                is( $r->{tax}, sprintf( '%.2f', $l->{price_total} - $l->{price_subtotal} ) + 0, '... with its tax' );
            }
            is_deeply( [ @{ $pr->{totals} }{qw(untaxed tax total)} ], [ @$b{qw(amount_untaxed amount_tax amount_total)} ], "... $who->[1]: the totals are the basket's" );
            go( $ctx, 'shop.line', variant => 101, quantity => 0 );
            go( $ctx, 'shop.line', variant => 102, quantity => 0 );
        }
        # a variant that is not sold is a row error, the others are priced
        my $ctx = person( cfg(), $f, $VIS );
        my $pr  = shop( $ctx, 'shop.price_lines', lines => '[{"variant":101,"quantity":1},{"variant":107,"quantity":1},{"variant":110,"quantity":1},{"variant":9999,"quantity":1},{"variant":116,"quantity":1}]' );
        is_deeply( [ map { $_->{error} ? $_->{error}{code} : 'priced' } @{ $pr->{rows} } ], [ 'priced', ('no-longer-available') x 4 ], "$series: an unpublished, not-for-sale, missing and archived variant are row errors" );
        ok( !exists $pr->{rows}[1]{unit_price}, '... with no price' );
        is( $pr->{totals}{total}, $pr->{rows}[0]{total}, '... and the totals are of the priced rows' );
        # a row basket_from would hold is a row error in the same words, and is not in the totals
        my $mixed = '[{"variant":101,"quantity":1},{"variant":105,"quantity":1},{"variant":102,"quantity":1.5},{"variant":9999,"quantity":1}]';
        my $mp    = shop( $ctx, 'shop.price_lines', lines => $mixed );
        my $bp    = shop( $ctx, 'shop.basket_from', lines => $mixed );
        my %held  = map { $_->{key} => $_->{reason} } grep { $_->{bucket} eq 'unavailable' } @{ $bp->changes };
        my %perr  = map { ( "variant:$_->{variant}" => "$_->{error}{code}: $_->{error}{message}" ) } grep { $_->{error} } @{ $mp->{rows} };
        ok( scalar( keys %held ) >= 2, "$series: basket_from holds the out-of-stock variant and the missing one" );
        is_deeply( \%perr, \%held, '... price_lines gives exactly those rows as row errors, with basket_from\'s reason words' );
        like( $held{'variant:105'}, qr/\Aout-of-stock: /, '... the out-of-stock one says out-of-stock' );
        my @priced = grep { !$_->{error} } @{ $mp->{rows} };
        is_deeply( [ map { $_->{variant} } @priced ], [ map { $_->{variant} } grep { !$held{"variant:$_->{variant}"} } @{ $mp->{rows} } ], '... and the other rows are priced' );
        is( $mp->{totals}{total}, _sum( map { $_->{total} } @priced ), '... the totals are of the priced rows only' );
        is( code_of( caught { shop( $ctx, 'shop.price_lines', lines => '[]' ) } ), 'usage', '... no rows is usage' );
        is( code_of( caught { shop( $ctx, 'shop.price_lines', lines => '[{"variant":101,"quantity":"x"}]' ) } ), 'usage', '... a quantity that is not a number is usage' );
    }
}

done_testing;
