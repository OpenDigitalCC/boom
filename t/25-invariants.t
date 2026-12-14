use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Invariant;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Core::Import;

my $tmp = tempdir( CLEANUP => 1 );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : ( ref $@ ? $@->message : $@ ) }
sub spew ($path, $text) { make_path( ( $path =~ s{/[^/]+\z}{}r ) ); open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }

# --- a malformed invariant refuses by name -------------------------------------------------
my $head = "model: x.model\nseries: 16\neffects: []\ninvariants:\n";
my %bad = (
    'needs a name'         => "  - model: x.model\n    expect: 0\n",
    'needs a model'        => "  - name: n\n    expect: 0\n",
    'needs expect'         => "  - name: n\n    model: x.model\n",
    'use count or sum'     => "  - name: n\n    model: x.model\n    check: median\n    expect: 0\n",
    'a number or unchanged' => "  - name: n\n    model: x.model\n    expect: lots\n",
    'a sum is unchanged or crossings' => "  - name: n\n    model: x.model\n    check: sum\n    field: q\n    expect: 0\n",
    'needs field'          => "  - name: n\n    model: x.model\n    check: sum\n    expect: unchanged\n",
    'field comparison cannot sit under' => "  - name: n\n    model: x.model\n    domain: [\"|\", [\"a\",\"=\",1], [\"b\",\"=\",{field: c}]]\n    expect: 0\n",
    'not supported'        => "  - name: n\n    model: x.model\n    domain: [[\"a\",\"like\",{field: c}]]\n    expect: 0\n",
);
for my $why ( sort keys %bad ) {
    my $d = "$tmp/bad-" . ( $why =~ s/\W+/-/gr );
    spew( "$d/x.model/16.yaml", $head . $bad{$why} );
    like( caught { Odoo::Ops::Behaviour->load( model => 'x.model', series => 16, dirs => [$d] ) }, qr/\Q$why\E/, "invariant that '$why' is refused" );
}

# --- the shipped files carry the two invariants the spec names -------------------------------
my ($prob) = @{ Odoo::Ops::Behaviour->load( model => 'crm.lead', series => 16 )->invariants };
is( $prob->{name}, 'probability-manual', 'crm.lead declares the probability invariant' );
is( $prob->{expect}, 0, 'expecting none' );
is_deeply( $prob->{domain}[1][2], { field => 'automated_probability' }, 'a field comparison in the domain' );
my ($se3) = @{ Odoo::Ops::Behaviour->load( model => 'stock.quant', series => 16 )->invariants };
is_deeply( [ @{$se3}{qw(check expect field)} ], [ 'sum', 'crossings', 'quantity' ], 'stock.quant declares the lot totals, expecting the crossings (stock-65)' );

# --- apply around a plan --------------------------------------------------------------------
spew( "$tmp/beh/res.partner/16.yaml", <<'YAML' );
model: res.partner
series: 16
effects: []
invariants:
  - name: no-bad-address
    text: nobody has the address bad@x.example
    model: res.partner
    domain: [["email", "=", "bad@x.example"]]
    expect: 0
  - name: name-is-not-ref
    text: no partner is named as its own reference
    model: res.partner
    domain: [["name", "=", { field: ref }]]
    expect: 0
  - name: score-total
    text: the score of each group does not move
    check: sum
    model: res.partner
    domain: []
    field: score
    group_by: [grp]
    expect: unchanged
  - name: head-count
    text: the number of partners does not change
    model: res.partner
    domain: []
    expect: unchanged
YAML
my $c = sub { { type => 'char', store => 1 } };
sub fresh_fake () {
    return Odoo::Test::FakeOdoo->new(
        fields  => { 'res.partner' => { ref => $c->(), name => $c->(), email => $c->(), grp => $c->(), score => { type => 'float', store => 1 }, active => { type => 'boolean', store => 1 } } },
        records => { 'res.partner' => [
            { id => 1, ref => 'C1', name => 'One', email => 'one@x.example', grp => 'a', score => 5, active => 1 },
            { id => 2, ref => 'C2', name => 'Two', email => 'two@x.example', grp => 'a', score => 7, active => 1 },
        ] },
    );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/beh"] );
}
sub plan_for ($fake, @records) {
    return Odoo::Ops::Core::Import->new( ctx => ctx_for($fake), params => { model => 'res.partner', key => ['ref'], on_match => 'overwrite', records => \@records } )->run;
}
sub apply_plan ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub row ($result, $name) { ( grep { $_->{name} eq $name } @{ $result->invariants } )[0] }

# a clean plan: a new partner, nothing violated
my $fake  = fresh_fake();
my $plan  = plan_for( $fake, { ref => 'C3', name => 'Three', email => 'three@x.example' } );
ok( ( grep { $_ eq 'search_read' } @{ $plan->scope->{'res.partner'} } ), 'the plan scope can read the model for the invariants' );
my $r = apply_plan( $fake, $plan );
is( scalar @{ $r->invariants }, 4, 'four invariants evaluated' );
is( $r->invariants_failed, 1, 'one failed: the head count, which the new partner moved' );
ok( !$r->ok, 'so the result is not ok, though every change was done' );
is( $r->counts->{done}, 1, 'and nothing was undone' );
my $hc = row( $r, 'head-count' );
is( $hc->{before}, 2, 'head-count: before' );
is( $hc->{after}, 3, 'and after' );
ok( !$hc->{ok}, 'a count that moved is not unchanged' );
# head-count moved: that is a failure, so the result says so (checked below); here the clean-plan case is the other three
my $r_clean_fake = fresh_fake();
my $upd = apply_plan( $r_clean_fake, plan_for( $r_clean_fake, { ref => 'C1', name => 'Uno' } ) );
is( $upd->invariants_failed, 0, 'an update that moves nothing the invariants watch passes all four' );
ok( $upd->ok, 'ok' );
is_deeply( [ map { $_->{ok} } @{ $upd->invariants } ], [ 1, 1, 1, 1 ], 'every row ok' );
my $sc = row( $upd, 'score-total' );
is_deeply( [ @{ $sc->{before} }{qw(groups total)} ], [ 1, 12 ], 'the sum reports its groups and total before' );
is_deeply( [ @{ $sc->{after} }{qw(groups total)} ], [ 1, 12 ], 'and after' );

# a violation: the new partner has the forbidden address and is named as its own ref
my $fv = fresh_fake();
my $pv = plan_for( $fv, { ref => 'C9', name => 'C9', email => 'bad@x.example' } );
my $rv = apply_plan( $fv, $pv );
is( $rv->invariants_failed, 3, 'three invariants failed (bad address, name is ref, head count)' );
ok( !$rv->ok, 'the result is not ok' );
ok( !row( $rv, 'no-bad-address' )->{ok}, 'the address invariant is violated' );
is( row( $rv, 'no-bad-address' )->{after}, 1, 'by one record' );
is( row( $rv, 'no-bad-address' )->{before}, 0, 'where there was none' );
ok( !row( $rv, 'name-is-not-ref' )->{ok}, 'the field-to-field comparison caught the second' );
is( scalar( grep { $_->{ref} eq 'C9' } values %{ $fv->{data}{'res.partner'} } ), 1, 'nothing was reverted' );
my ( undef, undef, $footer ) = Odoo::Ops::Journal->read( $rv->to_hash->{journal} );
is( $footer->{invariants_failed}, 3, 'the journal footer carries the count' );
is( scalar @{ $footer->{invariants} }, 4, 'and the rows' );

# a sum that moves names the groups
my $fs = fresh_fake();
my $rs = apply_plan( $fs, plan_for( $fs, { ref => 'C1', score => 9 } ) );
my $moved = row( $rs, 'score-total' );
ok( !$moved->{ok}, 'a changed score moves its group total' );
is_deeply( $moved->{changed}, { a => { before => 12, after => 16 } }, 'and the row names the group and both totals' );

# an invariant already broken and left alone is reported, not blamed on the apply
my $fp = fresh_fake();
$fp->insert( 'res.partner', { ref => 'OLD', name => 'OLD', email => 'old@x.example', grp => 'b', score => 0, active => 1 } );
my $rp = apply_plan( $fp, plan_for( $fp, { ref => 'C2', email => 'two2@x.example' } ) );
my $pre = row( $rp, 'name-is-not-ref' );
ok( !$pre->{ok}, 'the standing violation shows as not ok' );
ok( $pre->{preexisting}, 'marked as there before the apply' );
is( $rp->invariants_failed, 0, 'and does not fail the run' );
ok( $rp->ok, 'which stays ok' );

# a plan saved without the read scope cannot be checked, and says so
my $fo = fresh_fake();
my $ho = Odoo::Ops::Plan->new( op => 'hand', instance => ctx_for($fo)->instance, input_count => 1 );
$ho->add( bucket => 'w', action => 'write', model => 'res.partner', id => 1, vals => { name => 'Uno' }, before => { name => 'One' } );
$ho->set_scope( { 'res.partner' => [qw(read write)] } );
my $ro = apply_plan( $fo, $ho->finalize );
is( scalar( grep { $_->{skipped} } @{ $ro->invariants } ), 4, 'every invariant is marked skipped' );
like( ( grep { $_->{skipped} } @{ $ro->invariants } )[0]{skipped}, qr/lacks search_read on res\.partner/, 'saying why' );
is( $ro->invariants_failed, 0, 'a skipped check is not a failure' );
is( $fo->record( 'res.partner', 1 )->{name}, 'Uno', 'and the write was made' );

# a model with no invariants: no rows, nothing read
my $fq = fresh_fake();
my $hq = Odoo::Ops::Plan->new( op => 'hand', instance => ctx_for($fq)->instance, input_count => 1 );
$hq->add( bucket => 'w', action => 'write', model => 'res.partner', id => 1, vals => { name => 'Uno' }, before => { name => 'One' } );
$hq->set_scope( { 'res.partner' => [qw(read write)] } );
my $ctx_q = ctx_for( $fq, allow_writes => 1, approval => 'none' );
$ctx_q->{profile_dirs} = ["$tmp/no-such-dir"];
$ctx_q->{behaviours} = {};
my $rq = Odoo::Ops::Runner->apply( $ctx_q, $hq->finalize, dir => tempdir( DIR => $tmp ) );
is_deeply( $rq->invariants, [], 'no behaviour with invariants: no rows' );
ok( $rq->ok, 'and the result is ok' );

done_testing;
