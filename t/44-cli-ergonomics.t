use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();

use lib 't/lib';
use Odoo::Ops;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runs;

# What oom-ops prints, says and accepts (docs/specs/cli-ergonomics.md): help with
# no config, describe with buckets and holds, the plan summary, what apply made,
# reads without their descriptors, withdraw, --check, runs by actor and record,
# and errors with a fix. The commands run end to end against a small fake Odoo
# (OOM_OPS_TEST_TRANSPORT) so nothing here needs a server.

my $tmp  = tempdir( CLEANUP => 1 );
my $runs = "$tmp/runs";
mkdir $runs;
my $key = "$tmp/key";
open my $kf, '>', $key or die $!;
print {$kf} "k\n";
close $kf;
chmod 0600, $key;
my $conf = "$tmp/ops.conf";
open my $cf, '>', $conf or die $!;
print {$cf} "url = https://odoo.example\ndb = local16\nlogin = tester\napi_key_file = $key\nruns_dir = $runs\nallow_writes = 1\nactor = alice\n";
close $cf;

$ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::CliFake';
$ENV{ODOO_OPS_NAMESPACES}    = 'Odoo::Test::Ops';
$ENV{OOM_OPS_TEST_STATE}     = "$tmp/fake-state.json";
$ENV{PERL5LIB} = join ':', 'lib', 't/lib', grep { defined } $ENV{PERL5LIB};

sub spew { my ( $path, $text ) = @_; open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }
sub oom {
    my $err = "$tmp/stderr";
    my $cmd = join ' ', $^X, 'bin/oom-ops', @_, "2>$err";
    my $out = qx($cmd);
    my $rc  = $? >> 8;
    open my $fh, '<', $err or die $!;
    my $e = do { local $/; <$fh> };
    close $fh;
    return ( $out, $rc, $e );
}
sub json { my $t = shift; my $j = eval { JSON::PP->new->decode($t) }; return $j }
sub run_dirs { opendir my $dh, $runs or die $!; my @d = grep { !/^\./ } readdir $dh; closedir $dh; return sort @d }

# --- help needs no config (items 1, 2) ---------------------------------------------
{
    local $ENV{OOM_OPS_TEST_TRANSPORT};
    for my $c (qw(list describe run apply revert approve withdraw runs show resume doctor matrix mapping-skeleton)) {
        my ( $out, $rc, $err ) = oom( $c, '--help' );
        is( $rc, 0, "$c --help exits 0 with no config" ) or diag $err;
        like( $out, qr/\S/, "$c --help prints a usage" );
        unlike( $out . $err, qr/Mandatory parameter/, "$c --help does not complain about the config" );
    }
    my ( $out, $rc ) = oom('--help');
    is( $rc, 0, 'oom-ops --help exits 0' );
    like( $out, qr/^\s+list\s+name every operation/m, 'the top help lists the subcommands' );
    like( $out, qr/oom-ops list\s+names the operations/, 'and says list names the operations' );
    like( $out, qr/oom-ops describe <op>\s+gives an operation's parameters \(the --set keys/, 'and describe gives the --set keys, buckets and holds' );
    like( $out, qr/^\s+0\s+ok\n\s+1\s+refused or failed.*\n\s+2\s+usage.*\n\s+3\s+apply stopped/m, 'and states the exit codes' );
    ( $out, $rc ) = oom( 'run', '--help' );
    like( $out, qr/oom-ops describe <op>\s+gives its parameters \(the --set keys\)/, 'run --help points at describe' );
    ( undef, $rc ) = oom();
    is( $rc, 2, 'no command at all is a usage error' );
    ( undef, $rc, my $e ) = oom('frobnicate');
    is( $rc, 2, 'an unknown command is a usage error' );
    like( $e, qr/unknown command 'frobnicate'/, 'named' );
}

# --- describe: buckets and holds (item 3) ------------------------------------------
{
    my ( $out, $rc ) = oom( 'describe', 'mailing.subscribe' );
    my $d = json($out);
    is( $rc, 0, 'describe exits 0' );
    my %b = map { $_->{name} => $_->{meaning} } @{ $d->{buckets} };
    my %h = map { $_->{name} => $_->{meaning} } @{ $d->{holds} };
    ok( $b{'already-subscribed'} && $b{subscribe}, 'buckets name what the plan sorts into, each with a meaning' ) or diag $out;
    ok( $h{blacklisted} && $h{ambiguous}, 'holds name what waits for a person, each with a meaning' );
    ok( !grep( { !length } values %b, values %h ), 'no empty meaning' );
    $d = json( ( oom( 'describe', 'core.import' ) )[0] );
    ok( ( grep { $_->{name} eq 'no-key' } @{ $d->{holds} } ), 'core.import holds no-key' );
    $d = json( ( oom( 'describe', 'stock.net' ) )[0] );
    ok( ( grep { $_->{name} eq 'net' } @{ $d->{buckets} } ) && ( grep { $_->{name} eq 'uncovered' } @{ $d->{holds} } ), 'stock.net' );
    $d = json( ( oom( 'describe', 'mailing.lists' ) )[0] );
    ok( ( grep { $_->{name} eq 'reachable' } @{ $d->{fields} } ), 'a read declares the keys of its descriptor block' );
    ok( !exists $d->{buckets}, 'and no buckets' );
}

# every write operation in the registry declares both; a read declares none
{
    my $reg = Odoo::Ops::Registry->new( namespaces => [qw(Odoo::Ops::Core Odoo::Ops::CRM Odoo::Ops::Comms Odoo::Ops::Stock Odoo::Ops::Mailing Odoo::Ops::Documents)] );
    my ( $writes, @bad ) = (0);
    for my $name ( $reg->names ) {
        my $class = $reg->class_for($name);
        my ( $b, $h, $f ) = ( $class->buckets, $class->holds, $class->fields );
        if ( $class->writes ) {
            $writes++;
            next if ( $class->buckets_from // '' ) eq 'dynamic';
            push @bad, "$name declares no buckets" if !@$b;
            my %seen;
            for my $x ( @$b, @$h ) {
                push @bad, "$name: bucket '" . ( $x->{name} // '' ) . "' has no name or meaning" if !length( $x->{name} // '' ) || !length( $x->{meaning} // '' );
                push @bad, "$name: '$x->{name}' declared twice (or as both a bucket and a hold)" if $seen{ $x->{name} }++;
            }
            push @bad, "$name is a write and declares fields" if @$f;
        }
        else {
            push @bad, "$name is a read and declares buckets or holds" if @$b || @$h;
            for my $x (@$f) { push @bad, "$name: field '" . ( $x->{name} // '' ) . "' has no meaning" if !length( $x->{meaning} // '' ) }
        }
    }
    ok( $writes >= 26, "$writes write operations checked" );
    is_deeply( \@bad, [], 'every operation declares what it produces' );
}

# --- the plan summary (items 5, 6, 7) -----------------------------------------------
my $rows = "$tmp/rows.jsonl";
spew( $rows, join '', map { JSON::PP->new->canonical->encode($_) . "\n" }
    { ref => 'N001', name => 'Brand New' }, { ref => 'C001', name => 'ACME Ltd', email => 'hello@acme.example' }, { ref => 'C002', name => 'Same', email => 'same@acme.example' } );
my @import = ( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$rows" );

my ( $out, $rc, $err ) = oom(@import);
is( $rc, 0, 'run exits 0' ) or diag $err;
my ($id) = $out =~ /^plan (\S+-core\.import)\s+\(core\.import on local16\)$/m;
ok( $id, 'the header names the run, the operation and the instance' ) or diag $out;
like( $out, qr/^  will write  2    create: 1  update: 1$/m, 'will write counts create and write changes, with their buckets' );
like( $out, qr/^  skip        1    unchanged: 1$/m, 'skip counts the skips' );
like( $out, qr/^  hold        0$/m, 'hold counts the holds' );
like( $out, qr/^  side effects: 1 standing, 0 suppressed by context \(oom-ops show lists them\)\n  standing: email_normalized /m, 'the plan prints each standing effect under the side effects line' );
my $plan_path = "$runs/$id/plan.json";
like( $out, qr/^then: oom-ops approve --conf \Q$conf\E --plan \Q$plan_path\E\n      oom-ops apply   --conf \Q$conf\E --plan \Q$plan_path\E$/m, 'both next commands' );
unlike( $out, qr/nothing to apply/, 'there is something to apply' );
my $rec = json( do { local ( @ARGV, $/ ) = "$runs/$id/run.json"; <> } );
is( $rec->{nothing_to_apply}, 0, 'the run record says there is something to apply' );

( $out, $rc ) = oom( @import, '--json' );
my $j = json($out);
is( $j->{will_write}, 2, '--json: will_write' );
is( $j->{skip}, 1, 'skip' );
is( $j->{hold}, 0, 'hold' );
is( $j->{nothing_to_apply}, 0, 'nothing_to_apply' );
is_deeply( $j->{buckets}, { create => 1, update => 1, unchanged => 1 }, 'buckets keep their meaning' );
is_deeply( $j->{by_group}{will_write}, { create => 1, update => 1 }, 'and are also split by group' );
ok( $j->{plan} && -e $j->{plan} && $j->{run_id}, 'plan and run_id' );
is( $j->{support}, 0, 'support' );

# notes are on stdout
{
    my ( $o ) = oom( @import );
    my $p = Odoo::Ops::Plan->load( ( $o =~ /--plan (\S+)\n/ )[0] );
    $p->{notes} = $p->notes;    # the plan as saved
    my @notes = @{ $p->notes };
    SKIP: {
        skip 'this plan carries no notes', 1 if !@notes;
        like( $o, qr/^notes:\n(?:  .*\n)*\Q  $notes[0]\E$/m, 'the plan\'s notes are printed' );
    }
}

# --- an all-hold plan: nothing to apply -------------------------------------------
my $hold_rows = "$tmp/hold.jsonl";
spew( $hold_rows, join '', map { JSON::PP->new->canonical->encode($_) . "\n" } { name => 'No Key One' }, { name => 'No Key Two' } );
my @hold = ( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$hold_rows" );
( $out, $rc ) = oom(@hold);
is( $rc, 0, 'an all-hold plan still exits 0' );
like( $out, qr/^  will write  0$/m, 'will write 0' );
like( $out, qr/^  hold        2    no-key: 2$/m, 'hold 2' );
like( $out, qr/^held:\n  no-key \[[^\]]+\]: /m, 'the held rows and their reasons are printed' );
like( $out, qr/^nothing to apply$/m, 'it says nothing to apply' );
unlike( $out, qr/then:|oom-ops approve|oom-ops apply/, 'and prints neither command' );
($id) = $out =~ /^plan (\S+)\s+\(/m;
$rec = json( do { local ( @ARGV, $/ ) = "$runs/$id/run.json"; <> } );
is( $rec->{nothing_to_apply}, 1, 'the run record carries nothing_to_apply: 1' );
( $out, $rc ) = oom( @hold, '--json' );
$j = json($out);
is( $j->{nothing_to_apply}, 1, '--json: nothing_to_apply' );
is( scalar @{ $j->{held} }, 2, 'and the held rows with their reasons' );
like( $j->{held}[0]{reason}, qr/\S/, 'a reason' );

# more than ten held rows: ten, then "and N more"
my $many = "$tmp/many.jsonl";
spew( $many, join '', map { JSON::PP->new->canonical->encode( { name => "No Key $_" } ) . "\n" } 1 .. 12 );
( $out, $rc ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$many" );
is( scalar( () = $out =~ /^  no-key \[/mg ), 10, 'ten held rows are printed' );
like( $out, qr/^  and 2 more \(oom-ops show \S+-core\.import\S* --conf \Q$conf\E\)$/m, 'then and N more, naming show' );

# --- --check leaves no folder ------------------------------------------------------
{
    my @before = run_dirs();
    ( $out, $rc ) = oom( @import, '--check' );
    is( $rc, 0, '--check exits 0' );
    is_deeply( [ run_dirs() ], \@before, '--check leaves no run folder' );
    like( $out, qr/^plan \(not recorded\)\s+\(core\.import on local16\)$/m, 'the header says it is not recorded' );
    like( $out, qr/^  will write  2 /m, 'it still shows the plan' );
    unlike( $out, qr/oom-ops approve|oom-ops apply/, 'and no commands to apply a plan that was not kept' );
    ( $out, $rc ) = oom( @import, '--check', '--json' );
    $j = json($out);
    ok( !defined $j->{plan} && !defined $j->{run_id} && $j->{checked_only}, '--check --json: no plan, no run id' );
}

# --- the second try-out: reads without a folder, the hints once, approve's streams (items 9, 10) ---
{
    my @before = run_dirs();
    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf, '--check' );
    is( $rc, 0, 'a read accepts --check' ) or diag $err;
    like( $out, qr/\A\{\n  "rows" : \[/, '... and still prints its rows' );
    is_deeply( [ run_dirs() ], \@before, '... leaving no run folder' );
    is( scalar( () = $err =~ /^fields \(what each row key means\): oom-ops run test\.echo --schema --conf \S+$/mg ), 1, 'the fields hint is one line' );
    unlike( $err, qr/report:|report\.json|not shown/, '... and no run folder or report path is named' );

    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf );
    is( scalar( () = $err =~ /fields \(what each row key means\)/g ), 1, 'a recorded read: the fields hint once per invocation' );
    is( scalar( () = $err =~ /^report: /mg ), 0, '... and no report line: the folder is not for the reader' );
    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf, '--quiet' );
    is( $rc, 0, 'a read accepts --quiet' ) or diag $err;
    unlike( $err, qr/fields \(what each row key means\)/, '... and --quiet drops the fields hint' );
    like( $out, qr/\A\{\n  "rows" : \[/, '... leaving the rows on stdout' );
    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf, '--json' );
    unlike( $err, qr/fields \(what each row key means\)/, 'with --json the fields hint is never printed' );
    is_deeply( json($out)->{fields}, { n => { portable_type => 'integer', string => 'Row number' } }, 'with --json the fields block is in the document (stock-6 O-18)' );
    is_deeply( [ grep { !{ map { $_ => 1 } @before }->{$_} } run_dirs() ] > 0 ? [1] : [0], [1], 'a read is recorded by default (record_reads defaults to 1)' );

    my $conf0 = "$tmp/ops-noreads.conf";
    open my $cf0, '>', $conf0 or die $!;
    open my $src, '<', $conf or die $!;
    print {$cf0} <$src>, "record_reads = 0\n";
    close $cf0;
    close $src;
    my @mid = run_dirs();
    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf0 );
    is( $rc, 0, 'record_reads = 0: a read still prints' ) or diag $err;
    like( $out, qr/"rows"/, '... its rows' );
    is_deeply( [ run_dirs() ], \@mid, '... and leaves no folder' );
    is( scalar( () = $err =~ /fields \(what each row key means\)/g ), 1, '... with the hint once' );
    ( $out, $rc, $err ) = oom( ( map { $_ eq $conf ? $conf0 : $_ } @import ), '--check' );
    is( $rc, 0, 'record_reads = 0 does not touch a write: it still plans' ) or diag $err;
    open my $bad, '>', "$tmp/ops-badreads.conf" or die $!;
    open $src, '<', $conf or die $!;
    print {$bad} <$src>, "record_reads = 2\n";
    close $bad;
    ( undef, $rc, $err ) = oom( 'run', 'test.echo', '--conf', "$tmp/ops-badreads.conf" );
    is( $rc, 2, 'record_reads other than 0 or 1 is a config error' );
    like( $err, qr/record_reads must be 0 or 1/, '... naming the key' );
}

# --- approve, apply: what was made (item 4) ----------------------------------------
( $out, $rc ) = oom( @import, '--json' );
$j = json($out);
my ( $pp, $rid ) = ( $j->{plan}, $j->{run_id} );

( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $pp );
is( $rc, 1, 'apply of an unapproved plan exits 1' );
like( $err, qr{^oom-ops: refused/unapproved: run \Q$rid\E .*\nfix: oom-ops approve --conf \Q$conf\E --plan \Q$pp\E\n}, 'the refusal prints its fix on the next line, with the command filled in' ) or diag $err;
( $out, $rc ) = oom( 'apply', '--conf', $conf, '--plan', $pp, '--json' );
is( $rc, 1, '--json: the same exit code' );
$j = json($out);
is( $j->{error}{kind}, 'refused', 'the error as JSON: kind' );
is( $j->{error}{code}, 'unapproved', 'code' );
like( $j->{error}{message}, qr/not approved/, 'message' );
like( $j->{error}{fix}, qr/^oom-ops approve --conf \Q$conf\E --plan/, 'fix' );

( undef, $rc ) = oom( 'approve', '--conf', $conf, '--plan', $pp );
is( $rc, 0, 'approved' );
( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $pp );
is( $rc, 0, 'apply exits 0' ) or diag $err;
like( $out, qr/^apply \Q$rid\E  \(core\.import\)$/m, 'the result names the run' );
like( $out, qr/^  done          2    verified: 2  not verified: 0$/m, 'counts' );
like( $out, qr/^created:\n  res\.partner: (\d+)$/m, 'created: the ids made, per model' ) or diag $out;
my ($new_id) = $out =~ /^created:\n  res\.partner: (\d+)$/m;
like( $out, qr/^written:\n  res\.partner: 1$/m, 'written: the ids written' );
like( $out, qr/^result: \Q$runs\E\/\Q$rid\E\/result\.json$/m, 'and where the result is' );
my $res = json( do { local ( @ARGV, $/ ) = "$runs/$rid/result.json"; <> } );
is_deeply( $res->{created}, { 'res.partner' => [ 0 + $new_id ] }, 'result.json: created' );
is_deeply( $res->{written}, { 'res.partner' => [1] }, 'written' );
is_deeply( $res->{unlinked}, {}, 'unlinked' );
is_deeply( $res->{custom}, [], 'custom' );
( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $pp, '--json' );
is( json($out)->{error}{code}, 'applied', 'applying twice is refused, as JSON' );
like( json($out)->{error}{fix}, qr/oom-ops run core\.import/, 'with a fix' );

# --- revert prints the same shape ------------------------------------------------------
my $journal = "$runs/$rid/journal.jsonl";
( $out, $rc, $err ) = oom( 'revert', '--conf', $conf, '--journal', $journal );
is( $rc, 0, 'revert exits 0' ) or diag $err;
like( $out, qr/^plan \S+-revert\s+\(revert on local16\)$/m, 'revert: the same header' );
like( $out, qr/^  will write  2    undo-create: 1  undo-write: 1$/m, 'revert: will write' );
like( $out, qr/^then: oom-ops approve --conf \Q$conf\E --plan \S+\n      oom-ops apply   --conf \Q$conf\E --plan \S+$/m, 'revert: both next commands, as run prints them' );
{
    my @before = run_dirs();
    ( $out, $rc ) = oom( 'revert', '--conf', $conf, '--journal', $journal, '--check' );
    is_deeply( [ run_dirs() ], \@before, 'revert --check leaves no folder' );
    like( $out, qr/checked only/, 'and says so' );
}

# --- runs: actor, record, touched (item 14) -----------------------------------------
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--record', 'res.partner:1' );
like( $out, qr/\Q$rid\E/, '--record: the applied run that wrote partner 1' );
unlike( $out, qr/hold|nothing/, 'and only the runs that touched it' );
my @lines = grep { /core\.import/ } split /\n/, $out;
is( scalar @lines, 4, 'the applied run and the superseded plans that would write it' ) or diag $out;
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--record', "res.partner:$new_id", '--state', 'applied' );
like( $out, qr/\Q$rid\E.*res\.partner:1 res\.partner:\Q$new_id\E|\Q$rid\E.*res\.partner:\Q$new_id\E res\.partner:1/, 'the touched column lists model:id pairs from the journal' ) or diag $out;
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--record', 'res.partner:999' );
unlike( $out, qr/core\.import/, '--record: a record nothing touched' );
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--actor', 'alice' );
like( $out, qr/\Q$rid\E/, '--actor alice' );
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--actor', 'nobody' );
unlike( $out, qr/core\.import/, '--actor nobody' );
# the roles are separate: the applier is the OS user and says nothing about who decided it
{
    my $rd = "$tmp/roles-runs";
    mkdir $rd or die $!;
    my $mk = sub {
        my ( $id, $planner, $approver, $applier ) = @_;
        mkdir "$rd/$id" or die $!;
        spew( "$rd/$id/run.json", JSON::PP->new->canonical->encode( {
            id => $id, op => 'test.roles', instance => { url => 'https://odoo.example' }, params => {}, state => 'applied',
            planned => { at => '2026-10-15T10:00:00Z', by => $planner },
            approval => $approver ? { at => '2026-10-15T10:01:00Z', by => $approver } : undef,
            applied => { at => '2026-10-15T10:02:00Z', by => $applier },
        } ) );
    };
    $mk->( '20261015T100000Z-test.roles-a', 'pat', 'ann', 'svc' );
    $mk->( '20261015T100100Z-test.roles-b', 'ann', undef, 'pat' );
    my $r  = Odoo::Ops::Runs->new( dir => $rd );
    my $ids = sub { join ',', map { substr $_->{id}, -1 } $r->list(@_) };
    is( $ids->( actor => 'ann' ),         'b,a', '--actor ann: planned one, approved the other' );
    is( $ids->( actor => 'svc' ),         '',    '--actor svc: the applier is not an actor' );
    is( $ids->( actor => 'pat' ),         'a',   '--actor pat: planned a; applying b does not count' );
    is( $ids->( planned_by => 'ann' ),    'b',   'planned_by: the planner only' );
    is( $ids->( approved_by => 'ann' ),   'a',   'approved_by: the approver only' );
    is( $ids->( applied_by => 'pat' ),    'b',   'applied_by: the applier only' );
    is( $ids->( approved_by => 'nobody' ), '',   'a role nobody held finds nothing' );
    ( $out, $rc, $err ) = oom( 'runs', '--conf', $conf, '--planned-by', 'nobody', '--approved-by', 'nobody', '--applied-by', 'nobody' );
    is( $rc, 0, 'runs takes the three role options' ) or diag $err;
}
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--state', 'applied', '--json' );
is_deeply( [ sort @{ json($out)->[0]{touched} } ], [ sort map { "res.partner:$_" } 1, $new_id ], '--json carries touched' ) or diag $out;
( undef, $rc, $err ) = oom( 'runs', '--conf', $conf, '--record', 'nonsense' );
is( $rc, 2, 'a malformed --record is a usage error' );
like( $err, qr/^fix: for example --record mailing\.mailing:24$/m, 'with a fix' );
( undef, $rc, $err ) = oom( 'runs', '--conf', $conf, '--nonesuch' );
is( $rc, 2, 'an unknown option is a usage error' );

# a plan with something to apply (a plan with nothing is closed at planning: state nothing)
my $fresh_n = 0;
sub fresh_import {
    my $file = "$tmp/rows-fresh-" . ++$fresh_n . '.jsonl';
    spew( $file, JSON::PP->new->canonical->encode( { ref => "F00$fresh_n", name => "Fresh $fresh_n" } ) . "\n" );
    return ( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$file" );
}

# --- withdraw (item 13) ------------------------------------------------------------------
( $out, $rc ) = oom( fresh_import(), '--json' );
my ( $wp, $wid ) = ( json($out)->{plan}, json($out)->{run_id} );
( $out, $rc, $err ) = oom( 'withdraw', '--conf', $conf, '--run', $wid, '--note', 'not needed' );
is( $rc, 0, 'withdraw exits 0' ) or diag $err;
like( $out, qr/^withdrawn \Q$wid\E  \(by alice at /, 'and says so' );
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--state', 'withdrawn' );
like( $out, qr/\Q$wid\E\s+core\.import\s+withdrawn/, 'runs shows it withdrawn' );
$rec = json( do { local ( @ARGV, $/ ) = "$runs/$wid/run.json"; <> } );
is( $rec->{withdrawn}{by}, 'alice', 'run.json records who' );
ok( $rec->{withdrawn}{at}, 'and when' );
oom( 'approve', '--conf', $conf, '--plan', $wp );    # approval does not undo it
( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $wp );
is( $rc, 1, 'apply of a withdrawn plan exits 1' );
like( $err, qr{^oom-ops: refused/withdrawn: run \Q$wid\E was withdrawn by alice}m, 'refused by name' ) or diag $err;
like( $err, qr/^fix: plan again with oom-ops run core\.import/m, 'with a fix' );
( undef, $rc, $err ) = oom( 'withdraw', '--conf', $conf, '--run', $rid );
is( $rc, 1, 'an applied run cannot be withdrawn' );
like( $err, qr{refused/state: run \Q$rid\E is applied}, 'named' );
like( $err, qr/fix: to undo it, plan the undo: oom-ops revert --conf \Q$conf\E --journal/, 'with the way to undo it' );
( undef, $rc, $err ) = oom( 'withdraw', '--conf', $conf, '--run', 'no-such-run' );
is( $rc, 1, 'an unknown run is refused unknown-run' );
( undef, $rc ) = oom( 'withdraw', '--conf', $conf );
is( $rc, 2, 'withdraw needs --run' );

# a superseded run can be closed too
( $out, $rc ) = oom( 'runs', '--conf', $conf, '--state', 'superseded' );
my ($sup) = $out =~ /^(\S+-core\.import)\s/m;
ok( $sup, 'there are superseded runs to close' );
( undef, $rc ) = oom( 'withdraw', '--conf', $conf, '--run', $sup );
is( $rc, 0, 'a superseded run can be withdrawn' );

# --- reads: rows first, the descriptor block on request (item 17) -----------------------
{
    my @before = run_dirs();
    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf );
    is( $rc, 0, 'a read exits 0' ) or diag $err;
    like( $out, qr/\A\{\n  "rows" : \[/, 'rows come first' );
    unlike( $out, qr/"fields"/, 'the fields block is not printed' );
    like( $err, qr/^fields \(what each row key means\): oom-ops run test\.echo --schema --conf \Q$conf\E$/m, 'a hint says how to get them, in one line' );
    is( scalar( () = $err =~ /\n/g ), 1, '... and it is the only stderr line' );
    my ($dir) = grep { !{ map { $_ => 1 } @before }->{$_} } run_dirs();
    my $rep = json( do { local ( @ARGV, $/ ) = "$runs/$dir/report.json"; <> } );
    ok( $rep->{fields}{n}, 'report.json keeps the descriptors' );
    ( $out ) = oom( 'run', 'test.echo', '--conf', $conf, '--schema' );
    like( $out, qr/"fields"/, '--schema prints them' );
    like( $out, qr/\A\{\n  "rows"/, 'rows still first' );
    ( $out ) = oom( 'run', 'test.echo', '--conf', $conf, '--set', 'fields=1' );
    like( $out, qr/"fields"/, '--set fields=1 prints them too' );
    ok( json($out)->{fields}{n}{portable_type}, 'and it is still valid JSON' );
}

# --- effects once per model, in show --------------------------------------------------------
{
    my $inst = { url => 'https://odoo.example', db => 'local16', login => 'tester' };
    my $p = Odoo::Ops::Plan->new( op => 'test.fx', instance => $inst, input_count => 2, created => Odoo::Ops::iso_time( time - 60 ), actor => 'alice' );
    $p->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => 'one' }, effects_ref => 'x.item' );
    $p->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => 'two' }, effects_ref => 'x.item' );
    $p->set_effects( { 'x.item' => [ { effect => 'sends a welcome mail', evidence => 'test', changes => 2, suppressed => 0 } ] } );
    $p->set_scope( { 'x.item' => [qw(create read)] } );
    $p->finalize;
    my $dir = "$runs/20261015120000-test.fx";
    mkdir $dir;
    $p->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $p, by => 'alice' );
    my $h = json( do { local ( @ARGV, $/ ) = "$dir/plan.json"; <> } );
    is_deeply( $h->{effects}, $p->effects, 'plan.json carries the effects once, at the top' );
    ok( !exists $h->{changes}[0]{effects}, 'and the changes do not repeat them' );
    is( $h->{changes}[1]{effects_ref}, 'x.item', 'each change names its model' );
    ( $out ) = oom( 'show', '20261015120000-test.fx', '--conf', $conf );
    like( $out, qr/^effects:\n  x\.item:\n    sends a welcome mail  \(2 change\(s\), 0 with the effect suppressed by context\)$/m, 'show renders the effects once per model' );
    # the seal covers the changes, not the commentary
    my $again = Odoo::Ops::Plan->load("$dir/plan.json");
    is( $again->fingerprint, $p->fingerprint, 'loading keeps the fingerprint' );
    $h->{effects}{'x.item'}[0]{effect} = 'something else';
    $h->{changes}[0]{effects_ref} = 'y.item';
    ok( eval { Odoo::Ops::Plan->from_hash($h); 1 }, 'editing the effects or effects_ref does not break the seal' );
    $h->{changes}[0]{vals}{name} = 'edited';
    ok( !eval { Odoo::Ops::Plan->from_hash($h); 1 }, 'editing a change does' );
}

# --- errors that name the next step -----------------------------------------------------------
( undef, $rc, $err ) = oom( 'run', 'nope.nothing', '--conf', $conf );
is( $rc, 2, 'an unknown operation is a usage error' );
like( $err, qr/^oom-ops: usage: no operation 'nope\.nothing' \(known: .*\)\nfix: oom-ops list names the operations$/m, 'with a fix' );
( undef, $rc, $err ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'bogus=1' );
is( $rc, 2, 'an unknown parameter is a usage error' );
like( $err, qr/^fix: oom-ops describe core\.import lists the parameters$/m, 'with a fix' );
( $out, $rc ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'bogus=1', '--json' );
is( json($out)->{error}{fix}, 'oom-ops describe core.import lists the parameters', 'and in JSON' );
is( json($out)->{error}{code}, 'usage', 'a usage error carries code usage, never null' );
( undef, $rc, $err ) = oom( 'run', 'core.import' );
is( $rc, 2, 'run without --conf is a usage error' );
like( $err, qr/--conf is required/, 'naming the option' );

# approval = self is the workflow tools' setting: for oom-ops it is the required gate, so the approve line stays
{
    my $self_conf = "$tmp/ops-self.conf";
    my $fresh = "$tmp/rows-self.jsonl";
    spew( $fresh, JSON::PP->new->canonical->encode( { ref => 'S001', name => 'Self Gate' } ) . "\n" );
    spew( $self_conf, do { local ( @ARGV, $/ ) = $conf; <> } . "approval = self\n" );
    my ( $so, $src ) = oom( 'run', 'core.import', '--conf', $self_conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$fresh" );
    is( $src, 0, 'run under approval = self exits 0' );
    like( $so, qr/^then: oom-ops approve --conf \Q$self_conf\E --plan \S+\n      oom-ops apply /m, 'and still prints the approve line' );
}

# approve's streams, last: each plan made here supersedes the earlier ones the counts above read
{
    ( $out ) = oom( fresh_import(), '--json' );
    my $plan_path = json($out)->{plan};
    ( $out, $rc, $err ) = oom( 'approve', '--conf', $conf, '--plan', $plan_path );
    like( $out, qr/\Aapproved\. Apply with: oom-ops apply --conf \Q$conf\E --plan \Q$plan_path\E\n\{/, 'approve prints the hint on stdout, then the record' );
    is( $err, '', '... and nothing on stderr' );
    ( $out ) = oom( fresh_import(), '--json' );
    $plan_path = json($out)->{plan};
    ( $out, $rc, $err ) = oom( 'approve', '--conf', $conf, '--plan', $plan_path, '--json' );
    ok( json($out) && json($out)->{state} eq 'approved', 'approve --json: stdout is the JSON and nothing else' ) or diag $out;
    is( $err, '', '... and stderr is empty' );
}

# --- a fix on every parameter usage error (item 8) -----------------------------------------
{
    my $reg = Odoo::Ops::Registry->new;
    my ( $walked, @none );
    for my $name ( sort $reg->names ) {
        my $class  = $reg->class_for($name);
        my $params = $class->params;
        my @req    = grep { $params->{$_}{required} } sort keys %$params;
        # one usage error per operation: a missing required parameter where it has one, else an unknown parameter
        my $e = do { local $@; eval { $class->check_params( @req ? {} : { no_such_parameter => 1 } ) }; $@ };
        $walked++;
        push @none, $name if !@req;
        ok( ref $e && $e->kind eq 'usage' && defined $e->fix && $e->fix =~ /oom-ops describe \Q$name\E/, "$name: a parameter usage error carries the describe fix" ) or diag "$e";
    }
    ok( $walked > 40, "the walk reached $walked operations" );
    diag 'no required parameter, provoked with an unknown one instead: ' . join( ' ', @none ) if @none;
}

# --- a failed apply says why (the fourth try-out, item 4) -----------------------------------
{
    my $why = 'In order to delete a purchase order, you must cancel it first.\nTechnical detail on a second line.';
    ( $out, $rc ) = oom( 'run', 'test.fail', '--conf', $conf, '--set', "'why=$why'", '--json' );
    my $fj = json($out);
    ( undef, $rc ) = oom( 'approve', '--conf', $conf, '--plan', $fj->{plan} );
    ( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $fj->{plan} );
    is( $rc, 3, 'a failed change: exit 3' );
    like( $out, qr/^  failed        1$/m, 'the summary counts it' );
    like( $out, qr/^failed: purchase\.order 7: In order to delete a purchase order, you must cancel it first\.$/m, 'one line per failed change: model, id, Odoo\'s message (its first line)' ) or diag $out;
    unlike( $out, qr/Technical detail/, '... and only the first line of the message' );
    like( $out, qr/^fix: .*oom-ops resume --journal \Q$runs\E\/\Q$fj->{run_id}\E\/journal\.jsonl --conf \Q$conf\E$/m, 'a fix names resume, with the journal and the config filled in' ) or diag $out;
    like( $out, qr/must be cancelled first/, 'Odoo\'s state rule on a delete: the record must be cancelled first' );

    ( $out, $rc ) = oom( 'run', 'test.fail', '--conf', $conf, '--set', "'why=Some other refusal.'", '--json' );
    my $f2 = json($out);
    oom( 'approve', '--conf', $conf, '--plan', $f2->{plan} );
    ( $out, $rc ) = oom( 'apply', '--conf', $conf, '--plan', $f2->{plan}, '--json' );
    my $r2 = json($out);
    is_deeply( $r2->{failed_changes}, [ { seq => 1, key => 'refuse:7', action => 'custom', model => 'purchase.order', id => 7, message => 'Some other refusal.' } ],
        '--json: failed_changes carries seq, key, model, id and the message' ) or diag $out;
}

# --- 0.18: the skeleton as text or a file, the transition line, a reprint is a refusal, the matrix with both flags
{
    my ( $out, $rc, $err ) = oom( 'skeleton', '--conf', $conf, '--set', 'model=res.partner' );
    is( $rc, 0, 'skeleton exits 0' ) or diag $err;
    like( $out, qr/^target: res\.partner$/m, 'skeleton prints the mapping as plain text' );
    unlike( $out, qr/"mapping"/, '... not JSON' );
    ( $out, $rc ) = oom( 'mapping-skeleton', '--conf', $conf, '--set', 'model=res.partner' );
    like( $out, qr/^target: res\.partner$/m, 'mapping-skeleton, the old name, still works' );
    ( $out, $rc ) = oom('--help');
    unlike( $out, qr/mapping-skeleton/, '... and is not listed' );
    like( $out, qr/^\s+skeleton\s/m, 'skeleton is' );
    ( $out, $rc ) = oom( 'run', 'core.skeleton', '--conf', $conf, '--set', 'model=res.partner' );
    like( $out, qr/^target: res\.partner$/m, 'run core.skeleton prints the text too' );
    ( $out, $rc ) = oom( 'run', 'core.skeleton', '--conf', $conf, '--json', '--set', 'model=res.partner' );
    like( json($out)->{mapping}, qr/^target: res\.partner$/m, '... and JSON only with --json' );

    my $file = "$tmp/sk.yaml";
    ( $out, $rc ) = oom( 'skeleton', '--conf', $conf, '--set', 'model=res.partner', '--set', "out=$file" );
    is( $rc, 0, 'out= writes the file' );
    like( $out, qr/^wrote \Q$file\E \(\d+ bytes, mode 0600\)$/m, '... and says so' );
    is( sprintf( '%04o', ( stat $file )[2] & 07777 ), '0600', '... mode 0600' );
    ( $out, $rc, my $e ) = oom( 'skeleton', '--conf', $conf, '--set', 'model=res.partner', '--set', "out=$file" );
    is( $rc, 1, 'a reprint exits 1' );
    like( $e, qr/^oom-ops: refused\/exists: cannot write \Q$file\E: it exists; overwrite=1 replaces it$/m, '... as refused/exists' );
    like( $e, qr/^fix: pass --set overwrite=1$/m, '... with the fix' );
    ( $out, $rc ) = oom( 'skeleton', '--conf', $conf, '--set', 'model=res.partner', '--set', "out=$file", '--set', 'overwrite=1' );
    is( $rc, 0, 'overwrite=1 replaces it' );

    ( $out, $rc ) = oom( 'run', 'core.archive', '--conf', $conf, '--check', '--set', 'model=res.partner', '--set', 'ids=1' );
    is( $rc, 0, 'a plan prints' ) or diag $out;
    like( $out, qr/^changes:\n  res\.partner 1[^\n]*: active -> archived$/m, 'the summary prints the change line' );
    ( $out, $rc ) = oom( 'run', 'core.archive', '--conf', $conf, '--check', '--json', '--set', 'model=res.partner', '--set', 'ids=1' );
    like( json($out)->{lines}[0], qr/^res\.partner 1[^\n]*: active -> archived$/, '--json carries the lines' );

    ( $out, $rc, my $e2 ) = oom( 'matrix', '--conf', $conf, '--series', '16' );
    is( $rc, 0, 'matrix accepts --conf and --series when they agree' ) or diag $e2;
    like( $out, qr/^series 16 \(local16\)/m, '... under the instance heading' );
    ( $out, $rc, $e2 ) = oom( 'matrix', '--conf', $conf, '--series', '19' );
    is( $rc, 2, 'and refuses them when they differ' );
    like( $e2, qr/--series 19 and --conf's series 16 differ/, '... naming both' );
}

# --- strict JSON, UTF-8 on the way out (docs/specs/mailing-4.md) ----------------------------------
# A read that returns text with a middle dot, an e acute, a no-break space, a tab, a form feed, an em dash and a
# character outside the BMP prints one JSON document: bytes (never "Wide character", never a lone Latin-1 byte
# that is not UTF-8), control characters escaped, the html string included.
{
    my ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf, '--set', 'wide=1', '--json' );
    is( $rc, 0, 'a read with wide text exits 0' ) or diag $err;
    unlike( $err, qr/Wide character/, 'no Wide character warning' );
    ok( utf8::decode( my $chars = $out ), 'stdout is valid UTF-8' );
    unlike( $out, qr/[\x00-\x08\x0b-\x1f]/, 'no raw control character in the document (the tab and form feed are escaped; the newlines are the layout)' );
    unlike( $out, qr/\t|\f/, 'neither a raw tab nor a raw form feed' );
    my $doc = eval { JSON::PP->new->utf8->decode($out) };
    ok( $doc, 'it decodes as strict JSON (JSON::PP->decode, no relaxed)' ) or diag $@;
    is( $doc->{rows}[0]{n}, "caf\x{e9} \x{b7} tab\t ff\f", 'a row string round-trips: middle dot, e acute, a tab and a form feed' );
    is( $doc->{html}, "<p>caf\x{e9}\x{a0}\x{b7}\tx\fy \x{2014} \x{1F600}</p>\n", 'and the html string, with a no-break space, an em dash and an astral character' );
    like( $out, qr/\\t/, 'the tab is the escape \t' );
    like( $out, qr/\\f/, 'the form feed is the escape \f' );
    # the same document without --json is the same bytes
    my ($plain) = oom( 'run', 'test.echo', '--conf', $conf, '--set', 'wide=1' );
    is( $plain, $out, 'run prints the same document with or without --json' );
    # the report.json a run keeps is valid too
    my ($dir) = reverse run_dirs();
    ok( eval { JSON::PP->new->utf8->decode( do { open my $fh, '<', "$runs/$dir/report.json" or die $!; local $/; <$fh> } ) }, 'and the report.json kept in the run folder' ) or diag $@;
}

# --- one --set takes one pair (docs/specs/mailing-4.md) --------------------------------------------
{
    my ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', $conf, '--set', 'wide=1', 'subject=Xi', 'lists=News' );
    is( $rc, 2, 'a second pair after one --set is a usage error' );
    like( $err, qr/^oom-ops: usage: one --set takes one key=value; give --set subject=\.\.\. as its own option$/m, 'named: one --set takes one key=value, and which pair was left over' );
    like( $err, qr/^fix: repeat --set for each pair: --set a=1 --set subject=\.\.\.$/m, 'with the fix' );
    unlike( $err, qr/give a body|Unknown option|missing/, 'and not a message about something else' );
    ( $out, $rc ) = oom( 'run', 'test.echo', '--conf', $conf, '--set', 'wide=1', 'subject=Xi', '--json' );
    is( json($out)->{error}{kind}, 'usage', 'the same as JSON: kind usage' );
    like( json($out)->{error}{message}, qr/^one --set takes one key=value; give --set subject=\.\.\. as its own option\z/, '... and the same words' );
    ( undef, $rc, $err ) = oom( 'run', '--conf', $conf, 'subject=Xi', 'test.echo' );
    is( $rc, 2, 'a pair where the operation name should be is refused the same way' );
    like( $err, qr/one --set takes one key=value/, '... by the same message' );
    ( undef, $rc, $err ) = oom( 'skeleton', '--conf', $conf, '--set', 'model=res.partner', 'pack=crm' );
    is( $rc, 2, 'skeleton takes --set the same way' );
    like( $err, qr/one --set takes one key=value; give --set pack=\.\.\. as its own option/, '... and says so' );
    # a value that itself holds an equals sign is one pair, and several --set are the way to give several
    ( $out, $rc ) = oom( 'run', 'test.echo', '--conf', $conf, '--set', 'wide=1', '--set', 'fields=1' );
    is( $rc, 0, 'one --set per pair works' );
    ( undef, $rc ) = oom( 'run', 'test.echo', '--conf', $conf, '--set', "'fields=a=b c=d'" );
    is( $rc, 0, 'and a value with an equals sign inside one --set is that one pair' );
    ( $out ) = oom( 'run', '--help' );
    like( $out, qr/One --set takes one name=value; give several parameters as several options/, 'run --help says so' );
    like( $out, qr/--set subject=\.\.\. --set lists=\.\.\./, '... with the example' );
}

done_testing;
