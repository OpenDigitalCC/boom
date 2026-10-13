use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP ();

# The 0.08 migration leftovers on a disposable Odoo: the dbi reader with
# transforms and require: feeding core.import, core.configure's ldap
# section, parameter unset and update_list, and the mapping skeleton.
# Gated twice like t/96: an ops config with allow_writes = 1, and
# ODOO_OOM_LIVE_IMPORT=1. auth_ldap must be installed
# (odoo-instance.sh module-install <domain> auth_ldap).

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live migration-leftovers test' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';
plan skip_all => 'DBD::SQLite is not installed' if !eval { require DBI; require DBD::SQLite; 1 };

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';

my $reg = Odoo::Ops::Registry->new;
sub ctx () { Odoo::Ops::Context->new( config => $cfg ) }
sub run_op ($name, %params) { $reg->class_for($name)->new( ctx => ctx(), params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'mig-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => "live-test" );    # the gate stays on: approval is required
    return Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
}
sub spew ($path, $text, $mode = 0644) { open my $fh, '>:utf8', $path or die $!; print {$fh} $text; close $fh; chmod $mode, $path }
sub failed_lines ($r) { open my $jf, '<', $r->to_hash->{journal} or return; return grep { /"outcome":"failed"/ } <$jf> }

my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $stamp  = 'OOMM' . substr( time, -6 );
my $series = $odoo->server_series;
ok( $odoo->uid, "signed in on Odoo $series" );
my $dir = tempdir( 'mig-files-XXXX', DIR => $runs );

# --- the mapping skeleton -----------------------------------------------------------------
my $sk = run_op( 'core.skeleton', model => 'res.partner' )->{mapping};
like( $sk, qr/^target: res\.partner$/m, 'skeleton: target' );
like( $sk, qr/^  # name  char \(portable text\)/m, 'skeleton: name listed' );
like( $sk, qr/^  # country_id  many2one -> res\.country  \(a value names a record by name; core\.import lookup: \{"country_id":"name"\}\)$/m, 'skeleton: a relation names its comodel and lookup' );
unlike( $sk, qr/^  # (id|display_name|create_date)\b/m, 'skeleton: id and magic columns left out' );
like( $sk, qr/^  # (type|company_type)  selection \(portable enum\)  values: /m, 'skeleton: a selection lists its values' );
my $skc = run_op( 'core.skeleton', model => 'lead', pack => 'crm' )->{mapping};
like( $skc, qr/^target: lead$/m, 'skeleton with the crm pack: logical target' );
like( $skc, qr/^  # title  char/m, 'and logical field names' );

# --- core.configure: update_list, params unset ----------------------------------------------
spew( "$dir/c1.yaml", "modules:\n  install: [auth_ldap, oom_no_such_addon_$stamp]\nparams:\n  oom.test.$stamp: here\n" );
my $p1 = run_op( 'core.configure', file => "$dir/c1.yaml" );
is_deeply( $p1->buckets, { unchanged => 1, 'unknown-module' => 1, 'param-create' => 1 }, 'configure: auth_ldap installed, a missing addon held after update_list, parameter to create' )
    or diag explain $p1->buckets;
ok( apply($p1)->ok, 'parameter created' );
spew( "$dir/c2.yaml", "params:\n  oom.test.$stamp: ~\n  oom.test.absent.$stamp: ~\n" );
my $p2 = run_op( 'core.configure', file => "$dir/c2.yaml" );
is_deeply( $p2->buckets, { 'param-unset' => 1, unchanged => 1 }, 'parameter unset: the present one removed, the absent one unchanged' ) or diag explain $p2->buckets;
my $r2 = apply($p2);
ok( $r2->ok, 'parameter unset applied' ) or diag failed_lines($r2);
is( scalar @{ $odoo->model('ir.config_parameter')->search_read( [ [ 'key', '=', "oom.test.$stamp" ] ], ['id'] ) }, 0, 'the parameter is gone in Odoo' );
is_deeply( run_op( 'core.configure', file => "$dir/c2.yaml" )->buckets, { unchanged => 2 }, 'unset re-run: unchanged' );

# --- core.configure: the ldap section ---------------------------------------------------------
my $pw = "$dir/bind.pw";
spew( $pw, "bind-$stamp\n", 0600 );
my $tpl = $odoo->model('res.users')->search_read( [ [ 'id', '=', $odoo->uid ] ], ['login'] )->[0]{login};
my $ldap = sub ($port) { <<"YAML" };
ldap:
  - name: $stamp
    server: ldap-$stamp.invalid
    port: $port
    base: "OU=Users,DC=oom,DC=invalid"
    filter: "(sAMAccountName=%s)"
    bind_user: "CN=odoo,DC=oom,DC=invalid"
    bind_password_file: $pw
    user_template: $tpl
YAML
spew( "$dir/l1.yaml", $ldap->(389) );
my $l1 = run_op( 'core.configure', file => "$dir/l1.yaml" );
is_deeply( $l1->buckets, { 'ldap-create' => 1 }, 'ldap: a new server planned' ) or diag explain $l1->buckets;
unlike( JSON::PP->new->encode( $l1->to_hash ), qr/bind-\Q$stamp\E/, 'ldap: the password is not in the plan' );
my $rl1 = apply($l1);
ok( $rl1->ok, 'ldap: created' ) or diag failed_lines($rl1);
is( $rl1->verified, $rl1->counts->{done}, 'ldap: read back' );
my $rec = $odoo->model('res.company.ldap')->search_read( [ [ 'ldap_server', '=', "ldap-$stamp.invalid" ] ],
    [qw(ldap_server ldap_server_port ldap_base ldap_filter ldap_binddn ldap_password create_user user company)] )->[0];
is( $rec->{ldap_server_port}, 389, 'ldap: port' );
is( $rec->{ldap_filter}, '(sAMAccountName=%s)', 'ldap: filter' );
is( $rec->{ldap_password}, "bind-$stamp", 'ldap: the stored password is the file contents' );
ok( $rec->{create_user}, 'ldap: create_user defaults on' );
is( $rec->{user}[0], $odoo->uid, 'ldap: template user resolved' );
is_deeply( run_op( 'core.configure', file => "$dir/l1.yaml" )->buckets, { unchanged => 1 }, 'ldap: a second run plans unchanged' );
spew( "$dir/l2.yaml", $ldap->(636) );
my $l2 = run_op( 'core.configure', file => "$dir/l2.yaml" );
is_deeply( $l2->buckets, { 'ldap-write' => 1 }, 'ldap: a changed port plans a write' );
ok( apply($l2)->ok, 'ldap: written' );
is( $odoo->model('res.company.ldap')->read_one( $rec->{id}, ['ldap_server_port'] )->{ldap_server_port}, 636, 'ldap: port now 636' );
spew( "$dir/l3.yaml", ( $ldap->(636) =~ s/user_template: \S+/user_template: nobody-$stamp/r ) );
is_deeply( run_op( 'core.configure', file => "$dir/l3.yaml" )->buckets, { 'unknown-template' => 1 }, 'ldap: an absent template is held' );
$odoo->model('res.company.ldap')->unlink( [ $rec->{id} ] );

# --- the dbi reader, transforms and require, into core.import ----------------------------------
my $db = "$dir/legacy.sqlite";
{
    my $dbh = DBI->connect( "dbi:SQLite:dbname=$db", '', '', { RaiseError => 1 } );
    $dbh->do('CREATE TABLE CUS_TBL (CUS_CODE TEXT, CUS_NAME TEXT, CUS_EMAIL TEXT, VAT_NO TEXT, TEL TEXT, COUNTRY TEXT, NOTES TEXT, LIMIT_AMT TEXT)');
    $dbh->do( 'INSERT INTO CUS_TBL VALUES (?,?,?,?,?,?,?,?)', undef, @$_ ) for
        [ "$stamp-1", '  acme   TRADING ltd ', 'Sales@Acme.Example ', 'GB 123 4567 82', '07700 900123', 'gb', '<p>Good &amp; prompt</p>', '1500.555' ],
        [ "$stamp-2", 'bad vat co', 'bad@x.example', 'GB 000 0000 00', '', 'gb', undef, '10' ],
        [ "$stamp-3", 'no mail co', 'nonsense', undef, undef, 'fr', undef, undef ];
    $dbh->disconnect;
}
spew( "$dir/legacy-ledger.dsn", "dsn = dbi:SQLite:dbname=$db\n", 0600 );
spew( "$dir/partners.yaml", <<'YAML' );
source: legacy-ledger
target: res.partner
reader:
  kind: dbi
  credential: legacy-ledger
  sql: "SELECT * FROM CUS_TBL ORDER BY CUS_CODE"
  key: CUS_CODE
match: { keys: [ref] }
fields:
  ref:        { from: CUS_CODE }
  name:       { from: CUS_NAME, transform: [title_case] }
  email:      { from: CUS_EMAIL, transform: [trim, lower], require: email }
  vat:        { from: VAT_NO, transform: ["vat:GB"] }
  phone:      { from: TEL, transform: ["phone:44"] }
  country_id: { from: COUNTRY, transform: [upper] }
  comment:    { from: NOTES, transform: [strip_html] }
  is_company: { const: true }
YAML
my $ip = run_op( 'core.import', mapping => "$dir/partners.yaml", lookup => { country_id => 'code' } );
is_deeply( $ip->buckets, { create => 1, 'held-rule' => 2 }, 'dbi import: one clean row, two held by rule' ) or diag explain $ip->buckets;
my %held = map { $_->{key} => $_->{reason} } grep { $_->{action} eq 'hold' } @{ $ip->changes };
is( $held{"src:$stamp-2"}, 'rule:vat invalid:vat', 'the invalid VAT is named' );
is( $held{"src:$stamp-3"}, 'rule:email email failed', 'the bad email is named' );
my $rip = apply($ip);
ok( $rip->ok, 'dbi import applied' ) or diag failed_lines($rip);
my $partner = $odoo->model('res.partner')->search_read( [ [ 'ref', '=', "$stamp-1" ] ], [qw(name email phone comment country_id is_company)] )->[0];
is( $partner->{name}, 'Acme Trading Ltd', 'title_case landed' );
is( $partner->{email}, 'sales@acme.example', 'email lower-cased' );
is( $partner->{phone}, '+447700900123', 'phone in +CC form' );
like( $partner->{comment}, qr{<p>Good &amp; prompt</p>}, 'strip_html text landed (as a paragraph)' );
is( $partner->{country_id}[1], 'United Kingdom', 'country by code' );
is_deeply( [ @{ run_op( 'core.import', mapping => "$dir/partners.yaml", lookup => { country_id => 'code' } )->buckets }{qw(unchanged held-rule)} ], [ 1, 2 ],
    'dbi import re-run: unchanged' );
$odoo->model('res.partner')->unlink( [ $partner->{id} ] );    # the test's own record

# --- the command line --------------------------------------------------------------------------
my $out = qx(perl -Ilib bin/oom-ops mapping-skeleton --conf $conf_path --set model=res.partner 2>&1);
like( $out, qr/^target: res\.partner$/m, 'oom-ops mapping-skeleton prints the mapping' );

done_testing;
