use strict;
use warnings;
use Test::More;
use lib 't/lib';

use Odoo::Client;
use Odoo::Portable;
use Odoo::Test::FakeOdoo;

# `properties` fields (V3, live 2026-10-13 on 16, 18 and 19): fields_get says
# type properties (store true; on crm.lead the definition lives on the
# team: crm.team.lead_properties_definition, type properties_definition);
# a read answers a list of definition hashes each carrying its value.
# Neither type is a stored scalar or a relation: no portable type.

my %FIELDS = (
    'crm.team' => {
        name                       => { type => 'char', store => 1 },
        lead_properties_definition => { type => 'properties_definition', store => 1 },
    },
    'crm.lead' => {
        name            => { type => 'char', store => 1 },
        team_id         => { type => 'many2one', relation => 'crm.team', store => 1 },
        lead_properties => { type => 'properties', store => 1, definition_record => 'team_id',
            definition_record_field => 'lead_properties_definition' },
        tag_ids         => { type => 'many2many', relation => 'crm.tag', store => 1 },
        message_ids     => { type => 'one2many', relation => 'mail.message', store => 1 },
        computed_note   => { type => 'char', store => 0 },
    },
);
my @PROPS = (
    { name => 'oom_note', type => 'char',    string => 'Note', value => 'hello' },
    { name => 'oom_size', type => 'integer', string => 'Size', value => 7 },
);

my $fake = Odoo::Test::FakeOdoo->new(
    fields  => \%FIELDS,
    records => { 'crm.team' => [ { name => 'T' } ], 'crm.lead' => [ { name => 'L1', team_id => 1, lead_properties => \@PROPS } ] },
);
my $odoo = Odoo::Client->new( url => 'https://x.example', db => 'd', login => 'l', api_key => 'k',
    transport => $fake, retries => [0] );
my $lead = $odoo->model('crm.lead');

is_deeply( { Odoo::Portable::describe( $FIELDS{'crm.lead'}{lead_properties} ) }, {}, 'properties has no portable type' );
is_deeply( { Odoo::Portable::describe( $FIELDS{'crm.team'}{lead_properties_definition} ) }, {}, 'nor has properties_definition' );
ok( !Odoo::Portable::is_portable_type('properties'), 'and properties is not in the vocabulary' );

my %dflt = map { $_ => 1 } @{ $lead->default_fields };
ok( $dflt{lead_properties}, 'a stored properties field is in the default read (it reads without fault on 16, 18, 19)' );
ok( !$dflt{message_ids} && !$dflt{tag_ids} && !$dflt{computed_note}, 'x2many and non-stored stay out as before' );
ok( ( grep { $_ eq 'lead_properties_definition' } @{ $odoo->model('crm.team')->default_fields } ),
    'the definition on the team reads too' );

my $rows = $lead->search_read( [], $lead->default_fields );
is( scalar @$rows, 1, 'search_read over the default fields does not fault' );
is_deeply( $rows->[0]{lead_properties}, \@PROPS, 'the value is the list of definitions with their values' );

my $rec = $lead->find( [ [ 'name', '=', 'L1' ] ] );
is_deeply( $rec->lead_properties, \@PROPS, 'Record accessor returns the list' );
is( $rec->lead_properties->[1]{value}, 7, 'a value is reached through its entry' );

ok( $lead->write( [1], { lead_properties => [ { name => 'oom_note', value => 'changed' } ] } ), 'a list of name/value writes' );
is( $lead->read( [1], ['lead_properties'] )->[0]{lead_properties}[0]{value}, 'changed', 'and reads back' );

done_testing;
