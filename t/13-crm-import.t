use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Match;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Source;
use Odoo::Test::FakeOdoo;
use Odoo::Test::CRMFixture qw(crm_fields);

sub caught :prototype(&) { my $c = shift; local $@; eval { $c->(); 1 } ? undef : $@ }

my $tmp = tempdir( CLEANUP => 1 );

sub spew ($path, $text) {
    open my $fh, '>:raw', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
}

# --- match ------------------------------------------------------------------------

{
    my $m = Odoo::Ops::Match->new( keys => [qw(email phone)], phone_cc => '44' );
    is_deeply( [ $m->norm_phones('07700 900123 / +44 (0)20 7946 0000 or 0044 113 496 0001') ],
        [ '+447700900123', '+4402079460000', '+441134960001' ], 'phones split and normalised' );
    is_deeply( [ $m->norm_phones('ext 12') ], [], 'too-short numbers ignored' );
    is_deeply( [ Odoo::Ops::Match::norm_email(' A@One.Example ') ], ['a@one.example'], 'email normalised' );
    is_deeply( [ Odoo::Ops::Match::norm_email('not an email') ], [], 'non-email ignored' );

    $m->add( 1, { email => 'a@one.example' } );
    $m->add( 2, { phone => '07700 900123' } );
    $m->add( 3, { email => 'anna@one.example' } );
    is( $m->find( { email => 'A@ONE.example' } )->{status}, 'one', 'exact email match' );
    is( $m->find( { email => 'a@one.exampl' } )->{status}, 'none', 'no substring matching' );
    is( $m->find( { email => 'na@one.example' } )->{status}, 'none', 'no suffix matching' );
    is( $m->find( { phone => '+44 7700 900123' } )->{ids}[0], 2, 'national and international forms join' );
    my $r = $m->find( { email => 'a@one.example', phone => '07700900123' } );
    is( $r->{status}, 'many', 'keys pointing at different records are ambiguous' );
    is_deeply( $r->{ids}, [ 1, 2 ], 'naming both' );
    ok( caught { Odoo::Ops::Match->new( keys => ['name'] ) }, 'unknown match key refused' );
}

# --- the source fixture -----------------------------------------------------------

my $dir = "$tmp/source/records";
make_path($dir);

my @records = (
    [ 'r1', { name => 'Ann One',   email => 'A@ONE.example', phone => '07700 900001', company => 'Open Digital', interest => 'wants hosting' } ],
    [ 'r2', { name => 'Bob Two',   email => 'b@two.example', company => '' } ],
    [ 'r3', { name => 'Cy Three',  email => 'c@three.example', phone => '07700 900003' } ],
    [ 'r4', { name => 'Di Four',   email => 'd@four.example', company => 'Open Digital; Contoso', interest => "line one\nline two & more" } ],
    [ 'r5', { name => 'Di Again',  email => 'D@four.example' } ],
    [ 'r6', { name => 'No Key' } ],
    [ 'r7', { name => 'Self Test', email => 'me@ours.example' }, ['self_test'] ],
    [ 'r8', { name => 'Staged',    email => 'e@five.example', stage => 'Nonexistent' } ],
    [ 'r9', { name => '',          email => 'f@six.example' } ],
);
for my $r (@records) {
    my ( $key, $data, $flags ) = @$r;
    spew( "$dir/$key.json", Odoo::Ops::json()->encode( {
        source => { key => $key }, flags => $flags // [], data => $data } ) );
}
spew( "$dir/notes.txt", "not a record\n" );

my $mapping = "$tmp/source/mapping.yaml";
spew( $mapping, <<'YAML' );
source: demo-expo
target: lead
reader:
  kind: json-dir
  path: records
  record: data
  key: source.key
  flags: flags
hold_flags: [self_test]
match:
  keys: [email, phone]
  phone_cc: 44
fields:
  title:
    from: name
    transform: [trim]
  contact_name:
    from: name
    transform: [trim]
  email:
    from: email
    transform: [trim, lower]
  phone:
    from: phone
    transform: [trim, blank_undef]
  tags:
    from: company
    transform: ["split:;", trim]
    add: [Demo Expo]
  source:
    const: Demo Expo
  stage:
    from: stage
  notes:
    template: "[% interest %]"
    on_match: append
YAML

{
    my $src  = Odoo::Ops::Source->load($mapping);
    my $rows = $src->rows;
    is( scalar @$rows, 9, 'every record read, the stray file ignored' );
    my %by = map { $_->{key} => $_ } @$rows;
    is( $by{r7}{held}, 'flag:self_test', 'self_test row held, not dropped' );
    is( $by{r1}{values}{email}, 'a@one.example', 'transforms applied' );
    is_deeply( $by{r4}{values}{tags}, [ 'Open Digital', 'Contoso', 'Demo Expo' ], 'split, trim, add' );
    is_deeply( $by{r2}{values}{tags}, ['Demo Expo'], 'empty checklist still gets the constant tag' );
    is( $by{r2}{values}{phone}, undef, 'missing value undef' );
    is( $by{r4}{values}{notes}, "line one\nline two & more", 'template rendered over the record' );
    {
        spew( "$tmp/key.yaml", "source: k\ntarget: lead\nreader: {kind: json-dir, path: source/records, record: data, key: source.key}\n"
                . "fields:\n  title: {template: \"row [% source_key %]\"}\n" );
        my ($r1) = grep { $_->{key} eq 'r1' } @{ Odoo::Ops::Source->load("$tmp/key.yaml")->rows };
        is( $r1->{values}{title}, 'row r1', 'source_key reaches templates' );
    }

    my $bad = "$tmp/bad.yaml";
    spew( $bad, "source: x\ntarget: lead\nreader: {kind: csv, path: x}\nfields:\n  a: {from: b, transform: [shout]}\n" );
    like( caught { Odoo::Ops::Source->load($bad) }, qr/unknown transform 'shout'/, 'unknown transform refused' );
}

# CSV reader
{
    spew( "$tmp/list.csv", "\x{EF}\x{BB}\x{BF}Name,E-mail\nZed,z\@seven.example\n,\n" );
    spew( "$tmp/csv.yaml", "source: c\ntarget: lead\nreader: {kind: csv, path: list.csv}\n"
            . "fields:\n  email: {from: E-mail}\n  title: {from: Name}\n" );
    my $rows = Odoo::Ops::Source->load("$tmp/csv.yaml")->rows;
    is( scalar @$rows, 1, 'csv: blank rows skipped' );
    is( $rows->[0]{values}{title}, 'Zed', 'csv: BOM stripped from the header' );
    is( $rows->[0]{key}, 'row1', 'csv: positional key without a key column' );
}

# --- plan, apply, re-plan -----------------------------------------------------------

my %records = (
    'crm.tag'    => [ { id => 1, name => 'OXP 2025' }, { id => 2, name => 'contoso' } ],
    'crm.stage'  => [ { id => 1, name => 'New' } ],
    'utm.source' => [],
    'crm.lead'   => [
        { id => 1, name => 'Old A',  email_from => 'a@one.example', tag_ids => [1], description => '<p>met at OXP</p>' },
        { id => 2, name => 'Old B',  email_from => 'b@two.example', active => 0 },
        { id => 3, name => 'Old C1', email_from => 'c@three.example' },
        { id => 4, name => 'Old C2', phone => '+44 7700 900003' },
    ],
);

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new(
            url => 'https://odoo.example', db => 'd', login => 'l', runs_dir => "$tmp/runs", %conf,
        ),
        credential => { login => 'l', api_key => 'k' },
        transport  => $fake,
        retries    => [0],
        now        => sub { 1790000000 },
    );
}

my $reg  = Odoo::Ops::Registry->new;
my $fake = Odoo::Test::FakeOdoo->new( fields => crm_fields(), records => \%records );

my $plan = $reg->class_for('crm.import')->new( ctx => ctx_for($fake), params => { mapping => $mapping } )->run;
isa_ok( $plan, 'Odoo::Ops::Plan', 'import plans' );
is( scalar @{ $fake->object_calls('create') } + scalar @{ $fake->object_calls('write') }, 0,
    'planning sent no create or write' );

is_deeply(
    $plan->buckets,
    {   update                => 1,    # r1
        'matches-archived'    => 1,    # r2
        ambiguous             => 1,    # r3
        create                => 1,    # r4
        'duplicate-in-source' => 1,    # r5
        'no-key'              => 1,    # r6
        'held-flag'           => 1,    # r7
        unresolved            => 1,    # r8
        invalid               => 1,    # r9
        'new-tag'             => 2,    # Open Digital, Demo Expo (contoso exists)
        'new-source'          => 1,    # Demo Expo
    },
    'every row in exactly one bucket, support creates separate'
);

my %c = map { ( $_->{key} // $_->{ref} ) => $_ } @{ $plan->changes };
{
    my $u = $c{'src:r1'};
    is( $u->{id}, 1, 'r1 updates lead 1' );
    is( $u->{vals}{phone}, '07700 900001', 'fill: empty phone set' );
    ok( !exists $u->{vals}{email_from}, 'fill: existing email left alone' );
    ok( !exists $u->{vals}{name}, 'fill: existing title left alone' );
    is( $u->{vals}{description}, '<p>met at OXP</p><p>wants hosting</p>', 'append: note added as html' );
    is_deeply( $u->{vals}{tag_ids},
        [ [ 4, { '$ref' => 'tag:open digital' }, 0 ], [ 4, { '$ref' => 'tag:demo expo' }, 0 ] ],
        'tags added, never replaced; new ones by ref' );
    is_deeply( $u->{vals}{source_id}, { '$ref' => 'source:demo expo' }, 'fill: empty source set' );
    is_deeply( $u->{before},
        { contact_name => undef, phone => undef, description => '<p>met at OXP</p>', tag_ids => [1], source_id => undef },
        'before-image of exactly the fields written' );

    my $n = $c{'src:r4'};
    is( $n->{vals}{email_from}, 'd@four.example', 'create carries mapped fields' );
    is( $n->{vals}{description}, '<p>line one<br>line two &amp; more</p>', 'plain text escaped into html' );
    is_deeply( $n->{vals}{tag_ids}[0],
        [ 6, 0, [ { '$ref' => 'tag:open digital' }, 2, { '$ref' => 'tag:demo expo' } ] ],
        'existing tag matched case-insensitively, missing ones by ref' );
    is_deeply( $n->{vals}{source_id}, { '$ref' => 'source:demo expo' }, 'missing source created by ref' );

    like( $c{'src:r3'}{reason}, qr/matches leads 3, 4 via email\/phone/, 'ambiguity explained' );
    like( $c{'src:r8'}{reason}, qr/unknown stage 'Nonexistent'/, 'stage is never invented' );
    like( $c{'src:r5'}{reason}, qr/same email as source row #4/, 'in-source duplicate named' );
    is( $plan->changes->[0]{support}, 1, 'support creates come first' );
}

# no_key=create opts in
{
    my $p2 = $reg->class_for('crm.import')->new( ctx => ctx_for($fake),
        params => { mapping => $mapping, no_key => 'create' } )->run;
    is( $p2->buckets->{'create-no-key'}, 1, 'no_key=create creates, in its own bucket' );
}

# apply
{
    my $wctx = ctx_for( $fake, allow_writes => 1, approval => 'none' );
    my $rdir = "$tmp/run-apply";
    mkdir $rdir;
    my $saved = Odoo::Ops::Plan->load( $plan->save("$rdir/plan.json") );
    my $res = Odoo::Ops::Runner->apply( $wctx, $saved, dir => $rdir );
    ok( $res->ok, 'import applied' );
    is( $res->counts->{done}, 5, '3 support creates + 1 create + 1 update' );

    my ($new) = grep { ( $_->{email_from} // '' ) eq 'd@four.example' }
        map { $fake->record( 'crm.lead', $_ ) } @{ $fake->all_ids('crm.lead') };
    ok( $new, 'new lead exists on the server' );
    my %tagname = map { $_ => $fake->record( 'crm.tag', $_ )->{name} } @{ $fake->all_ids('crm.tag') };
    is_deeply( [ sort map { $tagname{$_} } @{ $new->{tag_ids} } ], [ 'Demo Expo', 'Open Digital', 'contoso' ],
        'refs resolved to the created tags' );
    is( $fake->record( 'utm.source', $new->{source_id} )->{name}, 'Demo Expo', 'source ref resolved' );
    is_deeply( [ sort map { $tagname{$_} } @{ $fake->record( 'crm.lead', 1 )->{tag_ids} } ],
        [ 'Demo Expo', 'OXP 2025', 'Open Digital' ], 'existing lead kept its tag and gained the new ones' );
    is( scalar( grep { $_ eq 'Demo Expo' } values %tagname ), 1, 'the shared tag was created once' );
}

# re-plan after apply: idempotent
{
    my $again = $reg->class_for('crm.import')->new( ctx => ctx_for($fake), params => { mapping => $mapping } )->run;
    my $b = $again->buckets;
    is( $b->{unchanged}, 2, 'updated and created rows now unchanged' );
    ok( !$b->{create} && !$b->{update}, 'nothing to create or update on a re-run' );
    ok( !grep( { $_->{support} } @{ $again->changes } ), 'no support creates on a re-run' );
}

# a mapping field the profile does not know
{
    my $m2 = "$tmp/source/bad-field.yaml";
    spew( $m2, "source: x\ntarget: lead\nreader: {kind: json-dir, path: records, record: data}\n"
            . "fields:\n  shoe_size: {from: name}\n  title: {from: name}\n" );
    my $err = caught { $reg->class_for('crm.import')->new( ctx => ctx_for($fake), params => { mapping => $m2 } )->run };
    like( $err, qr/mapping field 'shoe_size' is not a lead field/, 'unknown logical field refused' );
}

# --- overrides and hold_when ------------------------------------------------------------

{
    my $m3 = "$tmp/source/ruled.yaml";
    spew( $m3, <<'YAML' );
source: demo-ruled
target: lead
reader: {kind: json-dir, path: records, record: data, key: source.key, flags: flags}
hold_flags: [self_test]
overrides: overrides.yaml
hold_when:
  - if: "company == 'Contoso'"
    reason: belongs in the Contoso CRM
fields:
  title: {from: name}
  email: {from: email, transform: [trim, lower]}
  notes: {template: "[% interest %]"}
YAML
    spew( "$tmp/source/overrides.yaml", <<'YAML' );
"r1": { set: { interest: ~ }, why: "interest was bookkeeping" }
"r6": { hold: spam, why: "solicitation" }
YAML
    # r4 is "Open Digital; Contoso" - not Contoso-only; make r2 Contoso-only
    my $rec2 = Odoo::Ops::json()->encode( { source => { key => 'r2' }, flags => [],
        data => { name => 'Bob Two', email => 'b@two.example', company => 'Contoso' } } );
    spew( "$dir/r2.json", $rec2 );

    my %by = map { $_->{key} => $_ } @{ Odoo::Ops::Source->load($m3)->rows };
    is( $by{r1}{values}{notes}, undef, 'override set blanks a raw field before mapping' );
    is( $by{r1}{overridden}, 'interest was bookkeeping', 'and says why' );
    is( $by{r6}{held}, 'override:spam - solicitation', 'override hold with reason' );
    is( $by{r2}{held}, 'rule:belongs in the Contoso CRM', 'hold_when rule on the raw record' );
    ok( !$by{r4}{held}, 'rule is exact: a two-company enquiry stays' );
    is( $by{r7}{held}, 'flag:self_test', 'flags still win' );

    my $f2 = Odoo::Test::FakeOdoo->new( fields => crm_fields(), records => {} );
    my $plan = $reg->class_for('crm.import')->new( ctx => ctx_for($f2), params => { mapping => $m3 } )->run;
    is( $plan->buckets->{'held-rule'},     1, 'rule-held bucket' );
    is( $plan->buckets->{'held-override'}, 1, 'override-held bucket' );

    spew( "$tmp/source/overrides.yaml", qq("zz9": { hold: spam, why: "x" }\n) );
    like( caught { Odoo::Ops::Source->load($m3)->rows }, qr/overrides name keys the source does not have: zz9/,
        'stale override refused' );
    spew( "$tmp/source/overrides.yaml", qq("r1": { hold: spam }\n) );
    like( caught { Odoo::Ops::Source->load($m3)->rows }, qr/needs a why/, 'override without a reason refused' );
}

# --- assignment notification and side-by-side support creates -----------------------------

{
    # The live failure (2026-09-28): creating a lead with a salesperson made
    # Odoo email "assigned to you" from a user with no email address.
    my @ctx_seen;
    my $f3;
    $f3 = Odoo::Test::FakeOdoo->new(
        fields  => crm_fields(),
        records => { 'crm.tag' => [], 'utm.source' => [] },
        methods => {
            'crm.lead.create' => sub ($f, $args, $kw) {
                push @ctx_seen, $kw->{context};
                die Odoo::Error->new( kind => 'fault', fault_class => 'odoo.exceptions.UserError',
                    message => "Unable to send message, please configure the sender's email address." )
                    if $args->[0]{user_id} && !$kw->{context}{mail_auto_subscribe_no_notify};
                return $f->insert( 'crm.lead', $args->[0] );
            },
        },
    );
    $f3->insert( 'res.users', { id => 2, login => 'owner', name => 'Owner Person' } );
    my $fields = $f3->{fields};
    $fields->{'res.users'} = { login => { type => 'char' }, name => { type => 'char' } };

    my $m4 = "$tmp/source/assigned.yaml";
    spew( $m4, "source: s4\ntarget: lead\nreader: {kind: json-dir, path: records, record: data, key: source.key, flags: flags}\n"
            . "hold_flags: [self_test]\nfields:\n  title: {from: name}\n  email: {from: email, transform: [trim, lower]}\n"
            . "  salesperson: {const: Owner Person}\n  tags: {const: [Shared Tag]}\n" );

    my $pa = $reg->class_for('crm.import')->new( ctx => ctx_for($f3), params => { mapping => $m4 } )->run;
    my $pb = $reg->class_for('crm.import')->new( ctx => ctx_for($f3), params => { mapping => $m4 } )->run;
    my ($lead_c) = grep { $_->{action} eq 'create' && !$_->{support} } @{ $pa->changes };
    is_deeply( $lead_c->{context}, { mail_auto_subscribe_no_notify => 1 }, 'creates carry the no-notify context by default' );
    is( $lead_c->{vals}{user_id}, 2, 'salesperson resolved by name' );

    my $wctx = ctx_for( $f3, allow_writes => 1, approval => 'none' );
    my $ra = Odoo::Ops::Runner->apply( $wctx, $pa, dir => tempdir( DIR => $tmp ) );
    ok( $ra->ok, 'applied with a salesperson - no notification failure' );
    ok( ( grep { $_ && $_->{mail_auto_subscribe_no_notify} } @ctx_seen ), 'context reached the server' );

    # plan B was made before A was applied: its tag create must reuse A's tag
    my $rb = Odoo::Ops::Runner->apply( $wctx, $pb, dir => tempdir( DIR => $tmp ) );
    is( scalar @{ $f3->all_ids('crm.tag') }, 1, 'side-by-side plans created the shared tag once' );
    my $leads_after_a = grep { $_->{action} eq 'create' && !$_->{support} } @{ $pa->changes };
    is( scalar @{ $f3->all_ids('crm.lead') }, $leads_after_a, 'and created no lead twice' );
    is( $rb->counts->{done}, 0, 'the second plan wrote nothing new' );

    my $pn = $reg->class_for('crm.import')->new( ctx => ctx_for($f3), params => { mapping => $m4, notify => 1 } )->run;
    ok( !grep( { $_->{context} } @{ $pn->changes } ), 'notify=1 sends no suppression context' );
}

# --- plan-level ref checks ------------------------------------------------------------

{
    my $p = Odoo::Ops::Plan->new( op => 'x', instance => {} );
    like( caught { $p->add( bucket => 'b', action => 'create', model => 'm', vals => { t => { '$ref' => 'nope' } } ) },
        qr/\$ref 'nope' is not created by an earlier change/, 'forward/unknown ref refused at plan time' );
    $p->add( bucket => 'b', action => 'create', model => 'm', vals => {}, ref => 'a' );
    like( caught { $p->add( bucket => 'b', action => 'create', model => 'm', vals => {}, ref => 'a' ) },
        qr/used twice/, 'duplicate ref refused' );
}

done_testing;
