use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'ir.module.module'    => { name => $c->(), state => $c->() },
    'ir.config_parameter' => { key => $c->(), value => $c->() },
    'res.company'         => { name => $c->(), email => $c->(), city => $c->(),
        country_id => { type => 'many2one', relation => 'res.country' }, currency_id => { type => 'many2one', relation => 'res.currency' },
        chart_template => $c->() },
    'res.users'           => { login => $c->(), name => $c->(), active => { type => 'boolean' }, company_id => { type => 'many2one', relation => 'res.company' },
        groups_id => { type => 'many2many', relation => 'res.groups' } },
    'res.groups'          => { name => $c->() },
    'ir.model.data'       => { module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer' } },
    'res.country'         => { code => $c->(), name => $c->() },
    'res.currency'        => { name => $c->(), active => { type => 'boolean' } },
    'res.lang'            => { code => $c->(), active => { type => 'boolean' } },
    'res.config.settings' => { group_multi_currency => { type => 'boolean' }, company_share_partner => { type => 'boolean' } },
    'account.chart.template' => { name => $c->() },
    'account.move.line'      => { company_id => { type => 'many2one', relation => 'res.company' } },
    'account.journal'        => { name => $c->(), company_id => { type => 'many2one', relation => 'res.company' } },
    'base.language.install'  => { lang_ids => { type => 'many2many', relation => 'res.lang' } },
    'res.company.ldap'       => { company => { type => 'many2one', relation => 'res.company' }, ldap_server => $c->(), ldap_server_port => { type => 'integer' },
        ldap_base => $c->(), ldap_filter => $c->(), ldap_binddn => $c->(), ldap_password => $c->(), create_user => { type => 'boolean' },
        user => { type => 'many2one', relation => 'res.users' }, sequence => { type => 'integer' } },
);

sub make_fake () {
    my $f = Odoo::Test::FakeOdoo->new( fields => \%fields, records => {
        'ir.module.module'    => [ { id => 1, name => 'crm', state => 'installed' }, { id => 2, name => 'sale_management', state => 'uninstalled' } ],
        'ir.config_parameter' => [ { id => 1, key => 'web.base.url', value => 'http://old' } ],
        'res.company'         => [ { id => 1, name => 'My Company', email => '', city => '', country_id => 0, currency_id => [ 2, 'USD' ], chart_template => 0 } ],
        'res.users'           => [ { id => 2, login => 'tester', name => 'Tester', active => 1, company_id => [ 1, 'My Company' ], groups_id => [10] },
                                   { id => 7, login => 'old@acme.example', name => 'Old', active => 1, company_id => [ 1, 'My Company' ], groups_id => [10] } ],
        'res.groups'          => [ { id => 10, name => 'User' }, { id => 11, name => 'Settings' } ],
        'ir.model.data'       => [ { id => 1, module => 'base', name => 'group_system', model => 'res.groups', res_id => 11 } ],
        'res.country'         => [ { id => 5, code => 'GB', name => 'United Kingdom' } ],
        'res.currency'        => [ { id => 2, name => 'USD', active => 1 }, { id => 3, name => 'GBP', active => 0 } ],
        'res.lang'            => [ { id => 1, code => 'en_US', active => 1 }, { id => 4, code => 'fr_FR', active => 0 } ],
        'account.chart.template' => [],
        'account.move.line'      => [],
        'account.journal'        => [],
        'res.company.ldap'       => [],
    } );
    $f->{update_list_calls} = 0;
    $f->{methods}{'ir.module.module.update_list'} = sub ($fk, $args, $kw) {
        # the first update finds an addon that was mounted after the last one
        $fk->insert( 'ir.module.module', { name => 'mounted', state => 'uninstalled' } ) if !$fk->{update_list_calls}++;
        return [ 0, 0 ];
    };
    my %settings = ( group_multi_currency => 0, company_share_partner => 1 );
    $f->{methods}{'ir.module.module.button_immediate_install'} = sub ($fk, $args, $kw) {
        $fk->record( 'ir.module.module', $_ )->{state} = 'installed' for @{ $args->[0] };
        return { type => 'ir.actions.client', tag => 'reload' };
    };
    $f->{methods}{'res.config.settings.default_get'} = sub ($fk, $args, $kw) { return { map { $_ => $settings{$_} } @{ $args->[0] } } };
    $f->{methods}{'res.config.settings.execute'} = sub ($fk, $args, $kw) {
        my $rec = $fk->record( 'res.config.settings', $args->[0][0] );
        $settings{$_} = $rec->{$_} ? 1 : 0 for grep { exists $settings{$_} } keys %$rec;
        return 1;
    };
    $f->{methods}{'account.chart.template.try_loading'} = sub ($fk, $args, $kw) {
        $fk->record( 'res.company', $kw->{company} )->{chart_template} = $args->[1];
        $fk->insert( 'account.journal', { name => 'Sales', company_id => $kw->{company} } );
        return 1;
    };
    $f->{methods}{'base.language.install.lang_install'} = sub ($fk, $args, $kw) {
        my $rec = $fk->record( 'base.language.install', $args->[0][0] );
        $fk->record( 'res.lang', $_ )->{active} = 1 for @{ $rec->{lang_ids} };
        return 1;
    };
    return $f;
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, %params) { $reg->class_for('core.configure')->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }

my $desired = "$tmp/desired.yaml";
spew( $desired, <<'YAML' );
modules:
  install: [crm, sale_management]
params:
  web.base.url: https://erp.example
  mail.catchall.domain: acme.example
settings:
  group_multi_currency: true
  company_share_partner: true
company:
  name: ACME Ltd
  email: hello@acme.example
  country: GB
  currency: GBP
  chart: generic
users:
  - login: jane@acme.example
    name: Jane Doe
    groups: [base.group_system]
  - login: old@acme.example
    active: false
  - login: tester
    groups: [base.group_system]
languages: [en_US, fr_FR]
YAML

my $fake = make_fake();
my $plan = run_op( $fake, file => $desired );
is_deeply( $plan->buckets, {
    unchanged => 2,      # crm already installed, en_US already active
    install => 1, 'param-create' => 1, 'param-write' => 1, settings => 1,
    company => 1, 'company-currency' => 1, chart => 1, 'user-create' => 1, 'user-write' => 2, language => 1,
}, 'the plan is the difference: every desired row in exactly one bucket' ) or diag explain $plan->buckets;
is( $plan->to_hash->{input_count}, 13, 'input rows counted: 2 modules, 2 params, settings, company, currency, chart, 3 users, 2 languages' );

my %by_key = map { $_->{key} => $_ } @{ $plan->changes };
is( $by_key{'module:sale_management'}{method}, 'button_immediate_install', 'module install through the button' );
is_deeply( $by_key{'module:sale_management'}{verify}, { model => 'ir.module.module', ids => [2], fields => { state => 'installed' } }, 'verified by the module id' );
is_deeply( $by_key{'param:web.base.url'}{before}, { value => 'http://old' }, 'parameter write has a before-image' );
is( $by_key{'param:mail.catchall.domain'}{action}, 'create', 'absent parameter is created' );
is_deeply( $by_key{settings}{vals}, { group_multi_currency => JSON::PP::true }, 'only the settings field that differs' );
is_deeply( $by_key{company}{vals}, { name => 'ACME Ltd', email => 'hello@acme.example', country_id => 5 }, 'company fields resolved by code' );
is_deeply( $by_key{'company:currency'}{vals}, { currency_id => 3 }, 'the currency is its own row' );
is( $by_key{'company:chart'}{kind}, 'chart', 'chart to load' );
is( $by_key{'user:jane@acme.example'}{vals}{groups_id}[0][2][0], 11, 'new user gets the settings group by xml id' );
ok( $by_key{'user:jane@acme.example'}{context}{no_reset_password}, 'no reset-password mail on create' );
is( $by_key{'user:old@acme.example'}{vals}{active}, JSON::PP::false, 'user deactivated, never deleted' );
is_deeply( $by_key{'user:tester'}{vals}{groups_id}, [ [ 4, 11, 0 ] ], 'missing group added, held ones kept' );
is( $by_key{'lang:fr_FR'}{kind}, 'lang', 'language install' );

my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' ) or do {
    open my $jf, '<', $r->to_hash->{journal} or die;
    diag $_ for grep { /"outcome":"failed"/ } <$jf>;
};
is( $r->counts->{done}, 11, 'eleven changes done' );
is( $r->verified, 11, 'every one read back' );
is( $fake->record( 'ir.module.module', 2 )->{state}, 'installed', 'module installed' );
is( $fake->record( 'res.company', 1 )->{name}, 'ACME Ltd', 'company renamed' );
is( $fake->record( 'res.company', 1 )->{chart_template}, 'generic_coa', 'chart loaded' );
is( $fake->record( 'res.lang', 4 )->{active}, 1, 'language active' );
my ($jane) = grep { $_->{login} eq 'jane@acme.example' } values %{ $fake->{data}{'res.users'} };
ok( $jane && !exists $jane->{password}, 'user created without a password' );

# idempotent: a second plan finds nothing to do
my $again = run_op( $fake, file => $desired );
is_deeply( $again->buckets, { unchanged => 13 }, 'second run: everything unchanged' ) or diag explain $again->buckets;
# a currency change is held once journal items exist
$fake->insert( 'account.move.line', { company_id => [ 1, 'ACME Ltd' ] } );
spew( "$tmp/cur.yaml", "company:\n  currency: USD\n" );
is_deeply( run_op( $fake, file => "$tmp/cur.yaml" )->buckets, { 'currency-locked' => 1 }, 'currency change held when journal items exist' );

# refusals by name
spew( "$tmp/bad1.yaml", "modules:\n  install: [nonesuch]\n" );
is_deeply( run_op( $fake, file => "$tmp/bad1.yaml" )->buckets, { 'unknown-module' => 1 }, 'an unknown module is held by name' );
spew( "$tmp/bad2.yaml", "users:\n  - login: x\@y\n    name: X\n    groups: [base.group_nonesuch]\n" );
like( caught { run_op( $fake, file => "$tmp/bad2.yaml" ) }, qr/unknown group 'base.group_nonesuch'/, 'an unknown group refuses the plan' );
spew( "$tmp/bad3.yaml", "company:\n  country: ZZ\n" );
like( caught { run_op( $fake, file => "$tmp/bad3.yaml" ) }, qr/unknown country 'ZZ'/, 'an unknown country refuses the plan' );
spew( "$tmp/bad4.yaml", "settings:\n  no_such_field: true\n" );
like( caught { run_op( $fake, file => "$tmp/bad4.yaml" ) }, qr/unknown settings field/, 'an unknown settings field refuses the plan' );
spew( "$tmp/bad5.yaml", "widgets: 1\n" );
like( caught { run_op( $fake, file => "$tmp/bad5.yaml" ) }, qr/unknown section 'widgets'/, 'an unknown section refuses the plan' );

# --- 0.08: update_list, parameter unset, ldap ---------------------------------------
{
    my $f = make_fake();
    spew( "$tmp/m1.yaml", "modules:\n  install: [crm]\n" );
    is_deeply( run_op( $f, file => "$tmp/m1.yaml" )->buckets, { unchanged => 1 }, 'modules all found: unchanged' );
    is( $f->{update_list_calls}, 0, 'update_list is not called when every named module is found' );
    spew( "$tmp/m2.yaml", "modules:\n  install: [crm, mounted, nonesuch]\n" );
    my $p = run_op( $f, file => "$tmp/m2.yaml" );
    is_deeply( $p->buckets, { unchanged => 1, install => 1, 'unknown-module' => 1 }, 'a module mounted after the last update is found by update_list; an unknown one stays held' );
    is( $f->{update_list_calls}, 1, 'update_list is called once for the whole list' );
    ok( ( grep { $_->{key} eq 'module:mounted' && $_->{method} eq 'button_immediate_install' } @{ $p->changes } ), 'and the found module is planned to install' );
    ok( $p->to_hash->{scope}{'ir.module.module'} && ( grep { $_ eq 'update_list' } @{ $p->to_hash->{scope}{'ir.module.module'} } ), 'update_list is in the declared scope of the plan' )
        or diag explain $p->to_hash->{scope};

    # parameter unset
    spew( "$tmp/p1.yaml", "params:\n  web.base.url: ~\n  never.there: ~\n  keep.me: yes\n" );
    my $pp = run_op( $f, file => "$tmp/p1.yaml" );
    is_deeply( $pp->buckets, { 'param-unset' => 1, unchanged => 1, 'param-create' => 1 }, 'null unsets a present parameter and leaves an absent one' );
    my %pk = map { $_->{key} => $_ } @{ $pp->changes };
    is( $pk{'param:web.base.url'}{action}, 'unlink', 'unset is an unlink' );
    is_deeply( $pk{'param:web.base.url'}{before}, { key => 'web.base.url', value => 'http://old' }, 'with the before-image' );
    ok( apply( $f, $pp )->ok, 'applied' );
    ok( !( grep { $_->{key} eq 'web.base.url' } values %{ $f->{data}{'ir.config_parameter'} } ), 'the parameter is gone' );
    is_deeply( run_op( $f, file => "$tmp/p1.yaml" )->buckets, { unchanged => 3 }, 'a second run: all unchanged' );

    # ldap
    my $pwf = "$tmp/ldap.pw";
    spew( $pwf, "s3cret-bind\n" );
    chmod 0600, $pwf;
    my $ldap = <<"YAML";
ldap:
  - name: corporate
    server: ldap.acme.example
    base: "OU=Users,DC=acme,DC=example"
    filter: "(sAMAccountName=%s)"
    bind_user: "CN=odoo,DC=acme,DC=example"
    bind_password_file: $pwf
    user_template: tester
YAML
    spew( "$tmp/l1.yaml", $ldap );
    is_deeply( run_op( $f, file => "$tmp/l1.yaml" )->buckets, { 'module-missing' => 1 }, 'auth_ldap not installed and not in the file: held module-missing' );
    $f->insert( 'ir.module.module', { name => 'auth_ldap', state => 'uninstalled' } );
    spew( "$tmp/l2.yaml", "modules:\n  install: [auth_ldap]\n$ldap" );
    my $lp = run_op( $f, file => "$tmp/l2.yaml" );
    is_deeply( $lp->buckets, { install => 1, 'ldap-create' => 1 }, 'auth_ldap in the same file: the server is planned after the install' ) or diag explain $lp->buckets;
    ok( apply( $f, $lp )->ok, 'module and server applied' );
    my ($rec) = values %{ $f->{data}{'res.company.ldap'} };
    is( $rec->{ldap_server}, 'ldap.acme.example', 'server record created' );
    is( $rec->{ldap_server_port}, 389, 'port defaults to 389' );
    is( $rec->{ldap_password}, 's3cret-bind', 'the bind password came from its file at apply' );
    ok( $rec->{create_user}, 'create_user defaults to true' );
    is( ref $rec->{user} ? $rec->{user}[0] : $rec->{user}, 2, 'the template login resolved to its user' );
    my $json = JSON::PP->new->canonical->encode( $lp->to_hash );
    unlike( $json, qr/s3cret-bind/, 'the password is not in the plan' );

    is_deeply( run_op( $f, file => "$tmp/l1.yaml" )->buckets, { unchanged => 1 }, 'a second run plans unchanged' );

    spew( $pwf, "rotated-pw\n" );
    my $lw = run_op( $f, file => "$tmp/l1.yaml" );
    is_deeply( $lw->buckets, { 'ldap-write' => 1 }, 'a changed password file plans a write' );
    unlike( JSON::PP->new->encode( $lw->to_hash ), qr/rotated-pw|s3cret-bind/, 'neither password is in the plan' );
    ok( apply( $f, $lw )->ok, 'applied' );
    is( ( values %{ $f->{data}{'res.company.ldap'} } )[0]{ldap_password}, 'rotated-pw', 'the new password is stored' );

    spew( "$tmp/l3.yaml", ( $ldap =~ s/port: 389//r ) =~ s/base: "OU=Users,DC=acme,DC=example"/base: "OU=Users,DC=acme,DC=example"\n    port: 636/r );
    my $l3 = run_op( $f, file => "$tmp/l3.yaml" );
    is_deeply( $l3->buckets, { 'ldap-write' => 1 }, 'a changed field plans a write' );
    is_deeply( [ map { $_->{vals} } grep { $_->{action} eq 'custom' } @{ $l3->changes } ], [ { ldap_server_port => 636 } ], 'of that field only' );

    spew( "$tmp/l4.yaml", $ldap =~ s/user_template: tester/user_template: nobody/r );
    is_deeply( run_op( $f, file => "$tmp/l4.yaml" )->buckets, { 'unknown-template' => 1 }, 'an absent template login is held by name' );
    like( ( grep { $_->{action} eq 'hold' } @{ run_op( $f, file => "$tmp/l4.yaml" )->changes } )[0]{reason}, qr/'nobody'/, 'the reason names the login' );
    spew( "$tmp/l5.yaml", $ldap =~ s/user_template: tester/company: Nobody Ltd/r );
    is_deeply( run_op( $f, file => "$tmp/l5.yaml" )->buckets, { 'unknown-company' => 1 }, 'an unknown company is held' );
    chmod 0644, $pwf;
    like( caught { run_op( $f, file => "$tmp/l1.yaml" ) }, qr/bind_password_file .*mode 0644/, 'a password file readable by others refuses the plan' );
    chmod 0600, $pwf;
    spew( "$tmp/l6.yaml", $ldap =~ s/bind_password_file:/bind_password: x\n    bind_password_file:/r );
    like( caught { run_op( $f, file => "$tmp/l6.yaml" ) }, qr/never a value here/, 'a password written as a value is refused' );
    spew( "$tmp/l7.yaml", "ldap:\n  - server: x\n    base: y\n    colour: red\n" );
    like( caught { run_op( $f, file => "$tmp/l7.yaml" ) }, qr/ldap: unknown field\(s\) colour/, 'an unknown ldap field is refused' );
}

done_testing;
