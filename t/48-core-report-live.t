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
# Its confirm of a sale order and a purchase order and its post of an invoice go through
# sale.confirm, purchase.confirm and account.post, so this test proves them beside the
# reports.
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
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Transport::Session;

my $cfg  = Odoo::Ops::Config->load($conf_path);
my $scfg = Odoo::Ops::Config->load($sess_path);
plan skip_all => 'the report config is not credential = password' if ( $scfg->get('credential') // '' ) ne 'password';
is( $cfg->get('url'), $scfg->get('url'), 'both configs name the same instance' );

sub sctx () { Odoo::Ops::Context->new( config => $scfg ) }
sub kctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub op ( $ctx, $class, %p ) { $class->new( ctx => $ctx, params => \%p )->run }
sub report ( $ctx, %p ) { op( $ctx, 'Odoo::Ops::Core::Report', %p ) }
# a document is confirmed or posted through the documents pack (docs/specs/documents-pack.md):
# plan, approve and apply the operation with the API-key context, and say what it did
sub state_op ( $op, %p ) {
    my $plan = Odoo::Ops::Registry->new->class_for($op)->new( ctx => kctx(), params => \%p )->run;
    my $rdir = tempdir( 'state-XXXX', DIR => $cfg->get('runs_dir') );
    Odoo::Ops::Runs->approve_plan( $rdir, $plan, by => 'live-test' );
    my $res = Odoo::Ops::Runner->apply( kctx(), $plan, dir => $rdir );
    ok( $res->ok && $res->verified == 1, "$op applied and verified" ) or diag explain $plan->summary;
    return $res;
}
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
my ( @cleanup, $partner, $so, $rA, $rB, $rC, $rD, @views, $prod, $cso, $inv, $dinv, $po, @left );
sub gone ( $model, $id ) { return !@{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ] ) } }
my $cleanup = sub {
    my $atts = eval { $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $partner ] ] ) } // [];
    for my $att (@$atts) {
        eval { $odoo->model('ir.attachment')->unlink( [$att] ) };
    }
    for my $r ( grep {$_} $rA, $rB, $rC, $rD ) { eval { $odoo->model('ir.actions.report')->unlink( [$r] ) } }
    for my $v (@views) { eval { $odoo->model('ir.ui.view')->unlink( [$v] ) } }
    if ($so) { eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$so] ] ) }; eval { $odoo->model('sale.order')->unlink( [$so] ) } }
    # the documents block: orders are cancelled and deleted; a posted invoice cannot be deleted whatever
    # the state it is put back to, so it is cancelled, its copies removed, and what stays is said
    if ($po) {
        eval { $odoo->execute_kw( 'purchase.order', 'button_cancel', [ [$po] ] ) };
        eval { $odoo->model('purchase.order')->unlink( [$po] ) };
        push @left, "purchase.order $po" if !eval { gone( 'purchase.order', $po ) };
        undef $po;
    }
    if ($cso) {
        eval { $odoo->execute_kw( 'sale.order', 'action_cancel', [ [$cso] ], { context => { disable_cancel_warning => JSON::PP::true } } ) };
        eval { $odoo->model('sale.order')->unlink( [$cso] ) };
        push @left, "sale.order $cso" if !eval { gone( 'sale.order', $cso ) };
        undef $cso;
    }
    for my $iv ( grep { $_ } $inv, $dinv ) {
        my $atts = eval { $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', 'account.move' ], [ 'res_id', '=', $iv ] ] ) } // [];
        eval { $odoo->execute_kw( 'account.move', 'button_draft', [ [$iv] ] ) };
        eval { $odoo->execute_kw( 'account.move', 'button_cancel', [ [$iv] ] ) };
        eval { $odoo->model('ir.attachment')->unlink($atts) } if @$atts;
        eval { $odoo->model('account.move')->unlink( [$iv] ) };
        if ( !eval { gone( 'account.move', $iv ) } ) {
            my $m = eval { $odoo->model('account.move')->read_one( $iv, [ 'name', 'state' ] ) } // {};
            push @left, "account.move $iv ($m->{name}, $m->{state})";
        }
        
    }
    undef $inv;
    undef $dinv;
    eval { $odoo->model('product.product')->unlink( [$prod] ) } if $prod;
    if ($partner) {
        eval { $odoo->model('res.partner')->unlink( [$partner] ) };
        if ( !eval { gone( 'res.partner', $partner ) } ) {
            eval { $odoo->model('res.partner')->write( [$partner], { active => JSON::PP::false } ) };
            push @left, "res.partner $partner (archived)";
        }
    }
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

# reports carry what the server holds: binding, the attachment expression or null, attachment_use
{
    my $r = op( $ctx, 'Odoo::Ops::Core::Reports', model => 'account.move' );
    ok( $r->{count} >= 1, "account.move has $r->{count} report(s) on $series" );
    is( scalar( grep { exists $_->{stores_copy} || exists $_->{note} } @{ $r->{rows} } ), 0, 'no stores_copy and no note on any row' );
    is( scalar( grep { defined $_->{attachment} && !length $_->{attachment} } @{ $r->{rows} } ), 0, 'attachment is the expression or null, never empty text' );
    diag 'account.move reports on ' . $series . ': ' . join( ', ', map { "$_->{report_name} bound=" . ( $_->{binding} ? 1 : 0 ) . ' attachment=' . ( $_->{attachment} // 'null' ) . ' attachment_use=' . ( $_->{attachment_use} // 'null' ) } @{ $r->{rows} } );
}

# a refusal says what was found: no attachment expression, no attachment on the record
{
    $rC = $odoo->model('ir.actions.report')->create( { name => "OOM $stamp c", model => 'res.partner', report_type => 'qweb-pdf',
        report_name => "oomrpt${stamp}c.doc", print_report_name => "'OOMdoc-${stamp}c'" } );
    my $e = caught { report( $ctx, report => "oomrpt${stamp}c.doc", model => 'res.partner', record => $partner, source => 'attachment', dir => $dir ) };
    ok( $e && $e->is_refused && $e->code eq 'no-stored-copy', 'source=attachment on a report with no attachment expression is refused/no-stored-copy' ) or diag why($e);
    like( $e->message, qr/report oomrpt${stamp}c\.doc has no attachment expression/, 'the message says so' ) or diag $e->message;
    like( $e->fix, qr/^use source=render /, 'the fix names source=render' );
    unlike( $e->fix, qr/oomrpt${stamp}[ab]\.doc/, '... and no other report' );
}

# the report route's HTTP 400 with Odoo's message in the body is Odoo's fault with that message, not transport
{
    my $key  = "oomrpt${stamp}d.doc";
    my $view = $odoo->model('ir.ui.view')->create( { name => "oomrpt${stamp}d", type => 'qweb', key => $key,
        arch => qq{<t t-name="$key"><t t-call="web.html_container"><t t-foreach="docs" t-as="o"><div class="page"><h2><span t-field="o.name"/></h2></div></t></t></t>} } );
    push @views, $view;
    $rD = $odoo->model('ir.actions.report')->create( { name => "OOM $stamp d", model => 'res.partner', report_type => 'qweb-pdf',
        report_name => $key, attachment => "'OOMd-$stamp.pdf'", print_report_name => "'OOMdoc-${stamp}d'" } );
    my $e = caught { report( $ctx, report => $key, model => 'res.partner', record => $partner, source => 'render', dir => $dir, overwrite => 1 ) };
    ok( $e && $e->is_fault && !$e->is_transport, 'a report route that answers 400 with Odoo\'s message is a fault, not transport' ) or diag why($e);
    like( $e->message, qr/HTTP 4\d\d [A-Za-z ]+: .*Can(?: )?not separate file to save as attachment/, 'with Odoo\'s message verbatim' ) or diag $e->message;
    ok( !defined $e->fix, '... and no fix about the url or the CA file' );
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
    like( why($e), qr/refused\/no-stored-copy: core\.report: no attachment on res\.partner \d+ for report oomrpt\Q$stamp\Ea\.doc/, 'no copy yet: refused/no-stored-copy' );

    my $r = report( $ctx, %a, source => 'auto' );
    my $row = $r->{rows}[0];
    is( $row->{source}, 'render', 'auto renders when the record holds no copy' );
    like( slurp( $row->{path} ), qr/\A%PDF-/, 'a PDF' );
    ok( $row->{stored}, 'a render of a storing report reports the attachment Odoo made: ' . ( $row->{stored} // 'none' ) );
    my $att = $odoo->model('ir.attachment')->read_one( $row->{stored}, [qw(name res_model res_id checksum mimetype)] );
    is( $att->{name}, "OOM-$stamp.pdf", 'it is on the record under the expression\'s name' );
    is( $row->{stored_name}, "OOM-$stamp.pdf", 'stored_name is that attachment\'s name' );
    is( $att->{res_id}, $partner, '... on this partner' );

    my $s = report( $ctx, %a, source => 'auto' );
    is( $s->{rows}[0]{source}, "attachment $row->{stored}", 'auto now reads the stored copy' );
    is( $s->{rows}[0]{checksum_ok}, 1, 'and Odoo\'s checksum equals the SHA-1 of what was written' );
    is( $s->{rows}[0]{stored}, $row->{stored}, 'the attachment row names the copy: stored' );
    is( $s->{rows}[0]{stored_name}, "OOM-$stamp.pdf", '... and stored_name' );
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
    like( $sb->{rows}[0]{note}, qr/expression OOM does not evaluate, so OOM took the newest PDF attached to the record; stored_name is the file it took/, 'an expression that is not plain: the note' );
    is( $sb->{rows}[0]{stored}, $rb->{rows}[0]{stored}, '... stored is the id the render named' );
    is( $sb->{rows}[0]{stored_name}, $rb->{rows}[0]{stored_name}, '... and stored_name the file it took' );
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

# --- the three documents: a sale order, an invoice, a purchase order ------------------------------------------------------------------------
# What the instance says about a report decides what the test expects of it: core.reports is asked, never assumed.
my @docs;    # the line each document leaves for TEST-RESULTS
sub report_row ($name) { my ($r) = grep { $_->{report_name} eq $name } @{ op( $ctx, 'Odoo::Ops::Core::Reports', name => $name )->{rows} }; return $r }
sub is_true ($v) { return $v && $v ne 'false' && !( ref $v && !$v ) ? 1 : 0 }

# Print one record through one report and check the file, the identity, the refusal to overwrite, and the stored copy.
sub document ( $label, $report, $model, $id, %opt ) {
    my $info = report_row($report);
    return fail("$label: core.reports lists $report") if !$info;
    my $d    = "$dir/$label";
    my $disp = $odoo->model($model)->read_one( $id, ['display_name'] )->{display_name};
    my %a    = ( report => $report, model => $model, record => $id, dir => $d );
    my $r    = report( $ctx, %a, source => 'render' );
    my $row  = $r->{rows}[0];
    my $bytes = slurp( $row->{path} );
    like( $bytes, qr/\A%PDF-/, "$label: the file is a PDF" );
    is( sprintf( '%04o', ( stat $row->{path} )[2] & 07777 ), '0600', "$label: mode 0600" );
    cmp_ok( $row->{pages}, '>=', 1, "$label: pages counted: $row->{pages}" );
    is( $row->{sha1}, sha($bytes), "$label: sha1 is of the file on disk" );
    is( $row->{size}, length $bytes, "$label: size is what was written (" . length($bytes) . ' bytes)' );
    is( $row->{id}, $id, "$label: the row names the record" );
    is( $row->{display_name}, $disp, "$label: and its display_name ($disp)" );
    is( $row->{source}, 'render', "$label: source render" );

    my $e = caught { report( $ctx, %a, source => 'render' ) };
    like( why($e), qr/cannot write .*: it exists; overwrite=1 replaces it/, "$label: a second fetch without overwrite is refused, as core.fetch does" );
    is( slurp( $row->{path} ), $bytes, "$label: ... and the file is untouched" );

    my $stores = $info->{attachment} ? 1 : 0;
    my $reuse  = is_true( $info->{attachment_use} );
    sleep 2;    # a rendered PDF carries its creation date, to the second
    my $o2 = report( $ctx, %a, source => 'render', overwrite => 1 );
    my $r2 = $o2->{rows}[0];
    is( $r2->{path}, $row->{path}, "$label: overwrite=1 rewrites the same file" );
    is( $r2->{sha1}, sha( slurp( $r2->{path} ) ), "$label: with its new sha1" );
    my $same = $r2->{sha1} eq $row->{sha1};
    if ($reuse) { ok( $same, "$label: attachment_use is on, so the render reloads the stored copy and the bytes do not change" ) }
    else        { ok( !$same, "$label: a render carries its creation date: the two sha1s differ" ) }

    my $stored_at = $stores ? "attachment '$info->{attachment}'" . ( $reuse ? ', attachment_use' : '' ) : 'stores no copy';
    my %res = ( label => $label, report => $report, size => length $bytes, pages => $row->{pages}, stores => $stores, reuse => $reuse, same => $same ? 'same' : 'differ', note => $stored_at );
    if ($stores) {
        ok( $row->{stored}, "$label: the report stores a copy and the first render names it (attachment " . ( $row->{stored} // 'none' ) . ')' );
        if ($reuse) { is( $r2->{stored}, $row->{stored}, "$label: a render that reloads names the same copy" ) }
        else {
            # Odoo keeps the copy it made and creates none while one exists: the row has nothing new to name
            ok( !$r2->{stored}, "$label: a second render creates no new copy, so the row names none" );
            $res{kept} = 1;
        }
        my $att = $odoo->model('ir.attachment')->read_one( $row->{stored}, [qw(name res_model res_id mimetype)] );
        is( $att->{res_id}, $id, "$label: the stored copy is on the record ($att->{name})" );
        is( $att->{res_model}, $model, "$label: ... on its model" );
        $res{stored_name} = $att->{name};
        my $s = report( $ctx, %a, source => 'attachment', overwrite => 1 );
        is( $s->{rows}[0]{source}, "attachment $row->{stored}", "$label: source=attachment fetches that copy" );
        is( $s->{rows}[0]{checksum_ok}, 1, "$label: and Odoo's checksum equals the SHA-1 of what was written" );
        is( $s->{rows}[0]{stored}, $row->{stored}, "$label: the attachment row carries stored, the id the render row named" );
        is( $s->{rows}[0]{stored_name}, $row->{stored_name}, "$label: and stored_name, the file's name" );
        like( slurp( $s->{rows}[0]{path} ), qr/\A%PDF-/, "$label: a PDF" );
        my $au = report( $ctx, %a, source => 'auto', overwrite => 1 );
        is( $au->{rows}[0]{source}, "attachment $row->{stored}", "$label: auto now reads the copy" );
        $res{auto} = 'attachment';
    }
    else {
        ok( !exists $row->{stored} && !exists $r2->{stored}, "$label: the report stores no copy, so the render names none" );
        my $n = caught { report( $ctx, %a, source => 'attachment', overwrite => 1 ) };
        like( why($n), qr/refused\/no-stored-copy: .*has no attachment expression/, "$label: source=attachment is refused, saying the report has no attachment expression" );
        my $au = report( $ctx, %a, source => 'auto', overwrite => 1 );
        is( $au->{rows}[0]{source}, 'render', "$label: auto renders" );
        $res{auto} = 'render';
    }
    push @docs, \%res;
    diag sprintf 'DOC %s %s %s: %d bytes, %d pages, %s; rerender sha1 %s%s', $series, $label, $report, $res{size}, $res{pages}, $stored_at, $res{same}, ( $res{kept} ? '; the copy was kept, not refreshed' : '' );
    return $row;
}

# the printed title: the html of the same report, read for its heading
sub heading ( $report, $model, $id ) {
    my $h = report( $ctx, report => $report, model => $model, ids => $id, format => 'html', dir => "$dir/html", overwrite => 1 );
    my $t = slurp( $h->{rows}[0]{path} );
    my ($h2) = $t =~ m{<h2[^>]*>(.*?)</h2>}s;
    $h2 //= '';
    $h2 =~ s{<[^>]+>}{ }g;
    $h2 =~ s{\s+}{ }g;
    $h2 =~ s/^ //; $h2 =~ s/ $//;
    return $h2;
}

$prod = $odoo->model('product.product')->create( { name => "OOM Report item $stamp", type => 'service', list_price => 25.0, standard_price => 10.0 } );

# sale order, confirmed
{
    $cso = $odoo->model('sale.order')->create( { partner_id => $partner,
        order_line => [ [ 0, 0, { product_id => $prod, name => "OOM $stamp line", product_uom_qty => 2, price_unit => 25.0 } ] ] } );
    my $draft_title = heading( 'sale.report_saleorder', 'sale.order', $cso );
    my $dname = $odoo->model('sale.order')->read_one( $cso, ['name'] )->{name};
    state_op( 'sale.confirm', order => $cso );
    my $m = $odoo->model('sale.order')->read_one( $cso, [ 'name', 'state' ] );
    is( $m->{state}, 'sale', 'sale order: sale.confirm makes it an order (state sale)' );
    my $title = heading( 'sale.report_saleorder', 'sale.order', $cso );
    diag "TITLE $series sale.order: before confirming '$draft_title', after '$title' ($m->{name})";
    like( $title, qr/Order/, 'sale order: the printed title is that of an order' );
    unlike( $title, qr/Quotation/, '... not a quotation' );
    document( 'sale-order', 'sale.report_saleorder', 'sale.order', $cso );
}

# customer invoice, posted
SKIP: {
    my $j = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ], [ 'company_id', '=', $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0] ] ], limit => 1 );
    skip "no sales journal on $series: the invoice cannot be posted", 1 if !@$j;
    $inv = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $partner, journal_id => $j->[0],
        invoice_line_ids => [ [ 0, 0, { name => "OOM $stamp invoice line", quantity => 1, price_unit => 100.0 } ] ] } );
    state_op( 'account.post', move => $inv );
    my $m = $odoo->model('account.move')->read_one( $inv, [ 'name', 'state', 'payment_state' ] );
    is( $m->{state}, 'posted', "invoice: posted as $m->{name}" );
    unlike( $m->{name}, qr{^/?$}, '... and carries a number' );
    my $rows = op( $ctx, 'Odoo::Ops::Core::Reports', model => 'account.move' )->{rows};
    my %by = map { $_->{report_name} => $_ } @$rows;
    ok( $by{'account.report_invoice_with_payments'}, 'core.reports lists account.report_invoice_with_payments' ) or diag explain [ map { $_->{report_name} } @$rows ];
    my @bound = sort map { $_->{report_name} } grep { is_true( $_->{binding} ) } @$rows;
    diag "BINDING $series account.move: bound to the print menu: @bound";
    is( heading( 'account.report_invoice_with_payments', 'account.move', $inv ) =~ /Invoice/ ? 1 : 0, 1, 'invoice: the printed title is that of an invoice' );
    document( 'invoice', 'account.report_invoice_with_payments', 'account.move', $inv );
    # where the menu binds another report instead (18 binds account.report_invoice, not the one with payments), print that too
    for my $other ( grep { $_ eq 'account.report_invoice' } ( is_true( $by{'account.report_invoice_with_payments'}{binding} ) ? () : @bound ) ) {
        document( 'invoice-menu', $other, 'account.move', $inv );
    }
    # and the stored copy a stored report leaves is on the record, named in the row
    my $atts = $odoo->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'account.move' ], [ 'res_id', '=', $inv ] ], ['name'] );
    diag "STORED $series account.move $inv: " . ( join( ', ', map { $_->{name} } @$atts ) || 'no attachment' );
}

# a draft invoice: the stored copy is the draft's (the fourth try-out, item 17)
SKIP: {
    my $j = $odoo->model('account.journal')->search( [ [ 'type', '=', 'sale' ], [ 'company_id', '=', $odoo->model('res.users')->read_one( $odoo->uid, ['company_id'] )->{company_id}[0] ] ], limit => 1 );
    skip "no sales journal on $series", 1 if !@$j;
    my $inv_rep = report_row('account.report_invoice_with_payments');
    skip "the invoice report stores no copy on $series, so a draft's has none to be the draft's", 1 if !$inv_rep || !$inv_rep->{attachment};
    $dinv = $odoo->model('account.move')->create( { move_type => 'out_invoice', partner_id => $partner, journal_id => $j->[0],
        invoice_line_ids => [ [ 0, 0, { name => "OOM $stamp draft line", quantity => 1, price_unit => 40.0 } ] ] } );
    my %a = ( report => 'account.report_invoice_with_payments', model => 'account.move', record => $dinv, dir => "$dir/draft-invoice" );
    my $r = report( $ctx, %a, source => 'render' );
    my $row = $r->{rows}[0];
    is( $odoo->model('account.move')->read_one( $dinv, ['state'] )->{state}, 'draft', 'draft invoice: the record is a draft' );
    ok( $row->{stored}, "draft invoice: the render stored a copy (attachment " . ( $row->{stored} // 'none' ) . ')' );
    is_deeply( $r->{notes}, ["the stored copy is this draft's; Odoo keeps the first stored copy and does not refresh it after posting (MAPPER-SPEC section 9)"], 'draft invoice: the result says the copy is the draft\'s' ) or diag explain $r->{notes};
    like( $row->{stored_at} // '', qr/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\z/, "draft invoice: stored_at is the copy's create_date ($row->{stored_at})" );
    my $att = $odoo->model('ir.attachment')->read_one( $row->{stored}, ['create_date'] );
    is( $row->{stored_at}, $att->{create_date}, 'draft invoice: stored_at is what Odoo holds' );
    my $s = report( $ctx, %a, source => 'attachment', overwrite => 1 );
    ok( $s->{notes} && @{ $s->{notes} } == 1, 'draft invoice: source=attachment carries the note too' );
    $odoo->execute_kw( 'account.move', 'action_post', [ [$dinv] ] );
    my $p = report( $ctx, %a, source => 'auto', overwrite => 1 );
    ok( !exists $p->{notes}, 'posted: the record is no draft, so no note (Odoo cannot say the copy was the draft\'s)' );
    is( $p->{rows}[0]{stored_at}, $row->{stored_at}, 'posted: stored_at on the row is still the draft-time copy\'s, to compare with write_date' );
    my $mv = $odoo->model('account.move')->read_one( $dinv, ['write_date'] );
    cmp_ok( $mv->{write_date}, 'ge', $row->{stored_at}, 'and the record was written after it' );
    diag "DRAFTCOPY $series account.move $dinv: stored $row->{stored_at}, record written $mv->{write_date}; auto after posting returned $p->{rows}[0]{source}";
}

# purchase order: the RFQ in draft, the order when confirmed
SKIP: {
    my $order = report_row('purchase.report_purchaseorder');
    my $rfq   = report_row('purchase.report_purchasequotation');
    if ( !$order || !$rfq ) {
        diag "purchase not installed on $series: module-install purchase";
        skip "purchase not installed on $series: module-install purchase", 1;
    }
    $partner or die;
    $po = $odoo->model('purchase.order')->create( { partner_id => $partner,
        order_line => [ [ 0, 0, { product_id => $prod, name => "OOM $stamp purchase line", product_qty => 3, price_unit => 5.0, date_planned => '2030-01-01 09:00:00' } ] ] } );
    is( $odoo->model('purchase.order')->read_one( $po, ['state'] )->{state}, 'draft', 'purchase order: a draft is a request for quotation' );
    my $t1 = heading( 'purchase.report_purchasequotation', 'purchase.order', $po );
    like( $t1, qr/Request for Quotation/, "RFQ: the printed title is a request for quotation ($t1)" );
    document( 'rfq', 'purchase.report_purchasequotation', 'purchase.order', $po );
    state_op( 'purchase.confirm', order => $po );
    my $m = $odoo->model('purchase.order')->read_one( $po, [ 'name', 'state' ] );
    is( $m->{state}, 'purchase', "purchase order: purchase.confirm makes it an order ($m->{name})" );
    my $t2 = heading( 'purchase.report_purchaseorder', 'purchase.order', $po );
    diag "TITLE $series purchase.order: rfq '$t1', after confirming '$t2' ($m->{name})";
    like( $t2, qr/Purchase Order/, "purchase order: the printed title is that of an order ($t2)" );
    document( 'purchase-order', 'purchase.report_purchaseorder', 'purchase.order', $po );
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

    # a pack the series does not cover is information (the mailing profiles are for 16 and 18), so a healthy 19 exits 0 or 1
    my $d = Odoo::Ops::Core::Doctor->examine($conf_path);
    if ( $series != 16 && $series != 18 ) {
        is( $k{'profile.mailing'}{status}, 'info', "doctor on $series: profile.mailing is information" ) or diag $k{'profile.mailing'}{detail};
        # a server without mass_mailing says that first (the module, not the series); one with it says the series
        like( $k{'profile.mailing'}{detail}, qr/^(?:not applicable here: module mass_mailing is not installed|not covered on $series: the mailing pack has no profile for this series)/, '... saying why' );
        is( scalar( grep { /^behaviour\.mailing\./ } keys %k ), 0, '... and its behaviour lines are left out' );
        cmp_ok( $d->{summary}{exit}, '<', 2, 'doctor on demo19 exits 0 or 1' ) or diag $d->{summary}{text} if $series == 19;
        diag "doctor on $series: $d->{summary}{text}";
    }
    else {
        # 16 and 18 are covered; an instance without mass_mailing (the plain 18 the mailing-less proofs use) still says so first, as information
        if ( ( $k{'profile.mailing'}{detail} // '' ) =~ /^not applicable here: module mass_mailing is not installed/ ) {
            is( $k{'profile.mailing'}{status}, 'info', "doctor on $series without mass_mailing: profile.mailing is information, saying why" );
        }
        else {
            isnt( $k{'profile.mailing'}{status}, 'info', "doctor on $series: the mailing pack is checked" );
        }
    }
}

$cleanup->();
my $left = scalar @{ $odoo->model('ir.attachment')->search( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $partner ] ] ) };
is( $left, 0, 'the attachments this run made are gone' );
diag 'LEFT ' . $series . ': ' . ( join( '; ', @left ) || 'nothing' );
undef $partner;
undef $rA;
done_testing;
