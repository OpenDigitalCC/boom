use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Time::HiRes ();
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Registry;
use Odoo::Ops::Service;

# shop-64 (docs/specs/shop-64.md, WORKLIST B4): a worker of oomd keeps one registry and looks at its packs at its first
# request and then at most once every pack_check seconds. Between two looks a request builds no registry and reads no pack
# file; a pack changed on disk is served from its new code after the next look; pack_check = 0 looks on every request (the
# 0.63 behaviour). In-process, a daemon-mode service over the fake (no oomd is started), a few hundred requests at most.
# Run from the repository root.

$ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::CliFake';
my $tmp   = tempdir( CLEANUP => 1 );
my $packs = Cwd::abs_path('packs');
my $n     = 0;
sub service (%c) {
    $n++;
    my $pack_check = delete $c{pack_check};
    mkdir "$tmp/runs$n";
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", record_reads => 0, cache_dir => "$tmp/cache$n", %c );
    return Odoo::Ops::Service->new( config => $cfg, mode => 'daemon', credentials => {}, name => "reg$n", ( defined $pack_check ? ( pack_check => $pack_check ) : () ) );
}
my $READ = Odoo::Ops::json()->encode( { v => 1, op => 'core.read', phase => 'run', params => { model => 'res.partner', fields => 'name' }, id => 'r' } );
sub serve ( $svc, $line = $READ ) {
    my ( $out, $outcome ) = $svc->serve_line($line);
    is( $outcome, 'ok', 'the request is answered' ) or diag $out;
    return Odoo::Ops::json()->decode($out);
}
# the milliseconds of each of $count requests, after three not counted
sub timed ( $svc, $count ) {
    my @ms;
    for my $i ( 1 .. $count + 3 ) {
        my $t = Time::HiRes::time;
        my ( $out, $outcome ) = $svc->serve_line($READ);
        die "not answered: $out\n" if $outcome ne 'ok';
        push @ms, ( Time::HiRes::time - $t ) * 1000 if $i > 3;
    }
    return [ sort { $a <=> $b } @ms ];
}
sub median ($ms) { $ms->[ int( @$ms / 2 ) ] }

# ---- one registry between two looks, the repository's packs configured
{
    my $svc = service( pack_dirs => $packs );
    serve($svc) for 1 .. 3;
    my $before = Odoo::Ops::Registry->built;
    my $ok = 1;
    for ( 1 .. 50 ) { my ( undef, $o ) = $svc->serve_line($READ); $ok = 0 if $o ne 'ok' }
    ok( $ok, 'fifty requests are answered' );
    is( Odoo::Ops::Registry->built - $before, 0, 'between two looks no registry is built: the worker keeps one' );

    my $every = service( pack_dirs => $packs, pack_check => 0 );
    serve($every);
    my $b0 = Odoo::Ops::Registry->built;
    serve($every) for 1 .. 5;
    cmp_ok( Odoo::Ops::Registry->built - $b0, '>=', 5, 'pack_check = 0 looks at the packs on every request (a registry built for each look)' );

    # the micro-benchmark: the same read with the look on every request (as 0.63 did each request) and with the default
    my $slow = timed( $every, 150 );
    my $fast = timed( $svc, 150 );
    my %p = Odoo::Ops::Registry->new( pack_dirs => [$packs] )->packs;
    note sprintf 'per request, in-process, %d packs: pack_check = 0 median %.2f ms (p90 %.2f); default median %.2f ms (p90 %.2f)',
        scalar( keys %p ), median($slow), $slow->[ int( @$slow * 0.9 ) ], median($fast), $fast->[ int( @$fast * 0.9 ) ];
    cmp_ok( median($fast), '<', median($slow), 'a request that skips the pack look is quicker than one that makes it' );

    # the callers that built one per use (Odoo::Ops::Pack's composed reads, Operation's handler lookup, Invariant's packs) all ask
    # Registry->new with no arguments: in a worker each gets the kept registry, and nothing is built
    serve($svc);
    my $kept = Odoo::Ops::Registry->kept;
    ok( $kept, 'the worker holds a kept registry' );
    my $b1 = Odoo::Ops::Registry->built;
    is( Odoo::Ops::Registry->new, $kept, 'Registry->new with no arguments answers the kept registry' );
    is( Odoo::Ops::Registry->new, $kept, '... every time' );
    is( Odoo::Ops::Registry->built - $b1, 0, '... and builds none' );
    isnt( Odoo::Ops::Registry->new( pack_dirs => [$packs] ), $kept, 'a registry asked with its own arguments is its own' );
}

# ---- a pack changed on disk is served from its new code after the next look, and not before
{
    my $dir = "$tmp/packs";
    my $put = sub ( $v, $word ) {
        make_path("$dir/hello/lib/Odoo/Pack/Hello");
        open my $y, '>', "$dir/hello/pack.yaml" or die $!;
        print {$y} "name: hello\nversion: $v\noom_min: \"0.30\"\nnamespace: Odoo::Pack::Hello\nseries: [16]\nsummary: a pack for the test of the look\n";
        close $y;
        open my $m, '>', "$dir/hello/lib/Odoo/Pack/Hello/Say.pm" or die $!;
        print {$m} "package Odoo::Pack::Hello::Say;\nuse strict; use warnings;\nuse parent 'Odoo::Ops::Operation';\nsub op_name { 'hello.say' }\nsub summary { 'says a word' }\nsub params { {} }\nsub report { { word => '$word' } }\n1;\n";
        close $m;
    };
    $put->( '1.0.0', 'first' );
    my $say = Odoo::Ops::json()->encode( { v => 1, op => 'hello.say', phase => 'run', params => {}, id => 's' } );
    my $svc = service( pack_dirs => $dir, pack_check => 2 );
    is( serve( $svc, $say )->{result}{report}{word}, 'first', 'a pack operation is served' );
    $put->( '1.0.1', 'second' );
    is( serve( $svc, $say )->{result}{report}{word}, 'first', 'a pack changed on disk is not looked at before pack_check seconds have passed' );
    Time::HiRes::sleep(2.2);
    is( serve( $svc, $say )->{result}{report}{word}, 'second', '... and is served from its new code by the first request after the next look' );
}

done_testing;
