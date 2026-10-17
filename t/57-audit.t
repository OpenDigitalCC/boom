use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();
use lib 't/lib';

# The syslog is mocked before anything loads it: the host's syslog is not a target.
my @SYSLOG;
my @OPENLOG;
BEGIN {
    $INC{'Sys/Syslog.pm'} = __FILE__;
    package Sys::Syslog;
    sub openlog { push @OPENLOG, [@_]; 1 }
    sub syslog  { my ( $pri, $fmt, @a ) = @_; push @SYSLOG, [ $pri, sprintf( $fmt, @a ) ]; 1 }
    package main;
}

use Odoo::Error;
use Odoo::Test::CliFake;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Ops::Trail;

# docs/specs/audit-1.md: one audit trail per config, to a file and to syslog, at two
# levels; who did it; the core events; audit_required; the library route.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $key = "$tmp/key";
open my $kf, '>', $key or die $!;
print {$kf} "k\n";
close $kf;
chmod 0600, $key;
my $n = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub lines ($path) {
    return () if !-e $path;
    open my $fh, '<', $path or die "$path: $!";
    my @l = map { JSON::PP->new->decode($_) } <$fh>;
    close $fh;
    return @l;
}
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; return $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }
sub of ( $event, @l ) { grep { $_->{event} eq $event } @l }

my %base = ( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", api_key_file => $key, actor => 'alice' );
sub cfg (%o) { Odoo::Ops::Config->new( %base, %o ) }

# ---- the keys and their refusals ---------------------------------------------------------------------------------
{
    my $c = cfg();
    ok( !$c->audit_enabled, 'no destination: no shared audit' );
    $c = cfg( audit_log => "$tmp/k.jsonl" );
    ok( $c->audit_enabled, 'audit_log is a destination' );
    is( $c->audit_level, 'core', 'the level is core by default' );
    is( $c->audit_facility, 'user', 'the facility is user by default' );
    ok( !$c->audit_required && !$c->audit_syslog, 'not required, no syslog, by default' );
    ok( cfg( audit_syslog => 1 )->audit_enabled, 'audit_syslog = 1 is a destination' );
    ok( !cfg( audit_syslog => 0 )->audit_enabled, 'audit_syslog = 0 is not' );

    my %bad = (
        'audit_level must be core or transaction, not \'all\''   => { audit_log => 'x', audit_level => 'all' },
        'audit_syslog must be 0 or 1, not \'2\''                 => { audit_syslog => 2 },
        'audit_required must be 0 or 1, not \'yes\''             => { audit_log => 'x', audit_required => 'yes' },
        'audit_syslog_facility must be one of'                   => { audit_syslog => 1, audit_syslog_facility => 'mail' },
        'audit_required needs audit_log or audit_syslog = 1'     => { audit_required => 1 },
        'audit_required needs audit_log or audit_syslog = 1 '    => { audit_required => 1, audit_syslog => 0 },
    );
    for my $msg ( sort keys %bad ) {
        my $e = caught { cfg( %{ $bad{$msg} } ) };
        ok( ref $e && $e->kind eq 'config' && index( $e->message, $msg =~ s/ \z//r ) >= 0, "refused at load: $msg" ) or diag "$e";
    }
    for my $f (qw(user auth authpriv daemon local0 local3 local7)) {
        ok( !caught { cfg( audit_syslog => 1, audit_syslog_facility => $f ) }, "facility $f is accepted" );
    }

    spew( "$tmp/loose.jsonl", '' );
    chmod 0666, "$tmp/loose.jsonl";
    my $e = caught { cfg( audit_log => "$tmp/loose.jsonl" ) };
    ok( ref $e && $e->kind eq 'config' && $e->message =~ /other users can write it/, 'a file other users can write is refused at load' ) or diag "$e";
    chmod 0600, "$tmp/loose.jsonl";
    ok( !caught { cfg( audit_log => "$tmp/loose.jsonl" ) }, 'the same file at 0600 is accepted' );

    # the config file: the keys are known, a typo is not
    spew( "$tmp/f.conf", "url = https://o.example\ndb = d\nlogin = t\naudit_log = $tmp/f.jsonl\naudit_level = transaction\n" );
    is( Odoo::Ops::Config->load("$tmp/f.conf")->audit_level, 'transaction', 'a config file carries the keys' );
    spew( "$tmp/g.conf", "url = https://o.example\ndb = d\nlogin = t\naudit_lg = $tmp/f.jsonl\n" );
    like( caught { Odoo::Ops::Config->load("$tmp/g.conf") }, qr/unknown key 'audit_lg'/, 'a misspelt key is refused' );
}

# ---- the library route: a Context gets the trail ----------------------------------------------------------------
$ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::Ops';
my $reg = Odoo::Ops::Registry->new;

sub new_ctx ( $conf, %o ) {
    return Odoo::Ops::Context->new( config => $conf, Odoo::Test::CliFake->context_args, retries => [0], now => sub { time }, %o );
}
sub rows_file ( $name, $count ) {
    my $path = "$tmp/rows-$name.jsonl";
    spew( $path, join '', map { JSON::PP->new->canonical->encode( { ref => "R$_", name => "Name ZZMARK$_" } ) . "\n" } 1 .. $count );
    return $path;
}
sub plan_import ( $ctx, $file, %extra ) {
    return $reg->class_for('core.import')->new( ctx => $ctx, params => $reg->class_for('core.import')->check_params( { model => 'res.partner', key => 'ref', rows => $file, %extra } ) )->run;
}
sub indexed ( $ctx, $plan ) {
    my $dir = sprintf '%s/runs/%04d-%s', $tmp, ++$n, $plan->op;
    mkdir $dir;
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => time, by => 'tester' );
    return $dir;
}

{
    Odoo::Ops::Trail->reset;
    Odoo::Ops::Trail->program('oom-ops');
    Odoo::Ops::Trail->command('lib');
    my $log  = "$tmp/lib.jsonl";
    my $ctx  = new_ctx( cfg( audit_log => $log, approval => 'none', allow_writes => 1 ) );
    my @mode = stat $log;
    is( sprintf( '%04o', $mode[2] & 07777 ), '0600', 'the file is created owner-only' );

    my $plan = plan_import( $ctx, rows_file( 'lib', 3 ) );
    my $dir  = indexed( $ctx, $plan );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'tester' );
    $ctx->use_run_dir($dir);
    my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    ok( $result->ok, 'the apply ran' );
    my $undo = Odoo::Ops::Runner->revert_plan( $ctx, "$dir/journal.jsonl" );
    my $udir = indexed( $ctx, $undo );
    Odoo::Ops::Runs->approve_plan( $udir, $undo, by => 'tester' );
    Odoo::Ops::Runner->apply( $ctx, $undo, dir => $udir );

    my @l = lines($log);
    my %by;
    $by{ $_->{event} }++ for @l;
    is( $by{call}, undef, 'core level: no line per call' );
    is( $by{plan},    2, 'a plan line for the plan and the revert plan' );
    is( $by{approve}, 2, 'an approve line for each' );
    is( $by{apply},   1, 'an apply line' );
    is( $by{revert},  1, 'a revert line' );

    my ($apply) = of( apply => @l );
    is( $apply->{op}, 'core.import', 'apply: the operation' );
    is( $apply->{run}, $dir =~ s{.*/}{}r, 'apply: the run' );
    is( $apply->{outcome}, 'applied', 'apply: the run state' );
    is_deeply( $apply->{changes}, { done => 3, failed => 0, held => 0 }, 'apply: the counts' );
    is( scalar @{ $apply->{touched} }, 3, 'apply: every record written' );
    like( $apply->{touched}[0], qr/\Ares\.partner:\d+\z/, 'touched is model:id' );
    my ($plan_line) = of( plan => @l );
    is_deeply( $plan_line->{models}, ['res.partner'], 'plan: the models it would touch' );
    is( $plan_line->{input_count}, 3, 'plan: the input count' );
    ok( !grep( { !/\A[a-z_]+\z/ } @{ $plan_line->{params} } ) && ( grep { $_ eq "rows" } @{ $plan_line->{params} } ), "plan: parameters by name only" );
    my ($rev) = of( revert => @l );
    is( $rev->{outcome}, 'reverted', 'revert: the run state' );

    # the key set of every event, and who
    my %ok = map { my $e = $_; $e => { map { $_ => 1 } qw(ts event op run outcome actor actor_from os_user login uid host pid instance db), Odoo::Ops::Trail->event_keys($e) } } Odoo::Ops::Trail->events;
    my @stray = grep { my $l = $_; grep { !$ok{ $l->{event} }{$_} } keys %$l } @l;
    is( scalar @stray, 0, 'no line carries a key its event does not have' ) or diag explain \@stray;
    is( $apply->{actor}, 'alice', 'actor: the config\'s' );
    is( $apply->{actor_from}, 'config', 'actor_from: config' );
    is( $apply->{os_user}, scalar getpwuid($<), 'os_user: read from the system' );
    is( $apply->{login}, 'tester', 'login' );
    ok( length $apply->{host}, 'host' );
    is( $apply->{pid}, $$, 'pid' );
    is( $apply->{instance}, 'odoo.example', 'instance: the URL\'s host when the config has no name' );
    is( $apply->{db}, 'd', 'db' );
    unlike( slurp($log), qr/ZZMARK|rows-lib|Name /, 'no value, no parameter value, in any line' );

    # the run folder keeps every call whatever the config says
    my @run_calls = lines("$dir/audit.jsonl");
    ok( scalar @run_calls > 3, 'the run folder\'s audit.jsonl keeps a line per call' );
    ok( !grep( { exists $_->{event} } @run_calls ), 'in the shape the Audit writes' );
}

# ---- the transaction level ---------------------------------------------------------------------------------------
{
    Odoo::Ops::Trail->reset;
    my $log = "$tmp/tx.jsonl";
    my $ctx = new_ctx( cfg( audit_log => $log, audit_level => 'transaction', name => 'hr-test' ) );
    plan_import( $ctx, rows_file( 'tx', 2 ) );
    my @l     = lines($log);
    my @calls = of( call => @l );
    ok( scalar @calls >= 3, 'transaction level: a line per RPC call' );
    my %ok = map { $_ => 1 } qw(ts event actor actor_from os_user login uid host pid instance db service model method op outcome fault_category ms fields refused_fields for_login);
    is( scalar( grep { !$ok{$_} } map { keys %$_ } @calls ), 0, 'call lines carry the Audit\'s keys and who' );
    ok( ( grep { $_->{method} eq 'search_read' && ref $_->{fields} eq 'ARRAY' } @calls ), 'a read names its fields' );
    ok( ( grep { defined $_->{uid} } @calls ), 'the uid, once the session has one' );
    is( $calls[0]{instance}, 'hr-test', 'instance: the config\'s name' );
    ok( scalar( of( plan => @l ) ) == 0, 'no plan line before a run is indexed' );
    unlike( slurp($log), qr/ZZMARK/, 'no row content in any call line' );
    ok( $ctx->trail->calls >= scalar @calls, 'the calls are counted' );
}

# ---- actor: option, env, config, user ---------------------------------------------------------------------------
{
    local $ENV{USER} = 'spoofed';
    local $ENV{ODOO_OOM_ACTOR};
    Odoo::Ops::Trail->reset;
    my $nocfg = Odoo::Ops::Config->new( %base, actor => undef );
    delete $nocfg->{actor};
    is_deeply( [ Odoo::Ops::Trail->resolve_actor($nocfg) ], [ 'spoofed', 'user' ], 'no option, env or config: $USER' );
    is_deeply( [ Odoo::Ops::Trail->resolve_actor( cfg() ) ], [ 'alice', 'config' ], 'the config\'s actor beats $USER' );
    $ENV{ODOO_OOM_ACTOR} = 'Env Person';
    is_deeply( [ Odoo::Ops::Trail->resolve_actor( cfg() ) ], [ 'Env Person', 'env' ], 'ODOO_OOM_ACTOR beats the config' );
    my @argv = ( 'run', '--actor', 'Opt Person', 'x', '--actor=Other', '--set', 'a=b', '--', '--actor', 'kept' );
    Odoo::Ops::Trail->take_actor_option( \@argv );
    is_deeply( \@argv, [ 'run', 'x', '--set', 'a=b', '--', '--actor', 'kept' ], '--actor is taken off the line, up to --' );
    is_deeply( [ Odoo::Ops::Trail->resolve_actor( cfg() ) ], [ 'Other', 'option' ], '--actor beats everything' );
    my @lead = ( '--actor', 'Lead', 'runs', '--actor', 'filter' );
    Odoo::Ops::Trail->take_actor_option( \@lead, leading => 1 );
    is_deeply( \@lead, [ 'runs', '--actor', 'filter' ], 'leading: only what stands before the command is taken' );
    like( caught { Odoo::Ops::Trail->take_actor_option( ['--actor'] ) }, qr/--actor needs a name/, '--actor with no name is a usage error' );
    Odoo::Ops::Trail->reset;

    # the line says which of the four it came from, and os_user does not follow the environment
    my $log = "$tmp/actor.jsonl";
    $ENV{ODOO_OOM_ACTOR} = 'Env Person';
    my $ctx = new_ctx( cfg( audit_log => $log, approval => 'none', allow_writes => 1 ) );
    my $plan = plan_import( $ctx, rows_file( 'actor', 1 ) );
    my $dir  = indexed( $ctx, $plan );
    my ($pl) = of( plan => lines($log) );
    is( $pl->{actor}, 'Env Person', 'a line carries the actor' );
    is( $pl->{actor_from}, 'env', 'and where it came from' );
    isnt( $pl->{os_user}, 'spoofed', 'os_user ignores $USER' );
}

# ---- syslog, mocked ----------------------------------------------------------------------------------------------
{
    Odoo::Ops::Trail->reset;
    Odoo::Ops::Trail->program('oom-mailshot');
    @SYSLOG = @OPENLOG = ();
    my $log = "$tmp/sys.jsonl";
    my $ctx = new_ctx( cfg( audit_log => $log, audit_syslog => 1, audit_syslog_facility => 'local3', audit_level => 'transaction', approval => 'none', allow_writes => 1 ) );
    plan_import( $ctx, rows_file( 'sys', 1 ) );
    is( scalar @OPENLOG, 1, 'openlog once' );
    is_deeply( $OPENLOG[0], [ 'oom-mailshot', 'pid', 'local3' ], 'ident is the program, option pid, the facility' );
    ok( scalar @SYSLOG >= 3, 'every line goes to syslog' );
    is_deeply( [ map { $_->[1] } @SYSLOG ], [ map { $_ } map { JSON::PP->new->canonical->encode($_) } lines($log) ], 'the message is the line\'s JSON' )
       ;
    is( scalar @SYSLOG, scalar( () = lines($log) ), 'as many lines as the file has' );
    is( $SYSLOG[0][0], 'info', 'info for an answered call' );
    plan_import( $ctx, rows_file( 'sys2', 1 ) );
    is( scalar @OPENLOG, 1, 'still one openlog' );

    # priorities
    @SYSLOG = ();
    my $a = $ctx->audit;
    $a->record( service => 'object', model => 'm', method => 'x', op => 't', outcome => 'refused', ms => 0 );
    $a->record( service => 'object', model => 'm', method => 'x', op => 't', outcome => 'fault', ms => 0 );
    $a->record( service => 'object', model => 'm', method => 'x', op => 't', outcome => 'transport', ms => 0 );
    is_deeply( [ map { $_->[0] } @SYSLOG ], [qw(warning err err)], 'warning for refused, err for fault and transport' );

    # the 4,000-byte cap: the syslog copy counts a long list, the file keeps it
    @SYSLOG = ();
    my @many = map { "a_rather_long_field_name_$_" } 1 .. 400;
    $a->record( service => 'object', model => 'm', method => 'read', op => 't', outcome => 'answered', ms => 0, fields => \@many );
    ok( length $SYSLOG[0][1] < 4000, 'the syslog message stays under 4,000 bytes' );
    my $sent = JSON::PP->new->decode( $SYSLOG[0][1] );
    is( $sent->{fields_count}, 400, 'a fields list is replaced by its count in the syslog copy' );
    ok( !exists $sent->{fields}, 'and not sent' );
    my ($full) = grep { ref $_->{fields} eq 'ARRAY' && @{ $_->{fields} } == 400 } lines($log);
    ok( $full, 'the file keeps the full list' );

    @SYSLOG = ();
    my $big = cfg( audit_log => "$tmp/sys-big.jsonl", audit_syslog => 1, approval => 'none', allow_writes => 1, name => 'big' );
    my $bctx = new_ctx($big);
    my $bplan = plan_import( $bctx, rows_file( 'big', 250 ) );
    my $bdir  = indexed( $bctx, $bplan );
    Odoo::Ops::Runner->apply( $bctx, $bplan, dir => $bdir );
    my ($applied) = of( apply => lines("$tmp/sys-big.jsonl") );
    is( scalar @{ $applied->{touched} }, 200, 'the file line holds the first 200 touched' );
    is( $applied->{touched_count}, 250, 'and the count' );
    @SYSLOG = ();
    $bctx->trail->event( apply => op => 'x', outcome => 'applied', changes => { done => 300, failed => 0, held => 0 },
        touched => [ map { "a.rather.long.model.name:$_" } 1 .. 300 ] );
    my $sl = JSON::PP->new->decode( $SYSLOG[0][1] );
    ok( length $SYSLOG[0][1] < 4000 && !exists $sl->{touched} && $sl->{touched_count} == 300, 'the syslog copy of a touched list over 4,000 bytes is its count' );
    my ($fl) = grep { $_->{op} eq 'x' } lines("$tmp/sys-big.jsonl");
    is( scalar @{ $fl->{touched} }, 200, 'while the file holds 200 and the count' );
}

# ---- syslog that cannot be reached -------------------------------------------------------------------------------
{
    Odoo::Ops::Trail->reset;
    no warnings 'redefine';
    local *Sys::Syslog::openlog = sub { die "no connection to /dev/log at x line 1.\n" };
    my $e = caught { new_ctx( cfg( audit_syslog => 1, audit_required => 1 ) ) };
    ok( ref $e && $e->kind eq 'refused' && $e->code eq 'audit-unavailable' && $e->message =~ /^syslog: no connection to \/dev\/log$/, 'audit_required: an unreachable syslog is refused by name' ) or diag "$e";
    Odoo::Ops::Trail->reset;
    my $err = '';
    {
        local *STDERR;
        open STDERR, '>', \$err;
        ok( !caught { new_ctx( cfg( audit_syslog => 1 ) ) }, 'without audit_required the command goes on' );
    }
    like( $err, qr/^audit: cannot write to syslog: no connection to \/dev\/log$/m, 'and says so once on stderr' );
}

# ---- audit_required: before any call, and in the middle of an apply ----------------------------------------------
{
    Odoo::Ops::Trail->reset;
    my %fake = Odoo::Test::CliFake->context_args;
    my $e = caught {
        Odoo::Ops::Context->new( config => cfg( audit_log => "$tmp/no/such/dir/a.jsonl", audit_required => 1 ), %fake );
    };
    ok( ref $e && $e->kind eq 'refused' && $e->code eq 'audit-unavailable', 'required and unwritable: refused/audit-unavailable' ) or diag "$e";
    like( $e->message, qr{\Acannot open \Q$tmp\E/no/such/dir/a\.jsonl: No such file or directory\z}, 'the message names the destination and the system\'s words' );
    like( $e->fix, qr/audit_required/, 'the fix says to make it writable or take audit_required out' );
    is( scalar @{ $fake{transport}->calls }, 0, 'no call was made to Odoo' );

    Odoo::Ops::Trail->reset;
    local $SIG{__WARN__} = sub { };
    my $err = '';
    {
        local *STDERR;
        open STDERR, '>', \$err;
        ok( !caught { new_ctx( cfg( audit_log => "$tmp/no/such/dir/b.jsonl" ) ) }, 'not required: the command goes on' );
    }
    like( $err, qr{^audit: cannot write to \Q$tmp\E/no/such/dir/b\.jsonl: No such file or directory$}m, 'and says so on stderr' );
    is( scalar( () = $err =~ /audit: cannot write/g ), 1, 'once' );
}

{
    Odoo::Ops::Trail->reset;
    my $log  = "$tmp/mid.jsonl";
    my $conf = cfg( audit_log => $log, audit_required => 1, audit_level => 'transaction', approval => 'none', allow_writes => 1 );
    my $ctx  = new_ctx($conf);
    my $plan = plan_import( $ctx, rows_file( 'mid', 4 ) );
    my $dir  = indexed( $ctx, $plan );
    # the log goes unwritable while the first record is being made
    my $inner = $ctx->guard->inner;
    my $wrap = bless { inner => $inner, hit => 0 }, 'MidBreak';
    {
        no strict 'refs';
        no warnings 'once';
        *MidBreak::call = sub ( $s, @a ) {
            my @r = $s->{inner}->call(@a);
            if ( $a[0] eq 'object' && ( $a[6] // '' ) eq 'create' && !$s->{hit}++ ) { close $ctx->trail->{fh} }
            return wantarray ? @r : $r[0];
        };
        *MidBreak::name = sub { 'midbreak' };
        *MidBreak::AUTOLOAD = sub { our $AUTOLOAD; ( my $m = $AUTOLOAD ) =~ s/.*:://; return if $m eq 'DESTROY'; my $s = shift; $s->{inner}->$m(@_) };
    }
    $ctx->guard->{inner} = $wrap;
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'tester' );
    my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    my $c = $result->to_hash->{counts};
    ok( !$result->ok, 'mid-apply: the run stops as for any failed change' );
    is( $c->{done}, 1, 'the change that began was finished' );
    is( $c->{failed}, 1, 'the next change failed' );
    like( $result->to_hash->{failed_changes}[0]{message}, qr/\Acannot write \Q$log\E: /, 'refused/audit-unavailable, naming the destination' );
    is( $c->{not_attempted}, 2, 'the rest were not attempted' );
    my $rec = Odoo::Ops::Runs->new( dir => "$tmp/runs" )->record( $dir =~ s{.*/}{}r );
    is( $rec->{state}, 'partly-applied', 'the run is partly-applied' );

    # once the audit is writable, resume carries on
    Odoo::Ops::Trail->reset;
    my $ctx2   = new_ctx($conf);
    my $resume = Odoo::Ops::Runner->resume_plan( $ctx2, "$dir/journal.jsonl" );
    my $rdir   = indexed( $ctx2, $resume );
    Odoo::Ops::Runs->approve_plan( $rdir, $resume, by => 'tester' );
    my $r2 = Odoo::Ops::Runner->apply( $ctx2, $resume, dir => $rdir );
    ok( $r2->ok, 'resume works once the audit is writable' );
    my ($rl) = of( resume => lines($log) );
    ok( $rl && $rl->{outcome} eq 'applied', 'and is a resume line' );

    # close: the reason is in the line
    Odoo::Ops::Runs->new( dir => "$tmp/runs" )->close_run( $dir =~ s{.*/}{}r, by => 'alice', reason => 'handled by hand' );
    my ($cl) = of( close => lines($log) );
    is( $cl->{reason}, 'handled by hand', 'close: the reason' );
    is( $cl->{run}, $dir =~ s{.*/}{}r, 'close: the run' );
    Odoo::Ops::Runs->new( dir => "$tmp/runs" )->withdraw( ( indexed( $ctx2, plan_import( $ctx2, rows_file( 'wd', 1 ) ) ) =~ s{.*/}{}r ), by => 'alice' );
    ok( scalar( of( withdraw => lines($log) ) ), 'withdraw: a line' );
}

# ---- a core.action applied: the action line ----------------------------------------------------------------------
{
    Odoo::Ops::Trail->reset;
    mkdir "$tmp/behaviours";
    mkdir "$tmp/behaviours/hr.leave";
    spew( "$tmp/behaviours/hr.leave/18.yaml", <<'Y' );
model: hr.leave
series: 18
module: hr_holidays
state:
  field: state
  written_by: actions
  operations:
  - core.action
actions:
- method: action_approve
  from: [confirm]
  to: [validate]
  undo: action_refuse
  evidence: test fixture
- method: action_refuse
  evidence: test fixture
Y
    my $c = sub { { type => 'char', store => 1 } };
    my $fake = Odoo::Test::FakeOdoo->new(
        series => 18,
        fields => { 'hr.leave' => { id => { type => 'integer', store => 1 }, name => $c->(), display_name => $c->(),
            state => { type => 'selection', store => 1, selection => [ [ confirm => 'To Approve' ], [ validate => 'Approved' ] ] }, active => { type => 'boolean', store => 1 } },
            'ir.module.module' => { id => { type => 'integer', store => 1 }, name => $c->(), state => $c->() } },
        records => { 'hr.leave' => [ { id => 1, name => 'Holiday', display_name => 'Holiday', state => 'confirm' } ],
            'ir.module.module' => [ { name => 'hr_holidays', state => 'installed' } ] },
        methods => { 'hr.leave.action_approve' => sub ( $f, $margs, $kw ) { $f->{data}{'hr.leave'}{ $margs->[0][0] }{state} = 'validate'; JSON::PP::true } },
    );
    my $log  = "$tmp/action2.jsonl";
    my $conf = cfg( audit_log => $log, approval => 'none', allow_writes => 1 );
    my $ctx  = Odoo::Ops::Context->new( config => $conf, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], profile_dirs => ["$tmp/behaviours"] );
    my $op   = $reg->class_for('core.action');
    my $plan = $op->new( ctx => $ctx, params => $op->check_params( { model => 'hr.leave', method => 'action_approve', record => '1' } ) )->run;
    my $dir  = indexed( $ctx, $plan );
    my $res  = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    ok( $res->ok, 'the action was applied' );
    my @l = lines($log);
    my ($a) = of( action => @l );
    ok( $a, 'an action line' ) or diag explain \@l;
    is( $a->{model}, 'hr.leave', 'action: the model' );
    is_deeply( $a->{ids}, [1], 'action: the ids' );
    is( $a->{method}, 'action_approve', 'action: the method' );
    is_deeply( [ $a->{state_before}, $a->{state_after} ], [ { state => 'confirm' }, { state => 'validate' } ], 'action: the state before and after' ) or diag explain $a;
    like( $a->{answer}, qr/action_approve/, 'action: OOM\'s one-line answer' );
    is( $a->{op}, 'core.action', 'action: the operation' );
    my ($ap) = of( apply => @l );
    is( $ap->{outcome}, 'applied', 'and the apply line follows' );
}

# ---- an action: the line carries the state, the answer, and may carry what it created -----------------------------
{
    Odoo::Ops::Trail->reset;
    my $log = "$tmp/action.jsonl";
    my $t   = cfg( audit_log => $log );
    my $trail = Odoo::Ops::Trail->for_config($t);
    $trail->event( action => op => 'core.action', outcome => 'applied', model => 'hr.leave', ids => [1], method => 'action_approve',
        state_before => { 1 => 'confirm' }, state_after => { 1 => 'validate' }, answer => 'hr.leave 1: action_approve', created => [ { model => 'm', id => 3, name => 'n' } ] );
    my ($a) = of( action => lines($log) );
    is( $a->{method}, 'action_approve', 'an action line: the method' );
    is_deeply( $a->{created}, [ { model => 'm', id => 3, name => 'n' } ], 'created is an allowed key' );
    like( caught { $trail->event( action => op => 'x', password => 'p' ) }, qr/audit event action cannot carry 'password'/, 'a key outside the set is refused' );
    like( caught { $trail->event( nonsense => op => 'x' ) }, qr/audit has no event 'nonsense'/, 'and an unknown event' );
}

# ---- the commands, end to end ------------------------------------------------------------------------------------
{
    Odoo::Ops::Trail->reset;
    local $ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::CliFake';
    local $ENV{OOM_OPS_TEST_STATE}     = "$tmp/cli-state.json";
    local $ENV{PERL5LIB} = join ':', 'lib', 't/lib', grep { defined } $ENV{PERL5LIB};
    delete $ENV{ODOO_OOM_ACTOR};
    my $log  = "$tmp/cli.jsonl";
    my $runs = "$tmp/cli-runs";
    mkdir $runs;
    spew( "$tmp/cli.conf", "url = https://odoo.example\ndb = local16\nlogin = tester\napi_key_file = $key\nruns_dir = $runs\nallow_writes = 1\nactor = alice\naudit_log = $log\n" );
    my $conf = "$tmp/cli.conf";
    sub oom {
        my $err = "$tmp/stderr";
        my $out = qx($^X bin/oom-ops @_ 2>$err);
        my $rc  = $? >> 8;
        return ( $out, $rc, slurp($err) );
    }
    my $rows = "$tmp/cli-rows.jsonl";
    spew( $rows, join '', map { JSON::PP->new->canonical->encode($_) . "\n" } { ref => 'N001', name => 'Brand ZZMARK' }, { ref => 'C001', name => 'ACME Ltd', email => 'hello@acme.example' } );

    my ( $out, $rc, $err ) = oom( '--actor', "'Ann Lee'", 'run', 'test.echo', '--conf', $conf );
    is( $rc, 0, 'a read runs' ) or diag $err;
    my @l = lines($log);
    my ($rd) = of( read => @l );
    is( $rd->{op}, 'test.echo', 'read: the operation' );
    is( $rd->{rows}, 2, 'read: the number of rows, never a row' );
    my ($cmd) = of( command => @l );
    is( $cmd->{command}, 'run', 'command: run' );
    is( $cmd->{outcome}, 'ok', 'command: outcome ok' );
    is( $cmd->{exit}, 0, 'command: exit' );
    ok( defined $cmd->{ms} && defined $cmd->{calls}, 'command: ms and calls' );
    is( $cmd->{actor}, 'Ann Lee', '--actor names the person' );
    is( $cmd->{actor_from}, 'option', 'actor_from: option' );
    is( $cmd->{op}, 'test.echo', 'command: the operation' );

    ( $out, $rc, $err ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$rows", '--json' );
    is( $rc, 0, 'a plan is made' ) or diag $err;
    my $j = JSON::PP->new->decode($out);
    ( $out, $rc, $err ) = oom( 'approve', '--conf', $conf, '--plan', $j->{plan}, '--actor', 'Boss' );
    is( $rc, 0, 'approve takes --actor after the command' ) or diag $err;
    ( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $j->{plan} );
    is( $rc, 0, 'applied' ) or diag $err;
    ( $out, $rc, $err ) = oom( 'apply', '--conf', $conf, '--plan', $j->{plan} );
    is( $rc, 1, 'a second apply is refused' );
    ( $out, $rc, $err ) = oom( 'revert', '--conf', $conf, '--journal', "$runs/$j->{run_id}/journal.jsonl", '--json' );
    is( $rc, 0, 'a revert is planned' ) or diag $err;
    my $rj = JSON::PP->new->decode($out);
    ( $out, $rc ) = oom( 'approve', '--conf', $conf, '--plan', $rj->{plan} );
    ( $out, $rc ) = oom( 'apply', '--conf', $conf, '--plan', $rj->{plan} );
    is( $rc, 0, 'and applied' );
    ( $out, $rc ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$rows", '--check' );
    is( $rc, 0, '--check' );
    ( $out, $rc, $err ) = oom( 'runs', '--conf', $conf, '--actor', 'Boss' );
    is( $rc, 0, 'runs keeps its own --actor filter' ) or diag $err;
    like( $out, qr/core\.import/, 'and the filter works' );
    ( $out, $rc ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'bogus=1' );
    is( $rc, 2, 'a usage error exits 2' );
    ( $out, $rc ) = oom( 'run', 'core.import', '--conf', $conf, '--set', 'model=res.partner', '--set', 'key=ref', '--set', "rows=$rows" );
    my ($pid) = $out =~ /^plan (\S+)/m;
    ( $out, $rc ) = oom( 'withdraw', '--conf', $conf, '--run', $pid );
    is( $rc, 0, 'withdraw' );
    ( $out, $rc ) = oom( 'apply', '--conf', $conf, '--plan', "$tmp/nonexistent-plan.json" );
    isnt( $rc, 0, 'a plan that is not there fails' );

    @l = lines($log);
    my @c = of( command => @l );
    is_deeply( [ map { $_->{command} } @c ], [qw(run run approve apply apply revert approve apply run runs run run withdraw apply)], 'a command line for every command, in order' );
    my %ev;
    $ev{ $_->{event} }++ for @l;
    is( $ev{approve}, 2, 'two approvals' );
    is( $ev{apply}, 1, 'the apply' );
    is( $ev{revert}, 1, 'and the revert' );
    is( $ev{withdraw}, 1, 'and the withdraw' );
    is( $ev{plan}, 3, 'a plan line for each plan recorded' );
    ok( $ev{read} >= 2, 'a read line for the read and the --check' );
    my ($appr) = of( approve => @l );
    is( $appr->{actor}, 'Boss', '--actor after the command' );
    my ($ref) = of( refused => @l );
    is( $ref->{code}, 'applied', 'refused: the code' );
    my ($refcmd) = grep { ( $_->{code} // '' ) eq 'applied' } @c;
    is( $refcmd->{outcome}, 'refused', 'the command line of a refusal' );
    is( $refcmd->{exit}, 1, 'with its exit status' );
    my ($usage) = grep { $_->{outcome} eq 'usage' } @c;
    is( $usage->{exit}, 2, 'a command that fails on its parameters leaves its line' );
    my ($runs_cmd) = grep { $_->{command} eq 'runs' } @c;
    is( $runs_cmd->{actor}, 'alice', 'the runs filter is not the actor' );
    my ($died) = grep { $_->{command} eq 'apply' && $_->{outcome} ne 'ok' && ( $_->{code} // '' ) ne 'applied' } @c;
    ok( $died && $died->{exit} != 0, 'a command that died leaves its line, with the exit status it returned' );
    my $all = slurp($log);
    unlike( $all, qr/ZZMARK|ACME|hello\@acme|cli-rows/, 'no row value and no parameter value in the file' );

    # env, and $USER
    local $ENV{ODOO_OOM_ACTOR} = 'From Env';
    oom( 'runs', '--conf', $conf );
    delete local $ENV{ODOO_OOM_ACTOR};
    spew( "$tmp/cli2.conf", "url = https://odoo.example\ndb = local16\nlogin = tester\napi_key_file = $key\nruns_dir = $runs\naudit_log = $log\n" );
    {
        local $ENV{USER} = 'someone';
        oom( 'runs', '--conf', "$tmp/cli2.conf" );
    }
    my @e = of( command => lines($log) );
    is_deeply( [ @{ $e[-2] }{qw(actor actor_from)} ], [ 'From Env', 'env' ], 'ODOO_OOM_ACTOR' );
    is_deeply( [ @{ $e[-1] }{qw(actor actor_from)} ], [ 'someone', 'user' ], '$USER, when nothing else names a person' );

    # required and unwritable: the command does not start
    spew( "$tmp/cli3.conf", "url = https://odoo.example\ndb = local16\nlogin = tester\napi_key_file = $key\nruns_dir = $runs\naudit_log = $tmp/nodir/a.jsonl\naudit_required = 1\n" );
    ( $out, $rc, $err ) = oom( 'run', 'test.echo', '--conf', "$tmp/cli3.conf" );
    is( $rc, 1, 'audit_required, unwritable: exit 1' );
    like( $err, qr{^oom-ops: refused/audit-unavailable: cannot open \Q$tmp\E/nodir/a\.jsonl: No such file or directory$}m, 'named by code and destination' );
    like( $err, qr/^fix: .*audit_required/m, 'with a fix' );
    unlike( $out, qr/rows/, 'and nothing ran' );
}

done_testing;
