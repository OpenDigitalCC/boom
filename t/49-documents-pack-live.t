use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# The documents pack live (docs/specs/documents-pack.md): sale.confirm, sale.cancel,
# purchase.confirm, purchase.cancel, account.post, account.cancel, account.draft on a
# disposable Odoo 16, 18 or 19, through the API-key config (an action needs no web
# session). Under a fresh stamp a partner, a goods product and a service product are
# made, then for each document: the transition and the state read back, every hold
# (already, state, posted, ambiguous, unknown-<model>), the effects the behaviour file
# names (the delivery and the receipt, the number, the vendor price line), the undo by
# revert, the revert hold of a created order that was confirmed afterwards, the import
# hold of a row that sets state. FACT lines in the output are
# what the run saw, for MAPPER-SPEC. Everything the stamp made is removed, orders
# cancelled before they are deleted; what Odoo will not delete is named in the LEFT line.
#
# Gated like t/94: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_DOCUMENTS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_DOCUMENTS=1 to run the live documents pack' if ( $ENV{ODOO_OOM_LIVE_DOCUMENTS} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Journal;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $reg = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'documents-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub resume ($res) { my $p = Odoo::Ops::Runner->resume_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub journal ($res) { my ( undef, $ch ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return @$ch }
sub failed ($res) { return grep { ( $_->{outcome} // '' ) eq 'failed' } journal($res) }
sub hold ( $plan, $bucket ) { return ( grep { $_->{bucket} eq $bucket && $_->{action} eq 'hold' } @{ $plan->changes } )[0] }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $have = sub ($name) { scalar @{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ], ['name'] ) } };
plan skip_all => 'sale, purchase and account are needed' if !( $have->('sale') && $have->('purchase') && $have->('account') );
my $stock = $have->('stock') ? 1 : 0;

my $stamp = 'oomD' . substr( time, -6 );
my $T = JSON::PP::true;
my $F = JSON::PP::false;
my ( $partner, $prod, $svc, @orders, @pos, @moves, @left );
sub state_of ( $model, $id ) { return $odoo->model($model)->read_one( $id, ['state'] )->{state} }
sub read1 ( $model, $id, @f ) { return $odoo->model($model)->read_one( $id, [@f] ) }
sub gone ( $model, $id ) { return !@{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) } }
sub pickings_of ($origin) { return $odoo->model('stock.picking')->search_read( [ [ 'origin', '=', $origin ] ], [ 'name', 'state' ], context => { active_test => $F } ) }

my $cleanup = sub {
    local $@;
    for my $po ( reverse @pos ) {
        next if gone( 'purchase.order', $po );
        my $n = read1( 'purchase.order', $po, 'name' )->{name};
        eval { $odoo->execute_kw( 'purchase.order', 'button_cancel', [ [$po] ] ) };
        eval { $odoo->model('stock.picking')->unlink( [ map { $_->{id} } grep { $_->{state} =~ /^(?:cancel|draft)\z/ } @{ pickings_of($n) } ] ) } if $stock;
        eval { $odoo->model('purchase.order')->unlink( [$po] ) };
        push @left, "purchase.order $po ($n)" if !gone( 'purchase.order', $po );
    }
    for my $so ( reverse @orders ) {
        next if gone( 'sale.order', $so );
        my $n = read1( 'sale.order', $so, 'name' )->{name};
        eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$so] ], { context => { disable_cancel_warning => $T } } ) };
        eval { $odoo->model('stock.picking')->unlink( [ map { $_->{id} } grep { $_->{state} =~ /^(?:cancel|draft)\z/ } @{ pickings_of($n) } ] ) } if $stock;
        eval { $odoo->model('sale.order')->unlink( [$so] ) };
        push @left, "sale.order $so ($n)" if !gone( 'sale.order', $so );
    }
    for my $mv ( reverse @moves ) {
        next if gone( 'account.move', $mv );
        my $m = read1( 'account.move', $mv, 'name', 'state' );
        eval { $odoo->execute_kw( 'account.move', 'button_draft', [ [$mv] ] ) } if $m->{state} eq 'posted';
        eval { $odoo->execute_kw( 'account.move', 'button_cancel', [ [$mv] ] ) };
        eval { $odoo->model('account.move')->unlink( [$mv] ) };
        if ( !gone( 'account.move', $mv ) ) {
            my $r = read1( 'account.move', $mv, 'name', 'state' );
            push @left, "account.move $mv ($r->{name}, $r->{state})";
        }
    }
    for my $p ( grep { $_ } $prod, $svc ) {
        eval { $odoo->model('product.product')->unlink( [$p] ) };
        if ( !gone( 'product.product', $p ) ) {
            eval { $odoo->model('product.product')->write( [$p], { active => $F } ) };
            push @left, "product.product $p (archived)";
        }
    }
    if ($partner) {
        eval { $odoo->model('res.partner')->unlink( [$partner] ) };
        if ( !gone( 'res.partner', $partner ) ) {
            eval { $odoo->model('res.partner')->write( [$partner], { active => $F } ) };
            push @left, "res.partner $partner (archived)";
        }
    }
    undef $partner;
};
END { $cleanup->() if $cleanup && $partner }

$partner = $odoo->model('res.partner')->create( { name => "OOM Documents $stamp", ref => "D-$stamp" } );
my %pf = %{ $odoo->model('product.product')->fields };
$prod = $odoo->model('product.product')->create( { name => "OOM goods $stamp", type => ( $series == 16 ? 'product' : 'consu' ), list_price => 25.0, standard_price => 10.0,
    ( $pf{is_storable} ? ( is_storable => $T ) : () ) } );
$svc = $odoo->model('product.product')->create( { name => "OOM service $stamp", type => 'service', list_price => 40.0, standard_price => 0 } );
ok( $partner && $prod && $svc, "seeded under stamp $stamp" );

sub new_so () {
    my $id = $odoo->model('sale.order')->create( { partner_id => $partner, order_line => [
        [ 0, 0, { product_id => $prod, name => "$stamp goods", product_uom_qty => 2, price_unit => 25.0 } ],
        [ 0, 0, { product_id => $svc,  name => "$stamp service", product_uom_qty => 1, price_unit => 40.0 } ] ] } );
    push @orders, $id;
    return $id;
}
sub new_po () {
    my $id = $odoo->model('purchase.order')->create( { partner_id => $partner, order_line => [
        [ 0, 0, { product_id => $prod, name => "$stamp purchase", product_qty => 3, price_unit => 5.0, date_planned => '2030-01-01 09:00:00' } ] ] } );
    push @pos, $id;
    return $id;
}
sub new_move () {
    my $j = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ] ], limit => 1 )->[0];
    my $id = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $partner, ( $j ? ( journal_id => $j ) : () ),
        invoice_line_ids => [ [ 0, 0, { name => "$stamp invoice line", quantity => 1, price_unit => 100.0 } ] ] } );
    push @moves, $id;
    return $id;
}

# === the registry and describe ============================================================================================
{
    my %op = map { $_ => 1 } $reg->names;
    ok( $op{$_}, "$_ is registered" ) for qw(sale.confirm sale.cancel purchase.confirm purchase.cancel account.post account.cancel account.draft);
}

# === sale ================================================================================================================
{
    my $so = new_so();
    my $name = read1( 'sale.order', $so, 'name' )->{name};
    is( state_of( 'sale.order', $so ), 'draft', "sale order $name starts a draft" );

    my $p = run_op( 'sale.confirm', order => $so );
    is_deeply( $p->buckets, { transition => 1 }, 'sale.confirm: one change, bucket transition' );
    my ($c) = @{ $p->changes };
    is( $c->{before}{state}, 'draft', '... the state before is in the change' );
    ok( scalar( keys %{ $p->effects } ), '... the plan carries the effects of the model' ) or diag explain $p->effects;
    is( $odoo->model('sale.order')->read_one( $so, ['state'] )->{state}, 'draft', '... and nothing was written by planning' );

    my $by_name = run_op( 'sale.confirm', order => "name=$name" );
    is( $by_name->changes->[0]{id}, $so, 'name= finds the same order' );
    my $none = run_op( 'sale.confirm', order => 'name=NO-SUCH-ORDER-' . $stamp );
    ok( hold( $none, 'unknown-sale.order' ), 'an unknown name is the hold unknown-sale.order' ) or diag explain $none->buckets;
    my $e = refused { run_op( 'sale.confirm', order => 'S0 and more' ) };
    ok( $e && $e->kind eq 'usage', 'a parameter that is neither an id nor name= is a usage error' );

    ok( !( grep { $_->{action} ne 'custom' } @{ $p->changes } ), 'the plan writes no state: its only change is the action' );
    my ( undef, $res ) = go( 'sale.confirm', order => $so );
    ok( $res->ok && $res->verified == 1, 'sale.confirm applied and verified' ) or diag explain [ failed($res) ];
    my $after = state_of( 'sale.order', $so );
    ok( $after =~ /^(?:sale|done)\z/, "... state is $after" );
    fact( 'sale.confirm state', $after );
    my ($j) = grep { ( $_->{action} // '' ) eq 'custom' } journal($res);
    is( $j->{returned}{state}, $after, '... the result says the state it read back' );
    if ($stock) {
        my $pk = pickings_of($name);
        ok( scalar(@$pk) >= 1, 'a delivery was made for the goods line (origin ' . $name . ')' ) or diag explain $pk;
        fact( 'sale.confirm deliveries', scalar(@$pk) . ' picking(s) with origin = the order name, states ' . join( ',', map { $_->{state} } @$pk ) );
    }
    fact( 'sale.confirm date_order', read1( 'sale.order', $so, 'date_order' )->{date_order} );
    fact( 'sale.confirm invoices', scalar( @{ read1( 'sale.order', $so, 'invoice_ids' )->{invoice_ids} } ) . ' invoice(s) made' );

    my $again = run_op( 'sale.confirm', order => $so );
    ok( hold( $again, 'already' ), 'confirming a confirmed order is the hold already' ) or diag explain $again->buckets;

    # undo: the revert takes it back to draft; the delivery it made stays, cancelled
    my ( $rp, $rres ) = revert($res);
    ok( $rres->ok, 'the revert of sale.confirm applied' ) or diag explain [ failed($rres) ], $rp->summary;
    is( state_of( 'sale.order', $so ), 'draft', '... the order is a draft again' );
    if ($stock) {
        my $pk = pickings_of($name);
        fact( 'sale.confirm undo', 'deliveries after the undo: ' . join( ',', map { $_->{state} } @$pk ) );
        ok( !( grep { $_->{state} !~ /^(?:cancel|draft)\z/ } @$pk ), '... its delivery is cancelled (not restored)' ) or diag explain $pk;
    }

    # cancel from a confirmed order: the wizard context is sent, the order ends cancel
    go( 'sale.confirm', order => $so );
    my $cp = run_op( 'sale.cancel', order => $so );
    is( $cp->changes->[0]{vals}{steps}[0]{context}{disable_cancel_warning}, $T, 'sale.cancel: the plan carries the context that skips the wizard' );
    my ( undef, $cres ) = go( 'sale.cancel', order => $so );
    ok( $cres->ok && $cres->verified == 1, 'sale.cancel applied and verified' ) or diag explain [ failed($cres) ];
    is( state_of( 'sale.order', $so ), 'cancel', '... state cancel' );
    if ($stock) { fact( 'sale.cancel deliveries', join( ',', map { $_->{state} } @{ pickings_of($name) } ) ) }
    ok( hold( run_op( 'sale.cancel', order => $so ), 'already' ), 'cancelling a cancelled order is the hold already' );
    my $held = hold( run_op( 'sale.confirm', order => $so ), 'state' );
    ok( $held && $held->{reason} =~ /is in state cancel; sale\.confirm works from draft, sent.*sale\.cancel/, 'confirming a cancelled order holds state, naming the state and sale.cancel' ) or diag $held && $held->{reason};

    # the revert of the cancel: back to draft
    my ( undef, $rc ) = revert($cres);
    ok( $rc->ok, 'the revert of sale.cancel applied' ) or diag explain [ failed($rc) ];
    is( state_of( 'sale.order', $so ), 'draft', '... a draft (it cannot be a confirmed order again)' );

    # draft=1 from a confirmed order: one change, cancel then draft
    go( 'sale.confirm', order => $so );
    my $dp = run_op( 'sale.cancel', order => $so, draft => 1 );
    is( scalar @{ $dp->changes }, 1, 'sale.cancel draft=1 from a confirmed order is one change' );
    is( join( ',', map { $_->{method} } @{ $dp->changes->[0]{vals}{steps} } ), 'action_cancel,action_draft', '... cancel then draft' );
    my ( undef, $dres ) = go( 'sale.cancel', order => $so, draft => 1 );
    ok( $dres->ok && $dres->verified == 1, '... applied and verified' ) or diag explain [ failed($dres) ];
    is( state_of( 'sale.order', $so ), 'draft', '... the order is editable again' );
    ok( hold( run_op( 'sale.cancel', order => $so, draft => 1 ), 'already' ), 'draft=1 on a draft is the hold already' );
    # a cancelled order with draft=1 is only the way back
    go( 'sale.cancel', order => $so );
    my $back = run_op( 'sale.cancel', order => $so, draft => 1 );
    is( join( ',', map { $_->{method} } @{ $back->changes->[0]{vals}{steps} } ), 'action_draft', 'draft=1 on a cancelled order is action_draft alone' );
    go( 'sale.cancel', order => $so, draft => 1 );
    is( state_of( 'sale.order', $so ), 'draft', '... applied: draft' );
    # the wizard: 16 and 18 return Odoo's cancel wizard for a confirmed order and cancel nothing without the context
    go( 'sale.cancel', order => $so );
    my $sw = new_so();
    go( 'sale.confirm', order => $sw );
    my $raw = $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$sw] ] );
    if ( $series < 19 ) {
        ok( ref $raw eq 'HASH' && ( $raw->{res_model} // '' ) eq 'sale.order.cancel', "Odoo $series: action_cancel of a confirmed order returns the cancel wizard" ) or diag explain $raw;
        is( state_of( 'sale.order', $sw ), 'sale', '... and cancels nothing (which is why sale.cancel sends disable_cancel_warning)' );
    }
    else {
        ok( state_of( 'sale.order', $sw ) eq 'cancel', 'Odoo 19: action_cancel has no wizard, the order is cancelled' );
        go( 'sale.cancel', order => $sw, draft => 1 );
        go( 'sale.confirm', order => $sw );
    }
    fact( 'sale.order action_cancel without the context', $series < 19 ? 'returns the sale.order.cancel wizard, state stays sale' : 'cancels at once (no wizard)' );
    # a locked order (18 and 19 keep the lock in a flag): Odoo refuses the cancel, and the plan holds before asking
    if ( $series >= 18 ) {
        $odoo->execute_kw( 'sale.order', 'action_lock', [ [$sw] ] );
        my $lh = hold( run_op( 'sale.cancel', order => $sw ), 'state' );
        ok( $lh && $lh->{reason} =~ /is locked/, "Odoo $series: a locked order holds state: " . ( $lh ? $lh->{reason} : 'no hold' ) );
        my $le = refused { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$sw] ], { context => { disable_cancel_warning => $T } } ) };
        ok( $le && $le->message =~ /locked/i, 'Odoo refuses the cancel of a locked order' );
        fact( 'sale.order locked cancel', $le ? ( split /\n/, $le->message )[0] : 'allowed' );
        $odoo->execute_kw( 'sale.order', 'action_unlock', [ [$sw] ] );
    }
    go( 'sale.cancel', order => $sw );
    my $swname = read1( 'sale.order', $sw, 'name' )->{name};
    ok( eval { $odoo->model('sale.order')->unlink( [$sw] ); 1 }, 'a cancelled sale order is deleted by Odoo' ) or diag $@;
    @orders = grep { $_ != $sw } @orders;
    if ($stock) {
        my $left = pickings_of($swname);
        fact( 'sale.order delete', 'deliveries left after the order was deleted: ' . join( ',', map { $_->{state} } @$left ) );
        eval { $odoo->model('stock.picking')->unlink( [ map { $_->{id} } grep { $_->{state} eq 'cancel' } @$left ] ) } if @$left;
    }
    # delete rule: draft and cancel delete
    my $so2 = new_so();
    go( 'sale.confirm', order => $so2 );
    $e = refused { $odoo->model('sale.order')->unlink( [$so2] ) };
    ok( $e && $e->message =~ /cancel it/i, 'Odoo refuses to delete a confirmed order: ' . ( $e ? ( split /\n/, $e->message )[0] : 'no error' ) );
    fact( 'sale.order unlink', 'a confirmed order is refused: ' . ( $e ? ( split /\n/, $e->message )[0] : 'allowed' ) );
    go( 'sale.cancel', order => $so2 );
    my $so3 = new_so();
    ok( eval { $odoo->model('sale.order')->unlink( [$so3] ); 1 }, 'a draft order is deleted by Odoo' );
    fact( 'sale.order unlink', 'a draft order is deleted without cancelling' );
    @orders = grep { $_ != $so3 } @orders;
}

# === purchase ============================================================================================================
{
    my $po = new_po();
    my $name = read1( 'purchase.order', $po, 'name' )->{name};
    is( state_of( 'purchase.order', $po ), 'draft', "purchase order $name starts a draft" );
    my $sup0 = scalar @{ $odoo->model('product.supplierinfo')->search( [ [ 'partner_id', '=', $partner ] ] ) };
    my $p = run_op( 'purchase.confirm', order => $po );
    is_deeply( $p->buckets, { transition => 1 }, 'purchase.confirm: one change, bucket transition' );
    my ( undef, $res ) = go( 'purchase.confirm', order => $po );
    ok( $res->ok && $res->verified == 1, 'purchase.confirm applied and verified' ) or diag explain [ failed($res) ];
    my $after = state_of( 'purchase.order', $po );
    ok( $after =~ /^(?:purchase|done)\z/, "... state is $after" );
    fact( 'purchase.confirm state', $after );
    if ($stock) {
        my $pk = pickings_of($name);
        ok( scalar(@$pk) >= 1, 'a receipt was made (origin ' . $name . ')' ) or diag explain $pk;
        fact( 'purchase.confirm receipts', scalar(@$pk) . ' picking(s) with origin = the order name, states ' . join( ',', map { $_->{state} } @$pk ) );
    }
    my $sup1 = scalar @{ $odoo->model('product.supplierinfo')->search( [ [ 'partner_id', '=', $partner ] ] ) };
    fact( 'purchase.confirm supplierinfo', ( $sup1 - $sup0 ) . ' vendor price line(s) added for the partner' );
    ok( hold( run_op( 'purchase.confirm', order => $po ), 'already' ), 'confirming a confirmed order is the hold already' );

    my ( $rp, $rres ) = revert($res);
    ok( $rres->ok, 'the revert of purchase.confirm applied' ) or diag explain [ failed($rres) ], $rp->summary;
    is( state_of( 'purchase.order', $po ), 'draft', '... the order is a draft again' );
    fact( 'purchase.confirm undo', 'supplierinfo lines after the undo: ' . scalar @{ $odoo->model('product.supplierinfo')->search( [ [ 'partner_id', '=', $partner ] ] ) } . '; receipts ' . join( ',', map { $_->{state} } ( $stock ? @{ pickings_of($name) } : () ) ) );

    go( 'purchase.confirm', order => $po );
    my $e = refused { $odoo->model('purchase.order')->unlink( [$po] ) };
    ok( $e && $e->message =~ /cancel it first/i, 'Odoo refuses to delete a confirmed purchase order: ' . ( $e ? ( split /\n/, $e->message )[0] : 'no error' ) );
    my ( undef, $cres ) = go( 'purchase.cancel', order => $po );
    ok( $cres->ok && $cres->verified == 1, 'purchase.cancel applied and verified' ) or diag explain [ failed($cres) ];
    is( state_of( 'purchase.order', $po ), 'cancel', '... state cancel' );
    if ($stock) { fact( 'purchase.cancel receipts', join( ',', map { $_->{state} } @{ pickings_of($name) } ) ) }
    ok( hold( run_op( 'purchase.cancel', order => $po ), 'already' ), 'cancelling a cancelled order is the hold already' );
    my $held = hold( run_op( 'purchase.confirm', order => $po ), 'state' );
    ok( $held && $held->{reason} =~ /is in state cancel; purchase\.confirm works from draft, sent.*purchase\.cancel/, 'confirming a cancelled order holds state, naming purchase.cancel' ) or diag $held && $held->{reason};
    my ( undef, $dres ) = go( 'purchase.cancel', order => $po, draft => 1 );
    ok( $dres->ok, 'purchase.cancel draft=1 on a cancelled order applied' ) or diag explain [ failed($dres) ];
    is( state_of( 'purchase.order', $po ), 'draft', '... a draft again' );
    go( 'purchase.confirm', order => $po );
    my ( undef, $d2 ) = go( 'purchase.cancel', order => $po, draft => 1 );
    ok( $d2->ok && $d2->verified == 1, 'purchase.cancel draft=1 from a confirmed order is cancel then draft, verified' );
    is( state_of( 'purchase.order', $po ), 'draft', '... a draft' );
    my ( undef, $c3 ) = go( 'purchase.cancel', order => $po );
    my ( undef, $rc ) = revert($c3);
    ok( $rc->ok, 'the revert of purchase.cancel applied' ) or diag explain [ failed($rc) ];
    is( state_of( 'purchase.order', $po ), 'draft', '... a draft' );
    if ( $series == 19 ) {
        go( 'purchase.confirm', order => $po );
        $odoo->execute_kw( 'purchase.order', 'button_lock', [ [$po] ] );
        my $lh = hold( run_op( 'purchase.cancel', order => $po ), 'state' );
        ok( $lh && $lh->{reason} =~ /is locked/, 'Odoo 19: a locked purchase order holds state: ' . ( $lh ? $lh->{reason} : 'no hold' ) );
        my $le = refused { $odoo->execute_kw( 'purchase.order', 'button_cancel', [ [$po] ] ) };
        ok( $le && $le->message =~ /unlock/i, 'Odoo refuses the cancel of a locked purchase order' );
        fact( 'purchase.order locked cancel', $le ? ( split /\n/, $le->message )[0] : 'allowed' );
        $odoo->execute_kw( 'purchase.order', 'button_unlock', [ [$po] ] );
    }
    go( 'purchase.cancel', order => $po );
    ok( eval { $odoo->model('stock.picking')->unlink( [ map { $_->{id} } grep { $_->{state} =~ /^(?:cancel|draft)\z/ } @{ pickings_of($name) } ] ) if $stock; $odoo->model('purchase.order')->unlink( [$po] ); 1 }, 'a cancelled purchase order is deleted by Odoo' ) or diag $@;
    @pos = grep { $_ != $po } @pos;
}

# === the revert of an order a run created, confirmed afterwards ====================================================
{
    my $ref = "$stamp-hold";
    my ( $ip, $ires ) = go( 'core.import', model => 'purchase.order', key => ['partner_ref'], lookup => { partner_id => 'id' },
        records => [ { partner_id => $partner, partner_ref => $ref } ] );
    ok( $ires->ok, 'core.import created a purchase order' ) or diag explain [ failed($ires) ];
    my $po = $odoo->model('purchase.order')->search( [ [ 'partner_ref', '=', $ref ] ] )->[0];
    push @pos, $po;
    $odoo->model('purchase.order.line')->create( { order_id => $po, product_id => $prod, name => "$stamp hold line", product_qty => 1, price_unit => 1.0, date_planned => '2030-01-01 09:00:00' } );
    go( 'purchase.confirm', order => $po );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx(), $ires->to_hash->{journal} );
    ok( !hold( $rev, 'state' ) && ( grep { $_->{action} eq 'unlink' } @{ $rev->changes } ), 'the revert of a confirmed order plans the delete' ) or diag explain $rev->buckets;
    like( join( "\n", @{ $rev->to_hash->{notes} } ), qr/^purchase\.order $po is in state purchase; Odoo deletes an order only from cancel; state operations for purchase\.order: purchase\.confirm, purchase\.cancel$/m, '... and the plan states its state and the state operations the pack has' );
    my $rr0 = apply($rev);
    ok( !$rr0->ok, 'Odoo refuses the delete at apply' );
    my $why = $rr0->to_hash->{failed_changes}[0]{message};
    fact( 'purchase.order unlink (order confirmed)', $why // 'none' );
    like( $why, qr/./, '... with its own words in the failed change' );
    go( 'purchase.cancel', order => $po );
    my $pname = read1( 'purchase.order', $po, 'name' )->{name};
    my ( $rp, $rres ) = do { my $p = Odoo::Ops::Runner->resume_plan( ctx(), $rr0->to_hash->{journal} ); ( $p, apply($p) ) };
    ok( $rres->ok, 'after purchase.cancel, resume finishes the revert' ) or diag explain [ failed($rres) ], $rp->summary;
    ok( gone( 'purchase.order', $po ), '... the order is gone' );
    # its receipt stays, cancelled, with the order's name as origin (and holds the product); the test removes it
    my $rest = $stock ? pickings_of($pname) : [];
    fact( 'purchase.order delete', 'receipts left after the order was deleted: ' . join( ',', map { $_->{state} } @$rest ) );
    eval { $odoo->model('stock.picking')->unlink( [ map { $_->{id} } grep { $_->{state} eq 'cancel' } @$rest ] ) } if @$rest;
    @pos = grep { $_ != $po } @pos;
}

# === the import hold =====================================================================================================
{
    my $so = new_so();
    my $name = read1( 'sale.order', $so, 'name' )->{name};
    for my $model ( 'sale.order', 'purchase.order', 'account.move' ) {
        my $key = $model eq 'account.move' ? 'name' : $model eq 'sale.order' ? 'name' : 'partner_ref';
        my %to = ( 'sale.order' => 'sale', 'purchase.order' => 'purchase', 'account.move' => 'posted' );
        my $plan = run_op( 'core.import', model => $model, key => [$key], lookup => { partner_id => 'id' },
            records => [ { $key => "$stamp-imp", partner_id => $partner, state => $to{$model} } ] );
        my $h = hold( $plan, 'state-field' );
        ok( $h, "core.import of $model with state set holds state-field" ) or diag explain $plan->buckets;
        my %ops = ( 'sale.order' => 'sale.confirm', 'purchase.order' => 'purchase.confirm', 'account.move' => 'account.post' );
        like( $h->{reason}, qr/\Q$ops{$model}\E/, "... naming $ops{$model}" ) or diag $h->{reason};
    }
    my $ok = run_op( 'core.import', model => 'sale.order', key => ['client_order_ref'], lookup => { partner_id => 'id' },
        records => [ { client_order_ref => "$stamp-imp-ok", partner_id => $partner } ] );
    is_deeply( $ok->buckets, { create => 1 }, 'the same row without state is a create' );
}

# === account =============================================================================================================
{
    my $mv = new_move();
    is( state_of( 'account.move', $mv ), 'draft', 'invoice starts a draft' );
    my $n0 = read1( 'account.move', $mv, 'name' )->{name};
    fact( 'account.move draft name', $n0 );
    my $p = run_op( 'account.post', move => $mv );
    is_deeply( $p->buckets, { transition => 1 }, 'account.post: one change, bucket transition' );
    ok( scalar( keys %{ $p->effects } ), '... with the effects of the model' ) or diag explain $p->effects;
    my $held = hold( run_op( 'account.draft', move => $mv ), 'already' );
    ok( $held, 'account.draft on a draft is the hold already' );
    my ( undef, $res ) = go( 'account.post', move => $mv );
    ok( $res->ok && $res->verified == 1, 'account.post applied and verified' ) or diag explain [ failed($res) ];
    is( state_of( 'account.move', $mv ), 'posted', '... posted' );
    my ($j) = grep { ( $_->{action} // '' ) eq 'custom' } journal($res);
    my $num = read1( 'account.move', $mv, 'name' )->{name};
    unlike( $num, qr{^/?$}, "... the number is $num" );
    is( $j->{returned}{name}, $num, '... and the journal records it' );
    fact( 'account.post number', "$num (was '$n0' as a draft)" );
    ok( hold( run_op( 'account.post', move => $mv ), 'already' ), 'posting a posted move is the hold already' );
    my $pc = run_op( 'account.cancel', move => $mv );
    my $h = hold( $pc, 'posted' );
    ok( $h && $h->{reason} =~ /is in state posted.*account\.draft --set move=$mv/, 'account.cancel on a posted move holds posted, naming account.draft' ) or diag explain $pc->buckets;

    my ( $rp, $rres ) = revert($res);
    ok( $rres->ok, 'the revert of account.post applied' ) or diag explain [ failed($rres) ], $rp->summary;
    is( state_of( 'account.move', $mv ), 'draft', '... the move is a draft' );
    my $n1 = read1( 'account.move', $mv, 'name' )->{name};
    fact( 'account.post undo', "name after button_draft: $n1 (posted as $num)" );

    go( 'account.post', move => $mv );
    my $dp = run_op( 'account.draft', move => $mv );
    is_deeply( $dp->buckets, { transition => 1 }, 'account.draft on a posted move: one change' );
    my ( undef, $dres ) = go( 'account.draft', move => $mv );
    ok( $dres->ok && $dres->verified == 1, 'account.draft applied and verified' ) or diag explain [ failed($dres) ];
    is( state_of( 'account.move', $mv ), 'draft', '... draft' );
    is( read1( 'account.move', $mv, 'name' )->{name}, $num, '... the number stays consumed: the move keeps it' );
    my ( undef, $rd ) = revert($dres);
    ok( $rd->ok, 'the revert of account.draft posts it again' ) or diag explain [ failed($rd) ];
    is( state_of( 'account.move', $mv ), 'posted', '... posted' );
    is( read1( 'account.move', $mv, 'name' )->{name}, $num, '... under the same number' );
    go( 'account.draft', move => $mv );

    my ( undef, $cres ) = go( 'account.cancel', move => $mv );
    ok( $cres->ok && $cres->verified == 1, 'account.cancel on a draft applied and verified' ) or diag explain [ failed($cres) ];
    is( state_of( 'account.move', $mv ), 'cancel', '... state cancel' );
    ok( hold( run_op( 'account.cancel', move => $mv ), 'already' ), 'cancelling a cancelled move is the hold already' );
    $h = hold( run_op( 'account.post', move => $mv ), 'state' );
    ok( $h && $h->{reason} =~ /is in state cancel; account\.post works from draft.*account\.draft/, 'posting a cancelled move holds state, naming account.draft' ) or diag $h && $h->{reason};
    my ( undef, $rc ) = revert($cres);
    ok( $rc->ok, 'the revert of account.cancel applied' ) or diag explain [ failed($rc) ];
    is( state_of( 'account.move', $mv ), 'draft', '... a draft' );
    go( 'account.cancel', move => $mv );
    my ( undef, $fd ) = go( 'account.draft', move => $mv );
    ok( $fd->ok, 'account.draft from cancel applied' ) or diag explain [ failed($fd) ];
    is( state_of( 'account.move', $mv ), 'draft', '... a draft' );
    my ( undef, $rfd ) = revert($fd);
    is( state_of( 'account.move', $mv ), 'cancel', 'the revert of a draft taken from cancel cancels it again' );

    # delete rules and the revert hold for a move a run created and posted afterwards
    my $rm = new_move();
    go( 'account.post', move => $rm );
    my $e = refused { $odoo->model('account.move')->unlink( [$rm] ) };
    fact( 'account.move unlink (posted)', $e ? ( split /\n/, $e->message )[0] : 'allowed' );
    ok( $e, 'Odoo refuses to delete a posted move' );
    go( 'account.draft', move => $rm );
    $e = refused { $odoo->model('account.move')->unlink( [$rm] ) };
    fact( 'account.move unlink (draft after post)', $e ? ( split /\n/, $e->message )[0] : 'deleted' );
    @moves = grep { $_ != $rm } @moves if !$e;
    my $dm = new_move();
    ok( eval { $odoo->model('account.move')->unlink( [$dm] ); 1 }, 'a never-posted draft move is deleted by Odoo' ) or diag $@;
    @moves = grep { $_ != $dm } @moves;
}

# === a line's revert states its parent's state and Odoo decides; a counter Odoo bumps is not a change (runner-3 items 1 and 4) ==================
{
    use Odoo::Ops::Plan;
    my $make = sub ( $model, %vals ) {
        my $pl = Odoo::Ops::Plan->new( op => 't.line', instance => ctx()->instance, input_count => 1, scope => { $model => [qw(create read)] } );
        $pl->add( bucket => 'create', action => 'create', model => $model, key => 'line', vals => {%vals} );
        $pl->finalize;
        return apply($pl);
    };
    my $undo = sub ($res) { Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ) };
    my $line_of = sub ($res) { my ($c) = grep { ( $_->{action} // '' ) eq 'create' } journal($res); return $c->{id} };

    # the inbound-reference walk leaves transient and abstract models out (account.automatic.entry.wizard,
    # stock.warn.insufficient.qty, hr.employee.base were reported unreadable for an administrator)
    {
        my $pr = $make->( 'res.partner', name => "$stamp inbound" );
        ok( $pr->ok, 'a partner is made by a run' ) or diag explain [ failed($pr) ];
        my $u = $undo->($pr);
        my @notes = grep { /not counted/ } @{ $u->to_hash->{notes} };
        diag 'inbound notes on ' . $odoo->server_series . ': ' . ( join( ' | ', @notes ) || 'none' );
        unlike( join( ' ', @notes ), qr/account\.automatic\.entry\.wizard|stock\.warn\.insufficient\.qty|\bwizard\b/, 'no transient or abstract model is reported as unreadable' );
        ok( !@notes || $notes[0] =~ /: \S+ \((?:access refused|\w+)\)/, 'a model that cannot be read is named with the reason Odoo gave' );
        my $ur = apply($u);
        ok( $ur->ok, 'the partner is removed by the revert' ) or diag explain [ failed($ur) ];
    }

    # sale.order.line: held while the order is confirmed, deleted once it is cancelled
    {
        my $so = new_so();
        my $lr = $make->( 'sale.order.line', order_id => $so, product_id => $svc, name => "$stamp added line", product_uom_qty => 1, price_unit => 3.0 );
        ok( $lr->ok, 'a sale order line is made by a run' ) or diag explain [ failed($lr) ];
        my $lid = $line_of->($lr);
        go( 'sale.confirm', order => $so );
        my $u = $undo->($lr);
        is_deeply( $u->buckets, { 'undo-create' => 1 }, 'sale.order.line: the revert plans the delete while the order is confirmed' ) or diag explain $u->buckets;
        like( join( "\n", @{ $u->to_hash->{notes} } ), qr/^sale\.order\.line $lid: its order \S+ \($so\) is in state sale; Odoo deletes a line only from draft or sent or cancel; state operations for sale.order: sale.confirm, sale.cancel$/m, '... and the plan states the order\'s state' );
        my $e = refused { $odoo->model('sale.order.line')->unlink( [$lid] ) };
        ok( $e, 'Odoo refuses the delete of that line' );
        fact( 'sale.order.line unlink (order confirmed)', $e ? ( split /\n/, $e->message )[0] : 'allowed' );
        my $ur = apply($u);
        ok( !$ur->ok, 'sale.order.line: Odoo refuses the planned delete at apply' );
        go( 'sale.cancel', order => $so );
        my ( $xp, $xr ) = resume($ur);
        ok( $xr->ok && gone( 'sale.order.line', $lid ), 'sale.order.line: after sale.cancel, resume deletes the line' ) or diag explain [ failed($xr) ], $xp->buckets;
        fact( 'sale.order.line unlink', 'refused while the order is sale, deleted once it is cancel (draft and sent also delete)' );
    }

    # purchase.order.line
    {
        my $po = new_po();
        my $lr = $make->( 'purchase.order.line', order_id => $po, product_id => $prod, name => "$stamp added purchase line", product_qty => 1, price_unit => 2.0, date_planned => '2030-01-01 09:00:00' );
        ok( $lr->ok, 'a purchase order line is made by a run' ) or diag explain [ failed($lr) ];
        my $lid = $line_of->($lr);
        go( 'purchase.confirm', order => $po );
        my $u = $undo->($lr);
        is_deeply( $u->buckets, { 'undo-create' => 1 }, 'purchase.order.line: the revert plans the delete while the order is confirmed' ) or diag explain $u->buckets;
        like( join( "\n", @{ $u->to_hash->{notes} } ), qr/^purchase\.order\.line $lid: its order \S+ \($po\) is in state purchase; Odoo deletes a line only from draft or sent or to approve or cancel; state operations for purchase.order: purchase.confirm, purchase.cancel$/m, '... and the plan states the order\'s state' );
        my $e = refused { $odoo->model('purchase.order.line')->unlink( [$lid] ) };
        ok( $e, 'Odoo refuses the delete of that line' );
        fact( 'purchase.order.line unlink (order confirmed)', $e ? ( split /\n/, $e->message )[0] : 'allowed' );
        my $ur = apply($u);
        ok( !$ur->ok, 'purchase.order.line: Odoo refuses the planned delete at apply' );
        go( 'purchase.cancel', order => $po );
        my ( $xp, $xr ) = resume($ur);
        ok( $xr->ok && gone( 'purchase.order.line', $lid ), 'purchase.order.line: after purchase.cancel, resume deletes the line' ) or diag explain [ failed($xr) ], $xp->buckets;
    }

    # account.move.line
    {
        my $mv = new_move();
        my $lr = $make->( 'account.move.line', move_id => $mv, name => "$stamp added invoice line", quantity => 1, price_unit => 7.0 );
        ok( $lr->ok, 'an invoice line is made by a run' ) or diag explain [ failed($lr) ];
        my $lid = $line_of->($lr);
        go( 'account.post', move => $mv );
        my $num = read1( 'account.move', $mv, 'name' )->{name};
        my $u = $undo->($lr);
        is_deeply( $u->buckets, { 'undo-create' => 1 }, 'account.move.line: the revert plans the delete while the move is posted' ) or diag explain $u->buckets;
        is( ( grep { /^account\.move\.line $lid: / } @{ $u->to_hash->{notes} } )[0], "account.move.line $lid: its move $num ($mv) is posted; Odoo deletes a line only from draft or cancel; state operations for account.move: account.post, account.cancel, account.draft", '... and the plan states the move\'s state' );
        my $e = refused { $odoo->model('account.move.line')->unlink( [$lid] ) };
        ok( $e, 'Odoo refuses the delete of that line' );
        fact( 'account.move.line unlink (move posted)', $e ? ( split /\n/, $e->message )[0] : 'allowed' );
        my $ur = apply($u);
        ok( !$ur->ok, 'account.move.line: Odoo refuses the planned delete at apply' );
        fact( 'account.move.line revert (move posted)', $ur->to_hash->{failed_changes}[0]{message} // 'none' );
        go( 'account.draft', move => $mv );
        my ( $xp, $xr ) = resume($ur);
        ok( $xr->ok && gone( 'account.move.line', $lid ), 'account.move.line: after account.draft, resume deletes the line' ) or diag explain [ failed($xr) ], $xp->buckets;
    }

    # the partner whose rank an invoice bumped is still undone
    {
        my $pr = $make->( 'res.partner', name => "OOM rank $stamp", customer_rank => 0 );
        ok( $pr->ok, 'a partner is made by a run' );
        my $pid = $line_of->($pr);
        my $j = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ] ], limit => 1 )->[0];
        my $mv = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $pid, ( $j ? ( journal_id => $j ) : () ),
            invoice_line_ids => [ [ 0, 0, { name => "$stamp rank line", quantity => 1, price_unit => 5.0 } ] ] } );
        push @moves, $mv;
        $odoo->execute_kw( 'account.move', 'action_post', [ [$mv] ] );
        my $rank = read1( 'res.partner', $pid, 'customer_rank' )->{customer_rank};
        fact( 'res.partner customer_rank', "after an invoice was posted to it: $rank (0 when made)" );
        $odoo->execute_kw( 'account.move', 'button_draft', [ [$mv] ] );
        $odoo->execute_kw( 'account.move', 'button_cancel', [ [$mv] ] );
        my $u = $undo->($pr);
        ok( !( grep { $_->{bucket} eq 'changed-since' } @{ $u->changes } ), 'the partner revert is not held changed-since on customer_rank' ) or diag explain [ map { $_->{reason} } grep { $_->{action} eq 'hold' } @{ $u->changes } ];
        # the cancelled invoice still points at it; remove the invoice, then the partner goes
        eval { $odoo->model('account.move')->unlink( [$mv] ) };
        if ( gone( 'account.move', $mv ) ) {
            @moves = grep { $_ != $mv } @moves;
            my $up = $undo->($pr);
            is_deeply( $up->buckets, { 'undo-create' => 1 }, '... it plans the delete' ) or diag explain $up->buckets;
            my $ur = apply($up);
            ok( $ur->ok && gone( 'res.partner', $pid ), '... and the partner is deleted' ) or diag explain [ failed($ur) ];
        }
        else {
            my $ref = ( grep { $_->{bucket} eq 'referenced' } @{ $u->changes } ) ? 'referenced' : 'no hold';
            ok( $ref eq 'referenced', 'the cancelled invoice that Odoo keeps makes the hold referenced, not changed-since' );
            eval { $odoo->model('res.partner')->write( [$pid], { active => $F } ) };
            push @left, "res.partner $pid (archived: a cancelled invoice keeps it)";
        }
    }
}

$cleanup->();
diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
done_testing;
