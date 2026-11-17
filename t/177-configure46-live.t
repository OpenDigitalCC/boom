use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use lib 't/lib';

# Live, on a disposable Odoo 16, 18 or 19 (docs/specs/configure-46.md): a stamped second company with a country and no
# chart is configured by name: core.configure loads a chart for that company only (generic, and by country), the first
# company gets no journal, a plan without company: is refused company-ambiguous, a rename heads the plan, and
# core.action carries the same try_loading call (K-4). 16 keeps its module path: the plan is checked, the module is not
# touched. 17 is not reachable on this host.
# Gated twice: an ops config with allow_writes = 1 (ODOO_OOM_OPS_CONF), and ODOO_OOM_LIVE_RUNNER=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_RUNNER=1 to run the live configure-46 test' if ( $ENV{ODOO_OOM_LIVE_RUNNER} // '' ) ne '1';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
make_path($runs);

my $reg = Odoo::Ops::Registry->new;
my $ctx = Odoo::Ops::Context->new( config => $cfg );
my $F   = JSON::PP::false;

sub rpc ( $model, $method, $args = [], $kw = {} ) {
    return $ctx->guard->with_scope( { $model => [$method] }, 'live-test', sub { $ctx->client->execute_kw( $model, $method, $args, $kw ) } );
}
sub sr ( $model, $dom, $f = ['id'], %kw ) { rpc( $model, 'search_read', [ $dom, $f ], { context => { active_test => $F }, %kw } ) }
sub run_op ( $op, %params ) { $reg->class_for($op)->new( ctx => $ctx, params => \%params )->run }
sub apply ($plan) {
    my $dir = tempdir( 'cfg46-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    $plan->save("$dir/plan.json");
    return Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
}
sub refused :prototype(&) ($c) { local $@; return eval { $c->(); 1 } ? undef : $@ }
sub fact ( $what, $value ) { ( my $v = $value // '' ) =~ s/[^\x00-\x7f]/'/g; diag "FACT $what: $v" }
sub failmsg ($res) { return join ' | ', map { $_->{message} } @{ $res->to_hash->{failed_changes} } }
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub journals ($cid) { scalar @{ sr( 'account.journal', [ [ 'company_id', '=', $cid ] ] ) } }
sub cfg_plan ($dir, $yaml) { my $f = "$dir/c" . ++$main::seq . '.yaml'; spew( $f, $yaml ); return run_op( 'core.configure', file => $f ) }
our $seq = 0;

my $series = $ctx->client->server_series;
ok( $ctx->client->uid, "signed in on Odoo $series" );
plan skip_all => "configure-46 is proved on 16, 18 and 19; this server is $series" if $series !~ /\A(?:16|18|19)/;
my $new = $series =~ /\A(?:18|19)/ ? 1 : 0;

my $stamp = 'OOMC46 ' . substr( time, -6 );
my $dir   = tempdir( 'cfg46-files-XXXX', DIR => $runs );
my @made;

sub country ($code) { sr( 'res.country', [ [ 'code', '=', $code ] ] )->[0]{id} }
# Odoo loads a country's own chart when a company is made with that country or given it, so a company that has a
# country with a template and no chart is made with the context key Odoo itself sets while it loads a chart.
sub make_company ($name, $country, %o) {
    if ( $o{bare} ) {
        my $id = rpc( 'res.company', 'create', [ { name => $name, country_id => $country } ], { context => { chart_template_load => JSON::PP::true } } );
        $id = $id->[0] if ref $id;
        push @made, $id;
        return $id;
    }
    my $p = run_op( 'core.make', model => 'res.company', 'set.name' => $name, ( $country ? ( 'set.country_id' => '' . $country ) : () ) );
    my $r = apply($p);
    ok( $r->ok, "core.make made $name" ) or diag failmsg($r);
    my $c = sr( 'res.company', [ [ 'name', '=', $name ] ] )->[0];
    push @made, $c->{id};
    return $c->{id};
}

my $first = rpc( 'res.users', 'read', [ [ $ctx->client->uid ], ['company_id'] ] )->[0]{company_id}[0];
my $first_name = sr( 'res.company', [ [ 'id', '=', $first ] ], ['name'] )->[0]{name};
my $first_journals = journals($first);
fact( 'first company journals before', $first_journals );

my $A = make_company( "$stamp A", country('NR') );
is( journals($A), 0, 'the stamped company starts with no journal' );

# K-2: with two companies, a block that names none is refused
my $e = refused { cfg_plan( $dir, "company:\n  chart: generic\n" ) };
is( ref $e && $e->can('code') ? $e->code : '', 'company-ambiguous', 'a plan without company: is refused company-ambiguous' ) or diag "$e";
like( "$e", qr/\Q$stamp A\E \(id $A\)/, 'the refusal names the stamped company' );
$e = refused { cfg_plan( $dir, "settings:\n  group_multi_currency: true\n" ) };
is( ref $e && $e->can('code') ? $e->code : '', 'company-ambiguous', 'settings alone on two companies are refused company-ambiguous' ) or diag "$e";
my $unk = refused { cfg_plan( $dir, "company:\n  company: '$stamp none'\n  chart: generic\n" ) };
is( ref $unk && $unk->can('code') ? $unk->code : '', 'unknown-record', 'a name matching no company is unknown-record' );

if ( !$new ) {
    # 16: the module path; the plan is checked and the module is left alone
    my $p = cfg_plan( $dir, "company:\n  company: '$stamp A'\n  chart: generic\n" );
    is_deeply( $p->buckets, { chart => 1 }, '16: a chart row for the company without one' );
    my ($ch) = grep { $_->{key} eq 'company:chart' } @{ $p->changes };
    is( $ch->{vals}{id} // $ch->{id}, $A, '16: the row acts on the named company' );
    ok( ( grep { $_->[1] eq 'button_immediate_install' } @{ $ch->{calls} } ) && !( grep { $_->[1] eq 'try_loading' } @{ $ch->{calls} } ), '16: the module path, not try_loading' );
    my $q = cfg_plan( $dir, "company:\n  company: '$first_name'\n  chart: generic\n" );
    ok( $q->buckets->{unchanged} || $q->buckets->{chart}, '16: the first company, named, plans' );
    my $r = cfg_plan( $dir, "company:\n  company: '$stamp A'\n  name: '$stamp A2'\n" );
    like( $r->summary->{notes}[0] // '', qr/'\Q$stamp A\E' becomes '\Q$stamp A2\E'/, '16: a rename heads the plan' );
    my $sp = cfg_plan( $dir, "settings:\n  group_multi_currency: true\ncompany:\n  company: '$first_name'\n" );
    ok( $sp->buckets->{settings} || $sp->buckets->{unchanged}, '16: settings with the user\'s own company named are planned' );
    done_testing;
    exit;
}

# K-1: generic chart for the named company only
my $p = cfg_plan( $dir, "company:\n  company: '$stamp A'\n  chart: generic\n" );
is_deeply( $p->buckets, { chart => 1 }, 'a chart row' );
my $r = apply($p);
ok( $r->ok, 'chart: generic applied' ) or diag failmsg($r);
is( $r->verified, 1, 'read back: chart set and journals exist' );
my $jA = journals($A);
cmp_ok( $jA, '>', 0, "the named company has journals ($jA)" );
is( $r->to_hash->{custom}[0]{returned}{journals}, $jA, 'the result carries the journal count' );
is( journals($first), $first_journals, 'the first company got none' );
is( sr( 'res.company', [ [ 'id', '=', $A ] ], ['chart_template'] )->[0]{chart_template}, 'generic_coa', 'chart_template is generic_coa' );
is_deeply( cfg_plan( $dir, "company:\n  company: $A\n  chart: generic\n" )->buckets, { unchanged => 1 }, 'a second plan, naming the company by id, is unchanged' );

# K-1: chart by country (Belgium has a template)
my $B = make_company( "$stamp B", country('BE'), bare => 1 );
my $pb = cfg_plan( $dir, "company:\n  company: '$stamp B'\n  chart: country\n" );
my ($chb) = grep { $_->{key} eq 'company:chart' } @{ $pb->changes };
like( $chb->{reason}, qr/Belgium \(BE\)/, 'the plan names the country Odoo will choose from' );
my $rb = apply($pb);
ok( $rb->ok, 'chart: country applied' ) or diag failmsg($rb);
cmp_ok( journals($B), '>', 0, 'the company has journals' );
fact( 'chart chosen by country BE', sr( 'res.company', [ [ 'id', '=', $B ] ], ['chart_template'] )->[0]{chart_template} );
is( journals($first), $first_journals, 'the first company still has none made' );
my $nc = make_company( "$stamp NC", 0 );
my $pn = cfg_plan( $dir, "company:\n  company: $nc\n  chart: country\n" );
is_deeply( $pn->buckets, { 'no-country' => 1 }, 'no country: held no-country' );
like( $pn->summary->{held}[0]{reason}, qr/\Q$stamp NC\E/, 'the hold names the company' );

# a country given in the same block as chart: country (18 loads the country's chart when the country is written,
# 19 does not; either way the run ends with the chart and journals)
my $D  = make_company( "$stamp D", 0 );
my $pd = cfg_plan( $dir, "company:\n  company: '$stamp D'\n  country: BE\n  chart: country\n" );
my ($chd) = grep { $_->{key} eq 'company:chart' } @{ $pd->changes };
like( $chd->{reason}, qr/Belgium \(BE\)/, 'the plan names the country the same block sets' );
my $rd = apply($pd);
ok( $rd->ok, 'country and chart: country applied in one run' ) or diag failmsg($rd);
cmp_ok( journals($D), '>', 0, 'the company has journals' );
fact( "chart on $series after country + chart: country", sr( 'res.company', [ [ 'id', '=', $D ] ], ['chart_template'] )->[0]{chart_template} );

# K-3: a rename heads the plan
my $pr = cfg_plan( $dir, "company:\n  company: '$stamp B'\n  name: '$stamp B2'\n" );
like( $pr->summary->{notes}[0] // '', qr/'\Q$stamp B\E' becomes '\Q$stamp B2\E'/, 'a rename heads the plan' );
is( sr( 'res.company', [ [ 'id', '=', $B ] ], ['name'] )->[0]{name}, "$stamp B", 'planning renamed nothing' );

# K-2: settings act on the user's company
$e = refused { cfg_plan( $dir, "settings:\n  group_multi_currency: true\ncompany:\n  company: '$stamp A'\n  email: a\@example.test\n" ) };
is( ref $e && $e->can('code') ? $e->code : '', 'company-ambiguous', 'settings with another company named are refused' );
my $sp = cfg_plan( $dir, "settings:\n  group_multi_currency: true\ncompany:\n  company: $first\n  email: ''\n" );
ok( $sp->buckets->{settings} || $sp->buckets->{unchanged}, 'settings with the user\'s own company named are planned' );

# K-4: the same call through core.action
my $C  = make_company( "$stamp C", country('NR') );
my $pa = run_op( 'core.action', model => 'account.chart.template', method => 'try_loading', args => JSON::PP->new->encode( [ [], 'generic_coa', $C + 0, JSON::PP::false ] ) );
my $ra = apply($pa);
ok( $ra->ok, 'core.action try_loading applied' ) or diag failmsg($ra);
cmp_ok( journals($C), '>', 0, 'core.action loaded the chart: the company has journals' );
my %made_by;
$made_by{ $_->{model} }++ for @{ $ra->to_hash->{custom}[0]{returned}{created} // [] };
fact( 'core.action made', join ', ', map { "$_ x$made_by{$_}" } sort keys %made_by );

# the clean-up: a company with accounting is not always removable, so one Odoo refuses to unlink is archived, which
# takes it out of every later count of the instance's companies (a later run sees one company again); the stamp stays
# in the names
for my $id ( reverse @made ) {
    next if eval { rpc( 'res.company', 'unlink', [ [$id] ] ); 1 };
    my $ok = eval { rpc( 'res.company', 'write', [ [$id], { active => JSON::PP::false } ] ); 1 };
    ok( $ok, "clean-up: company $id archived where Odoo kept it" ) or diag "$@";
}
is( scalar @{ sr( 'res.company', [ [ 'name', '=like', "$stamp%" ], [ 'active', '=', JSON::PP::true ] ] ) }, 0, 'clean-up: no stamped company is left active' );

done_testing;
