use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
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

# docs/specs/shop-3.md offline: the service login never deletes an order (the revert of a basket the pack made cancels it; Odoo
# refuses the delete to the shop login, so nothing may ask), and a basket change makes only the requests it needs. Run from the
# repository root: ./scripts/run-tests.sh --pack shop

$ENV{OOM_STRICT_CALLS} = 1;
my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::ShopFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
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
sub person ( $fake, $login ) {
    my $cfg = cfg();
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
my $m = 0;
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%04d', $tmp, ++$m;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'test' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir );
}
sub shop ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub go ( $ctx, $op, %p ) { my $plan = shop( $ctx, $op, %p ); my ( $r, $dir ) = apply( $ctx, $plan ); return ( $plan, $r, $dir ) }
sub undo ( $ctx, $dir ) {
    my $plan = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
    my $udir = sprintf '%s/undo%04d', $tmp, ++$m;
    mkdir $udir;
    return ( $plan, Odoo::Ops::Runner->apply( $ctx, $plan, dir => $udir ) );
}
my $ALICE = 'alice@x.example';
our $SER = 16;    # the series the fake is shaped as; every section below runs for 16 and 18.0
# the requests a step made to Odoo, from the audit the run wrote at the transaction level: "model.method" of each call, leaving out the
# sign-in, the server version and the definitions (fields_get), which a daemon keeps between requests; the person's own verification is
# counted apart (it is remembered by the daemon for a session)
sub audit_lines ($ctx) { my $p = $ctx->config->get('audit_log'); return -e $p ? map { JSON::PP->new->decode($_) } split /\n/, slurp($p) : () }
sub mark ($ctx) { scalar( () = audit_lines($ctx) ) }
sub requests ( $ctx, $from, $who = 'service' ) {
    my @l = ( audit_lines($ctx) )[ $from .. $#{ [ audit_lines($ctx) ] } ];
    return [ map { "$_->{model}.$_->{method}" } grep { ( $_->{event} // '' ) eq 'call' && ( $_->{client} // '' ) eq $who && $_->{method} !~ /\A(?:fields_get|version|authenticate)\z/ } @l ];
}

for my $series ( 16, 18 ) {
local $SER = $series;
note "series $series";
# ---- nothing in the pack deletes an order -------------------------------------------------------------------------------------------
for my $how ( [ 'shop.basket_from', lines => '[{"variant":101,"quantity":1.25},{"variant":102,"quantity":2}]' ], [ 'shop.line', variant => 101, quantity => '2' ] ) {
    my ( $op, @p ) = @$how;
    my $f   = Odoo::Test::ShopFixture->world( series => $SER );
    my $ctx = person( $f, $ALICE );
    my ( $plan, $r, $dir ) = go( $ctx, $op, @p );
    ok( $r->ok, "$op applies and makes the basket" ) or diag explain $r->to_hash;
    my ($oid) = @{ $r->to_hash->{created}{'sale.order'} // [] };
    ok( $oid, '... the result lists the order among what was made' );
    my ($basket) = grep { ( $_->{ref} // '' ) eq 'basket' } @{ $plan->changes };
    is( $basket->{action}, 'custom', 'the basket is a change the operation carries out, not a plain create' );
    is( $f->record( 'sale.order', $oid )->{state}, 'draft', '... a draft quotation' );

    my $from = mark($ctx);
    my ( $undo, $ur ) = undo( $ctx, $dir );
    ok( $ur->ok, 'the revert applies' ) or diag explain $ur->to_hash;
    my ($cancel) = grep { $_->{bucket} eq 'undo-basket' } @{ $undo->changes };
    ok( $cancel, 'the revert plan has a change that undoes the basket' );
    like( $cancel->{line}, qr/\Acancel the basket sale\.order \d+ \(draft -> cancel\); a quotation is cancelled, never deleted\z/, '... which says it cancels' );
    like( $cancel->{reason}, qr/cancelled, not deleted: the shop login holds Sales User/, '... and why' );
    is( scalar( grep { $_->{action} eq 'unlink' && $_->{model} eq 'sale.order' } @{ $undo->changes } ), 0, 'no change of the revert deletes an order' );
    is( $f->record( 'sale.order', $oid )->{state}, 'cancel', 'Odoo holds the order as cancelled' );
    ok( $f->record( 'sale.order', $oid ), '... and it is still there' );
    is( scalar( grep { $_ eq 'sale.order.unlink' } @{ requests( $ctx, $from ) } ), 0, 'no unlink of an order was sent' );
    is_deeply( [ grep { /^sale\.order\.(?:action_cancel|unlink)\z/ } @{ requests( $ctx, $from ) } ], ['sale.order.action_cancel'], '... Odoo\'s cancel was' );
    is( scalar( grep { $_->{model} eq 'sale.order.line' && $_->{order} } () ), 0, 'bookkeeping' ) if 0;
    is( shop( $ctx, 'shop.basket' )->{count}, 0, 'a cancelled basket is no longer the customer\'s basket' );
}

# a basket that moved on (confirmed) is not cancelled by a revert
{
    my $f   = Odoo::Test::ShopFixture->world( series => $SER );
    my $ctx = person( $f, $ALICE );
    my ( undef, $r, $dir ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":102,"quantity":1}]' );
    my ($oid) = @{ $r->to_hash->{created}{'sale.order'} };
    $f->{shop}{onhand}{102} = 60;
    go( $ctx, 'shop.confirm', order => $oid );
    my $e = caught { undo( $ctx, $dir ) };
    like( code_of($e), qr/\Arefused\/stale\z/, 'a basket that was confirmed since is refused as stale, not cancelled' ) or diag "$e";
    is( $f->record( 'sale.order', $oid )->{state}, 'sale', '... and stays confirmed' );
}

# removing a line is an unlink of the line on a draft order, which the shop login may do
{
    my $f   = Odoo::Test::ShopFixture->world( series => $SER );
    my $ctx = person( $f, $ALICE );
    my ( undef, $r ) = go( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":1.25},{"variant":102,"quantity":2}]' );
    my ($oid) = @{ $r->to_hash->{created}{'sale.order'} };
    my ( $plan, $rr ) = go( $ctx, 'shop.line', variant => 102, quantity => '0' );
    is_deeply( [ map { "$_->{action} $_->{model}" } @{ $plan->changes } ], ['unlink sale.order.line'], 'quantity 0 unlinks the line' );
    ok( $rr->ok, '... and it applies' );
    is_deeply( [ map { $_->{variant} } @{ shop( $ctx, 'shop.basket' )->{rows}[0]{lines} } ], [101], '... the line is gone from the basket' );
    is( $f->record( 'sale.order', $oid )->{state}, 'draft', '... the order is untouched' );
}

# ---- a change makes only the requests it needs -------------------------------------------------------------------------------------
{
    my $f   = Odoo::Test::ShopFixture->world( series => $SER );
    my $ctx = person( $f, $ALICE );
    go( $ctx, 'shop.basket_from', lines => '[{"variant":101,"quantity":1.25}]' );
    my $from = mark($ctx);
    my $plan = shop( $ctx, 'shop.line', variant => 101, quantity => '2' );
    is_deeply( requests( $ctx, $from ), [ 'sale.order.search_read', 'sale.order.line.search_read', 'product.product.read' ],
        'a plan reads the basket, its lines and the variant (with its template fields and the unit\'s name): three requests (the website and the unit\'s rounding were kept by the call before, shop-64)' ) or diag explain requests( $ctx, $from );
    $from = mark($ctx);
    my ($r) = apply( $ctx, $plan );
    ok( $r->ok, 'the change applies' );
    is_deeply( requests( $ctx, $from ), [ 'sale.order.line.read', 'sale.order.line.write', 'sale.order.line.read' ], 'an apply reads the line (the stale check), writes it and reads it back: three requests' )
        or diag explain requests( $ctx, $from );

    # a line removed needs no stock at all
    $from = mark($ctx);
    shop( $ctx, 'shop.line', variant => 101, quantity => '0' );
    is_deeply( requests( $ctx, $from ), [ 'sale.order.search_read', 'sale.order.line.search_read' ], 'removing a line reads the basket and its lines (the website is kept), and no stock' );

    # the order named: one read proves it the person's and gives the rows
    $from = mark($ctx);
    my ($oid) = @{ $f->all_ids('sale.order') };
    shop( $ctx, 'shop.line', variant => 101, quantity => '3', order => $oid );
    is( scalar( grep { $_ eq 'sale.order.read' } @{ requests( $ctx, $from ) } ), 1, 'an order named is read once: the proof it is the person\'s and the row the plan needs are one read' );

    # another customer's order is still refused, with the same words
    my $f2 = Odoo::Test::ShopFixture->world( series => $SER );
    my $ben = person( $f2, 'ben@bramble.example' );
    my ( undef, $br ) = go( $ben, 'shop.basket_from', lines => '[{"variant":101,"quantity":1}]' );
    my ($bo) = @{ $br->to_hash->{created}{'sale.order'} };
    my $e = caught { shop( person( $f2, $ALICE ), 'shop.line', variant => 101, quantity => '1', order => $bo ) };
    is( code_of($e), 'refused/not-yours', 'another customer\'s order is refused not-yours' );
    like( $e->message, qr/\Asale\.order $bo is not yours\z/, '... in the same words' );
}
}    # series

done_testing;
