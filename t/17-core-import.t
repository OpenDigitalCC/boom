use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Core::Import;

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.partner' => {
        ref         => $c->(), name => $c->(), email => $c->(),
        country_id  => { type => 'many2one', relation => 'res.country', store => 1 },
        category_id => { type => 'many2many', relation => 'res.partner.category', store => 1 },
        child_ids   => { type => 'one2many', relation => 'res.partner', store => 1 },
        is_company  => { type => 'boolean', store => 1 },
        customer_rank => { type => 'integer', store => 1 },
        credit_limit  => { type => 'float', store => 1 },
        comment     => { type => 'html', store => 1 },
        type        => { type => 'selection', store => 1, selection => [ [ contact => 'Contact' ], [ invoice => 'Invoice Address' ] ] },
        date        => { type => 'date', store => 1 },
        display_name => { type => 'char', store => 0, readonly => 1 },
        active      => { type => 'boolean', store => 1 },
    },
    'res.country'          => { code => $c->(), name => $c->() },
    'res.partner.category' => { name => $c->() },
);

sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'res.partner' => [
            { id => 1, ref => 'C001', name => 'ACME Ltd', email => '', country_id => 5, category_id => [1], is_company => 1, customer_rank => 1, credit_limit => 0, comment => '<p>Line one</p>', type => 'contact', active => 1 },
            { id => 2, ref => 'C002', name => 'Same As Source', email => 'same@acme.example', country_id => 5, category_id => [], active => 1 },
            { id => 3, ref => 'C003', name => 'Gone', active => 0 },
            { id => 4, ref => 'DUP', name => 'One', active => 1 },
            { id => 5, ref => 'dup', name => 'Two', active => 1 },
        ],
        'res.country'          => [ { id => 5, code => 'GB', name => 'United Kingdom' }, { id => 6, code => 'FR', name => 'France' } ],
        'res.partner.category' => [ { id => 1, name => 'Trade' } ],
    } );
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, %params) { Odoo::Ops::Core::Import->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }

ok( $reg->class_for('core.import'), 'core.import is registered' );

# --- the middleware case: records already mapped, passed in-process ----------------
my @records = (
    { key => 'n1', values => { ref => 'C010', name => 'New Co', country_id => 'GB', category_id => 'Trade; Garden', is_company => 'yes', customer_rank => '1', credit_limit => '1,500.50', comment => "Line one\n\nLine two", type => 'Invoice Address', date => '2026-10-13' } },
    { key => 'u1', values => { ref => 'c001', name => 'ACME Limited', email => 'hello@acme.example', category_id => ['Garden'] } },
    { key => 's1', values => { ref => 'C002', name => 'Same As Source', email => 'same@acme.example', country_id => 'GB' } },
    { key => 'h1', values => { ref => 'C020', name => 'Judged bad upstream' }, held => 'rule:no trading address' },
    { key => 'k1', values => { ref => '', name => 'No reference' } },
    { key => 'd1', values => { ref => 'C010', name => 'New Co again' } },
    { key => 'r1', values => { ref => 'C030', name => 'Nowhere', country_id => 'ZZ' } },
    { key => 'i1', values => { ref => 'C040', name => 'Bad rank', customer_rank => 'lots', type => 'nonesuch' } },
    { key => 'a1', values => { ref => 'DUP', name => 'Which one' } },
    { key => 'z1', values => { ref => 'C003', name => 'Gone but named' } },
    { ref => 'C050', name => 'Flat record', _key => 'flat' },
);
my %p = ( model => 'res.partner', key => ['ref'], records => \@records,
    lookup => { country_id => 'code' }, create_missing => ['res.partner.category'] );

my $fake = make_fake();
my $plan = run_op( $fake, %p );
is_deeply( $plan->buckets, {
    create => 2, update => 1, unchanged => 1, 'held-rule' => 1, 'no-key' => 1, 'duplicate-in-source' => 1,
    unresolved => 1, invalid => 1, ambiguous => 1, 'matches-archived' => 1, 'new-res.partner.category' => 1,
}, 'every row in exactly one bucket; the missing category is a support create' ) or diag explain $plan->buckets;
is( $plan->to_hash->{input_count}, 11, 'input rows counted' );

my %by_key = map { $_->{key} => $_ } @{ $plan->changes };
my $n1 = $by_key{'src:n1'};
is( $n1->{action}, 'create', 'new key is created' );
is_deeply( $n1->{unique_by}, { field => 'ref', fold => 1 }, 'a create is re-checked by its key at apply (folding case, as planning does)' );
is( $n1->{vals}{country_id}, 5, 'country resolved by code' );
is_deeply( $n1->{vals}{category_id}, [ [ 6, 0, [ 1, { '$ref' => 'res.partner.category:garden' } ] ] ], 'tags: one existing, one planned support create' );
ok( JSON::PP::is_bool( $n1->{vals}{is_company} ) && $n1->{vals}{is_company}, 'yes is a boolean true' );
is( $n1->{vals}{customer_rank}, 1, 'integer coerced' );
is( $n1->{vals}{credit_limit}, 1500.5, 'number with a thousands comma coerced' );
is( $n1->{vals}{comment}, '<p>Line one</p><p>Line two</p>', 'plain text to html paragraphs' );
is( $n1->{vals}{type}, 'invoice', 'selection by label' );
ok( $n1->{context}{tracking_disable}, 'quiet: tracking disabled' );
is( ( grep { ($_->{ref} // '') eq 'res.partner.category:garden' } @{ $plan->changes } )[0]{vals}{name}, 'Garden', 'support create carries the name as given' );

my $u1 = $by_key{'src:u1'};
is( $u1->{action}, 'write', 'matched record (case-insensitive key) is updated' );
is( $u1->{id}, 1, 'the matched id' );
is_deeply( $u1->{vals}, { email => 'hello@acme.example', category_id => [ [ 4, { '$ref' => 'res.partner.category:garden' }, 0 ] ] },
    'fill: only the empty email; tags added, name kept' ) or diag explain $u1->{vals};
is( $u1->{before}{email}, undef, 'before-image carried: an empty email is empty' );

is( $by_key{'src:s1'}{bucket}, 'unchanged', 'identical row is unchanged' );
like( $by_key{'src:h1'}{reason}, qr/no trading address/, "the caller's hold is carried with its reason" );
like( $by_key{'src:k1'}{reason}, qr/key field ref is empty/, 'empty key held' );
like( $by_key{'src:d1'}{reason}, qr/same ref as source row #1/, 'duplicate in source names the earlier row' );
like( $by_key{'src:r1'}{reason}, qr/unknown country_id 'ZZ'/, 'unresolved relation named' );
like( $by_key{'src:i1'}{reason}, qr/customer_rank: 'lots' is not an integer; type: 'nonesuch' is not one of contact, invoice/, 'invalid values named' );
like( $by_key{'src:a1'}{reason}, qr/matches records 4, 5/, 'ambiguous key held' );
like( $by_key{'src:z1'}{reason}, qr/archived record 3/, 'archived match held' );
is( $by_key{'src:flat'}{action}, 'create', 'a flat record with _key is accepted' );

my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' ) or do {
    open my $jf, '<', $r->to_hash->{journal} or die;
    diag $_ for grep { /"outcome":"failed"/ } <$jf>;
};
is( $r->counts->{done}, 4, 'four changes done: a support create, two creates, one write' );
is( $r->verified, 4, 'every one read back' );
my ($new) = grep { $_->{ref} eq 'C010' } values %{ $fake->{data}{'res.partner'} };
is( $new->{country_id}, 5, 'new partner has its country' );
is_deeply( $new->{category_id}, [ 1, 2 ], 'new partner has both tags, the new one created first' );
is( $fake->record( 'res.partner', 1 )->{email}, 'hello@acme.example', 'email filled' );
is( $fake->record( 'res.partner', 1 )->{name}, 'ACME Ltd', 'name not overwritten under fill' );

# re-run: everything that stood is now unchanged; the holds stand
my $again = run_op( $fake, %p );
is_deeply( $again->buckets, {
    unchanged => 4, 'held-rule' => 1, 'no-key' => 1, 'duplicate-in-source' => 1,
    unresolved => 1, invalid => 1, ambiguous => 1, 'matches-archived' => 1,
}, 'second run: nothing to do but the holds' ) or diag explain $again->buckets;

# overwrite: the source is the truth
my $ow = run_op( $fake, model => 'res.partner', key => ['ref'], on_match => 'overwrite',
    records => [ { ref => 'C001', name => 'ACME Limited', is_company => 'no', comment => 'Line one' } ] );
is_deeply( $by_key{x} // ( map { $_->{vals} } @{ $ow->changes } )[0], { name => 'ACME Limited', is_company => JSON::PP::false },
    'overwrite writes what differs; html compared as text' ) or diag explain $ow->changes;
# per-field policy and archived=update
my $pol = run_op( $fake, model => 'res.partner', key => ['ref'], policy => { name => 'ignore' }, archived => 'update',
    records => [ { ref => 'C003', name => 'Renamed', email => 'gone@acme.example' } ] );
is_deeply( ( $pol->changes )->[0]{vals}, { email => 'gone@acme.example' }, 'ignored field untouched; archived record updated' );
# composite key
my $ck = run_op( $fake, model => 'res.partner', key => [ 'ref', 'name' ], records => [ { ref => 'DUP', name => 'Two', email => 'two@x.example' } ] );
is( ( $ck->changes )->[0]{id}, 5, 'a composite key tells the ambiguous rows apart' );
# limit
is( run_op( $fake, %p, limit => 2 )->to_hash->{input_count}, 2, 'limit plans the first N rows' );

# --- rows from files -------------------------------------------------------------------
spew( "$tmp/p.csv", "ref,name,country_id\nC060,Csv Co,FR\n" );
my $csv = run_op( $fake, model => 'res.partner', key => ['ref'], rows => "$tmp/p.csv", lookup => { country_id => 'code' } );
is_deeply( $csv->buckets, { create => 1 }, 'csv rows' );
is( ( $csv->changes )->[0]{vals}{country_id}, 6, 'csv value resolved' );
spew( "$tmp/p.jsonl", qq({"key":"a","values":{"ref":"C001","name":"x"}}\n{"ref":"C070","name":"Json Co"}\n) );
my $jl = run_op( $fake, model => 'res.partner', key => ['ref'], rows => "$tmp/p.jsonl" );
is_deeply( $jl->buckets, { unchanged => 1, create => 1 }, 'jsonl rows, enveloped and flat' );
spew( "$tmp/p.json", qq([{"ref":"C080","name":"List Co","child_ids":[1]}]) );
like( caught { run_op( $fake, model => 'res.partner', key => ['ref'], rows => "$tmp/p.json" ) }, qr/child_ids' is a one2many/, 'one2many refused by name' );

# --- a Source mapping targeting the model ----------------------------------------------
spew( "$tmp/src.csv", "code,company,land\nC090,Mapped Co,gb\n" );
spew( "$tmp/map.yaml", <<"YAML" );
source: legacy
target: res.partner
reader: { kind: csv, path: src.csv, key: code }
match: { keys: [ref] }
fields:
  ref: { from: code }
  name: { from: company, transform: [trim], on_match: overwrite }
  country_id: { from: land, transform: [upper] }
YAML
my $mp = run_op( $fake, mapping => "$tmp/map.yaml", lookup => { country_id => 'code' } );
is_deeply( $mp->buckets, { create => 1 }, 'mapping: model and key taken from the mapping' );
is( ( $mp->changes )->[0]{vals}{country_id}, 5, 'mapped and transformed value resolved' );

# --- batch apply: runs of creates as one call, one journal line each ---------------------------
{
    my $f2 = make_fake();
    my @many = map { { ref => sprintf( 'B%03d', $_ ), name => "Batch $_", country_id => 'GB' } } 1 .. 7;
    push @many, { ref => 'C001', name => 'exists already' };    # unchanged: ends the run of creates
    push @many, { ref => 'B008', name => 'after the gap' };
    my $bp = run_op( $f2, model => 'res.partner', key => ['ref'], records => \@many, lookup => { country_id => 'code' } );
    is_deeply( $bp->buckets, { create => 8, unchanged => 1 }, 'eight creates around an unchanged row' );
    # a record created by someone else since planning is found by the batch's one search
    $f2->insert( 'res.partner', { ref => 'b004', name => 'Someone else made it', active => 1 } );
    my $before = scalar @{ $f2->calls };
    my $br = Odoo::Ops::Runner->apply( ctx_for( $f2, allow_writes => 1, approval => 'none' ), $bp, dir => tempdir( DIR => $tmp ), batch => 5 );
    ok( $br->ok, 'batch apply ok' ) or do { open my $jf, '<', $br->to_hash->{journal} or die; diag $_ for grep { /"failed"/ } <$jf> };
    is( $br->counts->{done}, 7, 'seven created' );
    is( $br->counts->{skipped}, 2, 'the unchanged row and the one someone else made are skipped' );
    is( $br->verified, 7, 'every created one read back' );
    my @creates = grep { $_->[1] eq 'execute_kw' && $_->[6] eq 'create' } @{ $f2->calls }[ $before .. $#{ $f2->calls } ];
    is( scalar @creates, 3, 'three create calls: a batch of four (five minus the reused one), the one after the gap... and the trailing single' )
        or diag explain [ map { scalar @{ $_->[7][0] } } @creates ];
    open my $jf, '<', $br->to_hash->{journal} or die;
    my @seqs = map { /"seq":(\d+)/ ? $1 : () } grep { /"type":"change"/ } <$jf>;
    is_deeply( \@seqs, [ 1 .. 9 ], 'journal lines in plan order' );
    my ($b4) = grep { $_->{ref} eq 'B004' } values %{ $f2->{data}{'res.partner'} };
    ok( !$b4, 'B004 was not created twice (the other one is b004)' );
    # a batch that fails as a whole is retried one at a time, so the failing change is named
    my $f3 = make_fake();
    my $p3 = run_op( $f3, model => 'res.partner', key => ['ref'], records => [ map { { ref => "F$_", name => "Fail $_" } } 1 .. 3 ] );
    $f3->{fail}{'res.partner.create'} = undef;
    my $n = 0;
    $f3->{methods}{'res.partner.create'} = sub ($fk, $args, $kw) {
        my $v = $args->[0];
        die Odoo::Error->new( kind => 'fault', message => 'batch refused' ) if ref $v eq 'ARRAY';
        die Odoo::Error->new( kind => 'fault', message => "F2 is bad" ) if $v->{ref} eq 'F2';
        return $fk->_create( 'res.partner', $v );
    };
    my $r3 = Odoo::Ops::Runner->apply( ctx_for( $f3, allow_writes => 1, approval => 'none' ), $p3, dir => tempdir( DIR => $tmp ), batch => 10 );
    is_deeply( [ @{ $r3->counts }{qw(done failed not_attempted)} ], [ 1, 1, 1 ], 'retried singly: F1 done, F2 failed and named, F3 not attempted' )
        or diag explain $r3->counts;
}

# --- 0.08: a require: hold reaches the import as held-rule -----------------------------
{
    spew( "$tmp/rq.csv", "CODE,NAME,MAIL\nQ1,Good Co,good\@x.example\nQ2,Bad Mail Co,not-an-address\n" );
    spew( "$tmp/rq.yaml", <<'YAML' );
source: rq
target: res.partner
reader: { kind: csv, path: rq.csv, key: CODE }
match: { keys: [ref] }
fields:
  ref:   { from: CODE }
  name:  { from: NAME, transform: [title_case] }
  email: { from: MAIL, transform: [trim, lower], require: email }
YAML
    my $rp = run_op( make_fake(), mapping => "$tmp/rq.yaml" );
    is_deeply( $rp->buckets, { create => 1, 'held-rule' => 1 }, 'require: a failing row is held-rule, the other created' ) or diag explain $rp->buckets;
    my ($h) = grep { $_->{action} eq 'hold' } @{ $rp->changes };
    is( $h->{reason}, 'rule:email email failed', 'with the field and the rule named' );
}

# --- refusals by name ------------------------------------------------------------------
like( caught { run_op( $fake, model => 'res.partner', key => ['ref'] ) }, qr/exactly one of records, rows, mapping \(got none\)/, 'no input refused' );
like( caught { run_op( $fake, %p, rows => "$tmp/p.csv" ) }, qr/got records rows/, 'two inputs refused' );
like( caught { run_op( $fake, key => ['ref'], records => [] ) }, qr/model is required/, 'model required' );
like( caught { run_op( $fake, model => 'res.partner', records => [] ) }, qr/key is required/, 'key required' );
like( caught { run_op( $fake, model => 'res.partner', key => ['nope'], records => [] ) }, qr/key field 'nope' is not a field/, 'key checked' );
like( caught { run_op( $fake, model => 'res.partner', key => ['ref'], records => [ { ref => 'x', nosuch => 1 } ] ) }, qr/'nosuch' is not a field of res.partner/, 'unknown field refused before any read' );
like( caught { run_op( $fake, model => 'res.partner', key => ['ref'], records => [ { ref => 'x', display_name => 1 } ] ) }, qr/read-only and not stored/, 'read-only computed field refused' );
like( caught { run_op( $fake, model => 'res.partner', key => ['ref'], records => [], policy => { name => 'maybe' } ) }, qr/unknown policy 'maybe'/, 'policy checked' );
like( caught { run_op( $fake, model => 'res.partner', key => ['ref'], records => [], lookup => { name => 'code' } ) }, qr/lookup names 'name', which is not a relational/, 'lookup checked' );

# --- the kinds: a caller's mistake is usage, with a fix that matches the message ----------------
{
    my $e = caught { run_op( $fake, model => 'res.partner', key => ['ref'], records => [ { ref => 'x', child_ids => ['a'] } ] ) };
    ok( ref $e && $e->kind eq 'usage', 'a one2many field in a row is usage' );
    like( $e->fix, qr/load res\.partner with its own import: oom-ops describe core\.import/, 'and the fix says what to load, and where to look' );
    $e = caught { run_op( $fake, model => 'res.partner', key => ['comment'], records => [] ) };
    ok( ref $e && $e->kind eq 'usage', 'a text key is usage' );
    is( $e->fix, 'use a char, integer, date, datetime or many2one field as key', 'with the fix that matches' );
    $e = caught { run_op( $fake, model => 'res.partner', key => ['nope'], records => [] ) };
    ok( ref $e && $e->kind eq 'usage' && $e->fix, 'an unknown key field is usage with a fix' );
    $e = caught { run_op( $fake, model => 'res.partner', key => ['ref'], records => [ { ref => 'x', nosuch => 1 } ] ) };
    ok( ref $e && $e->kind eq 'usage' && $e->fix, 'an unknown field in a row is usage with a fix' );
}

# --- a composite key: the lines of an order --------------------------------------------------------
{
    my %lf = (
        'sale.order.line' => {
            order_id => { type => 'many2one', relation => 'sale.order', store => 1 },
            product_id => { type => 'many2one', relation => 'product.product', store => 1 },
            name => { type => 'char', store => 1 }, product_uom_qty => { type => 'float', store => 1 },
        },
        'sale.order' => { name => $c->() }, 'product.product' => { name => $c->() },
    );
    my $mk = sub () {
        Odoo::Test::FakeOdoo->new( fields => \%lf, records => {
            'sale.order' => [ { id => 1, name => 'S1' }, { id => 2, name => 'S2' } ],
            'product.product' => [ { id => 10, name => 'Desk' }, { id => 11, name => 'Chair' } ],
            'sale.order.line' => [
                { id => 100, order_id => 2, product_id => 10, name => 'Desk', product_uom_qty => 1 },
                { id => 101, order_id => 2, product_id => 11, name => 'Chair', product_uom_qty => 1 },
            ],
        } );
    };
    my @rows = (
        { key => 'a', values => { order_id => 'S1', product_id => 'Desk',  name => 'Desk',  product_uom_qty => 2 } },
        { key => 'b', values => { order_id => 'S1', product_id => 'Chair', name => 'Chair', product_uom_qty => 4 } },
    );
    my %lp = ( model => 'sale.order.line', key => [ 'order_id', 'product_id' ], records => \@rows );
    my $f1 = $mk->();
    my $lplan = run_op( $f1, %lp );
    is_deeply( $lplan->buckets, { create => 2 }, 'two lines of one order are two creates, not one line and a match' ) or diag explain $lplan->buckets;
    ok( ( grep { /existing records considered: 0 .*those of the order_id values the rows name/ } @{ $lplan->to_hash->{notes} } ),
        'only the lines of the order the rows name are considered (S2\'s two lines are not)' ) or diag explain $lplan->to_hash->{notes};
    is_deeply( $lplan->changes->[0]{unique_by}, { fields => [ 'order_id', 'product_id' ] }, 'the create carries the composite for the apply-time re-check' );
    apply( $f1, $lplan );
    is( scalar @{ $f1->all_ids('sale.order.line') }, 4, 'both lines made' );
    my $again = run_op( $f1, %lp );
    is_deeply( $again->buckets, { unchanged => 2 }, 'a re-run recognises both lines' ) or diag explain $again->buckets;

    # the apply-time check: a line made since planning is reused, the other is made
    my $f2 = $mk->();
    my $stale = run_op( $f2, %lp );
    $f2->insert( 'sale.order.line', { order_id => 1, product_id => 10, name => 'Desk', product_uom_qty => 9 } );
    my $res = apply( $f2, $stale );
    is( $res->counts->{skipped}, 1, 'the line made since planning is reused' );
    is( scalar( grep { $f2->record( 'sale.order.line', $_ )->{order_id} == 1 } @{ $f2->all_ids('sale.order.line') } ), 2, 'and no duplicate of it is made' );

    my $held = run_op( $mk->(), %lp, records => [ { key => 'x', values => { order_id => 'S1', product_id => '', name => 'No product' } } ] );
    my ($h) = grep { $_->{action} eq 'hold' } @{ $held->changes };
    is( $h->{bucket}, 'no-key', 'a line without its product is held no-key' );
    like( $h->{reason}, qr/key field product_id is empty/, 'naming the empty field' );
}

done_testing;
