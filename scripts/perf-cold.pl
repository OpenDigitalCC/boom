#!/usr/bin/perl
# What a cold OOM process pays, step by step, and what a warm one pays: the
# registry, the context, then the operation (its version probe, sign-in and
# fields_get happen inside it). Reads from the test instance the config names;
# no other network.
#
#   perf-cold.pl CONF OP [k=v ...]          one cold run, then 5 warm runs in the same process
#   perl -I<other lib> scripts/perf-cold.pl ...   the same against another copy of lib/ (the before)
#
# Run it in a fresh process each time to see a cold start; the cache directory
# ($XDG_CACHE_HOME/oom) decides whether the process starts with a remembered uid,
# version and fields (empty: a cold key; filled by an earlier run: a warm cache).
use strict;
use warnings;
use Time::HiRes qw(time);

my $t = time;
require Odoo::Ops;
require Odoo::Ops::Registry;
require Odoo::Ops::Context;
require Odoo::Ops::Config;
my $load = time - $t;

my ( $conf, $op_name, @kv ) = @ARGV;
die "usage: perf-cold.pl CONF OP [k=v ...]\n" if !defined $op_name;
my %params = map { split /=/, $_, 2 } @kv;

sub one {
    my (%keep) = @_;
    my %ms;
    my $t0  = time;
    my $reg = $keep{reg} // Odoo::Ops::Registry->new;
    $ms{registry} = time - $t0; $t0 = time;
    my $ctx = $keep{ctx} // Odoo::Ops::Context->new( config => Odoo::Ops::Config->load($conf) );
    $ms{context} = time - $t0; $t0 = time;
    my $class = $reg->class_for($op_name);
    my $r = $class->new( ctx => $ctx, params => {%params} )->run;
    $ms{run} = time - $t0;
    return ( \%ms, $reg, $ctx, scalar @{ $r->{rows} // [] } );
}

printf "load Odoo::Ops modules: %4.0f ms\n", $load * 1000;
my ( $ms, $reg, $ctx, $n ) = one();
printf "COLD  registry %4.0f  context %4.0f  run %4.0f  = %4.0f ms  (%d rows)\n",
    ( map { $ms->{$_} * 1000 } qw(registry context run) ), ( $ms->{registry} + $ms->{context} + $ms->{run} ) * 1000, $n;
printf "COLD  in all, with loading: %4.0f ms\n", ( $load + $ms->{registry} + $ms->{context} + $ms->{run} ) * 1000;
for my $i ( 1 .. 5 ) {
    ( $ms, undef, undef, $n ) = one( reg => $reg, ctx => $ctx );
    printf "WARM%d registry %4.0f  context %4.0f  run %4.0f  = %4.0f ms\n", $i,
        ( map { $ms->{$_} * 1000 } qw(registry context run) ), ( $ms->{registry} + $ms->{context} + $ms->{run} ) * 1000;
}
