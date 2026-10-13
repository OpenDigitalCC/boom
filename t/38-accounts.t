use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Accounts;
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
    my $ok = Odoo::Accounts->check_spec( $spec_hash->($tmp) );
    is_deeply( [ map { $_->{login} } @{ $ok->{accounts} } ], [qw(conn@oom.example person@oom.example totp@oom.example gone@oom.example)], 'a good file' );
    is( $ok->{accounts}[2]{two_factor}, 1, 'two_factor on is 1' );
    is( $ok->{accounts}[3]{active}, 0, 'active false is 0' );
    is_deeply( $ok->{models}, [qw(product.product sale.order sale.order.line res.partner)], 'the default models' );

    my $bad = sub ($why, $mut) {
        my $s = $spec_hash->($tmp);
        $mut->($s);
        my $e = caught { Odoo::Accounts->check_spec($s) };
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
    like( $bad->( 'a kind', sub { $_[0]{accounts}[0]{kind} = 'robot' } ), qr/internal or portal/, 'kind' );

    mkdir "$tmp/loose", 0755;
    chmod 0755, "$tmp/loose";
    my $s = $spec_hash->($tmp);
    $s->{secrets_dir} = "$tmp/loose";
    my $e = caught { Odoo::Accounts->new( spec => Odoo::Accounts->check_spec($s), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l' ) ) };
    like( "$e", qr/mode 0755; it must deny group and other/, 'a loose secrets_dir is refused' );
    $e = caught { Odoo::Accounts->load_file("$tmp/nope.yaml") };
    like( "$e", qr/does not exist/, 'a missing file is named' );
    open my $yf, '>', "$tmp/a.yaml" or die;
    print {$yf} "secrets_dir: $tmp/sy\nmodels: [res.partner]\naccounts:\n  - login: a\@oom.example\n    name: A\n    password: generate\n    two_factor: on\n    active: false\n";
    close $yf;
    like( "" . caught { Odoo::Accounts->load_file("$tmp/a.yaml") }, qr/inactive account/, 'YAML read from a file; on/false parsed' );
}

# --- provision, probe, rotate, handover, list on each series --------------------------------------
for my $series ( 16, 18, 19 ) {
    subtest "series $series" => sub {
        my $tmp  = tempdir( CLEANUP => 1 );
        my $runs = "$tmp/runs";
        my $fake = make_instance($series);
        my $spec = Odoo::Accounts->check_spec( $spec_hash->($tmp) );
        my $dir  = $spec->{secrets_dir};
        my ( $out, $err ) = ( '', '' );
        my $new = sub (%o) {
            $out = $err = '';
            open my $oh, '>', \$out or die;
            open my $eh, '>', \$err or die;
            return Odoo::Accounts->new(
                spec => Odoo::Accounts->check_spec( $spec_hash->($tmp) ), config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester' ),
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
    my $acc = Odoo::Accounts->new(
        spec => Odoo::Accounts->check_spec( $spec_hash->($tmp) ), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'tester' ),
        context => sub { ctx_for( $fake, "$tmp/runs" ) }, out => $oh, confirm => sub { $asked = shift; 0 } );
    is( $acc->provision, 1, 'declined: exit 1' );
    like( $asked, qr/^Apply stage 1 \(create users\) \(4 changes\)\?/, 'the question names the stage and count' );
    like( $out, qr/not confirmed; nothing was written/, 'said' );
    is( scalar( @{ $fake->all_ids('res.users') } ), 1, 'only the administrator exists' );
    my $quiet = Odoo::Accounts->new(
        spec => Odoo::Accounts->check_spec( $spec_hash->($tmp) ), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'tester' ),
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
    my $acc = Odoo::Accounts->new( spec => Odoo::Accounts->check_spec($s), config => Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'tester' ),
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

done_testing;
