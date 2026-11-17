use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use JSON::PP ();

# The modules an instance has decide what applies (docs/specs/modules-1.md), live, read-only, on any
# disposable Odoo: oomhr18 has no mass_mailing, fleet or product_expiry; 16 and 18 have product_expiry
# and no fleet. The test reads the installed modules itself and expects each answer to follow them:
#   - doctor: product_expiry absent gives an info line for lot.expiration and no fail; present, no such line;
#   - core.read of fleet.vehicle: refused not-applicable naming fleet when it is absent;
#   - mailing.lists: refused not-applicable naming mass_mailing when it is absent, never a series error;
#   - list, describe and matrix with --conf mark the same operations and the HR actions;
#   - core.check pack=hr is a usage error that says OOM has no hr pack.
# Writes nothing. FACT lines are what the run saw. Gated on ODOO_OOM_OPS_CONF.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Registry;

my $cfg = Odoo::Ops::Config->load($conf_path);
my $reg = Odoo::Ops::Registry->new;
my $CTX = Odoo::Ops::Context->new( config => $cfg );
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $CTX, params => \%params )->run }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $odoo = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) )
    : Odoo::Client->new( url => $cfg->get('url'), db => $cfg->get('db'), transport => $CTX->guard->{inner}, retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my %have = map { $_->{name} => 1 } @{ $odoo->model('ir.module.module')->search_read( [ [ 'state', '=', 'installed' ] ], ['name'] ) };
ok( $have{base}, 'the module table is readable and lists base' );
fact( 'modules', join ' ', map { "$_=" . ( $have{$_} ? 'yes' : 'no' ) } qw(mass_mailing fleet product_expiry hr_holidays crm stock sale) );

# ---- doctor -----------------------------------------------------------------------------------------------
{
    my $r = Odoo::Ops::Core::Doctor->examine($conf_path);
    my %c = map { $_->{name} => $_ } @{ $r->{checks} };
    my @expiry_fail = grep { $_->{status} eq 'fail' && $_->{detail} =~ /product_expiry|expiration/ } @{ $r->{checks} };
    is( scalar @expiry_fail, 0, 'doctor: no fail comes from product_expiry' );
    if ( $have{product_expiry} ) {
        ok( !exists $c{'profile.stock.lot.expiration'}, 'doctor: product_expiry installed, no not-applicable line for lot.expiration' );
        is( $c{'module.product_expiry'}{status}, 'ok', 'doctor: module.product_expiry is ok' );
    }
    else {
        is( $c{'profile.stock.lot.expiration'}{status}, 'info', 'doctor: lot.expiration is information' );
        is( $c{'profile.stock.lot.expiration'}{detail}, 'lot.expiration: not applicable here, module product_expiry is not installed', '... in those words' );
        is( $c{'module.product_expiry'}{status}, 'info', 'doctor: module.product_expiry is information' );
    }
    is( $c{'profile.mailing'}{status}, 'info', 'doctor: profile.mailing is information' ) if !$have{mass_mailing};
    like( $c{'profile.mailing'}{detail}, qr/^not applicable here: module mass_mailing is not installed$/, '... naming the module and not the series' ) if !$have{mass_mailing};
    ok( !( grep { $_->{name} =~ /^module\./ && $_->{status} !~ /^(?:ok|info)\z/ } @{ $r->{checks} } ), 'doctor: every module line is ok or info' );
    ok( !exists $c{modules}, 'doctor: no fixed module list line' );
    fact( 'doctor', $r->{summary}{text} );
    fact( 'doctor ' . $_->{name}, $_->{detail} ) for grep { $_->{name} =~ /^(?:profile\.(?:stock|mailing)\S*|module\.(?:mass_mailing|product_expiry|fleet))\z/ } @{ $r->{checks} };
}

# ---- a model of an absent module ---------------------------------------------------------------------------
{
    my $e = caught { run_op( 'core.read', model => 'fleet.vehicle', limit => 1 ) };
    if ( $have{fleet} ) { ok( !$e, 'core.read fleet.vehicle works where fleet is installed' ) }
    else {
        ok( $e && $e->kind eq 'refused' && $e->code eq 'not-applicable', 'core.read fleet.vehicle: refused/not-applicable' ) or diag "$e";
        like( "$e", qr/model fleet\.vehicle is not on this server: module fleet is not installed/, '... naming fleet' );
        fact( 'core.read fleet.vehicle', "$e" );
        for my $op (qw(core.skeleton)) {
            my $x = caught { run_op( $op, model => 'fleet.vehicle' ) };
            ok( $x && $x->code eq 'not-applicable', "$op fleet.vehicle: refused/not-applicable" );
        }
        my $i = caught { run_op( 'core.import', model => 'fleet.vehicle', key => ['name'], records => [ { name => 'mod-1016' } ] ) };
        ok( $i && $i->code eq 'not-applicable', 'core.import fleet.vehicle: refused/not-applicable, nothing planned' );
        my $a = caught { run_op( 'core.action', model => 'fleet.vehicle', record => '1', method => 'action_x' ) };
        ok( $a && $a->code eq 'not-applicable', 'core.action fleet.vehicle: refused/not-applicable' );
    }
    my $u = caught { run_op( 'core.read', model => 'no.such.model.mod1016', limit => 1 ) };
    ok( $u && $u->kind eq 'refused' && $u->code eq 'not-applicable', 'a model nothing provides: refused/not-applicable, not usage' ) or diag "$u";
    like( "$u", qr/no model 'no\.such\.model\.mod1016' on this server/, '... saying no installed module provides it' );
    fact( 'core.read of a model nothing provides', "$u" );
}

# ---- a pack's own module -----------------------------------------------------------------------------------
{
    my $e = caught { run_op('mailing.lists') };
    if ( $have{mass_mailing} ) {
        ok( !$e || $e->code ne 'not-applicable', 'mailing.lists: not refused as not applicable where mass_mailing is installed' ) or diag "$e";
        fact( 'mailing.lists', $e ? "$e" : 'answered' );
    }
    else {
        ok( $e && $e->kind eq 'refused' && $e->code eq 'not-applicable', 'mailing.lists: refused/not-applicable' ) or diag "$e";
        like( "$e", qr/module mass_mailing is not installed/, '... naming mass_mailing' );
        unlike( "$e", qr/series|probed/, '... and not the series' );
        fact( 'mailing.lists', "$e" );
    }
    my $c = run_op( 'core.check', pack => 'crm' );
    ok( $c->{profile} && ( $have{crm} ? $c->{profile}{validation}{ok} : !$c->{profile}{applies} ), 'core.check pack=crm follows the crm module' ) or diag explain $c->{profile};
    my $s = run_op( 'core.check', pack => 'stock' );
    if ( $have{stock} ) {
        ok( $s->{profile}{validation}{ok}, 'core.check pack=stock: validation ok' ) or diag explain $s->{profile}{validation};
        is_deeply( $s->{profile}{validation}{not_applicable}, $have{product_expiry} ? [] : ['lot.expiration: not applicable here, module product_expiry is not installed'], '... not_applicable follows product_expiry' );
        fact( 'core.check pack=stock', join '; ', @{ $s->{profile}{validation}{not_applicable} } );
    }
}

# ---- a pack OOM does not have --------------------------------------------------------------------------------
{
    my $e = caught { run_op( 'core.check', pack => 'hr' ) };
    ok( $e && $e->kind eq 'usage', 'core.check pack=hr: usage, not config' ) or diag "$e";
    like( "$e", qr/^no hr pack: OOM has no profile for hr; core\.read, core\.import and core\.action reach its models\z/, '... saying OOM has no hr pack' );
}

# ---- list, describe, matrix with --conf --------------------------------------------------------------------
{
    my $oom = sub ($args) { my $out = qx($^X bin/oom-ops $args 2>&1); return ( $out, $? >> 8 ) };
    my ( $out, $rc ) = $oom->("list --conf $conf_path");
    is( $rc, 0, 'list --conf runs' ) or diag $out;
    my $want = sub ( $module, $present ) { $present ? qr/applies/ : qr/not applicable here \(module \Q$module\E\)/ };
    like( $out, qr/^mailing\.lists\s+read\s+@{[ $want->( 'mass_mailing', $have{mass_mailing} ) ]}/m, "list --conf: mailing.lists " . ( $have{mass_mailing} ? 'applies' : 'is not applicable here' ) );
    like( $out, qr/^crm\.inspect\s+read\s+@{[ $want->( 'crm', $have{crm} ) ]}/m, 'list --conf: crm.inspect follows crm' );
    like( $out, qr/^core\.read\s+read\s+applies/m, 'list --conf: core.read applies' );
    my @leave = $out =~ /^\s+hr\.leave action_\w+\s+(.*)$/mg;
    if (@leave) {
        is_deeply( [ grep { $_ ne ( $have{hr_holidays} ? 'applies' : 'not applicable here (module hr_holidays)' ) } @leave ], [], 'list --conf: the hr.leave actions follow hr_holidays' );
        fact( 'list --conf hr.leave actions', scalar(@leave) . ' listed, ' . ( $have{hr_holidays} ? 'applies' : 'not applicable here' ) );
    }
    else { fact( 'list --conf', "no hr.leave behaviour file for series $series" ) }
    my ($mail) = $out =~ /^(mailing\.lists\s.*)$/m;
    fact( 'list --conf mailing.lists', ( $mail // '' ) =~ s/\s{2,}/  /gr );

    ( $out, $rc ) = $oom->("describe mailing.lists --conf $conf_path");
    is( $rc, 0, 'describe --conf runs' ) or diag $out;
    is( JSON::PP->new->decode($out)->{here}, $have{mass_mailing} ? 'applies' : 'not applicable here (module mass_mailing)', 'describe --conf marks mailing.lists' );

    ( $out, $rc ) = $oom->("matrix --conf $conf_path --kind operation");
    is( $rc, 0, 'matrix --conf runs' ) or diag $out;
    like( $out, qr/^mailing\.lists\s+\S+\s+operation\s+@{[ $want->( 'mass_mailing', $have{mass_mailing} ) ]}$/m, 'matrix --conf marks mailing.lists' );

    ( $out, $rc ) = $oom->("run core.read --conf $conf_path --set model=fleet.vehicle");
    is( $rc, $have{fleet} ? 0 : 1, 'the CLI exits ' . ( $have{fleet} ? '0' : '1 for a model of an absent module' ) );
}

done_testing;
