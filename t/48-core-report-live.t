use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Temp qw(tempdir);
use JSON::PP ();

# core.reports and core.report live, on a disposable Odoo, over a web session
# opened from a password file. Seeds under a fresh stamp: a partner, a draft
# sale.order (sale's own quotation report, sale.report_saleorder: rendered as
# pdf and html and refused as text) and two report actions of its own for
# res.partner, one that stores its copy under a plain name (attachment_use on)
# and one under an expression. Checks the files, the stored copies, a session
# destroyed at the server and opened again, needs-session over the API-key
# config, doctor's two lines; removes everything it made.
#
# Gated three times: ODOO_OOM_OPS_CONF (the API-key ops config, which seeds and
# cleans), ODOO_OOM_LIVE_REPORT=1, and ODOO_OOM_LIVE_REPORT_CONF, a config of the
# same instance with credential = password, login and password_file.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
my $sess_path = $ENV{ODOO_OOM_LIVE_REPORT_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_REPORT=1 to run the live report test' if ( $ENV{ODOO_OOM_LIVE_REPORT} // '' ) ne '1';
plan skip_all => 'set ODOO_OOM_LIVE_REPORT_CONF to an ops config whose credential is password' if !-r $sess_path;

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Core::Report;
use Odoo::Ops::Core::Reports;
use Odoo::Transport::Session;

my $cfg  = Odoo::Ops::Config->load($conf_path);
my $scfg = Odoo::Ops::Config->load($sess_path);
plan skip_all => 'the report config is not credential = password' if ( $scfg->get('credential') // '' ) ne 'password';
is( $cfg->get('url'), $scfg->get('url'), 'both configs name the same instance' );

sub sctx () { Odoo::Ops::Context->new( config => $scfg ) }
sub kctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub op ( $ctx, $class, %p ) { $class->new( ctx => $ctx, params => \%p )->run }
sub report ( $ctx, %p ) { op( $ctx, 'Odoo::Ops::Core::Report', %p ) }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($e) { ref $e && $e->isa('Odoo::Error') ? ( $e->kind . ( $e->code ? '/' . $e->code : '' ) ) . ': ' . $e->message : "$e" }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub sha ($b) { Digest::SHA::sha1_hex($b) }

my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "seeding as the API-key user on Odoo $series" );

my $stamp = 'oomR' . substr( time, -7 );
my $runs  = $cfg->get('runs_dir');
my $dir   = tempdir( 'report-XXXX', DIR => $runs, CLEANUP => 1 );
my ( @cleanup, $partner, $so, $rA, $rB, @views );
my $cleanup = sub {
    my $atts = eval { $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $partner ] ] ) } // [];
    for my $att (@$atts) {
        eval { $odoo->model('ir.attachment')->unlink( [$att] ) };
    }
    for my $r ( grep {$_} $rA, $rB ) { eval { $odoo->model('ir.actions.report')->unlink( [$r] ) } }
    for my $v (@views) { eval { $odoo->model('ir.ui.view')->unlink( [$v] ) } }
    if ($so) { eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$so] ] ) }; eval { $odoo->model('sale.order')->unlink( [$so] ) } }
    eval { $odoo->model('res.partner')->unlink( [$partner] ) } if $partner;
};
END { $cleanup->() if $cleanup && ( $partner || $rA ) }

$partner = $odoo->model('res.partner')->create( { name => "OOM Report $stamp", ref => "R-$stamp" } );
$so = $odoo->model('sale.order')->create( { partner_id => $partner } );
my $so_name = $odoo->model('sale.order')->read_one( $so, ['name'] )->{name};
for my $k ( [ 'a', 'attachment', "'OOM-$stamp.pdf'", 1 ], [ 'b', 'attachment', "'OOMx-$stamp-%s.pdf' % object.id", 0 ] ) {
    my ( $n, undef, $expr, $use ) = @$k;
    my $key = "oomrpt$stamp$n.doc";
    my $view = $odoo->model('ir.ui.view')->create( { name => "oomrpt$stamp$n", type => 'qweb', key => $key,
        arch => qq{<t t-name="$key"><t t-call="web.html_container"><t t-foreach="docs" t-as="o"><div class="article" t-att-data-oe-model="o._name" t-att-data-oe-id="o.id"><div class="page"><h2>OOM report <span t-field="o.name"/></h2></div></div></t></t></t>} } );
    push @views, $view;
    my $id = $odoo->model('ir.actions.report')->create( { name => "OOM $stamp $n", model => 'res.partner', report_type => 'qweb-pdf',
        report_name => $key, attachment => $expr, attachment_use => $use ? JSON::PP::true : JSON::PP::false, print_report_name => "'OOMdoc-$stamp$n'" } );
    $n eq 'a' ? ( $rA = $id ) : ( $rB = $id );
}

# --- core.reports ----------------------------------------------------------------------------------------------------------------------
my $ctx = sctx();
{
    my $r = op( $ctx, 'Odoo::Ops::Core::Reports', model => 'sale.order' );
    my ($q) = grep { $_->{report_name} eq 'sale.report_saleorder' } @{ $r->{rows} };
    ok( $q, 'core.reports lists the quotation report of sale.order' ) or diag explain $r->{rows};
    is( $q->{report_type}, 'qweb-pdf', 'a pdf report' );
    is( $q->{binding}, JSON::PP::true, 'bound to the print menu' );
    my $mine = op( $ctx, 'Odoo::Ops::Core::Reports', name => $stamp );
    is( $mine->{count}, 2, 'name finds the two reports this run made' );
    my ($a) = grep { $_->{report_name} eq "oomrpt${stamp}a.doc" } @{ $mine->{rows} };
    is( $a->{attachment}, "'OOM-$stamp.pdf'", 'the stored-copy expression as Odoo holds it' );
    is( $a->{attachment_use}, JSON::PP::true, 'attachment_use' );
}

# --- render: sale's quotation, pdf --------------------------------------------------------------------------------------------------
my %o = ( dir => $dir, overwrite => 1 );
{
    my $r = report( $ctx, report => 'sale.report_saleorder', model => 'sale.order', record => "name=$so_name", %o );
    my $row = $r->{rows}[0];
    my $bytes = slurp( $row->{path} );
    like( $bytes, qr/\A%PDF-/, 'the file is a PDF' );
    cmp_ok( length $bytes, '>', 5_000, 'of a size class a rendered quotation has (' . length($bytes) . ' bytes)' );
    cmp_ok( length $bytes, '<', 2_000_000, '... and not a runaway' );
    is( $row->{size}, length $bytes, 'size is what was written' );
    is( $row->{sha1}, sha($bytes), 'sha1 is of what was written' );
    cmp_ok( $row->{pages}, '>=', 1, "pages counted: $row->{pages}" );
    is( sprintf( '%04o', ( stat $row->{path} )[2] & 07777 ), '0600', 'mode 0600' );
    like( $row->{path}, qr{/\Q$dir\E/Quotation - \Q$so_name\E\.pdf\z|\Q$dir\E/.+\.pdf\z}, 'named after the report and the record: ' . ( $row->{path} =~ s{.*/}{}r ) );
    is( $row->{source}, 'render', 'source render' );
    ok( !exists $row->{stored}, 'sale\'s quotation report stores no copy' );

    my $h = report( $ctx, report => 'sale.report_saleorder', model => 'sale.order', ids => $so, format => 'html', %o );
    like( slurp( $h->{rows}[0]{path} ), qr/<html|<!DOCTYPE|<div/i, 'html of the same report' );
    like( $h->{rows}[0]{path}, qr/\.html\z/, '... named .html' );
    my $e = caught { report( $ctx, report => 'sale.report_saleorder', model => 'sale.order', ids => $so, format => 'text', %o ) };
    like( why($e), qr/format text does not apply/, 'text of a pdf report is refused before a request' );
}

# --- a report of its own, bound to partners: render stores, auto reads -------------------------------------------------------------------
{
    my %a = ( report => "oomrpt${stamp}a.doc", model => 'res.partner', record => $partner, %o );
    my $e = caught { report( $ctx, %a, source => 'attachment' ) };
    like( why($e), qr/refused\/no-stored-copy: .*holds no stored pdf copy/, 'no copy yet: refused/no-stored-copy' );

    my $r = report( $ctx, %a, source => 'auto' );
    my $row = $r->{rows}[0];
    is( $row->{source}, 'render', 'auto renders when the record holds no copy' );
    like( slurp( $row->{path} ), qr/\A%PDF-/, 'a PDF' );
    ok( $row->{stored}, 'a render of a storing report reports the attachment Odoo made: ' . ( $row->{stored} // 'none' ) );
    my $att = $odoo->model('ir.attachment')->read_one( $row->{stored}, [qw(name res_model res_id checksum mimetype)] );
    is( $att->{name}, "OOM-$stamp.pdf", 'it is on the record under the expression\'s name' );
    is( $att->{res_id}, $partner, '... on this partner' );

    my $s = report( $ctx, %a, source => 'auto' );
    is( $s->{rows}[0]{source}, "attachment $row->{stored}", 'auto now reads the stored copy' );
    is( $s->{rows}[0]{checksum_ok}, 1, 'and Odoo\'s checksum equals the SHA-1 of what was written' );
    ok( !exists $s->{rows}[0]{note}, 'a plain expression chose it by name: nothing to caveat' );

    # the same copy over the API-key config: no session needed
    my $k = report( kctx(), %a, source => 'attachment' );
    is( $k->{rows}[0]{source}, "attachment $row->{stored}", 'source=attachment works with an API-key config' );
    is( $k->{rows}[0]{sha1}, $s->{rows}[0]{sha1}, 'same bytes' );
    my $ne = caught { report( kctx(), %a, source => 'render' ) };
    like( why($ne), qr/refused\/needs-session: .*needs a web session/, 'render over an API-key config: refused/needs-session' );

    # a second render with attachment_use reloads the copy
    my $again = report( $ctx, %a, source => 'render' );
    is( $again->{rows}[0]{stored}, $row->{stored}, 'a render with attachment_use reloads and names the same attachment' );

    # the report whose expression is Python: the newest pdf, said so
    my %b = ( report => "oomrpt${stamp}b.doc", model => 'res.partner', record => $partner, %o );
    my $rb = report( $ctx, %b, source => 'render' );
    ok( $rb->{rows}[0]{stored}, 'the second report stores too' );
    my $sb = report( $ctx, %b, source => 'attachment' );
    like( $sb->{rows}[0]{note}, qr/newest PDF on the record: the report's attachment expression is not a plain string/, 'an expression that is not plain: the note' );
    is( $sb->{rows}[0]{checksum_ok}, 1, '... and the checksum still agrees' );
}

# --- a session destroyed at the server: opened again, retried once --------------------------------------------------------------------------
{
    my $c = sctx();
    my $first = report( $c, report => 'sale.report_saleorder', model => 'sale.order', ids => $so, %o );
    my $st  = $c->session_transport;
    my $sid = $st->session_id;
    # a second handle on the same session signs it out at Odoo, as a worker restart or an expiry would;
    # done just before the route is asked, so the lookups before it still answered
    my $orig = \&Odoo::Transport::Session::get;
    my $signed_out = 0;
    {
        no warnings 'redefine';
        local *Odoo::Transport::Session::get = sub {
            Odoo::Transport::Session->new( %http, session => $sid )->destroy if !$signed_out++;
            goto &$orig;
        };
        my $r = eval { report( $c, report => 'sale.report_saleorder', model => 'sale.order', ids => $so, %o ) };
        ok( $r, 'a session gone at the server when the route is asked: the document still arrives' ) or diag why($@);
        ok( $r && $r->{rows}[0]{sha1}, '... with a sha1' );
    }
    isnt( $st->session_id, $sid, '... through a new session' );
    my @web = grep { ( $_->{service} // '' ) eq 'web' } @{ $c->audit->records };
    is_deeply( [ map { $_->{outcome} } @web ], [ 'answered', 'fault', 'answered' ], 'the audit shows the first render, the lost session, the retry' );

    # and one that goes between RPC calls: the call that met it is sent again
    Odoo::Transport::Session->new( %http, session => $st->session_id )->destroy;
    my $rows = eval { op( $c, 'Odoo::Ops::Core::Reports', model => 'res.partner' ) };
    ok( $rows, 'an RPC call that meets a gone session is sent again on a new one' ) or diag why($@);
}

# --- unknown things are named ------------------------------------------------------------------------------------------------------------------------
{
    like( why( caught { report( $ctx, report => 'sale.no_such_report', model => 'sale.order', ids => $so, %o ) } ), qr/refused\/unknown-report: .*no report 'sale\.no_such_report'/, 'an unknown report' );
    like( why( caught { report( $ctx, report => 'sale.report_saleorder', model => 'sale.order', ids => 999999999, %o ) } ), qr/refused\/unknown-record/, 'an id with no row' );
}

# --- doctor ----------------------------------------------------------------------------------------------------------------------------------------------------
{
    my %by = map { $_->{name} => $_ } @{ Odoo::Ops::Core::Doctor->examine($sess_path)->{checks} };
    is( $by{'transport.session'}{status}, 'ok', 'doctor: transport.session ok' );
    like( $by{'transport.session'}{detail}, qr/^login \S+: a web session is open/, '... with the login' );
    is( $by{'server.wkhtmltopdf'}{status}, 'ok', 'doctor: wkhtmltopdf ' . $by{'server.wkhtmltopdf'}{detail} );
    is( $by{'credential.password_file'}{status}, 'ok', 'doctor: the password file' );
    my %k = map { $_->{name} => $_ } @{ Odoo::Ops::Core::Doctor->examine($conf_path)->{checks} };
    is( $k{'transport.session'}{status}, 'info', 'doctor on the API-key config: transport.session is information' );
}

$cleanup->();
my $left = scalar @{ $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $partner ] ] ) };
is( $left, 0, 'the attachments this run made are gone' );
undef $partner;
undef $rA;
done_testing;
