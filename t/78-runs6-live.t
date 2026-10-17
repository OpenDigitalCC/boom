use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Path qw(remove_tree);
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(decode_base64 encode_base64);
use lib 't/lib';

# docs/specs/runs-6.md live, on a disposable Odoo: a stamped 200 KiB file attached with core.attach (the plan holds
# the path and checksum, never the bytes) and created as an attachment through core.import (the plan holds a blob
# reference, the bytes read back equal, the revert is a delete), and an idempotent core.make run twice with one key
# that gives one record. Everything is stamped rn6-1018 and removed. Gated: an ops config with allow_writes = 1 and
# ODOO_OOM_LIVE_RUNS6=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNS6=1 to run the live test of runs-6' if ( $ENV{ODOO_OOM_LIVE_RUNS6} // '' ) ne '1';

use Odoo::Test::Oomd qw(oomd_live_world);
use Odoo::Ops::Blob;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Service;

my $world = oomd_live_world($conf_path);
my $cfg   = Odoo::Ops::Config->load( $world->{ops_conf} );
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir');
my $svc  = Odoo::Ops::Service->new( config => $cfg );

sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ($path, $bytes) { open my $fh, '>:raw', $path or die $!; print {$fh} $bytes; close $fh }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $ctx    = Odoo::Ops::Context->new( config => $cfg );
my $client = $ctx->client;
my $guard  = $ctx->guard;
my %SC     = map { $_ => [qw(create read write unlink search search_read)] } qw(res.partner ir.attachment);
sub S :prototype(&) ($code) { return $guard->with_scope( {%SC}, 'rn6.live', $code ) }
sub create_ ($m, $v) { S { $client->model($m)->create($v) } }
sub search_ ($m, $d) { S { $client->model($m)->search($d) } }
sub read_ ($m, $ids, $f) { S { $client->model($m)->read($ids, $f) } }
sub unlink_ ($m, $ids) { S { $client->model($m)->unlink($ids) } }
my $series = $client->server_series;
ok( $client->uid, "signed in on Odoo $series" );

my $stamp = 'rn6-1018';
my $tag   = "$stamp-$$-" . substr( time, -5 );
my ( @partners, @attachments );
END {
    # leave nothing behind: the stamped records, then the private runs folder
    if ($client) {
        for my $m ( [ 'ir.attachment', \@attachments ], [ 'res.partner', \@partners ] ) {
            my @ids = grep { defined } @{ $m->[1] };
            eval { unlink_( $m->[0], \@ids ) } if @ids;
        }
        my $left = eval { search_( 'ir.attachment', [ [ 'name', 'like', $stamp ] ] ) } // [];
        eval { unlink_( 'ir.attachment', $left ) } if @$left;
        my $pl = eval { search_( 'res.partner', [ [ 'name', 'like', $stamp ] ] ) } // [];
        eval { unlink_( 'res.partner', $pl ) } if @$pl;
    }
    remove_tree( $world->{dir} ) if $world && $world->{dir};
}

# a file of 200 KiB, not text
my $bytes = join '', map { chr( ( $_ * 7 + 3 ) % 256 ) } 1 .. 200 * 1024;
my $b64   = encode_base64( $bytes, '' );
my $sha1  = Digest::SHA::sha1_hex($bytes);
my $mark  = substr( $b64, 5000, 48 );
my $files = tempdir( CLEANUP => 1 );
spew( "$files/$tag.bin", $bytes );

my $pid = create_( 'res.partner', { name => "$tag holder" } );
push @partners, $pid;

sub plan_of ($op, $params, %o) { my $r = $svc->execute( { op => $op, phase => 'run', params => $params, %o } ); return $r }
sub approve_apply ($res, %o) {
    $svc->execute( { phase => 'approve', plan => $res->{path}, %o } );
    return $svc->execute( { phase => 'apply', plan => $res->{path}, %o } );
}
sub datas_of ($id) { my ($row) = @{ read_( 'ir.attachment', [$id], ['datas'] ) }; return decode_base64( $row->{datas} // '' ) }

# --- core.attach: the plan holds a path and a checksum, no bytes ------------------------------------------------
{
    my $p = plan_of( 'core.attach', { records => [ { model => 'res.partner', record => $pid, file => "$files/$tag.bin", name => "$tag-attach.bin" } ] } );
    is( $p->{kind}, 'plan', 'core.attach plans the 200 KiB file' );
    my $size = -s $p->{path};
    cmp_ok( $size, '<', 4000, "plan.json is $size bytes for a file of " . length($bytes) );
    unlike( slurp( $p->{path} ), qr/\Q$mark\E/, 'the plan holds no content' );
    diag "core.attach plan.json: $size bytes";
    my $r = approve_apply($p);
    ok( $r->{result}->ok, 'attached' );
    my ($id) = @{ $r->{result}->created->{'ir.attachment'} // [] };
    my $found = search_( 'ir.attachment', [ [ 'name', '=', "$tag-attach.bin" ], [ 'res_id', '=', $pid ] ] );
    push @attachments, @$found;
    is( scalar @$found, 1, 'one attachment made' );
    ok( datas_of( $found->[0] ) eq $bytes, 'its bytes read back equal' );
}

# --- an attachment created with its bytes in the plan: a blob reference ------------------------------------------
{
    my $row = { name => "$tag-blob.bin", datas => $b64, mimetype => 'application/octet-stream' };
    my $p = plan_of( 'core.import', { model => 'ir.attachment', key => 'name', records => [$row] } );
    is( $p->{kind}, 'plan', 'core.import plans the attachment with its bytes' );
    my $dir = $p->{path} =~ s{/plan\.json\z}{}r;
    my $size = -s $p->{path};
    cmp_ok( $size, '<', 6000, "plan.json is $size bytes for a value of " . length($b64) );
    diag "core.import plan.json: $size bytes (the value is " . length($b64) . " characters)";
    unlike( slurp( $p->{path} ), qr/\Q$mark\E/, 'the plan holds no content' );
    like( slurp( $p->{path} ), qr/"blob" : "sha256:[0-9a-f]{64}"/, 'it holds a blob reference' );
    my ($blob) = @{ Odoo::Ops::Blob->list($dir) };
    is( $blob->{bytes}, length $b64, 'the blob is the value, once' );
    my $r = approve_apply($p);
    ok( $r->{result}->ok, 'applied' ) or diag explain $r->{result}->to_hash;
    my ($id) = @{ $r->{result}->created->{'ir.attachment'} // [] };
    push @attachments, $id if $id;
    ok( $id, 'the attachment is made' );
    ok( datas_of($id) eq $bytes, 'the bytes read back equal what was planned' );
    my $j = slurp( $r->{result}->to_hash->{journal} );
    unlike( $j, qr/\Q$mark\E/, 'the journal holds no content' );
    for my $f (qw(run.json audit.jsonl result.json)) {
        next if !-e "$dir/$f";
        unlike( slurp("$dir/$f"), qr/\Q$mark\E/, "$f holds no content" );
    }
    my $rec = $svc->execute( { phase => 'run', op => 'core.get', params => { model => 'res.partner', id => $pid } } ) if 0;

    # a blob that changed is refused before anything is sent
    my $row2 = { name => "$tag-blob2.bin", datas => encode_base64( 'two' x 40_000, '' ) };
    my $p2 = plan_of( 'core.import', { model => 'ir.attachment', key => 'name', records => [$row2] } );
    my $d2 = $p2->{path} =~ s{/plan\.json\z}{}r;
    my ($b2) = @{ Odoo::Ops::Blob->list($d2) };
    spew( "$d2/blobs/" . substr( $b2->{blob}, 7 ), 'tampered' );
    $svc->execute( { phase => 'approve', plan => $p2->{path} } );
    my $e = caught { $svc->execute( { phase => 'apply', plan => $p2->{path} } ) };
    is( $e && $e->code, 'blob', 'a changed blob is refused/blob' );
    is( scalar @{ search_( 'ir.attachment', [ [ 'name', '=', "$tag-blob2.bin" ] ] ) }, 0, '... and nothing was made' );

    # the revert of the attachment is a delete and needs no blob
    Odoo::Ops::Blob->purge($dir);
    my $rv = $svc->execute( { phase => 'revert', journal => $r->{result}->to_hash->{journal} } );
    is( $rv->{kind}, 'plan', 'the revert is planned with the run\'s blobs gone' );
    is( $rv->{plan}->changes->[0]{action}, 'unlink', '... a delete' );
    my $ra = approve_apply($rv);
    ok( $ra->{result}->ok, 'applied' );
    is( scalar @{ search_( 'ir.attachment', [ [ 'id', '=', $id ] ] ) }, 0, 'the attachment is gone' );
    @attachments = grep { $_ != $id } @attachments;
}

# --- an idempotent core.make run twice with one key gives one record ---------------------------------------------------
{
    my %params = ( model => 'res.partner', 'set.name' => "$tag idem" );
    my $key    = "$stamp-key-$$";
    my $a = plan_of( 'core.make', {%params}, idem => $key );
    my $b = plan_of( 'core.make', {%params}, idem => $key );
    is( $b->{run_id}, $a->{run_id}, 'the same key, the same run' );
    is( $b->{repeat}, 1, 'marked repeat: 1' );
    my $r1 = approve_apply( $a, idem => $key );
    ok( $r1->{result}->ok, 'applied once' );
    my $r2 = $svc->execute( { phase => 'apply', plan => $a->{path}, idem => $key } );
    is( $r2->{repeat}, 1, 'applied again with the key: a repeat' );
    my $r3 = plan_of( 'core.make', {%params}, idem => $key );
    is( $r3->{kind}, 'result', 'the request again: the applied result' );
    is( $r3->{repeat}, 1, 'marked repeat: 1' );
    my $made = search_( 'res.partner', [ [ 'name', '=', "$tag idem" ] ] );
    push @partners, @$made;
    is( scalar @$made, 1, 'one record in Odoo' );
    my $e = caught { plan_of( 'core.make', { %params, 'set.name' => "$tag other" }, idem => $key ) };
    is( $e && $e->code, 'idem-mismatch', 'the key with other parameters is refused/idem-mismatch' );
    is( scalar @{ search_( 'res.partner', [ [ 'name', 'like', "$tag other" ] ] ) }, 0, '... and made nothing' );
}

done_testing;
