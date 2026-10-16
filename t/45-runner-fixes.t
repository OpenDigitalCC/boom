use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# docs/specs/runner-fixes.md: unique_by matches exactly (a LIKE wildcard in
# an address is not a wildcard), a held revert is not a revert, an undo of
# a record that moved on is held with the fields named, and an undo of a
# record others point at says so.

my $T   = JSON::PP::true;
my $tmp = tempdir( CLEANUP => 1 );
my $runs_dir = "$tmp/runs";
mkdir $runs_dir;

sub char ()      { { type => 'char', store => 1 } }
sub m2o ($rel)   { { type => 'many2one', relation => $rel, store => 1 } }
sub m2m ($rel)   { { type => 'many2many', relation => $rel, store => 1 } }
sub make_fake () {
    my $fake = Odoo::Test::FakeOdoo->new(
        series => 16,
        fields => {
            'res.partner'          => { name => char, email => char, active => { type => 'boolean' }, category_id => m2m('res.partner.category'), state => char },
            'res.partner.category' => { name => char, active => { type => 'boolean' } },
            'crm.lead'             => { name => char, partner_id => m2o('res.partner') },
            'x.keeper'             => { name => char, partner_id => m2o('res.partner') },    # ondelete restrict
            'x.child'              => { name => char, partner_id => m2o('res.partner') },    # ondelete cascade
            'x.trace'              => { model => char, res_id => { type => 'many2one_reference', store => 1 } },
            'mail.message'         => { model => char, res_id => { type => 'many2one_reference', store => 1 } },
            'ir.model.fields'      => { model => char, name => char, ttype => char, relation => char, on_delete => char, store => { type => 'boolean' } },
        },
    );
    my @ref = (
        [ 'res.partner',  'category_id', 'many2many', 'res.partner.category', '' ],
        [ 'crm.lead',     'partner_id',  'many2one',  'res.partner',          'set null' ],
        [ 'x.keeper',     'partner_id',  'many2one',  'res.partner',          'restrict' ],
        [ 'x.child',      'partner_id',  'many2one',  'res.partner',          'cascade' ],
        [ 'x.trace',      'res_id',      'many2one_reference', '',            '' ],
        [ 'mail.message', 'res_id',      'many2one_reference', '',            '' ],
        [ 'x.secret',     'partner_id',  'many2one',  'res.partner',          'set null' ],    # a model this user cannot read
    );
    $fake->insert( 'ir.model.fields', { model => $_->[0], name => $_->[1], ttype => $_->[2], relation => $_->[3], on_delete => $_->[4], store => $T } ) for @ref;
    return $fake;
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs_dir, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my %SCOPE = map { $_ => [qw(create read write unlink search_read send_it)] } qw(res.partner res.partner.category crm.lead x.keeper x.child);
my $stamp = 0;
sub new_plan ($fake, $n, $op = 't.runner') { Odoo::Ops::Plan->new( op => $op, instance => ctx_for($fake)->instance, input_count => $n, scope => {%SCOPE} ) }
# plan saved and indexed in the runs dir as oom-ops leaves it; returns the dir
sub run_dir ($plan, %o) {
    my $dir = sprintf '%s/2026101%d%05d-%s', $runs_dir, 5, ++$stamp, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, %o );
    return $dir;
}
sub apply ($fake, $plan, %o) {
    my $dir = run_dir( $plan, %o );
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return ( $r, $dir );
}
sub revert ($fake, $r) { Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} ) }
sub caught ($code) { my $ok = eval { $code->(); 1 }; return $ok ? undef : $@ }
sub run_state ($dir) { Odoo::Ops::Runs->new( dir => $runs_dir )->get( File::Spec->abs2rel( $dir, $runs_dir ) ) }
sub partner_add ($plan, $key, %v) { $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => $key, vals => { name => $key, %v } ) }

# --- unique_by: exact, and folded without wildcards -----------------------------------------
{
    my $fake = make_fake();
    $fake->insert( 'res.partner', { name => 'lookalike', email => 'firstXlast@x.com', active => 1 } );
    $fake->insert( 'res.partner', { name => 'Mixed',     email => 'Case_Mix@X.com',  active => 1 } );
    $fake->insert( 'res.partner', { name => 'alice',     active => 1 } );
    my $plan = new_plan( $fake, 5 );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'u', vals => { name => 'U', email => 'first_last@x.com' }, unique_by => { field => 'email', fold => 1 } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'pc', vals => { name => 'PC', email => 'a%c@x.com' }, unique_by => { field => 'email', fold => 1 } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'm', vals => { name => 'M', email => 'case_mix@x.com' }, unique_by => { field => 'email', fold => 1 } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'a', vals => { name => 'Alice' }, unique_by => 'name' );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'a2', vals => { name => 'alice' }, unique_by => 'name' );
    $plan->finalize;
    my ($r) = apply( $fake, $plan );
    ok( $r->ok, 'applied' );
    my ( undef, $j ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} );
    my %o = map { $_->{key} => $_->{outcome} } @$j;
    is_deeply( \%o, { u => 'done', pc => 'done', m => 'skipped', a => 'done', a2 => 'skipped' },
        'an underscore or percent is not a wildcard; case still folds where asked; a plain unique_by is exact' ) or diag explain \%o;
    my $ilike = join ' ', map { $_->[7][0][0][2] } grep { $_->[1] eq 'execute_kw' && $_->[6] eq 'search_read' && ref $_->[7][0][0] eq 'ARRAY' && $_->[7][0][0][1] =~ /ilike/ } @{ $fake->calls };
    like( $ilike, qr/first\\_last\@x\.com/, 'the folded value is sent with the underscore escaped' );
    like( $ilike, qr/a\\%c\@x\.com/,        'and the percent' );

    # the same through a batch
    my $f2 = make_fake();
    $f2->insert( 'res.partner', { name => 'lookalike', email => 'firstXlast@x.com', active => 1 } );
    $f2->insert( 'res.partner', { name => 'twin', email => 'Two_@X.com', active => 1 } );
    my $bp = new_plan( $f2, 3 );
    $bp->add( bucket => 'create', action => 'create', model => 'res.partner', key => "b$_->[0]", vals => { name => "B$_->[0]", email => $_->[1] }, unique_by => { field => 'email', fold => 1 } )
        for [ 1, 'first_last@x.com' ], [ 2, 'two_@x.com' ], [ 3, 'three@x.com' ];
    $bp->finalize;
    my $dir = run_dir($bp);
    my $br = Odoo::Ops::Runner->apply( ctx_for( $f2, allow_writes => 1, approval => 'none' ), $bp, dir => $dir, batch => 5 );
    is_deeply( [ @{ $br->counts }{qw(done skipped)} ], [ 2, 1 ], 'batch path: the lookalike is not reused, the folded twin is' ) or diag explain $br->counts;
}

# --- changed-since, and the stale refusal names the fields -------------------------------------
{
    my $fake = make_fake();
    my $keep = $fake->insert( 'res.partner', { name => 'old', active => 1 } );
    my $plan = new_plan( $fake, 3 );
    partner_add( $plan, 'p1' );
    partner_add( $plan, 'p2' );
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $keep, key => 'w', vals => { name => 'new' }, before => { name => 'old' } );
    $plan->finalize;
    my ($r) = apply( $fake, $plan );
    my ($p1) = grep { ( $_->{name} // '' ) eq 'p1' } values %{ $fake->{data}{'res.partner'} };
    $p1->{state} = 'x';    # not a compared field: only fields the journal holds are compared
    $fake->record( 'res.partner', $keep )->{name} = 'someone else';
    $fake->record( 'res.partner', $p1->{id} )->{name} = 'p1 renamed';
    my $undo = revert( $fake, $r );
    is_deeply( $undo->buckets, { 'changed-since' => 2, 'undo-create' => 1 }, 'the create that was renamed and the write that was overwritten are held; the untouched create is undone' ) or diag explain $undo->buckets;
    my %by = map { $_->{undoes} => $_ } @{ $undo->changes };
    my @hold = grep { $_->{action} eq 'hold' } @{ $undo->changes };
    like( ( grep { $_->{model} eq 'res.partner' && $_->{id} == $p1->{id} } @hold )[0]{reason}, qr/name: p1 -> p1 renamed/, 'the differing field is named, was -> now' );
    like( ( grep { $_->{id} == $keep } @hold )[0]{reason}, qr/name: new -> someone else/, 'for a write too' );
    like( $hold[0]{reason}, qr/A create is undone only while the record is as it was made; a write only while the fields it set are as it left them/, 'and the rule is stated' );
    ok( ( grep { /^compared before undoing: .*not .*write_date/ } @{ $undo->to_hash->{notes} } ), 'the note names the comparison set' );

    # the gap between plan and apply: still refused, naming fields and a fix
    my $f2 = make_fake();
    my $pl = new_plan( $f2, 1 );
    partner_add( $pl, 'q1' );
    $pl->finalize;
    my ($r2) = apply( $f2, $pl );
    my $rv = revert( $f2, $r2 );
    is_deeply( $rv->buckets, { 'undo-create' => 1 }, 'planned as an undo while the record is as made' );
    my $q1 = ( values %{ $f2->{data}{'res.partner'} } )[0];
    $q1->{name} = 'edited in the gap';
    my $err = caught( sub { apply( $f2, $rv ) } );
    ok( $err && $err->code eq 'stale', 'apply refuses stale' );
    like( $err->message, qr/change\(s\) 1 \(res\.partner \d+: name: q1 -> edited in the gap\)/, 'naming the change and the differing field' );
    like( $err->fix, qr/changed-since/, 'with a fix line' );
}

# --- inbound references -----------------------------------------------------------------------
{
    my $fake = make_fake();
    # a transient model (a wizard), a model that faults for another reason, and ir.model to say which is transient
    $fake->{fields}{'ir.model'}  = { model => char, transient => { type => 'boolean' } };
    $fake->{fields}{'x.wizard'}  = { name => char, partner_id => m2o('res.partner') };
    $fake->{fields}{'x.broken'}  = { name => char, partner_id => m2o('res.partner') };
    $fake->{methods}{'x.broken.search_read'} = sub { Odoo::Error->throw( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' ) };
    # an abstract model (no rule grants anyone, no table) and a real one a group is missing for (a rule exists)
    $fake->{fields}{'ir.model.access'} = { model_id => m2o('ir.model'), name => char };
    $fake->{fields}{$_} = { name => char, partner_id => m2o('res.partner') } for qw(x.abstract x.locked);
    $fake->refuse_model( $_, $_, 'base.group_system' ) for qw(x.abstract x.locked);
    my $locked = $fake->insert( 'ir.model', { model => 'x.locked', transient => JSON::PP::false } );
    $fake->insert( 'ir.model', { model => 'x.abstract', transient => JSON::PP::false } );
    $fake->insert( 'ir.model.access', { model_id => $locked, name => 'x.locked.user' } );
    $fake->insert( 'ir.model.fields', { model => $_, name => 'partner_id', ttype => 'many2one', relation => 'res.partner', on_delete => 'set null', store => $T } ) for qw(x.abstract x.locked);
    $fake->insert( 'ir.model', { model => 'x.wizard', transient => $T } );
    $fake->insert( 'ir.model', { model => 'crm.lead',  transient => JSON::PP::false } );
    $fake->insert( 'ir.model.fields', { model => $_, name => 'partner_id', ttype => 'many2one', relation => 'res.partner', on_delete => 'set null', store => $T } ) for qw(x.wizard x.broken);
    my $plan = new_plan( $fake, 3 );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner.category', key => 'tag', ref => 'tag', vals => { name => 'trade', active => 1 }, support => 1 );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'c1', ref => 'c1', vals => { name => 'c1', category_id => [ [ 6, 0, [ { '$ref' => 'tag' } ] ] ] } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'c2', vals => { name => 'c2' } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'c3', vals => { name => 'c3' } );
    $plan->set_input_count(3);
    $plan->finalize;
    my ($r) = apply( $fake, $plan );
    ok( $r->ok, 'seeded' ) or diag explain $r->counts;
    my %id = map { $_->{name} => $_->{id} } values %{ $fake->{data}{'res.partner'} };
    my ($tag) = @{ $fake->all_ids('res.partner.category') };
    # others since: a partner not made by the run holds the tag, a lead and a trace point at c1, a message at c3 (noise)
    my $other = $fake->insert( 'res.partner', { name => 'other', active => 1, category_id => [$tag] } );
    $fake->insert( 'crm.lead',  { name => 'l1', partner_id => $id{c1} } );
    $fake->insert( 'crm.lead',  { name => 'l2', partner_id => $id{c1} } );
    $fake->insert( 'x.trace',   { model => 'res.partner', res_id => $id{c1} } );
    $fake->insert( 'x.trace',   { model => 'other.thing', res_id => $id{c1} } );    # same number, other model: not ours
    $fake->insert( 'mail.message', { model => 'res.partner', res_id => $id{c3} } );
    $fake->insert( 'x.child',   { name => 'kid', partner_id => $id{c2} } );
    my $undo = revert( $fake, $r );
    my %c = map { ( $_->{model} eq 'res.partner.category' ? 'tag' : $_->{model} eq 'res.partner' ? "p$_->{id}" : '?' ) => $_ } @{ $undo->changes };
    my $c1 = $c{"p$id{c1}"};
    my @e = map { $_->{effect} } @{ $c1->{effects} // [] };
    is( scalar @e, 2, 'c1 has two kinds of inbound reference' ) or diag explain \@e;
    like( join( "\n", @e ), qr/^2 crm\.lead rows point here \(partner_id\), ondelete set null: they will keep their other values and lose this link$/m, 'the lead rows, with what set null does' );
    like( join( "\n", @e ), qr/^1 x\.trace row point here \(res_id, with model = this model\)/m, 'the trace: the model name is part of the match' );
    my $cat = $c{tag};
    like( join( "\n", map { $_->{effect} } @{ $cat->{effects} } ), qr/^1 res\.partner row link to it through category_id \(many2many\)/m, 'the tag: only the contact the run did not make' );
    is_deeply( [ map { $_->{effect} } @{ $c{"p$id{c3}"}{effects} // [] } ], [], 'a message about a record is not counted (Odoo clears them itself)' );
    my $c2 = $c{"p$id{c2}"};
    is( $c2->{action}, 'unlink', 'a cascade reference is still planned' );
    like( $c2->{effects}[0]{effect}, qr/ondelete cascade: they will be deleted with it/, 'and says what cascades' );
    my $notes = join "\n", @{ $undo->to_hash->{notes} };
    like( $notes, qr/inbound references: \d+ row\(s\) point at 3 record\(s\)/, 'the plan note totals them' );
    like( $notes, qr/inbound references not counted: x\.broken \(UserError\), x\.locked \(access refused\), x\.secret \(access refused\)$/m, 'and names the models that could not be counted, with why' );
    unlike( $notes, qr/x\.abstract/, 'a model no rule grants anyone (abstract, no table) is left out too' );
    unlike( $notes, qr/x\.wizard/, 'a transient model is left out of the walk, not reported as unreadable' );
    # absence is read back: verified, not "verify yourself"
    my ($ur) = apply( $fake, $undo );
    ok( $ur->ok, 'the revert applied' ) or diag explain $ur->counts;
    is( $ur->verified, 4, 'every unlink read back as absent' );
    is( $ur->not_verified, 0, 'none left unverified' );
    is( $fake->record( 'crm.lead', ( @{ $fake->all_ids('crm.lead') } )[0] )->{partner_id}, undef, 'the fake followed set null' );
}

# --- a restrict reference holds the row ---------------------------------------------------------
{
    my $fake = make_fake();
    my $plan = new_plan( $fake, 2 );
    partner_add( $plan, 'held' );
    partner_add( $plan, 'free' );
    $plan->finalize;
    my ($r) = apply( $fake, $plan );
    my ($held) = grep { $_->{name} eq 'held' } values %{ $fake->{data}{'res.partner'} };
    $fake->insert( 'x.keeper', { name => 'keeper', partner_id => $held->{id} } );
    my $undo = revert( $fake, $r );
    is_deeply( $undo->buckets, { referenced => 1, 'undo-create' => 1 }, 'ondelete restrict holds the row as referenced' ) or diag explain $undo->buckets;
    my ($h) = grep { $_->{action} eq 'hold' } @{ $undo->changes };
    like( $h->{reason}, qr/^1 x\.keeper row\(s\) point at res\.partner $held->{id} through partner_id with ondelete restrict, so Odoo would refuse the delete/, 'with the reason a person acts on' );
    like( $h->{effects}[0]{effect}, qr/Odoo will refuse the delete/, 'and the effect' );
}

# --- the registry: a held revert is not a revert --------------------------------------------------
{
    my $fake = make_fake();
    $fake->{methods}{'res.partner.send_it'} = sub { 1 };
    # an original run: one create (undoable) and one call (irreversible)
    sub original ($fake, %o) {
        my $plan = new_plan( $fake, $o{n} );
        partner_add( $plan, "p" . ++$stamp ) if $o{create};
        $plan->add( bucket => 'send', action => 'call', model => 'res.partner', ids => [1], method => 'send_it', key => 'send' ) if $o{call};
        $plan->finalize;
        $fake->insert( 'res.partner', { name => 'target', active => 1 } ) if !%{ $fake->{data}{'res.partner'} // {} };
        return apply( $fake, $plan );
    }
    sub revert_run ($fake, $r, $orig) {
        my $undo = revert( $fake, $r );
        my $dir  = run_dir( $undo, reverts => File::Spec->abs2rel( $orig, $runs_dir ) );
        my $rr   = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $undo, dir => $dir );
        return ( $rr, $dir );
    }

    # all holds: nothing is undone, nothing is claimed
    my ( $r1, $d1 ) = original( $fake, n => 1, call => 1 );
    ok( $r1->ok, 'the original ran' );
    my ( $rr1, $rd1 ) = revert_run( $fake, $r1, $d1 );
    is( $rr1->counts->{held}, 1, 'the revert is one hold' );
    is( run_state($d1)->{state}, 'applied', 'the original stays applied' );
    my $rec1 = run_state($rd1);
    is( $rec1->{outcome}, 'held', 'the revert run records outcome held' );
    like( $rec1->{held}[0]{reason}, qr/method send_it has no inverse/, 'with the reasons' );

    # some applied, some held
    my ( $r2, $d2 ) = original( $fake, n => 2, create => 1, call => 1 );
    my ( $rr2, $rd2 ) = revert_run( $fake, $r2, $d2 );
    is_deeply( [ @{ $rr2->counts }{qw(done held)} ], [ 1, 1 ], 'one undone, one held' );
    is( run_state($d2)->{state}, 'partly-reverted', 'the original is partly-reverted' );
    is( run_state($rd2)->{outcome}, 'partly-reverted', 'and the revert run says so' );
    is( run_state($d2)->{reverted}{by_run}, File::Spec->abs2rel( $rd2, $runs_dir ), 'naming the run that did it' );

    # all applied
    my ( $r3, $d3 ) = original( $fake, n => 1, create => 1 );
    my ( $rr3, $rd3 ) = revert_run( $fake, $r3, $d3 );
    is( run_state($d3)->{state}, 'reverted', 'every change undone: reverted' );
    is( run_state($rd3)->{outcome}, 'reverted', 'revert outcome reverted' );
    ok( !$rec1->{held} || @{ $rec1->{held} } == 1, 'sanity' );
    ok( !run_state($rd3)->{held}, 'no held list when nothing was held' );
}

# primitives-8 item 4: the screens print a held change as "<bucket>: <reason>", so a reason that opens with its own
# bucket and a colon reads twice. Every hold written in the source (a plan's `bucket => 'X', action => 'hold'` and the
# packs' _hold( $plan, 'X', ...) helpers) is read for it; t/99 prints the lines of the holds the suite plans.
{
    my @files = split /\n/, `find lib bin -type f`;
    my ( @doubled, $holds );
    for my $file (@files) {
        open my $fh, '<', $file or next;
        local $/;
        my $src = <$fh>;
        close $fh;
        while ( $src =~ /\bbucket\s*=>\s*['"]([\w-]+)['"]\s*,\s*action\s*=>\s*'hold'(.{0,400}?)\breason\s*=>\s*["']\1:/sg ) { push @doubled, "$file: $1"; $holds++ }
        while ( $src =~ /_hold\(\s*\$\w+\s*,\s*['"]([\w-]+)['"]\s*,\s*[^,]+,\s*["']\1:/g ) { push @doubled, "$file: $1" }
        $holds++ while $src =~ /\baction\s*=>\s*'hold'/g;
    }
    cmp_ok( $holds, '>', 10, 'the scan found the holds in the source' );
    is_deeply( \@doubled, [], 'no hold reason opens with its own bucket name and a colon' );
}


done_testing;
