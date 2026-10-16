use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Basename qw(basename);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

# docs/specs/runner-4.md: an administrator may undo another login's run on the
# same url and db. A journal stays bound to its login for everyone else, and a
# resume of an ordinary apply stays bound to its login.

my $tmp  = tempdir( CLEANUP => 1 );
my $runs = "$tmp/runs";
mkdir $runs;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $fake = Odoo::Test::FakeOdoo->new( series => 16, fields => { 'res.partner' => { name => { type => 'char', store => 1 } } } );
# Odoo answers who is in base.group_system; the test says which logins are
my %admin;
my $asked = 0;
$fake->{methods}{'res.users.has_group'} = sub ( $fk, $a, $kw ) { $asked++; ( ref $a->[0] eq '' && $a->[0] eq 'base.group_system' && $admin{ $fk->{who} // '' } ) ? 1 : 0 };

sub ctx_for ($login, %conf) {
    $fake->{who} = $login;
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => $login, runs_dir => $runs, allow_writes => 1, approval => 'none', %conf ),
        credential => { login => $login, api_key => 'k' }, transport => $fake, retries => [0] );
}
my $n = 0;
sub new_dir ($op) { my $d = sprintf '%s/20261016%06d-%s', $runs, ++$n, $op; mkdir $d; return $d }

# alice applies a plan that makes two partners
sub alice_run () {
    my $ctx  = ctx_for('alice');
    my $plan = Odoo::Ops::Plan->new( op => 't.make', instance => $ctx->instance, input_count => 2, scope => { 'res.partner' => [qw(create read write search_read)] } );
    $plan->add( bucket => 'create', action => 'create', model => 'res.partner', key => "p$_", vals => { name => "r4-$_" } ) for 1, 2;
    $plan->finalize;
    my $dir = new_dir('t.make');
    $plan->save("$dir/plan.json");
    my $r = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    return ( $dir, $r );
}
sub names () { [ sort map { $_->{name} } values %{ $fake->{data}{'res.partner'} // {} } ] }
sub state_of ($dir) { Odoo::Ops::Runs->new( dir => $runs )->get( basename($dir) )->{state} }

# --- the administrator reverts alice's run ----------------------------------------------------------------
my ( $dir1, $r1 ) = alice_run();
is( scalar @{ names() }, 2, 'alice made two partners' );
is( state_of($dir1), 'applied', 'her run reads applied' );
%admin = ( bob => 1 );

my $bob  = ctx_for('bob');
my $plan = Odoo::Ops::Runner->revert_plan( $bob, "$dir1/journal.jsonl" );
my ($note) = grep { /^this run was applied by/ } @{ $plan->notes };
is( $note, 'this run was applied by alice; you revert it as an administrator (bob)', 'the plan says whose run it was and who reverts it' );
is( $plan->to_hash->{params}{reverted_for}, 'alice', 'and carries reverted_for' );
is( $plan->summary->{buckets}{'undo-create'}, 2, 'two creates to undo' ) or diag explain $plan->summary;
ok( $asked, 'has_group was asked at plan time' );

my $dir2 = new_dir('revert');
$plan->save("$dir2/plan.json");
Odoo::Ops::Runs->index_plan( $dir2, $plan, reverts => basename($dir1) );
my $res = Odoo::Ops::Runner->apply( $bob, $plan, dir => $dir2 );
ok( $res->ok, 'the administrator\'s revert applies' ) or diag explain $res->to_hash;
is_deeply( names(), [], 'alice\'s partners are gone' );
is( state_of($dir1), 'reverted', 'her run reads reverted, as for her own login' );
my $rec2 = Odoo::Ops::Runs->new( dir => $runs )->get( basename($dir2) );
is( $rec2->{reverted_for}, 'alice', 'the revert\'s run record carries reverted_for' );
is( $rec2->{instance}{login}, 'bob', 'and is bob\'s run' );
my @writes = grep { ( $_->{method} // '' ) eq 'unlink' } @{ $bob->audit->records };
ok( scalar @writes, 'the unlinks are audited' );
is_deeply( [ grep { ( $_->{login} // '' ) ne 'bob' || ( $_->{for_login} // '' ) ne 'alice' } @writes ], [], 'each audit line of a write names both logins' ) or diag explain \@writes;
ok( !( grep { defined $_->{for_login} } grep { ( $_->{method} // '' ) eq 'has_group' } @{ $bob->audit->records } ), 'the has_group read (planning) is not a write on alice\'s behalf' );

# --- the same by a login without the group -----------------------------------------------------------------
my ( $dir3 ) = alice_run();
%admin = ();
my $carol = ctx_for('carol');
my $err = caught { Odoo::Ops::Runner->revert_plan( $carol, "$dir3/journal.jsonl" ) };
ok( $err && $err->isa('Odoo::Error') && $err->kind eq 'refused' && $err->code eq 'instance', 'a login without base.group_system is refused/instance' ) or diag "$err";
like( $err->fix, qr/made by alice.*administrator's config/, 'with the fix line that says an administrator may revert it' );
is( scalar @{ names() }, 2, 'nothing was touched' );
is( state_of($dir3), 'applied', 'the run still reads applied' );

# an answer that cannot be had is no
delete $fake->{methods}{'res.users.has_group'};
ok( caught { Odoo::Ops::Runner->revert_plan( ctx_for('carol'), "$dir3/journal.jsonl" ) }, 'no answer from has_group is not an administrator' );
$fake->{methods}{'res.users.has_group'} = sub ( $fk, $a, $kw ) { $asked++; ( ref $a->[0] eq '' && $a->[0] eq 'base.group_system' && $admin{ $fk->{who} // '' } ) ? 1 : 0 };

# --- a different db or url is refused, administrator or not --------------------------------------------------
%admin = ( bob => 1 );
for my $other ( { db => 'other' }, { url => 'https://elsewhere.example' } ) {
    my ($k) = keys %$other;
    my $ctx = ctx_for( 'bob', %$other );
    my $e = caught { Odoo::Ops::Runner->revert_plan( $ctx, "$dir3/journal.jsonl" ) };
    ok( $e && $e->code eq 'instance', "a different $k is refused for an administrator" );
    like( $e->fix, qr/config of the instance the run was made against/, 'and the fix does not offer an administrator' );
    $e = caught { Odoo::Ops::Runner->resume_plan( $ctx, "$dir3/journal.jsonl" ) };
    ok( $e && $e->code eq 'instance', "resume with a different $k is refused" );
}
$asked = 0;
caught { Odoo::Ops::Runner->revert_plan( ctx_for( 'bob', db => 'other' ), "$dir3/journal.jsonl" ) };
is( $asked, 0, 'the administrator is not even asked about when the server differs' );

# --- resume ----------------------------------------------------------------------------------------------------
# an apply of alice's that stopped part way: an administrator may not finish it
my $actx = ctx_for('alice');
my $rp = Odoo::Ops::Plan->new( op => 't.make', instance => $actx->instance, input_count => 2, scope => { 'res.partner' => [qw(create read write search_read)] } );
$rp->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'good', vals => { name => 'r4-good' } );
$rp->add( bucket => 'create', action => 'create', model => 'res.partner', key => 'bad', vals => { name => 'r4-bad', bogus => 1 } );
$rp->finalize;
my $dir4 = new_dir('t.make');
$rp->save("$dir4/plan.json");
my $r4 = Odoo::Ops::Runner->apply( $actx, $rp, dir => $dir4 );
is( state_of($dir4), 'partly-applied', 'alice\'s apply stopped part way' );
%admin = ( bob => 1 );
my $re = caught { Odoo::Ops::Runner->resume_plan( ctx_for('bob'), "$dir4/journal.jsonl" ) };
ok( $re && $re->code eq 'instance', 'resume of an apply by another login is refused, administrator or not' ) or diag "$re";
like( $re->fix, qr/not an administrator's to do/, 'and the fix says why' );
ok( !caught { Odoo::Ops::Runner->resume_plan( ctx_for('alice'), "$dir4/journal.jsonl" ) }, 'her own resume is planned' );

# a revert alice began and did not finish: an administrator may carry it on
my $a2 = alice_run_for_resume();
sub alice_run_for_resume () {
    my ( $d ) = alice_run();
    my $ctx = ctx_for('alice');
    $fake->{fail}{'res.partner.unlink'} = Odoo::Error->new( kind => 'fault', message => 'cannot unlink' );
    my $rv = Odoo::Ops::Runner->revert_plan( $ctx, "$d/journal.jsonl" );
    my $rd = new_dir('revert');
    $rv->save("$rd/plan.json");
    Odoo::Ops::Runs->index_plan( $rd, $rv, reverts => basename($d) );
    Odoo::Ops::Runner->apply( $ctx, $rv, dir => $rd );
    delete $fake->{fail}{'res.partner.unlink'};
    return $rd;
}
is( state_of($a2), 'failed', 'alice\'s revert failed on the first unlink' );
my $rr = Odoo::Ops::Runner->resume_plan( ctx_for('bob'), "$a2/journal.jsonl" );
my ($rn) = grep { /^this run was applied by alice; you resume it as an administrator \(bob\)/ } @{ $rr->notes };
ok( $rn, 'an administrator resumes alice\'s revert, and the plan says so' ) or diag explain $rr->notes;
%admin = ();
ok( caught { Odoo::Ops::Runner->resume_plan( ctx_for('carol'), "$a2/journal.jsonl" ) }, 'carol, not an administrator, may not' );

done_testing;
