use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(decode_base64 encode_base64);
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Test::DiscussFixture;
use Odoo::Test::Oomd qw(oomd_world oomd_start oomd_stop slurp spew);
use Odoo::Ops;
use Odoo::Ops::Blob;
use Odoo::Ops::Client::Daemon;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::File;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Service;

# docs/specs/file-1.md: a file parameter type. Bytes reach an operation with no path on the host; the plan, the
# journal, the audit and every output hold the name, size, digest and type only.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $audit = "$tmp/audit.jsonl";
my $reg   = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub tree_text ($dir) {
    # every byte under a directory, to look for what must not be there
    my $all = '';
    for my $f ( glob("$dir/*"), glob("$dir/*/*"), glob("$dir/*/*/*") ) { next if !-f $f; next if $f =~ m{/blobs/}; $all .= slurp($f) // '' }
    return $all;
}

# a 35 KB JPEG-looking file: the magic bytes and binary filler that holds no text, and every byte value
my $jpeg = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00" . join( '', map { chr( ( $_ * 31 + 7 ) % 256 ) } 1 .. 35_000 );
my $b64  = encode_base64( $jpeg, '' );
my $mark = substr( $b64, 2000, 48 );
my $sha  = Digest::SHA::sha256_hex($jpeg);
my $sha1 = Digest::SHA::sha1_hex($jpeg);

# ---- the type: checks, sniffing, the slim form, the wire --------------------------------------------------------------
{
    my $ok = Odoo::Ops::File->check( 'op', 'file', { name => 'receipt.jpg', bytes => $jpeg }, { max_bytes => 100_000 } );
    is_deeply( [ @$ok{qw(name mimetype)} ], [ 'receipt.jpg', 'image/jpeg' ], 'the type is read from the first bytes when absent' );
    is( Odoo::Ops::File->check( 'op', 'file', { name => 'a', bytes => 'x', mimetype => 'text/x-note' } )->{mimetype}, 'text/x-note', 'a given type wins' );
    is_deeply(
        [ map { Odoo::Ops::File->sniff($_) } "\x89PNG\r\n\x1a\nrest", "GIF89a....", "GIF87a....", "RIFF\x01\x02\x03\x04WEBPVP8 ", "%PDF-1.7\n", "plain", "" ],
        [ qw(image/png image/gif image/gif image/webp application/pdf application/octet-stream application/octet-stream) ],
        'PNG, GIF, WebP and PDF are sniffed; anything else is octet-stream'
    );
    my $slim = Odoo::Ops::File->slim($ok);
    is_deeply( $slim, { name => 'receipt.jpg', bytes => length $jpeg, sha256 => $sha, mimetype => 'image/jpeg' }, 'slim: name, size, digest, type' );
    unlike( JSON::PP->new->encode($slim), qr/\Q$mark\E/, 'and no content' );

    my $e = caught { Odoo::Ops::File->check( 'op', 'file', { name => 'a', bytes => 'x' x 11 }, { max_bytes => 10 } ) };
    is( $e && $e->kind, 'refused', 'over max_bytes is refused' );
    is( $e && $e->code, 'too-large', '... as too-large' );
    like( $e && $e->message, qr/11 bytes; the limit is 10/, '... naming the size and the cap' );
    for my $case ( [ 'a slash', 'a/b.jpg' ], [ 'a backslash', 'a\\b.jpg' ], [ 'a NUL', "a\0b" ], [ 'empty', '' ], [ 'dot dot', '..' ], [ 'over 255 bytes', 'n' x 256 ] ) {
        $e = caught { Odoo::Ops::File->check( 'op', 'file', { name => $case->[1], bytes => 'x' } ) };
        is( $e && $e->kind, 'usage', "a name that is $case->[0] is refused" );
        like( $e && $e->message, qr/file name/, '... as a file name' );
    }
    ok( !caught { Odoo::Ops::File->check( 'op', 'file', { name => 'n' x 255, bytes => 'x' } ) }, '255 bytes is a plain name' );
    $e = caught { Odoo::Ops::File->check( 'op', 'file', { name => 'a' } ) };
    like( $e && $e->message, qr/no bytes/, 'no bytes is refused' );
    $e = caught { Odoo::Ops::File->check( 'op', 'file', { name => 'a', bytes => '' } ) };
    like( $e && $e->message, qr/no bytes/, 'empty bytes too' );
    $e = caught { Odoo::Ops::File->check( 'op', 'file', '/etc/passwd' ) };
    is( $e && $e->kind, 'usage', 'a text value (what --set gives) is refused' );
    like( $e && $e->fix, qr/--file file=PATH/, '... and the fix names --file' );

    my $wire = Odoo::Ops::File->to_wire( { params => { file => $ok, n => 3 } } );
    is( $wire->{params}{file}{base64}, $b64, 'on the wire the bytes are base64' );
    ok( !exists $wire->{params}{file}{bytes}, '... under the name base64' );
    like( JSON::PP->new->encode($wire), qr/"base64"/, '... which is JSON safe' );
    my $back = Odoo::Ops::File->from_wire( JSON::PP->new->decode( JSON::PP->new->encode($wire) ) );
    is( $back->{params}{file}{bytes}, $jpeg, 'and back byte for byte' );
    is( $back->{params}{n}, 3, 'other values are untouched' );
    my $all = join '', map { chr } 0 .. 255;
    is( Odoo::Ops::File->from_wire( JSON::PP->new->decode( JSON::PP->new->encode( Odoo::Ops::File->to_wire( { name => 'all', bytes => $all } ) ) ) )->{bytes}, $all, 'all 256 byte values survive' );
}

# ---- core.attach with a file ------------------------------------------------------------------------------------------
my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.partner'   => { id => { type => 'integer', store => 1 }, ref => $c->(), name => { %{ $c->() }, required => 1 }, image_1920 => { type => 'binary', store => 1 }, display_name => $c->() },
    'ir.attachment' => { name => $c->(), datas => { type => 'binary', store => 1 }, res_model => $c->(), res_id => { type => 'integer' }, mimetype => $c->(),
        file_size => { type => 'integer' }, checksum => $c->(), type => $c->() },
);
sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => { 'res.partner' => [ { id => 1, ref => 'C001', name => 'ACME', display_name => 'ACME' } ], 'ir.attachment' => [] } );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", audit_log => $audit, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my $stamp = 0;
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
# the plan saved in a run folder, as oom-ops run leaves it, then applied from the file
sub saved ($plan) {
    my $dir = sprintf '%s/runs/20261018%05d-%s', $tmp, ++$stamp, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan );
    return $dir;
}
sub apply_saved ($fake, $dir) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), Odoo::Ops::Plan->load("$dir/plan.json"), dir => $dir ) }
sub atts ($fake) { map { $fake->record( 'ir.attachment', $_ ) } @{ $fake->all_ids('ir.attachment') } }

{
    my $fake = make_fake();
    my $file = { name => 'receipt.jpg', bytes => $jpeg };
    my $plan = run_op( $fake, 'core.attach', model => 'res.partner', record => 'ref=C001', file => $file );
    is_deeply( $plan->buckets, { attach => 1 }, 'a file given as bytes is planned as an attachment' );
    my ($ch) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    is( $ch->{vals}{name}, 'receipt.jpg', 'named for the file' );
    is( $ch->{vals}{mimetype}, 'image/jpeg', 'typed from its bytes' );
    ok( Odoo::Ops::Blob->is_ref( $ch->{vals}{datas} ), 'the change holds a blob reference' );
    is( $ch->{sha256}, $sha, 'and the file digest' );
    my $params = $plan->to_hash->{params};
    is_deeply( $params->{file}, { name => 'receipt.jpg', bytes => length $jpeg, sha256 => $sha, mimetype => 'image/jpeg' }, 'the plan\'s param shows name, size, digest, type only' );
    my $json = Odoo::Ops::json()->encode( $plan->to_hash );
    unlike( $json, qr/\Q$mark\E/, 'no bytes in the plan' );
    is( index( $json, substr( $jpeg, 100, 20 ) ), -1, '... nor the raw bytes' );
    my $dir = saved($plan);
    my ($blob) = @{ Odoo::Ops::Blob->list($dir) };
    is( $blob->{bytes}, length $b64, 'the bytes are held once in blobs/' );
    is( sprintf( '%04o', ( stat "$dir/blobs/" . substr( $blob->{blob}, 7 ) )[2] & 07777 ), '0600', '... mode 0600' );
    unlike( slurp("$dir/plan.json"), qr/\Q$mark\E/, 'plan.json holds none' );
    my $r = apply_saved( $fake, $dir );
    ok( $r->ok, 'applied' );
    my ($att) = atts($fake);
    is( decode_base64( $att->{datas} ), $jpeg, 'the attachment holds the bytes, byte for byte' );
    is( $att->{res_id}, 1, '... on the partner' );
    is( $att->{checksum}, $sha1, '... with the checksum Odoo computes' );
    unlike( tree_text($dir), qr/\Q$mark\E/, 'no bytes in the run folder outside blobs/ (plan, journal, result)' );
    like( slurp("$dir/journal.jsonl"), qr/"blob":"sha256:/, 'the journal carries a reference' );
    unlike( slurp($audit) // '', qr/\Q$mark\E/, 'no bytes in the audit' );

    # a repeat of the same file is unchanged
    my $again = run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => $file );
    is_deeply( $again->buckets, { unchanged => 1 }, 'the same file again is unchanged' );

    # another name and replace
    my $rp = run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => { name => 'receipt.jpg', bytes => $jpeg . 'X' }, replace => 1 );
    is_deeply( $rp->buckets, { attach => 1, replaced => 1 }, 'replace swaps a file of that name' );
    my $named = run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => $file, name => 'copy.jpg', mimetype => 'image/x-custom' );
    is( ( grep { $_->{action} eq 'custom' } @{ $named->changes } )[0]{vals}{name}, 'copy.jpg', 'name overrides the file name' );
    is( ( grep { $_->{action} eq 'custom' } @{ $named->changes } )[0]{vals}{mimetype}, 'image/x-custom', 'and mimetype' );

    # exactly one of records, rows, file
    my $e = caught { run_op( $fake, 'core.attach', model => 'res.partner', record => 1 ) };
    like( $e && $e->message, qr/exactly one of records, rows, file/, 'none of the three is refused' );
    $e = caught { run_op( $fake, 'core.attach', file => $file, records => [] ) };
    like( $e && $e->message, qr/exactly one of records, rows, file \(got records file\)/, 'two of them are refused' );
    $e = caught { run_op( $fake, 'core.attach', file => $file ) };
    like( $e && $e->message, qr/file needs model/, 'a file needs its record' );
    $e = caught { run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => '/tmp/x.jpg' ) };
    is( $e && $e->kind, 'usage', 'a path given as the file is refused' );
    like( $e && $e->fix, qr/--file file=PATH/, '... with the fix' );
    $e = caught { run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => { name => 'big', bytes => 'x' x 20 }, max_bytes => 10 ) };
    ok( !$e, 'max_bytes (the rows cap) is not the type\'s cap' ) or diag $e;
    my $big = run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => { name => 'big', bytes => 'x' x 20 }, max_bytes => 10 );
    is_deeply( $big->buckets, { 'too-large' => 1 }, 'but it holds the file as too-large' );

    # a file value inside records
    my $rec = run_op( $fake, 'core.attach', records => [ { model => 'res.partner', record => 1, file => { name => 'row.jpg', bytes => $jpeg } } ] );
    is_deeply( $rec->buckets, { attach => 1 }, 'a row of records may hold a file value' );
    my $rj = Odoo::Ops::json()->encode( $rec->to_hash );
    unlike( $rj, qr/\Q$mark\E/, '... and the plan holds no bytes' );
}

# a changed or a missing blob refuses the apply before anything is sent
{
    for my $case ( [ 'changed', sub ($f) { spew( $f, 'not the receipt' ) } ], [ 'missing', sub ($f) { unlink $f } ] ) {
        my $fake = make_fake();
        my $plan = run_op( $fake, 'core.attach', model => 'res.partner', record => 1, file => { name => 'r.jpg', bytes => $jpeg } );
        my $dir  = saved($plan);
        my ($blob) = @{ Odoo::Ops::Blob->list($dir) };
        $case->[1]->( "$dir/blobs/" . substr( $blob->{blob}, 7 ) );
        my $e = caught { apply_saved( $fake, $dir ) };
        is( $e && $e->code, 'blob', "a $case->[0] blob is refused/blob" );
        unlike( $e ? $e->message : '', qr/\Q$mark\E/, '... never saying the content' );
        is( scalar @{ $fake->all_ids('ir.attachment') }, 0, '... and nothing was made' );
    }
}

# crm.attach: the pack's attach takes the file too (offline check of the plan; the pack is covered by t/36)
{
    my $e = caught { $reg->class_for('crm.attach')->check_params( { file => 'x' } ) };
    is( $e && $e->kind, 'usage', 'crm.attach refuses a text file too' );
    my $ok = $reg->class_for('crm.attach')->check_params( { file => { name => 'a.png', bytes => "\x89PNG\r\n\x1a\nz" } } );
    is( $ok->{file}{mimetype}, 'image/png', 'crm.attach takes file as a file value' );
}

# ---- core.make and core.set with a binary field ----------------------------------------------------------------------
{
    my $fake = make_fake();
    my $plan = run_op( $fake, 'core.make', model => 'res.partner', 'set.name' => 'With photo', 'set.image_1920' => { name => 'p.jpg', bytes => $jpeg } );
    my ($ch) = @{ $plan->changes };
    ok( Odoo::Ops::Blob->is_ref( $ch->{vals}{image_1920} ), 'a binary field is a blob reference in the plan' );
    is_deeply( $ch->{readback}, ['name'], 'the read-back leaves the file out' );
    like( $ch->{line}, qr/image_1920 p\.jpg \(\d+ bytes, sha256 $sha, image\/jpeg\)/, 'the line shows name, size, digest, type' );
    unlike( Odoo::Ops::json()->encode( $plan->to_hash ), qr/\Q$mark\E/, 'no bytes in the plan' );
    my $dir = saved($plan);
    my $r = apply_saved( $fake, $dir );
    ok( $r->ok, 'applied' );
    my ($id) = @{ $fake->all_ids('res.partner') }[-1];
    is( decode_base64( $fake->record( 'res.partner', $id )->{image_1920} ), $jpeg, 'the record holds the bytes' );
    unlike( tree_text($dir), qr/\Q$mark\E/, 'no bytes in the journal or result' );

    my $e = caught { run_op( $fake, 'core.make', model => 'res.partner', 'set.name' => 'x', 'set.image_1920' => 'text' ) };
    like( $e && $e->message, qr/binary field; give it a file/, 'text for a binary field is refused' );
    like( $e && $e->fix, qr/--file set\.image_1920=PATH/, '... with the fix' );
    $e = caught { run_op( $fake, 'core.make', model => 'res.partner', 'set.name' => { name => 'n', bytes => 'x' } ) };
    like( $e && $e->message, qr/a file is for a binary field/, 'a file for a char field is refused' );

    # core.set
    my $sp = run_op( $fake, 'core.set', model => 'res.partner', id => 1, 'set.name' => 'ACME 2', 'set.image_1920' => { name => 'p.jpg', bytes => $jpeg } );
    is_deeply( $sp->buckets, { set => 2 }, 'core.set: the other fields and the file are two changes' );
    is( scalar( grep { $_->{support} } @{ $sp->changes } ), 1, '... the file counted as support, so the record counts once' );
    my @cu = grep { $_->{action} eq 'custom' } @{ $sp->changes };
    is_deeply( $cu[0]{calls}, [ [ 'res.partner', 'write' ], [ 'res.partner', 'read' ] ], 'the custom change declares its calls' );
    unlike( Odoo::Ops::json()->encode( $sp->to_hash ), qr/\Q$mark\E/, 'no bytes in the plan' );
    my $sdir = saved($sp);
    my $sr = apply_saved( $fake, $sdir );
    ok( $sr->ok, 'applied' );
    is( decode_base64( $fake->record( 'res.partner', 1 )->{image_1920} ), $jpeg, 'the field holds the bytes' );
    is( $fake->record( 'res.partner', 1 )->{name}, 'ACME 2', 'and the other field' );
    unlike( tree_text($sdir), qr/\Q$mark\E/, 'no bytes in the journal' );
    like( slurp("$sdir/journal.jsonl"), qr/"sha256":"$sha"/, 'the journal holds the digest' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$sdir/journal.jsonl" );
    is_deeply( $rev->buckets, { 'undo-write' => 1, irreversible => 1 }, 'revert restores the other field and holds the file' );
    like( ( grep { $_->{action} eq 'hold' } @{ $rev->changes } )[0]{reason}, qr/keeps no copy of the content it replaced/, '... saying why' );
}

# ---- discuss.post with files --------------------------------------------------------------------------------------------
{
    my $fake = Odoo::Test::DiscussFixture->new;
    my $dctx = sub (%conf) { Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'ann', runs_dir => "$tmp/runs", audit_log => $audit, %conf ),
        credential => $fake->credential('ann'), transport => $fake, retries => [0] ) };
    my $plan = $reg->class_for('discuss.post')->new( ctx => $dctx->(), params => { channel => 1, body => 'photo', files => [ { name => 'site.jpg', bytes => $jpeg } ] } )->run;
    my ($ch) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    is( $ch->{vals}{files}[0]{name}, 'site.jpg', 'the file is planned by name' );
    ok( Odoo::Ops::Blob->is_ref( $ch->{vals}{files}[0]{datas} ), '... with its bytes as a blob reference' );
    like( $ch->{line}, qr/1 file \(site\.jpg\)/, 'the line names it' );
    unlike( Odoo::Ops::json()->encode( $plan->to_hash ), qr/\Q$mark\E/, 'no bytes in the plan' );
    my $dir = saved($plan);
    my $before = scalar @{ $fake->all_ids('ir.attachment') };
    my $r = Odoo::Ops::Runner->apply( $dctx->( allow_writes => 1, approval => 'none' ), Odoo::Ops::Plan->load("$dir/plan.json"), dir => $dir );
    ok( $r->ok, 'applied' );
    my $new = $fake->record( 'ir.attachment', $fake->all_ids('ir.attachment')->[-1] );
    is( scalar @{ $fake->all_ids('ir.attachment') }, $before + 1, 'one attachment was made' );
    is( decode_base64( $new->{datas} ), $jpeg, 'holding the bytes' );
    unlike( tree_text($dir), qr/\Q$mark\E/, 'no bytes in the journal or result' );
    my $e = caught { $reg->class_for('discuss.post')->new( ctx => $dctx->(), params => { channel => 1, files => [ map { { name => "f$_", bytes => 'x' } } 1 .. 11 ] } ) };
    like( $e && $e->message, qr/at most 10/, 'more than 10 files is refused' );
    $e = caught { $reg->class_for('discuss.post')->new( ctx => $dctx->(), params => { channel => 1, body => 'x', files => '/etc/passwd' } ) };
    is( $e && $e->kind, 'usage', 'a path for files is refused' );
    my $held = $reg->class_for('discuss.post')->new( ctx => $dctx->(), params => { channel => 1, files => [ { name => 'a', bytes => 'x' x 50 } ], max_bytes => 40 } )->run;
    is_deeply( $held->buckets, { 'too-large' => 1 }, 'max_bytes holds a larger file' );
}

# ---- the service: the idem digest counts a file by its digest, and the output holds no bytes -------------------------
{
    my $fake = make_fake();
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", audit_log => $audit );
    my $d1 = Odoo::Ops::Runs->request_digest( 'core.attach', { file => { name => 'a.jpg', bytes => $jpeg } } );
    my $d2 = Odoo::Ops::Runs->request_digest( 'core.attach', { file => { name => 'a.jpg', bytes => $jpeg } } );
    my $d3 = Odoo::Ops::Runs->request_digest( 'core.attach', { file => { name => 'a.jpg', bytes => $jpeg . 'z' } } );
    is( $d1, $d2, 'the same file is the same request' );
    isnt( $d1, $d3, 'another file is another request' );
    my $e = caught { $reg->class_for('core.attach')->check_params( { file => { name => 'a', bytes => 'zz' }, bogus => 1 } ) };
    unlike( $e ? "$e" : '', qr/zz/, 'an error never holds the bytes' );
}

# ---- the daemon wire ----------------------------------------------------------------------------------------------------------
{
    my $w = oomd_world( audit => 1 );
    local %ENV = ( %ENV, %{ $w->{env} } );
    oomd_start( $w, name => 'fl', extra => "workers = 1\n" );
    like( $w->{ready}{fl}, qr/\Aoomd fl ready /, 'oomd is up' );
    my $c = Odoo::Ops::Client::Daemon->new( name => 'fl', config => $w->{ops_conf} );
    my $r = $c->run( 'test.file', { file => { name => 'receipt.jpg', bytes => $jpeg }, files => [ { name => 'a.bin', bytes => join( '', map { chr } 0 .. 255 ) } ] } );
    is( $r->{via}, 'daemon', 'through the daemon' );
    is_deeply( $r->{report}{rows}[0], { name => 'receipt.jpg', bytes => length $jpeg, mimetype => 'image/jpeg', seen => $sha }, 'the operation saw the bytes whole (digest)' );
    is( $r->{report}{rows}[1]{seen}, Digest::SHA::sha256_hex( join '', map { chr } 0 .. 255 ), 'every byte value, byte for byte' );
    my $e = caught { $c->run( 'test.file', { file => { name => 'big', bytes => 'x' x 100_001 } } ) };
    is( $e && $e->code, 'too-large', 'the daemon refuses an oversize file as the library does' );
    like( "$e", qr/100001 bytes; the limit is 100000/, '... naming size and cap' );
    $e = caught { $c->run( 'test.file', { file => 'text' } ) };
    is( $e && $e->kind, 'usage', 'and a text file' );
    my $lc = Odoo::Ops::Client::Daemon->new( name => 'fl2', config => $w->{ops_conf} );
    my $lr = $lc->run( 'test.file', { file => { name => 'receipt.jpg', bytes => $jpeg } } );
    is( $lr->{via}, 'in-process', 'with no daemon the same call runs in-process' );
    is( $lr->{report}{rows}[0]{seen}, $sha, '... and sees the same bytes' );
    # the command line: --file name=PATH is the operator's own file; --set is refused for a file parameter
    my $path = "$w->{dir}/shot.jpg";
    spew( $path, $jpeg );
    for my $via ( [], [ '--daemon', 'fl' ] ) {
        my $tag = @$via ? 'through the daemon' : 'in process';
        my $out = qx($^X bin/oom-ops @$via run test.file --conf $w->{ops_conf} --file file=$path --json 2>&1);
        is( $? >> 8, 0, "--file runs ($tag)" );
        like( $out, qr/"name"\s*:\s*"shot\.jpg"/, '... the name is the path\'s base name' );
        like( $out, qr/"seen"\s*:\s*"$sha"/, '... the operation saw the bytes whole' );
        like( $out, qr/"mimetype"\s*:\s*"image\/jpeg"/, '... the type was read from the bytes' );
        unlike( $out, qr/\Q$mark\E/, '... and the output holds no bytes' );
        $out = qx($^X bin/oom-ops @$via run test.file --conf $w->{ops_conf} --set file=$path 2>&1);
        isnt( $? >> 8, 0, "--set for a file parameter is refused ($tag)" );
        like( $out, qr/parameter 'file' is a file, not a text value/, '... saying so' );
        like( $out, qr/--file file=PATH/, '... with the fix' );
        $out = qx($^X bin/oom-ops @$via run test.file --conf $w->{ops_conf} --file file=$w->{dir}/nope.jpg 2>&1);
        like( $out, qr/cannot read .*nope\.jpg: no such file/, "a missing file is named ($tag)" );
    }
    oomd_stop( $w, 'fl' );
    my $logs = join '', map { slurp($_) // '' } glob("$w->{dir}/xdg/*/*"), glob("$w->{dir}/xdg/*/*/*"), glob("$w->{dir}/*.stderr"), "$w->{dir}/audit.jsonl", glob("$w->{dir}/runs/*/*");
    unlike( $logs, qr/\Q$mark\E/, 'no bytes in the daemon log, stderr, audit or run folders' );
}

done_testing;
