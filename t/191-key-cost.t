use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use POSIX ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::KeyCost;

# perf-52: what a cold key check costs is measured, and a key login that pays a password hash is a warning.

# a clock whose pairs of readings are the lengths given in turn (seconds): floor, check, check
sub clock (@lengths) {
    my ( $t, $n ) = ( 0, 0 );
    return sub { my $i = $n++; $t += ( $i % 2 ) ? $lengths[ int( $i / 2 ) ] // 0 : 10; return $t };
}

# a client that answers like Odoo: version, and authenticate by a key it knows
package StubClient {
    sub new ( $c, %a ) { bless {%a}, $c }
    sub version ( $s, %o ) { $s->{calls}++; return { server_version => '18.0' } }
    sub verify_credentials ( $s, $login, $key ) { $s->{calls}++; return $key eq $s->{key} ? 7 : undef }
}
package main;

{
    local $Odoo::Ops::KeyCost::NOW = clock( 0.1, 1.2, 1.1 );
    my $m = Odoo::Ops::KeyCost->measure( StubClient->new( key => 'k' ), 'u', 'k' );
    is( sprintf( '%.0f', $m->{floor_ms} ), 100, 'the floor is a call that asks Odoo nothing' );
    is( sprintf( '%.0f', $m->{extra_ms} ), 1000, 'the extra is the faster check less the floor' );
    ok( $m->{slow}, 'a second over the floor is slow' );
    like( Odoo::Ops::KeyCost->describe($m), qr/1200 and 1100 ms against 100 ms/, 'and is said in figures' );
}
{
    local $Odoo::Ops::KeyCost::NOW = clock( 0.1, 0.15, 0.03 );
    my $m = Odoo::Ops::KeyCost->measure( StubClient->new( key => 'k' ), 'u', 'k' );
    ok( !$m->{slow}, 'a check that costs what a call costs is fast' );
    is( sprintf( '%.0f', $m->{extra_ms} ), 0, 'and an extra below zero is zero' );
}
is( Odoo::Ops::KeyCost->measure( StubClient->new( key => 'k' ), 'u', 'wrong' ), undef, 'a key that does not authenticate is not measured' );

# --- the doctor -------------------------------------------------------------------------------------------------
my $tmp    = tempdir( CLEANUP => 1 );
my $SECRET = 'k3y-VALUE-that-must-never-print-9f2c';
my $NOW    = 1_790_000_000;
sub spew ($path, $text, $mode = 0600) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path; return $path }
my $ca = "$tmp/ca.pem";
my $have_ssl = !system( 'openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes',
    '-keyout', "$tmp/ca.key", '-out', $ca, '-days', '30', '-subj', '/CN=Doctor Test CA', '-batch' ) && -s $ca;
plan skip_all => 'openssl is needed to make a CA for the doctor' if !$have_ssl;
my $key = spew( "$tmp/key", "$SECRET\n" );
mkdir "$tmp/runs";

package StubHttp {
    sub new ( $c, %a ) { bless {%a}, $c }
    sub get ( $s, $url ) { return { success => 1, status => 200, reason => 'x', content => '', headers => { date => POSIX::strftime( '%a, %d %b %Y %H:%M:%S GMT', gmtime($NOW) ) } } }
    sub post ( $s, $url, $o ) { return { success => 1, status => 200, reason => 'OK', content => '{"jsonrpc":"2.0","id":1,"error":{"code":200,"data":{"name":"odoo.exceptions.AccessDenied"}}}' } }
}
package main;

sub fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 18,
        fields => { 'res.company' => { name => { type => 'char', store => 1 } } },
        methods => { 'res.users.read' => sub ( $f, $a, $k ) { [ { id => 2, login => 'tester', name => 'T', email => 't@ours.example' } ] },
            'res.users.has_group' => sub ( $f, $a, $k ) { $a->[0] eq 'base.group_portal' ? 0 : 1 } },
    );
}
sub examine ( $transport = 'jsonrpc' ) {
    my $conf = spew( "$tmp/site.conf", join( "\n", 'url = https://odoo.example', 'db = d1', 'login = tester', "api_key_file = $key", "ssl_ca_file = $ca",
        "runs_dir = $tmp/runs", ( $transport ne 'jsonrpc' ? "transport = $transport" : () ) ) . "\n" );
    return Odoo::Ops::Core::Doctor->examine( $conf, now => sub { $NOW }, transport => fake(), http => StubHttp->new,
        tls => sub { { verified => 1, subject => '/CN=odoo.example', not_after => $NOW + 90 * 86400 } } );
}
sub check ( $r, $n ) { my ($c) = grep { $_->{name} eq $n } @{ $r->{checks} }; return $c }

{
    # the doctor's own clock is not the module's; the module's is scripted: floor 0.1 s, checks 1.2 s and 1.1 s
    local $Odoo::Ops::KeyCost::NOW = clock( 0.1, 1.2, 1.1 );
    my $r = examine();
    my $c = check( $r, 'auth.key_cost' );
    is( $c->{status}, 'warn', 'doctor: a key login that pays the hash is a warning' ) or diag explain $c;
    like( $c->{detail} // $c->{message} // '', qr/key login with a password: about 1 s per cold check \(perf-52\)/, 'with the words of the spec' );
    unlike( $c->{detail} // $c->{message} // '', qr/\Q$SECRET\E/, 'and no key' );
}
{
    local $Odoo::Ops::KeyCost::NOW = clock( 0.1, 0.12, 0.05 );
    my $c = check( examine(), 'auth.key_cost' );
    is( $c->{status}, 'ok', 'doctor: a fast key check is ok' );
}
{
    # perf-53: a login whose two-factor is on (key-only) is said so where the public API shows the flag
    my $orig = \&fake;
    no warnings 'redefine';
    local *fake = sub () {
        my $f = $orig->();
        $f->{fields}{'res.users'} = { totp_enabled => { type => 'boolean' } };
        $f->{methods}{'res.users.read'} = sub ( $fk, $a, $k ) { [ { id => 2, login => 'tester', name => 'T', email => 't@ours.example', totp_enabled => 1 } ] };
        return $f;
    };
    local $Odoo::Ops::KeyCost::NOW = clock( 0.1, 0.12, 0.05 );
    my $c = check( examine(), 'auth.key_cost' );
    is( $c->{status}, 'ok', 'doctor: a fast key check on a key-only login is ok' );
    like( $c->{detail} // $c->{message} // '', qr/ok \(key-only\)/, 'and says key-only' ) or diag explain $c;
}
{
    my $c = check( examine('json2'), 'auth.key_cost' );
    ok( !$c || $c->{status} eq 'ok' || $c->{status} eq 'skipped', 'doctor: json2 pays no hash, or is not served on 18 so no cost is read' );
}

done_testing;
