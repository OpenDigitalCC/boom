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

# shop-64 (docs/specs/shop-64.md) offline, for each series: free_qty on each catalogue row (the first variant's, in the website's warehouse,
# shown or not); max_age on shop.catalogue, shop.product and shop.categories (the products, prices and categories may come from the data cache,
# the stock never does, each answer says which); and the Odoo calls each read makes after B5 (WORKLIST), counted. Run from the repository root.

my $tmp = tempdir( CLEANUP => 1 );
my %K   = %Odoo::Test::ShopFixture::KEY;
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
spew( "$tmp/svc.key", "$K{shopsvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );
my $n = 0;
# a context of its own for each call, as a worker makes one for each request; the data cache is on, in one directory per world
sub person ( $fake, $login, %o ) {
    $n++;
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none', pack_dirs => 'packs',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', act_as_conf => $svc_conf, cache_dir => $o{dir} // "$tmp/dc", data_cache => 1 );
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $K{$login} }, transport => $fake, retries => [0], cache_dir => $cfg->get("cache_dir"),
        service_args => { transport => $fake, retries => [0], cache_dir => $cfg->get("cache_dir") }, ( $o{now} ? ( now => $o{now} ) : () ) );
}
sub asked ($ctx) {
    my $p = $ctx->config->get('audit_log');
    return [] if !-e $p;
    return [ map { "$_->{model}.$_->{method}" } grep { ( $_->{event} // '' ) eq 'call' && $_->{method} !~ /\A(?:fields_get|version|authenticate)\z/ } map { JSON::PP->new->decode($_) } split /\n/, slurp($p) ];
}
sub shop ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub answer ( $ctx, $op, %p ) {
    my $r = $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run;
    return $r->{result} // $r;
}
sub rows_of ($r) { [ map { my %x = %$_; \%x } @{ $r->{rows} } ] }
sub strip ($r) { my %x = %$r; delete @x{qw(cached age checked parts)}; return \%x }
my $ALICE = 'alice@x.example';
my $BEN   = 'ben@bramble.example';

for my $series ( 16, 18 ) {
    my $T0 = 1_900_000_000;
    my $T  = $T0;
    my $clock = sub { $T };

    # ---- free_qty on the catalogue's rows
    {
        my $f   = Odoo::Test::ShopFixture->world( series => $series );
        my $r   = answer( person( $f, $ALICE, dir => "$tmp/fq$series" ), 'shop.catalogue', page_size => 50 );
        my $wh  = 1;
        my @bad = grep { defined $_->{variant} && ( $_->{free_qty} // 'undef' ) != Odoo::Test::ShopFixture::free_qty( $f, $_->{variant}, $wh ) } @{ $r->{rows} };
        ok( @{ $r->{rows} } > 3, "$series: the catalogue answers rows" );
        is( scalar @bad, 0, "$series: each row's free_qty is its first variant's free stock in the website's warehouse" ) or diag explain [ map { [ $_->{variant}, $_->{free_qty} ] } @bad ];
        my %row = map { $_->{template} => $_ } @{ $r->{rows} };
        for my $t ( 1, 2 ) {
            my $p = answer( person( $f, $ALICE, dir => "$tmp/fq$series" ), 'shop.product', template => $t )->{rows}[0];
            is( $row{$t}{free_qty}, $p->{variants}[0]{free_qty}, "$series: template $t: the catalogue's free_qty is shop.product's for the same variant" );
        }
        # a product that does not show its availability still gives the number (lazysite makes its own status of it)
        $f->{data}{'product.template'}{1}{show_availability} = 0;
        my $hid = answer( person( $f, $ALICE, dir => "$tmp/fq$series" ), 'shop.catalogue', page_size => 50 );
        my ($a1) = grep { $_->{template} == 1 } @{ $hid->{rows} };
        is( $a1->{free_qty}, $row{1}{free_qty}, "$series: free_qty is given whether or not the product shows its availability" );
        ok( !exists $r->{cached} && !exists $r->{parts}, "$series: without max_age the answer says nothing of a cache, as before" );
    }

    # ---- max_age: the second read comes from the cache, the stock is live, a write is seen
    {
        my $f   = Odoo::Test::ShopFixture->world( series => $series );
        $f->{clock} = $T0 - 3600;
        my $dir = "$tmp/ma$series";
        my %c;
        for my $op ( [ 'shop.catalogue', page_size => 12 ], [ 'shop.product', template => 1 ], [ 'shop.categories', counts => 1 ] ) {
            my ( $name, %p ) = @$op;
            $T = $T0;
            my $live  = answer( person( $f, $ALICE, dir => "$tmp/live$series" ), $name, %p );
            my $c1    = person( $f, $ALICE, dir => $dir, now => $clock );
            my $first = answer( $c1, $name, %p, max_age => 300 );
            is( $first->{cached}, 0, "$series $name: the first read with max_age is read from Odoo (cached 0)" );
            is_deeply( strip($first), $live, "$series $name: ... and answers as the read without max_age" );
            $T = $T0 + 20;
            my $c2     = person( $f, $ALICE, dir => $dir, now => $clock );
            my $second = answer( $c2, $name, %p, max_age => 300 );
            is( $second->{cached}, 1, "$series $name: the second within max_age comes from the cache (cached 1)" );
            is( $second->{checked}, 'signal', "$series $name: ... checked against the signal" );
            cmp_ok( $second->{age}, '>=', 20, "$series $name: ... and says its age" );
            is_deeply( strip($second), $live, "$series $name: ... with the same answer" );
            my $parts = $second->{parts};
            if ( $name eq 'shop.categories' ) {
                is_deeply( [ sort keys %$parts ], ['categories'], "$series $name: its part is the categories" );
            }
            else {
                is_deeply( $parts->{stock}, { cached => 0, live => 'required' }, "$series $name: the stock part is always live" );
                is( $parts->{products}{cached}, 1, "$series $name: the products part came from the cache" );
                is( $parts->{prices}{cached},   1, "$series $name: the prices part came from the cache" );
            }
            $c{$name} = [ scalar @{ asked($c1) }, scalar @{ asked($c2) }, asked($c2) ];
        }
        my $t = $T0 + 40;

        # the stock moves (a quant): free_qty follows at once, the cached parts stay cached
        my $v   = answer( person( $f, $ALICE, dir => "$tmp/live$series" ), 'shop.catalogue', page_size => 12 )->{rows}[0]{variant};
        my $was = Odoo::Test::ShopFixture::free_qty( $f, $v, 1 );
        $f->{shop}{onhand}{$v} = ( $f->{shop}{onhand}{$v} // 0 ) + 7;
        $T = $t;
        my $moved = answer( person( $f, $ALICE, dir => $dir, now => $clock ), 'shop.catalogue', page_size => 12, max_age => 300 );
        is( $moved->{rows}[0]{free_qty}, $was + 7, "$series: free_qty is read live under max_age: stock that moved is seen at once" );
        is( $moved->{parts}{products}{cached}, 1, "$series: ... while the product rows still come from the cache" );
        $f->{shop}{onhand}{$v} = 0;
        $f->{shop}{other}{$v}  = 0;
        my $out = answer( person( $f, $ALICE, dir => $dir, now => $clock ), 'shop.catalogue', page_size => 12, max_age => 300 );
        is( $out->{rows}[0]{orderable}, Odoo::Test::ShopFixture::free_qty( $f, $v, 1 ) > 0 ? 1 : 0, "$series: the stock part of orderable is live" );
        is( $out->{rows}[0]{reason}, ( $out->{rows}[0]{orderable} ? '' : 'out-of-stock' ), "$series: ... and so is reason out-of-stock" ) if !$out->{rows}[0]{orderable};

        # a write to a product moves the signal: the next read that looks at the signal (it is read again once it is max_age old) is fresh
        $f->{clock} = $t + 5;
        $f->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'write', [ [1], { name => 'Almonds, new' } ], {} );
        $T = $t + 60;
        my $fresh = answer( person( $f, $ALICE, dir => $dir, now => $clock ), 'shop.catalogue', page_size => 12, max_age => 30 );
        is( $fresh->{parts}{products}{cached}, 0, "$series: a write to a product moves the signal: the next read of the products is fresh" );
        my ($a1) = grep { $_->{template} == 1 } @{ $fresh->{rows} };
        is( $a1->{name}, 'Almonds, new', "$series: ... and answers the new name" );
        is( $fresh->{parts}{prices}{cached}, 0, "$series: ... and the prices of a product written are fresh too" );

        # a priced answer is kept per login and pricelist: another customer is not served the first one's prices
        $T = $t + 70;
        my $al = answer( person( $f, $ALICE, dir => $dir, now => $clock ), 'shop.product', template => 1, quantity => 12, max_age => 300 );
        my $bl = answer( person( $f, $BEN, dir => $dir, now => $clock ), 'shop.product', template => 1, quantity => 12, max_age => 300 );
        my $bn = answer( person( $f, $BEN, dir => "$tmp/live$series" ), 'shop.product', template => 1, quantity => 12 );
        is( $bl->{parts}{prices}{cached}, 0, "$series: another login's price is not served from the first one's" );
        is( $bl->{rows}[0]{variants}[0]{price}, $bn->{rows}[0]{variants}[0]{price}, "$series: ... it is the business customer's own price" );
        isnt( $al->{pricelist}{id}, $bl->{pricelist}{id}, "$series: ... (the two customers have different pricelists)" );

        # a max_age that is not a whole number of seconds is refused
        my $bad = eval { shop( person( $f, $ALICE, dir => $dir ), 'shop.catalogue', max_age => -5 ); 1 } ? undef : $@;
        $bad = $bad // '';
        like( ref $bad ? $bad->message : $bad, qr/max_age/, "$series: max_age below 0 is refused" );

        for my $name ( sort keys %c ) {
            note sprintf '%s %s with max_age: %d calls read from Odoo, %d from the cache: %s', $series, $name, $c{$name}[0], $c{$name}[1], join ' ', @{ $c{$name}[2] };
        }
    }

    # ---- B5: the calls each read makes, a person's second read within the kept time (the website, its pricelist and the settings kept)
    {
        my $f = Odoo::Test::ShopFixture->world( series => $series );
        my %max = ( 'shop.catalogue' => 7, 'shop.product' => 8, 'shop.categories' => 4 );
        for my $case ( [ 'shop.catalogue', page_size => 12 ], [ 'shop.product', template => 1 ], [ 'shop.product', template => 4 ], [ 'shop.categories', counts => 1 ] ) {
            my ( $name, %p ) = @$case;
            $T = $T0 + 1000;
            shop( person( $f, $ALICE, dir => "$tmp/b5$series", now => $clock ), $name, %p );
            $T = $T0 + 1010;
            my $c = person( $f, $ALICE, dir => "$tmp/b5$series", now => $clock );
            shop( $c, $name, %p );
            my $calls = asked($c);
            my %per;
            $per{$_}++ for @$calls;
            cmp_ok( scalar @$calls, '<=', $max{$name}, "$series $name (" . join( ',', map { "$_=$p{$_}" } sort keys %p ) . "): at most $max{$name} calls, the two of the person's identity included" )
                or diag explain $calls;
            is( $per{'product.product.read'} // 0, ( $name eq 'shop.catalogue' ? 1 : 0 ), "$series $name: one product.product read at most (shop.product's is one search_read)" );
            is( $per{'product.product.search_read'} // 0, ( $name eq 'shop.product' ? 1 : 0 ), "$series $name: ... and its variants, accessories and alternatives' variants in one search_read" ) if $name ne 'shop.categories';
            ok( !grep( { /\A(?:uom\.uom|product\.ribbon|product\.tag|product\.public\.category)\.read\z/ } @$calls ), "$series $name: units, ribbons, tags and category names are kept settings" )
                or diag explain $calls;
            note sprintf '%s %s: %d calls: %s', $series, $name, scalar @$calls, join ' ', @$calls;
        }
    }
}

done_testing;
