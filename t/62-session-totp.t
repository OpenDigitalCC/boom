use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Transport::Session;

# docs/specs/session-2.md offline: Odoo's two-factor step through the session
# transport, against a fake HTTP server in the shape of auth_totp's route on 16, 18
# and 19 (GET /web/login/totp serves the form with a csrf_token; POST takes
# csrf_token, totp_token, remember; a trusted-device cookie td_id is read on the GET).

my $PASSWORD = 'pw-VALUE-that-must-never-print-4d1e';
my $CODE     = '123456';
my $JSON     = JSON::PP->new->utf8->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

package FakeTotpOdoo {
    sub new ($class, %a) { bless { sessions => {}, devices => {}, n => 0, log => [], two_factor => 1, %a }, $class }
    sub _cookies ($h) { return { map { /^\s*([^=]+)=(.*)$/ ? ( $1 => $2 ) : () } split /;\s*/, $h->{cookie} // '' } }
    sub _res ($status, $headers, $content = '') {
        return { success => $status < 400, status => $status, reason => 'x', headers => $headers, content => $content };
    }
    sub _rpc ($r, $cookies = []) {
        my $res = _res( 200, { @$cookies ? ( 'set-cookie' => $cookies ) : () }, JSON::PP->new->utf8->encode( { jsonrpc => '2.0', id => 1, %$r } ) );
        return $res;
    }
    sub form ($s, $csrf, $error) {
        return qq{<form method="POST" action=""><input type="hidden" name="csrf_token" value="$csrf"/>}
            . qq{<input type="hidden" name="redirect" value=""/><input id="totp_token" name="totp_token"/>}
            . ( defined $error ? qq{<p class="alert alert-danger" role="alert">$error</p>} : '' )
            . qq{<input type="checkbox" name="remember" value="1"/></form>};
    }
    sub info ($s) { +{ uid => 7, username => 'jane', name => 'Jane', db => 'd', user_context => { lang => 'en_GB' }, user_companies => { current_company => 1, allowed_companies => { 1 => {} } } } }
    sub post ($s, $url, $o) {
        my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
        my $body = JSON::PP->new->utf8->decode( $o->{content} );
        push @{ $s->{log} }, "POST $path";
        my $c = _cookies( $o->{headers} );
        if ( $path eq '/web/session/authenticate' ) {
            return _rpc( { error => { code => 200, message => 'Odoo Server Error', data => { name => 'odoo.exceptions.AccessDenied', message => 'Access Denied' } } } )
                if $body->{params}{password} ne $PASSWORD;
            my $sid = 'sid' . ++$s->{n};
            $s->{sessions}{$sid} = { pre => 1 };
            $s->{seen_td} = $c->{td_id};
            if ( !$s->{two_factor} ) { $s->{sessions}{$sid} = { uid => 7 }; return _rpc( { result => $s->info }, ["session_id=$sid; Path=/; HttpOnly"] ) }
            return _rpc( { result => { uid => undef } }, ["session_id=$sid; Path=/; HttpOnly"] );
        }
        my $sess = $s->{sessions}{ $c->{session_id} // '' };
        if ( $path eq '/web/session/get_session_info' ) {
            return _rpc( { result => $s->info } ) if $sess && $sess->{uid};
            return _rpc( { error => { code => 100, message => 'Odoo Session Expired', data => { name => 'odoo.http.SessionExpiredException', message => 'Session expired' } } } );
        }
        if ( $path eq '/web/session/destroy' ) { delete $s->{sessions}{ $c->{session_id} // '' }; return _rpc( { result => undef } ) }
        if ( $path =~ m{^/web/dataset/call_kw/} ) {
            return _rpc( { result => [ { id => 1 } ] } ) if $sess && $sess->{uid};
            return _rpc( { error => { code => 100, message => 'Odoo Session Expired', data => { name => 'odoo.http.SessionExpiredException', message => 'Session expired' } } } );
        }
        return _res( 404, {} );
    }
    sub get ($s, $url, $o = {}) {
        my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
        push @{ $s->{log} }, "GET $path";
        return _res( 404, {} ) if $path ne '/web/login/totp';
        my $c    = _cookies( $o->{headers} );
        my $sess = $s->{sessions}{ $c->{session_id} // '' };
        return _res( 303, { location => 'https://odoo.example/web/login' } ) if !$sess;
        return _res( 303, { location => 'https://odoo.example/odoo' } ) if $sess->{uid};
        if ( defined $c->{td_id} && $s->{devices}{ $c->{td_id} } ) {
            my $sid = 'sid' . ++$s->{n};
            delete $s->{sessions}{ $c->{session_id} };
            $s->{sessions}{$sid} = { uid => 7 };
            return _res( 303, { location => 'https://odoo.example/odoo', 'set-cookie' => "session_id=$sid; Path=/; HttpOnly" } );
        }
        $sess->{csrf} = 'csrf-' . ++$s->{n};
        return _res( 200, {}, $s->form( $sess->{csrf}, undef ) );
    }
    sub post_form ($s, $url, $f, $o = {}) {
        my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
        push @{ $s->{log} }, "FORM $path";
        $s->{last_form} = { %$f };
        my $c    = _cookies( $o->{headers} );
        my $sess = $s->{sessions}{ $c->{session_id} // '' };
        return _res( 303, { location => 'https://odoo.example/web/login' } ) if !$sess;
        return _res( 400, {}, 'csrf' ) if ( $f->{csrf_token} // '' ) ne ( $sess->{csrf} // 'none' );
        if ( ( $f->{totp_token} // '' ) ne $CODE ) {
            $s->{tries}++;
            return _res( 200, {}, $s->form( $sess->{csrf}, $s->{tries} > 3 ? 'Too many login failures, please wait a bit before trying again.' : 'Verification failed, please double-check the 6-digit code' ) );
        }
        my $sid = 'sid' . ++$s->{n};
        delete $s->{sessions}{ $c->{session_id} };
        $s->{sessions}{$sid} = { uid => 7 };
        my @cookies = ("session_id=$sid; Path=/; HttpOnly");
        if ( $f->{remember} ) { my $td = 'TDVALUE' . ++$s->{n}; $s->{devices}{$td} = 1; push @cookies, "td_id=$td; Max-Age=7776000; Path=/; HttpOnly" }
        return _res( 303, { location => 'https://odoo.example/odoo', 'set-cookie' => \@cookies } );
    }
}
package main;

sub transport ($odoo) { Odoo::Transport::Session->new( url => 'https://odoo.example', http => $odoo ) }

# --- a one-factor user is unchanged ------------------------------------------------
{
    my $odoo = FakeTotpOdoo->new( two_factor => 0 );
    my $t = transport($odoo);
    my $id = $t->authenticate( 'd', 'jane', $PASSWORD );
    is( $id->{uid}, 7, 'one-factor user: the identity' );
    ok( !$id->{pending} && !$t->pending, 'not pending' );
}

# --- the pending step, a wrong code, then the right one ---------------------------
{
    my $odoo = FakeTotpOdoo->new;
    my $t    = transport($odoo);
    my $r    = $t->authenticate( 'd', 'jane', $PASSWORD );
    is_deeply( $r, { second_factor => 'totp', pending => 1 }, 'authenticate answers second_factor totp, pending' );
    ok( $t->pending, 'the transport is pending' );
    ok( defined $t->session_id, 'the half-open session id is held for the caller to carry' );
    ok( scalar( grep { $_ eq 'session_id' } @{ $t->cookies } ), 'its cookie is kept' );

    my $err = caught { $t->call( 'object', 'execute_kw', 'd', 1, 'k', 'res.partner', 'search', [ [] ], {} ) };
    ok( $err && $err->is_fault && $err->fault_category eq 'second-factor-required' && $err->is_no_session, 'a call while pending dies second-factor-required' );
    like( $err->fix, qr/complete_totp/, 'with a fix line naming complete_totp' );

    $err = caught { $t->complete_totp('000000') };
    ok( $err && $err->is_fault && $err->fault_category eq 'second-factor' && $err->is_wrong_code, 'a wrong code is a fault of category second-factor' );
    like( "$err", qr/Verification failed/, 'in Odoo\'s own words' );
    ok( $t->pending, 'the pending session stays open' );

    $err = undef;
    $err = caught { $t->complete_totp('000000') } for 1 .. 3;
    like( "$err", qr/Too many login failures/, 'Odoo\'s own rate limit is shown as Odoo said it' );
    my $before = scalar grep { /^FORM/ } @{ $odoo->{log} };
    is( $before, 4, 'and every try went to Odoo: nothing counted here' );

    my $id = $t->complete_totp($CODE);
    is( $id->{uid}, 7, 'the right code returns the identity' );
    is( $id->{login}, 'jane', 'normalised as authenticate does' );
    ok( !$t->pending, 'no longer pending' );
    ok( !exists $id->{trusted_device}, 'no trusted device without remember' );
    is( $odoo->{last_form}{totp_token}, $CODE, 'the code went as totp_token' );
    ok( !exists $odoo->{last_form}{remember}, 'no remember field' );
    like( $odoo->{last_form}{csrf_token}, qr/^csrf-/, 'with the form\'s csrf token' );
    my @r = $t->call( 'object', 'execute_kw', 'd', 1, 'k', 'res.partner', 'search', [ [] ], {} );
    is( $r[0][0]{id}, 1, 'calls run as the user' );
    ok( $t->destroy, 'sign-out' );
}

# --- remember, and a later sign-in with the trusted device -------------------------
{
    my $odoo = FakeTotpOdoo->new;
    my $t    = transport($odoo);
    $t->authenticate( 'd', 'jane', $PASSWORD );
    my $id = $t->complete_totp( $CODE, remember => 1 );
    is( $odoo->{last_form}{remember}, 1, 'remember=1 posted' );
    is( $id->{trusted_device}{name}, 'td_id', 'trusted_device names the cookie' );
    like( $id->{trusted_device}{value}, qr/^TDVALUE/, 'and carries its value' );
    ok( !scalar( grep { $_ eq 'td_id' } @{ $t->cookies } ), 'the transport does not keep it' );
    my $td = $id->{trusted_device}{value};

    my $t2 = transport($odoo);
    my $id2 = $t2->authenticate( 'd', 'jane', $PASSWORD, trusted_device => $td );
    is( $id2->{uid}, 7, 'a trusted device signs in without a code' );
    ok( !$t2->pending, 'not pending' );
    ok( !scalar( grep { $_ eq 'td_id' } @{ $t2->cookies } ), 'and the cookie is not kept' );

    # Odoo no longer trusts it
    %{ $odoo->{devices} } = ();
    my $t3 = transport($odoo);
    my $r3 = $t3->authenticate( 'd', 'jane', $PASSWORD, trusted_device => $td );
    is_deeply( $r3, { second_factor => 'totp', pending => 1 }, 'a device Odoo no longer trusts is asked again' );
    ok( $t3->pending, 'pending' );
}

# --- resume_pending, and an expired pending session ---------------------------------
{
    my $odoo = FakeTotpOdoo->new;
    my $t    = transport($odoo);
    $t->authenticate( 'd', 'jane', $PASSWORD );
    my $sid = $t->session_id;
    my $later = Odoo::Transport::Session->resume_pending( url => 'https://odoo.example', http => $odoo, session => $sid );
    ok( $later->pending, 'resume_pending builds a pending transport' );
    my $id = $later->complete_totp($CODE);
    is( $id->{uid}, 7, 'which completes the sign-in' );

    my $t4 = $t->resume_pending( session => 'unknown-session' );
    my $err = caught { $t4->complete_totp($CODE) };
    ok( $err && $err->is_fault && $err->is_session_expired, 'an expired pending session dies as category session' );
    ok( !$t4->pending, 'and is forgotten' );

    $err = caught { transport($odoo)->complete_totp($CODE) };
    ok( $err && $err->kind eq 'usage', 'complete_totp with no sign-in waiting is a usage error' );
}

# --- a wrong password stays a credential fault ---------------------------------------
{
    my $t = transport( FakeTotpOdoo->new );
    my $err = caught { $t->authenticate( 'd', 'jane', 'nope' ) };
    ok( $err && $err->is_invalid_credential, 'a wrong password is credential, not second-factor' );
    ok( !$t->pending, 'and nothing is pending' );
}

# --- authenticate_one_factor ---------------------------------------------------------
{
    my $odoo = FakeTotpOdoo->new;
    my $t    = transport($odoo);
    my $err  = caught { Odoo::Transport::Session::require_signed_in( $t, $t->authenticate( 'd', 'jane', $PASSWORD ) ) };
    ok( $err && $err->is_no_session, 'require_signed_in dies second-factor-required for a two-factor user' );
    ok( !$t->pending && !defined $t->session_id, 'and ends the half-open session' );
}

# --- the Context: the fault, and the audit -------------------------------------------
{
    my $dir = tempdir( CLEANUP => 1 );
    my $pwf = "$dir/pw";
    open my $fh, '>', $pwf or die; print {$fh} "$PASSWORD\n"; close $fh; chmod 0600, $pwf;
    my $conf = "$dir/ops.conf";
    open $fh, '>', $conf or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = jane\ncredential = password\npassword_file = $pwf\nruns_dir = $dir/runs\naudit_level = transaction\naudit_log = $dir/audit.jsonl\n";
    close $fh; chmod 0600, $conf;
    my $odoo = FakeTotpOdoo->new;
    my $cfg  = Odoo::Ops::Config->load($conf);
    my $web  = transport($odoo);
    my $err  = caught { Odoo::Ops::Context->new( config => $cfg, transport => $web ) };
    ok( $err && $err->kind eq 'fault' && $err->fault_category eq 'second-factor-required', 'a session Context for a two-factor user dies fault/second-factor-required' )
        or diag $err;
    like( $err->fix, qr/authenticator code.*complete_totp/, 'the fix line asks for the code' );

    my $odoo2 = FakeTotpOdoo->new;
    my $ctx   = Odoo::Ops::Context->new( config => $cfg, transport => transport($odoo2), defer_login => 1 );
    $err = caught { $ctx->open_session };
    ok( $err && $err->is_no_session, 'open_session dies the same way' );
    $err = caught { $ctx->complete_totp('999999') };
    ok( $err && $err->is_wrong_code, 'a wrong code through the Context' );
    my $id = $ctx->complete_totp($CODE);
    is( $id->{uid}, 7, 'the right code through the Context' );

    open $fh, '<', "$dir/audit.jsonl" or die "no audit: $!";
    my $text = do { local $/; <$fh> };
    close $fh;
    my @lines = map { $JSON->decode($_) } grep {/\S/} split /\n/, $text;
    my @tf = grep { ( $_->{second_factor} // '' ) eq 'totp' } @lines;
    ok( @tf >= 3, 'the sign-in and the code steps are recorded with second_factor: totp' ) or diag $text;
    ok( scalar( grep { $_->{method} eq 'session.totp' && $_->{outcome} eq 'fault' && ( $_->{fault_category} // '' ) eq 'second-factor' } @tf ), 'the refused code is a fault, second-factor' );
    ok( scalar( grep { $_->{method} eq 'session.totp' && $_->{outcome} eq 'answered' } @tf ), 'the accepted code is answered' );
    unlike( $text, qr/\Q$PASSWORD\E|\Q$CODE\E|999999|TDVALUE/, 'no password, code or trusted-device value in the audit' );
}

done_testing;
