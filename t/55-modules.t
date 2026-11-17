use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Modules;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;

# OOM is the shape of the installed modules (docs/specs/modules-1.md): an operation, a model, a method or a
# profile field whose module is not installed is "not applicable here" (refused/not-applicable), never a
# failure, and what the server has still works. The six items of the specification, then the end of the
# "0 means empty" guards.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $char = sub { { type => 'char', store => 1 } };
my %base = (
    'ir.module.module' => { name => $char->(), state => $char->() },
    'res.partner'      => { name => $char->() },
);

sub stock_fields ( %o ) {
    my %f;
    my $p = Odoo::Ops::Profile->load( pack => 'stock', series => 17 );
    for my $lm ( $p->models ) {
        my $pm = $p->model_name($lm);
        $f{$pm} = { %{ $f{$pm} // {} }, map { $_ => $char->() } @{ $p->physical_fields($lm) } };
    }
    delete $f{'stock.lot'}{expiration_date} if $o{no_expiry};
    delete $f{'stock.lot'}{name}            if $o{no_lot_name};
    return %f;
}

sub fake ( $modules, %o ) {
    return Odoo::Test::FakeOdoo->new(
        series  => $o{series} // 18,
        fields  => { %base, %{ $o{fields} // {} } },
        records => { 'ir.module.module' => [ map { { name => $_, state => 'installed' } } @$modules ] },
    );
}

sub ctx_for ( $fake ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }

sub not_applicable ( $e, $re, $what ) {
    ok( ref $e && $e->isa('Odoo::Error') && $e->kind eq 'refused' && ( $e->code // '' ) eq 'not-applicable', "$what: refused/not-applicable" ) or diag "$e";
    like( "$e", $re, "$what: says why" );
    ok( length( $e->fix // '' ), "$what: carries a fix" );
}

# ---- 1. a model from an absent module ----------------------------------------------------------------------------
{
    my $f = fake( [qw(base hr_holidays)] );
    $f->no_such_model( 'fleet.vehicle', 'x.thing' );
    my $module_re = qr/model fleet\.vehicle is not on this server: module fleet is not installed/;
    not_applicable( caught { run_op( $f, 'core.read', model => 'fleet.vehicle' ) }, $module_re, 'core.read' );
    not_applicable( caught { run_op( $f, 'core.import', model => 'fleet.vehicle', key => ['name'], records => [ { name => 'a' } ] ) }, $module_re, 'core.import' );
    not_applicable( caught { run_op( $f, 'core.skeleton', model => 'fleet.vehicle' ) }, $module_re, 'core.skeleton' );
    not_applicable( caught { run_op( $f, 'core.action', model => 'fleet.vehicle', record => '1', method => 'action_x' ) }, $module_re, 'core.action' );
    not_applicable( caught { run_op( $f, 'core.archive', model => 'fleet.vehicle', ids => '1' ) }, $module_re, 'core.archive' );
    not_applicable( caught { $reg->class_for('core.action')->describe_model( ctx_for($f), 'fleet.vehicle' ) }, $module_re, 'describe core.action' );

    # a model OOM does not know the module of: still not applicable, and says what it does not know
    my $e = caught { run_op( $f, 'core.read', model => 'x.thing' ) };
    not_applicable( $e, qr/no model 'x\.thing' on this server \(no installed module provides it, or this user may not read it\)/, 'an unknown model' );
    isnt( $e->kind, 'usage', 'it is not a usage error' );

    # a model that exists and may not be described keeps Odoo's access text
    $f->{fail}{'secret.thing.fields_get'} = Odoo::Error->new( kind => 'fault', message => "You are not allowed to access 'Secret' (secret.thing) records.", fault_class => 'odoo.exceptions.AccessError' );
    my $a = caught { run_op( $f, 'core.read', model => 'secret.thing' ) };
    ok( $a && $a->kind eq 'fault' && $a->is_access_denied, 'a model this user may not describe is Odoo\'s access fault' );
    like( "$a", qr/not allowed to access 'Secret'/, '... in Odoo\'s words' );

    # a user who may not read the module table gets no claim: the model's own lookup decides
    my $g = fake( [qw(base)] );
    $g->no_such_model('fleet.vehicle');
    $g->refuse_model( 'ir.module.module', 'Module', 'Administration/Settings' );
    my $u = caught { run_op( $g, 'core.read', model => 'fleet.vehicle' ) };
    ok( $u && ( $u->code // '' ) eq 'not-applicable' && "$u" !~ /module fleet is not installed/, 'an unreadable module table: no module is named as missing' );
    like( "$u", qr/module fleet is installed, or this user may not read it/, '... and the refusal says it cannot tell' );
}

# ---- 2. a profile field of an optional module ---------------------------------------------------------------------
{
    my $modules = [qw(base stock sale sale_stock)];
    my $f = fake( $modules, fields => { stock_fields( no_expiry => 1 ) } );
    my $r = run_op( $f, 'core.check', pack => 'stock' );
    my $v = $r->{profile}{validation};
    ok( $v->{ok}, 'core.check: a field of an absent module is no mismatch' ) or diag explain $v;
    is_deeply( $v->{not_applicable}, ['lot.expiration: not applicable here, module product_expiry is not installed'], '... it is listed as not applicable here' );
    is_deeply( $v->{missing}, [], '... and not as missing' );

    my $ctx = ctx_for($f);
    my $op  = Odoo::Ops::Core::Doctor->new( ctx => $ctx, params => {} );
    my %c   = map { $_->{name} => $_ } $ctx->guard->with_scope( $op->scope_for('read'), 'core.doctor', sub { $op->_pack_checks( $ctx->config ) } );
    is( $c{'profile.stock.lot.expiration'}{status}, 'info', 'doctor: the field is an info line' );
    is( $c{'profile.stock.lot.expiration'}{detail}, 'lot.expiration: not applicable here, module product_expiry is not installed', '... in those words' );
    isnt( $c{'profile.stock'}{status}, 'fail', 'doctor: the pack does not fail' );
    like( $c{'profile.stock'}{detail}, qr/1 not applicable here/, '... and counts it' );
    ok( !defined $ctx->profile('stock')->field( lot => 'expiration' ), 'the field reads as known-absent from then on' );
    ok( !$ctx->profile('stock')->has_field( lot => 'expiration' ), '... has_field says so' );
    is( $ctx->profile('stock')->absent_here( lot => 'expiration' ), 'product_expiry', '... and names the module' );

    # the module is installed and the field is not there: that is a mismatch
    my $h = fake( [ @$modules, 'product_expiry' ], fields => { stock_fields( no_expiry => 1 ) } );
    my $v2 = run_op( $h, 'core.check', pack => 'stock' )->{profile}{validation};
    ok( !$v2->{ok}, 'the module installed and the field missing: a mismatch' );
    like( $v2->{missing}[0], qr/^lot\.expiration -> stock\.lot\.expiration_date/, '... naming the field' );
    my %c2 = map { $_->{name} => $_ } do {
        my $c2 = ctx_for($h);
        my $o2 = Odoo::Ops::Core::Doctor->new( ctx => $c2, params => {} );
        $c2->guard->with_scope( $o2->scope_for('read'), 'core.doctor', sub { $o2->_pack_checks( $c2->config ) } );
    };
    is( $c2{'profile.stock'}{status}, 'fail', 'doctor: a mismatch is a fail' );

    # a field that names no module is a mismatch whatever is installed
    my $n = fake( $modules, fields => { stock_fields( no_expiry => 1, no_lot_name => 1 ) } );
    my $v3 = run_op( $n, 'core.check', pack => 'stock' )->{profile}{validation};
    ok( !$v3->{ok} && ( grep { /^lot\.name / } @{ $v3->{missing} } ), 'a field with no module stays a mismatch' );

    # an unreadable module table: nothing is claimed, the field stays a mismatch
    my $d = fake( $modules, fields => { stock_fields( no_expiry => 1 ) } );
    $d->refuse_model( 'ir.module.module', 'Module', 'Administration/Settings' );
    my $v4 = run_op( $d, 'core.check', pack => 'stock' )->{profile}{validation};
    ok( !$v4->{ok} && !@{ $v4->{not_applicable} }, 'an unreadable module table: no field is called not applicable' );
}

# ---- 3. a pack's own module ---------------------------------------------------------------------------------------
{
    my $f = fake( [qw(base crm)], series => 18 );
    my $e = caught { run_op( $f, 'mailing.lists' ) };
    not_applicable( $e, qr/mailing\.lists: the mailing pack is not applicable here: module mass_mailing is not installed/, 'mailing.lists on a server without mass_mailing' );
    unlike( "$e", qr/series|probed/, '... and does not blame the series' );

    my $m = fake( [qw(base mass_mailing)], series => 19, fields => { 'mailing.list' => { name => $char->() } } );
    my $s = caught { run_op( $m, 'mailing.lists' ) };
    ok( $s && ( $s->code // '' ) eq 'series', 'with mass_mailing installed the series check still speaks' );

    for my $pair ( [ 'sale.confirm', 'sale', 'sale' ], [ 'purchase.confirm', 'purchase', 'purchase' ], [ 'account.post', 'account', 'account' ], [ 'stock.inspect', 'stock', 'stock' ], [ 'crm.inspect', 'crm', 'crm' ] ) {
        my ( $op, $pack, $mod ) = @$pair;
        my %need = ( 'sale.confirm' => 'order', 'purchase.confirm' => 'order', 'account.post' => 'move' );
        my $x = fake( [qw(base)] );
        my $err = caught { run_op( $x, $op, ( $need{$op} ? ( $need{$op} => 'X' ) : () ) ) };
        not_applicable( $err, qr/the \Q$pack\E pack is not applicable here: module \Q$mod\E is not installed/, $op );
    }

    # doctor: the pack is an info line before any series question
    my $ctx = ctx_for($f);
    my $op  = Odoo::Ops::Core::Doctor->new( ctx => $ctx, params => {} );
    my %c   = map { $_->{name} => $_ } $ctx->guard->with_scope( $op->scope_for('read'), 'core.doctor', sub { $op->_pack_checks( $ctx->config ) } );
    is( $c{'profile.mailing'}{status}, 'info', 'doctor: profile.mailing is information' );
    is( $c{'profile.mailing'}{detail}, 'not applicable here: module mass_mailing is not installed', '... naming the module and not the series' );
    is( $c{'profile.sale'}{detail}, 'not applicable here: module sale is not installed', 'doctor: every pack names its module' );
    my ($core) = grep { $_->{name} eq 'profile.crm' } values %c;
    isnt( $core->{status}, 'info', 'doctor: a pack whose module is installed is checked' ) if $core;

    # core.check pack=mailing: not applicable, not validated
    my $r = run_op( $f, 'core.check', pack => 'mailing' );
    like( $r->{profile}{not_applicable}, qr/module mass_mailing is not installed/, 'core.check pack=mailing says so' );
    ok( !exists $r->{profile}{validation}, '... and validates nothing' );
}

# ---- 4. a pack OOM does not have ----------------------------------------------------------------------------------
{
    my $e = caught { run_op( fake( [qw(base)] ), 'core.check', pack => 'hr' ) };
    ok( $e && $e->kind eq 'usage', 'core.check pack=hr is a usage error, not config' ) or diag "$e";
    like( "$e", qr/^no hr pack: OOM has no profile for hr; core\.read, core\.import and core\.action reach its models\z/, '... with the sentence' );
    ok( length( $e->fix // '' ), '... and a fix' );
}

# ---- 5. list, describe, matrix with --conf ------------------------------------------------------------------------
{
    my $conf = "$tmp/ops.conf";
    open my $kf, '>', "$tmp/key" or die;
    print {$kf} "k\n";
    close $kf;
    chmod 0600, "$tmp/key";
    open my $cf, '>', $conf or die;
    print {$cf} "url = https://odoo.example\ndb = hrdb\nlogin = tester\napi_key_file = $tmp/key\nruns_dir = $tmp/runs\n";
    close $cf;
    local $ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::ModulesFake';
    local $ENV{PERL5LIB} = join ':', 'lib', 't/lib', grep { defined } $ENV{PERL5LIB};
    my $oom = sub ($args) { my $out = qx($^X bin/oom-ops $args 2>&1); return ( $out, $? >> 8 ) };

    my ( $all, $rc0 ) = $oom->('list');
    is( $rc0, 0, 'list with no config runs' );
    unlike( $all, qr/not applicable here|\bapplies\b/, '... and says nothing of the server' );
    unlike( $all, qr/core\.action methods/, '... and lists no methods' );

    my ( $out, $rc ) = $oom->("list --conf $conf");
    is( $rc, 0, 'list --conf runs' ) or diag $out;
    like( $out, qr/^mailing\.lists\s+read\s+not applicable here \(module mass_mailing\)/m, 'a mailing operation is not applicable here, naming the module' );
    like( $out, qr/^mailing\.send\s+write\s+not applicable here \(module mass_mailing\)/m, '... and a write one' );
    like( $out, qr/^core\.read\s+read\s+applies\s/m, 'a core operation applies' );
    like( $out, qr/^crm\.inspect\s+read\s+applies\s/m, 'a pack whose module is installed applies' );
    like( $out, qr/^core\.action methods/m, 'the core.action methods follow' );
    like( $out, qr/^\s+hr\.leave action_approve\s+applies$/m, 'an HR action applies' );
    like( $out, qr/^\s+hr\.expense\.sheet action_cancel\s+not applicable here \(module hr_expense_cancel\)$/m, 'a method whose own module is absent is not applicable here' );
    unlike( $out, qr/\bfail/, 'nothing is called a failure' );

    ( $out, $rc ) = $oom->("describe mailing.lists --conf $conf");
    is( $rc, 0, 'describe --conf runs' ) or diag $out;
    my $d = JSON::PP->new->decode($out);
    is( $d->{here}, 'not applicable here (module mass_mailing)', 'describe says an operation is not applicable here' );
    is( $d->{module}, 'mass_mailing', '... and names the module' );
    ( $out, $rc ) = $oom->('describe mailing.lists');
    ok( !exists JSON::PP->new->decode($out)->{here}, 'describe with no config says nothing of the server' );
    ( $out, $rc ) = $oom->("describe core.action --set model=hr.leave --conf $conf");
    is( $rc, 0, 'describe core.action --conf runs' ) or diag $out;
    my ($approve) = grep { $_->{method} eq 'action_approve' } @{ JSON::PP->new->decode($out)->{actions} };
    is( $approve->{here}, 'applies', '... an entry whose module is installed applies' );
    ( $out, $rc ) = $oom->("describe core.action --set model=fleet.vehicle --conf $conf");
    is( $rc, 1, 'describe of a model the server does not have exits 1' );
    like( $out, qr/refused\/not-applicable: .*model fleet\.vehicle is not on this server: module fleet is not installed/, '... refused not-applicable' );

    ( $out, $rc ) = $oom->("matrix --conf $conf --kind operation");
    is( $rc, 0, 'matrix --conf runs' ) or diag $out;
    like( $out, qr/^mailing\.lists\s+\S+\s+operation\s+not applicable here \(module mass_mailing\)$/m, 'matrix marks a mailing operation not applicable here' );
    like( $out, qr/^core\.read\s+\S+\s+operation\s+applies$/m, '... and a core one applies' );
    ( $out, $rc ) = $oom->("matrix --conf $conf --json --name mailing.lists");
    my ($row) = grep { $_->{name} eq 'mailing.lists' } @{ JSON::PP->new->decode($out) };
    is( $row->{here}, 'not applicable here (module mass_mailing)', 'matrix --json carries it as here' );
    ( $out, $rc ) = $oom->('matrix --kind operation --series 18');
    unlike( $out, qr/not applicable here|\bapplies\b/, 'matrix with no config shows everything' );

    ( $out, $rc ) = $oom->("run core.read --conf $conf --set model=fleet.vehicle");
    is( $rc, 1, 'core.read of a model of an absent module exits 1' );
    like( $out, qr/^oom-ops: refused\/not-applicable: core\.read: model fleet\.vehicle is not on this server: module fleet is not installed$/m, '... in those words' );
    ( $out, $rc ) = $oom->("run mailing.lists --conf $conf");
    is( $rc, 1, 'mailing.lists exits 1' );
    like( $out, qr/refused\/not-applicable: mailing\.lists: the mailing pack is not applicable here: module mass_mailing is not installed/, '... naming mass_mailing' );
}

# ---- 6. doctor's module lines come from the files ----------------------------------------------------------------
{
    my $f   = fake( [qw(base crm stock hr_holidays)] );
    my $ctx = ctx_for($f);
    my $op  = Odoo::Ops::Core::Doctor->new( ctx => $ctx, params => {} );
    my %c   = map { $_->{name} => $_ } $ctx->guard->with_scope( $op->scope_for('read'), 'core.doctor', sub { $op->_module_checks } );
    ok( !exists $c{modules}, 'no fixed list line' );
    is( $c{'module.crm'}{status}, 'ok', 'an installed module the files name is ok' );
    is( $c{'module.crm'}{detail}, 'module crm: installed', '... one line' );
    is( $c{'module.hr_holidays'}{status}, 'ok', 'an HR module the behaviour files name is checked' );
    is( $c{'module.mass_mailing'}{status}, 'info', 'a module the profiles name and the server lacks is info' );
    like( $c{'module.mass_mailing'}{detail}, qr/^module mass_mailing: not installed; not applicable here: mailing profile/, '... saying what names it' );
    is( $c{'module.fleet'}{status}, 'info', 'a module only a behaviour file names is checked too' );
    like( $c{'module.fleet'}{detail}, qr/fleet\.vehicle/, '... naming the model' );
    ok( !( grep { $_->{status} =~ /^(?:warn|fail)\z/ } values %c ), 'no module line is a warning or a failure' );
    ok( !exists $c{'module.sale_management'} && !exists $c{'module.portal'}, 'a module no file names has no line' );

    my $d = fake( [qw(base)] );
    $d->refuse_model( 'ir.module.module', 'Module', 'Administration/Settings' );
    my $dc = ctx_for($d);
    my $do = Odoo::Ops::Core::Doctor->new( ctx => $dc, params => {} );
    my @lines = $dc->guard->with_scope( $do->scope_for('read'), 'core.doctor', sub { $do->_module_checks } );
    is( scalar @lines, 1, 'a user who may not read the table gets one line' );
    is( $lines[0]{status}, 'info', '... information' );
    like( $lines[0]{detail}, qr/ir\.module\.module is not readable by this user.*Administration\/Settings/, '... carrying Odoo\'s text' );
}

# ---- the module table is read once per context, only when something asks ------------------------------------------
{
    my $f   = fake( [qw(base crm)] );
    my $ctx = ctx_for($f);
    my $n   = sub { scalar grep { ( $_->[6] // '' ) eq 'search_read' && ( $_->[5] // '' ) eq 'ir.module.module' } @{ $f->calls } };
    is( $n->(), 0, 'nothing is read until a decision needs it' );
    Odoo::Ops::Modules->missing( $ctx, 'crm' ) for 1 .. 3;
    Odoo::Ops::Modules->missing( $ctx, 'fleet' );
    is( $n->(), 1, 'asked four times, read once' );
    my ($q) = grep { ( $_->[6] // '' ) eq 'search_read' && ( $_->[5] // '' ) eq 'ir.module.module' } @{ $f->calls };
    is_deeply( $q->[7][0], [ [ 'state', 'in', [ 'installed', 'to upgrade', 'to remove' ] ] ], 'it counts installed, to upgrade and to remove as on the server' );
    is( Odoo::Ops::Modules->missing( $ctx, 'fleet' ), 'module fleet is not installed', 'a module that is not there' );
    is( Odoo::Ops::Modules->missing( $ctx, 'crm' ), undef, 'a module that is' );
    is( Odoo::Ops::Modules->missing( $ctx, undef ), undef, 'no module named: nothing to say' );
}

# ---- the old "0 means empty" guards -------------------------------------------------------------------------------
{
    require Odoo::Ops::Mailing::Common;
    require Odoo::Ops::Documents::Common;
    require Odoo::Ops::CRM::Dossier;
    is( Odoo::Ops::Mailing::Common::text('0'), '0', 'mailing: a real "0" is text' );
    is( Odoo::Ops::Mailing::Common::text(undef), '', 'mailing: undef is empty' );
    is( Odoo::Ops::Documents::Common::_text('0'), '0', 'documents: a real "0" is text' );
    is( Odoo::Ops::Documents::Common::_text(undef), '', 'documents: undef is empty' );
    is( Odoo::Ops::CRM::Dossier::_text('0'), '0', 'crm: a real "0" is text' );
    ok( !defined Odoo::Ops::CRM::Dossier::_text(undef), 'crm: undef is empty' );
    ok( !defined Odoo::Ops::Mailing::Common::epoch(undef), 'mailing: an empty datetime is undef' );
    my $e = caught { Odoo::Ops::Mailing::Common::epoch('0') };
    like( "$e", qr/not a datetime: 0/, 'mailing: "0" is no longer an empty datetime' );
    require Odoo::Ops::CRM::Update;
    ok( !Odoo::Ops::CRM::Update::_empty( '0', 'char' ), 'crm update: "0" in a char is a value' );
    ok( Odoo::Ops::CRM::Update::_empty( undef, 'char' ), 'crm update: undef is empty' );
}

done_testing;
