use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Spec;
use JSON::PP ();

# primitives-8 item 1, live: doctor run as a user with the mass-mailing group and nothing else prints no
# warning but tls.chain (the module probes, modules and write.base_url are information carrying Odoo's
# refusal text), and exits 0 or, for a real warning such as tls.chain, 1. The user is made under
# this test's own stamp with t/lib/Odoo/Test/MailOperator.pm, its config copy sits beside the ops config under a
# name of its own, and both are removed at the end. Gated like t/85: an ops config with allow_writes = 1 and
# ODOO_OOM_LIVE_MAILING=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live doctor test' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use lib 't/lib';
use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Core::Doctor;
use Odoo::Test::MailOperator;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
plan skip_all => 'config has no runs_dir' if !$cfg->get('runs_dir');

my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => "no mass_mailing group on this instance (series $series)"
    if !@{ $odoo->model('ir.model.data')->search( [ [ 'module', '=', 'mass_mailing' ], [ 'name', '=', 'group_mass_mailing_user' ] ] ) };

my $stamp = 'p8d' . substr( time, -7 );
my $conf  = File::Spec->catfile( ( File::Spec->splitpath($conf_path) )[1] || '.', "ops-p8-doctor$series.conf" );
my $op    = Odoo::Test::MailOperator->make( cfg => $cfg, odoo => $odoo, stamp => $stamp, conf => $conf );

my $groups = $op->groups;
ok( ( grep { $_ eq 'mass_mailing.group_mass_mailing_user' } @$groups ), 'the operator holds the mass-mailing group' );
is_deeply( [ grep { /^base\.group_system\z/ } @$groups ], [], 'and is not an administrator' );

my $r      = Odoo::Ops::Core::Doctor->examine( $op->conf );
my %chk    = map { $_->{name} => $_ } @{ $r->{checks} };
my @warn   = sort grep { $chk{$_}{status} eq 'warn' } keys %chk;
my @fail   = grep { $chk{$_}{status} eq 'fail' } keys %chk;
diag "doctor as the operator, series $series: " . $r->{summary}{text} . ', exit ' . $r->{summary}{exit};
diag explain [ map { "$_=$chk{$_}{status}" } grep { $chk{$_}{status} ne 'ok' } sort keys %chk ];

is_deeply( \@fail, [], 'no check fails' );
# a pack whose profile file is a lower series' (the stock profile on 18 falls back to 17) warns for every user: it is a fact
# about the profiles and not about this user's rights
my @fallback = grep { $chk{$_}{detail} =~ /no \S+ profile for series \d+; using \d+/ } @warn;
diag "profile fallbacks, the same for any user: @fallback" if @fallback;
is_deeply( [ grep { my $n = $_; $n ne 'tls.chain' && !grep { $_ eq $n } @fallback } @warn ], [], 'no warning but tls.chain (and a profile standing in for a lower series)' );
for my $n ( grep { /^probe\.module:/ } sort keys %chk ) {
    is( $chk{$n}{status}, 'info', "$n is information" );
}
for my $n (qw(modules write.base_url)) {
    is( $chk{$n}{status}, 'info', "$n is information for a user who may not read it" );
    like( $chk{$n}{detail}, qr/not readable by this user: .*You are not allowed to access.*Administration\/Settings/, '... carrying the text Odoo gave: the model and the groups it lists' );
}
for my $n ( grep { /^probe\.rights:/ } sort keys %chk ) {
    like( $chk{$n}{status}, qr/^(?:ok|info)\z/, "$n is ok or information" );
    like( $chk{$n}{detail}, qr/You are not allowed to access/, '... with the text Odoo gave' ) if $chk{$n}{status} eq 'info';
}
is( scalar( grep { /^probe\.rights:/ } keys %chk ), 4, 'one probe.rights line for each of the four models' );
cmp_ok( $r->{summary}{exit}, '<=', 1, 'exit 0, or 1 for a real warning only' );
is( $r->{summary}{exit}, ( scalar( grep { $_ eq 'tls.chain' } @warn ) || @fallback ) ? 1 : 0, 'and 1 only if tls.chain or a profile fallback warns' );

my $note = $op->remove;
diag $note if $note;
ok( !@{ $odoo->model('res.users')->search( [ [ 'login', '=', $op->login ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ] ) }, 'the operator is removed' );
ok( !-e $conf, 'and its config copy' );

done_testing;
