#!/usr/bin/perl
# Writes lib/Odoo/Ops/registry-index.json: operation name -> module for each
# shipped namespace, so a process loads only the operation it runs. Run by
# debian/rules at build; run it by hand after adding an operation module.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP ();
use Odoo::Ops::Registry;

my %ns;
for my $ns ( Odoo::Ops::Registry->default_namespaces ) {
    my $ops = Odoo::Ops::Registry->scan_namespace($ns);
    $ns{$ns} = { files => Odoo::Ops::Registry->_names_of($ns), ops => $ops };
}
my $out = "$FindBin::Bin/../lib/Odoo/Ops/registry-index.json";
open my $fh, '>:raw', $out or die "cannot write $out: $!\n";
print {$fh} JSON::PP->new->utf8->canonical->pretty->encode( { namespaces => \%ns } );
close $fh or die "cannot write $out: $!\n";
print "wrote $out\n";
