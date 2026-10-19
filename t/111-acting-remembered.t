use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops::Acting;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Trail;

# docs/specs/shop-3.md: the person of a session, verified. The daemon remembers who a session is (cache_ttl_session); the commercial
# partner Odoo answered for that session is remembered with it, so the next request of the same session does not ask Odoo for it
# again. It is still Odoo's answer for that session, never a parameter, and a remembered answer is used only for the partner it
# was read for.

my $tmp = tempdir( CLEANUP => 1 );

package Web {
    sub new ( $class, %o ) { bless { log => [], partner => 7, commercial => 9, %o }, $class }
    sub log ($self) { $self->{log} }
    sub timeout ($self) { 120 }
    sub cookie_jar ($self) { undef }
    sub get  ( $self, $url, $args = {} ) { $self->_do( 'GET',  $url, $args ) }
    sub post ( $self, $url, $args = {} ) { $self->_do( 'POST', $url, $args ) }
    sub _ok ( $self, $result ) { return { success => 1, status => 200, reason => 'OK', headers => {}, content => JSON::PP->new->encode( { jsonrpc => '2.0', id => 1, result => $result } ) } }
    sub _do ( $self, $verb, $url, $args ) {
        my ($path) = $url =~ m{^https://odoo\.example(/.*)\z} or die "unexpected url $url";
        push @{ $self->{log} }, $path;
        return $self->_ok( { server_version_info => [ 16, 0, 0, 'final', 0, '' ] } ) if $path eq '/web/webclient/version_info';
        return $self->_ok( { uid => 11, username => 'alice@x.example', name => 'Alice', is_admin => 0, is_system => 0, user_context => { lang => 'en_US', tz => 'UTC' },
            user_companies => { current_company => 1, allowed_companies => { 1 => {} } }, db => 'd', partner_id => $self->{partner} } )
            if $path eq '/web/session/get_session_info';
        if ( $path eq '/web/dataset/call_kw/res.partner/read' ) { return $self->_ok( [ { id => $self->{partner}, commercial_partner_id => [ $self->{commercial}, 'Acme' ] } ] ) }
        die "the stub knows no route $path";
    }
}

my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", allow_writes => 1, approval => 'none',
    audit_log => "$tmp/audit.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0 );
sub ctx_with ( $web, %o ) { Odoo::Ops::Trail->reset; Odoo::Ops::Context->new( config => $cfg, credential => { session => 'SID-ALICE' }, http => $web, %o ) }
sub partner_reads ($web) { scalar grep { $_ eq '/web/dataset/call_kw/res.partner/read' } @{ $web->log } }

# the first request of a session: Odoo is asked who it is and for the commercial partner of their partner
my $web1 = Web->new;
my $c1   = ctx_with($web1);
my $p1   = Odoo::Ops::Acting->person($c1);
is_deeply( $p1, { uid => 11, login => 'alice@x.example', name => 'Alice', partner_id => 7, commercial_partner_id => 9 }, 'the person is what Odoo answers for the session' );
is( partner_reads($web1), 1, 'the commercial partner was asked of Odoo once' );

# what the daemon keeps of the session (Odoo::Ops::Service::_settle_session keeps every key of the identity but raw)
my $id = $c1->session_transport->identity;
my %kept = map { $_ => $id->{$_} } grep { $_ ne 'raw' } keys %$id;
ok( $kept{commercial_partner_id}, 'the identity the daemon keeps holds the commercial partner' );

# the next request of the same session: nothing is asked
my $web2 = Web->new;
my $p2   = Odoo::Ops::Acting->person( ctx_with( $web2, session_identity => {%kept} ) );
is_deeply( $p2, $p1, 'a remembered session gives the same person' );
is_deeply( $web2->log, [], '... and Odoo is asked nothing about them' ) or diag explain $web2->log;

# an identity for another partner is not used for this one
my $web3 = Web->new( partner => 8, commercial => 10 );
my $p3 = Odoo::Ops::Acting->person( ctx_with( $web3, session_identity => { %kept, partner_id => 8 } ) );
is( $p3->{commercial_partner_id}, 10, 'a remembered commercial partner is used only for the partner it was read for' );
is( partner_reads($web3), 1, '... otherwise Odoo is asked' );

# an identity without it (the daemon has not seen this session verified yet) is asked
my $web4 = Web->new;
my %bare = %kept;
delete @bare{qw(commercial_partner_id partner_id_of_commercial)};
Odoo::Ops::Acting->person( ctx_with( $web4, session_identity => {%bare} ) );
is( partner_reads($web4), 1, 'an identity that holds no commercial partner is verified as before' );

done_testing;
