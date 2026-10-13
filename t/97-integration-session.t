use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;

# Live test of the session transport. Same config as t/99 (the key
# file holds the user's PASSWORD for this test: a web session is a
# password login). Skips without a config.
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
plan skip_all => 'config has no api_key_file to use as the password' if !$conf{api_key_file};
open my $kf, '<', $conf{api_key_file} or plan skip_all => "cannot read $conf{api_key_file}";
chomp( my $password = <$kf> );
close $kf;

use Odoo::Transport::Session;
use Odoo::Client;
use Odoo::Error;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my %http = ( url => $conf{url}, ssl_ca_file => $conf{ssl_ca_file} );
my $t = Odoo::Transport::Session->new(%http);

my $err = caught { $t->authenticate( $conf{db}, $conf{login}, 'definitely-wrong-' . time ) };
ok( $err && ref $err && $err->isa('Odoo::Error') && $err->is_invalid_credential,
    'wrong password refused as a credential fault' ) or diag $err;

my $id = $t->authenticate( $conf{db}, $conf{login}, $password );
ok( $t->session_id, 'session established: ' . substr( $t->session_id, 0, 6 ) . '...' );
is( $id->{login}, $conf{login}, "identity login is $conf{login}" );
ok( $id->{uid} > 0, "uid $id->{uid}" );
ok( defined $id->{lang}, "lang $id->{lang}" );
ok( scalar @{ $id->{company_ids} } >= 1, 'allowed companies known' );

# resume from the carried value, as a consumer would on its next request
my $t2   = Odoo::Transport::Session->new( %http, session => $t->session_id );
my $odoo = Odoo::Client->new( url => $conf{url}, db => $conf{db}, transport => $t2, retries => [0] );
is( $odoo->uid, $id->{uid}, 'resumed session answers the same uid' );
is( $odoo->session_identity->{login}, $conf{login}, 'and the same identity' );
like( $odoo->version->{server_version}, qr/^\d+\.\d/, 'version over the session: ' . $odoo->version->{server_version} );

my $me = $odoo->model('res.users')->read( [ $id->{uid} ], [ 'login', 'name' ] );
is( $me->[0]{login}, $conf{login}, 'res.users.read of self over call_kw' );
my $partners = $odoo->model('res.partner')->search_read( [], ['name'], limit => 3 );
ok( ref $partners eq 'ARRAY' && @$partners, 'search_read over call_kw' );
my $fields = $odoo->model('res.partner')->fields;
ok( $fields->{name}{type}, 'fields_get over call_kw' );

# a write, attributed to this user, then undone
my $pid = $odoo->model('res.partner')->create( { name => "oom-session-test-$$" } );
like( $pid, qr/^\d+$/, "create over the session: partner $pid" );
my $row = $odoo->model('res.partner')->read_one( $pid, ['create_uid'] );
is( $row->{create_uid}[0], $id->{uid}, 'the write is attributed to the session user' );
ok( $odoo->model('res.partner')->unlink($pid), 'unlinked again' );

ok( $t->destroy, 'destroy the session at Odoo' );
my $t3 = Odoo::Transport::Session->new( %http, session => $id && $t2->session_id );
my $odoo3 = Odoo::Client->new( url => $conf{url}, db => $conf{db}, transport => $t3, retries => [0] );
$err = caught { $odoo3->model('res.partner')->search_read( [], ['name'], limit => 1 ) };
ok( $err && ref $err && $err->isa('Odoo::Error') && $err->is_session_expired,
    'after destroy the carried session is refused as a session fault' ) or diag $err;

done_testing;
