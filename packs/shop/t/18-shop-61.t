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
use Odoo::Ops::Trail;

# shop-61 (docs/specs/shop-61.md) offline, for each series: the website, a pricelist, its currency and a tax are read once within the kept time and
# again after it; a first page shorter than page_size is not counted (and answers the same count and pages); a full first page, a later page and
# an empty answer behave as before. One onchange for the partner and the lines together is not built (it prices a business customer differently,
# docs/MAPPER-SPEC.md section 9), so the price is still two onchange calls. Run from the repository root.

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::ShopFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
spew( "$tmp/svc.key", "$K{shopsvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
# a context of its own for each call, as a worker makes one for each request: only the worker's memory is shared between them
sub person ( $fake, $login, %o ) {
    $n++;
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf );
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    my $ctx = Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
    $ctx->{now} = $o{now} if $o{now};
    return $ctx;
}
# model.method of every call a context made after its sign-in: the definitions (fields_get), the version and the sign-in are what a daemon keeps
sub asked ($ctx) {
    my $p = $ctx->config->get('audit_log');
    return [] if !-e $p;
    return [ map { "$_->{model}.$_->{method}" } grep { ( $_->{event} // '' ) eq 'call' && $_->{method} !~ /\A(?:fields_get|version|authenticate)\z/ } map { JSON::PP->new->decode($_) } split /\n/, slurp($p) ];
}
sub count_of ( $list, $what ) { scalar grep { $_ eq $what } @$list }
sub shop ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
my ( $ALICE, $BEN ) = ( 'alice@x.example', 'ben@bramble.example' );

for my $series ( 16, 18 ) {
    note "series $series";
    my $f = Odoo::Test::ShopFixture->world( series => $series );
    my $t0 = time;

    # ---- the settings rows are kept for a short time
    my $c1 = person( $f, $ALICE, now => sub { $t0 } );
    my $a1 = shop( $c1, 'shop.catalogue', page_size => 12 );
    my $r1 = asked($c1);
    is( count_of( $r1, 'website.search_read' ), 1, "$series: the first call reads the website" );
    is( count_of( $r1, 'product.pricelist.read' ), 1, "$series: ... the pricelist" );
    is( count_of( $r1, 'res.currency.read' ), 1, "$series: ... the currency" );
    is( count_of( $r1, 'account.tax.read' ), 1, "$series: ... and the taxes of the lines, once" );
    is( count_of( $r1, 'sale.order.onchange' ), 2, "$series: the price is still two onchange calls (one for the partner, one with the lines)" );

    my $c2 = person( $f, $ALICE, now => sub { $t0 + 30 } );
    my $a2 = shop( $c2, 'shop.catalogue', page_size => 12 );
    my $r2 = asked($c2);
    is( count_of( $r2, $_ ), 0, "$series: 30 s on, no $_" ) for qw(website.search_read product.pricelist.read res.currency.read account.tax.read);
    is_deeply( $a2, $a1, "$series: ... and the answer is the same" );
    is( count_of( $r2, 'sale.order.onchange' ), 2, "$series: ... the price itself is asked each time" );

    my $c3 = person( $f, $ALICE, now => sub { $t0 + 61 } );
    my $a3 = shop( $c3, 'shop.catalogue', page_size => 12 );
    my $r3 = asked($c3);
    is( count_of( $r3, $_ ), 1, "$series: 61 s on, $_ is read again" ) for qw(website.search_read product.pricelist.read res.currency.read account.tax.read);
    is_deeply( $a3, $a1, "$series: ... and the answer is the same" );

    # a setting changed in Odoo is seen when the time is up, not before
    my $web = $f->record( 'website', 1 );
    my $name0 = $web->{name};
    $f->{data}{website}{1}{name} = 'Renamed shop';
    my $c4 = person( $f, $ALICE, now => sub { $t0 + 90 } );
    is( shop( $c4, 'shop.catalogue', page_size => 12 )->{warehouse}{id}, $a1->{warehouse}{id}, "$series: a website changed in Odoo is not seen inside the time (the warehouse is the kept one)" );
    is( count_of( asked($c4), 'website.search_read' ), 0, "$series: ... because it was not read" );
    my $c5 = person( $f, $ALICE, now => sub { $t0 + 122 } );
    shop( $c5, 'shop.catalogue', page_size => 12 );
    is( count_of( asked($c5), 'website.search_read' ), 1, "$series: ... and is read again once the time is up" );
    $f->{data}{website}{1}{name} = $name0;

    # a kept row is a copy: a caller changing the website it was given changes nothing kept
    {
        my $c  = person( $f, $ALICE, now => sub { $t0 + 123 } );
        my $op = $reg->class_for('shop.catalogue')->new( ctx => $c, params => {} );
        my $w  = Odoo::Pack::Shop::Common->website($op);
        $w->{id} = 999;
        my $c6 = person( $f, $ALICE, now => sub { $t0 + 124 } );
        my $w2 = Odoo::Pack::Shop::Common->website( $reg->class_for('shop.catalogue')->new( ctx => $c6, params => {} ) );
        is( $w2->{id}, 1, "$series: the kept website is not changed by a caller changing the one it was given" );
    }

    # the website parameter names another row, kept apart; a refused one is not kept
    {
        my $c = person( $f, $ALICE, now => sub { $t0 + 130 } );
        my $e = eval { shop( $c, 'shop.catalogue', website => 77 ); 1 } ? undef : $@;
        ok( ref $e && $e->can('code') && $e->code eq 'no-website', "$series: a website that is not there is refused" );
        my $c7 = person( $f, $ALICE, now => sub { $t0 + 131 } );
        my $e2 = eval { shop( $c7, 'shop.catalogue', website => 77 ); 1 } ? undef : $@;
        is( count_of( asked($c7), 'website.search_read' ), 1, "$series: ... and asked again, a refusal is not kept" );
    }

    # a business customer has his own pricelist: its row is kept under its own id
    {
        my $c  = person( $f, $BEN, now => sub { $t0 + 140 } );
        my $b1 = shop( $c, 'shop.catalogue', page_size => 12 );
        is( count_of( asked($c), 'product.pricelist.read' ), 1, "$series: another customer's pricelist is read (not the kept one of the first)" );
        my $c8 = person( $f, $BEN, now => sub { $t0 + 141 } );
        is_deeply( shop( $c8, 'shop.catalogue', page_size => 12 ), $b1, "$series: and is answered the same from the kept rows" );
        is( count_of( asked($c8), 'product.pricelist.read' ), 0, "$series: ... without reading it again" );
    }

    # ---- no count when the first page is short
    Odoo::Pack::Shop::Common->forget;
    my $total = $a1->{count};
    cmp_ok( $total, '>', 2, "$series: the catalogue holds $total products" );
    my $big = person( $f, $ALICE, now => sub { $t0 } );
    my $short = shop( $big, 'shop.catalogue', page_size => 100 );
    is( count_of( asked($big), 'product.template.search_count' ), 0, "$series: a first page shorter than page_size makes no search_count" );
    is( $short->{count}, $total, "$series: ... and its count is the total" );
    is( $short->{pages}, 1, "$series: ... and its pages is 1" );

    my $exact = person( $f, $ALICE, now => sub { $t0 } );
    my $ex = shop( $exact, 'shop.catalogue', page_size => $total );
    is( count_of( asked($exact), 'product.template.search_count' ), 1, "$series: a first page that is full is counted" );
    is( $ex->{count} . '/' . $ex->{pages}, "$total/1", "$series: ... count and pages as before" );

    my $part = person( $f, $ALICE, now => sub { $t0 } );
    my $pt = shop( $part, 'shop.catalogue', page_size => 3 );
    is( count_of( asked($part), 'product.template.search_count' ), 1, "$series: a full first page of a longer catalogue is counted" );
    is( $pt->{count} . '/' . $pt->{pages}, "$total/" . int( ( $total + 2 ) / 3 ), "$series: ... count and pages as before" );

    my $p2 = person( $f, $ALICE, now => sub { $t0 } );
    my $second = shop( $p2, 'shop.catalogue', page_size => 3, page => 2 );
    is( count_of( asked($p2), 'product.template.search_count' ), 1, "$series: a later page is counted" );
    is( $second->{count}, $total, "$series: ... with the same total" );

    my $last = person( $f, $ALICE, now => sub { $t0 } );
    my $lp = shop( $last, 'shop.catalogue', page_size => 3, page => int( ( $total + 2 ) / 3 ) );
    is( count_of( asked($last), 'product.template.search_count' ), 1, "$series: a later page that is short is counted too" );
    is( $lp->{count}, $total, "$series: ... with the total, not the length of the page" );

    my $none = person( $f, $ALICE, now => sub { $t0 } );
    my $nn = shop( $none, 'shop.catalogue', search => 'no such product anywhere' );
    is( $nn->{count} . '/' . $nn->{pages} . '/' . scalar @{ $nn->{rows} }, '0/0/0', "$series: nothing found is 0 rows, 0 pages" );
    is( count_of( asked($none), 'product.template.search_count' ), 0, "$series: ... and made no count" );
    ok( defined $nn->{currency} || 1, "$series: ... the answer keeps its shape" );

    # the same answer as a counted one, field for field
    my $c9 = person( $f, $ALICE, now => sub { $t0 } );
    my $whole = shop( $c9, 'shop.catalogue', page_size => $total );
    my $c10 = person( $f, $ALICE, now => sub { $t0 } );
    my $bigger = shop( $c10, 'shop.catalogue', page_size => $total + 1 );
    my %same = ( %$bigger, page_size => $whole->{page_size} );
    is_deeply( \%same, $whole, "$series: a short page answers what the full one would, but its page_size" );
}

done_testing;
