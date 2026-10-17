use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use lib q(t/lib);

# docs/specs/keys-1.md live: what an Odoo API key does when the account behind it changes, and the scheduled shape, on a
# disposable Odoo. Seven facts are proved with stamped users (made with oom-accounts, removed at the end with their keys):
# 1 an archived user's key, 2 the user active again, 3 a user whose groups are removed, 4 a user with two-factor on,
# 5 key expiry (the answer, the clean-up), 6 revocation (by an administrator, by the user, a session open by password),
# 7 what a user and an administrator can read of keys. Then the scheduled shape: a dedicated login, a key file,
# approval = none, audit_log, audit_required = 1 and --actor scheduled:<job>, with a plan, an apply and a revert.
# The administrator who removes other users' keys is a stamped user of our own (Odoo takes the removal over a web session
# and an identity check); the config's own login and key are only used to make and read. Secrets live in a tempdir under
# the runs directory and are searched for in everything printed.
#
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_KEYS=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_KEYS=1 to run the live keys test' if ( $ENV{ODOO_OOM_LIVE_KEYS} // '' ) ne '1';

use Odoo::Tools::Accounts;
use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Credential;
use Odoo::Ops::Registry;
use Odoo::Ops::Core::User;
use Odoo::Transport::Session;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $db   = $cfg->get('db');
# the administrator's own client, outside any operation: by key, or over a web session where the config is a password one
my $odoo = eval {
    if ( ( $cfg->get('credential') // 'file' ) eq 'password' ) {
        my $web = Odoo::Transport::Session->new(%http);
        $web->authenticate( $db, $cfg->get('login'), Odoo::Ops::Credential->secret_file( $cfg->get('password_file'), 'password_file' ) );
        Odoo::Client->new( %http, db => $db, transport => $web, retries => [0] );
    }
    else {
        Odoo::Client->new( %http, db => $db, login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
            transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
    }
};
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub first_line ($path) { my $t = slurp($path); $t =~ s/\n.*//s; $t }
sub fact ( $what, $value ) { ( my $v = $value // 'undef' ) =~ s/[^\x20-\x7e]/ /g; diag "FACT $series $what: $v" }
sub words ($e) { ref $e ? ( ( $e->fault_category // $e->kind ) . ' / ' . ( ( split /\n/, $e->message )[0] // '' ) ) : 'no error' }

ok( $odoo->uid, "signed in on Odoo $series" );
my $gfield = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';
my $users  = $odoo->model('res.users');
my $keys   = $odoo->model('res.users.apikeys');
my $has_expiry = $keys->fields->{expiration_date} ? 1 : 0;
my $both = [ JSON::PP::true, JSON::PP::false ];

my $stamp = 'k1-1017-' . substr( time, -5 );
my $tmp   = tempdir( 'keys-XXXX', DIR => $runs );    # removed by hand: the secrets are needed to clean up
my $dir   = "$tmp/secrets";
my %L     = map { $_ => "$stamp-$_\@oom.example" } qw(arch grp tfa adm own sched tadm);
my $file  = {
    secrets_dir => $dir,
    accounts    => [
        ( map { +{ login => $L{$_}, name => "OOM $stamp $_", groups => [ 'sales_team.group_sale_salesman', ($_ eq 'sched' ? ('base.group_partner_manager') : ()) ], password => 'generate',
                   api_key => { name => "$stamp $_ key", duration => 1 } } } qw(arch grp adm own sched) ),
        { login => $L{tfa}, name => "OOM $stamp tfa", groups => ['sales_team.group_sale_salesman'], password => 'generate',
          api_key => { name => "$stamp tfa key", duration => 1 }, two_factor => 'on' },
        { login => $L{tadm}, name => "OOM $stamp tadm", groups => ['base.group_system'], password => 'generate' },
    ],
};
my ( $out, $err ) = ( '', '' );
my $acc = sub (%o) {
    $out = $err = '';
    open my $oh, '>', \$out or die;
    open my $eh, '>', \$err or die;
    return Odoo::Tools::Accounts->new( spec => Odoo::Tools::Accounts->check_spec($file), config => $cfg, out => $oh, err => $eh, %o );
};
my @made;
my $uid_of = sub ($l) { ( $users->search( [ [ 'login', '=', $l ], [ 'active', 'in', $both ] ], limit => 1 ) )->[0] };
# A key belongs to its user through a foreign key without a cascade on 16, so the keys go first, removed the way Odoo
# takes it (a web session and an identity check) by our own test administrator; then the users, then their partners.
my $cleanup = sub {
    local $@;
    my @stays;
    my $rows = eval { $users->search_read( [ [ 'login', 'in', [ values %L ] ], [ 'active', 'in', $both ] ], [ 'login', 'partner_id' ] ) } || [];
    my @ids  = map { $_->{id} } @$rows;
    my @pids = map { $_->{partner_id}[0] } grep { ref $_->{partner_id} } @$rows;
    my $kids = @ids ? eval { [ map { $_->{id} } @{ $keys->search_read( [ [ 'user_id', 'in', \@ids ] ], ['name'] ) } ] } : [];
    if ( $kids && @$kids ) {
        my $pwf = "$dir/$L{tadm}.password";
        my ( $as, $web ) = -f $pwf ? eval { Odoo::Ops::Core::User->_as_user( $odoo, $L{tadm}, first_line($pwf) ) } : ();
        if ($as) {
            eval {
                my $act = $as->model('res.users.apikeys')->call( 'remove', [$kids] );
                Odoo::Ops::Core::User->_identity_check( $as, $act, first_line($pwf), $series );
            };
            eval { $web->destroy };
        }
    }
    for my $r ( sort { ( $a->{login} eq $L{tadm} ) <=> ( $b->{login} eq $L{tadm} ) } @$rows ) {
        eval { $users->write( $r->{id}, { active => JSON::PP::false } ); 1 };
        push @stays, "$r->{login} (archived; Odoo refused the delete)" if !eval { $users->unlink( $r->{id} ); 1 };
    }
    for my $p (@pids) {
        next if eval { $odoo->model('res.partner')->unlink($p); 1 };
        eval { $odoo->model('res.partner')->write( $p, { active => JSON::PP::false } ) };
        push @stays, "partner $p (archived)";
    }
    my $made = eval { $odoo->model('res.partner')->search( [ [ 'ref', 'like', "$stamp-s" ], [ 'active', 'in', $both ] ] ) } || [];
    for my $p (@$made) {
        push @stays, "partner $p (stays)" if !eval { $odoo->model('res.partner')->unlink($p); 1 };
    }
    return @stays;
};
END { $cleanup->() if $odoo && $stamp; File::Path::remove_tree($tmp) if defined $tmp && -d $tmp }

is( $acc->( yes => 1 )->provision, 0, 'provision exits 0' ) or BAIL_OUT("cannot make the test users: $out\n$err");
my %uid = map { $_ => $uid_of->( $L{$_} ) } keys %L;
ok( !grep( { !$_ } values %uid ), 'seven stamped users exist' );
my $kc = sub ($name) { Odoo::Client->new( %http, db => $db, login => $L{$name}, api_key_file => "$dir/$L{$name}.key", retries => [0] ) };
my $pw = sub ($name) { first_line("$dir/$L{$name}.password") };
my $nothing_secret = sub ($what) {
    my @v = map { first_line($_) } grep { -f && !/\.json\z/ } glob("$dir/*");
    my $all = $out . $err . join( '', map { slurp($_) } grep { -f } glob("$runs/*/*") );
    ok( scalar(@v) && !grep( { index( $all, $_ ) >= 0 } @v ), "$what: no secret value in output, plans, journals or audit" );
};
$nothing_secret->('provision');
my $partner_read = sub ($c) { $c->model('res.partner')->search_read( [], ['name'], limit => 1 ) };

# ---- 1 and 2: an archived user's key, and the user active again -----------------------------------------------------
{
    my $warm = $kc->('arch');
    my $uid  = $warm->uid;
    is( $uid, $uid{arch}, 'the key connects as its user while active' );
    ok( $partner_read->($warm), '... and reads' );
    $users->write( $uid, { active => JSON::PP::false } );
    my $fresh = caught { $kc->('arch')->uid };
    my $held  = caught { $partner_read->($warm) };
    my ( $h_ok, $h_no ) = sweep($warm);
    ok( $fresh && $fresh->is_invalid_credential, '1: a fresh sign-in with the archived user\'s key is a credential fault' ) or diag "$fresh";
    ok( $held && $held->is_invalid_credential, '1: a client already signed in is refused at its next call, a credential fault' ) or diag "$held";
    is( "$h_ok/$h_no", '0/12', '1: and on 12 calls in a row (every worker)' );
    fact( '1 archived, fresh sign-in', words($fresh) );
    fact( '1 archived, signed-in client next call', words($held) );
    $users->write( $uid, { active => JSON::PP::true } );
    is( $kc->('arch')->uid, $uid, '2: the user active again: the same key connects as the same user' );
    ok( eval { $partner_read->($warm) }, '2: and the client that was refused works again' ) or diag "$@";
    fact( '2 active again', 'the key works again, no new key' );
}

# ---- 3: groups removed: authenticates, refused at the model ----------------------------------------------------------
{
    my $c = $kc->('grp');
    ok( $partner_read->($c), 'before: the key reads partners' );
    $users->write( $uid{grp}, { $gfield => [ [ 6, 0, [] ] ] } );
    my $left = $users->read_one( $uid{grp}, [$gfield] )->{$gfield};
    fact( '3 groups left after removal', scalar @{ $left || [] } . ( @{ $left || [] } ? ' (' . join( ',', @$left ) . ')' : '' ) );
    my $fresh = $kc->('grp');
    my $uid   = eval { $fresh->uid };
    is( $uid, $uid{grp}, '3: the key still authenticates' ) or diag "$@";
    my $e = caught { $partner_read->($fresh) };
    ok( $e && $e->is_access_denied, '3: and is refused at the model, an access fault (Odoo\'s rights)' ) or diag "$e";
    fact( '3 groups removed, read of res.partner', words($e) );
    my $e2 = caught { $fresh->model('res.users.apikeys')->search_read( [], ['name'] ) };
    fact( '3 groups removed, read of its own keys', $e2 ? words($e2) : 'allowed' );
}

# ---- 4: two-factor on: a key works for RPC ----------------------------------------------------------------------------
{
    ok( $users->read_one( $uid{tfa}, ['totp_enabled'] )->{totp_enabled}, 'Odoo says two-factor is on for the account' );
    my $c = $kc->('tfa');
    is( $c->uid, $uid{tfa}, '4: the key of a user with two-factor on connects' );
    ok( eval { $partner_read->($c) }, '4: and reads' ) or diag "$@";
    my $t = Odoo::Transport::Session->new(%http);
    my $ans = eval { $t->authenticate( $db, $L{tfa}, $pw->('tfa') ) };
    ok( ref $ans eq 'HASH' && ( $ans->{second_factor} // '' ) eq 'totp' && $t->pending,
        '4: the password of the same user opens no web session until the code (second_factor totp)' ) or diag $@ || explain $ans;
    fact( '4 two-factor on', 'the key works for RPC; a password gets no web session until the TOTP code' );
}

# ---- 5: expiry --------------------------------------------------------------------------------------------------------------
my $test_admin_pw = $pw->('tadm');
{
    is( $has_expiry, $series >= 18 ? 1 : 0, "5: res.users.apikeys " . ( $has_expiry ? 'has' : 'has no' ) . " expiration_date on $series" );
    fact( '5 expiration_date on res.users.apikeys', $has_expiry ? 'present' : 'absent' );
    if ($has_expiry) {
        my $mine = $keys->search_read( [ [ 'user_id', '=', $uid{own} ] ], [ 'name', 'expiration_date' ] );
        like( $mine->[0]{expiration_date}, qr/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\z/, '5: the key made for one day carries its expiry' );
        fact( '5 a one-day key', "expires $mine->[0]{expiration_date}" );
        # a key already expired: a system user's wizard takes any date; the key belongs to the test administrator
        my ( $as, $web ) = Odoo::Ops::Core::User->_as_user( $odoo, $L{tadm}, $test_admin_pw );
        my $key = eval {
            my $desc = $as->model('res.users.apikeys.description');
            my $wid  = $desc->create( { name => "$stamp expired", duration => '-1', expiration_date => '2020-01-01 00:00:00' } );
            my $act  = $desc->call( 'make_key', [ [$wid] ] );
            if ( ( $act->{res_model} // '' ) eq 'res.users.identitycheck' ) {
                my $chk = $as->model('res.users.identitycheck');
                $chk->write( $act->{res_id}, { password => $test_admin_pw } ) if $series < 19;
                $act = $chk->call( 'run_check', [ [ $act->{res_id} ] ], ( $series >= 19 ? ( context => { password => $test_admin_pw } ) : () ) );
            }
            $act->{context}{default_key};
        };
        my $mint_err = $@;
        eval { $web->destroy };
        ok( $key, '5: a system user can make a key that is already past its date' ) or diag "$mint_err";
        SKIP: {
            skip 'no expired key', 6 if !$key;
            my $kf = "$dir/expired.key";
            open my $fh, '>', $kf or die;
            chmod 0600, $kf;
            print {$fh} "$key\n";
            close $fh;
            my $c = Odoo::Client->new( %http, db => $db, login => $L{tadm}, api_key_file => $kf, retries => [0] );
            my $e = caught { $c->uid };
            ok( $e && $e->is_invalid_credential, '5: an expired key is refused as a credential fault' ) or diag "$e";
            fact( '5 an expired key', words($e) );
            my $row = $keys->search_read( [ [ 'user_id', '=', $uid{tadm} ], [ 'name', '=', "$stamp expired" ] ], [ 'name', 'expiration_date' ] );
            is( scalar @$row, 1, '5: Odoo still holds the expired key (it is deleted on a schedule, not on use)' );
            # the schedule: Odoo's autovacuum cron; read it, then run it only when no one else's expired key would go
            my $cron = eval { $odoo->model('ir.cron')->search_read( [ [ 'cron_name', 'ilike', 'auto-vacuum' ] ], [ 'cron_name', 'active', 'interval_number', 'interval_type', 'lastcall', 'nextcall' ] ) }
                // eval { $odoo->model('ir.cron')->search_read( [ [ 'name', 'ilike', 'auto-vacuum' ] ], [ 'name', 'active', 'interval_number', 'interval_type', 'lastcall', 'nextcall' ] ) };
            if ( $cron && @$cron ) {
                my $c1 = $cron->[0];
                fact( '5 the clean-up cron', join ' ', map { "$_=$c1->{$_}" } grep { defined $c1->{$_} } qw(cron_name name active interval_number interval_type lastcall nextcall) );
                ok( $c1->{active}, '5: the autovacuum cron is active' );
                # the measure that tells a clean-up that runs from one that does not: an expired key older than the cron's last call
                # (other than the one made here, which expired after it was made) would still be here if the cron did nothing
                if ( $c1->{lastcall} ) {
                    my $dead = $keys->search_read( [ [ 'expiration_date', '<', $c1->{lastcall} ], [ 'expiration_date', '!=', JSON::PP::false ] ], [ 'name', 'expiration_date' ] );
                    my @old = grep { $_->{name} ne "$stamp expired" } @$dead;
                    is( scalar @old, 0, '5: no key that expired before the last run of the clean-up is left (the one made here apart)' ) or diag join ', ', map { "$_->{name} $_->{expiration_date}" } @old;
                    fact( '5 expired keys older than the cron\'s last call', scalar(@old) . ' left besides this test\'s' );
                }
                my $others = $keys->search_read( [ [ 'expiration_date', '<', '2099-01-01 00:00:00' ], [ 'expiration_date', '!=', JSON::PP::false ] ], [ 'user_id', 'expiration_date', 'name' ] );
                my $now_s  = do { my @t = gmtime; sprintf '%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, @t[ 3, 2, 1, 0 ] };
                my @other_dead = grep { $_->{expiration_date} lt $now_s && $_->{name} ne "$stamp expired" } @$others;
                if (@other_dead) {
                    diag 'the clean-up is not run here: ' . scalar(@other_dead) . ' other expired key(s) would go with it';
                    fact( '5 the clean-up run', 'not run (other expired keys exist)' );
                }
                else {
                    my $ran = eval { $odoo->model('ir.cron')->call( 'method_direct_trigger', [ [ $c1->{id} ] ] ); 1 };
                    my $why = $@;
                    my $left = $keys->search_read( [ [ 'user_id', '=', $uid{tadm} ], [ 'name', '=', "$stamp expired" ] ], ['name'] );
                    fact( '5 the clean-up run', $ran ? ( @$left ? 'triggered; the expired key is still there' : 'triggered; the expired key was deleted' ) : 'trigger refused: ' . words($why) );
                    ok( $ran && !@$left, '5: running the autovacuum cron deletes the expired key' ) or diag "ran=" . ( $ran // 0 ) . " left=" . scalar(@$left) . " $why";
                }
            }
            else { fact( '5 the clean-up cron', 'not readable here' ) }
        }
    }
    else {
        fact( '5 expired key answer', 'none: a key of this series has no expiry' );
    }
}

# ---- 7 first, as the keys are still there: what a user and an administrator can read --------------------------------
{
    my $c = $kc->('own');
    my $f = $c->model('res.users.apikeys')->fields;
    fact( '7 fields of res.users.apikeys', join ',', sort keys %$f );
    ok( !$f->{key}, '7: there is no key field to read (the value is never readable)' );
    my @want = ( 'name', 'scope', 'create_date', ( $has_expiry ? 'expiration_date' : () ) );
    my $mine = eval { $c->model('res.users.apikeys')->search_read( [ [ 'user_id', '=', $uid{own} ] ], \@want ) };
    ok( $mine && @$mine == 1, '7: a user reads their own key row: name, scope, creation date' . ( $has_expiry ? ', expiry' : '' ) ) or diag "$@";
    fact( '7 a user reads their own key', join ' ', map { "$_=" . ( defined $mine->[0]{$_} && !ref $mine->[0]{$_} ? $mine->[0]{$_} : 'null' ) } @want ) if $mine && @$mine;
    my $all = eval { $c->model('res.users.apikeys')->search_read( [], ['user_id'] ) };
    fact( '7 a user reads others\' keys', $all ? ( scalar( grep { $_->{user_id}[0] != $uid{own} } @$all ) ? 'yes' : 'no: only their own rows come back' ) : words($@) );
    ok( $all && !grep( { $_->{user_id}[0] != $uid{own} } @$all ), '7: a user sees no one else\'s keys' );
    my $adm = $odoo->model('res.users.apikeys')->search_read( [ [ 'user_id', 'in', [ $uid{own}, $uid{adm} ] ] ], [ 'name', 'user_id' ] );
    is( scalar @$adm, 2, '7: an administrator reads the keys of other users' );
    fact( '7 an administrator reads others\' keys', 'yes, name user_id scope create_date' . ( $has_expiry ? ' expiration_date' : '' ) );
    my $un = caught { $c->model('res.users.apikeys')->call( 'unlink', [ [ $mine->[0]{id} ] ] ) };
    ok( $un && $un->is_access_denied, '7: a user cannot unlink a key over RPC (removal takes a web session)' );
    fact( '7 unlink over RPC', words($un) );
}

# Calls a signed-in client makes in a row: how many Odoo answers and how many it refuses. Odoo runs several workers, each
# with its own cache of the (user, key) pairs it has checked, so one call says little.
sub sweep ( $client, $n = 12 ) {
    my ( $ok, $no ) = ( 0, 0 );
    for ( 1 .. $n ) { eval { $partner_read->($client); 1 } ? $ok++ : $no++ }
    return ( $ok, $no );
}

# ---- 6: revocation ----------------------------------------------------------------------------------------------------------
{
    # a: an administrator (our test administrator, over a web session) removes another user's key
    my $warm = $kc->('adm');
    my ( $w_ok, $w_no ) = sweep($warm);
    is( "$w_ok/$w_no", '12/0', '6a: the key works before (12 calls in a row)' );
    my $ids = [ map { $_->{id} } @{ $keys->search_read( [ [ 'user_id', '=', $uid{adm} ] ], ['name'] ) } ];
    my ( $as, $web ) = Odoo::Ops::Core::User->_as_user( $odoo, $L{tadm}, $test_admin_pw );
    my $removed = eval {
        my $act = $as->model('res.users.apikeys')->call( 'remove', [$ids] );
        Odoo::Ops::Core::User->_identity_check( $as, $act, $test_admin_pw, $series );
        1;
    };
    my $rerr = $@;
    eval { $web->destroy };
    ok( $removed, '6a: an administrator removes another user\'s key' ) or diag "$rerr";
    is( scalar @{ $keys->search_read( [ [ 'user_id', '=', $uid{adm} ] ], ['name'] ) }, 0, '6a: the key row is gone' );
    my $e1 = caught { $kc->('adm')->uid };
    my ( $a_ok, $a_no ) = sweep($warm);
    ok( $e1 && $e1->is_invalid_credential, '6a: the key stops at once for a new sign-in' ) or diag "$e1";
    # 19 clears Odoo's registry cache when a key is removed; 16, 17 and 18 do not, and a (user, key) pair a worker has
    # already checked stays good in that worker's cache until the caches clear (a write to the user's active, groups, ...)
    if ( $series >= 19 ) { is( "$a_ok/$a_no", '0/12', '6a: and for a client already signed in, every call is refused' ) }
    else                 { pass("6a: a client already signed in, 12 calls after the removal: $a_ok answered, $a_no refused") }
    fact( '6a deleted by an administrator', words($e1) . " | signed-in client, 12 calls after: $a_ok answered, $a_no refused" );
    if ( $a_ok && $series < 19 ) {
        $users->write( $uid{adm}, { active => JSON::PP::false } );
        my ( $b_ok, $b_no ) = sweep($warm);
        is( "$b_ok/$b_no", '0/12', '6a: archiving the user clears the caches: every call of the signed-in client is refused' );
        fact( '6a ... then the user archived', "signed-in client, 12 calls: $b_ok answered, $b_no refused" );
    }

    # b and c: the user removes their own key; a session open by password goes on
    my $own_warm = $kc->('own');
    my ( $ow_ok, $ow_no ) = sweep($own_warm);
    is( "$ow_ok/$ow_no", '12/0', '6b: the key works before (12 calls in a row)' );
    my ( $mine, $sess ) = Odoo::Ops::Core::User->_as_user( $odoo, $L{own}, $pw->('own') );
    ok( eval { $mine->model('res.partner')->search_read( [], ['name'], limit => 1 ) }, '6c: the session opened by password reads' );
    my $own_ids = [ map { $_->{id} } @{ $keys->search_read( [ [ 'user_id', '=', $uid{own} ] ], ['name'] ) } ];
    my $ok = eval {
        my $act = $mine->model('res.users.apikeys')->call( 'remove', [$own_ids] );
        Odoo::Ops::Core::User->_identity_check( $mine, $act, $pw->('own'), $series );
        1;
    };
    my $oerr = $@;
    ok( $ok, '6b: a user removes their own key' ) or diag "$oerr";
    my $f1 = caught { $kc->('own')->uid };
    my ( $o_ok, $o_no ) = sweep($own_warm);
    ok( $f1 && $f1->is_invalid_credential, '6b: the key stops at once for a new sign-in' ) or diag "$f1";
    if ( $series >= 19 ) { is( "$o_ok/$o_no", '0/12', '6b: and for a client already signed in, every call is refused' ) }
    else                 { pass("6b: a client already signed in, 12 calls after the removal: $o_ok answered, $o_no refused") }
    fact( '6b deleted by the user', words($f1) . " | signed-in client, 12 calls after: $o_ok answered, $o_no refused" );
    my $still = eval { $mine->model('res.partner')->search_read( [], ['name'], limit => 1 ) };
    ok( $still, '6c: the session opened by password is not affected by the key\'s deletion' ) or diag "$@";
    fact( '6c session open by password', $still ? 'still answers after the key is deleted' : 'stopped: ' . words($@) );
    eval { $sess->destroy };
}

# ---- the key in memory: the audit's login is that person -----------------------------------------------------------------
my $sched_key = first_line("$dir/$L{sched}.key");
{
    my $audit = "$tmp/memory-audit.jsonl";
    my $conf  = "$tmp/memory.conf";
    open my $fh, '>', $conf or die;
    chmod 0600, $conf;
    # the config's login is the service's own; the person is the one whose key is given in memory
    print {$fh} join( '', map { "$_ = " . $cfg->get($_) . "\n" } grep { defined $cfg->get($_) } qw(url db login ssl_ca_file) ),
        "allow_writes = 1\nruns_dir = $tmp/runs-memory\naudit_log = $audit\naudit_level = transaction\nactor = $stamp-memory\n";
    close $fh;
    my $mcfg = Odoo::Ops::Config->load($conf);
    my $mctx = Odoo::Ops::Context->new( config => $mcfg, credential => { login => $L{sched}, api_key => $sched_key } );
    is( $mctx->credential_kind, 'api_key', 'the context says it runs on an api_key' );
    my $w = Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $mctx )->run;
    is( $w->{login}, $L{sched}, 'a key given in memory: core.whoami is that person' );
    is( $w->{credential}, 'api_key', 'core.whoami says which credential' );
    ok( $w->{keys_readable}, 'core.whoami: the person may read their own keys' );
    is( scalar @{ $w->{keys} }, 1, 'core.whoami: the one key' );
    is( $w->{keys}[0]{name}, "$stamp sched key", 'core.whoami: its name' );
    ok( exists $w->{keys}[0]{scope} && exists $w->{keys}[0]{create_date}, 'core.whoami: scope and creation date' );
    is( exists $w->{keys}[0]{expiration_date} ? 1 : 0, $has_expiry, 'core.whoami: the expiry where the series has one' );
    my $json = JSON::PP->new->canonical->encode($w);
    ok( index( $json, $sched_key ) < 0 && !grep( { /key|secret/i && $_ ne 'keys' && $_ ne 'keys_readable' } keys %$w ), 'core.whoami: no key value anywhere in the report' );
    # a user with no group at all: the report says the keys are not readable, and is still an answer
    my $gctx = Odoo::Ops::Context->new( config => $mcfg, credential => { login => $L{grp}, api_key => first_line("$dir/$L{grp}.key") } );
    my $gw = eval { Odoo::Ops::Registry->new->class_for('core.whoami')->new( ctx => $gctx )->run };
    ok( $gw, 'core.whoami answers for a user with no group' ) or diag "$@";
    if ($gw) {
        is( $gw->{keys_readable}, 0, 'core.whoami: keys_readable 0 where Odoo refuses the read' );
        is_deeply( $gw->{keys}, [], '... and no keys' );
        fact( 'whoami of a user with no group', "keys_readable=$gw->{keys_readable} groups_readable=$gw->{groups_readable}" );
    }
    my @lines = map { JSON::PP->new->decode($_) } split /\n/, slurp($audit);
    ok( scalar @lines, 'the audit has lines (' . scalar(@lines) . ')' );
    is( scalar( grep { ( $_->{login} // '' ) ne $L{sched} && ( $_->{login} // '' ) ne $L{grp} } @lines ), 0, 'every audit line names the person whose key was given as the login' );
    ok( !grep( { ( $_->{login} // '' ) eq $cfg->get('login') } @lines ), '... and none the config\'s own login' );
    ok( index( slurp($audit), $sched_key ) < 0, 'the key is not in the audit' );
}

# ---- scheduled runs: a dedicated login, a key file, approval = none, audit_required, --actor ---------------------------
{
    my $sconf = "$tmp/sched.conf";
    my $audit = "$tmp/sched-audit.jsonl";
    open my $fh, '>', $sconf or die;
    chmod 0600, $sconf;
    print {$fh} join( '', map { "$_ = " . $cfg->get($_) . "\n" } grep { defined $cfg->get($_) } qw(url db ssl_ca_file) ),
        "login = $L{sched}\napi_key_file = $dir/$L{sched}.key\nallow_writes = 1\napproval = none\nname = $stamp-schedule\n",
        "runs_dir = $tmp/runs-sched\naudit_log = $audit\naudit_required = 1\ncache = 0\n";
    close $fh;
    my $rows = "$tmp/rows.jsonl";
    open my $rh, '>', $rows or die;
    print {$rh} JSON::PP->new->canonical->encode($_), "\n" for { ref => "$stamp-s1", name => "$stamp scheduled one" }, { ref => "$stamp-s2", name => "$stamp scheduled two" };
    close $rh;
    my $job = "scheduled:$stamp-nightly";
    my $oom = sub (@a) {
        my $o = "$tmp/cli.out";
        my $s = system( "$^X -Ilib bin/oom-ops --actor \Q$job\E @a >\Q$o\E 2>&1" );
        return ( $s >> 8, slurp($o) );
    };
    my ( $st, $text ) = $oom->( "run core.import --conf \Q$sconf\E --set model=res.partner --set key=ref --set rows=\Q$rows\E" );
    is( $st, 0, 'scheduled: the plan exits 0' ) or diag $text;
    my ($plan) = $text =~ m{(\S+/plan\.json)};
    ok( $plan && -f $plan, 'scheduled: a plan.json' ) or diag $text;
    ( $st, $text ) = $oom->( "apply --conf \Q$sconf\E --plan \Q$plan\E" );
    is( $st, 0, 'scheduled: the apply exits 0 with approval = none and no approve step' ) or diag $text;
    my $rundir = $plan =~ s{/plan\.json\z}{}r;
    my ($journal) = glob("$rundir/journal.jsonl");
    ok( $journal && -f $journal, 'scheduled: a journal' );
    ( $st, $text ) = $oom->( "runs --conf \Q$sconf\E --state applied" );
    is( $st, 0, 'scheduled: runs --state applied exits 0' ) or diag $text;
    like( $text, qr/core\.import/, 'scheduled: the run is in the registry' ) or diag $text;
    ( $st, $text ) = $oom->( "revert --conf \Q$sconf\E --journal \Q$journal\E" );
    is( $st, 0, 'scheduled: the revert plans' ) or diag $text;
    my ($rplan) = $text =~ m{(\S+/plan\.json)};
    ( $st, $text ) = $oom->( "apply --conf \Q$sconf\E --plan \Q$rplan\E" );
    is( $st, 0, 'scheduled: the revert applies' ) or diag $text;
    my @lines = map { JSON::PP->new->decode($_) } split /\n/, slurp($audit);
    my %ev;
    $ev{ $_->{event} }++ for @lines;
    ok( $ev{plan} && $ev{apply} && $ev{revert}, 'scheduled: plan, apply and revert lines are in the audit' ) or diag join ',', map {"$_=$ev{$_}"} sort keys %ev;
    my @named = grep { $_->{event} =~ /^(?:plan|apply|revert)\z/ } @lines;
    is( scalar( grep { $_->{actor} ne $job } @named ), 0, "scheduled: the actor of every line is $job" );
    is( scalar( grep { $_->{actor_from} ne 'option' } @named ), 0, 'scheduled: and it says it came from --actor' );
    is( scalar( grep { $_->{login} ne $L{sched} } @named ), 0, 'scheduled: the login is the dedicated login' );
    ok( index( slurp($audit), $sched_key ) < 0, 'scheduled: the key is not in the audit' );
    my $made = $odoo->model('res.partner')->search( [ [ 'ref', 'like', "$stamp-s" ], [ 'active', 'in', $both ] ] );
    is( scalar @$made, 0, 'scheduled: the revert left no partner behind' );

    # the key stops mid-schedule: the refusal, as the caller sees it
    my ( $stop, $stext ) = $oom->( "run core.whoami --conf \Q$sconf\E" );
    is( $stop, 0, 'scheduled: core.whoami runs before the key is removed' );
    my $kid = [ map { $_->{id} } @{ $keys->search_read( [ [ 'user_id', '=', $uid{sched} ] ], ['name'] ) } ];
    my ( $as, $web ) = Odoo::Ops::Core::User->_as_user( $odoo, $L{tadm}, $test_admin_pw );
    eval {
        my $act = $as->model('res.users.apikeys')->call( 'remove', [$kid] );
        Odoo::Ops::Core::User->_identity_check( $as, $act, $test_admin_pw, $series );
    };
    eval { $web->destroy };
    ( $stop, $stext ) = $oom->( "run core.whoami --conf \Q$sconf\E" );
    isnt( $stop, 0, 'scheduled: with the key removed the run exits non-zero' );
    like( $stext, qr/authentication failed|Access Denied/i, 'scheduled: and prints Odoo\'s refusal' ) or diag $stext;
    like( $stext, qr/fix: .*oom-accounts probe/, 'scheduled: with a fix line naming oom-accounts probe' ) or diag $stext;
    fact( 'scheduled, key removed mid-schedule', "exit $stop: " . ( split /\n/, $stext )[0] . ' | ' . ( ( $stext =~ /(fix: [^\n]*)/ )[0] // '' ) );
    unlike( $stext, qr/\Q$sched_key\E/, 'scheduled: the key is not printed' );
}

# ---- oom-accounts probe says why, with an administrator config ----------------------------------------------------------
{
    my $fl = { %$file, accounts => [ grep { $_->{login} eq $L{arch} || $_->{login} eq $L{tfa} } @{ $file->{accounts} } ] };
    local $file->{accounts} = $fl->{accounts};
    $users->write( $uid{arch}, { active => JSON::PP::false } );
    is( $acc->()->probe, 1, 'probe exits 1 for an archived login' );
    like( $out, qr/key: REFUSED/, 'probe: the key is refused' ) or diag $out;
    like( $out, qr/key: the login is archived/, 'probe: and says the login is archived (read, not guessed)' ) or diag $out;
    $nothing_secret->('probe');
    $users->write( $uid{arch}, { active => JSON::PP::true } );
}

my @stays = $cleanup->();
undef $stamp;
File::Path::remove_tree($tmp);
fact( 'left on the instance', @stays ? join( '; ', @stays ) : 'nothing (users and their keys deleted)' );
done_testing;
