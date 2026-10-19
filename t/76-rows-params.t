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
use Odoo::Ops::Operation;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# params-2 R-1: the rows parameter type. check_rows is the one rule; check_params,
# describe, the command line and core.make's lines.<field> all go through it.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $J = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg_of ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub kind_of ($e) { ref $e && $e->can('kind') ? $e->kind : '' }

my $DECL = { type => 'rows', max => 3, required => 1,
    row => { product_id => 'int', qty => 'int', discount => 'int?', note => 'str?', gift => 'bool?' } };
sub rows ($v) { Odoo::Ops::Operation->check_rows( $DECL, $v, 'op: parameter \'lines\'' ) }
sub refused ($v, $re, $what) {
    my $e = caught { rows($v) };
    ok( $e, "$what is refused" ) or return;
    is( kind_of($e), 'usage', "$what: usage" );
    like( msg_of($e), $re, "$what: names it" );
}

# ---- the rule ----------------------------------------------------------------------------
is_deeply( rows( [ { product_id => 7, qty => 2 } ] ), [ { product_id => 7, qty => 2 } ], 'a row of the declared keys passes' );
is_deeply( rows( [ { product_id => '7', qty => '2', discount => 10, note => 'hi', gift => JSON::PP::true } ] ),
    [ { product_id => 7, qty => 2, discount => 10, note => 'hi', gift => 1 } ], 'digits are ints; an optional key and a JSON true pass, typed' );
is_deeply( rows('[{"product_id":1,"qty":3,"gift":"no"}]'), [ { product_id => 1, qty => 3, gift => 0 } ], 'the text of a JSON array is accepted' );
is_deeply( rows( [ { product_id => 1, qty => 1, discount => undef } ] ), [ { product_id => 1, qty => 1 } ], 'a null leaves an optional key out' );
is_deeply( rows( [] ), [], 'an empty list is a list of at most max rows' );
is( scalar @{ rows( [ ( { product_id => 1, qty => 1 } ) x 3 ] ) }, 3, 'max rows pass' );
my $in = [ { product_id => 1, qty => 1 } ];
rows($in)->[0]{qty} = 99;
is( $in->[0]{qty}, 1, 'the checked rows are a copy' );

refused( 'not json', qr/parameter 'lines' must be a list of at most 3 rows/, 'text that is not JSON' );
refused( '{"product_id":1}', qr/must be a list of at most 3 rows/, 'a JSON object' );
refused( { product_id => 1 }, qr/must be a list of at most 3 rows/, 'a hash' );
refused( [ ( { product_id => 1, qty => 1 } ) x 4 ], qr/has 4 rows; at most 3 are allowed/, 'too many rows' );
refused( [ { product_id => 1, qty => 1 }, 'x' ], qr/row 2 must be an object/, 'a row that is not an object' );
refused( [ { product_id => 1, qty => 1 }, { product_id => 1, qty => 1, price => 5 } ], qr/row 2: key 'price' is not declared/, 'another key' );
refused( [ { product_id => 1 } ], qr/row 1: key 'qty' is required/, 'a missing required key' );
refused( [ { product_id => 1, qty => undef } ], qr/row 1: key 'qty' is required/, 'a null required key' );
refused( [ { product_id => 'x', qty => 1 } ], qr/row 1: key 'product_id' must be int/, 'a bad int' );
refused( [ { product_id => 1.5, qty => 1 } ], qr/row 1: key 'product_id' must be int/, 'a fraction is not an int' );
refused( [ { product_id => 1, qty => 1 }, { product_id => 1, qty => 1, gift => 'maybe' } ], qr/row 2: key 'gift' must be bool/, 'a bad bool' );
refused( [ { product_id => [1], qty => 1 } ], qr/row 1: key 'product_id' must be a plain int, not a nested value/, 'a nested list' );
refused( [ { product_id => 1, qty => 1, note => { a => 1 } } ], qr/row 1: key 'note' must be a plain str, not a nested value/, 'a nested object' );
refused( [ { product_id => JSON::PP::true, qty => 1 } ], qr/row 1: key 'product_id' must be a plain int/, 'a boolean is not an int' );
refused( [ { product_id => 1, qty => 1, note => "a\x01b" } ], qr/row 1: key 'note' must not hold a control character/, 'a control character in a str' );
is_deeply( rows( [ { product_id => 1, qty => 1, note => "line 1\nline 2\r\n\tindented" } ] ), [ { product_id => 1, qty => 1, note => "line 1\nline 2\r\n\tindented" } ], 'newline, carriage return and tab are text' );
for my $c ( 0, 8, 11, 12, 14, 27, 31, 127 ) {
    refused( [ { product_id => 1, qty => 1, note => 'a' . chr($c) . 'b' } ], qr/row 1: key 'note' must not hold a control character other than newline, carriage return or tab/, "chr($c) in a str" );
}
refused( [ { product_id => 1, qty => 1, note => 'x' x 4097 } ], qr/row 1: key 'note' must be at most 4096 characters/, 'a str that is too long' );
is( length rows( [ { product_id => 1, qty => 1, note => 'x' x 4096 } ] )->[0]{note}, 4096, '4096 characters pass by default' );

# a key can be declared longer; the refusal names the key's own limit
{
    my $long = { type => 'rows', max => 2, row => { id => 'int', body => { type => 'str?', max => 20000 }, req => { type => 'str', max => 5000 }, note => 'str?' } };
    my $chk = sub ($v) { Odoo::Ops::Operation->check_rows( $long, $v, 'op' ) };
    is( length $chk->( [ { id => 1, req => 'r', body => "a\n" x 9000 } ] )->[0]{body}, 18000, 'a declared longer key takes more than 4096' );
    my $e = caught { $chk->( [ { id => 1, req => 'r', body => 'x' x 20001 } ] ) };
    like( msg_of($e), qr/row 1: key 'body' must be at most 20000 characters/, 'the refusal names the key\'s own limit' );
    $e = caught { $chk->( [ { id => 1, req => 'x' x 5001 } ] ) };
    like( msg_of($e), qr/key 'req' must be at most 5000 characters/, 'a required key declared longer is held to its limit' );
    $e = caught { $chk->( [ { id => 1, req => 'r', note => 'x' x 4097 } ] ) };
    like( msg_of($e), qr/key 'note' must be at most 4096 characters/, 'a key without a max stays at 4096' );
    $e = caught { $chk->( [ { id => 1, req => 'r', body => "a\x01" } ] ) };
    like( msg_of($e), qr/row 1: key 'body' must not hold a control character/, 'a longer key still refuses a control character' );
    is( length $chk->( [ { id => 1, req => 'r', body => 'x' x 20000 } ] )->[0]{body}, 20000, 'the limit itself passes' );
    is( kind_of($e), 'usage', 'usage' );
    for my $bad (
        [ { id => 'int', a => { type => 'str', max => 1_048_577 } }, qr/row key 'a' with a max that is not a whole number from 1 to 1048576/ ],
        [ { id => 'int', a => { type => 'str', max => 0 } },         qr/row key 'a' with a max/ ],
        [ { id => 'int', a => { type => 'str', max => 'many' } },    qr/row key 'a' with a max/ ],
        [ { id => { type => 'int', max => 5 } },                     qr/a max for row key 'id', which is not a str/ ],
        [ { a => { type => 'float', max => 5 } },                    qr/row key 'a' as 'float'/ ],
    ) {
        $e = caught { Odoo::Ops::Operation->check_rows( { type => 'rows', max => 1, row => $bad->[0] }, [], 'op' ) };
        is( kind_of($e), 'config', 'a bad key max is config' );
        like( msg_of($e), $bad->[1], '... and says which' );
    }
    is( length $chk->( [ { id => 1, req => 'r', body => 'x' x 20000 } ] )->[0]{body}, 20000, 'the declaration is not changed by a check' );
    is( length Odoo::Ops::Rows->check( { type => 'rows', max => 1, row => { a => { type => 'str', max => 1_048_576 } } }, [ { a => 'x' x 1_048_576 } ], 'x' )->[0]{a}, 1_048_576, 'the largest declared max passes' );
}

# a declaration that is wrong is a config error, named
for my $bad (
    [ { type => 'rows', row => { a => 'int' } }, qr/declares no max/ ],
    [ { type => 'rows', max => 0, row => { a => 'int' } }, qr/declares no max/ ],
    [ { type => 'rows', max => 5 }, qr/declares no row fields/ ],
    [ { type => 'rows', max => 5, row => { a => 'float' } }, qr/row key 'a' as 'float'/ ],
    [ { type => 'rows', max => 5, row => { a => 'json?' } }, qr/row key 'a' as 'json\?'/ ],
) {
    my $e = caught { Odoo::Ops::Operation->check_rows( $bad->[0], [], 'lines' ) };
    is( kind_of($e), 'config', 'a bad declaration is config' );
    like( msg_of($e), $bad->[1], '... and says which' );
}

# ---- an operation with a rows parameter: check_params, describe, the run ---------------------
{
    package Odoo::Ops::Test::Quote;
    use parent 'Odoo::Ops::Operation';
    sub op_name ($c) { 'test.quote' }
    sub summary ($c) { 'A test read taking rows' }
    sub params ($c) { { customer => { type => 'int', required => 1 }, lines => $DECL } }
    sub report ($self) { return { rows => $self->param('lines') } }
}
{
    my $p = Odoo::Ops::Test::Quote->check_params( { customer => 5, lines => '[{"product_id":3,"qty":2},{"product_id":4,"qty":1,"discount":10}]' } );
    is_deeply( $p->{lines}, [ { product_id => 3, qty => 2 }, { product_id => 4, qty => 1, discount => 10 } ], 'check_params types the rows' );
    is_deeply( Odoo::Ops::Test::Quote->check_params($p)->{lines}, $p->{lines}, 'a checked value checks again (a service re-checks)' );
    my $e = caught { Odoo::Ops::Test::Quote->check_params( { customer => 5, lines => '[{"product_id":3}]' } ) };
    like( msg_of($e), qr/^test\.quote: parameter 'lines' row 1: key 'qty' is required/, 'check_params names the operation, the parameter, the row and the key' );
    is( kind_of($e), 'usage', 'usage' );
    $e = caught { Odoo::Ops::Test::Quote->check_params( { customer => 5 } ) };
    like( msg_of($e), qr/parameter 'lines' is required/, 'required applies' );
    is_deeply( $DECL->{row}, { product_id => 'int', qty => 'int', discount => 'int?', note => 'str?', gift => 'bool?' }, 'the declaration is untouched' );
}

# ---- describe prints the declaration ---------------------------------------------------------
{
    my $out = `$^X -Ilib bin/oom-ops describe core.make 2>&1`;
    is( $? >> 8, 0, 'describe core.make runs' ) or diag $out;
    my $d = eval { JSON::PP->new->decode($out) } or diag $out;
    my $l = $d->{params}{'lines.<field>'};
    is( $l->{type}, 'rows', 'describe prints lines.<field> as rows' );
    is( $l->{max}, 200, '... with its max' );
    ok( defined $l->{row}, '... and its row' );
}

# ---- --set and --rows on the command line ------------------------------------------------------
{
    my $dir = "$tmp/cli";
    mkdir $dir;
    open my $fh, '>', "$dir/ops.conf" or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = tester\nrecord_reads = 0\n";
    close $fh;
    chmod 0600, "$dir/ops.conf";
    open $fh, '>', "$dir/lines.json" or die;
    print {$fh} '[{"product_id":3,"qty":2}]';
    close $fh;
    require Odoo::Ops::Registry;
    # the option reads a file into the parameter's text; run it with the library test op's registry-less path
    my $set = `$^X -Ilib bin/oom-ops run test.quote --conf $dir/ops.conf --rows lines=$dir/none.json 2>&1`;
    like( $set, qr/--rows lines: cannot read \Q$dir\E\/none\.json: no such file/, '--rows names a file that is missing' );
    $set = `$^X -Ilib bin/oom-ops run test.quote --conf $dir/ops.conf --rows lines 2>&1`;
    like( $set, qr/--rows expects name=FILE/, '--rows needs name=FILE' );
    $set = `$^X -Ilib bin/oom-ops run test.quote --conf $dir/ops.conf --set lines=[] --rows lines=$dir/lines.json 2>&1`;
    like( $set, qr/parameter 'lines' is given twice/, 'one parameter, one source' );
}

# ---- core.make lines.<field> ---------------------------------------------------------------------
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
my $c = sub { { type => 'char', store => 1, string => 'Char' } };
my %fields = (
    'sale.order' => {
        id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(),
        partner_id => { type => 'many2one', relation => 'res.partner', store => 1, required => 1 },
        order_line => { type => 'one2many', relation => 'sale.order.line', relation_field => 'order_id', store => 1 },
        tag_ids    => { type => 'many2many', relation => 'res.partner', store => 1 },
        pricelist_id => { type => 'many2one', relation => 'res.partner', store => 1, required => 1, depends => ['partner_id'] },
    },
    'sale.order.line' => {
        id => { type => 'integer', store => 1 }, display_name => $c->(),
        order_id => { type => 'many2one', relation => 'sale.order', store => 1 },
        product_id => { type => 'many2one', relation => 'product.product', store => 1 },
        product_uom_qty => { type => 'float', store => 1 }, name => $c->(),
        tax_ids => { type => 'many2many', relation => 'res.partner', store => 1 },
    },
    'res.partner' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'product.product' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
);
sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'res.partner' => [ { id => 5, name => 'ACME', display_name => 'ACME' } ],
        'product.product' => [ { id => 3, name => 'Desk', display_name => 'Desk' }, { id => 4, name => 'Chair', display_name => 'Chair' } ],
        'sale.order' => [], 'sale.order.line' => [],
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

{
    my $f = make_fake();
    my $lines = '[{"product_id":3,"product_uom_qty":2},{"product_id":4,"product_uom_qty":1,"name":"Chair, grey"}]';
    my $plan = run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => $lines );
    my ($ch) = @{ $plan->changes };
    is( $ch->{action}, 'create', 'one create' );
    is_deeply( $ch->{vals}{order_line},
        [ [ 0, 0, { product_id => 3, product_uom_qty => 2 } ], [ 0, 0, { product_id => 4, product_uom_qty => 1, name => 'Chair, grey' } ] ],
        'the lines ride as (0, 0, vals) commands, typed from the comodel' );
    is( $ch->{vals}{partner_id}, 5, 'beside the record\'s own fields' );
    like( $ch->{line}, qr/order_line 2 lines of sale\.order\.line/, 'the plan line counts the lines' );
    unlike( $ch->{line}, qr/\[\[0/, '... and shows no command list' );

    my ( $r, $dir, $ctx ) = go( $f, $plan );
    is( $r->counts->{done}, 1, 'applies' );
    my ($id) = @{ $r->created->{'sale.order'} };
    ok( $id, 'the order is created' );
    my $made = $f->record( 'sale.order', $id );
    is( scalar @{ $made->{order_line} // [] }, 2, 'with its two lines' );
    is( $r->verified, 1, 'read back' );
    my $rctx = ctx_for( $f, allow_writes => 1, approval => 'none' );
    my $rdir = "$tmp/runs/rev-" . ++$n;
    mkdir $rdir;
    Odoo::Ops::Runner->apply( $rctx, Odoo::Ops::Runner->revert_plan( $rctx, "$dir/journal.jsonl" ), dir => $rdir );
    ok( !$f->record( 'sale.order', $id ), 'revert removes the order' );
}

{
    my $f = make_fake();
    my $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => '[{"product_id":3,"nope":1}]' ) };
    like( msg_of($e), qr/lines\.order_line row 1: sale\.order\.line has no field 'nope'/, 'a key that is no field of the comodel: row and key named' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => '[{"product_id":3,"product_uom_qty":2},{"product_uom_qty":"many"}]' ) };
    like( msg_of($e), qr/lines\.order_line row 2: sale\.order\.line\.product_uom_qty: 'many' is not a number/, 'a value of the wrong type: row 2 named' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => '[{"tax_ids":"1"}]' ) };
    like( msg_of($e), qr/row 1: .*many2many/, 'an x2many inside a line is refused by name' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.partner_id' => '[{"name":"x"}]' ) };
    like( msg_of($e), qr/sale\.order\.partner_id is a many2one field, not a one2many/, 'a field that is not a one2many is refused' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.nope' => '[{"name":"x"}]' ) };
    like( msg_of($e), qr/sale\.order has no field 'nope'/, 'a field the model lacks is refused' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => '[{"product_id":{"a":1}}]' ) };
    like( msg_of($e), qr/lines\.order_line' row 1: key 'product_id' must be a plain str, not a nested value/, 'a nested value is refused at the parameter' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => '[{}]' ) };
    like( msg_of($e), qr/lines\.order_line row 1 holds no key/, 'an empty line is refused' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.partner_id' => '5', 'lines.order_line' => 'x' ) };
    like( msg_of($e), qr/must be a list of at most 200 rows/, 'text that is not rows is refused' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'set.order_line' => '1', 'lines.order_line' => '[{"product_id":3}]', 'set.partner_id' => '5' ) };
    ok( $e, 'set.<field> and lines.<field> for one field is refused' );
    my $plan = run_op( $f, 'core.make', model => 'sale.order', 'lines.order_line' => '[{"product_id":3}]', 'set.partner_id' => '5' );
    ok( $plan, 'lines may stand beside the pairs' );
    $e = caught { run_op( $f, 'core.make', model => 'sale.order', 'lines.order_line' => '[{"product_id":3}]' ) };
    like( msg_of($e), qr/^core.make: sale.order needs partner_id \(required/, 'a required field with no depends is still asked for' );
    unlike( msg_of($e), qr/pricelist_id/, 'a stored field Odoo computes at create (it has depends) is not asked for' );
}

done_testing;
