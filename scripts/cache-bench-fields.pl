#!/usr/bin/perl
# One-off for the caching options paper: what a fresh process pays for fields_get, the call every
# new Odoo::Model handle makes once (docs/specs/caching-1.md, "what already exists"). Not shipped.
use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/../lib";
use Time::HiRes ();
no warnings "once";
require "$FindBin::Bin/cache-bench.pl";

CacheBench::install_counters();
my $ctx = CacheBench::Run::open_ctx( $ARGV[0] // die "usage: cache-bench-fields.pl <ops conf>\n" );
my $c   = $ctx->client;
for my $model (qw(product.template product.product stock.quant sale.order res.partner stock.picking)) {
    my @ms;
    my $bytes;
    for ( 1 .. 5 ) {
        ( $CacheBench::RPC, $CacheBench::BYTES ) = ( 0, 0 );
        my $t = Time::HiRes::time();
        $c->execute_kw( $model, 'fields_get', [], {} );
        push @ms, ( Time::HiRes::time() - $t ) * 1000;
        $bytes = $CacheBench::BYTES;
    }
    printf "%-16s median %5.0f ms  bytes %7d\n", $model, CacheBench::Stats::median(@ms), $bytes;
}
