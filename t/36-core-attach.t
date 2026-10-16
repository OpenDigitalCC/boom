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
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# core.attach and core.fetch on a fake whose ir.attachment computes
# file_size and checksum from the content, as Odoo does.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text, $mode = 0644) { open my $fh, '>:raw', $path or die $!; print {$fh} $text; close $fh; chmod $mode, $path }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub sha ($bytes) { Digest::SHA::sha1_hex($bytes) }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.partner'   => { ref => $c->(), name => $c->() },
    'ir.attachment' => { name => $c->(), datas => $c->(), res_model => $c->(), res_id => { type => 'integer' }, mimetype => $c->(),
        file_size => { type => 'integer' }, checksum => $c->(), type => $c->() },
);

sub make_fake () {
    return Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'res.partner' => [
            { id => 1, ref => 'C001', name => 'ACME Ltd' },
            { id => 2, ref => 'DUP', name => 'One' },
            { id => 3, ref => 'DUP', name => 'Two' },
        ],
        'ir.attachment' => [],
    } );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub atts ($fake) { map { $fake->record( 'ir.attachment', $_ ) } @{ $fake->all_ids('ir.attachment') } }

ok( $reg->class_for($_), "$_ is registered" ) for qw(core.attach core.fetch crm.attach);

my $png = "\x89PNG\r\n\x1a\nfakepng";
spew( "$tmp/logo.png", $png );
spew( "$tmp/notes.txt", "plain text\n" );
spew( "$tmp/big.bin", 'x' x 50 );

my $fake = make_fake();
my @rows = (
    { model => 'res.partner', record => 'ref=C001', file => "$tmp/logo.png" },
    { model => 'res.partner', record => 1, file => "$tmp/notes.txt", name => 'readme.txt', mimetype => 'text/x-note' },
    { model => 'res.partner', record => 'ref=NOPE', file => "$tmp/notes.txt" },
    { model => 'res.partner', record => 'ref=DUP', file => "$tmp/notes.txt" },
    { model => 'res.partner', record => 'ref=C001', file => "$tmp/missing.pdf" },
    { model => 'res.partner', record => 'ref=C001', file => "$tmp/big.bin" },
    { model => 'res.partner', record => 'ref=C001', file => "$tmp/logo.png" },
    { model => 'no.such.model', record => 1, file => "$tmp/logo.png" },
    { model => 'res.partner', record => 'nofield=1', file => "$tmp/logo.png" },
    { model => 'res.partner', file => "$tmp/logo.png" },
);
my $plan = run_op( $fake, 'core.attach', records => \@rows, max_bytes => 40 );
is_deeply( $plan->buckets, {
    attach => 2, 'unknown-record' => 3, 'ambiguous-record' => 1, 'file-missing' => 1, 'too-large' => 1,
    'duplicate-in-source' => 1, invalid => 1,
}, 'every row in exactly one bucket' ) or diag explain $plan->buckets;
is( $plan->to_hash->{input_count}, scalar(@rows), 'input rows counted' );

my @att = grep { $_->{action} eq 'custom' } @{ $plan->changes };
is_deeply( $att[0]{vals}, { name => 'logo.png', res_model => 'res.partner', res_id => 1, mimetype => 'image/png' }, 'name from the file, type from the extension' );
is( $att[0]{checksum}, sha($png), 'the plan holds the checksum' );
is( $att[0]{size}, length $png, 'and the size' );
is( $att[1]{vals}{mimetype}, 'text/x-note', 'a given mimetype wins' );
is( $att[1]{vals}{name}, 'readme.txt', 'a given name wins' );
my $json = Odoo::Ops::json()->encode( $plan->to_hash );
unlike( $json, qr/\Q@{[ encode_base64( $png, '' ) ]}\E|datas/, 'the plan never carries the bytes' );
like( ( grep { $_->{bucket} eq 'too-large' } @{ $plan->changes } )[0]{reason}, qr/50 bytes.*max_bytes/, 'too-large says the size and the knob' );

# ---- apply -------------------------------------------------------------------
my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' );
is( $r->verified, 2, 'both read back' );
my %by = map { $_->{name} => $_ } atts($fake);
is( $by{'logo.png'}{res_id}, 1, 'on the partner' );
is( $by{'logo.png'}{checksum}, sha($png), 'Odoo holds the same checksum' );
is( $by{'logo.png'}{datas}, encode_base64( $png, '' ), 'with the content' );
my ( undef, $jl ) = Odoo::Ops::Journal->read( $r->to_hash->{journal} );
my ($done) = grep { $_->{handler} && $_->{handler} eq 'core.attach' } @$jl;
ok( !exists $done->{returned}{datas}, 'the read-back has no content' );
is( $done->{returned}{file_size}, length $png, 'it has the size' );
is( $done->{returned}{checksum}, sha($png), 'and the checksum' );
unlike( slurp( $r->to_hash->{journal} ), qr/datas|\Q@{[ encode_base64( $png, '' ) ]}\E/, 'and the journal never holds the bytes' );

# ---- a re-run: same name and content is unchanged; other content is exists ------------------
is_deeply( run_op( $fake, 'core.attach', records => [ $rows[0], $rows[1] ] )->buckets, { unchanged => 2 }, 're-run attaches nothing twice' );
spew( "$tmp/logo.png", "$png-v2" );
my $held = run_op( $fake, 'core.attach', records => [ $rows[0] ] );
is_deeply( $held->buckets, { exists => 1 }, 'a changed file of the same name is held without replace' );

# ---- replace: the new one first, the old one second, with its before-image ---------------------
my $rep = run_op( $fake, 'core.attach', records => [ { %{ $rows[0] }, replace => 'yes' } ] );
is_deeply( $rep->buckets, { attach => 1, replaced => 1 }, 'replace plans the new and the removal' );
my @ch = @{ $rep->changes };
is( $ch[0]{action}, 'custom', 'the new attachment first' );
is( $ch[1]{action}, 'unlink', 'the old one after' );
is_deeply( $ch[1]{before}, { name => 'logo.png', file_size => length $png, checksum => sha($png) }, 'before-image: name, size, checksum' );
ok( $ch[1]{support}, 'the removal is outside the row sum' );
ok( apply( $fake, $rep )->ok, 'replace applied' );
my @named = grep { $_->{name} eq 'logo.png' } atts($fake);
is( scalar @named, 1, 'one logo.png left' );
is( $named[0]{checksum}, sha("$png-v2"), 'with the new content' );

# ---- a file that changed after planning is refused, and the old one is kept ------------------------
spew( "$tmp/logo.png", "$png-v3" );
my $stale = run_op( $fake, 'core.attach', records => [ { %{ $rows[0] }, replace => 1 } ] );
spew( "$tmp/logo.png", "$png-v4" );
my $rs = apply( $fake, $stale );
ok( !$rs->ok, 'apply stops' );
my ( undef, $sj ) = Odoo::Ops::Journal->read( $rs->to_hash->{journal} );
is( $sj->[0]{error}{kind}, 'refused', 'refused' );
like( $sj->[0]{error}{message}, qr/no longer has the checksum/, 'changed since the plan' );
is( ( grep { $_->{name} eq 'logo.png' } atts($fake) )[0]{checksum}, sha("$png-v2"), 'the original attachment is still there' );
is( scalar( grep { $_->{name} eq 'logo.png' } atts($fake) ), 1, 'and nothing was added' );

# ---- rows from a file ----------------------------------------------------------------------------
spew( "$tmp/rows.jsonl", Odoo::Ops::json()->encode( { model => 'res.partner', record => 'ref=C001', file => "$tmp/notes.txt", name => 'n2.txt' } ) . "\n" );
is_deeply( run_op( $fake, 'core.attach', rows => "$tmp/rows.jsonl" )->buckets, { attach => 1 }, 'rows from a jsonl file' );
spew( "$tmp/rows.csv", "model,record,file,name,replace\nres.partner,ref=C001,$tmp/notes.txt,readme.txt,no\n" );
is_deeply( run_op( $fake, 'core.attach', rows => "$tmp/rows.csv" )->buckets, { unchanged => 1 }, 'rows from a csv file' );
like( caught { run_op( $fake, 'core.attach' ) }, qr/exactly one of records, rows/, 'no input refused' );

# ---- scope: only the models the rows name ------------------------------------------------------------
{
    my $p = run_op( make_fake(), 'core.attach', records => [ $rows[1] ] );
    is_deeply( [ sort keys %{ $p->to_hash->{scope} } ], [ 'ir.attachment', 'res.partner' ], 'scope: the attachment model and the model named' );
}

# ---- core.fetch ---------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    $f->insert( 'ir.attachment', { name => '../../etc/pass wd?.txt', res_model => 'res.partner', res_id => 1, datas => encode_base64( "secret one\n", '' ), type => 'binary',
        file_size => 11, checksum => sha("secret one\n") } );
    $f->insert( 'ir.attachment', { name => 'a.txt', res_model => 'res.partner', res_id => 1, datas => encode_base64( "A\n", '' ), type => 'binary', file_size => 2, checksum => sha("A\n") } );
    $f->insert( 'ir.attachment', { name => 'a.txt', res_model => 'res.partner', res_id => 1, datas => encode_base64( "A2\n", '' ), type => 'binary', file_size => 3, checksum => sha("A2\n") } );
    $f->insert( 'ir.attachment', { name => 'link', res_model => 'res.partner', res_id => 1, type => 'url' } );
    $f->insert( 'ir.attachment', { name => 'elsewhere.txt', res_model => 'res.partner', res_id => 2, datas => encode_base64( "E\n", '' ), type => 'binary', file_size => 2, checksum => sha("E\n") } );
    my $out = "$tmp/out/sub";
    my $rep = run_op( $f, 'core.fetch', model => 'res.partner', record => 'ref=C001', dir => $out );
    is( $rep->{count}, 4, 'the record\'s four attachments, not the other record\'s' );
    my %r = map { $_->{id} => $_ } @{ $rep->{rows} };
    is( $r{1}{path}, "$out/pass wd_.txt", 'the name is made safe: base name only, odd characters replaced' );
    is( slurp( $r{1}{path} ), "secret one\n", 'the content written' );
    is( sprintf( '%04o', ( stat $r{1}{path} )[2] & 07777 ), '0600', 'mode 0600' );
    is( sprintf( '%04o', ( stat $out )[2] & 07777 ), '0700', 'a made directory is 0700' );
    ok( $r{1}{checksum_ok}, 'checksum compared with Odoo\'s' );
    is( $r{1}{size}, 11, 'size reported' );
    like( $r{3}{path}, qr{/3-a\.txt\z}, 'two attachments of one name do not overwrite each other' );
    is( $r{4}{skipped}, 'a link, not a file', 'a link has no file' );
    ok( !exists $r{1}{datas}, 'the report carries no content' );
    my $ex = caught { run_op( $f, q(core.fetch), model => q(res.partner), record => q(ref=C001), dir => $out ) };
    like( $ex, qr/exists/, q(a file already there is not overwritten) );
    ok( ref $ex && $ex->is_refused && $ex->code eq q(exists) && $ex->fix eq q(pass --set overwrite=1), q(... as refused/exists with the fix) );
    ok( !caught { run_op( $f, 'core.fetch', model => 'res.partner', record => 'ref=C001', dir => $out, overwrite => 1 ) }, 'unless overwrite is on' );
    my $one = run_op( $f, 'core.fetch', model => 'res.partner', record => 1, name => 'a.txt', dir => "$tmp/out2" );
    is( $one->{count}, 2, 'by name' );
    my $byid = run_op( $f, 'core.fetch', attachment => 5, dir => "$tmp/out3" );
    is( $byid->{rows}[0]{name}, 'elsewhere.txt', 'by attachment id' );
    like( caught { run_op( $f, 'core.fetch', model => 'res.partner', record => 'ref=DUP', dir => "$tmp/out4" ) }, qr/matches res.partner records 2, 3/, 'an ambiguous record is refused' );
    like( caught { run_op( $f, 'core.fetch', dir => "$tmp/out5" ) }, qr/attachment, or model and record/, 'no target is refused' );
}

# --- the revert of an attachment holds, and says why ---------------------------------------------------
{
    my $f    = make_fake();
    my $plan = run_op( $f, 'core.attach', records => [ { model => 'res.partner', record => 'ref=C001', file => "$tmp/notes.txt" } ] );
    my $res  = apply( $f, $plan );
    ok( $res->ok, 'an attachment is made' );
    my ($att) = atts($f);
    my $undo = Odoo::Ops::Runner->revert_plan( ctx_for($f), $res->to_hash->{journal} );
    is_deeply( $undo->buckets, { irreversible => 1 }, 'its revert is held' );
    is( $undo->changes->[0]{reason},
        'attachment ' . $att->{id} . ' on res.partner 1 is not undone by OOM: core.attach defines no inverse for it; Odoo deletes an attachment with the record it is on, so it goes when that record is deleted',
        'the hold names the attachment, the record and the real cause' );
    unlike( $undo->changes->[0]{reason}, qr/sent email/, 'and not a sent email' );
}

done_testing;
