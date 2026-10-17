use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use FindBin ();

# docs/specs/caching-1.md offline: the arithmetic of scripts/cache-bench.pl and the rules of its
# prototype cache (not shipped), against a small fake server. No instance is touched.
require "$FindBin::Bin/../scripts/cache-bench.pl";

# --- statistics -----------------------------------------------------------------------------
is( CacheBench::Stats::median( 3, 1, 2 ),       2,   'median odd' );
is( CacheBench::Stats::median( 4, 1, 3, 2 ),    2.5, 'median even' );
is( CacheBench::Stats::median(),                undef, 'median of none' );
is( CacheBench::Stats::percentile( 95, 1 .. 100 ), 95, 'p95 nearest rank of 1..100' );
is( CacheBench::Stats::percentile( 95, 1 .. 20 ),  19, 'p95 of 20 values is the 19th' );
is( CacheBench::Stats::percentile( 50, 7 ),        7,  'p50 of one value' );
my $s = CacheBench::Stats::summarise( 10, 20, 30, 40 );
is_deeply( [ @$s{qw(n median_ms p95_ms mean_ms)} ], [ 4, 25, 40, 25 ], 'summarise' );

# --- staleness scoring ----------------------------------------------------------------------
{
    my @w = ( [ 101, 10 ], [ 102, 20 ], [ 103, 30 ] );
    my @seen = (
        [ 5,  undef, 0, undef ],    # before any write: not scored
        [ 12, 101,   1, 2 ],        # fresh
        [ 25, 101,   1, 15 ],       # missed the write that finished at 20: stale by 5
        [ 33, 101,   1, 23 ],       # missed 102 (finished 20): stale by 13
        [ 34, 103,   0, undef ],    # fresh
    );
    my $r = CacheBench::Run::score_staleness( \@w, \@seen, { lookups => 4, hits => 3 } );
    is( $r->{reads_scored},  4,   'scored reads' );
    is( $r->{stale_answers}, 2,   'stale answers' );
    is( $r->{stale_age_max_s}, 13, 'oldest stale age' );
    is( $r->{stale_age_median_s}, 9, 'median stale age' );
    is( $r->{cached_age_max_s}, 23, 'oldest cached age reported' );
    is( $r->{hit_rate}, 0.75, 'hit rate' );
}

# --- a fake server ---------------------------------------------------------------------------
# rows: id, name, price, active, write_date (second resolution, as Odoo reports it)
my $clock = 1_800_000_000;    # seconds; the fake server and the cache share it
sub stamp ($t) { my @g = gmtime($t); sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }
my %db;
my $calls = 0;
sub put ( $id, %v ) { $db{$id} = { id => $id, name => "n$id", price => 1, active => 1, %{ $db{$id} // {} }, %v, write_date => stamp($clock) } }
sub reset_db () { %db = (); $calls = 0; put( $_, price => $_ ) for 1 .. 5 }
sub matches ( $row, $domain, $all ) {
    for my $d (@$domain) {
        my ( $f, $op, $v ) = @$d;
        return 0 if $op eq '=' && ( $row->{$f} // '' ) ne $v;
        return 0 if $op eq 'in' && !grep { $_ == $row->{$f} } @$v;
    }
    return $all || $row->{active} ? 1 : 0;
}
sub server ( $model, $method, $args, $kw ) {
    $calls++;
    my $all = ref $kw->{context} && defined $kw->{context}{active_test} && !${ $kw->{context}{active_test} };
    if ( $method eq 'search_read' ) {
        my @rows = grep { matches( $_, $args->[0], $all ) } map { $db{$_} } sort { $a <=> $b } keys %db;
        @rows = map { my $r = $_; +{ id => $r->{id}, map { $_ => $r->{$_} } @{ $kw->{fields} } } } @rows;
        return \@rows;
    }
    if ( $method eq 'read' ) {
        return [ map { my $r = $db{$_}; +{ id => $r->{id}, map { $_ => $r->{$_} } @{ $args->[1] } } } @{ $args->[0] } ];
    }
    if ( $method eq 'read_group' ) {
        my @rows = grep { matches( $_, [], $all ) } values %db;
        my ($max) = sort { $b cmp $a } map { $_->{write_date} } @rows;
        return [ { __count => scalar(@rows), write_date => $max } ];
    }
    die "fake: $method";
}

my $dir = tempdir( CLEANUP => 1 );
sub cache ( $method, %o ) {
    return CacheBench::Cache->new( method => $method, rpc => \&server, login => $o{login} // 'shop', dir => $dir, ttl => 10, now => sub { $clock }, settle => 2 );
}
sub list ($c) { $c->begin_request; $c->read( 'x.thing', [], [qw(name price)], order => 'id' ) }
sub prices ($r) { join ',', map { $_->{price} } @{ $r->{rows} } }
sub fresh ($method) { $clock += 100; reset_db(); $clock += 3; require File::Path; File::Path::remove_tree( $dir, { keep_root => 1 } ); cache($method) }

# --- none ---------------------------------------------------------------------------------------
{
    my $c = fresh('none');
    my $r = list($c);
    is( $r->{cached}, 0, 'none: never cached' );
    is( list($c)->{cached}, 0, 'none: second read not cached either' );
}

# --- ttl ----------------------------------------------------------------------------------------
{
    my $c = fresh('ttl');
    my $r = list($c);
    is( $r->{cached}, 0, 'ttl: first read fills' );
    $calls = 0;
    $clock += 4;
    $r = list($c);
    is( $r->{cached}, 1, 'ttl: second read cached' );
    is( $r->{age},    4, 'ttl: a cached answer carries its age' );
    is( $calls,       0, 'ttl: a hit makes no call' );
    put( 3, price => 99 );
    is( prices( list($c) ), '1,2,3,4,5', 'ttl: stale inside the window' );
    $clock += 7;
    $r = list($c);
    is( $r->{cached}, 0, 'ttl: expired entry refills' );
    is( prices($r),   '1,2,99,4,5', 'ttl: sees the change after expiry' );
}

# --- wd -----------------------------------------------------------------------------------------
{
    my $c = fresh('wd');
    list($c);
    $clock += 5;
    $calls = 0;
    my $r = list($c);
    is( $r->{cached}, 1, 'wd: unchanged list is a hit' );
    is( $calls,       1, 'wd: a hit costs one call, ids and write_date only' );
    put( 3, price => 99 );
    $clock += 5;
    $calls = 0;
    $r = list($c);
    is( prices($r), '1,2,99,4,5', 'wd: a changed row is seen at once' );
    is( $r->{cached}, 0, 'wd: a refreshed answer is not marked cached' );
    is( $r->{reused}, 4, 'wd: only the changed row was re-read' );
    is( $calls,       2, 'wd: check plus one read of the changed ids' );
    put( 6, price => 6 );
    $clock += 5;
    is( prices( list($c) ), '1,2,99,4,5,6', 'wd: a new row appears' );
    put( 2, active => 0 );
    $clock += 5;
    is( prices( list($c) ), '1,99,4,5,6', 'wd: an archived row leaves' );
    delete $db{4};
    $clock += 5;
    is( prices( list($c) ), '1,99,5,6', 'wd: a deleted row leaves' );
}

# --- sig ----------------------------------------------------------------------------------------
{
    my $c = fresh('sig');
    list($c);
    $clock += 5;
    $calls = 0;
    my $r = list($c);
    is( $r->{cached}, 1, 'sig: unchanged model is a hit' );
    is( $calls,       1, 'sig: one signal call' );
    $c->begin_request;
    $calls = 0;
    $c->read( 'x.thing', [], [qw(name price)], order => 'id' );
    $c->read( 'x.thing', [ [ 'id', '=', 1 ] ], [qw(name)] );
    is( $calls, 2, 'sig: one signal per request, however many reads (second read is a first fill)' );
    $calls = 0;
    $c->begin_request;
    $c->read( 'x.thing', [], [qw(name price)], order => 'id' );
    $c->read( 'x.thing', [ [ 'id', '=', 1 ] ], [qw(name)] );
    is( $calls, 1, 'sig: two hits in a request share one signal call' );
    put( 3, price => 99 );
    $clock += 5;
    is( prices( list($c) ), '1,2,99,4,5', 'sig: any write moves the signal and refills' );
    $clock += 5;
    put( 2, active => 0 );
    $clock += 5;
    is( prices( list($c) ), '1,99,4,5', 'sig: an archive moves it (count, active_test off)' );
    $clock += 5;
    list($c);
    delete $db{5};
    $clock += 5;
    is( prices( list($c) ), '1,99,4', 'sig: an unlink moves it' );
}

# --- sigg: one signal for the page, on the model the caller names -------------------------------------
{
    my $c = fresh('sigg');
    $c->begin_request;
    $c->read( 'x.thing', [], [qw(name price)], order => 'id', via => 'x.lead' );
    $c->read( 'x.thing', [ [ 'id', '=', 1 ] ], [qw(name)], via => 'x.lead' );
    $clock += 5;
    $calls = 0;
    $c->begin_request;
    $c->read( 'x.thing', [], [qw(name price)], order => 'id', via => 'x.lead' );
    $c->read( 'x.thing', [ [ 'id', '=', 1 ] ], [qw(name)], via => 'x.lead' );
    is( $calls, 1, 'sigg: two hits in a page cost one signal call' );
}

# --- sigs: the signal itself is kept in the shared store for signal_ttl ----------------------------------
{
    my $c = fresh('sigs');
    list($c);
    $clock += 5;
    list($c);                       # the signal is read and kept at this second
    my $other = cache('sigs');      # another process
    $calls = 0;
    $clock += 1;
    is( list($other)->{cached}, 1, 'sigs: a second process hits' );
    is( $calls, 0, 'sigs: and makes no call at all inside signal_ttl' );
    put( 3, price => 99 );
    $clock += 0.5;
    is( prices( list($other) ), '1,2,3,4,5', 'sigs: a write is not seen inside signal_ttl (the bound)' );
    $clock += 5;
    is( prices( list($other) ), '1,2,99,4,5', 'sigs: seen once the kept signal expires' );
}

# --- the settle window: a second write in the second of the fill is not trusted ------------------
{
    my $c = fresh('sig');
    put( 1, price => 1 );    # written now
    list($c);    # fill at $clock; the data was written at the same second
    $clock += 0.5;
    is( list($c)->{cached}, 0, 'sig: an entry filled in the second of the last write is not trusted' );
    $clock += 3;
    list($c);
    $clock += 1;
    is( list($c)->{cached}, 1, 'sig: trusted once the write is older than the settle window' );
}

# --- rights: keyed by login -----------------------------------------------------------------------
{
    my $a = fresh('ttl');
    list($a);
    my $b = cache( 'ttl', login => 'other' );
    $calls = 0;
    my $r = list($b);
    is( $r->{cached}, 0, 'another login never hits the first login\'s entry' );
    ok( $calls > 0, 'another login asks the server' );
    is( list($a)->{cached}, 1, 'the first login still hits its own' );
    opendir my $dh, $dir or die;
    my @sub = grep { !/^\./ } readdir $dh;
    is( scalar(@sub), 2, 'one directory of entries per login' );
}

# --- live data is never stored or served -----------------------------------------------------------
for my $m (qw(none ttl wd sig)) {
    my $c = fresh($m);
    my $r = $c->live( 'x.thing', [], [qw(name price)] );
    put( 1, price => 500 );
    $clock += 1;
    my $r2 = $c->live( 'x.thing', [], [qw(name price)] );
    is( $r2->{rows}[0]{price}, 500, "$m: live read sees the write at once" );
    is( $r2->{cached}, 0, "$m: live read is never marked cached" );
    my $files = () = glob("$dir/*/*.json");
    is( $files, 0, "$m: live read leaves nothing in the store" );
}

# --- the store survives a second process -----------------------------------------------------------
{
    my $c = fresh('ttl');
    list($c);
    my $other = cache('ttl');    # a new object, as a new process would build
    $clock += 1;
    is( list($other)->{cached}, 1, 'a second cache object over the same dir hits' );
}

done_testing;
