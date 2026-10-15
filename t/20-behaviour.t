use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Test::StockFixture;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Core::Import;

my $tmp = tempdir( CLEANUP => 1 );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text) { make_path( ( $path =~ s{/[^/]+\z}{}r ) ); open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }

# --- the shipped files load and say what they know -------------------------------------
my $lead = Odoo::Ops::Behaviour->load( model => 'crm.lead', series => 16 );
ok( $lead->known, 'crm.lead 16 is known' );
is( scalar @{ $lead->effects }, 5, 'five effects recorded' );
my @assign = $lead->effects_for( write => ['user_id'] );
is( scalar @assign, 1, 'writing user_id has one effect' );
like( $assign[0]{effect}, qr/emails the new assignee/, 'the assignment notice' );
ok( $assign[0]{suppress}{context}{mail_auto_subscribe_no_notify}, 'and how to suppress it' );
is( scalar $lead->effects_for( write => ['name'] ), 0, 'writing the title has none' );
is( scalar $lead->effects_for( write => [ 'street', 'name' ] ), 1, 'an address write re-scores' );
is( scalar $lead->effects_for( call => 'action_unarchive' ), 1, 'a call by method' );
is( $lead->route('log_note')->{via}, 'mail.message.create', 'a route by name' );
ok( grep( { $_ eq 'acting_user_email' } @{ $lead->probes } ), 'probes named' );

spew( "$tmp/inherit/x.model/16.yaml", "model: x.model\nseries: 16\neffects: []\n" );
my $inh = Odoo::Ops::Behaviour->load( model => 'x.model', series => 19, dirs => ["$tmp/inherit"] );
is( $inh->series, 16, 'a series without a file inherits the nearest lower' );
like( $inh->warnings->[0], qr/using 16/, 'and says so' );
for my $s (qw(17 18 19)) {
    my $own = Odoo::Ops::Behaviour->load( model => 'crm.lead', series => $s );
    is( $own->series, $s, "crm.lead has its own $s file" );
    is_deeply( $own->warnings, [], "and says nothing about inheriting for $s" );
}
my $none = Odoo::Ops::Behaviour->load( model => 'res.country', series => 16 );
ok( !$none->known, 'a model without a file is an empty behaviour' );
is( scalar $none->effects_for( write => ['name'] ), 0, 'with no effects' );
my $pick = Odoo::Ops::Behaviour->load( model => 'stock.picking', series => 19 );
is( $pick->series, 19, 'stock.picking has its own 19 file' );
ok( scalar( $pick->effects_for('validate') ) >= 3, 'validation effects on 19' );
for my $m (qw(mail.activity stock.move.line)) {
    ok( Odoo::Ops::Behaviour->load( model => $m, series => 16 )->known, "$m 16 loads" );
}

# --- a file is checked by name -----------------------------------------------------------
spew( "$tmp/bad/x.model/16.yaml", "model: x.model\nseries: 16\neffects:\n  - on: poke\n    effect: nothing\n    evidence: none\n" );
like( caught { Odoo::Ops::Behaviour->load( model => 'x.model', series => 16, dirs => ["$tmp/bad"] ) }, qr/not create, write, call or validate/, 'an unknown trigger refuses' );
spew( "$tmp/bad2/x.model/16.yaml", "model: x.model\nseries: 16\neffects:\n  - on: write\n    effect: nothing\n" );
like( caught { Odoo::Ops::Behaviour->load( model => 'x.model', series => 16, dirs => ["$tmp/bad2"] ) }, qr/needs evidence/, 'an effect without evidence refuses' );

# --- annotation on a plan: a partner behaviour in a test dir ---------------------------------
spew( "$tmp/beh/res.partner/16.yaml", <<'YAML' );
model: res.partner
series: 16
effects:
  - on: create
    fields: [email]
    effect: sends a welcome mail to the new contact
    suppress: { context: { mail_create_nolog: true } }
    evidence: made up for the test
  - on: write
    fields: [name]
    effect: renames the company's child contacts too
    evidence: made up for the test
YAML
my $c  = sub { { type => 'char', store => 1 } };
my $fake = Odoo::Test::FakeOdoo->new(
    fields  => { 'res.partner' => { ref => $c->(), name => $c->(), email => $c->(), active => { type => 'boolean', store => 1 } } },
    records => { 'res.partner' => [ { id => 1, ref => 'C1', name => 'Old', email => 'c1@x.example', active => 1 } ] },
);
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/beh"] );
}
my $plan = Odoo::Ops::Core::Import->new( ctx => ctx_for($fake), params => {
    model => 'res.partner', key => ['ref'], on_match => 'overwrite',
    records => [ { ref => 'C1', name => 'New' }, { ref => 'C2', name => 'Made', email => 'c2@x.example' } ],
} )->run;
my %by = map { $_->{key} => $_ } @{ $plan->changes };
my $w = $by{'src:row1'};
# the effects are stated once per model on the plan; each change names its model's entry
is( $w->{effects_ref}, 'res.partner', 'the write points at its model\'s effects' );
my $fx = $plan->effects->{'res.partner'};
is( scalar @$fx, 2, 'two effects stated once for the model, not once per row' );
my ($rename) = grep { $_->{effect} =~ /renames the company/ } @$fx;
is( $rename->{changes}, 1, 'the rename is triggered by one change' );
is( $rename->{suppressed}, 0, 'standing: nothing in the context suppresses it' );
my $cr = $by{'src:row2'};
my ($welcome) = grep { $_->{effect} =~ /welcome mail/ } @$fx;
is( $welcome->{suppressed}, 1, 'the create under the quiet context has its mail suppressed' );
is( $cr->{effects_ref}, 'res.partner', 'and points at the model too' );
like( $plan->to_hash->{notes}[-1], qr/side effects: 1 standing, 1 suppressed/, 'the plan counts them' ) or diag explain $plan->to_hash->{notes};
# the commentary is outside the seal: the same plan without it has the same fingerprint
my $sealed = Odoo::Ops::Plan->from_hash( $plan->to_hash );
is( $sealed->fingerprint, $plan->fingerprint, 'a saved and loaded plan keeps its fingerprint and its effects_ref' );
is( $sealed->changes->[0]{effects_ref}, 'res.partner', 'effects_ref survives the round trip' );
is_deeply( $sealed->effects, $plan->effects, 'so do the effects' );
# quiet off: both stand
my $loud = Odoo::Ops::Core::Import->new( ctx => ctx_for($fake), params => {
    model => 'res.partner', key => ['ref'], quiet => 0, records => [ { ref => 'C2', name => 'Made', email => 'c2@x.example' } ],
} )->run;
is( $loud->effects->{'res.partner'}[0]{suppressed}, 0, 'without the quiet context the mail stands' );

# --- a transfer is annotated with the picking's validation effects ----------------------------
my $stock = Odoo::Test::StockFixture->new;
my $reg   = Odoo::Ops::Registry->new;
my $net   = $reg->class_for('stock.net')->new( ctx => ctx_for($stock), params => {} )->run;
my ($t) = grep { $_->{action} eq 'custom' } @{ $net->changes };
my $teff = $net->effects->{ $t->{model} } // [];
ok( $t->{effects_ref} && @$teff >= 3, 'a transfer plan states the validation effects of stock.picking 16 once' ) or diag explain $net->effects;
ok( grep( { $_->{requires}{acting_user_email} } @$teff ), 'one of them requires the acting user to have an email address' );

done_testing;
