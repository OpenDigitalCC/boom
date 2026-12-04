use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Test::StockFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# stock-57: every picking stock.transfer creates is in the result's created (and in custom's created list, which keeps
# what it returned), and an optional origin is the picking's origin without touching the change key.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub journal ($r) { ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] }
sub why ($r) { join ' | ', map { $_->{error}{message} // $_->{reason} // '' } grep { $_->{error} || $_->{reason} } @{ journal($r) } }
sub fresh () {
    my $fake = Odoo::Test::StockFixture->new( sales => 1 );
    $fake->record( 'ir.module.module', 3 )->{state} = 'installed';
    return $fake;
}
my %where = ( from => 'WH/Stock', to => 'WH/Stock/Bay A', reason => 'the wall display shows it' );
sub plan_for ($fake, %o) { run_op( $fake, 'stock.transfer', %where, lines => [ { product => 'P30', quantity => '3' } ], %o ) }
my $KEY = 'transfer:WH/Stock>WH/Stock/Bay A';

# --- created, for each stop -----------------------------------------------------------------------------------
for my $stop (qw(validated reserved)) {
    my $fake = fresh();
    my $r = apply( $fake, plan_for( $fake, stop => $stop ) );
    ok( $r->ok, "stop=$stop applied" ) or diag why($r);
    my $ids = $r->created->{'stock.picking'};
    is( scalar @{ $ids // [] }, 1, "stop=$stop: the picking is in created" );
    my ($c) = grep { $_->{kind} eq 'transfer' } @{ $r->custom };
    is_deeply( [ map { $_->{id} } @{ $c->{created} } ], $ids, "stop=$stop: custom's created list names the same id" );
    my ($m) = @{ $c->{created} };
    is( $m->{model}, 'stock.picking', 'with its model' );
    is( $m->{state}, $stop eq 'validated' ? 'done' : 'assigned', "and its state ($m->{state})" );
    is( $m->{name}, $fake->record( 'stock.picking', $m->{id} )->{name}, 'and its name' );
    is( $c->{returned}, $stop eq 'validated' ? $m->{name} : $c->{returned}, 'custom still returns what it did' );
    ok( ( $stop eq 'validated' ? !ref $c->{returned} : $c->{returned}{pickings}[0]{id} == $m->{id} ), "stop=$stop: custom's returned is unchanged" );
}

# --- several pickings in one apply ----------------------------------------------------------------------------
{
    my $fake = fresh();
    # one operation run that plans two transfers (two changes, two pickings)
    no warnings 'redefine';
    my $orig = \&Odoo::Ops::Stock::Transfer::plan;
    local *Odoo::Ops::Stock::Transfer::plan = sub ($self) {
        my $one = $orig->($self);
        $self->{params}{to}    = 'WH/Output';
        $self->{params}{lines} = [ { product => 'C40', quantity => '2' } ];
        my $two = $orig->($self);
        $one->add( %$_ ) for @{ $two->changes };
        $one->set_input_count(2);
        return $one;
    };
    my $plan = plan_for( $fake, stop => 'reserved' );
    is( scalar @{ $plan->changes }, 2, 'a plan of two transfers' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'two transfers applied' ) or diag why($r);
    my $ids = $r->created->{'stock.picking'};
    is( scalar @$ids, 2, 'both pickings are in created' );
    is_deeply( [ sort { $a <=> $b } map { $_->{created}[0]{id} } grep { $_->{kind} eq 'transfer' } @{ $r->custom } ], [ sort { $a <=> $b } @$ids ], 'and in custom, one each' );
}

# --- every row held: nothing created ----------------------------------------------------------------------------
{
    my $fake = fresh();
    no warnings 'redefine';
    local *Odoo::Ops::Stock::Transfer::_line_reserves = sub { 1 };
    my $plan = run_op( $fake, 'stock.transfer', %where, stop => 'reserved', lines => [ { product => 'P30', package => 'PAL-12', quantity => '1' } ] );
    is_deeply( $plan->buckets, { 'no-match' => 1 }, 'the row is held' );
    my $r = apply( $fake, $plan );
    is_deeply( $r->created, {}, 'created is empty' );
    is( scalar( grep { ( $_->{kind} // '' ) eq 'transfer' } @{ $r->custom } ), 0, 'and no transfer ran' );
}

# --- origin ------------------------------------------------------------------------------------------------------
sub origin_of ($fake, $r) { $fake->record( 'stock.picking', $r->created->{'stock.picking'}[0] )->{origin} }
{
    my $fake = fresh();
    my $plan = plan_for( $fake, stop => 'reserved', origin => 'wallboard demo' );
    like( join( "\n", @{ $plan->notes } ), qr/origin: wallboard demo/, 'the plan shows the origin' );
    is( $plan->changes->[0]{key}, $KEY, 'the change key is unchanged by origin' );
    is( origin_of( $fake, apply( $fake, $plan ) ), 'wallboard demo', 'given: it is the picking origin' );
}
{
    my $fake = fresh();
    my $plan = plan_for($fake);
    like( join( "\n", @{ $plan->notes } ), qr/origin: \Q$KEY\E \(the change key\)/, 'not given: the plan shows the key as the origin' );
    is( origin_of( $fake, apply( $fake, $plan ) ), $KEY, 'not given: the origin is the change key, as before' );
}
{
    my $fake = fresh();
    my $max = 'x' x 64;
    is( origin_of( $fake, apply( $fake, plan_for( $fake, origin => $max ) ) ), $max, '64 characters is kept whole' );
    my $err = caught { plan_for( $fake, origin => 'x' x 65 ) };
    like( $err, qr/stock\.transfer: origin is 65 characters; the picking holds at most 64/, 'longer is refused at plan time, named' );
    like( caught { plan_for( $fake, origin => '  ' ) }, qr/stock\.transfer: origin is empty/, 'a blank origin is refused, named' );
}

# --- the key is not the origin -------------------------------------------------------------------------------------
{
    my $fake = fresh();
    my $a = plan_for( $fake, origin => 'label one' );
    my $b = plan_for( $fake, origin => 'label two' );
    is( $a->changes->[0]{key}, $b->changes->[0]{key}, 'the same transfer keeps the same key whatever its origin' );
    my $r = apply( $fake, $a );
    my ($e) = grep { ( $_->{action} // '' ) eq 'custom' } @{ journal($r) };
    is( $e->{key}, $b->changes->[0]{key}, 'the journal holds the key under key, so the picking is found by it' );
    is( $e->{id}, $r->created->{'stock.picking'}[0], 'with the id of the picking in created' );
    is( $fake->record( 'stock.picking', $e->{id} )->{origin}, 'label one', 'and the origin is not the key' );
}

done_testing;
