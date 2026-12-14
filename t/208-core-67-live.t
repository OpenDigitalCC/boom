use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();
use Time::HiRes ();
use lib 't/lib';

# core-67 live, on a disposable Odoo (docs/specs/core-67.md), through an in-process oomd: one run-apply core.set on a
# stamped partner makes the same result as run + approve + apply on its twin; a repeat with the same key writes
# nothing; the health answer lists run-apply. Timing: 20 of each path on the same write (a new ref each time), the
# medians printed as FACT lines; the test asserts only that every request succeeded. The stamped partners
# (cr67-NNNNNN) are removed at the end.
#
#   ODOO_OOM_LIVE_RUNAPPLY=1 ODOO_OOM_OPS_CONF=<ops config with allow_writes = 1> prove -l t/208-core-67-live.t
#
# Run from the repository root (scripts/live-proof.sh sets both).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNAPPLY=1 to run the live run-apply checks' if ( $ENV{ODOO_OOM_LIVE_RUNAPPLY} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Runs;
use Odoo::Test::Oomd qw(oomd_live_world oomd_start oomd_stop oomd_ask slurp);

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;

my $JSON = JSON::PP->new->canonical;
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub load1 () { open my $fh, '<', '/proc/loadavg' or return '?'; my ($l) = split ' ', scalar <$fh>; close $fh; $l }

# the test's own calls, through the guard like everything else
my $C    = Odoo::Ops::Context->new( config => $cfg );
my $odoo = $C->client;
sub rpc ( $model, $method, $args, $kw = {} ) { $C->guard->with_scope( { $model => [$method] }, 'live-test', sub { $odoo->execute_kw( $model, $method, $args, $kw ) } ) }
my $series = eval { $odoo->uid; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'cr67-' . substr( time, -6 );
END {
    local $@;
    return if !$C;
    my $ids = eval { rpc( 'res.partner', 'search', [ [ [ 'name', 'like', 'cr67-' ] ] ], { context => { active_test => JSON::PP::false } } ) };
    eval { rpc( 'res.partner', 'unlink', [$ids] ) } if $ids && @$ids;
    diag "LEFT: could not remove the cr67 partners: $@" if $@;
}
sub stamped () { rpc( 'res.partner', 'search', [ [ [ 'name', 'like', $stamp ] ] ], { context => { active_test => JSON::PP::false } } ) }
sub read1 ( $id, @f ) { rpc( 'res.partner', 'read', [ [$id], [@f] ] )->[0] }

# the twins: one for run-apply, one for the three requests
my $one   = rpc( 'res.partner', 'create', [ { name => "$stamp one" } ] );
my $three = rpc( 'res.partner', 'create', [ { name => "$stamp three" } ] );
( $one, $three ) = map { ref $_ ? $_->[0] : $_ } $one, $three;
ok( $one && $three, "two stamped partners, $one and $three" );

my $w = oomd_live_world($conf_path);
oomd_start( $w, name => 'ra67', extra => "workers = 1\n" );
like( $w->{ready}{ra67} // '', qr/\Aoomd ra67 ready /, 'the daemon is up' ) or BAIL_OUT('no daemon');
END { oomd_stop( $w, 'ra67' ) if $w }

my $h = oomd_ask( $w, 'ra67', { verb => 'health' } )->{result};
ok( ( grep { $_ eq 'run-apply' } @{ $h->{phases} // [] } ), 'the health answer lists run-apply among the phases' ) or diag explain $h->{phases};

sub set_req ( $id, $ref ) { ( op => 'core.set', actor => 'binding:cr67', params => { model => 'res.partner', id => $id, 'set.ref' => $ref } ) }
sub via_three ( $id, $ref, $key, $tag ) {
    my $p = oomd_ask( $w, 'ra67', { set_req( $id, $ref ), phase => 'run', id => "$tag-r" } );
    return ( $p, undef, undef ) if !$p->{ok};
    my $a = oomd_ask( $w, 'ra67', { phase => 'approve', id => "$tag-a", plan => $p->{result}{run_id}, actor => 'binding:cr67', note => 'immediate', idem => $key } );
    return ( $p, $a, undef ) if !$a->{ok};
    my $y = oomd_ask( $w, 'ra67', { phase => 'apply', id => "$tag-b", plan => $p->{result}{run_id}, idem => $key } );
    return ( $p, $a, $y );
}
sub via_one ( $id, $ref, $key, $tag ) {
    return oomd_ask( $w, 'ra67', { set_req( $id, $ref ), phase => 'run-apply', id => $tag, note => 'immediate', idem => $key } );
}
sub runs_count () { opendir my $dh, $w->{runs} or return 0; my $n = grep { !/^\./ } readdir $dh; closedir $dh; $n }
sub record ($id) { Odoo::Ops::Runs->new( dir => $w->{runs} )->peek($id) }

# ---- one run-apply against run + approve + apply on the twin ----------------------------------------------------------
my $ra = via_one( $one, "$stamp-v1", "$stamp-K1", 'ra1' );
ok( $ra->{ok}, 'run-apply core.set is answered' ) or diag $JSON->encode($ra);
my $r = $ra->{result} // {};
is( $r->{kind}, 'result', 'kind: result' );
ok( $r->{run_id} && $r->{dir} && $r->{path} && $r->{fingerprint}, 'run_id, dir, path and fingerprint' );
is( $r->{approval}{state}, 'approved', 'the approval record, approved' );
is( $r->{approval}{approval}{by}, 'binding:cr67', '... by the request\'s actor' );
is( $r->{result}{counts}{done}, 1, 'one change done' );
is( read1( $one, 'ref' )->{ref}, "$stamp-v1", 'the partner is written' );

my ( $p3, $a3, $y3 ) = via_three( $three, "$stamp-v1", "$stamp-K3", 't1' );
ok( $p3->{ok} && $a3 && $a3->{ok} && $y3 && $y3->{ok}, 'run, approve and apply on the twin are answered' ) or diag $JSON->encode( [ $p3, $a3, $y3 ] );
is( read1( $three, 'ref' )->{ref}, "$stamp-v1", 'the twin is written the same' );
my $res1 = $JSON->decode( slurp("$r->{dir}/result.json") // '{}' );
my $res3 = $JSON->decode( slurp("$y3->{result}{dir}/result.json") // '{}' );
is_deeply( [ @$res1{qw(applied op total counts by_bucket)} ], [ @$res3{qw(applied op total counts by_bucket)} ], 'result.json is the one apply writes' );
my $rec1 = record( $r->{run_id} );
my $rec3 = record( $p3->{result}{run_id} );
is_deeply( [ @$rec1{qw(state op buckets)} ], [ @$rec3{qw(state op buckets)} ], 'the run record is the same (state, op, buckets)' );
is_deeply( [ @{ $rec1->{approval} }{qw(by note)} ], [ @{ $rec3->{approval} }{qw(by note)} ], 'the approval is the one approve records' );
is_deeply( [ sort keys %$r ], [ sort( keys %{ $y3->{result} }, qw(run_id fingerprint approval) ) ], 'the answer is apply\'s with run_id, fingerprint and approval' );

# ---- a repeat with the same key writes nothing -------------------------------------------------------------------------
my $wd     = read1( $one, 'write_date' )->{write_date};
my $nruns  = runs_count();
my $again  = via_one( $one, "$stamp-v1", "$stamp-K1", 'ra1b' );
ok( $again->{ok}, 'the repeat is answered' ) or diag $JSON->encode($again);
is( $again->{result}{repeat}, 1, '... as a repeat' );
is( $again->{result}{run_id}, $r->{run_id}, '... of the first run' );
is( runs_count(), $nruns, 'no new run folder' );
is( read1( $one, 'write_date' )->{write_date}, $wd, 'the partner was not written again (write_date unchanged)' );

# ---- timing: 20 of each path on the same write -------------------------------------------------------------------------
my $n = 20;
my ( @t1, @t3, $bad1, $bad3 );
( $bad1, $bad3 ) = ( 0, 0 );
for my $i ( 1 .. $n ) {
    my $t0 = Time::HiRes::time();
    my $x  = via_one( $one, "$stamp-t$i", "$stamp-T1-$i", "tm1-$i" );
    push @t1, Time::HiRes::time() - $t0;
    $bad1++ if !$x->{ok} || ( $x->{result}{kind} // '' ) ne 'result';
    $t0 = Time::HiRes::time();
    my ( undef, undef, $y ) = via_three( $three, "$stamp-t$i", "$stamp-T3-$i", "tm3-$i" );
    push @t3, Time::HiRes::time() - $t0;
    $bad3++ if !$y || !$y->{ok} || ( $y->{result}{kind} // '' ) ne 'result';
}
is( $bad1, 0, "$n run-apply writes succeeded" );
is( $bad3, 0, "$n run + approve + apply writes succeeded" );
is( read1( $one, 'ref' )->{ref}, "$stamp-t$n", 'the last run-apply write stands' );
is( read1( $three, 'ref' )->{ref}, "$stamp-t$n", 'the last three-request write stands' );
my $median = sub (@v) { @v = sort { $a <=> $b } @v; return ( $v[ $#v / 2 ] + $v[ @v / 2 ] ) / 2 };
my ( $min1, $max1 ) = ( sort { $a <=> $b } @t1 )[ 0, -1 ];
my ( $min3, $max3 ) = ( sort { $a <=> $b } @t3 )[ 0, -1 ];
fact( "series $series core-67 timing, median of $n",
    sprintf( 'run-apply %.1f ms (min %.1f, max %.1f); run + approve + apply %.1f ms (min %.1f, max %.1f); load %s',
        1000 * $median->(@t1), 1000 * $min1, 1000 * $max1, 1000 * $median->(@t3), 1000 * $min3, 1000 * $max3, load1() ) );

is( oomd_stop( $w, 'ra67' ), 0, 'SIGTERM stops the daemon with exit 0' );

# ---- clean up -----------------------------------------------------------------------------------------------------------
rpc( 'res.partner', 'unlink', [ stamped() ] );
is_deeply( stamped(), [], 'the stamped partners are removed' );

done_testing;
