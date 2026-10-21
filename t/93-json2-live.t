use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;

# Live test of the json2 transport (/json/2, Odoo 19+). Same config as
# t/99, plus an optional `json2_key_file`: /json/2 takes an API KEY as
# the bearer, never a password, so a config whose api_key_file holds a
# password names the key here. On a series without the route the test
# asserts the refusal instead. Skips without a config.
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
my $key_file = $conf{json2_key_file} // $conf{api_key_file};
plan skip_all => 'config names no key file' if !$key_file;
plan skip_all => "cannot read the key file the config names ($conf_path)" if !-r $key_file;

use Odoo::Client;
use Odoo::Error;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $odoo = Odoo::Client->new(
    url => $conf{url}, db => $conf{db}, login => $conf{login},
    api_key_file => $key_file, transport => 'json2',
    ssl_ca_file => $conf{ssl_ca_file}, retries => [0],
);
my $series = $odoo->server_series;
diag "server series $series";

if ( $series < 19 ) {
    my $e = caught { $odoo->uid };
    ok( $e && $e->is_refused && $e->code eq 'series', "series $series: json2 refused by name" ) or diag $e;
    done_testing;
    exit;
}

ok( $odoo->uid > 0, 'uid from context_get: ' . $odoo->uid );
is( $odoo->whoami->{login}, $conf{login}, 'whoami reads back the login' );

my $wrong = Odoo::Client->new(
    url => $conf{url}, db => $conf{db}, login => $conf{login},
    api_key => 'definitely-wrong-' . time, transport => 'json2',
    ssl_ca_file => $conf{ssl_ca_file}, retries => [0],
);
my $e = caught { $wrong->uid };
ok( $e && $e->kind eq 'fault', 'a wrong key is refused' ) or diag $e;
is( $wrong->verify_credentials( $conf{login}, 'definitely-wrong-' . time ), undef, 'verify_credentials: undef for a wrong key' );

my $p     = $odoo->model('res.partner');
my $stamp = 'oom-json2-' . time;
my $rows  = $p->search_read( [], ['name'], limit => 2, order => 'id' );
ok( ref $rows eq 'ARRAY' && @$rows, 'search_read' );
ok( $p->fields->{name}{type}, 'fields_get' );
my $id = $p->create( { name => $stamp } );
ok( $id && !ref $id, "create answers one id ($id)" );
ok( $p->write( $id, { comment => 'json2' } ), 'write' );
is( $p->read( [$id], ['name'] )->[0]{name}, $stamp, 'read back' );
my $copy = $p->copy( $id, { name => "$stamp copy" } );
ok( $copy && !ref $copy, 'copy answers one id' );
ok( $p->count( [ [ 'name', '=like', "$stamp%" ] ] ) == 2, 'search_count of the pair' );
my $g = $p->read_group( [ [ 'name', '=like', "$stamp%" ] ], ['id:count'], ['is_company'] );
ok( ref $g eq 'ARRAY' && @$g, 'read_group' );
ok( $p->unlink( [ $id, $copy ] ), 'unlink' );

$e = caught { $p->write( [999999999], { name => 'x' } ) };
ok( $e && $e->is_missing, 'a missing record is a missing fault' ) or diag $e;
$e = caught { $p->search( [ [ 'no_such_field', '=', 1 ] ] ) };
ok( $e && $e->kind eq 'fault', 'a bad domain is a fault' ) or diag $e;
unlike( "$e", qr/Traceback/, 'no traceback in the message' );
$e = caught { $odoo->model('no.such.model')->search( [] ) };
ok( $e && $e->kind eq 'fault' && $e->code == 404, 'an unknown model is a 404 fault' ) or diag $e;

my $ctx = $odoo->execute_kw( 'res.users', 'context_get' );
is( $ctx->{uid}, $odoo->uid, 'a method with no arguments' );

done_testing;
