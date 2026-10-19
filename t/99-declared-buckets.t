use strict;
use warnings;
use Test::More;
use JSON::PP ();

use lib 't/lib';
use Odoo::Ops::Registry;

# Every bucket the offline suite saw an operation plan must be declared by that
# operation, as a bucket or (for a hold) a hold (docs/specs/cli-ergonomics.md,
# "describe"). Odoo::Ops::Plan notes what each process plans; scripts/run-tests.sh
# sets OOM_PLAN_OBSERVE to a file for the whole suite, and this test, which sorts
# last among the offline tests, reads what they wrote. Run alone, it has nothing
# to check and says so.

my $file = $ENV{OOM_PLAN_OBSERVE};
plan skip_all => 'run through scripts/run-tests.sh (OOM_PLAN_OBSERVE names the file the other tests write)'
    if !$file || !-s $file;

my $reg = Odoo::Ops::Registry->new( namespaces => [qw(Odoo::Ops::Core Odoo::Ops::CRM Odoo::Ops::Comms Odoo::Ops::Stock Odoo::Ops::Mailing Odoo::Ops::Documents Odoo::Ops::Discuss Odoo::Ops::Helpdesk)] );
my %seen;    # op => bucket => { action => 1 }
my %reason;   # op => hold bucket => the reason of one such hold
open my $fh, '<', $file or die "cannot read $file: $!";
while ( my $line = <$fh> ) {
    my $h = JSON::PP->new->decode($line);
    delete $h->{__no_calls};    # read by t/99-undeclared-calls.t
    my $r = delete $h->{__hold_reasons} // {};
    for my $op ( keys %$r ) { $reason{$op}{$_} //= $r->{$op}{$_} for keys %{ $r->{$op} } }
    for my $op ( keys %$h ) {
        for my $b ( keys %{ $h->{$op} } ) { $seen{$op}{$b}{$_} = 1 for keys %{ $h->{$op}{$b} } }
    }
}
close $fh;

# a declared name may carry a <placeholder> for the part the code fills in (held-<kind>)
sub matcher { my ($name) = @_; my $re = join '.+', map { quotemeta } split /<[^>]+>/, $name, -1; return qr/\A$re\z/ }

my %known = map { $_ => 1 } $reg->names;
my $checked = 0;
for my $op ( sort keys %seen ) {
    next if !$known{$op};    # a fake operation of some other test
    my $class = $reg->class_for($op);
    next if ( $class->buckets_from // '' ) eq 'dynamic';
    my @bucket = map { matcher( $_->{name} ) } @{ $class->buckets };
    my @hold   = map { matcher( $_->{name} ) } @{ $class->holds };
    for my $b ( sort keys %{ $seen{$op} } ) {
        my $is_hold = $seen{$op}{$b}{hold};
        my $other   = grep { $_ ne 'hold' } keys %{ $seen{$op}{$b} };
        $checked++;
        ok( ( $is_hold ? scalar grep( { $b =~ $_ } @hold ) : scalar grep( { $b =~ $_ } @bucket ) ),
            "$op declares " . ( $is_hold ? 'hold' : 'bucket' ) . " '$b'" );
        ok( !$other, "$op: '$b' is a hold in one plan and not in another" ) if $is_hold && $other;
    }
}
# The screens print a held change as "<bucket>: <reason>" (oom-ops run, show, resume, revert), so a reason that
# opens with its own bucket and a colon reads twice ("referenced: referenced: 3 stock.move row(s) ..."). Every
# hold the suite planned prints its line here; the reason carries what the bucket name does not say.
my $lines = 0;
for my $op ( sort keys %reason ) {
    for my $b ( sort keys %{ $reason{$op} } ) {
        my $line = "$b: $reason{$op}{$b}";
        $lines++;
        unlike( $line, qr/\A\Q$b\E:\s+\Q$b\E:/, "$op hold '$b' is not doubled in its printed line" );
    }
}
cmp_ok( $lines, '>', 20, "$lines hold lines printed" );
cmp_ok( $checked, '>', 100, "$checked planned buckets checked against their declarations" );

done_testing;
