use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use lib 't/lib';

use Odoo::Test::StockFixture;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# Revert for custom changes: a handler says how its change is undone
# (undo_custom), and revert_plan asks it. A transfer is undone by the
# opposite transfer; a dispatch, a link and the configure kinds say why they
# are not; reverse=<journal> is the same code behind a parameter.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub revert ($fake, $journal) { Odoo::Ops::Runner->revert_plan( ctx_for($fake), $journal ) }
sub lot_totals ($fake) {
    my %t;
    for my $q ( values %{ $fake->{data}{'stock.quant'} } ) {
        next if $q->{location_id} == 4;    # customers
        $t{ "$q->{product_id}/" . ( $q->{lot_id} // '' ) } += $q->{quantity};
    }
    return \%t;
}
sub failed ($r) { open my $jf, '<', $r->to_hash->{journal} or die; return grep { /"failed"/ } <$jf> }

# --- a transfer's undo is the opposite transfer -------------------------------------------
my $fake   = Odoo::Test::StockFixture->new;
my $before = lot_totals($fake);
my $r      = apply( $fake, run_op( $fake, 'stock.net' ) );
ok( $r->ok, 'two transfers applied' ) or diag failed($r);
my $journal = $r->to_hash->{journal};

my $undo = revert( $fake, $journal );
is_deeply( $undo->buckets, { reverse => 2 }, 'revert_plan asks stock.net how to undo each transfer' ) or diag explain $undo->buckets;
my $h = $undo->to_hash;
is( $h->{params}{reverts}, $journal, 'the revert plan says which journal it reverts' );
ok( ( grep { /^reverts / } @{ $h->{notes} } ), 'and notes it' );
my @done_seqs = map { $_->{seq} } grep { $_->{outcome} eq 'done' } @{ ( Odoo::Ops::Journal->read($journal) )[1] };
is_deeply( [ map { $_->{undoes} } @{ $undo->changes } ], [ reverse @done_seqs ], 'each undo names the journal entry it undoes, newest first' )
    or diag explain [ map { [ $_->{seq}, $_->{undoes} ] } @{ $undo->changes } ];
my ($mirror) = grep { $_->{key} =~ /mirror/ } @{ $undo->changes };
is( $mirror->{action}, 'custom', 'the undo is a custom change' );
is( $mirror->{handler}, 'stock.net', 'of the same handler' );
is_deeply( [ @{ $mirror->{vals} }{qw(from to package result_package quantity)} ], [ 5, 2, 1, 1, 10 ], 'the mirror transfer reversed: Bay A back to Unknown, package kept' );
like( $mirror->{reason}, qr/package rule: Odoo 16 refuses/, 'the reason carries the 16 package rule' );
ok( $h->{scope}{'stock.picking'} && ( grep { $_ eq 'button_validate' } @{ $h->{scope}{'stock.picking'} } ), 'the plan scope is the handler\'s apply scope' )
    or diag explain $h->{scope};

# the same plan as reverse=<journal> (thin wrapper): same changes, same order
my $viaparam = run_op( $fake, 'stock.net', reverse => $journal );
is_deeply( [ map { $_->{key} } @{ $viaparam->changes } ], [ map { $_->{key} } @{ $undo->changes } ], 'reverse= still works and plans the same changes' );
is_deeply( [ map { $_->{vals} } @{ $viaparam->changes } ], [ map { $_->{vals} } @{ $undo->changes } ], 'with the same transfers' );

# the series caveat is real: putting the mirror package back splits it, and the apply refuses where Odoo does
my $ur = apply( $fake, $undo );
ok( !$ur->ok, 'the revert stops at the package rule' );
is( $ur->counts->{done}, 1, 'one undo done' );
is( $ur->counts->{failed}, 1, 'the mirror refused' );
like( ( failed($ur) )[0], qr/same package content more than once/, 'with the package refusal' );
is_deeply( lot_totals($fake), $before, 'lot totals unchanged all the same' );

# the transfer that can go back does: the loose units netted into a package
my $f3 = Odoo::Test::StockFixture->new;
my $b3 = lot_totals($f3);
my $r3 = apply( $f3, run_op( $f3, 'stock.net', product => 'P30' ) );
ok( $r3->ok, 'P30 netted' ) or diag failed($r3);
my $u3 = revert( $f3, $r3->to_hash->{journal} );
is_deeply( $u3->buckets, { reverse => 1 }, 'one undo' );
my $ur3 = apply( $f3, $u3 );
ok( $ur3->ok, 'and the undo applied' ) or diag failed($ur3);
is( $ur3->verified, 1, 'read back' );
is( $f3->record( 'stock.quant', 5 )->{quantity}, -4, 'the PAL-3 negative is back' );
is( $f3->record( 'stock.quant', 6 )->{quantity}, 4, 'and the loose units' );
is_deeply( lot_totals($f3), $b3, 'lot totals unchanged by the net and its undo' );

# --- relocate -----------------------------------------------------------------------------
my $f2 = Odoo::Test::StockFixture->new;
my $rl = apply( $f2, run_op( $f2, 'stock.relocate', from => 'WH/Unknown', to => 'WH/Stock/Bay A', lot => 'L1', reason => 'Count sheet' ) );
ok( $rl->ok, 'relocate applied' ) or diag failed($rl);
my $rlu = revert( $f2, $rl->to_hash->{journal} );
is_deeply( $rlu->buckets, { reverse => 1 }, 'a relocate is undone by the opposite relocation' );
my $rlr = apply( $f2, $rlu );
ok( !$rlr->ok, 'the undo is refused where the package would be split (PAL-1 has a negative record in Bay A)' );
like( ( failed($rlr) )[0], qr/same package content more than once/, 'by the package rule, which the reason on the change named' );
is( $rlu->changes->[0]{handler}, 'stock.relocate', 'handler kept' );
my $rlp = run_op( $f2, 'stock.relocate', from => 'WH/Unknown', to => 'WH/Stock/Bay A', reason => 'back', lot => 'L1', reverse => $rl->to_hash->{journal} );
is_deeply( [ map { $_->{key} } @{ $rlp->changes } ], [ map { $_->{key} } @{ $rlu->changes } ], 'reverse= on relocate plans the same changes' );
like( $rlp->changes->[0]{vals}{note}, qr/Reversal of .*: back\z/, 'and still puts its reason on the transfer' );

# --- the others say why they are not undone -------------------------------------------------
my $inst = ctx_for($fake)->instance;
my $jpath = File::Spec->catfile( $tmp, 'handmade.jsonl' );
{
    my $j = Odoo::Ops::Journal->create($jpath);
    $j->header( op => 'mixed', plan_fingerprint => 'f', instance => $inst, actor => 't', started => 'now' );
    $j->change( seq => 1, bucket => 'dispatch', action => 'custom', kind => 'dispatch', handler => 'stock.dispatch', model => 'stock.picking', id => 9, key => 'dispatch:1', outcome => 'done' );
    $j->change( seq => 2, bucket => 'link', action => 'custom', kind => 'link', handler => 'stock.link_stranded', model => 'sale.order.line', id => 3, key => 'link:1', outcome => 'done' );
    $j->change( seq => 3, bucket => 'settings', action => 'custom', kind => 'settings', handler => 'core.configure', model => 'res.config.settings', id => 1, key => 'settings', outcome => 'done' );
    $j->change( seq => 4, bucket => 'x', action => 'custom', kind => 'x', handler => 'no.such.op', model => 'res.partner', id => 1, key => 'x', outcome => 'done' );
    $j->change( seq => 5, bucket => 'net', action => 'custom', kind => 'transfer', handler => 'stock.net', model => 'stock.picking', key => 'quant:1', outcome => 'failed' );
    $j->footer( finished => 'now', counts => {} );
}
my $mixed = revert( $fake, $jpath );
is_deeply( $mixed->buckets, { irreversible => 4 }, 'dispatch, link, configure and an unknown handler are held; a failed change is not in the undo' );
my %why = map { $_->{undoes} => $_->{reason} } @{ $mixed->changes };
is( $why{1}, 'undone by a return picking - plan one with stock.return', 'a dispatch: undone by a return' );
is( $why{2}, 'undone by a return picking - plan one with stock.return', 'a link: undone by a return' );
like( $why{3}, qr/core\.configure settings has no inverse/, 'a configure setting: no inverse' );
like( $why{4}, qr/no\.such\.op is not a known operation/, 'an unknown handler: said so' );
ok( !( grep { $_->{action} ne 'hold' } @{ $mixed->changes } ), 'nothing but holds' );

# --- a journal written before the rename names the old handler ------------------------------
{
    my $opath = File::Spec->catfile( $tmp, 'old-handler.jsonl' );
    my $j = Odoo::Ops::Journal->create($opath);
    $j->header( op => 'stock.link-stranded', plan_fingerprint => 'f', instance => $inst, actor => 't', started => 'now' );
    $j->change( seq => 1, bucket => 'link', action => 'custom', kind => 'link', handler => 'stock.link-stranded', model => 'sale.order.line', id => 3, key => 'link:1', outcome => 'done' );
    $j->footer( finished => 'now', counts => {} );
    my $old = revert( $fake, $opath );
    is_deeply( $old->buckets, { irreversible => 1 }, 'a journal naming stock.link-stranded reverts: the handler is found under its new name' );
    is( $old->changes->[0]{reason}, 'undone by a return picking - plan one with stock.return', 'and says what the new name says' );
    eval { Odoo::Ops::Registry->new->class_for('stock.link-stranded') };
    like( "$@", qr/no operation 'stock\.link-stranded'/, 'the old name is not an operation to run, list or describe' );
}

done_testing;
