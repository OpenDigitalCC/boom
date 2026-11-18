use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();

# What Odoo's false is, live (docs/specs/primitives-10.md items 1, 2, 3, 4, 5, 6 and 7), on a
# disposable Odoo 16, 18 or 19, and on oomhr18 for the HR half. Everything made carries the stamp
# p10-1016 and is reverted:
#   - an empty char, html and date reads as null; a real "0" reads as "0";
#   - a write over empty fields is reverted and the fields read back empty, not "0";
#   - a JSON true is accepted for a boolean;
#   - core.rights prints no Perl reference; core.whoami answers;
#   - core.unarchive's journal entry is labelled unarchive;
#   - hr.employee: the same revert on mobile_phone, departure_description and birthday; the skeleton
#     marks REQUIRED only a required field with no default; an hr.skill.level name that two levels
#     carry is held ambiguous; an hr.attendance is keyed on employee_id,check_in.
# FACT lines are what the run saw. Gated: an ops config with allow_writes = 1 and ODOO_OOM_LIVE_IMPORT=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live empty-value test' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $reg = Odoo::Ops::Registry->new;
my $CTX = Odoo::Ops::Context->new( config => $cfg );    # one context: a password config opens one web session
sub ctx () { $CTX }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'p10-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub go ( $op, %params ) { my $plan = run_op( $op, %params ); return ( $plan, apply($plan) ) }
sub revert ($res) { my $p = Odoo::Ops::Runner->revert_plan( ctx(), $res->to_hash->{journal} ); return ( $p, apply($p) ) }
sub fact ( $what, $value ) { ( my $v = $value ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }

# unguarded, for the checks: an operation's client refuses reads outside its scope. A password config
# has no key to give a client of its own, so the checks ride the context's session.
my $odoo   = defined $cfg->get('api_key_file')
    ? Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) )
    : Odoo::Client->new( url => $cfg->get('url'), db => $cfg->get('db'), transport => $CTX->guard->{inner}, retries => [0] );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );

my $stamp = 'p10-1016';
my $tag   = "$stamp " . substr( time, -6 );
my $T     = JSON::PP::true;
my $F     = JSON::PP::false;
my $json  = JSON::PP->new->canonical->allow_nonref;
my %made;    # model => [ ids ] to remove at the end if a revert did not

my $cleanup = sub {
    local $@;
    for my $model ( 'hr.attendance', 'hr.employee', 'res.partner' ) {
        for my $id ( reverse @{ $made{$model} // [] } ) {
            next if !@{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) };
            eval { $odoo->model($model)->unlink( [$id] ) };
            diag "LEFT $model $id: $@" if $@ && @{ $odoo->model($model)->search( [ [ 'id', '=', $id ] ], context => { active_test => $F } ) };
        }
    }
};
END { $cleanup->() if $cleanup }

sub read_of ( $model, $id, @f ) { $odoo->model($model)->read( [$id], [@f] )->[0] }
sub core_rows ( $model, $id, $fields ) { run_op( 'core.read', model => $model, ids => "$id", fields => $fields, archived => 1 )->{rows}[0] }

# --- any series: a partner under the stamp -----------------------------------------------------------------
my $name = "$tag partner";
my ( $cp, $cres ) = go( 'core.import', model => 'res.partner', key => ['name'], records => [ { key => 'p', values => { name => $name, is_company => $T } } ] );
is_deeply( $cp->buckets, { create => 1 }, 'a partner is created' );
is( $cres->to_hash->{verified}, 1, 'applied and verified' );
my ($pid) = @{ $cres->to_hash->{created}{'res.partner'} };
push @{ $made{'res.partner'} }, $pid;
ok( read_of( 'res.partner', $pid, 'is_company' )->{is_company}, 'a JSON true made it a company: a boolean takes true' );

# res.partner has a date field up to Odoo 16; the HR half covers a date on every series that has HR
my @dt     = exists $odoo->model('res.partner')->fields->{date} ? ('date') : ();
my $fields = join ',', qw(function phone comment parent_id), @dt;
my $row = core_rows( 'res.partner', $pid, $fields );
ok( !defined $row->{$_}, "core.read: an empty $_ is null" ) for (qw(function phone comment parent_id), @dt);
my $raw = read_of( 'res.partner', $pid, (qw(function phone comment parent_id), @dt) );
ok( !defined $raw->{$_}, "the model read: an empty $_ is undef" ) for (qw(function phone comment parent_id), @dt);
like( $json->encode($row), qr/"parent_id":null/, 'as JSON the empty many2one is null' );

# write over the empty fields, revert: they read back empty
my ( $wp, $wres ) = go( 'core.import', model => 'res.partner', key => ['name'], records => [ { key => 'p', values => {
    name => $name, function => 'Tester', phone => '+44 1632 960000', comment => 'About the tester', ( @dt ? ( date => '2026-10-16' ) : () ) } } ] );
is_deeply( $wp->buckets, { update => 1 }, 'the empty fields are filled' ) or diag explain $wp->buckets;
my ($wch) = grep { $_->{action} eq 'write' } @{ $wp->changes };
ok( exists $wch->{before}{function} && !defined $wch->{before}{function}, 'the before-image holds an empty char as null' );
ok( !defined $wch->{before}{$_}, "and an empty $_" ) for @dt;
is( read_of( 'res.partner', $pid, 'function' )->{function}, 'Tester', 'written' );
my ( $up, $ures ) = revert($wres);
is( $ures->to_hash->{counts}{failed}, 0, 'the revert failed nothing' );
is( $ures->to_hash->{verified}, 1, 'and is verified' );
my $back = core_rows( 'res.partner', $pid, $fields );
ok( !defined $back->{$_}, "after the revert $_ reads null, not 0 and not \"0\"" ) for (qw(function phone comment), @dt);
my $plainback = read_of( 'res.partner', $pid, (qw(function phone comment), @dt) );
ok( !defined $plainback->{$_}, "and the model read gives undef for $_" ) for (qw(function phone comment), @dt);

# a real "0" is a value, and is restored as "0"
my ( $zp, $zres ) = go( 'core.import', model => 'res.partner', key => ['name'], records => [ { key => 'p', values => { name => $name, function => '0' } } ] );
is_deeply( $zp->buckets, { update => 1 }, 'a string "0" is something to say' );
my $zero = core_rows( 'res.partner', $pid, 'function' );
ok( defined $zero->{function} && $zero->{function} eq '0', 'it reads back as the string "0"' );
like( $json->encode($zero), qr/"function":"0"/, 'and is quoted as JSON' );
my ( $zu, $zures ) = revert($zres);
ok( !defined core_rows( 'res.partner', $pid, 'function' )->{function}, 'its revert leaves the field empty again' );

# core.unarchive's journal entry says unarchive
my ( $ap, $ares ) = go( 'core.archive', model => 'res.partner', ids => "$pid" );
my ( $unp, $unres ) = go( 'core.unarchive', model => 'res.partner', ids => "$pid" );
is_deeply( [ map { $_->{kind} } @{ $ares->to_hash->{custom} } ], ['archive'], 'the archive is labelled archive' );
is_deeply( [ map { $_->{kind} } @{ $unres->to_hash->{custom} } ], ['unarchive'], 'the unarchive is labelled unarchive' );

# core.rights and core.whoami
my $rights = run_op( 'core.rights', model => 'res.partner' );
my $rtext  = $json->encode($rights);
unlike( $rtext, qr/ARRAY\(0x|HASH\(0x/, 'core.rights prints no Perl reference' );
my @chains = map { ref $_ eq 'ARRAY' ? @$_ : () } values %{ $rights->{traced} // {} };
fact( 'core.rights traced chains', scalar @chains . ( @chains ? ' (e.g. ' . $chains[0] . ')' : '' ) );
ok( ( !@chains || !grep { /^ARRAY/ } @chains ), 'every chain starts with a group name' );
my $who = run_op('core.whoami');
ok( $who->{uid} && length $who->{login}, 'core.whoami answers the user' );
fact( 'core.whoami groups', scalar( @{ $who->{groups} // [] } ) . ' groups, readable ' . ( $who->{groups_readable} // '?' ) );

# the partner is reverted: the create run
my ( $dp, $dres ) = revert($cres);
is( $dres->to_hash->{counts}{failed}, 0, 'the create is reverted' );
is_deeply( $dres->to_hash->{unlinked}, { 'res.partner' => [$pid] }, 'and the partner is deleted' );

# --- oomhr18: the HR half ------------------------------------------------------------------------------------------
SKIP: {
    my $hr = eval { $odoo->model('hr.employee')->fields } || {};
    skip 'hr.employee is not installed here', 1 if !$hr->{mobile_phone};
    skip 'hr.skill.level or hr.attendance is not installed here', 1
        if !eval { $odoo->model('hr.skill.level')->fields } || !eval { $odoo->model('hr.attendance')->fields };

    my $emp = "$tag employee";
    my ( $ep, $eres ) = go( 'core.import', model => 'hr.employee', key => ['name'], records => [ { key => 'e', values => { name => $emp } } ] );
    is_deeply( $ep->buckets, { create => 1 }, 'an employee is created' );
    my ($eid) = @{ $eres->to_hash->{created}{'hr.employee'} };
    push @{ $made{'hr.employee'} }, $eid;
    my $dep = $hr->{departure_description} ? 'departure_description' : 'notes';

    # item 2 on hr.employee: the survey's case
    my @ef = ( 'mobile_phone', $dep, 'birthday' );
    my $e0 = core_rows( 'hr.employee', $eid, join ',', @ef );
    ok( !defined $e0->{$_}, "hr.employee: an empty $_ reads null" ) for @ef;
    my ( $ewp, $ewres ) = go( 'core.import', model => 'hr.employee', key => ['name'], records => [ { key => 'e', values => {
        name => $emp, mobile_phone => '+44 1632 960001', $dep => 'Left for the test', birthday => '1990-01-02' } } ] );
    is_deeply( $ewp->buckets, { update => 1 }, 'the empty fields of the employee are filled' ) or diag explain $ewp->buckets;
    my ( $eup, $eures ) = revert($ewres);
    is( $eures->to_hash->{counts}{failed}, 0, 'the revert failed nothing' );
    my $e1 = core_rows( 'hr.employee', $eid, join ',', @ef );
    ok( !defined $e1->{$_}, "hr.employee: after the revert $_ is null, not \"0\"" ) for @ef;
    fact( 'hr.employee after the revert', $json->encode($e1) );

    # item 6: REQUIRED only where Odoo requires and gives no default
    my $skel = run_op( 'core.skeleton', model => 'hr.employee' )->{mapping};
    my @req  = grep { $hr->{$_}{required} && $hr->{$_}{store} && !$hr->{$_}{readonly} } keys %$hr;
    my $defs = $odoo->model('hr.employee')->default_get( \@req );
    my ( @with, @without ) = ();
    for my $f ( sort @req ) { push @{ exists $defs->{$f} ? \@with : \@without }, $f }
    fact( 'hr.employee required fields with a default', "@with" );
    fact( 'hr.employee required fields without one', "@without" );
    ok( scalar @without, 'hr.employee has a required field with no default' );
    for my $f (@without) {
        ok( $skel =~ /^  # \Q$f\E  .*REQUIRED$/m, "the skeleton marks $f REQUIRED: Odoo requires it and gives no default" );
    }
    for my $f (@with) {
        ok( $skel !~ /^  # \Q$f\E  .*REQUIRED/m, "and does not mark $f: it is required but has a default" );
    }

    # item 3: a level name two levels carry is held ambiguous (planned only; nothing is written)
    my $levels = $odoo->model('hr.skill.level')->all( [], ['name'] );
    my %count;
    $count{ $_->{name} }++ for @$levels;
    my ($dup) = grep { $count{$_} && $count{$_} > 1 } 'Expert', sort keys %count;    # the survey's case first
    my $skills = $odoo->model('hr.skill')->all( [], ['name'] );
    my %sc;
    $sc{ $_->{name} }++ for @$skills;
    my ($skill) = sort grep { $sc{$_} == 1 } keys %sc;
  SKIP: {
        skip 'no hr.skill.level name is carried by two levels, or no skill is unique', 4 if !defined $dup || !defined $skill;
        my $plan = run_op( 'core.import', model => 'hr.employee.skill', key => [ 'employee_id', 'skill_id' ],
            lookup => { employee_id => 'name', skill_id => 'name', skill_level_id => 'name' },
            records => [ { key => 's', values => { employee_id => $emp, skill_id => $skill, skill_level_id => $dup } } ] );
        is_deeply( $plan->buckets, { ambiguous => 1 }, "the level name '$dup' is held ambiguous" ) or diag explain $plan->buckets;
        my ($h) = grep { $_->{action} eq 'hold' } @{ $plan->changes };
        like( $h->{reason}, qr/skill_level_id '\Q$dup\E' matches hr\.skill\.level \d+, \d+/, 'the hold names the field, the value and the ids' );
        fact( 'ambiguous hold', $h->{reason} );
        my $one = ( grep { $_->{name} eq $dup } @$levels )[0]{id};
        my $byid = run_op( 'core.import', model => 'hr.employee.skill', key => [ 'employee_id', 'skill_id' ],
            lookup => { employee_id => 'name', skill_id => 'name', skill_level_id => 'id' },
            records => [ { key => 's', values => { employee_id => $emp, skill_id => $skill, skill_level_id => "$one" } } ] );
        ok( !$byid->buckets->{ambiguous}, 'the id of the level is not ambiguous' ) or diag explain $byid->buckets;
        ok( 1, 'planned only: no hr.employee.skill was written' );
    }

    # item 7: hr.attendance keyed on employee_id,check_in
    my %ap = ( model => 'hr.attendance', key => [ 'employee_id', 'check_in' ], lookup => { employee_id => 'name' } );
    my @arow = ( { key => 'a', values => { employee_id => $emp, check_in => '2026-10-16 08:00:00', check_out => '2026-10-16 12:00:00' } } );
    my ( $ap1, $ares1 ) = go( 'core.import', %ap, records => \@arow );
    is_deeply( $ap1->buckets, { create => 1 }, 'an attendance is created, keyed on the employee and the check-in' ) or diag explain $ap1->buckets;
    is( $ares1->to_hash->{verified}, 1, 'applied and verified' );
    push @{ $made{'hr.attendance'} }, @{ $ares1->to_hash->{created}{'hr.attendance'} // [] };
    my $again = run_op( 'core.import', %ap, records => \@arow );
    is_deeply( $again->buckets, { unchanged => 1 }, 'a re-run recognises it: the datetime key matches what Odoo stored' ) or diag explain $again->buckets;
    my $iso = run_op( 'core.import', %ap, records => [ { key => 'a', values => { employee_id => $emp, check_in => '2026-10-16T08:00:00', check_out => '2026-10-16 12:00:00' } } ] );
    is_deeply( $iso->buckets, { unchanged => 1 }, 'also when the row writes the T separator' ) or diag explain $iso->buckets;
    my ( $aup, $aures ) = revert($ares1);
    is( $aures->to_hash->{counts}{failed}, 0, 'the attendance is reverted' );

    # undo the employee: the revert of the create run; whatever Odoo will not delete is archived
    my ( $edp, $edres ) = revert($eres);
    my $gone = !@{ $odoo->model('hr.employee')->search( [ [ 'id', '=', $eid ] ], context => { active_test => $F } ) };
    fact( 'revert of the employee create', $gone ? 'deleted' : 'held: ' . join( '; ', map { $_->{reason} // '' } grep { $_->{action} eq 'hold' } @{ $edp->changes } ) );
    if ( !$gone ) {
        my ( undef, $arch ) = go( 'core.archive', model => 'hr.employee', ids => "$eid" );
        diag "LEFT hr.employee $eid ($emp), archived";
    }
    my $wc = $odoo->model('res.partner')->search( [ [ 'name', 'like', $tag ] ], context => { active_test => $F } );
    if (@$wc) {
        # the work contact Odoo made with the employee carries the stamp in its name: it is ours to remove
        for my $id (@$wc) {
            eval { $odoo->model('res.partner')->unlink( [$id] ) };
            if ( $@ ) {
                apply( run_op( 'core.archive', model => 'res.partner', ids => "$id" ) );
                diag "LEFT res.partner $id (made by Odoo with the employee), archived";
            }
        }
    }
}

done_testing;
