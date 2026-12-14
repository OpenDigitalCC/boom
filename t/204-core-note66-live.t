use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';
use JSON::PP ();

# Live, on a disposable Odoo (docs/specs/core-66.md): core.note posts an internal note on a stamped stock.picking that
# its chatter shows as a note (subtype Note, a comment), with no mail queued and no notification made; core.set with
# note writes the picking and posts its note after the write; a model without a chatter is refused; the revert of the
# note empties it. Removes the picking at the end.
# Gated twice: an ops config with allow_writes = 1 (ODOO_OOM_OPS_CONF), and ODOO_OOM_LIVE_NOTE=1.
# ODOO_OOM_STAMP names the stamp (default: a fresh one).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_NOTE=1 to run the live note tests' if ( $ENV{ODOO_OOM_LIVE_NOTE} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $ctx  = Odoo::Ops::Context->new( config => $cfg );
# the test's own reads and setup go through a client of their own, outside the operations' guard
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
        transport => $cfg->get('transport') // 'jsonrpc', retries => [0] )
    : Odoo::Client->new( %http, db => $cfg->get('db'), transport => $ctx->guard->{inner}, retries => [0] );
my $series = eval { $odoo->uid; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;
plan skip_all => 'stock is not installed' if !eval { $odoo->model('stock.picking')->fields };

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 260 ) }
my $reg = Odoo::Ops::Registry->new;
sub run_op ( $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
sub apply ($plan) {
    my $dir = tempdir( 'note66-XXXX', DIR => $runs );
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub failure ($r) { my $f = $r->to_hash->{failed_changes}[0]; $f ? $f->{message} =~ s/\s+/ /gr : '' }
# the message ids the notes of a run posted, from its journal
sub posted ($r) {
    return map { my $v = $_->{returned}; ref $v eq 'ARRAY' ? $v->[0] : $v }
        grep { $_->{action} eq 'call' && ( $_->{method} // '' ) eq 'message_post' && $_->{outcome} eq 'done' } @{ ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] };
}
sub one_id ($rows) { ref $rows eq 'ARRAY' && @$rows ? $rows->[0]{id} : undef }

my $stamp = $ENV{ODOO_OOM_STAMP} // 'n66-' . substr( time, -6 );
ok( $odoo->uid, "signed in on Odoo $series" );

# a receipt: its type's default locations, or a supplier and an internal location
my ($type) = @{ $odoo->model('stock.picking.type')->search_read( [ [ 'code', '=', 'incoming' ] ], [ 'id', 'default_location_src_id', 'default_location_dest_id' ], limit => 1 ) };
plan skip_all => 'no incoming picking type' if !$type;
my $src  = ref $type->{default_location_src_id}  ? $type->{default_location_src_id}[0]  : one_id( $odoo->model('stock.location')->search_read( [ [ 'usage', '=', 'supplier' ] ], ['id'], limit => 1 ) );
my $dest = ref $type->{default_location_dest_id} ? $type->{default_location_dest_id}[0] : one_id( $odoo->model('stock.location')->search_read( [ [ 'usage', '=', 'internal' ] ], ['id'], limit => 1 ) );
my $pick = $odoo->model('stock.picking')->create( { picking_type_id => $type->{id}, location_id => $src, location_dest_id => $dest, origin => "$stamp-origin" } );
ok( $pick, "a stamped receipt $pick" );

my $ok = eval {
    # --- core.note: an internal note, no mail -----------------------------------------------------------------------
    my $body = "$stamp: instructed by the warehouse lead\nreason: <recount>";
    my $plan = run_op( 'core.note', model => 'stock.picking', id => $pick, body => $body );
    is_deeply( $plan->buckets, { note => 1 }, 'core.note plans one note' );
    my $r = apply($plan);
    ok( $r->ok, 'and applies' ) or diag failure($r);
    is( $r->verified, 1, 'read back as a comment on the picking' );
    my ($mid) = posted($r);
    like( $mid // '', qr/\A\d+\z/, "message $mid" );
    my $m = $odoo->model('mail.message')->read_one( $mid, [qw(model res_id message_type subtype_id body)] );
    is_deeply( [ @{$m}{qw(model res_id message_type)} ], [ 'stock.picking', $pick, 'comment' ], 'a comment in the picking\'s chatter' );
    my $st = $odoo->model('mail.message.subtype')->read_one( $m->{subtype_id}[0], [qw(name internal)] );
    ok( $st->{internal}, "with an internal subtype ($st->{name})" );
    my ($note_id) = map { $_->{res_id} } @{ $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'mail' ], [ 'name', '=', 'mt_note' ] ], ['res_id'] ) };
    is( $m->{subtype_id}[0], $note_id, '... mail.mt_note: an internal note' );
    like( $m->{body}, qr/\Q$stamp\E: instructed by the warehouse lead<br\s*\/?>reason: &lt;recount&gt;/, 'the body as written, its markup escaped once' );
    unlike( $m->{body}, qr/&lt;p&gt;|&lt;br/, '... and the paragraph is HTML, not text' );
    is( $odoo->model('mail.mail')->search_count( [ [ 'mail_message_id', '=', $mid ] ] ), 0, 'no mail queued for it' );
    is( $odoo->model('mail.notification')->search_count( [ [ 'mail_message_id', '=', $mid ] ] ), 0, 'and no notification made' );

    # --- core.set with note: the write, then its note ---------------------------------------------------------------
    my $sp = run_op( 'core.set', model => 'stock.picking', id => $pick, 'set.origin' => "$stamp-origin-2", note => "$stamp: origin corrected" );
    is_deeply( $sp->buckets, { set => 1, note => 1 }, 'core.set plans the write and its note' );
    my $sr = apply($sp);
    ok( $sr->ok, 'and applies' ) or diag failure($sr);
    is( $odoo->model('stock.picking')->read_one( $pick, ['origin'] )->{origin}, "$stamp-origin-2", 'the picking is written' );
    my ($mid2) = posted($sr);
    my $m2 = $odoo->model('mail.message')->read_one( $mid2, [qw(model res_id subtype_id body)] );
    is_deeply( [ $m2->{model}, $m2->{res_id}, $m2->{subtype_id}[0] ], [ 'stock.picking', $pick, $note_id ], 'its note is an internal note on the picking' );
    is( $odoo->model('mail.mail')->search_count( [ [ 'mail_message_id', '=', $mid2 ] ] ), 0, '... with no mail' );
    my @order = map { $_->{action} } @{ ( Odoo::Ops::Journal->read( $sr->to_hash->{journal} ) )[1] };
    is_deeply( \@order, [ 'write', 'call' ], 'the journal: the write, then the note' );

    # --- a model without a chatter ------------------------------------------------------------------------------------
    my $e = caught { run_op( 'core.note', model => 'res.country', id => 1, body => 'x' ) };
    is( ref $e && $e->can('code') ? $e->code : '', 'no-chatter', 'a model without a chatter is refused' );

    # --- the revert of the note empties it ----------------------------------------------------------------------------
    my $rv = Odoo::Ops::Runner->revert_plan( $ctx, $r->to_hash->{journal} );
    is_deeply( $rv->buckets, { 'undo-post' => 1 }, 'the revert of the note is one undo' );
    my $ra = apply($rv);
    ok( $ra->ok, 'and applies' ) or diag failure($ra);
    unlike( $odoo->model('mail.message')->read_one( $mid, ['body'] )->{body} // '', qr/\Q$stamp\E/, 'the note reads empty' );
    1;
};
ok( $ok, 'the run went through' ) or diag msg($@);

# --- clean up ---------------------------------------------------------------------------------------------------------
eval { $odoo->model('stock.picking')->unlink( [$pick] ) };
is_deeply( $odoo->model('stock.picking')->search( [ [ 'origin', 'like', $stamp ] ] ), [], 'the stamped receipt is removed' );

done_testing;
