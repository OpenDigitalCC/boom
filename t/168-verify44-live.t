use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();

# verify-44 live (docs/specs/verify-44.md), on a cluster instance (16 or 18): a stamped login this test makes gets a
# group added and removed through core.user, and each write is verified against the after-image (the group present
# after the add, absent after the remove). base_user_role is installed on neither instance, so the dropped-group
# case is proved offline (t/167). FACT lines are what the run saw, for MAPPER-SPEC and TEST-RESULTS.
#
# Gated like t/97: an ops config with allow_writes = 1 (an administrator) and ODOO_OOM_LIVE_RUNNER=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNNER=1 to run the live verify-44 tests' if ( $ENV{ODOO_OOM_LIVE_RUNNER} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $F   = JSON::PP::false;

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub sr ( $model, $dom, $f = ['id'] ) { rpc( $model, 'search_read', [ $dom, $f ], { context => { active_test => $F } } ) }
sub gone ( $model, $id ) {
    my $r = eval { rpc( $model, 'read', [ [$id], ['display_name'] ] ) };
    return !@$r if $r;
    my $e = $@;
    return ( ref $e && $e->can('fault_category') && ( $e->fault_category // '' ) eq 'missing' ) ? 1 : 0;
}
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'verify44-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub fact ( $what, $value ) { ( my $v = $value // '' ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $series = $ctx->client->server_series;
ok( $ctx->client->uid, "signed in on Odoo $series" );
plan skip_all => "verify-44 is proved on the cluster's 16 and 18; this server is $series" if $series !~ /\A(?:16|18)/;

my $stamp = 'oomv44' . substr( time, -6 );
my ( @users, @partners );
END {
    local $@;
    for my $u (@users) { eval { rpc( 'res.users', 'unlink', [ [$u] ] ) } if !gone( 'res.users', $u ) }
    for my $p (@partners) { eval { rpc( 'res.partner', 'unlink', [ [$p] ] ) } if !gone( 'res.partner', $p ) }
    diag "LEFT $series: " . join( '; ', ( grep { !gone( 'res.users', $_ ) } @users ), ( grep { !gone( 'res.partner', $_ ) } @partners ) ) if @users || @partners;
}

my $login = "$stamp-user\@oom.example";
my ( undef, $cres ) = go( 'core.user', records => [ { action => 'create', login => $login, name => "$stamp user", groups => ['base.group_user'], email => $login } ] );
ok( $cres->ok, 'the stamped login is made' ) or diag failmsg($cres);
my $uid = ( @{ sr( 'res.users', [ [ 'login', '=', $login ] ], [ 'id', 'partner_id' ] ) } )[0];
push @users, $uid->{id};
push @partners, $uid->{partner_id}[0];
my $gfield = ( $ctx->client->model("res.users")->fields->{group_ids} ) ? "group_ids" : "groups_id";
my $gid = rpc( 'ir.model.data', 'search_read', [ [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_partner_manager' ] ], ['res_id'] ] )->[0]{res_id};
sub holds () { my $g = rpc( 'res.users', 'read', [ [ $uid->{id} ], [$gfield] ] )->[0]{$gfield}; return scalar grep { $_ == $gid } @$g }

ok( !holds(), 'the group is not held to begin with' );
my ( $aplan, $ares ) = go( 'core.user', records => [ { action => 'groups', login => $login, add => ['base.group_partner_manager'] } ] );
my $ah = $ares->to_hash;
ok( $ares->ok, 'the add is applied' ) or diag failmsg($ares);
is( $ah->{verified}, 1, 'the group add is verified' );
is( $ah->{not_verified}, 0, 'and nothing is not verified' );
ok( holds(), 'the group is held after the add' );
fact( 'group add', "done $ah->{counts}{done}, verified $ah->{verified}, not verified $ah->{not_verified}" );

my ( undef, $rres ) = go( 'core.user', records => [ { action => 'groups', login => $login, remove => ['base.group_partner_manager'] } ] );
my $rh = $rres->to_hash;
ok( $rres->ok, 'the remove is applied' ) or diag failmsg($rres);
is( $rh->{verified}, 1, 'the group remove is verified' );
is( $rh->{not_verified}, 0, 'and nothing is not verified' );
ok( !holds(), 'the group is gone after the remove' );
fact( 'group remove', "done $rh->{counts}{done}, verified $rh->{verified}, not verified $rh->{not_verified}" );

done_testing;
