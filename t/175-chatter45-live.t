use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';
use JSON::PP ();

# Live, on a disposable Odoo 16, 18 or 19 (docs/specs/chatter-45.md): a stamped partner takes notes and a comment through
# message_post; discuss.delete empties them the way Odoo's client does, the revert of the post does the same, a login that
# did not write a note is held not-author, and 16 holds a comment that is no note. One stamped internal user is the second
# login. Removes the partner and the user at the end.
# Gated twice: an ops config with allow_writes = 1 (the administrator over its key), and ODOO_OOM_LIVE_CHATTER=1.
# ODOO_OOM_STAMP names the stamp (default: a fresh one).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_CHATTER=1 to run the live chatter tests' if ( $ENV{ODOO_OOM_LIVE_CHATTER} // '' ) ne '1';

use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Discuss::Common;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

$ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops';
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

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 260 ) }
sub spew ( $path, $text, $mode = 0600 ) { open my $fh, '>:raw', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod $mode, $path }
sub rand_pw () { open my $r, '<', '/dev/urandom' or die; read $r, my $raw, 14; close $r; return 'Dc-' . unpack( 'H*', $raw ) }

my $reg = Odoo::Ops::Registry->new;
ok( $odoo->uid, "signed in on Odoo $series" );

if ( !grep { $series == $_ } 16, 18, 19 ) {
    my $e = caught { $reg->class_for('discuss.delete')->new( ctx => $ADMIN, params => { message => 1 } )->run };
    is( ref $e && $e->can('code') ? $e->code : '', 'series', "discuss.delete is refused by name on $series" );
    done_testing;
    exit;
}


my $stamp = $ENV{ODOO_OOM_STAMP} // 'c45-' . substr( time, -6 );
mkdir 'tmp' if !-d 'tmp';
my $work = tempdir( 'chatter45-XXXX', DIR => 'tmp', CLEANUP => 1 );
chmod 0700, $work;

# one internal user with the contact-creation group (the one that lets it write a partner, so post on one), and a partner with a chatter
my @gu = map { my $n = $_; map { $_->{res_id} } @{ $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', $n ] ], ['res_id'] ) } } qw(group_user group_partner_manager);
my $groups_field = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
my $login = lc("$stamp-u") . '@oom.example';
my $pw    = rand_pw();
my $uid   = $odoo->model('res.users')->create( { name => "OOM $stamp u", login => $login, email => $login, password => $pw, $groups_field => [ [ 6, 0, \@gu ] ] } );
spew( "$work/u.pw", "$pw\n" );
spew( "$work/u.conf", join( "\n", ( map { defined $cfg->get($_) ? "$_ = " . $cfg->get($_) : () } qw(url db ssl_ca_file runs_dir name) ),
    'allow_writes = 1', "login = $login", 'credential = password', "password_file = $work/u.pw" ) . "\n" );
my $upartner = $odoo->model('res.users')->read_one( $uid, ['partner_id'] )->{partner_id}[0];
my $me       = $odoo->model('res.users')->read_one( $odoo->uid, ['partner_id'] )->{partner_id};
my $thread   = $odoo->model('res.partner')->create( { name => "OOM $stamp thread" } );

sub ctx_of ($who) { $who eq 'admin' ? $ADMIN : Odoo::Ops::Context->new( config => Odoo::Ops::Config->load("$work/u.conf") ) }
sub run_as ( $who, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_of($who), params => \%p )->run }
sub apply_as ( $who, $plan ) {
    my $dir = tempdir( 'run-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx_of($who), $plan, dir => $dir );
}
sub revert_as ( $who, $res ) { Odoo::Ops::Runner->revert_plan( ctx_of($who), $res->to_hash->{journal} ) }
sub failure ($r) { my $f = $r->to_hash->{failed_changes}[0]; $f ? $f->{message} =~ s/\s+/ /gr : '' }
sub body_of ($mid) { $odoo->model('mail.message')->read_one( $mid, ['body'] )->{body} }
sub emptied ($mid) { my $b = body_of($mid) // ''; $b =~ s{<span class=["']o-mail-Message-edited["']\s*(?:/>|>\s*</span>)}{}g; return !length $b }
# post a note (or a comment) by message_post and return (result, message id from the journal)
sub post_as ( $who, %p ) {
    my $r = apply_as( $who, run_as( $who, 'test.postnote', model => 'res.partner', id => $thread, %p ) );
    return ( $r, undef ) if !$r->ok;
    my ($c) = grep { $_->{action} eq 'call' } @{ ( Odoo::Ops::Journal->read( $r->to_hash->{journal} ) )[1] };
    my $ret = $c->{returned};
    return ( $r, ref $ret eq 'ARRAY' ? $ret->[0] : $ret );
}

ok( $odoo->uid, 'the stamped records exist' );
my $ok = eval {
    # --- the author empties a note by discuss.delete -----------------------------------------------------------------
    my ( $r1, $n1 ) = post_as( admin => body => "<p>$stamp one</p>" );
    ok( $r1->ok, 'a note is posted by message_post' ) or diag failure($r1);
    like( $n1, qr/\A\d+\z/, 'the journal holds the id message_post answered' );
    is( $odoo->model('mail.message')->read_one( $n1, ['model'] )->{model}, 'res.partner', 'the message is on the record' );
    my $pl = run_as( admin => 'discuss.delete', message => $n1 );
    is_deeply( $pl->buckets, { delete => 1 }, 'the plan is one delete' );
    like( $pl->changes->[0]{line}, qr/empty message $n1 on res\.partner $thread \(OOM \Q$stamp\E thread\), written by .+, type comment, subtype Note, dated \d{4}-\d\d-\d\d /, 'the plan names the record, author, subtype and date' );
    my $rd = apply_as( admin => $pl );
    ok( $rd->ok, 'the delete applies' ) or diag failure($rd);
    ok( emptied($n1), 'the body reads empty' );
    ok( scalar @{ $odoo->model('mail.message')->search( [ [ 'id', '=', $n1 ] ] ) }, '... and the message record stays' );
    is_deeply( run_as( admin => 'discuss.delete', message => $n1 )->buckets, { 'already-empty' => 1 }, 'a second plan finds it empty' );
    is_deeply( revert_as( admin => $rd )->buckets, { irreversible => 1 }, 'the revert of the delete holds' );

    # --- the revert of a message_post ---------------------------------------------------------------------------------
    my ( $r2, $n2 ) = post_as( admin => body => "<p>$stamp two</p>" );
    my $rv = revert_as( admin => $r2 );
    is_deeply( $rv->buckets, { 'undo-post' => 1 }, 'the revert of message_post is one undo' );
    is( $rv->changes->[0]{handler}, 'discuss.delete', '... a discuss.delete' );
    my $ra = apply_as( admin => $rv );
    ok( $ra->ok, 'the revert applies' ) or diag failure($ra);
    ok( emptied($n2), 'the body reads empty' );

    # --- not the author -----------------------------------------------------------------------------------------------
    my ( $r3, $n3 ) = post_as( admin => body => "<p>$stamp three</p>" );
    my $held = run_as( u => 'discuss.delete', message => $n3 );
    is_deeply( $held->buckets, { 'not-author' => 1 }, 'a login that did not write the note is held not-author' ) or diag explain $held->changes;
    like( $held->changes->[0]{reason}, qr/message $n3 on res\.partner $thread \(OOM \Q$stamp\E thread\) was written by .+ and this login is not an administrator/, '... naming the author' );
    ok( !emptied($n3), '... and the note is as it was' );
    # the other way round: the login posts its own note, the administrator empties it
    my ( $r4, $n4 ) = post_as( u => body => "<p>$stamp four</p>" );
    if ( $r4->ok ) {
        like( run_as( admin => 'discuss.delete', message => $n4 )->changes->[0]{line}, qr/empty message $n4 on res\.partner/, 'the administrator may plan the delete of it' );
        is_deeply( run_as( u => 'discuss.delete', message => $n4 )->buckets, { delete => 1 }, 'the login empties its own note' );
        my $ru = apply_as( u => revert_as( u => $r4 ) );
        ok( $ru->ok, 'and reverts its own post' ) or diag failure($ru);
        ok( emptied($n4), '... to an empty body' );
    }
    else { fail('the login posts its own note') ; diag failure($r4) }

    # --- a comment that is not a note ---------------------------------------------------------------------------------
    my ( $r5, $n5 ) = post_as( admin => body => "<p>$stamp five</p>", note => 0 );
    ok( $r5->ok, 'a comment is posted' ) or diag failure($r5);
    my $cp = run_as( admin => 'discuss.delete', message => $n5 );
    if ( $series == 16 ) {
        is_deeply( $cp->buckets, { series => 1 }, 'Odoo 16 holds a comment that is not a note' );
        like( $cp->changes->[0]{reason}, qr/Odoo 16 refuses: Only logged notes can have their content updated on model 'res\.partner'/, '... in Odoo\'s words' );
        is_deeply( revert_as( admin => $r5 )->buckets, { series => 1 }, '... and so does the revert of its post' );
        # what Odoo itself says, over the route
        my $e = caught { Odoo::Ops::Discuss::Common::web_call( ctx_of('admin')->client, '/mail/message/update_content', { message_id => $n5, body => '', attachment_ids => [] } ) };
        like( msg($e), qr/Only logged notes can have their content updated/, 'the route itself refuses it, as the plan says' );
    }
    else {
        is_deeply( $cp->buckets, { delete => 1 }, "Odoo $series empties a comment as well as a note" );
        ok( apply_as( admin => $cp )->ok, '... and applies' );
        ok( emptied($n5), '... to an empty body' );
    }
    1;
};
my $err = $@;
ok( $ok, 'the run went through' ) or diag msg($err);

# --- clean up --------------------------------------------------------------------------------------------------------
eval { $odoo->model('res.users')->unlink( [$uid] ) };
eval { $odoo->model('res.partner')->unlink( [ $thread, $upartner ] ) };
is_deeply( $odoo->model('res.users')->search( [ [ 'login', 'like', lc($stamp) ] ] ), [], 'the stamped user is removed' );
is_deeply( $odoo->model('res.partner')->search( [ [ 'name', 'like', $stamp ] ], context => { active_test => JSON::PP::false } ), [], 'and the stamped partners' );

done_testing;
