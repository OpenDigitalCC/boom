#!/bin/bash
# Write a CycloneDX 1.6 bill of materials for the release in the changelog and
# print the same as text. Built from the tree and dpkg alone: debian/control
# (the three binary packages, their Depends and Recommends), the installed
# version of each from dpkg-query, perl, and the C libraries the XS modules
# bind (libxml2, libssl3t64, libexpat1 where a dependency names them). No
# network access. release.sh runs it after the build.
# Usage: sbom.sh [output dir]       (default dist/; file sbom-<version>.json)
set -euo pipefail

repo=$(dirname -- "$(readlink -f -- "$0")")/..
cd -- "$repo"

out=${1:-dist}
mkdir -p -- "$out"
V=$(dpkg-parsechangelog -S Version)
stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
uuid=$(cat /proc/sys/kernel/random/uuid)

perl - "$V" "$out/sbom-$V.json" "$stamp" "$uuid" <<'PERL'
use strict;
use warnings;
use JSON::PP ();

my ( $V, $file, $stamp, $uuid ) = @ARGV;

# the licence expression from debian/copyright's "Files: *" stanza, in SPDX names
my %spdx = ( 'Artistic-1.0-Perl' => 'Artistic-1.0-Perl', 'GPL-1+' => 'GPL-1.0-or-later' );
my $lic = 'Artistic-1.0-Perl OR GPL-1.0-or-later';
{
    open my $fh, '<', 'debian/copyright' or die "debian/copyright: $!\n";
    local $/ = "";
    while ( my $para = <$fh> ) {
        next if $para !~ /^Files:\s*\*/m;
        my ($l) = $para =~ /^License:\s*(.+)$/m or last;
        my @n = map { $spdx{$_} // $_ } split /\s+or\s+/, $l;
        $lic = join ' OR ', @n;
        last;
    }
}

# the binary stanzas of debian/control: package => { Depends => [...], Recommends => [...] }
my ( @own, %rel );
{
    open my $fh, '<', 'debian/control' or die "debian/control: $!\n";
    my ( $pkg, $field );
    while ( my $l = <$fh> ) {
        chomp $l;
        if ( $l =~ /^Package:\s*(\S+)/ ) { $pkg = $1; push @own, $pkg; $field = undef; next }
        if ( $l =~ /^Source:/ )          { $pkg = undef; next }
        next if !defined $pkg;
        if    ( $l =~ /^(Depends|Recommends):\s*(.*)/ ) { $field = $1; add( $pkg, $field, $2 ) }
        elsif ( $l =~ /^\s+(\S.*)/ && $field )           { add( $pkg, $field, $1 ) }
        else                                             { $field = undef }
    }
}

sub add {
    my ( $pkg, $field, $text ) = @_;
    for my $alt ( split /,/, $text ) {
        for my $p ( split /\|/, $alt ) {
            $p =~ s/\(.*?\)//g;
            $p =~ s/\s+//g;
            next if $p eq '' || $p =~ /^\$\{/;
            push @{ $rel{$pkg}{$field} }, $p;
        }
    }
}

sub installed {
    my ($p) = @_;
    my $v = qx(dpkg-query -W -f='\${Version}' \Q$p\E 2>/dev/null);
    return $? == 0 && length $v ? $v : undef;
}

sub depends_of {
    my ($p) = @_;
    my $d = qx(dpkg-query -W -f='\${Depends}' \Q$p\E 2>/dev/null);
    return $? == 0 ? map { s/\s*\(.*//r } grep { length } split /\s*,\s*/, $d : ();
}

my %own = map { $_ => 1 } @own;
my ( @rows, %seen );
for my $pkg (@own) {
    for my $field (qw(Depends Recommends)) {
        for my $p ( @{ $rel{$pkg}{$field} // [] } ) {
            next if $own{$p} || $seen{$p}++;
            push @rows, { relation => $field, name => $p };
        }
    }
}
unshift @rows, { relation => 'Runtime', name => 'perl' } if !$seen{perl}++;

# the C libraries the XS modules bind: one level from each dependency, and a second through its Perl packages
my %clib = map { $_ => 1 } qw(libxml2 libssl3t64 libexpat1);
my %c;
for my $r (@rows) {
    for my $d ( depends_of( $r->{name} ) ) {
        $c{$d} //= $r->{name} if $clib{$d};
        next if $d !~ /^lib.*-perl\z/ || $seen{$d};
        for my $d2 ( depends_of($d) ) { $c{$d2} //= $d if $clib{$d2} }
    }
}
push @rows, map { { relation => 'Binds', name => $_, via => $c{$_} } } sort grep { !$seen{$_}++ } keys %c;

my $pj = JSON::PP->new->canonical->pretty;
my @comp;
for my $o (@own) {
    push @comp, {
        'bom-ref' => $o, type => $o eq 'libodoo-oom-perl' ? 'library' : 'application', name => $o, version => $V,
        licenses  => [ { expression => $lic } ], purl => "pkg:generic/opendigital/$o\@$V",
    };
}
my @deps;
my %ok = map { $_->{name} => 1 } @rows;
for my $r (@rows) {
    my $v = installed( $r->{name} );
    $r->{version} = $v // 'not-installed';
    my %comp = ( 'bom-ref' => $r->{name}, type => 'library', name => $r->{name}, version => $r->{version} );
    $comp{purl} = "pkg:deb/debian/$r->{name}\@$v?distro=trixie" if defined $v;
    $comp{properties} = [ { name => 'oom:relation', value => lc $r->{relation} }, ( $r->{via} ? { name => 'oom:bound-by', value => $r->{via} } : () ), ( defined $v ? () : { name => 'oom:installed', value => 'false' } ) ];
    push @comp, \%comp;
}
for my $o (@own) {
    my %refs = map { $_ => 1 } 'perl', @{ $rel{$o}{Depends} // [] }, @{ $rel{$o}{Recommends} // [] };
    push @deps, { ref => $o, dependsOn => [ sort grep { $ok{$_} || $own{$_} } keys %refs ] };
}

my $bom = {
    bomFormat => 'CycloneDX', specVersion => '1.6', serialNumber => "urn:uuid:$uuid", version => 1,
    metadata => {
        timestamp => $stamp,
        tools     => [ { name => 'scripts/sbom.sh', version => $V } ],
        component => {
            type => 'library', name => 'libodoo-oom-perl', version => $V, description => 'introspection-first Odoo object mapper and operations layer for Perl',
            licenses => [ { expression => $lic } ],
        },
    },
    components   => \@comp,
    dependencies => \@deps,
};
open my $out, '>', $file or die "$file: $!\n";
print {$out} $pj->encode($bom);
close $out or die "$file: $!\n";

printf "%-12s %-32s %s\n", 'RELATION', 'PACKAGE', 'VERSION';
printf "%-12s %-32s %s\n", 'Own', $_, $V for @own;
printf "%-12s %-32s %s\n", $_->{relation}, $_->{name}, $_->{version} for @rows;
print "sbom: $file (CycloneDX 1.6, " . scalar(@comp) . " components, licence $lic)\n";
PERL
