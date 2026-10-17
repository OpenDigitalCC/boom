use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Cwd ();
use File::Temp qw(tempdir);
use JSON::PP ();

# crm-page live (packs/crm-page, docs/specs/packs-1.md) on a disposable Odoo (16, 18, 19): under a fresh stamp a lead
# is made by crm-page.create, read by crm-page.lead and crm-page.leads, moved by crm-page.stage, given a note by
# crm-page.note and read back by crm-page.messages; the pipeline's stages are counted. The stamp's records are deleted
# at the end. FACT lines are what the run saw. Nothing without the stamp is touched.
#
# Gated like t/96: an ops config with allow_writes = 1, ODOO_OOM_LIVE_IMPORT=1. The pack is found through
# ODOO_OOM_PACK_DIRS, set here to the repository's packs/, so the ops config needs no pack_dirs.

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live crm-page test' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $reg = Odoo::Ops::Registry->new( config => $cfg );
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'crmpage-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $C = ctx();
sub rpc ( $model, $method, $args, $kw = {} ) { $C->guard->with_scope( { $model => [$method] }, 'live-test', sub { $C->client->execute_kw( $model, $method, $args, $kw ) } ) }
my $series = $C->client->server_series;
plan skip_all => 'crm is not installed on this server' if !eval { $C->client->model('crm.lead')->fields; 1 };
ok( $C->client->uid, "signed in on Odoo $series" );
ok( $reg->pack_of('crm-page.lead'), 'crm-page is loaded from pack_dirs' );

my $stamp = 'pk1-1018-' . substr( time, -6 );
my $F     = JSON::PP::false;
my @made;
END {
    for my $id ( reverse @made ) { eval { rpc( 'crm.lead', 'unlink', [ [$id] ] ) }; diag "LEFT crm.lead $id: $@" if $@ && @{ rpc( 'crm.lead', 'search', [ [ [ 'id', '=', $id ] ] ], { context => { active_test => $F } } ) } }
}

# the pipeline's stages
my $st = run_op('crm-page.stages');
cmp_ok( $st->{count}, '>=', 2, 'the pipeline has stages' );
my @stage = map { $_->{name} } @{ $st->{rows} };
is( $st->{fields}{name}{portable_type}, 'text', 'a stage name is text' );
is( $st->{fields}{count}{portable_type}, 'integer', 'and the count is described' );
fact( 'stages', join ', ', map { "$_->{name}=$_->{count}" } @{ $st->{rows} } );

# crm-page.create
# a create the server itself cannot make by a plain RPC says nothing about OOM: probe it first (the demo 18 faults on any
# crm.lead create, county_id, whoever sends it), and say so when the lead round trip is not proven
my $probe = eval { rpc( 'crm.lead', 'create', [ { name => "$stamp probe" } ] ) };
my $why   = $@ ? ( ref $@ && $@->can('message') ? $@->message : "$@" ) : '';
push @made, $probe if $probe;
fact( 'a plain crm.lead create by RPC', $probe ? "made $probe" : "faults: $why" );
subtest "the lead round trip on Odoo $series" => sub {
plan skip_all => "this server faults on a plain crm.lead create by RPC ($why): not proven here" if !$probe;
my ( $cp, $cres ) = go( 'crm-page.create', name => "$stamp lead", contact => 'Pk One', company => "$stamp Ltd", email => "$stamp\@example.invalid",
    phone => '0100', website => 'https://example.invalid', notes => "Wants <pricing> & a demo\n\nSecond line", source => 'pk1 stamp', kind => 'opportunity' );
is( $cres->to_hash->{counts}{done}, 1, 'crm-page.create applied' )
    or fact( 'the create failed', join '; ', map { $_->{message} } @{ $cres->to_hash->{failed_changes} // [] } );
is( $cres->invariants_failed, 0, 'no invariant failed (the lab\'s O-4 case: a plain create applies clean)' );
is( scalar @{ $cres->invariants }, 0, 'and none of the crm pack was read for it' );
is( $cres->to_hash->{verified}, 1, 'read back' );
my ($id) = @{ $cres->to_hash->{created}{'crm.lead'} // [] };
ok( $id, "named: crm.lead $id" );
push @made, $id if $id;

# crm-page.lead
my $one = run_op( 'crm-page.lead', id => $id );
is( $one->{count}, 1, 'crm-page.lead reads it' );
my $row = $one->{rows}[0];
is_deeply( [ @{$row}{qw(name type partner_name contact_name email_from probability)} ],
    [ "$stamp lead", 'opportunity', "$stamp Ltd", 'Pk One', "$stamp\@example.invalid", 10 ], 'the fields are as made, the probability stated' );
like( $row->{description}, qr/\AWants <pricing> & a demo\nSecond line\nSource: pk1 stamp\z/, 'the description is text, not html' );
fact( 'description as read', $row->{description} =~ s/\n/ | /gr );
ok( $row->{stage_id} && length $row->{stage_id_name}, 'the stage with its label' );
is( $one->{fields}{stage_id_name}{portable_type}, 'text', 'the label is text' );
is( $one->{fields}{description}{portable_type}, 'text', 'the description is typed text' );
is( $one->{fields}{expected_revenue}{portable_type}, 'decimal', 'money is decimal' );
ok( defined $one->{fields}{expected_revenue}{places}, 'with places: ' . ( $one->{fields}{expected_revenue}{places} // '?' ) );
is( $row->{website}, 'https://example.invalid', 'a text' );
ok( defined $row->{date_deadline} && !ref $row->{date_deadline}, 'an empty date is a plain value: "' . ( $row->{date_deadline} // 'undef' ) . '"' );
is( run_op( 'crm-page.lead', id => 2_000_000_000 )->{count}, 0, 'a lead that is not there is count 0' );

# crm-page.leads
my $pl = run_op( 'crm-page.leads', q => "$stamp lead" );
is_deeply( [ map { $_->{id} } @{ $pl->{rows} } ], [$id], 'the pipeline finds it by its text' );
my $mine = run_op( 'crm-page.leads', q => "$stamp lead", mine => 1 );
fact( 'mine (the made lead is assigned to the caller by Odoo\'s default)', scalar @{ $mine->{rows} } );
is_deeply( [ map { $_->{id} } @{ run_op( 'crm-page.leads', q => "$stamp lead", stage => $row->{stage_id_name} )->{rows} } ], [$id], 'and by its stage' );
is_deeply( [ map { $_->{id} } @{ run_op( 'crm-page.leads', q => "$stamp lead", kind => 'lead' )->{rows} } ], [], 'it is not among the leads to qualify' );
is( $pl->{fields}{stage_id_name}{portable_type}, 'text', 'rows are typed' );
my $count_in = sub ($name) { ( grep { $_->{name} eq $name } @{ run_op('crm-page.stages')->{rows} } )[0]{count} };
my $here = $count_in->( $row->{stage_id_name} );
cmp_ok( $here, '>=', 1, "the stage $row->{stage_id_name} counts it ($here)" );

# crm-page.stage
my ($other) = grep { $_ ne $row->{stage_id_name} } @stage;
my $before_other = $count_in->($other);
my ( $mp, $mres ) = go( 'crm-page.stage', id => $id, stage => $other );
is_deeply( $mp->buckets, { move => 1 }, 'crm-page.stage plans one move' );
is( $mres->to_hash->{counts}{done}, 1, 'applied' );
is( $mres->to_hash->{verified}, 1, 'and read back' );
is( run_op( 'crm-page.lead', id => $id )->{rows}[0]{stage_id_name}, $other, "the lead is in $other" );
is( $count_in->($other), $before_other + 1, 'and the stage counts it' );
is_deeply( run_op( 'crm-page.stage', id => $id, stage => $other )->buckets, { unchanged => 1 }, 'again: unchanged' );
is_deeply( run_op( 'crm-page.stage', id => $id, stage => "$stamp nowhere" )->buckets, { 'no-stage' => 1 }, 'a stage no one has: held no-stage' );
is_deeply( run_op( 'crm-page.stage', id => 2_000_000_000, stage => $other )->buckets, { 'lead-gone' => 1 }, 'a lead that is not there: held lead-gone' );
revert($mres);
is( run_op( 'crm-page.lead', id => $id )->{rows}[0]{stage_id_name}, $row->{stage_id_name}, 'revert puts the stage back' );

# crm-page.note and crm-page.messages
my ( $np, $nres ) = go( 'crm-page.note', id => $id, body => "$stamp note: rang <Ann> & she said yes\n\nSecond paragraph" );
is( $nres->to_hash->{counts}{done}, 1, 'crm-page.note applied' )
    or fact( 'the note failed', join '; ', map { $_->{message} } @{ $nres->to_hash->{failed_changes} // [] } );
my $msgs = run_op( 'crm-page.messages', id => $id );
my ($note) = grep { $_->{body} =~ /\Q$stamp\E note/ } @{ $msgs->{rows} };
ok( $note, 'crm-page.messages reads the note back' );
is( $note->{body}, "$stamp note: rang <Ann> & she said yes\nSecond paragraph", 'as text' ) if $note;
fact( 'the note\'s subtype', $note ? ( $note->{subtype_id_name} // '' ) : 'none' );
is( $msgs->{fields}{body}{portable_type}, 'text', 'the body is typed text' );
is_deeply( run_op( 'crm-page.note', id => $id, body => '  ' )->buckets, { empty => 1 }, 'an empty note is held' );
revert($nres);
ok( !( grep { $_->{body} =~ /\Q$stamp\E note/ } @{ run_op( 'crm-page.messages', id => $id )->{rows} } ), 'revert removes the note' );

# revert of the create removes the lead
revert($cres);
is( run_op( 'crm-page.lead', id => $id )->{count}, 0, 'revert of crm-page.create removes the lead' );
@made = grep { $_ == $probe } @made;
done_testing;
};

done_testing;
