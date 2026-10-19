use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

# docs/specs/core-36.md live, on a disposable Odoo. One series per run, one run at a time.
#
#   ODOO_OOM_LIVE_CORE36=1 ODOO_OOM_OPS_CONF=<administrator ops config> prove -l t/112-core36-live.t
#
# Everywhere: C-2 (a context on a read, against the figure read by hand), C-4 (a model name without a dot), C-5 (stock.adjust
# through Odoo's inventory mode, reverted) and C-3 (what sale.confirm reserved, against the move lines read by hand), on a
# stamped storable product the test makes. With ODOO_OOM_SHOP_DIR (the directory holding ops-shop16-consumer.conf,
# ops-shop16-business.conf and ops-shop16-service.conf, made by scripts/shop16-seed.pl and the service login's config) on shop16:
# C-1, an operation that acts for a person: a draft quotation made through the service credential for the consumer, the
# business customer's order refused as not-yours without a word about it, a plan applied by another person refused, the
# audit naming the person and the service login, no credential in any file.

plan skip_all => 'set ODOO_OOM_LIVE_CORE36=1 to run the core-36 live test' if ( $ENV{ODOO_OOM_LIVE_CORE36} // '' ) ne '1';
my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

$ENV{OOM_STRICT_CALLS}       = 1;    # an apply makes only the calls its change declared
$ENV{ODOO_OPS_NAMESPACES}    = 'Odoo::Test::ActingOps';
my $T = JSON::PP::true;
my $F = JSON::PP::false;

my $admin = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$admin->allow_writes;
my $tmp = tempdir( 'core36-XXXX', DIR => $admin->get('runs_dir') // '/tmp', CLEANUP => 0 );
my $reg = Odoo::Ops::Registry->new;
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : ( defined $e ? "not an error: $e" : 'no error' ) }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }

sub odoo_for ($cfg) {
    my %o = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file);
    return Odoo::Client->new( %o, api_key_file => $cfg->get('api_key_file'), transport => 'jsonrpc' ) if defined $cfg->get('api_key_file');
    my $pw = slurp( $cfg->get('password_file') );
    chomp $pw;
    return Odoo::Client->new( %o, password => $pw, transport => 'jsonrpc' );
}
my $odoo   = odoo_for($admin);
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
diag "series $series, tmp $tmp";
my $stamp = 'C36' . substr( time, -6 );

my $n = 0;
sub ctx_for ($cfg) { Odoo::Ops::Trail->reset; return Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub apply ( $ctx, $plan ) {
    my $dir = sprintf '%s/run%03d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'live-core36' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir );
}
sub admin_cfg (%o) {
    return Odoo::Ops::Config->new( ( map { $_ => $admin->get($_) } grep { defined $admin->get($_) } qw(url db login credential password_file api_key_file transport ssl_ca_file ssl_verify) ),
        runs_dir => "$tmp/runs", allow_writes => 1, approval => 'none', actor => 'live-core36', cache => 0, %o );
}
mkdir "$tmp/runs";
sub actx () { ctx_for( admin_cfg() ) }

# ---- the world: a stamped storable product, stock for it at two places -----------------------------------------------
my ($wh) = grep { $_->{code} eq ( $ENV{ODOO_OOM_CORE36_WAREHOUSE} // 'SHOP' ) } @{ $odoo->model('stock.warehouse')->search_read( [], [ 'name', 'code', 'lot_stock_id', 'delivery_steps' ], order => 'id' ) };
($wh) = @{ $odoo->model('stock.warehouse')->search_read( [], [ 'name', 'code', 'lot_stock_id', 'delivery_steps' ], order => 'id', limit => 1 ) } if !$wh;
my $stock_loc = $wh->{lot_stock_id}[0];
my $stock_name = $odoo->model('stock.location')->read_one( $stock_loc, ['complete_name'] )->{complete_name};
my $bay_name   = "$stock_name/$stamp-bay";
my ($bay) = @{ $odoo->model('stock.location')->search( [ [ 'complete_name', '=', $bay_name ] ], limit => 1 ) };
$bay //= $odoo->model('stock.location')->create( { name => "$stamp-bay", location_id => $stock_loc, usage => 'internal' } );
my $pf = $odoo->model('product.product')->fields;
my %kind = $pf->{detailed_type} ? ( detailed_type => 'product' ) : ( type => 'consu', is_storable => $T );
my $code = "$stamp-P1";
my $pid = $odoo->model('product.product')->create( { name => "$stamp Test Goods", default_code => $code, list_price => 10, %kind } );
ok( $pid, "a stamped storable product $code made in warehouse $wh->{code}" );

# ---- C-4: a model without a dot ------------------------------------------------------------------------------------------
{
    my $has_website = @{ $odoo->model('ir.model')->search( [ [ 'model', '=', 'website' ] ], limit => 1 ) };
    if ($has_website) {
        my $ctx = actx();
        my $r = run_op( $ctx, 'core.read', model => 'website', fields => 'name', limit => 1 );
        ok( $r->{count} >= 1, "C-4: core.read reads website (a model with no dot) on $series" );
        my $wid = $r->{rows}[0]{id};
        my $was = $r->{rows}[0]{name};
        is( run_op( $ctx, 'core.get', model => 'website', id => $wid, fields => 'name' )->{rows}[0]{name}, $was, 'C-4: core.get does' );
        my $plan = run_op( $ctx, 'core.set', model => 'website', id => $wid, 'set.name' => "$was $stamp" );
        my ( $res, $dir ) = apply( $ctx, $plan );
        ok( $res->ok, 'C-4: core.set of website applies and reads back' ) or diag explain $res->to_hash;
        is( $odoo->model('website')->read_one( $wid, ['name'] )->{name}, "$was $stamp", '... Odoo holds the value' );
        my $undo = Odoo::Ops::Runner->revert_plan( actx(), "$dir/journal.jsonl" );
        my ($ures) = apply( actx(), $undo );
        is( $odoo->model('website')->read_one( $wid, ['name'] )->{name}, $was, '... and a revert puts it back' );
        my $mk = run_op( $ctx, 'core.make', model => 'website', 'set.name' => "$stamp site", 'set.user_id' => $odoo->uid );
        like( join( ' ', map { $_->{action} } @{ $mk->changes } ), qr/create/, 'C-4: core.make plans a website' );
    }
    else {
        my $e = caught { run_op( actx(), 'core.read', model => 'base', fields => 'id', limit => 1 ) };
        ok( !( $e && msg($e) =~ /must be a model name/ ), "C-4: a name with no dot ('base') passes OOM's check on $series; Odoo's own answer follows" );
        diag 'website is not installed here; the dotless model read is Odoo\'s answer for base: ' . ( $e ? ( msg($e) =~ s/\s+/ /gr =~ s/^(.{0,200}).*/$1/r ) : 'rows' );
        my $e2 = caught { run_op( actx(), 'core.read', model => 'Not A Model', fields => 'id' ) };
        like( msg($e2), qr/must be a model name/, '... and a name of the wrong shape is refused' );
    }
}

# ---- C-5: stock.adjust, through Odoo's inventory mode ---------------------------------------------------------------------
my ( $adjust_res, $adjust_dir );
{
    my $ctx  = actx();
    my @rows = ( { product => $code, location => $stock_name, quantity => '15' }, { product => $code, location => $bay_name, quantity => '5.5' } );
    my $plan = run_op( $ctx, 'stock.adjust', reason => "$stamp count", rows => \@rows );
    is_deeply( $plan->buckets, { adjust => 2 }, "C-5: a plan of two counts on $series" );
    ( $adjust_res, $adjust_dir ) = apply( $ctx, $plan );
    ok( $adjust_res->ok, 'C-5: the counts apply' ) or diag explain $adjust_res->to_hash;
    is( $adjust_res->to_hash->{invariants_failed} // 0, 0, '... no invariant failed' );
    is( scalar @{ $adjust_res->to_hash->{invariants} // [] }, 0, '... and the lot-totals invariant, which a count changes by design, judged nothing' );
    my %q = map { $_->{location_id}[0] => $_->{quantity} } @{ $odoo->model('stock.quant')->search_read( [ [ 'product_id', '=', $pid ] ], [ 'location_id', 'quantity' ] ) };
    is( $q{$stock_loc}, 15, "... Odoo holds 15 in $stock_name" );
    is( $q{$bay}, 5.5, '... and 5.5 in the bay' );
    my @ml = @{ $odoo->model('stock.move.line')->search_read( [ [ 'product_id', '=', $pid ] ], [ 'reference', 'state', 'location_id', 'location_dest_id' ] ) };
    ok( scalar( grep { $_->{state} eq 'done' } @ml ) == 2, '... Odoo made two inventory move lines, done' );
    diag 'the move reference: ' . join( ' | ', map { $_->{reference} // '' } @ml );
    my ( undef, $entries ) = Odoo::Ops::Journal->read( $adjust_res->to_hash->{journal} );
    my ($e1) = grep { ( $_->{returned}{counted} // 0 ) == 15 } @$entries;
    is( $e1->{returned}{lot_total_after} - $e1->{returned}{lot_total_before}, 15, '... the journal says the lot total moved by the count' );
    my $again = run_op( $ctx, 'stock.adjust', reason => "$stamp again", rows => \@rows );
    is_deeply( $again->buckets, { unchanged => 2 }, '... a second plan finds both unchanged' );
}

# ---- C-2: a context on a read, against the figure read by hand -----------------------------------------------------------
{
    my $ctx = actx();
    my %by_hand = (
        warehouse => $odoo->model('product.product')->read( [$pid], ['qty_available'], context => { warehouse => $wh->{id} } )->[0]{qty_available},
        location  => $odoo->model('product.product')->read( [$pid], ['qty_available'], context => { location => $bay } )->[0]{qty_available},
        none      => $odoo->model('product.product')->read( [$pid], ['qty_available'] )->[0]{qty_available},
    );
    is( $by_hand{warehouse}, 20.5, 'C-2: read by hand, the warehouse holds 20.5' );
    is( $by_hand{location}, 5.5, '... the bay 5.5' );
    my $w = run_op( $ctx, 'core.read', model => 'product.product', ids => $pid, fields => 'qty_available,free_qty', context => { warehouse => $wh->{id} } );
    is( $w->{rows}[0]{qty_available}, $by_hand{warehouse}, 'C-2: core.read with context.warehouse gives the figure read by hand' );
    my $l = run_op( $ctx, 'core.read', model => 'product.product', ids => $pid, fields => 'qty_available', context => { location => $bay } );
    is( $l->{rows}[0]{qty_available}, 5.5, '... context.location gives the bay\'s' );
    my $g = run_op( $ctx, 'core.get', model => 'product.product', id => $pid, fields => 'qty_available', context => { warehouse => $wh->{id} } );
    is( $g->{rows}[0]{qty_available}, $by_hand{warehouse}, '... and core.get the same' );
    my $nc = run_op( $ctx, 'core.read', model => 'product.product', ids => $pid, fields => 'qty_available' );
    is( $nc->{rows}[0]{qty_available}, $by_hand{none}, '... with no context, the figure across every warehouse' );
    my $e = caught { run_op( $ctx, 'core.read', model => 'product.product', ids => $pid, fields => 'id', context => { uid => 1 } ) };
    like( msg($e), qr/context key 'uid' is not allowed/, '... a key outside the list is refused, naming it' );
    # the data cache keys on the context: live
    my $cc = ctx_for( admin_cfg( data_cache => 1, cache => 1, cache_dir => "$tmp/cache" ) );
    my @a = ( model => 'product.product', ids => $pid, fields => 'name', max_age => 30 );
    run_op( $cc, 'core.read', @a, context => { warehouse => $wh->{id} } );
    is( run_op( $cc, 'core.read', @a, context => { warehouse => $wh->{id} } )->{cached}, 1, '... the data cache answers the same context from a file' );
    is( run_op( $cc, 'core.read', @a, context => { location => $bay } )->{cached}, 0, '... and not another context' );
    diag 'by hand: ' . join( ', ', map { "$_=$by_hand{$_}" } sort keys %by_hand );
}

# the survey's almonds (docs/reviews/ecommerce-survey-16-2026-10.md, probe 4.3): 37.75 kg in the shop warehouse, 137.75 across both
{
    my ($alm) = @{ $odoo->model('product.product')->search( [ [ 'default_code', '=', 'SHP-ALM-KG' ] ], limit => 1 ) };
    SKIP: {
        skip 'the survey\'s almonds (SHP-ALM-KG) are not on this instance', 4 if !$alm || $wh->{code} ne 'SHOP';
        my $ctx = actx();
        my $by_hand = $odoo->model('product.product')->read( [$alm], [ 'qty_available', 'free_qty' ], context => { warehouse => $wh->{id} } )->[0];
        my $across  = $odoo->model('product.product')->read( [$alm], ['qty_available'] )->[0]{qty_available};
        my $r = run_op( $ctx, 'core.read', model => 'product.product', ids => $alm, fields => 'qty_available,free_qty', context => { warehouse => $wh->{id} } );
        is( $r->{rows}[0]{qty_available}, $by_hand->{qty_available}, 'C-2: the shop warehouse\'s figure through core.read equals the figure read by hand' );
        is( $r->{rows}[0]{free_qty}, $by_hand->{free_qty}, '... free_qty too' );
        my $n = run_op( $ctx, 'core.read', model => 'product.product', ids => $alm, fields => 'qty_available' );
        is( $n->{rows}[0]{qty_available}, $across, '... and with no context the figure across every warehouse' );
        is_deeply( [ $r->{rows}[0]{qty_available}, $n->{rows}[0]{qty_available} ], [ 37.75, 137.75 ], '... which are the survey\'s 37.75 and 137.75' );
        diag "almonds: shop qty_available $r->{rows}[0]{qty_available}, free_qty $r->{rows}[0]{free_qty}; across $across";
    }
}

# ---- C-3: what a confirm reserved, against the move lines read by hand -------------------------------------------------------
{
    my $partner = $odoo->model('res.partner')->create( { name => "$stamp Buyer" } );
    my $mk = sub ($qty) {
        return $odoo->model('sale.order')->create( { partner_id => $partner, warehouse_id => $wh->{id}, order_line => [ [ 0, 0, { product_id => $pid, product_uom_qty => $qty } ] ] } );
    };
    my $o1 = $mk->(12);
    my $o2 = $mk->(20);
    my $ctx = actx();
    # in a warehouse that delivers in one step the order's move is reserved at once; in two or three steps the order's move is the last
    # step, waiting for the picking upstream, and the line's moves hold nothing: the report says what the line's moves hold either way
    my $one_step = ( $wh->{delivery_steps} // '' ) eq 'ship_only';
    diag "warehouse $wh->{code} delivers in: $wh->{delivery_steps}";
    for my $case ( [ $o1, 12, 1 ], [ $o2, 20, 0 ] ) {
        my ( $oid, $qty, $full ) = @$case;
        my $plan = run_op( $ctx, 'sale.confirm', order => $oid );
        my ( $res, $dir ) = apply( $ctx, $plan );
        ok( $res->ok, "C-3: order of $qty confirmed" ) or diag explain $res->to_hash;
        my $rv = $res->to_hash->{custom}[0]{returned};
        ok( ref $rv->{reservation} eq 'HASH', '... and the result carries the reservation' ) or diag explain $rv;
        my $r = $rv->{reservation};
        # the ground truth: the move lines of the order's moves, read by hand
        my @mv = @{ $odoo->model('stock.move')->search_read( [ [ 'sale_line_id.order_id', '=', $oid ] ], [ 'product_qty', 'state', 'move_line_ids' ] ) };
        my $line_field = $series == 16 ? 'reserved_qty' : 'quantity_product_uom';
        my @ml = @mv ? @{ $odoo->model('stock.move.line')->search_read( [ [ 'move_id', 'in', [ map { $_->{id} } @mv ] ] ], [ 'move_id', 'lot_id', 'location_id', $line_field ] ) } : ();
        my ( $demand, $reserved ) = ( 0, 0 );
        $demand += $_->{product_qty} for grep { $_->{state} ne 'cancel' } @mv;
        $reserved += $_->{$line_field} for @ml;
        is( $r->{order_lines}[0]{demand}, $demand, "... demand is the moves' product_qty read by hand ($demand)" );
        is( $r->{order_lines}[0]{reserved}, $reserved, "... reserved is the move lines' reserved quantity read by hand ($reserved)" );
        my $expect = @mv && $reserved + 1e-7 >= $demand ? 1 : 0;
        is( $r->{fully_reserved}, $expect, "... fully_reserved is $expect, as the moves read by hand say" );
        is( $r->{fully_reserved}, $full, '... which is what an order of ' . $qty . ' against 20.5 on hand is in a one-step warehouse' ) if $one_step;
        is( $r->{order_lines}[0]{product_id}, $pid, '... the product is the order line\'s' );
        is_deeply( [ sort { $a->{location} <=> $b->{location} } map { { location => $_->{location}, quantity => $_->{quantity} } } @{ $r->{order_lines}[0]{lines} } ],
            [ sort { $a->{location} <=> $b->{location} } map { { location => $_->{location_id}[0], quantity => $_->{$line_field} + 0 } } @ml ],
            '... and its lines are the move lines (location and quantity)' );
        diag "order $oid: " . JSON::PP->new->canonical->encode( { map { $_ => $r->{$_} } qw(fully_reserved moves) } ) . " state $r->{order_lines}[0]{state}";
    }
}

# ---- C-1: an operation that acts for a person (shop16) --------------------------------------------------------------------------
my $shopdir = $ENV{ODOO_OOM_SHOP_DIR} // '';
SKIP: {
    skip 'set ODOO_OOM_SHOP_DIR (the consumer, business and service configs of shop16) to run C-1', 1 if !-r "$shopdir/ops-shop16-service.conf";
    my %conf = map { $_ => "$shopdir/ops-shop16-$_.conf" } qw(consumer business service);
    my $svc  = Odoo::Ops::Config->load( $conf{service} );
    my $svc_pw = slurp( $svc->get('password_file') );
    chomp $svc_pw;
    my %pw;
    for my $role (qw(consumer business)) { my $c = Odoo::Ops::Config->load( $conf{$role} ); $pw{$role} = slurp( $c->get('password_file') ); chomp $pw{$role} }
    my $audit = "$tmp/c1-audit.jsonl";
    my $cfg0;    # one config for every person: the credential is each person's own, as oomd's is, so a plan's instance is one
    my $cfg_for = sub ($role, %o) {
        my $c = Odoo::Ops::Config->load( $conf{$role} );
        return Odoo::Ops::Config->new( ( map { $_ => $c->get($_) } grep { defined $c->get($_) } qw(url db login credential password_file ssl_ca_file ssl_verify) ),
            runs_dir => "$tmp/runs-$role", allow_writes => 1, approval => 'none', actor => "live-core36:$role", cache => 0,
            act_as_conf => $conf{service}, audit_log => $audit, audit_level => 'transaction', %o );
    };
    mkdir "$tmp/runs-$_" for qw(consumer business);
    my $ctx_as = sub ($role) {
        Odoo::Ops::Trail->reset;
        my $c = Odoo::Ops::Config->load( $conf{$role} );
        return Odoo::Ops::Context->new( config => ( $cfg0 //= $cfg_for->('consumer') ), credential => { login => $c->get('login'), password => $pw{$role} } );
    };
    my $svc_odoo = odoo_for($svc);
    my $svc_uid  = $svc_odoo->uid;
    my $groups = $svc_odoo->model('res.users')->read_one( $svc_uid, [ $svc_odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id' ] );
    ok( $svc_uid, 'C-1: the service login signs in (uid ' . $svc_uid . ')' );

    my $alice = $ctx_as->('consumer');
    my $who = run_op( $alice, 'acting.who' );
    isnt( $who->{person}{uid}, $svc_uid, 'C-1: the person is not the service login' );
    is( $who->{client_uid}, $who->{person}{uid}, '... client is the person\'s own' );
    is( $who->{service_uid}, $svc_uid, '... service_client is the service login\'s' );
    my $alice_partner = $who->{person}{partner_id};
    my $alice_login   = $who->{person}{login};
    diag "the consumer is $alice_login, partner $alice_partner, commercial $who->{person}{commercial_partner_id}";

    # a draft quotation through the service credential, for the consumer
    my $plan = run_op( $alice, 'acting.basket', note => "$stamp basket" );
    is( $plan->acts_for->{uid}, $who->{person}{uid}, 'C-1: the plan records the person' );
    is( $plan->acts_for->{via}, $svc->get('login'), '... and the service login' );
    my ( $res, $dir ) = apply( $alice, $plan );
    ok( $res->ok, 'C-1: the consumer applies it; the service credential makes the quotation' ) or diag explain $res->to_hash;
    my ($oid) = @{ $res->to_hash->{created}{'sale.order'} // [] };
    my $order = $odoo->model('sale.order')->read_one( $oid, [ 'partner_id', 'state', 'create_uid', 'note' ] );
    is( $order->{create_uid}[0], $svc_uid, '... made by the service login (create_uid)' );
    is( $order->{partner_id}[0], $alice_partner, '... for the consumer\'s own partner' );
    is( $order->{state}, 'draft', '... a draft quotation' );

    # the business customer's order: made by hand (the test's own seed), then the consumer is refused
    my $ben = $ctx_as->('business');
    my $bwho = run_op( $ben, 'acting.who' );
    my $bram = $bwho->{person}{commercial_partner_id};
    isnt( $bram, $alice_partner, 'C-1: the business customer is another partner' );
    my $border = $odoo->model('sale.order')->create( { partner_id => $bram, order_line => [] } );
    my $e = caught { run_op( $ctx_as->('consumer'), 'acting.basket', order => $border, note => 'not for her' ) };
    is( code_of($e), 'refused/not-yours', 'C-1: own refuses the business customer\'s order for the consumer' );
    like( msg($e), qr/\Asale\.order $border is not yours\z/, '... naming the model and the id' );
    unlike( msg($e) . ( $e->fix // '' ), qr/\Q$bram\E|Bramble|Bakery|Ben\b|bramble/i, '... and nothing of the other customer' );
    isnt( $odoo->model('sale.order')->read_one( $border, ['note'] )->{note}, 'not for her', '... and the order is unchanged' );
    my $gone = caught { run_op( $ctx_as->('consumer'), 'acting.basket', order => $border + 100000, note => 'x' ) };
    is( code_of($gone), 'refused/not-yours', '... an order that is not there is refused the same way' );
    # the business contact owns the company's order
    my $bplan = run_op( $ben, 'acting.basket', order => $border, note => "$stamp for bramble" );
    my ($bres) = apply( $ben, $bplan );
    ok( $bres->ok, 'C-1: the business contact writes the company\'s order (the commercial partner)' ) or diag explain $bres->to_hash;
    like( $odoo->model('sale.order')->read_one( $border, ['note'] )->{note}, qr/\Q$stamp for bramble\E/, '... Odoo holds it' );

    # a plan is the person's: the business contact cannot apply the consumer's
    my $aplan = run_op( $ctx_as->('consumer'), 'acting.basket', note => "$stamp second" );
    my $adir = "$tmp/other-apply";
    mkdir $adir;
    $aplan->save("$adir/plan.json");
    my $before = scalar @{ $odoo->model('sale.order')->search( [ [ 'partner_id', '=', $alice_partner ] ] ) };
    my $x = caught { Odoo::Ops::Runner->apply( $ctx_as->('business'), $aplan, dir => $adir ) };
    is( code_of($x), 'refused/not-yours', 'C-1: a plan applied by another person is refused' );
    is( scalar @{ $odoo->model('sale.order')->search( [ [ 'partner_id', '=', $alice_partner ] ] ) }, $before, '... and nothing was written' );
    ok( !-e "$adir/journal.jsonl", '... and no journal' );

    # revert: the consumer's own
    my $rctx = $ctx_as->('consumer');
    my $rv = caught { Odoo::Ops::Runner->revert_plan( $ctx_as->('business'), "$dir/journal.jsonl" ) };
    is( code_of($rv), 'refused/not-yours', 'C-1: another person cannot revert the run' );
    my $undo = Odoo::Ops::Runner->revert_plan( $rctx, "$dir/journal.jsonl" );
    is( $undo->acts_for->{uid}, $who->{person}{uid}, 'C-1: the revert plan is for the same person' );
    my ($ures) = apply( $rctx, $undo );
    ok( $ures->ok, '... the consumer applies it (the service credential unlinks the draft)' ) or diag explain $ures->to_hash;
    is( scalar @{ $odoo->model('sale.order')->search( [ [ 'id', '=', $oid ] ] ) }, 0, '... and the quotation is gone' );

    # the doctor says what the service credential is, never the credential
    my $dc = Odoo::Ops::Core::Doctor->new( ctx => $ctx_as->('consumer') )->_act_as_check;
    like( $dc->{detail}, qr/ops-shop16-service\.conf.*signs in as \Q@{[ $svc->get('login') ]}\E/, 'C-1: doctor names act_as_conf and the login it signs in as' );

    # the audit
    my @l = lines($audit);
    ok( @l > 40, 'C-1: the audit has the run\'s lines (' . scalar(@l) . ')' );
    my @acting = grep { $_->{acts_for} } @l;
    ok( scalar(@acting) > 30, '... most carry acts_for' );
    is( scalar( grep { ( $_->{via} // '' ) ne $svc->get('login') } @acting ), 0, '... each names the service login in via' );
    ok( ( grep { $_->{event} eq 'call' && ( $_->{client} // '' ) eq 'service' && $_->{login} eq $alice_login && $_->{uid} == $who->{person}{uid} && $_->{model} eq 'sale.order' && $_->{method} eq 'create' } @acting ),
        '... the service\'s create of the order is a line of the consumer (login and uid) via the service login, client service' );
    ok( ( grep { $_->{event} eq 'call' && ( $_->{client} // '' ) eq 'person' } @acting ), '... and the person\'s own client\'s calls say client person' );
    ok( ( grep { $_->{event} eq 'apply' && $_->{login} eq $alice_login && $_->{via} eq $svc->get('login') } @acting ), '... the apply event is the consumer\'s' );
    ok( ( grep { $_->{event} eq 'read' && $_->{login} eq $alice_login } @acting ), '... so is the read event' );

    # no credential in any file this run made
    my @files;
    File::Find::find( { wanted => sub { push @files, $File::Find::name if -f }, no_chdir => 1 }, $tmp );
    my @hits;
    for my $f (@files) {
        my $t = slurp($f);
        for my $p ( $svc_pw, values %pw ) { push @hits, $f if length $p && index( $t, $p ) >= 0 }
    }
    is_deeply( \@hits, [], 'C-1: no password (the service\'s or a person\'s) is in the audit, a plan, a journal or a run file' );
}

done_testing;
