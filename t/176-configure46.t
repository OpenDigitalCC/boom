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

# configure-46: a chart of accounts through the 17 to 19 call, an explicit company, a rename in the headline.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }

my $c  = sub { { type => 'char', store => 1 } };
my $m2 = sub ($rel) { { type => 'many2one', relation => $rel } };

# series 17+ carries chart_template (a char); 16 carries chart_template_id
sub fields_for ($series) {
    return {
        'ir.module.module'    => { name => $c->(), state => $c->() },
        'res.company'         => { name => $c->(), country_id => $m2->('res.country'), currency_id => $m2->('res.currency'),
            ( $series >= 17 ? ( chart_template => $c->() ) : ( chart_template_id => $m2->('account.chart.template') ) ) },
        'res.users'           => { login => $c->(), name => $c->(), active => { type => 'boolean' }, company_id => $m2->('res.company') },
        'res.country'         => { code => $c->(), name => $c->() },
        'res.currency'        => { name => $c->(), active => { type => 'boolean' } },
        'res.config.settings' => { group_multi_currency => { type => 'boolean' } },
        'account.chart.template' => { name => $c->() },
        'account.move.line'   => { company_id => $m2->('res.company') },
        'account.journal'     => { name => $c->(), company_id => $m2->('res.company') },
    };
}

# companies: a list of [ id, name, country_id ]; $calls collects what try_loading was called with
sub make_fake ( $series, $companies, $calls ) {
    my $f = Odoo::Test::FakeOdoo->new( fields => fields_for($series), records => {
        'ir.module.module' => [ { id => 1, name => 'l10n_generic_coa', state => 'uninstalled' } ],
        'res.company'      => [ map { +{ id => $_->[0], name => $_->[1], country_id => $_->[2], currency_id => 2, ( $series >= 17 ? ( chart_template => 0 ) : ( chart_template_id => 0 ) ) } } @$companies ],
        'res.users'        => [ { id => 2, login => 'tester', name => 'Tester', active => 1, company_id => $companies->[0][0] } ],
        'res.country'      => [ { id => 5, code => 'GB', name => 'United Kingdom' }, { id => 6, code => 'BE', name => 'Belgium' } ],
        'res.currency'     => [ { id => 2, name => 'USD', active => 1 } ],
        'account.chart.template' => [],
        'account.move.line'      => [],
        'account.journal'        => [],
    } );
    $f->add_key( 'tester', 'k' );
    $f->{methods}{'account.chart.template.try_loading'} = sub ($fk, $args, $kw) {
        push @$calls, { args => $args, kw => $kw };
        # Odoo's own refusal when the code arrives in the ids slot
        die "try_loading() missing 1 required positional argument: 'template_code'\n" if @$args < 2;
        $fk->record( 'res.company', $kw->{company} )->{chart_template} = $args->[1] || 'by-country';
        $fk->insert( 'account.journal', { name => 'Sales', company_id => $kw->{company} } );
        return 1;
    };
    $f->{methods}{'ir.module.module.button_immediate_install'} = sub ($fk, $args, $kw) {
        $fk->record( 'ir.module.module', $_ )->{state} = 'installed' for @{ $args->[0] };
        push @$calls, { module => 1 };
        return { type => 'ir.actions.client', tag => 'reload' };
    };
    $f->{methods}{'res.config.settings.default_get'} = sub ($fk, $args, $kw) { return { map { $_ => 0 } @{ $args->[0] } } };
    $f->{methods}{'res.config.settings.execute'} = sub { 1 };
    return $f;
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
our $n;
sub run_op ($fake, $yaml) {
    my $file = "$tmp/f" . ++$n . '.yaml';
    spew( $file, $yaml );
    return $reg->class_for('core.configure')->new( ctx => ctx_for($fake), params => { file => $file } )->run;
}
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub by_key ($plan) { return { map { $_->{key} => $_ } @{ $plan->changes } } }

# --- K-1: the call shape on 17+ ------------------------------------------------------------------
{
    my @calls;
    my $fake = make_fake( 18, [ [ 1, 'Main Co', 5 ] ], \@calls );
    my $plan = run_op( $fake, "company:\n  chart: generic\n" );
    is_deeply( $plan->buckets, { chart => 1 }, 'a chart row' );
    my $r = apply( $fake, $plan );
    ok( $r->ok, 'applied on 18' ) or diag explain $r->to_hash;
    is_deeply( $calls[0]{args}, [ [], 'generic_coa' ], 'empty id list first, then the template code' );
    is( $calls[0]{kw}{company}, 1, 'company is a keyword, the id' );
    ok( !$calls[0]{kw}{install_demo}, 'install_demo is false' );
    is( $r->custom->[0]{returned}{journals}, 1, 'the read-back counts the company\'s journals' );
    is( $r->custom->[0]{returned}{chart}, 'generic_coa', 'and names the chart' );
    is( $r->verified, 1, 'read back: chart set and journals exist' );

    # a template code passes through
    @calls = ();
    my $fk2 = make_fake( 19, [ [ 1, 'Main Co', 5 ] ], \@calls );
    apply( $fk2, run_op( $fk2, "company:\n  chart: be\n" ) );
    is_deeply( $calls[0]{args}, [ [], 'be' ], 'any other value is the template code' );
}

# --- K-1: 16 keeps the module path ---------------------------------------------------------------
{
    my @calls;
    my $fake = make_fake( 16, [ [ 1, 'Main Co', 5 ] ], \@calls );
    my $plan = run_op( $fake, "company:\n  chart: generic\n" );
    my $ch   = by_key($plan)->{'company:chart'};
    is( $ch->{vals}{field}, 'chart_template_id', '16 reads chart_template_id' );
    ok( ( grep { $_->[1] eq 'button_immediate_install' } @{ $ch->{calls} } ) && !( grep { $_->[1] eq 'try_loading' } @{ $ch->{calls} } ),
        '16 plans the module install, not try_loading' );
    apply( $fake, $plan );
    is_deeply( \@calls, [ { module => 1 } ], '16 installs the module and never calls try_loading' );
    is( $fake->record( 'ir.module.module', 1 )->{state}, 'installed', 'module installed' );
}

# 16 gives only the generic chart: another value is refused, never installed as generic without a word
for my $v (qw(be country)) {
    my $fake = make_fake( 16, [ [ 1, 'Main Co', 5 ] ], [] );
    my $e    = caught { run_op( $fake, "company:\n  chart: $v\n" ) };
    like( "$e", qr/chart '\Q$v\E' is not available on 16/, "16 refuses chart: $v" );
}

# --- K-1: chart: country ------------------------------------------------------------------------
{
    my @calls;
    my $fake = make_fake( 18, [ [ 1, 'Main Co', 6 ] ], \@calls );
    my $plan = run_op( $fake, "company:\n  chart: country\n" );
    my $ch   = by_key($plan)->{'company:chart'};
    like( $ch->{reason}, qr/Belgium \(BE\)/, 'the plan names the country Odoo will choose from' );
    apply( $fake, $plan );
    ok( !$calls[0]{args}[1], 'the code is false' );
    is( ref $calls[0]{args}[0], 'ARRAY', 'ids first' );
    is( scalar @{ $calls[0]{args}[0] }, 0, 'no ids' );

    # the country the block sets in the same run is the one named
    my @c2;
    my $f2 = make_fake( 18, [ [ 1, 'Main Co', 0 ] ], \@c2 );
    my $p2 = run_op( $f2, "company:\n  country: GB\n  chart: country\n" );
    like( by_key($p2)->{'company:chart'}{reason}, qr/United Kingdom \(GB\)/, 'a country set by the same block is used' );
    my @order = map { $_->{key} } @{ $p2->changes };
    is_deeply( \@order, [ 'company', 'company:chart' ], 'the company write comes before the chart' );
    apply( $f2, $p2 );
    is( $f2->record( 'res.company', 1 )->{country_id}, 5, 'country written first' );

    # no country: held, naming the company
    my $f3 = make_fake( 18, [ [ 1, 'Main Co', 0 ] ], [] );
    my $p3 = run_op( $f3, "company:\n  chart: country\n" );
    is_deeply( $p3->buckets, { 'no-country' => 1 }, 'a company with no country is held no-country' );
    like( $p3->summary->{held}[0]{reason}, qr/Main Co/, 'the hold names the company' );
}

# --- K-2: an explicit company -----------------------------------------------------------------
{
    my @calls;
    my $fake = make_fake( 18, [ [ 1, 'First Co', 5 ], [ 7, 'Second Co', 6 ] ], \@calls );
    my $e = caught { run_op( $fake, "company:\n  chart: generic\n" ) };
    is( ref $e && $e->code, 'company-ambiguous', 'two companies and no company: is refused company-ambiguous' ) or diag $e;
    like( "$e", qr/First Co \(id 1\).*Second Co \(id 7\)/, 'the refusal names both companies' );
    like( $e->fix, qr/add company:/, 'and says what to add' );

    my $plan = run_op( $fake, "company:\n  company: Second Co\n  chart: generic\n" );
    is( by_key($plan)->{'company:chart'}{vals}{company_id}, 7, 'a name selects the company' );
    apply( $fake, $plan );
    is( $calls[0]{kw}{company}, 7, 'try_loading is called for that company' );
    is( $fake->record( 'res.company', 1 )->{chart_template}, 0, 'the other company is untouched' );
    is( scalar( grep { $_->{company_id} == 1 } values %{ $fake->{data}{'account.journal'} } ), 0, 'and has no journals' );
    is( scalar( grep { $_->{company_id} == 7 } values %{ $fake->{data}{'account.journal'} } ), 1, 'the named company has its journal' );

    my $byid = run_op( $fake, "company:\n  company: 1\n  email: a\@b.example\n" );
    is( by_key($byid)->{company}{id}, 1, 'an id selects the company' );

    $e = caught { run_op( $fake, "company:\n  company: Nowhere Ltd\n  chart: generic\n" ) };
    is( $e->code, 'unknown-record', 'an unknown name is unknown-record' );
    $fake->insert( 'res.company', { name => 'Second Co', country_id => 0, currency_id => 2, chart_template => 0 } );
    $e = caught { run_op( $fake, "company:\n  company: Second Co\n" ) };
    like( "$e", qr/matches 2 records/, 'a name that matches two is usage' );

    # settings act on the signed-in user's company: refused unless the block names it
    $e = caught { run_op( $fake, "settings:\n  group_multi_currency: true\n" ) };
    is( $e->code, 'company-ambiguous', 'settings on several companies with none named are refused' );
    like( "$e", qr/signed-in user's company, First Co \(id 1\)/, 'the refusal says whose company settings act on' );
    $e = caught { run_op( $fake, "settings:\n  group_multi_currency: true\ncompany:\n  company: 7\n  email: x\@y.example\n" ) };
    is( $e->code, 'company-ambiguous', 'settings with another company named are refused' );
    like( "$e", qr/file names company Second Co \(id 7\)/, 'and the message names it' );
    my $ok = run_op( $fake, "settings:\n  group_multi_currency: true\ncompany:\n  company: First Co\n  email: x\@y.example\n" );
    is( $ok->buckets->{settings}, 1, 'settings with the user\'s own company named are planned' );
}

# --- K-2: one company needs no key; settings unchanged there -----------------------------------
{
    my $fake = make_fake( 18, [ [ 1, 'Only Co', 5 ] ], [] );
    my $p = run_op( $fake, "settings:\n  group_multi_currency: true\ncompany:\n  email: a\@b.example\n" );
    is_deeply( $p->buckets, { settings => 1, company => 1 }, 'one company: no key needed, settings planned' );
}

# --- K-3: a rename says so in the headline -----------------------------------------------------------
{
    my $fake = make_fake( 18, [ [ 1, 'Old Name Ltd', 5 ] ], [] );
    my $plan = run_op( $fake, "company:\n  name: New Name Ltd\n  email: a\@b.example\n" );
    like( $plan->summary->{notes}[0], qr/'Old Name Ltd' becomes 'New Name Ltd'/, 'the first note carries old and new name' );
    my $n = run_op( $fake, "company:\n  email: a\@b.example\n" );
    is_deeply( $n->summary->{notes}, [], 'no rename, no note' );

    # the printed plan: the note is the first thing after the counts
    my $planfile = "$tmp/rename-plan.json";
    $plan->save($planfile);
    ok( -s $planfile, 'the plan saves with its note' );
    my $loaded = Odoo::Ops::Plan->load($planfile);
    like( $loaded->notes->[0], qr/becomes 'New Name Ltd'/, 'and the note survives the file' );
}

done_testing;
