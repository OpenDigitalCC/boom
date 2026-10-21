use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use HTTP::Tiny;

# mail-41 live, on a disposable Odoo 16 or 18 with mass_mailing and a mail catcher (Mailpit) behind its outgoing
# mail server: slices of one part, each scheduled in Odoo's queue. Under a fresh stamp thirty contacts on one list
# (eighteen in Australia, twelve in Japan) get their country in bulk; mailing.partition with slices=7 cuts the two
# parts and each slice's count equals Odoo's own search_count for the stored domain of its mailing; the tool's
# prepare --slices --first --every makes a draft per slice (one plan, the subject unchanged, each at its own
# time) and with --yes queues each with a schedule far in the future, so Odoo's cron sends none; the queued slices
# are cancelled; a contact made after planning reaches the slice with no upper bound and no other; the tool's
# status groups the slices of a part; one slice is sent to the catcher and mails exactly its contacts. Everything
# the stamp made is removed. Gated twice, like t/139: an ops config with allow_writes = 1 in ODOO_OOM_OPS_CONF and
# ODOO_OOM_LIVE_MAILING=1. ODOO_OOM_MAILCATCHER (default http://127.0.0.1:8025) is the catcher's address.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live mailing pack' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Mailing::Common;
use Odoo::Tools::Mailshot;

my $base_cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$base_cfg->allow_writes;
my $runs = $base_cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $catcher = $ENV{ODOO_OOM_MAILCATCHER} // 'http://127.0.0.1:8025';
my $http = HTTP::Tiny->new( timeout => 15 );
plan skip_all => "no mail catcher at $catcher" if !$http->get("$catcher/api/v1/info")->{success};

my $cfg = Odoo::Ops::Config->new( %$base_cfg, approval => 'self', mailcatcher => $catcher, actor => 'live-test' );
my $reg = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $base_cfg ) }
sub run_op ($op, %params) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'mail41-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ($op, %params) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }

my $odoo = Odoo::Client->new( map { $_ => $base_cfg->get($_) } grep { defined $base_cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => 'mass_mailing is not installed' if !@{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] ) };
plan skip_all => "the mailing pack is probed on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'M41L' . substr( time, -5 );
my $list  = "$stamp List";
my @au    = map { sprintf 'au%02d', $_ } 1 .. 18;
my @jp    = map { sprintf 'jp%02d', $_ } 1 .. 12;
my %addr  = map { $_ => lc("$_.$stamp") . '@example.com' } @au, @jp;
my $html_file = File::Spec->catfile( 'docs', 'examples', 'mailing', 'newsletter.html' );
my $subject   = "$stamp Winter news";
my $far       = '2027-03-01 10:00:00';    # the slices are queued for this day: Odoo's cron has nothing to send before it
my $trig_base = do { my $t = $odoo->model('ir.cron.trigger')->search( [], order => 'id desc', limit => 1 ); $t->[0] // 0 };

sub catch ($q, %o) {
    ( my $enc = $q ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
    my $want = $o{count} // 1;
    my $d;
    for ( 1 .. 30 ) {
        my $r = $http->get("$catcher/api/v1/search?query=$enc&limit=200");
        $d = $r->{success} ? JSON::PP::decode_json( $r->{content} ) : { messages => [], messages_count => 0 };
        last if $d->{messages_count} >= $want;
        select undef, undef, undef, 0.5;
    }
    return $d->{messages};
}
# Odoo's own count for a stored domain text, asked of the model (the domain read the way the client sends it)
sub odoo_count ($dom) { $odoo->model('mailing.contact')->count( Odoo::Ops::Mailing::Common::parse_domain($dom) ) }
sub tool ($buf, %o) { open my $fh, '>', $buf; return Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh, %o ) }

# --- the contacts and their countries ---------------------------------------------------------------------------------------
my ( $plan, $res ) = go( 'mailing.subscribe', list => $list, records => [ map { +{ name => uc($_) . " $stamp", email => $addr{$_} } } @au, @jp ] );
ok( $res->ok, 'a list of thirty contacts' ) or diag explain $res->to_hash->{failed_changes};
my ($lid) = @{ $odoo->model('mailing.list')->search( [ [ 'name', '=', $list ] ] ) };
is( $odoo->model('mailing.contact')->count( [ [ 'email', 'ilike', $stamp ] ] ), 30, 'thirty contacts' );
( $plan, $res ) = go( 'mailing.contact_country', records => [ ( map { +{ email => $addr{$_}, country => 'AU' } } @au ), ( map { +{ email => $addr{$_}, country => 'JP' } } @jp ) ] );
ok( $res->ok && $res->to_hash->{verified} == 30, 'eighteen in Australia, twelve in Japan, each write read back' ) or diag explain $res->to_hash;

# --- S-1: the cut points ------------------------------------------------------------------------------------------------
my @parts = ( { name => 'au', country_in => ['AU'] }, { name => 'rest', country_not_in => ['AU'] } );
my $r = run_op( 'mailing.partition', lists => $list, parts => \@parts, slices => 7 );
ok( $r->{ok}, 'two parts, a partition' ) or diag explain $r->{whole};
my ( $pau, $prest ) = @{ $r->{parts} };
is_deeply( [ map { $_->{count} } @{ $pau->{slices} } ], [ 7, 7, 4 ], 'au: eighteen cut every seven' );
is_deeply( [ map { $_->{count} } @{ $prest->{slices} } ], [ 7, 5 ], 'rest: twelve cut every seven' );
for my $p ( $pau, $prest ) {
    my @s = @{ $p->{slices} };
    ok( !defined $s[0]{from_id} && !defined $s[-1]{before_id}, "$p->{name}: the first slice is open below and the last above" );
    is_deeply( [ map { $s[$_]{before_id} } 0 .. $#s - 1 ], [ map { $s[$_]{from_id} } 1 .. $#s ], "$p->{name}: each slice ends where the next begins" );
    like( $p->{slices_note}, qr/headroom \d+/, "$p->{name}: the note gives the last slice's headroom" );
    my $sum = 0;
    for my $sl (@s) {
        my $dom = Odoo::Ops::Mailing::Common::slice_domain( $p->{domain}, $sl->{from_id}, $sl->{before_id} );
        my $n = odoo_count($dom);
        $sum += $n;
        is( $n, $sl->{count}, "$p->{name} slice $sl->{n}: Odoo's own search_count for its range is $sl->{count}" );
    }
    is( $sum, $p->{contacts}, "$p->{name}: the slices hold every contact of the part once" );
}
like( $pau->{slices_note}, qr/slice 3 holds 4 now, headroom 3/, 'au: the last slice holds four with room for three' );

# --- S-2: mailing.create with a slice -------------------------------------------------------------------------------------
{
    my $sl = $pau->{slices}[1];
    my @arg = ( subject => "$stamp direct", lists => $list, body_file => $html_file, country_in => 'AU', slice => { from_id => $sl->{from_id}, before_id => $sl->{before_id} } );
    my $p = run_op( 'mailing.create', @arg );
    ok( ( grep { /slice: contacts with id [\d,]+ or more and below [\d,]+ of the part/ } @{ $p->notes } ) && ( grep { /Odoo's own domain gives 7 contact\(s\) now/ } @{ $p->notes } ), 'the plan states the range in words and the count Odoo gives' ) or diag explain $p->notes;
    my $dres = apply($p);
    ok( $dres->ok && $dres->to_hash->{not_verified} == 0, 'applied, and the domain read back as written' ) or diag explain $dres->to_hash;
    my ($mid) = @{ $dres->to_hash->{created}{'mailing.mailing'} };
    my $m = $odoo->model('mailing.mailing')->read( [$mid], [qw(mailing_domain total)] )->[0];
    is( $m->{mailing_domain}, $p->changes->[-1]{vals}{mailing_domain}, 'Odoo holds the domain written' );
    is( $m->{total}, 7, 'its total, Odoo\'s own, is the slice\'s seven' );
    my $e = refused { run_op( 'mailing.create', @arg[ 0 .. 5 ], slice => { from_id => 9, before_id => 9 } ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /from_id 9 is not below before_id 9/, 'a range that holds nothing is refused usage' ) or diag $e;
    $odoo->model('mailing.mailing')->unlink( [$mid] );
}

# --- S-3: the tool prepares the slices --------------------------------------------------------------------------------------
my $dir = tempdir( CLEANUP => 1 );
open my $pf, '>', "$dir/parts.json" or die;
print {$pf} JSON::PP::encode_json( \@parts );
close $pf;
my %mids;
for my $name (qw(au rest)) {
    my $buf = '';
    my $t = tool( \$buf, yes => 1 );
    is( $t->prepare( list => $list, subject => $subject, body => $html_file, parts => "$dir/parts.json", part => $name, slices => 7, first => $far, every => 60 ), 0,
        "prepare --slices 7 --first --every --yes, part $name" ) or diag $buf;
    my $out = $buf;
    like( $out, qr/== slices of part \Q$name\E \(mailing\.create, \d draft\(s\)\)/, "$name: one plan for all the slices" );
    like( $out, qr/\Q$far\E/, "$name: with the first time in it" );
    $mids{$name} = $t->result->{ids}{mailing};
    my $part = $name eq 'au' ? $pau : $prest;
    is( scalar @{ $mids{$name} }, scalar @{ $part->{slices} }, "$name: a draft per slice" );
    my @st = map { run_op( 'mailing.status', mailing => $_ )->{rows}[0] } @{ $mids{$name} };
    is_deeply( [ map { $_->{subject} } @st ], [ ($subject) x @st ], "$name: the subject the recipient sees is unchanged" );
    is_deeply( [ map { $_->{state} } @st ], [ ('in_queue') x @st ], "$name: each slice is in Odoo's queue" );
    my @when = map { Odoo::Ops::Mailing::Common::odoo_time( Odoo::Ops::Mailing::Common::epoch($far) + 3600 * $_ ) } 0 .. $#st;
    is_deeply( [ map { $_->{schedule_date} } @st ], \@when, "$name: at its own time, an hour apart" );
    is_deeply( [ map { $_->{recipients} } @st ], [ map { $_->{count} } @{ $part->{slices} } ], "$name: Odoo's total for each is the partition's count" );
    is_deeply( [ map { $_->{recipients_now} } @st ], [ map { $_->{count} } @{ $part->{slices} } ], "$name: and recipients_now" );
    ok( ( grep { defined $_->{queue_due} } @st ), "$name: status says when the cron moves a queued mailing" );
    is_deeply( [ map { $odoo->model('mailing.mailing')->read( [$_], ['mailing_domain'] )->[0]{mailing_domain} } @{ $mids{$name} } ],
        [ map { Odoo::Ops::Mailing::Common::slice_domain( $part->{domain}, $_->{from_id}, $_->{before_id} ) } @{ $part->{slices} } ], "$name: each domain is the part's with its range" );
}
is( scalar @{ $odoo->model('mailing.trace')->search( [ [ 'mass_mailing_id', 'in', [ map { @$_ } values %mids ] ] ] ) }, 0, 'no trace: not one mail was made' );

# a repeat is refused, not queued twice
{
    my $buf = '';
    my $t = tool( \$buf, yes => 1 );
    my $e = refused { $t->prepare( list => $list, subject => $subject, body => $html_file, parts => "$dir/parts.json", part => 'au', slices => 7, first => $far, every => 60 ) };
    ok( $e && $e->code eq 'sent-before' && $e->message =~ /in_queue/, 'prepare --yes again is refused sent-before: the slice is queued already' ) or diag $e;
}

# the tool's status groups the slices of the part
{
    my $buf = '';
    my $t = tool( \$buf );
    is( $t->status( mailing => $mids{au}[1] ), 0, 'status of the middle slice of au' );
    like( $buf, qr/part: this mailing is slice 2 of 3 of one message/, 'groups it with the others' );
    like( $buf, qr/slice 1  mailing $mids{au}[0]  in_queue  scheduled for \Q$far\E  recipients 7/, 'each with its state and schedule' );
    like( $buf, qr/slice 3  mailing $mids{au}[2]  in_queue .* recipients 4/, 'to the last' );
    unlike( $buf, qr/do not meet/, 'the ranges meet end to end' );
    like( $buf, qr/mailing $mids{au}[1]: in_queue/, 'and the mailing itself is as before' );
}

# a contact made after planning reaches the last slice of its part and no other
{
    my ( $np, $nr ) = go( 'mailing.subscribe', list => $list, records => [ { name => "AU late $stamp", email => "au.late.$stamp\@example.com" } ] );
    ok( $nr->ok, 'a contact made after planning' );
    go( 'mailing.contact_country', records => [ { email => "au.late.$stamp\@example.com", country => 'AU' } ] );
    my @tot = map { $odoo->model('mailing.mailing')->read( [$_], ['total'] )->[0]{total} } @{ $mids{au} };
    is_deeply( \@tot, [ 7, 7, 5 ], 'it is in the au slice with no upper bound (Odoo\'s total 4 -> 5) and in no other' );
    my @rest = map { $odoo->model('mailing.mailing')->read( [$_], ['total'] )->[0]{total} } @{ $mids{rest} };
    is_deeply( \@rest, [ 7, 5 ], 'and not in the rest part' );
    my $row = run_op( 'mailing.status', mailing => $mids{au}[2] )->{rows}[0];
    is( $row->{recipients_now}, 5, 'recipients_now counts it' );
    my $again = run_op( 'mailing.partition', lists => $list, parts => \@parts, slices => 7 );
    is_deeply( [ map { $_->{count} } @{ $again->{parts}[0]{slices} } ], [ 7, 7, 5 ], 'and a new partition reads the same cut points with one more in the last' );
    is( $again->{parts}[0]{slices}[2]{from_id}, $pau->{slices}[2]{from_id}, 'the cut points did not move' );
}

# cancelled: the queue is emptied and nothing was sent
for my $name (qw(au rest)) {
    for my $mid ( @{ $mids{$name} } ) {
        my ( undef, $c ) = go( 'mailing.cancel', mailing => $mid );
        ok( $c->ok, "mailing $mid: cancelled" ) or diag explain $c->to_hash->{failed_changes};
    }
    is_deeply( [ map { $odoo->model('mailing.mailing')->read( [$_], ['state'] )->[0]{state} } @{ $mids{$name} } ], [ ('draft') x @{ $mids{$name} } ], "$name: back to draft" );
}
is( scalar @{ $odoo->model('mailing.trace')->search( [ [ 'mass_mailing_id', 'in', [ map { @$_ } values %mids ] ] ] ) }, 0, 'still no trace' );
my $caught0 = catch( qq(subject:"$subject"), count => 1 );

# one slice is sent, to the catcher only: it mails exactly its contacts
{
    my $mid = $mids{rest}[1];
    my $sp = run_op( 'mailing.send', mailing => $mid );
    ok( ( grep { /to 5 address\(es\)/ } @{ $sp->notes } ) && ( grep { /has its own domain/ } @{ $sp->notes } ), 'mailing.send counts the slice\'s five addresses' ) or diag explain $sp->notes;
    my ( $splan, $sres ) = go( 'mailing.send', mailing => $mid, now => 1 );
    ok( $sres->ok, 'the second slice of rest is sent' ) or diag explain $sres->to_hash->{failed_changes};
    my $msgs = catch( qq(subject:"$subject"), count => 5 );
    my %got;
    $got{ lc $_->{To}[0]{Address} }++ for @$msgs;
    my $sl = $prest->{slices}[1];
    my @want = map { $addr{$_} } @jp[ 7 .. 11 ];
    is_deeply( [ sort keys %got ], [ sort @want ], 'the catcher holds one mail for each contact of the slice, and for no other' ) or diag explain \%got;
    my $st = run_op( 'mailing.status', mailing => $mid, traces => 1 )->{rows}[0];
    is_deeply( [ sort map { $_->{email} } @{ $st->{traces} } ], [ sort @want ], 'its traces are its contacts' );
    is( $st->{state}, 'done', 'done' );
    ok( !$st->{still_to_go}{outgoing}{count} && !$st->{still_to_go}{error}{count}, 'nothing still to go' ) or diag explain $st->{still_to_go};
    my $first = run_op( 'mailing.status', mailing => $mids{rest}[0] )->{rows}[0];
    is( $first->{state}, 'draft', 'the other slice is untouched' );
}

# --- clean up what the stamp made -------------------------------------------------------------------------------------
END {
    return if !$odoo || !defined $stamp;
    local $?;
    eval {
        my $mm = $odoo->model('mailing.mailing');
        my @ids = @{ $mm->search( [ [ 'subject', 'ilike', $stamp ] ], context => { active_test => JSON::PP::false } ) };
        $mm->unlink( \@ids ) if @ids;
        my $cm = $odoo->model('mailing.contact');
        my $cs = $cm->search( [ [ 'email', 'ilike', $stamp ] ] );
        $cm->unlink($cs) if @$cs;
        my $ls = $odoo->model('mailing.list')->search( [ [ 'name', 'ilike', $stamp ] ], context => { active_test => JSON::PP::false } );
        $odoo->model('mailing.list')->unlink($ls) if @$ls;
        my $ts = $odoo->model('res.partner.category')->search( [ [ 'name', 'like', $stamp ] ] );
        $odoo->model('res.partner.category')->unlink($ts) if @$ts;
        my $tr = $odoo->model('ir.cron.trigger')->search( [ [ 'id', '>', $trig_base // 0 ], [ 'call_at', '>', time_now_odoo() ] ] );
        $odoo->model('ir.cron.trigger')->unlink($tr) if @$tr;
    };
    diag("cleanup: $@") if $@;
    eval {
        my $q = qq(subject:"$stamp");
        ( my $enc = $q ) =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ge;
        $http->request( 'DELETE', "$catcher/api/v1/search?query=$enc" );
    };
}
sub time_now_odoo () { my @g = gmtime time; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $g[5] + 1900, $g[4] + 1, @g[ 3, 2, 1, 0 ] }

done_testing;
