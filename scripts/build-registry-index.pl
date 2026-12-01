#!/usr/bin/perl
# Writes an operation index, so a process loads only the operation it runs.
#
#   build-registry-index.pl
#       lib/Odoo/Ops/registry-index.json: operation name -> module for each shipped namespace. Run by debian/rules at
#       build; run it by hand after adding an operation module.
#
#   build-registry-index.pl --namespace My::Packs --lib /path/to/lib [--lib /another/lib]
#       <lib>/My/Packs/registry-index.json for an extra namespace (a program's odoo_packs), written beside the modules it
#       names. The registry reads it before it scans, and uses it only while the module names, sizes and times of the
#       namespace are what they were here, so ship the file with the modules (cp -p, rsync -t, a package) and run this
#       again after any change to them. Every --lib directory is searched for the namespace, as @INC is at run time.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long qw(GetOptions);
use JSON::PP ();
use Odoo::Ops::Registry;

my ( $namespace, @lib );
GetOptions( 'namespace=s' => \$namespace, 'lib=s' => \@lib ) or die "usage: $0 [--namespace NS --lib DIR ...]\n";
die "--namespace and --lib go together\n" if defined $namespace != !!@lib;

my $json = JSON::PP->new->utf8->canonical->pretty;
if ( defined $namespace ) {
    die "the namespace is a Perl package name such as My::Packs\n" if $namespace !~ /\A\w+(?:::\w+)*\z/;
    for my $d (@lib) { die "no such directory: $d\n" if !-d $d }
    unshift @INC, @lib;
    # the index is what the modules answer once loaded, so every one is compiled here
    my $ops = Odoo::Ops::Registry->scan_namespace( $namespace, compile => 1 );
    my $sig = Odoo::Ops::Registry->_signature($namespace);
    my ($dir) = grep { -d File::Spec->catdir( $_, split /::/, $namespace ) } @lib
        or die "no directory for $namespace under: @lib\n";
    my $out = Odoo::Ops::Registry->program_index_path( $namespace, $dir );
    open my $fh, '>:raw', $out or die "cannot write $out: $!\n";
    print {$fh} $json->encode( { namespaces => { $namespace => { signature => $sig, ops => $ops } } } );
    close $fh or die "cannot write $out: $!\n";
    printf "wrote %s (%d operations)\n", $out, scalar keys %$ops;
    exit 0;
}

my %ns;
for my $ns ( Odoo::Ops::Registry->default_namespaces ) {
    my $ops = Odoo::Ops::Registry->scan_namespace( $ns, compile => 1 );
    $ns{$ns} = { files => Odoo::Ops::Registry->_names_of($ns), ops => $ops };
}
my $out = "$FindBin::Bin/../lib/Odoo/Ops/registry-index.json";
open my $fh, '>:raw', $out or die "cannot write $out: $!\n";
print {$fh} $json->encode( { namespaces => \%ns } );
close $fh or die "cannot write $out: $!\n";
print "wrote $out\n";
