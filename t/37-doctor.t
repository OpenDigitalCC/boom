use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use POSIX ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Profile;
use Odoo::Ops::Registry;

my $tmp    = tempdir( CLEANUP => 1 );
my $SECRET = 'k3y-VALUE-that-must-never-print-9f2c';
my $NOW    = 1_790_000_000;
my $JSON   = JSON::PP->new->utf8->canonical;

sub spew ($path, $text, $mode = 0600) {
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
    chmod $mode, $path;
    return $path;
}

# a CA certificate, when openssl is here to make one
my $ca = "$tmp/ca.pem";
my $have_ssl = !system( 'openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes',
    '-keyout', "$tmp/ca.key", '-out', $ca, '-days', '30', '-subj', '/CN=Doctor Test CA', '-batch' ) && -s $ca;
if ( !$have_ssl ) { spew( $ca, "-----BEGIN CERTIFICATE-----\nnot a certificate\n-----END CERTIFICATE-----\n", 0644 ) }

my $key = spew( "$tmp/key", "$SECRET\n" );
mkdir "$tmp/runs";

# a fake whose profile models answer fields_get with every mapped field
my %fields = (
    'res.company'        => { name => { type => 'char', store => 1 } },
    'ir.module.module'   => { name => { type => 'char', store => 1 }, state => { type => 'char', store => 1 } },
    'ir.config_parameter' => { key => { type => 'char', store => 1 }, value => { type => 'char', store => 1 } },
    'ir.mail_server'     => { name => { type => 'char', store => 1 } },
    'ir.actions.report'  => { name => { type => 'char', store => 1 } },
    'ir.model.data'      => { name => { type => 'char', store => 1 } },
    'ir.cron'            => { name => { type => 'char', store => 1 } },
);
for my $pack (qw(crm stock mailing sale sale_stock purchase account discuss helpdesk)) {
    my $p = Odoo::Ops::Profile->load( pack => $pack, series => 16 );
    for my $lm ( $p->models ) {
        $fields{ $p->model_name($lm) } = { %{ $fields{ $p->model_name($lm) } // {} }, map { $_ => { type => 'char', store => 1 } } @{ $p->physical_fields($lm) } };
    }
}

sub user_row (%over) {
    return { id => 2, login => 'tester', name => 'Test User', email => 'tester@ours.example', notification_type => 'email', %over };
}

sub fake (%o) {
    my $user = $o{user} // user_row();
    return Odoo::Test::FakeOdoo->new(
        series => $o{series} // 16,
        fields => \%fields,
        records => {
            'ir.module.module' => [ map { { name => $_, state => 'installed' } } qw(crm sale_management account stock hr_expense portal product_expiry base_vat mail contacts stock_account sale sale_stock purchase mass_mailing) ],
            'ir.config_parameter' => [
                { key => 'web.base.url',         value => $o{base_url} // 'https://odoo.example' },
                { key => 'mail.catchall.domain', value => 'odoo.example' },
            ],
        },
        methods => {
            'res.users.read'       => sub ( $f, $a, $k ) { [$user] },
            'res.users.has_group'  => sub ( $f, $a, $k ) { $a->[0] eq 'base.group_portal' ? 0 : 1 },
            'res.company.search_count' => sub ( $f, $a, $k ) { 1 },
            'ir.mail_server.search_count' => sub ( $f, $a, $k ) { $o{mail_servers} // 1 },
            'ir.model.data.search_count'  => sub ( $f, $a, $k ) { 1 },
            'ir.cron.search_count'        => sub ( $f, $a, $k ) { 1 },
            ( $o{no_wk_state} ? () : ( 'ir.actions.report.get_wkhtmltopdf_state' => sub ( $f, $a, $k ) { $o{wk} // 'ok' } ) ),
        },
    );
}

# stubs for the two things that leave the process
package StubHttp {
    sub new ( $c, %a ) { bless {%a}, $c }
    sub get ( $s, $url ) {
        return { success => 1, status => $s->{login_status} // 200, reason => 'x', content => '',
            headers => { date => POSIX::strftime( '%a, %d %b %Y %H:%M:%S GMT', gmtime( $NOW + ( $s->{skew} // 0 ) ) ) } };
    }
    sub post ( $s, $url, $o ) {
        return { success => 1, status => 200, reason => 'OK',
            content => $s->{dblist} // '{"jsonrpc":"2.0","id":1,"error":{"code":200,"data":{"name":"odoo.exceptions.AccessDenied"}}}' };
    }
}
package main;

sub tls_ok ( $host, $port, $cafile ) { return { verified => 1, subject => '/CN=odoo.example', not_after => $NOW + 90 * 86400 } }

sub conf (%o) {
    my $name = $o{name} // 'site';
    my @lines = (
        'url = https://odoo.example', 'db = d1', 'login = tester',
        "api_key_file = " . ( $o{key} // $key ), "ssl_ca_file = " . ( $o{ca} // $ca ),
        "runs_dir = " . ( $o{runs} // "$tmp/runs" ),
        ( exists $o{writes} ? ( $o{writes} ? ("allow_writes = $o{writes}") : () ) : ('allow_writes = 1') ),
        ( $o{transport} ? ("transport = $o{transport}") : () ),
        @{ $o{extra} // [] },
    );
    return spew( "$tmp/$name.conf", join( "\n", @lines ) . "\n" );
}

sub examine ( $path, %o ) {
    return Odoo::Ops::Core::Doctor->examine(
        $path,
        catcher_http => $o{catcher_http},
        now       => sub { $NOW },
        transport => $o{fake} // fake(),
        http      => StubHttp->new( %{ $o{http} // {} } ),
        tls       => $o{tls} // \&tls_ok,
    );
}

sub by_name ($r) { return { map { $_->{name} => $_ } @{ $r->{checks} } } }
sub status ( $r, $n ) { my $c = by_name($r)->{$n}; return $c ? $c->{status} : 'absent' }
sub nonok ($r) { return join ',', map { "$_->{name}=$_->{status}" } grep { $_->{status} !~ /^(?:ok|info)\z/ } @{ $r->{checks} } }

# the operation is registered and is a read operation
my $reg = Odoo::Ops::Registry->new;
is( $reg->class_for('core.doctor'), 'Odoo::Ops::Core::Doctor', 'core.doctor is registered' );
ok( !$reg->class_for('core.doctor')->writes, 'core.doctor is a read operation' );

# --- a healthy config -------------------------------------------------------
{
    my $r = examine( conf() );
    is( nonok($r), $have_ssl ? '' : 'tls.ca=fail', 'every check ok on a healthy config' ) if $have_ssl;
    is( $r->{summary}{exit}, 0, 'exit 0: all ok' ) if $have_ssl;
    is( $r->{series}, 16, 'series reported' );
    is( $r->{uid}, 2, 'uid reported' );
    for my $n (qw(config.file config.keys config.url config.fields config.transport config.json config.runs_dir config.writes credential.key_file
        tls.ca tls.chain reach.version reach.login_page reach.clock db.list auth.transport auth.login auth.user auth.groups
        db.served profile.crm profile.stock profile.mailing behaviour.crm.lead behaviour.stock.picking probe.acting_user_email module.crm
        write.base_url write.catchall write.mail_server write.notification_type runs config.mailcatcher transport.session server.wkhtmltopdf)) {
        isnt( status( $r, $n ), 'absent', "check $n is present" );
    }
    like( by_name($r)->{'config.json'}{detail}, qr/\A(?:JSON::PP \(pure Perl\)|(?:Cpanel::JSON::XS|JSON::XS) \(\d)/, 'the JSON encoder in use is reported' );
    is( status( $r, 'config.json' ), 'ok', '... and its absence is not a fault' );
    like( by_name($r)->{'tls.chain'}{detail}, qr/subject \/CN=odoo\.example; expires 2026-\d\d-\d\dT.* \(90 days\)/, 'TLS subject and expiry reported' );
    like( by_name($r)->{'db.list'}{detail}, qr/refused.*closed/, 'a refused db/list is the good case' );
    like( by_name($r)->{'module.crm'}{detail}, qr/^module crm: installed$/, 'a module the files name is listed installed' );
    is( status( $r, 'module.crm' ), 'ok', '... ok' );
    is( status( $r, 'module.crm_iap_mine' ), 'info', 'a module the files name and the server lacks is information' );
    like( by_name($r)->{'module.crm_iap_mine'}{detail}, qr/^module crm_iap_mine: not installed; not applicable here: \S/, '... saying what it makes not applicable' );
    ok( !exists by_name($r)->{modules}, 'no fixed list line: the lines come from the files' );

    # no secret anywhere, in either form
    my $text = Odoo::Ops::Core::Doctor->format_text($r);
    unlike( $text, qr/\Q$SECRET\E/, 'the key value is not in the human output' );
    unlike( $JSON->encode($r), qr/\Q$SECRET\E/, 'the key value is not in the JSON' );
    like( $text, qr/^summary: .*exit \d$/m, 'the human form ends with a summary line' );
    like( $text, qr/^ok\s+config\.file\s/m, 'one line per check, status first' );

    # JSON shape
    is_deeply( [ sort keys %$r ], [qw(checks series summary uid)], 'JSON top-level keys' );
    ok( !( grep { join( ',', sort keys %$_ ) ne 'detail,name,status' } @{ $r->{checks} } ), 'each check is { name, status, detail }' );
    ok( !( grep { $_->{status} !~ /^(?:ok|warn|fail|skipped|info)\z/ } @{ $r->{checks} } ), 'statuses are ok, warn, fail, skipped, info' );
    is_deeply( [ sort keys %{ $r->{summary} } ], [qw(exit fail info ok skipped text warn)], 'summary keys' );
}

# --- what this user may not read: info lines carrying Odoo's refusal ---------------------
{
    my $ok = examine( conf() );
    is( status( $ok, "probe.rights:$_" ), 'ok', "probe.rights:$_ is ok for a user who may read it" ) for qw(ir.model.data ir.cron ir.mail_server ir.config_parameter);

    my $fake = fake();
    $fake->refuse_model( 'ir.model.data', 'Model Data', 'Administration/Access Rights' );
    $fake->refuse_model( 'ir.cron', 'Scheduled Actions', 'Administration/Settings' );
    delete $fake->{methods}{"$_.search_count"} for qw(ir.model.data ir.cron);
    my $r = examine( conf(), fake => $fake );
    is( status( $r, 'probe.rights:ir.model.data' ), 'info', 'ir.model.data refused is information, not a warning' );
    like( by_name($r)->{'probe.rights:ir.model.data'}{detail}, qr/^ir\.model\.data is not readable by this user: You are not allowed to access 'Model Data' \(ir\.model\.data\) records\..*Administration\/Access Rights/, '... carrying Odoo\'s own refusal, model and groups' );
    like( by_name($r)->{'probe.rights:ir.cron'}{detail}, qr/\(ir\.cron\) records\..*Administration\/Settings/, 'and the cron' );
    is( status( $r, 'probe.rights:ir.mail_server' ), 'ok', 'a model still readable stays ok' );
    is( nonok($r), $have_ssl ? '' : 'tls.ca=fail', 'and nothing else turns into a warning or a failure' );
    is( $r->{summary}{exit}, $have_ssl ? 0 : 2, 'the exit code is unchanged' );
}

# --- a user who may not read the module list or the parameters: info, not warn (primitives-8 item 1) ------
{
    my $base = examine( conf() );
    my @mods = grep { /^module\./ } keys %{ by_name($base) };
    ok( scalar @mods, 'the healthy fake has module lines to withhold' );

    my $fake = fake();
    $fake->refuse_model( 'ir.module.module',    'Module', 'Administration/Settings' );
    $fake->refuse_model( 'ir.config_parameter', 'Parameter', 'Administration/Settings' );
    $fake->refuse_model( 'ir.mail_server',      'Outgoing Mail Servers', 'Administration/Settings' );
    delete $fake->{methods}{'ir.mail_server.search_count'};
    my $r = examine( conf(), fake => $fake );
    is( scalar( grep { /^module\./ } keys %{ by_name($r) } ), 0, 'a user who may not read modules gets no module line: nothing is claimed about any module' );
    is( scalar( grep { /^profile\./ && by_name($r)->{$_}{detail} =~ /not applicable here/ } keys %{ by_name($r) } ), 0, '... and no pack is called not applicable' );
    is( status( $r, 'modules' ), 'info', 'modules is information' );
    like( by_name($r)->{modules}{detail}, qr/ir\.module\.module is not readable by this user.*Administration\/Settings/, '... naming the model and the group' );
    is( status( $r, 'write.base_url' ), 'info', 'write.base_url is information' );
    like( by_name($r)->{'write.base_url'}{detail}, qr/ir\.config_parameter is not readable by this user.*Administration\/Settings/, '... naming the model and the group' );
    is( status( $r, 'write.catchall' ), 'skipped', 'write.catchall stays skipped' );
    is( status( $r, 'write.mail_server' ), 'info', 'write.mail_server is information' );
    is( nonok($r), $have_ssl ? 'write.catchall=skipped' : 'tls.ca=fail,write.catchall=skipped', 'nothing else is a warning' );
    is( $r->{summary}{exit}, $have_ssl ? 0 : 2, 'a healthy instance read by such a user exits 0' );
}

# --- the mail catcher key: three outcomes ------------------------------------
{
    package CatcherHttp {
        sub new ($c, %a) { bless {%a, urls => []}, $c }
        sub get ($s, $url) {
            push @{ $s->{urls} }, $url;
            return { success => 0, status => 599, content => 'Could not connect' } if $s->{down};
            return { success => 1, status => 200, reason => 'OK', content => '{"Version":"v1"}' };
        }
    }
    my $none = examine( conf() );
    is( status( $none, 'config.mailcatcher' ), 'info', 'no mailcatcher key is information' );
    like( by_name($none)->{'config.mailcatcher'}{detail}, qr/no mailcatcher key: oom-mailshot test shows mailing\.preview's rendering instead; on a development cluster add `mailcatcher = http:\/\/127\.0\.0\.1:8025`/, '... saying what the test does and what to add' ) if 1;
    is( $none->{summary}{exit}, $have_ssl ? 0 : 2, '... and the exit code is unchanged' );
    like( Odoo::Ops::Core::Doctor->format_text($none), qr/^info\s+config\.mailcatcher\s/m, '... printed as an info line' );
    is( scalar( grep { $_->{status} eq 'info' && $_->{name} !~ /^module\./ } @{ $none->{checks} } ), 8, '... counted apart from the warnings (with config.deps, transport.session, config.cache, config.data_cache, config.fields_cache and posture, also information, and profile.helpdesk, not applicable without its module)' );

    my $up = CatcherHttp->new;
    my $r  = examine( conf( extra => ['mailcatcher = http://127.0.0.1:8025'] ), fake => fake(), catcher_http => $up );
    is( status( $r, 'config.mailcatcher' ), 'ok', 'a catcher that answers is ok' );
    like( by_name($r)->{'config.mailcatcher'}{detail}, qr{http://127\.0\.0\.1:8025}, '... naming the URL' );
    is( $up->{urls}[0], 'http://127.0.0.1:8025/api/v1/info', '... asked at /api/v1/info' );

    my $r2 = examine( conf( extra => ['mailcatcher = http://127.0.0.1:8025'] ), catcher_http => CatcherHttp->new( down => 1 ) );
    is( status( $r2, 'config.mailcatcher' ), 'warn', 'a catcher that does not answer warns' );
    like( by_name($r2)->{'config.mailcatcher'}{detail}, qr/does not answer.*Could not connect/, '... saying why' );
    is( $r2->{summary}{exit}, 1, '... exit 1' );
}

# --- each fault in turn -----------------------------------------------------
{
    my $r = examine( conf( key => "$tmp/nosuch.key" ) );
    is( status( $r, 'credential.key_file' ), 'fail', 'a missing key file fails' );
    like( by_name($r)->{'credential.key_file'}{detail}, qr/nosuch\.key/, '... naming the file' );
    is( status( $r, 'auth.login' ), 'skipped', '... and authentication is skipped' );
    is( status( $r, 'reach.version' ), 'ok', '... while the unauthenticated checks still run' );
    is( status( $r, 'profile' ), 'skipped', '... and so are the profile checks' );
    is( $r->{summary}{exit}, 2, 'exit 2 on a failure' );
}
{
    my $loose = spew( "$tmp/loose.key", "$SECRET\n", 0644 );
    my $r = examine( conf( key => $loose ) );
    is( status( $r, 'credential.key_file' ), 'fail', 'a 0644 key file fails' );
    like( by_name($r)->{'credential.key_file'}{detail}, qr/mode 0644.*chmod 600/, '... saying the mode' );
    unlike( Odoo::Ops::Core::Doctor->format_text($r), qr/\Q$SECRET\E/, '... without printing the key' );
    is( status( $r, 'auth.login' ), 'skipped', '... and authentication is skipped' );
}
{
    my $empty = spew( "$tmp/empty.key", '' );
    is( status( examine( conf( key => $empty ) ), 'credential.key_file' ), 'fail', 'an empty key file fails' );
    is( status( examine( conf( key => $tmp ) ), 'credential.key_file' ), 'fail', 'a directory as key file fails' );
}
{
    my $r = examine( conf( ca => "$tmp/nosuch-ca.pem" ) );
    is( status( $r, 'tls.ca' ), 'fail', 'a bad CA path fails' );
    like( by_name($r)->{'tls.ca'}{detail}, qr/nosuch-ca\.pem/, '... naming the file' );
    is( status( $r, 'tls.chain' ), 'skipped', '... the chain is skipped' );
    is( status( $r, 'reach.version' ), 'skipped', '... and so is reachability' );
    is( status( $r, 'auth.login' ), 'skipped', '... and authentication' );
    is( status( $r, 'config.file' ), 'ok', '... while the config checks stand' );

    my $junk = spew( "$tmp/junk.pem", "hello\n" );
    is( status( examine( conf( ca => $junk ) ), 'tls.ca' ), 'fail', 'a CA file with no certificate fails' );
}
{
    my $r = examine( conf(), tls => sub { { verified => 0, error => 'certificate verify failed' } } );
    is( status( $r, 'tls.chain' ), 'fail', 'a chain that does not verify fails' );
    like( by_name($r)->{'tls.chain'}{detail}, qr/certificate verify failed/, '... with the reason' );
    is( status( $r, 'reach.version' ), 'skipped', '... and reachability is skipped' );

    my $warn = examine( conf( extra => ['ssl_verify = 0'] ), tls => sub { { verified => 0, error => 'x' } } );
    is( status( $warn, 'tls.chain' ), 'warn', 'ssl_verify = 0 makes an unverified chain a warning' );
    is( status( $warn, 'reach.version' ), 'ok', '... and the run goes on' );

    my $soon = examine( conf(), tls => sub { { verified => 1, subject => '/CN=x', not_after => $NOW + 5 * 86400 } } );
    is( status( $soon, 'tls.chain' ), 'warn', 'a certificate under 14 days from expiry warns' );
}
{
    # judged against its own lifetime (tls.chain, doctor-42)
    my $leaf = sub ( $life, $left ) {
        return sub { { verified => 1, subject => '/CN=x', not_after => $NOW + $left, not_before => $NOW + $left - $life } };
    };
    my $h = 3600;
    my $d = 86400;
    my $ok = examine( conf(), tls => $leaf->( 12 * $h, 8.2 * $h ) );
    is( status( $ok, 'tls.chain' ), 'ok', 'a 12-hour leaf with 8 hours left is ok' );
    like( by_name($ok)->{'tls.chain'}{detail}, qr/\(8\.2 hours left of a 12-hour certificate\)/, '... stating hours' );
    my $late = examine( conf(), tls => $leaf->( 12 * $h, 1 * $h ) );
    is( status( $late, 'tls.chain' ), 'warn', 'a 12-hour leaf with 1 hour left warns' );
    like( by_name($late)->{'tls.chain'}{detail}, qr/1\.0 hours left of a 12-hour certificate\).*renewal is overdue: under a sixth of its lifetime is left/, '... saying why' );
    is( status( examine( conf(), tls => $leaf->( 12 * $h, -60 ) ), 'tls.chain' ), 'fail', 'an expired leaf fails' );
    my $long = examine( conf(), tls => $leaf->( 90 * $d, 20 * $d ) );
    is( status( $long, 'tls.chain' ), 'ok', 'a 90-day leaf with 20 days left is ok' );
    like( by_name($long)->{'tls.chain'}{detail}, qr/\(20 days left of a 90-day certificate\)/, '... stating days' );
    is( status( examine( conf(), tls => $leaf->( 90 * $d, 10 * $d ) ), 'tls.chain' ), 'warn', 'a 90-day leaf with 10 days left warns' );
    my $none = examine( conf(), tls => sub { { verified => 1, subject => '/CN=x', not_after => $NOW + 20 * $d } } );
    is( status( $none, 'tls.chain' ), 'ok', 'no not_before: 20 days is ok under the 14-day rule' );
}
{
    my $r = examine( conf( extra => ['nonsense = 1'] ) );
    is( status( $r, 'config.keys' ), 'fail', 'an unknown key fails' );
    like( by_name($r)->{'config.keys'}{detail}, qr/unknown key 'nonsense'/, '... naming it' );
    is( status( $r, 'reach.version' ), 'skipped', '... and the rest is skipped' );
    is( $r->{summary}{exit}, 2, '... exit 2' );
    is( status( examine("$tmp/absent.conf"), 'config.file' ), 'fail', 'a missing config file fails' );
}
{
    my $r = examine( conf( writes => 0 ) );
    is( status( $r, 'config.writes' ), 'warn', 'allow_writes absent warns' );
    is( status( $r, 'write.base_url' ), 'absent', '... and write readiness is not examined' );
    is( $r->{summary}{exit}, 1, '... exit 1' );
    is( status( examine( conf( writes => 1, extra => [] ), ), 'config.writes' ), 'ok', 'allow_writes = 1 is ok' );
    is( status( examine( conf( writes => 'yes' ) ), 'config.writes' ), 'warn', 'allow_writes = yes is read as off, and warns' );
}
{
    my $r = examine( conf( runs => "$tmp/no/such/runs" ) );
    is( status( $r, 'config.runs_dir' ), 'fail', 'a runs_dir whose parent is missing fails' );
    my $r2 = examine( conf( runs => "$tmp/newruns" ) );
    is( status( $r2, 'config.runs_dir' ), 'warn', 'a runs_dir that can be created warns' );
}
{
    my $r = examine( conf( extra => ['url = ftp://x'] ) );
    # a repeated key: the last wins, so the url is now not http(s)
    is( status( $r, 'config.url' ), 'fail', 'a url that is not http(s) fails' );
}

# --- the live checks --------------------------------------------------------
{
    my $r = examine( conf( transport => 'json2' ) );
    is( status( $r, 'auth.transport' ), 'fail', 'json2 on series 16 fails' );
    like( by_name($r)->{'auth.transport'}{detail}, qr/19 only.*series 16/, '... saying why' );
    is( status( $r, 'auth.login' ), 'skipped', '... and authentication is skipped' );

    my $r19 = examine( conf( transport => 'json2' ), fake => fake( series => 19 ) );
    is( status( $r19, 'auth.transport' ), 'ok', 'json2 on series 19 is served' );
}
{
    my $r = examine( conf(), fake => fake( user => user_row( email => '' ) ) );
    is( status( $r, 'auth.user' ), 'warn', 'a user with no email warns' );
    is( status( $r, 'probe.acting_user_email' ), 'warn', '... and so does the behaviour probe' );
}
{
    my $r = examine( conf(), http => { skew => 300 } );
    is( status( $r, 'reach.clock' ), 'warn', 'a clock 300 s out warns' );
    my $r2 = examine( conf(), http => { login_status => 404 } );
    is( status( $r2, 'reach.login_page' ), 'warn', '/web/login answering 404 warns' );
    my $r3 = examine( conf(), http => { dblist => '{"jsonrpc":"2.0","id":1,"result":["d1","d2"]}' } );
    is( status( $r3, 'db.list' ), 'warn', 'an open db/list warns' );
}
{
    my $r = examine( conf(), fake => fake( base_url => 'https://elsewhere.example', mail_servers => 0 ) );
    is( status( $r, 'write.base_url' ), 'warn', 'web.base.url on another host warns' );
    like( by_name($r)->{'write.base_url'}{detail}, qr/elsewhere\.example.*wrong links/, '... saying what it breaks' );
    is( status( $r, 'write.mail_server' ), 'warn', 'no outgoing mail server warns' );
}
{
    my $f = fake();
    $f->{fields}{'crm.lead'} = { name => { type => 'char', store => 1 } };    # drops every other mapped field
    my $r = examine( conf(), fake => $f );
    is( status( $r, 'profile.crm' ), 'fail', 'a profile with fields missing on the server fails' );
    like( by_name($r)->{'profile.crm'}{detail}, qr/missing on the server: .*crm\.lead\./, '... naming them' );
}
{
    my $f = fake();
    my $r = examine( conf(), fake => $f );
    is( scalar( grep { $_->[0] eq 'object' && $_->[6] =~ /^(?:create|write|unlink)\z/ } @{ $f->calls } ), 0, 'nothing is written' );
}

# --- documents: the web session and wkhtmltopdf (docs/specs/report-fetch.md) ----------
{
    my $r = examine( conf() );
    is( status( $r, 'transport.session' ), 'info', 'a key credential: transport.session is information' );
    like( by_name($r)->{'transport.session'}{detail}, qr/core\.report render needs a web session.*credential = password.*source=attachment needs none/, '... saying what core.report render needs' );
    is( status( $r, 'server.wkhtmltopdf' ), 'ok', 'wkhtmltopdf ok' );
    like( by_name($r)->{'server.wkhtmltopdf'}{detail}, qr/state ok\z/, '... with the state Odoo reports' );
    is( status( examine( conf(), fake => fake( wk => 'upgrade' ) ), 'server.wkhtmltopdf' ), 'ok', 'upgrade is still ok' );
    for my $state (qw(workers broken install)) {
        my $w = examine( conf(), fake => fake( wk => $state ) );
        is( status( $w, 'server.wkhtmltopdf' ), 'warn', "state $state warns" );
        like( by_name($w)->{'server.wkhtmltopdf'}{detail}, qr/state $state: core\.report pdf will fail/, '... naming the state and what fails' );
    }
    my $info = examine( conf(), fake => fake( no_wk_state => 1 ) );
    is( status( $info, 'server.wkhtmltopdf' ), 'info', 'a series that refuses the call: information' );
    like( by_name($info)->{'server.wkhtmltopdf'}{detail}, qr/series 16 does not give the state of wkhtmltopdf/, '... saying which series' );
    is( status( examine( conf(), fake => fake( user => user_row() ), http => { login_status => 200 } ), 'server.wkhtmltopdf' ), 'ok', 'and it needs no write' );
}
{
    # credential = password
    my $pw = "$tmp/admin.password";
    my $PW = 'doctor-PASSWORD-never-printed-77';
    spew( $pw, "$PW\n" );
    my %cred = ( extra => [ 'credential = password', "password_file = $pw" ], key => $key );
    my $mk = sub (%o) {
        my $f = fake(%o);
        $f->insert( 'res.users', { id => 2, login => 'tester', active => 1 } );
        $f->{pw}{tester}     = $PW;
        $f->{strict_auth}    = 1;
        return $f;
    };
    my $f = $mk->();
    my $r = examine( conf( %cred ), fake => $f->web_session );
    is( status( $r, 'credential.password_file' ), 'ok', 'the password file is checked' );
    like( by_name($r)->{'credential.password_file'}{detail}, qr/^credential password, login tester, \Q$pw\E, mode 0600\z/, '... naming the strategy, the login and the file' );
    is( status( $r, 'credential.key_file' ), 'absent', 'and no key file is asked for' );
    is( status( $r, 'auth.transport' ), 'ok', 'auth.transport is the session' );
    like( by_name($r)->{'auth.transport'}{detail}, qr/^session \(credential password\) on series 16\z/, '... saying so' );
    is( status( $r, 'auth.login' ), 'ok', 'the login authenticates over the web session' );
    is( status( $r, 'transport.session' ), 'ok', 'transport.session is ok' );
    like( by_name($r)->{'transport.session'}{detail}, qr/^login tester: a web session is open/, '... with the login' );
    is( $f->{sessions}[0], 'tester', 'one web login was made, as the config\'s login' );
    unlike( $JSON->encode($r), qr/\Q$PW\E/, 'the password is nowhere in the report' );

    my $bad = "$tmp/bad.password";
    spew( $bad, "wrong\n" );
    my $rb = examine( conf( name => 'badpw', key => $key, extra => [ 'credential = password', "password_file = $bad" ] ), fake => $mk->()->web_session );
    is( status( $rb, 'auth.login' ), 'fail', 'a refused password fails auth.login' );
    like( by_name($rb)->{'auth.login'}{detail}, qr/wrong password, login or database/, '... saying what to check' );
    is( status( $rb, 'transport.session' ), 'fail', 'and transport.session fails' );
    unlike( $JSON->encode($rb), qr/\Q$PW\E/, '... without the password' );

    my $loose = "$tmp/loose.password";
    spew( $loose, "$PW\n", 0644 );
    my $rl = examine( conf( name => 'loosepw', key => $key, extra => [ 'credential = password', "password_file = $loose" ] ), fake => $mk->()->web_session );
    is( status( $rl, 'credential.password_file' ), 'fail', 'a readable password file fails' );
    like( by_name($rl)->{'credential.password_file'}{detail}, qr/mode 0644; group and other must have no access/, '... saying why' );
    is( status( $rl, 'transport.session' ), 'skipped', 'and the session check is skipped' );
    is( status( examine( conf( name => 'nopw', key => $key, extra => ['credential = password'] ), fake => $mk->()->web_session ), 'credential.password_file' ), 'fail', 'no password_file fails' );
}

# --- runs -------------------------------------------------------------------
{
    mkdir "$tmp/runs/20261013100000-crm.export";
    my $plan = "$tmp/runs/20261013100000-crm.export/plan.json";
    spew( $plan, $JSON->encode( { op => 'crm.export', instance => { url => 'https://other.example', db => 'd9', login => 'x' } } ), 0644 );
    my $r = examine( conf() );
    is( status( $r, 'runs' ), 'warn', 'a newest run from another instance warns' );
    like( by_name($r)->{runs}{detail}, qr/other\.example.*not this config/, '... naming it' );
    spew( $plan, $JSON->encode( { op => 'crm.export', instance => { url => 'https://odoo.example', db => 'd1', login => 'tester' } } ), 0644 );
    like( by_name( examine( conf() ) )->{runs}{detail}, qr/same instance/, 'a run from this instance says so' );
}

# --- a pack the series does not cover ----------------------------------------
{
    my $f18 = fake( series => 18 );
    for my $pack (qw(crm stock sale sale_stock purchase account discuss helpdesk mailing)) {
        my $p = Odoo::Ops::Profile->load( pack => $pack, series => 18 );
        for my $lm ( $p->models ) {
            my $m = $p->model_name($lm);
            $f18->{fields}{$m} = { %{ $f18->{fields}{$m} // {} }, map { $_ => { type => 'char', store => 1 } } @{ $p->physical_fields($lm) } };
        }
    }
    my $r = examine( conf(), fake => $f18 );
    is( status( $r, 'profile.mailing' ), 'ok', 'the mailing pack on 18 is checked, as on 16' ) or diag by_name($r)->{'profile.mailing'}{detail};
    like( by_name($r)->{'profile.mailing'}{detail}, qr/^series 18, 15 model\(s\)/, '... against its own 18 profile' );
    ok( scalar( grep { /^behaviour\.mailing\./ } keys %{ by_name($r) } ), 'and its behaviour lines are there' );
    ok( $r->{summary}{exit} < 2, 'doctor on a healthy 18 exits 0 or 1' ) or diag nonok($r);
    is( status( $r, 'profile.stock' ), 'ok', 'the stock pack on 18 is checked against its own 18 profile' );
    like( by_name($r)->{'profile.stock'}{detail}, qr/^series 18, 11 model\(s\)/, '... saying so' );
    # a series with no stock file falls back to the nearest below, as a warning
    my $f20 = fake( series => 20 );
    my $p20 = Odoo::Ops::Profile->load( pack => 'stock', series => 19 );
    for my $lm ( $p20->models ) {
        my $m = $p20->model_name($lm);
        $f20->{fields}{$m} = { %{ $f20->{fields}{$m} // {} }, map { $_ => { type => 'char', store => 1 } } @{ $p20->physical_fields($lm) } };
    }
    my $r20 = examine( conf(), fake => $f20 );
    is( status( $r20, 'profile.stock' ), 'warn', 'the stock profile falling back to 19 on 20 is a warning' );
    like( by_name($r20)->{'profile.stock'}{detail}, qr/no stock profile for series 20; using 19/, '... saying so' );
    my $r16 = examine( conf() );
    is( status( $r16, 'profile.mailing' ), 'ok', 'on 16 the mailing pack is checked as before' );
    # a series with no profile of its own is information: the nearest below is another series
    my $f19 = fake( series => 19 );
    my $p19 = Odoo::Ops::Profile->load( pack => 'mailing', series => 19 );
    for my $lm ( $p19->models ) {
        my $m = $p19->model_name($lm);
        $f19->{fields}{$m} = { %{ $f19->{fields}{$m} // {} }, map { $_ => { type => 'char', store => 1 } } @{ $p19->physical_fields($lm) } };
    }
    my $r19 = examine( conf(), fake => $f19 );
    is( status( $r19, 'profile.mailing' ), 'info', 'the mailing pack on 19 is information, not a failure' );
    like( by_name($r19)->{'profile.mailing'}{detail}, qr/^not covered on 19: the mailing pack has no profile for this series \(the nearest below is 18's\); its operations are refused by name\z/, '... saying why' );
    is( scalar( grep { /^behaviour\.mailing\./ } keys %{ by_name($r19) } ), 0, 'its behaviour lines are left out' );
}

# --- the command line, without a network ------------------------------------
{
    my $bad = conf( name => 'bad', extra => ['nonsense = 1'] );
    my $out = `$^X bin/oom-ops doctor --conf $bad 2>&1`;
    is( $? >> 8, 2, 'oom-ops doctor exits 2 on a failure' );
    like( $out, qr/^fail\s+config\.keys\s.*unknown key 'nonsense'/m, '... printing the check' );
    my $j = `$^X bin/oom-ops doctor --conf $bad --json 2>&1`;
    my $d = eval { $JSON->decode($j) };
    is( ref $d->{checks}, 'ARRAY', '--json prints the report' );
    is( $d->{summary}{exit}, 2, '... with the exit code in its summary' );
    my $missing = `$^X bin/oom-ops doctor --conf $tmp/absent.conf 2>&1`;
    is( $? >> 8, 2, 'a missing config file exits 2' );
    like( $missing, qr/^fail\s+config\.file/m, '... and is a check' );
}

done_testing;
