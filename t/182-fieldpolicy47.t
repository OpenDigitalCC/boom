use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use MIME::Base64 ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Client;
use Odoo::FieldPolicy;
use Odoo::Test::FakeOdoo;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Core::Doctor;
use Odoo::Ops::Client::Daemon;
use Odoo::Ops::Daemon::Path;

# docs/specs/fieldpolicy-47.md offline: F-1 the policy file, F-2 the check in Odoo::Client, F-3 attachments and
# reports, F-4 the doctor lines, and the daemon client.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $n = 0;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub msg ($e) { ref $e && $e->can('message') ? $e->message : "$e" }
sub policy_file ( $text, $mode = 0600 ) {
    my $p = sprintf '%s/policy-%d.yaml', $tmp, ++$n;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $text;
    close $fh;
    chmod $mode, $p;
    return $p;
}
sub refused_with ( $e, $code ) { ref $e && $e->isa('Odoo::Error') && $e->kind eq 'refused' && ( $e->code // '' ) eq $code }

# ---- F-1: the file ------------------------------------------------------------------------------------------------
{
    my $ok = policy_file("deny:\n  res.partner: [email, ref]\n  \"*\": [password]\nreports: [hr_payroll.report_payslip]\n");
    my $p = Odoo::FieldPolicy->load($ok);
    is_deeply( $p->counts, { models => 2, fields => 3 }, 'two models, three field patterns' );
    is_deeply( [ $p->reports ], ['hr_payroll.report_payslip'], 'the report list' );
    ok( $p->is_denied( 'res.partner', 'email' ),    'exact field denied' );
    ok( $p->is_denied( 'res.partner', 'password' ), 'the * model list applies' );
    ok( $p->is_denied( 'hr.employee', 'password' ), 'the * model list applies to every model' );
    ok( !$p->is_denied( 'hr.employee', 'email' ),   'a model name is exact' );
    ok( !$p->is_denied( 'res.partner', 'id' ),      'id is never denied' );
    my $pre = Odoo::FieldPolicy->load( policy_file("deny:\n  hr.employee: [private_*]\n") );
    ok( $pre->is_denied( 'hr.employee', 'private_street' ), 'a trailing * is a prefix' );
    ok( !$pre->is_denied( 'hr.employee', 'my_private_street' ), 'a prefix is not a substring' );
    ok( Odoo::FieldPolicy->load( policy_file( "deny:\n  a.b: [c]\n", 0640 ) ), 'mode 0640 is accepted' );

    my $e = caught { Odoo::FieldPolicy->load( policy_file( "deny:\n  a.b: [c]\n", 0644 ) ) };
    ok( $e && $e->kind eq 'config' && msg($e) =~ m{policy-\d+\.yaml} && msg($e) =~ /0644/, 'a loose mode is a config error naming the file and the mode' );
    $e = caught { Odoo::FieldPolicy->load("$tmp/none.yaml") };
    ok( $e && $e->kind eq 'config', 'a missing file is a config error' );

    my %bad = (
        'not a map'           => "- a\n- b\n",
        'a scalar'            => "deny\n",
        'another key'         => "deny:\n  a.b: [c]\nallow:\n  a.b: [c]\n",
        'no deny'             => "reports: [x]\n",
        'deny not a map'      => "deny: [a]\n",
        'field list a string' => "deny:\n  a.b: c\n",
        'field not a string'  => "deny:\n  a.b: [[c]]\n",
        'field a map'         => "deny:\n  a.b: [{c: 1}]\n",
        'reports not a list'  => "deny:\n  a.b: [c]\nreports: x\n",
        'invalid yaml'        => "deny: [a\n  b: {\n",
    );
    for my $what ( sort keys %bad ) {
        my $f = policy_file( $bad{$what} );
        $e = caught { Odoo::FieldPolicy->load($f) };
        ok( $e && $e->kind eq 'config' && msg($e) =~ /\Q$f\E line \d+/, "$what: a config error naming the file and a line" ) or diag( $e ? msg($e) : 'no error' );
    }
    my $cfg = caught { Odoo::Ops::Config->new( url => 'u', db => 'd', login => 'l', field_policy => policy_file("- x\n") ) };
    ok( $cfg && $cfg->kind eq 'config', 'the config loads the file and a bad one stops it' );
}

# ---- the fake and a client ----------------------------------------------------------------------------------------
my $c  = sub { { type => 'char',    store => 1, string => 'C' } };
my $m2o = sub ($rel) { { type => 'many2one', store => 1, relation => $rel, string => 'M' } };
my %fields = (
    'res.partner' => { id => { type => 'integer', store => 1 }, name => $c->(), email => $c->(), ref => $c->(), password => $c->(),
        parent_id => $m2o->('res.partner'), user_id => $m2o->('res.users'), credit => { type => 'float', store => 1 }, display_name => { type => 'char', store => 0 } },
    'res.users' => { id => { type => 'integer', store => 1 }, login => $c->(), name => $c->(), partner_id => $m2o->('res.partner') },
    'hr.employee' => { id => { type => 'integer', store => 1 }, name => $c->(), ssnid => $c->(), private_street => $c->(), private_email => $c->(), address_id => $m2o->('res.partner') },
    'hr.payslip.line' => { id => { type => 'integer', store => 1 }, name => $c->(), amount => { type => 'float', store => 1 }, total => { type => 'float', store => 1 }, quantity => { type => 'float', store => 1 } },
    'ir.attachment' => { id => { type => 'integer', store => 1 }, name => $c->(), datas => { type => 'binary', store => 1 }, raw => { type => 'binary', store => 1 }, res_model => $c->(), res_id => { type => 'integer', store => 1 },
        type => $c->(), file_size => { type => 'integer', store => 1 }, checksum => $c->(), mimetype => $c->() },
    'ir.actions.report' => { id => { type => 'integer', store => 1 }, name => $c->(), report_name => $c->(), report_type => $c->(), model => $c->(), attachment => $c->(), print_report_name => $c->() },
    'ir.model.data' => { id => { type => 'integer', store => 1 }, module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer', store => 1 } },
);
my $bytes = "secret bytes\n";
sub fake () {
    my $f = Odoo::Test::FakeOdoo->new(
        fields  => \%fields,
        records => {
            'res.partner' => [ { id => 1, name => 'Ada', email => 'ada@example.test', ref => 'R1', password => 'x', credit => 5, parent_id => 0, user_id => 0 },
                               { id => 2, name => 'Bob', email => 'bob@example.test', ref => 'R2', password => 'y', credit => 7, parent_id => 1, user_id => 0 } ],
            'hr.employee' => [ { id => 1, name => 'E', ssnid => '123', private_street => 'S', private_email => 'e@x', address_id => 1 } ],
            'hr.payslip.line' => [ { id => 1, name => 'L', amount => 10, total => 11, quantity => 1 } ],
            'ir.attachment' => [ { id => 1, name => 'a.txt', datas => MIME::Base64::encode_base64( $bytes, '' ), res_model => 'res.partner', res_id => 1, type => 'binary', mimetype => 'text/plain' } ],
            'ir.actions.report' => [ { id => 1, name => 'Payslip', report_name => 'hr_payroll.report_payslip', report_type => 'qweb-pdf', model => 'hr.employee', attachment => 0, print_report_name => 0 } ],
        },
        methods => { 'res.partner.ping' => sub ( $fake, $ids, @a ) { 'pong' } },
    );
    return $f;
}
my $POL = policy_file( "deny:\n  res.partner: [email, ref]\n  hr.employee: [ssnid, private_*]\n  hr.payslip.line: [amount, total]\n  ir.attachment: [datas]\n  \"*\": [password]\nreports: [hr_payroll.report_payslip]\n" );
my $POL_NOSTAR = policy_file("deny:\n  res.partner: [email, ref]\n");
sub client_for ( $fake, $pol ) {
    return Odoo::Client->new( url => 'https://odoo.example', db => 'd', login => 'tester', api_key => 'k', transport => $fake, retries => [0],
        ( $pol ? ( field_policy => Odoo::FieldPolicy->load($pol) ) : () ) );
}
sub sent ($fake) { scalar @{ $fake->object_calls } }
sub refuses ( $label, $client, $fake, $model, $method, $args, $kw, $field, $hop = $model ) {
    my $before = sent($fake);
    my $e = caught { $client->execute_kw( $model, $method, $args, $kw // {} ) };
    my $ok = refused_with( $e, 'field-denied' ) && msg($e) =~ /\Q$hop\E/ && msg($e) =~ /\Q$field\E/ && msg($e) =~ /\Q$method\E/ && msg($e) =~ /policy-\d+\.yaml/;
    ok( $ok, "$label: refused field-denied naming model, field, method and file" ) or diag( $e ? msg($e) : 'no error' );
    # nothing but the fields_get metadata may have gone out: no read of the model, no write
    my @after = grep { $_->[6] ne 'fields_get' } @{ $fake->object_calls }[ $before .. $#{ $fake->object_calls } ];
    is( scalar @after, 0, "$label: nothing was sent" );
    unlike( msg($e), qr/ada\@example|R1|bob\@/, "$label: no value in the refusal" ) if $e;
}
sub passes ( $label, $client, $fake, $model, $method, $args, $kw ) {
    my $before = sent($fake);
    my $r = eval { $client->execute_kw( $model, $method, $args, $kw // {} ) };
    my $e = $@;
    ok( !refused_with( $e, 'field-denied' ), "$label: not refused by the policy" ) or diag( msg($e) );
    my @after = grep { $_->[5] eq $model && $_->[6] eq $method } @{ $fake->object_calls }[ $before .. $#{ $fake->object_calls } ];
    ok( scalar @after, "$label: the call reached the transport" );
    return wantarray ? ( $r, \@after ) : $r;
}

# ---- F-2: reads ---------------------------------------------------------------------------------------------------
{
    my $f = fake();
    my $o = client_for( $f, $POL );
    refuses( 'read names email',          $o, $f, 'res.partner', 'read',        [ [1] ], { fields => [qw(name email)] }, 'email' );
    refuses( 'read positional field',     $o, $f, 'res.partner', 'read',        [ [1], ['ref'] ], {}, 'ref' );
    refuses( 'search_read names ref',     $o, $f, 'res.partner', 'search_read', [ [] ], { fields => ['ref'] }, 'ref' );
    refuses( 'read of a * field',         $o, $f, 'res.partner', 'read',        [ [1] ], { fields => ['password'] }, 'password' );
    refuses( 'prefix pattern',            $o, $f, 'hr.employee', 'read',        [ [1] ], { fields => ['private_street'] }, 'private_street' );
    refuses( 'web_read specification',    $o, $f, 'res.partner', 'web_read',    [ [1] ], { specification => { name => {}, email => {} } }, 'email' );
    refuses( 'web_read nested',           $o, $f, 'res.partner', 'web_read',    [ [1] ], { specification => { name => {}, parent_id => { fields => { ref => {} } } } }, 'ref' );
    refuses( 'web_search_read',           $o, $f, 'hr.employee', 'web_search_read', [], { domain => [], specification => { ssnid => {} } }, 'ssnid' );

    my $rows = passes( 'read of name', $o, $f, 'res.partner', 'read', [ [1] ], { fields => ['name'] } );
    is( $rows->[0]{name}, 'Ada', 'an allowed read returns its values' );
    passes( 'web_read allowed', $o, $f, 'res.partner', 'web_read', [ [1] ], { specification => { name => {}, parent_id => { fields => { name => {} } } } } );

    # no field list: Odoo is never asked for all fields
    my $fl = Odoo::Test::FakeOdoo->new( fields => \%fields, records => { 'res.partner' => [ { id => 1, name => 'Ada', email => 'e', ref => 'r', password => 'p', credit => 1 } ] }, require_fields => 1 );
    my $oc = client_for( $fl, $POL );
    my $r  = $oc->execute_kw( 'res.partner', 'read', [ [1] ], {} );
    ok( !exists $r->[0]{email} && !exists $r->[0]{ref} && !exists $r->[0]{password}, 'read with no fields: no denied key comes back' );
    ok( exists $r->[0]{name} && exists $r->[0]{credit}, 'read with no fields: the other fields do' );
    $r = $oc->execute_kw( 'res.partner', 'search_read', [ [] ], { fields => [] } );
    ok( !exists $r->[0]{email}, 'search_read with an empty list is filled in the same way' );
    $r = $oc->execute_kw( 'res.partner', 'search_read', [ [] ] );
    ok( !exists $r->[0]{ref}, 'search_read with no list is filled in' );
    is_deeply( $fl->fieldless, [], 'the fake never saw a read with no field list' );
    my @sr = grep { $_->[5] eq 'res.partner' && $_->[6] eq 'search_read' } @{ $fl->object_calls };
    ok( !( grep { $_ eq 'email' || $_ eq 'ref' || $_ eq 'password' } @{ $sr[0][8]{fields} } ), 'the substituted list holds no denied field' );
    # web_read with no specification
    my $wr = eval { $oc->execute_kw( 'res.partner', 'web_read', [ [1] ], {} ) };
    my ($wc) = grep { $_->[6] eq 'web_read' } @{ $fl->object_calls };
    ok( $wc && !exists $wc->[8]{specification}{email} && exists $wc->[8]{specification}{name}, 'web_read with no specification gets the allowed fields' );
    # a policy that denies every field still never asks for all
    my $all = client_for( $fl, policy_file("deny:\n  res.partner: ['*']\n") );
    $r = $all->execute_kw( 'res.partner', 'read', [ [1] ], {} );
    is_deeply( [ sort keys %{ $r->[0] } ], ['id'], 'a policy denying every field leaves id, not "all fields"' );
    is_deeply( [ $oc->denied_fields('res.partner') ], [qw(email password ref)], 'denied_fields lists the names' );
    is_deeply( [ client_for( $fl, undef )->denied_fields('res.partner') ], [], 'denied_fields is empty with no policy' );
}

# ---- domains ------------------------------------------------------------------------------------------------------
{
    my $f = fake();
    my $o = client_for( $f, $POL );
    refuses( 'search leaf',             $o, $f, 'res.partner', 'search',       [ [ [ 'email', '=', 'a@b' ] ] ], {}, 'email' );
    refuses( 'search_count with | and !', $o, $f, 'res.partner', 'search_count', [ [ '|', [ 'name', '=', 'x' ], '!', [ 'ref', 'ilike', 'x' ] ] ], {}, 'ref' );
    refuses( 'search_read domain',      $o, $f, 'res.partner', 'search_read',  [ [ [ 'email', '!=', 0 ] ], ['name'] ], {}, 'email' );
    refuses( 'read_group domain',       $o, $f, 'res.partner', 'read_group',   [ [ [ 'ref', '=', 'x' ] ], ['credit'], ['name'] ], {}, 'ref' );
    refuses( 'formatted_read_group domain', $o, $f, 'res.partner', 'formatted_read_group', [ [ [ 'email', '=', 'x' ] ], ['name'], ['__count'] ], {}, 'email' );
    refuses( 'domain keyword of any call', $o, $f, 'res.partner', 'unlink_all', [], { domain => [ [ 'email', '=', 'x' ] ] }, 'email' );
    refuses( 'dotted through a many2one', $o, $f, 'res.partner', 'search', [ [ [ 'parent_id.email', '=', 'x' ] ] ], {}, 'email' );
    refuses( 'dotted across two models', $o, $f, 'res.partner', 'search', [ [ [ 'user_id.partner_id.ref', '=', 'x' ] ] ], {}, 'ref' );
    refuses( 'dotted from another model', $o, $f, 'hr.employee', 'search', [ [ [ 'address_id.email', '=', 'x' ] ] ], {}, 'email', 'res.partner' );
    refuses( 'dotted hop on a denied field', $o, $f, 'hr.employee', 'search', [ [ [ 'private_street.x', '=', 'x' ] ] ], {}, 'private_street' );
    refuses( 'any sub-domain', $o, $f, 'hr.employee', 'search', [ [ [ 'address_id', 'any', [ [ 'email', '=', 'x' ] ] ] ] ], {}, 'email', 'res.partner' );
    refuses( 'order by a denied field', $o, $f, 'res.partner', 'search_read', [ [], ['name'] ], { order => 'email desc' }, 'email' );

    passes( 'leaf on id',            $o, $f, 'res.partner', 'search', [ [ [ 'id', 'in', [ 1, 2 ] ] ] ], {} );
    passes( 'dotted to an allowed field', $o, $f, 'res.partner', 'search', [ [ [ 'parent_id.name', '=', 'Ada' ] ] ], {} );
    passes( 'domain with | on allowed fields', $o, $f, 'res.partner', 'search_count', [ [ '|', [ 'name', '=', 'Ada' ], [ 'credit', '>', 1 ] ] ], {} );
    passes( 'dotted id', $o, $f, 'res.partner', 'search', [ [ [ 'parent_id.id', '=', 1 ] ] ], {} );
}

# ---- grouping, export ---------------------------------------------------------------------------------------------
{
    my $f = fake();
    my $o = client_for( $f, $POL );
    refuses( 'groupby a denied field',   $o, $f, 'res.partner',     'read_group', [ [], ['credit'], ['email'] ], { lazy => 0 }, 'email' );
    refuses( 'groupby with granularity', $o, $f, 'hr.payslip.line', 'read_group', [ [], ['quantity'], ['total:month'] ], {}, 'total' );
    refuses( 'aggregate a denied field', $o, $f, 'hr.payslip.line', 'read_group', [ [], ['amount:sum'], ['name'] ], {}, 'amount' );
    refuses( 'aggregate with an alias',  $o, $f, 'hr.payslip.line', 'read_group', [ [], ['x:sum(total)'], ['name'] ], {}, 'total' );
    refuses( 'formatted groupby',        $o, $f, 'res.partner',     'formatted_read_group', [ [], ['ref'], ['__count'] ], {}, 'ref' );
    refuses( 'formatted aggregate',      $o, $f, 'hr.payslip.line', 'formatted_read_group', [ [], ['name'], ['amount:sum'] ], {}, 'amount' );
    refuses( 'groupby keyword',          $o, $f, 'res.partner',     'read_group', [ [], ['credit'] ], { groupby => ['email'] }, 'email' );
    refuses( 'export_data on a model with denied fields', $o, $f, 'res.partner', 'export_data', [ [1], ['name'] ], {}, 'email' );

    passes( 'group by an allowed field', $o, $f, 'hr.payslip.line', 'read_group', [ [], ['quantity:sum'], ['name'] ], {} );

    # read_group with no aggregate list would sum every numeric field: only the allowed ones are named
    my $g = client_for( $f, $POL );
    eval { $g->execute_kw( 'hr.payslip.line', 'read_group', [ [], [], ['name'] ], {} ) };
    my ($rg) = grep { $_->[6] eq 'read_group' } reverse @{ $f->object_calls };
    ok( $rg && !grep( { /^(?:amount|total)\z/ } @{ $rg->[7][1] } ) && grep( { $_ eq 'quantity' } @{ $rg->[7][1] } ), 'read_group with no list names only the numeric fields that are allowed' );

    my $ns = client_for( fake(), $POL_NOSTAR );
    my $f2 = $ns->transport;
    passes( 'export_data on a model with none denied', $ns, $f2, 'res.currency', 'export_data', [ [1], ['name'] ], {} );
    passes( 'name_search is allowed', $o, $f, 'res.partner', 'name_search', [ 'Ada' ], {} );
}

# ---- search_fetch, fetch and onchange (Odoo 17+) ------------------------------------------------------------------
{
    my $f = fake();
    my $o = client_for( $f, $POL );
    refuses( 'search_fetch names email', $o, $f, 'res.partner', 'search_fetch', [ [], ['name', 'email'] ], {}, 'email' );
    refuses( 'search_fetch field_names keyword', $o, $f, 'res.partner', 'search_fetch', [ [] ], { field_names => ['ref'] }, 'ref' );
    refuses( 'search_fetch domain', $o, $f, 'res.partner', 'search_fetch', [ [ [ 'email', '=', 'x' ] ], ['name'] ], {}, 'email' );
    refuses( 'fetch names ref', $o, $f, 'res.partner', 'fetch', [ [1], ['ref'] ], {}, 'ref' );
    refuses( 'fetch field_names keyword', $o, $f, 'res.partner', 'fetch', [ [1] ], { field_names => ['email'] }, 'email' );
    refuses( 'onchange on a model with denied fields', $o, $f, 'res.partner', 'onchange', [ [1], {}, ['name'], { name => '1' } ], {}, 'email' );
    passes( 'search_fetch allowed', $o, $f, 'res.partner', 'search_fetch', [ [ [ 'name', '=', 'Ada' ] ], ['name'] ], {} );
    passes( 'fetch allowed', $o, $f, 'res.partner', 'fetch', [ [1], ['name'] ], {} );
    # the * list gives every model a denied field, so onchange passes only under a policy with none for the model
    my $ns = client_for( fake(), $POL_NOSTAR );
    passes( 'onchange on a model with none denied', $ns, $ns->transport, 'res.currency', 'onchange', [ [1], {}, ['name'], {} ], {} );
    # no list: filled in with allowed names under the right keyword
    my ($r1) = grep { $_->[6] eq 'search_fetch' } do { eval { $o->execute_kw( 'res.partner', 'search_fetch', [ [] ], {} ) }; reverse @{ $f->object_calls } };
    ok( $r1 && !grep( { /^(?:email|ref|password)\z/ } @{ $r1->[8]{field_names} // [] } ) && grep( { $_ eq 'name' } @{ $r1->[8]{field_names} // [] } ), 'search_fetch with no list gets the allowed field_names' );
    my ($r2) = grep { $_->[6] eq 'fetch' } do { eval { $o->execute_kw( 'res.partner', 'fetch', [ [1] ], {} ) }; reverse @{ $f->object_calls } };
    ok( $r2 && ref $r2->[8]{field_names} eq 'ARRAY' && !grep( { /^(?:email|ref)\z/ } @{ $r2->[8]{field_names} } ), 'fetch with no list gets the allowed field_names' );
}

# ---- writes -------------------------------------------------------------------------------------------------------
{
    my $f = fake();
    my $o = client_for( $f, $POL );
    refuses( 'create',                 $o, $f, 'res.partner', 'create', [ { name => 'N', email => 'n@x' } ], {}, 'email' );
    refuses( 'create of several',      $o, $f, 'res.partner', 'create', [ [ { name => 'N' }, { ref => 'x' } ] ], {}, 'ref' );
    refuses( 'write',                  $o, $f, 'res.partner', 'write',  [ [1], { ref => 'x' } ], {}, 'ref' );
    refuses( 'write of a * field',     $o, $f, 'res.partner', 'write',  [ [1], { password => 'x' } ], {}, 'password' );
    passes( 'write of an allowed field', $o, $f, 'res.partner', 'write', [ [1], { name => 'Ada L' } ], {} );
    passes( 'create of an allowed field', $o, $f, 'res.partner', 'create', [ { name => 'New' } ], {} );

    # the other methods pass: OOM cannot know what they return
    my ( $r ) = passes( 'an arbitrary method', $o, $f, 'res.partner', 'ping', [ [1] ], {} );
    is( $r, 'pong', 'an arbitrary method returns what Odoo does' );
    passes( 'fields_get is metadata', $o, $f, 'res.partner', 'fields_get', [], { attributes => ['type'] } );
}

# ---- through operations: plan time, attachments, reports ----------------------------------------------------------
sub ctx_for ( $fake, %conf ) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", allow_writes => 1, %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0], now => sub { 1_800_000_000 } );
}
my $reg = Odoo::Ops::Registry->new;
sub run_op ( $ctx, $op, %p ) { $reg->class_for($op)->new( ctx => $ctx, params => \%p )->run }
{
    my $f   = fake();
    my $ctx = ctx_for( $f, field_policy => $POL );
    is( ref $ctx->client->field_policy, 'Odoo::FieldPolicy', 'the context hands the config policy to its client' );

    my $e = caught { run_op( $ctx, 'core.set', model => 'res.partner', id => 1, 'set.ref' => 'NEW' ) };
    ok( refused_with( $e, 'field-denied' ), 'core.set of a denied field is refused at plan time' ) or diag( $e ? msg($e) : 'no error' );
    $e = caught { run_op( $ctx, 'core.make', model => 'res.partner', 'set.name' => 'Zed', 'set.email' => 'z@x' ) };
    ok( refused_with( $e, 'field-denied' ), 'core.make of a denied field is refused at plan time' ) or diag( $e ? msg($e) : 'no error' );
    my $plan = eval { run_op( $ctx, 'core.set', model => 'res.partner', id => 1, 'set.name' => 'Ada Lovelace' ) };
    ok( $plan, 'core.set of an allowed field still plans' ) or diag( msg($@) );
    my $rep = eval { run_op( $ctx, 'core.read', model => 'res.partner', ids => '1,2' ) };
    ok( $rep, 'core.read with no fields runs' ) or diag( msg($@) );
    my $json = JSON::PP->new->canonical->encode($rep);
    unlike( $json, qr/ada\@example|bob\@example|"ref"|\bR1\b/, 'core.read with no fields holds no denied value' );
    $e = caught { run_op( $ctx, 'core.read', model => 'res.partner', ids => '1', fields => 'name,email' ) };
    ok( refused_with( $e, 'field-denied' ), 'core.read naming a denied field is refused' ) or diag( $e ? msg($e) : 'no error' );

    # core.fetch with datas denied
    $e = caught { run_op( $ctx, 'core.fetch', attachment => 1, dir => "$tmp/out1" ) };
    ok( refused_with( $e, 'field-denied' ) && msg($e) =~ /datas/, 'core.fetch with datas denied is refused' ) or diag( $e ? msg($e) : 'no error' );
    ok( !-e "$tmp/out1/a.txt", 'core.fetch wrote no file' );
    # raw and datas are the same bytes: denying raw alone denies the read of datas
    my $rawctx = ctx_for( $f, field_policy => policy_file("deny:\n  ir.attachment: [raw]\n") );
    $e = caught { run_op( $rawctx, 'core.fetch', attachment => 1, dir => "$tmp/out2" ) };
    ok( refused_with( $e, 'field-denied' ), 'core.fetch with only raw denied is refused as well' ) or diag( $e ? msg($e) : 'no error' );
    my $open = ctx_for( $f, field_policy => $POL_NOSTAR );
    my $fr = eval { run_op( $open, 'core.fetch', attachment => 1, dir => "$tmp/out3" ) };
    ok( $fr && -e "$tmp/out3/a.txt", 'core.fetch under a policy that does not name datas still fetches' ) or diag( msg($@) );

    # core.report with a denied report
    $e = caught { run_op( $ctx, 'core.report', report => 'hr_payroll.report_payslip', model => 'hr.employee', record => 1, source => 'attachment', dir => "$tmp/out4" ) };
    ok( refused_with( $e, 'report-denied' ) && msg($e) =~ /report_payslip/ && msg($e) =~ /policy-\d+\.yaml/, 'core.report of a named report is refused, naming the report and the file' ) or diag( $e ? msg($e) : 'no error' );
    $e = caught { run_op( $open, 'core.report', report => 'hr_payroll.report_payslip', model => 'hr.employee', record => 1, source => 'attachment', dir => "$tmp/out5" ) };
    ok( !refused_with( $e, 'report-denied' ), 'the same report is not refused under a policy that does not name it' );
}

# ---- no policy: as before -----------------------------------------------------------------------------------------
{
    my $f   = fake();
    my $ctx = ctx_for($f);
    my $plain = client_for( $f, undef );
    ok( !$ctx->client->field_policy, 'a config without the key has no policy' );
    my $r = $plain->execute_kw( 'res.partner', 'read', [ [1] ], {} );
    ok( exists $r->[0]{email}, 'a read with no fields returns everything, as before' );
    is_deeply( $f->fieldless, ['res.partner.read'], 'and asks Odoo with no list, as before' );
    ok( eval { $plain->execute_kw( 'res.partner', 'write', [ [1], { ref => 'x' } ], {} ); 1 }, 'a write of any field passes' );
    my @c = Odoo::Ops::Core::Doctor->_static_checks( $ctx->config );
    ok( !( grep { $_->{name} eq 'config.field_policy' } @c ), 'doctor reports no config.field_policy line' );
}

# ---- the doctor ---------------------------------------------------------------------------------------------------
{
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', allow_writes => 1, field_policy => $POL, actor => 'alice' );
    my @c   = Odoo::Ops::Core::Doctor->_static_checks($cfg);
    my ($fp) = grep { $_->{name} eq 'config.field_policy' } @c;
    is( $fp->{status}, 'ok', 'config.field_policy is ok' );
    like( $fp->{detail}, qr/5 model\(s\), 8 field pattern\(s\)/, 'it counts models and field patterns' ) or diag $fp->{detail};
    like( $fp->{detail}, qr/hr_payroll\.report_payslip/, 'and names the refused report' );
    my ($po) = grep { $_->{name} eq 'posture' } @c;
    is( $po->{status}, 'info', 'posture is an info line' );
    like( $po->{detail}, qr/writes allowed/, 'posture: writes' );
    like( $po->{detail}, qr/core \d+/, 'posture: write operations by namespace' );
    like( $po->{detail}, qr/field policy: \S*policy-\d+\.yaml \(5 model\(s\), 8 field pattern\(s\)\)/, 'posture: the policy' ) or diag $po->{detail};
    like( $po->{detail}, qr/TLS verified/, 'posture: TLS' );
    like( $po->{detail}, qr/transport jsonrpc/, 'posture: transport' );
    unlike( $po->{detail}, qr/api_key|password_file/, 'posture names no credential' );
    my $none = Odoo::Ops::Config->new( url => 'http://localhost:8069', db => 'd', login => 'tester', ssl_verify => 0 );
    ($po) = grep { $_->{name} eq 'posture' } Odoo::Ops::Core::Doctor->_static_checks($none);
    like( $po->{detail}, qr/writes not allowed.*field policy: none.*no TLS \(http\)/, 'posture without writes, policy or TLS' ) or diag $po->{detail};

    # a bad policy file is a failed config.field_policy, and nothing connects
    my $bad = policy_file("- x\n");
    my $conf = "$tmp/bad.conf";
    open my $fh, '>', $conf or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = t\nfield_policy = $bad\n";
    close $fh;
    my $rep = Odoo::Ops::Core::Doctor->examine($conf);
    my ($bc) = grep { $_->{name} eq 'config.field_policy' } @{ $rep->{checks} };
    is( $bc->{status}, 'fail', 'doctor: a malformed policy is a failed config.field_policy' );
    like( $bc->{detail}, qr/\Q$bad\E line \d+/, 'naming the file and the line' );
}

# ---- the daemon client --------------------------------------------------------------------------------------------
{
    my $conf = "$tmp/d.conf";
    open my $fh, '>', $conf or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = t\nfield_policy = $POL\n";
    close $fh;
    my @asked;
    my $held;
    no warnings 'redefine';
    local *Odoo::Ops::Daemon::Path::health = sub ( $class, %o ) { return { name => 'x', field_policy => $held } };
    local *Odoo::Ops::Daemon::Path::ask = sub ( $class, $sock, $req, %o ) { push @asked, $req; return { ok => JSON::PP::true, result => { report => {}, via => 'x' } } };
    my $dc = Odoo::Ops::Client::Daemon->new( name => 'x', config => $conf, fallback => 1 );

    $held = undef;
    my $e = caught { $dc->run( 'core.read', { model => 'res.partner' } ) };
    ok( refused_with( $e, 'policy-mismatch' ) && msg($e) =~ /\Q$POL\E/, 'a daemon that holds no policy is refused when the client names one' ) or diag( $e ? msg($e) : 'no error' );
    is( scalar @asked, 0, 'nothing was sent to it' );

    $dc = Odoo::Ops::Client::Daemon->new( name => 'x', config => $conf, fallback => 1 );
    $held = $POL_NOSTAR;
    $e = caught { $dc->run( 'core.read', { model => 'res.partner' } ) };
    ok( refused_with( $e, 'policy-mismatch' ), 'a daemon under another policy is refused' );

    $dc = Odoo::Ops::Client::Daemon->new( name => 'x', config => $conf, fallback => 1 );
    $held = $POL;
    $e = caught { $dc->run( 'core.read', { model => 'res.partner' } ) };
    ok( !$e && scalar @asked == 1, 'a daemon under the same policy is asked' ) or diag( $e ? msg($e) : 'no error' );

    # a client with no policy sends as before
    my $plain = "$tmp/p.conf";
    open $fh, '>', $plain or die;
    print {$fh} "url = https://odoo.example\ndb = d\nlogin = t\n";
    close $fh;
    $held = undef;
    my $pc = Odoo::Ops::Client::Daemon->new( name => 'x', config => $plain, fallback => 1 );
    $e = caught { $pc->run( 'core.read', { model => 'res.partner' } ) };
    ok( !$e && scalar @asked == 2, 'a client whose config has no policy is not held back' );

    # the daemon down: the in-process fallback runs under the policy
    local *Odoo::Ops::Daemon::Path::health = sub ( $class, %o ) { die Odoo::Error->new( kind => 'transport', message => 'down' ) };
    my $f = fake();
    my $fb = Odoo::Ops::Client::Daemon->new( name => 'x', config => $conf, fallback => 1 );
    my $local = $fb->_local;
    ok( $local, 'the fallback service is made from the same config' );
    is( ref $local->{config}->field_policy, 'Odoo::FieldPolicy', 'and carries the policy' ) if $local->{config};
}

done_testing;
