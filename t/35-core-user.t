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
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# core.user on a strict fake: res.users, res.groups, ir.model.data,
# res.partner, the portal wizard models, the API key wizards.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text, $mode = 0600) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh; chmod $mode, $path }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }

my $c = sub { { type => 'char', store => 1 } };

sub fields_for ($series) {
    my $g = $series >= 19 ? 'group_ids' : 'groups_id';
    return (
        'res.users' => { login => $c->(), name => $c->(), email => $c->(), lang => $c->(), tz => $c->(), password => $c->(),
            active => { type => 'boolean' }, share => { type => 'boolean' },
            partner_id => { type => 'many2one', relation => 'res.partner' }, company_id => { type => 'many2one', relation => 'res.company' },
            company_ids => { type => 'many2many', relation => 'res.company' }, $g => { type => 'many2many', relation => 'res.groups' } },
        'res.groups'    => { name => $c->() },
        'ir.model.data' => { module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer' } },
        'res.partner'   => { name => $c->(), email => $c->(), ref => $c->(), lang => $c->(), company_id => { type => 'many2one', relation => 'res.company' } },
        'res.company'   => { name => $c->() },
        'portal.wizard' => { partner_ids => { type => 'many2many', relation => 'res.partner' } },
        'portal.wizard.user' => { wizard_id => { type => 'many2one', relation => 'portal.wizard' },
            partner_id => { type => 'many2one', relation => 'res.partner' }, email => $c->() },
        'res.users.apikeys.description' => { name => $c->(), duration => $c->(), expiration_date => $c->() },
        'ir.config_parameter' => { key => $c->(), value => $c->() },
        'res.users.identitycheck'       => { password => $c->() },
    );
}

# the instance: ana (internal, email), bob (internal, no email), pia (portal)
sub make_fake ( $series = 16, %opt ) {
    my $g = $series >= 19 ? 'group_ids' : 'groups_id';
    my %f = fields_for($series);
    if ( $opt{no_wizard} ) { delete @f{qw(portal.wizard portal.wizard.user)} }
    my $f = Odoo::Test::FakeOdoo->new(
        series  => $series,
        fields  => \%f,
        secrets => { 'ana@acme.example' => 'old-ana-pw', 'tester' => 'k' },
        records => {
            'res.partner' => [
                { id => 1, ref => 'C001', name => 'Cara Client', email => 'cara@client.example' },
                { id => 2, ref => 'C002', name => 'No Email', email => '' },
                { id => 3, ref => 'DUP', name => 'Dup One', email => 'd1@x.example' },
                { id => 4, ref => 'DUP', name => 'Dup Two', email => 'd2@x.example' },
                { id => 5, ref => 'C005', name => 'Pia', email => 'pia@acme.example' },
                { id => 6, name => 'Ana', email => 'ana@acme.example' },
                { id => 7, name => 'Bob', email => '' },
                { id => 8, name => 'Tester', email => 'tester@acme.example' },
            ],
            'res.company' => [ { id => 1, name => 'My Company' } ],
            'res.groups'  => [ { id => 10, name => 'User' }, { id => 11, name => 'Settings' }, { id => 12, name => 'Portal' } ],
            'ir.model.data' => [
                { id => 1, module => 'base', name => 'group_user',   model => 'res.groups', res_id => 10 },
                { id => 2, module => 'base', name => 'group_system', model => 'res.groups', res_id => 11 },
                { id => 3, module => 'base', name => 'group_portal', model => 'res.groups', res_id => 12 },
            ],
            'res.users' => [
                { id => 2,  login => 'tester', name => 'Tester', email => 'tester@acme.example', partner_id => 8, share => 0, $g => [ 10, 11 ] },
                { id => 10, login => 'ana@acme.example', name => 'Ana', email => 'ana@acme.example', partner_id => 6, share => 0, $g => [10] },
                { id => 11, login => 'bob@acme.example', name => 'Bob', email => '', partner_id => 7, share => 0, $g => [10] },
                { id => 12, login => 'pia@acme.example', name => 'Pia', email => 'pia@acme.example', partner_id => 5, share => 1, $g => [ [ 6, 0, [12] ] ] },
            ],
        },
    );
    $f->{methods}{'portal.wizard.create'} = sub ( $fk, $args, $kw ) {
        my $vals = $args->[0];
        my $id   = $fk->_create( 'portal.wizard', {} );
        for my $cmd ( @{ $vals->{partner_ids} } ) {
            for my $pid ( @{ $cmd->[2] } ) {
                $fk->_create( 'portal.wizard.user', { wizard_id => $id, partner_id => $pid, email => $fk->record( 'res.partner', $pid )->{email} } );
            }
        }
        return $id;
    };
    $f->{methods}{'portal.wizard.user.action_grant_access'} = sub ( $fk, $args, $kw ) {
        my $line = $fk->record( 'portal.wizard.user', $args->[0][0] );
        $fk->_create( 'res.users', { login => $line->{email}, name => $fk->record( 'res.partner', $line->{partner_id} )->{name},
            email => $line->{email}, partner_id => $line->{partner_id}, share => 1, $g => [ [ 6, 0, [12] ] ] } );
        $fk->{granted}++;
        return { type => 'ir.actions.act_window' };
    };
    $f->{methods}{'res.users.apikeys.description.make_key'} = sub ( $fk, $args, $kw ) {
        return { type => 'ir.actions.act_window', res_model => 'res.users.identitycheck', res_id => $fk->_create( 'res.users.identitycheck', {} ) };
    };
    $f->{methods}{'res.users.identitycheck.run_check'} = sub ( $fk, $args, $kw ) {
        my $pw   = $series >= 19 ? $kw->{context}{password} : $fk->record( 'res.users.identitycheck', $args->[0][0] )->{password};
        my $user = $fk->{session_user};
        die "wrong password\n" if ( $fk->password_of($user) // '' ) ne ( $pw // '' );
        $fk->add_key( $user, "KEY-$user" );
        return { type => 'ir.actions.act_window', res_model => 'res.users.apikeys.show', context => { default_key => "KEY-$user" } };
    };
    $f->{methods}{'res.users.action_reset_password'} = sub ( $fk, $args, $kw ) { $fk->{reset_for} = $args->[0]; return 1 };
    return $f;
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, %params) { $reg->class_for('core.user')->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub journal ($result) { ( Odoo::Ops::Journal->read( $result->to_hash->{journal} ) )[1] }

ok( $reg->class_for('core.user'), 'core.user is registered' );

spew( "$tmp/ana.pw",  "old-ana-pw\n" );
spew( "$tmp/pia.pw",  "pia-s3cret-pw\n" );
spew( "$tmp/loose.pw", "readable\n", 0644 );

my @rows = (
    { action => 'create', login => 'new@acme.example', name => 'New Person', groups => 'base.group_user; base.group_system' },
    { action => 'create', login => 'Ana@ACME.example', name => 'Ana again' },
    { action => 'create', login => 'g@acme.example', name => 'G', groups => ['x.nope'] },
    { action => 'create', login => 'cara@client.example', kind => 'portal', partner => 'ref=C001', lang => 'fr_FR' },
    { action => 'create', login => 'newportal@client.example', kind => 'portal', name => 'Newly Portal' },
    { action => 'create', login => 'wrong@client.example', kind => 'portal', partner => 'ref=C001' },
    { action => 'create', login => 'z@client.example', kind => 'portal', partner => 'ref=ZZZ' },
    { action => 'create', login => 'd@client.example', kind => 'portal', partner => 'ref=DUP' },
    { action => 'create', login => 'nologin', kind => 'portal', name => 'No Mail' },
    { action => 'create', login => 'pia2@acme.example', kind => 'portal', partner => 'ref=C005' },
    { action => 'create', login => 'k@acme.example', kind => 'robot', name => 'K' },
    { action => 'deactivate', login => 'bob@acme.example' },
    { action => 'deactivate', login => 'ghost@acme.example' },
    { action => 'activate', login => 'ana@acme.example' },
    { action => 'groups', login => 'ana@acme.example', add => 'base.group_system' },
    { action => 'groups', login => 'bob@acme.example', add => ['base.group_user'] },
    { action => 'groups', login => 'bob@acme.example', add => ['x.nope'] },
    { action => 'reset', login => 'bob@acme.example' },
    { action => 'reset', login => 'ana@acme.example' },
    { action => 'password', login => 'ana@acme.example', password_file => "$tmp/missing.pw" },
    { action => 'password', login => 'bob@acme.example', password_file => "$tmp/loose.pw" },
    { action => 'password', login => 'pia@acme.example', password_file => "$tmp/pia.pw" },
    { action => 'password', login => 'bob@acme.example', password => 'inline' },
    { action => 'api-key', login => 'ana@acme.example', password_file => "$tmp/ana.pw", key_file => "$tmp/ana.key", name => 'ana svc' },
    { action => 'api-key', login => 'pia@acme.example', password_file => "$tmp/pia.pw", key_file => "$tmp/pia.key" },
    { login => 'ana@acme.example' },
    { action => 'frobnicate', login => 'ana@acme.example' },
    { action => 'activate' },
    { values => { action => 'activate', login => 'bob@acme.example' }, key => 'envelope', held => 'rule:judged upstream' },
);

my $fake = make_fake();
my $plan = run_op( $fake, records => \@rows );
my %b = %{ $plan->buckets };
is_deeply( \%b, {
    create => 3, exists => 2, 'unknown-group' => 2, 'login-not-email' => 1, 'unknown-partner' => 1, 'ambiguous-partner' => 1,
    'no-email' => 2, invalid => 5, deactivate => 1, 'unknown-user' => 1, unchanged => 2, groups => 1,
    reset => 1, 'password-file-missing' => 2, password => 1, 'api-key' => 1, 'not-internal' => 1, 'held-flag' => 1,
    'new-partner' => 1,
}, 'every row in exactly one bucket' ) or diag explain \%b;
is( $plan->to_hash->{input_count}, scalar(@rows), 'input rows counted' );

my %hold = map { ( $_->{key} // '' ) . '|' . $_->{bucket} => $_->{reason} } grep { $_->{action} eq 'hold' } @{ $plan->changes };
like( $hold{'src:row3|unknown-group'}, qr/x\.nope/, 'unknown group named' );
like( $hold{'src:row6|login-not-email'}, qr/cara\@client\.example/, 'a portal login is the partner email' );
like( $hold{'src:row9|no-email'}, qr/needs an email/, 'a portal user needs an email' );
like( $hold{'src:row11|invalid'}, qr/internal or portal/, 'kind named' );
like( $hold{'src:row21|password-file-missing'}, qr/mode 0644/, 'a loose-mode password file is held with its mode, not read' );
like( $hold{'src:row20|password-file-missing'}, qr/does not exist/, 'a missing file named' );
like( $hold{'src:row23|invalid'}, qr/never carries 'password'/, 'a password in a row refused' );
like( $hold{'src:row28|held-flag'} // $hold{'src:envelope|held-flag'}, qr/judged upstream/, 'a caller hold is carried' );

my @changes = @{ $plan->changes };
my ($create) = grep { $_->{key} eq 'user:new@acme.example' } @changes;
is_deeply( $create->{unique_by}, { field => 'login', fold => 1 }, 'internal create re-checks the login at apply' );
is_deeply( $create->{context}, { no_reset_password => JSON::PP::true }, 'no reset mail on create' );
is_deeply( $create->{vals}{groups_id}, [ [ 6, 0, [ 10, 11 ] ] ], 'groups by xml id' );
my ($pw) = grep { $_->{bucket} eq 'password' } @changes;
is( $pw->{password_file}, "$tmp/pia.pw", 'the plan names the file' );
my ($ak) = grep { $_->{bucket} eq 'api-key' } @changes;
is( $ak->{key_file}, "$tmp/ana.key", 'the plan names the key file' );
my $json = Odoo::Ops::json()->encode( $plan->to_hash );
unlike( $json, qr/pia-s3cret-pw|old-ana-pw|KEY-/, 'no secret is in the plan' );
is( ( grep { $_->{action} eq 'create' && $_->{support} } @changes ), 1, 'a new partner is a support create outside the sum' );

# ---- apply -----------------------------------------------------------------
my $r = apply( $fake, $plan );
ok( $r->ok, 'applied' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
my $j = journal($r);
my ($pwj) = grep { ( $_->{key} // '' ) eq 'user:pia@acme.example' && $_->{bucket} eq 'password' } @$j;
is( $pwj->{returned}{password_file}, "$tmp/pia.pw", 'journal names the password file' );
is( $pwj->{returned}{verified}, 1, 'and that the password then authenticated' );
is( $fake->password_of('pia@acme.example'), 'pia-s3cret-pw', 'password set from the file' );
my ($akj) = grep { $_->{bucket} eq 'api-key' } @$j;
is( $akj->{returned}{key_file}, "$tmp/ana.key", 'journal names the key file' );
is( $akj->{returned}{verified}, 1, 'and that the key authenticates' );
is( slurp("$tmp/ana.key"), "KEY-ana\@acme.example\n", 'the key is in its file' );
is( sprintf( '%04o', ( stat "$tmp/ana.key" )[2] & 07777 ), '0600', 'key file mode 0600' );
{
    local $/;
    open my $jh, '<', $r->to_hash->{journal} or die;
    my $text = <$jh>;
    unlike( $text, qr/pia-s3cret-pw|old-ana-pw|KEY-/, 'no secret in the journal' );
}
ok( scalar( grep { $_ eq 'ana@acme.example' } @{ $fake->{sessions} } ), 'the key was minted in a web session as the user' );
is( $fake->{destroyed}, 1, 'and the session was ended' );

my %u = map { $_->{login} => $_ } map { $fake->record( 'res.users', $_ ) } @{ $fake->all_ids('res.users') };
ok( $u{'new@acme.example'}, 'internal user created' );
is_deeply( $u{'new@acme.example'}{groups_id}, [ 10, 11 ], 'in the asked groups' );
ok( $u{'cara@client.example'} && $u{'cara@client.example'}{share}, 'portal user made through the wizard, share set' );
is( $u{'cara@client.example'}{lang}, 'fr_FR', 'lang written after the grant' );
ok( $u{'newportal@client.example'}, 'portal user for a partner made from the row' );
is( $fake->{granted}, 2, 'both through portal.wizard.user.action_grant_access' );
is( $u{'bob@acme.example'}{active}, 0, 'deactivated' );
is_deeply( $u{'ana@acme.example'}{groups_id}, [ 10, 11 ], 'group added' );
is_deeply( $fake->{reset_for}, [ 10 ], 'reset asked of Odoo for ana' );

# ---- a re-plan is quiet ------------------------------------------------------
my $again = run_op( $fake, records => [
    { action => 'password', login => 'pia@acme.example', password_file => "$tmp/pia.pw" },
    { action => 'api-key', login => 'ana@acme.example', password_file => "$tmp/pia.pw", key_file => "$tmp/ana.key" },
    { action => 'deactivate', login => 'bob@acme.example' },
    { action => 'groups', login => 'ana@acme.example', add => 'base.group_system' },
] );
is_deeply( $again->buckets, { unchanged => 4 }, 'password, key, deactivate and groups all unchanged on a re-run' ) or diag explain $again->buckets;
spew( "$tmp/stale.key", "NOT-A-KEY\n" );
my $stale = run_op( $fake, records => [ { action => 'api-key', login => 'ana@acme.example', password_file => "$tmp/ana.pw", key_file => "$tmp/stale.key" } ] );
is_deeply( $stale->buckets, { 'key-file-exists' => 1 }, 'a key file that does not authenticate is held, not overwritten' );

# ---- files: jsonl and csv --------------------------------------------------------
spew( "$tmp/u.jsonl", qq({"action":"create","login":"j\@acme.example","name":"Jay"}\n{"action":"deactivate","login":"ghost"}\n) );
is_deeply( run_op( make_fake(), rows => "$tmp/u.jsonl" )->buckets, { create => 1, 'unknown-user' => 1 }, 'rows from a jsonl file' );
spew( "$tmp/u.csv", "action,login,name,groups\ncreate,c\@acme.example,Cee,base.group_user;base.group_system\n" );
my $cp = run_op( make_fake(), rows => "$tmp/u.csv" );
is_deeply( $cp->changes->[0]{vals}{groups_id}, [ [ 6, 0, [ 10, 11 ] ] ], 'a csv cell lists groups' );
like( caught { run_op( make_fake(), rows => "$tmp/u.jsonl", records => [] ) }, qr/exactly one of records, rows/, 'both inputs refused' );

# ---- a create row and a password row for the same login, in one plan (primitives-8 item 2) ----------
{
    my $f = make_fake();
    spew( "$tmp/op.pw", "op-s3cret-pw\n" );
    my @two = (
        { action => 'create', login => 'op@acme.example', name => 'Op', email => 'op@acme.example', groups => ['base.group_user'] },
        { action => 'password', login => 'op@acme.example', password_file => "$tmp/op.pw" },
        { action => 'password', login => 'op@acme.example', password_file => "$tmp/nope.pw" },
        { action => 'deactivate', login => 'op@acme.example' },
        { action => 'password', login => 'ghost2@acme.example', password_file => "$tmp/op.pw" },
    );
    my $p = run_op( $f, records => \@two );
    is_deeply( $p->buckets, { create => 1, password => 1, 'password-file-missing' => 1, 'unknown-user' => 2 }, 'the password row depends on the create; other rows for it wait for a second plan' ) or diag explain $p->buckets;
    my %h = map { $_->{key} => $_->{reason} } grep { $_->{action} eq 'hold' && $_->{bucket} eq 'unknown-user' } @{ $p->changes };
    like( $h{'src:row4'}, qr/an earlier row of this file creates it; plan the deactivate row after the apply/, 'the hold says what to do' );
    like( $h{'src:row5'}, qr/no user 'ghost2\@acme.example'/, 'a login nothing creates is still unknown' );
    my ($pw) = grep { $_->{bucket} eq 'password' } @{ $p->changes };
    is( $pw->{id_ref}, 'user:op@acme.example', 'the password change names the create it depends on' );
    ok( !defined $pw->{id}, '... and has no id at plan time' );
    unlike( Odoo::Ops::json()->encode( $p->to_hash ), qr/op-s3cret-pw/, 'no secret in the plan' );

    my $r = apply( $f, $p );
    ok( $r->ok, 'applied' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
    is( $f->password_of('op@acme.example'), 'op-s3cret-pw', 'the password was set on the user the create made' );
    my ($j) = grep { $_->{bucket} eq 'password' } @{ journal($r) };
    is( $j->{returned}{verified}, 1, '... and proved by signing in' );
    my $again = run_op( $f, records => [ @two[0,1] ] );
    is_deeply( $again->buckets, { exists => 1, unchanged => 1 }, 'a re-run: the create exists, the password already authenticates' ) or diag explain $again->buckets;

    my $bad = caught { Odoo::Ops::Plan->new( op => 'x', instance => {} )->add( bucket => 'b', action => 'custom', model => 'res.users', handler => 'core.user', id_ref => 'nothing' ) };
    like( $bad, qr/id_ref 'nothing' is not created by an earlier change/, 'a plan refuses an id_ref nothing makes' );
}

# ---- series 19: group_ids, the password in the context ------------------------------
{
    my $f19 = make_fake(19);
    my $p = run_op( $f19, records => [
        { action => 'create', login => 'n19@acme.example', name => 'N', groups => 'base.group_system' },
        { action => 'api-key', login => 'ana@acme.example', password_file => "$tmp/ana.pw", key_file => "$tmp/ana19.key" },
    ] );
    is_deeply( $p->changes->[0]{vals}{group_ids}, [ [ 6, 0, [11] ] ], 'group_ids on 19' );
    ok( apply( $f19, $p )->ok, 'applied on 19' );
    is( slurp("$tmp/ana19.key"), "KEY-ana\@acme.example\n", 'key minted with the password in the context' );
    ok( !grep( { $_->[5] eq 'res.users.identitycheck' } @{ $f19->object_calls('write') } ), 'no password written to the wizard field on 19' );
}

# ---- no portal wizard: created directly with the portal group ------------------------------
{
    my $nw = make_fake( 16, no_wizard => 1 );
    my $p  = run_op( $nw, records => [ { action => 'create', login => 'direct@client.example', kind => 'portal', name => 'Direct' } ] );
    like( join( ' ', @{ $p->to_hash->{notes} } ), qr/no portal wizard/, 'the plan says which path' );
    ok( apply( $nw, $p )->ok, 'applied' );
    my ($d) = grep { $_->{login} eq 'direct@client.example' } map { $nw->record( 'res.users', $_ ) } @{ $nw->all_ids('res.users') };
    is_deeply( $d->{groups_id}, [12], 'in the portal group' );
    ok( $d->{partner_id}, 'on a partner made from the row' );
}

# ---- scope: nothing outside the declared models ------------------------------------------------
{
    my $f = make_fake();
    my $p = run_op( $f, records => [ { action => 'password', login => 'pia@acme.example', password_file => "$tmp/pia.pw" } ] );
    my %scope = %{ $p->to_hash->{scope} };
    ok( !$scope{'res.groups'} && !$scope{'ir.attachment'}, 'the apply scope names only the models core.user touches' ) or diag join ',', sort keys %scope;
}

# ---- reset-take: a password-reset link becomes a password, through the public reset page --------------
{
    my $tok  = 'ABCDEF0123456789tokenOne';
    my $link = "https://odoo.example/web/reset_password?db=d&token=$tok";
    my $f    = make_fake(16);
    $f->add_reset_token( $tok, login => 'ana@acme.example', name => 'Ana', db => 'd' );
    my $pwf = "$tmp/take-ana.pw";
    my $p   = run_op( $f, records => [ { action => 'reset-take', link => $link, password_file => $pwf } ] );
    is_deeply( $p->buckets, { "reset-take" => 1 }, "reset-take: one change in its bucket" ) or diag explain $p->changes;
    my ($c) = grep { $_->{bucket} eq 'reset-take' } @{ $p->changes };
    is( $c->{login}, 'ana@acme.example', 'the plan names the login the form carries' );
    is( $c->{name}, 'Ana', 'and its name' );
    is( $c->{db}, 'd', 'and the database' );
    is( $c->{series}, 16, 'and the series' );
    like( $c->{reason}, qr/ABCDEF\.\.\./, 'the reason says the first six characters of the token' );
    unlike( $c->{reason} . $c->{key}, qr/\Q$tok\E/, 'and not the whole token' );
    ok( !-e $pwf, 'planning writes nothing: the file is not made' );
    is( scalar( grep { $_->[0] eq 'object' } @{ $f->{calls} } ), 0, 'planning made no authenticated call (the route is public)' );
    is( scalar( @{ $f->reset_posts } ), 0, 'and posted nothing' );
    like( join( ' ', @{ $p->to_hash->{notes} } ), qr/signup token is consumed/, 'the plan says the link is consumed' );

    my $r = apply( $f, $p );
    ok( $r->ok, 'applied' ) or diag explain [ grep { $_->{error} } @{ journal($r) } ];
    ok( -f $pwf, 'the password file is made' );
    is( sprintf( '%04o', ( stat $pwf )[2] & 07777 ), '0600', 'mode 0600' );
    my $new = slurp($pwf);
    like( $new, qr/\A[A-Za-z0-9_-]{24}\n\z/, 'the password alone on the first line: 24 characters of a safe alphabet' );
    chomp $new;
    is( $f->{pw}{'ana@acme.example'}, $new, 'Odoo holds that password' );
    is( scalar( @{ $f->reset_posts } ), 1, 'the form was posted once' );
    my ($j1) = grep { $_->{bucket} eq 'reset-take' } @{ journal($r) };
    is_deeply( [ @{ $j1->{returned} }{qw(login db password_file token verified)} ], [ 'ana@acme.example', 'd', $pwf, 'ABCDEF...', 1 ], 'the journal carries login, database, file, token prefix and the proof' );
    is( $j1->{id}, 10, 'and the uid read back by signing in' );
    {
        local $/;
        open my $jh, '<', $r->to_hash->{journal} or die;
        my $jt = <$jh>;
        unlike( $jt, qr/\Q$new\E|\Q$tok\E/, 'neither the password nor the token is in the journal' );
    }
    is( ( grep { $_ eq 'ana@acme.example' } @{ $f->{sessions} // [] } ) > 0 ? 1 : 0, 1, 'the new password opened a session as the user' );

    # the link is used up
    $p = run_op( $f, records => [ { action => 'reset-take', link => $link, password_file => "$tmp/take-again.pw" } ] );
    is_deeply( $p->buckets, { 'invalid-token' => 1 }, 'a second use of the link is held invalid-token' );
    like( $p->changes->[0]{reason}, qr/Invalid signup token.*ABCDEF\.\.\./, 'with Odoo\'s own words and the token prefix' );

    # holds
    my $row = sub (%r) { run_op( $f, records => [ { action => 'reset-take', password_file => "$tmp/h.pw", %r } ] ) };
    $f->add_reset_token( 'tokTwo-9999', login => 'bob@acme.example', name => 'Bob', db => 'd' );
    my $two = 'https://odoo.example/web/reset_password?db=d&token=tokTwo-9999';
    is_deeply( $row->( link => $two, login => 'someone@acme.example' )->buckets, { 'login-mismatch' => 1 }, 'a login the form does not name is held login-mismatch' );
    like( $row->( link => $two, login => 'someone@acme.example' )->changes->[0]{reason}, qr/names 'bob\@acme\.example'/, 'naming both' );
    is_deeply( $row->( link => $two, login => 'BOB@acme.example' )->buckets, { 'reset-take' => 1 }, 'the login matches without regard to case' );
    is_deeply( $row->( link => 'https://odoo.example/web/reset_password?db=other&token=tokTwo-9999' )->buckets, { 'db-mismatch' => 1 }, 'another database is db-mismatch' );
    is_deeply( $row->( link => 'https://elsewhere.example/web/reset_password?db=d&token=tokTwo-9999' )->buckets, { 'url-mismatch' => 1 }, 'another instance is url-mismatch' );
    is_deeply( $row->( link => 'https://odoo.example:443/web/reset_password?db=d&token=tokTwo-9999' )->buckets, { 'reset-take' => 1 }, 'a default port is the same instance' );
    my $su = $row->( link => 'https://odoo.example/web/signup?db=d&token=tokTwo-9999' );
    is_deeply( $su->buckets, { 'not-a-reset-form' => 1 }, 'a signup link is not a reset form' );
    like( $su->changes->[0]{reason}, qr{/web/signup.*makes a user}, 'and says what it is' );
    is_deeply( $row->( link => 'https://odoo.example/web/login?db=d' )->buckets, { 'not-a-reset-form' => 1 }, 'a login URL is not a reset form' );
    is_deeply( $row->( link => 'https://odoo.example/web/reset_password?db=d&token=nope' )->buckets, { 'invalid-token' => 1 }, 'an unknown token is invalid-token' );
    is_deeply( $row->( token => 'tokTwo-9999' )->buckets, { 'reset-take' => 1 }, 'a bare token uses the config\'s instance and database' );
    is_deeply( $row->( link => $two, token => 'x' )->buckets, { invalid => 1 }, 'link and token together are invalid' );
    is_deeply( $row->()->buckets, { invalid => 1 }, 'neither is invalid' );
    is_deeply( $row->( link => 'not a url' )->buckets, { invalid => 1 }, 'a string that is no URL is invalid' );
    is_deeply( run_op( $f, records => [ { action => 'reset-take', link => $two } ] )->buckets, { invalid => 1 }, 'no password_file is invalid' );
    is_deeply( $row->( link => $two, password_file => "$tmp/loose.pw" )->buckets, { 'password-file-missing' => 1 }, 'a group-readable password file is held, not read' );
    is_deeply( $row->( link => $two, password_file => "$tmp/nodir/x.pw" )->buckets, { 'password-file-missing' => 1 }, 'a file whose directory cannot be written is held' );
    is_deeply( $row->( link => $two, password => 'inline' )->buckets, { invalid => 1 }, 'a secret in the row is refused' );

    # an existing owner-only file is the password; a token for another user
    spew( "$tmp/own.pw", "chosen-by-the-owner-1\n" );
    $f->add_reset_token( 'tokThree-777', login => 'bob@acme.example', name => 'Bob', db => 'd' );
    $p = run_op( $f, records => [ { action => 'reset-take', link => 'https://odoo.example/web/reset_password?db=d&token=tokThree-777', password_file => "$tmp/own.pw" } ] );
    ok( apply( $f, $p )->ok, 'applied with an existing file' );
    is( $f->{pw}{'bob@acme.example'}, 'chosen-by-the-owner-1', 'the file\'s password is the one set' );
    is( slurp("$tmp/own.pw"), "chosen-by-the-owner-1\n", 'and the file is untouched' );

    # a token used between plan and apply fails the change and leaves the file, saying so
    $f->add_reset_token( 'tokFour-4444', login => 'ana@acme.example', name => 'Ana', db => 'd' );
    $p = run_op( $f, records => [ { action => 'reset-take', link => 'https://odoo.example/web/reset_password?db=d&token=tokFour-4444', password_file => "$tmp/race.pw" } ] );
    $f->{reset}{'tokFour-4444'}{used} = 1;
    my $rr = apply( $f, $p );
    ok( !$rr->ok, 'a link used between plan and apply is a failed change' );
    my ($rf) = grep { $_->{error} } @{ journal($rr) };
    like( $rf->{error}{message}, qr/Invalid signup token.*tokFou\.\.\..*race\.pw/, 'with Odoo\'s words, the token prefix and the file left in place' );
    unlike( $rf->{error}{message}, qr/tokFour-4444/, 'never the whole token' );
    ok( -f "$tmp/race.pw", 'the file stays' );

    # an expired token (16 shows the form and refuses at the post, quoting the token)
    $f->add_reset_token( 'tokFive-5555', login => 'ana@acme.example', name => 'Ana', db => 'd', expired => 1 );
    $p = run_op( $f, records => [ { action => 'reset-take', link => 'https://odoo.example/web/reset_password?db=d&token=tokFive-5555', password_file => "$tmp/exp.pw" } ] );
    $rr = apply( $f, $p );
    ok( !$rr->ok, 'an expired token fails the change' );
    ($rf) = grep { $_->{error} } @{ journal($rr) };
    like( $rf->{error}{message}, qr/no longer valid/, 'with the page\'s words' );
    unlike( $rf->{error}{message}, qr/tokFive-5555/, 'and the token scrubbed' );

    # a password that did not take is a failed change, not a dead file called success
    my $dead = make_fake(16);
    $dead->add_reset_token( 'tokSix-6666', login => 'ana@acme.example', name => 'Ana', db => 'd' );
    {
        no warnings 'redefine';
        local *Odoo::Test::FakeOdoo::Session::post_form = sub { { status => 303, headers => { location => '/web' }, content => '' } };
        $p = run_op( $dead, records => [ { action => 'reset-take', link => 'https://odoo.example/web/reset_password?db=d&token=tokSix-6666', password_file => "$tmp/dead.pw" } ] );
        $rr = apply( $dead, $p );
    }
    ok( !$rr->ok, 'a post that changed nothing is not a success' );
    ($rf) = grep { $_->{error} } @{ journal($rr) };
    like( $rf->{error}{message}, qr/cannot sign in with the new password.*dead\.pw/, 'the change fails on the sign-in proof, naming the file' );

    # 19 renders a success message instead of redirecting
    my $f19 = make_fake(19);
    $f19->add_reset_token( 'tok19-1919', login => 'ana@acme.example', name => 'Ana', db => 'd' );
    # and its form asks for the passwords alone: it does not name the user, so the row must
    $p = run_op( $f19, records => [ { action => 'reset-take', link => 'https://odoo.example/web/reset_password?db=d&token=tok19-1919', password_file => "$tmp/n19.pw" } ] );
    is_deeply( $p->buckets, { 'needs-login' => 1 }, '19: a form that names no user is held needs-login without a login' );
    $p = run_op( $f19, records => [ { action => 'reset-take', link => 'https://odoo.example/web/reset_password?db=d&token=tok19-1919', password_file => "$tmp/n19.pw", login => 'ana@acme.example' } ] );
    is( $p->changes->[0]{series}, 19, 'the plan says 19' );
    is( $p->changes->[0]{login_from_row}, 1, 'and that the login is the row\'s' );
    ok( apply( $f19, $p )->ok, 'applied on 19' );
    is( $f19->{pw}{'ana@acme.example'}, ( slurp("$tmp/n19.pw") =~ s/\n//r ), '19: the password is set' );

    # mixed in a file with a user row, the user rows still plan
    $f->add_reset_token( 'tokSeven-77', login => 'bob@acme.example', name => 'Bob', db => 'd' );
    $p = run_op( $f, records => [ { action => 'reset-take', token => 'tokSeven-77', password_file => "$tmp/mix.pw" }, { action => 'deactivate', login => 'bob@acme.example' } ] );
    is_deeply( $p->buckets, { 'reset-take' => 1, deactivate => 1 }, 'reset-take beside a user row' );
}

# ---- K-5: a portal user's key where the instance allows it; the expiry a caller chooses (perf-52) -------------------
{
    my $pk = sub { { action => 'api-key', login => 'pia@acme.example', password_file => "$tmp/pia.pw", key_file => "$tmp/pia-$_[0].key", name => 'shop visitor', @_[ 1 .. $#_ ] } };
    my $off = make_fake(18);
    my $p = run_op( $off, records => [ $pk->('a') ] );
    is_deeply( $p->buckets, { 'not-internal' => 1 }, 'a portal user is held where portal.allow_api_keys is not set' );
    like( $p->changes->[0]{reason}, qr/portal\.allow_api_keys/, 'and the hold names the parameter' );

    for my $series ( 16, 18, 19 ) {
        my $f = make_fake($series);
        $f->_create( 'ir.config_parameter', { key => 'portal.allow_api_keys', value => 'True' } );
        my $on = run_op( $f, records => [ $pk->( "s$series", expiration => 'none' ) ] );
        is_deeply( $on->buckets, { 'api-key' => 1 }, "$series: a portal user is planned where the parameter is set" ) or diag explain $on->changes;
    }

    my $f = make_fake(18);
    $f->{pw}{'pia@acme.example'} = 'pia-s3cret-pw';
    $f->_create( 'ir.config_parameter', { key => 'portal.allow_api_keys', value => 'True' } );
    my $pl = run_op( $f, records => [ $pk->( 'dflt' ) ] );
    is_deeply( $pl->buckets, { 'api-key' => 1 }, 'a portal key with no expiry given is planned' );
    ok( ( grep { /one day/ } @{ $pl->notes } ), 'the plan says what the default expiry is on 18' );
    $pl = run_op( $f, records => [ $pk->( 'dt', expiration => '2999-01-31' ) ] );
    is( $pl->changes->[0]{expiration}, '2999-01-31', 'an expiration date is carried in the change' );
    my $ar = apply( $f, $pl );
    ok( $ar->ok, 'applied' ) or diag explain [ grep { $_->{error} } @{ journal($ar) } ];
    my ($desc) = map { $f->record( 'res.users.apikeys.description', $_ ) } @{ $f->all_ids('res.users.apikeys.description') };
    is( $desc->{duration}, '-1', 'a date is the custom-date choice' );
    is( $desc->{expiration_date}, '2999-01-31 00:00:00', 'with that date at midnight' );
    $pl = run_op( $f, records => [ $pk->( 'none', expiration => 'NONE' ) ] );
    is( $pl->changes->[0]{expiration}, 'none', 'none is lower-cased' );
    my %bad = (
        'both'     => { expiration => '2999-01-31', duration => 7 },
        'garbage'  => { expiration => 'next week' },
        'past'     => { expiration => '2001-01-31' },
    );
    for my $k ( sort keys %bad ) {
        my $h = run_op( $f, records => [ $pk->( "bad$k", %{ $bad{$k} } ) ] );
        is_deeply( $h->buckets, { invalid => 1 }, "expiration: $k is held invalid" ) or diag explain $h->buckets;
    }
    my $f16 = make_fake(16);
    $f16->_create( 'ir.config_parameter', { key => 'portal.allow_api_keys', value => 'True' } );
    my $h16 = run_op( $f16, records => [ $pk->( 'd16', expiration => '2999-01-31' ) ] );
    is_deeply( $h16->buckets, { invalid => 1 }, '16: a key has no expiry, so a date is held' );
    like( $h16->changes->[0]{reason}, qr/never expires/, 'and the reason says so' );
}

done_testing;
