use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Path qw(remove_tree);
use File::Temp qw(tempdir);
use MIME::Base64 qw(decode_base64);

# docs/specs/file-1.md live, on a disposable Odoo 16, 18 or 19 (and oomhr18): a 35 KB JPEG made here goes to
# core.attach as a file value onto a stamped partner and reads back byte for byte; a discuss.post with one file puts it
# on a stamped channel; core.make creates a stamped record (an attachment) with a binary field, and core.set replaces
# it. The plans hold no bytes, and the run folders and the audit hold none. Everything is stamped fl1-1018 and removed.
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_FILE=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_FILE=1 to run the live test of file-1' if ( $ENV{ODOO_OOM_LIVE_FILE} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops;
use Odoo::Ops::Blob;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $ADMIN = Odoo::Ops::Context->new( config => $cfg );
my $odoo = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
        transport => $cfg->get('transport') // 'jsonrpc', retries => [0] )
    : Odoo::Client->new( %http, db => $cfg->get('db'), transport => $ADMIN->guard->{inner}, retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $reg   = Odoo::Ops::Registry->new;
my $CH    = $series >= 17 ? 'discuss.channel' : 'mail.channel';
my $stamp = 'fl1-1018';
my $tag   = "$stamp-$$-" . substr( time, -5 );
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

# a 35 KB JPEG: the magic bytes, then bytes that are not text
my $jpeg = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00" . join( '', map { chr( ( $_ * 31 + 7 ) % 256 ) } 1 .. 35_000 );
my $jpeg2 = $jpeg . 'second';
my $mark  = substr( MIME::Base64::encode_base64( $jpeg, '' ), 3000, 48 );
my $sha   = Digest::SHA::sha256_hex($jpeg);

my ( @partners, @attachments, @channels, @run_dirs );
END {
    if ($odoo) {
        for my $m ( [ 'ir.attachment', \@attachments ], [ $CH, \@channels ], [ 'res.partner', \@partners ] ) {
            my @ids = grep { defined } @{ $m->[1] };
            eval { $odoo->model( $m->[0] )->unlink( \@ids ) } if @ids;
        }
        for my $m ( [ 'ir.attachment', [ [ 'name', 'like', $stamp ] ] ], [ 'res.partner', [ [ 'name', 'like', $stamp ] ] ], [ $CH, [ [ 'name', 'like', $stamp ] ] ] ) {
            my $left = eval { $odoo->model( $m->[0] )->search( $m->[1] ) } // [];
            eval { $odoo->model( $m->[0] )->unlink($left) } if @$left;
        }
    }
    remove_tree($_) for grep { defined && -d } @run_dirs;
}

sub op ($name, %p) { $reg->class_for($name)->new( ctx => $ADMIN, params => \%p )->run }
# the plan saved in a run folder as oom-ops run leaves it, approved, then applied from the file
sub apply_saved ($plan) {
    my $dir = tempdir( 'run-XXXX', DIR => $runs );
    push @run_dirs, $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    my $r = Odoo::Ops::Runner->apply( $ADMIN, Odoo::Ops::Plan->load("$dir/plan.json"), dir => $dir );
    return ( $r, $dir );
}
sub no_bytes ($dir, $what) {
    for my $f (qw(plan.json journal.jsonl result.json run.json)) {
        next if !-e "$dir/$f";
        ok( index( slurp("$dir/$f"), $mark ) < 0, "$what: $f holds no bytes" );
    }
}
sub datas_of ($model, $id, $field) { my $row = $odoo->model($model)->read_one( $id, [$field] ); return decode_base64( $row->{$field} // '' ) }

my $pid = $odoo->model('res.partner')->create( { name => "$tag holder" } );
push @partners, $pid;

# --- core.attach: a file value onto a stamped partner -----------------------------------------------------------------
{
    my $plan = op( 'core.attach', model => 'res.partner', record => $pid, file => { name => "$tag.jpg", bytes => $jpeg } );
    is_deeply( $plan->buckets, { attach => 1 }, 'core.attach plans the 35 KB JPEG' );
    my ($ch) = grep { $_->{action} eq 'custom' } @{ $plan->changes };
    is( $ch->{vals}{mimetype}, 'image/jpeg', 'typed from its first bytes' );
    is_deeply( $plan->to_hash->{params}{file}, { name => "$tag.jpg", bytes => length $jpeg, sha256 => $sha, mimetype => 'image/jpeg' }, 'the plan shows name, size, digest and type' );
    my ( $r, $dir ) = apply_saved($plan);
    ok( $r->ok, 'attached' ) or diag explain $r->to_hash->{failed_changes};
    my $found = $odoo->model('ir.attachment')->search( [ [ 'name', '=', "$tag.jpg" ], [ 'res_id', '=', $pid ] ] );
    push @attachments, @$found;
    is( scalar @$found, 1, 'one attachment made' );
    ok( datas_of( 'ir.attachment', $found->[0], 'datas' ) eq $jpeg, 'its bytes read back equal, byte for byte' );
    is( $odoo->model('ir.attachment')->read_one( $found->[0], ['mimetype'] )->{mimetype}, 'image/jpeg', 'with its type' );
    no_bytes( $dir, 'core.attach' );
    my ($blob) = @{ Odoo::Ops::Blob->list($dir) };
    ok( $blob, 'the bytes are held once in blobs/' );
}

# --- discuss.post with one file ----------------------------------------------------------------------------------------------
SKIP: {
    skip "Discuss is probed on 16, 18 and 19; $series is not probed", 6 if !grep { $series == $_ } 16, 18, 19;
    my $cid = $odoo->model($CH)->create( { name => $tag, channel_type => 'channel' } );
    push @channels, $cid;
    my $plan = op( 'discuss.post', channel => $cid, body => "$tag photo", files => [ { name => "$tag-post.jpg", bytes => $jpeg } ] );
    is_deeply( $plan->buckets, { post => 1 }, 'discuss.post plans one post with the file' );
    my ( $r, $dir ) = apply_saved($plan);
    ok( $r->ok, 'posted' ) or diag explain $r->to_hash->{failed_changes};
    my $mid = $r->to_hash->{custom}[0]{returned}{message_id};
    my $msg = $odoo->model('mail.message')->read_one( $mid, ['attachment_ids'] );
    is( scalar @{ $msg->{attachment_ids} }, 1, 'the message carries one attachment' );
    push @attachments, @{ $msg->{attachment_ids} };
    ok( datas_of( 'ir.attachment', $msg->{attachment_ids}[0], 'datas' ) eq $jpeg, 'its bytes read back equal' );
    no_bytes( $dir, 'discuss.post' );
}

# --- core.make with a binary field, then core.set ------------------------------------------------------------------------
{
    my $plan = op( 'core.make', model => 'ir.attachment', 'set.name' => "$tag-made.jpg", 'set.datas' => { name => "$tag-made.jpg", bytes => $jpeg },
        'set.res_model' => 'res.partner', 'set.res_id' => $pid );
    my ($c0) = @{ $plan->changes };
    ok( Odoo::Ops::Blob->is_ref( $c0->{vals}{datas} ), 'core.make holds the binary field as a blob reference' );
    my ( $r, $dir ) = apply_saved($plan);
    ok( $r->ok, 'core.make creates the record' ) or diag explain $r->to_hash->{failed_changes};
    my ($id) = @{ $r->to_hash->{created}{'ir.attachment'} // [] };
    push @attachments, $id if $id;
    ok( $id, 'the record is made' );
    ok( datas_of( 'ir.attachment', $id, 'datas' ) eq $jpeg, 'the binary field reads back equal' );
    no_bytes( $dir, 'core.make' );

    my $sp = op( 'core.set', model => 'ir.attachment', id => $id, 'set.datas' => { name => "$tag-new.jpg", bytes => $jpeg2 } );
    is_deeply( $sp->buckets, { set => 1 }, 'core.set plans the file as one change' );
    my ( $sr, $sdir ) = apply_saved($sp);
    ok( $sr->ok, 'core.set writes the binary field' ) or diag explain $sr->to_hash->{failed_changes};
    ok( datas_of( 'ir.attachment', $id, 'datas' ) eq $jpeg2, 'the field now holds the new bytes' );
    no_bytes( $sdir, 'core.set' );
    my $rev = Odoo::Ops::Runner->revert_plan( $ADMIN, "$sdir/journal.jsonl" );
    is_deeply( $rev->buckets, { irreversible => 1 }, 'the revert of the file holds, saying OOM keeps no copy' );

    # the make is reverted by deleting the record
    my $mrev = Odoo::Ops::Runner->revert_plan( $ADMIN, "$dir/journal.jsonl" );
    is_deeply( $mrev->buckets, { 'undo-create' => 1 }, 'the revert of the make is a delete' );
}

done_testing;
