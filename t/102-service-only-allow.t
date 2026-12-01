#!/usr/bin/perl
# A person-less (service_only) operation runs only when it is allowed: pay.settle by default,
# any other only when the config's service_only_allow names it (Odoo::Ops::Acting).
use strict;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use Test::More;
use FindBin ();
use lib "$FindBin::Bin/../lib";
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Acting;

sub ctx_with (%c) {
    return Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://unused.example', db => 'x', login => 'svc', %c ), credential => { login => 'svc', api_key => 'k' } );
}
sub refused ($code) {
    my $ok = eval { $code->(); 1 };
    return $ok ? 'allowed' : ( ref $@ && $@->can('code') ? $@->kind . '/' . $@->code : "error: $@" );
}

my $plain = ctx_with();
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $plain, 'pay.settle' ) } ), 'allowed', 'pay.settle is allowed by default' );
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $plain, 'x.unattended' ) } ), 'refused/not-permitted',
    'another service_only operation is refused not-permitted by default' );
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $plain, undef ) } ), 'refused/not-permitted',
    'a run with no operation name is refused' );

my $named = ctx_with( service_only_allow => ' x.unattended , y.other' );
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $named, 'x.unattended' ) } ), 'allowed', 'service_only_allow names it: allowed' );
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $named, 'y.other' ) } ), 'allowed', '... each name in the list' );
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $named, 'pay.settle' ) } ), 'allowed', 'pay.settle stays allowed beside the list' );
is( refused( sub { Odoo::Ops::Acting->service_only_allowed( $named, 'z.not-named' ) } ), 'refused/not-permitted', 'a name not in the list is refused' );

my $err = eval { Odoo::Ops::Acting->service_only_allowed( $plain, 'x.unattended' ); 1 } ? undef : $@;
like( $err->message, qr/x\.unattended runs as the service credential for no person/, 'the refusal names the operation' );
like( $err->fix, qr/service_only_allow/, '... and the config key that allows it' );

done_testing;
