use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Tools::Accounts;
use Odoo::Ops::KeyCost;
use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Test::AccountsFixture qw(make_instance ctx_for);

# oom-accounts' library over the strict fake: the file is checked, provision
# runs its two stages as approved core.user plans, a re-run is quiet, probe
# proves each account from the consumer's side and exits 1 on a mismatch,
# rotate swaps files and revokes the old key, handover names files and never a
# value. Secrets are searched for in everything printed, planned and journalled.

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub first_line ($path) { my $t = slurp($path); $t =~ s/\n.*//s; $t }
sub mode ($path) { sprintf '%04o', ( stat $path )[2] & 07777 }

my $spec_hash = sub ($dir) {
    return {
        secrets_dir => "$dir/secrets",
        accounts    => [
            { login => 'conn@oom.example', name => 'Connection', groups => ['sales_team.group_sale_salesman'], password => 'generate',
              api_key => { name => 'conn key', duration => 90 } },
            { login => 'person@oom.example', name => 'Person', groups => ['sales_team.group_sale_salesman'], password => 'generate' },
            { login => 'totp@oom.example', name => 'Two-factor', groups => ['sales_team.group_sale_salesman'], password => 'generate', two_factor => 'on' },
            { login => 'gone@oom.example', name => 'Archived', password => 'generate', active => JSON::PP::false },
        ],
    };
};

# --- the file ------------------------------------------------------------------------------
{
    my $tmp = tempdir( CLEANUP => 1 );
    my $ok = Odoo::Tools::Accounts->check_spec( $spec_hash->($tmp) );
    is_deeply( [ map { $_->{login} } @{ $ok->{accounts} } ], [qw(conn@oom.example person@oom.example totp@oom.example gone@oom.example)], 'a good file' );
    is( $ok->{accounts}[2]{two_factor}, 1, 'two_factor on is 1' );
    is( $ok->{accounts}[3]{active}, 0, 'active false is 0' );
    is_deeply( $ok->{models}, [qw(product.product sale.order sale.order.line res.partner)], 'the default models' );

    my $bad = sub ($why, $mut) {
        my $s = $spec_hash->($tmp);
        $mut->($s);
        my $e = caught { Odoo::Tools::Accounts->check_spec($s) };
        ok( ref $e && $e->kind eq 'config', "refused: $why" ) or diag $e;
        return "$e";
    };
    like( $bad->( 'no secrets_dir', sub { delete $_[0]{secrets_dir} } ), qr/secrets_dir is required/, 'names secrets_dir' );
    like( $bad->( 'no name', sub { delete $_[0]{accounts}[0]{name} } ), qr/conn\@oom.example: name is required/, 'names the account' );
    like( $bad->( 'a login twice', sub { $_[0]{accounts}[1]{login} = 'conn@oom.example' } ), qr/appears twice/, 'twice' );
    like( $bad->( 'a bad password setting', sub { $_[0]{accounts}[1]{password} = 'secret123' } ), qr/generate, keep or file/, 'password setting' );
    like( $bad->( 'a key without a password', sub { delete $_[0]{accounts}[0]{password} } ), qr/api_key needs a password/, 'key needs password' );
    like( $bad->( 'two-factor without a password', sub { delete $_[0]{accounts}[2]{password} } ), qr/two_factor on needs a password/, 'totp needs password' );
    like( $bad->( 'two_factor maybe', sub { $_[0]{accounts}[2]{two_factor} = 'maybe' } ), qr/two_factor is on or off/, 'on or off' );
    like( $bad->( 'archived with a key', sub { $_[0]{accounts}[0]{active} = JSON::PP::false } ), qr/inactive account cannot sign in/, 'archived key' );
    like( $bad->( 'expiration not a date', sub { $_[0]{accounts}[0]{api_key} = { name => 'k', expiration => 'soon' } } ), qr/expiration is a date \(YYYY-MM-DD\) or none/, 'expiration is a date or none' );
    like( $bad->( 'duration and expiration', sub { $_[0]{accounts}[0]{api_key} = { name => 'k', duration => 7, expiration => 'none' } } ), qr/duration or expiration, not both/, 'not both' );
    is( Odoo::Tools::Accounts->check_spec( do { my $y = $spec_hash->($tmp); $y->{accounts}[0]{api_key} = { name => 'k', expiration => '2999-01-31' }; $y } )->{accounts}[0]{api_key}{expiration}, '2999-01-31', 'a date is kept' );
    like( $bad->( 'a kind', sub { $_[0]{accounts}[0]{kind} = 'robot' } ), qr/internal or portal/, 'kind' );

    mkdir "$tmp/loose", 0755;
    chmod 0755, "$tmp/loose";
    my $s = $spec_hash->($tmp);
    $s->{secrets_dir} = "$tmp/loose";
    my $e = caught { Odoo::Tools::Accounts->new( spec => Odoo::Tools::Accounts->check_spec($s), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l' ) ) };
    like( "$e", qr/mode 0755; it must deny group and other/, 'a loose secrets_dir is refused' );
    $e = caught { Odoo::Tools::Accounts->load_file("$tmp/nope.yaml") };
    like( "$e", qr/does not exist/, 'a missing file is named' );
    open my $yf, '>', "$tmp/a.yaml" or die;
    print {$yf} "secrets_dir: $tmp/sy\nmodels: [res.partner]\naccounts:\n  - login: a\@oom.example\n    name: A\n    password: generate\n    two_factor: on\n    active: false\n";
    close $yf;
    like( "" . caught { Odoo::Tools::Accounts->load_file("$tmp/a.yaml") }, qr/inactive account/, 'YAML read from a file; on/false parsed' );
}

# --- provision, probe, rotate, handover, list on each series --------------------------------------
for my $series ( 16, 18, 19 ) {
    subtest "series $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $runs = "$tmp/runs";
        my $fake = make_instance($series);
        my $spec = Odoo::Tools::Accounts->check_spec( $spec_hash->($tmp) );
        my $dir  = $spec->{secrets_dir};
        my ( $out, $err ) = ( '', '' );
        my $new = sub (%o) {
            $out = $err = '';
            open my $oh, '>', \$out or die;
            open my $eh, '>', \$err or die;
            return Odoo::Tools::Accounts->new(
                spec => Odoo::Tools::Accounts->check_spec( $spec_hash->($tmp) ), config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester' ),
                context => sub { ctx_for( $fake, $runs ) }, out => $oh, err => $eh,
                client_for => sub ( $login, $kf ) {
                    Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, api_key_file => $kf, transport => $fake, retries => [0] ) },
                now => sub { 1_800_000_000 }, %o );
        };
        my $secret_values = sub { map { first_line($_) } grep { -f && !/\.json\z/ } glob("$dir/*") };
        my $nothing_secret = sub ($what) {
            my @v = $secret_values->();
            my $all = $out . $err . join( '', map { slurp($_) } glob("$runs/*/*") );
            ok( scalar(@v) && !grep( { index( $all, $_ ) >= 0 } @v ), "$what: no secret value in output, plans, journals or audit" );
        };

        # provision: two stages
        is( $new->( yes => 1 )->provision, 0, 'provision exits 0' ) or diag "$out\n$err";
        like( $out, qr/stage 1 \(create users\): create 4/, 'stage 1 created four users' );
        like( $out, qr/stage 2 \(secure and set up\): .*api-key 1.*deactivate 1.*password 4.*totp 1/, 'stage 2 buckets' ) or diag $out;
        my %u = map { $_->{login} => $_ } map { $fake->record( 'res.users', $_ ) } @{ $fake->all_ids('res.users') };
        my $g = $series >= 19 ? 'group_ids' : 'groups_id';
        ok( ( grep { $_ == 13 } @{ $u{'person@oom.example'}{$g} } ), 'the group was given' );
        is( $u{'gone@oom.example'}{active}, 0, 'the archived account is archived' );
        is( $u{'totp@oom.example'}{totp_enabled}, 1, 'two-factor is on for the two-factor account' );
        ok( !$u{'person@oom.example'}{totp_enabled}, 'and off for the others' );
        for my $l (qw(conn person totp gone)) {
            my $f = "$dir/$l\@oom.example.password";
            is( mode($f), '0600', "$l password file is 0600" );
            is( $fake->password_of("$l\@oom.example"), first_line($f), "$l password in Odoo is the file's" );
        }
        is( mode("$dir/conn\@oom.example.key"), '0600', 'the key file is 0600' );
        is( mode($dir), '0700', 'secrets_dir is 0700' );
        my $key = first_line("$dir/conn\@oom.example.key");
        ok( $fake->{keys}{'conn@oom.example'}{$key}, 'the key is one Odoo minted' );
        my $rows = $fake->{data}{'res.users.apikeys'};
        is( scalar( keys %$rows ), 1, 'one key row' );
        is( ( values %$rows )[0]{name}, 'conn key', 'named as the file says' );
        $nothing_secret->('provision');

        # the registry: both stages approved by the actor, then applied
        require Odoo::Ops::Runs;
        my @recs = Odoo::Ops::Runs->new( dir => $runs )->list;
        is( scalar(@recs), 2, 'two runs in the registry' );
        is_deeply( [ sort map { $_->{state} } @recs ], [ 'applied', 'applied' ], 'both applied' );
        ok( !grep( { !$_->{approval} } @recs ), 'both carry an approval' );

        # a re-run is quiet
        is( $new->( yes => 1 )->provision, 0, 're-run exits 0' );
        like( $out, qr/stage 1 .*nothing to do/, 're-run: stage 1 has nothing to do' );
        like( $out, qr/stage 2 .*unchanged \d+\n\s+nothing to do/, 're-run: stage 2 is all unchanged' ) or diag $out;
        unlike( $out, qr/applied:/, 're-run: nothing applied' );
        is( scalar( Odoo::Ops::Runs->new( dir => $runs )->list ), 2, 're-run: no new run' );

        # probe
        is( $new->()->probe, 0, 'probe exits 0 when every account behaves as the file says' ) or diag $out;
        like( $out, qr/conn\@oom\.example\n\s+key: connects as uid \d+; administrator no/, 'the key connects, not an administrator' );
        like( $out, qr/product\.product\s+read allowed create refused write refused unlink refused/, 'rights on product.product' );
        like( $out, qr/sale\.order\.line\s+read allowed create allowed write allowed unlink allowed/, 'rights on the order line' );
        like( $out, qr/totp\@oom\.example\n\s+sign-in: refused \(second_factor\) - the password was accepted/, 'the two-factor account is told as second_factor' );
        like( $out, qr/gone\@oom\.example\n\s+sign-in: refused \(credential\)/, 'the archived account as credential' );
        like( $out, qr/person\@oom\.example\n\s+sign-in: signed in as uid \d+, 1 group\(s\)/, 'the person signs in; groups counted' );
        like( $out, qr/key expiry: ${\ ($series >= 18 ? '2027-01-11 00:00:00' : 'never')}/, 'the key expiry' );
        like( $out, qr/key cost: ok, no password hash is paid; two checks took/, 'a key that checks as fast as a call pays no hash' );
        {
            # perf-52: a login whose key check costs a second over the floor is a warning, not a mismatch
            my ( $t, $n ) = ( 0, 0 );
            local $Odoo::Ops::KeyCost::NOW = sub { my $i = $n++; $t += ( $i % 2 ) ? ( $i == 1 ? 0.1 : 1.2 ) : 10; return $t };
            is( $new->()->probe, 0, 'probe still exits 0 when a key login pays the hash' ) or diag $out;
            like( $out, qr/key cost: WARNING key login with a password: about 1 s per cold check \(perf-52\)/, 'and warns, with the figures' );
            like( slurp("$dir/probe.last.json"), qr/"warning"\s*:\s*"key login with a password/, 'and keeps the warning' );
            $new->()->probe;    # the next lines read the plain probe again
        }
        ok( -e "$dir/probe.last.json" && mode("$dir/probe.last.json") eq '0600', 'the probe is kept, 0600' );
        $nothing_secret->('probe');
        unlike( slurp("$dir/probe.last.json"), qr/@{[ quotemeta $key ]}/, 'and holds no key' );

        # probe: mismatches exit 1
        $u{'totp@oom.example'}{totp_enabled} = 0;
        is( $new->()->probe, 1, 'probe exits 1 when a two-factor account can sign in' );
        like( $out, qr/MISMATCH: two-factor is off and the file says on/, 'and says so' );
        like( $out, qr/MISMATCH: two-factor is on and a password signs in/, 'and that it signs in' );
        $u{'totp@oom.example'}{totp_enabled} = 1;
        $u{'gone@oom.example'}{active} = 1;
        is( $new->()->probe, 1, 'probe exits 1 when an archived account is active' );
        like( $out, qr/MISMATCH: is active and the file says archived/, 'named' );
        $u{'gone@oom.example'}{active} = 0;
        $fake->{pw}{'person@oom.example'} = 'someone changed it';
        is( $new->()->probe, 1, 'probe exits 1 when a password account cannot sign in' );
        like( $out, qr/MISMATCH: the password does not sign in/, 'named' );
        $fake->{pw}{'person@oom.example'} = first_line("$dir/person\@oom.example.password");
        is( $new->()->probe, 0, 'probe is clean again' );

        # list
        $fake->insert( 'res.users', { login => 'stranger@oom.example', name => 'S', share => 0 } );
        is( $new->()->list, 0, 'list exits 0' );
        like( $out, qr/conn\@oom\.example\s+present\s+active yes\s+two-factor off\s+keys: conn key expires/, 'list: present, active, keys' );
        like( $out, qr/totp\@oom\.example\s+present\s+active yes\s+two-factor on/, 'list: two-factor' );
        like( $out, qr/stranger\@oom\.example\s+extra/, 'list: extra in the same domain' );
        unlike( $out, qr/tester/, 'list: other domains are not named' );

        # rotate the password: new file, old kept as .previous
        my $old_pw = first_line("$dir/conn\@oom.example.password");
        is( $new->( yes => 1 )->rotate( login => 'conn@oom.example', password => 1 ), 0, 'rotate password exits 0' ) or diag "$out\n$err";
        my $new_pw = first_line("$dir/conn\@oom.example.password");
        isnt( $new_pw, $old_pw, 'the password file has a new password' );
        is( first_line("$dir/conn\@oom.example.password.previous"), $old_pw, 'the old one is kept as .previous' );
        is( $fake->password_of('conn@oom.example'), $new_pw, 'Odoo has the new password' );
        is( mode("$dir/conn\@oom.example.password"), '0600', 'new password file 0600' );
        ok( !-e "$dir/conn\@oom.example.password.new", 'no .new left' );

        # rotate the key: a new key, the old one revoked
        my $old_key = first_line("$dir/conn\@oom.example.key");
        is( $new->( yes => 1 )->rotate( login => 'conn@oom.example', api_key => 1 ), 0, 'rotate key exits 0' ) or diag "$out\n$err";
        my $new_key = first_line("$dir/conn\@oom.example.key");
        isnt( $new_key, $old_key, 'a new key' );
        is( first_line("$dir/conn\@oom.example.key.previous"), $old_key, 'the old key file is .previous' );
        ok( $fake->{keys}{'conn@oom.example'}{$new_key}, 'the new key is live' );
        ok( !$fake->{keys}{'conn@oom.example'}{$old_key}, 'the old key is revoked' );
        is( scalar( keys %{ $fake->{data}{'res.users.apikeys'} } ), 1, 'one key row left' );
        like( $out, qr/revoke the older keys of conn\@oom.example: api-key-revoke 1/, 'the revoke was a plan' );
        $nothing_secret->('rotate');
        is( $new->( yes => 1 )->rotate( login => 'conn@oom.example', forget => 1 ), 0, 'forget exits 0' );
        ok( !-e "$dir/conn\@oom.example.key.previous" && !-e "$dir/conn\@oom.example.password.previous", '--forget removed the .previous files' );
        is( $new->()->probe, 0, 'probe after rotation is clean' );

        # rotate refusals
        like( "" . caught { $new->( yes => 1 )->rotate( login => 'person@oom.example', api_key => 1 ) }, qr/has no api_key in the file/, 'a key for an account without one' );
        like( "" . caught { $new->( yes => 1 )->rotate( login => 'ghost@oom.example', password => 1 ) }, qr/not in the accounts file/, 'an unknown account' );
        like( "" . caught { $new->( yes => 1 )->rotate( login => 'person@oom.example' ) }, qr/--password, --api-key or both/, 'nothing asked' );

        # handover
        is( $new->()->handover( for => 'lazysite', out => "$tmp/handover.md" ), 0, 'handover exits 0' );
        my $h = slurp("$tmp/handover.md");
        like( $h, qr/^title: "Accounts for lazysite"/m, 'the sheet is house markdown' );
        like( $h, qr/`conn\@oom\.example` \| internal \| password: signs in; key: connects, not an administrator/, 'rights from the probe' );
        like( $h, qr/`totp\@oom\.example` \| internal, two-factor on \| password: refused \(second_factor\)/, 'two-factor named' );
        like( $h, qr/\Q$dir\E\/conn\@oom\.example\.key/, 'the key file path is named' );
        my @v = $secret_values->();
        ok( !grep( { index( $h, $_ ) >= 0 } @v ), 'the sheet holds no secret value' );
    };
}

# --- declined: nothing is written -------------------------------------------------------------------------
{
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance(16);
    my $out  = '';
    open my $oh, '>', \$out or die;
    my $asked;
    my $acc = Odoo::Tools::Accounts->new(
        spec => Odoo::Tools::Accounts->check_spec( $spec_hash->($tmp) ), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'tester' ),
        context => sub { ctx_for( $fake, "$tmp/runs" ) }, out => $oh, confirm => sub { $asked = shift; 0 } );
    is( $acc->provision, 1, 'declined: exit 1' );
    like( $asked, qr/^Apply stage 1 \(create users\) \(4 changes\)\?/, 'the question names the stage and count' );
    like( $out, qr/not confirmed; nothing was written/, 'said' );
    is( scalar( @{ $fake->all_ids('res.users') } ), 1, 'only the administrator exists' );
    my $quiet = Odoo::Tools::Accounts->new(
        spec => Odoo::Tools::Accounts->check_spec( $spec_hash->($tmp) ), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'tester' ),
        context => sub { ctx_for( $fake, "$tmp/runs" ) }, out => $oh );
    is( $quiet->provision, 1, 'no yes and no confirm on a non-terminal: declined' );
}

# --- the gate stays on; keep; file: --------------------------------------------------------------------------
{
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance(16);
    my ( $out, $err ) = ( '', '' );
    open my $oh, '>', \$out or die;
    open my $eh, '>', \$err or die;
    my $s = $spec_hash->($tmp);
    $s->{accounts} = [
        { login => 'k@oom.example', name => 'Keeper', password => 'keep' },
        { login => 'f@oom.example', name => 'From file', password => "file:$tmp/given.pw" },
    ];
    open my $pf, '>', "$tmp/given.pw" or die;
    print {$pf} "given-pw\n";
    close $pf;
    chmod 0600, "$tmp/given.pw";
    my $acc = Odoo::Tools::Accounts->new( spec => Odoo::Tools::Accounts->check_spec($s), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'tester' ),
        context => sub { ctx_for( $fake, "$tmp/runs" ) }, out => $oh, err => $eh, yes => 1 );
    is( $acc->provision, 1, 'keep with no file: a warning and exit 1' );
    like( $err, qr/k\@oom\.example: password: keep, and .* does not exist; the password is left alone/, 'warned' );
    is( $fake->password_of('f@oom.example'), 'given-pw', 'file: password set from the named file' );
    ok( !defined $fake->password_of('k@oom.example'), 'keep with no file sets nothing' );
    # the approval gate: the config says required, so an apply without the approval is refused
    require Odoo::Ops::Runner;
    require Odoo::Ops::Core::User;
    my $ctx  = ctx_for( $fake, "$tmp/runs2" );
    my $plan = Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => [ { action => 'deactivate', login => 'f@oom.example' } ] } )->run;
    my $e = caught { Odoo::Ops::Runner->apply( $ctx, $plan, dir => $ctx->run_dir('core.user') ) };
    ok( ref $e && $e->kind eq 'refused' && $e->code eq 'unapproved', 'the fixture config is gated: an unapproved apply is refused' );
}

# --- roles: stage 0, probe against the table, upgrade, handover, list -------------------------------------
my $role_text = <<'YAML';
role: lazysite-connection
name: lazysite connection
implied: [base.group_user]
access:
  - { model: product.product, read: true }
  - { model: sale.order, read: true, create: true, write: true }
  - { model: sale.order.line, read: true, create: true, write: true, unlink: true }
  - { model: res.partner, read: true }
rules:
  - label: own-draft-quotations
    model: sale.order
    domain: "[('create_uid', '=', user.id), ('state', 'in', ['draft', 'sent'])]"
    read: true
    write: true
    create: true
    unlink: false
YAML
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }

{
    my $tmp = tempdir( CLEANUP => 1 );
    my $s = sub (%o) { return { secrets_dir => "$tmp/secrets", roles => ["$tmp/roles"], accounts => [
        { login => 'rconn@oom.example', name => 'Role connection', role => 'lazysite-connection', password => 'generate', api_key => { name => 'r key', duration => 90 } },
        { login => 'rperson@oom.example', name => 'Role person', role => 'lazysite-connection', password => 'generate' },
        { login => 'plain@oom.example', name => 'No role', password => 'generate' }, ], %o } };
    mkdir "$tmp/roles";
    spew( "$tmp/roles/lazysite-connection.yaml", $role_text );
    my $ok = Odoo::Tools::Accounts->check_spec( $s->(), 'x' );
    is_deeply( [ map { $_->{role} } @{ $ok->{roles} } ], ['lazysite-connection'], 'the file lists a role' );
    is( $ok->{accounts}[0]{role}, 'lazysite-connection', 'an account names its role' );
    my $bad = sub ($why, $mut, $re) {
        my $y = $s->();
        $mut->($y);
        my $e = caught { Odoo::Tools::Accounts->check_spec( $y, 'x' ) };
        ok( ref $e && $e->kind eq 'config' && "$e" =~ $re, "refused: $why" ) or diag "$e";
    };
    $bad->( 'an unknown role', sub { $_[0]{accounts}[0]{role} = 'nope' }, qr/rconn\@oom\.example: role 'nope' is not in the roles the file lists \(lazysite-connection\)/ );
    $bad->( 'a role on a portal user', sub { $_[0]{accounts}[0]{kind} = 'portal'; delete $_[0]{accounts}[0]{api_key} }, qr/role is for internal users/ );
    $bad->( 'a missing roles path', sub { $_[0]{roles} = ["$tmp/gone"] }, qr/gone does not exist/ );
    $bad->( 'a role with no file listed', sub { delete $_[0]{roles} }, qr/role 'lazysite-connection' is not in the roles the file lists \(it lists none\)/ );
    # relative paths resolve beside the accounts file
    spew( "$tmp/acc.yaml", "secrets_dir: $tmp/secrets2\nroles: [roles]\naccounts:\n  - login: a\@oom.example\n    name: A\n    role: lazysite-connection\n    password: generate\n" );
    is( Odoo::Tools::Accounts->load_file("$tmp/acc.yaml")->{accounts}[0]{role}, 'lazysite-connection', 'a relative roles path is read beside the accounts file' );

    for my $series ( 16, 18, 19 ) {
        subtest "roles on series $series" => sub {
            my $runs = "$tmp/runs$series";
            my $fake = make_instance($series);
            my $dir  = "$tmp/secrets";
            spew( "$tmp/roles/lazysite-connection.yaml", $role_text );
            system( 'rm', '-rf', $dir );
            my ( $out, $err ) = ( '', '' );
            my $new = sub (%o) {
                $out = $err = '';
                open my $oh, '>', \$out or die;
                open my $eh, '>', \$err or die;
                return Odoo::Tools::Accounts->new(
                    spec => Odoo::Tools::Accounts->check_spec( $s->(), 'x' ), config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester' ),
                    context => sub { ctx_for( $fake, $runs ) }, out => $oh, err => $eh,
                    client_for => sub ( $login, $kf ) {
                        Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => $login, api_key_file => $kf, transport => $fake, retries => [0] ) },
                    now => sub { 1_800_000_000 }, %o );
            };
            my $g = $series >= 19 ? 'group_ids' : 'groups_id';

            is( $new->( yes => 1 )->provision, 0, 'provision exits 0' ) or diag "$out\n$err";
            like( $out, qr/stage 0 \(roles\): .*access-create 4.*role-create 1.*rule-create 1/, 'stage 0 brings the role' ) or diag $out;
            like( $out, qr/stage 1 \(create users\): create 3/, 'stage 1 follows' );
            my ($grp) = grep { ( $_->{name} // '' ) eq 'lazysite connection' } map { $fake->record( 'res.groups', $_ ) } @{ $fake->all_ids('res.groups') };
            ok( $grp, 'the role group exists' );
            my %us = map { $_->{login} => $_ } map { $fake->record( 'res.users', $_ ) } @{ $fake->all_ids('res.users') };
            ok( ( grep { $_ == $grp->{id} } @{ $us{'rconn@oom.example'}{$g} } ), 'the connection user holds the role group' );
            ok( ( grep { $_ == $grp->{id} } @{ $us{'rperson@oom.example'}{$g} } ), 'and so does the person' );
            ok( !( grep { $_ == $grp->{id} } @{ $us{'plain@oom.example'}{$g} // [] } ), 'the account with no role does not' );
            is( scalar( grep { $_->{name} =~ /\A(?:access|rule|role)_/ && $_->{module} eq '__oom__' } map { $fake->record( 'ir.model.data', $_ ) } @{ $fake->all_ids('ir.model.data') } ), 6, 'six xml ids for the group, the rows and the rule' );
            is( scalar( () = Odoo::Ops::Runs->new( dir => $runs )->list ), 3, 'three runs: roles, create, set up' );

            # a re-run and an upgrade of an unchanged file are quiet
            is( $new->( yes => 1 )->provision, 0, 're-run exits 0' );
            like( $out, qr/stage 0 \(roles\): unchanged 6\n\s+nothing to do/, 're-run: stage 0 unchanged throughout' ) or diag $out;
            is( $new->( yes => 1 )->upgrade, 0, 'upgrade exits 0' );
            like( $out, qr/stage 0 \(roles\): unchanged 6\n\s+nothing to do/, 'upgrade: the same file is quiet' );
            unlike( $out, qr/applied:/, 'upgrade: nothing applied' );
            is( scalar( () = Odoo::Ops::Runs->new( dir => $runs )->list ), 3, 'no new run' );

            # probe: the table is the expectation
            is( $new->()->probe, 0, 'probe exits 0' ) or diag $out;
            like( $out, qr/rconn\@oom\.example\n\s+key: connects as uid \d+; administrator no/, 'the connection by key' );
            like( $out, qr/product\.product\s+read allowed create refused write refused unlink refused/, 'products: read only' );
            like( $out, qr/sale\.order\.line\s+read allowed create allowed write allowed unlink allowed/, 'lines: all four' );
            like( $out, qr/res\.users\s+read refused create refused write refused unlink refused/, 'a canary model refuses create' );
            like( $out, qr/rperson\@oom\.example\n\s+sign-in: signed in as uid \d+.*\n(?:.*\n)*?\s+product\.product\s+read allowed create refused/, 'the person is proved over its own session' );
            unlike( $out, qr/MISMATCH/, 'nothing disagrees' );

            # someone widens a right in Odoo: the probe says which
            my ($acc) = grep { ( $_->{name} // '' ) eq 'oom:lazysite-connection:product.product' } map { $fake->record( 'ir.model.access', $_ ) } @{ $fake->all_ids('ir.model.access') };
            $acc->{perm_create} = JSON::PP::true;
            is( $new->()->probe, 1, 'probe exits 1 when Odoo grants more than the file' );
            like( $out, qr/MISMATCH: product\.product create is allowed and role 'lazysite-connection' says refused/, 'and names the model, the operation and the role' );
            $acc->{perm_create} = JSON::PP::false;
            my ($lines) = grep { ( $_->{name} // '' ) eq 'oom:lazysite-connection:sale.order.line' } map { $fake->record( 'ir.model.access', $_ ) } @{ $fake->all_ids('ir.model.access') };
            $lines->{perm_unlink} = JSON::PP::false;
            is( $new->()->probe, 1, 'probe exits 1 when Odoo grants less than the file' );
            like( $out, qr/MISMATCH: sale\.order\.line unlink is refused and role 'lazysite-connection' says allowed/, 'named' );
            $lines->{perm_unlink} = JSON::PP::true;
            is( $new->()->probe, 0, 'probe is clean again' );

            # the file changes: res.partner dropped, a rule added: upgrade applies it, quietly after
            my $v2 = $role_text =~ s/  - \{ model: res\.partner, read: true \}\n//r;
            $v2 .= "  - label: lines\n    model: sale.order.line\n    domain: \"[('order_id.create_uid', '=', user.id)]\"\n";
            spew( "$tmp/roles/lazysite-connection.yaml", $v2 );
            is( $new->( yes => 1 )->upgrade, 0, 'upgrade after the file changed exits 0' ) or diag "$out\n$err";
            like( $out, qr/stage 0 \(roles\): .*access-remove 1.*rule-create 1/, 'stage 0: the dropped row is removed, the new rule made' ) or diag $out;
            like( $out, qr/stage 1 .*nothing to do/, 'users: nothing to do' );
            ok( !grep( { ( $_->{name} // '' ) eq 'oom:lazysite-connection:res.partner' } map { $fake->record( 'ir.model.access', $_ ) } @{ $fake->all_ids('ir.model.access') } ), 'res.partner access is gone from Odoo' );
            is( $new->()->probe, 0, 'probe agrees with the new file' ) or diag $out;
            unlike( $out, qr/MISMATCH/, 'no mismatch' );
            is( $new->( yes => 1 )->upgrade, 0, 'and a second upgrade' );
            like( $out, qr/stage 0 \(roles\): unchanged 6\n\s+nothing to do/, 'is quiet' ) or diag $out;

            # list: the role as Odoo holds it, and an orphan
            $fake->insert( 'ir.model.data', { module => '__oom__', name => 'access_gone_somewhere', model => 'ir.model.access', res_id => 999 } );
            is( $new->()->list, 0, 'list exits 0' );
            like( $out, qr/role lazysite-connection\s+group \d+ "lazysite connection" implies Internal User/, 'list: the group and what it implies' );
            like( $out, qr/access sale\.order\.line\s+RCWU/, 'list: an access row as Odoo holds it' );
            like( $out, qr/access product\.product\s+R---/, 'list: read only' );
            like( $out, qr/rule\s+oom:lazysite-connection:own-draft-quotations .*RCW-\s+\[\('create_uid'/, 'list: a rule with its domain' );
            like( $out, qr/orphan access_gone_somewhere \(ir\.model\.access 999\)/, 'list: an xml id no file names is an orphan' );
            unlike( $out, qr/orphan role_|orphan category_external/, 'and the ones the files name are not' );

            # handover: the role's table is the rights summary
            is( $new->()->handover( for => 'lazysite', out => "$tmp/handover$series.md" ), 0, 'handover exits 0' );
            open my $hf, '<', "$tmp/handover$series.md" or die;
            my $h = do { local $/; <$hf> };
            like( $h, qr/^# Role lazysite-connection$/m, 'the sheet has the role' );
            like( $h, qr/`sale\.order\.line` \| yes \| yes \| yes \| yes/, 'its access table' );
            like( $h, qr/`product\.product` \| yes \| - \| - \| -/, 'read only rows' );
            like( $h, qr/`own-draft-quotations` \| `sale\.order` \| `\[\('create_uid', '=', user\.id\)[^`]*` \| read, create, write/, 'its rules' );
            like( $h, qr/`rconn\@oom\.example` \| internal, role lazysite-connection \|/, 'the account names its role' );
            my @v = map { first_line($_) } grep { -f && !/\.json\z/ } glob("$dir/*");
            ok( !grep( { index( $h, $_ ) >= 0 } @v ), 'the sheet holds no secret value' );
        };
    }
}

# --- take-reset: a password-reset link becomes a password file and a config ----------------------------
{
    my $tmp  = tempdir( CLEANUP => 1 );
    my $fake = make_instance(16);
    $fake->insert( 'res.users', { id => 30, login => 'auto@oom.example', name => 'Automation', email => 'auto@oom.example', partner_id => 8, share => 0 } );
    my $n = 0;
    my $link = sub ($tok, %o) { "https://odoo.example/web/reset_password?db=" . ( $o{db} // 'd' ) . "&token=$tok" };
    my ( $out, $err ) = ( '', '' );
    my @doctor;
    my $take = sub (%o) {
        $out = $err = '';
        open my $oh, '>', \$out or die;
        open my $eh, '>', \$err or die;
        return Odoo::Tools::Accounts->take_reset( out => $oh, err => $eh, yes => 1, now => sub { 1792000000 },
            context => sub ($cfg) { Odoo::Ops::Context->new( config => $cfg, credential => { login => 'take-reset', api_key => 'none' }, transport => $fake, retries => [0] ) },
            doctor  => sub ($conf) { push @doctor, $conf; return { summary => { text => 'all ok', exit => 0 }, checks => [], series => 16, uid => 30 } },
            %o );
    };
    my $token = sub ($t) { $fake->add_reset_token( $t, login => 'auto@oom.example', name => 'Automation', db => 'd'); $t };
    my $nothing = sub ($what, $tok, $pwfile) {
        my $pw = defined $pwfile && -f $pwfile ? first_line($pwfile) : undef;
        my $all = $out . $err;
        ok( index( $all, $tok ) < 0, "$what: the token is not printed in full" );
        ok( !defined $pw || index( $all, $pw ) < 0, "$what: the password is not printed" );
    };

    # a link alone: no config, no accounts file
    my $t1 = $token->('TakeResetTokenOne-1111');
    my $pf = "$tmp/auto.password";
    is( $take->( link => $link->($t1), password_file => $pf ), 0, 'take-reset with a link alone exits 0' ) or diag "$out\n$err";
    like( $out, qr/^take-reset: https:\/\/odoo\.example database d, token TakeRe\.\.\.$/m, 'it says what it was given, the token as a prefix' );
    like( $out, qr/form: login auto\@oom\.example, name Automation, database d, Odoo 16/, 'it prints what the form says' );
    like( $out, qr/== take-reset: reset-take 1/, 'the plan is shown' );
    like( $out, qr/applied: done 1.*verified 1, not verified 0/, 'applied and proved' );
    like( $out, qr/^      url = https:\/\/odoo\.example$/m, 'the four values a config needs: url' );
    like( $out, qr/^      db = d$/m, 'db' );
    like( $out, qr/^      login = auto\@oom\.example$/m, 'login' );
    like( $out, qr/^      credential = password$/m, 'credential' );
    like( $out, qr/^      password_file = \Q$pf\E$/m, 'and the password_file' );
    like( $out, qr/^then: .*oom-ops doctor --conf <that config>/m, 'the then line names the doctor' );
    is( mode($pf), '0600', 'the password file is 0600' );
    like( slurp($pf), qr/\A[A-Za-z0-9_-]{24}\n\z/, 'holding the password alone' );
    is( $fake->{pw}{'auto@oom.example'}, first_line($pf), 'which is the password Odoo holds' );
    $nothing->( 'no config', $t1, $pf );

    # the link is used up
    is( $take->( link => $link->($t1), password_file => "$tmp/auto2.password" ), 1, 'the same link again exits 1' );
    like( $out, qr/HELD invalid-token: Odoo says: Invalid signup token/, 'held invalid-token' );
    ok( !-e "$tmp/auto2.password", 'and writes no file' );

    # a new config
    my $t2 = $token->('TakeResetTokenTwo-2222');
    my $conf = "$tmp/new/odoo.conf";
    mkdir "$tmp/new";
    @doctor = ();
    is( $take->( link => $link->($t2), password_file => "$tmp/new/odoo.password", conf => $conf ), 0, 'with a new --conf' ) or diag "$out\n$err";
    is( mode($conf), '0600', 'the config is made 0600' );
    my $ct = slurp($conf);
    like( $ct, qr/\A# written by oom-accounts take-reset on 2026-10-\d\d\n/, 'with a comment naming the tool and the date' );
    like( $ct, qr/^url = https:\/\/odoo\.example$/m, 'url' );
    like( $ct, qr/^db = d$/m, 'db' );
    like( $ct, qr/^login = auto\@oom\.example$/m, 'login' );
    like( $ct, qr/^credential = password$/m, 'credential' );
    like( $ct, qr/^password_file = \Q$tmp\E\/new\/odoo\.password$/m, 'password_file' );
    ok( eval { Odoo::Ops::Config->load($conf) }, 'the config loads' ) or diag "$@";
    is_deeply( \@doctor, [$conf], 'the doctor ran on it' );
    like( $out, qr/doctor: summary: all ok/, 'its summary line is printed' );
    like( $out, qr/^then: oom-ops doctor --conf \Q$conf\E$/m, 'and the then line names it' );
    $nothing->( 'new config', $t2, "$tmp/new/odoo.password" );
    my $newpw = first_line("$tmp/new/odoo.password");
    ok( $ct !~ /^password = / && index( $ct, $newpw ) < 0, 'the config holds no password' );

    # a config that exists: only what it lacks is added, nothing else touched
    my $t3 = $token->('TakeResetTokenThree-333');
    my $conf2 = "$tmp/exist.conf";
    my $before = "# my own notes\nurl = https://odoo.example/\nallow_writes = 1\nruns_dir = $tmp/runs\nssl_ca_file = $tmp/ca.pem\nname = mine";
    { open my $fh, '>', $conf2 or die; print {$fh} $before; close $fh; chmod 0640, $conf2 }
    is( $take->( link => $link->($t3), password_file => "$tmp/exist.password", conf => $conf2 ), 0, 'with an existing --conf' ) or diag "$out\n$err";
    my $after = slurp($conf2);
    is( substr( $after, 0, length $before ), $before, 'every line it had is untouched' );
    like( substr( $after, length $before ), qr/\A\ndb = d\nlogin = auto\@oom\.example\ncredential = password\npassword_file = \Q$tmp\E\/exist\.password\n\z/, 'and only the missing keys follow' );
    is( mode($conf2), '0640', 'its mode is not changed' );
    like( $out, qr/config completed: \Q$conf2\E \(db, login, credential, password_file added\)/, 'the screen says what was added' );

    # a value that differs refuses before the link is used up
    for my $case (
        [ 'url',           "url = https://other.example\n",                         qr/refused\/conf-differs: url is https:\/\/other\.example and the link says https:\/\/odoo\.example/ ],
        [ 'db',            "db = elsewhere\n",                                       qr/refused\/conf-differs: db is elsewhere and the link says d/ ],
        [ 'login',         "login = someone\@oom.example\n",                        qr/refused\/conf-differs: login is someone\@oom\.example and the form says auto\@oom\.example/ ],
        [ 'credential',    "credential = file\napi_key_file = /nowhere\n",          qr/refused\/conf-differs: credential is file and take-reset sets password/ ],
        [ 'password_file', "password_file = $tmp/another.password\n",               qr/refused\/conf-differs: password_file is \S+another\.password and --password-file says/ ],
    ) {
        my ( $k, $text, $re ) = @$case;
        my $tk = $token->("TakeResetDiff-$k");
        my $cf = "$tmp/differs-$k.conf";
        { open my $fh, '>', $cf or die; print {$fh} $text; close $fh }
        my $e = caught { $take->( link => $link->($tk), password_file => "$tmp/differs.password", conf => $cf ) };
        ok( ref $e && $e->kind eq 'refused' && $e->code eq 'conf-differs', "$k: refused/conf-differs" ) or diag "$e";
        like( 'refused/' . $e->code . ': ' . $e->message, $re, "$k: names the value and the other side" );
        ok( !$fake->{reset}{$tk}{used}, "$k: the link was not used up" );
        is( slurp($cf), $text, "$k: the config is untouched" );
        ok( !-e "$tmp/differs.password", "$k: no password file was made" );
    }

    # the other holds
    my $t4 = $token->('TakeResetTokenFour-4444');
    is( $take->( link => $link->($t4), password_file => "$tmp/h.password", login => 'someone@oom.example' ), 1, 'a wrong --login exits 1' );
    like( $out, qr/HELD login-mismatch: the form names 'auto\@oom\.example' and the row says 'someone\@oom\.example'/, 'held login-mismatch' );
    ok( !$fake->{reset}{$t4}{used}, 'and the link is not used up' );
    is( $take->( link => 'https://odoo.example/web/signup?db=d&token=x', password_file => "$tmp/h.password" ), 1, 'a signup link exits 1' );
    like( $out, qr{HELD not-a-reset-form: the link is /web/signup, not /web/reset_password: a signup link makes a user}, 'held not-a-reset-form, naming it' );
    is( $take->( link => $link->($t4), password_file => "$tmp/h.password", check => 1 ), 0, '--check exits 0' );
    like( $out, qr/form: login auto\@oom\.example.*\n.*password file: \Q$tmp\E\/h\.password \(to be made, mode 0600\)\n.*check: nothing was changed/s, '--check says what would be done' );
    ok( !$fake->{reset}{$t4}{used} && !-e "$tmp/h.password", 'and uses nothing up' );
    is( $take->( link => $link->($t4), password_file => "$tmp/h.password", yes => 0, confirm => sub { 0 } ), 1, 'declined: exit 1' );
    like( $out, qr/not confirmed; nothing was written/, 'declined: says so' );
    ok( !$fake->{reset}{$t4}{used} && !-e "$tmp/h.password", 'declined: nothing was used up or written' );
    is( $take->( link => $link->($t4), password_file => "$tmp/h.password", yes => 0, confirm => sub { 1 } ), 0, 'asked and confirmed: exit 0' );
    ok( $fake->{reset}{$t4}{used}, 'confirmed: the link is used' );

    # approval = self in the config counts as yes
    my $t5 = $token->('TakeResetTokenFive-5555');
    { open my $fh, '>', "$tmp/self.conf" or die; print {$fh} "approval = self\n"; close $fh }
    is( $take->( link => $link->($t5), password_file => "$tmp/s.password", conf => "$tmp/self.conf", yes => 0, confirm => sub { die 'asked' } ), 0, 'approval = self applies without asking' ) or diag "$out\n$err";

    # usage
    like( '' . caught { Odoo::Tools::Accounts->take_reset( password_file => "$tmp/x" ) }, qr/needs --link/, 'no link is a usage error' );
    like( '' . caught { Odoo::Tools::Accounts->take_reset( link => $link->('x') ) }, qr/needs --password-file/, 'no password file is a usage error' );
    like( '' . caught { Odoo::Tools::Accounts->take_reset( link => 'https://odoo.example/web/reset_password?token=x', password_file => "$tmp/x" ) }, qr/carries no db/, 'a link with no db is a usage error' );
    like( '' . caught { Odoo::Tools::Accounts->take_reset( link => 'ftp://nope', password_file => "$tmp/x" ) }, qr/not an http\(s\) URL/, 'a non-URL is a usage error' );
}

# the command: help runs with no config, and the tool lists it
{
    my $help = qx($^X -Ilib bin/oom-accounts take-reset --help 2>&1);
    is( $? >> 8, 0, 'take-reset --help exits 0 with no --conf' );
    like( $help, qr/--link\b.*--password-file\b.*--conf\b.*--login\b.*--check\b.*--yes\b/s, 'and lists its options' );
    unlike( $help, qr/Mandatory|missing/i, 'with no complaint about a missing option' );
    my $top = qx($^X -Ilib bin/oom-accounts 2>&1);
    like( $top, qr/\|take-reset\|/, 'the tool names take-reset' );
    my $none = qx($^X -Ilib bin/oom-accounts take-reset 2>&1);
    is( $? >> 8, 2, 'no options is a usage error (exit 2)' );
    like( $none, qr/needs --link/, 'naming the option' );
}

done_testing;
