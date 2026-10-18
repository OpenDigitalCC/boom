use strict;
use warnings;
use Test::More;
use File::Find ();
use Odoo::JSON ();

use lib 't/lib';

# Every custom change a shipped operation plans declares the (model, method) pairs its apply makes (`calls`), so
# every plan is scope-checked when it is made and none says `scope checked at apply` (docs/OPS.md, "Plans").
#
# Two proofs. The source: each place that plans a custom change names `calls` in the same statement (or, for the
# few that gather the common keys of two changes in a hash, in the file beside it). The suite: Odoo::Ops::Plan notes
# every custom change added without calls, and scripts/run-tests.sh sets OOM_PLAN_OBSERVE for a whole-suite run, which
# this test, sorting after the operations' own tests, reads. Run alone, only the source is checked.

my @dirs = grep { -d } ( 'lib/Odoo/Ops', 'lib/Odoo/Tools', glob('packs/*/lib') );
my @files;
File::Find::find( { wanted => sub { push @files, $File::Find::name if /\.pm\z/ }, no_chdir => 1 }, @dirs );

my ( $sites, @bare ) = (0);
for my $file ( sort @files ) {
    open my $fh, '<', $file or die "$file: $!";
    my $src = do { local $/; <$fh> };
    close $fh;
    $src =~ s/^=\w+.*?^=cut\s*$//msg;    # POD
    $src =~ s/^\s*#.*$//mg;              # whole-line comments
    while ( $src =~ /action\s*=>\s*'custom'/g ) {
        my $at = $-[0];
        # the statement: the text between the brackets that enclose the match
        my ( $depth, $from ) = ( 0, $at );
        while ( $from-- > 0 ) {
            my $ch = substr( $src, $from, 1 );
            if    ( $ch =~ /[)}\]]/ ) { $depth++ }
            elsif ( $ch =~ /[({\[]/ ) { last if $depth == 0; $depth-- }
        }
        ( $depth, my $to ) = ( 0, $at );
        while ( ++$to < length $src ) {
            my $ch = substr( $src, $to, 1 );
            if    ( $ch =~ /[({\[]/ ) { $depth++ }
            elsif ( $ch =~ /[)}\]]/ ) { last if $depth == 0; $depth-- }
        }
        my $stmt = substr( $src, $from, $to - $from );
        $sites++;
        next if $stmt =~ /\bcalls\b/;
        # a hash of the common keys of several changes: the changes that spread it add the calls
        next if substr( $src, 0, $from ) =~ /%\w+\s*=\s*\z/ && $src =~ /\bcalls\s*=>/;
        ( my $line = substr( $src, 0, $at ) ) =~ s/[^\n]//g;
        push @bare, "$file (line " . ( length($line) + 1 ) . ")";
    }
}
cmp_ok( $sites, '>', 40, "the source has $sites places that plan a custom change" );
is_deeply( \@bare, [], 'each of them declares calls' ) or diag join "\n", @bare;

my $file = $ENV{OOM_PLAN_OBSERVE};
SKIP: {
    skip 'run through scripts/run-tests.sh (OOM_PLAN_OBSERVE names the file the other tests write)', 1 if !$file || !-s $file;
    my %none;    # handler => kind => 1
    open my $fh, '<', $file or die "cannot read $file: $!";
    while ( my $line = <$fh> ) {
        my $h = Odoo::JSON->new( utf8 => 0 )->decode($line);
        my $n = $h->{__no_calls} // {};
        for my $op ( keys %$n ) { $none{"$op/$_"} = 1 for keys %{ $n->{$op} } }
    }
    close $fh;
    # a test operation of the suite's own plans custom changes with no calls on purpose (the apply-time check)
    my @shipped = grep { !/\At[.\d]/ && !/\Atest\./ } sort keys %none;
    is_deeply( \@shipped, [], 'no plan the suite made carries a custom change without calls (none says "scope checked at apply")' ) or diag join "\n", @shipped;
}

done_testing;
