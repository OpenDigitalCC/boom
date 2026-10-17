use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Portable;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Import;
use Odoo::Ops::Core::OneRecord;

# many2one_reference (ir.attachment.res_id) is a whole number on the wire, on
# every series: Odoo 19 refuses the string.

my $tmp = tempdir( CLEANUP => 1 );
my $c   = sub { { type => 'char', store => 1 } };
my $d   = { type => 'many2one_reference', string => 'Resource ID', store => 1 };

my %p = Odoo::Portable::describe($d);
is( $p{portable_type}, 'integer', 'Portable types a many2one_reference as integer' );

my ( $ok, $v ) = Odoo::Ops::Core::OneRecord->coerce( $d, '42' );
ok( $ok && $v == 42 && !ref $v, 'core.set/core.make coerce reads 42' );
my $json = JSON::PP->new->canonical->encode( [$v] );
is( $json, '[42]', 'and sends it as a JSON number' );
( $ok, $v ) = Odoo::Ops::Core::OneRecord->coerce( $d, 'abc' );
ok( !$ok && $v =~ /not an integer/, 'a word is refused' );
is( Odoo::Ops::Core::OneRecord->schema_entry($d)->{portable_type}, 'integer', 'schema entry says integer' );
is( Odoo::Ops::Core::OneRecord->shape($d), 'a whole number (the id)', 'the fix line says how to write it' );
my $vals = Odoo::Ops::Core::OneRecord->typed_values( 'core.set', 'ir.attachment', { res_id => $d }, { res_id => '7' } );
is( JSON::PP->new->encode($vals), '{"res_id":7}', 'typed_values sends a number' );

my %fields = ( 'ir.attachment' => { name => $c->(), res_model => $c->(), res_id => $d, active => { type => 'boolean', store => 1 } } );
my $fake = Odoo::Test::FakeOdoo->new( fields => \%fields, records => { 'ir.attachment' => [] } );
my $ctx  = Odoo::Ops::Context->new(
    config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
    credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
my $plan = Odoo::Ops::Core::Import->new( ctx => $ctx, params => {
    model => 'ir.attachment', key => 'name',
    records => [ { key => 'a1', values => { name => 'fx33.txt', res_model => 'res.partner', res_id => '12' } } ],
} )->run;
my ($create) = grep { $_->{action} eq 'create' } @{ $plan->changes };
ok( $create, 'the attachment row is a create' );
is( JSON::PP->new->canonical->encode( $create->{vals} ), '{"name":"fx33.txt","res_id":12,"res_model":"res.partner"}',
    'core.import sends res_id as a number' );

done_testing;
