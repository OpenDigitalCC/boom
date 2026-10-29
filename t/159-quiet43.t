use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Quiet qw(quiet_context);
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Behaviour;
use Odoo::Test::FakeOdoo;
use Odoo::Test::MailingFixture;

# quiet-43: Q-1 one quiet context (with mail_auto_subscribe_no_notify) at every site that builds one, Q-2 the
# password mail stated in the plan on 18 and later, Q-4 (the live tests' groups) is checked in t/160.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %params) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }

# every flag OOM has ever sent when quiet, and the assignment key
my @FLAGS = qw(tracking_disable mail_create_nolog mail_notrack mail_create_nosubscribe mail_auto_subscribe_no_notify);
sub holds_all ($ctx, $label) {
    my @missing = grep { !$ctx->{$_} } @FLAGS;
    ok( ref $ctx eq 'HASH' && !@missing, "$label: every quiet flag is sent" ) or diag "missing: @missing";
}

# --- the shared sub -----------------------------------------------------------------------------------------------------
{
    my $q = quiet_context();
    is_deeply( [ sort keys %$q ], [ sort @FLAGS ], 'the quiet context holds exactly the five flags' );
    ok( JSON::PP::is_bool( $q->{$_} ) && $q->{$_}, "$_ is a JSON true" ) for @FLAGS;
    $q->{extra} = 1;
    ok( !exists quiet_context()->{extra}, 'each call gives a new hash a caller can add to' );
}

# --- core.import --------------------------------------------------------------------------------------------------------
{
    my $c = sub { { type => 'char', store => 1 } };
    my $fake = Odoo::Test::FakeOdoo->new(
        fields  => { 'res.partner' => { ref => $c->(), name => $c->(), email => $c->(), active => { type => 'boolean', store => 1 } } },
        records => { 'res.partner' => [ { id => 1, ref => 'C001', name => 'Old', email => '', active => 1 } ] } );
    my %p = ( model => 'res.partner', key => ['ref'], records => [ { ref => 'C001', name => 'Old', email => 'a@x.example' }, { ref => 'C002', name => 'New' } ] );
    my $plan = run_op( $fake, 'core.import', %p );
    my @writes = grep { $_->{action} eq 'create' || $_->{action} eq 'write' } @{ $plan->changes };
    is( scalar @writes, 2, 'a write and a create planned' );
    holds_all( $_->{context}, "core.import $_->{action} in the plan" ) for @writes;
    apply( $fake, $plan );
    my @calls = grep { $_->[5] eq 'res.partner' } ( @{ $fake->object_calls('create') }, @{ $fake->object_calls('write') } );
    my @sent = map { $_->[8]{context} } grep { ref $_->[8] eq 'HASH' && $_->[8]{context} } @calls;
    is( scalar(@sent), 2, 'the fake saw the create and the write, each with a context' );
    holds_all( $_, 'core.import at the wire' ) for @sent;
    my $loud = run_op( $fake, 'core.import', %p, quiet => 0, records => [ { ref => 'C003', name => 'Loud' } ] );
    ok( !( grep { $_->{context} } @{ $loud->changes } ), 'quiet off: no quiet context is sent' );
}

# --- mailing.subscribe and mailing.contact_country ------------------------------------------------------------------------
{
    my ($fake) = Odoo::Test::MailingFixture->fake( series => 16 );
    spew( "$tmp/people.csv", "name,email,company,tags\nAnn Example,ann\@example.com,Ann Ltd,newsletter\n" );
    my $plan = run_op( $fake, 'mailing.subscribe', list => 'News', rows => "$tmp/people.csv" );
    my @mine = grep { $_->{model} eq 'mailing.contact' } @{ $plan->changes };
    ok( scalar @mine, 'mailing.subscribe plans a contact create' );
    holds_all( $_->{context}, 'mailing.subscribe' ) for @mine;
    apply( $fake, $plan );
    my $cc = run_op( $fake, 'mailing.contact_country', records => [ { email => 'ann@example.com', country => 'GB' } ] );
    my @set = grep { ( $_->{bucket} // '' ) eq 'set' } @{ $cc->changes };
    SKIP: {
        skip 'the fixture has no GB country to plan against', 1 if !@set;
        holds_all( $_->{context}, 'mailing.contact_country' ) for @set;
    }
}

# --- core.user: the partner a portal user is made on, and the password mail ------------------------------------------------
{
    my $c = sub { { type => 'char', store => 1 } };
    my $user = sub ($series) {
        my $g = $series >= 19 ? 'group_ids' : 'groups_id';
        Odoo::Test::FakeOdoo->new(
            series => $series,
            fields => {
                'res.users' => { login => $c->(), name => $c->(), email => $c->(), password => $c->(), active => { type => 'boolean' }, share => { type => 'boolean' },
                    partner_id => { type => 'many2one', relation => 'res.partner' }, $g => { type => 'many2many', relation => 'res.groups' } },
                'res.groups'    => { name => $c->() },
                'ir.model.data' => { module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer' } },
                'res.partner'   => { name => $c->(), email => $c->(), ref => $c->() },
            },
            secrets => { tester => 'k', 'ana@acme.example' => 'old-ana-pw' },
            records => {
                'res.groups'    => [ { id => 1, name => 'Internal User' }, { id => 2, name => 'Portal' } ],
                'ir.model.data' => [ { id => 1, module => 'base', name => 'group_user', model => 'res.groups', res_id => 1 }, { id => 2, module => 'base', name => 'group_portal', model => 'res.groups', res_id => 2 } ],
                'res.partner'   => [ { id => 8, name => 'Tester', email => 'tester@acme.example', ref => '' }, { id => 1, name => 'Cara', email => 'cara@client.example', ref => 'C1' } ],
                'res.users'     => [ { id => 2, login => 'tester', name => 'Tester', email => 'tester@acme.example', active => 1, share => 0, partner_id => 8, $g => [1] }, { id => 7, login => 'ana@acme.example', name => 'Ana', email => 'ana@acme.example', active => 1, share => 0, partner_id => 9, $g => [1] } ],
            } );
    };
    my $pw = "$tmp/ana.pw";
    spew( $pw, "a-long-password-for-ana\n" );
    chmod 0600, $pw;
    for my $series ( 16, 18 ) {
        my $fake = $user->($series);
        my $plan = eval { run_op( $fake, 'core.user', records => [ { action => 'password', login => 'ana@acme.example', password_file => $pw } ] ) };
        ok( $plan, "core.user plans a password row on $series" ) or do { diag "$@"; next };
        my ($note) = grep { /Password Changed/ } @{ $plan->notes };
        if ( $series >= 18 ) { like( $note, qr/Security Update: Password Changed.*no context silences it/, '18: the plan names the mail' ) }
        else                 { ok( !$note, '16: no such mail, no note' ) }
    }
}

# --- the behaviour files: the key is declared where Odoo reads it ------------------------------------------------------
{
    for my $series ( 16, 17, 18, 19 ) {
        my $b = eval { Odoo::Ops::Behaviour->load( model => 'project.task', series => $series ) };
        ok( $b, "project.task has a behaviour file for $series" ) or next;
        my ($e) = $b->effects_for( create => ['user_ids'] );
        ok( $e, "$series: creating with user_ids has the assignment mail effect" ) or next;
        if ( $series == 16 ) { ok( !$e->{suppress}, '16: no context key silences it (the source tests none)' ) }
        else                 { ok( $e->{suppress}{context}{mail_auto_subscribe_no_notify}, "$series: mail_auto_subscribe_no_notify silences it" ) }
    }
    my $u18 = eval { Odoo::Ops::Behaviour->load( model => 'res.users', series => 18 ) };
    ok( $u18 && ( $u18->effects_for( write => ['password'] ) )[0]{effect} =~ /Password Changed/, 'res.users 18: the password write mails the user' );
}

done_testing;
