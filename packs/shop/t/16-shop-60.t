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

# shop-60 (docs/specs/shop-60.md) offline, for each series: the partner carries the website (sign-up and guest), valid_hours in the sign-up answer,
# and Odoo's order confirmation mail on shop.confirm with notify (a guest and a customer; none when off, none for a short order, a mail Odoo refuses
# leaves the order confirmed).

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

for my $series ( 16, 18 ) {
    local $SER = $series;
    note "series $series";
    my $f   = world();
    my $vis = sub { person( cfg(), $f, $VIS ) };
    my %sign = ( name => 'New Bie', email => "newbie$series\@example.com", return_url => 'https://shop.example/shop/signup-done', website => 1 );

    # ---- 1. the partner carries the website
    my ( undef, $r_new ) = go( $vis->(), 'shop.signup', %sign );
    ok( $r_new->ok, "$series: signup applies" );
    my ($pu) = grep { $_->{login} eq "newbie$series\@example.com" } values %{ $f->{data}{'res.users'} };
    is( $f->record( 'res.partner', $pu->{partner_id} )->{website_id}, 1, '... the new partner carries the website' );
    my %g = ( lines => [ { variant => 101, quantity => '1' } ], email => 'gail@example.com', name => 'Guest Gail', street => '5 Quay St', city => 'Bristol', zip => 'BS1 4AA', country => 'GB', website => 1 );
    my ( undef, $gres ) = go( $vis->(), 'shop.guest_basket', %g );
    my $gret = $gres->custom->[0]{returned};
    is( $f->record( 'res.partner', $gret->{partner} )->{website_id}, 1, "$series: a guest's new partner carries the website" );

    # ---- 2. valid_hours
    my $ans = $r_new->custom->[0]{returned};
    is( $ans->{valid_hours}, 4, "$series: the answer carries valid_hours, the series' default when the login cannot read the settings" );
    my ( $plan_k, $r_k ) = go( $vis->(), 'shop.signup', %sign, email => $ALICE );
    is_deeply( $r_k->custom->[0]{returned}, $ans, '... a known address gets the same answer, valid_hours too' );
    my ( undef, $r_b ) = go( $vis->(), 'shop.signup', %sign );
    is_deeply( $r_b->custom->[0]{returned}, $ans, '... and so does one inside the mail bound' );
    {
        my $f2 = world();
        my %set = ( 'auth_signup.reset_password.validity.hours' => '6', 'auth_signup.signup.validity.hours' => '3' );
        $f2->{methods}{'ir.config_parameter.get_param'} = sub ( $fk, $margs, $kw ) { return $set{ $margs->[0] } // JSON::PP::false };
        my ( undef, $r2 ) = go( person( cfg(), $f2, $VIS ), 'shop.signup', %sign );
        is( $r2->custom->[0]{returned}{valid_hours}, 3, "$series: a login that can read the settings gets the shorter of the two (6 and 3)" );
        $set{'auth_signup.signup.validity.hours'} = '144';
        my ( undef, $r3 ) = go( person( cfg(), $f2, $VIS ), 'shop.signup', %sign, email => "other$series\@example.com" );
        is( $r3->custom->[0]{returned}{valid_hours}, 6, '... 6 and 144 give 6' );
        $set{'auth_signup.reset_password.validity.hours'} = JSON::PP::false;
        my ( undef, $r4 ) = go( person( cfg(), $f2, $VIS ), 'shop.signup', %sign, email => "third$series\@example.com" );
        is( $r4->custom->[0]{returned}{valid_hours}, 4, '... a setting that is not set takes its default' );
    }

    # ---- 3. an order mail on confirm
    my $mails = sub { [ grep { $_->{kind} eq 'order-confirmation' } @{ mails($f) } ] };
    my %t = ( order => $gret->{order}, access_token => $gret->{access_token} );
    is( ref( $reg->class_for('shop.confirm')->params->{notify} ) && $reg->class_for('shop.confirm')->params->{notify}{type}, 'bool', "$series: shop.confirm takes notify, a boolean" );
    my ( $cplan, $cres ) = go( $vis->(), 'shop.confirm', %t );
    is( $cres->custom->[0]{returned}{outcome}, 'confirmed', "$series: a guest order confirms without notify" );
    is_deeply( $mails->(), [], '... and nothing is sent' );
    ok( !exists $cres->custom->[0]{returned}{notified}, '... and the answer has no notified' );
    my ( undef, $g2 ) = go( $vis->(), 'shop.guest_basket', %g, email => 'gail2@example.com' );
    my $r2 = $g2->custom->[0]{returned};
    my ( $nplan, $nres ) = go( $vis->(), 'shop.confirm', order => $r2->{order}, access_token => $r2->{access_token}, notify => 1 );
    ok( $nres->ok, "$series: confirm with notify applies" ) or diag( JSON::PP->new->canonical->encode( $nres->to_hash->{failed_changes} ) );
    is( $nres->custom->[0]{returned}{outcome}, 'confirmed', '... confirmed' );
    is( $nres->custom->[0]{returned}{notified}, 1, '... and says it notified' );
    is_deeply( [ map { "$_->{to}:$_->{order}:$_->{template}:$_->{force_send}" } @{ $mails->() } ], ["gail2\@example.com:$r2->{order}:12:1"], '... Odoo\'s own order mail, to the guest\'s partner, force-sent' );
    unlike( JSON::PP->new->canonical->encode( $nplan->to_hash ), qr/\Q$r2->{access_token}\E/, '... and the token is not in the plan' );
    $f->{data}{"res.partner"}{70}{email} = 'alice@x.example';
    my ( undef, $cb ) = go( person( cfg(), $f, $ALICE ), 'shop.basket_from', lines => '[{"variant":101,"quantity":1}]' );
    my ($coid) = @{ $cb->to_hash->{created}{'sale.order'} };
    my ( undef, $cn ) = go( person( cfg(), $f, $ALICE ), 'shop.confirm', order => $coid, notify => 1 );
    is( $cn->custom->[0]{returned}{notified}, 1, "$series: a customer's order is mailed too" );
    is( scalar @{ $mails->() }, 2, '... to the customer' );
    is( $mails->()->[1]{to}, 'alice@x.example', '... at the customer\'s own address' );
    {
        # short: a competing order takes the stock after the plan was made; nothing is sent
        my $fs  = world();
        my $ben = person( cfg(), $fs, 'ben@bramble.example' );
        go( $ben, 'shop.basket_from', lines => '[{"variant":103,"quantity":50}]' );
        my $bo = ( sort { $b <=> $a } grep { ( $fs->record( 'sale.order', $_ )->{partner_id} // 0 ) == 71 } @{ $fs->all_ids('sale.order') } )[0];
        my $plan = shop( $ben, 'shop.confirm', order => $bo, notify => 1 );
        my $comp = $fs->insert( 'sale.order', { partner_id => 70, state => 'draft', order_line => [] } );
        my $cl   = $fs->insert( 'sale.order.line', { order_id => $comp, product_id => 103, product_uom_qty => 30, ( $series == 16 ? ( product_qty => 30 ) : () ) } );
        $fs->record( 'sale.order', $comp )->{order_line} = [$cl];
        $fs->call( 'object', 'execute_kw', 'd', 3, 'k', 'sale.order', 'action_confirm', [ [$comp] ], {} );
        my ($res) = apply( $ben, $plan );
        is( $res->custom->[0]{returned}{outcome}, 'short', "$series: a short order" );
        is_deeply( [ grep { $_->{kind} eq 'order-confirmation' } @{ mails($fs) } ], [], '... sends nothing' );
        ok( !exists $res->custom->[0]{returned}{notified}, '... and says nothing of notified' );
    }
    {
        # Odoo refuses the mail: the order stays confirmed and the answer says notified 0
        my $f4 = world();
        $f4->{methods}{'sale.order.action_quotation_send'} = sub ( $fk, $margs, $kw ) { $fk->_fault('no template') };
        my ( undef, $g4 ) = go( person( cfg(), $f4, $VIS ), 'shop.guest_basket', %g, email => 'gail4@example.com' );
        my $r4 = $g4->custom->[0]{returned};
        my ( undef, $c4 ) = go( person( cfg(), $f4, $VIS ), 'shop.confirm', order => $r4->{order}, access_token => $r4->{access_token}, notify => 1 );
        is_deeply( [ $c4->custom->[0]{returned}{outcome}, $c4->custom->[0]{returned}{notified} ], [ 'confirmed', 0 ], "$series: a mail Odoo will not send leaves the order confirmed and says notified 0" );
    }
}

done_testing;
