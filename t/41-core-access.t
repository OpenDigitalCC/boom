use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Core::Access;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Test::FakeOdoo;

# core.access on a strict fake that has res.groups, ir.model.access, ir.rule,
# ir.model.data, ir.model, the category (16, 18) or the privilege (19): every
# bucket, the removal of a row the file dropped, holds, a quiet re-run, and a
# revert that puts a removed row back.

my $tmp = tempdir( CLEANUP => 1 );
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }

my $c = sub { { type => 'char', store => 1 } };
my $b = sub { { type => 'boolean' } };
sub m2o ($rel) { { type => 'many2one', relation => $rel } }
sub m2m ($rel) { { type => 'many2many', relation => $rel } }

sub make_fake ($series, %opt) {
    my %fields = (
        'res.groups' => { name => $c->(), implied_ids => m2m('res.groups'),
            ( $series >= 19 ? ( privilege_id => m2o('res.groups.privilege') ) : ( category_id => m2o('ir.module.category') ) ) },
        'ir.module.category' => { name => $c->() },
        ( $series >= 19 ? ( 'res.groups.privilege' => { name => $c->(), category_id => m2o('ir.module.category') } ) : () ),
        'ir.model'        => { model => $c->(), name => $c->() },
        'ir.model.data'   => { module => $c->(), name => $c->(), model => $c->(), res_id => { type => 'integer' }, noupdate => $b->() },
        'ir.model.access' => { name => $c->(), model_id => m2o('ir.model'), group_id => m2o('res.groups'), active => $b->(),
            map { ( "perm_$_" => $b->() ) } qw(read create write unlink) },
        'ir.rule' => { name => $c->(), model_id => m2o('ir.model'), domain_force => $c->(), groups => m2m('res.groups'), active => $b->(),
            map { ( "perm_$_" => $b->() ) } qw(read create write unlink) },
        'sale.order'      => { name => $c->(), state => $c->(), create_uid => m2o('res.users'), partner_id => m2o('res.partner'),
            order_line => { type => 'one2many', relation => 'sale.order.line', relation_field => 'order_id' } },
        'sale.order.line' => { name => $c->(), order_id => m2o('sale.order') },
        'res.partner'     => { name => $c->() },
        'product.product' => { name => $c->() },
        'res.users'       => { login => $c->() },
    );
    my $f = Odoo::Test::FakeOdoo->new(
        series  => $series,
        fields  => \%fields,
        secrets => { tester => 'k' },
        records => {
            'res.groups'    => [ { id => 10, name => 'Internal User' }, { id => 12, name => 'Portal' } ],
            'ir.model'      => [ map { +{ id => $_->[0], model => $_->[1], name => $_->[1] } }
                [ 1, 'product.product' ], [ 2, 'product.template' ], [ 3, 'sale.order' ], [ 4, 'sale.order.line' ], [ 5, 'res.partner' ] ],
            'res.users'     => [ { id => 2, login => 'tester' } ],
            'ir.model.data' => [
                { module => 'base', name => 'group_user',   model => 'res.groups', res_id => 10 },
                { module => 'base', name => 'group_portal', model => 'res.groups', res_id => 12 },
            ],
        },
    );
    $f->{keys}{tester}{k} = 1;
    $f->{methods}{q(ir.module.category.check_access_rights)} = sub { $opt{deny_category} ? 0 : 1 };
    # Odoo refuses an invalid domain when the rule is written (checked by the same routine the plan uses here)
    my $check = sub ($fk, $vals) {
        return if !defined $vals->{domain_force};
        die "fake: Invalid domain: unreadable\n" if $vals->{domain_force} !~ /\A\[.*\]\z/s;
    };
    $f->{methods}{'ir.rule.create'} = sub ( $fk, $args, $kw ) { $check->( $fk, $args->[0] ); $fk->_create( 'ir.rule', $args->[0] ) };
    $f->{methods}{'ir.rule.write'}  = sub ( $fk, $args, $kw ) {
        $check->( $fk, $args->[1] );
        $fk->_assign( 'ir.rule', $fk->record( 'ir.rule', $_ ), $args->[1] ) for @{ $args->[0] };
        return 1;
    };
    # a deleted record takes its xml id with it, as Odoo does
    for my $m ( 'res.groups', 'ir.model.access', 'ir.rule', 'ir.module.category', 'res.groups.privilege' ) {
        next if !$fields{$m};
        $f->{methods}{"$m.unlink"} = sub ( $fk, $args, $kw ) {
            for my $id ( @{ $args->[0] } ) {
                delete $fk->{data}{$m}{$id};
                for my $d ( values %{ $fk->{data}{'ir.model.data'} // {} } ) {
                    delete $fk->{data}{'ir.model.data'}{ $d->{id} } if $d->{model} eq $m && $d->{res_id} == $id;
                }
            }
            return 1;
        };
    }
    return $f;
}

sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, %params) { $reg->class_for('core.access')->new( ctx => ctx_for($fake), params => \%params )->run }
sub apply ($fake, $plan) { Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => tempdir( DIR => $tmp ) ) }
sub revert ($fake, $journal) { Odoo::Ops::Runner->revert_plan( ctx_for($fake), $journal ) }
sub rows ($fake, $model) { [ map { $fake->record( $model, $_ ) } @{ $fake->all_ids($model) } ] }
sub by_name ($fake, $model, $name) { ( grep { ( $_->{name} // '' ) eq $name } @{ rows( $fake, $model ) } )[0] }
sub imd ($fake, $name) { ( grep { $_->{module} eq '__oom__' && $_->{name} eq $name } @{ rows( $fake, 'ir.model.data' ) } )[0] }
sub counted ($plan) { scalar grep { !$_->{support} } @{ $plan->changes } }

my $role_yaml = <<'YAML';
role: lazysite-connection
name: lazysite connection
implied: [base.group_user]
access:
  - { model: product.product, read: true }
  - { model: sale.order, read: true, create: true, write: true }
  - { model: sale.order.line, read: true, create: true, write: true, unlink: true }
  - { model: res.partner, read: true }
rules:
  - label: own-draft-quotations
    model: sale.order
    domain: "[('create_uid', '=', user.id), ('state', 'in', ['draft', 'sent'])]"
    read: true
    write: true
    create: true
    unlink: false
  - label: own-quotation-lines
    model: sale.order.line
    domain: "[('order_id.create_uid', '=', user.id)]"
YAML
spew( "$tmp/role.yaml", $role_yaml );

ok( $reg->class_for('core.access'), 'core.access is registered' );

# --- the role file ---------------------------------------------------------------------------------
{
    my $r = Odoo::Ops::Core::Access->load_roles( file => "$tmp/role.yaml" )->[0];
    is( $r->{role}, 'lazysite-connection', 'role id' );
    is_deeply( $r->{access}[1], { model => 'sale.order', read => 1, create => 1, write => 1, unlink => 0 }, 'access flags default to refused' );
    is_deeply( [ @{ $r->{rules}[1] }{qw(read create write unlink)} ], [ 1, 1, 1, 1 ], 'rule flags default to applying' );
    is( Odoo::Ops::Core::Access->role_xmlid('lazysite-connection'), '__oom__.role_lazysite_connection', 'the xml id of the group' );

    my $bad = sub ($why, $mut) {
        my $y = YAML::PP->new( schema => ['Core'] )->load_string($role_yaml);
        $mut->($y);
        my $e = caught { Odoo::Ops::Core::Access->parse_role( $y, 'x.yaml' ) };
        ok( ref $e && $e->kind eq 'config', "refused: $why" ) or diag $e;
        return "$e";
    };
    like( $bad->( 'no role', sub { delete $_[0]{role} } ), qr/role is required/, 'names role' );
    like( $bad->( 'a stray key', sub { $_[0]{acces} = [] } ), qr/unknown key\(s\) acces/, 'names the key' );
    like( $bad->( 'a model twice', sub { push @{ $_[0]{access} }, { model => 'res.partner', read => 1 } } ), qr/access res\.partner appears twice/, 'twice' );
    like( $bad->( 'a flag', sub { $_[0]{access}[0]{read} = 'maybe' } ), qr/product\.product: read is true or false/, 'flag' );
    like( $bad->( 'an implied that is not an xml id', sub { $_[0]{implied} = ['group_user'] } ), qr/not an xml id/, 'implied' );
    like( $bad->( 'a rule without a domain', sub { delete $_[0]{rules}[0]{domain} } ), qr/rule own-draft-quotations: domain is required/, 'domain' );
    like( $bad->( 'a bad role id', sub { $_[0]{role} = 'a b' } ), qr/must be letters/, 'role id shape' );

    spew( "$tmp/dup.yaml", $role_yaml );
    my $e = caught { Odoo::Ops::Core::Access->load_roles( paths => [ "$tmp/role.yaml", "$tmp/dup.yaml" ] ) };
    like( "$e", qr/role 'lazysite-connection' appears twice in this run/, 'two roles with one id are refused by name' );
    spew( "$tmp/other.yaml", $role_yaml =~ s/lazysite-connection/lazysite_connection/r );
    $e = caught { Odoo::Ops::Core::Access->load_roles( paths => [ "$tmp/role.yaml", "$tmp/other.yaml" ] ) };
    like( "$e", qr/map to the xml id __oom__\.role_lazysite_connection/, 'two ids that map to one xml id are refused' );
    like( "" . caught { Odoo::Ops::Core::Access->load_roles( file => "$tmp/none.yaml" ) }, qr/does not exist/, 'a missing file' );
    mkdir "$tmp/emptyd";
    like( "" . caught { Odoo::Ops::Core::Access->load_roles( dir => "$tmp/emptyd" ) }, qr/holds no \*\.yaml/, 'an empty directory' );
}

# --- the domain check ---------------------------------------------------------------------------------
{
    my $fake = make_fake(16);
    my $op = $reg->class_for('core.access')->new( ctx => ctx_for($fake), params => { file => "$tmp/role.yaml" } );
    my $check = sub ($d) { $op->domain_problem( $d, 'sale.order' ) };
    is( $check->("[('create_uid', '=', user.id)]"), undef, 'a plain domain' );
    is( $check->("[('partner_id.name', 'ilike', 'x'), '|', ('state', '=', 'draft'), ('state', '=', 'sent')]"), undef, 'a path through a relation, operators' );
    is( $check->("[('state', 'in', ['draft', 'sent']), ('create_uid', '=', user.id)]"), undef, 'a list of strings in a leaf' );
    like( $check->("[('create_uid', '=', "), qr/never closed/, 'unclosed' );
    like( $check->("('create_uid', '=', 1)"), qr/list or tuple/, 'not a list' );
    like( $check->("[('no_such', '=', 1)]"), qr/Invalid field sale\.order\.no_such/, 'unknown field' );
    like( $check->("[('partner_id.nope', '=', 1)]"), qr/Invalid field res\.partner\.nope/, 'unknown field beyond a relation' );
    like( $check->("[('state', '=', foo.id)]"), qr/name 'foo' is not defined/, 'unknown name' );
    like( $check->("[('state', 'equals', 'x')]"), qr/Invalid operator 'equals'/, 'unknown operator' );
    like( $check->("[('state', '=', 'x)]"), qr/never closed/, 'unclosed string' );
}

# --- series: create, quiet re-run, change, remove, revert ------------------------------------------------------
for my $series ( 16, 18, 19 ) {
    subtest "series $series" => sub {
        my $fake = make_fake($series);
        my $plan = run_op( $fake, file => "$tmp/role.yaml" );
        is_deeply( $plan->buckets->{$_} // 0, { 'role-create' => 1, 'access-create' => 4, 'rule-create' => 2 }->{$_}, "plan: $_" )
            for qw(role-create access-create rule-create);
        is( counted($plan), 7, 'the buckets sum to the group, the access rows and the rules the file names' );
        ok( !$plan->buckets->{'access-remove'}, 'nothing to remove yet' );
        is( scalar( grep { $_->{bucket} eq 'support-create' } @{ $plan->changes } ), $series >= 19 ? 2 : 1, $series >= 19 ? 'the category and the privilege are made once' : 'the category is made once' );
        ok( !scalar( @{ rows( $fake, 'res.groups' ) } > 2 ), 'planning wrote nothing' );

        my $r = apply( $fake, $plan );
        ok( $r->ok, 'applied' ) or diag explain $r->to_hash;
        my $g = by_name( $fake, 'res.groups', 'lazysite connection' );
        ok( $g, 'the group exists' );
        is_deeply( $g->{implied_ids}, [10], 'it implies base.group_user' );
        my $gx = imd( $fake, 'role_lazysite_connection' );
        is( $gx->{res_id}, $g->{id}, 'its xml id __oom__.role_lazysite_connection' );
        is( $gx->{model}, 'res.groups', 'for res.groups' );
        my $cat = by_name( $fake, 'ir.module.category', 'External applications' );
        ok( $cat, 'the shared category exists' );
        is( imd( $fake, 'category_external' )->{res_id}, $cat->{id}, 'with its xml id' );
        if ( $series >= 19 ) {
            my $priv = by_name( $fake, 'res.groups.privilege', 'External applications' );
            is( $g->{privilege_id}, $priv->{id}, '19: the group is in the privilege' );
            is( $priv->{category_id}, $cat->{id}, '19: the privilege is in the category' );
            ok( !exists $g->{category_id}, '19: no category_id on the group' );
        }
        else { is( $g->{category_id}, $cat->{id}, "$series: the group is in the category" ) }
        my $a = by_name( $fake, 'ir.model.access', 'oom:lazysite-connection:sale.order.line' );
        is( $a->{group_id}, $g->{id}, 'access row: the role group' );
        is_deeply( [ map { $a->{"perm_$_"} ? 1 : 0 } qw(read create write unlink) ], [ 1, 1, 1, 1 ], 'access row: flags' );
        is( imd( $fake, 'access_lazysite_connection_sale_order_line' )->{res_id}, $a->{id}, 'access row: xml id' );
        is_deeply( [ map { by_name( $fake, 'ir.model.access', "oom:lazysite-connection:$_" )->{perm_create} ? 1 : 0 } qw(product.product res.partner) ], [ 0, 0 ], 'a model granted read only is not granted create' );
        my $rule = by_name( $fake, 'ir.rule', 'oom:lazysite-connection:own-draft-quotations' );
        is_deeply( $rule->{groups}, [ $g->{id} ], 'rule: the role group only' );
        like( $rule->{domain_force}, qr/create_uid.*user\.id/, 'rule: domain' );
        is_deeply( [ map { $rule->{"perm_$_"} ? 1 : 0 } qw(read create write unlink) ], [ 1, 1, 1, 0 ], 'rule: flags' );
        is( imd( $fake, 'rule_lazysite_connection_own_draft_quotations' )->{res_id}, $rule->{id}, 'rule: xml id' );
        my $create_journal = $r->to_hash->{journal};

        # a re-run is quiet
        my $again = run_op( $fake, file => "$tmp/role.yaml" );
        is_deeply( $again->buckets, { unchanged => 7 }, 're-run: unchanged throughout' ) or diag explain $again->buckets;
        is( counted($again), 7, 're-run: the buckets still sum' );

        # a row without an __oom__ xml id is nobody's but its owner's
        $fake->insert( 'ir.model.access', { name => 'hand-made', model_id => 5, group_id => $g->{id}, perm_read => 1, perm_create => 0, perm_write => 0, perm_unlink => 0, active => 1 } );

        # the file changes: res.partner dropped, unlink added on lines' sibling, a rule changed, the group renamed
        my $y = YAML::PP->new( schema => ['Core'] )->load_string($role_yaml);
        $y->{name} = 'lazysite connection v2';
        $y->{access} = [ grep { $_->{model} ne 'res.partner' } @{ $y->{access} } ];
        $y->{access}[1]{unlink} = 1;    # sale.order
        $y->{rules}[0]{domain} = "[('create_uid', '=', user.id)]";
        $y->{rules}[1]{unlink} = 0;
        $y->{access}[2]{model} = 'product.template';    # one model out, one in
        spew( "$tmp/role2.yaml", YAML::PP->new( schema => ['Core'] )->dump_string($y) );
        my $p2 = run_op( $fake, file => "$tmp/role2.yaml" );
        is_deeply( $p2->buckets, { 'role-update' => 1, 'access-update' => 1, 'access-create' => 1, 'access-remove' => 2, 'rule-update' => 2, unchanged => 1, 'xmlid-create' => 1 }, 'plan 2: every change a bucket' )
            or diag explain $p2->buckets;
        is( counted($p2), 8, 'plan 2: the buckets sum (rows named plus removals)' );
        my ($rm) = grep { $_->{bucket} eq 'access-remove' && $_->{key} =~ /access_lazysite_connection_res_partner/ } @{ $p2->changes };
        ok( $rm, 'the dropped res.partner row is removed' );
        is( $rm->{action}, 'custom', 'as a custom change' );
        ok( !grep( { $_->{key} =~ /hand-made/ || ( $_->{id} // 0 ) == $fake->all_ids('ir.model.access')->[-1] } @{ $p2->changes } ), 'the hand-made row is untouched' );
        my $r2 = apply( $fake, $p2 );
        ok( $r2->ok, 'plan 2 applied' ) or diag explain $r2->to_hash;
        ok( !by_name( $fake, 'ir.model.access', 'oom:lazysite-connection:res.partner' ), 'res.partner row is gone' );
        ok( !imd( $fake, 'access_lazysite_connection_res_partner' ), 'and its xml id' );
        ok( by_name( $fake, 'ir.model.access', 'hand-made' ), 'the hand-made row remains' );
        is( by_name( $fake, 'res.groups', 'lazysite connection v2' )->{id}, $g->{id}, 'the group was renamed in place' );
        is( by_name( $fake, 'ir.model.access', 'oom:lazysite-connection:sale.order' )->{perm_unlink}, 1, 'unlink given on sale.order' );
        is_deeply( run_op( $fake, file => "$tmp/role2.yaml" )->buckets, { unchanged => 6 }, 'plan 2 re-run: quiet' );

        # revert plan 2: the removed rows come back, the edits are undone
        my $undo = revert( $fake, $r2->to_hash->{journal} );
        ok( ( grep { $_->{bucket} eq 'undo-remove' } @{ $undo->changes } ), 'the revert recreates a removed row' );
        my $ur = apply( $fake, $undo );
        ok( $ur->ok, 'the revert applied' ) or diag explain $ur->to_hash;
        my $back = by_name( $fake, 'ir.model.access', 'oom:lazysite-connection:res.partner' );
        ok( $back, 'res.partner access row is back' );
        is_deeply( [ map { $back->{"perm_$_"} ? 1 : 0 } qw(read create write unlink) ], [ 1, 0, 0, 0 ], 'with its flags' );
        is( $back->{group_id}, $g->{id}, 'in the role group' );
        is( imd( $fake, 'access_lazysite_connection_res_partner' )->{res_id}, $back->{id}, 'with its xml id' );
        is_deeply( run_op( $fake, file => "$tmp/role.yaml" )->buckets, { unchanged => 7 }, 'after the revert the first file is quiet again' )
            or diag explain run_op( $fake, file => "$tmp/role.yaml" )->buckets;

        # a revert of a run after later runs would be stale (the restored rows have new ids): the first run is reverted on a fresh instance
        my $fresh = make_fake($series);
        my $f1 = apply( $fresh, run_op( $fresh, file => "$tmp/role.yaml" ) );
        $fresh->insert( 'ir.model.access', { name => 'hand-made', model_id => 5, group_id => 3, perm_read => 1, perm_create => 0, perm_write => 0, perm_unlink => 0, active => 1 } );
        my $u1 = apply( $fresh, revert( $fresh, $f1->to_hash->{journal} ) );
        ok( $u1->ok, 'the revert of the first run applied' ) or diag explain $u1->to_hash;
        ok( !by_name( $fresh, 'res.groups', 'lazysite connection' ), 'the group is gone' );
        ok( !by_name( $fresh, 'ir.module.category', 'External applications' ), 'and the category' );
        is( scalar( grep { $_->{module} eq '__oom__' } @{ rows( $fresh, 'ir.model.data' ) } ), 0, 'and every xml id' );
        is_deeply( [ map { $_->{name} } @{ rows( $fresh, 'ir.rule' ) } ], [], 'and the rules' );
        is_deeply( [ map { $_->{name} } @{ rows( $fresh, 'ir.model.access' ) } ], ['hand-made'], 'and the access rows but the hand-made one' );
    };
}

# --- an administrator who may not create a category (as on the live series) ---------------------------------------
for my $series ( 16, 19 ) {
    my $fake = make_fake( $series, deny_category => 1 );
    my $plan = run_op( $fake, file => "$tmp/role.yaml" );
    ok( ( grep { /cannot be created by this user/ } @{ $plan->to_hash->{notes} } ), "$series: the plan says the category cannot be made" );
    is( scalar( grep { $_->{bucket} eq 'support-create' && $_->{model} eq 'ir.module.category' } @{ $plan->changes } ), 0, "$series: no category is planned" );
    my $r = apply( $fake, $plan );
    ok( $r->ok, "$series: applied without a category" ) or diag explain $r->to_hash;
    my $g = by_name( $fake, 'res.groups', 'lazysite connection' );
    ok( $g, "$series: the group exists" );
    ok( !( $g->{category_id} || ( $series >= 19 && $fake->record( 'res.groups.privilege', $g->{privilege_id} )->{category_id} ) ), "$series: in no category" );
    is( $g->{privilege_id}, by_name( $fake, 'res.groups.privilege', 'External applications' )->{id}, '19: still in the privilege' ) if $series >= 19;
    is_deeply( run_op( $fake, file => "$tmp/role.yaml" )->buckets, { unchanged => 7 }, "$series: a re-run is quiet" );
}

# --- holds --------------------------------------------------------------------------------------------------------
{
    my $fake = make_fake(16);
    my $y = YAML::PP->new( schema => ['Core'] )->load_string($role_yaml);
    push @{ $y->{access} }, { model => 'no.such.model', read => 1 };
    $y->{rules}[1]{domain} = "[('order_id.nope', '=', 1)]";
    push @{ $y->{rules} }, { label => 'bad-syntax', model => 'sale.order', domain => "[('state', '=', " };
    push @{ $y->{rules} }, { label => 'gone-model', model => 'no.such.model', domain => '[]' };
    spew( "$tmp/holds.yaml", YAML::PP->new( schema => ['Core'] )->dump_string($y) );
    my $plan = run_op( $fake, file => "$tmp/holds.yaml" );
    is_deeply( $plan->buckets->{'unknown-model'}, 2, 'an unknown model holds its access row and its rule, by name' );
    is( $plan->buckets->{'invalid-domain'}, 2, 'two invalid domains held' );
    my ($h) = grep { $_->{bucket} eq 'invalid-domain' && $_->{key} =~ /own-quotation-lines/ } @{ $plan->changes };
    like( $h->{reason}, qr/Invalid domain: Invalid field sale\.order\.line\.\w+|Invalid field sale\.order\.line\.order_id|Invalid field sale\.order\.nope/, 'with the reason' )
        or diag $h->{reason};
    like( $h->{reason}, qr/order_id\.nope|sale\.order\.nope/, 'naming the field' );
    is( counted($plan), 1 + 5 + 4, 'every row is in a bucket' );
    my $apply = apply( $fake, $plan );
    ok( $apply->ok, 'the rest applies' );
    ok( !by_name( $fake, 'ir.rule', 'oom:lazysite-connection:bad-syntax' ), 'a held rule is not written' );

    my $z = YAML::PP->new( schema => ['Core'] )->load_string($role_yaml);
    $z->{role}    = 'needs-more';
    $z->{implied} = [ 'base.group_user', 'nosuch.group_thing' ];
    spew( "$tmp/unk.yaml", YAML::PP->new( schema => ['Core'] )->dump_string($z) );
    my $p = run_op( $fake, file => "$tmp/unk.yaml" );
    is_deeply( $p->buckets, { 'unknown-implied-group' => 1, 'role-held' => 6 }, 'an unknown implied group holds the group and what hangs on it' ) or diag explain $p->buckets;
    like( ( grep { $_->{bucket} eq 'unknown-implied-group' } @{ $p->changes } )[0]{reason}, qr/'nosuch\.group_thing'/, 'naming the group' );
    is( counted($p), 7, 'and still sums' );
}

# --- a directory; the in-process form; both refused when empty ----------------------------------------------------------
{
    my $fake = make_fake(16);
    mkdir "$tmp/roles";
    spew( "$tmp/roles/a.yaml", $role_yaml );
    spew( "$tmp/roles/b.yaml", "role: second\nname: second\naccess:\n  - { model: res.partner, read: true }\n" );
    my $plan = run_op( $fake, dir => "$tmp/roles" );
    is( $plan->buckets->{'role-create'}, 2, 'dir: both roles' );
    is( counted($plan), 7 + 2, 'dir: the sum' );
    my $parsed = Odoo::Ops::Core::Access->load_roles( dir => "$tmp/roles" );
    my $p2 = run_op( $fake, roles => $parsed );
    is_deeply( $p2->buckets, $plan->buckets, 'in-process roles plan the same' );
    like( "" . caught { run_op($fake) }, qr/give file, dir or roles/, 'nothing given is refused' );
}

done_testing;
