package Odoo::Ops::Core::User;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
use JSON::PP ();
use Scalar::Util ();

use Odoo::Client;
use Odoo::Commands qw(x2m_set);
use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Credential;
use Odoo::Ops::Modules;
use Odoo::Ops::Quiet qw(quiet_context);
use Odoo::Ops::ResetForm;
use Odoo::Ops::Rows;
use Odoo::Transport::Session ();
use Odoo::Ops::Totp;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::User - users and portal users through Odoo's own flows

=head1 SYNOPSIS

    # a file of users, one row each with an action
    oom-ops run core.user --conf C --set rows=users.jsonl

    # in-process
    Odoo::Ops::Core::User->new( ctx => $ctx, params => { records => [
        { action => 'create', login => 'ana@acme.example', name => 'Ana', kind => 'portal', partner => 'ref=C001' },
        { action => 'password', login => 'ana@acme.example', password_file => '/run/keys/ana.pw' },
    ] } )->run;

=head1 DESCRIPTION

C<core.user>: one row per user and an C<action>. Matching is by
C<login>, case-insensitively.

    create       login, name, kind (internal | portal, default internal),
                 groups (xml ids; internal only), partner (an existing
                 partner, "ref=C001" or "email=a@b.example", for a portal
                 user; absent: a partner is made from name and email),
                 email, company (name), lang, tz.
                 A portal user is made the way Odoo's portal wizard
                 makes one (portal.wizard + portal.wizard.user
                 action_grant_access), so its invitation rules apply
                 and its invitation email is sent; where the instance
                 has no wizard, res.users is created with the portal
                 group and no_reset_password. A portal login is the
                 partner's email address.
    password     password_file: a file (mode 0600) holding the
                 password. The value is read at apply; it is never in
                 the plan or the journal. The journal records the file
                 name and whether the password then authenticated.
    reset        Odoo's own reset email (action_reset_password).
    api-key      mint an API key as the user: password_file (the
                 user's password, which Odoo's identity check asks
                 for), key_file (a new 0600 file for the key), name
                 (the key's description), duration (days, where the
                 series offers the choice) or expiration (a date,
                 YYYY-MM-DD, taken as midnight UTC; or none, a key that
                 never expires; 18 and 19 only, where Odoo's
                 administrator may have either and a person's groups
                 limit the date; 16 and 17 keys never expire). With
                 neither, Odoo's first choice stands: one day on 18
                 and 19, the plan says so. Internal users, and portal
                 users where the instance's config parameter
                 portal.allow_api_keys is set (Odoo's portal module
                 allows them then; read, never written here).
                 key_only: yes, for a login that is (or is to end)
                 key-only: one run, whose every step reads the login's
                 state first: (1) two-factor off, as an administrator,
                 (2) the new key is minted into key_file, (3) with
                 revoke_old: yes the login's older keys of that name are
                 removed, (4) two-factor on again, with a new secret that
                 is not kept. A step that fails stops the run, and the
                 error says which step and what state the login is in
                 (two-factor on or off, key file written or not); planning
                 and applying again finishes what is left. A key_file that
                 already holds a working key is not minted again (step 2
                 is done). Without key_only, a login with two-factor on is
                 held two-factor-on, as it may be a person's.
    totp         two_factor: on | off. On: Odoo's own flow as the user
                 (password_file: the user's password, for the identity
                 check): auth_totp's enable wizard is opened over the
                 user's web session, its secret is read, the code for
                 it is computed here (RFC 6238, see L<Odoo::Ops::Totp>)
                 and the wizard's enable is called, so the account ends
                 as one a person has set up. The secret is then
                 forgotten: it is in no file, plan or journal, and the
                 account can be refused a password-only sign-in but
                 cannot be signed in to by this tool again. Off:
                 action_totp_disable, called over the connection's own
                 web session with the connection's secret as the
                 password (so the connection must be an administrator
                 whose secret is a password; a real API key does not
                 open a web session), because a user with two-factor on
                 cannot open a password session. Internal, active users
                 only; needs the auth_totp module.
    key-only     key_only: on | off. A login that holds an API key and
                 that no person signs in as (a connection, a service)
                 is made key-only: Odoo's two-factor is turned on
                 (as for totp, password_file is the login's password,
                 for the identity check) with a random secret that is
                 generated, confirmed once and forgotten, so nobody
                 holds a code. Odoo then accepts only the API key over
                 RPC, which skips the password hash (a cold check on 18
                 falls from about a second to the floor plus 20 to 100
                 ms), and refuses web sign-in. The plan says what it
                 makes impossible: web sign-in, and minting a key
                 without an administrator (the api-key action with
                 key_only: yes does the turning off and on in one run).
                 A portal login (a shop's visitor) may be made key-only
                 where the instance lets portal users hold API keys
                 (portal.allow_api_keys): Odoo asks only whether
                 two-factor is on (proved on 18, 07/12/2026).
                 Held no-key where the login holds no unexpired key;
                 already on is unchanged; not-applicable where the
                 instance has no auth_totp (it names the module).
                 Off: an administrator turns two-factor off, as for
                 totp off, and needs a config whose secret is the
                 administrator's password (credential = password, or an
                 api_key_file that holds the password): otherwise
                 held admin-password-needed. It is the only way back.
    api-key-revoke
                 revoke the user's keys of one description (name)
                 except the newest, as the user over a web session
                 (password_file): what rotating a key finishes with.
                 Odoo lets the owner remove a key; an administrator's
                 unlink of another user's key is refused by the
                 model's access list (read live on 16, 18 and 19);
                 one key of that name is unchanged. Internal users without two-factor.
    reset-take   take a password-reset link: link (the whole URL Odoo
                 mailed or showed, https://host/web/reset_password?
                 db=...&token=...) or token (the instance and database
                 are then the config's), password_file (a 0600 file
                 holding the password, or the path of one to make), and
                 optionally login (it must be the one the form names).
                 It is what a person's "forgot password" page does, so
                 it holds on every series: the form is read (GET), the
                 password is made (24 characters of a safe alphabet)
                 and written to password_file first, the form is
                 submitted (POST) and the password is proved by
                 signing in with it. The route is public: the row
                 needs no login of an administrator, only the
                 instance's url (and CA) in the config, and a plan or
                 apply of it makes no authenticated call. The token is
                 consumed by Odoo (the link stops working); the plan
                 is therefore irreversible, and a second use of the
                 same link is held C<invalid-token>. The journal
                 carries the login, the database, the file's path,
                 the uid read back and the first six characters of the
                 token; the plan file carries the link, because the
                 apply needs it, so a runs directory is as private as
                 the password file is. A signup link
                 (C</web/signup>) makes a user: it is held
                 C<not-a-reset-form>. C<oom-accounts take-reset> is
                 the workflow around this row.
    deactivate / activate
    groups       add and remove: lists of group xml ids.
    delete       login. Odoo's own C<unlink> on C<res.users>, for a user that
                 never did anything (a test login). The plan reads the user
                 and says whether it has ever signed in (C<login_date> and the
                 rows of C<res.users.log>), its partner, which stays (Odoo's
                 unlink does not remove it, and the result names it), and any
                 employee linked to it. There is no revert: a deleted user
                 cannot be made again as it was, and the plan says so. Odoo
                 decides what it refuses (records that depend on the user, the
                 superuser, the template and public users); a row it refuses
                 fails alone with Odoo's words and the other rows go on, with
                 or without C<--continue-on-error> (each delete is
                 independent). Two logins are refused before anything is
                 planned, C<refused/protected-user>: the login the config
                 signs in as, and the admin user (id 2, or the one
                 C<base.user_admin> names); archive those (C<deactivate>).

A row is a flat map (as for L<Odoo::Ops::Core::Import>): C<records>
in-process, or C<rows> as a C<.jsonl>, C<.json> or C<.csv> file (lists
in a cell are separated by C<;> or C<,>). No password is ever a row
value.

Every row lands in one bucket: C<create>, C<password>, C<reset>,
C<api-key>, C<api-key-revoke>, C<totp>, C<key-only>, C<reset-take>, C<deactivate>, C<activate>, C<groups>, C<delete>, C<unchanged>, or a
hold named for the reason: C<unknown-user>, C<exists>,
C<unknown-group>, C<unknown-partner>, C<ambiguous-partner>,
C<unknown-company>, C<no-email>, C<login-not-email>,
C<password-file-missing>, C<not-internal>, C<key-file-exists>,
C<no-totp>, C<no-key>, C<not-applicable>, C<admin-password-needed>, C<inactive-user>, C<two-factor-on>, C<invalid-token>, C<not-a-reset-form>,
C<url-mismatch>, C<db-mismatch>, C<login-mismatch>, C<needs-login>, C<invalid>, C<held-flag>.

A re-run is quiet: a password that already authenticates and a key file
whose key already authenticates are C<unchanged>.

A password row may follow the create row of the same login in one file:
the password change depends on the create, as a line depends on its
header in C<core.import>, and the user's id is bound at apply. Every
other action on a user an earlier row of the file creates is held
C<unknown-user> (the reason says so): plan it after the apply. A
password row is planned without the "already authenticates" test for
such a user, which cannot be made before the user exists.

=cut

sub op_name ($class) { 'core.user' }
sub summary ($class) { 'Create, secure and manage users and portal users through Odoo\'s own flows' }
sub pack    ($class) { undef }
# What a plan of this operation sorts rows into (oom-ops describe prints them;
# t/99-declared-buckets.t checks them against what the tests plan).
sub buckets ($class) {
    return [
        { name => 'create', meaning => 'a user is made (internal, or a portal user for an existing partner)' },
        { name => 'new-partner', meaning => 'the partner a portal user needs is made first' },
        { name => 'password', meaning => 'a password is set from a 0600 file; its value is never in the plan' },
        { name => 'reset', meaning => 'Odoo\'s own password-reset email is sent' },
        { name => 'api-key', meaning => 'an API key is made and written to a 0600 file' },
        { name => 'api-key-revoke', meaning => 'the user\'s API keys are removed' },
        { name => 'totp', meaning => 'two-factor is turned on or off for the user' },
        { name => 'key-only', meaning => 'a login is made key-only (two-factor on, nobody holds a code: only its API key signs in over RPC, no web sign-in) or released (two-factor off)' },
        { name => 'reset-take', meaning => 'a password-reset link is taken: the password is set through Odoo\'s own reset page, from a file; the link is consumed' },
        { name => 'deactivate', meaning => 'the user is archived (row: {"action":"deactivate","login":"ana@acme.example"})' },
        { name => 'activate', meaning => 'the user is restored' },
        { name => 'groups', meaning => 'the user\'s groups are written' },
        { name => 'delete', meaning => 'the user is deleted through Odoo\'s unlink (row: {"action":"delete","login":"oomu123-test"}); the partner stays; there is no revert' },
        { name => 'unchanged', meaning => 'the user already matches' },
    ];
}
sub holds ($class) {
    return [
        { name => 'unknown-user', meaning => 'the login names no user' },
        { name => 'exists', meaning => 'a user with this login (or for this partner) exists already, or an earlier row of the file creates it' },
        { name => 'unknown-group', meaning => 'a group does not exist' },
        { name => 'unknown-partner', meaning => 'the partner a portal user is for is not found' },
        { name => 'ambiguous-partner', meaning => 'the partner key matches more than one partner' },
        { name => 'unknown-company', meaning => 'no company has that name' },
        { name => 'no-email', meaning => 'the user (a reset) or the portal partner has no email address' },
        { name => 'login-not-email', meaning => 'a portal login must be the partner\'s email address' },
        { name => 'password-file-missing', meaning => 'the password file the row names is missing, empty or unusable: readable by group or other (chmod 600), or not readable by this user; the hold reason says which' },
        { name => 'not-internal', meaning => 'the user is a portal user; two-factor and key removal are for internal users, and a key or key-only only where the config parameter portal.allow_api_keys is set' },
        { name => 'key-file-exists', meaning => 'key_file exists and its key does not authenticate the user; remove it to mint a new one' },
        { name => 'no-totp', meaning => 'this instance has no two-factor (auth_totp is not installed)' },
        { name => 'no-key', meaning => 'key-only on: the login holds no unexpired API key, so it would be left with no way in; mint one first' },
        { name => 'not-applicable', meaning => 'key-only needs the auth_totp module (Odoo\'s two-factor), which this instance has not installed' },
        { name => 'admin-password-needed', meaning => 'key-only off, or a key-only rotation: an administrator\'s web session opens only with the password, and the config\'s secret is not one' },
        { name => 'inactive-user', meaning => 'the user is archived and cannot sign in to set two-factor up; activate it first' },
        { name => 'two-factor-on', meaning => 'two-factor is on, so the password session an API key is made or removed in cannot open; turn it off first' },
        { name => 'invalid-token', meaning => 'reset-take: Odoo says the signup token is invalid (unknown, used already or expired: the page does not say which)' },
        { name => 'not-a-reset-form', meaning => 'reset-take: the URL answers but is not the password-reset form (a signup link, a 404, a login page)' },
        { name => 'url-mismatch', meaning => 'reset-take: the link names another instance than the config\'s url' },
        { name => 'db-mismatch', meaning => 'reset-take: the link names another database than the config\'s' },
        { name => 'needs-login', meaning => 'reset-take: the series\' reset form does not name the user (19), and the row gives no login' },
        { name => 'login-mismatch', meaning => 'reset-take: the login the row gives is not the one the form names' },
        { name => 'invalid', meaning => 'the row is malformed: no action or login, an unknown action, a secret in the row, a value that does not fit' },
        { name => 'held-flag', meaning => 'the source flagged the row as held' },
    ];
}

sub params ($class) {
    {   records => { type => 'json', help => 'in-process rows (a list) - for a program, not the command line' },
        rows    => { type => 'path', help => 'rows file: .jsonl, .json (a list) or .csv; one row per user with an action, for example {"action":"deactivate","login":"ana@acme.example"} (archives the user), or {"action":"create","login":"ana@acme.example","name":"Ana","groups":["base.group_user"]} then {"action":"password","login":"ana@acme.example","password_file":"/run/keys/ana.pw"} in the same file' },
    };
}

# the models a row can touch are known; the apply scope is therefore fixed
sub read_scope ($class) {
    {   'res.users'       => [qw(search search_read)],
        'res.partner'     => ['search_read'],
        'res.company'     => ['search_read'],
        'ir.model.data'   => ['search_read'],
        'res.users.apikeys' => ['search_read'],
        'ir.config_parameter' => ['search_read'],
        'res.users.log'   => ['search_count'],
        'hr.employee'     => ['search_read'],
        'res.users.role.line' => ['search_read'],
    };
}

sub write_scope ($class) {
    {   'res.users'      => [qw(create write unlink read search action_reset_password action_totp_enable_wizard action_totp_disable)],
        'res.partner'    => [qw(create search_read)],
        'portal.wizard'      => [qw(create)],
        'portal.wizard.user' => [qw(search_read write action_grant_access)],
        'res.users.apikeys.description' => [qw(create make_key)],
        'res.users.apikeys'             => [qw(search_read remove)],
        'res.users.identitycheck'       => [qw(write run_check)],
        'auth_totp.wizard'              => [qw(read write enable)],
    };
}

my %ACTION = map { $_ => 1 } qw(create password reset api-key api-key-revoke totp key-only reset-take deactivate activate groups delete);

sub plan ($self) {
    my @in = grep { defined $self->param($_) } qw(records rows);
    Odoo::Error->throw( kind => 'usage', message => 'core.user: give exactly one of records, rows (got ' . ( @in ? "@in" : 'none' ) . ')' )
        if @in != 1;
    my $rows = Odoo::Ops::Rows->load( 'core.user', map { $_ => $self->param($_) } @in );

    # a reset-take row is the public reset page and needs no authenticated call:
    # the users are read only when some row is about a user
    my @about = grep { lc( _s( ref $_->{values} eq 'HASH' ? $_->{values}{action} : undef ) // '' ) ne 'reset-take' } @$rows;
    my ( $users, $gfield );
    if (@about) {
        $users  = $self->model('res.users');
        $gfield = $users->fields->{group_ids} ? 'group_ids' : 'groups_id';
        $self->{gfield} = $gfield;
        $self->{portal_wizard} = eval { $self->model('portal.wizard')->fields; $self->model('portal.wizard.user')->fields; 1 } ? 1 : 0;
    }

    # one read of every login named, archived included; matched exactly (no case) here
    my %logins = map { lc( _s( $_->{values}{login} ) // '' ) => 1 } @about;
    delete $logins{''};
    my %have;
    if (%logins) {
        my @terms  = map { [ 'login', '=ilike', $_ ] } sort keys %logins;
        my @domain = ( ('|') x ( @terms - 1 ), @terms );
        my $found  = $users->search_read( [ @domain, [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ],
            [ 'login', 'name', 'active', 'share', 'email', 'partner_id', $gfield, ( $users->fields->{totp_enabled} ? 'totp_enabled' : () ),
              ( $users->fields->{login_date} && grep( { lc( _s( ref $_->{values} eq 'HASH' ? $_->{values}{action} : undef ) // '' ) eq 'delete' } @about ) ? 'login_date' : () ) ] );
        $have{ lc $_->{login} } = $_ for @$found;
    }

    my $plan = $self->new_plan( input_count => scalar @$rows );
    $plan->note( 'core.user: ' . scalar(@$rows) . ' rows' . ( @about ? '; ' . ( $self->{portal_wizard} ? 'portal users through the portal wizard' : 'no portal wizard on this instance: portal users are created directly with the portal group' ) : '' ) );
    $plan->note('reset-take: Odoo\'s public reset page, so no administrator credential is used; the signup token is consumed and the link stops working')
        if @about < @$rows;
    for my $row (@$rows) {
        $self->_plan_row( $plan, $row, \%have );
    }
    # Odoo 18 and later mail the user whose password is written ("Security Update: Password Changed", mail.res_users
    # _notify_security_setting_update); no context key silences it (read in the 18.0 source), so the plan says so.
    my $sets = grep { $_->{bucket} eq 'password' || $_->{bucket} eq 'reset-take' } @{ $plan->changes };
    $plan->note("Odoo mails each of the $sets user(s) whose password is set a \"Security Update: Password Changed\" message; no context silences it, so a login with an email address on an instance with an outgoing mail server gets it")
        if $sets && $self->client->server_series >= 18;
    return $plan;
}

sub _hold ($plan, $bucket, $row, $reason) {
    $plan->add( bucket => $bucket, action => 'hold', key => "src:$row->{key}", reason => $reason );
}

# a string, trimmed; undef for what Odoo calls empty (false arrives as 0)
sub _s ($v) {
    return undef if !defined $v || ref $v;
    my $t = $v =~ s/^\s+|\s+\z//gr;
    return $t eq '0' ? undef : $t;
}

# on / yes / true / 1 is true; anything else false
sub _flag ($v) {
    my $s = lc( _s($v) // '' );
    return $s =~ /^(on|1|yes|true)\z/ ? 1 : 0;
}

sub _list ($v) {
    return [] if !defined $v;
    return [ grep { defined && length } map { _s($_) } @$v ] if ref $v eq 'ARRAY';
    return [ grep { length } map { _s($_) } split /\s*[;,]\s*/, $v ];
}

sub _plan_row ($self, $plan, $row, $have) {
    return _hold( $plan, 'invalid', $row, $row->{error} ) if defined $row->{error};
    if ( my $h = $row->{held} ) { return _hold( $plan, 'held-flag', $row, $h ) }
    my $v = $row->{values};
    return _hold( $plan, 'invalid', $row, 'no values' ) if ref $v ne 'HASH';
    for my $secret (qw(password passwd)) {
        return _hold( $plan, 'invalid', $row, "a row never carries '$secret'; name a password_file" ) if exists $v->{$secret};
    }
    my $action = lc( _s( $v->{action} ) // '' );
    return _hold( $plan, 'invalid', $row, 'row has no action (' . join( ', ', sort keys %ACTION ) . ')' ) if $action eq '';
    return _hold( $plan, 'invalid', $row, "unknown action '$action' (" . join( ', ', sort keys %ACTION ) . ')' ) if !$ACTION{$action};
    return $self->_plan_reset_take( $plan, $row, $v ) if $action eq 'reset-take';
    my $login = _s( $v->{login} );
    return _hold( $plan, 'invalid', $row, 'row has no login' ) if !defined $login || $login eq '';

    my $cur = $have->{ lc $login };
    if ( $action eq 'create' ) {
        return _hold( $plan, 'exists', $row, "an earlier row of this file creates '$login'" ) if !$cur && $self->{creating}{ lc $login }++;
        my $n = @{ $plan->changes };
        my $r = $self->_plan_create( $plan, $row, $v, $login, $cur );
        # only a create row that was planned, not held, makes the user a later row cannot yet name
        $self->{created}{ lc $login } = 1 if !$cur && @{ $plan->changes } > $n && $plan->changes->[-1]{action} ne 'hold';
        return $r;
    }

    # A user an earlier create row of this file makes is not there at plan time. A password row for it is
    # planned to depend on that create (resolved at apply, as a line depends on its header in core.import);
    # any other action waits for a second plan, and its hold says so.
    if ( !$cur && $self->{created}{ lc $login } ) {
        return $self->_plan_password_after_create( $plan, $row, $v, $login ) if $action eq 'password';
        return _hold( $plan, 'unknown-user', $row, "no user '$login' yet: an earlier row of this file creates it; plan the $action row after the apply" );
    }
    return _hold( $plan, 'unknown-user', $row, "no user '$login'" ) if !$cur;

    my $key = "user:$login";
    if ( $action eq 'deactivate' || $action eq 'activate' ) {
        my $want = $action eq 'activate' ? 1 : 0;
        return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => $want ? 'already active' : 'already inactive' )
            if ( $cur->{active} ? 1 : 0 ) == $want;
        return $plan->add( bucket => $action, action => 'write', model => 'res.users', id => $cur->{id}, key => $key,
            vals => { active => $want ? JSON::PP::true : JSON::PP::false }, before => { active => $cur->{active} },
            readback => ['active'] );
    }
    return $self->_plan_delete( $plan, $row, $login, $cur ) if $action eq 'delete';
    if ( $action eq 'groups' ) {
        my ( @add, @rm, @unknown );
        for my $x ( @{ _list( $v->{add} ) } ) {
            my $id = $self->_group_id($x);
            defined $id ? push @add, $id : push @unknown, $x;
        }
        for my $x ( @{ _list( $v->{remove} ) } ) {
            my $id = $self->_group_id($x);
            defined $id ? push @rm, $id : push @unknown, $x;
        }
        return _hold( $plan, 'unknown-group', $row, 'unknown group ' . join( ', ', @unknown ) ) if @unknown;
        return _hold( $plan, 'invalid', $row, 'groups needs add or remove' ) if !@add && !@rm;
        my $gf   = $self->{gfield};
        my %held = map { $_ => 1 } @{ $cur->{$gf} // [] };
        my @cmd  = ( ( map { [ 4, $_, 0 ] } grep { !$held{$_} } @add ), ( map { [ 3, $_, 0 ] } grep { $held{$_} } @rm ) );
        return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => 'groups already as asked' ) if !@cmd;
        # the groups are read back and held to what was asked; the names are for the words that say which did not take
        my %names = (map { $_ => $self->{group_name}{$_} } grep { defined $self->{group_name}{$_} } @add, @rm );
        if ( my $roles = $self->_enabled_roles( $cur->{id} ) ) {
            $plan->note( "$key: $login holds $roles enabled role line" . ( $roles == 1 ? '' : 's' ) . "; with base_user_role installed the user's groups come from the roles, a group added directly is reset by the module's write (the apply then reports it not verified); change the role, or add the group to it" );
        }
        return $plan->add( bucket => 'groups', action => 'write', model => 'res.users', id => $cur->{id}, key => $key,
            vals => { $gf => \@cmd }, before => { $gf => $cur->{$gf} }, readback => [$gf], ( %names ? ( names => { $gf => { %names } } ) : () ) );
    }
    if ( $action eq 'reset' ) {
        my $email = _s( $cur->{email} );
        return _hold( $plan, 'no-email', $row, "user '$login' has no email address for the reset message" ) if !defined $email || $email eq '';
        return $plan->add( bucket => 'reset', action => 'call', model => 'res.users', method => 'action_reset_password', ids => [ $cur->{id} ],
            key => $key, reason => "Odoo's reset email to $email" );
    }
    if ( $action eq 'password' ) {
        my $pw = $self->_secret( $v->{password_file}, 'password_file' );
        return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
        return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => 'the password in the file already authenticates' )
            if _password_authenticates( $self->client, $login, $pw->{secret}, $cur->{id} );
        return $plan->add( bucket => 'password', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
            kind => 'password', key => $key, login => $cur->{login}, password_file => $v->{password_file}, calls => [ [ 'res.users', 'write' ] ],
            reason => 'sets the password from the file; the value is not in the plan' );
    }
    return $self->_plan_totp( $plan, $row, $v, $login, $cur ) if $action eq 'totp';
    return $self->_plan_key_only( $plan, $row, $v, $login, $cur ) if $action eq 'key-only';
    return $self->_plan_revoke( $plan, $row, $v, $login, $cur ) if $action eq 'api-key-revoke';
    # api-key
    return _hold( $plan, 'not-internal', $row, "user '$login' is a portal user, and this instance's config parameter portal.allow_api_keys is not set: Odoo gives API keys to internal users only unless it is (Settings, Portal: Customer Account, API keys)" )
        if $cur->{share} && !$self->_portal_keys_allowed;
    return _hold( $plan, 'invalid', $row, 'api-key needs key_file' ) if !defined _s( $v->{key_file} ) || _s( $v->{key_file} ) eq '';
    my $pw = $self->_secret( $v->{password_file}, 'password_file' );
    return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    my $kf = _s( $v->{key_file} );
    my $konly = _flag( $v->{key_only} ) ? 1 : 0;
    my $minted = 0;    # key-only: key_file already holds a key that works, so the mint is done
    if ( -e $kf ) {
        my $k = $self->_secret( $kf, 'key_file' );
        my $works = defined $k->{secret} && _authenticates( $self->client, $login, $k->{secret}, $cur->{id} );
        return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => 'key_file already holds a key that authenticates' )
            if $works && !$konly;
        return _hold( $plan, 'key-file-exists', $row, "key_file $kf exists and its key does not authenticate '$login'; remove it to mint a new key" )
            if !$works;
        $minted = 1;
    }
    return _hold( $plan, 'two-factor-on', $row, "user '$login' has two-factor on and cannot open the password session a key is minted in; turn it off first (if it is a key-only login, give key_only: yes and the rotation turns it off and on in one run)" )
        if $cur->{totp_enabled} && !$konly;
    return $self->_plan_rotate( $plan, $row, $v, $login, $cur, $kf, $minted ) if $konly;
    my $dur = _s( $v->{duration} );
    return _hold( $plan, 'invalid', $row, "duration '$dur' is not a number of days" ) if defined $dur && $dur ne '' && $dur !~ /^-?\d+\z/;
    my $series = $self->client->server_series;
    my $exp = _s( $v->{expiration} );
    if ( defined $exp && $exp ne '' ) {
        return _hold( $plan, 'invalid', $row, 'give duration or expiration, not both' ) if defined $dur && $dur ne '';
        $exp = lc $exp if $exp =~ /^none\z/i;
        return _hold( $plan, 'invalid', $row, "expiration '$exp' is neither a date (YYYY-MM-DD) nor none" ) if $exp ne 'none' && $exp !~ /^\d{4}-\d\d-\d\d\z/;
        return _hold( $plan, 'invalid', $row, "Odoo $series gives its API keys no expiry: a key made there never expires, so expiration $exp has nothing to set (leave it out, or none)" )
            if $series < 18 && $exp ne 'none';
        $exp = undef if $series < 18;    # none: what a key there is
        if ( defined $exp && $exp ne 'none' ) {
            my @t = gmtime;
            my $today = sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
            return _hold( $plan, 'invalid', $row, "expiration $exp is not after today ($today, UTC)" ) if $exp le $today;
        }
    }
    $plan->note( 'api-key: no duration or expiration given: Odoo ' . $series . " gives the key its first choice, one day (it stops working at the next midnight); give expiration (a date, or none where the user is an administrator) or duration (days, as the user's groups allow)" )
        if $series >= 18 && !$self->{noted_expiry}++ && !( defined $dur && $dur ne '' ) && !( defined $exp && $exp ne '' );
    return $plan->add( bucket => 'api-key', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
        kind => 'api-key', key => $key, login => $cur->{login}, password_file => $v->{password_file}, key_file => $kf,
        calls => [ [ 'res.users.apikeys.description', 'create' ], [ 'res.users.apikeys.description', 'make_key' ], _identity_calls( $self->client->server_series ) ],
        description => _s( $v->{name} ) // 'oom', ( defined $dur && $dur ne '' ? ( duration => $dur ) : () ),
        ( defined $exp && $exp ne '' ? ( expiration => $exp ) : () ),
        reason => 'mints a key as the user over a web session; the key goes to key_file only' );
}

# A key-only login's key, in one run (perf-53): two-factor off, mint, revoke the older keys where asked, two-factor on.
# The plan reads the state to say what is left to do; the apply reads it again, step by step, so a run that stopped
# is finished by planning again (or by applying the same plan again).
sub _plan_rotate ($self, $plan, $row, $v, $login, $cur, $kf, $minted) {
    my $key = "user:$login";
    return _hold( $plan, 'not-applicable', $row, $self->_no_totp_reason ) if !$self->model('res.users')->fields->{totp_enabled};
    # Odoo asks only totp_enabled for API-key-only RPC (auth_totp _rpc_api_keys_only), so a portal user may be key-only where it may hold a key
    return _hold( $plan, 'not-internal', $row, "user '$login' is a portal user, and this instance's config parameter portal.allow_api_keys is not set: a portal user holds API keys only where it is" )
        if $cur->{share} && !$self->_portal_keys_allowed;
    return _hold( $plan, 'inactive-user', $row, "user '$login' is inactive and cannot sign in to mint a key; activate it first" ) if !$cur->{active};
    my $dur = _s( $v->{duration} );
    return _hold( $plan, 'invalid', $row, "duration '$dur' is not a number of days" ) if defined $dur && $dur ne '' && $dur !~ /^-?\d+\z/;
    my $series = $self->client->server_series;
    my $exp = _s( $v->{expiration} );
    if ( !$minted && defined $exp && $exp ne '' ) {
        return _hold( $plan, 'invalid', $row, 'give duration or expiration, not both' ) if defined $dur && $dur ne '';
        $exp = lc $exp if $exp =~ /^none\z/i;
        return _hold( $plan, 'invalid', $row, "expiration '$exp' is neither a date (YYYY-MM-DD) nor none" ) if $exp ne 'none' && $exp !~ /^\d{4}-\d\d-\d\d\z/;
        return _hold( $plan, 'invalid', $row, "Odoo $series gives its API keys no expiry: a key made there never expires, so expiration $exp has nothing to set (leave it out, or none)" )
            if $series < 18 && $exp ne 'none';
        $exp = undef if $series < 18;
        if ( defined $exp && $exp ne 'none' ) {
            my @t = gmtime;
            my $today = sprintf '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3];
            return _hold( $plan, 'invalid', $row, "expiration $exp is not after today ($today, UTC)" ) if $exp le $today;
        }
    }
    my $name   = _s( $v->{name} ) // 'oom';
    my $revoke = _flag( $v->{revoke_old} ) ? 1 : 0;
    my $named  = $revoke ? scalar @{ $self->_keys_held( $cur->{id}, name => $name, expired => 1 ) } : 0;
    my $do_revoke = $revoke && $named >= ( $minted ? 2 : 1 ) ? 1 : 0;
    my $on = $cur->{totp_enabled} ? 1 : 0;
    my $off_needed = $on && ( !$minted || $do_revoke );
    return _hold( $plan, 'admin-password-needed', $row, "turning two-factor off to mint a key for '$login' needs an administrator's web session, which opens with the password: use a config whose credential is password, or whose api_key_file holds the administrator's password" )
        if $off_needed && !$self->_admin_session_ok;
    return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => 'key-only: key_file holds a working key and two-factor is on' )
        if $on && $minted && !$do_revoke;
    my $pw = $self->_secret( $v->{password_file}, 'password_file' );
    return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    $plan->note( "api-key key_only: for a key-only login the run turns two-factor off (as an administrator), mints the key, removes the older keys of the same name where revoke_old is set, and turns two-factor on again with a secret that is not kept; if a step fails the error names the state and planning again finishes the rest" )
        if !$self->{noted_rotate}++;
    $plan->note( 'api-key: no duration or expiration given: Odoo ' . $series . " gives the key its first choice, one day (it stops working at the next midnight); give expiration (a date, or none where the user is an administrator) or duration (days, as the user's groups allow)" )
        if $series >= 18 && !$minted && !$self->{noted_expiry}++ && !( defined $dur && $dur ne '' ) && !( defined $exp && $exp ne '' );
    my @steps = ( ( $off_needed ? ('two-factor off') : () ), ( $minted ? () : ('mint the key') ), ( $do_revoke ? ('remove the older keys') : () ), ( $on && !$off_needed ? () : ('two-factor on') ) );
    return $plan->add( bucket => 'api-key', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
        kind => 'api-key', key_only => 1, key => $key, login => $cur->{login}, password_file => $v->{password_file}, key_file => $kf,
        revoke_old => $revoke,
        calls => [ [ 'res.users', 'read' ], [ 'res.users', 'action_totp_disable' ], [ 'res.users', 'action_totp_enable_wizard' ],
            [ 'res.users.apikeys.description', 'create' ], [ 'res.users.apikeys.description', 'make_key' ],
            [ 'res.users.apikeys', 'search_read' ], [ 'res.users.apikeys', 'remove' ],
            [ 'auth_totp.wizard', 'read' ], [ 'auth_totp.wizard', 'enable' ], ( $series < 19 ? ( [ 'auth_totp.wizard', 'write' ] ) : () ),
            _identity_calls($series) ],
        description => $name, ( defined $dur && $dur ne '' ? ( duration => $dur ) : () ), ( defined $exp && $exp ne '' ? ( expiration => $exp ) : () ),
        reason => 'key-only rotation: ' . join( ', then ', @steps ) . '; the key goes to key_file only, the two-factor secret is not kept' );
}

# the sentence for an instance that has no auth_totp
sub _no_totp_reason ($self) {
    return 'key-only needs the auth_totp module (Odoo\'s two-factor), which this instance (Odoo ' . $self->client->server_series . ') has not installed: install auth_totp, then plan again';
}

# the keys a user holds, unexpired unless expired => 1 asks for every one; name narrows to one description
sub _keys_held ($self, $uid, %o) {
    my $keys = $self->model('res.users.apikeys');
    my $dated = $keys->fields->{expiration_date} ? 1 : 0;
    my $rows = $keys->search_read( [ [ 'user_id', '=', $uid ], ( defined $o{name} ? ( [ 'name', '=', $o{name} ] ) : () ) ],
        [ 'name', ( $dated ? ('expiration_date') : () ) ] );
    return $rows if $o{expired} || !$dated;
    my @t = gmtime;
    my $now = sprintf '%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, @t[ 3, 2, 1, 0 ];
    return [ grep { my $e = $_->{expiration_date}; !defined $e || ref $e || !$e || $e gt $now } @$rows ];
}

# An administrator's web session, which opens with the password (Odoo's web login refuses an API key): true when the
# config's secret opens one. Asked once per run; the session is closed at once.
sub _admin_session_ok ($self) {
    return $self->{admin_session} if defined $self->{admin_session};
    my $web = eval { $self->client->own_web_session };
    eval { $web->destroy } if $web;
    return $self->{admin_session} = $web ? 1 : 0;
}

# Odoo's portal module lets a portal user make an API key when the config
# parameter portal.allow_api_keys holds any value (its check is the value's
# truth, read in the source of 16 to 19). Not readable, or unset: not allowed.
sub _portal_keys_allowed ($self) {
    return $self->{portal_keys} if defined $self->{portal_keys};
    my $rows = eval { $self->model('ir.config_parameter')->search_read( [ [ 'key', '=', 'portal.allow_api_keys' ] ], ['value'] ) };
    my $v = ref $rows eq 'ARRAY' && @$rows ? $rows->[0]{value} : undef;
    return $self->{portal_keys} = ( defined $v && !ref $v && $v ne '' ) ? 1 : 0;
}

# --- delete ------------------------------------------------------------------

# Odoo's unlink of a user that never did anything. The plan reads the facts a
# person decides on (signed in or not, the partner that stays, the employee
# linked); Odoo decides what it refuses. Two logins are not planned at all.
sub _plan_delete ($self, $plan, $row, $login, $cur) {
    my $me  = $self->client->uid;
    my $adm = $self->model('ir.model.data')->search_read( [ [ 'module', '=', 'base' ], [ 'name', '=', 'user_admin' ], [ 'model', '=', 'res.users' ] ], ['res_id'] );
    my %protected = ( 2 => 'the admin user', ( @$adm ? ( $adm->[0]{res_id} => 'the admin user (base.user_admin)' ) : () ) );
    Odoo::Error->throw( kind => 'refused', code => 'protected-user',
        message => "core.user: delete of '$cur->{login}' (res.users $cur->{id}) refused: it is the login this config signs in as",
        fix => 'delete it from another login, or archive it with deactivate' ) if defined $me && $cur->{id} == $me;
    Odoo::Error->throw( kind => 'refused', code => 'protected-user',
        message => "core.user: delete of '$cur->{login}' (res.users $cur->{id}) refused: it is $protected{ $cur->{id} }, which Odoo and its records depend on",
        fix => 'archive it with deactivate instead' ) if $protected{ $cur->{id} };

    my $key = "user:$login";
    my $users = $self->model('res.users');
    my $seen = $cur->{login_date};
    $seen = undef if !defined $seen || ref $seen || $seen eq '' || $seen eq '0';
    my $logs = eval { $self->model('res.users.log')->search_count( [ [ 'create_uid', '=', $cur->{id} ] ] ) };
    my $signed = defined $seen ? "has signed in (latest $seen" . ( $logs ? ", $logs log row(s)" : '' ) . ')'
        : $logs ? "has $logs sign-in log row(s)"
        : 'has never signed in' . ( $users->fields->{login_date} ? '' : ' (login_date is not readable here; the sign-in log is empty)' );
    my $emps = eval { $self->model('hr.employee')->search_read( [ [ 'user_id', '=', $cur->{id} ] ], ['name'], context => { active_test => JSON::PP::false } ) };
    my @emp  = ref $emps eq 'ARRAY' ? @$emps : ();
    my $emp_text = @emp ? '; linked employee ' . join( ', ', map { "$_->{id} ($_->{name})" } @emp ) . ' (its user link is Odoo\'s to clear or refuse)' : '';
    my $partner = ref $cur->{partner_id} eq 'ARRAY' ? $cur->{partner_id} : undef;
    my $ptext = $partner ? "its partner $partner->[0] ($partner->[1]) stays: Odoo's unlink does not remove it" : 'no partner is read';
    return $plan->add( bucket => 'delete', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
        kind => 'delete', key => $key, login => $cur->{login}, independent => 1,
        before => { login => $cur->{login}, name => $cur->{name}, active => $cur->{active}, ( $partner ? ( partner_id => $partner ) : () ) },
        vals => { partner_id => $partner, employees => [ map { { id => $_->{id}, name => $_->{name} } } @emp ], signed_in => defined $seen ? 1 : 0, login_date => $seen, log_rows => $logs // 0 },
        calls => [ [ 'res.users', 'unlink' ], [ 'res.users', 'read' ], [ 'res.partner', 'search_read' ] ],
        line => "res.users $cur->{id} ($cur->{login}): delete; $signed; $ptext$emp_text; there is no revert",
        reason => "Odoo's unlink of user '$cur->{login}', which $signed; $ptext$emp_text; a deleted user cannot be made again as it was" );
}

sub _apply_delete ($class, $client, $c) {
    my $users = $client->model('res.users');
    $users->unlink( $c->{id} );
    my $rows = eval { $users->read( [ $c->{id} ], ['display_name'] ) };
    my $err  = $@;
    my $gone = !$err ? !@{ $rows // [] } : ( Scalar::Util::blessed($err) && $err->isa('Odoo::Error') && ( $err->fault_category // '' ) eq 'missing' );
    die $err if $err && !$gone;
    Odoo::Error->throw( kind => 'fault', message => "res.users $c->{id} ($c->{login}) is still there after unlink" ) if !$gone;
    my $pid = ref $c->{vals}{partner_id} eq 'ARRAY' ? $c->{vals}{partner_id}[0] : undef;
    my $left;
    if ( defined $pid ) {
        my $p = $client->model('res.partner')->search_read( [ [ 'id', '=', $pid ] ], [ 'name', 'active' ], context => { active_test => JSON::PP::false } );
        $left = @$p ? { id => $pid, name => $p->[0]{name}, active => ( $p->[0]{active} ? JSON::PP::true : JSON::PP::false ) } : { id => $pid, gone => JSON::PP::true };
    }
    my $says = "res.users $c->{id} ($c->{login}) deleted"
        . ( $left ? ( $left->{gone} ? "; its partner $pid is gone too" : "; partner $left->{id} ($left->{name}) is left behind" . ( $left->{active} ? '' : ', archived' ) ) : '' );
    return { id => $c->{id}, returned => { deleted => JSON::PP::true, login => $c->{login}, says => $says, ( $left ? ( partner_left => $left ) : () ) },
        after => { id => $c->{id}, absent => JSON::PP::true } };
}

# --- api-key-revoke ----------------------------------------------------------

# the identity check Odoo asks for before a key or two-factor change: 16 to 18 write the password to the wizard, 19 sends it in the context
sub _identity_calls ($series) {
    return ( [ 'res.users.identitycheck', 'run_check' ], ( $series < 19 ? ( [ 'res.users.identitycheck', 'write' ] ) : () ) );
}

sub _plan_revoke ($self, $plan, $row, $v, $login, $cur) {
    my $key  = "user:$login";
    my $name = _s( $v->{name} );
    return _hold( $plan, 'invalid', $row, 'api-key-revoke needs name (the keys\' description)' ) if !defined $name || $name eq '';
    return _hold( $plan, 'not-internal', $row, "user '$login' is a portal user; Odoo gives API keys to internal users only" ) if $cur->{share};
    return _hold( $plan, 'two-factor-on', $row, "user '$login' has two-factor on and cannot open the password session a key is removed in" ) if $cur->{totp_enabled};
    my $pw = $self->_secret( $v->{password_file}, 'password_file' );
    return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    my $keys = $self->model('res.users.apikeys')->search_read( [ [ 'user_id', '=', $cur->{id} ], [ 'name', '=', $name ] ], ['name'] );
    my @ids = sort { $a <=> $b } map { $_->{id} } @$keys;
    return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => scalar(@ids) . " key(s) named '$name'; none to revoke" )
        if @ids < 2;
    pop @ids;    # the newest stays
    return $plan->add( bucket => 'api-key-revoke', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
        kind => 'api-key-revoke', key => $key, login => $cur->{login}, password_file => $v->{password_file}, key_ids => \@ids, description => $name,
        calls => [ [ 'res.users.apikeys', 'remove' ], [ 'res.users.apikeys', 'search_read' ], _identity_calls( $self->client->server_series ) ],
        reason => "removes key(s) @ids named '$name' as the user; the newest stays" );
}

# --- totp ------------------------------------------------------------------

sub _plan_totp ($self, $plan, $row, $v, $login, $cur) {
    my $key = "user:$login";
    my $raw = lc( _s( $v->{two_factor} ) // '' );
    my $want = $raw =~ /^(on|1|yes|true)\z/ ? 1 : $raw =~ /^(off|0|no|false)\z/ ? 0 : undef;
    return _hold( $plan, 'invalid', $row, "totp needs two_factor on or off, got '$raw'" ) if !defined $want;
    return _hold( $plan, 'no-totp', $row, 'this instance has no two-factor (the auth_totp module is not installed)' )
        if !$self->model('res.users')->fields->{totp_enabled};
    return _hold( $plan, 'not-internal', $row, "user '$login' is a portal user; two-factor is set up here for internal users only" ) if $cur->{share};
    my $now = $cur->{totp_enabled} ? 1 : 0;
    return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => $want ? 'two-factor already on' : 'two-factor already off' )
        if $now == $want;
    if ( !$want ) {
        return $plan->add( bucket => 'totp', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
            kind => 'totp', two_factor => 'off', key => $key, login => $cur->{login},
            calls => [ [ 'res.users', 'action_totp_disable' ], [ 'res.users', 'read' ], _identity_calls( $self->client->server_series ) ],
            reason => 'turns two-factor off through action_totp_disable over the connection\'s own web session' );
    }
    return _hold( $plan, 'inactive-user', $row, "user '$login' is inactive and cannot sign in to set two-factor up; activate it first" ) if !$cur->{active};
    my $pw = $self->_secret( $v->{password_file}, 'password_file' );
    return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    return $plan->add( bucket => 'totp', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
        kind => 'totp', two_factor => 'on', key => $key, login => $cur->{login}, password_file => $v->{password_file},
        calls => [ [ 'res.users', 'action_totp_enable_wizard' ], [ 'res.users', 'read' ], [ 'auth_totp.wizard', 'read' ], [ 'auth_totp.wizard', 'enable' ],
            ( $self->client->server_series < 19 ? ( [ 'auth_totp.wizard', 'write' ] ) : () ), _identity_calls( $self->client->server_series ) ],
        reason => 'turns two-factor on through auth_totp\'s own wizard as the user; the secret is not kept' );
}

sub _plan_key_only ($self, $plan, $row, $v, $login, $cur) {
    my $key = "user:$login";
    my $raw = lc( _s( $v->{key_only} ) // '' );
    my $want = $raw =~ /^(on|1|yes|true)\z/ ? 1 : $raw =~ /^(off|0|no|false)\z/ ? 0 : undef;
    return _hold( $plan, 'invalid', $row, "key-only needs key_only on or off, got '$raw'" ) if !defined $want;
    return _hold( $plan, 'not-applicable', $row, $self->_no_totp_reason ) if !$self->model('res.users')->fields->{totp_enabled};
    # Odoo asks only totp_enabled for API-key-only RPC (auth_totp _rpc_api_keys_only), so a portal user may be key-only where it may hold a key
    return _hold( $plan, 'not-internal', $row, "user '$login' is a portal user, and this instance's config parameter portal.allow_api_keys is not set: a portal user holds API keys only where it is" )
        if $cur->{share} && !$self->_portal_keys_allowed;
    my $now = $cur->{totp_enabled} ? 1 : 0;
    return $plan->add( bucket => 'unchanged', action => 'skip', id => $cur->{id}, key => $key, reason => $want ? 'already key-only (two-factor on)' : 'not key-only (two-factor off)' )
        if $now == $want;
    if ( !$want ) {
        return _hold( $plan, 'admin-password-needed', $row, "turning two-factor off needs an administrator's web session, which opens with the password: use a config whose credential is password, or whose api_key_file holds the administrator's password" )
            if !$self->_admin_session_ok;
        return $plan->add( bucket => 'key-only', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
            kind => 'key-only', two_factor => 'off', key => $key, login => $cur->{login},
            calls => [ [ 'res.users', 'action_totp_disable' ], [ 'res.users', 'read' ], _identity_calls( $self->client->server_series ) ],
            reason => 'releases the login: two-factor off through action_totp_disable as an administrator; it can sign in on the web again' );
    }
    return _hold( $plan, 'inactive-user', $row, "user '$login' is inactive and cannot sign in to set two-factor up; activate it first" ) if !$cur->{active};
    return _hold( $plan, 'no-key', $row, "user '$login' holds no unexpired API key: made key-only it would have no way in; mint a key first (api-key)" )
        if !@{ $self->_keys_held( $cur->{id} ) };
    my $pw = $self->_secret( $v->{password_file}, 'password_file' );
    return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    $plan->note( 'key-only on makes web sign-in impossible for the login, and minting a key impossible without an administrator turning two-factor off and on (api-key with key_only: yes does both in one run); only key_only: off reverses it' )
        if !$self->{noted_key_only}++;
    return $plan->add( bucket => 'key-only', action => 'custom', model => 'res.users', id => $cur->{id}, handler => $self->op_name,
        kind => 'key-only', two_factor => 'on', key => $key, login => $cur->{login}, password_file => $v->{password_file},
        calls => [ [ 'res.users', 'action_totp_enable_wizard' ], [ 'res.users', 'read' ], [ 'auth_totp.wizard', 'read' ], [ 'auth_totp.wizard', 'enable' ],
            ( $self->client->server_series < 19 ? ( [ 'auth_totp.wizard', 'write' ] ) : () ), _identity_calls( $self->client->server_series ) ],
        reason => 'key-only: two-factor on through auth_totp\'s own wizard as the user, with a secret that is used once and not kept' );
}

# --- create ---------------------------------------------------------------

# A password row for a user an earlier row of this file creates: the user's id is the create's, bound at apply.
# The "already authenticates" test cannot be made for a user that does not exist yet, so the change is planned
# and the apply sets the password and proves it by signing in.
sub _plan_password_after_create ($self, $plan, $row, $v, $login) {
    my $pw = $self->_secret( $v->{password_file}, 'password_file' );
    return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    return $plan->add( bucket => 'password', action => 'custom', model => 'res.users', id_ref => 'user:' . lc $login, handler => $self->op_name,
        kind => 'password', key => "user:$login", login => $login, password_file => $v->{password_file}, calls => [ [ 'res.users', 'write' ] ],
        reason => 'sets the password from the file once the create row above has made the user; the value is not in the plan' );
}

sub _plan_create ($self, $plan, $row, $v, $login, $cur) {
    my $key  = "user:$login";
    my $kind = lc( _s( $v->{kind} ) // 'internal' );
    return _hold( $plan, 'invalid', $row, "kind must be internal or portal, got '$kind'" ) if $kind !~ /^(internal|portal)\z/;
    return _hold( $plan, 'exists', $row, "user '$cur->{login}' already exists (id $cur->{id})" ) if $cur;
    my $name = _s( $v->{name} );
    my @gx   = @{ _list( $v->{groups} ) };
    return _hold( $plan, 'invalid', $row, 'groups apply to internal users; a portal user is in the portal group' ) if $kind eq 'portal' && @gx;
    return _hold( $plan, 'invalid', $row, 'partner applies to a portal user' ) if $kind eq 'internal' && defined _s( $v->{partner} ) && _s( $v->{partner} ) ne '';

    my ( @gids, @unknown );
    for my $x (@gx) {
        my $id = $self->_group_id($x);
        defined $id ? push @gids, $id : push @unknown, $x;
    }
    return _hold( $plan, 'unknown-group', $row, 'unknown group ' . join( ', ', @unknown ) ) if @unknown;

    my $company;
    if ( defined( my $cn = _s( $v->{company} ) ) ) {
        if ( $cn ne '' ) {
            my $rows = $self->model('res.company')->search_read( [ [ 'name', '=', $cn ] ], ['id'] );
            return _hold( $plan, 'unknown-company', $row, "no company named '$cn'" ) if @$rows != 1;
            $company = $rows->[0]{id};
        }
    }
    my %extra = ( map { defined _s( $v->{$_} ) && _s( $v->{$_} ) ne '' ? ( $_ => _s( $v->{$_} ) ) : () } qw(lang tz) );

    if ( $kind eq 'internal' ) {
        return _hold( $plan, 'invalid', $row, 'create needs a name' ) if !defined $name || $name eq '';
        my $email = _s( $v->{email} );
        my $gf    = $self->{gfield};
        return $plan->add( bucket => 'create', action => 'create', model => 'res.users', key => $key, ref => 'user:' . lc $login, unique_by => { field => 'login', fold => 1 },
            vals => { login => $login, name => $name, %extra,
                ( defined $email && $email ne '' ? ( email => $email ) : () ),
                ( defined $company ? ( company_id => $company, company_ids => [ x2m_set( [$company] ) ] ) : () ),
                ( @gids ? ( $gf => [ x2m_set( \@gids ) ] ) : () ) },
            context  => { no_reset_password => JSON::PP::true },
            readback => [ 'login', 'name', 'share', $gf ] );
    }
    return $self->_plan_portal( $plan, $row, $v, $login, $name, $company, \%extra );
}

sub _plan_portal ($self, $plan, $row, $v, $login, $name, $company, $extra) {
    my $key = "user:$login";
    my ( $pid, $pemail, $pname );
    my $ps = _s( $v->{partner} );
    if ( defined $ps && $ps ne '' ) {
        my ( $f, $val ) = $ps =~ /^(\w+)=(.*)\z/s ? ( $1, $2 ) : $ps =~ /\@/ ? ( 'email', $ps ) : ( 'ref', $ps );
        my $pf = $self->model('res.partner')->fields;
        return _hold( $plan, 'unknown-partner', $row, "res.partner has no field '$f' to find '$ps' by" ) if !$pf->{$f};
        my $found = $self->model('res.partner')->search_read( [ [ $f, $f eq 'email' ? '=ilike' : '=', $val ] ], [ 'name', 'email' ] );
        return _hold( $plan, 'unknown-partner', $row, "no partner with $f '$val'" ) if !@$found;
        return _hold( $plan, 'ambiguous-partner', $row, "$f '$val' matches partners " . join( ', ', map { $_->{id} } @$found ) ) if @$found > 1;
        ( $pid, $pemail, $pname ) = ( $found->[0]{id}, _s( $found->[0]{email} ), $found->[0]{name} );
        my $uex = $self->model('res.users')->search( [ [ 'partner_id', '=', $pid ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], limit => 1 );
        return _hold( $plan, 'exists', $row, "partner $pid already has a user (id $uex->[0])" ) if @$uex;
    }
    my $email = lc( ( defined $pemail && $pemail ne '' ? $pemail : undef ) // _s( $v->{email} ) // $login );
    $email =~ s/^.*<([^>]+)>.*\z/$1/;
    return _hold( $plan, 'no-email', $row, 'a portal user needs an email address (the partner\'s, the row\'s email, or a login that is one)' )
        if $email !~ /^[^@\s]+@[^@\s]+\.[^@\s]+\z/;
    return _hold( $plan, 'login-not-email', $row, "a portal login is the partner's email address; login '$login' is not '$email'" )
        if lc $login ne $email;
    my $pname_use = $name // $pname;
    return _hold( $plan, 'invalid', $row, 'create needs a name' ) if !defined $pid && ( !defined $pname_use || $pname_use eq '' );

    my $pref;
    if ( !defined $pid ) {
        $pref = 'partner:' . lc $login;
        $plan->add( bucket => 'new-partner', action => 'create', model => 'res.partner', key => $key, ref => $pref, support => 1,
            vals => { name => $pname_use, email => $email, ( defined $company ? ( company_id => $company ) : () ),
                ( $extra->{lang} ? ( lang => $extra->{lang} ) : () ) },
            context => quiet_context() );
    }
    my $partner = defined $pid ? $pid : { '$ref' => $pref };
    if ( !$self->{portal_wizard} ) {
        my $gid = $self->_group_id('base.group_portal');
        return _hold( $plan, 'unknown-group', $row, 'base.group_portal not found' ) if !defined $gid;
        return $plan->add( bucket => 'create', action => 'create', model => 'res.users', key => $key, ref => 'user:' . lc $login, unique_by => { field => 'login', fold => 1 },
            vals => { login => $login, name => $pname_use, partner_id => $partner, %$extra,
                ( defined $company ? ( company_id => $company, company_ids => [ x2m_set( [$company] ) ] ) : () ),
                $self->{gfield} => [ x2m_set( [$gid] ) ] },
            context  => { no_reset_password => JSON::PP::true },
            readback => [ 'login', 'name', 'share', $self->{gfield} ] );
    }
    return $plan->add( bucket => 'create', action => 'custom', model => 'res.users', handler => $self->op_name, kind => 'portal', key => $key, ref => 'user:' . lc $login,
        calls => [ ( map { [ 'res.users', $_ ] } qw(search write read) ), [ 'portal.wizard', 'create' ],
            ( map { [ 'portal.wizard.user', $_ ] } qw(search_read write action_grant_access) ) ],
        vals => { login => $login, email => $email, partner_id => $partner, %$extra },
        reason => 'portal.wizard grant access; Odoo sends the invitation email' );
}

# --- reset-take ---------------------------------------------------------------

# The default would name res.users, whose invariants are read around an apply
# with an authenticated call; this change makes none.
sub models_touched ($class, $change) {
    return () if ( $change->{kind} // '' ) eq 'reset-take';
    return grep { defined } $change->{model};
}

sub _plan_reset_take ($self, $plan, $row, $v) {
    my $key = 'reset-take';
    my ( $link, $token ) = ( _s( $v->{link} ), _s( $v->{token} ) );
    return _hold( $plan, 'invalid', $row, 'reset-take takes link (the URL) or token, not both and not neither' ) if defined $link == defined $token;
    my $pf = _s( $v->{password_file} );
    return _hold( $plan, 'invalid', $row, 'reset-take needs password_file (a 0600 file, or the path of one to make)' ) if !defined $pf || $pf eq '';

    my $config = $self->ctx->config;
    my ( $cfg_url, $cfg_db ) = ( $config->get('url') =~ s{/+\z}{}r, $config->get('db') );
    my ( $db, $tok ) = ( $cfg_db, $token );
    if ( defined $link ) {
        my $l = eval { Odoo::Ops::ResetForm->parse_link($link) };
        return _hold( $plan, 'invalid', $row, 'the link is not an http(s) URL (https://host/web/reset_password?db=...&token=...)' ) if !$l;
        return _hold( $plan, 'not-a-reset-form', $row, "the link is $l->{path}, not /web/reset_password"
                . ( $l->{path} =~ m{\A/web/signup} ? ': a signup link makes a user, a reset link sets a password for one that exists' : '' ) )
            if $l->{path} ne '/web/reset_password';
        return _hold( $plan, 'invalid', $row, 'the link carries no token' ) if !defined $l->{token} || $l->{token} eq '';
        return _hold( $plan, 'url-mismatch', $row, "the link is for $l->{url} and this config's url is $cfg_url" )
            if !Odoo::Ops::ResetForm->same_origin( $l->{url}, $cfg_url );
        $tok = $l->{token};
        $db  = $l->{db} if defined $l->{db} && $l->{db} ne '';
    }
    return _hold( $plan, 'db-mismatch', $row, "the link is for database $db and this config's database is $cfg_db" ) if $db ne $cfg_db;

    my $who = _s( $v->{login} );
    if ( -e $pf ) {
        my $pw = $self->_secret( $pf, 'password_file' );
        return _hold( $plan, 'password-file-missing', $row, $pw->{why} ) if !defined $pw->{secret};
    }
    else {
        ( my $dir = $pf ) =~ s{[^/]*\z}{};
        $dir = '.' if $dir eq '';
        return _hold( $plan, 'password-file-missing', $row, "password_file $pf does not exist and its directory $dir cannot be written" ) if !-d $dir || !-w $dir;
    }

    my $page = Odoo::Ops::ResetForm->read( $self->client->web_session, db => $db, token => $tok );
    my $p6   = Odoo::Ops::ResetForm->prefix($tok);
    return _hold( $plan, 'invalid-token', $row, 'Odoo says: ' . Odoo::Ops::ResetForm->scrub( $page->{error}, $tok )
            . " (token $p6): a link already used, expired or unknown reads this way; ask for a new one (core.user action=reset)" )
        if $page->{kind} eq 'invalid-token';
    return _hold( $plan, 'not-a-reset-form', $row, "the link does not open the password-reset form: $page->{what}" ) if $page->{kind} ne 'form';
    if ( !defined $page->{login} ) {
        # 19's reset form asks for the passwords alone; the login is the row's, and the sign-in after the post proves it
        return _hold( $plan, 'needs-login', $row, 'this form does not name the user (Odoo 19 asks for the passwords alone): give the login' ) if !defined $who;
        $page->{login} = $who;
        $page->{from_row} = 1;
    }
    return _hold( $plan, 'login-mismatch', $row, "the form names '$page->{login}' and the row says '$who'" ) if defined $who && lc $who ne lc $page->{login};

    my $series = $self->client->server_series;
    return $plan->add( bucket => 'reset-take', action => 'custom', model => 'res.users', handler => $self->op_name, kind => 'reset-take',
        calls => [],    # the reset page and a sign-in: no model call
        key => "reset-take:$page->{login}", login => $page->{login}, name => $page->{name}, db => $db, series => $series, login_from_row => $page->{from_row} ? 1 : 0,
        link => defined $link ? $link : undef, token => $tok, password_file => $pf,
        reason => "sets the password of '$page->{login}' ($page->{name}) on database $db (Odoo $series) through the reset page" . ( $page->{from_row} ? ' (the form does not name the user: the login is the row\'s)' : '' ) . ", token $p6; the password goes to $pf only and the link is consumed" );
}

sub _apply_reset_take ($class, $client, $c) {
    my ( $pf, $tok, $db, $login ) = @{$c}{qw(password_file token db login)};
    my $p6 = Odoo::Ops::ResetForm->prefix($tok);
    my $pw;
    if ( -e $pf ) { $pw = Odoo::Ops::Credential->secret_file( $pf, 'password_file' ) }
    else {
        # the file first: a password set with nowhere to keep it would lock the account
        $pw = _generate_password();
        sysopen( my $fh, $pf, O_WRONLY | O_CREAT | O_EXCL, 0600 )
            or Odoo::Error->throw( kind => 'usage', message => "cannot create password_file $pf: $!", fix => 'give a path this user can write, then plan again' );
        print {$fh} "$pw\n";
        close $fh or Odoo::Error->throw( kind => 'usage', message => "cannot write password_file $pf: $!" );
        my $back = Odoo::Ops::Credential->secret_file( $pf, 'password_file' );
        Odoo::Error->throw( kind => 'fault', message => "password_file $pf does not hold what was written" ) if $back ne $pw;
    }
    my $kept = "the password is in $pf, which stays; plan again to use it";

    my $web  = $client->web_session;
    my $page = Odoo::Ops::ResetForm->read( $web, db => $db, token => $tok );
    Odoo::Error->throw( kind => 'fault', message => 'Odoo says: ' . Odoo::Ops::ResetForm->scrub( $page->{error}, $tok ) . " (token $p6); $kept" )
        if $page->{kind} eq 'invalid-token';
    Odoo::Error->throw( kind => 'fault', message => "the link no longer opens the reset form: " . ( $page->{what} // $page->{kind} ) . "; $kept" ) if $page->{kind} ne 'form';
    Odoo::Error->throw( kind => 'fault', message => "the form now names '$page->{login}', not '$login'; $kept" ) if defined $page->{login} && lc $page->{login} ne lc $login;

    my $r = Odoo::Ops::ResetForm->submit( $web, $page, password => $pw, login => $login );
    Odoo::Error->throw( kind => 'fault', message => 'Odoo refused the reset: ' . Odoo::Ops::ResetForm->scrub( $r->{error}, $tok ) . " (token $p6); $kept" ) if !$r->{ok};

    # proved from a fresh client, as the consumer will use it
    my $as = $client->web_session;
    my $id = eval { Odoo::Transport::Session::require_signed_in( $as, $as->authenticate( $db, $login, $pw ) ) };
    if ( my $err = $@ ) {
        my $why = ref $err && $err->can('message') ? $err->message : "$err";
        $why = 'the password is right but the account has two-factor on, which opens no web session' if ref $err && $err->can('is_no_session') && $err->is_no_session;
        Odoo::Error->throw( kind => 'fault', message => "the reset was submitted and '$login' cannot sign in with the new password: $why; $kept" );
    }
    my $uid = $id->{uid};
    eval { $as->destroy };
    return { id => $uid, returned => { login => $login, db => $db, password_file => $pf, uid => $uid, token => $p6, verified => 1 },
        after => { verified => 1, uid => $uid } };
}

# 24 characters from a 64-character alphabet (a byte's low six bits, so no bias)
sub _generate_password () {
    open my $r, '<:raw', '/dev/urandom' or Odoo::Error->throw( kind => 'config', message => "cannot read /dev/urandom: $!" );
    read( $r, my $bytes, 24 ) == 24 or Odoo::Error->throw( kind => 'config', message => 'short read from /dev/urandom' );
    close $r;
    my @a = ( 'A' .. 'Z', 'a' .. 'z', 0 .. 9, '-', '_' );
    return join '', map { $a[ ord($_) & 63 ] } split //, $bytes;
}

# --- helpers --------------------------------------------------------------

# { secret } or { why }: a 0600 file's first line, said as a hold reason when unusable
sub _secret ($self, $path, $what) {
    return { why => "row names no $what" } if !defined $path || $path eq '';
    return { why => "$what $path does not exist" } if !-e $path;
    my $s = eval { Odoo::Ops::Credential->secret_file( $path, $what ) };
    return { why => ref $@ && $@->can('message') ? $@->message : "$@" } if !defined $s;
    return { secret => $s };
}

# does this secret authenticate this login as this user? a transport that
# cannot answer for another login (a web session) says no, never yes
sub _authenticates ($client, $login, $secret, $uid) {
    my $got = eval { $client->verify_credentials( $login, $secret ) };
    if ( my $err = $@ ) {
        die $err if ref $err && $err->isa('Odoo::Error') && $err->kind eq 'transport';
        return 0;
    }
    return defined $got && $got == $uid ? 1 : 0;
}

# Is this the user's password? RPC first; where that says no, the web login
# route, which is the only place a user with two-factor can be asked: it
# answers "accepted, no session" (Odoo::Error::is_no_session) for the right
# password and a credential fault for a wrong one, so the right password of
# a two-factor user is told from a wrong one.
sub _password_authenticates ($client, $login, $secret, $uid) {
    return 1 if _authenticates( $client, $login, $secret, $uid );
    my $web = eval { $client->web_session } or return 0;
    my $id  = eval { $web->authenticate( $client->db, $login, $secret ) };
    if ( my $err = $@ ) {
        return 0 if !( ref $err && $err->isa('Odoo::Error') );
        die $err if $err->kind eq 'transport';
        return $err->is_no_session ? 1 : 0;
    }
    eval { $web->destroy };
    # right password, two-factor on: the sign-in waits for a code
    return 1 if $id && $id->{pending};
    return $id && $id->{uid} == $uid ? 1 : 0;
}

# a group's id from its xml id; undef when there is none
sub _group_id ($self, $xmlid) {
    return $self->{group_cache}{$xmlid} if exists $self->{group_cache}{$xmlid};
    my ( $module, $name ) = split /\./, $xmlid, 2;
    my $id;
    if ( defined $name ) {
        my $rows = $self->model('ir.model.data')->search_read(
            [ [ 'module', '=', $module ], [ 'name', '=', $name ], [ 'model', '=', 'res.groups' ] ], ['res_id'] );
        $id = 0 + $rows->[0]{res_id} if @$rows == 1;
    }
    $self->{group_name}{$id} = $xmlid if defined $id;
    return $self->{group_cache}{$xmlid} = $id;
}

# How many enabled role lines a user holds when OCA base_user_role is installed, else 0 (also 0 when the module
# list cannot be read: nothing is claimed about a module that cannot be told). The module resets a user's groups
# from the roles inside every write, so a direct group change on such a user does not stay.
sub _enabled_roles ($self, $uid) {
    my $mods = Odoo::Ops::Modules->installed( $self->ctx );
    return 0 if !$mods || !$mods->{base_user_role};
    my $rows = eval { $self->model('res.users.role.line')->search_read( [ [ 'user_id', '=', $uid ], [ 'is_enabled', '=', JSON::PP::true ] ], ['id'] ) };
    return scalar @{ $rows // [] };
}

# --- apply of the custom changes --------------------------------------------

sub apply_custom ($class, $client, $c) {
    my $kind = $c->{kind} // '';
    return $class->_apply_password( $client, $c ) if $kind eq 'password';
    return $class->_apply_portal( $client, $c )   if $kind eq 'portal';
    return $class->_apply_api_key( $client, $c )  if $kind eq 'api-key';
    return $class->_apply_totp( $client, $c )     if $kind eq 'totp' || $kind eq 'key-only';
    return $class->_apply_revoke( $client, $c )   if $kind eq 'api-key-revoke';
    return $class->_apply_reset_take( $client, $c ) if $kind eq 'reset-take';
    return $class->_apply_delete( $client, $c )   if $kind eq 'delete';
    Odoo::Error->throw( kind => 'usage', message => "core.user cannot apply kind '$kind'" );
}

sub _apply_password ($class, $client, $c) {
    my $pw = Odoo::Ops::Credential->secret_file( $c->{password_file}, 'password_file' );
    $client->model('res.users')->write( $c->{id}, { password => $pw } );
    my $ok = _password_authenticates( $client, $c->{login}, $pw, $c->{id} );
    return { id => $c->{id}, returned => { password_file => $c->{password_file}, verified => $ok ? 1 : 0 },
        after => ( $ok ? { verified => 1 } : undef ) };
}

sub _apply_portal ($class, $client, $c) {
    my $v      = $c->{vals};
    my $pid    = $v->{partner_id};
    my $users  = $client->model('res.users');
    my $gfield = $users->fields->{group_ids} ? 'group_ids' : 'groups_id';
    my $any    = [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ];
    my $uid;
    my $have = $users->search( [ [ 'partner_id', '=', $pid ], $any ], limit => 1 );
    if (@$have) {
        # a user made since planning (or by an earlier try): reuse it, as unique_by does
        $uid = $have->[0];
    }
    else {
        my $wid   = $client->model('portal.wizard')->create( { partner_ids => [ x2m_set( [$pid] ) ] } );
        my $lines = $client->model('portal.wizard.user');
        my $found = $lines->search_read( [ [ 'wizard_id', '=', $wid ], [ 'partner_id', '=', $pid ] ], ['email'] );
        Odoo::Error->throw( kind => 'fault', message => "the portal wizard made no line for partner $pid" ) if @$found != 1;
        my $lid = $found->[0]{id};
        $lines->write( $lid, { email => $v->{email} } ) if lc( $found->[0]{email} || '' ) ne lc $v->{email};
        $lines->call( 'action_grant_access', [ [$lid] ] );
        my $made = $users->search( [ [ 'partner_id', '=', $pid ], $any ], limit => 1 );
        Odoo::Error->throw( kind => 'fault', message => "the portal wizard granted access but no user exists for partner $pid" ) if !@$made;
        $uid = $made->[0];
    }
    my %more = map { defined $v->{$_} ? ( $_ => $v->{$_} ) : () } qw(lang tz);
    $users->write( $uid, \%more ) if %more;
    my $after = $users->read_one( $uid, [ 'login', 'name', 'share', 'active', $gfield ] );
    my $ok = lc( $after->{login} // '' ) eq lc $v->{login} && $after->{share};
    return { id => $uid, after => ( $ok ? $after : undef ) };
}

sub _apply_api_key ($class, $client, $c) {
    return $class->_apply_rotate( $client, $c ) if $c->{key_only};
    my $pw     = Odoo::Ops::Credential->secret_file( $c->{password_file}, 'password_file' );
    my $login  = $c->{login};
    my $series = $client->server_series;

    # the key file first: a key minted with nowhere to put it would be lost
    sysopen( my $fh, $c->{key_file}, O_WRONLY | O_CREAT | O_EXCL, 0600 )
        or Odoo::Error->throw( kind => 'usage', message => "cannot create key_file $c->{key_file}: $!", fix => 'give a path this user can write (dir, out or name), then plan again' );
    my $key = eval { $class->_mint( $client, $login, $pw, $series, $c ) };
    my $err = $@;
    if ( !defined $key ) {
        close $fh;
        unlink $c->{key_file};
        die $err if $err;
        Odoo::Error->throw( kind => 'fault', message => "Odoo made no key for '$login'" );
    }
    print {$fh} "$key\n";
    close $fh or Odoo::Error->throw( kind => 'usage', message => "cannot write key_file $c->{key_file}: $!", fix => 'give a path this user can write (dir, out or name), then plan again' );
    my $ok = _authenticates( $client, $login, $key, $c->{id} );
    return { id => $c->{id}, returned => { key_file => $c->{key_file}, verified => $ok ? 1 : 0 },
        after => ( $ok ? { verified => 1 } : undef ) };
}

# The key as Odoo's own screen mints it: the wizard res.users.apikeys.description
# and its make_key, which asks for the identity check (res.users.identitycheck,
# run_check) unless this session passed one in the last ten minutes. It runs over a
# web session as the user, because the check and the key belong to the session's user.
sub _mint ($class, $client, $login, $pw, $series, $c) {
    my $web = $client->web_session;
    Odoo::Transport::Session::require_signed_in( $web, $web->authenticate( $client->db, $login, $pw ) );
    my $guard = $client->transport;
    my $t     = $guard->can('derive') ? $guard->derive( $web, login => $login ) : $web;
    my $as    = Odoo::Client->new( url => $client->url, db => $client->db, transport => $t, retries => [0], field_policy => $client->field_policy );
    my $key   = eval {
        my $desc = $as->model('res.users.apikeys.description');
        my %vals = ( name => $c->{description} // 'oom' );
        $vals{duration} = $c->{duration} if defined $c->{duration} && $desc->fields->{duration};
        if ( defined $c->{expiration} && $desc->fields->{duration} ) {
            # 18 and 19: '0' is Odoo's persistent key, '-1' its custom date; Odoo decides who may have either
            if ( $c->{expiration} eq 'none' ) { $vals{duration} = '0' }
            else { @vals{qw(duration expiration_date)} = ( '-1', "$c->{expiration} 00:00:00" ) }
        }
        my $wid = $desc->create( \%vals );
        my $act = $desc->call( 'make_key', [ [$wid] ] );
        my $k   = _key_of($act);
        if ( !defined $k ) {
            Odoo::Error->throw( kind => 'fault', message => 'make_key did not ask for the identity check or give a key' )
                if ref $act ne 'HASH' || ( $act->{res_model} // '' ) ne 'res.users.identitycheck';
            my $chk = $as->model('res.users.identitycheck');
            # 16, 17, 18 read the password from the wizard's field; 19 from the context
            $chk->write( $act->{res_id}, { password => $pw } ) if $series < 19;
            $act = $chk->call( 'run_check', [ [ $act->{res_id} ] ], ( $series >= 19 ? ( context => { password => $pw } ) : () ) );
            $k = _key_of($act);
        }
        $k;
    };
    my $err = $@;
    eval { $web->destroy };
    die $err if $err;
    return $key;
}

# --- a key-only login's key, in one run ---------------------------------------

# Four steps, each reading the login's state first so that a run that stopped is finished by running again:
#   1 off   two-factor off, as an administrator, when it is on and the next steps need a password session
#   2 mint  the key into key_file, unless key_file already holds a key that works
#   3 revoke the login's older keys of that name, when revoke_old asks
#   4 on    two-factor on, with a new secret that this sub forgets
# A failure stops the run and says which step, and what state the login is left in.
sub _apply_rotate ($class, $client, $c) {
    my $login  = $c->{login};
    my $id     = $c->{id};
    my $series = $client->server_series;
    my $users  = $client->model('res.users');
    my $on     = sub { $users->read_one( $id, ['totp_enabled'] )->{totp_enabled} ? 1 : 0 };
    my @done;
    my $stopped = sub ( $step, $what, $err ) {
        my $why = ref $err && eval { $err->can('message') } ? $err->message : "$err";
        $why =~ s/\s+\z//;
        my $state = eval { $on->() ? 'on' : 'off' } // 'unknown';
        my $file  = -e $c->{key_file} ? 'written' : 'not written';
        Odoo::Error->throw( kind => 'fault',
            message => "key-only rotation of '$login' stopped at step $step ($what): $why. State now: two-factor $state, new key file $file, done: "
                . ( @done ? join( ', ', @done ) : 'nothing' ) . '. Plan again and apply: each step reads the state first and the rest is finished' );
    };

    my $pw = eval { Odoo::Ops::Credential->secret_file( $c->{password_file}, 'password_file' ) };
    Odoo::Error->throw( kind => 'usage', message => "key-only rotation of '$login': the password file cannot be read: " . ( ref $@ ? $@->message : $@ ) . '. Nothing was changed' ) if !defined $pw;
    my $kf = $c->{key_file};
    my $has = 0;
    if ( -e $kf ) {
        my $k = eval { Odoo::Ops::Credential->secret_file( $kf, 'key_file' ) };
        $has = defined $k && _authenticates( $client, $login, $k, $id ) ? 1 : 0;
        Odoo::Error->throw( kind => 'usage', message => "key-only rotation of '$login': key_file $kf exists and its key does not authenticate; remove it to mint a new key. Nothing was changed" )
            if !$has;
    }
    my $named = sub { $client->model('res.users.apikeys')->search_read( [ [ 'user_id', '=', $id ], [ 'name', '=', $c->{description} ] ], ['name'] ) };
    my $revoke = $c->{revoke_old} && @{ $named->() } >= ( $has ? 2 : 1 ) ? 1 : 0;

    # 1
    if ( $on->() && ( !$has || $revoke ) ) {
        eval { $class->_totp_off( $client, $c ); 1 } or $stopped->( 1, 'two-factor off', $@ );
        $stopped->( 1, 'two-factor off', 'Odoo kept two-factor on' ) if $on->();
        push @done, 'two-factor off';
    }
    # 2
    if ( !$has ) {
        my $made = eval {
            sysopen( my $fh, $kf, O_WRONLY | O_CREAT | O_EXCL, 0600 )
                or Odoo::Error->throw( kind => 'usage', message => "cannot create key_file $kf: $!" );
            my $key = eval { $class->_mint( $client, $login, $pw, $series, $c ) };
            my $err = $@;
            if ( !defined $key ) {
                close $fh;
                unlink $kf;
                die $err if $err;
                Odoo::Error->throw( kind => 'fault', message => "Odoo made no key for '$login'" );
            }
            print {$fh} "$key\n";
            close $fh or Odoo::Error->throw( kind => 'usage', message => "cannot write key_file $kf: $!" );
            _authenticates( $client, $login, $key, $id ) or Odoo::Error->throw( kind => 'fault', message => 'the new key does not authenticate' );
            1;
        };
        $stopped->( 2, 'mint the key', $@ ) if !$made;
        push @done, 'key minted';
    }
    # 3
    if ($revoke) {
        my $left = eval {
            my @ids = sort { $a <=> $b } map { $_->{id} } @{ $named->() };
            pop @ids;    # the newest stays
            if (@ids) {
                $class->_remove_keys( $client, $login, $pw, \@ids );
                my $gone = $client->model('res.users.apikeys')->search_read( [ [ 'id', 'in', \@ids ] ], ['name'] );
                Odoo::Error->throw( kind => 'fault', message => 'Odoo left ' . scalar(@$gone) . ' of the older keys in place' ) if @$gone;
            }
            1;
        };
        $stopped->( 3, 'remove the older keys', $@ ) if !$left;
        push @done, 'older keys removed';
    }
    # 4
    if ( !$on->() ) {
        eval { $class->_totp_on( $client, $c ); 1 } or $stopped->( 4, 'two-factor on', $@ );
        $stopped->( 4, 'two-factor on', 'Odoo did not turn two-factor on' ) if !$on->();
        push @done, 'two-factor on';
    }
    my $k  = Odoo::Ops::Credential->secret_file( $kf, 'key_file' );
    my $ok = _authenticates( $client, $login, $k, $id ) && $on->();
    return { id => $id, returned => { key_file => $kf, steps => [@done], verified => $ok ? 1 : 0 },
        after => ( $ok ? { verified => 1, totp_enabled => 1 } : undef ) };
}

# --- revoking keys ------------------------------------------------------------

sub _apply_revoke ($class, $client, $c) {
    my $pw     = Odoo::Ops::Credential->secret_file( $c->{password_file}, 'password_file' );
    $class->_remove_keys( $client, $c->{login}, $pw, $c->{key_ids} );
    my $left = $client->model('res.users.apikeys')->search_read( [ [ 'id', 'in', $c->{key_ids} ] ], ['name'] );
    return { id => $c->{id}, returned => { revoked => $c->{key_ids}, verified => @$left ? 0 : 1 },
        after => ( @$left ? undef : { revoked => scalar @{ $c->{key_ids} } } ) };
}

# the keys removed as the user over a web session: Odoo lets the owner remove a key and nobody else
sub _remove_keys ($class, $client, $login, $pw, $ids) {
    my $series = $client->server_series;
    my ( $as, $web ) = $class->_as_user( $client, $login, $pw );
    eval {
        my $act = $as->model('res.users.apikeys')->call( 'remove', [$ids] );
        $class->_identity_check( $as, $act, $pw, $series );
    };
    my $err = $@;
    eval { $web->destroy };
    die $err if $err;
    return;
}

# --- two-factor ---------------------------------------------------------------

sub _apply_totp ($class, $client, $c) {
    $c->{two_factor} eq 'on' ? $class->_totp_on( $client, $c ) : $class->_totp_off( $client, $c );
    my $now = $client->model('res.users')->read_one( $c->{id}, ['totp_enabled'] )->{totp_enabled} ? 1 : 0;
    my $want = $c->{two_factor} eq 'on' ? 1 : 0;
    return { id => $c->{id}, returned => { two_factor => $c->{two_factor}, verified => $now == $want ? 1 : 0 },
        after => ( $now == $want ? { totp_enabled => $now } : undef ) };
}

# On, as the user: the wizard a person opens from their preferences. The
# secret exists in this sub only.
sub _totp_on ($class, $client, $c) {
    my $pw     = Odoo::Ops::Credential->secret_file( $c->{password_file}, 'password_file' );
    my $series = $client->server_series;
    my ( $as, $web ) = $class->_as_user( $client, $c->{login}, $pw );
    eval {
        my $act = $as->model('res.users')->call( 'action_totp_enable_wizard', [ [ $c->{id} ] ] );
        $act = $class->_identity_check( $as, $act, $pw, $series );
        Odoo::Error->throw( kind => 'fault', message => "Odoo gave no two-factor wizard for '$c->{login}'" )
            if ref $act ne 'HASH' || ( $act->{res_model} // '' ) ne 'auth_totp.wizard' || !$act->{res_id};
        my $wm     = $as->model('auth_totp.wizard');
        my $secret = $wm->read_one( $act->{res_id}, ['secret'] )->{secret};
        Odoo::Error->throw( kind => 'fault', message => 'the two-factor wizard showed no secret' ) if !$secret;
        my $code = Odoo::Ops::Totp->code($secret);
        # 16 to 18 read the code from the wizard's field; 19 from the context
        if ( $series < 19 ) {
            $wm->write( $act->{res_id}, { code => $code } );
            $wm->call( 'enable', [ [ $act->{res_id} ] ] );
        }
        else {
            $wm->call( 'enable', [ [ $act->{res_id} ] ], context => { code => $code } );
        }
    };
    my $err = $@;
    eval { $web->destroy };
    die $err if $err;
}

# Off, as the connection: a user with two-factor on cannot open a password
# session, and Odoo lets an administrator disable it. Over the administrator's
# own web session, with the connection's secret (its password) where the
# identity check asks for one.
sub _totp_off ($class, $client, $c) {
    my $series = $client->server_series;
    my $web    = eval { $client->own_web_session };
    if ( my $e = $@ ) {
        Odoo::Error->throw( kind => 'fault', fault_class => $e->fault_class,
            message => 'turning two-factor off needs a web session as the connection (its secret as the password); '
                . 'a real API key does not open one: ' . $e->message )
            if ref $e && $e->isa('Odoo::Error') && $e->is_invalid_credential;
        die $e;
    }
    my $guard  = $client->transport;
    my $t      = $guard->can('derive') ? $guard->derive( $web, login => $client->login ) : $web;
    my $as     = Odoo::Client->new( url => $client->url, db => $client->db, transport => $t, retries => [0], field_policy => $client->field_policy );
    eval {
        my $act = $as->model('res.users')->call( 'action_totp_disable', [ [ $c->{id} ] ] );
        $class->_identity_check( $as, $act, $client->own_secret, $series );
    };
    my $err = $@;
    eval { $web->destroy };
    die $err if $err;
}

# a session as the user, held to the same scope and audit as the connection
sub _as_user ($class, $client, $login, $pw) {
    my $web = $client->web_session;
    Odoo::Transport::Session::require_signed_in( $web, $web->authenticate( $client->db, $login, $pw ) );
    my $guard = $client->transport;
    my $t     = $guard->can('derive') ? $guard->derive( $web, login => $login ) : $web;
    return ( Odoo::Client->new( url => $client->url, db => $client->db, transport => $t, retries => [0], field_policy => $client->field_policy ), $web );
}

# Odoo answers a method that wants the identity checked with the check
# wizard; run it with the password and what it runs comes back. Any other
# answer is passed through (the check was already done on this session).
sub _identity_check ($class, $as, $act, $pw, $series) {
    return $act if ref $act ne 'HASH' || ( $act->{res_model} // '' ) ne 'res.users.identitycheck';
    my $chk = $as->model('res.users.identitycheck');
    # 16, 17, 18 read the password from the wizard's field; 19 from the context
    $chk->write( $act->{res_id}, { password => $pw } ) if $series < 19;
    return $chk->call( 'run_check', [ [ $act->{res_id} ] ], ( $series >= 19 ? ( context => { password => $pw } ) : () ) );
}

# the key out of the action Odoo answers with ("API Key Ready"), else undef
sub _key_of ($act) {
    return undef if ref $act ne 'HASH' || ( $act->{res_model} // '' ) ne 'res.users.apikeys.show';
    return $act->{context}{default_key};
}

1;
