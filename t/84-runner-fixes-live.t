use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# docs/specs/runner-fixes.md live, on Odoo 16 only (the other series are
# not probed for this piece). Proves against the real server:
#   - =ilike reads its value as a LIKE pattern: unescaped, first_last@x
#     matches firstXlast@x; with _ and % escaped it does not, and case
#     still folds (so unique_by { fold => 1 } is exact apart from case);
#   - the inbound references of a record are found through ir.model.fields
#     and counted: a stamped partner given a stamped tag by a run, then a
#     lead pointing at the partner and another contact holding the tag;
#   - an undo of a create is planned with those as effects, a record that
#     moved on is held changed-since with the field named, and the revert's
#     unlinks are read back as absent (verified).
# Gated like t/94: an ops config with allow_writes = 1 and
# ODOO_OOM_LIVE_RUNNER=1. Seeds under a fresh stamp and removes what it made.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNNER=1 to run the runner-fixes live test' if ( $ENV{ODOO_OOM_LIVE_RUNNER} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => "probed on Odoo 16 only (this is $series)" if $series != 16;
ok( $odoo->uid, "signed in on Odoo $series" );
my $mods = $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'crm' ], [ 'state', '=', 'installed' ] ], ['name'] );
plan skip_all => 'crm is not installed' if !@$mods;

my $stamp = 'OOMR' . substr( time, -6 );
my $T = JSON::PP::true;
my $inst = ctx()->instance;
my %SCOPE = map { $_ => [qw(create read write unlink search_read)] } qw(res.partner res.partner.category crm.lead);
my $dirs = 0;
sub new_plan ($n) { Odoo::Ops::Plan->new( op => 't.runner-live', instance => $inst, input_count => $n, scope => {%SCOPE} ) }
sub apply ($plan) {
    my $dir = tempdir( 'runner-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub failed_lines ($res) { open my $jf, '<', $res->to_hash->{journal} or die; return grep { /"failed"/ } <$jf> }
sub outcomes ($res) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return { map { $_->{key} => $_->{outcome} } @$ch } }
require Odoo::Ops::Journal;

my $partner = $odoo->model('res.partner');
my @made_partners;
END {
    # remove what this run made, by stamp; never anything else
    local $@;
    eval {
        return if !$odoo;
        my $ls = $odoo->model('crm.lead')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
        $odoo->model('crm.lead')->unlink($ls) if @$ls;
        my $ps = $partner->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } );
        $partner->unlink($ps) if @$ps;
        my $cs = $odoo->model('res.partner.category')->search( [ [ 'name', 'like', $stamp ] ] );
        $odoo->model('res.partner.category')->unlink($cs) if @$cs;
    };
}

# --- 1. the like escape --------------------------------------------------------------------------
my $look = $partner->create( { name => "$stamp lookalike", email => "${stamp}Xa\@oom.example" } );
my $dom_raw = sub ($op, $v) { $partner->search( [ [ 'email', $op, $v ], [ 'name', 'like', $stamp ] ] ) };
is_deeply( $dom_raw->( '=ilike', "${stamp}_a\@oom.example" ), [$look], 'fact: unescaped =ilike treats _ as a wildcard (matches the lookalike)' );
is_deeply( $dom_raw->( '=ilike', "${stamp}\\_a\@oom.example" ), [], 'fact: a backslash-escaped _ matches only an underscore' );
is_deeply( $dom_raw->( '=ilike', "${stamp}%\@oom.example" ), [$look], 'fact: unescaped % is a wildcard' );
is_deeply( $dom_raw->( '=ilike', "${stamp}\\%\@oom.example" ), [], 'fact: a backslash-escaped % matches only a percent' );
my $real = $partner->create( { name => "$stamp real", email => "${stamp}_A\@OOM.example" } );
is_deeply( $dom_raw->( '=ilike', "${stamp}\\_a\@oom.example" ), [$real], 'fact: escaped, =ilike still folds case' );

my $plan = new_plan(3);
$plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'lower', vals => { name => "$stamp lower", email => "${stamp}_a\@oom.example" }, unique_by => { field => 'email', fold => 1 } );
$plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'fresh', vals => { name => "$stamp fresh", email => "${stamp}_b\@oom.example" }, unique_by => { field => 'email', fold => 1 } );
$plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'exact', vals => { name => "$stamp real" }, unique_by => 'name' );
$plan->finalize;
my $res = apply($plan);
ok( $res->ok, 'unique_by plan applied' ) or diag failed_lines($res);
is_deeply( outcomes($res), { lower => 'skipped', fresh => 'done', exact => 'skipped' },
    'folded: the real address (other case) is reused, the lookalike is not mistaken for it; exact: the same name is reused' );

# --- 2. inbound references, changed-since, absence read back ---------------------------------------------
my $mk = new_plan(2);
$mk->add( bucket => 'create', action => 'create', model => 'res.partner.category', key => 'tag', ref => 'tag', support => 1, vals => { name => "$stamp tag" } );
$mk->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'P', ref => 'P',
    vals => { name => "$stamp P", category_id => [ [ 6, 0, [ { '$ref' => 'tag' } ] ] ] } );
$mk->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'M', vals => { name => "$stamp M" } );
$mk->finalize;
my $made = apply($mk);
ok( $made->ok, 'a tag and two partners made by a run' ) or diag failed_lines($made);
my ( $P ) = @{ $partner->search( [ [ 'name', '=', "$stamp P" ] ] ) };
my ( $M ) = @{ $partner->search( [ [ 'name', '=', "$stamp M" ] ] ) };
my ( $tag ) = @{ $odoo->model('res.partner.category')->search( [ [ 'name', '=', "$stamp tag" ] ] ) };
# since then: two leads point at P, another contact holds the tag, M is renamed by a person
my @leads = map { $odoo->model('crm.lead')->create( { name => "$stamp lead $_", partner_id => $P } ) } 1 .. 2;
my $q = $partner->create( { name => "$stamp Q", category_id => [ [ 6, 0, [$tag] ] ] } );
$partner->write( $M, { name => "$stamp M renamed" } );

my $undo = Odoo::Ops::Runner->revert_plan( ctx(), $made->to_hash->{journal} );
is_deeply( $undo->buckets, { 'undo-create' => 2, 'changed-since' => 1 }, 'the renamed partner is held, the tag and P are to be undone' ) or diag explain $undo->buckets;
my %ch = map { ( $_->{model} . ':' . $_->{id} ) => $_ } @{ $undo->changes };
my $hold = $ch{"res.partner:$M"};
like( $hold->{reason}, qr/res\.partner $M has moved on since \(name: \Q$stamp\E M -> \Q$stamp\E M renamed\)/, 'live: changed-since names the field' );
my $pc = $ch{"res.partner:$P"};
my @pe = map { $_->{effect} } @{ $pc->{effects} // [] };
my ($lead_e) = grep { /crm\.lead/ } @pe;
like( $lead_e, qr/^2 crm\.lead rows point here \(partner_id\), ondelete set null/, 'live: the two leads are counted through ir.model.fields, with the on_delete it holds' ) or diag explain \@pe;
my $te = join "\n", map { $_->{effect} } @{ $ch{"res.partner.category:$tag"}{effects} // [] };
like( $te, qr/^res\.partner \d+ names this record through category_id \(many2many\): the links are removed with it$/m, 'live: the tag is held by one other contact (the run\'s own P is not "other")' ) or diag $te;
my $unreadable = join ' ', grep { /not counted/ } @{ $undo->to_hash->{notes} };
diag "plan notes: " . join( ' | ', @{ $undo->to_hash->{notes} } );
ok( ( grep { /^inbound references: \d+ row\(s\) point at 2 record\(s\)/ } @{ $undo->to_hash->{notes} } ), 'the plan note totals the references' );

# a person approving this applies it: the unlinks are read back as absent
my $ur = apply($undo);
ok( $ur->ok, 'the revert applied' ) or diag failed_lines($ur);
is( $ur->counts->{done}, 2, 'two undone' );
is( $ur->counts->{held}, 1, 'one held' );
is( $ur->verified, 2, 'live: both unlinks verified by reading back absence' );
is( $ur->not_verified, 0, 'none left for the person to check' );
is_deeply( $partner->search( [ [ 'id', '=', $P ] ], context => { active_test => JSON::PP::false } ), [], 'P is gone' );
my $lead_rows = $odoo->model('crm.lead')->read( \@leads, ['partner_id'] );
is_deeply( [ map { $_->{partner_id} } @$lead_rows ], [ undef, undef ], 'ondelete set null did what the effect said: the leads lost their partner (empty reads as null)' );
is( scalar @{ $partner->search( [ [ 'id', '=', $M ] ] ) }, 1, 'the renamed partner was left alone' );

done_testing;
