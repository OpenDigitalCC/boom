#!/usr/bin/perl
# After a keep-both merge of debian/changelog, two branches that appended
# bullets to the same entry can leave that entry's trailer in the middle of
# it, followed by the other side's bullets. Drop every trailer that is
# followed (past blank lines) by more bullet text, and say what was dropped.
use strict;
use warnings;

my $f = shift // 'debian/changelog';
open my $in, '<', $f or die "$f: $!";
my @l = <$in>;
close $in;

my @out;
my $dropped = 0;
for my $i ( 0 .. $#l ) {
    if ( $l[$i] =~ /^ -- / ) {
        my $j = $i + 1;
        $j++ while $j <= $#l && $l[$j] =~ /^\s*$/;
        if ( $j <= $#l && $l[$j] =~ /^  (\* |  \S)/ ) {
            $dropped++;
            pop @out while @out && $out[-1] =~ /^\s*$/;
            push @out, "\n" if $j == $i + 1;    # keep one blank line before the next bullet
            next;
        }
    }
    push @out, $l[$i];
}
open my $o, '>', $f or die "$f: $!";
print {$o} @out;
close $o;
print "$f: dropped $dropped trailer(s) inside an entry\n";
