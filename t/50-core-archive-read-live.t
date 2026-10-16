use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# core.archive, core.unarchive and core.read live (docs/specs/primitives-5.md, item 5 and 9) on a
# disposable Odoo 16, 18 or 19: under a fresh stamp two partners (one a child of the other) are made,
# archived through action_archive (never a write of active), read back with archived=1, brought back,
# archived again and the revert brings them back; the holds (already, unknown-record, no-active-field)
# and the refusals of core.read are provoked; then the stamp's records are deleted. FACT lines are
# what the run saw. Nothing without the stamp is touched.
#
# Gated like t/49: an ops config with allow_writes = 1, ODOO_OOM_LIVE_ARCHIVE=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ARCHIVE=1 to run the live archive and read test' if ( $ENV{ODOO_OOM_LIVE_ARCHIVE} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $reg = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'archive-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $odoo   = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'oomA' . substr( time, -6 );
my $F     = JSON::PP::false;
my @made;
sub active_of ($id) { $odoo->model('res.partner')->read( [$id], ['active'] )->[0]{active} ? 1 : 0 }
sub plan_of ($op, %p) { run_op( $op, %p ) }

my $cleanup = sub {
    local $@;
    for my $id ( reverse @made ) {
        eval { $odoo->model('res.partner')->unlink( [$id] ) };
        diag "LEFT res.partner $id: $@" if $@ && @{ $odoo->model('res.partner')->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) };
    }
};
END { $cleanup->() if $cleanup }

my $p1 = $odoo->model('res.partner')->create( { name => "$stamp one", ref => "$stamp-1" } );
my $p2 = $odoo->model('res.partner')->create( { name => "$stamp two", ref => "$stamp-2", parent_id => $p1, type => 'contact' } );
push @made, $p1, $p2;

# core.read: the stamped records
my $r = run_op( 'core.read', model => 'res.partner', domain => [ [ 'ref', '=like', "$stamp-%" ] ], fields => 'name,ref,parent_id,active', order => 'id' );
is( $r->{count}, 2, 'core.read finds the two stamped partners' );
is( $r->{rows}[1]{parent_id}, $p1, 'a many2one is its id' );
like( $r->{rows}[1]{parent_id_name}, qr/\Q$stamp one\E/, 'and its label' );
is( $r->{fields}{parent_id}{relation}, 'res.partner', 'the schema names the comodel' );
$r = run_op( 'core.read', model => 'res.partner', ids => "$p1,$p2" );
is_deeply( [ sort keys %{ $r->{rows}[0] } ], [qw(display_name id)], 'default fields on a model with no state' );
my $e = refused { run_op( 'core.read', model => 'res.partner', fields => 'no_such_field' ) };
like( "$e", qr/res\.partner has no field 'no_such_field'/, 'an unknown field is refused by name' );
$e = refused { run_op( 'core.read', model => 'no.such.model' ) };
like( "$e", qr/no model 'no\.such\.model' on this server/, 'an unknown model is refused by name' );
is( $e->code, 'not-applicable', '... as not applicable here' );
my $so = run_op( 'core.read', model => 'sale.order', limit => 1 );
ok( exists $so->{count}, 'a model with state reads' );
is_deeply( [ grep { $_ eq 'state' } keys %{ $so->{fields} } ], ['state'], 'with its state in the default fields' );

# archive the parent: through action_archive
my ( $plan, $res ) = go( 'core.archive', model => 'res.partner', record => "ref=$stamp-1" );
is_deeply( $plan->buckets, { archive => 1 }, 'a plan with one archive' );
is( $plan->changes->[0]{line}, "res.partner $p1 ($stamp one): active -> archived", 'the line' );
is( $res->to_hash->{verified}, 1, 'applied and verified' );
is( active_of($p1), 0, 'the partner is archived' );
fact( 'archive of a parent partner archives its contacts', active_of($p2) ? 'no (the child stays active)' : 'yes (the child is archived too)' );
$r = run_op( 'core.read', model => 'res.partner', fields => 'name,active', ids => "$p1" );
is( $r->{count}, 0, 'the default read no longer sees it' );
$r = run_op( 'core.read', model => 'res.partner', fields => 'name,active', ids => "$p1", archived => 1 );
is( $r->{count}, 1, 'archived=1 finds it' );
ok( !$r->{rows}[0]{active}, 'inactive' );

# holds
my $again = plan_of( 'core.archive', model => 'res.partner', ids => "$p1,99999999" );
is_deeply( $again->buckets, { already => 1, 'unknown-record' => 1 }, 'a second archive: already, and an unknown id' );
my $nf = plan_of( 'core.archive', model => 'res.country', ids => '1' );
fact( 'res.country has an active field', exists $odoo->model('res.country')->fields->{active} ? 'yes' : 'no' );
ok( $nf->buckets->{'no-active-field'} || $nf->buckets->{archive}, 'a model is archived or held no-active-field by its fields' );

# bring it back, archive both, revert
my ( $uplan, $ures ) = go( 'core.unarchive', model => 'res.partner', ids => "$p1" );
is_deeply( $uplan->buckets, { unarchive => 1 }, 'unarchive plans one change' );
is( active_of($p1), 1, 'brought back' );
is( $ures->to_hash->{verified}, 1, 'verified' );
my ( $p3, $res3 ) = go( 'core.archive', model => 'res.partner', ids => "$p1,$p2" );
ok( $p3->buckets->{archive}, 'archive again' );
is( active_of($p1), 0, 'archived' );
my ( $undo, $ur ) = revert($res3);
is( active_of($p1), 1, 'the revert brings the parent back' );
like( $undo->changes->[0]{vals}{method}, qr/^action_unarchive\z/, 'through action_unarchive' );
is( $ur->to_hash->{counts}{failed}, 0, 'the revert failed nothing' );

done_testing;
