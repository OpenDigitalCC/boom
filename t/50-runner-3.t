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

# docs/specs/runner-3.md: a line's revert holds on its parent (item 1), a run
# that stopped is failed or partly-applied (2), a resume that finishes a revert
# marks the original (3), a counter Odoo bumps does not make a record stale (4).

my $T   = JSON::PP::true;
my $tmp = tempdir( CLEANUP => 1 );
my $runs_dir = "$tmp/runs";
mkdir $runs_dir;

sub char ()    { { type => 'char', store => 1 } }
sub int_ ()    { { type => 'integer', store => 1 } }
sub m2o ($rel) { { type => 'many2one', relation => $rel, store => 1 } }

my %LINE = (
    'sale.order.line'     => { parent => 'sale.order',     field => 'order_id', noun => 'order', bad => 'sale',     good => 'cancel',
                               words => 'draft or sent or cancel', ops => 'sale.confirm, sale.cancel' },
    'purchase.order.line' => { parent => 'purchase.order', field => 'order_id', noun => 'order', bad => 'purchase', good => 'draft',  via => 'purchase.cancel --set order=%d',
                               words => 'draft or sent or to approve or cancel', ops => 'purchase.confirm, purchase.cancel' },
    'account.move.line'   => { parent => 'account.move',   field => 'move_id',  noun => 'move',  bad => 'posted',   good => 'draft',  via => 'account.draft --set move=%d',
                               words => 'draft or cancel', ops => 'account.post, account.cancel, account.draft' },
);

sub make_fake () {
    my %fields = (
        'res.partner'     => { name => char, customer_rank => int_, supplier_rank => int_, active => { type => 'boolean' } },
        'ir.model.fields' => { model => char, name => char, ttype => char, relation => char, on_delete => char, store => { type => 'boolean' } },
    );
    for my $m ( keys %LINE ) {
        my $l = $LINE{$m};
        $fields{ $l->{parent} } = { name => char, state => char };
        $fields{$m}             = { name => char, $l->{field} => m2o( $l->{parent} ) };
    }
    return Odoo::Test::FakeOdoo->new( series => 16, fields => \%fields );
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs_dir, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my $stamp = 0;
sub new_plan ($fake, $n, $scope, $op = 't.runner3') { Odoo::Ops::Plan->new( op => $op, instance => ctx_for($fake)->instance, input_count => $n, scope => $scope ) }
sub run_dir ($plan, %o) {
    my $dir = sprintf '%s/2026102%d%05d-%s', $runs_dir, 0, ++$stamp, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, %o );
    return $dir;
}
sub apply ($fake, $plan, %o) {
    my $dir = run_dir($plan);
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir, %o );
    return ( $r, $dir );
}
sub revert ($fake, $r) { Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} ) }
sub rec ($dir) { Odoo::Ops::Runs->new( dir => $runs_dir )->get( File::Spec->abs2rel( $dir, $runs_dir ) ) }
sub rel ($dir) { File::Spec->abs2rel( $dir, $runs_dir ) }

# --- item 1: a line's revert states its parent's state and plans the delete ---------------------------
for my $model ( sort keys %LINE ) {
    my $l    = $LINE{$model};
    my $fake = make_fake();
    my $pid  = $fake->insert( $l->{parent}, { name => 'DOC/00005', state => 'draft' } );
    my $plan = new_plan( $fake, 1, { $model => [qw(create read)] } );
    $plan->add( bucket => 'create', action => 'create', model => $model, key => 'line', vals => { name => 'a line', $l->{field} => $pid } );
    $plan->finalize;
    my ($r) = apply( $fake, $plan );
    ok( $r->ok, "$model: the line is made" );
    my ($line) = values %{ $fake->{data}{$model} };

    $fake->record( $l->{parent}, $pid )->{state} = $l->{bad};
    my $undo = revert( $fake, $r );
    is_deeply( $undo->buckets, { 'undo-create' => 1 }, "$model: the delete is planned while its parent is $l->{bad}" ) or diag explain $undo->buckets;
    my $is = $l->{bad} eq 'posted' ? 'posted' : "in state $l->{bad}";
    my ($note) = grep { /^\Q$model\E $line->{id}: / } @{ $undo->to_hash->{notes} };
    is( $note,
        "$model $line->{id}: its $l->{noun} DOC/00005 ($pid) is $is; Odoo deletes a line only from $l->{words}; state operations for $l->{parent}: $l->{ops}",
        "$model: the note names the parent, its state and the state operations the pack has" );

    # Odoo refuses the delete at apply: the run reads failed and resume finishes it
    $fake->{fail}{"$model.unlink"} = Odoo::Error->new( kind => 'fault', message => 'You cannot delete an item linked to a posted entry' );
    my $rd = run_dir($undo);
    my $rr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $undo, dir => $rd );
    ok( !$rr->ok, "$model: Odoo's refusal fails the delete" );
    is( rec($rd)->{state}, 'failed', "$model: the revert run reads failed" );
    delete $fake->{fail}{"$model.unlink"};
    my $resume = Odoo::Ops::Runner->resume_plan( ctx_for($fake), $rr->to_hash->{journal} );
    my $xd = run_dir($resume);
    my $xr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $resume, dir => $xd );
    ok( $xr->ok && !%{ $fake->{data}{$model} }, "$model: resume finishes it" );
}

# --- a state note reads as English: the article follows the noun (primitives-6) ----------------------------
{
    require Odoo::Ops::Behaviour;
    my %seen;
    package Stub::Ctx { sub behaviour ( $s, $m ) { $s->{b}{$m} } }
    for my $file ( sort glob 'behaviours/*/*.yaml' ) {
        my $b = Odoo::Ops::Behaviour->from_file($file);
        my $u = $b->unlink_requires or next;
        my $ctx = bless { b => { $b->model => $b } }, 'Stub::Ctx';
        my $m = $b->model;
        my $text = $b->parent_field
            ? Odoo::Ops::Runner::_state_fact( $ctx, { model => $m, id => 1 },
                { $m => { 1 => { state => 'posted', parent_model => $m, parent_id => 2, parent_name => 'X/1' } } } )
            : Odoo::Ops::Runner::_state_fact( $ctx, { model => $m, id => 1 }, { $m => { 1 => 'posted' } } );
        ok( defined $text, "$file: a state note" ) or next;
        unlike( $text, qr/\ban (?![aeiou])/i, "$file: no 'an' before a consonant: $text" );
        unlike( $text, qr/\ba (?=[aeiou])/i,  "$file: no 'a' before a vowel: $text" );
        like( $text, qr/\b(?:an? $u->{noun}|its $u->{noun})\b/, "$file: the noun is named" ) if length( $u->{noun} // '' );
        $seen{ $u->{noun} // '' }++;
    }
    ok( $seen{move} && $seen{order}, 'both nouns in use were rendered' );
    is( Odoo::Ops::Runner::_with_article('invoice'), 'an invoice', 'an invoice' );
    is( Odoo::Ops::Runner::_with_article('picking'), 'a picking',  'a picking' );
}

# --- item 4: a counter Odoo bumps is not a change ---------------------------------------------------
{
    my $fake = make_fake();
    my $plan = new_plan( $fake, 1, { 'res.partner' => [qw(create read)] } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'p', vals => { name => 'Rank', customer_rank => 0, supplier_rank => 0 } );
    $plan->finalize;
    my ($r) = apply( $fake, $plan );
    my ($p) = values %{ $fake->{data}{'res.partner'} };
    $p->{customer_rank} = 1;    # an invoice was posted
    my $undo = revert( $fake, $r );
    is_deeply( $undo->buckets, { 'undo-create' => 1 }, 'the partner whose customer_rank was bumped is still undone' ) or diag explain $undo->buckets;
    my ($rr) = apply( $fake, $undo );
    ok( $rr->ok, '... and the delete applies (the bump does not make the plan stale)' ) or diag explain $rr->to_hash;
    $fake->insert( 'res.partner', { id => 77, name => 'Other' } );

    my $fake2 = make_fake();
    my $p2 = new_plan( $fake2, 1, { 'res.partner' => [qw(create read)] } );
    $p2->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'p', vals => { name => 'Rank', customer_rank => 0 } );
    $p2->finalize;
    my ($r2) = apply( $fake2, $p2 );
    ( values %{ $fake2->{data}{'res.partner'} } )[0]{name} = 'Renamed by hand';
    is_deeply( revert( $fake2, $r2 )->buckets, { 'changed-since' => 1 }, 'a field a person edits still holds changed-since' );
}

# --- item 2: failed, partly-applied --------------------------------------------------------------------
sub partner_plan ($fake, @rows) {
    my $plan = new_plan( $fake, scalar @rows, { 'res.partner' => [qw(create read write unlink search_read)] } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => $_->[0], vals => { name => $_->[0], %{ $_->[1] // {} } } ) for @rows;
    return $plan->finalize;
}
{
    my $fake = make_fake();
    my ( $r1, $d1 ) = apply( $fake, partner_plan( $fake, [ 'bad', { bogus => 1 } ], ['never'] ) );
    ok( !$r1->ok, 'the first change fails' );
    is( rec($d1)->{state}, 'failed', 'no change applied: failed' );
    my ( $r2, $d2 ) = apply( $fake, partner_plan( $fake, ['good'], [ 'bad2', { bogus => 1 } ] ) );
    is( rec($d2)->{state}, 'partly-applied', 'some applied then one failed: partly-applied' );
    my ( $r3, $d3 ) = apply( $fake, partner_plan( $fake, ['fine'] ) );
    is( rec($d3)->{state}, 'applied', 'every change applied: applied' );
    my $runs = Odoo::Ops::Runs->new( dir => $runs_dir );
    is_deeply( [ sort map { $_->{id} } $runs->list( state => 'failed' ) ], [ rel($d1) ], 'list by state failed' );
    ok( ( grep { $runs->touched($_) } $runs->get( rel($d2) ) ), 'a partly-applied run lists what it touched' );
}

# --- item 3: a resume that finishes a revert marks the original ---------------------------------------
{
    my $fake = make_fake();
    my ( $r, $d ) = apply( $fake, partner_plan( $fake, ['r1'], ['r2'], ['r3'] ) );
    is( rec($d)->{state}, 'applied', 'the original ran' );
    my $undo = revert( $fake, $r );
    my $rd   = run_dir( $undo, reverts => rel($d) );
    # Odoo refuses one delete
    $fake->{fail}{'res.partner.unlink'} = Odoo::Error->new( kind => 'fault', message => 'cannot delete' );
    my $rr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $undo, dir => $rd );
    is( rec($rd)->{state}, 'failed', 'the revert that failed on its first change is failed' );
    is( rec($d)->{state}, 'applied', 'and the original is not marked' );
    delete $fake->{fail}{'res.partner.unlink'};

    my $resume = Odoo::Ops::Runner->resume_plan( ctx_for($fake), $rr->to_hash->{journal} );
    my $xd = run_dir($resume);
    is( rec($xd)->{reverts}, rel($d), 'the resume run names the run it undoes' );
    is( rec($xd)->{resumes}, rel($rd), '... and the run it resumes' );
    Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $resume, dir => $xd );
    is( rec($xd)->{state}, 'applied', 'the resume run ends applied' );
    is( rec($rd)->{state}, 'applied', 'the revert run it finished ends applied' );
    is( rec($d)->{state}, 'reverted', 'the original is reverted, as if the revert had applied at once' );
    ok( !%{ $fake->{data}{'res.partner'} }, 'and everything is gone' );
    my @states = map { $_->{state} } Odoo::Ops::Runs->new( dir => $runs_dir )->list( op => 'revert' );
    ok( !( grep { /failed|partly-applied/ } @states ), 'runs shows no revert left failed' ) or diag "@states";
}
{
    # a held change survives the resume: partly-reverted, as an apply at once would say
    my $fake = make_fake();
    $fake->{methods}{'res.partner.send_it'} = sub { 1 };
    $fake->insert( 'res.partner', { id => 5, name => 'target' } );
    my $plan = new_plan( $fake, 3, { 'res.partner' => [qw(create read write unlink search_read send_it)] } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'a', vals => { name => 'a' } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'b', vals => { name => 'b' } );
    $plan->add( bucket => 'send', action => 'call', model => 'res.partner', ids => [5], method => 'send_it', key => 'send' );
    $plan->finalize;
    my ( $r, $d ) = apply( $fake, $plan );
    my $undo = revert( $fake, $r );
    my $rd   = run_dir( $undo, reverts => rel($d) );
    $fake->{fail}{'res.partner.unlink'} = Odoo::Error->new( kind => 'fault', message => 'cannot delete' );
    my $rr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $undo, dir => $rd );
    delete $fake->{fail}{'res.partner.unlink'};
    my $resume = Odoo::Ops::Runner->resume_plan( ctx_for($fake), $rr->to_hash->{journal} );
    my $xd = run_dir($resume);
    Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $resume, dir => $xd );
    is( rec($d)->{state}, 'partly-reverted', 'the irreversible call stays held: the original is partly-reverted' );
    is( rec($rd)->{state}, 'applied', 'the revert run still ends applied' );
}

# --- item 8: nothing to apply closes -------------------------------------------------------------------
{
    my $fake = make_fake();
    my $plan = new_plan( $fake, 1, {} , 't.nothing' );
    $plan->add( bucket => 'held', action => 'hold', key => 'h', reason => 'needs a person' );
    $plan->finalize;
    my $d = run_dir($plan);
    is( rec($d)->{state}, 'nothing', 'a plan with nothing to apply is recorded nothing' );
    my $runs = Odoo::Ops::Runs->new( dir => $runs_dir );
    ok( !( grep { $_->{id} eq rel($d) } $runs->list ), 'it is not listed by default' );
    ok( ( grep { $_->{id} eq rel($d) } $runs->list( all => 1 ) ), 'it is listed with all' );
    ok( ( grep { $_->{id} eq rel($d) } $runs->list( state => 'nothing' ) ), 'and by state nothing' );
    my $e = eval { $runs->withdraw( rel($d) ); 1 } ? undef : $@;
    is( $e && $e->code, 'state', 'it cannot be withdrawn: it is closed' );
}

# --- a closed run is not applied, resumed or reverted -----------------------------------------------
{
    my $fake = make_fake();
    my ( $r, $d ) = apply( $fake, partner_plan( $fake, ['good'], [ 'bad', { bogus => 1 } ] ) );
    is( rec($d)->{state}, 'partly-applied', 'a run that stopped part way' );
    my $reg = Odoo::Ops::Runs->new( dir => $runs_dir );
    $reg->close_run( rel($d), by => 'tester', reason => 'the rest is not wanted' );
    is( rec($d)->{state}, 'closed', 'closed' );
    is( rec($d)->{closed}{was}, 'partly-applied', '... remembering what it was' );
    for my $verb (qw(resume revert)) {
        my $e = eval { Odoo::Ops::Runner->can("${verb}_plan")->( 'Odoo::Ops::Runner', ctx_for($fake), $r->to_hash->{journal} ); 1 } ? undef : $@;
        is( $e && $e->code, 'closed', "$verb of a closed run is refused: closed" );
        like( $e && $e->message, qr/the rest is not wanted/, '... with the reason' );
    }
    my $again = eval { $reg->close_run( rel($d), by => 'tester', reason => 'x' ); 1 } ? undef : $@;
    is( $again && $again->code, 'state', 'a closed run cannot be closed again' );
}

done_testing;
