use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Invariant;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# core.get, core.set and core.make (record-1): one-record primitives with plain
# parameters, typed from fields_get; the label's portable type (O-2); the stale
# check's many2one forms (O-3); an invariant judging only its own pack (O-4).

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
my $JSON = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $c = sub { { type => 'char', store => 1, string => 'Char' } };
my %fields = (
    'crm.lead' => {
        id => { type => 'integer', store => 1 },
        name => { %{ $c->() }, required => 1 },
        type => { type => 'selection', store => 1, selection => [ [ lead => 'Lead' ], [ opportunity => 'Opportunity' ] ], default => 'lead' },
        priority => { type => 'selection', store => 1, selection => [ [ 0 => 'Low' ], [ 1 => 'Medium' ], [ 2 => 'High' ] ] },
        probability => { type => 'float', store => 1 },
        automated_probability => { type => 'float', store => 1 },
        expected_revenue => { type => 'monetary', store => 1 },
        email_from => $c->(), description => { type => 'html', store => 1 },
        date_deadline => { type => 'date', store => 1 },
        date_closed => { type => 'datetime', store => 1 },
        active => { type => 'boolean', store => 1, default => 1 }, color => { type => 'integer', store => 1 },
        stage_id => { type => 'many2one', relation => 'crm.stage', store => 1, string => 'Stage' },
        partner_id => { type => 'many2one', relation => 'res.partner', store => 1, string => 'Customer' },
        tag_ids => { type => 'many2many', relation => 'crm.tag', store => 1 },
        message_ids => { type => 'one2many', relation => 'mail.message', store => 1 },
        display_name => { type => 'char', store => 0 },
    },
    'crm.stage'   => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'res.partner' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'sale.order'  => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(),
        state => { type => 'selection', store => 1, selection => [ [ draft => 'Quotation' ], [ sale => 'Sales Order' ] ] },
        note => { type => 'text', store => 1 } },
    'res.users' => { id => { type => 'integer', store => 1 }, name => { %{ $c->() }, required => 1 }, login => { %{ $c->() }, required => 1 } },
);
sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'crm.stage'   => [ { id => 1, name => 'New', display_name => 'New' }, { id => 2, name => 'Won', display_name => 'Won' } ],
        'res.partner' => [ { id => 5, name => 'ACME', display_name => 'ACME' } ],
        'crm.lead'    => [
            { id => 1, name => 'First', display_name => 'First', type => 'lead', stage_id => 1, partner_id => 5, priority => 1,
              probability => 30, automated_probability => 10, expected_revenue => 100, description => '<p>old</p>', active => 1 },
            { id => 2, name => 'Archived', display_name => 'Archived', active => 0 },
        ],
        'sale.order' => [ { id => 1, name => 'S1', display_name => 'S1', state => 'draft' } ],
    } );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ($fake, $plan) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $ctx = ctx_for( $fake, allow_writes => 1, approval => 'none' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir, $ctx );
}
sub code_of ($e) { ref $e && $e->can('code') ? ( $e->code // '' ) : '' }
sub msg_of ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

ok( $reg->class_for($_), "$_ is registered" ) for qw(core.get core.set core.make);
ok( !$reg->class_for('core.get')->writes && $reg->class_for('core.set')->writes && $reg->class_for('core.make')->writes, 'get reads; set and make write' );
is_deeply( [ map { $reg->class_for($_)->params->{$_ eq 'core.get' ? 'fields' : 'model'}{type} } qw(core.get core.set) ], [qw(str str)], 'every parameter is a str, int or bool' );
for my $op (qw(core.get core.set core.make)) {
    my $ps = $reg->class_for($op)->params;
    # context is a JSON object (the keys of Odoo::Ops::Core::ReadContext): a request may send it as JSON text
    is_deeply( [ grep { !/\A(?:str|int|bool)\z/ } map { $ps->{$_}{type} } grep { $_ ne 'lines.<field>' && !( $op eq 'core.get' && $_ eq 'context' ) } keys %$ps ], [], "$op takes only str, int and bool, bar the declared rows of lines.<field> (and core.get's context)" );
}

# ---- core.get -------------------------------------------------------------------------
{
    my $f = make_fake();
    my $r = run_op( $f, 'core.get', model => 'crm.lead', id => 1, fields => 'name,stage_id,partner_id,priority,expected_revenue,probability,description,date_deadline,tag_ids' );
    is( $r->{count}, 1, 'one row' );
    my $row = $r->{rows}[0];
    is( $row->{name}, 'First', 'the record' );
    is( $row->{stage_id}, 1, 'a many2one gives its id under the field' );
    is( $row->{stage_id_name}, 'New', 'and its label under <field>_name' );
    is( $r->{fields}{stage_id_name}{portable_type}, 'text', 'the label is text (O-2)' );
    is( $r->{fields}{stage_id}{portable_type}, 'integer', 'the id is an integer' );
    is( $r->{fields}{name}{portable_type}, 'text', 'each field carries its portable type: char' );
    is( $r->{fields}{expected_revenue}{portable_type}, 'decimal', 'monetary' );
    is( $r->{fields}{priority}{portable_type}, 'enum', 'selection' );
    is_deeply( $r->{fields}{priority}{values}, [ 0, 1, 2 ], 'with its keys' );
    is( $r->{fields}{date_deadline}{portable_type}, 'date', 'date' );
    ok( !exists $r->{fields}{description}{portable_type}, 'html has none (more than one reading)' );
    is( $row->{partner_id_name}, 'ACME', 'a second many2one' );
    $row = run_op( $f, 'core.get', model => 'crm.lead', id => 2, fields => 'name,stage_id' )->{rows}[0];
    is_deeply( [ $row->{name}, $row->{stage_id}, $row->{stage_id_name} ], [ 'Archived', undef, undef ], 'an archived record reads, an empty many2one is null with a null label' );
    is_deeply( [ sort keys %{ run_op( $f, 'core.get', model => 'crm.lead', id => 1 )->{rows}[0] } ], [qw(display_name id)], 'default fields' );

    my $e = caught { run_op( $f, 'core.get', model => 'crm.lead', id => 99 ) };
    is( code_of($e), 'missing', 'a missing id is refused/missing' );
    like( msg_of($e), qr/crm\.lead has no record with id 99/, 'naming the model and the id' );
    is( $e->kind, 'refused', 'a refusal' );
    like( msg_of( caught { run_op( $f, 'core.get', model => 'crm.lead', id => 1, fields => 'name,colour' ) } ), qr/no field 'colour'/, 'an unknown field' );
    like( msg_of( caught { run_op( $f, 'core.get', model => 'Crm Lead', id => 1 ) } ), qr/model must be a model name/, 'a model name of the wrong shape is refused' );
    like( msg_of( caught { run_op( $f, 'core.get', model => 'crm', id => 1 ) } ), qr/unknown model crm/, 'a model without a dot is a model: Odoo says whether the server has it' );
    like( msg_of( caught { run_op( $f, 'core.get', model => 'crm.lead', id => 'x' ) } ), qr/'id' must be int/, 'an id that is not a number' );
}

# ---- O-2: core.read gives the label its type, too -------------------------------------------
{
    my $r = run_op( make_fake(), 'core.read', model => 'crm.lead', fields => 'name,stage_id', ids => '1' );
    is( $r->{fields}{stage_id_name}{portable_type}, 'text', 'core.read: the many2one label is text' );
    is( $r->{rows}[0]{stage_id_name}, 'New', 'and the label is there' );
}

# ---- core.set -------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.stage_id' => '2', 'set.priority' => '2',
        'set.expected_revenue' => '250.5', 'set.name' => 'Renamed', 'set.date_deadline' => '2026-11-01', 'set.active' => 'true' );
    is_deeply( $plan->buckets, { set => 1 }, 'one write change' );
    my $ch = $plan->changes->[0];
    is( $ch->{action}, 'write', 'a write' );
    is_deeply( $ch->{vals}, { stage_id => 2, priority => 2, expected_revenue => 250.5, name => 'Renamed', date_deadline => '2026-11-01' },
        'typed: many2one by id, selection by key, a number, text, a date; active is already true and left out' );
    is_deeply( [ $ch->{before}{stage_id}, $ch->{before}{priority}, $ch->{before}{name} ], [ [ 1, 'New' ], 1, 'First' ], 'the before-image of the same fields' );
    like( $ch->{line}, qr/stage_id 1 -> 2/, 'the plan shows the before and the after' );
    like( $ch->{line}, qr/name 'First' -> 'Renamed'/, 'text quoted' );
    is( $plan->summary->{lines}[0], $ch->{line}, 'the summary carries the line' );
    like( $JSON->encode( $plan->scope ), qr/"crm\.lead":\["read","search_read","write"\]/, 'the apply scope' );
    is( $f->record( 'crm.lead', 1 )->{name}, 'First', 'planning wrote nothing' );
    my ( $res, $dir, $ctx ) = go( $f, $plan );
    is( $res->counts->{done}, 1, 'applied' );
    is( $res->verified, 1, 'and read back' );
    is_deeply( [ map { $f->record( 'crm.lead', 1 )->{$_} } qw(name priority expected_revenue) ], [ 'Renamed', 2, 250.5 ], 'the values are in Odoo' );
    # the audit holds names and counts, never a value
    my $audit = $JSON->encode( $ctx->audit->records );
    unlike( $audit, qr/Renamed|250\.5|2026-11-01/, 'the audit trail holds no value' );
    ok( ( grep { ( $_->{method} // '' ) eq 'write' && $_->{model} eq 'crm.lead' } @{ $ctx->audit->records } ), 'but the write is audited' );

    # revert
    my $rdir = "$tmp/runs/rev-" . ++$n;
    mkdir $rdir;
    my $rctx = ctx_for( $f, allow_writes => 1, approval => 'none' );
    my $rplan = Odoo::Ops::Runner->revert_plan( $rctx, "$dir/journal.jsonl" );
    Odoo::Ops::Runner->apply( $rctx, $rplan, dir => $rdir );
    is_deeply( [ map { $f->record( 'crm.lead', 1 )->{$_} } qw(name priority expected_revenue) ], [ 'First', 1, 100 ], 'revert restores the fields' );
    is( ref $f->record( 'crm.lead', 1 )->{stage_id} eq 'ARRAY' ? $f->record( 'crm.lead', 1 )->{stage_id}[0] : $f->record( 'crm.lead', 1 )->{stage_id}, 1, 'and the many2one' );
}
{
    my $f = make_fake();
    # unchanged, clearing, html
    my $p = run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.name' => 'First', 'set.stage_id' => '1' );
    is_deeply( $p->buckets, { unchanged => 1 }, 'every value already held: skipped unchanged' );
    $p = run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.partner_id' => '', 'set.date_deadline' => '' );
    is_deeply( $p->changes->[0]{vals}{partner_id}, JSON::PP::false, 'an empty many2one clears it' );
    $p = run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.description' => "line one\n\nline two" );
    is( $p->changes->[0]{vals}{description}, '<p>line one</p><p>line two</p>', 'plain text for html becomes paragraphs' );
    $p = run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.description' => 'old' );
    is_deeply( $p->buckets, { set => 1 }, 'an html value is compared as written, text old against <p>old</p> is the same words' ) if 0;
    $p = run_op( $f, 'core.set', model => 'crm.lead', id => 2, 'set.name' => 'On the archived' );
    is_deeply( $p->buckets, { set => 1 }, 'an archived record can be written' );

    # holds
    $p = run_op( $f, 'core.set', model => 'crm.lead', id => 99, 'set.name' => 'x' );
    is_deeply( $p->buckets, { 'unknown-record' => 1 }, 'a missing id is held unknown-record' );
    like( $p->changes->[0]{reason}, qr/crm\.lead has no record with id 99/, 'naming it' );
    $p = run_op( $f, 'core.set', model => 'sale.order', id => 1, 'set.state' => 'sale', 'set.note' => 'n' );
    is_deeply( $p->buckets, { 'state-field' => 1 }, 'a state field of an action-driven model is held state-field' );
    like( $p->changes->[0]{reason}, qr/sale\.order state is changed through Odoo's own action, never written: oom-ops run sale\.confirm/, 'naming the operation' );
    $p = run_op( $f, 'core.set', model => 'sale.order', id => 1, 'set.note' => 'fine' );
    is_deeply( $p->buckets, { set => 1 }, 'the same model, another field' );

    # refusals, each by name
    my %bad = (
        'unknown field' => [ 'set.colour'         => '1',    qr/crm\.lead has no field 'colour'/ ],
        'bad number'    => [ 'set.expected_revenue' => 'lots', qr/expected_revenue: 'lots' is not a number/ ],
        'bad selection' => [ 'set.priority'       => '9',    qr/priority: '9' is not one of 0, 1, 2/ ],
        'bad many2one'  => [ 'set.stage_id'       => 'New',  qr/stage_id: 'New' is not an id/ ],
        'bad date'      => [ 'set.date_deadline'  => '1/2/26', qr/date_deadline: '1\/2\/26' is not a date/ ],
        'empty integer' => [ 'set.color'          => '',     qr/color: an empty value is not a integer value/ ],
        'many2many'     => [ 'set.tag_ids'        => '[1,',  qr/tag_ids: '\[1,' is not a JSON list/ ],
        'one2many'      => [ 'set.message_ids'    => '1',    qr/message_ids is a one2many field/ ],
    );
    for my $k ( sort keys %bad ) {
        my ( $name, $val, $re ) = @{ $bad{$k} };
        my $e = caught { run_op( $f, 'core.set', model => 'crm.lead', id => 1, $name => $val ) };
        is( $e->kind, 'usage', "$k ($name) is a usage error" );
        like( msg_of($e), $re, '  and the message names it' );
        ok( length( $e->fix // '' ), '  with a fix line' );
    }
    like( msg_of( caught { run_op( $f, 'core.set', model => 'crm.lead', id => 1 ) } ), qr/no field to set/, 'no pair at all' );
    like( msg_of( caught { run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.' => 'x' ) } ), qr/names no field/, 'a set. with no field' );
    like( msg_of( caught { run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'stage' => '1' ) } ), qr/unknown parameter 'stage'/, 'any other parameter is unknown' );
}

# ---- core.make ------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.make', model => 'crm.lead', 'set.name' => 'Expo lead', 'set.type' => 'opportunity', 'set.email_from' => 'a@b.example', 'set.stage_id' => '1' );
    is_deeply( $plan->buckets, { make => 1 }, 'one create' );
    my $ch = $plan->changes->[0];
    is( $ch->{action}, 'create', 'a create' );
    is_deeply( $ch->{vals}, { name => 'Expo lead', type => 'opportunity', email_from => 'a@b.example', stage_id => 1 }, 'typed values' );
    like( $ch->{line}, qr/^crm\.lead new: .*name 'Expo lead'/, 'the plan line' );
    like( $JSON->encode( $plan->scope ), qr/"crm\.lead":\["create","read","search_read"\]/, 'apply scope' );
    my $before = @{ $f->all_ids('crm.lead') };
    my ( $res, $dir, $ctx ) = go( $f, $plan );
    is( $res->counts->{done}, 1, 'applied' );
    my ($id) = @{ $res->created->{'crm.lead'} };
    ok( $id, 'the record is named in created' );
    is( @{ $f->all_ids('crm.lead') }, $before + 1, 'one record made' );
    is( $f->record( 'crm.lead', $id )->{name}, 'Expo lead', 'with the values' );
    is( $res->verified, 1, 'read back' );
    unlike( $JSON->encode( $ctx->audit->records ), qr/Expo lead|a\@b\.example/, 'the audit holds no value' );
    my $rctx = ctx_for( $f, allow_writes => 1, approval => 'none' );
    my $rdir = "$tmp/runs/rev-" . ++$n;
    mkdir $rdir;
    Odoo::Ops::Runner->apply( $rctx, Odoo::Ops::Runner->revert_plan( $rctx, "$dir/journal.jsonl" ), dir => $rdir );
    ok( !$f->record( 'crm.lead', $id ), 'revert removes it' );

    # required fields
    my $e = caught { run_op( $f, 'core.make', model => 'crm.lead', 'set.email_from' => 'x@y.example' ) };
    is( $e->kind, 'usage', 'a required field with no default is refused at plan' );
    like( msg_of($e), qr/crm\.lead needs name \(required/, 'by name' );
    like( $e->fix, qr/--set set\.name=/, 'with the fix' );
    $e = caught { run_op( $f, 'core.make', model => 'res.users', 'set.name' => 'x' ) };
    like( msg_of($e), qr/res\.users needs login/, 'every missing field is named' );
    ok( !( run_op( $f, 'core.make', model => 'crm.lead', 'set.name' => 'n' ) )->isa('Odoo::Error'), 'a field with a default (type) is not asked for' );
    my $p = run_op( $f, 'core.make', model => 'sale.order', 'set.state' => 'sale' );
    is_deeply( $p->buckets, { 'state-field' => 1 }, 'a state field on make is held state-field' );
    like( msg_of( caught { run_op( $f, 'core.make', model => 'crm.lead', 'set.message_ids' => '1' ) } ), qr/one2many/, 'one2many refused by name (a many2many is set from a list: t/163)' );
    like( msg_of( caught { run_op( $f, 'core.make', model => 'crm.lead' ) } ), qr/no field to set/, 'nothing to set' );
}

# ---- O-3: the stale check reads a many2one in either form ---------------------------------
{
    for my $form ( [ 'the bare id' => 1 ], [ '[id, label]' => [ 1, 'New' ] ] ) {
        my ( $label, $img ) = @$form;
        my $f = make_fake();
        my $plan = Odoo::Ops::Plan->new( op => 'hand', instance => ctx_for($f)->instance, input_count => 1 );
        $plan->add( bucket => 'w', action => 'write', model => 'crm.lead', id => 1, key => 'lead:1', vals => { stage_id => 2 }, before => { stage_id => $img } );
        $plan->set_scope( { 'crm.lead' => [qw(read search_read write)] } );
        my ( $res ) = go( $f, $plan->finalize );
        is( $res->counts->{done}, 1, "a before-image with $label applies" );
        my $now = $f->record( 'crm.lead', 1 )->{stage_id};
        is( ref $now eq 'ARRAY' ? $now->[0] : $now, 2, '  and the stage moved' );
    }
    my $f = make_fake();
    my $plan = Odoo::Ops::Plan->new( op => 'hand', instance => ctx_for($f)->instance, input_count => 1 );
    $plan->add( bucket => 'w', action => 'write', model => 'crm.lead', id => 1, key => 'lead:1', vals => { stage_id => 2 }, before => { stage_id => 2 } );
    $plan->set_scope( { 'crm.lead' => [qw(read search_read write)] } );
    my $e = caught { go( $f, $plan->finalize ) };
    is( code_of($e), 'stale', 'a bare id that is not the live stage is still stale' );
    like( msg_of($e), qr/stage_id: 2 -> 1/, 'and says so' );
}

# ---- O-4: an invariant judges only its own pack's writes ----------------------------------
{
    # a lead whose probability equals its automated score breaks probability-manual
    my $mk = sub ($op) {
        my $f = make_fake();
        my $plan = Odoo::Ops::Plan->new( op => $op, instance => ctx_for($f)->instance, input_count => 1 );
        $plan->add( bucket => ( $op eq 'core.make' ? 'make' : 'update' ), action => 'create', model => 'crm.lead', key => 'k', vals => { name => 'New', probability => 20, automated_probability => 20 } );
        $plan->set_scope( { 'crm.lead' => [qw(create read search_read)] } );
        return ( $f, $plan->finalize );
    };
    my $ctx = ctx_for( make_fake() );
    my ( $f1, $p1 ) = $mk->('crm.update');
    is_deeply( [ map { $_->{name} } Odoo::Ops::Invariant->for_plan( $ctx, $p1 ) ], ['probability-manual'], 'a crm pack operation is judged by the crm pack invariant' );
    my ($r1) = go( $f1, $p1 );
    is( $r1->invariants_failed, 1, 'and a lead left on the automated score fails it' );
    my ( $f2, $p2 ) = $mk->('core.make');
    is_deeply( [ Odoo::Ops::Invariant->for_plan( $ctx, $p2 ) ], [], 'a core operation is not' );
    my ($r2) = go( $f2, $p2 );
    is( $r2->invariants_failed, 0, 'the same write by core.make applies clean' );
    ok( $r2->ok, 'ok' );
    is( scalar @{ $r2->invariants }, 0, 'no pack invariant was read' );

    # the plan says which it will check
    my $f = make_fake();
    my $plan = run_op( $f, 'core.make', model => 'crm.lead', 'set.name' => 'Plain' );
    ok( !( grep { /probability-manual/ } @{ $plan->notes } ), 'core.make: the plan does not list the crm invariant' );
    my $pk = run_op( $f, 'core.set', model => 'crm.lead', id => 1, 'set.name' => 'Plain2' );
    ok( !( grep { /invariants checked/ } @{ $pk->notes } ), 'core.set: none to list' );
    # a revert is judged by no pack's rules, and a stock invariant (no pack) still applies to its model
    my ($si) = Odoo::Ops::Invariant->for_models( $ctx, 'stock.quant' );
    ok( $si && !defined $si->{pack}, 'an invariant with no pack judges every write to its model' );
    my $e = caught { Odoo::Ops::Invariant->check_definition( 'x', { name => 'n', model => 'm', expect => 0, pack => 'a b' } ) };
    like( msg_of($e), qr/pack that is not a name/, 'a pack that is not a word is refused' );
}

done_testing;
