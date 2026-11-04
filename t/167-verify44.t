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
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# verify-44 (docs/specs/verify-44.md), offline. V-1: a write is verified against what it asked (a value Odoo
# dropped inside the same write is not verified, the field named); V-2: a user whose groups come from roles is
# told in the plan. V-2 is offline only: OCA base_user_role is installed on neither the 16 nor the 18 instance here.

my $T   = JSON::PP::true;
my $tmp = tempdir( CLEANUP => 1 );
my $runs_dir = "$tmp/runs";
mkdir $runs_dir;
my $stamp = 0;

sub char ()    { { type => 'char',    store => 1 } }
sub num ($t)   { { type => $t,        store => 1 } }
sub m2o ($rel) { { type => 'many2one', relation => $rel, store => 1 } }
sub m2m ($rel) { { type => 'many2many', relation => $rel, store => 1 } }

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs_dir, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my %SCOPE = map { $_ => [qw(create read write unlink search_read)] } qw(x.thing x.tag);
sub new_plan ($fake) { Odoo::Ops::Plan->new( op => 't.verify', instance => ctx_for($fake)->instance, input_count => 1, scope => {%SCOPE} ) }
sub apply ($fake, $plan) {
    $plan->finalize if !$plan->{fingerprint};
    my $dir = sprintf '%s/2026110%d%05d-%s', $runs_dir, 4, ++$stamp, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan );
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return ( $r->to_hash, $dir );
}
sub journal_change ($dir) { my ( $hd, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return ( grep { $_->{outcome} } @$ch )[0] }

sub thing_fake (%o) {
    my $f = Odoo::Test::FakeOdoo->new(
        series => 18, drop_writes => $o{drop} // {},
        fields => {
            'x.thing' => { name => char, note => char, qty => num('integer'), price => num('float'), flag => num('boolean'), kind => { type => 'selection', store => 1 },
                tag_id => m2o('x.tag'), tag_ids => m2m('x.tag'), blob => num('binary'), total => { type => 'float', store => 0 } },
            'x.tag' => { name => char },
        },
        records => {
            'x.tag'   => [ map { { id => $_, name => "T$_" } } 1 .. 5 ],
            'x.thing' => [ { id => 1, name => 'one', note => 'a', qty => 1, price => 1.5, flag => 0, kind => 'a', tag_id => 1, tag_ids => [ 1, 2 ] } ],
        },
    );
    return $f;
}
sub write_one ($f, %vals) {
    my $p = new_plan($f);
    $p->add( bucket => 'w', action => 'write', model => 'x.thing', id => 1, key => 'k1', vals => {%vals}, before => { name => 'one' } );
    return apply( $f, $p );
}

# ---- V-1: scalars, many2one, x2many, normalisation ---------------------------------------------------------------
{
    my ( $h, $dir ) = write_one( thing_fake(), name => 'two', qty => 4, tag_id => 3, flag => $T, kind => 'b' );
    is( $h->{verified}, 1, 'a write that took is verified' );
    is( $h->{not_verified}, 0, 'and none is not verified' );
}
{
    my ( $h, $dir ) = write_one( thing_fake( drop => { 'x.thing.note' => 1 } ), note => 'changed', name => 'kept' );
    is( $h->{not_verified}, 1, 'a scalar Odoo dropped in the same write is not verified' );
    is( $h->{verified}, 0, 'and not counted verified' );
    my ($c) = grep { $_->{kind} eq 'not held' } @{ $h->{custom} };
    ok( $c, 'the result lists it' );
    is_deeply( [ sort keys %{ $c->{returned}{not_held} } ], ['note'], 'only the field that did not take is named' );
    is( $c->{returned}{not_held}{note}{asked}, 'changed', 'with what was asked' );
    is( $c->{returned}{not_held}{note}{found}, 'a', 'and what was found' );
    like( $c->{returned}{note}, qr/x\.thing 1 .*note: asked "?changed"?, found "?a"?/, 'in words that name the record and the field' );
    my $j = journal_change($dir);
    is( $j->{not_held}{note}{found}, 'a', 'the journal line carries the same' );
    is( $j->{after}{note}, 'a', 'and the after-image is what Odoo holds' );
}
{
    my ( $h ) = write_one( thing_fake( drop => { 'x.thing.tag_id' => 1 } ), tag_id => [ 4, 'T4' ] );
    is( $h->{not_verified}, 1, 'a many2one by id: dropped is not verified' );
    ( $h ) = write_one( thing_fake(), tag_id => '4' );
    is( $h->{verified}, 1, 'a many2one given as a string id holds by id' );
    ( $h ) = write_one( thing_fake(), tag_id => 0 );
    is( $h->{verified}, 1, 'a many2one cleared (false) holds as empty' );
}
{
    my ( $h ) = write_one( thing_fake(), tag_ids => [ [ 4, 3, 0 ], [ 3, 1, 0 ] ] );
    is( $h->{verified}, 1, 'x2many add and remove that took: verified' );
    ( $h ) = write_one( thing_fake( drop => { 'x.thing.tag_ids' => 1 } ), tag_ids => [ [ 4, 3, 0 ] ] );
    is( $h->{not_verified}, 1, 'an add Odoo dropped is not verified' );
    my ($c) = grep { $_->{kind} eq 'not held' } @{ $h->{custom} };
    is_deeply( $c->{returned}{not_held}{tag_ids}{missing}, [3], 'the id missing is named' );
    ( $h ) = write_one( thing_fake( drop => { 'x.thing.tag_ids' => 1 } ), tag_ids => [ [ 3, 1, 0 ] ] );
    ($c) = grep { $_->{kind} eq 'not held' } @{ $h->{custom} };
    is_deeply( $c->{returned}{not_held}{tag_ids}{still_present}, [1], 'a remove Odoo dropped names the id still present' );
    ( $h ) = write_one( thing_fake(), tag_ids => [ [ 6, 0, [ 2, 5 ] ] ] );
    is( $h->{verified}, 1, 'a replace that took holds as a set' );
    ( $h ) = write_one( thing_fake( drop => { 'x.thing.tag_ids' => 1 } ), tag_ids => [ [ 6, 0, [ 2, 5 ] ] ] );
    is( $h->{not_verified}, 1, 'a replace Odoo dropped is not verified' );
    ( $h ) = write_one( thing_fake(), tag_ids => [ [ 5, 0, 0 ] ] );
    is( $h->{verified}, 1, 'a clear that took holds' );
}

# normalisation: what Odoo changes on its own is not a difference
{
    my $f = thing_fake();
    my ( $h, $dir ) = write_one( $f, price => 1.5000001, name => "  spaced  ", blob => 'QUJD', total => 7 );
    is( $h->{verified}, 1, 'a trimmed text, a float and unchecked fields do not make a write not verified' );
    my $j = journal_change($dir);
    ok( exists $j->{unchecked}{blob} && exists $j->{unchecked}{total}, 'the fields that cannot be compared are named as skipped' );
    like( $j->{unchecked}{total}, qr/not stored/, 'with the reason' );
}

# a create with readback names the fields it reads; those are held
{
    my $f = thing_fake( drop => { 'x.thing.note' => 1 } );
    my $p = new_plan($f);
    $p->add( bucket => 'c', action => 'create', model => 'x.thing', key => 'c1', vals => { name => 'new', note => 'n' }, readback => [ 'name', 'note' ] );
    my ( $h ) = apply( $f, $p );
    is( $h->{not_verified}, 1, 'a create whose readback field differs is not verified' );
    my ($c) = grep { $_->{kind} eq 'not held' } @{ $h->{custom} };
    is_deeply( [ keys %{ $c->{returned}{not_held} } ], ['note'], 'the field is named' );
    my $f2 = thing_fake();
    my $p2 = new_plan($f2);
    $p2->add( bucket => 'c', action => 'create', model => 'x.thing', key => 'c1', vals => { name => 'new', note => 'n' }, readback => ['name'] );
    ( $h ) = apply( $f2, $p2 );
    is( $h->{verified}, 1, 'a create that took is verified' );
}

# ---- core.user groups ----------------------------------------------------------------------------------------------
sub user_fake (%o) {
    return Odoo::Test::FakeOdoo->new(
        series => 18, secrets => { tester => 'k' }, drop_writes => $o{drop} // {},
        fields => {
            'res.users' => { login => char, name => char, email => char, active => num('boolean'), share => num('boolean'), partner_id => m2o('res.partner'),
                groups_id => m2m('res.groups') },
            'res.partner' => { name => char, email => char, active => num('boolean') },
            'res.groups' => { name => char },
            'ir.model.data' => { module => char, name => char, model => char, res_id => num('integer') },
            'ir.module.module' => { name => char, state => char },
            ( $o{roles} ? ( 'res.users.role.line' => { user_id => m2o('res.users'), role_id => num('integer'), is_enabled => num('boolean') } ) : () ),
        },
        records => {
            'res.partner' => [ { id => 2, name => 'Tester P', email => '' }, { id => 3, name => 'Ana P', email => '' } ],
            'res.users' => [ { id => 7, login => 'tester', name => 'Tester', partner_id => 2, share => 0, groups_id => [1] },
                             { id => 10, login => 'ana@acme.example', name => 'Ana', partner_id => 3, share => 0, groups_id => [ 1, 61 ] } ],
            'res.groups' => [ map { { id => $_, name => "G$_" } } 1, 60, 61 ],
            'ir.model.data' => [ { id => 1, module => 'x', name => 'g_new', model => 'res.groups', res_id => 60 }, { id => 2, module => 'x', name => 'g_old', model => 'res.groups', res_id => 61 } ],
            'ir.module.module' => [ { id => 1, name => 'base', state => 'installed' }, ( $o{roles} ? { id => 2, name => 'base_user_role', state => 'installed' } : () ) ],
            ( $o{roles} ? ( 'res.users.role.line' => [ { id => 1, user_id => 10, role_id => 1, is_enabled => 1 } ] ) : () ),
        },
    );
}
sub user_run ($f, @rows) {
    my $reg = Odoo::Ops::Registry->new;
    my $plan = $reg->class_for('core.user')->new( ctx => ctx_for($f), params => { records => \@rows } )->run;
    return $plan;
}
{
    my $f = user_fake();
    my $plan = user_run( $f, { action => 'groups', login => 'ana@acme.example', add => ['x.g_new'], remove => ['x.g_old'] } );
    my ( $h ) = apply( $f, $plan );
    is( $h->{verified}, 1, 'a group add and remove that took: verified' );
    is_deeply( $f->record( 'res.users', 10 )->{groups_id}, [ 1, 60 ], 'the groups are as asked' );
    ok( !( grep { /role line/ } @{ $plan->notes // [] } ), 'no role note without the module' );
}
{
    my $f = user_fake( drop => { 'res.users.groups_id' => 1 } );
    my $plan = user_run( $f, { action => 'groups', login => 'ana@acme.example', add => ['x.g_new'], remove => ['x.g_old'] } );
    my ( $h, $dir ) = apply( $f, $plan );
    is( $h->{counts}{done}, 1, 'the write was done' );
    is( $h->{verified}, 0, 'a group add and remove Odoo dropped is not verified' );
    is( $h->{not_verified}, 1, 'counted not verified' );
    my ($c) = grep { $_->{kind} eq 'not held' } @{ $h->{custom} };
    like( $c->{returned}{note}, qr/missing 60 \(x\.g_new\)/, 'the group missing is named by its xml id' );
    like( $c->{returned}{note}, qr/still present 61 \(x\.g_old\)/, 'and the group still present' );
    my $j = journal_change($dir);
    is_deeply( $j->{not_held}{groups_id}{missing}, [60], 'the journal line names it too' );
}

# ---- V-2: a user whose groups come from roles (offline only: base_user_role is on neither 16 nor 18 here) -------------
{
    my $f = user_fake( roles => 1, drop => { 'res.users.groups_id' => 1 } );
    my $plan = user_run( $f, { action => 'groups', login => 'ana@acme.example', add => ['x.g_new'] } );
    my @notes = grep { /role line/ && /come from the roles/ } @{ $plan->notes // [] };
    is( scalar @notes, 1, 'the plan says the groups come from the roles' );
    like( $notes[0], qr/change the role, or add the group to it/, 'and what to do' );
    is( scalar @{ $plan->changes }, 1, 'the write is still planned: the caller decides' );
    my ( $h ) = apply( $f, $plan );
    is( $h->{not_verified}, 1, 'and when the module drops the group the apply says not verified' );
    # a user with no enabled role line gets no note
    my $plan2 = user_run( $f, { action => 'groups', login => 'tester', add => ['x.g_new'] } );
    ok( !( grep { /role line/ } @{ $plan2->notes // [] } ), 'a user with no role line is not told' );
}

done_testing;
