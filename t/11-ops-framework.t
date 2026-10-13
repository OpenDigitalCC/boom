use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Credential;
use Odoo::Ops::Plan;
use Odoo::Ops::Profile;
use Odoo::Ops::Runner;
use Odoo::Ops::Journal;
use Odoo::Test::FakeOdoo;

sub caught :prototype(&) { my $c = shift; local $@; eval { $c->(); 1 } ? undef : $@ }

my $tmp = tempdir( CLEANUP => 1 );

sub write_file ($name, $content, $mode = 0600) {
    my $p = File::Spec->catfile( $tmp, $name );
    open my $fh, '>', $p or die $!;
    print {$fh} $content;
    close $fh;
    chmod $mode, $p;
    return $p;
}

my $keyfile = write_file( 'key', "sekrit\n" );

sub conf_file ($name, %extra) {
    my $text = "url = https://odoo.example/\ndb = testdb\nlogin = tester\n"
        . "api_key_file = $keyfile\nruns_dir = $tmp/runs\n";
    $text .= "$_ = $extra{$_}\n" for sort keys %extra;
    return write_file( $name, $text );
}

# --- config --------------------------------------------------------------------

{
    my $c = Odoo::Ops::Config->load( conf_file('a.conf') );
    is( $c->get('db'), 'testdb', 'config reads keys' );
    ok( !$c->allow_writes, 'writes off by default' );
    is_deeply( $c->instance, { url => 'https://odoo.example', db => 'testdb', login => 'tester' },
        'instance normalises trailing slash' );

    ok( !Odoo::Ops::Config->load( conf_file( 'b.conf', allow_writes => 'yes' ) )->allow_writes,
        'allow_writes other than 1 is off' );
    ok( Odoo::Ops::Config->load( conf_file( 'c.conf', allow_writes => 1, approval => 'none' ) )->allow_writes,
        'allow_writes = 1 is on' );

    like( caught { Odoo::Ops::Config->load( conf_file( 'd.conf', alow_writes => 1 ) ) },
        qr/unknown key 'alow_writes'/, 'typo in a key is refused' );
    like( caught { Odoo::Ops::Config->load( write_file( 'e.conf', "url=x\ndb=y\nlogin=z\napi_key = k\n" ) ) },
        qr/api_key inline is refused/, 'inline key refused' );
    like( caught { Odoo::Ops::Config->load( write_file( 'f.conf', "url = x\n" ) ) },
        qr/config missing db/, 'missing required key named' );
}

# --- credential ------------------------------------------------------------------

{
    my %cred = Odoo::Ops::Credential->resolve( Odoo::Ops::Config->load( conf_file('g.conf') ) );
    is_deeply( \%cred, { login => 'tester', api_key => 'sekrit' }, 'file strategy reads key' );

    my $loose = write_file( 'loose', "k\n", 0644 );
    my $c = Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', api_key_file => $loose );
    like( caught { Odoo::Ops::Credential->resolve($c) }, qr/must deny group and other/,
        'group/world-readable key file refused' );

    my $s = Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', credential => 'session' );
    like( caught { Odoo::Ops::Credential->resolve($s) }, qr/run-time session value/,
        'session strategy needs a run-time value' );
    is_deeply( { Odoo::Ops::Credential->resolve( Odoo::Ops::Config->new( url => 'u', db => 'd', credential => 'session', session => 'sid' ) ) },
        { session => 'sid' }, 'and resolves to it' );
    like( caught { Odoo::Ops::Credential->resolve( Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', credential => 'cookie' ) ) },
        qr/reserved/, 'cookie strategy still reserved by name' );
}

# --- profile ---------------------------------------------------------------------

my %FIELDS = (
    'x.item' => {
        name         => { type => 'char',      store => 1, string => 'Title' },
        email_from   => { type => 'char',      store => 1 },
        tag_ids      => { type => 'many2many', store => 1, relation => 'x.tag' },
        user_id      => { type => 'many2one',  store => 1, relation => 'res.users' },
        active       => { type => 'boolean',   store => 1 },
    },
    'x.tag' => { name => { type => 'char', store => 1 } },
);

my $pdir = 't/data/profiles';
{
    my $p = Odoo::Ops::Profile->load( pack => 'demo', series => 16, dirs => [$pdir] );
    is( $p->series, 15, 'nearest lower series chosen' );
    is( $p->requested_series, 16, 'requested series kept' );
    like( $p->warnings->[0], qr/no demo profile for series 16; using 15/, 'and warned' );
    like( caught { Odoo::Ops::Profile->load( pack => 'demo', series => 14, dirs => [$pdir] ) },
        qr/no demo profile at or below series 14/, 'nothing at or below is an error' );

    is( $p->model_name('item'), 'x.item', 'model mapped' );
    is( $p->field( item => 'email' ), 'email_from', 'field mapped' );
    is( $p->field( item => 'legacy' ), undef, 'absent field is undef' );
    like( caught { $p->field( item => 'nope' ) }, qr/has no field 'nope'/, 'unknown logical field dies' );
    like( caught { $p->to_physical( item => { legacy => 1 } ) }, qr/not available on series 15/,
        'writing an absent field refused by name' );
    is_deeply( $p->to_physical( item => { title => 'A', email => 'a@x' } ),
        { name => 'A', email_from => 'a@x' }, 'to_physical' );
    is_deeply( $p->to_logical( item => { id => 3, name => 'A', junk => 1 } ),
        { id => 3, title => 'A' }, 'to_logical keeps id and mapped only' );

    my $fake = Odoo::Test::FakeOdoo->new( fields => \%FIELDS );
    require Odoo::Client;
    my $client = Odoo::Client->new( url => 'u', db => 'd', login => 'l', api_key => 'k',
        transport => $fake, retries => [0] );
    my $v = $p->validate($client);
    ok( !$v->{ok}, 'validation fails when the server lacks a field' );
    is_deeply( $v->{missing}, ['item.note -> x.item.description'], 'and names exactly what is missing' );
    is( $v->{models}, 2, 'model count reported' );
    is( $p->descriptor( item => 'title' )->{string}, 'Title', 'descriptor under logical name' );
    is( $p->descriptor( item => 'title' )->{name}, 'name', 'descriptor carries physical name' );
    is( $p->descriptor( item => 'title' )->{portable_type}, 'text', 'and a portable type' );
    ok( !exists $p->descriptor( item => 'owner' )->{portable_type}, 'a many2one has no portable type by default' );
    is( $p->descriptor( item => 'owner_label' )->{portable_type}, 'text',
        'the profile map form overrides it per field' );
    is( $p->descriptor( item => 'owner_label' )->{name}, 'user_id', 'map form still maps the physical name' );
    like( caught { Odoo::Ops::Profile->new( pack => 'x', series => 15,
        models => { m => { model => 'x', fields => { f => { name => 'f', portable_type => 'blob' } } } } ) },
        qr/portable_type 'blob' is not one of/, 'an unknown portable type is refused at load' );
}

# --- guard via context -------------------------------------------------------------

sub make_ctx (%a) {
    my $fake = $a{fake} // Odoo::Test::FakeOdoo->new( fields => \%FIELDS, records => $a{records} // {} );
    my $ctx = Odoo::Ops::Context->new(
        config       => Odoo::Ops::Config->load( conf_file( 'ctx.conf', %{ $a{conf} // {} } ) ),
        transport    => $fake,
        retries      => [0],
        now          => sub { 1790000000 },
        profile_dirs => [$pdir],
    );
    return ( $ctx, $fake );
}

{
    my ( $ctx, $fake ) = make_ctx();
    my $c = $ctx->client;
    ok( $c->model('x.item')->fields, 'fields_get allowed outside any scope' );
    ok( $c->whoami, 'whoami allowed outside any scope' );

    my $before = @{ $fake->calls };
    my $err = caught { $c->model('x.item')->search_read( [], ['name'] ) };
    ok( $err && $err->is_refused, 'search_read outside scope refused' );
    is( $err->code, 'scope', 'as a scope refusal' );
    is( scalar @{ $fake->calls }, $before, 'and nothing reached the server' );

    my $rows = $ctx->guard->with_scope( { 'x.item' => ['search_read'] }, 't.op',
        sub { $c->model('x.item')->search_read( [], ['name'] ) } );
    is_deeply( $rows, [], 'in-scope call goes through' );
    ok( caught { $c->model('x.item')->search_read( [], ['name'] ) }, 'scope restored afterwards' );

    my @recs = @{ $ctx->audit->records };
    ok( scalar(@recs) >= 4, 'audit has records' );
    my %keys = map { %$_ } @recs;
    my %allowed = map { $_ => 1 } Odoo::Ops::Audit->fields;
    ok( !grep( { !$allowed{$_} } keys %keys ), 'audit records carry only the fixed fields' );
    is( scalar( grep { $_->{outcome} eq 'refused' } @recs ), 2, 'refusals audited' );
    ok( !grep( { /sekrit/ } map { Odoo::Ops::json()->encode($_) } @recs ), 'no key in the audit' );
    like( caught { $ctx->audit->record( payload => 'x' ) }, qr/cannot carry 'payload'/,
        'audit refuses extra keys' );
}

# --- plan ----------------------------------------------------------------------------

{
    my $plan = Odoo::Ops::Plan->new( op => 't.op', instance => { url => 'u', db => 'd', login => 'l' },
        input_count => 3 );
    $plan->add( bucket => 'create', action => 'create', model => 'x.item', vals => { name => 'A' } );
    $plan->add( bucket => 'skip', action => 'skip', reason => 'dup' );
    like( caught { $plan->finalize }, qr/sum to 2 but input has 3 rows/, 'buckets must sum to input' );
    $plan->add( bucket => 'hold', action => 'hold', reason => 'ambiguous' );
    ok( $plan->finalize->fingerprint, 'sealed with a fingerprint' );
    ok( caught { $plan->add( bucket => 'x', action => 'skip' ) }, 'sealed plan refuses changes' );
    is( $plan->applied, 0, 'a plan says applied 0' );
    is_deeply( $plan->buckets, { create => 1, skip => 1, hold => 1 }, 'bucket counts' );

    my $path = $plan->save("$tmp/plan.json");
    my $back = Odoo::Ops::Plan->load($path);
    is( $back->fingerprint, $plan->fingerprint, 'round trip keeps fingerprint' );

    my $text = do { local ( @ARGV, $/ ) = $path; <> };
    $text =~ s/"A"/"B"/;
    my $edited = write_file( 'edited.json', $text );
    my $err = caught { Odoo::Ops::Plan->load($edited) };
    ok( $err && $err->code eq 'fingerprint', 'edited plan refused' );

    ok( caught { $plan->add( bucket => 'b', action => 'frobnicate' ) }, 'unknown action refused' );
    my $p2 = Odoo::Ops::Plan->new( op => 'x', instance => {} );
    ok( caught { $p2->add( bucket => 'b', action => 'write', model => 'm' ) }, 'write without id refused' );
}

# --- a test write operation ----------------------------------------------------------

{
    package Test::Op::Stamp;
    use parent 'Odoo::Ops::Operation';
    use feature qw(signatures);
    no warnings 'experimental::signatures';

    sub op_name     { 'test.stamp' }
    sub pack        { 'demo' }
    sub params      { { title => { type => 'str', required => 1 }, create => { type => 'bool', default => 0 } } }
    sub read_scope  { { item => ['search_read'] } }
    sub write_scope { { item => [ 'write', 'create' ] } }

    sub plan ($self) {
        my $p    = $self->profile;
        my $rows = $self->model('item')->search_read( [], [ 'name', 'email_from' ] );
        my $plan = $self->new_plan( input_count => scalar(@$rows) + ( $self->param('create') ? 1 : 0 ) );
        for my $r (@$rows) {
            if ( ( $r->{name} || '' ) eq $self->param('title') ) {
                $plan->add( bucket => 'already', action => 'skip' );
                next;
            }
            $plan->add(
                bucket => 'stamp', action => 'write', model => 'x.item', id => $r->{id},
                vals   => $p->to_physical( item => { title => $self->param('title') } ),
                before => { name => $r->{name} },
            );
        }
        $plan->add( bucket => 'new', action => 'create', model => 'x.item',
            vals => { name => 'fresh', tag_ids => [ [ 6, 0, [] ] ] } ) if $self->param('create');
        return $plan;
    }

    package Test::Op::Sneaky;
    use parent 'Odoo::Ops::Operation';
    sub op_name    { 'test.sneaky' }
    sub read_scope { { 'x.item' => ['search_read'] } }
    sub report     { $_[0]->client->model('x.tag')->search_read( [], ['name'] ) }
}

{
    my ( $ctx ) = make_ctx();
    my $err = caught { Test::Op::Sneaky->new( ctx => $ctx )->run };
    ok( $err && $err->is_refused, 'op calling outside its declared scope is refused' );

    like( caught { Test::Op::Stamp->new( ctx => $ctx, params => {} ) }, qr/'title' is required/,
        'required param enforced' );
    like( caught { Test::Op::Stamp->new( ctx => $ctx, params => { title => 'x', colour => 1 } ) },
        qr/unknown parameter 'colour'/, 'unknown param refused' );
    is( Test::Op::Stamp->check_params( { title => 'x', create => 'yes' } )->{create}, 1, 'bool typed' );
}

{
    my ( $ctx, $fake ) = make_ctx(
        records => { 'x.item' => [ { name => 'one' }, { name => 'two' }, { name => 'DONE' } ] } );
    my $plan = Test::Op::Stamp->new( ctx => $ctx, params => { title => 'DONE', create => 1 } )->run;
    isa_ok( $plan, 'Odoo::Ops::Plan', 'write op run returns a plan' );
    is( scalar @{ $fake->object_calls('write') },  0, 'planning wrote nothing' );
    is( scalar @{ $fake->object_calls('create') }, 0, 'planning created nothing' );
    is_deeply( $plan->buckets, { stamp => 2, already => 1, new => 1 }, 'buckets' );
    is_deeply( $plan->scope->{'x.item'}, [qw(create read search_read write)],
        'apply scope = read + write + read-back' );
    is_deeply( $plan->{profile}, { pack => 'demo', series => 15 }, 'plan records the profile used' );

    my $dir = $ctx->run_dir('test.stamp');
    $plan->save("$dir/plan.json");

    # writes are off in this config
    my $err = caught { Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir ) };
    ok( $err && $err->code eq 'read-only', 'apply refused without allow_writes' );

    my ( $wctx ) = make_ctx( fake => $fake, conf => { allow_writes => 1, approval => 'none' } );
    my $other = Odoo::Ops::Plan->new( op => 'x', instance => { url => 'https://elsewhere', db => 'testdb', login => 'tester' } )->finalize;
    $err = caught { Odoo::Ops::Runner->apply( $wctx, $other, dir => $dir ) };
    ok( $err && $err->code eq 'instance', 'plan for another instance refused' );

    # someone edits record 1 after planning -> stale, nothing sent
    $fake->record( 'x.item', 1 )->{name} = 'edited meanwhile';
    $err = caught { Odoo::Ops::Runner->apply( $wctx, $plan, dir => $dir ) };
    ok( $err && $err->code eq 'stale', 'stale plan refused' );
    like( $err->message, qr/change\(s\) 1\b/, 'naming the stale change' );
    is( scalar @{ $fake->object_calls('write') }, 0, 'nothing written on a stale plan' );
    ok( !-e "$dir/journal.jsonl", 'no journal for a refused apply' );
    $fake->record( 'x.item', 1 )->{name} = 'one';

    my $result = Odoo::Ops::Runner->apply( $wctx, $plan, dir => $dir );
    is( $result->applied, 1, 'a result says applied 1' );
    is_deeply( $result->counts, { done => 3, skipped => 1, held => 0, failed => 0, not_attempted => 0 },
        'outcome counts' );
    is( $result->verified, 3, 'every write and create read back' );
    ok( $result->ok, 'result ok' );
    is( $fake->record( 'x.item', 1 )->{name}, 'DONE', 'server really changed (checked on the server)' );
    is( $fake->record( 'x.item', 4 )->{name}, 'fresh', 'created record exists on the server' );

    my ( $h, $changes, $footer ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    is( $h->{plan_fingerprint}, $plan->fingerprint, 'journal bound to the plan' );
    is( scalar @$changes, 4, 'one journal line per change' );
    ok( $footer, 'journal finished' );
    my ($created) = grep { $_->{action} eq 'create' } @$changes;
    is( $created->{id}, 4, 'created id journalled' );

    $err = caught { Odoo::Ops::Runner->apply( $wctx, $plan, dir => $dir ) };
    ok( $err && $err->code eq 'applied', 'second apply from the same run refused' );

    # revert: plan it (reads only), then apply it
    my $undo = $wctx->guard->with_scope( {}, 'revert',
        sub { Odoo::Ops::Runner->revert_plan( $wctx, "$dir/journal.jsonl" ) } );
    is_deeply( $undo->buckets, { 'undo-create' => 1, 'undo-write' => 2 }, 'revert buckets' );
    is( $undo->changes->[0]{action}, 'unlink', 'newest first: the create is undone first' );
    my $rdir = "$tmp/revert1";
    mkdir $rdir;
    my $r2 = Odoo::Ops::Runner->apply( $wctx, $undo, dir => $rdir );
    is( $r2->counts->{done}, 3, 'revert applied' );
    is( $fake->record( 'x.item', 1 )->{name}, 'one', 'write undone on the server' );
    ok( !$fake->record( 'x.item', 4 ), 'create undone on the server' );
}

# --- failure stops the run ---------------------------------------------------------

{
    my $fake = Odoo::Test::FakeOdoo->new(
        fields  => \%FIELDS,
        records => { 'x.item' => [ { name => 'a' }, { name => 'b' } ] },
        fail    => { 'x.item.create' => Odoo::Error->new( kind => 'fault', message => 'nope',
                fault_class => 'odoo.exceptions.ValidationError' ) },
    );
    my ( $ctx ) = make_ctx( fake => $fake, conf => { allow_writes => 1, approval => 'none' } );
    my $plan = Odoo::Ops::Plan->new( op => 'x', instance => $ctx->instance, input_count => 3,
        scope => { 'x.item' => [qw(create read write)] } );
    $plan->add( bucket => 'b', action => 'create', model => 'x.item', vals => { name => 'n' } );
    $plan->add( bucket => 'b', action => 'write', model => 'x.item', id => 1, vals => { name => 'z' } );
    $plan->add( bucket => 'b', action => 'skip' );
    $plan->finalize;
    my $dir = "$tmp/fail1";
    mkdir $dir;
    my $r = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    is_deeply( $r->counts, { done => 0, skipped => 0, held => 0, failed => 1, not_attempted => 2 },
        'first failure stops the run' );
    is( $r->stopped_by, 1, 'stopped at change 1' );
    ok( !$r->ok, 'not ok' );
    is( $fake->record( 'x.item', 1 )->{name}, 'a', 'later change not sent' );
    my ( undef, $changes ) = Odoo::Ops::Journal->read("$dir/journal.jsonl");
    is( $changes->[0]{error}{category}, 'validation', 'failure categorised in the journal' );
}

# --- run dir and file audit -----------------------------------------------------------

{
    my ( $ctx ) = make_ctx();
    $ctx->client->whoami;
    my $dir = $ctx->run_dir('core.check');
    like( $dir, qr{/runs/\d{8}\d{6}-core\.check\z}, 'run dir named by UTC stamp and op' );
    ok( -s "$dir/audit.jsonl", 'held audit records flushed to the run dir' );
    is( $ctx->run_dir('other'), $dir, 'one run dir per context' );
}

done_testing;
