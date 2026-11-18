use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# core.get, core.set and core.make live (docs/specs/record-1.md) on a disposable Odoo (16, 18, 19, oomhr18):
# under a fresh stamp a partner is made, read, written (a char, a text, a boolean, a many2one) and read
# again, each step reverted; then, where crm is installed, a plain lead is made (the lab's O-4 case: no
# invariant of the CRM pack judges it), moved to another stage and given a priority, read, and reverted.
# The stamp's records are deleted at the end. FACT lines are what the run saw. Nothing without the
# stamp is touched.
#
# Gated like t/96: an ops config with allow_writes = 1, ODOO_OOM_LIVE_IMPORT=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live one-record test' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Invariant;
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
    my $dir = tempdir( 'onerec-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $C      = ctx();
my $odoo   = $C->client;
# the test's own calls go through the guard too, each under its own scope (a password credential has no raw client)
sub rpc ( $model, $method, $args, $kw = {} ) { $C->guard->with_scope( { $model => [$method] }, 'live-test', sub { $odoo->execute_kw( $model, $method, $args, $kw ) } ) }
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'rc1-1018-' . substr( time, -6 );
my $F     = JSON::PP::false;
my %made;    # model => [ids]
my $cleanup = sub {
    local $@;
    for my $m ( keys %made ) {
        for my $id ( reverse @{ $made{$m} } ) {
            eval { rpc( $m, 'unlink', [ [$id] ] ) };
            diag "LEFT $m $id: $@" if $@ && !gone( $m, $id );
        }
    }
};
END { $cleanup->() if $cleanup }
sub made_id ($res, $model) { my ($id) = @{ $res->to_hash->{created}{$model} // [] }; push @{ $made{$model} }, $id if $id; return $id }
sub gone ($model, $id) { !@{ rpc( $model, 'search', [ [ [ 'id', '=', $id ] ] ], { context => { active_test => $F } } ) } }

# ---- res.partner ---------------------------------------------------------------------------
my ( $mp, $mres ) = go( 'core.make', model => 'res.partner', 'set.name' => "$stamp one", 'set.email' => "$stamp\@example.invalid", 'set.is_company' => 'true' );
is( $mres->to_hash->{counts}{done}, 1, 'core.make made a partner' );
is( $mres->to_hash->{verified}, 1, 'and read it back' );
my $p1 = made_id( $mres, 'res.partner' );
ok( $p1, "named: res.partner $p1" );
my ( $mp2, $mres2 ) = go( 'core.make', model => 'res.partner', 'set.name' => "$stamp two" );
my $p2 = made_id( $mres2, 'res.partner' );

my $g = run_op( 'core.get', model => 'res.partner', id => $p1, fields => 'name,email,is_company,parent_id,comment,write_date' );
is( $g->{rows}[0]{name}, "$stamp one", 'core.get reads the name' );
ok( $g->{rows}[0]{is_company}, 'a boolean' );
is_deeply( [ @{ $g->{rows}[0] }{qw(parent_id parent_id_name)} ], [ undef, undef ], 'an empty many2one: id and label null' );
is( $g->{fields}{parent_id_name}{portable_type}, 'text', 'the label is text' );
is( $g->{fields}{name}{portable_type}, 'text', 'a char is text' );
is( $g->{fields}{is_company}{portable_type}, 'boolean', 'a boolean' );
is( $g->{fields}{write_date}{portable_type}, 'datetime', 'a datetime' );

my ( $sp, $sres ) = go( 'core.set', model => 'res.partner', id => $p1, 'set.name' => "$stamp renamed", 'set.parent_id' => "$p2", 'set.comment' => "first line\n\nsecond line", 'set.is_company' => '0' );
is_deeply( [ sort keys %{ $sp->changes->[0]{vals} } ], [qw(comment is_company name parent_id)], 'the plan wrote four fields' );
like( $sp->changes->[0]{line}, qr/name '\Q$stamp\E one' -> '\Q$stamp\E renamed'/, 'the line shows before and after' );
is( $sres->to_hash->{counts}{done}, 1, 'core.set applied' );
is( $sres->to_hash->{verified}, 1, 'and read back' );
$g = run_op( 'core.get', model => 'res.partner', id => $p1, fields => 'name,parent_id,comment,is_company' );
is( $g->{rows}[0]{name}, "$stamp renamed", 'the new name' );
is( $g->{rows}[0]{parent_id}, $p2, 'the many2one by id' );
like( $g->{rows}[0]{parent_id_name}, qr/\Q$stamp two\E/, 'with its label' );
like( $g->{rows}[0]{comment}, qr/second line/, 'the html' );
ok( !$g->{rows}[0]{is_company}, 'the boolean cleared' );
fact( 'html written as', $g->{rows}[0]{comment} );
my $again = run_op( 'core.set', model => 'res.partner', id => $p1, 'set.name' => "$stamp renamed" );
is_deeply( $again->buckets, { unchanged => 1 }, 'the same value again is unchanged' );

my $e = refused { run_op( 'core.set', model => 'res.partner', id => $p1, 'set.nosuchfield' => 'x' ) };
like( "$e", qr/res\.partner has no field 'nosuchfield'/, 'an unknown field is refused by name' );
$e = refused { run_op( 'core.get', model => 'res.partner', id => 999999999 ) };
like( "$e", qr/res\.partner has no record with id 999999999/, 'a missing id is refused, naming it' );
$e = refused { run_op( 'core.make', model => 'res.users', 'set.name' => "$stamp nobody" ) };
like( "$e", qr/res\.users needs login/, 'a user without a login is refused at plan by name' );
fact( 'core.make res.users refusal', ( "$e" =~ /(res\.users needs[^\n]*)/ )[0] // "$e" );

my ( $rp, $rres ) = revert($sres);
is( $rres->to_hash->{counts}{done}, 1, 'revert of the set applied' );
$g = run_op( 'core.get', model => 'res.partner', id => $p1, fields => 'name,parent_id' );
is_deeply( [ $g->{rows}[0]{name}, $g->{rows}[0]{parent_id} ], [ "$stamp one", undef ], 'the fields are as they were' );
revert($mres2);
ok( gone( 'res.partner', $p2 ), 'the second partner reverts away (the first no longer points at it)' );
revert($mres);
ok( gone( 'res.partner', $p1 ), 'revert of the make removes the first partner' );

# ---- crm.lead: the lab's O-4 case -----------------------------------------------------------
SKIP: {
    my $has = eval { $odoo->model('crm.lead')->fields; 1 };
    skip "crm is not installed on this server (series $series)", 12 if !$has;
    # an existing lead, written and put back: needs no create
    SKIP: {
        my $ex = run_op( 'core.read', model => 'crm.lead', fields => 'priority', limit => 1, order => 'id' )->{rows}[0];
        skip 'no lead on this server to write', 4 if !$ex;
        my $was = $ex->{priority};
        my $new = ( defined $was && $was eq '1' ) ? '2' : '1';
        my ( $ep, $eres ) = go( 'core.set', model => 'crm.lead', id => $ex->{id}, 'set.priority' => $new );
        is( $eres->to_hash->{counts}{done}, 1, 'core.set wrote the priority of an existing lead' );
        is( run_op( 'core.get', model => 'crm.lead', id => $ex->{id}, fields => 'priority' )->{rows}[0]{priority}, $new, 'core.get reads the new priority' );
        revert($eres);
        is( run_op( 'core.get', model => 'crm.lead', id => $ex->{id}, fields => 'priority' )->{rows}[0]{priority}, $was, 'the revert puts it back' );
        is( $eres->invariants_failed, 0, 'no invariant failed' );
    }
    # a create the server itself cannot make by a plain RPC says nothing about OOM: probe it first
    my $probe = eval { rpc( 'crm.lead', 'create', [ { name => "$stamp probe" } ] ) };
    my $why   = $@ ? ( ref $@ && $@->can('message') ? $@->message : "$@" ) : '';
    push @{ $made{'crm.lead'} }, $probe if $probe;
    skip "this server faults on a plain crm.lead create by RPC ($why): not proven here", 8 if !$probe;
    my $inv  = ( grep { $_->{name} eq 'probability-manual' } @{ $C->behaviour('crm.lead')->invariants } )[0];
    my $meas = sub { $inv ? $C->guard->with_scope( { 'crm.lead' => ['search_read'] }, 'live-test', sub { Odoo::Ops::Invariant->measure( $odoo, $inv ) } ) : undef };
    my $left_before = $meas->();

    my ( $lp, $lres ) = go( 'core.make', model => 'crm.lead', 'set.name' => "$stamp lead", 'set.type' => 'opportunity', 'set.email_from' => "$stamp\@example.invalid", 'set.contact_name' => 'RC One' );
    my $lid = made_id( $lres, 'crm.lead' );
    is( $lres->to_hash->{counts}{done}, 1, 'a plain lead create applied' )
        or fact( 'the create failed', join '; ', map { $_->{message} } @{ $lres->to_hash->{failed_changes} // [] } );
    is( $lres->invariants_failed, 0, 'no invariant failed' );
    ok( $lres->ok, 'the apply is ok' );
    is( scalar @{ $lres->invariants }, 0, 'the CRM pack invariant was not read for core.make' );
    my $left_after = $meas->();
    fact( 'leads on their automated score before and after the create', ( $left_before // '?' ) . ' -> ' . ( $left_after // '?' ) . ( defined $left_after && defined $left_before && $left_after > $left_before ? ' (the create would have broken probability-manual)' : '' ) );

    my $stages = run_op( 'core.read', model => 'crm.stage', fields => 'name', order => 'sequence, id', limit => 4 );
    my $to = ( grep { 1 } @{ $stages->{rows} } )[-1]{id};
    my ( $sp2, $sres2 ) = go( 'core.set', model => 'crm.lead', id => $lid, 'set.stage_id' => "$to", 'set.priority' => '2', 'set.expected_revenue' => '1500.5', 'set.date_deadline' => '2027-01-31' );
    is( $sres2->to_hash->{counts}{done}, 1, 'core.set moved the lead and set fields' );
    $g = run_op( 'core.get', model => 'crm.lead', id => $lid, fields => 'name,stage_id,priority,expected_revenue,date_deadline' );
    is_deeply( [ @{ $g->{rows}[0] }{qw(stage_id priority date_deadline)} ], [ $to, '2', '2027-01-31' ], 'the lead reads back with the stage, priority and date' );
    ok( $g->{rows}[0]{stage_id_name}, 'and the stage label' );
    revert($sres2);
    revert($lres);
    ok( gone( 'crm.lead', $lid ), 'the lead reverts away' );
}

done_testing;
