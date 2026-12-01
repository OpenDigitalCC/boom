package Odoo::Ops::Context;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use File::Path qw(make_path);
use File::Spec;
use Scalar::Util ();
use Time::HiRes ();

use Odoo::Cache;
use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Input ();
use Odoo::Ops;
use Odoo::Ops::Acting;
use Odoo::Ops::Audit;
use Odoo::Ops::Credential;
use Odoo::Ops::Config;
use Odoo::Ops::Guard;
use Odoo::Ops::Profile;
use Odoo::Ops::Trail;

=head1 NAME

Odoo::Ops::Context - one guarded connection, its profiles, audit and runs

=head1 SYNOPSIS

    my $ctx = Odoo::Ops::Context->new(config => Odoo::Ops::Config->load($path));
    my $odoo    = $ctx->client;              # Odoo::Client behind the guard
    my $profile = $ctx->profile('crm');      # loaded for the server's series
    my $dir     = $ctx->run_dir('crm.export');

=head1 DESCRIPTION

Builds the client the operations use: the real transport (from the
config, or C<transport> passed in for tests) wrapped in an
L<Odoo::Ops::Guard>, credentials from L<Odoo::Ops::Credential>, and an
L<Odoo::Ops::Audit> sink. With a run directory the audit is written to
C<audit.jsonl> there; before one exists, records stay in memory and
are flushed into it when it is created.

The audit of the config (C<audit_log>, C<audit_syslog>, C<audit_level>,
C<audit_required>; see L<Odoo::Ops::Config> and L<Odoo::Ops::Trail>) belongs to
this route. A Perl program that builds a Context and uses C<< $ctx->client >>
goes through the L<Odoo::Ops::Guard>, so its calls and the events it causes are
audited exactly as the commands' are, at the same level, and with
C<audit_required> the Context is refused (C<refused/audit-unavailable>) when the
audit cannot be written. The actor is C<actor> passed to C<new>, else
C<ODOO_OOM_ACTOR>, the config's C<actor> or C<$USER>.

C<now> (a coderef returning epoch seconds) is injectable so tests are
deterministic.

=head2 A key in memory

    my $ctx = Odoo::Ops::Context->new(
        config     => $config,      # url, db, login (the service's own), audit_*
        credential => { login => 'jane@example.com', api_key => $key },
        actor      => 'jane@example.com',
    );

This is how a calling program runs as a person whose API key it holds, with
no key file: a lazysite sign-in that keeps the person's key for the session
is the case. The context authenticates as C<login> with C<api_key>, and every
operation, guard decision and audit line is that person's: the audit's C<login>
is C<jane@example.com> and the config's C<login> is left out of it. The key
stays in this hash and in the client; it is in no error message, audit line,
plan, journal or report (C<t/62-keys.t> searches for it). C<core.whoami> run on
the context reports C<login>, C<< credential => 'api_key' >> and the key's
name, scope and expiry, never its value. Odoo refuses the key when its login is
archived, when the key was deleted or has expired; the refusal is a
C<credential> fault whose C<fix> names C<oom-accounts probe>.

=cut

sub new ($class, %args) {
    my $config = $args{config}
        or Odoo::Error->throw( kind => 'config', message => 'context needs config' );
    my $now = $args{now} // sub { time };
    # the operations of this config's packs are found by every registry this process makes from here on
    require Odoo::Ops::Registry;
    Odoo::Ops::Registry->use_config($config);
    # the size bound on files an outside party supplies (Odoo::Ops::Input) follows the config of the context
    Odoo::Ops::Input->configure( $config->get('max_input_bytes') );

    my %cred = $args{credential} ? %{ $args{credential} } : Odoo::Ops::Credential->resolve($config);
    # who the context runs as: the login of a credential given in memory, else the config's
    my $login = defined $cred{login} && length $cred{login} ? $cred{login} : $config->get('login');
    my $kind  = $cred{session} ? 'session' : defined $cred{password} ? 'password' : 'api_key';
    # the password strategy: login and password become a web session
    my $password  = delete $cred{password};
    my $pw_file   = delete $cred{password_file};
    my $by_login  = defined $password;
    # a session credential selects the session transport
    my $inner = $args{transport} // $class->build_transport(
        $config, ( $cred{session} || $by_login ? 'session' : undef ),
        ( $cred{session} ? ( session => $cred{session}, ( $args{session_identity} ? ( identity => $args{session_identity} ) : () ) ) : () ),
        ( $args{http} ? ( http => $args{http} ) : () ) );
    delete $cred{session};
    if ($by_login) {
        # the session answers who is calling; no login or key rides the calls
        delete $cred{login};
    }

    my ( $actor, $actor_from ) = defined $args{actor} ? ( $args{actor}, 'option' ) : Odoo::Ops::Trail->resolve_actor($config);
    # the shared audit of the config, opened (and, when required, proved writable) before any call
    # the service context of a run that acts for a person (Odoo::Ops::Acting) is given the person's trail and audit
    # sink, so its calls and its events are one record of one run
    my $trail = exists $args{trail} ? $args{trail} : Odoo::Ops::Trail->for_config( $config, now => $now, actor => $actor, actor_from => $actor_from, login => $login );
    my $audit = $args{audit} // Odoo::Ops::Audit->new( now => $now, trail => $trail );
    my $guard = Odoo::Ops::Guard->new(
        inner => $inner,
        audit => $audit,
        actor => $actor,
        login => $login,
    );
    # the service context of a run that acts for a person says so from its first call (a password sign-in is made below)
    $guard->acting( @{ $args{acting} } ) if $args{acting};

    my %ctx;
    $ctx{lang} = $config->get('lang') if $config->get('lang');
    $ctx{tz}   = $config->get('tz')   if $config->get('tz');

    # what a cold process may remember (docs/OPS.md, Speed): off by config (cache = 0) or by the caller
    # (cache => 0); a transport handed in (a test double) remembers nothing unless cache_dir says where
    my $cache = $args{cache} // $config->cache_enabled ? Odoo::Cache->new(
        dir => $args{cache_dir} // $config->cache_dir // Odoo::Cache->default_dir ) : undef;
    $cache = undef if !$args{cache_dir} && $args{transport};
    $cache = undef if defined $args{cache} && !$args{cache};

    # who reads the state of ir.model.fields for this login, when it may not (docs/OPS.md, Speed)
    my %stamp = $class->_stamp_source( $config, \%args );
    my $client = Odoo::Client->new(
        url       => $config->get('url'),
        db        => $config->get('db'),
        %cred,
        ( $cache ? ( cache => $cache, cache_ttl_version => $config->cache_ttl_version, cache_ttl_fields_stamp => $config->cache_ttl_fields_stamp, cache_ttl_stamp_denied => $config->cache_ttl_stamp_denied, cache_ttl_fields_unstamped => $config->cache_ttl_fields_unstamped, ( $args{stamp_memory} ? ( stamp_memory => $args{stamp_memory} ) : () ), %stamp ) : () ),
        transport => $guard,
        context   => \%ctx,
        ( $config->can('field_policy') && $config->field_policy ? ( field_policy => $config->field_policy ) : () ),
        ( $args{retries} ? ( retries => $args{retries} ) : () ),
    );
    # a password credential has no key in the client; an action that needs the login's own web session (an administrator
    # turning another user's two-factor off) reads the password file when it asks
    $client->set_own_secret_source( $login, sub { Odoo::Ops::Credential->secret_file( $pw_file, 'password_file' ) } )
        if $by_login && defined $pw_file && defined $login;
    $trail->set_uid_source($client) if $trail && !exists $args{trail};

    my $self = bless {
        config   => $config,
        client   => $client,
        guard    => $guard,
        audit    => $audit,
        trail    => $trail,
        actor    => $actor,
        now      => $now,
        profiles => {},
        profile_dirs => $args{profile_dirs} // [ grep {defined} $config->get('profile_dir') ],
        password_file => $pw_file,
        login         => $login,
        credential_kind => $kind,
        cache           => $cache,
        stamp_source    => $stamp{stamp_source},
        stamp_via       => $stamp{stamp_source_name},
        service_args    => $args{service_args},
    }, $class;
    # a session that expires mid-run is opened again, once, for the call that met it
    if ( $by_login && $inner->can('set_reauth') ) {
        Scalar::Util::weaken( my $me = $self );    # the transport must not keep the context alive
        $inner->set_reauth( sub { $me->open_session } );
    }
    # the session is opened at start; doctor asks to open it itself so a
    # refused login is a line of its report, not a failure to begin
    $self->open_session($password)
        if $by_login && !$args{defer_login} && !( $inner->can('session_id') && defined $inner->session_id );
    return $self;
}

=head2 Acting for a person

An operation that declares C<acts_for> (L<Odoo::Ops::Operation>) runs on this context as
L<Odoo::Ops::Acting> describes. The context holds what it needs:

=over 4

=item person

The verified identity of the one this context's credential belongs to: C<uid>, C<login>, C<name>,
C<partner_id>, C<commercial_partner_id>, as Odoo says them. Refused C<refused/no-person> when Odoo does
not know the credential. Never taken from anything a caller passes.

=item service_context

The context of the service credential, built when first needed: from the config's C<act_as_conf> (an ops
config of the same server), or from the builder a program gave with C<set_service_builder> (oomd gives
the credential of its C<act_as> label). It carries this context's trail and audit sink.

=item set_service_builder(\&build, name =E<gt> N, via =E<gt> LOGIN)

C<&build(%extra)> returns a L<Odoo::Ops::Context> for the service credential, passing C<%extra>
(C<trail>, C<audit>) to its constructor. C<name> says what the doctor reports, C<via> the login it
signs in as.

=back

C<service_args> given to C<new> are passed to the service context's constructor (a test double
transport).

=cut

sub person ($self) { Odoo::Ops::Acting->person($self) }
sub service_context ($self) { Odoo::Ops::Acting->service($self) }
sub set_service_builder ($self, $code, %o) { $self->{service_builder} = { code => $code, %o }; return }

=head2 build_transport($config, $name, %opts)

The transport this config's connection uses: C<$name> is C<session> for a web
session (C<< session => $id >> may be given), else the config's C<transport>
(C<jsonrpc> by default). A resident program that keeps one connection open for
a key credential builds it here once and hands it to C<new> as C<transport>.

=cut

sub build_transport ($class, $config, $name = undef, %opts) {
    my %backend = (
        jsonrpc => 'Odoo::Transport::JSONRPC',
        xmlrpc  => 'Odoo::Transport::XMLRPC',
        json2   => 'Odoo::Transport::JSON2',
        session => 'Odoo::Transport::Session',
    );
    $name //= $config->get('transport') // 'jsonrpc';
    my $pkg = $backend{$name}
        or Odoo::Error->throw( kind => 'config', message => "unknown transport '$name'" );
    require( $pkg =~ s{::}{/}gr . '.pm' );
    return $pkg->new(
        url                => $config->get('url'),
        timeout            => $config->get('timeout') // 120,
        max_response_bytes => $config->get('max_response_bytes'),
        ssl_ca_file        => $config->get('ssl_ca_file'),
        ssl_verify         => $config->get('ssl_verify'),
        ( $opts{http} ? ( http => $opts{http} ) : () ),
        ( $opts{identity} ? ( identity => $opts{identity} ) : () ),
        ( $opts{session} ? ( session => $opts{session} ) : () ),
    );
}

=head2 stamp_via

The name of the login the state of C<ir.model.fields> is read through for this context's login
(C<daemon>: oomd's own connection credential; C<conf:NAME>: the config C<cache_stamp_conf> names), or
undef when this login reads it for itself. Never a credential.

=head2 stamp_state

The state of C<ir.model.fields> as that other login reads it, or undef when none is named or it
cannot be read.

=cut

sub stamp_via   ($self) { $self->{stamp_via} }
sub stamp_state ($self) { my $s = $self->{stamp_source}; return $s ? $s->() : undef }

=head2 _stamp_source

C<( stamp_source =E<gt> CODE, stamp_source_name =E<gt> NAME )> for a client: the state of
C<ir.model.fields> read through a login that may read it. A program that has one gives it as
C<stamp_source> (and C<stamp_source_name>); else the config's C<cache_stamp_conf> names an ops config
whose login is used, opened on first need and never for anything else. A config that names
none gives nothing, and a login that may not read the state keeps no field definitions.

=cut

sub _stamp_source ($class, $config, $args) {
    return ( stamp_source => $args->{stamp_source}, stamp_source_name => $args->{stamp_source_name} // 'source' ) if $args->{stamp_source};
    my $path = $config->cache_stamp_conf or return ();
    my $ctx;
    my $src = sub {
        $ctx //= do {
            my $c = Odoo::Ops::Config->load($path);
            Odoo::Ops::Context->new( config => $c, cache => 0 );
        };
        return $ctx->client->fields_stamp;
    };
    my $name = 'conf:' . ( $path =~ s{.*/}{}r );
    return ( stamp_source => sub { my $s = eval { $src->() }; return $s }, stamp_source_name => $name );
}

sub config ($self) { $self->{config} }
sub client ($self) { $self->{client} }
sub guard  ($self) { $self->{guard} }
sub audit  ($self) { $self->{audit} }
sub trail  ($self) { $self->{trail} }
sub actor  ($self) { $self->{actor} }

=head2 login

The login the context runs as (the credential's, else the config's).

=cut

sub login  ($self) { $self->{login} }
sub now    ($self) { $self->{now}->() }

=head2 credential_kind

Which credential this context uses: C<api_key> (a key, from C<api_key_file> or
given in memory), C<password> (a login and a password file, exchanged for a web
session) or C<session> (a web session id the caller holds). Never the value.

=cut

sub credential_kind ($self) { $self->{credential_kind} }

=head2 cache

The L<Odoo::Cache> this context's client remembers in, or undef when the config
says C<cache = 0>, the caller passed C<< cache => 0 >>, or the connection
was given a transport without a C<cache_dir>.

=cut

sub cache ($self) { $self->{cache} }

=head2 data_cache

The L<Odoo::Cache::Data> of this context: it answers a read that names
C<max_age> from a file while Odoo's signal for the model holds, when the
config says C<data_cache = 1> and the cache directory is in use. Always an
object; when the data cache is off every C<read> through it is live. It keeps
files for the login the context runs as; a context on a web session asks Odoo
who the session is first, and keeps none when that is not known.

=cut

sub data_cache ($self) {
    return $self->{data_cache} //= do {
        require Odoo::Cache::Data;
        my $on = $self->{cache} && $self->{config}->data_cache;
        my $login = $self->{login};
        if ( $on && $self->{credential_kind} eq 'session' ) {
            $login = undef;
            if ( my $st = $self->session_transport ) {
                eval { $self->{client}->uid; 1 };
                $login = $st->identity->{login} if $st->identity;
            }
        }
        my $client = $self->{client};
        Odoo::Cache::Data->new(
            ( $on ? ( dir => $self->{cache}->dir, login => $login ) : () ),
            url => $self->{config}->get('url'), db => $self->{config}->get('db'),
            lang   => $self->{config}->get('lang'),
            max_mb => $self->{config}->data_cache_max_mb,
            now    => $self->{now},
            rpc    => sub ( $model, $method, $args, $kw ) { $client->execute_kw( $model, $method, $args, $kw ) },
        );
    };
}

=head2 session_transport

The web-session transport under the guard (the one a C<password> or
C<session> credential selects), or undef when the connection is an RPC
transport. It is the only thing that can fetch a report route, which Odoo
answers to a web session alone.

=cut

sub session_transport ($self) {
    my $t = $self->{guard}->inner;
    return $t if $t->can('session_id') && $t->can('authenticate');
    return undef;
}

=head2 can_reopen_session

True when the credential is C<password>: a lost session can be opened
again from the password file.

=cut

sub can_reopen_session ($self) { defined $self->{password_file} }

=head2 open_session($password, %opts)

Authenticates the session transport with the login and the password (read
again from C<password_file> when not given) and returns the identity.
Called at start by a C<password> context, and again by an operation that
meets a lost session. The password is not kept.

When Odoo wants the second factor (the user has two-factor on) the call dies
with C<kind =E<gt> 'fault'>, category C<second-factor-required> and a C<fix:>
line: ask the person for their Odoo authenticator code and complete the
sign-in with L</complete_totp>. The half-open session is kept on the
transport. C<trusted_device =E<gt> VALUE> is passed on to
L<Odoo::Transport::Session/authenticate>; a device Odoo still trusts signs in
without a code. The sign-in is recorded in the audit as a C<web> call
carrying C<second_factor: totp>; the password, the code and the trusted-device
value are not.

=cut

sub open_session ($self, $password = undef, %opts) {
    my $t = $self->session_transport
        or Odoo::Error->throw( kind => 'usage', message => 'this connection has no web session to open' );
    $password //= Odoo::Ops::Credential->secret_file( $self->{password_file}, 'password_file' )
        if defined $self->{password_file};
    Odoo::Error->throw( kind => 'refused', code => 'needs-session', message => 'no password to open a web session with',
        fix => 'a config whose credential is password (login and password_file)' )
        if !defined $password;
    my $id = $t->authenticate( $self->{config}->get('db'), $self->{login}, $password,
        ( defined $opts{trusted_device} ? ( trusted_device => $opts{trusted_device} ) : () ) );
    return $id if !$id->{pending};
    $self->{guard}->audit_web( 'session.authenticate', 'answered', 0, second_factor => 'totp' );
    Odoo::Error->throw( kind => 'fault', message => "this user's sign-in needs the second factor (Odoo's authenticator code)",
        fault_class => 'oom.SecondFactorRequired',
        fix => 'ask the person for their Odoo authenticator code and complete the sign-in with complete_totp' );
}

=head2 complete_totp($code, remember =E<gt> 0|1)

Finishes a sign-in that C<open_session> left waiting for the code
(L<Odoo::Transport::Session/complete_totp>) and returns the identity. A wrong
code dies as category C<second-factor> and the sign-in stays open. Recorded
in the audit as a C<web> call C<session.totp> carrying C<second_factor: totp>
and its outcome (C<answered>, or C<fault> with the category); the code is not
in the record.

=cut

sub complete_totp ($self, $code, %opts) {
    my $t = $self->session_transport
        or Odoo::Error->throw( kind => 'usage', message => 'this connection has no web session to complete' );
    my $t0 = Time::HiRes::time();
    my $id = eval { $t->complete_totp( $code, %opts ) };
    my $err = $@;
    my $ms = int( ( Time::HiRes::time() - $t0 ) * 1000 );
    if ($err) {
        my $cat = ref $err && $err->can('fault_category') ? $err->fault_category : undef;
        $self->{guard}->audit_web( 'session.totp', 'fault', $ms, second_factor => 'totp', ( defined $cat ? ( fault_category => $cat ) : () ) );
        die $err;
    }
    $self->{guard}->audit_web( 'session.totp', 'answered', $ms, second_factor => 'totp' );
    return $id;
}

sub approval     ($self) { $self->{config}->approval }
sub plan_ttl     ($self) { $self->{config}->plan_ttl }
sub instance     ($self) { $self->{config}->instance }
sub allow_writes ($self) { $self->{config}->allow_writes }

=head2 profile($pack)

The pack's profile for this server, loaded once. The series is the
config's C<profile_series> if set, otherwise the server's own. The profile
reads the installed modules through L<Odoo::Ops::Modules> when it needs them.

=cut

sub profile ($self, $pack) {
    return $self->{profiles}{$pack} //= do {
        my $p = Odoo::Ops::Profile->load(
            pack   => $pack,
            series => $self->{config}->get('profile_series') // $self->{client}->server_series,
            dirs   => $self->{profile_dirs},
        );
        # validate asks which modules are installed only when a field it maps is missing
        Scalar::Util::weaken( my $me = $self );
        $p->modules_from( sub { require Odoo::Ops::Modules; $me ? Odoo::Ops::Modules->installed($me) : undef } );
        $p;
    };
}

=head2 behaviour($model)

The L<Odoo::Ops::Behaviour> of a physical model for this server's
series (cached; an unknown model answers an empty behaviour).

=cut

sub behaviour ($self, $model) {
    require Odoo::Ops::Behaviour;
    return $self->{behaviours}{$model} //= Odoo::Ops::Behaviour->load(
        model  => $model,
        series => $self->{config}->get('profile_series') // $self->{client}->server_series,
        dirs   => $self->{profile_dirs},
    );
}

=head2 run_dir($op_name)

Creates and returns C<< <runs_dir>/<UTC stamp>-<op> >> (once per
context), and redirects the audit to C<audit.jsonl> inside it.

=cut

sub run_dir ($self, $op) {
    return $self->{run_dir} if $self->{run_dir};
    my $root = $self->{config}->get('runs_dir')
        or Odoo::Error->throw( kind => 'config', message => 'config has no runs_dir' );
    my $stamp = Odoo::Ops::iso_time( $self->now ) =~ tr/-:TZ//dr;
    my $base  = File::Spec->catdir( $root, "$stamp-$op" );
    my ( $dir, $n ) = ( $base, 1 );
    $dir = $base . '-' . ++$n while -e $dir;
    make_path($dir);
    $self->use_run_dir($dir);
    return $dir;
}

=head2 use_run_dir($dir)

Adopts an existing run directory (apply writes next to its plan).

=cut

sub use_run_dir ($self, $dir) {
    my $held = $self->{audit}->records;
    my $file = Odoo::Ops::Audit->new(
        path  => File::Spec->catfile( $dir, 'audit.jsonl' ),
        now   => $self->{now},
        trail => $self->{trail},
    );
    $file->replay(%$_) for @$held;
    $self->{audit} = $file;
    $self->{guard}->set_audit($file);
    $self->{run_dir} = $dir;
    Odoo::Ops::Acting->adopt($self) if $self->{act};
    return $dir;
}

1;
