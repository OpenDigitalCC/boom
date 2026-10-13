#!/usr/bin/perl
use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';

# A migration middleware in one file: read the legacy customer table,
# map each row to res.partner in Odoo's own field names, judge rows
# that cannot go, and hand the records to core.import. OOM plans the
# difference against the live instance; --apply applies the plan.
#
#   perl migrate.pl --conf site.conf legacy-customers.csv            # plan only
#   perl migrate.pl --conf site.conf --apply legacy-customers.csv    # plan, then apply
#
# The mapping is the part that changes per project; everything from
# the records onward is OOM's.

use Getopt::Long;
use File::Temp qw(tempdir);
use Text::CSV_XS;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Runner;
use Odoo::Ops::Core::Import;

GetOptions( 'conf=s' => \my $conf, 'apply' => \my $apply, 'limit=i' => \my $limit ) or die "bad options\n";
my $file = shift // die "usage: migrate.pl --conf site.conf [--apply] [--limit N] legacy-customers.csv\n";
die "--conf is required\n" if !$conf;

# --- 1. the mapping: legacy shape -> res.partner --------------------------------

# the legacy system's spellings of a country -> ISO code (res.country.code)
my %COUNTRY = (
    'united kingdom' => 'GB', 'uk' => 'GB', 'untied kingdom' => 'GB', 'england' => 'GB',
    'scotland' => 'GB', 'wales' => 'GB', 'northern ireland' => 'GB',
    'france' => 'FR', 'ireland' => 'IE', 'southern ireland' => 'IE', 'netherlands' => 'NL',
    'the netherlands' => 'NL',
);

sub trim ($v) { defined $v ? $v =~ s/^\s+|\s+\z//gr : '' }
sub title_case ($v) { join ' ', map { ucfirst lc } split / /, trim($v) }

sub map_row ($r, $n) {
    my $code  = trim( $r->{CUST_CODE} );
    my $key   = $code ne '' ? "legacy-$code" : "line$n";
    my $email = lc trim( $r->{EMAIL} );
    my %v     = (
        ref        => $code,
        name       => title_case( $r->{INV_NAME} ),
        street     => trim( $r->{ADDR1} ),
        street2    => trim( $r->{ADDR2} ),
        city       => trim( $r->{TOWN} ),
        zip        => uc trim( $r->{POSTCODE} ),
        country_id => $COUNTRY{ lc trim( $r->{COUNTRY} ) },    # resolved by code (lookup)
        phone      => trim( $r->{TEL} ),
        email      => $email,
        vat        => uc( trim( $r->{VAT_NO} ) =~ s/\s+//gr ),
        is_company => 'yes',
        customer_rank => 1,
        category_id   => [ 'Legacy import', ( uc trim( $r->{ACCOUNT_STATUS} ) eq 'ON STOP' ? ('On stop') : () ) ],
        comment    => "Legacy account $code; credit limit " . trim( $r->{CREDIT_LIMIT} ),
    );
    # the judgements a person would make, made once here and carried in the plan
    my $held;
    $held = "rule:email '$email' is not an address" if $email ne '' && $email !~ /^[^@\s]+@[^@\s]+\.[^@\s]+\z/;
    $held = "rule:country '" . trim( $r->{COUNTRY} ) . "' is not in the country table" if !defined $v{country_id} && trim( $r->{COUNTRY} ) ne '';
    return { key => $key, values => \%v, ( $held ? ( held => $held ) : () ) };
}

# --- 2. read the legacy rows --------------------------------------------------------

my $csv = Text::CSV_XS->new( { binary => 1, auto_diag => 1 } );
open my $fh, '<:encoding(UTF-8)', $file or die "cannot read $file: $!\n";
my $head = $csv->getline($fh);
my ( @records, $n );
while ( my $cells = $csv->getline($fh) ) {
    $n++;
    my %r;
    @r{@$head} = @$cells;
    push @records, map_row( \%r, $n );
}
close $fh;
say scalar(@records), " legacy rows read from $file";

# --- 3. OOM plans the difference --------------------------------------------------------

my $cfg = Odoo::Ops::Config->load($conf);
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $plan = Odoo::Ops::Core::Import->new(
    ctx    => $ctx,
    params => {
        model          => 'res.partner',
        key            => ['ref'],
        records        => \@records,
        lookup         => { country_id => 'code' },
        create_missing => ['res.partner.category'],
        on_match       => 'overwrite',    # the legacy ledger is the truth for these fields
        ( defined $limit ? ( limit => $limit ) : () ),
    },
)->run;

my $b = $plan->buckets;
say "plan: ", join( ', ', map { "$_ $b->{$_}" } sort keys %$b );
for my $c ( grep { $_->{action} eq 'hold' } @{ $plan->changes } ) {
    say "  held $c->{key}: $c->{bucket} - $c->{reason}";
}
my $dir = $ctx->run_dir('core.import');
my $path = $plan->save("$dir/plan.json");
say "plan saved: $path";
exit 0 if !$apply;

# --- 4. apply once, read back, journal ---------------------------------------------------

my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
my $r = $result->to_hash;
say "applied: ", join( ', ', map { "$_ $r->{counts}{$_}" } sort keys %{ $r->{counts} } ),
    "; verified $r->{verified}; journal $r->{journal}";
exit( $result->ok ? 0 : 3 );
