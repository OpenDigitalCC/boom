#!/usr/bin/perl
use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use lib 'lib';
use Odoo::JSON;

# docs/specs/perf-51.md (the load of a fresh process): pack discovery is kept in the cache directory, so a process of its own
# for each call parses no pack.yaml. It is used only while the manifests (size, time, content), the running version and
# the model directories the "may not replace core" check reads are as they were.

my $tmp = tempdir( CLEANUP => 1 );
my $packs = "$tmp/packs";
make_path($packs);
system( 'cp', '-a', 'packs/credit', "$packs/credit" ) == 0 or die;
system( 'cp', '-a', 'packs/shop',   "$packs/shop" )   == 0 or die;
my $cache = "$tmp/cache";

sub discover (%o) {
    my $cd = $o{cache} // $cache;
    my $code = q{ use Odoo::Cache; use Odoo::Ops::Pack; use Odoo::JSON;
        my $d = Odoo::Ops::Pack->discover( [ $ARGV[0] ], ( $ARGV[1] ne "-" ? ( cache => Odoo::Cache->new( dir => $ARGV[1] ) ) : () ) );
        print Odoo::JSON->new->canonical->encode( { d => $d, yaml => $INC{"YAML/PP.pm"} ? 1 : 0 } ) };
    my $out = qx{$^X -Ilib -e '$code' $packs @{[ $cd // '-' ]} 2>&1};
    my $r = eval { Odoo::JSON::decode($out) } or die "no answer: $out";
    return $r;
}

my $plain = discover( cache => '-' );
is( $plain->{yaml}, 1, 'without a cache the manifests are parsed (YAML::PP is loaded)' );
is_deeply( [ sort keys %{ $plain->{d}{packs} } ], [ 'credit', 'shop' ], '... and both packs load' );

my $first = discover();
is_deeply( $first->{d}, $plain->{d}, 'the first process with a cache gives the same answer' );
ok( -f "$cache/pack-discover.json", '... and keeps it' );
is( sprintf( '%04o', ( stat "$cache/pack-discover.json" )[2] & 07777 ), '0600', '... mode 0600' );

my $second = discover();
is_deeply( $second->{d}, $plain->{d}, 'the second process gets the same answer, cell for cell' );
is( $second->{yaml}, 0, '... without parsing a pack.yaml' );

# a manifest changed, with the same size and time: the content digest sees it
{
    my $f = "$packs/credit/pack.yaml";
    my @st = stat $f;
    open my $fh, '<', $f or die; local $/; my $t = <$fh>; close $fh;
    ( my $u = $t ) =~ s/^(summary:\s*)(.)/$1 . ( $2 eq 'X' ? 'Y' : 'X' )/me or die "no summary";
    is( length $u, length $t, 'the edit keeps the size' );
    open $fh, '>', $f or die; print {$fh} $u; close $fh;
    utime $st[8], $st[9], $f;
    my $r = discover();
    is( $r->{yaml}, 1, 'a manifest changed is parsed again' );
    isnt( $r->{d}{packs}{credit}{summary}, $plain->{d}{packs}{credit}{summary}, '... and the new summary is seen' );
}

# a pack that now holds a model core has: refused as without the cache (the directory names are part of what it was kept for)
{
    discover();    # kept again
    my ($core_model) = grep { -d "behaviours/$_" } qw(res.partner crm.lead sale.order);
    $core_model //= ( sort grep { !/^\./ && -d "behaviours/$_" } do { opendir my $dh, 'behaviours' or die; readdir $dh } )[0];
    make_path("$packs/credit/behaviours/$core_model");
    my $r = discover();
    is( $r->{yaml}, 1, 'a model directory added to a pack makes the discovery run again' );
    ok( ( grep { $_->{name} eq 'credit' && $_->{reason} =~ /core lists \Q$core_model\E/ } @{ $r->{d}{refused} } ), '... and the pack is refused, as without a cache' );
    ok( !$r->{d}{packs}{credit}, '... and does not load' );
    my $again = discover();
    is_deeply( $again->{d}, $r->{d}, 'a refusal is kept the same way' );
    is( $again->{yaml}, 0, '... and costs no parse' );
}

# a pack removed from the directory
{
    system( 'rm', '-rf', "$packs/shop" );
    my $r = discover();
    ok( !$r->{d}{packs}{shop}, 'a pack removed from the directory is no longer answered' );
}

done_testing;
