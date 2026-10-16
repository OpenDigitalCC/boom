#!/usr/bin/perl
# Every read the operations make names its fields (docs/specs/mailing-4.md).
# A search_read or read that lets Odoo choose the field list asks for every
# stored and computed field of the model, so a module installed beside the
# one the profile maps (mass_mailing_sale adds a compute over account.move)
# can make a read fault for a user who may not run that compute. This test
# reads the source of the operation layer and the tools and fails for any
# model call (search_read, read, read_one, all) with no field list. Its runtime
# twin is the fake of t/lib/Odoo/Test/MailingFixture.pm, which refuses a field-less
# read (require_fields) while t/42 and t/46 run every mailing operation.
use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Find;

# a call that really asks for everything says so here, with the reason
my %ALLOWED = (
);

my @files;
find( { no_chdir => 1, wanted => sub { push @files, $_ if /\.pm\z/ } }, 'lib/Odoo/Ops', 'lib/Odoo/Tools' );
push @files, 'lib/Odoo/Accounts.pm', 'lib/Odoo/Client.pm', 'bin/oom-ops';
@files = sort grep { -f } @files;

sub strip ($src) {
    $src =~ s/^=\w+.*?^=cut\s*$//msg;      # POD
    $src =~ s/^\s*#.*$//mg;               # whole-line comments
    return $src;
}

# the top-level arguments of the call whose '(' is at $pos, and the offset past its ')'
sub args_at ($src, $pos) {
    my ( $depth, @args, $cur ) = (0);
    $cur = '';
    my $i = $pos;
    while ( $i < length $src ) {
        my $c = substr( $src, $i, 1 );
        if ( $c eq q(') || $c eq q(") ) {
            my $j = $i + 1;
            while ( $j < length $src && substr( $src, $j, 1 ) ne $c ) { $j += substr( $src, $j, 1 ) eq '\\' ? 2 : 1 }
            $cur .= substr( $src, $i, $j - $i + 1 );
            $i = $j + 1;
            next;
        }
        if ( $c =~ /[(\[{]/ ) { $depth++; $cur .= $c if $depth > 1 }
        elsif ( $c =~ /[)\]}]/ ) {
            $depth--;
            if ( $depth == 0 ) { push @args, $cur if $cur =~ /\S/; return ( \@args, $i ) }
            $cur .= $c;
        }
        elsif ( $c eq ',' && $depth == 1 ) { push @args, $cur; $cur = '' }
        else { $cur .= $c }
        $i++;
    }
    return ( \@args, $i );
}

my ( @bare, $sites );
for my $f (@files) {
    open my $fh, '<', $f or die "$f: $!";
    my $src = strip( do { local $/; <$fh> } );
    while ( $src =~ /((?:\w+)?)\s*->\s*(search_read|read|read_one|all)\s*\(/g ) {
        my ( $inv, $meth, $open ) = ( $1, $2, $+[0] - 1 );
        # classes with a read of their own (the journal file, a Config), not a model
        next if $inv =~ /^(?:Journal|Config|Credential|Runs)\z/;
        my ($args) = args_at( $src, $open );
        # a method with no list of arguments is not a model call (an accessor such as ->all)
        next if $meth eq 'all' && !@$args;
        $sites++;
        my $line = 1 + ( () = substr( $src, 0, $open ) =~ /\n/g );
        my $second = $args->[1];
        my $bare = !defined $second || $second =~ /^\s*(?:undef|\[\s*\])\s*\z/ || $second =~ /^\s*(?:order|limit|offset|page_size|context)\s*=>/;
        push @bare, "$f:$meth (about line $line)" if $bare && !$ALLOWED{"$f:$meth:$line"};
    }
    # raw execute_kw calls of search_read/read
    while ( $src =~ /execute_kw\s*\(/g ) {
        my ($args) = args_at( $src, $+[0] - 1 );
        next if !@$args || $args->[1] !~ /^\s*['"](?:search_read|read)['"]\s*\z/ && ( $args->[0] // '' ) !~ /['"](?:search_read|read)['"]/;
        my $joined = join ',', @$args;
        my $line = 1 + ( () = substr( $src, 0, $+[0] ) =~ /\n/g );
        $sites++;
        push @bare, "$f:execute_kw (about line $line)" if $joined !~ /\bfields\b/;
    }
}

cmp_ok( $sites, '>', 100, 'the scan found the read calls of the operation layer' );
is_deeply( \@bare, [], 'every read in the operation layer and the tools names its fields' )
    or diag join "\n", @bare;

done_testing;
