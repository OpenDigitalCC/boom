use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::DocumentsFixture;

# The documents pack on a fake Odoo 16, 18 and 19 that keeps the state rules of the
# source (t/lib/Odoo/Test/DocumentsFixture.pm): sale.confirm, sale.cancel,
# purchase.confirm, purchase.cancel, account.post, account.cancel, account.draft - every
# transition, every hold, the context that skips the cancel wizard, the number read
# back, the undo by revert, the state note on the revert of a create, the state-field
# hold of core.import, and the refusal of a series with no profile.

my $tmp = tempdir( CLEANUP => 1 );
my $n   = 0;
my $reg = Odoo::Ops::Registry->new;
my $T   = JSON::PP::true;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
mkdir "$tmp/runs";
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub go ($fake, $op, %params) {
    my $plan = run_op( $fake, $op, %params );
    my $dir  = sprintf '%s/runs/%04d-%s', $tmp, ++$n, $op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $res = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    return ( $plan, $res, $dir );
}
sub revert_of ($fake, $dir) {
    my $plan = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    my $rdir = sprintf '%s/runs/%04d-revert', $tmp, ++$n;
    mkdir $rdir;
    $plan->save("$rdir/plan.json");
    return ( $plan, Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $rdir ) );
}
sub hold ($plan, $bucket) { ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub journal ($dir) { my ( undef, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return @$ch }
sub state ($fake, $model, $id) { $fake->record( $model, $id )->{state} }
sub doc ($fake, $model, %v) { $fake->insert( $model, { state => 'draft', partner_id => 7, %v } ) }
sub fresh ($series, %o) {
    my ( $fake, $fx ) = Odoo::Test::DocumentsFixture->fake( series => $series, %o );
    $fake->insert( 'res.partner', { id => 7, name => 'Partner' } );
    return ( $fake, $fx );
}

# --- the seven operations are registered, declared and described -------------------------------------------------------
my @OPS = qw(sale.confirm sale.cancel purchase.confirm purchase.cancel account.post account.cancel account.draft);
{
    my %known = map { $_ => 1 } $reg->names;
    ok( $known{$_}, "$_ is registered" ) for @OPS;
    for my $op (@OPS) {
        my $c = $reg->class_for($op);
        my %b = map { $_->{name} => 1 } @{ $c->buckets };
        my %h = map { $_->{name} => 1 } @{ $c->holds };
        is_deeply( \%b, { transition => 1 }, "$op: one bucket, transition" );
        ok( $h{already} && $h{state} && $h{ambiguous} && $h{'unknown-<model>'}, "$op: holds already, state, ambiguous, unknown-<model>" );
        ok( $c->writes, "$op is a write operation" );
        like( $c->pack, qr/^(?:sale|purchase|account)\z/, "$op: pack " . $c->pack );
    }
    ok( ( grep { $_->{name} eq 'posted' } @{ $reg->class_for('account.cancel')->holds } ), 'account.cancel declares the hold posted' );
    ok( $reg->class_for("$_.cancel")->params->{draft}, "$_.cancel takes draft" ) for qw(sale purchase);
    ok( !$reg->class_for('sale.confirm')->params->{draft}, 'sale.confirm does not' );
}

# --- the profiles and behaviours of 16, 18 and 19 ---------------------------------------------------------------------
for my $series ( 16, 18, 19 ) {
    for my $pack (qw(sale purchase account)) {
        my $p = Odoo::Ops::Profile->load( pack => $pack, series => $series );
        is( $p->series, $series, "$pack profile for $series is its own" );
        ok( !@{ $p->warnings }, '... with no fallback warning' );
        my @verbs = $pack eq 'account' ? qw(post cancel draft) : qw(confirm cancel draft);
        ok( length $p->action($_) && @{ $p->states($_)->{from} } && @{ $p->states($_)->{to} }, "... action and states for $_" ) for @verbs;
    }
    for my $model (qw(sale.order purchase.order account.move)) {
        my $b = Odoo::Ops::Behaviour->load( model => $model, series => $series );
        ok( $b->known && $b->action_driven && !@{ $b->warnings }, "$model $series: a behaviour of its own, state action-driven" );
        is( $b->state_rule->{field}, 'state', '... the state field' );
        ok( $b->unlink_requires && @{ $b->unlink_requires->{state} }, '... and the states Odoo deletes from' );
    }
    is_deeply( Odoo::Ops::Behaviour->load( model => 'sale.order', series => $series )->unlink_requires->{state}, [qw(draft cancel)], "sale.order $series deletes from draft and cancel" );
    is_deeply( Odoo::Ops::Behaviour->load( model => 'purchase.order', series => $series )->unlink_requires->{state}, ['cancel'], "purchase.order $series deletes from cancel only" );
    is_deeply( Odoo::Ops::Behaviour->load( model => 'account.move', series => $series )->unlink_requires->{state}, [qw(draft cancel)], "account.move $series deletes from draft and cancel" );
}
is_deeply( Odoo::Ops::Profile->load( pack => 'sale', series => 19 )->states('cancel')->{refuses_locked}, 1, '19: sale.cancel refuses a locked order (the profile says so)' );

for my $series ( 16, 18, 19 ) {
    note "=== series $series";
    # --- sale ---------------------------------------------------------------------------------------------------------
    {
        my ( $fake, $fx ) = fresh($series);
        my $so = doc( $fake, 'sale.order', name => 'S00001' );
        my $plan = run_op( $fake, 'sale.confirm', order => $so );
        is_deeply( $plan->buckets, { transition => 1 }, "sale.confirm: one change in bucket transition" );
        my ($c) = @{ $plan->changes };
        is( $c->{action}, 'custom', '... a custom change (the state is never written)' );
        is_deeply( $c->{before}, { state => 'draft' }, '... with the state before' );
        is( $c->{vals}{steps}[0]{method}, 'action_confirm', '... Odoo\'s action' );
        ok( $plan->effects->{'sale.order'} && @{ $plan->effects->{'sale.order'} } >= 1, '... the plan carries the effects of the model' ) or diag explain $plan->effects;
        is( state( $fake, 'sale.order', $so ), 'draft', 'planning wrote nothing' );
        is( $c->{line}, "sale.order $so (S00001): draft -> sale", 'the change carries the transition line' );
        is_deeply( $c->{transition}, { from => 'draft', to => 'sale', model => 'sale.order', id => $so, name => 'S00001' }, 'and the facts behind it' );
        is_deeply( $plan->summary->{lines}, [ $c->{line} ], 'the summary lists it' );
        is( scalar @{ $fx->{log} }, 0, '... and called nothing' );

        is( run_op( $fake, 'sale.confirm', order => 'name=S00001' )->changes->[0]{id}, $so, 'name= finds the order' );
        ok( hold( run_op( $fake, 'sale.confirm', order => 'name=S99999' ), 'unknown-sale.order' ), 'an unknown name is the hold unknown-sale.order' );
        ok( hold( run_op( $fake, 'sale.confirm', order => 424242 ), 'unknown-sale.order' ), '... and an unknown id' );
        doc( $fake, 'sale.order', name => 'S00002' );
        doc( $fake, 'sale.order', name => 'S00002' );
        my $amb = hold( run_op( $fake, 'sale.confirm', order => 'name=S00002' ), 'ambiguous' );
        ok( $amb && $amb->{reason} =~ /matches 2 records/, 'a name that matches two orders is the hold ambiguous' );
        my $e = caught { run_op( $fake, 'sale.confirm', order => 'S00001' ) };
        ok( $e && $e->kind eq 'usage', 'a parameter that is neither an id nor name= is a usage error' );

        my ( undef, $res, $dir ) = go( $fake, 'sale.confirm', order => $so );
        ok( $res->ok && $res->verified == 1, 'applied and verified' );
        is( state( $fake, 'sale.order', $so ), 'sale', '... state sale' );
        is_deeply( $fx->{log}, ["sale.order.action_confirm($so)"], '... through action_confirm alone' );
        my ($j) = grep { ( $_->{action} // '' ) eq 'custom' } journal($dir);
        is( $j->{returned}{state}, 'sale', 'the journal records the state read back' );
        ok( hold( run_op( $fake, 'sale.confirm', order => $so ), 'already' ), 'confirming a confirmed order holds already' );

        my ( $rp, $rres ) = revert_of( $fake, $dir );
        ok( $rres->ok, 'the revert applies' ) or diag explain $rp->summary;
        is( state( $fake, 'sale.order', $so ), 'draft', '... the order is a draft again' );
        is( join( ',', map { s/^sale\.order\.//r =~ s/\(.*//r } @{ $fx->{log} } ), 'action_confirm,action_cancel,action_draft', '... by action_cancel then action_draft' );
        like( $fx->{log}[1], qr/disable_cancel_warning=1/, '... the cancel carries the context that skips the wizard' );

        # cancel: the wizard context makes the cancel take effect on a confirmed order
        go( $fake, 'sale.confirm', order => $so );
        @{ $fx->{log} } = ();
        my ( $cp, $cres, $cdir ) = go( $fake, 'sale.cancel', order => $so );
        ok( $cres->ok && $cres->verified == 1, 'sale.cancel on a confirmed order applied and verified' );
        is( state( $fake, 'sale.order', $so ), 'cancel', '... state cancel (the wizard did not swallow it)' );
        like( $fx->{log}[0], qr/disable_cancel_warning=1/, '... the context was sent' );
        ok( hold( run_op( $fake, 'sale.cancel', order => $so ), 'already' ), 'cancelling a cancelled order holds already' );
        my $h = hold( run_op( $fake, 'sale.confirm', order => $so ), 'state' );
        like( $h->{reason}, qr/^sale\.order $so \(S00001\) is in state cancel; sale\.confirm works from draft, sent: oom-ops run sale\.cancel --set order=$so --set draft=1/, 'confirming a cancelled order holds state, naming the state and the operation' );
        my ( undef, $rc ) = revert_of( $fake, $cdir );
        ok( $rc->ok, 'the revert of the cancel applies' );
        is( state( $fake, 'sale.order', $so ), 'draft', '... back to draft' );

        # draft=1
        go( $fake, 'sale.confirm', order => $so );
        my $dp = run_op( $fake, 'sale.cancel', order => $so, draft => 1 );
        is( scalar @{ $dp->changes }, 1, 'draft=1 is still one change' );
        is( join( ',', map { $_->{method} } @{ $dp->changes->[0]{vals}{steps} } ), 'action_cancel,action_draft', '... cancel then draft' );
        my ( undef, $dres, $ddir ) = go( $fake, 'sale.cancel', order => $so, draft => 1 );
        ok( $dres->ok && $dres->verified == 1, '... applied and verified' );
        is( state( $fake, 'sale.order', $so ), 'draft', '... the order is editable again' );
        ok( hold( run_op( $fake, 'sale.cancel', order => $so, draft => 1 ), 'already' ), 'draft=1 on a draft holds already' );
        my ( $rp2, undef ) = revert_of_hold( $fake, $ddir );
        ok( hold( $rp2, 'irreversible' ), 'cancel then draft has no undo: the revert holds irreversible' );
        go( $fake, 'sale.cancel', order => $so );
        my $back = run_op( $fake, 'sale.cancel', order => $so, draft => 1 );
        is( join( ',', map { $_->{method} } @{ $back->changes->[0]{vals}{steps} } ), 'action_draft', 'draft=1 on a cancelled order is action_draft alone' );

        # states Odoo does not cancel from
        my $done = doc( $fake, 'sale.order', name => 'S00009', state => 'done' );
        $h = hold( run_op( $fake, 'sale.cancel', order => $done ), 'state' );
        ok( $h && $h->{reason} =~ /is in state done/, 'a locked order (state done) holds state' ) if $series == 16;
        ok( hold( run_op( $fake, 'sale.confirm', order => $done ), 'already' ), 'confirming a done order holds already' ) if $series == 16;
        if ( $series >= 18 ) {
            my $lk = doc( $fake, 'sale.order', name => 'S00010', state => 'sale', locked => 1 );
            my $lh = hold( run_op( $fake, 'sale.cancel', order => $lk ), 'state' );
            ok( $lh && $lh->{reason} =~ /is locked/, "$series: a locked order holds state before Odoo is asked" ) or diag explain $lh;
        }

        # an order that locks on confirmation ends in done (16) and is verified; 18 and 19 set the flag and stay sale
        if ( $series == 16 ) {
            $fx->{lock_on_confirm} = 1;
            my $o2 = doc( $fake, 'sale.order', name => 'S00011' );
            my ( undef, $r2 ) = go( $fake, 'sale.confirm', order => $o2 );
            is( state( $fake, 'sale.order', $o2 ), 'done', 'a company that locks on confirmation ends the order in done' );
            ok( $r2->ok && $r2->verified == 1, '... and that is verified' );
            $fx->{lock_on_confirm} = 0;
        }

        if ( $series >= 18 ) {
            $fx->{lock_on_confirm} = 1;
            my $o2 = doc( $fake, 'sale.order', name => 'S00013' );
            my ( undef, $r2 ) = go( $fake, 'sale.confirm', order => $o2 );
            is( state( $fake, 'sale.order', $o2 ), 'sale', "Odoo $series: a company that locks on confirmation leaves the state sale and sets the flag" );
            ok( $fake->record( 'sale.order', $o2 )->{locked} && $r2->ok && $r2->verified == 1, '... verified' );
            ok( hold( run_op( $fake, 'sale.cancel', order => $o2 ), 'state' ), '... and the next cancel holds state (locked)' );
            $fx->{lock_on_confirm} = 0;
        }

        # without the context the fake behaves like Odoo: the wizard swallows the cancel, and the change would not verify
        my $o3 = doc( $fake, 'sale.order', name => 'S00012', state => 'sale' );
        my $plan3 = run_op( $fake, 'sale.cancel', order => $o3 );
        delete $plan3->changes->[0]{vals}{steps}[0]{context};
        my $cx   = ctx_for($fake);
        my $res3 = $cx->guard->with_scope( { 'sale.order' => [qw(read action_cancel)] }, 'test', sub {
            return Odoo::Ops::Registry->new->class_for('sale.cancel')->apply_custom( $cx->client, $plan3->changes->[0] ) } );
        ok( !$res3->{after}, 'fixture: without disable_cancel_warning the wizard is returned and the change does not verify' ) if $series < 19;
    }

    # --- purchase -----------------------------------------------------------------------------------------------------
    {
        my ( $fake, $fx ) = fresh($series);
        my $po = doc( $fake, 'purchase.order', name => 'P00001' );
        my $plan = run_op( $fake, 'purchase.confirm', order => $po );
        is_deeply( $plan->buckets, { transition => 1 }, 'purchase.confirm: one change in bucket transition' );
        ok( $plan->effects->{'purchase.order'} && @{ $plan->effects->{'purchase.order'} }, '... with the effects of the model' );
        my ( undef, $res, $dir ) = go( $fake, 'purchase.confirm', order => "name=P00001" );
        ok( $res->ok && $res->verified == 1, 'applied and verified' );
        is( state( $fake, 'purchase.order', $po ), 'purchase', '... state purchase' );
        ok( hold( run_op( $fake, 'purchase.confirm', order => $po ), 'already' ), 'confirming a confirmed order holds already' );
        my ( $rp, $rres ) = revert_of( $fake, $dir );
        ok( $rres->ok, 'the revert applies' ) or diag explain $rp->summary;
        is( state( $fake, 'purchase.order', $po ), 'draft', '... a draft again' );
        is( join( ',', map { s/^purchase\.order\.//r =~ s/\(.*//r } @{ $fx->{log} } ), 'button_confirm,button_cancel,button_draft', '... by button_cancel then button_draft' );

        go( $fake, 'purchase.confirm', order => $po );
        my ( undef, $cres, $cdir ) = go( $fake, 'purchase.cancel', order => $po );
        ok( $cres->ok && $cres->verified == 1, 'purchase.cancel applied and verified' );
        is( state( $fake, 'purchase.order', $po ), 'cancel', '... state cancel' );
        my $h = hold( run_op( $fake, 'purchase.confirm', order => $po ), 'state' );
        like( $h->{reason}, qr/is in state cancel; purchase\.confirm works from draft, sent: oom-ops run purchase\.cancel --set order=$po --set draft=1/, 'a cancelled order cannot be confirmed: state hold naming purchase.cancel' );
        my ( undef, $dres ) = go( $fake, 'purchase.cancel', order => $po, draft => 1 );
        ok( $dres->ok, 'purchase.cancel draft=1 on a cancelled order applies' );
        is( state( $fake, 'purchase.order', $po ), 'draft', '... draft' );
        my $stale = caught { revert_of( $fake, $cdir ) };
        like( "$stale", qr/plan is stale: .*purchase\.order $po: state: cancel -> draft/, 'the revert of a cancel after the order moved on is refused as stale, not applied' );

        # double validation: Odoo leaves the order in to approve and the change does not verify
        $fx->{double_validation} = 1;
        my $p2 = doc( $fake, 'purchase.order', name => 'P00002' );
        my ( undef, $r2, $d2 ) = go( $fake, 'purchase.confirm', order => $p2 );
        is( state( $fake, 'purchase.order', $p2 ), 'to approve', 'double validation: the order is in to approve' );
        is( $r2->not_verified, 1, '... the change is reported unverified' );
        my ($j) = grep { ( $_->{action} // '' ) eq 'custom' } journal($d2);
        is( $j->{returned}{state}, 'to approve', '... with the state it reached' );
        my $ah = hold( run_op( $fake, 'purchase.confirm', order => $p2 ), 'state' );
        like( $ah->{reason}, qr/in state to approve.*waits for an approver/, 'confirming it again holds state, saying it waits for approval' );
        my ( $rp2, undef ) = revert_of_hold( $fake, $d2 );
        ok( hold( $rp2, 'irreversible' ), 'an unverified change has nothing to take back: the revert holds irreversible' );
        my ( undef, $c2 ) = go( $fake, 'purchase.cancel', order => $p2 );
        is( state( $fake, 'purchase.order', $p2 ), 'cancel', 'a to approve order cancels' );
        $fx->{double_validation} = 0;

        # a live bill blocks the cancel: Odoo says no, the change fails and names it
        $fx->{bill_state} = 'posted';
        my $p3 = doc( $fake, 'purchase.order', name => 'P00003', state => 'purchase' );
        my ( undef, $r3 ) = go( $fake, 'purchase.cancel', order => $p3 );
        ok( !$r3->ok && $r3->counts->{failed} == 1, 'a bill that is not draft or cancelled stops the cancel: the change fails' );
        is( state( $fake, 'purchase.order', $p3 ), 'purchase', '... the order is as it was' );
        $fx->{bill_state} = undef;

        if ( $series == 19 ) {
            my $lk = doc( $fake, 'purchase.order', name => 'P00004', state => 'purchase', locked => 1 );
            my $lh = hold( run_op( $fake, 'purchase.cancel', order => $lk ), 'state' );
            ok( $lh && $lh->{reason} =~ /is locked/, '19: a locked purchase order holds state' );
        }
    }

    # --- account ------------------------------------------------------------------------------------------------------
    {
        my ( $fake, $fx ) = fresh($series);
        my $mv = doc( $fake, 'account.move', name => '', move_type => 'out_invoice' );
        my $plan = run_op( $fake, 'account.post', move => $mv );
        is_deeply( $plan->buckets, { transition => 1 }, 'account.post: one change in bucket transition' );
        ok( ( grep { /number/ } @{ $plan->notes } ), '... a note says the number is read back' ) or diag explain $plan->notes;
        ok( $plan->effects->{'account.move'} && @{ $plan->effects->{'account.move'} }, '... with the effects of the model' );
        ok( hold( run_op( $fake, 'account.draft', move => $mv ), 'already' ), 'account.draft on a draft holds already' );
        my ( undef, $res, $dir ) = go( $fake, 'account.post', move => $mv );
        ok( $res->ok && $res->verified == 1, 'applied and verified' );
        is( state( $fake, 'account.move', $mv ), 'posted', '... posted' );
        my $num = $fake->record( 'account.move', $mv )->{name};
        like( $num, qr{^INV/2026/\d+\z}, "... the number is $num" );
        my ($j) = grep { ( $_->{action} // '' ) eq 'custom' } journal($dir);
        is( $j->{returned}{name}, $num, '... and the journal records it' );
        ok( hold( run_op( $fake, 'account.post', move => $mv ), 'already' ), 'posting a posted move holds already' );
        my $h = hold( run_op( $fake, 'account.cancel', move => $mv ), 'posted' );
        like( $h->{reason}, qr/is in state posted; account\.cancel works from draft: oom-ops run account\.draft --set move=$mv first/, 'cancelling a posted move holds posted, naming account.draft' );

        my ( $rp, $rres ) = revert_of( $fake, $dir );
        ok( $rres->ok, 'the revert of the post applies' ) or diag explain $rp->summary;
        is( state( $fake, 'account.move', $mv ), 'draft', '... draft' );
        is( $fake->record( 'account.move', $mv )->{name}, $num, '... the number stays consumed' );
        like( ( grep { ( $_->{bucket} // '' ) eq 'undo-state' } @{ $rp->changes } )[0]{vals}{steps}[0]{method}, qr/^button_draft\z/, '... by button_draft' );

        go( $fake, 'account.post', move => $mv );
        my ( $dp, $dres, $ddir ) = go( $fake, 'account.draft', move => $mv );
        ok( $dres->ok && $dres->verified == 1, 'account.draft on a posted move applied and verified' );
        is( state( $fake, 'account.move', $mv ), 'draft', '... draft' );
        is( $fake->record( 'account.move', $mv )->{name}, $num, '... number kept' );
        my ( undef, $rd ) = revert_of( $fake, $ddir );
        ok( $rd->ok, 'the revert of account.draft applies' );
        is( state( $fake, 'account.move', $mv ), 'posted', '... posts it again' );
        is( $fake->record( 'account.move', $mv )->{name}, $num, '... under the same number' );

        go( $fake, 'account.draft', move => $mv );
        my ( undef, $cres, $cdir ) = go( $fake, 'account.cancel', move => $mv );
        ok( $cres->ok && $cres->verified == 1, 'account.cancel on a draft applied and verified' );
        is( state( $fake, 'account.move', $mv ), 'cancel', '... cancel' );
        ok( hold( run_op( $fake, 'account.cancel', move => $mv ), 'already' ), 'cancelling a cancelled move holds already' );
        $h = hold( run_op( $fake, 'account.post', move => $mv ), 'state' );
        like( $h->{reason}, qr/is in state cancel; account\.post works from draft: oom-ops run account\.draft/, 'posting a cancelled move holds state, naming account.draft' );
        my ( undef, $rc ) = revert_of( $fake, $cdir );
        is( state( $fake, 'account.move', $mv ), 'draft', 'the revert of the cancel returns the move to draft' );
        go( $fake, 'account.cancel', move => $mv );
        my ( undef, $fd, $fdir ) = go( $fake, 'account.draft', move => $mv );
        is( state( $fake, 'account.move', $mv ), 'draft', 'account.draft from cancel: draft' );
        revert_of( $fake, $fdir );
        is( state( $fake, 'account.move', $mv ), 'cancel', '... and its revert cancels it again' );

        $fx->{strict_journal} = 1;
        my $sm = doc( $fake, 'account.move', name => 'INV/STRICT', state => 'posted' );
        my ( undef, $sr ) = go( $fake, 'account.draft', move => $sm );
        ok( !$sr->ok && $sr->counts->{failed} == 1, 'a strict journal: Odoo refuses button_draft and the change fails' );
        is( state( $fake, 'account.move', $sm ), 'posted', '... the move is as it was' );
    }

    # --- the revert states the record's state, plans the delete, and Odoo refuses at apply -------------------------------
    {
        my ( $fake, $fx ) = fresh($series);
        my ( $ip, $ires, $idir ) = go( $fake, 'core.import', model => 'purchase.order', key => ['partner_ref'], lookup => { partner_id => 'id' },
            records => [ { partner_ref => 'REF-1', partner_id => 7 } ] );
        ok( $ires->ok, 'core.import created a purchase order' );
        my $po = $fake->all_ids('purchase.order')->[0];
        my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$idir/journal.jsonl" );
        my $notes = join "\n", @{ $rev->to_hash->{notes} };
        ok( !hold( $rev, 'state' ) && ( grep { $_->{action} eq 'unlink' } @{ $rev->changes } ), 'a draft purchase order: the delete is planned' ) or diag explain $rev->buckets;
        like( $notes, qr/^purchase\.order $po is in state draft; Odoo deletes an order only from cancel; state operations for purchase\.order: purchase\.confirm, purchase\.cancel$/m, '... and the plan states the state and the operations the pack has' );

        go( $fake, 'purchase.confirm', order => $po );
        $rev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$idir/journal.jsonl" );
        like( join( "\n", @{ $rev->to_hash->{notes} } ), qr/purchase\.order $po is in state purchase; Odoo deletes an order only from cancel/, 'confirmed: the note names purchase' );
        ok( ( grep { $_->{action} eq 'unlink' } @{ $rev->changes } ), '... and the delete is still planned' );

        # Odoo refuses the delete: the run reads failed, purchase.cancel, then resume finishes it
        $fake->{fail}{'purchase.order.unlink'} = Odoo::Error->new( kind => 'fault', message => 'You can not delete a purchase order that is not cancelled.' );
        my $rdir = sprintf '%s/runs/%04d-revert', $tmp, ++$n;
        mkdir $rdir;
        $rev->save("$rdir/plan.json");
        my $rr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $rev, dir => $rdir );
        ok( !$rr->ok, 'Odoo refuses the delete at apply' );
        delete $fake->{fail}{'purchase.order.unlink'};
        go( $fake, 'purchase.cancel', order => $po );
        my $resume = Odoo::Ops::Runner->resume_plan( ctx_for($fake), $rr->to_hash->{journal} );
        my $xdir = sprintf '%s/runs/%04d-resume', $tmp, ++$n;
        mkdir $xdir;
        my $xr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $resume, dir => $xdir );
        ok( $xr->ok, 'after purchase.cancel, resume finishes the revert' );
        is( scalar @{ $fake->all_ids('purchase.order') }, 0, '... the order is gone' );

        # a sale order may be deleted from draft too
        my ( undef, $sres, $sdir ) = go( $fake, 'core.import', model => 'sale.order', key => ['name'], lookup => { partner_id => 'id' },
            records => [ { name => 'S-IMP-1', partner_id => 7 } ] );
        ok( $sres->ok, 'core.import created a sale order' );
        my $rs = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$sdir/journal.jsonl" );
        unlike( join( "\n", @{ $rs->to_hash->{notes} } ), qr/Odoo deletes an order only/, 'a draft sale order: no state note (Odoo deletes it from draft)' );
        my $so = $fake->all_ids('sale.order')->[0];
        go( $fake, 'sale.confirm', order => $so );
        $rs = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$sdir/journal.jsonl" );
        like( join( "\n", @{ $rs->to_hash->{notes} } ), qr/^sale\.order $so is in state sale; Odoo deletes an order only from draft or cancel; state operations for sale\.order: sale\.confirm, sale\.cancel$/m, 'a confirmed sale order: the note names the state and the operations' );
    }

    # --- the import hold ----------------------------------------------------------------------------------------------
    {
        my ( $fake, $fx ) = fresh($series);
        my %ops = ( 'sale.order' => 'sale.confirm', 'purchase.order' => 'purchase.confirm', 'account.move' => 'account.post' );
        for my $model ( sort keys %ops ) {
            my $plan = run_op( $fake, 'core.import', model => $model, key => ['name'], records => [ { name => 'X-1', state => 'posted' }, { name => 'X-2' } ] );
            is_deeply( $plan->buckets, { 'state-field' => 1, create => 1 }, "core.import $model: the row that sets state is held, the other created" );
            my $h = hold( $plan, 'state-field' );
            like( $h->{reason}, qr/\Q$model\E state is changed through Odoo's own action, never written: .*oom-ops run \Q$ops{$model}\E/, "... naming $ops{$model}" ) or diag $h->{reason};
            is( scalar @{ $fake->all_ids($model) }, 0, '... and nothing was written' );
        }
    }
}

# --- a series with no profile of its own is refused by name ---------------------------------------------------------------
for my $other ( 17, 20 ) {
    my ( $fake, $fx ) = fresh($other);
    for my $op (@OPS) {
        my $e = caught { run_op( $fake, $op, ( $op =~ /^account/ ? ( move => 1 ) : ( order => 1 ) ) ) };
        ok( $e && $e->kind eq 'refused' && $e->code eq 'series' && $e->message =~ /\Q$op\E is not probed on Odoo $other/, "$op: $other is refused by name (series)" ) or diag "$e";
    }
}

# --- a profile that does not match the server is refused (profile) ------------------------------------------------------
{
    my ( $fake, $fx ) = fresh(16);
    delete $fake->{fields}{'sale.order'}{partner_id};
    my $so = doc( $fake, 'sale.order', name => 'S1' );
    my $e = caught { run_op( $fake, 'sale.confirm', order => $so ) };
    ok( $e && $e->kind eq 'refused' && $e->code eq 'profile' && $e->message =~ /order\.partner/, 'a profile field the server lacks is refused, named (profile)' ) or diag "$e";
}

# --- the scope: an operation reaches only its own pack's methods ------------------------------------------------------------
{
    my ( $fake, $fx ) = fresh(16);
    my $so = doc( $fake, 'sale.order', name => 'S1' );
    my $plan = run_op( $fake, 'sale.confirm', order => $so );
    is_deeply( $plan->scope->{'sale.order'}, [qw(action_cancel action_confirm action_draft read search_read)], 'sale.confirm declares read, search_read and the three actions (its undo needs them)' );
    my $pp = run_op( $fake, 'account.post', move => doc( $fake, 'account.move', name => '' ) );
    is_deeply( $pp->scope->{'account.move'}, [qw(action_post button_draft read search_read)], 'account.post: read, search_read, action_post and button_draft (its undo)' );
}

sub revert_of_hold ($fake, $dir) {
    my $plan = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    return ( $plan, undef );
}

done_testing;
