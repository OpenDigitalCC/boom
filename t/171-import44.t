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
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Quiet qw(quiet_context);
use Odoo::Ops::Source;

# import-44: T-1 the datetime:FORMAT:ZONE transform. (T-2, quiet on set and action, is in the second half.)

my $tmp = tempdir( CLEANUP => 1 );
sub spew ($path, $text) { open my $fh, '>:utf8', $path or die $!; print {$fh} $text; close $fh }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : "$@" }

sub rows ($csv, $fields) {
    spew( "$tmp/in.csv", $csv );
    spew( "$tmp/m.yaml", "source: t\ntarget: hr.attendance\nreader: { kind: csv, path: in.csv, key: ID }\nfields:\n$fields" );
    return Odoo::Ops::Source->load("$tmp/m.yaml")->rows;
}
sub load_err ($fields) { return caught { rows( "ID,T\n1,x\n", $fields ) } }

# --- a 12-hour clock in New York across both clock changes ------------------------------------------------------------------
my $r = rows( <<'CSV', q{  at: { from: T, transform: ["datetime:%m/%d/%Y %I:%M %p:America/New_York"] }} . "\n" );
ID,T
1,03/07/2026 11:30 PM
2,03/08/2026 03:30 AM
3,03/08/2026 02:30 AM
4,11/01/2026 01:30 AM
5,11/01/2026 12:15 AM
6,11/01/2026 12:00 PM
7,07/04/2026 12:00 AM
8,11/02/2026 01:30 am
9,13/45/2026 01:30 PM
10,not a time
11,
CSV
is( $r->[0]{values}{at}, '2026-03-08 04:30:00', 'the evening before the spring change is EST (UTC-5)' );
is( $r->[1]{values}{at}, '2026-03-08 07:30:00', 'after the spring change it is EDT (UTC-4)' );
ok( !$r->[0]{held} && !$r->[1]{held}, 'a clean conversion holds nothing' );
ok( !defined $r->[2]{values}{at}, 'a time the clocks skip has no value' );
like( $r->[2]{held}, qr/^rule:at invalid:datetime '03\/08\/2026 02:30 AM' \(this local time does not exist.*2026-03-08 06:30:00 UTC and 2026-03-08 07:30:00 UTC.*zone America\/New_York\)/, 'a skipped local time is held with the value, the two instants and the zone' );
like( $r->[3]{held}, qr/this local time happens twice.*2026-11-01 05:30:00 UTC or 2026-11-01 06:30:00 UTC.*zone America\/New_York/, 'a repeated local time is held with both candidates' );
is( $r->[4]{values}{at}, '2026-11-01 04:15:00', '12:15 AM is 00:15, still EDT on the autumn change day' );
is( $r->[5]{values}{at}, '2026-11-01 17:00:00', '12:00 PM is noon, EST after the change' );
is( $r->[6]{values}{at}, '2026-07-04 04:00:00', '12:00 AM is midnight' );
is( $r->[7]{values}{at}, '2026-11-02 06:30:00', 'am in lower case reads' );
like( $r->[8]{held}, qr/invalid:datetime '13\/45\/2026 01:30 PM' \(not a real date; zone America\/New_York\)/, 'month 13 is held, value and zone named' );
like( $r->[9]{held}, qr/invalid:datetime 'not a time' \(does not match the format.*zone America\/New_York\)/, 'text that does not parse is held, value and zone named' );
ok( !$r->[10]{held} && !defined $r->[10]{values}{at}, 'an empty value is empty, not held' );

# --- an offset in the value (%z), a fixed ZONE, UTC -------------------------------------------------------------------------
$r = rows( <<'CSV', <<'Y' );
ID,T,U
1,2026-07-01T09:00:00+05:30,2026-07-01 09:00:00
2,2026-07-01T23:30:00-0800,2026-12-31 23:59:59
3,2026-07-01T09:00:00Z,2026-02-30 10:00:00
4,2026-07-01 09:00,x
CSV
  off:   { from: T, transform: ["datetime:%Y-%m-%dT%H:%M:%S%z"] }
  fixed: { from: U, transform: ["datetime:%Y-%m-%d %H:%M:%S:+05:30"] }
  utc:   { from: U, transform: ["datetime:%Y-%m-%d %H:%M:%S:UTC"] }
Y
is( $r->[0]{values}{off}, '2026-07-01 03:30:00', '+05:30 in the value is taken off' );
is( $r->[1]{values}{off}, '2026-07-02 07:30:00', '-0800 in the value crosses midnight into the next day' );
is( $r->[2]{values}{off}, '2026-07-01 09:00:00', 'Z is UTC' );
is( $r->[0]{values}{fixed}, '2026-07-01 03:30:00', 'a fixed +05:30 zone' );
is( $r->[1]{values}{fixed}, '2026-12-31 18:29:59', 'a fixed offset needs no tz database' );
is( $r->[0]{values}{utc}, '2026-07-01 09:00:00', 'UTC is unchanged' );
like( $r->[2]{held}, qr/invalid:datetime '2026-02-30 10:00:00' \(not a real date; zone \+05:30\)/, '30 February is not a date' );
like( $r->[3]{held}, qr/invalid:datetime '2026-07-01 09:00' \(does not match the format.*zone the offset in the value\)/, 'a value with no offset under %z is held' );

# --- the zone from a column -------------------------------------------------------------------------------------------------
$r = rows( <<'CSV', q{  at: { from: T, transform: ["datetime:%Y-%m-%d %H:%M:@TZ"] }} . "\n" );
ID,T,TZ
1,2026-01-15 09:00,America/New_York
2,2026-07-15 09:00,Europe/London
3,2026-07-15 09:00,+02:00
4,2026-07-15 09:00,Mars/Olympus
5,2026-07-15 09:00,
6,2026-07-15 09:00,UTC
CSV
is( $r->[0]{values}{at}, '2026-01-15 14:00:00', '@column: New York in winter' );
is( $r->[1]{values}{at}, '2026-07-15 08:00:00', '@column: London in summer is BST' );
is( $r->[2]{values}{at}, '2026-07-15 07:00:00', '@column: an offset in the column' );
like( $r->[3]{held}, qr/invalid:datetime '2026-07-15 09:00' \('Mars\/Olympus' is not a known zone; zone 'Mars\/Olympus' from column TZ\)/, 'an unknown zone in the column is held, value and zone named' );
like( $r->[4]{held}, qr/zone column 'TZ' is empty; zone \@TZ/, 'an empty zone column is held by name' );
is( $r->[5]{values}{at}, '2026-07-15 09:00:00', '@column: UTC' );

# --- the mapping is refused at load for a transform that cannot work --------------------------------------------------------
like( load_err(qq{  at: { from: T, transform: ["datetime:%Y-%m-%d %H:%M"] }\n}), qr/mapping field 'at': transform 'datetime:.*needs a zone/, 'no zone and no %z is refused at load' );
like( load_err(qq{  at: { from: T, transform: ["datetime:%Y-%m-%d %H:%M:Mars/Olympus"] }\n}), qr/names a zone that is not known \('Mars\/Olympus'\)/, 'an unknown IANA name is refused at load' );
like( load_err(qq{  at: { from: T, transform: ["datetime:%Y-%m-%d %I:%M:UTC"] }\n}), qr/12-hour clock \(%I\) but no %p/, '%I without %p is refused at load' );
like( load_err(qq{  at: { from: T, transform: ["datetime:%H:%M:UTC"] }\n}), qr/needs a year.*month.*day/, 'a format with no date is refused at load' );
like( load_err(qq{  at: { from: T, transform: ["datetime:%Y-%m-%d %Q:UTC"] }\n}), qr/unsupported directive '%Q'/, 'an unsupported directive is refused at load' );
like( load_err(qq{  at: { from: T, transform: [datetime] }\n}), qr/transform 'datetime' needs an argument/, 'no argument is refused' );

# ============================================================================================================================
# T-2: quiet on core.set and core.action, one rule across core.make, core.set and core.action
# ============================================================================================================================
my $reg = Odoo::Ops::Registry->new;
my $n   = 0;
mkdir "$tmp/runs";
my $c = sub { { type => 'char', store => 1 } };
my $i = sub { { type => 'integer', store => 1 } };
my $b = sub { { type => 'boolean', store => 1 } };
my $m2o = sub ($rel) { { type => 'many2one', relation => $rel, store => 1 } };
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ( $fake, $op, %p ) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub go ( $fake, $plan ) {
    my $dir = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir );
}
my @FLAGS = sort keys %{ quiet_context() };

for my $series ( 16, 18 ) {
    my $f = Odoo::Test::FakeOdoo->new(
        series => $series,
        fields => { 'crm.lead' => { id => $i->(), name => $c->(), user_id => $m2o->('res.users'), priority => $c->() },
                    'res.partner' => { id => $i->(), name => $c->() } },
        records => { 'crm.lead' => [ { id => 5, name => 'L', user_id => 2, priority => '0' } ], 'res.partner' => [ { id => 3, name => 'P' } ],
                     'ir.module.module' => [ { name => 'crm', state => 'installed' } ] },
    );
    my %p = ( model => 'crm.lead', id => 5, 'set.user_id' => 9 );
    my $loud = run_op( $f, 'core.set', %p );
    ok( !( $loud->changes->[0]{context} && %{ $loud->changes->[0]{context} } ), "$series: core.set not quiet sends no context" );
    my $q = run_op( $f, 'core.set', %p, quiet => 1 );
    my $ch = $q->changes->[0];
    is_deeply( [ sort keys %{ $ch->{context} } ], \@FLAGS, "$series: core.set quiet sends the shared context (the behaviour key is the same one)" );
    like( $ch->{line}, qr/quiet: sends .*mail_auto_subscribe_no_notify.* \(silences: emails the new assignee/, "$series: the plan names the keys and the effect silenced" );
    my $res = go( $f, $q );
    is( $res->to_hash->{counts}{done}, 1, "$series: applied" ) or diag explain $res->to_hash;
    ok( JSON::PP::encode_json( $f->object_calls('write')->[0] ) =~ /mail_auto_subscribe_no_notify/, "$series: the write reached Odoo with the context" )
        or diag explain $f->object_calls('write');

    # a field with no recorded effect: the shared context is still sent and the plan says so
    my $q2 = run_op( $f, 'core.set', model => 'crm.lead', id => 5, 'set.priority' => '2', quiet => 1 );
    is_deeply( [ sort keys %{ $q2->changes->[0]{context} } ], \@FLAGS, "$series: no recorded effect: the shared context alone" );
    like( $q2->changes->[0]{line}, qr/no recorded effect applies/, "$series: and the plan says so" );
    my $q3 = run_op( $f, 'core.set', model => 'res.partner', id => 3, 'set.name' => 'Q', quiet => 1 );
    like( $q3->changes->[0]{line}, qr/no recorded effect applies/, "$series: a model with no behaviour entry: same" );
    ok( !$q3->changes->[0]{context}{mail_activity_quick_update}, "$series: no behaviour key invented" );

    # the same rule on core.make
    my $m = run_op( $f, 'core.make', model => 'res.partner', 'set.name' => 'N', quiet => 1 );
    is_deeply( [ sort keys %{ $m->changes->[0]{context} } ], \@FLAGS, "$series: core.make on a model with no recorded context: shared context, no refusal" );
    like( $m->changes->[0]{line}, qr/no recorded effect applies/, "$series: core.make says so too" );
    my $m2 = run_op( $f, 'core.make', model => 'crm.lead', 'set.name' => 'N', 'set.user_id' => 9, quiet => 1 );
    like( $m2->changes->[0]{line}, qr/quiet: sends .*mail_auto_subscribe_no_notify.*silences: emails the assignee/, "$series: core.make with an assignee names the effect" );
}

# core.action: the same option; the caller's context wins on a shared key
for my $series ( 16, 18 ) {
    my $f = Odoo::Test::FakeOdoo->new(
        series => $series,
        fields => { 'mail.activity' => { id => $i->(), display_name => $c->(), active => $b->(), activity_type_id => $m2o->('mail.activity.type'),
                        res_model => $c->(), res_id => $i->(), user_id => $m2o->('res.users'), summary => $c->() },
                    'mail.activity.type' => { id => $i->(), name => $c->(), chaining_type => $c->() },
                    'mail.message' => { id => $i->(), body => $c->() }, 'res.users' => { id => $i->(), name => $c->() } },
        records => { 'mail.activity.type' => [ { id => 1, name => 'To Do', chaining_type => 'suggest' } ],
                     'mail.activity' => [ { id => 10, display_name => 'Call', activity_type_id => 1, res_model => 'res.partner', res_id => 7, user_id => 2, summary => 'Call' } ],
                     'res.users' => [ { id => 2, name => 'Admin' } ], 'ir.module.module' => [ { name => 'mail', state => 'installed' } ] },
        methods => { 'mail.activity.action_feedback' => sub ( $fake, $margs, $kw ) { delete $fake->{data}{'mail.activity'}{ $margs->[0][0] }; return 1 } },
    );
    my %p = ( model => 'mail.activity', record => '10', method => 'action_feedback', args => { feedback => 'seen' } );
    my $loud = run_op( $f, 'core.action', %p );
    ok( !%{ $loud->changes->[0]{vals}{context} }, "$series: core.action not quiet sends no context" );
    my $q = run_op( $f, 'core.action', %p, quiet => 1, context => { tracking_disable => JSON::PP::false, lang => 'en_GB' } );
    my $ctx = $q->changes->[0]{vals}{context};
    ok( $ctx->{mail_notrack} && $ctx->{mail_create_nolog}, "$series: core.action quiet carries the shared context" );
    ok( !$ctx->{tracking_disable} && $ctx->{lang} eq 'en_GB', "$series: the caller's context wins on a shared key and is kept" );
    like( $q->changes->[0]{line}, qr/quiet: sends .*; no recorded effect applies, so only the shared context is sent/, "$series: the plan says no recorded effect applies" );
    my $res = go( $f, $q );
    is( $res->to_hash->{counts}{done}, 1, "$series: core.action applied" ) or diag explain $res->to_hash;
    like( JSON::PP::encode_json( $f->object_calls('action_feedback') ), qr/mail_notrack/, "$series: the method was called with the context" );
}

# the quiet_for rule on its own: effects are those the behaviour file records for this write
{
    require Odoo::Ops::Behaviour;
    my $beh = Odoo::Ops::Behaviour->load( model => 'mail.activity', series => 18 );
    my $r = Odoo::Ops::Quiet::quiet_for( $beh, 'create', ['user_id'] );
    is_deeply( $r->{keys}, [ sort( @FLAGS, 'mail_activity_quick_update' ) ], 'quiet_for: the shared keys and the behaviour key, once each' );
    my $none = Odoo::Ops::Quiet::quiet_for( $beh, 'create', ['summary'] );
    is_deeply( $none->{keys}, \@FLAGS, 'quiet_for: a create the behaviour records nothing for: the shared keys only' );
    is_deeply( $none->{effects}, [], 'quiet_for: and no effect named' );
}

# ============================================================================================================================
# T-3: hr.employee as 19 shapes it: version_ids (required one2many) is the inverse of the delegate version_id
# ============================================================================================================================
{
    my $f = Odoo::Test::FakeOdoo->new(
        series => 19,
        fields => { 'hr.employee' => {
            id => $i->(), display_name => $c->(),
            name => { %{ $c->() }, required => 1, related => 'resource_id.name', depends => ['resource_id.name'] },
            resource_id => { type => 'many2one', relation => 'resource.resource', store => 1, required => 1, depends => [] },
            version_id  => { type => 'many2one', relation => 'hr.version', store => 0, required => 1, depends => [] },
            current_version_id => { type => 'many2one', relation => 'hr.version', store => 1, depends => [] },
            version_ids => { type => 'one2many', relation => 'hr.version', store => 1, required => 1, relation_field => 'employee_id' },
            job_title => { %{ $c->() }, related => 'version_id.job_title', readonly => 0 },
            work_phone => { %{ $c->() }, related => 'version_id.work_phone', readonly => 0 },
            badge => { %{ $c->() }, required => 1 },
        }, 'hr.version' => { id => $i->(), employee_id => $m2o->('hr.employee'), job_title => $c->() },
           'resource.resource' => { id => $i->(), name => $c->() } },
    );
    my $p = run_op( $f, 'core.make', model => 'hr.employee', 'set.name' => 'Eve', 'set.badge' => 'B1' );
    my ($note) = grep { /^left for Odoo to fill/ } @{ $p->notes };
    like( $note // '', qr/version_ids \(the hr\.version records Odoo makes with this one, through version_id\)/, 'T-3: a required one2many that is the inverse of the delegate is left for Odoo, naming the delegate' );
    ok( !exists $p->changes->[0]{vals}{version_ids}, 'T-3: and not asked for' );
    # a required one2many with no delegate behind it is still missing
    $f->{fields}{'hr.employee'}{version_id}{relation} = 'other.thing';
    my $e = caught { run_op( $f, 'core.make', model => 'hr.employee', 'set.name' => 'Eve', 'set.badge' => 'B1' ) };
    like( "$e", qr/needs version_ids/, 'T-3: with no delegate to the same comodel the one2many is named as missing' );
}

done_testing;
