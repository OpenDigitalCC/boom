use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;

# Live test of `properties` fields (V3) on crm.lead: a definition on a
# team, a lead with values, read back through search_read, default_fields
# and a Record. Seeds under a fresh stamp and removes what it made. Needs
# the same config as t/99; skips without one.
my $conf_path = $ENV{ODOO_OOM_TEST_CONF} // 'tmp/live-test.conf';
plan skip_all => "no live config at $conf_path" if !-r $conf_path;
my %conf;
{
    open my $fh, '<', $conf_path or plan skip_all => "cannot read $conf_path: $!";
    while ( my $line = <$fh> ) {
        chomp $line;
        next if $line =~ /^\s*(#|\z)/;
        my ( $k, $v ) = split /\s*=\s*/, $line, 2;
        $conf{$k} = $v;
    }
    close $fh;
}
plan skip_all => 'config has no api_key_file' if !$conf{api_key_file};
plan skip_all => "cannot read the api_key_file the config names ($conf_path)" if !-r $conf{api_key_file};

use Odoo::Client;
use Odoo::Portable;

my $odoo = Odoo::Client->new(
    url => $conf{url}, db => $conf{db}, login => $conf{login}, api_key_file => $conf{api_key_file},
    transport => $conf{transport} // 'jsonrpc', ssl_ca_file => $conf{ssl_ca_file}, retries => [0],
);
my $lead = $odoo->model('crm.lead');
my $f    = $lead->fields->{lead_properties};
plan skip_all => 'this server has no crm.lead.lead_properties' if !$f;
diag 'series ' . $odoo->server_series;

is( $f->{type}, 'properties', 'fields_get: type properties' );
ok( $f->{store}, 'stored' );
is_deeply( { Odoo::Portable::describe($f) }, {}, 'no portable type' );
ok( ( grep { $_ eq 'lead_properties' } @{ $lead->default_fields } ), 'in default_fields' );

my $stamp = 'oom-props-' . time;
my $teams = $odoo->model('crm.team');
my $team  = $teams->create( { name => $stamp, lead_properties_definition => [
    { name => 'oom_note', type => 'char', string => 'Note' },
    { name => 'oom_size', type => 'integer', string => 'Size' },
] } );
my $id = $lead->create( { name => $stamp, team_id => $team,
    lead_properties => [ { name => 'oom_note', value => 'hello' }, { name => 'oom_size', value => 7 } ] } );
ok( $id, "lead $id created with property values" );

my $row = $lead->search_read( [ [ 'id', '=', $id ] ], $lead->default_fields )->[0];
my %by = map { $_->{name} => $_ } @{ $row->{lead_properties} };
is( $by{oom_note}{value}, 'hello', 'search_read over default_fields: char value' );
is( $by{oom_size}{value}, 7, 'integer value' );
is( $by{oom_note}{type}, 'char', 'the definition travels with the value' );
my $rec = $lead->find( [ [ 'id', '=', $id ] ] );
is( scalar @{ $rec->lead_properties }, 2, 'Record accessor: both entries' );

ok( $lead->write( [$id], { lead_properties => [ { name => 'oom_note', value => 'changed' }, { name => 'oom_size', value => 7 } ] } ), 'write the list form' );
my %after = map { $_->{name} => $_->{value} } @{ $lead->read( [$id], ['lead_properties'] )->[0]{lead_properties} };
is( $after{oom_note}, 'changed', 'and it reads back' );

$lead->unlink( [$id] );
$teams->unlink( [$team] );

done_testing;
