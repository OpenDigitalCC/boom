use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use MIME::Base64 ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Test::FakeOdoo;
use Odoo::Test::CRMFixture qw(crm_fields);

sub caught :prototype(&) { my $c = shift; local $@; eval { $c->(); 1 } ? undef : $@ }

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;

sub spew ($path, $text) { open my $fh, '>:raw', $path or die; print {$fh} $text; close $fh }

# A fake that also has users, a mail composer and message history. The
# composer honours the blacklist flag on the lead as Odoo's does.
sub make_fake (%extra) {
    my $fields = crm_fields();
    $fields->{'res.users'}    = { login => { type => 'char' }, name => { type => 'char' }, email => { type => 'char' },
        partner_id => { type => 'many2one', relation => 'res.partner' } };
    $fields->{'res.partner'}{name} = { type => 'char', store => 1 };
    $fields->{'mail.message'} = { map { $_ => { type => 'char', store => 1 } } qw(model res_id subject message_type body) };
    $fields->{'crm.lead'}{is_blacklisted}{store} = 1;    # so the fake keeps it; Odoo computes it
    $fields->{'ir.attachment'} = { map { $_ => { type => 'char', store => 1 } } qw(name datas res_model res_id mimetype file_size checksum) };
    $fields->{q(mail.mail)} = { mail_message_id => { type => q(many2one), relation => q(mail.message), store => 1 }, state => { type => q(char), store => 1 } };
    my $modern = ( $extra{series} // 16 ) >= 17;
    my %composer;
    my $fake;
    $fake = Odoo::Test::FakeOdoo->new(
        series  => $extra{series} // 16,
        fields  => $fields,
        records => {
            'crm.tag'   => [ { id => 1, name => 'Odoo Expo 2026' }, { id => 2, name => 'Old' } ],
            'crm.stage' => [ { id => 1, name => 'New' }, { id => 2, name => 'Qualified' } ],
            'res.partner' => [ { id => 7, name => 'Test User' } ],
            'res.users' => [ { id => 2, login => 'tester', name => 'Test User', email => 'tester@ours.example', partner_id => 7 },
                { id => 5, login => 'sam', name => 'Sam Sales', email => 'sam@ours.example' },
                { id => 6, login => 'nomail', name => 'No Mail' } ],
            'crm.lead'  => [
                { id => 1, name => 'L1', contact_name => 'Ann', email_from => 'ann@one.example', tag_ids => [1] },
                { id => 2, name => 'L2', contact_name => 'Bo',  email_from => 'bo@two.example', tag_ids => [ 1, 2 ] },
                { id => 3, name => 'L3', contact_name => 'Cy',  tag_ids => [1] },
                { id => 4, name => 'L4', contact_name => 'Di',  email_from => 'di@four.example', tag_ids => [1], is_blacklisted => 1 },
                { id => 5, name => 'L5', contact_name => 'Ed',  email_from => 'ed@five.example', tag_ids => [1] },
                { id => 6, name => 'L6', contact_name => 'Fay', email_from => 'fay@six.example', tag_ids => [2] },
            ],
            'mail.message' => [ { model => 'crm.lead', res_id => 5, subject => 'Hello Ed from Expo', message_type => $modern ? q(email_outgoing) : q(email) } ],
        },
        methods => $modern ? {
            # 17+ composer (probed live on 18 and 19): no auto_delete_message and
            # no res_id; the record is in res_ids, a text holding a list; the
            # copy in the history is an email_outgoing message and the queue
            # holds a mail.mail pointing at it
            'mail.compose.message.create' => sub ($f, $args, $kw) {
                my $v = $args->[0];
                for my $gone (qw(auto_delete_message res_id)) {
                    Odoo::Error->throw( kind => q(fault), fault_class => q(builtins.ValueError), message => "Invalid field '$gone' on model 'mail.compose.message'" ) if exists $v->{$gone};
                }
                Odoo::Error->throw( kind => q(fault), fault_class => q(builtins.ValueError), message => 'res_ids must be a text holding a list' )
                    if ( $v->{res_ids} // '' ) !~ /\A\[\d+(?:, ?\d+)*\]\z/;
                my $id = 1 + keys %composer;
                $composer{$id} = { %$v, context => $kw->{context} };
                return $id;
            },
            'mail.compose.message.action_send_mail' => sub ($f, $args, $kw) {
                for my $wid ( @{ $args->[0] } ) {
                    my $w = $composer{$wid};
                    my ($ids) = $w->{res_ids} =~ /\[(.*)\]/;
                    for my $rid ( split /, ?/, $ids ) {
                        my $mid = $f->insert( 'mail.message', { model => $w->{model}, res_id => $rid,
                            subject => $w->{subject}, body => $w->{body}, message_type => 'email_outgoing' } );
                        $f->insert( 'mail.mail', { mail_message_id => $mid, state => $w->{force_send} ? 'sent' : 'outgoing' } );
                    }
                }
                return { type => 'ir.actions.act_window_close' };
            },
        } : {
            'mail.compose.message.create' => sub ($f, $args, $kw) {
                my $id = 1 + keys %composer;
                $composer{$id} = { %{ $args->[0] }, context => $kw->{context} };
                return $id;
            },
            'mail.compose.message.action_send_mail' => sub ($f, $args, $kw) {
                for my $wid ( @{ $args->[0] } ) {
                    my $w = $composer{$wid};
                    for my $rid ( @{ $kw->{context}{active_ids} } ) {
                        $f->insert( 'mail.message', { model => $w->{model}, res_id => $rid,
                            subject => $w->{subject}, body => $w->{body}, message_type => 'email' } );
                    }
                }
                return { type => 'ir.actions.act_window_close' };
            },
        },
    );
    $fake->{composer} = \%composer;
    return $fake;
}

# a behaviours directory for one block of tests: the lead's routes as the test writes them
our @BEH_DIRS;
sub with_routes ($routes_yaml, $code) {
    my $dir = tempdir( DIR => $tmp );
    make_path("$dir/crm.lead");
    spew( "$dir/crm.lead/16.yaml", "model: crm.lead\nseries: 16\neffects: []\n$routes_yaml" );
    local @BEH_DIRS = ($dir);
    return $code->();
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester',
            runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' },
        transport  => $fake,
        retries    => [0],
        ( @BEH_DIRS ? ( profile_dirs => [@BEH_DIRS] ) : () ),
        now        => sub { 1790000000 + int( rand 1e6 ) },
    );
}

sub run_op ($fake, $name, %params) {
    return $reg->class_for($name)->new( ctx => ctx_for($fake), params => \%params )->run;
}

sub apply ($fake, $plan) {
    my $dir = tempdir( DIR => $tmp );
    return Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
}

# --- crm.tag ------------------------------------------------------------------------

{
    my $fake = make_fake();
    like( caught { run_op( $fake, 'crm.tag', add => 'X' ) }, qr/needs a selector/, 'no selector, no action' );
    like( caught { run_op( $fake, 'crm.tag', tag => 'Nope', add => 'X' ) }, qr/no tag named 'Nope'/,
        'unknown selecting tag refused' );

    my $plan = run_op( $fake, 'crm.tag', tag => 'odoo expo 2026', add => 'Followed up', remove => 'Old' );
    is_deeply( $plan->buckets, { tag => 5, 'new-tag' => 1 }, 'five leads tagged, one tag created' );
    my ($l2) = grep { ( $_->{id} // 0 ) == 2 && $_->{action} eq 'write' } @{ $plan->changes };
    is_deeply( $l2->{vals}{tag_ids}, [ [ 4, { '$ref' => 'tag:followed up' }, 0 ], [ 3, 2, 0 ] ],
        'add by ref and remove the old tag' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied' );
    is_deeply( $fake->record( 'crm.lead', 2 )->{tag_ids}, [ 1, 3 ], 'lead 2 on the server: old removed, new added' );

    my $again = run_op( $fake, 'crm.tag', tag => 'Odoo Expo 2026', add => 'Followed up', remove => 'Old' );
    is_deeply( $again->buckets, { unchanged => 5 }, 're-run is unchanged' );

    my $by_ids = run_op( $fake, 'crm.tag', ids => '6', add => 'Odoo Expo 2026' );
    is_deeply( $by_ids->buckets, { tag => 1 }, 'ids selector' );
}

# --- crm.assign -----------------------------------------------------------------------

{
    my $fake = make_fake();
    my $plan = run_op( $fake, 'crm.assign', ids => '1,2', stage => 'qualified', salesperson => 'sam' );
    is_deeply( $plan->buckets, { assign => 2 }, 'assign planned' );
    apply( $fake, $plan );
    is( $fake->record( 'crm.lead', 1 )->{stage_id}, 2, 'stage set on the server' );
    is( $fake->record( 'crm.lead', 1 )->{user_id},  5, 'salesperson resolved by login' );
    is_deeply( run_op( $fake, 'crm.assign', ids => '1,2', stage => 'Qualified' )->buckets, { unchanged => 2 },
        're-run unchanged' );
    like( caught { run_op( $fake, 'crm.assign', ids => '1', stage => 'Won Big' ) }, qr/stage 'Won Big' matches 0/,
        'stages are never invented' );

    my $src = run_op( $fake, 'crm.assign', tag => 'Odoo Expo 2026', source => 'Odoo Expo25' );
    is_deeply( $src->buckets, { assign => 5, 'new-source' => 1 }, 'missing source planned as a support create' );
    apply( $fake, $src );
    my ($sid) = @{ $fake->all_ids('utm.source') };
    is( $fake->record( 'utm.source', $sid )->{name}, 'Odoo Expo25', 'source created once' );
    is( $fake->record( 'crm.lead', 3 )->{source_id}, $sid, 'and set on the leads' );
    is_deeply( run_op( $fake, 'crm.assign', tag => 'Odoo Expo 2026', source => 'odoo expo25' )->buckets,
        { unchanged => 5 }, 're-run finds the created source, unchanged' );
}

# --- crm.dossier ------------------------------------------------------------------------

{
    my $fake = make_fake();
    $fake->{fields}{'crm.stage'}{is_won} = { type => 'boolean', store => 1 };
    $fake->insert( 'crm.stage', { id => 9, name => 'Won', is_won => 1 } );
    $fake->record( 'crm.lead', 6 )->{stage_id} = 9;
    $fake->insert( 'mail.message', { model => 'crm.lead', res_id => 1, message_type => 'comment',
        body => '<p>Next step: call &amp; demo</p>', subject => '' } );
    $fake->{fields}{'ir.attachment'} = { map { $_ => { type => 'char', store => 1 } } qw(name res_model res_id) };
    $fake->insert( 'ir.attachment', { name => 'card.jpg', res_model => 'crm.lead', res_id => 1 } );
    my $dir = "$tmp/dossier";
    my $r = run_op( $fake, 'crm.dossier', out => $dir );
    is( $r->{leads}, 5, 'open leads only - the won one is left out' );
    ok( !-e "$dir/6.json", 'no dossier for the won lead' );
    my $d = do { open my $fh, '<:raw', "$dir/1.json" or die; local $/; Odoo::Ops::json()->decode(<$fh>) };
    is( $d->{lead}{contact_name}, 'Ann', 'lead fields by logical name' );
    is_deeply( $d->{lead}{tags}, ['Odoo Expo 2026'], 'tags by name' );
    my ($note) = grep { ( $_->{type} // '' ) eq 'comment' } @{ $d->{chatter} };
    is( $note->{text}, 'Next step: call & demo', 'chatter note as plain text' );
    is_deeply( $d->{attachments}, ['card.jpg'], 'attachment names' );
    unlike( Odoo::Ops::json()->encode($r), qr/Ann|one\.example/, 'report carries no lead data' );
}

# --- crm.update -------------------------------------------------------------------------

{
    my $fake = make_fake();
    $fake->insert( 'res.country', { id => 2, name => 'United Arab Emirates', code => 'AE' } );
    $fake->record( 'crm.lead', 1 )->{website} = 'kept.example';
    my $file = "$tmp/updates.jsonl";
    spew( $file, join "\n",
        Odoo::Ops::json()->encode( { id => 1, fill => { website => 'new.example', country => 'ae', city => 'Dubai' },
            correct => { contact_name => 'Anne' }, add_tags => [ 'Odoo Expo 2026', 'OCA member' ],
            append_notes => '<p>Researched.</p>', why => 'test' } ),
        Odoo::Ops::json()->encode( { id => 2, fill => { city => '' } } ),
        Odoo::Ops::json()->encode( { id => 999, fill => { city => 'X' } } ),
        '' );
    my $plan = run_op( $fake, 'crm.update', file => $file );
    is_deeply( $plan->buckets, { update => 1, unchanged => 1, 'lead-gone' => 1, 'new-tag' => 1 }, 'buckets' );
    ok( grep( { /1 fill value\(s\) kept/ } @{ $plan->{notes} } ), 'a filled field is kept, and counted' );
    my ($u) = grep { $_->{action} eq 'write' } @{ $plan->changes };
    ok( !exists $u->{vals}{website}, 'fill does not overwrite' );
    is( $u->{vals}{country_id}, 2, 'country resolved by code' );
    is( $u->{vals}{contact_name}, 'Anne', 'correct overwrites' );
    is_deeply( $u->{vals}{tag_ids}, [ [ 4, { '$ref' => 'tag:oca member' }, 0 ] ], 'only the missing tag added, created by ref' );
    apply( $fake, $plan );
    like( $fake->record( 'crm.lead', 1 )->{description}, qr/Researched/, 'notes appended on the server' );
    is_deeply( run_op( $fake, 'crm.update', file => $file )->buckets, { unchanged => 2, 'lead-gone' => 1 },
        're-run changes nothing' );
    spew( $file, Odoo::Ops::json()->encode( { id => 1, fill => { country => 'Atlantis' } } ) . "\n" );
    like( caught { run_op( $fake, 'crm.update', file => $file ) }, qr/country 'Atlantis' matches 0/, 'unknown country refused' );
}

# --- crm.activity -----------------------------------------------------------------------

{
    my $fake = make_fake();
    $fake->{fields}{'crm.stage'}{is_won} = { type => 'boolean', store => 1 };
    $fake->insert( 'crm.stage', { id => 9, name => 'Won', is_won => 1 } );
    $fake->record( 'crm.lead', 3 )->{stage_id} = 9;
    $fake->insert( 'crm.tag', { id => 3, name => 'OCA - do not canvass' } );
    $fake->record( 'crm.lead', 4 )->{tag_ids} = [ 1, 3 ];
    $fake->record( 'crm.lead', 1 )->{user_id} = 5;
    $fake->record( 'crm.lead', 6 )->{user_id} = 5;
    $fake->{fields}{'mail.activity'} = { map { $_ => { type => 'char', store => 1 } } qw(res_model res_id summary user_id date_deadline note) };
    my @calls;
    $fake->{methods}{'crm.lead.activity_schedule'} = sub ($f, $args, $kw) {
        push @calls, $kw;
        my @ids = map { $f->insert( 'mail.activity', { res_model => 'crm.lead', res_id => $_, summary => $kw->{summary},
            user_id => $kw->{user_id}, date_deadline => $kw->{date_deadline} } ) } @{ $args->[0] };
        # Odoo's RPC answer for a returned recordset
        return 'mail.activity(' . join( ',', @ids ) . ',)';
    };
    my $file = "$tmp/acts.jsonl";
    spew( $file, join( "\n", map { Odoo::Ops::json()->encode($_) }
        { id => 1, summary => 'Follow up', note => '<p>points</p>', due => '2026-10-02' },
        { id => 2, summary => 'Follow up', due => '2026-10-02' },
        { id => 3, summary => 'Follow up', due => '2026-10-02' },
        { id => 4, summary => 'Follow up', due => '2026-10-02' },
        { id => 6, summary => 'Follow up', due => '2026-10-02', user => 'tester' } ) . "\n" );
    my $plan = run_op( $fake, 'crm.activity', file => $file );
    is_deeply( $plan->buckets, { schedule => 2, 'no-assignee' => 1, won => 1, blocked => 1 },
        'won and blocked leads held; no salesperson held' );
    my ($c1) = grep { ( $_->{id} // 0 ) == 1 && $_->{action} eq 'call' } @{ $plan->changes };
    is( $c1->{kwargs}{user_id}, 5, 'assigned to the lead\'s salesperson' );
    ok( $c1->{kwargs}{context}{mail_activity_quick_update}, 'no assignment email from the CRM user' );
    is( $c1->{kwargs}{automated}, JSON::PP::false, 'not automated, so Odoo checks the assignee can read the lead' );
    # the route is the lead behaviour's: a file can change it without code
    with_routes( "routes:\n  schedule_todo: { via: activity_schedule, args: { automated: true }, why: test }\n", sub {
        my ($ca) = grep { ( $_->{id} // 0 ) == 1 && $_->{action} eq 'call' } @{ run_op( $fake, 'crm.activity', file => $file )->changes };
        is( $ca->{kwargs}{automated}, JSON::PP::true, 'a behaviour whose route says automated: true schedules it automated' );
    } );
    with_routes( "routes: {}\n", sub {
        my ($ca) = grep { ( $_->{id} // 0 ) == 1 && $_->{action} eq 'call' } @{ run_op( $fake, 'crm.activity', file => $file )->changes };
        is( $ca->{kwargs}{automated}, JSON::PP::false, 'a behaviour with no route falls back to not automated' );
    } );
    with_routes( "routes:\n  schedule_todo: { via: create_directly }\n", sub {
        like( caught { run_op( $fake, 'crm.activity', file => $file ) }, qr/route schedule_todo of crm\.lead names 'create_directly'/, 'a route this operation cannot follow is refused by name' );
    } );
    my ($c6) = grep { ( $_->{id} // 0 ) == 6 && $_->{action} eq 'call' } @{ $plan->changes };
    is( $c6->{kwargs}{user_id}, 2, 'explicit user wins' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied' );
    is( scalar @{ $fake->all_ids('mail.activity') }, 2, 'two activities on the server' );
    is( $r->verified,     2, 'each scheduled activity read back from the id Odoo returned' );
    is( $r->not_verified, 0, 'nothing left unverified' );
    # a call whose answer does not match what was asked is not verified
    $fake->{methods}{'crm.lead.activity_schedule'} = sub ($f, $args, $kw) {
        my $id = $f->insert( 'mail.activity', { res_model => 'crm.lead', res_id => 999, summary => $kw->{summary},
            user_id => $kw->{user_id}, date_deadline => $kw->{date_deadline} } );
        return "mail.activity($id,)";
    };
    my $file2 = "$tmp/acts2.jsonl";
    spew( $file2, Odoo::Ops::json()->encode( { id => 1, summary => 'Other', due => '2026-10-03' } ) . "\n" );
    my $r2 = apply( $fake, run_op( $fake, 'crm.activity', file => $file2 ) );
    ok( $r2->ok, 'the call itself succeeded' );
    is( $r2->verified,     0, 'but the read-back did not match the plan line' );
    is( $r2->not_verified, 1, 'so it is reported as not verified, not as verified' );
    is_deeply( run_op( $fake, 'crm.activity', file => $file )->buckets,
        { unchanged => 2, 'no-assignee' => 1, won => 1, blocked => 1 }, 're-run schedules nothing twice' );

    # --- 0.04: brief to the lead body, edit, done, cancel ---
    $fake->{fields}{'mail.activity'}{activity_type_id} = { type => 'many2one', store => 1, relation => 'mail.activity.type' };
    $fake->{methods}{'crm.lead.activity_schedule'} = sub ($f, $args, $kw) {
        my @ids = map { $f->insert( 'mail.activity', { res_model => 'crm.lead', res_id => $_, summary => $kw->{summary},
            note => $kw->{note}, user_id => $kw->{user_id}, date_deadline => $kw->{date_deadline} } ) } @{ $args->[0] };
        return 'mail.activity(' . join( ',', @ids ) . ',)';
    };
    my $fileb = "$tmp/acts-brief.jsonl";
    # lead 2 has no salesperson, so the row names the assignee
    spew( $fileb, Odoo::Ops::json()->encode( { id => 2, summary => 'Chase quote', note => 'Ring after 2pm', due => '2026-10-20', user => 'tester',
        brief => '<p>Background: met at the expo, wants the timesheet module.</p>' } ) . "\n" );
    my $pb = run_op( $fake, 'crm.activity', file => $fileb );
    is_deeply( $pb->buckets, { schedule => 1, brief => 1 }, 'schedule plus the brief appended to the lead body' );
    my ($bc) = grep { $_->{bucket} eq 'brief' } @{ $pb->changes };
    is( $bc->{action}, 'write', 'the brief is a write on the lead' );
    like( $bc->{vals}{description}, qr/timesheet module/, 'into the body field' );
    ok( apply( $fake, $pb )->ok, 'applied' );
    like( $fake->record( 'crm.lead', 2 )->{description} // '', qr/timesheet module/, 'lead body carries the brief' );
    is_deeply( run_op( $fake, 'crm.activity', file => $fileb )->buckets, { unchanged => 1 }, 're-run: brief already there, activity exists' );

    my ($act) = grep { $fake->record( 'mail.activity', $_ )->{res_id} == 2 } @{ $fake->all_ids('mail.activity') };
    my $filee = "$tmp/acts-edit.jsonl";
    spew( $filee, join( "\n",
        Odoo::Ops::json()->encode( { id => 2, action => 'edit', summary => 'Chase quote', set => { due => '2026-10-27', note => 'Ring after 4pm' } } ),
        Odoo::Ops::json()->encode( { id => 2, action => 'edit', summary => 'No such activity', set => { due => '2026-10-27' } } ),
        Odoo::Ops::json()->encode( { id => 1, action => 'edit', activity => $act, set => { due => '2026-10-27' } } ) ) . "\n" );
    my $pe = run_op( $fake, 'crm.activity', file => $filee );
    is_deeply( $pe->buckets, { edit => 1, 'no-activity' => 2 }, 'edit by summary; unknown summary and wrong lead held' );
    my ($ec) = grep { $_->{bucket} eq 'edit' } @{ $pe->changes };
    is_deeply( $ec->{vals}, { date_deadline => '2026-10-27', note => 'Ring after 4pm' }, 'edit writes only the named fields' );
    is( $ec->{before}{date_deadline}, '2026-10-20', 'with a before-image' );
    my $re = apply( $fake, $pe );
    ok( $re->ok, 'edit applied' );
    is( $re->verified, 1, 'edit read back' );
    is( $fake->record( 'mail.activity', $act )->{date_deadline}, '2026-10-27', 'activity moved' );
    is_deeply( run_op( $fake, 'crm.activity', file => $filee )->buckets, { unchanged => 1, 'no-activity' => 2 }, 're-run: already as requested' );
    like( caught { run_op( $fake, 'crm.activity', file => do { spew( "$tmp/bad.jsonl", Odoo::Ops::json()->encode( { id => 2, action => 'edit', summary => 'Chase quote', set => { colour => 'red' } } ) . "\n" ); "$tmp/bad.jsonl" } ) },
        qr/cannot set 'colour'/, 'an unknown edit field is refused by name' );

    my @fb;
    $fake->{methods}{'mail.activity.action_feedback'} = sub ($f, $args, $kw) {
        push @fb, $kw->{feedback};
        delete $f->{data}{'mail.activity'}{$_} for @{ $args->[0] };
        return JSON::PP::false;
    };
    my $filed = "$tmp/acts-done.jsonl";
    spew( $filed, Odoo::Ops::json()->encode( { id => 2, action => 'done', activity => $act, feedback => 'Spoke to Jane; quote sent' } ) . "\n" );
    my $pd = run_op( $fake, 'crm.activity', file => $filed );
    is_deeply( $pd->buckets, { done => 1 }, 'done planned' );
    my $rd = apply( $fake, $pd );
    ok( $rd->ok, 'done applied through action_feedback' );
    is( $fb[0], 'Spoke to Jane; quote sent', 'with the feedback' );
    is( $rd->not_verified, 1, 'a done activity is gone, so it is reported not verified rather than verified' );
    ok( !$fake->record( 'mail.activity', $act ), 'activity removed by Odoo' );

    my $filec = "$tmp/acts-cancel.jsonl";
    spew( $filec, Odoo::Ops::json()->encode( { id => 1, action => 'cancel', summary => 'Follow up' } ) . "\n" );
    my $pc = run_op( $fake, 'crm.activity', file => $filec );
    is_deeply( $pc->buckets, { cancel => 1 }, 'cancel planned by summary' );
    my ($cc) = @{ $pc->changes };
    is( $cc->{action}, 'unlink', 'cancel unlinks the activity' );
    ok( $cc->{before}{summary}, 'with a before-image' );
    ok( apply( $fake, $pc )->ok, 'cancel applied' );
    ok( !$fake->record( 'mail.activity', $cc->{id} ), 'activity gone' );

    $fake->{fields}{'mail.activity.type'} = { name => { type => 'char', store => 1 }, res_model => { type => 'char', store => 1 } };
    $fake->insert( 'mail.activity.type', { id => 20, name => 'Grant review', res_model => 'crm.lead' } );
    $fake->insert( 'mail.activity.type', { id => 21, name => 'Expense Approval', res_model => 'hr.expense.sheet' } );
    my $f2 = "$tmp/acts2.jsonl";
    spew( $f2, Odoo::Ops::json()->encode( { id => 1, summary => 'Grant review', due => '2026-10-06', user => 'sam', type => 'grant review' } ) . "\n" );
    my ($tc) = grep { $_->{action} eq 'call' } @{ run_op( $fake, 'crm.activity', file => $f2 )->changes };
    is( $tc->{kwargs}{activity_type_id}, 20, 'activity type resolved by name' );
    is( $tc->{kwargs}{act_type_xmlid}, '', 'and the To-Do default not forced' );
    spew( $f2, Odoo::Ops::json()->encode( { id => 1, summary => 'x', due => '2026-10-06', type => 'Nope' } ) . "\n" );
    like( caught { run_op( $fake, 'crm.activity', file => $f2 ) }, qr/activity type 'Nope' matches 0/, 'unknown type refused' );
    spew( $f2, Odoo::Ops::json()->encode( { id => 1, summary => 'x', due => '2026-10-06', type => 'Expense Approval' } ) . "\n" );
    like( caught { run_op( $fake, 'crm.activity', file => $f2 ) }, qr/is for hr.expense.sheet, not leads/, 'type for another model refused' );
}

# --- crm.note ---------------------------------------------------------------------------

{
    my $fake = make_fake();
    $fake->{fields}{'mail.message'}{$_} = { type => 'char', store => 1 } for qw(subtype_id is_internal);
    $fake->{fields}{'mail.message.subtype'} = { name => { type => 'char', store => 1 }, internal => { type => 'boolean', store => 1 } };
    $fake->insert( 'mail.message.subtype', { id => 2, name => 'Note', internal => 1 } );
    $fake->insert( 'crm.tag', { id => 3, name => 'OCA - do not canvass' } );
    $fake->record( 'crm.lead', 4 )->{tag_ids} = [3];
    my $file = "$tmp/notes.jsonl";
    spew( $file, join( "\n", map { Odoo::Ops::json()->encode($_) }
        { id => 1, title => 'Follow-up outline 2026-09-29', body => '<ol><li>Thanks</li></ol>' },
        { id => 4, title => 'Follow-up outline 2026-09-29', body => '<p>x</p>' } ) . "\n" );
    my $plan = run_op( $fake, 'crm.note', file => $file );
    is_deeply( $plan->buckets, { note => 1, blocked => 1 }, 'OCA-tagged lead held' );
    apply( $fake, $plan );
    my ($m) = grep { $_->{res_id} == 1 && ( $_->{subtype_id} // 0 ) == 2 } map { $fake->record( 'mail.message', $_ ) } @{ $fake->all_ids('mail.message') };
    ok( $m, 'internal note on the lead' );
    like( $m->{body}, qr{^<p><strong>Follow-up outline 2026-09-29</strong></p><ol>}, 'title then body' );
    is_deeply( run_op( $fake, 'crm.note', file => $file )->buckets, { unchanged => 1, blocked => 1 }, 're-run logs nothing twice' );

    # the shipped 16 route is the direct create; a behaviour can name message_post instead
    spew( "$tmp/notes2.jsonl", Odoo::Ops::json()->encode( { id => 2, title => 'Other note', body => '<p>y</p>' } ) . "\n" );
    my ($first) = grep { $_->{action} eq 'create' } @{ run_op( $fake, 'crm.note', file => "$tmp/notes2.jsonl" )->changes };
    is( $first->{model}, 'mail.message', 'the shipped route: a mail.message created directly' );
    with_routes( "routes:\n  log_note: { via: message_post, why: test }\n", sub {
        my $mp = run_op( $fake, 'crm.note', file => "$tmp/notes2.jsonl" );
        my ($call) = @{ $mp->changes };
        is_deeply( [ @{$call}{qw(action model method)} ], [ 'call', 'crm.lead', 'message_post' ], 'a message_post route plans the lead call' );
        is( $call->{kwargs}{subtype_xmlid}, 'mail.mt_note', 'as an internal note' );
        like( $call->{kwargs}{body}, qr{^<p><strong>Other note</strong></p><p>y</p>\z}, 'with the same title-then-body' );
        ok( ( grep { $_ eq 'message_post' } @{ $mp->scope->{'crm.lead'} } ), 'and the plan scope allows exactly that call' );
        $fake->{methods}{'crm.lead.message_post'} = sub ($f, $args, $kw) {
            return $f->insert( 'mail.message', { model => 'crm.lead', res_id => $args->[0][0], message_type => $kw->{message_type}, body => $kw->{body} } );
        };
        my $r = apply( $fake, $mp );
        ok( $r->ok, 'applied through the lead\'s message_post' );
        is( $r->verified, 1, 'and the message Odoo returned was read back as a comment on that lead' );
    } );
    spew( "$tmp/notes3.jsonl", Odoo::Ops::json()->encode( { id => 2, title => 'Third note', body => '<p>z</p>' } ) . "\n" );
    with_routes( "routes: {}\n", sub {
        my ($c) = @{ run_op( $fake, 'crm.note', file => "$tmp/notes3.jsonl" )->changes };
        is( $c->{model}, 'mail.message', 'a behaviour with no route falls back to the direct create' );
    } );
    with_routes( "routes:\n  log_note: { via: carrier_pigeon }\n", sub {
        like( caught { run_op( $fake, 'crm.note', file => "$tmp/notes2.jsonl" ) }, qr/route log_note of crm\.lead names 'carrier_pigeon'/, 'a route this operation cannot follow is refused by name' );
    } );
}

# --- crm.lost ---------------------------------------------------------------------------

{
    my $fake = make_fake();
    $fake->{fields}{'crm.lost.reason'} = { name => { type => 'char', store => 1 } };
    $fake->{fields}{'crm.lead'}{lost_reason_id} = { type => 'many2one', relation => 'crm.lost.reason', store => 1 };
    $fake->insert( 'crm.lost.reason', { id => 1, name => 'Too expensive' } );
    $fake->{methods}{'crm.lead.action_set_lost'} = sub ($f, $args, $kw) {
        for my $id ( @{ $args->[0] } ) {
            my $r = $f->record( 'crm.lead', $id );
            @$r{qw(active probability)} = ( 0, 0 );
            $r->{lost_reason_id} = $kw->{lost_reason_id} if $kw->{lost_reason_id};
        }
        return undef;
    };
    $fake->record( 'crm.lead', 3 )->{active} = 0;
    like( caught { run_op( $fake, 'crm.lost', ids => '1', reason => 'Dead' ) }, qr/lost reason 'Dead' matches 0/,
        'a reason must exist' );
    my $plan = run_op( $fake, 'crm.lost', ids => '1,2,3' );
    is_deeply( $plan->buckets, { lost => 2, unchanged => 1 }, 'already-archived lead unchanged' );
    my $stale = run_op( $fake, 'crm.lost', ids => '1' );
    $fake->record( 'crm.lead', 1 )->{stage_id} = 2;
    my $err = caught { apply( $fake, $stale ) };
    ok( $err && $err->code eq 'stale', 'stage moved since planning: stale' );
    $fake->record( 'crm.lead', 1 )->{stage_id} = undef;
    my $r = apply( $fake, run_op( $fake, 'crm.lost', ids => '1,2', reason => 'too expensive' ) );
    ok( $r->ok, 'applied' );
    is( $fake->record( 'crm.lead', 1 )->{active}, 0, 'archived on the server' );
    is( $fake->record( 'crm.lead', 2 )->{lost_reason_id}, 1, 'reason recorded' );

    $fake->{methods}{'crm.lead.action_unarchive'} = sub ($f, $args, $kw) {
        for my $id ( @{ $args->[0] } ) {
            my $r = $f->record( 'crm.lead', $id );
            @$r{qw(active lost_reason_id probability)} = ( 1, undef, 99.3 );
        }
        return 1;
    };
    my $rp = run_op( $fake, 'crm.lost', ids => '1,4', restore => 1 );
    is_deeply( $rp->buckets, { restore => 1, unchanged => 1 }, 'restore: archived one restored, active one unchanged' );
    apply( $fake, $rp );
    is( $fake->record( 'crm.lead', 1 )->{active}, 1, 'restored on the server' );
    ok( caught { run_op( $fake, 'crm.lost', ids => '1', restore => 1, reason => 'too expensive' ) }, 'restore with a reason refused' );
}

# --- crm.set ----------------------------------------------------------------------------

{
    my $fake = make_fake();
    $fake->record( 'crm.lead', $_ )->{probability} = 93.4 for 1 .. 5;
    $fake->record( 'crm.lead', 5 )->{probability} = 0;
    my $plan = run_op( $fake, 'crm.set', tag => 'Odoo Expo 2026', values => '{"probability":0}' );
    is_deeply( $plan->buckets, { set => 4, unchanged => 1 }, 'only leads not already at the value' );
    my $r = apply( $fake, $plan );
    is( $fake->record( 'crm.lead', 1 )->{probability}, 0, 'set on the server' );
    like( caught { run_op( $fake, 'crm.set', ids => '1', values => '{"stage":"New"}' ) }, qr/use crm.assign/,
        'relational fields refused' );
    like( caught { run_op( $fake, 'crm.set', ids => '1', values => '{"shoe":1}' ) }, qr/not in the crm profile/,
        'unknown field refused' );
    my $wctx = ctx_for( $fake, allow_writes => 1, approval => 'none' );
    my $undo = $wctx->guard->with_scope( {}, 'revert', sub { Odoo::Ops::Runner->revert_plan( $wctx, $r->to_hash->{journal} ) } );
    apply( $fake, $undo );
    is( $fake->record( 'crm.lead', 1 )->{probability}, 93.4, 'revert restores the old value' );
}

# --- crm.attach -------------------------------------------------------------------------

{
    my $fake = make_fake();
    spew( "$tmp/card-front.jpg", "JPEGBYTES" );
    spew( "$tmp/card-back.jpg",  "MOREBYTES" );
    my $files = "$tmp/card-front.jpg,$tmp/card-back.jpg";
    like( caught { run_op( $fake, 'crm.attach', tag => 'Odoo Expo 2026', files => $files ) },
        qr/exactly one lead; the selector matches 5/, 'more than one lead refused' );
    my $plan = run_op( $fake, 'crm.attach', ids => '1', files => $files );
    is_deeply( $plan->buckets, { attach => 2 }, 'two attachments planned' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'attached' );
    my @att = map { $fake->record( 'ir.attachment', $_ ) } @{ $fake->all_ids('ir.attachment') };
    is_deeply( [ sort map { "$_->{name}:$_->{res_model}:$_->{res_id}:$_->{mimetype}" } @att ],
        [ 'card-back.jpg:crm.lead:1:image/jpeg', 'card-front.jpg:crm.lead:1:image/jpeg' ], 'on the lead, typed' );
    is( $att[0]{datas}, MIME::Base64::encode_base64( 'JPEGBYTES', '' ), 'content base64' );
    is_deeply( run_op( $fake, 'crm.attach', ids => '1', files => $files )->buckets, { unchanged => 2 },
        're-run attaches nothing twice' );
}

# --- comms.render -------------------------------------------------------------------

my $tpl = "$tmp/followup.yaml";
spew( $tpl, <<'YAML' );
campaign: expo-followup
subject: "Hello [% lead.contact_name %] from Expo"
body: |
  <p>Dear [% lead.contact_name | html %],</p>
  <p>Tags: [% lead.tags.join(', ') | html %]</p>
  <p>[% sender.name | html %]</p>
YAML

my $fake = make_fake();
my $rep  = run_op( $fake, 'comms.render', tag => 'Odoo Expo 2026', template => $tpl );
is( $rep->{selected}, 5, 'five leads selected' );
is_deeply( $rep->{counts}, { rendered => 2, 'no-email' => 1, blacklisted => 1, 'already-sent' => 1 },
    'set-asides by bucket; the rest rendered' );
unlike( Odoo::Ops::json()->encode($rep), qr/\@|Ann|Bo\b/, 'report carries no personal data' );
ok( -s $rep->{preview}, 'preview written' );
my @idx = do { open my $fh, '<', $rep->{messages} or die; map { Odoo::Ops::json()->decode($_) } <$fh> };
is_deeply( [ map { $_->{lead_id} } @idx ], [ 1, 2 ], 'index lists the rendered leads' );
is( $idx[0]{subject}, 'Hello Ann from Expo', 'subject rendered per lead' );
my $body1 = do { open my $fh, '<:raw', $idx[0]{file} or die; local $/; <$fh> };
like( $body1, qr{<p>Dear Ann,</p>\s*<p>Tags: Odoo Expo 2026</p>\s*<p>Test User</p>}, 'body rendered with lead and sender' );
is( scalar @{ $fake->object_calls('create') }, 0, 'render created nothing' );

# --- comms.send ------------------------------------------------------------------------

{
    my $test = run_op( $fake, 'comms.send', messages => $rep->{messages}, test => 1 );
    is_deeply( $test->buckets, { 'test-send' => 1 }, 'test plan: one send' );
    my ($c) = @{ $test->changes };
    is( $c->{model}, 'res.partner', 'to the user\'s own contact' );
    is( $c->{id}, 7, 'their partner' );
    like( $c->{subject}, qr/^\[TEST\] Hello Ann/, 'marked as a test' );
    my $r = apply( $fake, $test );
    ok( $r->ok, 'test sent' );
    is( scalar( grep { $_->{model} eq 'crm.lead' && $_->{subject} =~ /TEST/ }
            map { $fake->record( 'mail.message', $_ ) } @{ $fake->all_ids('mail.message') } ), 0,
        'no lead history touched by the test' );
    is( $fake->{composer}{1}{composition_mode}, 'mass_mail', 'composer in mass_mail mode' );
    is( $fake->{composer}{1}{auto_delete_message}, JSON::PP::false, 'history copy kept' );

    # the composer mode is the lead behaviour's route send_email
    with_routes( "routes:\n  send_email: { via: mail.compose.message comment, why: test }\n", sub {
        my ($ct) = @{ run_op( $fake, 'comms.send', messages => $rep->{messages}, test => 1 )->changes };
        is( $ct->{composer_mode}, 'comment', 'the plan carries the mode the route names' );
        my $ids_before = scalar keys %{ $fake->{composer} };
        ok( apply( $fake, run_op( $fake, 'comms.send', messages => $rep->{messages}, test => 1 ) )->ok, 'sent through that route' );
        my ($last) = map { $fake->{composer}{$_} } sort { $b <=> $a } keys %{ $fake->{composer} };
        is( scalar( keys %{ $fake->{composer} } ), $ids_before + 1, 'one more composer made' );
        is( $last->{composition_mode}, 'comment', 'in the mode the route names' );
        is( $last->{context}{default_composition_mode}, 'comment', 'with the same default in the context' );
    } );
    with_routes( "routes: {}\n", sub {
        my ($ct) = @{ run_op( $fake, 'comms.send', messages => $rep->{messages}, test => 1 )->changes };
        is( $ct->{composer_mode}, 'mass_mail', 'a behaviour with no route falls back to mass_mail' );
    } );
    with_routes( "routes:\n  send_email: { via: smtp_by_hand }\n", sub {
        like( caught { run_op( $fake, 'comms.send', messages => $rep->{messages}, test => 1 ) }, qr/route send_email of crm\.lead names 'smtp_by_hand'/, 'a route this operation cannot follow is refused by name' );
    } );
}

{
    like( caught { run_op( $fake, 'comms.send', messages => $rep->{messages}, max => 1 ) }, qr/exceed max=1/,
        'max enforced' );

    # from = salesperson (default): no salesperson / no email address -> held
    $fake->record( 'crm.lead', 1 )->{user_id} = 6;    # a salesperson without an email
    is_deeply( run_op( $fake, 'comms.send', messages => $rep->{messages} )->buckets,
        { 'no-sender' => 2 }, 'no salesperson, or one without email: held, never sent as someone else' );
    is_deeply( run_op( $fake, 'comms.send', messages => $rep->{messages}, from => 'none' )->buckets,
        { send => 2 }, 'from=none leaves the sender to Odoo' );
    like( caught { run_op( $fake, 'comms.send', messages => $rep->{messages}, from => 'me' ) }, qr/from must be/,
        'unknown from refused' );
    $fake->record( 'crm.lead', $_ )->{user_id} = 5 for 1, 2;

    # the owner edits one message; one lead's email changes before planning
    my $f2 = $idx[1]{file};
    spew( $f2, "<p>Dear Bo, a personal note.</p>\n" );
    my $plan = run_op( $fake, 'comms.send', messages => $rep->{messages} );
    is_deeply( $plan->buckets, { send => 2 }, 'two sends planned' );
    is( $plan->changes->[0]{email_from}, '"Sam Sales" <sam@ours.example>', 'from the salesperson' );
    ok( grep( { /1 message file\(s\) edited/ } @{ $plan->{notes} } ), 'edited file noted' );
    my ($bo) = grep { $_->{id} == 2 } @{ $plan->changes };
    like( $bo->{body}, qr/a personal note/, 'plan carries the edited text' );

    # lead 1's email changes after planning: stale, nothing sent
    my $saved = $fake->record( 'crm.lead', 1 )->{email_from};
    $fake->record( 'crm.lead', 1 )->{email_from} = 'ann@new.example';
    my $err = caught { apply( $fake, $plan ) };
    ok( $err && $err->code eq 'stale', 'email changed after planning: stale' );
    $fake->record( 'crm.lead', 1 )->{email_from} = $saved;

    my $r = apply( $fake, $plan );
    ok( $r->ok, 'sent' );
    is( $r->verified, 2, 'each send found in the lead history afterwards' );
    my ($last) = map { $fake->{composer}{$_} } sort { $b <=> $a } keys %{ $fake->{composer} };
    is( $last->{email_from}, '"Sam Sales" <sam@ours.example>', 'the composer got the salesperson as sender' );

    my $wctx = ctx_for( $fake, allow_writes => 1, approval => 'none' );
    my $undo = $wctx->guard->with_scope( {}, 'revert',
        sub { Odoo::Ops::Runner->revert_plan( $wctx, $r->to_hash->{journal} ) } );
    is_deeply( $undo->buckets, { irreversible => 2 }, 'a sent email is held as irreversible, never "undone"' );
    like( $undo->changes->[0]{reason}, qr/^comms\.send has no inverse/, 'naming the operation that sent it' );
    my @hist = grep { $_->{model} eq 'crm.lead' && $_->{res_id} == 2 }
        map { $fake->record( 'mail.message', $_ ) } @{ $fake->all_ids('mail.message') };
    like( $hist[0]{body}, qr/a personal note/, 'the edited body is what was sent' );

    my $re = run_op( $fake, 'comms.render', tag => 'Odoo Expo 2026', template => $tpl );
    is( $re->{counts}{'already-sent'}, 3, 're-render sets the sent leads aside' );
    ok( !$re->{counts}{rendered}, 'nothing left to render' );

    my $replan = run_op( $fake, 'comms.send', messages => $rep->{messages} );
    is_deeply( $replan->buckets, { 'already-sent' => 2 }, 're-planning the old render sends nothing twice' );
}

# --- comms.send on 17+ (V15) --------------------------------------------------------
# 18 and 19 live 2026-10-13; 17 from the 17.0 composer source.

for my $series ( 17, 18, 19 ) {
    my $f = make_fake( series => $series );
    my $rp = run_op( $f, 'comms.render', tag => 'Odoo Expo 2026', template => $tpl );
    is( $rp->{counts}{rendered}, 2, "series $series: rendered, the earlier email_outgoing message counts as sent" );
    is( $rp->{counts}{'already-sent'}, 1, "series $series: already-sent sees an email_outgoing copy" );

    my $test = run_op( $f, 'comms.send', messages => $rp->{messages}, test => 1 );
    my $note = grep { /not probed live/ } @{ $test->{notes} };
    is( $note ? 1 : 0, $series == 17 ? 1 : 0, "series $series: the plan " . ( $series == 17 ? 'says' : 'does not say' ) . ' the shape is from source' );
    ok( apply( $f, $test )->ok, "series $series: test send applied" );
    my $w = $f->{composer}{1};
    is( $w->{composition_mode}, 'mass_mail', "series $series: composer in mass_mail mode" );
    is( $w->{res_ids}, '[7]', "series $series: the record in res_ids, as a text" );
    ok( !exists $w->{auto_delete_message} && !exists $w->{res_id}, "series $series: neither of the fields the 17+ composer lost" );
    is( $w->{force_send}, JSON::PP::false, "series $series: force_send off, the mail waits in the queue" );
    ok( !defined $w->{context}, "series $series: no active_ids context" );

    $f->record( 'crm.lead', $_ )->{user_id} = 5 for 1, 2;
    my $plan = run_op( $f, 'comms.send', messages => $rp->{messages} );
    is_deeply( $plan->buckets, { send => 2 }, "series $series: two sends planned" );
    my $r = apply( $f, $plan );
    ok( $r->ok, "series $series: sent" );
    is( $r->verified, 2, "series $series: each send found in the lead history" );
    my ($last) = map { $f->{composer}{$_} } sort { $b <=> $a } keys %{ $f->{composer} };
    is( $last->{email_from}, '"Sam Sales" <sam@ours.example>', "series $series: the composer got the salesperson as sender" );
    my @queued = grep { $_->{state} eq 'outgoing' } map { $f->record( 'mail.mail', $_ ) } @{ $f->all_ids('mail.mail') };
    is( scalar @queued, 3, "series $series: a mail.mail queued for each send, the test included" );
    my $jtext = do { open my $jh, '<', $r->to_hash->{journal} or die; local $/; <$jh> };
    is( scalar( () = $jtext =~ /"mail_state":"outgoing"/g ), 2, "series $series: the journal records the queued mail of each send" );

    my $again = run_op( $f, 'comms.send', messages => $rp->{messages} );
    is_deeply( $again->buckets, { 'already-sent' => 2 }, "series $series: re-planning sends nothing twice" );
}

{
    my $e20 = make_fake( series => 20 );
    my $err = caught { run_op( $e20, 'comms.send', messages => $rep->{messages} ) };
    ok( $err && $err->code eq 'series', 'an unprobed series is refused by name' );
    like( $err->message, qr/16, 17, 18, 19/, 'naming the series that are implemented' );
}

done_testing;
