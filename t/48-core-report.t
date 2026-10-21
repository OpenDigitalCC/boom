use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(encode_base64);
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Transport::Session;

# core.reports and core.report: a fake HTTP for the session routes (login with
# a session cookie, a sticky cookie a proxy sets that must come back, call_kw
# carried to the fake Odoo, the report route) over the fake Odoo's
# ir.actions.report and ir.attachment.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
my $PASSWORD = 'pw-VALUE-that-must-never-print-4d1e';
my $JSON = JSON::PP->new->utf8->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text, $mode = 0600) { open my $fh, '>:raw', $path or die $!; print {$fh} $text; close $fh; chmod $mode, $path }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub sha ($bytes) { Digest::SHA::sha1_hex($bytes) }
sub mode ($path) { sprintf '%04o', ( stat $path )[2] & 07777 }

my $PDF = "%PDF-1.4\n1 0 obj << /Type /Pages /Count 2 >> endobj\n2 0 obj << /Type /Page >> endobj\n3 0 obj << /Type /Page >> endobj\n%%EOF\n";

# --- the fake HTTP --------------------------------------------------------------
package FakeWeb {
    use MIME::Base64 qw(encode_base64);
    sub new ($class, %a) {
        bless { fake => $a{fake}, password => $a{password}, sessions => {}, n => 0, posts => [], gets => [],
            sticky => 1, mode => {}, store => {}, %a }, $class;
    }
    sub _cookies ($h) { return { map { /^\s*([^=]+)=(.*)$/ ? ( $1 => $2 ) : () } split /;\s*/, $h->{cookie} // '' } }
    sub _ok_cookies ($s, $h) {
        my $c = _cookies($h);
        return 0 if !defined $c->{session_id} || !$s->{sessions}{ $c->{session_id} };
        return 0 if $s->{sticky} && ( $c->{SRV} // '' ) ne 'host-a';
        return 1;
    }
    sub logins ($s) { scalar grep { $_->{path} eq '/web/session/authenticate' } @{ $s->{posts} } }
    sub post ($s, $url, $o) {
        my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
        my $json = JSON::PP->new->utf8;
        my $body = $json->decode( $o->{content} );
        push @{ $s->{posts} }, { path => $path, headers => $o->{headers}, params => $body->{params} };
        my $rpc = sub ($r) { +{ success => 1, status => 200, reason => 'OK', headers => {}, content => $json->encode( { jsonrpc => '2.0', id => 1, %$r } ), } };
        if ( $path eq '/web/session/authenticate' ) {
            return $rpc->( { error => { code => 200, message => 'Odoo Server Error', data => { name => 'odoo.exceptions.AccessDenied', message => 'Access Denied' } } } )
                if ( $body->{params}{password} // '' ) ne $s->{password};
            my $sid = 'sid' . ++$s->{n};
            $s->{sessions}{$sid} = 1;
            my $res = $rpc->( { result => { uid => 2, username => $body->{params}{login}, name => 'Test', db => 'd', user_context => {}, user_companies => {} } } );
            # the balancer in front pins the client on its first answer, the login included
            $res->{headers}{'set-cookie'} = [ "session_id=$sid; Path=/; HttpOnly", ( $s->{sticky} ? 'SRV=host-a; Path=/' : () ) ];
            return $res;
        }
        if ( $path eq '/web/session/get_session_info' ) { return $rpc->( { result => { uid => 2, username => 'tester', name => 'Test', db => 'd', user_context => {}, user_companies => {} } } ) }
        if ( $path eq '/web/webclient/version_info' ) { return $rpc->( { result => { server_version => '16.0', server_serie => '16.0' } } ) }
        if ( $path =~ m{^/web/dataset/call_kw/([^/]+)/([^/]+)\z} ) {
            my ( $model, $method ) = ( $1, $2 );
            my $c = _cookies( $o->{headers} );
            if ( !defined $c->{session_id} || !$s->{sessions}{ $c->{session_id} } ) {
                return $rpc->( { error => { code => 100, message => 'Odoo Session Expired', data => { name => 'odoo.http.SessionExpiredException', message => 'Session expired' } } } );
            }
            my @r = eval { $s->{fake}->call( 'object', 'execute_kw', 'd', 2, '', $model, $method, $body->{params}{args}, $body->{params}{kwargs} ) };
            if ( my $e = $@ ) { return $rpc->( { error => { code => 200, message => 'Odoo Server Error', data => { name => 'odoo.exceptions.UserError', message => ( ref $e ? $e->message : "$e" ) } } } ) }
            my $res = $rpc->( { result => $r[0] } );
            $res->{headers}{'set-cookie'} = 'SRV=host-a; Path=/' if $s->{sticky};    # the balancer pins the client to this host
            return $res;
        }
        return { success => 0, status => 404, reason => 'Not Found', headers => {}, content => '' };
    }
    sub get ($s, $url, $o = {}) {
        my ($path) = $url =~ m{^https?://[^/]+(/.*)$};
        my $query;
        ( $path, $query ) = split /\?/, $path, 2;
        push @{ $s->{gets} }, { path => $path, query => $query, headers => $o->{headers} };
        my $login = { success => 0, status => 303, reason => 'See Other', headers => { location => 'https://odoo.example/web/login?redirect=' . $path }, content => '' };
        return { %$login } if $s->{mode}{always_redirect} || !$s->_ok_cookies( $o->{headers} // {} );
        if ( delete $s->{mode}{lose_session} ) { %{ $s->{sessions} } = (); return { %$login } }
        return { success => 1, status => 200, reason => 'OK', headers => { 'content-type' => 'text/html; charset=utf-8' }, content => '<form action="/web/login" class="oe_login_form"></form>' }
            if $s->{mode}{login_page};
        return { success => 0, status => 599, reason => 'Internal Exception', headers => {}, content => 'Timed out while waiting for socket to become ready for reading' }
            if $s->{mode}{timeout};
        return { success => 0, status => 500, reason => 'Internal Server Error', headers => { 'content-type' => 'text/html' }, content => "<html><strong>Error message:</strong>\n<pre>The report&#39;s template &#39;X&#39; is wrong &amp; broken.\n\nCan not separate file.</pre></html>" }
            if $s->{mode}{error};
        return { success => 0, status => 400, reason => 'Bad Request', headers => { 'content-type' => 'text/html' }, content => "<html><strong>Error message:</strong>\n<pre>No attachment found for this bill</pre></html>" }
            if $s->{mode}{error400};
        # a site with the website module puts editing attributes on the tags around the message
        return { success => 0, status => 400, reason => 'Bad Request', headers => { 'content-type' => 'text/html' }, content => qq{<html><p><strong data-oe-model="ir.ui.view" data-oe-id="1" data-oe-field="arch" data-oe-xpath="/t[1]/p[1]/strong[1]">Error message:</strong>\n<pre data-oe-x="1">Site report &#39;Y&#39; has an issue.</pre></p></html>} }
            if $s->{mode}{error400site};
        return { success => 0, status => 502, reason => "Bad Gateway", headers => { "content-type" => "text/html" }, content => "<html>nginx</html>" }
            if $s->{mode}{bare502};
        my ( $fmt, $name, $id ) = $path =~ m{^/report/(pdf|html|text)/([^/]+)/(\d+)\z} or return { success => 0, status => 404, reason => 'Not Found', headers => {}, content => '' };
        my $rep = ( grep { $_->{report_name} eq $name } map { $s->{fake}->record( 'ir.actions.report', $_ ) } @{ $s->{fake}->all_ids('ir.actions.report') } )[0];
        if ( $fmt eq 'pdf' && $rep && $rep->{attachment} ) {
            # Odoo stores the rendered pdf on the record, or reloads it with attachment_use
            my $sname = ( $s->{stored_name}{$name} // sub { "Stored-$_[0].pdf" } )->($id);
            my @have = grep { $_->{res_id} == $id && $_->{res_model} eq $rep->{model} && $_->{name} eq $sname } map { $s->{fake}->record( 'ir.attachment', $_ ) } @{ $s->{fake}->all_ids('ir.attachment') };
            $s->{fake}->insert( 'ir.attachment', { name => $sname, res_model => $rep->{model}, res_id => $id, mimetype => 'application/pdf', type => 'binary', create_date => '2026-10-15 10:00:00', datas => encode_base64( "$PDF%stored-$id\n", '' ) } )
                if !@have;
        }
        return { success => 1, status => 200, reason => 'OK', headers => { 'content-type' => 'application/pdf' }, content => "$PDF%$name-$id\n" } if $fmt eq 'pdf';
        return { success => 1, status => 200, reason => 'OK', headers => { 'content-type' => 'text/html; charset=utf-8' }, content => "<html>$name $id</html>" } if $fmt eq 'html';
        return { success => 1, status => 200, reason => 'OK', headers => { 'content-type' => 'text/plain' }, content => "text $name $id\n" };
    }
}
package main;

# --- the fake Odoo ----------------------------------------------------------------
my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.partner'       => { name => $c->(), display_name => $c->() },
    'account.move'      => { name => $c->(), display_name => $c->(), move_type => $c->(), state => $c->() },
    'ir.model'          => { name => $c->(), model => $c->() },
    'ir.model.data'     => { module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer' } },
    'ir.actions.report' => { name => $c->(), report_name => $c->(), report_type => $c->(), model => $c->(), attachment => $c->(),
        attachment_use => { type => 'boolean' }, print_report_name => $c->(), binding_model_id => { type => 'many2one', relation => 'ir.model' } },
    'ir.attachment'     => { name => $c->(), datas => $c->(), res_model => $c->(), res_id => { type => 'integer' }, mimetype => $c->(),
        file_size => { type => 'integer' }, checksum => $c->(), type => $c->(), create_date => $c->() },
);
sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'res.partner' => [
            { id => 1, name => 'ACME Ltd', display_name => 'ACME Ltd' },
            { id => 2, name => 'Birch & Co', display_name => 'Birch & Co' },
            { id => 3, name => 'Birch & Co', display_name => 'Birch & Co' },
        ],
        'account.move' => [ { id => 7, name => 'INV/2026/00007', display_name => 'INV/2026/00007', move_type => 'out_invoice', state => 'posted' } ],
        'ir.model' => [ { id => 1, name => 'Contact', model => 'res.partner' }, { id => 2, name => 'Journal Entry', model => 'account.move' } ],
        'ir.actions.report' => [
            { id => 10, name => 'Statement', report_name => 'base.report_statement', report_type => 'qweb-pdf', model => 'res.partner', attachment => '', attachment_use => 0, print_report_name => "'Statement'", binding_model_id => 1 },
            { id => 11, name => 'Quote', report_name => 'base.report_quote', report_type => 'qweb-pdf', model => 'res.partner', attachment => "'Stored-%d.pdf' % object.id", attachment_use => 0, print_report_name => "'Quote - %s' % object.name" },
            { id => 12, name => 'Card', report_name => 'base.report_card', report_type => 'qweb-html', model => 'res.partner', attachment => '', attachment_use => 0, print_report_name => '' },
            { id => 13, name => 'Label', report_name => 'base.report_label', report_type => 'qweb-text', model => 'res.partner', attachment => '', attachment_use => 0, print_report_name => '' },
            { id => 15, name => 'Invoices', report_name => 'account.report_invoice_with_payments', report_type => 'qweb-pdf', model => 'account.move', attachment => "(object.name or 'INV').replace('/', '_') + '.pdf'", attachment_use => 0, print_report_name => "object._get_report_base_filename()", binding_model_id => 2 },
            { id => 14, name => 'Reload', report_name => 'base.report_reload', report_type => 'qweb-pdf', model => 'res.partner', attachment => "'Stored-%d.pdf' % object.id", attachment_use => 1, print_report_name => '' },
        ],
        'ir.model.data' => [ { module => 'base', name => 'action_report_statement', model => 'ir.actions.report', res_id => 10 } ],
        'ir.attachment' => [],
    } );
}

# a password file, a context on a fake web session
my $pwfile = "$tmp/pw";
spew( $pwfile, "$PASSWORD\n" );
sub config (%o) {
    return Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs",
        credential => 'password', password_file => $pwfile, %o );
}
sub setup (%o) {
    my $fake = make_fake();
    my $web  = FakeWeb->new( fake => $fake, password => $PASSWORD, %{ $o{web} // {} } );
    my $st   = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $web );
    my $ctx  = Odoo::Ops::Context->new( config => config( %{ $o{conf} // {} } ), transport => $st, retries => [0] );
    return ( $ctx, $fake, $web, $st );
}
sub run_op ($ctx, $op, %params) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub dir_for ($n) { "$tmp/out-$n" }

ok( $reg->class_for($_), "$_ is registered" ) for qw(core.reports core.report);
ok( !$reg->class_for($_)->writes, "$_ is a read operation" ) for qw(core.reports core.report);

# --- the password credential ---------------------------------------------------------
{
    my ( $ctx, $fake, $web, $st ) = setup();
    is( $web->logins, 1, 'the context opened the session at start, once' );
    is( $web->{posts}[0]{params}{login}, 'tester', 'with the config\'s login' );
    ok( $st->session_id, 'a session id is held' );
    my $w = $ctx->client->uid;
    is( $w, 2, 'the client acts as the session\'s user' );
    ok( !grep( { ( $_->{headers}{cookie} // '' ) =~ /\Q$PASSWORD\E/ } @{ $web->{posts} } ), 'the password never rides as a cookie' );

    my $err = caught { Odoo::Ops::Credential->resolve( config( password_file => undef ) ) };
    like( $err, qr/password credential needs password_file/, 'no password_file is a config error, named' );
    my $loose = "$tmp/loose";
    spew( $loose, "$PASSWORD\n", 0644 );
    $err = caught { Odoo::Ops::Credential->resolve( config( password_file => $loose ) ) };
    like( $err->message, qr/password_file \Q$loose\E is mode 0644; it must deny group and other/, 'a readable password file is refused, by name' );
    unlike( $err->message, qr/\Q$PASSWORD\E/, 'and the password is not in the message' );
    my $empty = "$tmp/empty";
    spew( $empty, '' );
    like( caught { Odoo::Ops::Credential->resolve( config( password_file => $empty ) ) }, qr/password_file \Q$empty\E is empty/, 'an empty one is refused' );
    like( caught { Odoo::Ops::Credential->resolve( config( password_file => "$tmp/none" ) ) }, qr/cannot stat password_file/, 'a missing one is refused' );

    # a wrong password is a credential fault from the context, not a hang or a retry loop
    my $bad = "$tmp/bad";
    spew( $bad, "not-the-password\n" );
    my $web2 = FakeWeb->new( fake => make_fake(), password => $PASSWORD );
    $err = caught { Odoo::Ops::Context->new( config => config( password_file => $bad ), transport => Odoo::Transport::Session->new( url => 'https://odoo.example', http => $web2 ) ) };
    ok( $err && $err->is_invalid_credential, 'a refused password is a credential fault' ) or diag $err;
    unlike( "$err" . ( ref $err ? $err->message : '' ), qr/not-the-password/, 'which does not name the password' );
}

# --- core.reports --------------------------------------------------------------------
{
    my ( $ctx ) = setup();
    my $r = run_op( $ctx, 'core.reports', model => 'res.partner' );
    is( $r->{count}, 5, 'all five reports of the model' );
    my %by = map { $_->{report_name} => $_ } @{ $r->{rows} };
    is( $by{'base.report_statement'}{report_type}, 'qweb-pdf', 'report_type' );
    is( $by{'base.report_statement'}{binding}, JSON::PP::true, 'bound to the print menu' );
    is( $by{'base.report_quote'}{binding}, JSON::PP::false, 'not bound' );
    is( $by{'base.report_quote'}{attachment}, "'Stored-%d.pdf' % object.id", 'the stored-copy expression as Odoo holds it' );
    is( $by{'base.report_statement'}{attachment}, undef, 'null when there is none' );
    is( $by{'base.report_reload'}{attachment_use}, JSON::PP::true, 'attachment_use' );
    is( $by{'base.report_quote'}{print_report_name}, "'Quote - %s' % object.name", 'print_report_name' );
    ok( $r->{fields}{report_name}, 'the descriptors name each key' );
    is( run_op( $ctx, 'core.reports', name => 'QUOTE' )->{count}, 1, 'name matches case-insensitively' );
    is( run_op( $ctx, 'core.reports', name => 'base.report_c' )->{rows}[0]{name}, 'Card', 'name matches report_name too' );
    is( run_op( $ctx, 'core.reports', model => 'no.such' )->{count}, 0, 'an unknown model lists nothing' );
    like( caught { run_op( $ctx, 'core.reports' ) }, qr/give model, or name/, 'neither is a usage error' );

    # what the server holds and nothing inferred from it
    ok( !exists $by{'base.report_quote'}{stores_copy}, 'no stores_copy' );
    is( scalar( grep { exists $_->{note} } @{ $r->{rows} } ), 0, 'no note on any row' );
    ok( !$r->{fields}{stores_copy} && !$r->{fields}{note}, 'and the descriptors name neither' );
}

# --- render: one record -----------------------------------------------------------------
{
    my ( $ctx, $fake, $web, $st ) = setup();
    my $d = dir_for('one');
    my $r = run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 'name=ACME Ltd', dir => $d );
    is( $r->{count}, 1, 'one document' );
    my $row = $r->{rows}[0];
    is( $row->{path}, "$d/Statement.pdf", 'the file is named by the plain print name' );
    is( slurp( $row->{path} ), "${PDF}%base.report_statement-1\n", 'the bytes are what the route answered' );
    is( mode( $row->{path} ), '0600', 'mode 0600' );
    is( mode($d), '0700', 'dir made 0700' );
    is( $row->{sha1}, sha( slurp( $row->{path} ) ), 'sha1 of what was written' );
    is( $row->{size}, length slurp( $row->{path} ), 'size' );
    is( $row->{pages}, 2, 'pages counted from the /Type /Page objects (not /Pages)' );
    is( $row->{source}, 'render', 'source render' );
    is( $row->{display_name}, 'ACME Ltd', 'display_name' );
    ok( !exists $row->{stored}, 'no stored copy on a report that stores none' );
    ok( !exists $row->{checksum_ok}, 'no checksum for a render' );
    is_deeply( $r->{ids}, [1], 'the report carries the ids' );
    is( $r->{report_name}, 'base.report_statement', 'and the report name' );
    unlike( $JSON->encode($r), qr/base\.report_statement-1\\n|%PDF/, 'nothing of the content is in the report' );

    # one GET, with every cookie the server set
    is( scalar @{ $web->{gets} }, 1, 'one request for one record' );
    is( $web->{gets}[0]{path}, '/report/pdf/base.report_statement/1', 'the route' );
    like( $web->{gets}[0]{headers}{cookie}, qr/^session_id=sid1; SRV=host-a\z/, 'the session cookie and the sticky cookie came back' );
    is_deeply( $st->cookies, [qw(SRV session_id)], 'the transport holds both' );

    my $audit = ( grep { ( $_->{service} // '' ) eq 'web' } @{ $ctx->audit->records } )[0];
    is( $audit->{method}, 'report.render', 'the fetch is audited' );
    is( $audit->{outcome}, 'answered', 'with its outcome' );

    # no overwrite unless asked
    my $err = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, dir => $d ) };
    like( "$err", qr/exists; overwrite=1 replaces it/, 'a file already there is refused' );
    ok( ref $err && $err->is_refused && $err->code eq q(exists), q(... as refused/exists, not a usage error) );
    is( $err->fix, q(pass --set overwrite=1), q(... with the fix) );
    my $n = @{ $web->{gets} };
    is( $n, 1, 'and no render was spent on it' );
    run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, dir => $d, overwrite => 1 );
    is( scalar @{ $web->{gets} }, 2, 'overwrite=1 fetches again' );

    # a name, made safe; a report with no plain print name
    $r = run_op( $ctx, 'core.report', report => 'base.report_quote', model => 'res.partner', record => 2, dir => $d, name => '../evil/x y.pdf' );
    is( $r->{rows}[0]{path}, "$d/x y.pdf", 'a given name is made safe (base name only)' );
    $r = run_op( $ctx, 'core.report', report => 'base.report_quote', model => 'res.partner', record => 3, dir => $d );
    is( $r->{rows}[0]{path}, "$d/base.report_quote-3.pdf", 'a print name that is Python gives report_name-id.format, dots kept' );

    # the xml id of the report action
    $r = run_op( $ctx, 'core.report', report => 'base.action_report_statement', model => 'res.partner', record => 1, dir => dir_for('xmlid') );
    is( $r->{report_name}, 'base.report_statement', 'an xml id resolves to the report' );
    is( $web->{gets}[-1]{path}, '/report/pdf/base.report_statement/1', 'and the route carries the report_name' );
}

# --- several ids, record forms, formats --------------------------------------------------
{
    my ( $ctx, $fake, $web ) = setup();
    my $d = dir_for('many');
    my $r = run_op( $ctx, 'core.report', report => 'base.report_statement', ids => '1,2', dir => $d );
    is( $r->{count}, 2, 'two ids, two documents' );
    is_deeply( [ map { $_->{path} } @{ $r->{rows} } ], [ "$d/Statement-1.pdf", "$d/Statement-2.pdf" ], 'one file per record, the id in the name' );
    is( scalar @{ $web->{gets} }, 2, 'one request each' );
    is_deeply( [ map { $_->{path} } @{ $web->{gets} } ], [ '/report/pdf/base.report_statement/1', '/report/pdf/base.report_statement/2' ], 'each id on its own route' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => '1,2', dir => $d, name => 'x.pdf', overwrite => 1 ) }, qr/name names one file/, 'a name with several ids is refused' );

    my $none = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', dir => $d ) };
    like( "$none", qr/exactly one of record and ids/, 'neither record nor ids' );
    is( $none->kind, 'usage', 'is a usage error' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, ids => '1', dir => $d ) }, qr/exactly one of record and ids/, 'both' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', record => 1, dir => $d ) }, qr/model is needed with record/, 'record needs model' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => '1,x', dir => $d ) }, qr/ids must be whole numbers, got 'x'/, 'a bad id is named' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 'name=Birch & Co', dir => $d ) }, qr/matches res.partner records 2, 3/, 'an ambiguous record names the ids' );
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 'name=Nobody', dir => $d ) };
    ok( $e->is_refused && $e->code eq 'unknown-record', 'no such record: refused/unknown-record' );
    $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => '1,99', dir => $d, overwrite => 1 ) };
    ok( $e->is_refused && $e->code eq 'unknown-record', 'an id with no row: refused/unknown-record' );
    $e = caught { run_op( $ctx, 'core.report', report => 'base.no_such_report', model => 'res.partner', record => 1, dir => $d ) };
    ok( $e->is_refused && $e->code eq 'unknown-report', 'unknown report: refused/unknown-report' );
    like( $e->message, qr/no report 'base\.no_such_report'/, 'naming it' );
    like( $e->fix, qr/core\.reports/, 'and the fix' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.users', record => 1, dir => $d ) }, qr/prints res\.partner, not res\.users/, 'a model that is not the report\'s' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => $d, format => 'docx' ) }, qr/format must be pdf, html or text/, 'a bad format' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => $d, source => 'cache' ) }, qr/source must be render, attachment or auto/, 'a bad source' );
    like( caught { run_op( $ctx, 'core.report', report => 'base.report_card', ids => 1, dir => $d, format => 'pdf' ) }, qr/is qweb-html; format pdf does not apply/, 'a pdf of an html report' );

    # html and text
    $r = run_op( $ctx, 'core.report', report => 'base.report_card', ids => 1, dir => $d, format => 'html' );
    is( slurp( $r->{rows}[0]{path} ), '<html>base.report_card 1</html>', 'html' );
    is( $r->{rows}[0]{path}, "$d/base.report_card-1.html", 'named .html' );
    ok( !exists $r->{rows}[0]{pages}, 'no page count outside pdf' );
    $r = run_op( $ctx, 'core.report', report => 'base.report_label', ids => 1, dir => $d, format => 'text' );
    is( slurp( $r->{rows}[0]{path} ), "text base.report_label 1\n", 'text' );
}

# --- the answer is accepted only when it is the format asked for ---------------------------------
{
    my ( $ctx, $fake, $web ) = setup();
    my $d = dir_for('bad');
    my %o = ( report => 'base.report_statement', ids => 1, dir => $d, overwrite => 1 );
    $web->{mode}{error} = 1;
    my $e = caught { run_op( $ctx, 'core.report', %o ) };
    ok( $e->is_fault && !$e->is_transport, 'a 500 with Odoo\'s message is Odoo\'s fault, not transport' );
    like( $e->message, qr/report base\.report_statement for res\.partner 1: HTTP 500 Internal Server Error: The report's template 'X' is wrong & broken\. Can not separate file\.\z/, 'which names the report and the record, and carries Odoo\'s own message' );
    ok( !defined $e->fix, '... and has no fix about the url or the CA file' );
    delete $web->{mode}{error};
    $web->{mode}{error400} = 1;
    $e = caught { run_op( $ctx, 'core.report', %o ) };
    ok( $e->is_fault, 'a 400 with Odoo\'s message is Odoo\'s fault too' );
    like( $e->message, qr/HTTP 400 Bad Request: No attachment found for this bill\z/, '... with the message as Odoo worded it' );
    delete $web->{mode}{error400};
    $web->{mode}{error400site} = 1;
    $e = caught { run_op( $ctx, 'core.report', %o ) };
    ok( $e->is_fault, 'a 400 from a website-themed error page is Odoo\'s fault too' );
    like( $e->message, qr/HTTP 400 Bad Request: Site report 'Y' has an issue\.\z/, '... with the message read through the editing attributes' );
    delete $web->{mode}{error400site};
    $web->{mode}{bare502} = 1;
    $e = caught { run_op( $ctx, 'core.report', %o ) };
    ok( $e->is_transport, 'a 502 with no Odoo message stays transport' );
    delete $web->{mode}{bare502};
    $web->{mode}{timeout} = 1;
    $e = caught { run_op( $ctx, 'core.report', %o ) };
    ok( $e->is_transport, 'a timeout is a transport error' );
    like( $e->message, qr/report base\.report_statement for res\.partner 1: no answer in time/, 'naming the report and record' );
    like( $e->message, qr/inside one worker under the server's time limit/, 'and the worker limit' );
    delete $web->{mode}{timeout};
    my @audit = grep { ( $_->{service} // '' ) eq 'web' } @{ $ctx->audit->records };
    is_deeply( [ map { $_->{outcome} } @audit ], [qw(fault fault fault transport transport)], 'every failure audited' );
}
{
    # 200 with the wrong bytes under a pdf type
    my ( $ctx, $fake, $web ) = setup();
    my $orig = \&FakeWeb::get;
    no warnings 'redefine';
    local *FakeWeb::get = sub ( $s, $url, $o = {} ) { my $r = $orig->( $s, $url, $o ); $r->{content} = 'not a pdf' if $r->{status} == 200; $r };
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('wrong') ) };
    ok( $e->is_transport && !$e->code, 'bytes that are not a pdf are a transport error, not a lost session' );
    like( $e->message, qr/not a pdf/, 'saying so' );
    ok( !glob( dir_for('wrong') . '/*' ), 'and nothing is written' );
}

# --- no web session: needs-session ----------------------------------------------------------------
{
    my $fake = make_fake();
    my $ctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('nosess') ) };
    ok( $e->is_refused && $e->code eq 'needs-session', 'an RPC transport refuses render: refused/needs-session' );
    like( $e->message, qr/base\.report_statement.*record 1 needs a web session/, 'naming the report and the record' );
    like( $e->fix, qr/credential is password.*source=attachment/, 'with the fix' );
    is( ( grep { $_->[1] eq 'execute_kw' && $_->[5] =~ /^ir\./ } @{ $fake->calls } ) ? 1 : 0, 1, 'the report was looked up first' );

    # the stored copy needs none
    my $pdf = "%PDF-1.4\nstored\n";
    $fake->insert( 'ir.attachment', { name => 'Stored-1.pdf', res_model => 'res.partner', res_id => 1, mimetype => 'application/pdf', type => 'binary', datas => encode_base64( $pdf, '' ) } );
    my $r = run_op( $ctx, 'core.report', report => 'base.report_quote', ids => 1, dir => dir_for('nosess'), source => 'attachment' );
    is( slurp( $r->{rows}[0]{path} ), $pdf, 'source=attachment works over an RPC transport' );
    is( $r->{rows}[0]{checksum_ok}, 1, 'with the checksum equal' );

    # a session transport with no session id is no better
    my $web = FakeWeb->new( fake => make_fake(), password => $PASSWORD );
    my $ctx2 = Odoo::Ops::Context->new( config => config(), transport => Odoo::Transport::Session->new( url => 'https://odoo.example', http => $web ), defer_login => 1 );
    $e = caught { run_op( $ctx2, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('nosess2') ) };
    ok( $e && ( $e->is_refused ? $e->code eq 'needs-session' : $e->is_session_expired ), 'a session transport that holds no session cannot render' ) or diag $e;
}

# --- the report, the record, the source and the session come before the target file (primitives-8 item 3) -----
{
    my ( $ctx, $fake, $web ) = setup();
    my $d  = dir_for('order');
    my $mk = sub (%o) { run_op( $ctx, 'core.report', model => 'res.partner', record => 1, dir => $d, %o ) };
    $mk->( report => 'base.report_statement' );
    $mk->( report => 'base.report_quote' );
    my $e = caught { $mk->( report => 'base.report_statement', source => 'attachment' ) };
    ok( $e && $e->is_refused && $e->code eq 'no-stored-copy' && $e->message =~ /has no attachment expression/, 'a report that has none: no-stored-copy, though the file is there' ) or diag $e;
    {
        # the same file name on an instance whose record holds no copy
        my ( $ctx2 ) = setup();
        run_op( $ctx, 'core.report', model => 'res.partner', record => 2, dir => $d, report => 'base.report_quote' );
        $e = caught { run_op( $ctx2, 'core.report', model => 'res.partner', record => 2, dir => $d, report => 'base.report_quote', source => 'attachment' ) };
        ok( $e && $e->is_refused && $e->code eq 'no-stored-copy' && $e->message =~ /^core\.report: no attachment on res\.partner 2 for report base\.report_quote\z/, 'a record with no copy: no-stored-copy, though the file is there' ) or diag $e;
    }
    $e = caught { $mk->( report => 'base.report_quote' ) };
    ok( $e && $e->is_refused && $e->code eq 'exists', 'a render into a file that is there is still refused/exists' ) or diag $e;
    $e = caught { $mk->( report => 'base.report_quote', source => 'attachment' ) };
    ok( $e && $e->is_refused && $e->code eq 'exists', 'a stored copy that is there to read, into a file that is there: refused/exists, last' ) or diag $e;

    my $nosess = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
    $e = caught { run_op( $nosess, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, dir => $d ) };
    ok( $e && $e->is_refused && $e->code eq 'needs-session', 'no session: needs-session, though the file is there' ) or diag $e;
}

# --- the stored copy, auto, and what a render stores ----------------------------------------------
{
    my ( $ctx, $fake, $web ) = setup();
    my $d = dir_for('stored');
    my %o = ( report => 'base.report_quote', model => 'res.partner', dir => $d );
    my $add = sub ( $name, $bytes, %v ) { $fake->insert( 'ir.attachment', { name => $name, res_model => 'res.partner', res_id => 1, mimetype => 'application/pdf', type => 'binary', datas => encode_base64( $bytes, '' ), %v } ) };

    my $e = caught { run_op( $ctx, 'core.report', %o, record => 1, source => 'attachment' ) };
    ok( $e->is_refused && $e->code eq 'no-stored-copy', 'no copy on the record: refused/no-stored-copy' );
    like( $e->message, qr/^core\.report: no attachment on res\.partner 1 for report base\.report_quote\z/, 'naming the record and report' );
    $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', record => 1, model => 'res.partner', dir => $d, source => 'attachment' ) };
    ok( $e->is_refused && $e->code eq 'no-stored-copy' && $e->message =~ /has no attachment expression/, 'a report that has none says so' );
    like( $e->fix, qr/^use source=render /, 'its fix names source=render' );
    unlike( $e->fix, qr/base\.report_quote/, '... and no other report' );
    is( scalar @{ $web->{gets} }, 0, 'neither rendered' );

    # auto with nothing stored renders, and Odoo stores the copy: the row says so
    my $r = run_op( $ctx, 'core.report', %o, record => 1, source => 'auto' );
    is( $r->{rows}[0]{source}, 'render', 'auto renders when the record holds no copy' );
    ok( $r->{rows}[0]{stored}, 'the render of a storing report reports the attachment Odoo made' );
    my $first = $r->{rows}[0]{stored};
    is( $fake->record( 'ir.attachment', $first )->{name}, 'Stored-1.pdf', 'it is the one on the record' );
    is( $r->{rows}[0]{stored_name}, 'Stored-1.pdf', 'stored_name is the attachment\'s name beside its id' );
    ok( ( grep { $_->{name} eq 'stored_name' } @{ $reg->class_for('core.report')->fields } ), 'and fields says what it is' );
    is( scalar @{ $web->{gets} }, 1, 'one request' );

    # now the copy exists: auto reads it, no render
    $r = run_op( $ctx, 'core.report', %o, record => 1, source => 'auto', overwrite => 1 );
    is( $r->{rows}[0]{source}, "attachment $first", 'auto reads the stored copy' );
    is( scalar @{ $web->{gets} }, 1, 'without a request' );
    is( $r->{rows}[0]{checksum_ok}, 1, 'checksum equals Odoo\'s' );
    like( $r->{rows}[0]{note}, qr/expression OOM does not evaluate, so OOM took the newest PDF attached to the record; stored_name is the file it took/, 'the row says how it was chosen' );
    is( $r->{rows}[0]{stored}, $first, 'the attachment row carries stored, the id as the render row does' );
    is( $r->{rows}[0]{stored_name}, 'Stored-1.pdf', 'and stored_name, the file it read' );
    is( $r->{rows}[0]{source}, "attachment $r->{rows}[0]{stored}", 'source is kept and agrees with stored' );
    is( slurp( $r->{rows}[0]{path} ), "$PDF%stored-1\n", 'bytes of the copy' );

    # the newest one wins; a corrupt checksum is said
    my $newer = $add->( 'Other.pdf', "%PDF-1.4\nnewer\n" );
    $r = run_op( $ctx, 'core.report', %o, record => 1, source => 'attachment', overwrite => 1 );
    is( $r->{rows}[0]{source}, "attachment $newer", 'the newest pdf on the record' );
    $fake->{data}{'ir.attachment'}{$newer}{checksum} = 'deadbeef';
    $r = run_op( $ctx, 'core.report', %o, record => 1, source => 'attachment', overwrite => 1 );
    is( $r->{rows}[0]{checksum_ok}, 0, 'a checksum Odoo holds that differs is checksum_ok 0' );
    $add->( 'image.png', 'png', mimetype => 'image/png' );
    $r = run_op( $ctx, 'core.report', %o, record => 1, source => 'attachment', overwrite => 1 );
    is( $r->{rows}[0]{source}, "attachment $newer", 'an image is not a pdf copy' );

    # a plain name is matched by name
    $fake->{data}{'ir.actions.report'}{11}{attachment} = "'Quote.pdf'";
    $add->( 'Quote.pdf', "%PDF-1.4\nnamed\n" );
    $add->( 'Late.pdf', "%PDF-1.4\nlater, other name\n" );
    $r = run_op( $ctx, 'core.report', %o, record => 1, source => 'attachment', overwrite => 1 );
    like( $r->{rows}[0]{source}, qr/^attachment \d+\z/, 'a stored copy' );
    is( slurp( $r->{rows}[0]{path} ), "%PDF-1.4\nnamed\n", 'with a plain attachment expression the attachment of that name is chosen, not just the newest' );
    ok( !exists $r->{rows}[0]{note}, 'and there is nothing to caveat' );
    is( $r->{rows}[0]{stored_name}, 'Quote.pdf', 'stored_name is that file' );

    # a render on a report with attachment_use reports the one it reloaded
    my %ro = ( report => 'base.report_reload', model => 'res.partner', dir => $d, record => 2 );
    $r = run_op( $ctx, 'core.report', %ro );
    ok( $r->{rows}[0]{stored}, 'the first render stores' );
    my $had = $r->{rows}[0]{stored};
    $r = run_op( $ctx, 'core.report', %ro, overwrite => 1 );
    is( $r->{rows}[0]{stored}, $had, 'a render that reloads reports the same attachment' );

    # auto on a report that stores nothing renders and has no stored key
    $r = run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 3, dir => $d, source => 'auto' );
    ok( $r->{rows}[0]{source} eq 'render' && !exists $r->{rows}[0]{stored}, 'auto on a report that stores nothing: render, no stored' );
}

# --- an invoice: a posted account.move, a report that stores its copy under a name taken from the record -----------
{
    my ( $ctx, $fake, $web ) = setup( web => { stored_name => { 'account.report_invoice_with_payments' => sub { 'INV_2026_00007.pdf' } } } );
    my $d   = dir_for('invoice');
    my %o   = ( report => 'account.report_invoice_with_payments', model => 'account.move', record => 7, dir => $d );
    my $ls  = run_op( $ctx, 'core.reports', model => 'account.move' );
    my $rep = $ls->{rows}[0];
    is( $ls->{count}, 1, 'core.reports finds the invoice report of account.move' );
    is( $rep->{binding}, JSON::PP::true, 'bound to the print menu' );
    ok( $rep->{attachment} && !$rep->{attachment_use}, 'it stores a copy and does not reload it' );

    my $e = caught { run_op( $ctx, 'core.report', %o, source => 'attachment' ) };
    ok( $e->is_refused && $e->code eq 'no-stored-copy', 'before the first print the record holds no copy' );
    my $r     = run_op( $ctx, 'core.report', %o );
    my $row   = $r->{rows}[0];
    my $bytes = slurp( $row->{path} );
    like( $bytes, qr/\A%PDF-/, 'the invoice prints as a PDF' );
    is( mode( $row->{path} ), '0600', 'mode 0600' );
    is( $row->{id}, 7, 'the row names the record' );
    is( $row->{display_name}, 'INV/2026/00007', '... and its number' );
    is( $row->{sha1}, sha($bytes), 'sha1 of the file on disk' );
    ok( $row->{stored}, 'the render names the copy Odoo stored' );
    is( $fake->record( 'ir.attachment', $row->{stored} )->{name}, 'INV_2026_00007.pdf', 'found under the name the expression gave' );
    $e = caught { run_op( $ctx, 'core.report', %o ) };
    like( $e->message, qr/cannot write .*: it exists; overwrite=1 replaces it/, 'a second print without overwrite is refused' );
    my $again = run_op( $ctx, 'core.report', %o, overwrite => 1 );
    ok( !exists $again->{rows}[0]{stored}, 'with overwrite it rewrites; Odoo made no new copy while one exists, so the row names none' );
    my $s = run_op( $ctx, 'core.report', %o, source => 'attachment', overwrite => 1 );
    is( $s->{rows}[0]{source}, "attachment $row->{stored}", 'source=attachment fetches that copy' );
    is( $s->{rows}[0]{checksum_ok}, 1, 'Odoo\'s checksum agrees' );
    like( $s->{rows}[0]{note}, qr/newest PDF attached to the record/, 'the expression is not a plain string: the newest PDF, said so' );
    is( $s->{rows}[0]{stored}, $row->{stored}, 'the attachment row has the same stored id as the render row' );
    is( $s->{rows}[0]{stored_name}, $row->{stored_name}, 'and the same stored_name' );
    is( run_op( $ctx, 'core.report', %o, source => 'auto', overwrite => 1 )->{rows}[0]{source}, "attachment $row->{stored}", 'auto now reads the stored copy' );
}

# --- a draft's stored copy (the fourth try-out, item 17) --------------------------------------------
{
    my ( $ctx, $fake, $web ) = setup( web => { stored_name => { 'account.report_invoice_with_payments' => sub { 'INV_2026_00007.pdf' } } } );
    my $draft = $fake->insert( 'account.move', { name => '/', display_name => 'Draft Invoice', move_type => 'out_invoice', state => 'draft' } );
    my %o = ( report => 'account.report_invoice_with_payments', model => 'account.move', dir => dir_for('draft') );
    my $r = run_op( $ctx, 'core.report', %o, record => $draft );
    my $note = "the stored copy is this draft's; Odoo keeps the first stored copy and does not refresh it after posting (MAPPER-SPEC section 9)";
    is_deeply( $r->{notes}, [$note], 'a render of a draft that stores a copy says the copy is the draft\'s' ) or diag explain $r->{notes};
    ok( $r->{rows}[0]{stored}, 'the copy was stored' );
    is( $r->{rows}[0]{stored_at}, '2026-10-15 10:00:00', 'its create_date is on the row, to compare with the record\'s write_date' );
    like( $r->{fields}{stored}{string}, qr/does not refresh it after posting/, 'fields says so for stored' );
    like( $r->{fields}{stored_at}{string}, qr/write_date/, 'and describes stored_at' );

    my $s = run_op( $ctx, 'core.report', %o, record => $draft, source => 'attachment', overwrite => 1 );
    is_deeply( $s->{notes}, [$note], 'the stored copy read back for a draft carries the note too' );
    is( $s->{rows}[0]{stored_at}, '2026-10-15 10:00:00', 'and stored_at' );

    # a posted record: no draft note, but stored_at is there for the caller to compare
    $fake->{data}{'account.move'}{$draft}{state} = 'posted';
    my $p = run_op( $ctx, 'core.report', %o, record => $draft, source => 'auto', overwrite => 1 );
    ok( !exists $p->{notes}, 'once posted the record is not a draft: no note (Odoo cannot say the copy was a draft\'s)' );
    is( $p->{rows}[0]{stored_at}, '2026-10-15 10:00:00', 'but stored_at is on the row' );

    # a report that stores nothing, and a model with no state: no note
    my $q = run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('nostate') );
    ok( !exists $q->{notes} && !exists $q->{rows}[0]{stored_at}, 'a report that stores no copy has neither' );
}

# --- a lost session: reopen once, retry once, then refuse -----------------------------------------------
{
    my ( $ctx, $fake, $web, $st ) = setup();
    my %o = ( report => 'base.report_statement', ids => 1, dir => dir_for('lost'), overwrite => 1 );
    my $first = $st->session_id;
    $web->{mode}{lose_session} = 1;
    my $r = run_op( $ctx, 'core.report', %o );
    is( $r->{count}, 1, 'a session lost once: the document arrives' );
    is( $web->logins, 2, 'the session was opened once more' );
    isnt( $st->session_id, $first, 'with a new session id' );
    is( scalar @{ $web->{gets} }, 2, 'and the request retried once' );
    like( $web->{gets}[1]{headers}{cookie}, qr/^session_id=sid2\b/, 'on the new session' );
}
{
    my ( $ctx, $fake, $web ) = setup();
    $web->{mode}{always_redirect} = 1;
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('lost2') ) };
    ok( $e->kind eq 'transport' && $e->code eq 'session-lost', 'a session that stays lost: transport/session-lost' );
    like( $e->message, qr/web session was lost fetching report base\.report_statement for res\.partner 1 \(a redirect to \/web\/login/, 'naming the report, the record and what came back' );
    like( $e->message, qr/opening it again did not help/, 'after the one retry' );
    like( $e->fix, qr/sticky session cookie or a shared session directory/, 'the fix names the server side' );
    is( scalar @{ $web->{gets} }, 2, 'two requests: the first and one retry' );
    is( $web->logins, 2, 'one more login, not a loop' );
    ok( !glob( dir_for('lost2') . '/*' ), 'nothing written' );
}
{
    # the login page answered with 200 where a pdf was expected is the same thing
    my ( $ctx, $fake, $web ) = setup();
    $web->{mode}{login_page} = 1;
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('lost3') ) };
    ok( $e->code eq 'session-lost' && $e->message =~ /an HTML page instead of a pdf/, 'an HTML page for a pdf is a lost session' );
    is( scalar @{ $web->{gets} }, 2, 'retried once' );
    $e = caught { run_op( $ctx, 'core.report', report => 'base.report_card', ids => 1, dir => dir_for('lost3'), format => 'html' ) };
    ok( $e->code eq 'session-lost' && $e->message =~ /login page instead of the report/, 'the login form in an html answer is one too' );
}
{
    # a session the caller holds (no password to open another with) is not retried
    my $fake = make_fake();
    my $web  = FakeWeb->new( fake => $fake, password => $PASSWORD );
    my $st0  = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $web );
    $st0->authenticate( 'd', 'tester', $PASSWORD );
    my $st  = Odoo::Transport::Session->new( url => 'https://odoo.example', http => $web, session => $st0->session_id );
    my $ctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', credential => 'session', session => $st0->session_id, name => 't' ),
        transport => $st, retries => [0] );
    my $r = run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('held') );
    is( $r->{count}, 1, 'a caller-held session renders' );
    $web->{mode}{lose_session} = 1;
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('held'), overwrite => 1 ) };
    ok( $e->code eq 'session-lost' && $e->message =~ /cannot open it again/, 'a held session that is lost is refused without a retry' );
    is( $web->logins, 1, 'no login was made' );
}

# --- a session that expires between RPC calls: opened again, the call sent again once ------------------------------
{
    my ( $ctx, $fake, $web, $st ) = setup();
    my $first = $st->session_id;
    %{ $web->{sessions} } = ();    # the server forgot it
    my $r = run_op( $ctx, 'core.reports', model => 'res.partner' );
    is( $r->{count}, 5, 'an RPC call that meets a forgotten session still answers' );
    isnt( $st->session_id, $first, '... through a new session' );
    is( $web->logins, 2, 'one more login' );
    # and not in a loop: a server that refuses every session
    my ( $c2, undef, $w2 ) = setup();
    %{ $w2->{sessions} } = ();
    $w2->{password} = 'changed-since';    # the next login is refused
    my $e = caught { run_op( $c2, 'core.reports', model => 'res.partner' ) };
    ok( $e && $e->is_invalid_credential, 'a reopen that is refused surfaces as the credential fault, once' ) or diag $e;
    is( $w2->logins, 2, 'no loop' );
}

# --- the password is nowhere ---------------------------------------------------------------------------
{
    my ( $ctx, $fake, $web ) = setup();
    my $r = run_op( $ctx, 'core.report', report => 'base.report_statement', ids => 1, dir => dir_for('secret') );
    unlike( $JSON->encode($r), qr/\Q$PASSWORD\E/, 'the password is not in the report' );
    unlike( $JSON->encode( $ctx->audit->records ), qr/\Q$PASSWORD\E/, 'nor in the audit' );
    unlike( $JSON->encode( [ map { $_->{headers} } @{ $web->{gets} } ] ), qr/\Q$PASSWORD\E/, 'nor in the request headers' );
}

# --- options: the data a report is printed with (a statement rendered from a wizard's data) -----------------------
{
    my ( $ctx, $fake, $web ) = setup();
    my %opt = ( date_end => '2026-10-31', partner_ids => [1], show_aging_buckets => JSON::PP::true, note => "a&b c\x{e9}" );
    my $r = run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1, options => \%opt );
    is( $r->{count}, 1, 'options: one document' );
    is( $web->{gets}[-1]{path}, '/report/pdf/base.report_statement/1', '... on the report route of the record' );
    like( $web->{gets}[-1]{query}, qr/\Aoptions=%7B/, '... the options ride in the query, percent-encoded' );
    unlike( $web->{gets}[-1]{query}, qr/[ &"{]/, '... with no character that would split it' );
    my $sent = $web->{gets}[-1]{query} =~ s/^options=//r =~ s/%([0-9A-F]{2})/chr hex $1/ger;
    my $back = JSON::PP->new->utf8->decode($sent);
    is_deeply( [ @$back{qw(date_end partner_ids)}, $back->{show_aging_buckets} ? 1 : 0, $back->{note} ], [ '2026-10-31', [1], 1, "a&b c\x{e9}" ], '... and decode to the data given, text and all' );
    run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1 );
    ok( !defined $web->{gets}[-1]{query}, 'without options the route carries no query' );
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1, options => [1] ) };
    like( $e->message, qr/options is a map/, 'options that is no map: usage' );
    $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1, options => { a => 1 }, source => 'attachment' ) };
    like( $e->message, qr/source must be render/, 'options with a stored copy: usage' );
}

# --- inline (params-2, O-11) ----------------------------------------------------------------------------
{
    use MIME::Base64 qw(decode_base64);
    my $log = "$tmp/inline-audit.log";
    my ( $ctx, $fake, $web ) = setup( conf => { audit_log => $log } );
    my $dir = dir_for('inline-none');
    my $r = run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1 );
    is( $r->{count}, 1, 'inline: one document' );
    ok( !exists $r->{dir}, '... no dir in the report' );
    ok( $r->{inline}, '... and it says it is inline' );
    my $row = $r->{rows}[0];
    ok( !exists $row->{path}, '... no path in the row' );
    is( $row->{name}, 'Statement.pdf', 'the name Odoo gives' );
    is( $row->{mimetype}, 'application/pdf', 'mimetype' );
    my $bytes = decode_base64( $row->{content_base64} );
    like( $bytes, qr/\A%PDF-/, 'the base64 decodes to the pdf' );
    is( $row->{bytes}, length($bytes), 'bytes is the length' );
    is( $row->{sha1}, sha($bytes), 'sha1 is of the bytes' );
    is( $row->{pages}, 2, 'pages counted' );
    unlike( $row->{content_base64}, qr/\s/, 'base64 on one line' );
    ok( !-e $dir, 'no directory was made' );
    is( $bytes, "$PDF%base.report_statement-1\n", 'the round trip is byte for byte' );

    # the audit names the report and the bytes, never the content
    open my $fh, '<', $log or die;
    my @lines = map { JSON::PP->new->decode($_) } <$fh>;
    close $fh;
    my ($read) = grep { $_->{event} eq 'read' && ( $_->{op} // '' ) eq 'core.report' } @lines;
    ok( $read, 'a read line' );
    is( $read->{report}, 'base.report_statement', 'the audit names the report' );
    is( $read->{bytes}, length($bytes), 'and the bytes' );
    my $raw = join '', map { $JSON->encode($_) } @lines;
    unlike( $raw, qr/\Q$row->{content_base64}\E/, 'the audit holds no content' );
    unlike( $raw, qr/JVBER|%PDF/, 'not even its start' );

    # exclusive, and one is needed
    my $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1, dir => $dir ) };
    like( $e->message, qr/dir and inline are exclusive/, 'dir and inline are exclusive' );
    is( $e->kind, 'usage', 'usage' );
    $e = caught { run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1 ) };
    like( $e->message, qr/give dir .* or inline=1/, 'one of them is needed' );

    # several documents; a name for one
    $r = run_op( $ctx, 'core.report', report => 'base.report_statement', ids => '1,2', inline => 1 );
    is_deeply( [ map { $_->{name} } @{ $r->{rows} } ], [ 'Statement-1.pdf', 'Statement-2.pdf' ], 'several documents: derived names' );
    $r = run_op( $ctx, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1, name => 'q.pdf' );
    is( $r->{rows}[0]{name}, 'q.pdf', 'name names the one document' );

    # html inline
    $r = run_op( $ctx, 'core.report', report => 'base.report_card', model => 'res.partner', record => 1, inline => 1, format => 'html' );
    is( $r->{rows}[0]{mimetype}, 'text/html', 'html: its mimetype' );
    like( decode_base64( $r->{rows}[0]{content_base64} ), qr/<html>/, 'html: the bytes' );

    # the stored copy inline
    run_op( $ctx, 'core.report', report => 'base.report_quote', model => 'res.partner', record => 1, inline => 1 );    # Odoo stores a copy
    $r = run_op( $ctx, 'core.report', report => 'base.report_quote', model => 'res.partner', record => 1, inline => 1, source => 'attachment' );
    like( $r->{rows}[0]{source}, qr/^attachment \d+\z/, 'the stored copy inline: its source' );
    like( decode_base64( $r->{rows}[0]{content_base64} ), qr/stored-1/, '... and its bytes' );

    # the cap
    my $size = length("$PDF%base.report_statement-1\n");
    my ( $c2 ) = setup( conf => { max_inline_bytes => $size } );
    $r = run_op( $c2, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1 );
    is( $r->{rows}[0]{bytes}, $size, 'a document of exactly max_inline_bytes passes' );
    my ( $c3 ) = setup( conf => { max_inline_bytes => $size - 1 } );
    $e = caught { run_op( $c3, 'core.report', report => 'base.report_statement', model => 'res.partner', record => 1, inline => 1 ) };
    is( $e->kind, 'refused', 'one byte over: refused' );
    is( $e->code, 'too-large', '... too-large' );
    like( $e->message, qr/is $size bytes; max_inline_bytes is @{[ $size - 1 ]}/, '... naming the size and the cap' );
    my ( $c4 ) = setup( conf => { max_inline_bytes => $size + 5 } );
    $e = caught { run_op( $c4, 'core.report', report => 'base.report_statement', ids => '1,2', inline => 1 ) };
    is( $e && $e->code, 'too-large', 'the cap is on the whole report: two documents together' );
    like( $e->message, qr/already in this report/, '... saying so' );
    is( $e->fix =~ /dir=/ ? 1 : 0, 1, 'the fix names dir' );
    $e = caught { Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', max_inline_bytes => 'big' ) };
    like( $e->message, qr/max_inline_bytes must be a whole number of bytes, not 'big'/, 'the config key is checked' );

    # the stored copy meets the cap before it is decoded
    my ( $c5 ) = setup( conf => { max_inline_bytes => 10 } );
    run_op( $c5, 'core.report', report => 'base.report_quote', model => 'res.partner', record => 1, dir => dir_for('c5') );    # Odoo stores a copy
    $e = caught { run_op( $c5, 'core.report', report => 'base.report_quote', model => 'res.partner', record => 1, inline => 1, source => 'attachment' ) };
    is( $e && $e->code, 'too-large', 'a stored copy over the cap is refused' );

    # a pack reads it through Pack->read
    {
        package Odoo::Ops::Test::QuotePdf;
        use parent 'Odoo::Ops::Operation';
        sub op_name ($c) { 'test.quote.pdf' }
        sub params ($c) { { record => { type => 'int', required => 1 } } }
        sub read_scope ($c) { { 'ir.actions.report' => ['search_read'], 'ir.model.data' => ['search_read'], 'ir.attachment' => [ 'search_read', 'read' ], 'res.partner' => [ 'read', 'search_read' ] } }
        sub report ($self) {
            require Odoo::Ops::Pack;
            return Odoo::Ops::Pack->read( $self, 'core.report', report => 'base.report_statement', model => 'res.partner', record => $self->param('record'), inline => 1 );
        }
    }
    $r = Odoo::Ops::Test::QuotePdf->new( ctx => $ctx, params => { record => 2 } )->run;
    like( decode_base64( $r->{rows}[0]{content_base64} ), qr/\A%PDF-.*statement-2/s, 'Pack->read reads core.report inline' );
    open $fh, '<', $log or die;
    @lines = map { JSON::PP->new->decode($_) } <$fh>;
    close $fh;
    ok( ( grep { $_->{event} eq 'read' && ( $_->{op} // '' ) eq 'core.report' && $_->{bytes} && $_->{report} eq 'base.report_statement' } @lines ) >= 2, 'the composed read is audited with report and bytes' );
    unlike( join( '', map { $JSON->encode($_) } @lines ), qr/JVBER|%PDF/, 'the audit still holds no content' );

    # describe shows the parameters
    my $params = $reg->class_for('core.report')->params;
    is( $params->{inline}{type}, 'bool', 'describe: inline is a bool' );
    ok( !$params->{dir}{required}, 'describe: dir is no longer required' );
}

done_testing;
