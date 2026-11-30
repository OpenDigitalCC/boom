#!/usr/bin/perl
# The seed of shop16, kept as the name callers know: scripts/shop-seed.pl seeds either instance (--name shop16|shop18).
use strict;
use warnings;
use FindBin ();
exec 'perl', "$FindBin::RealBin/shop-seed.pl", '--name', 'shop16', @ARGV or die "cannot run shop-seed.pl: $!";
