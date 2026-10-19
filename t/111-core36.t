use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::DocumentsFixture;
use Odoo::Test::FakeOdoo;
use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Core::ReadContext;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# docs/specs/core-36.md offline: C-2 a context on reads (core.read and core.get), C-3 what sale.confirm reserved,
# C-4 a model without a dot (core.read, core.get, core.set, core.make, core.archive), C-5 stock.adjust through
# Odoo's inventory mode.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $T   = 1_800_000_000;
my $n   = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { $T }, ( $conf{cache_dir} ? ( cache_dir => $conf{cache_dir} ) : () ) );
}
sub run_op ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub go ( $fake, $plan, %conf ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $ctx = ctx_for( $fake, allow_writes => 1, approval => 'none', %conf );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir, $ctx );
}
sub calls_of ( $fake, $model, $method ) { grep { $_->[5] eq $model && $_->[6] eq $method } @{ $fake->object_calls } }

# ======================================================================================================================
# C-2: the context of a read
# ======================================================================================================================
my $c = sub { { type => 'char', store => 1, string => 'Char' } };
my %pfields = (
    'product.template' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(), active => { type => 'boolean', store => 1 },
        free_qty => { type => 'float', store => 0 } },
    'product.pricelist'      => { id => { type => 'integer', store => 1 }, name => $c->() },
    'product.pricelist.item' => { id => { type => 'integer', store => 1 }, name => $c->() },
);
sub pfake () {
    my $f = Odoo::Test::FakeOdoo->new( fields => \%pfields, records => {
        'product.template' => [ { id => 1, name => 'Almonds', display_name => 'Almonds', active => 1, free_qty => 37.75 },
                                { id => 2, name => 'Old', display_name => 'Old', active => 0, free_qty => 0 } ],
        'product.pricelist' => [ { id => 2, name => 'Consumer' } ], 'product.pricelist.item' => [ { id => 1, name => 'r' } ],
    } );
    $f->{clock} = $T;
    return $f;
}
{
    my @allowed = Odoo::Ops::Core::ReadContext->allowed;
    is_deeply( \@allowed, [ sort qw(warehouse location lot_id pricelist partner_id quantity lang tz active_test to_date from_date) ], 'the allowed keys are the spec\'s list' );
    for my $op (qw(core.read core.get)) {
        is( $reg->class_for($op)->params->{context}{type}, 'json', "$op takes context, a JSON object" );
    }
    my $fake = pfake();
    my $ctx  = ctx_for($fake);
    my @a    = ( model => 'product.template', fields => 'name,free_qty', ids => '1' );
    my $r = run_op( $ctx, 'core.read', @a, context => { warehouse => 2 } );
    is( $r->{rows}[0]{free_qty}, 37.75, 'a read with a context answers' );
    my ($call) = reverse calls_of( $fake, 'product.template', 'search_read' );
    is_deeply( $call->[8]{context}, { warehouse => 2 }, 'the context goes to Odoo with the call' );
    run_op( $ctx, 'core.read', @a, context => '{"warehouse": 2, "location": 18, "lot_id": 3, "partner_id": 7, "quantity": 2.5, "lang": "fr_FR", "tz": "Europe/Paris", "active_test": false, "to_date": "2026-10-19 12:00:00", "from_date": "2026-10-01"}' );
    ($call) = reverse calls_of( $fake, 'product.template', 'search_read' );
    is_deeply( [ sort keys %{ $call->[8]{context} } ], [ sort qw(warehouse location lot_id partner_id quantity lang tz active_test to_date from_date) ], 'every allowed key is sent (a JSON text too)' );
    is( $call->[8]{context}{quantity}, 2.5, '... a number as a number' );
    ok( !$call->[8]{context}{active_test}, '... a boolean as a boolean' );

    # refused
    my $e = caught { run_op( $ctx, 'core.read', @a, context => { uid => 1 } ) };
    is( ref $e && $e->kind, 'usage', 'a key outside the list is a usage error' );
    like( msg($e), qr/context key 'uid' is not allowed \(the keys are: .*warehouse/, '... naming the key and the list' );
    for my $bad ( { warehouse => 'x' }, { warehouse => 0 }, { warehouse => [1] }, { quantity => 'many' }, { lang => 'a b' }, { to_date => 'yesterday' }, { active_test => 'maybe' }, { tz => '' } ) {
        my ( $k, $v ) = %$bad;
        like( msg( caught { run_op( $ctx, 'core.read', @a, context => $bad ) } ), qr/context\.\Q$k\E must/, "context.$k " . ( ref $v ? 'a list' : "'$v'" ) . ' is refused' );
    }
    like( msg( caught { run_op( $ctx, 'core.read', @a, context => '[1]' ) } ), qr/context must be a JSON object/, 'a context that is not an object is refused' );
    like( msg( caught { run_op( $ctx, 'core.get', model => 'product.template', id => 1, context => { nope => 1 } ) } ), qr/core\.get: context key 'nope' is not allowed/, 'core.get refuses the same way' );

    # pricelist: the parameter is context.pricelist
    run_op( $ctx, 'core.read', @a, pricelist => 2 );
    ($call) = reverse calls_of( $fake, 'product.template', 'search_read' );
    is( $call->[8]{context}{pricelist}, 2, 'the pricelist parameter sends context.pricelist' );
    run_op( $ctx, 'core.read', @a, context => { pricelist => 2 } );
    ($call) = reverse calls_of( $fake, 'product.template', 'search_read' );
    is( $call->[8]{context}{pricelist}, 2, 'context.pricelist sends the same' );
    run_op( $ctx, 'core.read', @a, pricelist => 2, context => { pricelist => 2, warehouse => 1 } );
    like( msg( caught { run_op( $ctx, 'core.read', @a, pricelist => 2, context => { pricelist => 3 } ) } ), qr/pricelist 2 and context\.pricelist 3 are different/, 'both given and different is refused' );
    like( msg( caught { run_op( $ctx, 'core.read', @a, archived => 1, context => { active_test => 1 } ) } ), qr/archived includes inactive records and context\.active_test is true/, 'archived against active_test true is refused' );
    run_op( $ctx, 'core.read', @a, archived => 1, context => { warehouse => 1 } );
    ($call) = reverse calls_of( $fake, 'product.template', 'search_read' );
    ok( !$call->[8]{context}{active_test}, 'archived with a context still lifts active_test' );
    is( $call->[8]{context}{warehouse}, 1, '... and sends the context' );

    # core.get
    my $g = run_op( $ctx, 'core.get', model => 'product.template', id => 1, fields => 'free_qty', context => { warehouse => 2 } );
    is( $g->{rows}[0]{free_qty}, 37.75, 'core.get takes the context' );
    ($call) = reverse calls_of( $fake, 'product.template', 'search_read' );
    is( $call->[8]{context}{warehouse}, 2, '... and sends it' );
    ok( !$call->[8]{context}{active_test}, '... with active_test false as before' );
}

# the data cache keys on the context
{
    my $fake = pfake();
    my $dir  = "$tmp/cache1";
    my $ctx  = ctx_for( $fake, data_cache => 1, cache_dir => $dir );
    my @a    = ( model => 'product.template', fields => 'name', ids => '1', max_age => 60 );
    my $r1 = run_op( $ctx, 'core.read', @a, context => { warehouse => 1 } );
    my $r2 = run_op( $ctx, 'core.read', @a, context => { warehouse => 1 } );
    is( [ $r1->{cached}, $r2->{cached} ]->[1], 1, 'the same read with the same context is answered from the cache' );
    my $r3 = run_op( $ctx, 'core.read', @a, context => { warehouse => 2 } );
    is( $r3->{cached}, 0, 'the same read for another warehouse is not' );
    my $r4 = run_op( $ctx, 'core.read', @a, context => { location => 5, warehouse => 1 } );
    is( $r4->{cached}, 0, '... nor with another key' );
    my $r5 = run_op( $ctx, 'core.read', @a, context => { warehouse => 1, location => 5 } );
    is( $r5->{cached}, 1, 'the order of the keys is no difference' );
    my $r6 = run_op( $ctx, 'core.read', @a );
    is( $r6->{cached}, 0, 'a read with no context is another answer' );
    my $r7 = run_op( $ctx, 'core.read', @a, pricelist => 2 );
    my $r8 = run_op( $ctx, 'core.read', @a, context => { pricelist => 2 } );
    is( $r8->{cached}, 1, 'the pricelist parameter and context.pricelist are one key' );
}

# ======================================================================================================================
# C-4: a model without a dot
# ======================================================================================================================
{
    my $fake = Odoo::Test::FakeOdoo->new(
        fields => { website => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(), active => { type => 'boolean', store => 1 } },
            'res.users' => { id => { type => 'integer', store => 1 }, name => $c->(), login => $c->() } },
        records => { website => [ { id => 1, name => 'Shop', display_name => 'Shop', active => 1 } ] } );
    my $ctx = ctx_for($fake);
    my $r = run_op( $ctx, 'core.read', model => 'website', fields => 'name' );
    is( $r->{rows}[0]{name}, 'Shop', 'core.read reads a model without a dot' );
    is( run_op( $ctx, 'core.get', model => 'website', id => 1, fields => 'name' )->{rows}[0]{name}, 'Shop', 'core.get does' );
    my $plan = run_op( $ctx, 'core.set', model => 'website', id => 1, 'set.name' => 'Corner Shop' );
    is( $plan->buckets->{write} // $plan->buckets->{set} // scalar( keys %{ $plan->buckets } ), 1, 'core.set plans it' );
    my ($res) = go( $fake, $plan );
    is( $res->{counts}{done}, 1, '... applies it (the guard\'s scope names the model)' );
    is( $fake->record( website => 1 )->{name}, 'Corner Shop', '... and Odoo holds the value' );
    my $mk = run_op( $ctx, 'core.make', model => 'website', 'set.name' => 'Outlet' );
    my ($mres) = go( $fake, $mk );
    is( $mres->{counts}{done}, 1, 'core.make makes one' );
    is( scalar @{ $fake->all_ids('website') }, 2, '... and it is there' );
    my $ar = run_op( $ctx, 'core.archive', model => 'website', ids => '2' );
    is( $ar->input_count, 1, 'core.archive plans it' ) or diag explain $ar;

    like( msg( caught { run_op( $ctx, 'core.read', model => 'Web Site' ) } ), qr/model must be a model name such as res\.partner or website/, 'a name of the wrong shape is still refused' );
    like( msg( caught { run_op( $ctx, 'core.read', model => 'nosuch' ) } ), qr/unknown model nosuch/, 'a model the server lacks is Odoo\'s answer, as for a dotted one' );
    like( msg( caught { run_op( $ctx, 'core.set', model => 'nosuch', id => 1, 'set.name' => 'x' ) } ), qr/nosuch/, 'core.set says the same' );
    ok( Odoo::Ops::Operation->is_model_name('website') && Odoo::Ops::Operation->is_model_name('res.partner') && !Odoo::Ops::Operation->is_model_name('res..partner') && !Odoo::Ops::Operation->is_model_name('Res.Partner'),
        'is_model_name: the shape' );
}

# ======================================================================================================================
# C-3: what a confirm reserved
# ======================================================================================================================
sub sale_world ( $series, %o ) {
    my ( $fake, $fx ) = Odoo::Test::DocumentsFixture->fake( series => $series );
    my $reserved = $series == 16 ? 'reserved_qty' : 'quantity_product_uom';
    my $f = sub { { type => 'float', store => 1 } };
    my $m2o = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
    $fake->{fields}{'stock.move'} = { sale_line_id => $m2o->('sale.order.line'), product_id => $m2o->('product.product'), product_qty => $f->(), state => { type => 'selection', store => 1 } };
    $fake->{fields}{'stock.move.line'} = { move_id => $m2o->('stock.move'), lot_id => $m2o->('stock.lot'), location_id => $m2o->('stock.location'), $reserved => $f->() };
    $fake->{fields}{'sale.order.line'} = { order_id => $m2o->('sale.order'), product_id => $m2o->('product.product') };
    $fake->{fields}{'ir.module.module'} = { name => { type => 'char', store => 1 }, state => { type => 'char', store => 1 } };
    $fake->insert( 'ir.module.module', { name => 'sale', state => 'installed' } );
    $fake->insert( 'ir.module.module', { name => 'sale_stock', state => 'installed' } ) if !$o{no_sale_stock};
    $fake->{fields}{'stock.lot'}      = { name => { type => 'char', store => 1 } };
    $fake->{fields}{'stock.location'} = { name => { type => 'char', store => 1 } };
    $fake->{fields}{'product.product'} = { name => { type => 'char', store => 1 } };
    $fake->insert( 'stock.lot', { id => 3, name => 'LOT-3' } );
    $fake->insert( 'stock.location', { id => 18, name => 'SHOP/Stock' } );
    $fake->insert( 'stock.location', { id => 19, name => 'SHOP/Stock/B1' } );
    $fake->insert( 'product.product', { id => $_, name => "P$_" } ) for 5, 6, 7;
    $fake->insert( 'res.partner', { id => 1, name => 'Alice' } );
    for my $oid ( 10, 11 ) { $fake->insert( 'sale.order', { id => $oid, name => "S000$oid", state => 'draft', partner_id => 1 } ) }
    $fake->insert( 'sale.order.line', { id => $_->[0], order_id => $_->[1], product_id => $_->[2] } ) for [ 101, 10, 5 ], [ 102, 10, 6 ], [ 111, 11, 7 ];
    # what Odoo's confirm makes: the moves, reserved from what is free
    my $orig = $fake->{methods}{'sale.order.action_confirm'};
    $fake->{methods}{'sale.order.action_confirm'} = sub ( $fk, $args, $kw ) {
        my $r = $orig->( $fk, $args, $kw );
        for my $oid ( @{ $args->[0] } ) {
            next if $oid != 10;
            my $m1 = $fk->insert( 'stock.move', { sale_line_id => 101, product_id => 5, product_qty => 3, state => 'assigned' } );
            $fk->insert( 'stock.move.line', { move_id => $m1, lot_id => 3, location_id => 18, $reserved => 3 } );
            my $m2 = $fk->insert( 'stock.move', { sale_line_id => 102, product_id => 6, product_qty => 5, state => 'partially_available' } );
            $fk->insert( 'stock.move.line', { move_id => $m2, lot_id => 3, location_id => 18, $reserved => 1.5 } );
            $fk->insert( 'stock.move.line', { move_id => $m2, lot_id => undef, location_id => 19, $reserved => 0.5 } );
            my $m3 = $fk->insert( 'stock.move', { sale_line_id => 102, product_id => 6, product_qty => 4, state => 'cancel' } );
        }
        return $r;
    };
    return $fake;
}
for my $series ( 16, 18, 19 ) {
    subtest "sale.confirm reports what it reserved on $series" => sub {
        my $fake = sale_world($series);
        my $ctx  = ctx_for($fake);
        my $plan = run_op( $ctx, 'sale.confirm', order => 10 );
        is( $plan->changes->[0]{bucket}, 'transition', 'the plan is the transition' );
        ok( ref $plan->changes->[0]{vals}{reservation} eq 'HASH', '... and carries what it will read after' );
        ok( ( grep { $_->[0] eq 'stock.move' && $_->[1] eq 'search_read' } @{ $plan->changes->[0]{calls} } ), '... and declares those calls' );
        my ( $res ) = go( $fake, $plan );
        is( $res->{counts}{done}, 1, 'the confirm is applied' );
        my $rv = $res->{custom}[0]{returned};
        diag explain $rv if !$rv->{reservation};
        is( $rv->{state}, 'sale', 'the state is read as before' );
        my $r = $rv->{reservation};
        is( $r->{fully_reserved}, 0, 'one line is short: fully_reserved 0' );
        is( $r->{moves}, 2, 'two moves count (the cancelled one does not)' );
        my ( $l1, $l2 ) = @{ $r->{order_lines} };
        is_deeply( [ @$l1{qw(order_line product_id demand reserved state)} ], [ 101, 5, 3, 3, 'assigned' ], 'a line fully reserved: product, demand, reserved, state' );
        is_deeply( $l1->{lines}, [ { lot => 3, lot_name => 'LOT-3', location => 18, location_name => 'SHOP/Stock', quantity => 3 } ], '... and its lot, location and quantity' );
        is_deeply( [ @$l2{qw(order_line product_id demand reserved state)} ], [ 102, 6, 5, 2, 'partially_available' ], 'a short line says demand and reserved' );
        is( scalar @{ $l2->{lines} }, 2, '... with each move line' );
        is_deeply( $l2->{lines}[1], { lot => undef, lot_name => undef, location => 19, location_name => 'SHOP/Stock/B1', quantity => 0.5 }, '... a move line with no lot has none' );
        is( scalar @{ $l2->{moves} }, 2, 'the cancelled move is listed with its state' );
        is( $l2->{moves}[1]{state}, 'cancel', '... as cancelled' );
        # the journal carries it too
        my ( undef, $entries ) = Odoo::Ops::Journal->read( $res->{journal} );
        is( $entries->[0]{returned}{reservation}{moves}, 2, 'the journal holds the report' );
    };
}
{
    # an order with nothing to deliver
    my $fake = sale_world(16);
    my ($res) = go( $fake, run_op( ctx_for($fake), 'sale.confirm', order => 11 ) );
    my $r = $res->{custom}[0]{returned}{reservation};
    is_deeply( [ $r->{fully_reserved}, $r->{moves}, scalar @{ $r->{order_lines} } ], [ 0, 0, 0 ], 'an order with no move reads fully_reserved 0 and moves 0' );
    # a server without sale_stock: nothing is read, nothing is claimed
    my $f2 = sale_world( 16, no_sale_stock => 1 );
    my $p2 = run_op( ctx_for($f2), 'sale.confirm', order => 10 );
    ok( !exists $p2->changes->[0]{vals}{reservation}, 'without sale_stock the plan reads no reservation' );
    my ($r2) = go( $f2, $p2 );
    ok( !exists $r2->{custom}[0]{returned}{reservation} && !exists $r2->{custom}[0]{returned}{reservation_not_read}, '... and the result says none' );
    is( scalar( calls_of( $f2, 'stock.move', 'search_read' ) ), 0, '... and no move was read' );
    # a confirm that is not a confirm (already confirmed) holds as before
    my $f3 = sale_world(16);
    $f3->{data}{'sale.order'}{10}{state} = 'sale';
    is( run_op( ctx_for($f3), 'sale.confirm', order => 10 )->changes->[0]{bucket}, 'already', 'an order already confirmed is held as before' );
    # a read that fails does not undo the confirm
    my $f4 = sale_world(16);
    $f4->{fail}{'stock.move.line.search_read'} = Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError', message => 'no move lines for you' );
    my ($r4) = go( $f4, run_op( ctx_for($f4), 'sale.confirm', order => 10 ) );
    is( $r4->{counts}{done}, 1, 'a reservation that cannot be read leaves the confirm done' );
    like( $r4->{custom}[0]{returned}{reservation_not_read}, qr/no move lines for you/, '... and says why' );
}

# ======================================================================================================================
# C-5: stock.adjust
# ======================================================================================================================
sub adjust_fake () {
    my $f = Odoo::Test::StockFixture->new;
    $f->{methods}{'stock.quant.create'} = sub ( $fk, $args, $kw ) {
        my $v = { %{ $args->[0] } };
        die "fake: not in inventory mode\n" if !$kw->{context}{inventory_mode};
        my $count = delete $v->{inventory_quantity};
        my ($q) = grep { $_->{product_id} == $v->{product_id} && $_->{location_id} == $v->{location_id} && ( $_->{lot_id} // 0 ) == ( $v->{lot_id} // 0 ) && ( $_->{package_id} // 0 ) == ( $v->{package_id} // 0 ) }
            map { $fk->{data}{'stock.quant'}{$_} } @{ $fk->all_ids('stock.quant') };
        my $id = $q ? $q->{id} : $fk->insert( 'stock.quant', { %$v, quantity => 0, reserved_quantity => 0 } );
        $fk->{data}{'stock.quant'}{$id}{inventory_quantity} = $count;
        $fk->{data}{'stock.quant'}{$id}{inventory_quantity_set} = 1;
        $fk->{inventory_names}{$id} = $kw->{context}{inventory_name};
        return $id;
    };
    $f->{methods}{'stock.quant.action_apply_inventory'} = sub ( $fk, $args, $kw ) {
        return { type => 'ir.actions.act_window', res_model => 'stock.inventory.conflict', target => 'new' } if $fk->{adjust_wizard};
        for my $id ( @{ $args->[0] } ) {
            my $q = $fk->{data}{'stock.quant'}{$id};
            $q->{quantity} = $q->{inventory_quantity};
            $q->{inventory_quantity_set} = 0;
        }
        return JSON::PP::true;
    };
    return $f;
}
sub quant_of ( $fake, $pid, $loc, $lot, $pkg = undef ) {
    my ($q) = grep { $_->{product_id} == $pid && $_->{location_id} == $loc && ( $_->{lot_id} // 0 ) == ( $lot // 0 ) && ( $_->{package_id} // 0 ) == ( $pkg // 0 ) } map { $fake->record( 'stock.quant', $_ ) } @{ $fake->all_ids('stock.quant') };
    return $q;
}
{
    ok( $reg->class_for('stock.adjust')->writes, 'stock.adjust is a write operation' );
    my @b = map { $_->{name} } @{ $reg->class_for('stock.adjust')->buckets };
    is_deeply( \@b, [qw(adjust unchanged)], 'it declares its buckets' );
    my $fake = adjust_fake();
    my $ctx  = ctx_for($fake);
    my @rows = (
        { product => 'P30', location => 'WH/Stock', lot => 'L3', quantity => '9.5' },           # quant 6: 4 loose in lot L3, counted 9.5
        { product => 'C40', location => 'WH/Stock/Bay A', lot => 'L1', quantity => '5' },      # no loose quant: made
        { product => 'P30', location => 'WH/Stock', lot => 'L3', package => 'PAL-4', quantity => '3' },   # quant 7 holds 3: unchanged
    );
    my $plan = run_op( $ctx, 'stock.adjust', reason => 'count 2026-10-19', rows => \@rows );
    is_deeply( $plan->buckets, { adjust => 2, unchanged => 1 }, 'a plan sorts its rows: two are counted, one already holds the count' );
    my ($a1) = grep { $_->{bucket} eq 'adjust' } @{ $plan->changes };
    is( $a1->{kind}, 'adjust', 'a count is a custom change of kind adjust' );
    like( $a1->{line}, qr/-> 9\.5/, '... its line says the counted quantity' );
    ok( ( grep { $_->[1] eq 'action_apply_inventory' } @{ $a1->{calls} } ), '... and declares action_apply_inventory' );
    my ( $res, $dir ) = go( $fake, $plan );
    is_deeply( [ @{ $res->{counts} }{qw(done skipped)} ], [ 2, 1 ], 'applied: two done, one skipped' );
    is( $res->{invariants_failed}, 0, 'no invariant failed' );
    is( scalar @{ $res->{invariants} }, 0, 'and the lot-totals invariant, which a count changes by design, judged nothing' );
    is( quant_of( $fake, 2, 1, 3 )->{quantity}, 9.5, 'the quant holds the counted quantity' );
    my $made = quant_of( $fake, 1, 5, 1 );
    is( $made->{quantity}, 5, 'a missing quant is made by Odoo and holds it' );
    is( $fake->{inventory_names}{ $made->{id} }, 'count 2026-10-19', 'the reason is the inventory name' );
    my ( undef, $entries ) = Odoo::Ops::Journal->read( $res->{journal} );
    my ($e1) = grep { ( $_->{key} // '' ) =~ /:2:1:3:0\z/ } @$entries;
    is( $e1->{returned}{quantity}, 9.5, 'the journal says what was read back' );
    is( $e1->{returned}{lot_total_before}, 6, '... and the lot\'s total over the internal locations before' );
    is( $e1->{returned}{lot_total_after}, 11.5, '... and after (a count changes it by its difference, 5.5)' );
    ok( $res->{verified} == 2 && !$res->{not_verified}, 'both changes are verified' );

    # the same plan again counts nothing: every row holds its count
    my $again = run_op( $ctx, 'stock.adjust', reason => 'again', rows => \@rows );
    is_deeply( $again->buckets, { unchanged => 3 }, 'a second plan of the same counts finds every row unchanged' );

    # a revert is a counter-adjustment to the quantity before
    my $undo = Odoo::Ops::Runner->revert_plan( $ctx, $res->{journal} );
    is( scalar @{ $undo->changes }, 2, 'the revert plans one change for each count done' );
    is_deeply( [ sort map { $_->{bucket} } @{ $undo->changes } ], [qw(undo-adjust undo-adjust)], '... counter-adjustments' );
    my ($u1) = grep { $_->{vals}{product} == 2 } @{ $undo->changes };
    is( $u1->{vals}{counted}, 4, 'one counts the quantity that was on hand before' );
    is_deeply( $u1->{before}, { quantity => 9.5 }, '... from the quantity the run left' );
    my ($ures) = go( $fake, $undo );
    is( $ures->{counts}{done}, 2, 'the revert is applied' );
    is( quant_of( $fake, 2, 1, 3 )->{quantity}, 4, 'the quantity is back as it was' );
    is( $fake->record( 'stock.quant', $made->{id} )->{quantity}, 0, 'the quant the count made is counted back to nothing' );

    # a count moved since: the revert is stale, not applied over it
    my ($res2) = go( $fake, run_op( $ctx, 'stock.adjust', reason => 'second', rows => [ { product => 'P30', location => 'WH/Stock', lot => 'L3', quantity => '12' } ] ) );
    quant_of( $fake, 2, 1, 3 )->{quantity} = 13;
    my $undo2 = Odoo::Ops::Runner->revert_plan( $ctx, $res2->{journal} );
    my $se = caught { go( $fake, $undo2 ) };
    is( ref $se && $se->code, 'stale', 'a revert of a count that moved since is stale' );
    is( quant_of( $fake, 2, 1, 3 )->{quantity}, 13, '... and the quant is as it was found' );

    # Odoo asks a question instead of applying
    my $wf = adjust_fake();
    $wf->{adjust_wizard} = 1;
    my ($wres) = go( $wf, run_op( ctx_for($wf), 'stock.adjust', reason => 'w', rows => [ { product => 'P30', location => 'WH/Stock', lot => 'L3', quantity => '20' } ] ) );
    is( $wres->{counts}{failed}, 1, 'a wizard instead of an apply fails the change' );
    like( $wres->{failed_changes}[0]{message}, qr/opened stock\.inventory\.conflict/, '... naming the wizard' );

    # a quant that has more than one record
    my $df = adjust_fake();
    $df->insert( 'stock.quant', { product_id => 2, lot_id => 3, location_id => 1, package_id => undef, quantity => 1, reserved_quantity => 0 } );
    my $dp = run_op( ctx_for($df), 'stock.adjust', reason => 'd', rows => [ { product => 'P30', location => 'WH/Stock', lot => 'L3', quantity => '1' } ] );
    is( $dp->changes->[0]{bucket}, 'ambiguous', 'two quants for one key are held ambiguous' );
    is( $dp->changes->[0]{action}, 'hold', '... as a hold' );

    # usage
    for my $case (
        [ 'a quantity that is no number', [ { product => 'P30', location => 'WH/Stock', quantity => 'lots' } ], qr/row 1: key 'quantity' must be a number of 0 or more/ ],
        [ 'a negative quantity', [ { product => 'P30', location => 'WH/Stock', quantity => '-1' } ], qr/must be a number of 0 or more/ ],
        [ 'an unknown product', [ { product => 'NOPE', location => 'WH/Stock', quantity => '1' } ], qr/no product with default_code 'NOPE'/ ],
        [ 'an unknown location', [ { product => 'P30', location => 'Nowhere', quantity => '1' } ], qr/no location named 'Nowhere'/ ],
        [ 'a location that is not internal', [ { product => 'P30', location => 'Partners/Customers', quantity => '1' } ], qr/is not an internal location/ ],
        [ 'an unknown lot', [ { product => 'P30', location => 'WH/Stock', lot => 'NOLOT', quantity => '1' } ], qr/no lot 'NOLOT' of P30/ ],
        [ 'an unknown package', [ { product => 'P30', location => 'WH/Stock', package => 'NOPAL', quantity => '1' } ], qr/no package named 'NOPAL'/ ],
        [ 'a quant counted twice', [ { product => 'P30', location => 'WH/Stock', quantity => '1' }, { product => 'P30', location => 'WH/Stock', quantity => '2' } ], qr/row 2: counts the same quant as row 1/ ],
        [ 'no rows', [], qr/holds no rows|must be a list|rows/ ],
    ) {
        my ( $what, $rows, $re ) = @$case;
        like( msg( caught { run_op( ctx_for(adjust_fake()), 'stock.adjust', reason => 'u', rows => $rows ) } ), $re, "$what is refused" );
    }
    like( msg( caught { run_op( ctx_for(adjust_fake()), 'stock.adjust', rows => \@rows ) } ), qr/parameter 'reason' is required/, 'the reason is required' );
}

done_testing;
