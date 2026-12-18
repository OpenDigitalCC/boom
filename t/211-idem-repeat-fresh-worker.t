#!/usr/bin/perl
# core-69: a keyed repeat answered by a daemon worker that never ran an apply. Service's _idem_answer returns the stored
# result blessed as Odoo::Ops::Result, and handle() calls ->ok on it; only Odoo::Ops::Runner used to load that module, so
# in a fresh worker the repeat died ("Can't locate object method ok") and the daemon answered "the worker could not answer".
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Spec;

my $lib = File::Spec->catdir( $FindBin::Bin, '..', 'lib' );

# a fresh perl, as a fresh oomd worker is: only Service loaded, never Runner
my $code = q{use Odoo::Ops::Service; print( (Odoo::Ops::Result->can('ok') ? 'can' : 'cannot'), ' ', ($INC{'Odoo/Ops/Runner.pm'} ? 'runner' : 'no-runner') )};
open( my $fh, '-|', $^X, '-I', $lib, '-e', $code ) or die "cannot run $^X: $!";
my $out = do { local $/; <$fh> } // '';
close $fh;
like( $out, qr/no-runner/, 'the fresh process has not loaded Runner (the case of a new worker)' );
like( $out, qr/^can /, 'Service alone makes Odoo::Ops::Result usable, so a stored result answers ->ok' );

done_testing();
