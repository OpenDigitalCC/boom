use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Test::FakeOdoo;
use Odoo::Test::CRMFixture qw(crm_fields);

sub caught :prototype(&) { my $c = shift; local $@; eval { $c->(); 1 } ? undef : $@ }

my $tmp = tempdir( CLEANUP => 1 );

my %records = (
    'crm.tag'    => [ { id => 1, name => 'Expo 2026' }, { id => 2, name => 'OXP 2025' } ],
    'crm.stage'  => [ { id => 1, name => 'New' }, { id => 2, name => 'Qualified' } ],
    'utm.source' => [ { id => 1, name => 'Odoo Experience' } ],
    'crm.lead'   => [
        { name => 'L1', email_from => 'a@one.example', type => 'lead', stage_id => 1, tag_ids => [2], source_id => 1 },
        { name => 'L2', email_from => 'A@One.example ', type => 'lead', stage_id => 1, tag_ids => [ 1, 2 ] },
        { name => 'L3', email_from => 'b@two.example', type => 'opportunity', stage_id => 2 },
        { name => 'L4', type => 'lead', stage_id => 1, description => '<p>hello</p>' },
        { name => 'L5', email_from => 'c@three.example', type => 'lead', active => 0 },
    ],
);

sub ctx_for ($fake) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new(
            url => 'https://odoo.example', db => 'd', login => 'l', runs_dir => "$tmp/runs",
        ),
        credential => { login => 'l', api_key => 'k' },
        transport  => $fake,
        retries    => [0],
        now        => sub { 1790000000 },
    );
}

my $reg = Odoo::Ops::Registry->new;
ok( ( grep { $_ eq 'crm.inspect' } $reg->names ), 'crm.inspect registered' );
ok( ( grep { $_ eq 'crm.export' } $reg->names ),  'crm.export registered' );

# --- inspect ---------------------------------------------------------------------

{
    my $fake = Odoo::Test::FakeOdoo->new( fields => crm_fields(), records => \%records );
    my $ctx  = ctx_for($fake);
    my $r    = $reg->class_for('crm.inspect')->new( ctx => $ctx )->run;

    ok( $r->{profile}{validation}{ok}, 'profile matches the fixture' );
    is( $r->{profile}{series}, 16, 'crm 16 profile from the source tree' );
    is( $r->{leads}{active},   4, 'active leads' );
    is( $r->{leads}{archived}, 1, 'archived leads' );
    is( $r->{leads}{with_email},    3, 'with email' );
    is( $r->{leads}{without_email}, 1, 'without email' );
    is( $r->{leads}{emails_shared_by_several}, 1, 'shared email found case- and space-insensitively' );
    is_deeply( $r->{by}{stage}, { New => 3, Qualified => 1 }, 'by stage' );
    is_deeply( $r->{by}{tags}, { 'Expo 2026' => 1, 'OXP 2025' => 2, '(none)' => 2 }, 'by tag, untagged counted' );
    is_deeply( $r->{by}{type}, { lead => 3, opportunity => 1 }, 'by type' );
    is( $r->{modules}{unreadable}, 'access', 'module list unreadable reported, not fatal' );

    my $json = Odoo::Ops::json()->encode($r);
    unlike( $json, qr/one\.example|two\.example|L1|hello/, 'report carries no lead data' );
    is( scalar @{ $fake->object_calls('write') }, 0, 'inspect wrote nothing' );
}

# --- series 19: crm.lead has no mobile (core.check live 2026-10-13) ---------------

{
    my $fields = crm_fields();
    delete $fields->{'crm.lead'}{mobile};
    my $fake = Odoo::Test::FakeOdoo->new( series => 19, fields => $fields, records => \%records );
    my $r    = $reg->class_for('crm.inspect')->new( ctx => ctx_for($fake) )->run;
    is( $r->{profile}{series}, 19, 'a 19 server gets the 19 crm profile' );
    ok( $r->{profile}{validation}{ok}, 'which validates without mobile' );
    is_deeply( $r->{profile}{warnings}, [], 'and with no fallback warning' );
    my $e = $reg->class_for('crm.export')->new( ctx => ctx_for($fake), params => { out => "$tmp/z.jsonl" } )->run;
    ok( !exists $e->{fields}{mobile}, 'export carries no mobile descriptor on 19' );
}

# --- read_group count key (V14) ---------------------------------------------------
# Live 2026-10-13 on 16, 18 and 19: a lazy grouping answers <field>_count and
# lazy=false answers __count. The reader takes either, or both.

for my $shape (qw(default field __count both)) {
    my $fake = Odoo::Test::FakeOdoo->new( fields => crm_fields(), records => \%records, count_key => $shape );
    my $r    = $reg->class_for('crm.inspect')->new( ctx => ctx_for($fake) )->run;
    is_deeply( $r->{by}{stage}, { New => 3, Qualified => 1 }, "by stage with count key '$shape'" );
    is_deeply( $r->{by}{tags}, { 'Expo 2026' => 1, 'OXP 2025' => 2, '(none)' => 2 }, "by tag with count key '$shape'" );
}
{
    my $fake = Odoo::Test::FakeOdoo->new( fields => crm_fields(), records => \%records );
    my $rows = $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'crm.lead', 'read_group',
        [ [], ['type'], ['type'] ], { lazy => JSON::PP::false } );
    ok( exists $rows->[0]{__count} && !exists $rows->[0]{type_count}, 'the fake answers __count for lazy=false, as probed' );
    $rows = $fake->call( 'object', 'execute_kw', 'd', 2, 'k', 'crm.lead', 'read_group', [ [], ['type'], ['type'] ], { lazy => 1 } );
    ok( exists $rows->[0]{type_count} && !exists $rows->[0]{__count}, 'and <field>_count for a lazy grouping' );
}

# --- export ----------------------------------------------------------------------

{
    my $fake = Odoo::Test::FakeOdoo->new( fields => crm_fields(), records => \%records );
    my $ctx  = ctx_for($fake);
    my $r    = $reg->class_for('crm.export')->new( ctx => $ctx, params => { archived => 1 } )->run;
    is( $r->{count}, 5, 'archived included on request' );
    ok( !exists $r->{rows}, 'rows stay in the file unless asked inline' );
    is( $r->{fields}{type}{portable_type}, 'enum', 'descriptor carries a portable type' );
    is_deeply( $r->{fields}{type}{values}, [qw(lead opportunity)], 'enum values from the selection keys' );
    is( $r->{fields}{type}{labels}{opportunity}, 'Opportunity', 'and their labels' );
    is( $r->{fields}{title}{portable_type}, 'text', 'char reads as text' );
    ok( !exists $r->{fields}{stage}{portable_type}, 'many2one has no portable reading unless the profile says' );
    ok( -s $r->{file}, 'export file written' );
    unlike( Odoo::Ops::json()->encode($r), qr/example/, 'report carries no lead data' );

    open my $fh, '<', $r->{file} or die;
    my @rows = map { Odoo::Ops::json()->decode($_) } <$fh>;
    close $fh;
    my ($l2) = grep { $_->{title} eq 'L2' } @rows;
    is_deeply( $l2->{tags}, [ 'Expo 2026', 'OXP 2025' ], 'tags exported by name' );
    is_deeply( $l2->{stage}, { id => 1, name => 'New' }, 'many2one as {id, name}' );
    is( $l2->{email}, 'A@One.example ', 'values verbatim - export does not clean' );
    my ($l3) = grep { $_->{title} eq 'L3' } @rows;
    is( $l3->{notes}, undef, 'Odoo false-for-empty becomes null' );
    ok( !exists $l3->{blacklisted}, 'non-stored computed fields not in the default set' );

    my $r2 = $reg->class_for('crm.export')->new( ctx => ctx_for($fake),
        params => { fields => 'title,email', out => "$tmp/x.jsonl" } )->run;
    is( $r2->{count}, 4, 'active only by default' );
    is_deeply( [ sort keys %{ $r2->{fields} } ], [qw(email title)], 'explicit field list: descriptors of just those' );

    my $r3 = $reg->class_for('crm.export')->new( ctx => ctx_for($fake),
        params => { fields => 'title,type', out => "$tmp/y.jsonl", inline => 1 } )->run;
    is( scalar @{ $r3->{rows} }, 4, 'inline: rows returned beside fields' );
    ok( exists $r3->{rows}[0]{title} && exists $r3->{fields}{title}, 'row keys match descriptor keys' );
}

{
    my $fields = crm_fields();
    delete $fields->{'crm.lead'}{mobile};
    my $fake = Odoo::Test::FakeOdoo->new( fields => $fields, records => \%records );
    my $err  = caught { $reg->class_for('crm.export')->new( ctx => ctx_for($fake) )->run };
    ok( $err && $err->is_refused, 'export refused when the profile does not match' );
    like( $err->message, qr/lead\.mobile -> crm\.lead\.mobile/, 'naming the missing field' );
}

done_testing;
