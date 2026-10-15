use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();

# core.import live, on a disposable Odoo: partners and products loaded
# from records a program has already mapped (the middleware case), then
# the same through the command line from a CSV. Gated twice: an ops
# config with allow_writes = 1, and ODOO_OOM_LIVE_IMPORT=1 in the
# environment, so it never runs against a real instance by accident.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live import' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::Import;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op (%params) { Odoo::Ops::Core::Import->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'import-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}

use Odoo::Client;
# unguarded, for the checks: an operation's client refuses reads outside its scope
my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $stamp  = 'OOMI' . substr( time, -6 );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

# --- partners from in-process records ----------------------------------------------------
my @partners = (
    { key => "$stamp-1", values => { ref => "$stamp-1", name => "$stamp Alpha Ltd", country_id => 'GB', category_id => 'OOM Import', is_company => 'yes', comment => "Loaded by core.import\n\nsecond paragraph" } },
    { key => "$stamp-2", values => { ref => "$stamp-2", name => "$stamp Beta", email => lc("$stamp-2") . '@example.com', country_id => 'fr' } },
    { key => "$stamp-3", values => { ref => "$stamp-3", name => "$stamp Gamma" }, held => 'rule:no trading address' },
    { key => "$stamp-4", values => { ref => "$stamp-4", name => "$stamp Delta", country_id => 'ZZ' } },
);
my %pp = ( model => 'res.partner', key => ['ref'], records => \@partners,
    lookup => { country_id => 'code' }, create_missing => ['res.partner.category'] );

my $plan = run_op(%pp);
my $bk = $plan->buckets;
is( $bk->{create}, 2, 'two partners to create' ) or diag explain $bk;
is( $bk->{'held-rule'}, 1, "the caller's hold is carried" );
is( $bk->{unresolved}, 1, 'unknown country held' );
is( $plan->to_hash->{input_count}, 4, 'four rows in' );
my $r = apply($plan);
ok( $r->ok, 'partners applied' ) or do { open my $jf, '<', $r->to_hash->{journal} or die; diag $_ for grep { /"failed"/ } <$jf> };
is( $r->verified, $r->counts->{done}, 'every done change read back' );

my $got = $odoo->model('res.partner')->search_read( [ [ 'ref', 'in', [ "$stamp-1", "$stamp-2" ] ] ],
    [qw(ref name country_id category_id is_company comment email)] );
is( scalar @$got, 2, 'two partners exist' );
my %by_ref = map { $_->{ref} => $_ } @$got;
is( $by_ref{"$stamp-1"}{country_id}[1], 'United Kingdom', 'country by code' );
ok( $by_ref{"$stamp-1"}{is_company}, 'boolean landed' );
like( $by_ref{"$stamp-1"}{comment}, qr{<p>Loaded by core.import</p>}, 'html paragraphs' );
my $cat = $odoo->model('res.partner.category')->read( $by_ref{"$stamp-1"}{category_id}, ['name'] );
is( $cat->[0]{name}, 'OOM Import', 'tag created when missing, then linked' );
is( $by_ref{"$stamp-2"}{country_id}[1], 'France', 'lookup is case-insensitive' );

my $again = run_op(%pp);
is_deeply( [ @{ $again->buckets }{qw(unchanged held-rule unresolved)} ], [ 2, 1, 1 ], 're-run: the two that landed are unchanged' )
    or diag explain $again->buckets;

my $ow = run_op( model => 'res.partner', key => ['ref'], on_match => 'overwrite',
    records => [ { ref => "$stamp-1", name => "$stamp Alpha Limited", email => 'alpha@example.com' } ] );
is_deeply( $ow->buckets, { update => 1 }, 'overwrite plans one update' );
my $ch = $ow->changes->[0];
is_deeply( $ch->{vals}, { name => "$stamp Alpha Limited", email => 'alpha@example.com' }, 'name differs, email fills' );
is( $ch->{before}{name}, "$stamp Alpha Ltd", 'before-image is the live name' );
ok( apply($ow)->ok, 'update applied' );
is( $odoo->model('res.partner')->search_read( [ [ 'ref', '=', "$stamp-1" ] ], ['name'] )->[0]{name}, "$stamp Alpha Limited", 'renamed' );

# --- products: templates keyed by default_code, then variant barcodes ------------------------
# the root category is "All" on 16 and "Goods" on 19: take the first one by name, live
my $categ = $odoo->model('product.category')->search_read( [], ['name'], order => 'id', limit => 1 )->[0]{name};
my @templates = map { { default_code => "$stamp-P$_", name => "$stamp Product $_", list_price => 10 * $_ . '.50', type => 'consu', categ_id => $categ, sale_ok => 'true' } } 1 .. 2;
my $tp = run_op( model => 'product.template', key => ['default_code'], records => \@templates );
is_deeply( $tp->buckets, { create => 2 }, 'two templates to create' ) or diag explain $tp->buckets;
ok( apply($tp)->ok, 'templates applied' );
my $tmpl = $odoo->model('product.template')->search_read( [ [ 'default_code', 'like', "$stamp-P" ] ], [qw(default_code list_price categ_id)] );
is( scalar @$tmpl, 2, 'two templates exist' );
is( ( sort { $a <=> $b } map { $_->{list_price} } @$tmpl )[1], 20.5, 'price coerced' );
is( $tmpl->[0]{categ_id}[1], $categ, 'category by name' );
is_deeply( run_op( model => 'product.template', key => ['default_code'], records => \@templates )->buckets, { unchanged => 2 }, 're-run: unchanged' );

# the variants exist now; barcodes live on the variant
my $vp = run_op( model => 'product.product', key => ['default_code'],
    records => [ map { { default_code => "$stamp-P$_", barcode => "$stamp$_" } } 1 .. 2 ] );
is_deeply( $vp->buckets, { update => 2 }, 'variants matched by their code; barcodes to write' ) or diag explain $vp->buckets;
ok( apply($vp)->ok, 'barcodes applied' );
is( $odoo->model('product.product')->search_read( [ [ 'barcode', '=', "${stamp}1" ] ], ['default_code'] )->[0]{default_code}, "$stamp-P1", 'barcode on the variant' );

# --- lines by composite key: the order and the product (fourth try-out, item 2) --------------------
{
    my ($pid) = @{ $odoo->model('res.partner')->search( [ [ 'ref', '=', "$stamp-1" ] ] ) };
    my $so = $odoo->model('sale.order')->create( { partner_id => $pid } );
    my $other = $odoo->model('sale.order')->create( { partner_id => $pid } );
    my $oname = $odoo->model('sale.order')->read_one( $so, ['name'] )->{name};
    my @lines = map { { key => "L$_", values => { order_id => $oname, product_id => "$stamp Product $_", name => "$stamp line $_", product_uom_qty => $_, price_unit => 10 } } } 1 .. 2;
    my %lp = ( model => 'sale.order.line', key => [ 'order_id', 'product_id' ], records => \@lines );
    my $e = eval { run_op( model => 'sale.order', key => ['name'], records => [ { name => 'x', order_line => ['a'] } ] ); 1 } ? undef : $@;
    ok( ref $e && $e->kind eq 'usage' && $e->fix =~ /sale\.order\.line with its own import/, 'a one2many in a row is usage, with the fix naming the line model' ) or diag "$e";
    my $lplan = run_op(%lp);
    is_deeply( $lplan->buckets, { create => 2 }, "two lines of one order are two creates on $series" ) or diag explain $lplan->buckets;
    like( join( "\n", @{ $lplan->to_hash->{notes} } ), qr/existing records considered: 0 .*those of the order_id values the rows name/, 'only the lines of that order are considered' );
    my $lr = apply($lplan);
    ok( $lr->ok, 'both lines applied' ) or do { open my $jf, '<', $lr->to_hash->{journal} or die; diag $_ for grep { /"failed"/ } <$jf> };
    is( scalar @{ $odoo->model('sale.order.line')->search( [ [ 'order_id', '=', $so ] ] ) }, 2, 'the order has its two lines' );
    is_deeply( run_op(%lp)->buckets, { unchanged => 2 }, 're-run: both lines recognised by order and product' );
    # a further row for a pair that exists is recognised, not made a second line
    my $stale = run_op( %lp, records => [ { key => 'S', values => { order_id => $oname, product_id => "$stamp Product 2", name => 'again' } } ] );
    is_deeply( $stale->buckets, { unchanged => 1 }, 'a third row for an existing pair is unchanged, not a second line' );
    for my $o ( $so, $other ) {
        eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$o] ] ) };
        eval { $odoo->model('sale.order')->unlink( [$o] ) };
    }
}

# --- the command line: a CSV of records ----------------------------------------------------
my $dir = tempdir( 'import-cli-XXXX', DIR => $runs );
my $csv = File::Spec->catfile( $dir, 'partners.csv' );
open my $fh, '>', $csv or die $!;
print {$fh} "ref,name,country_id\n$stamp-5,$stamp Epsilon,GB\n$stamp-1,$stamp Alpha Limited,GB\n";
close $fh;
my $out = qx(perl -Ilib bin/oom-ops run core.import --conf $conf_path --set model=res.partner --set key=ref --set rows=$csv --set 'lookup={"country_id":"code"}' --json 2>/dev/null);
my $j = eval { JSON::PP->new->decode($out) };
ok( $j && $j->{plan}, 'oom-ops run core.import wrote a plan' ) or diag $out;
is_deeply( $j->{buckets}, { create => 1, unchanged => 1 }, 'csv: one new, one already there' ) or diag explain $j->{buckets};
my $refused = qx(perl -Ilib bin/oom-ops apply --conf $conf_path --plan $j->{plan} 2>&1);
like( $refused, qr{refused/unapproved}, 'oom-ops apply refuses a plan nobody approved' ) or diag $refused;
my $appr = qx(perl -Ilib bin/oom-ops approve --conf $conf_path --plan $j->{plan} --note live --json 2>/dev/null);
is( eval { JSON::PP->new->decode($appr)->{state} }, 'approved', 'oom-ops approve records the approval' ) or diag $appr;
my $ap = qx(perl -Ilib bin/oom-ops apply --conf $conf_path --plan $j->{plan} --json 2>/dev/null);
my $aj = eval { JSON::PP->new->decode($ap) };
ok( $aj && $aj->{counts}{done} == 1, 'oom-ops apply did the one create' ) or diag $ap;

done_testing;
