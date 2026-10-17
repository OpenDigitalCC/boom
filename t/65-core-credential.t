use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Totp;
use Odoo::Ops::Trail;
use Odoo::Test::CredFake;

# docs/specs/cred-1.md offline: core.credential, an operation applied at once. Each action
# (change-password, totp-enable in two steps, totp-disable), each refusal in Odoo's words,
# nothing written to disk (the runs folder and the whole temporary tree are watched), nothing
# echoed (the answers, the errors, the audit, standard output and error of oom-ops), and the
# command-line form reading its secrets from standard input.

my $OLD  = $Odoo::Test::CredFake::OLD;
my $NEW  = 'New-Pw-81d4e7';
my $LOGIN = 'bob@acme.example';
my $tmp  = tempdir( CLEANUP => 1 );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }
sub lines ($path) { return () if !-e $path; return map { JSON::PP->new->decode($_) } split /\n/, slurp($path) }
sub tree ($dir) { my @f; File::Find::find( { wanted => sub { push @f, $File::Find::name if -f }, no_chdir => 1 }, $dir ); return sort @f }
sub op ( $ctx, %p ) { Odoo::Ops::Registry->new->class_for('core.credential')->new( ctx => $ctx, params => {%p} ) }

# ---- the kind of operation ---------------------------------------------------------------------------------------
{
    my $class = Odoo::Ops::Registry->new->class_for('core.credential');
    ok( $class->immediate, 'core.credential is immediate' );
    ok( !$class->writes, 'and not a write operation (it plans nothing)' );
    ok( !Odoo::Ops::Registry->new->class_for('core.whoami')->immediate, 'a read is not' );
    is_deeply( [ $class->actions ], [qw(change-password totp-disable totp-enable)], 'the actions' );
    my $nc = caught { op( undef, action => 'x' ) };
    like( "$nc", qr/needs ctx/, 'an operation needs a context' );
    my $e = caught { $class->check_params( { action => 'change-password', old => 'x' } ) };
    like( "$e", qr/unknown parameter 'old'/, 'a secret is not a parameter: --set old=... is refused' );
    $e = caught { $class->check_params( { action => 'change-password', password => 'x' } ) };
    like( "$e", qr/unknown parameter 'password'/, 'nor a password' );
    is_deeply( [ $class->secret_names( { action => 'change-password' } ) ], [qw(old new)], 'secrets: change-password' );
    is_deeply( [ $class->secret_names( { action => 'totp-enable' } ) ], [qw(password)], 'secrets: totp-enable step one' );
    is_deeply( [ $class->secret_names( { action => 'totp-enable', wizard => 3 } ) ], [qw(password code)], 'secrets: totp-enable step two' );
}

for my $series ( 16, 18, 19 ) {
    subtest "series $series" => sub {
        Odoo::Ops::Trail->reset;
        my $dir = tempdir( DIR => $tmp );
        mkdir "$dir/runs";
        my $audit = "$dir/audit.jsonl";
        my $fake  = Odoo::Test::CredFake::instance($series);
        my $cfg   = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => $LOGIN, runs_dir => "$dir/runs", audit_log => $audit, audit_level => 'transaction', actor => 'bob' );
        my $mk = sub ( $pw = $fake->{pw}{$LOGIN} ) {
            Odoo::Ops::Context->new( config => $cfg, credential => { login => $LOGIN, password => $pw }, transport => $fake->web_session, retries => [0] );
        };
        my @said;    # everything the operation answered or died with

        # -- change-password
        my $ctx = $mk->();
        my $r = op( $ctx, action => 'change-password' )->perform( old => $OLD, new => $NEW );
        push @said, JSON::PP->new->canonical->encode($r);
        is_deeply( $r, { action => 'change-password', answer => 1 }, 'change-password: Odoo\'s answer, no more' );
        is( $fake->{pw}{$LOGIN}, $NEW, 'the password is now the new one at Odoo' );
        is_deeply( [ map { $_->{service} } grep { ( $_->{method} // '' ) eq 'change_password' } lines($audit) ], ['object'], 'one change_password call in the transaction audit' );

        my $e = caught { op( $ctx, action => 'change-password' )->perform( old => $OLD, new => "$NEW-2" ) };
        push @said, "$e";
        ok( ref $e && $e->is_invalid_credential, 'a wrong old password is the credential fault' ) or diag "$e";
        is( $e->message, 'Access Denied', 'in Odoo\'s words' );
        is( $fake->{pw}{$LOGIN}, $NEW, 'and nothing changed' );

        $e = caught { op( $ctx, action => 'change-password' )->perform( old => $NEW, new => 'abc' ) };
        push @said, "$e";
        like( "$e", qr/at least 6 characters/, 'a password its policy refuses is refused in Odoo\'s words' );
        is( $fake->{pw}{$LOGIN}, $NEW, 'and nothing changed' );

        $e = caught { op( $ctx, action => 'change-password' )->perform( old => $NEW ) };
        like( "$e", qr/change-password needs the new\b/, 'a secret not given is named as missing' );
        $e = caught { op( $ctx, action => 'change-password' )->perform( old => '', new => '' ) };
        like( "$e", qr/needs the old and the new/, 'an empty one is missing too' );
        $e = caught { op( $ctx, action => 'nonsense' )->perform() };
        like( "$e", qr/no action 'nonsense'/, 'an unknown action is refused by name' );

        $e = caught { op( $ctx, action => 'change-password' )->run };
        like( "$e", qr/applied at once/, 'run (a plan or a report) is refused: there is none' );

        # -- the audit of these
        my @cred = grep { ( $_->{event} // '' ) eq 'credential' } lines($audit);
        is_deeply( [ map { "$_->{action}/$_->{outcome}" } @cred ],
            [ ('change-password/ok'), 'change-password/fault', 'change-password/fault', 'change-password/usage', 'change-password/usage', 'nonsense/usage' ],
            'the audit has one credential event per attempt, with its outcome' );
        is( $cred[0]{login}, $LOGIN, 'the login' );
        is( $cred[0]{op}, 'core.credential', 'the operation' );
        is( $cred[1]{fault_category}, 'credential', 'and the fault category of a refusal' );
        is_deeply( [ sort keys %{ $cred[0] } ], [ sort grep { exists $cred[0]{$_} } qw(ts event op outcome actor actor_from os_user login uid host pid instance db action) ], 'only the keys the event has' );

        # -- two-factor on: the secret once, then the code (a new session: Odoo asks for the password again)
        $ctx = $mk->();
        my $one = op( $ctx, action => 'totp-enable' )->perform( password => $NEW );
        ok( $one->{wizard} && length $one->{secret} && $one->{uri} =~ m{^otpauth://totp/}, 'totp-enable step one: the wizard, the secret and the URI' );
        is( $one->{step}, 'secret', 'and the step' );
        is( $fake->record( 'res.users', 40 )->{totp_enabled}, 0, 'two-factor is not on yet' );
        ( my $raw = $one->{secret} ) =~ s/\s//g;
        $e = caught { op( $mk->(), action => 'totp-enable', wizard => $one->{wizard} )->perform( password => $NEW, code => '000000' ) };
        push @said, "$e";
        like( "$e", qr/Verification failed, please double-check the 6-digit code/, 'a wrong code is Odoo\'s refusal in Odoo\'s words' );
        is( $fake->record( 'res.users', 40 )->{totp_enabled}, 0, 'two-factor is still off' );
        $e = caught { op( $mk->(), action => 'totp-enable', wizard => $one->{wizard} )->perform( password => "$NEW-no", code => Odoo::Ops::Totp->code($raw) ) };
        push @said, "$e";
        ok( $e, 'a wrong password at the identity check is refused' );
        $e = caught { op( $mk->(), action => 'totp-disable' )->perform( password => "$NEW-no" ) };
        push @said, "$e";
        ok( $e, 'totp-disable: a wrong password at the identity check is refused' );
        my $live = $mk->();    # a session opened before two-factor is on, as a person's is
        my $two = op( $live, action => 'totp-enable', wizard => $one->{wizard} )->perform( password => $NEW, code => Odoo::Ops::Totp->code($raw) );
        is_deeply( $two, { action => 'totp-enable', step => 'enabled', two_factor => 'on', verified => 1 }, 'step two: on, read back' );
        push @said, JSON::PP->new->canonical->encode($two);
        is( $fake->record( 'res.users', 40 )->{totp_enabled}, 1, 'two-factor is on at Odoo' );

        # -- two-factor off
        my $off = op( $live, action => 'totp-disable' )->perform( password => $NEW );
        is_deeply( $off, { action => 'totp-disable', two_factor => 'off', verified => 1 }, 'totp-disable: off, read back' );
        is( $fake->record( 'res.users', 40 )->{totp_enabled}, 0, 'two-factor is off at Odoo' );
        $e = caught { op( $live, action => 'totp-disable' )->perform() };
        like( "$e", qr/totp-disable needs the password/, 'and a missing one is named' );

        # -- the refusals before Odoo is asked
        my $key_ctx = Odoo::Ops::Context->new( config => $cfg, credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
        $e = caught { op( $key_ctx, action => 'totp-enable' )->perform( password => $NEW ) };
        ok( ref $e && $e->kind eq 'refused' && $e->code eq 'needs-session', 'two-factor over an API key is refused/needs-session' ) or diag "$e";
        like( $e->fix, qr/credential is password/, 'with a fix' );
        delete $fake->{fields}{'res.users'}{totp_enabled};
        $e = caught { op( $mk->(), action => 'totp-enable' )->perform( password => $NEW ) };
        ok( ref $e && $e->kind eq 'refused' && $e->code eq 'not-applicable', 'without auth_totp: refused/not-applicable' ) or diag "$e";

        # -- nothing at rest, nothing echoed
        is_deeply( [ tree("$dir/runs") ], [], 'no run folder, plan, journal or report' );
        is_deeply( [ tree($dir) ], [$audit], 'the only file written anywhere is the audit' );
        my $trail = slurp($audit);
        for my $secret ( $OLD, $NEW, "$NEW-2", "$NEW-no", $raw ) {
            unlike( $trail, qr/\Q$secret\E/, 'the audit holds no secret' );
            unlike( join( "\n", @said ), qr/\Q$secret\E/, 'no answer or error holds one' ) if $secret ne $raw;
        }
        unlike( $trail, qr/\Q$one->{uri}\E/, 'nor the URI' );
        my @len = grep { /length|len\b|chars/i } keys %{ { map { %$_ } grep { $_->{event} eq 'credential' } lines($audit) } };
        is_deeply( \@len, [], 'and no length of one' );
    };
}

# ---- the command line: the secrets on standard input, never as --set values --------------------------------------
{
    my $dir  = tempdir( DIR => $tmp );
    my $runs = "$dir/runs";
    mkdir $runs;
    my $key = "$dir/key";
    spew( $key, "k\n" );
    chmod 0600, $key;
    my $conf = "$dir/ops.conf";
    spew( $conf, "url = https://odoo.example\ndb = d\nlogin = tester\napi_key_file = $key\nruns_dir = $runs\nactor = bob\naudit_log = $dir/audit.jsonl\n" );
    local $ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::CredFake';
    local $ENV{CRED_FAKE_STATE}        = "$dir/state.json";
    local $ENV{PERL5LIB}               = join ':', 'lib', 't/lib', grep { defined } $ENV{PERL5LIB};
    my $n = 0;
    my $oom = sub (@args) {
        my $in = "$dir/in" . ++$n;
        my ( $stdin, @a ) = @args;
        spew( $in, $stdin );
        my $err = "$dir/err$n";
        my $out = qx($^X bin/oom-ops @a < $in 2>$err);
        return ( $out, $? >> 8, slurp($err) );
    };
    my ( $out, $rc, $err ) = $oom->( "$OLD\n$NEW\n", qw(run core.credential --set action=change-password --conf), $conf );
    is( $rc, 0, 'oom-ops run core.credential change-password: exit 0' ) or diag $err;
    is_deeply( JSON::PP->new->decode($out), { action => 'change-password', answer => 1 }, 'it prints what is now true' );
    is( JSON::PP->new->decode( slurp("$dir/state.json") )->{pw}, $NEW, 'Odoo has the new password' );
    for my $s ( $OLD, $NEW ) { unlike( $out . $err, qr/\Q$s\E/, 'neither password is printed' ) }
    is_deeply( [ tree($runs) ], [], 'no run folder' );
    my $audit = slurp("$dir/audit.jsonl");
    for my $s ( $OLD, $NEW ) { unlike( $audit, qr/\Q$s\E/, 'neither is in the audit' ) }
    my @ev = grep { $_->{event} eq 'credential' } map { JSON::PP->new->decode($_) } split /\n/, $audit;
    is( scalar @ev, 1, 'the audit has the credential event' );
    is_deeply( [ @{ $ev[0] }{qw(action outcome login)} ], [ 'change-password', 'ok', $LOGIN ], 'its action, outcome and login' );
    my ($cmd) = grep { $_->{event} eq 'command' } map { JSON::PP->new->decode($_) } split /\n/, $audit;
    is_deeply( $cmd->{params}, ['action'], 'the command line names the parameters, not their values' );

    ( $out, $rc, $err ) = $oom->( "wrong-old-pw\n$NEW\n", qw(run core.credential --set action=change-password --conf), $conf );
    is( $rc, 1, 'a wrong old password: exit 1' );
    like( $err, qr/Access Denied/, 'in Odoo\'s words' );
    unlike( $out . $err, qr/wrong-old-pw|\Q$NEW\E/, 'no secret echoed' );
    ( $out, $rc, $err ) = $oom->( "$OLD\n", qw(run core.credential --set action=change-password --conf), $conf );
    isnt( $rc, 0, 'a missing line on standard input is refused' );
    like( $err, qr/the new is missing from standard input/, 'by name' );
    ( $out, $rc, $err ) = $oom->( "$OLD\n$NEW\n", qw(run core.credential --set action=change-password --set old=x --conf), $conf );
    isnt( $rc, 0, 'a secret as --set is refused' );
    like( $err, qr/unknown parameter 'old'/, 'by name' );
    unlike( $err, qr/\bx\b.*=|\Q$OLD\E/, 'without the value' );
    ( $out, $rc, $err ) = $oom->( "$OLD\n$NEW\n", qw(run core.credential --set action=change-password --check --conf), $conf );
    isnt( $rc, 0, '--check has nothing to plan' );
    like( $err, qr/applied at once/, 'and says so' );
    ( $out, $rc, $err ) = $oom->( "$OLD\n", qw(run core.credential --set action=totp-disable --conf), $conf );
    is( $rc, 0, 'totp-disable by standard input' ) or diag $err;
    is( JSON::PP->new->decode($out)->{two_factor}, 'off', 'off' );

    ( $out, $rc, $err ) = $oom->( '', qw(list) );
    like( $out, qr/^core\.credential\s+now\s/m, 'oom-ops list marks it now, not read or write' );
    ( $out, $rc, $err ) = $oom->( '', qw(describe core.credential) );
    my $d = JSON::PP->new->decode($out);
    is_deeply( [ $d->{immediate}, $d->{writes} ], [ 1, 0 ], 'describe says immediate' );
    ok( !exists $d->{buckets} && !exists $d->{fields}, 'and has no buckets or fields' );
    is_deeply( [ sort keys %{ $d->{params} } ], [qw(action wizard)], 'the parameters hold no secret' );
}

done_testing;
