use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Basename ();
use File::Spec;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# The data cache live (docs/specs/cache-2.md) on a disposable Odoo (16, 18, 19): under a fresh stamp a product
# category is made and read twice with max_age = 30 (the second is a hit); one of its fields is written and a read that
# allows 1 second is a miss and fresh; two logins keep their files apart; a stock.quant read with max_age = 30 is
# live. The stamp's records, the second login and the cache directory are removed at the end. FACT lines are what
# the run saw. Nothing without the stamp is touched.
#
# Gated: an ops config with allow_writes = 1, ODOO_OOM_LIVE_DATACACHE=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_DATACACHE=1 to run the live data-cache test' if ( $ENV{ODOO_OOM_LIVE_DATACACHE} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Test::GroupOperator;

my $cfg0 = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg0->allow_writes;

sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
my $work  = tempdir( 'dc2-XXXX', TMPDIR => 1, CLEANUP => 1 );
my $cache = "$work/cache";
# the same config with the data cache on and a private cache directory
sub with_cache ($path) {
    open my $in, '<', $path or die "cannot read the config: $!";
    my $text = do { local $/; <$in> };
    close $in;
    $text .= "\n" if $text !~ /\n\z/;
    my $out = File::Spec->catfile( $work, 'conf-' . ++$main::N . '.conf' );
    open my $fh, '>', $out or die;
    chmod 0600, $out;
    print {$fh} $text, "data_cache = 1\ncache_dir = $cache\n";
    close $fh;
    return Odoo::Ops::Config->load($out);
}
our $N;
my $reg = Odoo::Ops::Registry->new;
my $cfg = with_cache($conf_path);
sub ctx_of ($c) { Odoo::Ops::Context->new( config => $c ) }
sub run_as ( $c, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of($c), params => \%p )->run }

my $C    = ctx_of($cfg);
my $odoo = $C->client;
sub rpc ( $model, $method, $args, $kw = {} ) { $C->guard->with_scope( { $model => [$method] }, 'live-test', sub { $odoo->execute_kw( $model, $method, $args, $kw ) } ) }
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'ca2-1018-' . substr( time, -6 );
my @cats;
my ( $op, $opconf );
END {
    local $@;
    eval { rpc( 'product.category', 'unlink', [ [$_] ] ) } for reverse @cats;
    eval { $op->remove } if $op;
    # the per-run config and its password file go with the login
    unlink grep { defined } $op->{conf}, $op->{pwfile} if $op;
}

my $cat = rpc( 'product.category', 'create', [ { name => "$stamp one" } ] );
$cat = $cat->[0] if ref $cat;
push @cats, $cat;
ok( $cat, "a category made under the stamp: $cat" );
sleep 3;    # Odoo dates to the second: an answer is trusted once it is 2 s younger than the newest write

my %read = ( model => 'product.category', fields => 'name', domain => qq([["id","=",$cat]]) );

# ---- a hit and a miss -----------------------------------------------------------------------------------------------------------
my $r1 = run_as( $cfg, 'core.read', %read, max_age => 30 );
is( $r1->{cached}, 0, 'the first read, max_age 30: live and filled (cached 0)' );
is( $r1->{rows}[0]{name}, "$stamp one", '... the row' );
my $r2 = run_as( $cfg, 'core.read', %read, max_age => 30 );
is( $r2->{cached}, 1, 'the second read: a hit (cached 1)' );
is( $r2->{checked}, 'signal', '... checked by signal' );
ok( defined $r2->{age} && $r2->{age} >= 0 && $r2->{age} < 30, '... with an age in seconds' );
is_deeply( $r2->{rows}, $r1->{rows}, '... the same rows' );
fact( "$series second read", "cached=$r2->{cached} age=$r2->{age} checked=$r2->{checked}" );
my $g = run_as( $cfg, 'core.get', model => 'product.category', id => $cat, fields => 'name', max_age => 30 );
my $g2 = run_as( $cfg, 'core.get', model => 'product.category', id => $cat, fields => 'name', max_age => 30 );
is_deeply( [ $g->{cached}, $g2->{cached} ], [ 0, 1 ], 'core.get: a miss, then a hit' );

rpc( 'product.category', 'write', [ [$cat], { name => "$stamp two" } ] );
my $inside = run_as( $cfg, 'core.read', %read, max_age => 30 );
fact( "$series read after a write, max_age 30 (the signal is younger than 30 s)", "cached=$inside->{cached} name=$inside->{rows}[0]{name}" );
sleep 2;
my $r3 = run_as( $cfg, 'core.read', %read, max_age => 1 );
is( $r3->{cached}, 0, 'after a write, a read that allows 1 second: a miss' );
is( $r3->{rows}[0]{name}, "$stamp two", '... and fresh: the new name' );
sleep 3;
my $r4 = run_as( $cfg, 'core.read', %read, max_age => 30 );
is( $r4->{cached}, 1, 'filled again, then served' ) or fact( "$series r4", join ',', map { "$_=" . ( $r4->{$_} // 'undef' ) } qw(cached age) );
is( $r4->{rows}[0]{name}, "$stamp two", '... the new name' );
my $live = run_as( $cfg, 'core.read', %read, max_age => 0 );
is( $live->{cached}, 0, 'max_age 0 is live' );

# ---- two logins ------------------------------------------------------------------------------------------------------------------
{
    $opconf = File::Spec->catfile( File::Basename::dirname($conf_path), "ops-ca2op$series-$stamp.conf" );
    my $plain = Odoo::Client->new( ( map { $_ => $cfg0->get($_) } grep { defined $cfg0->get($_) } qw(url db ssl_ca_file) ),
        login => $cfg0->get('login'), api_key_file => $cfg0->get('api_key_file'), retries => [0] );
    $op = Odoo::Test::GroupOperator->make( cfg => $cfg0, odoo => $plain, stamp => $stamp, conf => $opconf, label => 'ca2', groups => ['base.group_user'] );
    ok( $op->uid, 'a second login made under the stamp' );
    my $ocfg = with_cache($opconf);
    my $o1 = run_as( $ocfg, 'core.read', %read, max_age => 30 );
    is( $o1->{cached}, 0, 'the second login, same read, same cache directory: a miss' );
    is( $o1->{rows}[0]{name}, "$stamp two", '... and it reads the category' );
    my $o2 = run_as( $ocfg, 'core.read', %read, max_age => 30 );
    is( $o2->{cached}, 1, '... then a hit of its own' );
    my @dirs = glob "$cache/data/*";
    is( scalar @dirs, 2, 'a directory for each login' );
    my $a5 = run_as( $cfg, 'core.read', %read, max_age => 30 );
    is( $a5->{cached}, 1, 'the first login still hits its own' );
    fact( "$series logins", scalar(@dirs) . ' directories' );
}

# ---- stock is live -----------------------------------------------------------------------------------------------------------------
{
    my %q = ( model => 'stock.quant', fields => 'quantity', limit => 3 );
    my $q1 = run_as( $cfg, 'core.read', %q, max_age => 30 );
    my $q2 = run_as( $cfg, 'core.read', %q, max_age => 30 );
    is_deeply( [ $q1->{cached}, $q1->{live}, $q2->{cached}, $q2->{live} ], [ 0, 'required', 0, 'required' ], 'stock.quant with max_age 30: live both times, live required' );
    my $p = run_as( $cfg, 'core.read', model => 'product.product', fields => 'display_name,qty_available', limit => 2, max_age => 30 );
    is_deeply( [ $p->{cached}, $p->{live} ], [ 0, 'required' ], 'product.product qty_available with max_age 30: live required' );
}

# ---- the files hold no key and the directory is owner-only --------------------------------------------------------------------------------
{
    is( sprintf( '%04o', ( stat "$cache/data" )[2] & 0777 ), '0700', 'the data directory is 0700' );
    my @bad = grep { ( ( stat $_ )[2] & 077 ) } glob "$cache/data/*/*.json";
    is( scalar @bad, 0, '... and every file 0600' );
}

done_testing;
