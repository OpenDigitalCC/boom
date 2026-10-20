use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use HTTP::Tiny;

# mail-37 live, on a disposable Odoo 16 or 18 with mass_mailing and a mail catcher (Mailpit) behind its outgoing
# mail server: a message in three regional parts. Under a fresh stamp ten contacts on two lists, in
# several countries and none, get their country in bulk (mailing.contact_country); mailing.partition says
# the three parts cover them once and its counts equal the ones Odoo gives for the same filters asked by
# hand; one mailing per part is made (the same subject and lists, a country filter each), its mailing_domain
# read back as written and its total equal to the partition's; each part is sent and the catcher holds one
# mail per contact, to the part's own; an unsubscribe through a part's link opts the contact out of the
# mailing's lists; a done mailing whose traces are made outgoing and in error and whose mail is in
# exception says so (status, watch). Everything the stamp made is removed. Gated twice, like t/85: an ops
# config with allow_writes = 1 in ODOO_OOM_OPS_CONF and ODOO_OOM_LIVE_MAILING=1. ODOO_OOM_MAILCATCHER
# (default http://127.0.0.1:8025) is the catcher's address.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_MAILING=1 to run the live mailing pack' if ( $ENV{ODOO_OOM_LIVE_MAILING} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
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
    my $dir = tempdir( 'mail37-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ($op, %params) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }

my $odoo = Odoo::Client->new( map { $_ => $base_cfg->get($_) } grep { defined $base_cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
plan skip_all => 'mass_mailing is not installed' if !@{ $odoo->model('ir.module.module')->search_read( [ [ 'name', '=', 'mass_mailing' ], [ 'state', '=', 'installed' ] ], ['name'] ) };
plan skip_all => "the mailing pack is probed on Odoo 16 and 18, this is $series" if $series != 16 && $series != 18;
my $S16 = $series == 16;
# the subscription model: 16 mailing.contact.subscription, 18 mailing.subscription
my $submodel = $S16 ? 'mailing.contact.subscription' : 'mailing.subscription';
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'M37L' . substr( time, -5 );
my ( $la, $lb ) = ( "$stamp ListA", "$stamp ListB" );
my %addr = map { $_ => lc("$_.$stamp") . '@example.com' } qw(ann bob cat dan eve fay gus hal ivy jon);
my %on_a = map { $_ => 1 } qw(ann bob eve fay hal);
my %on_b = map { $_ => 1 } qw(cat dan fay gus ivy jon);
my %country = ( ann => 'AU', bob => 'JP', cat => 'US', dan => 'GB', fay => 'DE', gus => 'SG', hal => 'CA', ivy => 'BR' );    # eve and jon have none
my $html_file = File::Spec->catfile( 'docs', 'examples', 'mailing', 'newsletter.html' );
my $subject   = "$stamp Autumn news";
my $trig_base = do { my $t = $odoo->model('ir.cron.trigger')->search( [], order => 'id desc', limit => 1 ); $t->[0] // 0 };

sub names (@who) { [ map { ucfirst($_) . " $stamp" } @who ] }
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
sub body_of ($msg) { JSON::PP::decode_json( $http->get("$catcher/api/v1/message/$msg->{ID}")->{content} )->{HTML} }
sub raw_count ($dom) { $odoo->model('mailing.contact')->count($dom) }

# --- the contacts, their lists, their countries ------------------------------------------------------------------------
my ( $plan, $res ) = go( 'mailing.subscribe', list => $la, records => [ map { +{ name => ucfirst($_) . " $stamp", email => $addr{$_} } } grep { $on_a{$_} } sort keys %addr ] );
ok( $res->ok, 'ListA made with five contacts' ) or diag explain $res->to_hash->{failed_changes};
( $plan, $res ) = go( 'mailing.subscribe', list => $lb, records => [ map { +{ name => ucfirst($_) . " $stamp", email => $addr{$_} } } grep { $on_b{$_} } sort keys %addr ] );
ok( $res->ok, 'ListB made, fay already there' ) or diag explain $res->to_hash->{failed_changes};
my ($lida) = @{ $odoo->model('mailing.list')->search( [ [ 'name', '=', $la ] ] ) };
my ($lidb) = @{ $odoo->model('mailing.list')->search( [ [ 'name', '=', $lb ] ] ) };
is( scalar @{ $odoo->model('mailing.contact')->search( [ [ 'email', 'ilike', $stamp ] ] ) }, 10, 'ten contacts, one for fay on both lists' );

my @rows = map { +{ email => uc( $addr{$_} ), country => lc $country{$_} } } sort keys %country;
push @rows, { email => $addr{eve}, country => '' }, { email => $addr{jon}, country => 'ZZ' }, { email => "nobody.$stamp\@example.com", country => 'AU' };
$plan = run_op( 'mailing.contact_country', records => \@rows );
is_deeply( $plan->buckets, { set => 8, 'invalid-row' => 1, 'unknown-country' => 1, 'no-contact' => 1 }, 'contact_country: eight set, no country and an unknown code held, an unknown address skipped' ) or diag explain $plan->buckets;
$res = apply($plan);
ok( $res->ok, 'applied' ) or diag explain $res->to_hash->{failed_changes};
is( $res->to_hash->{verified}, 8, 'each write read back' );
my $ccode = sub ($who) {
    my ($c) = @{ $odoo->model('mailing.contact')->search_read( [ [ 'email', '=', $addr{$who} ] ], ['country_id'] ) };
    return $c && ref $c->{country_id} ? $odoo->model('res.country')->read( [ $c->{country_id}[0] ], ['code'] )->[0]{code} : undef;
};
is_deeply( { map { $_ => $ccode->($_) } sort keys %addr }, { %country, eve => undef, jon => undef }, 'Odoo holds each contact\'s country, and eve and jon none' );
$plan = run_op( 'mailing.contact_country', records => [ grep { length $_->{country} && $_->{country} ne 'ZZ' && $_->{email} !~ /nobody/ } @rows ] );
is_deeply( $plan->buckets, { same => 8 }, 'a second run plans same throughout' );

# --- the parts and the partition check ------------------------------------------------------------------------------------
my @apac = qw(AU JP SG MY);
my @amer = qw(US CA BR BM BZ);
my @parts = ( { name => 'apac', country_in => \@apac }, { name => 'americas', country_in => \@amer }, { name => 'emea', country_not_in => [ @apac, @amer ] } );
my $lists = "$la,$lb";
my $r = run_op( 'mailing.partition', lists => $lists, parts => \@parts );
is_deeply( [ map { $_->{contacts} } @{ $r->{parts} } ], [ 3, 3, 4 ], 'partition: apac 3, americas 3, emea 4' ) or diag explain $r;
is( $r->{whole}{contacts}, 10, 'ten contacts of the lists' );
ok( $r->{ok}, 'ok: every contact once' );
# the same filters asked of Odoo by hand, through the country's code and not the ids OOM wrote
my $in_lists = [ 'list_ids', 'in', [ $lida, $lidb ] ];
my @asked = (
    raw_count( [ $in_lists, [ 'country_id.code', 'in', \@apac ] ] ),
    raw_count( [ $in_lists, [ 'country_id.code', 'in', \@amer ] ] ),
    raw_count( [ $in_lists, '|', [ 'country_id', '=', JSON::PP::false ], [ 'country_id.code', 'not in', [ @apac, @amer ] ] ] ),
);
is_deeply( \@asked, [ 3, 3, 4 ], 'Odoo\'s own counts for the same filters, asked by hand' );
is( $asked[0] + $asked[1] + $asked[2], $r->{whole}{contacts}, 'which sum to the contacts of the lists' );
ok( !refused { run_op( 'mailing.partition', lists => $lists, parts => \@parts, check => 1 ) }, 'check passes' );
my $e = refused { run_op( 'mailing.partition', lists => $lists, parts => [ @parts[ 0, 1 ] ], check => 1 ) };
ok( $e && $e->code eq 'not-a-partition' && $e->message =~ /4 contact\(s\) in no part/, 'a gap is refused not-a-partition, naming how many' ) or diag $e;
$e = refused { run_op( 'mailing.partition', lists => $lists, parts => [ @parts[ 0, 1 ], { name => 'emea', country_not_in => [@apac] } ], check => 1 ) };
ok( $e && $e->code eq 'not-a-partition' && $e->message =~ /contact\(s\) in more than one part/, 'an overlap too' ) or diag $e;
$e = refused { run_op( 'mailing.create', subject => "$stamp bad", lists => $lists, body_file => $html_file, country_in => 'XX,AU' ) };
ok( $e && $e->kind eq 'usage' && $e->message =~ /unknown country code 'XX'/, 'an unknown country code is refused usage, naming it' ) or diag $e;

# --- one mailing per part -------------------------------------------------------------------------------------------------
my %mid;
for my $p (@parts) {
    my @arg = $p->{country_in} ? ( country_in => $p->{country_in} ) : ( country_not_in => $p->{country_not_in} );
    my ( $cplan, $cres ) = go( 'mailing.create', subject => $subject, lists => $lists, body_file => $html_file, @arg );
    ok( $cres->ok && $cres->to_hash->{not_verified} == 0, "part $p->{name}: made, and the domain read back as written" ) or diag explain $cres->to_hash;
    ($mid{ $p->{name} }) = @{ $cres->to_hash->{created}{'mailing.mailing'} };
    my $m = $odoo->model('mailing.mailing')->read( [ $mid{ $p->{name} } ], [qw(mailing_domain total contact_list_ids)] )->[0];
    is( $m->{mailing_domain}, $cplan->changes->[-1]{vals}{mailing_domain}, "part $p->{name}: Odoo holds the domain written" );
    my ($part) = grep { $_->{name} eq $p->{name} } @{ $r->{parts} };
    is( $m->{total}, $part->{contacts}, "part $p->{name}: the mailing's total, Odoo's own, is the partition's count ($part->{contacts})" );
    is_deeply( [ sort { $a <=> $b } @{ $m->{contact_list_ids} } ], [ $lida, $lidb ], "part $p->{name}: to both lists" );
}
is_deeply( run_op( 'mailing.create', subject => $subject, lists => $lists, body_file => $html_file, country_in => \@apac )->buckets, { exists => 1 }, 'the same part again is exists' );
my $dom_default = $odoo->model('mailing.mailing')->read( [ $mid{apac} ], ['mailing_domain'] )->[0]{mailing_domain};
my ( $dplan, $dres ) = go( 'mailing.create', subject => "$stamp default", lists => $lists, body_file => $html_file );
my ($mdef) = @{ $dres->to_hash->{created}{'mailing.mailing'} };
is( $odoo->model('mailing.mailing')->read( [$mdef], ['mailing_domain'] )->[0]{mailing_domain}, "[('list_ids', 'in', [$lida, $lidb])]", 'a mailing with no filter: Odoo\'s default is the lists term and no blacklist term' );
is( $odoo->model('mailing.mailing')->read( [$mdef], ['total'] )->[0]{total}, 10, '... whose total is every contact of the lists' );
# an update: the filter of the extra draft changes, and changing its lists drops it
$plan = run_op( 'mailing.create', mailing => $mdef, country_in => 'AU' );
is_deeply( [ sort keys %{ $plan->changes->[-1]{vals} } ], ['mailing_domain'], 'an update writes the domain' );
apply($plan);
is( $odoo->model('mailing.mailing')->read( [$mdef], ['total'] )->[0]{total}, 1, '... which Odoo counts: one contact in Australia' );
$plan = run_op( 'mailing.create', mailing => $mdef, lists => $la );
ok( ( grep { /changing the lists makes Odoo recompute the mailing's domain/ } @{ $plan->notes } ), 'changing the lists of a filtered draft says the filter is lost' );
apply($plan);
is( $odoo->model('mailing.mailing')->read( [$mdef], ['mailing_domain'] )->[0]{mailing_domain}, "[('list_ids', 'in', [$lida])]", 'and Odoo recomputed the domain from the lists' );
( $plan, $res ) = go( 'mailing.create', mailing => $mdef, lists => $lists, country_not_in => 'AU' );
ok( $res->ok && $res->to_hash->{not_verified} == 0, 'lists and a filter in one update: the filter stays' ) or diag explain $res->to_hash;
like( $odoo->model('mailing.mailing')->read( [$mdef], ['mailing_domain'] )->[0]{mailing_domain}, qr/'\|', \('country_id', '=', False\), \('country_id', 'not in', \[\d+\]\)\]\z/, '... as written' );

# --- send the parts to the catcher ----------------------------------------------------------------------------------------
my %part_of = ( ann => 'apac', bob => 'apac', gus => 'apac', cat => 'americas', hal => 'americas', ivy => 'americas', dan => 'emea', eve => 'emea', fay => 'emea', jon => 'emea' );
for my $name (qw(apac americas emea)) {
    my $sp = run_op( 'mailing.send', mailing => $mid{$name} );
    my $want = scalar grep { $part_of{$_} eq $name } keys %part_of;
    ok( ( grep { /to $want address\(es\)/ } @{ $sp->notes } ) && ( grep { /has its own domain/ } @{ $sp->notes } ), "part $name: mailing.send counts $want addresses, the part's" ) or diag explain $sp->notes;
    my ( $splan, $sres ) = go( 'mailing.send', mailing => $mid{$name}, now => 1 );
    ok( $sres->ok, "part $name: sent" ) or diag explain $sres->to_hash->{failed_changes};
}
my $msgs = catch( qq(subject:"$subject"), count => 10 );
my %got;
$got{ lc $_->{To}[0]{Address} }++ for @$msgs;
is_deeply( \%got, { map { $addr{$_} => 1 } keys %addr }, 'the catcher holds one mail for each of the ten contacts' ) or diag explain \%got;
for my $name (qw(apac americas emea)) {
    my $st = run_op( 'mailing.status', mailing => $mid{$name}, traces => 1 )->{rows}[0];
    is_deeply( [ sort map { $_->{email} } @{ $st->{traces} } ], [ sort map { $addr{$_} } grep { $part_of{$_} eq $name } keys %part_of ], "part $name: its traces are its own contacts" );
    is( $st->{state}, 'done', "part $name: done" );
    is( $st->{recipients}, $st->{sent}, "part $name: recipients equals sent" );
    is( $st->{recipients_now}, $st->{recipients}, "part $name: recipients_now equals Odoo's total" );
    ok( !$st->{still_to_go}{outgoing}{count} && !$st->{still_to_go}{error}{count}, "part $name: nothing still to go" ) or diag explain $st->{still_to_go};
}

# --- an unsubscribe through a part's link ---------------------------------------------------------------------------------
my $inst = HTTP::Tiny->new( timeout => 30, max_redirect => 0, verify_SSL => ( $base_cfg->get('ssl_verify') // 1 ) ? 1 : 0,
    ( $base_cfg->get('ssl_ca_file') ? ( SSL_options => { SSL_ca_file => $base_cfg->get('ssl_ca_file') } ) : () ) );
( my $base = $base_cfg->get('url') ) =~ s{/+\z}{};
my $opt_out = sub ($who, $list) {
    my ($c) = @{ $odoo->model('mailing.contact')->search( [ [ 'email', '=', $addr{$who} ] ] ) };
    my ($s) = @{ $odoo->model($submodel)->search_read( [ [ 'contact_id', '=', $c ], [ 'list_id', '=', $list ] ], ['opt_out'] ) };
    return $s ? ( $s->{opt_out} ? 1 : 0 ) : undef;
};
for my $who (qw(bob fay)) {
    my ($msg) = @{ catch( qq(subject:"$subject" to:"$addr{$who}") ) };
    ok( $msg, "$who: has a mail" ) or next;
    my ($link) = body_of($msg) =~ m{href="([^"]*confirm_unsubscribe[^"]*)"};
    ( $link //= '' ) =~ s/&amp;/&/g;
    my ( $id, $q ) = $link =~ m{/mailing/(\d+)/confirm_unsubscribe\?(.*)\z};
    is( $id, $mid{ $part_of{$who} }, "$who: the link is of the $part_of{$who} part" );
    my $lists_of = $who eq 'fay' ? [ $lida, $lidb ] : [ $lida ];
    is_deeply( [ map { $opt_out->( $who, $_ ) } @$lists_of ], [ (0) x @$lists_of ], "$who: subscribed before" );
    # 16 serves the opt-out at /mail/mailing/<id>/unsubscribe, 18 at /mailing/<id>/unsubscribe (the link in the mail is its confirm_unsubscribe page)
    my $g = $inst->get( ( $S16 ? "$base/mail/mailing/$id/unsubscribe?$q" : "$base/mailing/$id/unsubscribe?$q" ) );
    ok( $g->{success}, "$who: the unsubscribe link answers " . ( $g->{status} // '' ) ) or diag $g->{content};
    is_deeply( [ map { $opt_out->( $who, $_ ) } @$lists_of ], [ (1) x @$lists_of ], "$who: opted out of the mailing's list" . ( @$lists_of > 1 ? 's' : '' ) );
}
is( $opt_out->( 'ann', $lida ), 0, 'a contact of the same part who did not click is still subscribed' );
is( $opt_out->( 'dan', $lidb ), 0, 'and one of another part' );
my $oc = run_op( 'mailing.contacts', list => $la, opted_out => 1 );
is_deeply( [ sort map { lc $_->{email} } @{ $oc->{rows} } ], [ sort map { $addr{$_} } qw(bob fay) ], 'mailing.contacts reads the opt-outs of ListA' );
# the next part of a message is partitioned on the contacts that remain: an opted-out contact is still a contact of its part
$r = run_op( 'mailing.partition', lists => $lists, parts => \@parts );
ok( $r->{ok} && $r->{whole}{contacts} == 10, 'the partition still covers the ten contacts (an opted-out contact stays one)' );

# --- a done mailing with mail still to go -----------------------------------------------------------------------------------
{
    my $mid = $mid{apac};
    my @tr = @{ $odoo->model('mailing.trace')->search_read( [ [ 'mass_mailing_id', '=', $mid ] ], [ 'email', 'trace_status' ], order => 'id asc' ) };
    is( scalar @tr, 3, 'the apac mailing has three traces' );
    $odoo->model('mailing.trace')->write( [ $tr[0]{id} ], { trace_status => 'outgoing' } );
    $odoo->model('mailing.trace')->write( [ $tr[1]{id} ], { trace_status => 'error', failure_type => 'mail_smtp' } );
    # on the mailing's own thread, so that deleting the mailing deletes the mail too (a mail with no document cannot be deleted, even by the administrator)
    my $mail = $odoo->model('mail.mail')->create( { mailing_id => $mid, model => 'mailing.mailing', res_id => $mid, state => 'exception', email_to => "exc.$stamp\@example.com", subject => $subject, body_html => '<p>x</p>' } );
    my $row = run_op( 'mailing.status', mailing => $mid )->{rows}[0];
    is( $row->{state}, 'done', 'Odoo still calls it done' );
    my $s = $row->{still_to_go};
    is_deeply( [ $s->{outgoing}{count}, $s->{error}{count}, $s->{exception}{count} ], [ 1, 1, 1 ], 'status: one outgoing, one in error, one mail in exception' ) or diag explain $s;
    is_deeply( $s->{outgoing}{emails}, [ $tr[0]{email} ], 'the outgoing address is named' );
    is_deeply( $s->{error}{failure_types}, { mail_smtp => 1 }, 'the failure type is named' );
    is_deeply( $s->{exception}{emails}, ["exc.$stamp\@example.com"], 'and the mail in exception' );
    is( $row->{scheduled}, 1, 'Odoo\'s own counter agrees: scheduled 1' );
    is( $row->{failed}, 1, '... and failed 1' );

    my $buf = '';
    open my $fh, '>', \$buf;
    my $tool = Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh );
    is( $tool->watch( mailing => $mid, until => 'done', timeout => 5, interval => 2 ), 1, 'watch --until done does not call it reached: exit 1' );
    like( $buf, qr/timed out after 5s: Odoo calls mailing $mid done, but 1 trace\(s\) are still outgoing/, 'and says why it stopped' );
    like( $buf, qr/outgoing 1: \Q$tr[0]{email}\E/, 'naming the address' );
    $odoo->model('mailing.trace')->write( [ $tr[0]{id} ], { trace_status => 'sent' } );
    $buf = '';
    open $fh, '>', \$buf;
    $tool = Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh );
    is( $tool->watch( mailing => $mid, until => 'done', timeout => 5, interval => 2 ), 0, 'once nothing is outgoing, watch reaches done' );
    like( $buf, qr/reached: done/, 'reached' );
    like( $buf, qr/error 1: \Q$tr[1]{email}\E \(mail_smtp 1\)/, 'and tells the trace in error' );
    $buf = '';
    open $fh, '>', \$buf;
    $tool = Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh );
    $tool->status( mailing => $mid );
    like( $buf, qr/still to go: 1 error, 1 exception/, 'status prints it under the counters' );
}

# --- the tool: prepare a part from a parts file --------------------------------------------------------------------------
{
    my $dir = tempdir( CLEANUP => 1 );
    open my $pf, '>', "$dir/parts.json" or die;
    print {$pf} JSON::PP::encode_json( \@parts );
    close $pf;
    my $buf = '';
    open my $fh, '>', \$buf;
    my $tool = Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh );
    is( $tool->prepare( list => $lists, subject => "$stamp second message", body => $html_file, parts => "$dir/parts.json", part => 'americas' ), 0, 'oom-mailshot prepare --parts --part' );
    like( $buf, qr/the parts cover every contact of the lists once/, 'it read the partition first' );
    like( $buf, qr/audience: Odoo counts 3 contact\(s\) for the mailing's domain/, 'and the audience is Odoo\'s count for the part' );
    my ($id) = $buf =~ /ids: mailing (\d+)/;
    is( $odoo->model('mailing.mailing')->read( [$id], ['total'] )->[0]{total}, 3, 'Odoo\'s total agrees' );
    $buf = '';
    open $fh, '>', \$buf;
    $tool = Odoo::Tools::Mailshot->new( config => $cfg, conf => $conf_path, out => $fh );
    is( $tool->partition( list => $lists, parts => "$dir/parts.json", check => 1 ), 0, 'oom-mailshot partition --check' );
    like( $buf, qr/part emea: 4 contact\(s\)/, 'prints the parts' );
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
