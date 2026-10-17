use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Test::AccountsFixture qw(make_instance);
use Odoo::Transport::Session;

# The two session asks: the groups of the user a session carries, and a named
# fault (category second-factor-required) for a login that was accepted and opened no session.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# --- is_no_session ---------------------------------------------------------------------------------------
package FakeHTTP {
    sub new ($class, $answer) { bless { answer => $answer }, $class }
    sub post ($self, $url, $opts) {
        my $json = JSON::PP->new->utf8;
        my %res  = ( success => 1, status => 200, reason => 'OK', headers => {}, %{ $self->{answer} } );
        $res{content} = $json->encode( { jsonrpc => '2.0', id => 1, %{ $res{rpc} } } ) if $res{rpc};
        return \%res;
    }
}

{
    my $info = { uid => 7, username => 'jane@example.com', name => 'Jane', partner_id => 12, db => 'demo' };
    my $session = sub ($answer) { Odoo::Transport::Session->new( url => 'https://odoo.example/', http => FakeHTTP->new($answer) ) };

    # two-factor: the route answers with no uid; the sign-in is pending, not a fault
    my $e = $session->( { headers => { 'set-cookie' => 'session_id=pre; Path=/' }, rpc => { result => { uid => JSON::PP::false } } } );
    my $r = $e->authenticate( 'demo', 'jane@example.com', 'right' );
    is_deeply( $r, { second_factor => 'totp', pending => 1 }, 'two-factor: the answer is second_factor totp, pending' );
    ok( $e->pending, 'and the transport is pending' );
    $e = caught { Odoo::Transport::Session::require_signed_in( $e, $r ) };
    ok( ref $e && $e->isa('Odoo::Error') && $e->is_no_session, 'require_signed_in: is_no_session' );
    is( $e->fault_category, 'second-factor-required', 'fault_category second-factor-required' );
    ok( !$e->is_invalid_credential, 'and it is not a credential fault' );
    is( $e->kind, 'fault', 'kind fault' );

    # an answer with no session cookie at all is not a pending sign-in
    $e = caught { $session->( { rpc => { result => $info } } )->authenticate( 'demo', 'jane@example.com', 'right' ) };
    ok( $e && $e->kind eq 'fault' && !$e->is_no_session, 'a uid and no session cookie is a plain fault' );

    # a wrong password
    $e = caught { $session->( { rpc => { error => { code => 200, message => 'Odoo Server Error',
        data => { name => 'odoo.exceptions.AccessDenied', message => 'Access Denied' } } } } )->authenticate( 'demo', 'jane@example.com', 'wrong' ) };
    ok( $e->is_invalid_credential && !$e->is_no_session, 'a wrong password: credential, not no-session' );
    is( $e->fault_category, 'credential', 'category credential' );

    # no other error is it
    for my $o ( Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.AccessError' ),
        Odoo::Error->new( kind => 'fault', fault_class => 'odoo.http.SessionExpiredException' ),
        Odoo::Error->new( kind => 'transport' ), Odoo::Error->new( kind => 'fault' ) ) {
        ok( !$o->is_no_session, 'not it: ' . ( $o->fault_class // $o->kind ) );
    }

    # a good login still opens a session
    my $ok = $session->( { headers => { 'set-cookie' => 'session_id=abc; Path=/' }, rpc => { result => $info } } );
    is( $ok->authenticate( 'demo', 'jane@example.com', 'right' )->{uid}, 7, 'a good login is unaffected' );

    # the wording is free: the category is what a consumer tests
    my $x = Odoo::Error->new( kind => 'fault', message => 'any words at all', fault_class => 'oom.SecondFactorRequired' );
    ok( $x->is_no_session && $x->fault_category eq 'second-factor-required', 'the class, not the message, makes it' );
}

# --- session_groups -------------------------------------------------------------------------------------------
for my $series ( 16, 19 ) {
    subtest "series $series" => sub {
        my $g    = $series >= 19 ? 'group_ids' : 'groups_id';
        my $fake = make_instance( $series, portal => 1 );
        $fake->insert( 'res.users', { id => 30, login => 'zed@acme.example', name => 'Zed', share => 0, $g => [ 13, 10 ], partner_id => 8 } );
        $fake->insert( 'res.users', { id => 31, login => 'none@acme.example', name => 'None', share => 0, $g => [], partner_id => 8 } );
        $fake->{pw}{$_} = "pw-$_" for qw(zed@acme.example none@acme.example);
        my $as = sub ($login, $pw) {
            my $t = $fake->web_session;
            $t->authenticate( 'd', $login, $pw );
            return Odoo::Client->new( url => 'https://odoo.example', db => 'd', transport => $t, retries => [0] );
        };

        my $zed = $as->( 'zed@acme.example', 'pw-zed@acme.example' );
        my $gs  = $zed->session_groups;
        is_deeply( [ map { $_->{name} } @$gs ], [ 'Sales / User: Own Documents Only', 'User types / Internal User' ], 'names, sorted' );
        is_deeply( [ map { $_->{id} } @$gs ], [ 13, 10 ], 'with ids' );
        is_deeply( [ map { $_->{xmlid} } @$gs ], [ 'sales_team.group_sale_salesman', 'base.group_user' ], 'and xml ids where readable' );
        my $rep = $zed->session_groups_report;
        is( $rep->{field}, $g, "the field read is $g (from fields_get)" );
        is( $rep->{groups_readable}, 1, 'groups_readable 1' );
        my @calls = grep { $_->[5] eq 'res.users' } @{ $fake->object_calls('read') };
        ok( scalar(@calls), 'the user row was read with res.users.read' );

        is_deeply( $as->( 'none@acme.example', 'pw-none@acme.example' )->session_groups, [], 'a user with no groups: an empty list, not an error' );

        # the portal user: the read of res.groups may be refused
        my $pia = $as->( 'portal@acme.example', 'portal-pw' );
        is( scalar @{ $pia->session_groups }, 1, 'a portal user whose read is allowed gets its group' );
        $fake->{fail}{'res.groups.read'} = Odoo::Error->new( kind => 'fault', message => 'not allowed to access res.groups', fault_class => 'odoo.exceptions.AccessError' );
        my $r = $pia->session_groups_report;
        is_deeply( $r, { groups => [], groups_readable => 0, field => $g }, 'refused: the empty list and groups_readable 0' );
        is_deeply( $pia->session_groups, [], 'session_groups says the same' );
        $fake->{fail}{'res.groups.read'} = Odoo::Error->new( kind => 'fault', message => 'boom', fault_class => 'odoo.exceptions.UserError' );
        like( "" . caught { $pia->session_groups }, qr/boom/, 'any other fault still dies' );
        delete $fake->{fail}{'res.groups.read'};

        # xml ids are left out when ir.model.data is refused
        $fake->{fail}{'ir.model.data.search_read'} = Odoo::Error->new( kind => 'fault', message => 'no', fault_class => 'odoo.exceptions.AccessError' );
        $gs = $zed->session_groups;
        ok( !grep( { exists $_->{xmlid} } @$gs ) && @$gs == 2, 'no xmlid key when ir.model.data is refused; the names stand' );
        delete $fake->{fail}{'ir.model.data.search_read'};

        # core.whoami, through an operation's scope
        my $tmp = tempdir( CLEANUP => 1 );
        my $ctx = Odoo::Ops::Context->new(
            config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
            credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
        my $class = Odoo::Ops::Registry->new->class_for('core.whoami');
        ok( !$class->writes, 'core.whoami is a read operation' );
        my $out = $class->new( ctx => $ctx )->run;
        is( $out->{login}, 'tester', 'whoami: the login' );
        is( $out->{groups_field}, $g, 'whoami: the field' );
        is_deeply( [ map { $_->{name} } @{ $out->{groups} } ], [ 'Administration / Settings', 'User types / Internal User' ], 'whoami: the groups by name' );
        is( $out->{groups_readable}, 1, 'whoami: groups_readable' );
        my $none = caught { $ctx->client->model('res.groups')->search_read( [], ['name'] ) };
        ok( ref $none && $none->kind eq 'refused', 'outside an operation the scope still refuses a res.groups read' );
    };
}

done_testing;
