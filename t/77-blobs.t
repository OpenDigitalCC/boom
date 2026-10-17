use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use Digest::SHA ();
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use MIME::Base64 qw(encode_base64);
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Blob;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# docs/specs/runs-6.md, "O-9: blob references": a value over blob_min, and every datas and raw of an ir.attachment,
# is held once in the run folder's blobs/<sha256>, and plan.json and the journal carry a reference.

my $tmp      = tempdir( CLEANUP => 1 );
my $runs_dir = "$tmp/runs";
mkdir $runs_dir;

sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ($path, $text) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub caught ($code) { my $ok = eval { $code->(); 1 }; return $ok ? undef : $@ }
sub char () { { type => 'char', store => 1 } }

sub make_fake () {
    return Odoo::Test::FakeOdoo->new(
        series => 16,
        fields => {
            'res.partner'   => { name => char, comment => { type => 'text', store => 1 } },
            'ir.attachment' => { name => char, datas => { type => 'binary', store => 1 }, res_model => char, res_id => { type => 'integer', store => 1 }, mimetype => char },
        },
    );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => $runs_dir, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
my %SCOPE = map { $_ => [qw(create read write unlink search_read)] } qw(res.partner ir.attachment);
my $stamp = 0;
sub new_plan ($fake, $n, %o) { Odoo::Ops::Plan->new( op => 't.blob', instance => ctx_for($fake)->instance, input_count => $n, scope => {%SCOPE}, %o ) }
sub run_dir ($plan) {
    my $dir = sprintf '%s/20261018%05d-%s', $runs_dir, ++$stamp, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan );
    return $dir;
}
sub apply_plan ($fake, $plan, %conf) {
    my $dir = run_dir($plan);
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none', %conf ), $plan, dir => $dir );
    return ( $r, $dir );
}
sub mode ($path) { sprintf '%04o', ( stat $path )[2] & 07777 }

# a receipt of 200 KiB, as base64
my $bytes = join '', map { chr( ( $_ * 7 + 3 ) % 256 ) } 1 .. 200 * 1024;
my $b64   = encode_base64( $bytes, '' );
my $mark  = substr( $b64, 1000, 40 );    # a stretch of the content, to look for where it must not be

# --- Odoo::Ops::Blob on its own -----------------------------------------------------------------
{
    my %store;
    my $in = { model => 'res.partner', vals => { name => 'short', comment => 'x' x 70_000, n => 5, f => 1.5 }, list => [ 'y' x 70_000, 'ok' ] };
    my $out = Odoo::Ops::Blob->externalise( $in, min => 65536, store => \%store );
    ok( Odoo::Ops::Blob->is_ref( $out->{vals}{comment} ), 'a value over the threshold is a reference' );
    is( $out->{vals}{name}, 'short', 'a short value stays' );
    is( $out->{vals}{comment}{bytes}, 70_000, 'the reference says the size' );
    is( $out->{vals}{comment}{type}, 'base64', 'and the type' );
    ok( Odoo::Ops::Blob->is_ref( $out->{list}[0] ), 'a value in a list is a reference too' );
    is( $out->{list}[1], 'ok', '... and its neighbour stays' );
    is( $in->{vals}{comment}, 'x' x 70_000, 'the argument is not changed' );
    is( JSON::PP->new->canonical->encode( { n => $out->{vals}{n}, f => $out->{vals}{f} } ), '{"f":1.5,"n":5}', 'a number is still a number in the JSON' );
    is( scalar keys %store, 2, 'two values held' );
    my $same = Odoo::Ops::Blob->externalise( { vals => { a => 'small' } }, min => 65536, store => \%store );
    is_deeply( $same, { vals => { a => 'small' } }, 'nothing over the threshold: the data is unchanged' );

    # an attachment's datas and raw go whatever the size; another model's do not
    my %s2;
    my $att = Odoo::Ops::Blob->externalise( { model => 'ir.attachment', vals => { name => 'r.png', datas => 'QUJD', raw => 'xyz', mimetype => 'image/png' } }, store => \%s2 );
    ok( Odoo::Ops::Blob->is_ref( $att->{vals}{datas} ), 'datas of an attachment is a reference at any size' );
    ok( Odoo::Ops::Blob->is_ref( $att->{vals}{raw} ),   'and raw' );
    is( $att->{vals}{name}, 'r.png', 'the name is not' );
    my $other = Odoo::Ops::Blob->externalise( { model => 'res.partner', vals => { datas => 'QUJD' } }, store => {} );
    is( $other->{vals}{datas}, 'QUJD', 'a datas on another model is an ordinary value' );
    my $params = Odoo::Ops::Blob->externalise( { model => 'ir.attachment', values => { datas => 'QUJD' } }, store => {} );
    ok( Odoo::Ops::Blob->is_ref( $params->{values}{datas} ), 'a parameter set that names ir.attachment is read the same' );

    # written once, owner only, listed by digest and size
    my $dir = "$tmp/bw";
    mkdir $dir;
    is( Odoo::Ops::Blob->write( $dir, \%store ), 2, 'both written' );
    is( Odoo::Ops::Blob->write( $dir, \%store ), 0, 'and not again' );
    is( mode("$dir/blobs"), '0700', 'blobs/ is 0700' );
    my $hex = ( sort keys %store )[0];
    is( mode("$dir/blobs/$hex"), '0600', 'a blob is 0600' );
    is( Digest::SHA::sha256_hex( slurp("$dir/blobs/$hex") ), $hex, 'a blob is named by its digest' );
    is_deeply( [ map { $_->{bytes} } @{ Odoo::Ops::Blob->list($dir) } ], [ 70_000, 70_000 ], 'list gives digest and size' );
    like( JSON::PP->new->encode( Odoo::Ops::Blob->list($dir) ), qr/sha256:[0-9a-f]{64}/, '... by digest' );
    unlike( JSON::PP->new->encode( Odoo::Ops::Blob->list($dir) ), qr/xxxxxxxx/, '... and never the content' );

    my $src = Odoo::Ops::Blob->source( dirs => [$dir] );
    is_deeply( $src->resolve($out), $in, 'resolve puts the values back' );
    ok( $src->verify( $out->{vals}{comment} ), 'verify passes' );
    spew( "$dir/blobs/$hex", 'changed' );
    my $e = caught( sub { $src->verify( { blob => "sha256:$hex", bytes => 70_000, type => 'base64' } ) } );
    is( $e && $e->code, 'blob', 'a changed blob is refused/blob' );
    like( $e && $e->message, qr/\Qsha256:$hex\E/, '... naming it' );
    unlink "$dir/blobs/$hex";
    $e = caught( sub { $src->get( { blob => "sha256:$hex", bytes => 70_000, type => 'base64' } ) } );
    is( $e && $e->code, 'blob', 'a missing blob is refused/blob' );
    is( Odoo::Ops::Blob->purge($dir), 1, 'purge says how many were there' );
    ok( !-d "$dir/blobs", '... and removes the folder' );
}

# --- the 200 KiB attachment: plan, apply, journal, result, audit --------------------------------
{
    my $fake = make_fake();
    my $plan = new_plan( $fake, 1 );
    $plan->add( bucket => 'create', action => 'create', model => 'ir.attachment', key => 'receipt',
        vals => { name => 'receipt.jpg', datas => $b64, mimetype => 'image/jpeg', res_model => 'res.partner', res_id => 1 } );
    $plan->finalize;
    my $h = $plan->to_hash;
    ok( Odoo::Ops::Blob->is_ref( $h->{changes}[0]{vals}{datas} ), 'the plan holds a reference for datas' );
    is( $h->{changes}[0]{vals}{datas}{bytes}, length $b64, '... with the size of the value' );
    my $dir = run_dir($plan);
    my $size = -s "$dir/plan.json";
    cmp_ok( $size, '<', 4000, "plan.json is small ($size bytes) beside a value of " . length($b64) );
    unlike( slurp("$dir/plan.json"), qr/\Q$mark\E/, 'plan.json holds no content' );
    unlike( slurp("$dir/run.json"),  qr/\Q$mark\E/, 'nor run.json' );
    my ($blob) = @{ Odoo::Ops::Blob->list($dir) };
    is( $blob->{bytes}, length $b64, 'one blob, of that size' );
    is( mode("$dir/blobs"), '0700', 'blobs/ is 0700' );
    my $file = "$dir/blobs/" . substr( $blob->{blob}, 7 );
    is( mode($file), '0600', 'the blob is 0600' );
    is( slurp($file), $b64, 'and holds the value' );

    my $loaded = Odoo::Ops::Plan->load("$dir/plan.json");
    is( $loaded->fingerprint, $plan->fingerprint, 'the plan loads with its seal' );

    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $loaded, dir => $dir );
    ok( $r->ok, 'applied' );
    my ($id) = @{ $r->created->{'ir.attachment'} };
    is( $fake->record( 'ir.attachment', $id )->{datas}, $b64, 'the attachment holds the bytes, equal' );
    is( encode_base64( $bytes, '' ), $fake->record( 'ir.attachment', $id )->{datas}, '... read back equal' );

    my $journal = slurp( $r->to_hash->{journal} );
    unlike( $journal, qr/\Q$mark\E/, 'the journal holds no content' );
    like( $journal, qr/"blob":"sha256:\Q@{[ substr $blob->{blob}, 7 ]}\E"/, '... a reference to the same blob' );
    is( scalar @{ Odoo::Ops::Blob->list($dir) }, 1, 'one blob in the folder: the same value is held once' );
    for my $f (qw(run.json audit.jsonl result.json)) {
        next if !-e "$dir/$f";
        unlike( slurp("$dir/$f"), qr/\Q$mark\E/, "$f holds no content" );
    }
    my $rec = Odoo::Ops::Runs->new( dir => $runs_dir )->record( File::Spec->abs2rel( $dir, $runs_dir ) );
    is_deeply( $rec->{blobs}, [$blob], 'the run record lists the blob by digest and size' );
    unlike( JSON::PP->new->encode($rec), qr/\Q$mark\E/, '... and never its content' );

    # a revert of the attachment is a delete and needs no blob: take the blobs away first
    Odoo::Ops::Blob->purge($dir);
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { 'undo-create' => 1 }, 'the revert of the attachment is planned with no blob in the folder' ) or diag explain $undo->buckets;
    is( $undo->changes->[0]{action}, 'unlink', '... a delete' );
    my $ud = run_dir($undo);
    my $ur = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $undo, dir => $ud );
    ok( $ur->ok, 'and applied' );
    ok( !$fake->record( 'ir.attachment', $id ), 'the attachment is gone' );
}

# --- a changed or missing blob refuses the apply, before anything is sent ----------------------
{
    for my $case ( [ 'changed', sub ($f) { spew( $f, 'not the receipt' ) } ], [ 'missing', sub ($f) { unlink $f } ] ) {
        my $fake = make_fake();
        my $plan = new_plan( $fake, 1 );
        $plan->add( bucket => 'create', action => 'create', model => 'ir.attachment', key => 'r', vals => { name => 'r.jpg', datas => $b64 } );
        $plan->finalize;
        my $dir = run_dir($plan);
        my ($blob) = @{ Odoo::Ops::Blob->list($dir) };
        $case->[1]->( "$dir/blobs/" . substr( $blob->{blob}, 7 ) );
        my $calls = @{ $fake->calls };
        my $e = caught( sub { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), Odoo::Ops::Plan->load("$dir/plan.json"), dir => $dir ) } );
        is( $e && $e->code, 'blob', "a $case->[0] blob is refused/blob" );
        like( $e && $e->message, qr/\Q$blob->{blob}\E/, '... naming it' );
        unlike( $e ? $e->message : '', qr/\Q$mark\E/, '... and never its content' );
        is( scalar @{ $fake->all_ids('ir.attachment') }, 0, '... nothing was made' );
        ok( !-e "$dir/journal.jsonl", '... and no journal was begun' );
    }
}

# --- a plan applied from memory, never saved first, still has its blobs --------------------------
{
    my $fake = make_fake();
    my $plan = new_plan( $fake, 1 );
    $plan->add( bucket => 'create', action => 'create', model => 'ir.attachment', key => 'r', vals => { name => 'r.jpg', datas => $b64 } );
    $plan->finalize;
    my $dir = "$runs_dir/20261018-mem";
    mkdir $dir;
    my $r = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
    ok( $r->ok, 'a plan applied in the process that made it' );
    is( $fake->record( 'ir.attachment', $r->created->{'ir.attachment'}[0] )->{datas}, $b64, '... sends the bytes' );
    is( scalar @{ Odoo::Ops::Blob->list($dir) }, 1, '... and leaves its blob in the folder' );
}

# --- a large value replaced by a write is kept, and the revert puts it back -----------------------
{
    my $fake = make_fake();
    my $old  = 'old ' . ( 'o' x 100_000 );
    my $new  = 'new ' . ( 'n' x 100_000 );
    my $pid  = $fake->insert( 'res.partner', { name => 'P', comment => $old } );
    my $plan = new_plan( $fake, 1 );
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $pid, key => 'w', vals => { comment => $new }, before => { comment => $old } );
    $plan->finalize;
    my ( $r, $dir ) = apply_plan( $fake, $plan );
    ok( $r->ok, 'the write applied' );
    is( $fake->record( 'res.partner', $pid )->{comment}, $new, '... with the new value' );
    is( scalar @{ Odoo::Ops::Blob->list($dir) }, 2, 'the old and the new value are blobs of the run' );
    my $jtext = slurp( $r->to_hash->{journal} );
    unlike( $jtext, qr/nnnnnnnnnn/, 'the journal holds no content' );
    unlike( $jtext, qr/oooooooooo/, '... of either' );
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($fake), $r->to_hash->{journal} );
    is_deeply( $undo->buckets, { 'undo-write' => 1 }, 'the revert is planned' ) or diag explain $undo->buckets;
    ok( Odoo::Ops::Blob->is_ref( $undo->changes->[0]{vals}{comment} ), 'its change holds the old value as a reference' );
    my ( $ur, $ud ) = apply_plan( $fake, $undo );
    ok( $ur->ok, 'applied' );
    is( $fake->record( 'res.partner', $pid )->{comment}, $old, 'the large value is put back' );
    unlike( slurp("$ud/plan.json"), qr/oooooooooo/, 'the revert plan holds no content' );
}

# --- a stale refusal does not print a long value -------------------------------------------------
{
    my $fake = make_fake();
    my $old  = 'old ' . ( 'o' x 100_000 );
    my $pid  = $fake->insert( 'res.partner', { name => 'P', comment => $old } );
    my $plan = new_plan( $fake, 1 );
    $plan->add( bucket => 'write', action => 'write', model => 'res.partner', id => $pid, key => 'w', vals => { comment => 'x' }, before => { comment => $old } );
    $plan->finalize;
    my $dir = run_dir($plan);
    $fake->record( 'res.partner', $pid )->{comment} = 'someone changed it ' . ( 'z' x 5000 );
    my $e = caught( sub { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), Odoo::Ops::Plan->load("$dir/plan.json"), dir => $dir ) } );
    is( $e && $e->code, 'stale', 'a record that moved on is stale' );
    unlike( $e ? $e->message : '', qr/zzzzzzzzzz|oooooooooo/, '... and the message holds no long value' );
    like( $e ? $e->message : '', qr/comment: \(\d+ characters\) -> \(\d+ characters\)/, '... it names their lengths' );
}

# --- blob_min ----------------------------------------------------------------------------------------
{
    my $fake = make_fake();
    my $ctx  = ctx_for( $fake, blob_min => 100 );
    is( $ctx->config->blob_min, 100, 'blob_min is read from the config' );
    is( ctx_for($fake)->config->blob_min, 65536, 'and is 64 KiB by default' );
    my $e = caught( sub { Odoo::Ops::Config->new( url => 'https://o', db => 'd', login => 'l', blob_min => 'many' ) } );
    is( $e && $e->kind, 'config', 'a blob_min that is not a whole number is a config error' );
    my $plan = new_plan( $fake, 1, blob_min => 100 );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'a', vals => { name => 'A', comment => 'c' x 500 } );
    $plan->finalize;
    ok( Odoo::Ops::Blob->is_ref( $plan->changes->[0]{vals}{comment} ), 'a lower blob_min holds a smaller value by reference' );
    is( $plan->changes->[0]{vals}{name}, 'A', '... and not a short one' );
}

# --- resume carries the changes that were not done, with their blobs --------------------------------
{
    my $fake = make_fake();
    my $plan = new_plan( $fake, 3 );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'a', vals => { name => 'A', comment => 'a' x 90_000 } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'b', vals => { name => 'B', bogus => 1, comment => 'b' x 90_000 } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'c', vals => { name => 'C', comment => 'c' x 90_000 } );
    $plan->finalize;
    my ( $r, $dir ) = apply_plan( $fake, $plan );
    is_deeply( [ @{ $r->counts }{qw(done failed not_attempted)} ], [ 1, 1, 1 ], 'a done, b failed, c not attempted' ) or diag explain $r->counts;
    my $res = Odoo::Ops::Runner->resume_plan( ctx_for($fake), $r->to_hash->{journal} );
    is_deeply( [ map { $_->{key} } @{ $res->changes } ], [qw(b c)], 'the resume plan carries b and c' );
    ok( Odoo::Ops::Blob->is_ref( $_->{vals}{comment} ), "$_->{key} holds its value by reference in the new plan" ) for @{ $res->changes };
    my ( $rr, $rd ) = ( undef, undef );
    $rd = run_dir($res);
    unlike( slurp("$rd/plan.json"), qr/cccccccccc|bbbbbbbbbb/, 'the resume plan holds no content' );
    is( scalar @{ Odoo::Ops::Blob->list($rd) }, 2, '... its blobs are in its own folder' );
    $rr = Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $res, dir => $rd, only => ['c'] );
    my ($cid) = @{ $rr->created->{'res.partner'} };
    is( $fake->record( 'res.partner', $cid )->{comment}, 'c' x 90_000, 'c is made with its full value' );

    # the first run failed part way: it is closed with a reason, and its blobs go with --purge
    my $runs = Odoo::Ops::Runs->new( dir => $runs_dir );
    my $id   = File::Spec->abs2rel( $dir, $runs_dir );
    is( $runs->record($id)->{state}, 'partly-applied', 'the first run is partly applied' );
    is( scalar @{ $runs->record($id)->{blobs} }, 3, '... and lists its three blobs' );
    my $closed = $runs->close_run( $id, by => 'alice', reason => 'the caller ended it', purge => 1 );
    is( $closed->{closed}{purged}, 3, 'runs close --purge says how many blobs it removed' );
    ok( !-d "$dir/blobs", '... and they are gone' );
    ok( -e "$dir/plan.json" && -e "$dir/journal.jsonl", '... the run itself stays' );
    my $kept = Odoo::Ops::Runs->new( dir => $runs_dir )->record(File::Spec->abs2rel( $rd, $runs_dir ));
    is( scalar @{ $kept->{blobs} }, 2, "another run's blobs are not touched" );
}

done_testing;
