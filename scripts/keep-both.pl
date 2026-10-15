#!/usr/bin/perl
# Resolve append-only merge conflicts by keeping both sides (ours, then theirs).
use strict;
use warnings;
for my $f (@ARGV) {
    open my $in, '<', $f or die "$f: $!";
    my @out;
    my ( $side, @ours, @theirs ) = ('');
    while ( my $l = <$in> ) {
        if    ( $l =~ /^<{7} / ) { $side = 'ours'; @ours = (); @theirs = (); next }
        elsif ( $l =~ /^={7}$/ && $side eq 'ours' ) { $side = 'theirs'; next }
        elsif ( $l =~ /^>{7} / && $side eq 'theirs' ) { push @out, @ours, @theirs; $side = ''; next }
        if    ( $side eq 'ours' )   { push @ours,   $l }
        elsif ( $side eq 'theirs' ) { push @theirs, $l }
        else                        { push @out,    $l }
    }
    close $in;
    die "$f: unterminated conflict\n" if $side;
    open my $o, '>', $f or die $!;
    print {$o} @out;
    close $o;
    print "$f: resolved\n";
}
