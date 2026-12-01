package Odoo::Ops::Config;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Odoo::Error;

=head1 NAME

Odoo::Ops::Config - key=value connection files

=head1 SYNOPSIS

    my $conf = Odoo::Ops::Config->load('/srv/data/conf/crm.conf');
    $conf->get('url');
    $conf->allow_writes;     # true only for a literal "allow_writes = 1"

=head1 DESCRIPTION

The same format the OOM integration tests use: one C<key = value> per
line, C<#> comments, blank lines ignored. Recognised keys:

    url db login          the connection (required)
    credential            strategy name, default 'file' (Odoo::Ops::Credential)
    api_key_file          for the file strategy; mode must deny group/other
    password_file         for the password strategy: a file holding the login's
                          password alone, owner-only; the context opens a web
                          session with it (needed by core.report's render)
    transport             jsonrpc (default), xmlrpc or json2 (19+; needs an API key)
    timeout               seconds per request
    max_response_bytes    cap on one answer
    max_inline_bytes      cap on the bytes core.report inline=1 returns in one report, default 10485760 (10 MiB)
    max_input_bytes       cap on one input file or body an outside party can supply (a CSV, JSON or YAML file read by
                          rows, a mapping, a plan), refused/input-too-large before it is parsed; default 67108864 (64 MiB)
    lang tz               default context
    actor                 who is running operations (audit), default $USER
    runs_dir              where run folders are created
    profile_dir           extra profile search root
    profile_series        pin a profile series instead of the server's
    allow_writes          1 to permit apply on this instance; anything
                          else, or absent, means read-only
    approval              required (default): apply needs an approved run;
                          self: the same gate, and a workflow tool (oom-mailshot)
                          may record the approval of the plan it has just
                          planned, as the actor, so one call plans, approves
                          and applies; oom-ops itself treats it as required;
                          none: apply needs no approval (tests, trusted batch)
    mailcatcher           optional URL of a mail catcher's JSON API (Mailpit,
                          http://127.0.0.1:8025) that oom-mailshot reads to
                          show a test mail; a development aid, never a target
    plan_ttl              seconds a plan stays applicable, default 86400
    blob_min              bytes: a value over this, and every datas and raw of an ir.attachment, is kept
                          once in the run folder's blobs/ and the plan and journal hold a reference
                          (default 65536)
    record_reads          1 (default): oom-ops run of a read leaves a run folder with
                          its report.json; 0: it prints and leaves nothing, as
                          --check does (a shared instance, an agent that reads a lot)
    audit_log             a path: one JSON-lines file, appended to by every command run with this
                          config (created 0600; refused at load when other users can write it)
    audit_syslog          1: send each audit line to syslog as well (default 0)
    audit_syslog_facility user (default), auth, authpriv, daemon, local0 .. local7
    audit_level           core (default): one line per event; transaction: and one per RPC call
    audit_required        1: a command does not start unless every destination can be written,
                          and stops before the next call to Odoo if a line cannot be written
    cache                 1 (default): remember the uid of an API key and the server version and field definitions
                          in the cache directory, so a new process does not ask Odoo again; 0: remember nothing
    cache_dir             where the cache lives, default $XDG_CACHE_HOME/oom or ~/.cache/oom (owner-only)
    cache_ttl_version     seconds a remembered server version is used, default 300 (0: always ask)
    cache_ttl_fields_stamp seconds the state of ir.model.fields is shared between processes, default 5 (0: every process reads it)
    cache_ttl_stamp_denied seconds a refusal to read ir.model.fields is remembered, default 300 (0: ask every time)
    cache_ttl_fields_unstamped seconds field definitions kept for a login with no readable state are used, default 300
                          (0: fetched every time); a changed schema is seen within it
    cache_stamp_conf      path of an ops config whose login may read ir.model.fields: the state is read through it for every
                          login, so a person who may not read it still keeps field definitions (default: none)
    cache_ttl_session     oomd only: seconds a session's identity is remembered in a worker's memory, default 60 (0: ask every time)
    data_cache            1: a read that names max_age may be answered from a file in the cache directory (default 0)
    data_cache_max_mb     most megabytes of data cache kept per login, default 200; the oldest files go first
    namespaces            a comma list of extra operation namespaces (Perl packages on @INC), as $ODOO_OPS_NAMESPACES
                          gives them; the registry takes these, then the environment's; oomd reads it on every reload
    pack_dirs             a colon list of directories that hold packs (docs/OPS.md, Packs); default
                          $ODOO_OOM_PACK_DIRS, else /usr/share/odoo-oom/packs when odoo-oom-packs is installed
    pack                  a comma list limiting which packs of those directories load; default all
    act_as_conf           path of an ops config whose login is the service credential an operation that
                          declares acts_for writes with (docs/OPS.md, Acting for a person); it names the
                          same url and db as this config. oomd names it with act_as, a label (default: none)

    service_only_allow    a comma list of further operations that may run as the service credential for no person
                          (pay.settle always may, unless pay_settle = off); a pack's service_only operation is
                          refused not-permitted until named here
    pay_settle            on (default) or off: off refuses pay.settle, the pay pack's payment recorded with no customer
                          session (packs/pay/README.md); for an instance that wants no person-less payment write

    field_policy          a YAML file (mode 0600 or 0640) naming fields this config never reads and reports
                          core.report refuses (docs/OPS.md, Field policy); loaded and checked with the config

An unknown key is refused, so a typo in C<allow_writes> can never
silently read as "writes off" or "writes on".

Values are never echoed by this module; C<api_key> inline is refused
outright - keys live in their own file.

=cut

my %KNOWN = map { $_ => 1 } qw(
    url db login credential api_key_file password_file transport timeout
    max_response_bytes max_inline_bytes max_input_bytes lang tz actor runs_dir profile_dir
    profile_series allow_writes name ssl_ca_file ssl_verify session
    approval plan_ttl mailcatcher record_reads blob_min
    audit_log audit_syslog audit_syslog_facility audit_level audit_required
    cache cache_dir cache_ttl_version cache_ttl_fields_stamp cache_ttl_stamp_denied cache_ttl_fields_unstamped cache_stamp_conf cache_ttl_session data_cache data_cache_max_mb
    pack_dirs pack act_as_conf namespaces field_policy pay_settle service_only_allow
);

sub load ($class, $path) {
    my ($config) = $class->load_with_extra($path);
    return $config;
}

=head2 load_with_extra($path, @keys)

C<( $config, \%extra )>: the file read as C<load> reads it, with the named
extra keys taken out of it into C<%extra> instead of being refused as unknown.
A program that has settings of its own beside an ops config (C<oomd>) reads
one file this way.

=cut

sub load_with_extra ($class, $path, @extra) {
    my %extra_ok = map { $_ => 1 } @extra;
    my %extra;
    open my $fh, '<', $path

        or Odoo::Error->throw( kind => 'config', message => "cannot read config $path: $!" );
    my %conf;
    while ( my $line = <$fh> ) {
        chomp $line;
        next if $line =~ /^\s*(#|\z)/;
        my ( $k, $v ) = $line =~ /^\s*([\w.]+)\s*=\s*(.*?)\s*\z/
            or Odoo::Error->throw(
                kind    => 'config',
                message => "$path line $.: expected key = value",
            );
        Odoo::Error->throw(
            kind    => 'config',
            message => "$path: api_key inline is refused; use api_key_file",
        ) if $k eq 'api_key' || $k eq 'password';
        Odoo::Error->throw(
            kind    => 'config',
            message => "$path: a session is a run-time value, never a file entry",
        ) if $k eq 'session';
        if ( $extra_ok{$k} ) { $extra{$k} = $v; next }
        Odoo::Error->throw(
            kind    => 'config',
            message => "$path line $.: unknown key '$k'",
        ) if !$KNOWN{$k};
        $conf{$k} = $v;
    }
    close $fh;
    return ( $class->new( %conf, _path => $path ), \%extra );
}

sub new ($class, %conf) {
    for my $req ( qw(url db), ( defined $conf{session} ? () : 'login' ) ) {
        Odoo::Error->throw( kind => 'config', message => "config missing $req" )
            if !defined $conf{$req} || $conf{$req} eq '';
    }
    Odoo::Error->throw( kind => q(config), message => "approval must be required, self or none, not '$conf{approval}'" )
        if defined $conf{approval} && $conf{approval} !~ /^(?:required|self|none)\z/;
    Odoo::Error->throw( kind => q(config), message => "mailcatcher must be an http:// or https:// URL, not '$conf{mailcatcher}'" )
        if defined $conf{mailcatcher} && $conf{mailcatcher} !~ m{^https?://[^\s/]+(?::\d+)?(?:/\S*)?\z};
    Odoo::Error->throw( kind => q(config), message => "max_inline_bytes must be a whole number of bytes, not '$conf{max_inline_bytes}'" )
        if defined $conf{max_inline_bytes} && $conf{max_inline_bytes} !~ /^[1-9]\d*\z/;
    Odoo::Error->throw( kind => q(config), message => "max_input_bytes must be a whole number of bytes, not '$conf{max_input_bytes}'" )
        if defined $conf{max_input_bytes} && $conf{max_input_bytes} !~ /^[1-9]\d*\z/;
    Odoo::Error->throw( kind => q(config), message => "plan_ttl must be a whole number of seconds, not '$conf{plan_ttl}'" )
        if defined $conf{plan_ttl} && $conf{plan_ttl} !~ /^[1-9]\d*\z/;
    Odoo::Error->throw( kind => q(config), message => "blob_min must be a whole number of bytes, not '$conf{blob_min}'" )
        if defined $conf{blob_min} && $conf{blob_min} !~ /^[1-9]\d*\z/;
    Odoo::Error->throw( kind => q(config), message => "record_reads must be 0 or 1, not '$conf{record_reads}'" )
        if defined $conf{record_reads} && $conf{record_reads} !~ /^[01]\z/;
    Odoo::Error->throw( kind => q(config), message => "cache must be 0 or 1, not '$conf{cache}'" )
        if defined $conf{cache} && $conf{cache} !~ /^[01]\z/;
    Odoo::Error->throw( kind => q(config), message => "cache_ttl_version must be a whole number of seconds, not '$conf{cache_ttl_version}'" )
        if defined $conf{cache_ttl_version} && $conf{cache_ttl_version} !~ /^\d+\z/;
    Odoo::Error->throw( kind => q(config), message => "cache_ttl_session must be a whole number of seconds, not '$conf{cache_ttl_session}'" )
        if defined $conf{cache_ttl_session} && $conf{cache_ttl_session} !~ /^\d+\z/;
    Odoo::Error->throw( kind => q(config), message => "cache_ttl_fields_stamp must be a whole number of seconds, not '$conf{cache_ttl_fields_stamp}'" )
        if defined $conf{cache_ttl_fields_stamp} && $conf{cache_ttl_fields_stamp} !~ /^\d+\z/;
    for my $k (qw(cache_ttl_stamp_denied cache_ttl_fields_unstamped)) {
        Odoo::Error->throw( kind => q(config), message => "$k must be a whole number of seconds, not '$conf{$k}'" )
            if defined $conf{$k} && $conf{$k} !~ /^\d+\z/;
    }
    Odoo::Error->throw( kind => q(config), message => "data_cache must be 0 or 1, not '$conf{data_cache}'" )
        if defined $conf{data_cache} && $conf{data_cache} !~ /^[01]\z/;
    Odoo::Error->throw( kind => q(config), message => "data_cache_max_mb must be a whole number of megabytes above 0, not '$conf{data_cache_max_mb}'" )
        if defined $conf{data_cache_max_mb} && $conf{data_cache_max_mb} !~ /^[1-9]\d*\z/;
    Odoo::Error->throw( kind => q(config), message => 'pack_dirs must be a colon list of directories, not empty' )
        if defined $conf{pack_dirs} && $conf{pack_dirs} !~ /[^:\s]/;
    Odoo::Error->throw( kind => q(config), message => "pack must be a comma list of pack names, not '$conf{pack}'" )
        if defined $conf{pack} && $conf{pack} !~ /\A\s*[a-z][a-z0-9_-]*(?:\s*,\s*[a-z][a-z0-9_-]*)*\s*\z/;
    Odoo::Error->throw( kind => q(config), message => "namespaces must be a comma list of Perl package names, not '$conf{namespaces}'" )
        if defined $conf{namespaces} && $conf{namespaces} !~ /\A\s*[A-Za-z_]\w*(?:::\w+)*(?:\s*,\s*[A-Za-z_]\w*(?:::\w+)*)*\s*\z/;
    Odoo::Error->throw( kind => q(config), message => "pay_settle must be on or off, not '$conf{pay_settle}'" )
        if defined $conf{pay_settle} && $conf{pay_settle} !~ /\A(?:on|off)\z/;
    Odoo::Error->throw( kind => q(config), message => 'act_as_conf must be a path to an ops config, not empty' )
        if defined $conf{act_as_conf} && $conf{act_as_conf} eq '';
    Odoo::Error->throw( kind => q(config), message => 'cache_dir must be a path, not empty' )
        if defined $conf{cache_dir} && $conf{cache_dir} eq '';
    Odoo::Error->throw( kind => q(config), message => "audit_syslog must be 0 or 1, not '$conf{audit_syslog}'" )
        if defined $conf{audit_syslog} && $conf{audit_syslog} !~ /^[01]\z/;
    Odoo::Error->throw( kind => q(config), message => "audit_required must be 0 or 1, not '$conf{audit_required}'" )
        if defined $conf{audit_required} && $conf{audit_required} !~ /^[01]\z/;
    Odoo::Error->throw( kind => q(config), message => "audit_level must be core or transaction, not '$conf{audit_level}'" )
        if defined $conf{audit_level} && $conf{audit_level} !~ /^(?:core|transaction)\z/;
    if ( defined $conf{audit_syslog_facility} ) {
        require Odoo::Ops::Trail;
        my @ok = Odoo::Ops::Trail->facilities;
        Odoo::Error->throw( kind => q(config), message => "audit_syslog_facility must be one of " . join( ', ', @ok ) . ", not '$conf{audit_syslog_facility}'" )
            if !grep { $_ eq $conf{audit_syslog_facility} } @ok;
    }
    Odoo::Error->throw( kind => q(config), message => 'audit_log must be a path, not empty' )
        if defined $conf{audit_log} && $conf{audit_log} eq '';
    if ( defined $conf{audit_log} && -e $conf{audit_log} ) {
        my @st = stat $conf{audit_log};
        Odoo::Error->throw( kind => q(config),
            message => sprintf( 'audit_log %s is mode %04o; other users can write it (chmod 600)', $conf{audit_log}, $st[2] & 07777 ) )
            if $st[2] & 022;
    }
    Odoo::Error->throw( kind => q(config), message => 'audit_required needs audit_log or audit_syslog = 1' )
        if ( $conf{audit_required} // 0 ) eq '1' && !defined $conf{audit_log} && ( $conf{audit_syslog} // 0 ) ne '1';
    my $self = bless {%conf}, $class;
    # the policy is read and checked now, so a bad file stops the load and nothing connects
    if ( defined $conf{field_policy} ) {
        require Odoo::FieldPolicy;
        $self->{_field_policy} = Odoo::FieldPolicy->load( $conf{field_policy} );
    }
    return $self;
}

# One sentence, said by doctor and by oom-mailshot test, so an agent meets the
# same words wherever the missing key shows (second try-out, item 1).
sub no_catcher_sentence ($class) {
    return 'no mailcatcher key: oom-mailshot test shows mailing.preview\'s rendering instead; on a development cluster add `mailcatcher = http://127.0.0.1:8025`';
}

sub get ($self, $key) { $self->{$key} }

# the field policy (docs/OPS.md, Field policy): an Odoo::FieldPolicy, or undef when the config has none
sub field_policy ($self) { $self->{_field_policy} }

sub path ($self) { $self->{_path} }

sub allow_writes ($self) { ( $self->{allow_writes} // '' ) eq '1' }

sub approval ($self) { $self->{approval} // q(required) }

sub plan_ttl ($self) { $self->{plan_ttl} // 86400 }

# the size over which a value is kept once in the run folder (docs/OPS.md, Large values)
sub blob_min ($self) { $self->{blob_min} // 65536 }

# whether a read leaves a run folder; a write always does
sub record_reads ($self) { ( $self->{record_reads} // 1 ) eq '1' }

# the cache a config asks for (docs/OPS.md, Speed): on unless cache = 0
sub cache_enabled     ($self) { ($self->{cache} // 1) eq '1' }
sub cache_dir         ($self) { $self->{cache_dir} }
sub cache_ttl_version ($self) { $self->{cache_ttl_version} // 300 }
sub cache_ttl_fields_stamp ($self) { $self->{cache_ttl_fields_stamp} // 5 }
sub cache_ttl_stamp_denied ($self) { $self->{cache_ttl_stamp_denied} // 300 }
sub cache_ttl_fields_unstamped ($self) { $self->{cache_ttl_fields_unstamped} // 300 }
sub cache_stamp_conf ($self) { $self->{cache_stamp_conf} }
sub cache_ttl_session ($self) { $self->{cache_ttl_session} // 60 }
sub act_as_conf       ($self) { $self->{act_as_conf} }
# the data cache (docs/OPS.md, Data cache): off unless data_cache = 1
sub data_cache        ($self) { ( $self->{data_cache} // 0 ) eq '1' }
sub data_cache_max_mb ($self) { $self->{data_cache_max_mb} // 200 }

# the directories that hold packs: this config's pack_dirs, else $ODOO_OOM_PACK_DIRS, else the installed ones
sub pack_dirs ($self) {
    my $v = $self->{pack_dirs};
    $v = $ENV{ODOO_OOM_PACK_DIRS} if !defined $v || !length $v;
    return grep { length } split /:/, $v if defined $v && length $v;
    return grep { -d } '/usr/share/odoo-oom/packs';
}

# the extra operation namespaces this config names (docs/OPS.md, oomd); the registry adds the environment's after them
sub namespaces ($self) { return grep { length } map { s/^\s+|\s+\z//gr } split /,/, $self->{namespaces} // '' }

# the packs that may load (empty: every pack of the directories)
sub pack_only ($self) { return grep { length } map { s/^\s+|\s+\z//gr } split /,/, $self->{pack} // '' }

# the audit a config asks for: a file, syslog, or both
sub audit_enabled  ($self) { defined $self->{audit_log} || ( $self->{audit_syslog} // 0 ) eq '1' }
sub audit_syslog   ($self) { ( $self->{audit_syslog} // 0 ) eq '1' }
sub audit_required ($self) { ( $self->{audit_required} // 0 ) eq '1' }
sub audit_level    ($self) { $self->{audit_level} // 'core' }
sub audit_facility ($self) { $self->{audit_syslog_facility} // 'user' }

# Stable identity of the target, for binding plans to an instance.
sub instance ($self) {
    return { url => $self->{url} =~ s{/+\z}{}r, db => $self->{db}, login => $self->{login} };
}

1;
