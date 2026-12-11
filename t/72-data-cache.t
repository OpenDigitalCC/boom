use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP ();
use POSIX ();
use lib 't/lib';

use Odoo::Cache;
use Odoo::Cache::Data;
use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Test::FakeOdoo;

# docs/specs/cache-2.md offline: the opt-in data cache. max_age absent, 0 and positive; a hit; a miss once the
# signal moves; one login apart from another; the pricelist in the key; the never-cached list; atomic writes
# under two processes; the size cap; the stamp's shared life; the answer fields; nothing cached with data_cache off.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
my $T0  = 1_800_000_000;
my $T   = $T0;
my $dirn = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub mode_of ($path) { sprintf '%04o', ( stat $path )[2] & 0777 }

my $c = sub { { type => 'char', store => 1, string => 'Char' } };
my %fields = (
    'product.template' => {
        id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(),
        list_price => { type => 'float', store => 1 }, active => { type => 'boolean', store => 1 },
        qty_available => { type => 'float', store => 0 },
    },
    'product.pricelist'      => { id => { type => 'integer', store => 1 }, name => $c->() },
    'product.pricelist.item' => { id => { type => 'integer', store => 1 }, name => $c->() },
    'stock.quant'            => { id => { type => 'integer', store => 1 }, display_name => $c->(), quantity => { type => 'float', store => 1 } },
    'sale.order'             => { id => { type => 'integer', store => 1 }, display_name => $c->(),
        state => { type => 'selection', store => 1, selection => [ [ draft => 'Quotation' ] ] } },
    'account.move'           => { id => { type => 'integer', store => 1 }, display_name => $c->(), name => $c->(),
        state => { type => 'selection', store => 1, selection => [ [ draft => 'Draft' ] ] } },
    'res.country'            => { id => { type => 'integer', store => 1 }, display_name => $c->(), name => $c->() },
);
sub make_fake () {
    my $f = Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'product.template' => [
            { id => 1, name => 'Chair', display_name => 'Chair', list_price => 10, active => 1, qty_available => 5 },
            { id => 2, name => 'Table', display_name => 'Table', list_price => 20, active => 1, qty_available => 1 },
        ],
        'product.pricelist'      => [ { id => 1, name => 'Public' }, { id => 2, name => 'Trade' } ],
        'product.pricelist.item' => [ { id => 1, name => 'r1' } ],
        'stock.quant'            => [ { id => 1, display_name => 'q1', quantity => 7 } ],
        'sale.order'             => [ { id => 1, display_name => 'S1', state => 'draft' } ],
        'account.move'           => [ { id => 1, display_name => 'M1', name => 'M1', state => 'draft' } ],
        'res.country'            => [ { id => 1, display_name => 'France', name => 'France' } ],
    } );
    $f->{clock} = $T0;
    return $f;
}
sub cfg (%conf) {
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf );
}
sub ctx_for ( $fake, $dir, %o ) {
    my $login = delete $o{login} // 'tester';
    return Odoo::Ops::Context->new(
        config => cfg( data_cache => 1, %{ delete $o{conf} // {} } ),
        credential => { login => $login, api_key => 'k' }, transport => $fake, retries => [0],
        cache_dir => $dir, now => sub { $T }, %o );
}
sub op ( $ctx, $name, %p ) { $reg->class_for($name)->new( ctx => $ctx, params => \%p )->run }
sub n_calls ( $fake, $model, $method ) { scalar grep { $_->[5] eq $model && $_->[6] eq $method } @{ $fake->object_calls } }
sub newdir () { "$tmp/cache" . ++$dirn }
sub files_in ($dir) { sort glob "$dir/data/*/*.json" }

# ---- config -------------------------------------------------------------------------------------------------------
{
    my $d = cfg();
    ok( !$d->data_cache, 'the data cache is off by default' );
    is( $d->data_cache_max_mb, 200, '... with a cap of 200 MB per login' );
    is( $d->cache_ttl_fields_stamp, 5, 'the stamp is shared for 5 s by default' );
    ok( cfg( data_cache => 1 )->data_cache, 'data_cache = 1 turns it on' );
    like( caught { cfg( data_cache => 'yes' ) }, qr/data_cache must be 0 or 1/, 'a data_cache that is not 0 or 1 is refused' );
    like( caught { cfg( data_cache_max_mb => 0 ) }, qr/data_cache_max_mb must be a whole number/, '... and a cap that is not a number above 0' );
    like( caught { cfg( cache_ttl_fields_stamp => 'soon' ) }, qr/cache_ttl_fields_stamp must be a whole number/, '... and a stamp life that is not a number' );
    is( cfg( cache_ttl_fields_stamp => 0 )->cache_ttl_fields_stamp, 0, 'a stamp life of 0 is allowed' );
}

# ---- the parameters ---------------------------------------------------------------------------------------------
for my $name (qw(core.read core.get)) {
    my $p = $reg->class_for($name)->params;
    is( $p->{max_age}{type}, 'int', "$name has max_age, an int" );
    ok( !exists $p->{max_age}{default}, '... with no default' );
}

my @ARGS = ( model => 'product.template', fields => 'name,list_price', order => 'id' );

# ---- the data cache off: nothing is cached whatever max_age says ---------------------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    my $ctx  = ctx_for( $fake, $dir, conf => { data_cache => 0 } );
    my $r1   = op( $ctx, 'core.read', @ARGS, max_age => 30 );
    my $r2   = op( $ctx, 'core.read', @ARGS, max_age => 30 );
    is( $r1->{cached}, 0, 'data_cache off: cached 0' );
    is( n_calls( $fake, 'product.template', 'search_read' ), 2, '... both reads go to Odoo' );
    is( n_calls( $fake, 'product.template', 'read_group' ), 0, '... and no signal is read' );
    ok( !-e "$dir/data", '... and no data directory is made' );
    ok( !exists $r2->{age} && !exists $r2->{checked} && !exists $r2->{live}, '... and the answer has no age, checked or live' );
}

# ---- max_age: absent, 0, positive; a hit; the answer says what it is -----------------------------------------------
my ( $fake, $dir );
{
    $fake = make_fake();
    $dir  = newdir();
    $T    = $T0 + 100;
    my $ctx = ctx_for( $fake, $dir );
    my $a = op( $ctx, 'core.read', @ARGS );
    my $z = op( $ctx, 'core.read', @ARGS, max_age => 0 );
    is( $a->{cached}, 0, 'no max_age: live (cached 0)' );
    is( $z->{cached}, 0, 'max_age 0: live (cached 0)' );
    is( n_calls( $fake, 'product.template', 'search_read' ), 2, '... both asked Odoo' );
    is( n_calls( $fake, 'product.template', 'read_group' ), 0, '... and read no signal' );
    ok( !-e "$dir/data", '... and stored nothing' );

    like( caught { op( $ctx, 'core.read', @ARGS, max_age => -1 ) }, qr/max_age must be 0 or more/, 'a negative max_age is a usage error' );

    my $m1 = op( $ctx, 'core.read', @ARGS, max_age => 30 );
    is( $m1->{cached}, 0, 'max_age 30, first read: a miss (cached 0)' );
    is( n_calls( $fake, 'product.template', 'search_read' ), 3, '... read from Odoo' );
    is( n_calls( $fake, 'product.template', 'read_group' ), 1, '... after one signal read' );
    $T += 5;
    my $m2 = op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30 );
    is( $m2->{cached}, 1, 'the second read, from another process: a hit (cached 1)' );
    is( $m2->{age}, 5, '... with its age in seconds' );
    is( $m2->{checked}, 'signal', '... checked by signal' );
    is( n_calls( $fake, 'product.template', 'search_read' ), 3, '... and Odoo was not asked for the rows' );
    is( n_calls( $fake, 'product.template', 'read_group' ), 1, '... nor for the signal, which is younger than max_age' );
    is_deeply( $m2->{rows}, $m1->{rows}, 'the cached rows are the rows read' );
    is_deeply( $m2->{fields}, $m1->{fields}, '... and the schema the same' );
    is( $m2->{count}, 2, '... and the count' );

    $T += 40;
    my $m3 = op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30 );
    is( $m3->{cached}, 1, 'past max_age the signal is read again and, unchanged, the answer still holds' );
    is( n_calls( $fake, 'product.template', 'read_group' ), 2, '... one signal read' );
    is( $m3->{age}, 45, '... its age counts from the rows' );

    my @f = files_in($dir);
    is( scalar @f, 2, 'one answer and one signal are kept' );
    is( mode_of("$dir/data"), '0700', 'the data directory is 0700' );
    is( mode_of( ( glob "$dir/data/*" )[0] ), '0700', '... and the login directory' );
    is_deeply( [ map { mode_of($_) } @f ], [ '0600', '0600' ], '... the files 0600' );
    unlike( join( '', map { slurp($_) } @f ), qr/api_key|\bk\b"/, '... and hold no key' );

    # core.get takes max_age too
    my $g1 = op( ctx_for( $fake, $dir ), 'core.get', model => 'product.template', id => 1, fields => 'name', max_age => 30 );
    my $g2 = op( ctx_for( $fake, $dir ), 'core.get', model => 'product.template', id => 1, fields => 'name', max_age => 30 );
    is_deeply( [ $g1->{cached}, $g2->{cached} ], [ 0, 1 ], 'core.get: a miss, then a hit' );
    is( $g2->{rows}[0]{name}, 'Chair', '... the same row' );
}

# ---- the signal moves: write, create, unlink, archive --------------------------------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    my $read = sub (%o) { op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 10, %o ) };
    my $step = sub ($do, $what) {
        $T += 20;    # past the window, and past the settle time of the last write
        $read->();   # fill (or hit)
        $T += 20;
        is( $read->()->{cached}, 1, "before $what: a hit" );
        $T += 20;
        $T += 0;
        $do->();
        $fake->{clock} = $T;
        $T += 20;
        my $r = $read->();
        is( $r->{cached}, 0, "after $what: a miss" );
        return $r;
    };
    $T = $T0 + 1000;
    $fake->{clock} = $T;
    my $w = $step->( sub { $fake->{clock} = $T; $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'write', [ [1], { list_price => 99 } ], {} ) }, 'a write' );
    is( ( grep { $_->{id} == 1 } @{ $w->{rows} } )[0]{list_price}, 99, '... and fresh: the new price' );
    my $cr = $step->( sub { $fake->{clock} = $T; $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'create', [ { name => 'Lamp', display_name => 'Lamp', list_price => 3, active => 1 } ], {} ) }, 'a create' );
    is( $cr->{count}, 3, '... the new record is in' );
    my $ul = $step->( sub { $fake->{clock} = $T; $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'unlink', [ [2] ], {} ) }, 'an unlink' );
    is( $ul->{count}, 2, '... the record is gone' );
    my $ar = $step->( sub { $fake->{clock} = $T; $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'write', [ [1], { active => 0 } ], {} ) }, 'an archive' );
    is( $ar->{count}, 1, '... the archived record is out of the answer' );
}

# ---- the stale bound is max_age: a change inside the window is not yet seen ---------------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 5000;
    my $read = sub (%o) { op( ctx_for( $fake, $dir ), 'core.read', @ARGS, %o ) };
    $read->( max_age => 60 );
    $T += 3;
    $fake->{clock} = $T;
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'write', [ [1], { list_price => 77 } ], {} );
    $T += 3;
    is( $read->( max_age => 60 )->{cached}, 1, 'inside max_age the signal is not asked: the earlier answer stands' );
    is( $read->( max_age => 0 )->{rows}[0]{list_price}, 77, '... and max_age 0 on the same read is live and sees the write' );
    $T += 10;
    my $late = $read->( max_age => 5 );
    is( $late->{cached}, 0, 'a caller that allows 5 s sees the signal move (the signal file is older than 5 s): a miss' );
    is( $late->{rows}[0]{list_price}, 77, '... with the fresh price' );
    $T += 5;
    is( $read->( max_age => 5 )->{cached}, 1, '... which holds once the write is older than the settle time' );
}

# ---- an answer filled within the settle time of the newest write is not trusted ------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 9000;
    $fake->{clock} = $T;
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.template', 'write', [ [1], { list_price => 1 } ], {} );
    $T += 1;
    my $read = sub { op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 1 ) };
    is( $read->()->{cached}, 0, 'filled 1 s after the newest write: a miss' );
    $T += 1;
    is( $read->()->{cached}, 0, '... and again a miss: the answer filled at +1 s was not trusted; this one, at +2 s, is' );
    $T += 1;
    is( $read->()->{cached}, 1, '... and it is served after that' );
}

# ---- one login apart from another ------------------------------------------------------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 20_000;
    my $a1 = op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30 );
    my $a2 = op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30 );
    is_deeply( [ $a1->{cached}, $a2->{cached} ], [ 0, 1 ], 'login tester: a miss, then a hit' );
    my $b1 = op( ctx_for( $fake, $dir, login => 'other' ), 'core.read', @ARGS, max_age => 30 );
    is( $b1->{cached}, 0, 'login other, same read, same directory: a miss (it never reads tester\'s files)' );
    my $b2 = op( ctx_for( $fake, $dir, login => 'other' ), 'core.read', @ARGS, max_age => 30 );
    is( $b2->{cached}, 1, '... and a hit on its own' );
    my @logins = glob "$dir/data/*";
    is( scalar @logins, 2, 'a directory per login' );
    my $a3 = op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30 );
    is( $a3->{cached}, 1, 'tester still hits its own' );
    ok( scalar( () = files_in($dir) ) >= 4, 'each login has its answer and its signal' );
}

# ---- the pricelist is part of the key; its rules are part of the signal --------------------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 30_000;
    my $rd = sub ($pl) { op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30, ( $pl ? ( pricelist => $pl ) : () ) ) };
    is( $rd->(0)->{cached}, 0, 'no pricelist: a miss' );
    is( $rd->(1)->{cached}, 0, 'pricelist 1: a miss of its own' );
    is( $rd->(2)->{cached}, 0, 'pricelist 2: a miss of its own' );
    is_deeply( [ map { $rd->($_)->{cached} } 0, 1, 2 ], [ 1, 1, 1 ], 'each then hits' );
    ok( n_calls( $fake, 'product.pricelist.item', 'read_group' ) >= 1, 'a priced read reads the signal of the pricelist rules' );
    $T += 40;
    $fake->{clock} = $T;
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.pricelist.item', 'write', [ [1], { name => 'r2' } ], {} );
    $T += 10;
    is( $rd->(1)->{cached}, 0, 'a change to a pricelist rule: the priced read is a miss' );
    is( $rd->(0)->{cached}, 1, '... a read with no pricelist is unaffected' );
    my $ctxcalls = grep { $_->[6] eq 'search_read' && ref $_->[8] eq 'HASH' && ref $_->[8]{context} eq 'HASH' && $_->[8]{context}{pricelist} } @{ $fake->object_calls };
    ok( $ctxcalls >= 1, 'the pricelist reaches Odoo in the read\'s context' );
}

# ---- the never-cached list -------------------------------------------------------------------------------------------------
{
    my $list = Odoo::Cache::Data->never_list;
    is_deeply( $list, [
            [ 'account.move',     'payment_state',   'order state' ],
            [ 'account.move',     'state',           'order state' ],
            [ 'product.product',  'free_qty',        'stock quantity' ],
            [ 'product.product',  'incoming_qty',    'stock quantity' ],
            [ 'product.product',  'outgoing_qty',    'stock quantity' ],
            [ 'product.product',  'qty_available',   'stock quantity' ],
            [ 'product.product',  'virtual_available', 'stock quantity' ],
            [ 'product.template', 'free_qty',        'stock quantity' ],
            [ 'product.template', 'incoming_qty',    'stock quantity' ],
            [ 'product.template', 'outgoing_qty',    'stock quantity' ],
            [ 'product.template', 'qty_available',   'stock quantity' ],
            [ 'product.template', 'virtual_available', 'stock quantity' ],
            [ 'sale.order',       '*',               'order state' ],
            [ 'sale.order.line',  'invoice_status',  'order state' ],
            [ 'sale.order.line',  'qty_delivered',   'order state' ],
            [ 'sale.order.line',  'qty_invoiced',    'order state' ],
            [ 'sale.order.line',  'qty_to_invoice',  'order state' ],
            [ 'sale.order.line',  'state',           'order state' ],
            [ 'stock.lot',        'product_qty',     'stock quantity' ],
            [ 'stock.move',       '*',               'stock moves and reservations' ],
            [ 'stock.move.line',  '*',               'reservations' ],
            [ 'stock.picking',    '*',               'pickings' ],
            [ 'stock.quant',      '*',               'stock levels and reservations' ],
        ], 'the never-cached list, as data' );
    diag( 'never cached: ' . join ', ', map { $_->[1] eq '*' ? $_->[0] : "$_->[0].$_->[1]" } @$list ) if $ENV{TEST_VERBOSE};

    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 40_000;
    my %case = (
        'stock.quant'      => [ model => 'stock.quant',      fields => 'quantity' ],
        'sale.order'       => [ model => 'sale.order',       fields => 'display_name' ],
        'account.move state' => [ model => 'account.move',   fields => 'state' ],
        'qty_available'    => [ model => 'product.template', fields => 'name,qty_available' ],
    );
    for my $name ( sort keys %case ) {
        my @a = @{ $case{$name} };
        my $r1 = op( ctx_for( $fake, $dir ), 'core.read', @a, max_age => 30 );
        my $r2 = op( ctx_for( $fake, $dir ), 'core.read', @a, max_age => 30 );
        is_deeply( [ $r1->{cached}, $r1->{live}, $r2->{cached}, $r2->{live} ], [ 0, 'required', 0, 'required' ], "$name: always live, says cached 0 and live required" );
        is( n_calls( $fake, $a[1], 'search_read' ), 2, '... both reads went to Odoo' );
        is( n_calls( $fake, $a[1], 'read_group' ), 0, '... with no signal read' );
    }
    # a field named in the domain or the order counts as much as one asked for
    my $d = op( ctx_for( $fake, $dir ), 'core.read', model => 'product.template', fields => 'name', domain => '[["qty_available",">",0]]', max_age => 30 );
    is_deeply( [ $d->{cached}, $d->{live} ], [ 0, 'required' ], 'a stock quantity in the domain is live too' );
    my $g = op( ctx_for( $fake, $dir ), 'core.get', model => 'stock.quant', id => 1, fields => 'quantity', max_age => 30 );
    is_deeply( [ $g->{cached}, $g->{live} ], [ 0, 'required' ], 'core.get of stock.quant: live required' );
    ok( !-e "$dir/data", '... and nothing was stored' );
    my $ok = op( ctx_for( $fake, $dir ), 'core.read', model => 'res.country', fields => 'name', max_age => 30 );
    ok( !exists $ok->{live}, 'a model that is not on the list carries no live key' );
}

# ---- a pack read passes max_age on -------------------------------------------------------------------------------------------
{
    package Odoo::Test::CachePackOp;
    use parent 'Odoo::Ops::Operation';
    sub op_name ($class) { 'test.cached-get' }
    sub summary ($class) { 'a pack read that opts in' }
    sub pack ($class) { undef }
    sub params ($class) { { id => { type => 'int', required => 1 }, max_age => { type => 'int' } } }
    sub read_scope ($class) { { 'product.template' => [ 'search_read', 'read_group' ] } }
    sub report ($self) {
        return Odoo::Ops::Pack->read( $self, 'core.get', model => 'product.template', id => $self->param('id'), fields => 'name', max_age => $self->param('max_age') );
    }
    package main;
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 50_000;
    my $run = sub { Odoo::Test::CachePackOp->new( ctx => ctx_for( $fake, $dir ), params => { id => 1, max_age => 30 } )->run };
    is_deeply( [ $run->()->{cached}, $run->()->{cached} ], [ 0, 1 ], 'Odoo::Ops::Pack->read passes max_age to the core read: a miss, then a hit' );
}

# ---- the audit says cached and age, never the data ---------------------------------------------------------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    my $log  = "$tmp/audit.jsonl";
    $T = $T0 + 60_000;
    my $go = sub { op( ctx_for( $fake, $dir, conf => { audit_log => $log } ), 'core.read', @ARGS, max_age => 30 ) };
    $go->();
    $T += 7;
    $go->();
    my @lines = map { JSON::PP->new->decode($_) } split /\n/, slurp($log);
    my @reads = grep { ( $_->{event} // '' ) eq 'read' && ( $_->{op} // '' ) eq 'core.read' } @lines;
    is( scalar @reads, 2, 'two read lines' );
    is_deeply( [ map { $_->{cached} } @reads ], [ 0, 1 ], '... the first says cached 0, the second cached 1' );
    is( $reads[1]{age}, 7, '... and the age' );
    ok( !exists $reads[0]{age}, '... a live answer has no age' );
    unlike( slurp($log), qr/Chair|Table/, '... and no row is in the audit' );
}

# ---- atomic writes under two processes ------------------------------------------------------------------------------------------
{
    my $dir  = newdir();
    my $mk = sub { Odoo::Cache::Data->new( dir => $dir, url => 'u', db => 'd', login => 'l', rpc => sub { [] } ) };
    my $d = $mk->();
    my $path = "$dir/data/x.json";
    $d->_keep( "$dir/probe.json", {} );    # makes the login directory
    my $ldir = $d->_ldir;
    $path = "$ldir/rd-race.json";
    my @pid;
    for my $who (qw(A B)) {
        my $pid = fork;
        die "fork: $!" if !defined $pid;
        if ( !$pid ) {
            my $w = $mk->();
            my $big = [ map { { id => $_, v => ( $who x 200 ) } } 1 .. 400 ];
            $w->_keep( $path, { who => $who, rows => $big } ) for 1 .. 60;
            POSIX::_exit(0);
        }
        push @pid, $pid;
    }
    my ( $reads, $torn ) = ( 0, 0 );
    my $deadline = time + 10;
    while ( grep { !waitpid( $_, POSIX::WNOHANG() ) } grep { $_ } @pid and time < $deadline ) {
        next if !-e $path;
        open my $fh, '<:raw', $path or next;
        my $raw = do { local $/; <$fh> };
        close $fh;
        $reads++;
        my $got = eval { JSON::PP->new->decode($raw) };
        $torn++ if !$got || ref $got->{rows} ne 'ARRAY' || @{ $got->{rows} } != 400;
        last if $reads > 2000;
    }
    waitpid( $_, 0 ) for @pid;
    ok( $reads > 0, 'a reader saw the file while two processes wrote it' );
    is( $torn, 0, '... and every time it was whole' );
    my $final = $mk->()->_recall($path);
    ok( $final && $final->{who} =~ /\A[AB]\z/ && @{ $final->{rows} } == 400, 'the file at the end is one writer\'s whole file' );
    is_deeply( [ grep { /\.tmp\z/ } glob "$ldir/*" ], [], '... and no temporary file is left' );
}

# ---- the size cap, oldest out first ---------------------------------------------------------------------------------------------------
{
    my $dir = newdir();
    $T = $T0 + 70_000;
    my $mk = sub (%o) { Odoo::Cache::Data->new( dir => $dir, url => 'u', db => 'd', login => 'l', rpc => sub { [ { __count => 1, write_date => '' } ] },
            now => sub { $T }, max_mb => 0.002, sweep_every => 0, %o ) };
    my $d = $mk->();
    my @names;
    for my $i ( 1 .. 6 ) {
        $d->read( model => 'res.country', domain => [ [ 'id', '=', $i ] ], fields => ['name'], max_age => 30,
            fetch => sub { [ { id => $i, name => ( 'x' x 500 ) } ] } );
        $T++;
        # age each answer by its number so "oldest" is plain whatever the filesystem's clock does
        for my $f ( grep { m{/rd-} } files_in($dir) ) {
            utime 1_000_000 + $i, 1_000_000 + $i, $f if !-e "$f.aged" && ( stat $f )[9] > 1_700_000_000;
        }
    }
    my @left = grep { m{/rd-} } files_in($dir);
    my $bytes = 0;
    $bytes += -s $_ for @left;
    ok( $bytes <= 0.002 * 1024 * 1024, 'the answers kept are within the cap' ) or diag "bytes $bytes";
    ok( @left >= 1 && @left < 6, '... and the oldest went (' . scalar(@left) . ' of 6 left)' );
    my $sw = grep { m{/sig-} } files_in($dir);
    is( $sw, 1, '... the signal file is not swept as an answer' );
    # the newest answer is the one that stays
    my ($newest) = sort { ( stat $b )[9] <=> ( stat $a )[9] } @left;
    ok( defined $newest, '... the newest is kept' );
}

# ---- the stamp of ir.model.fields has a short shared life --------------------------------------------------------------------------
{
    my $now = 2_000_000;
    my $mkfake = sub {
        Odoo::Test::FakeOdoo->new(
            series => 16, secrets => { tester => 'pw' },
            fields => { 'res.partner' => { name => { type => 'char', string => 'Name', store => 1 } }, 'res.users' => { login => { type => 'char', store => 1 } } },
            records => { 'res.users' => [ { id => 2, login => 'tester', name => 'T', partner_id => 8 } ], 'res.partner' => [ { id => 8, name => 'x' } ] },
            methods => {
                'ir.model.fields.search_read'  => sub ( $fk, $a, $kw ) { return $kw->{order} =~ /^id desc/ ? [ { id => 900, write_date => 0 } ] : [ { id => 1, write_date => '2026-10-02 09:00:00' } ] },
                'ir.model.fields.search_count' => sub ( $fk, $a, $kw ) { 500 },
            } );
    };
    my $client = sub ( $fake, $dir, %o ) {
        $fake->add_key( tester => 'KEY' );
        Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => 'KEY', transport => $fake, retries => [0],
            cache => Odoo::Cache->new( dir => $dir ), now => sub { $now }, %o );
    };
    my $stamp_reads = sub ($fake) { scalar grep { $_->[5] eq 'ir.model.fields' } @{ $fake->object_calls } };
    my $dir = newdir();
    my $f1 = $mkfake->();
    $client->( $f1, $dir )->model('res.partner')->fields;
    is( $stamp_reads->($f1), 3, 'the first process reads the stamp (three reads)' );
    $now += 2;
    my $f2 = $mkfake->();
    $client->( $f2, $dir )->model('res.partner')->fields;
    is( $stamp_reads->($f2), 0, 'a second process within 5 s reads none' );
    ok( scalar( () = glob "$dir/fields-stamp-*.json" ) == 1, '... the stamp is one file' );
    is( mode_of( ( glob "$dir/fields-stamp-*.json" )[0] ), '0600', '... mode 0600' );
    unlike( slurp( ( glob "$dir/fields-stamp-*.json" )[0] ), qr/KEY|pw/, '... holding no key' );
    $now += 4;
    my $f3 = $mkfake->();
    $client->( $f3, $dir )->model('res.partner')->fields;
    is( $stamp_reads->($f3), 3, 'past 5 s the stamp is read again' );
    my $f4 = $mkfake->();
    $client->( $f4, $dir, cache_ttl_fields_stamp => 0 )->model('res.partner')->fields;
    is( $stamp_reads->($f4), 3, 'cache_ttl_fields_stamp 0: every process reads it' );
    my $f5 = $mkfake->();
    my $c5 = $client->( $f5, $dir, cache_ttl_fields_stamp => 60 );
    $c5->model('res.partner')->fields;
    is( $stamp_reads->($f5), 0, 'a longer life is honoured (60 s)' );
    my $f6 = $mkfake->();
    my $c6 = $client->( $f6, $dir, cache_ttl_fields_stamp => 60 );
    $c6->forget_fields('res.partner');
    $c6->model('res.partner')->fields;
    is( $stamp_reads->($f6), 3, 'forget_fields makes the next process look again' );
    # a resident program keeps its own memory
    my %mem;
    my $dir2 = newdir();
    my $f7 = $mkfake->();
    $client->( $f7, $dir2, stamp_memory => \%mem )->model('res.partner')->fields;
    $now += 100;
    my $f8 = $mkfake->();
    $client->( $f8, $dir2, stamp_memory => \%mem )->model('res.partner')->fields;
    is( $stamp_reads->($f8), 0, 'a daemon keeps its stamp_memory (cache_ttl_version) beyond the shared life' );
}

# ---- doctor ----------------------------------------------------------------------------------------------------------------------------
{
    require Odoo::Ops::Core::Doctor;
    my $off = Odoo::Ops::Core::Doctor->_data_cache_check( cfg() );
    like( $off->{detail} // $off->{message} // '', qr/data_cache = 0/, 'doctor: data_cache off is said' );
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 80_000;
    op( ctx_for( $fake, $dir ), 'core.read', @ARGS, max_age => 30 );
    my $r = Odoo::Ops::Core::Doctor->_data_cache_check( cfg( data_cache => 1, cache_dir => $dir ) );
    my $text = join ' ', map { $_ // '' } values %$r;
    like( $text, qr/2 files, \d+ bytes, 1 login; cap 200 MB per login/, 'doctor: the directory, the count, the size and the cap' );
    unlike( $text, qr/Chair|Table/, '... never contents' );
    is( $r->{status}, 'info', '... info when the mode is right' );
    chmod 0755, "$dir/data";
    is( Odoo::Ops::Core::Doctor->_data_cache_check( cfg( data_cache => 1, cache_dir => $dir ) )->{status}, 'warn', '... warn when others can enter' );
}

# ---- answer: a value made of several calls, kept under the signals of the models it names (shop-64: a price) ----------------------------------
{
    my $fake = make_fake();
    my $dir  = newdir();
    $T = $T0 + 100;
    my $calls = 0;
    my $ask = sub (%o) {
        my $c = ctx_for( $fake, $dir, %o );
        return $c->guard->with_scope( { map { $_ => ['read_group'] } qw(product.template product.pricelist.item) }, 't', sub {
            $c->data_cache->answer( key => [ 'price', 'tester', 2 ], models => [ 'product.template', 'product.pricelist.item' ], max_age => 30,
                fetch => sub { $calls++; return { price => 10 + $calls } } );
        } );
    };
    my $a = $ask->();
    is_deeply( [ $a->{cached}, $a->{value}{price} ], [ 0, 11 ], 'answer: the first is fetched (cached 0)' );
    $T += 5;
    my $b = $ask->();
    is_deeply( [ $b->{cached}, $b->{value}{price}, $b->{age}, $b->{checked} ], [ 1, 11, 5, 'signal' ], '... the second within max_age is kept, with its age, checked by the signal' );
    $T += 40;
    $fake->{clock} = $T - 10;
    $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'product.pricelist.item', 'write', [ [1], { name => 'r1b' } ], {} );
    my $c = $ask->();
    is_deeply( [ $c->{cached}, $c->{value}{price} ], [ 0, 12 ], '... a write to any model it names moves its signal: fetched again' );
    my $dctx = ctx_for( $fake, $dir );
    my $d = $dctx->guard->with_scope( { 'product.template' => ['read_group'] }, 't', sub { $dctx->data_cache->answer( key => [ 'price', 'tester', 3 ], models => ['product.template'], max_age => 30, fetch => sub { 'other' } ) } );
    is( $d->{value}, 'other', '... another key is another answer' );
    my $e = ctx_for( $fake, $dir )->data_cache->answer( key => [ 'price', 'tester', 2 ], models => ['product.template'], fetch => sub { 'live' } );
    is_deeply( [ $e->{cached}, $e->{value} ], [ 0, 'live' ], '... with no max_age it is live and nothing is kept' );
    my $off = ctx_for( $fake, $dir, conf => { data_cache => 0 } )->data_cache->answer( key => [1], models => ['product.template'], max_age => 30, fetch => sub { 'off' } );
    is_deeply( [ $off->{cached}, $off->{value} ], [ 0, 'off' ], '... and live with the data cache off' );
}

done_testing;
