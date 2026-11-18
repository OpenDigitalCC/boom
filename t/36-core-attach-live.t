use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(decode_base64);

# core.attach and core.fetch live, on a disposable Odoo: a PNG and a text
# file are attached to a partner, fetched back and compared by checksum,
# one is replaced, a file over max_bytes is held; then what Odoo's own
# access rules say about an attachment on a record the reader cannot
# read. Gated twice: an ops config with allow_writes = 1, and
# ODOO_OOM_LIVE_ATTACH=1 in the environment.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ATTACH=1 to run the live attach test' if ( $ENV{ODOO_OOM_LIVE_ATTACH} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Core::Attach;
use Odoo::Ops::Core::Fetch;
use Odoo::Transport::Session;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub attach (%p) { Odoo::Ops::Core::Attach->new( ctx => ctx(), params => \%p )->run }
sub fetch (%p) { Odoo::Ops::Core::Fetch->new( ctx => ctx(), params => \%p )->run }
sub apply ($plan) {
    my $dir = tempdir( 'attach-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub journal ($r) { ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub why ($e) { ref $e && $e->isa('Odoo::Error') ? ( $e->fault_category // $e->kind ) . ': ' . $e->message : "$e" }
sub spew ($path, $bytes) { open my $fh, '>:raw', $path or die $!; print {$fh} $bytes; close $fh }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub sha ($b) { Digest::SHA::sha1_hex($b) }

my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'oomA' . substr( time, -7 );
my $dir   = tempdir( 'attach-files-XXXX', DIR => $runs, CLEANUP => 1 );
my $png   = decode_base64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');
spew( "$dir/card-$stamp.png", $png );
spew( "$dir/notes-$stamp.txt", "first version\n" );
spew( "$dir/big-$stamp.bin", 'x' x 3000 );
my $pid = $odoo->model('res.partner')->create( { name => "OOM Attach $stamp", ref => "A-$stamp" } );
my $rec = "ref=A-$stamp";

# --- attach: a PNG and a text file, a too-large file, a missing one ----------------------------------------
my @rows = (
    { model => 'res.partner', record => $rec, file => "$dir/card-$stamp.png" },
    { model => 'res.partner', record => $pid, file => "$dir/notes-$stamp.txt" },
    { model => 'res.partner', record => $rec, file => "$dir/big-$stamp.bin" },
    { model => 'res.partner', record => $rec, file => "$dir/gone-$stamp.pdf" },
    { model => 'res.partner', record => 'ref=NO-SUCH', file => "$dir/notes-$stamp.txt" },
);
my $plan = attach( records => \@rows, max_bytes => 1000 );
is_deeply( $plan->buckets, { attach => 2, 'too-large' => 1, 'file-missing' => 1, 'unknown-record' => 1 }, 'plan: two attachments, three holds' ) or diag explain $plan->buckets;
my $r = apply($plan);
ok( $r->ok, 'attached' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
is( $r->verified, 2, 'both read back' );
my %att = map { $_->{name} => $_ } @{ $odoo->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $pid ] ], [ 'name', 'mimetype', 'file_size', 'checksum', 'type' ] ) };
is( $att{"card-$stamp.png"}{checksum}, sha($png), 'Odoo holds the PNG\'s SHA-1 as its checksum' );
is( $att{"card-$stamp.png"}{mimetype}, 'image/png', 'PNG typed' );
is( $att{"notes-$stamp.txt"}{file_size}, length "first version\n", 'text size' );
like( $att{"notes-$stamp.txt"}{mimetype}, qr{^text/plain}, 'text typed' );
my ($done) = grep { $_->{handler} && $_->{handler} eq 'core.attach' } @{ journal($r) };
is( $done->{returned}{checksum}, sha($png), 'the journal holds the checksum' ) if $done;

# --- fetch them back ----------------------------------------------------------------------------------------------
my $out = "$dir/out";
my $rep = fetch( model => 'res.partner', record => $rec, dir => $out );
is( $rep->{count}, 2, 'two fetched' );
for my $row ( @{ $rep->{rows} } ) {
    ok( $row->{checksum_ok}, "$row->{name}: written content matches Odoo's checksum" );
    is( sprintf( '%04o', ( stat $row->{path} )[2] & 07777 ), '0600', "$row->{name}: mode 0600" );
}
is( sha( slurp("$out/card-$stamp.png") ), sha($png), 'the PNG comes back byte for byte' );
is( slurp("$out/notes-$stamp.txt"), "first version\n", 'and the text' );
is( fetch( attachment => $att{"card-$stamp.png"}{id}, dir => "$dir/out-id" )->{rows}[0]{name}, "card-$stamp.png", 'by attachment id' );
is( fetch( model => 'res.partner', record => $rec, name => "notes-$stamp.txt", dir => "$dir/out-name" )->{count}, 1, 'by name' );

# --- re-run, exists, replace ------------------------------------------------------------------------------------------
is_deeply( attach( records => [ @rows[ 0, 1 ] ] )->buckets, { unchanged => 2 }, 're-run attaches nothing twice' );
spew( "$dir/notes-$stamp.txt", "second version, longer\n" );
is_deeply( attach( records => [ $rows[1] ] )->buckets, { exists => 1 }, 'changed content, same name: held exists' );
$plan = attach( records => [ { %{ $rows[1] }, replace => 'true' } ] );
is_deeply( $plan->buckets, { attach => 1, replaced => 1 }, 'replace: the new one and the removal' );
my $old = ( grep { $_->{action} eq 'unlink' } @{ $plan->changes } )[0];
is( $old->{before}{checksum}, sha("first version\n"), 'the removal carries the old checksum as its before-image' );
$r = apply($plan);
ok( $r->ok, 'replaced' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
my $now = $odoo->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'res.partner' ], [ 'res_id', '=', $pid ], [ 'name', '=', "notes-$stamp.txt" ] ], ['checksum'] );
is( scalar @$now, 1, 'one notes file left' );
is( $now->[0]{checksum}, sha("second version, longer\n"), 'with the new content' );

# a file that changes between plan and apply
$plan = attach( records => [ { %{ $rows[1] }, name => "late-$stamp.txt" } ] );
spew( "$dir/notes-$stamp.txt", "changed after planning\n" );
$r = apply($plan);
ok( !$r->ok, 'apply refuses a file that changed since the plan' );
like( ( grep { $_->{error} } @{ journal($r) } )[0]{error}{message}, qr/no longer has the checksum/, 'and says so' );
is( scalar @{ $odoo->model('ir.attachment')->search_read( [ [ 'name', '=', "late-$stamp.txt" ] ], ['id'] ) }, 0, 'nothing was created' );

# --- access: what Odoo's own rules say about an attachment on a record the reader cannot read ---------------------------------
my ( $lead_id, $lead_att );
if ( eval { $odoo->model('crm.lead')->fields; 1 } ) {
    $lead_id  = $odoo->model('crm.lead')->create( { name => "OOM Attach lead $stamp" } );
    $lead_att = $odoo->model('ir.attachment')->create( { name => "lead-$stamp.txt", datas => 'bGVhZCBzZWNyZXQK', res_model => 'crm.lead', res_id => $lead_id } );
}
my $login = "$stamp-reader\@oom.example";
my $pw    = "Pw-$stamp";
my $partner_att = $att{"card-$stamp.png"}{id};
my $gu = $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'group_user' ] ], ['res_id'] )->[0]{res_id};
my $gfield = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
# only the internal-user group: a new user otherwise gets the template user's groups (on 16 the demo template holds Sales, Inventory, ...)
my $uid = $odoo->model('res.users')->create( { login => $login, name => "OOM Reader $stamp", password => $pw, $gfield => [ [ 6, 0, [$gu] ] ] },
    context => { no_reset_password => JSON::PP::true } );
my $reader = Odoo::Client->new( %http, db => $cfg->get('db'), login => $login, password => $pw, retries => [0] );
is( $reader->uid, $uid, 'an internal user holding only the internal-user group' );
{
    my $row = $reader->model('ir.attachment')->read_one( $partner_att, [ 'name', 'checksum' ] );
    is( $row->{checksum}, sha($png), 'the reader reads an attachment on a partner (readable by internal users)' );
}
SKIP: {
    skip "crm.lead not installed", 3 if !$lead_att;
    my $e = caught { $reader->model('ir.attachment')->read_one( $lead_att, [ 'name', 'datas' ] ) };
    ok( $e, 'read of the lead attachment is refused: ' . ( $e ? why($e) : 'NOT REFUSED' ) );
    my $s = caught { $reader->model('ir.attachment')->search_read( [ [ 'id', '=', $lead_att ] ], ['name'] ) };
    my $found = $s ? undef : $reader->model('ir.attachment')->search_read( [ [ 'id', '=', $lead_att ] ], ['name'] );
    ok( $s || !@$found, 'a search does not show it: ' . ( $s ? 'refused (' . why($s) . ')' : ( $found && @$found ? 'FOUND' : 'empty' ) ) );
    # core.fetch as the reader: the refusal is Odoo's
    my $rctx = Odoo::Ops::Context->new( config => Odoo::Ops::Config->new( url => $cfg->get('url'), db => $cfg->get('db'), login => $login, ssl_ca_file => $cfg->get('ssl_ca_file'), runs_dir => $runs ),
        credential => { login => $login, api_key => $pw } );
    my $fe = caught { Odoo::Ops::Core::Fetch->new( ctx => $rctx, params => { attachment => $lead_att, dir => "$dir/out-reader" } )->run };
    ok( $fe && ref $fe && $fe->isa('Odoo::Error'), 'core.fetch as the reader is refused by Odoo: ' . ( $fe ? why($fe) : 'NOT REFUSED' ) );
    ok( !-e "$dir/out-reader/lead-$stamp.txt", 'and nothing was written' );
}

# --- the binary path: /web/content with a web session ---------------------------------------------------------------------------
{
    my $t = Odoo::Transport::Session->new(%http);
    $t->authenticate( $cfg->get('db'), $login, $pw );
    my $get = sub ($id) {
        my $res = $t->http->get( $cfg->get('url') . "/web/content/$id?download=true", { headers => { cookie => 'session_id=' . $t->session_id } } );
        return $res;
    };
    my $res = $get->($partner_att);
    is( $res->{status}, 200, '/web/content/<id> answers 200 for a readable attachment' );
    is( sha( $res->{content} ), sha($png), 'with the same bytes' );
    if ($lead_att) {
        $res = $get->($lead_att);
        diag "/web/content for the attachment on a record the reader cannot read: HTTP $res->{status}";
        # Odoo's own route, not something OOM reads: oomhr18 (which holds website and the DMS family) serves the bytes to
        # a reader the RPC refuses, so the test says what it saw there
        SKIP: {
            skip "this instance's /web/content serves an attachment on a record the reader cannot read (HTTP 200; the RPC read was refused above)", 1
                if $res->{status} == 200;
            isnt( $res->{status}, 200, 'refused over the binary route too' );
        }
    }
    $t->destroy;
}

$odoo->model('res.users')->write( $uid, { active => JSON::PP::false } );
done_testing;
