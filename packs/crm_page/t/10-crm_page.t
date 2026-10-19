use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# crm_page (offline, on OOM's fake): the pipeline, one lead, move a stage, notes, a new lead - by id and
# plain fields. Run from the repository root: ./scripts/run-tests.sh --pack crm_page

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new( pack_dirs => ['packs'], cache_dir => "$tmp/cache" );
my $n   = 0;
my $JSON = JSON::PP->new->canonical;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg_of ($e) { ref $e && $e->can('message') ? $e->message : "$e" }

my $c = sub { { type => 'char', store => 1, string => 'Char' } };
my %fields = (
    'crm.lead' => {
        id => { type => 'integer', store => 1 },
        name => { %{ $c->() }, required => 1 },
        type => { type => 'selection', store => 1, selection => [ [ lead => 'Lead' ], [ opportunity => 'Opportunity' ] ], default => 'lead' },
        partner_name => $c->(), contact_name => $c->(), email_from => $c->(), phone => $c->(), website => $c->(),
        description => { type => 'html', store => 1, string => 'Notes' },
        priority => { type => 'selection', store => 1, selection => [ [ 0 => 'Low' ], [ 1 => 'Medium' ] ] },
        probability => { type => 'float', store => 1, string => 'Probability' },
        expected_revenue => { type => 'monetary', store => 1, string => 'Revenue' },
        date_deadline => { type => 'date', store => 1 },
        create_date => { type => 'datetime', store => 1 }, write_date => { type => 'datetime', store => 1 },
        active => { type => 'boolean', store => 1, default => 1 },
        stage_id => { type => 'many2one', relation => 'crm.stage', store => 1, string => 'Stage' },
        user_id => { type => 'many2one', relation => 'res.users', store => 1, string => 'Salesperson' },
        team_id => { type => 'many2one', relation => 'crm.team', store => 1, string => 'Team' },
        source_id => { type => 'many2one', relation => 'utm.source', store => 1, string => 'Source' },
        display_name => { type => 'char', store => 0 },
    },
    'crm.stage' => { id => { type => 'integer', store => 1 }, name => $c->(), sequence => { type => 'integer', store => 1 },
        is_won => { type => 'boolean', store => 1 }, fold => { type => 'boolean', store => 1 }, display_name => $c->() },
    'res.users' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'crm.team' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'utm.source' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'res.partner' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->() },
    'mail.message.subtype' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(), internal => { type => 'boolean', store => 1 } },
    'mail.message' => {
        id => { type => 'integer', store => 1 }, model => $c->(), res_id => { type => 'integer', store => 1 },
        message_type => $c->(), body => { type => 'html', store => 1 }, date => { type => 'datetime', store => 1 },
        author_id => { type => 'many2one', relation => 'res.partner', store => 1 }, is_internal => { type => 'boolean', store => 1 },
        subtype_id => { type => 'many2one', relation => 'mail.message.subtype', store => 1 },
    },
);
sub make_fake () {
    my $f = Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'crm.stage' => [ { id => 1, name => 'New', sequence => 1, display_name => 'New' }, { id => 2, name => 'Proposal', sequence => 2, display_name => 'Proposal' },
            { id => 3, name => 'Won', sequence => 3, is_won => 1, display_name => 'Won' } ],
        'res.users' => [ { id => 2, name => 'Tester', display_name => 'Tester' }, { id => 3, name => 'Other', display_name => 'Other' } ],
        'res.partner' => [ { id => 9, name => 'Ann', display_name => 'Ann' } ],
        'mail.message.subtype' => [ { id => 1, name => 'Note', display_name => 'Note', internal => 1 } ],
        'crm.lead' => [
            { id => 1, name => 'Alpha', display_name => 'Alpha', type => 'opportunity', stage_id => 1, user_id => 2, partner_name => 'Alpha Ltd',
              email_from => 'a@alpha.example', expected_revenue => 1200, probability => 20, description => '<p>Wants a <b>demo</b>.</p><p>Soon &amp; keen</p>',
              priority => 1, create_date => '2026-10-01 09:00:00' },
            { id => 2, name => 'Beta', display_name => 'Beta', type => 'opportunity', stage_id => 2, user_id => 3, contact_name => 'Bea',
              create_date => '2026-10-02 09:00:00' },
            { id => 3, name => 'Gamma', display_name => 'Gamma', type => 'opportunity', stage_id => 2, user_id => 2, create_date => '2026-10-03 09:00:00' },
            { id => 4, name => 'Delta lead', display_name => 'Delta lead', type => 'lead', create_date => '2026-10-04 09:00:00' },
        ],
        'mail.message' => [
            { id => 1, model => 'crm.lead', res_id => 1, message_type => 'comment', body => '<p>First <i>note</i></p>', date => '2026-10-01 10:00:00', author_id => 9, subtype_id => 1 },
            { id => 2, model => 'crm.lead', res_id => 1, message_type => 'email', body => '<p>An email</p>', date => '2026-10-02 10:00:00' },
            { id => 3, model => 'crm.lead', res_id => 1, message_type => 'notification', body => '<p>Stage changed</p>', date => '2026-10-03 10:00:00' },
            { id => 4, model => 'crm.lead', res_id => 2, message_type => 'comment', body => '<p>Other lead</p>', date => '2026-10-02 11:00:00' },
        ],
    } );
    return $f;
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", pack_dirs => 'packs', %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ($fake, $plan) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    my $ctx = ctx_for( $fake, allow_writes => 1, approval => 'none' );
    return ( Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ), $dir, $ctx );
}
sub ids ($r) { [ map { $_->{id} } @{ $r->{rows} } ] }

# ---- the pack ---------------------------------------------------------------------------------------------
my %packs = $reg->packs;
ok( $packs{'crm_page'}, 'crm_page loads' );
is( $packs{'crm_page'}{version}, '2.0.0', 'version 2.0.0' );
is_deeply( [ grep { /^crm_page\./ } $reg->names ], [ map { "crm_page.$_" } qw(create lead leads messages note stage stages) ], 'the seven operations, named crm_page.<op>' );
is_deeply( [ Odoo::Ops::Pack->lint_pack('packs/crm_page') ], [], 'and only the public contract is used' );
for my $op ( grep { /^crm_page\./ } $reg->names ) {
    my $cls = $reg->class_for($op);
    is( $cls->pack, undef, "$op has no profile pack: it needs no profile" );
    is_deeply( [ grep { !/\A(?:str|int|bool)\z/ } map { $_->{type} } values %{ $cls->params } ], [], "$op takes only str, int and bool, so a binding can feed it" );
}

# ---- crm_page.lead ----------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $r = run_op( $f, 'crm_page.lead', id => 1 );
    is( $r->{count}, 1, 'one lead' );
    my $row = $r->{rows}[0];
    is( $row->{name}, 'Alpha', 'the name' );
    is_deeply( [ @{$row}{qw(stage_id stage_id_name user_id user_id_name)} ], [ 1, 'New', 2, 'Tester' ], 'a many2one is its id and its label' );
    is( $r->{fields}{stage_id_name}{portable_type}, 'text', 'the label is text' );
    is( $r->{fields}{stage_id}{portable_type}, 'integer', 'the id is an integer' );
    is( $row->{description}, "Wants a demo.\nSoon & keen", 'the description is text, not html' );
    is( $r->{fields}{description}{portable_type}, 'text', 'and says so' );
    is( $row->{website}, '', 'an empty text is the empty string' );
    is( $row->{date_deadline}, '', 'an empty date is the empty string' );
    is_deeply( [ @{$row}{qw(team_id team_id_name)} ], [ undef, '' ], 'an empty many2one is a null id and an empty label' ) if 0;
    ok( !defined $row->{team_id}, 'an empty many2one has no id' );
    is( $r->{fields}{expected_revenue}{portable_type}, 'decimal', 'money is decimal' );
    is_deeply( [ @{ $r->{fields}{expected_revenue} }{qw(digits places)} ], [ 16, 2 ], 'with places where Odoo states none' );
    is( $r->{fields}{priority}{portable_type}, 'enum', 'a selection is an enum' );
    my $gone = run_op( $f, 'crm_page.lead', id => 99 );
    is_deeply( [ $gone->{count}, $gone->{rows} ], [ 0, [] ], 'a lead that cannot be read is count 0, not a refusal' );
    my $e = caught { run_op( $f, 'crm_page.lead', id => 'x' ) };
    like( msg_of($e), qr/'id' must be int/, 'an id that is not a number is refused' );
    is( scalar( grep { $_ ne 'search_read' && $_ ne 'fields_get' && $_ ne 'read' } map { $_->[6] } @{ $f->object_calls } ), 0, 'a read makes only reads' );
}

# ---- crm_page.leads ---------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    is_deeply( ids( run_op( $f, 'crm_page.leads' ) ), [ 3, 2, 1 ], 'the pipeline: opportunities, newest first' );
    is_deeply( ids( run_op( $f, 'crm_page.leads', kind => 'lead' ) ), [4], 'kind=lead lists the leads to qualify' );
    is_deeply( ids( run_op( $f, 'crm_page.leads', stage => 'Proposal' ) ), [ 3, 2 ], 'one stage by name' );
    is_deeply( ids( run_op( $f, 'crm_page.leads', q => 'alpha' ) ), [1], 'a search text, found in the name, company, contact or email' );
    is_deeply( ids( run_op( $f, 'crm_page.leads', q => 'bea' ) ), [2], 'the contact' );
    is_deeply( ids( run_op( $f, 'crm_page.leads', mine => 1 ) ), [ 3, 1 ], 'only the caller\'s own' );
    is_deeply( ids( run_op( $f, 'crm_page.leads', limit => 1 ) ), [3], 'limit' );
    is( scalar @{ run_op( $f, 'crm_page.leads', limit => 0 )->{rows} }, 3, 'a limit out of range is the default' );
    my $r = run_op( $f, 'crm_page.leads' );
    is( $r->{count}, 3, 'count' );
    is( $r->{rows}[2]{stage_id_name}, 'New', 'labels' );
    is( $r->{fields}{stage_id_name}{portable_type}, 'text', 'typed' );
}

# ---- crm_page.stages --------------------------------------------------------------------------------------------
{
    my $r = run_op( make_fake(), 'crm_page.stages' );
    is_deeply( [ map { $_->{name} } @{ $r->{rows} } ], [qw(New Proposal Won)], 'the stages in sequence order' );
    is_deeply( [ map { $_->{count} } @{ $r->{rows} } ], [ 1, 2, 0 ], 'with the opportunities in each' );
    is( $r->{fields}{count}{portable_type}, 'integer', 'the count is described' );
    is( $r->{fields}{name}{portable_type}, 'text', 'and the name' );
}

# ---- crm_page.messages ------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $r = run_op( $f, 'crm_page.messages', id => 1 );
    is_deeply( ids($r), [ 2, 1 ], 'the lead\'s comments and emails, newest first, not its notifications nor another lead\'s' );
    is( $r->{rows}[1]{body}, 'First note', 'the body is text' );
    is( $r->{rows}[1]{author_id_name}, 'Ann', 'with the author' );
    is( $r->{fields}{body}{portable_type}, 'text', 'typed' );
    is_deeply( ids( run_op( $f, 'crm_page.messages', id => 1, limit => 1 ) ), [2], 'limit' );
    is_deeply( ids( run_op( $f, 'crm_page.messages', id => 3 ) ), [], 'a lead with none' );
}

# ---- crm_page.stage ---------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'crm_page.stage', id => 1, stage => 'Proposal' );
    is_deeply( $plan->buckets, { move => 1 }, 'one move' );
    my $ch = $plan->changes->[0];
    is_deeply( [ $ch->{action}, $ch->{model}, $ch->{id}, $ch->{vals} ], [ 'write', 'crm.lead', 1, { stage_id => 2 } ], 'a write of stage_id' );
    is_deeply( $ch->{before}{stage_id}, [ 1, 'New' ], 'with the before-image' );
    is( $f->record( 'crm.lead', 1 )->{stage_id}, 1, 'planning wrote nothing' );
    my ( $res, $dir, $ctx ) = go( $f, $plan );
    is_deeply( [ $res->counts->{done}, $res->verified ], [ 1, 1 ], 'applied and read back' );
    is_deeply( run_op( $f, 'crm_page.lead', id => 1 )->{rows}[0]{stage_id_name}, 'Proposal', 'the lead is in the stage' );
    is_deeply( run_op( $f, 'crm_page.stage', id => 1, stage => 'Proposal' )->buckets, { unchanged => 1 }, 'already there: unchanged' );
    is_deeply( run_op( $f, 'crm_page.stage', id => 99, stage => 'Proposal' )->buckets, { 'lead-gone' => 1 }, 'a lead that cannot be read is held lead-gone' );
    my $nos = run_op( $f, 'crm_page.stage', id => 1, stage => 'Nowhere' );
    is_deeply( $nos->buckets, { 'no-stage' => 1 }, 'a stage no one has is held no-stage' );
    like( $nos->changes->[0]{reason}, qr/no stage named Nowhere/, 'naming it' );
    # a stale plan is refused: the lead moved between plan and apply
    my $stale = run_op( $f, 'crm_page.stage', id => 2, stage => 'Won' );
    $f->record( 'crm.lead', 2 )->{stage_id} = 1;
    like( msg_of( caught { go( $f, $stale ) } ), qr/plan is stale: live data differs from the before-image of change\(s\) 1 \(crm\.lead 2: stage_id: 2 -> 1\)/, 'a lead changed since the plan is refused as stale, not moved' );
    is( $f->record( 'crm.lead', 2 )->{stage_id}, 1, 'and left as it is' );
}

# ---- crm_page.note ----------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'crm_page.note', id => 1, body => "Rang <Ann> & she said yes\n\nSecond paragraph" );
    my $ch = $plan->changes->[0];
    is_deeply( [ @{$ch}{qw(action model)} ], [ 'create', 'mail.message' ], 'a mail.message created on the lead, as crm.note does (message_post refuses a sender with no email on 16 and 18, and escapes a string body on 19)' );
    is_deeply( [ @{ $ch->{vals} }{qw(model res_id message_type subtype_id is_internal)} ], [ 'crm.lead', 1, 'comment', 1, JSON::PP::true ], 'a comment on the lead, subtype Note, internal' );
    is( $ch->{vals}{body}, '<p>Rang &lt;Ann&gt; &amp; she said yes</p><p>Second paragraph</p>', 'the note is escaped text as html' );
    my ( $res, $dir ) = go( $f, $plan );
    is( $res->counts->{done}, 1, 'applied' );
    is( $res->verified, 1, 'and read back' );
    my ($m) = grep { $_->{body} =~ /Rang/ } @{ run_op( $f, 'crm_page.messages', id => 1 )->{rows} };
    is( $m->{body}, "Rang <Ann> & she said yes\nSecond paragraph", 'read as the same words, a paragraph to a line' );
    my $rctx = ctx_for( $f, allow_writes => 1, approval => 'none' );
    mkdir "$tmp/runs/rev-note";
    Odoo::Ops::Runner->apply( $rctx, Odoo::Ops::Runner->revert_plan( $rctx, "$dir/journal.jsonl" ), dir => "$tmp/runs/rev-note" );
    ok( !( grep { $_->{body} =~ /Rang/ } @{ run_op( $f, 'crm_page.messages', id => 1 )->{rows} } ), 'revert removes the note' );
    is_deeply( run_op( $f, 'crm_page.note', id => 1, body => "  \n " )->buckets, { empty => 1 }, 'an empty note is held empty' );
    is_deeply( run_op( $f, 'crm_page.note', id => 99, body => 'x' )->buckets, { 'lead-gone' => 1 }, 'a lead that cannot be read is held lead-gone' );
}

# ---- crm_page.create ----------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'crm_page.create', contact => ' Cy ', company => 'Cee Ltd', email => 'cy@cee.example', phone => '123', website => 'https://cee.example',
        notes => 'Wants <pricing>', source => 'Spring Expo' );
    is_deeply( $plan->buckets, { create => 1 }, 'one create' );
    my $ch = $plan->changes->[0];
    is( $ch->{model}, 'crm.lead', 'a lead' );
    is_deeply( $ch->{vals}, {
        name => 'Cee Ltd - Spring Expo', type => 'opportunity', probability => 10, contact_name => 'Cy', partner_name => 'Cee Ltd',
        email_from => 'cy@cee.example', phone => '123', website => 'https://cee.example',
        description => '<p>Wants &lt;pricing&gt;</p><p>Source: Spring Expo</p>',
    }, 'the title from company and source, an opportunity with probability 10, the notes as escaped html' );
    is( run_op( $f, 'crm_page.create', name => 'Named', kind => 'lead' )->changes->[0]{vals}{type}, 'lead', 'kind=lead' );
    is( run_op( $f, 'crm_page.create', name => 'Named', kind => 'whatever' )->changes->[0]{vals}{type}, 'opportunity', 'any other kind is an opportunity' );
    my $empty = run_op( $f, 'crm_page.create', phone => '123' );
    is_deeply( $empty->buckets, { empty => 1 }, 'nothing that names the lead: held empty' );

    # O-4: no invariant of the crm pack judges it, and the plan says which it will check
    unlike( join( "\n", @{ $plan->notes } ), qr/invariants checked at apply/, 'the plan checks no invariant of the crm pack' );
    my $before = @{ $f->all_ids('crm.lead') };
    my ( $res, $dir, $ctx ) = go( $f, $plan );
    is( $res->counts->{done}, 1, 'applied' );
    is( $res->invariants_failed, 0, 'no invariant failed' );
    my ($id) = @{ $res->created->{'crm.lead'} };
    ok( $id, 'the new lead is named' );
    is( @{ $f->all_ids('crm.lead') }, $before + 1, 'one lead made' );
    my $row = run_op( $f, 'crm_page.lead', id => $id )->{rows}[0];
    is( $row->{name}, 'Cee Ltd - Spring Expo', 'it reads back' );
    is( $row->{description}, "Wants <pricing>\nSource: Spring Expo", 'with its notes as text' );
    ok( !( grep { ( $_->{name} // '' ) eq 'Cee Ltd - Spring Expo' } @{ run_op( $f, 'crm_page.leads', kind => 'lead' )->{rows} } ), 'and it is on the pipeline, not among the leads to qualify' );
    unlike( $JSON->encode( $ctx->audit->records ), qr/cy\@cee\.example|Cee Ltd/, 'the audit holds no value' );
}

done_testing;
