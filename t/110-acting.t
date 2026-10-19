use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Acting;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Service;
use Odoo::Ops::Trail;
use Odoo::Test::ActingFake;
use Odoo::Test::ActingOps::Basket;
use Odoo::Test::ActingOps::Plain;
use Odoo::Test::ActingOps::Who;
use Odoo::Test::Ops::Echo;

# docs/specs/core-36.md, C-1 offline: an operation that acts for a person. A person is never taken from a
# parameter; own refuses another customer's record and says nothing about it; a plan is applied (reverted,
# resumed) only by the person who made it; the audit says who and through whom; the service credential is in
# no file, line or message.

$ENV{ODOO_OPS_NAMESPACES} = 'Odoo::Test::ActingOps';
my %K = %Odoo::Test::ActingFake::KEY;
my $tmp = tempdir( CLEANUP => 1 );

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
sub lines ($path) { return -e $path ? map { JSON::PP->new->decode($_) } split /\n/, slurp($path) : () }
sub tree ($dir) { my @f; File::Find::find( { wanted => sub { push @f, $File::Find::name if -f }, no_chdir => 1 }, $dir ); return @f }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : "not an error: $e" }

# the service credential: an ops config of the same server, its key in a file of its own
spew( "$tmp/svc.key", "$K{shopsvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" );

my $n = 0;
sub cfg (%o) {
    $n++;
    return Odoo::Ops::Config->new(
        url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs$n", allow_writes => 1, approval => 'none',
        audit_log => "$tmp/audit$n.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0,
        act_as_conf => $svc_conf, %o );
}
sub audit_of ($cfg) { $cfg->get('audit_log') }

# a person's context: their own key in memory, as a program that holds the person's key builds it
sub person ( $cfg, $fake, $login, %o ) {
    Odoo::Ops::Trail->reset;
    mkdir $cfg->get('runs_dir');
    return Odoo::Ops::Context->new( config => $cfg, credential => { login => $login, api_key => $o{key} // $K{$login} },
        transport => $fake, retries => [0], service_args => { transport => $fake, retries => [0] } );
}
sub basket ( $ctx, %p ) { Odoo::Test::ActingOps::Basket->new( ctx => $ctx, params => \%p ) }
# own is called while an operation plans, inside its scope; so is it here
sub scoped ($op, $code) { $op->ctx->person; $op->ctx->guard->with_scope( $op->scope_for('read'), $op->op_name, $code ) }

my @warnings;
local $SIG{__WARN__} = sub { push @warnings, @_ };

# ---- the declaration ---------------------------------------------------------------------------------------------
{
    ok( Odoo::Test::ActingOps::Basket->acts_for, 'an operation declares acts_for' );
    ok( !Odoo::Ops::Operation->acts_for, '... and no other does' );
    is( Odoo::Ops::Registry->new->class_for('acting.basket')->acts_for, 1, 'the registry finds it' );
    my $fake = Odoo::Test::ActingFake::world();
    my $ctx  = person( cfg(), $fake, 'alice@x.example' );
    my $e = caught { Odoo::Test::ActingOps::Plain->new( ctx => $ctx )->run };
    like( $e, qr/does not declare acts_for/, 'person on an operation that does not declare acts_for is refused' );
    is( code_of($e), 'usage/', '... as a usage error' );
    $e = caught { Odoo::Test::ActingOps::Plain->new( ctx => $ctx )->service_client };
    like( $e, qr/does not declare acts_for/, '... and so is service_client' );
    $e = caught { Odoo::Test::ActingOps::Plain->new( ctx => $ctx )->own( model => 'sale.order', ids => [100], field => 'partner_id' ) };
    like( $e, qr/does not declare acts_for/, '... and so is own' );
}

# ---- no service credential: refused before any call --------------------------------------------------------------
{
    my $fake  = Odoo::Test::ActingFake::world();
    my $cfg   = cfg( act_as_conf => undef );
    delete $cfg->{act_as_conf};
    my $ctx   = person( $cfg, $fake, 'alice@x.example' );
    my $calls = scalar @{ $fake->calls };
    my $e     = caught { basket($ctx)->run };
    is( code_of($e), 'refused/no-service-credential', 'with no service credential the operation is refused' );
    like( $e->message, qr/act_as_conf/, '... the message names act_as_conf' );
    like( $e->message, qr/act_as\b/, '... and act_as' );
    is( scalar @{ $fake->calls }, $calls, '... before any call was made' );
}

# ---- no person ---------------------------------------------------------------------------------------------------
{
    my $fake = Odoo::Test::ActingFake::world();
    for my $case ( [ 'a key Odoo refuses', 'alice@x.example', 'WRONG-KEY-VALUE' ], [ 'an unknown login', 'nobody@x.example', 'WRONG-KEY-VALUE' ] ) {
        my ( $what, $login, $key ) = @$case;
        my $ctx = person( cfg(), $fake, $login, key => $key );
        my $e = caught { basket($ctx)->run };
        is( code_of($e), 'refused/no-person', "$what is no person" );
        unlike( $e->message . ( $e->fix // '' ), qr/\Q$key\E/, '... and the key is in no word of it' );
    }
    is( scalar( grep { $_->[1] eq 'authenticate' && ( $_->[3] // '' ) eq 'shopsvc' } @{ $fake->calls } ), 0, 'the service credential was not signed in for a request that is no person' );
    my $ctx = person( cfg(), $fake, 'shopsvc' );
    my $e = caught { basket($ctx)->run };
    is( code_of($e), 'refused/no-person', 'a request that runs as the service login itself is no person' );
    like( $e->message, qr/service login itself/, '... and says so' );
}

# ---- the person is Odoo's answer, never a parameter ----------------------------------------------------------------
{
    my $fake = Odoo::Test::ActingFake::world();
    my $r = Odoo::Test::ActingOps::Who->new( ctx => person( cfg(), $fake, 'alice@x.example' ), params => {} )->run;
    is_deeply( $r->{person}, { uid => 7, login => 'alice@x.example', name => 'Alice', partner_id => 70, commercial_partner_id => 70 }, 'the person is the identity Odoo gives' );
    is( $r->{client_uid},  7, 'client is the person\'s own' );
    is( $r->{service_uid}, 3, 'service_client is the service credential\'s' );
    $r = Odoo::Test::ActingOps::Who->new( ctx => person( cfg(), $fake, 'ben@bramble.example' ), params => {} )->run;
    is( $r->{person}{commercial_partner_id}, 700, 'a business contact\'s commercial partner is the company' );
    # parameters that name another person change nothing
    $r = Odoo::Test::ActingOps::Who->new( ctx => person( cfg(), $fake, 'alice@x.example' ), params => { partner_id => 72 } )->run;
    is( $r->{person}{partner_id}, 70, 'a partner_id parameter does not move the person' );
    my $b = basket( person( cfg(), $fake, 'alice@x.example' ), partner_id => 72, login => 'carol@y.example', uid => 9 );
    is( $b->person->{uid}, 7, 'nor do login and uid parameters' );
    my $plan = $b->run;
    is( $plan->acts_for->{uid}, 7, '... and the plan is for the person the request is' );
    is( $plan->changes->[0]{vals}{partner_id}, 70, '... the quotation is for their own partner' );
    # no source: the code that makes the person reads no parameter
    my $src = slurp('lib/Odoo/Ops/Acting.pm');
    my ($body) = $src =~ /^sub person \(.*?^}/ms;
    ok( $body && $body !~ /param/i, 'Acting::person reads no parameter' );
    my ($op) = slurp('lib/Odoo/Ops/Operation.pm') =~ /^sub person \([^\n]*\n/m;
    unlike( $op // '', qr/param/, 'nor does Operation::person' );
}

# ---- own ----------------------------------------------------------------------------------------------------------
{
    my $fake = Odoo::Test::ActingFake::world();
    my $alice = basket( person( cfg(), $fake, 'alice@x.example' ) );
    my $ben   = basket( person( cfg(), $fake, 'ben@bramble.example' ) );
    is_deeply( [ scoped( $alice, sub { $alice->own( model => 'sale.order', ids => [100], field => 'partner_id' ) } ) ], [100], 'own returns the ids of the person\'s own order' );
    is_deeply( [ scoped( $ben, sub { $ben->own( model => 'sale.order', ids => [101], field => 'partner_id' ) } ) ], [101], 'a business contact owns the company\'s order (the commercial partner)' );
    my $e = caught { scoped( $alice, sub { $alice->own( model => 'sale.order', ids => [101], field => 'partner_id' ) } ) };
    is( code_of($e), 'refused/not-yours', 'own refuses another customer\'s record' );
    like( $e->message, qr/\Asale\.order 101 is not yours\z/, '... naming the model and the id' );
    my $all = $e->message . ' ' . ( $e->fix // '' );
    unlike( $all, qr/Bramble|\b700\b|\b71\b|Ben|ben\@|Carol|\b72\b|carol/i, '... and nothing of the other customer' );
    $e = caught { scoped( $alice, sub { $alice->own( model => 'sale.order', ids => [ 100, 102, 101 ], field => 'partner_id' ) } ) };
    like( $e->message, qr/\Asale\.order 102, 101 are not yours\z/, 'with several, only the records that are not hers are named' );
    my $gone = caught { scoped( $alice, sub { $alice->own( model => 'sale.order', ids => [999], field => 'partner_id' ) } ) };
    is( code_of($gone), 'refused/not-yours', 'a record that is not there is refused' );
    ( my $a = $gone->message ) =~ s/999/N/;
    ( my $b = caught { scoped( $alice, sub { $alice->own( model => 'sale.order', ids => [102], field => 'partner_id' ) } ) }->message ) =~ s/102/N/;
    is( $a, $b, '... in the same words as another customer\'s: it says nothing about whether the record exists' );
    for my $bad ( [ ids => [] ], [ ids => ['x'] ], [ ids => [ 0 ] ], [ model => undef ], [ field => 'partner id' ] ) {
        my %a = ( model => 'sale.order', ids => [100], field => 'partner_id', @$bad );
        like( caught { scoped( $alice, sub { $alice->own(%a) } ) }, qr/own /, "own with $bad->[0] " . ( defined $bad->[1] ? ( ref $bad->[1] ? 'list' : $bad->[1] ) : 'undef' ) . ' is a usage error' );
    }
}

# ---- the plan, the apply, the revert, the resume ------------------------------------------------------------------
{
    my $fake  = Odoo::Test::ActingFake::world();
    my $cfg   = cfg();
    my $alice = person( $cfg, $fake, 'alice@x.example' );
    my $plan  = basket($alice)->run;
    is_deeply( $plan->acts_for, { uid => 7, login => 'alice@x.example', name => 'Alice', partner_id => 70, commercial_partner_id => 70, via => 'shopsvc' },
        'the plan records the person and the service login' );
    like( join( ' ', @{ $plan->notes } ), qr/acts for alice\@x\.example \(uid 7\); the service login shopsvc applies it/, '... and says so in a note' );
    my $h = $plan->to_hash;
    $h->{acts_for}{uid} = 9;
    my $e = caught { Odoo::Ops::Plan->from_hash($h) };
    is( code_of($e), 'refused/fingerprint', 'a plan whose person was edited is refused: the seal covers it' );

    # another person applies it: refused, nothing written
    my $dir = $alice->run_dir('acting.basket');
    $plan->save("$dir/plan.json");
    my $orders = scalar @{ $fake->all_ids('sale.order') };
    my $ben    = person( cfg(), $fake, 'ben@bramble.example' );
    $e = caught { Odoo::Ops::Runner->apply( $ben, $plan, dir => $dir ) };
    is( code_of($e), 'refused/not-yours', 'another person cannot apply it' );
    like( $e->message, qr/made for another person/, '... the message says whose it is not, and no more' );
    unlike( $e->message . ( $e->fix // '' ), qr/alice|Alice|\b70\b|\b7\b/, '... naming nobody' );
    is( scalar @{ $fake->all_ids('sale.order') }, $orders, '... and nothing was written' );
    ok( !-e "$dir/journal.jsonl", '... and no journal was made' );

    # the person applies it: the service credential writes
    my $r = Odoo::Ops::Runner->apply( $alice, $plan, dir => $dir );
    is( $r->{counts}{done}, 1, 'the person applies it' );
    my ($made) = @{ $r->{created}{'sale.order'} };
    my $rec = $fake->record( 'sale.order', $made );
    is( $rec->{create_uid}, 3, '... and the order was made by the service credential (uid 3)' );
    is( $rec->{partner_id}, 70, '... for the person\'s own partner' );
    my ($head) = lines("$dir/journal.jsonl");
    is( $head->{acts_for}{login}, 'alice@x.example', 'the journal header says whom the run was for' );
    unlike( slurp("$dir/journal.jsonl"), qr/\Q$K{shopsvc}\E/, '... and holds no credential' );

    # revert: the same person only, through the service credential
    my $journal = "$dir/journal.jsonl";
    $e = caught { Odoo::Ops::Runner->revert_plan( $ben, $journal ) };
    is( code_of($e), 'refused/not-yours', 'another person cannot revert it' );
    my $undo = Odoo::Ops::Runner->revert_plan( $alice, $journal );
    is( $undo->acts_for->{uid}, 7, 'the revert plan is for the same person' );
    is( $undo->changes->[0]{action}, 'unlink', '... it undoes the create' );
    my $udir = "$tmp/undo1";
    mkdir $udir;
    $e = caught { Odoo::Ops::Runner->apply( $ben, $undo, dir => $udir ) };
    is( code_of($e), 'refused/not-yours', 'and another person cannot apply it' );
    my $ur = Odoo::Ops::Runner->apply( $alice, $undo, dir => $udir );
    is( $ur->{counts}{done}, 1, 'the person applies the revert' );
    ok( !$fake->record( 'sale.order', $made ), '... the order is gone' );

    # resume
    $e = caught { Odoo::Ops::Runner->resume_plan( $ben, $journal ) };
    is( code_of($e), 'refused/not-yours', 'another person cannot resume the run' );
    my $res = Odoo::Ops::Runner->resume_plan( $alice, $journal );
    is( $res->acts_for->{uid}, 7, 'the resume plan is for the same person' );

    # a note on an order: own first, then the write, by the service credential
    my $np = basket( $alice, order => 100, note => 'changed by alice' )->run;
    my $ndir = "$tmp/note1";
    mkdir $ndir;
    $np->save("$ndir/plan.json");
    Odoo::Ops::Runner->apply( $alice, $np, dir => $ndir );
    is( $fake->record( 'sale.order', 100 )->{note}, 'changed by alice', 'a note on her own order is written' );
    $e = caught { basket( $alice, order => 101, note => 'nope' )->run };
    is( code_of($e), 'refused/not-yours', 'a plan for another customer\'s order is refused at plan time' );
    is( $fake->record( 'sale.order', 101 )->{note}, 'bramble first', '... and the order is unchanged' );
}

# ---- the audit ------------------------------------------------------------------------------------------------------
{
    my $fake  = Odoo::Test::ActingFake::world();
    my $cfg   = cfg();
    my $alice = person( $cfg, $fake, 'alice@x.example' );
    my $plan  = basket($alice)->run;
    my $dir   = $alice->run_dir('acting.basket');
    $plan->save("$dir/plan.json");
    Odoo::Ops::Runs->index_plan( $dir, $plan );
    Odoo::Ops::Runner->apply( $alice, $plan, dir => $dir );
    $alice->trail->event( read => op => 'after', outcome => 'ok' ) if 0;
    my @l = lines( audit_of($cfg) );
    ok( @l > 8, 'the audit has lines (' . scalar(@l) . ')' );
    is( scalar( grep { !$_->{acts_for} || $_->{acts_for} != 1 } @l ), 0, 'every line says acts_for' );
    is( scalar( grep { ( $_->{via} // '' ) ne 'shopsvc' } @l ), 0, '... and via the service login' );
    is( scalar( grep { ( $_->{login} // '' ) ne 'alice@x.example' } @l ), 0, '... and carries the person\'s login' );
    is( scalar( grep { ( $_->{uid} // 0 ) != 7 && !( $_->{event} eq 'call' && $_->{method} eq 'authenticate' && $_->{client} eq 'person' ) } @l ), 0, '... and the person\'s uid (the call that signs the person in is the one that learns it)' );
    my @calls = grep { $_->{event} eq 'call' } @l;
    my %by = map { ( $_->{client} // '-' ) => 1 } @calls;
    is_deeply( [ sort keys %by ], [ 'person', 'service' ], 'a call line says which client made it' );
    my ($create) = grep { ( $_->{method} // '' ) eq 'create' } @calls;
    is( $create->{client}, 'service', 'the create was the service client\'s' );
    my @ev = map { $_->{event} } grep { $_->{event} ne 'call' } @l;
    ok( ( grep { $_ eq 'apply' } @ev ), 'the apply event is there, and marked' );
    my ($pl) = grep { $_->{event} eq 'plan' } @l;
    is( ( $pl // {} )->{via}, 'shopsvc', 'the plan line, written when the plan is indexed, says via the service login' );
    my @run = lines("$dir/audit.jsonl");
    ok( ( grep { ( $_->{client} // '' ) eq 'service' } @run ), 'the run folder\'s audit holds the service client\'s calls' );
    is( scalar( grep { ( $_->{login} // '' ) ne 'alice@x.example' } @run ), 0, '... all as the person' );
    # an ordinary run of the same config leaves no mark
    my $plain = Odoo::Test::Ops::Echo->new( ctx => $alice )->run;
    is( $plain->{count}, 2, 'an operation that does not act for a person runs on the same context as it did' );
    my @after = lines( audit_of($cfg) );
    my @new = @after[ scalar(@l) .. $#after ];
    is( scalar( grep { $_->{acts_for} } @new ), 0, 'and its audit lines carry no acts_for' );
}

# ---- a pack reads as the service credential, and the lint keeps the words to acts_for ----------------------------------------
{
    my $fake = Odoo::Test::ActingFake::world();
    my $alice = person( cfg(), $fake, 'alice@x.example' );
    my $r = Odoo::Test::ActingOps::Who->new( ctx => $alice, params => { read => 102 } )->run;
    is( $r->{read}[0]{note}, 'carol first', 'Pack->service_read reads as the service credential (the person\'s own client is not asked)' );
    my @made = grep { $_->[6] eq 'search_read' && $_->[5] eq 'sale.order' } @{ $fake->object_calls };
    is( scalar(@made), 1, '... in one call' );
    is( $made[0][3], 3, '... made as the service (uid 3)' );
    my $e = caught { Odoo::Ops::Pack->service_read( Odoo::Test::ActingOps::Plain->new( ctx => $alice ), 'core.read', model => 'sale.order', fields => 'note' ) };
    like( $e, qr/does not declare acts_for/, 'service_read of an operation that does not declare acts_for is refused' );

    require Odoo::Ops::Pack;
    my $dir = "$tmp/lintpack";
    mkdir $dir;
    spew( "$dir/a.pm", "package Odoo::Pack::X::A;\nsub report (\$self) { \$self->service_client }\n1;\n" );
    spew( "$dir/b.pm", "package Odoo::Pack::X::B;\nsub acts_for (\$class) { 1 }\nsub report (\$self) { \$self->service_client; \$self->person; \$self->own( model => 'x' ) }\n1;\n" );
    spew( "$dir/c.pm", "package Odoo::Pack::X::C;\n# a comment about ->person and ->service_client\n=pod\n\\\$self->own\n=cut\nsub report (\$self) { 1 }\n1;\n" );
    my @a = Odoo::Ops::Pack->lint_file( "$dir/a.pm", 'Odoo::Pack::X' );
    like( "@a", qr/uses person, service_client, own or service_read, and the file declares no acts_for/, 'the lint refuses service_client in a file that declares no acts_for' );
    is_deeply( [ Odoo::Ops::Pack->lint_file( "$dir/b.pm", 'Odoo::Pack::X' ) ], [], '... and allows it where acts_for is declared' );
    is_deeply( [ Odoo::Ops::Pack->lint_file( "$dir/c.pm", 'Odoo::Pack::X' ) ], [], '... and reads no comment or pod' );
}

# ---- the scope binds the service client too -----------------------------------------------------------------------------
{
    my $fake  = Odoo::Test::ActingFake::world();
    my $alice = person( cfg(), $fake, 'alice@x.example' );
    $alice->person;
    my $svc = $alice->service_context;
    my $e = caught { $svc->client->model('sale.order')->read( [100], ['note'] ) };
    is( code_of($e), 'refused/scope', 'outside a scope the service client reads nothing' );
    my $r = $alice->guard->with_scope( { 'sale.order' => ['read'] }, 't', sub { $svc->client->model('sale.order')->read( [100], ['note'] ) } );
    is( $r->[0]{note}, 'alice first', 'inside the operation\'s scope it reads what the scope allows' );
    $e = caught { $alice->guard->with_scope( { 'sale.order' => ['read'] }, 't', sub { $svc->client->model('sale.order')->write( [100], { note => 'x' } ) } ) };
    is( code_of($e), 'refused/scope', '... and writes nothing the scope does not allow' );
    $e = caught { $svc->client->model('sale.order')->read( [100], ['note'] ) };
    is( code_of($e), 'refused/scope', 'when the scope ends the service client is held again' );
}

# ---- the doctor ---------------------------------------------------------------------------------------------------------
{
    my $fake = Odoo::Test::ActingFake::world();
    my $ctx  = person( cfg(), $fake, 'alice@x.example' );
    my $d    = Odoo::Ops::Acting->describe($ctx);
    is_deeply( [ @$d{qw(configured kind name login signs_in)} ], [ 1, 'act_as_conf', 'svc.conf', 'shopsvc', 1 ], 'describe: the config, its login, and that it signs in' );
    my $c = Odoo::Ops::Core::Doctor->new( ctx => $ctx )->_act_as_check;
    is( $c->{name}, 'act_as', 'the doctor reports act_as' );
    like( $c->{detail}, qr/svc\.conf.*signs in as shopsvc/, '... naming the config and the login' );
    unlike( $c->{detail}, qr/\Q$K{shopsvc}\E/, '... and never the credential' );
    my $bad = cfg( act_as_conf => spew( "$tmp/bad.conf", "url = https://odoo.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/bad.key\n" ) );
    spew( "$tmp/bad.key", "NOT-THE-KEY\n" );
    my $bc = Odoo::Ops::Core::Doctor->new( ctx => person( $bad, $fake, 'alice@x.example' ) )->_act_as_check;
    is( $bc->{status}, 'fail', 'a service credential that does not sign in is a fail' );
    unlike( $bc->{detail}, qr/NOT-THE-KEY/, '... and the key is not in the line' );
    my $none = cfg();
    delete $none->{act_as_conf};
    is( scalar( () = Odoo::Ops::Core::Doctor->new( ctx => person( $none, $fake, 'alice@x.example' ) )->_act_as_check ), 0, 'with none named the doctor says nothing' );
    my $other = cfg( act_as_conf => spew( "$tmp/other.conf", "url = https://elsewhere.example\ndb = d\nlogin = shopsvc\napi_key_file = $tmp/svc.key\n" ) );
    my $oc = caught { basket( person( $other, $fake, 'alice@x.example' ) )->run };
    is( code_of($oc), 'config/', 'an act_as_conf of another server is a config error' );
}

# ---- the daemon's act_as ---------------------------------------------------------------------------------------------
{
    my $fake = Odoo::Test::ActingFake::world();
    local $ENV{OOM_OPS_TEST_TRANSPORT} = 'Odoo::Test::ActingFake';
    my %cred;
    for my $l ( 'shopsvc', 'alice@x.example', 'ben@bramble.example' ) {
        ( my $label = $l ) =~ s/[@.].*//;
        spew( "$tmp/key-$label", "$K{$l}\n" );
        $cred{$label} = { path => "$tmp/key-$label", login => $l };
    }
    my $cfg = cfg();
    delete $cfg->{act_as_conf};
    mkdir $cfg->get('runs_dir');
    Odoo::Ops::Trail->reset;
    my $svc = Odoo::Ops::Service->new( config => $cfg, mode => 'daemon', credentials => \%cred, act_as => 'shopsvc', name => 'shop' );
    my $ask = sub ( $phase, $label, %x ) { Odoo::Ops::Trail->reset; $svc->handle( { v => 1, phase => $phase, op => 'acting.basket', credential => { label => $label }, id => 'r', actor => 'site', %x } ) };

    my $p = $ask->( 'run', 'alice' );
    ok( $p->{ok}, 'a daemon with act_as plans for the person (the credential label of the request)' ) or diag explain $p;
    is( $p->{result}{plan}{acts_for}{login}, 'alice@x.example', '... for that person' );
    is( $p->{result}{plan}{acts_for}{via}, 'shopsvc', '... applied via the act_as login' );
    my $run = $p->{result}{run_id};
    my $orders = scalar @{ $fake->all_ids('sale.order') };
    my $by_ben = $ask->( 'apply', 'ben', plan => $run );
    ok( !$by_ben->{ok}, 'another person\'s apply is refused' );
    is( "$by_ben->{error}{kind}/$by_ben->{error}{code}", 'refused/not-yours', '... not-yours' );
    my $by_svc = $ask->( 'apply', 'shopsvc', plan => $run );
    is( $by_svc->{error}{kind}, 'refused', 'the service credential cannot apply a person\'s plan' );
    is( $ask->( 'run', 'shopsvc' )->{error}{code}, 'no-person', 'and as a request it is no person' );
    is( scalar @{ $fake->all_ids('sale.order') }, $orders, 'nothing was written by either' );
    my $ok = $ask->( 'apply', 'alice', plan => $run );
    ok( $ok->{ok}, 'the person applies' ) or diag explain $ok;
    is( scalar @{ $fake->all_ids('sale.order') }, $orders + 1, '... and the order is made' );
    my $new = ( sort { $b <=> $a } @{ $fake->all_ids('sale.order') } )[0];
    is( $fake->record( 'sale.order', $new )->{create_uid}, 3, '... by the service credential' );
    my @l = grep { ( $_->{event} // '' ) =~ /\A(?:refused|command)\z/ } lines( audit_of($cfg) );
    ok( @l, 'the audit has the closing and refused lines of the requests' );
    my @acting = grep { $_->{acts_for} } @l;
    ok( ( grep { $_->{event} eq 'refused' && $_->{code} eq 'not-yours' && $_->{login} eq 'ben@bramble.example' } @acting ), 'the refusal line is the refused person\'s, marked acts_for' );
    ok( ( grep { $_->{event} eq 'command' && $_->{login} eq 'alice@x.example' && $_->{via} eq 'shopsvc' } @acting ), 'the command lines name the person and via' );

    # act_as must name a label the daemon holds
    my $conf = spew( "$tmp/oomd.conf", "url = https://odoo.example\ndb = d\nlogin = tester\napi_key_file = $tmp/svc.key\nact_as = nolabel\n" );
    require Odoo::Ops::Daemon;
    like( caught { Odoo::Ops::Daemon->load_config( 'shopcheck', $conf ) }, qr/act_as names 'nolabel'/, 'oomd refuses an act_as that names no credential it holds' );
    spew( $conf, "url = https://odoo.example\ndb = d\nlogin = tester\napi_key_file = $tmp/svc.key\ncredentials = shop:shopsvc:$tmp/key-shopsvc\nact_as = shop\n" );
    is( Odoo::Ops::Daemon->load_config( 'shopcheck', $conf )->{act_as}, 'shop', 'oomd takes an act_as that is one of its credentials' );
}

# ---- the credential is in nothing ----------------------------------------------------------------------------------------
{
    my @files = tree($tmp);
    my @hits;
    for my $f ( grep { $_ !~ m{/(?:svc|key-\w+|bad)\.(?:key|conf)\z|/key-} } @files ) {
        my $t = slurp($f);
        for my $name ( keys %K ) { push @hits, "$f holds the key of $name" if index( $t, $K{$name} ) >= 0 }
    }
    is_deeply( \@hits, [], 'no key is in any audit line, plan, journal or run file of these runs' ) or diag join "\n", @hits;
    is( scalar( grep { my $w = $_; grep { index( $w, $_ ) >= 0 } values %K } @warnings ), 0, 'nor in a warning' );
}

done_testing;
