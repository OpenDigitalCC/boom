use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use YAML::PP ();

# Roles live, on a disposable Odoo: the example role (docs/examples/roles/lazysite-connection.yaml,
# under a fresh stamp) and two connection users holding it are provisioned (stage 0 brings the
# role, approved and applied), the probe proves the users have exactly the role's table, and the
# rights are used for real (read products, create and edit one's own draft quotation, no sight of
# another user's, no product created, no quotation deleted). The file then changes (res.partner
# dropped, unlink given on sale.order), an upgrade applies it, the probe proves it again, the
# upgrade is reverted through the runner (approved like any plan), and the first file proves
# again. Cleans up after itself. Records how groups are structured on the series and what Odoo
# says to a rule domain it cannot read.
# Gated twice: an ops config with allow_writes = 1, and ODOO_OOM_LIVE_ROLES=1.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_ROLES=1 to run the live roles test' if ( $ENV{ODOO_OOM_LIVE_ROLES} // '' ) ne '1';

use FindBin ();
use Odoo::Tools::Accounts;
use Odoo::Client;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my %http = map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url ssl_ca_file);
my $odoo = Odoo::Client->new( %http, db => $cfg->get('db'), login => $cfg->get('login'), api_key_file => $cfg->get('api_key_file'),
    transport => $cfg->get('transport') // 'jsonrpc', retries => [0] );
my $series = eval { $odoo->uid; $odoo->model('res.users')->fields; $odoo->server_series };
plan skip_all => 'the instance is not usable: ' . ( $@ ? ( split /\n/, "$@" )[0] : 'no answer' ) if !$series;

sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub slurp ($path) { open my $fh, '<', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
sub spew ($path, $text) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub first_line ($path) { my $t = slurp($path); $t =~ s/\n.*//s; $t }
sub msg ($e) { my $m = ref $e && $e->can('message') ? $e->message : "$e"; $m =~ s/\s+/ /g; return substr( $m, 0, 200 ) }

ok( $odoo->uid, "signed in on Odoo $series" );
my $gfield = $odoo->model('res.users')->fields->{group_ids} ? 'group_ids' : 'groups_id';

my $stamp = 'oomr' . substr( time, -7 );
my $role  = "$stamp-connection";
my $tmp   = tempdir( 'roles-XXXX', DIR => $runs, CLEANUP => 1 );
my $dir   = "$tmp/secrets";
mkdir "$tmp/roles";
my $example = "$FindBin::Bin/../docs/examples/roles/lazysite-connection.yaml";
my $y1 = YAML::PP->new( schema => ['Core'] )->load_file($example);
$y1->{role} = $role;
$y1->{name} = "OOM $stamp connection";
my $file1 = YAML::PP->new( schema => ['Core'] )->dump_string($y1);
my $rolefile = "$tmp/roles/$role.yaml";
spew( $rolefile, $file1 );
my @logins = map { "$stamp-$_\@oom.example" } qw(conn other);
my $file = {
    secrets_dir => $dir,
    roles       => [$rolefile],
    accounts    => [
        { login => $logins[0], name => "OOM $stamp connection", role => $role, password => 'generate', api_key => { name => "$stamp key", duration => 90 } },
        { login => $logins[1], name => "OOM $stamp other", role => $role, password => 'generate', api_key => { name => "$stamp key", duration => 90 } },
    ],
};
my ( $out, $err ) = ( '', '' );
my $acc = sub (%o) {
    $out = $err = '';
    open my $oh, '>', \$out or die;
    open my $eh, '>', \$err or die;
    return Odoo::Tools::Accounts->new( spec => Odoo::Tools::Accounts->check_spec( $file, 'live' ), config => $cfg, out => $oh, err => $eh, %o );
};
my $nothing_secret = sub ($what) {
    my @v = map { first_line($_) } grep { -f && !/\.json\z/ } glob("$dir/*");
    my $all = $out . $err . join( '', map { slurp($_) } grep { -f } glob("$runs/*/*") );
    ok( scalar(@v) && !grep( { index( $all, $_ ) >= 0 } @v ), "$what: no secret value in output, plans, journals or audit" );
};
my $as = sub ($i) { Odoo::Client->new( %http, db => $cfg->get('db'), login => $logins[$i], api_key_file => "$dir/$logins[$i].key", retries => [0] ) };
my $imd = sub ($name) { $odoo->model('ir.model.data')->search_read( [ [ 'module', '=', '__oom__' ], [ 'name', '=', $name ] ], [qw(model res_id)] )->[0] };

# --- how this series groups groups, and what Odoo says to a domain it cannot read -----------------------------------
my $gf = $odoo->model('res.groups')->fields->{privilege_id} ? 'privilege_id' : 'category_id';
diag "groups on $series are grouped by $gf";
my $mid = $odoo->model('ir.model')->search_read( [ [ 'model', '=', 'sale.order' ] ], ['id'] )->[0]{id};
{
    my $e = caught { $odoo->model('ir.rule')->create( { name => "oom bad $stamp", model_id => $mid, domain_force => "[('create_uid', '=', " } ) };
    ok( ref $e, 'Odoo refuses a rule whose domain cannot be read' );
    diag "invalid domain on $series: " . msg($e);
    $e = caught { $odoo->model('ir.rule')->create( { name => "oom bad field $stamp", model_id => $mid, domain_force => "[('no_such_field_x', '=', 1)]" } ) };
    ok( ref $e, 'and one that names a field the model lacks' );
    diag "unknown field on $series: " . msg($e);
}
{
    # the plan holds the same domain before anything is written
    my $y = YAML::PP->new( schema => ['Core'] )->load_string($file1);
    $y->{rules}[0]{domain} = "[('no_such_field_x', '=', 1)]";
    spew( "$tmp/bad.yaml", YAML::PP->new( schema => ['Core'] )->dump_string($y) );
    my $plan = Odoo::Ops::Registry->new->class_for('core.access')->new( ctx => Odoo::Ops::Context->new( config => $cfg ), params => { file => "$tmp/bad.yaml" } )->run;
    is( $plan->buckets->{'invalid-domain'}, 1, 'core.access holds the unreadable domain at planning' );
    ok( !$imd->( "role_" . $role =~ s/[.\-]/_/gr ), 'and planning wrote nothing' );
}

# --- provision: stage 0 brings the role, the users hold it ---------------------------------------------------------
is( $acc->( yes => 1 )->provision, 0, 'provision exits 0' ) or diag "$out\n$err";
like( $out, qr/stage 0 \(roles\): .*access-create 5.*role-create 1.*rule-create 2/, 'stage 0: the role, five access rows, two rules' ) or diag $out;
unlike( $out, qr/FAILED|HELD/, 'nothing failed or held' );
$nothing_secret->('provision');
my $slug = $role =~ s/[.\-]/_/gr;
my $gx   = $imd->("role_$slug");
is( $gx->{model}, 'res.groups', 'the group has its xml id __oom__.role_...: ir.model.data creation over RPC is accepted' );
my $grp = $odoo->model('res.groups')->read_one( $gx->{res_id}, [ 'name', $gf, 'implied_ids' ] );
# An administrator has read only on ir.module.category (group_erp_manager), so the category is not made
# (check_access_rights said create is refused): 16 and 18 hold the group in no category; 19 in the privilege.
my $can_cat = $odoo->model('ir.module.category')->call( 'check_access_rights', [], operation => 'create', raise_exception => JSON::PP::false ) ? 1 : 0;
diag "administrator may create an ir.module.category on $series: " . ( $can_cat ? 'yes' : 'no' );
my $cx = $imd->('category_external');
if ($can_cat) { is( $cx->{model}, 'ir.module.category', 'the shared category exists by xml id' ) }
else          { ok( !$cx, 'no category was made (and none is left half made)' ) }
if ( $gf eq 'privilege_id' ) {
    ok( $grp->{$gf}, '19: the group is in a privilege' );
    my $px = $imd->('privilege_external');
    is( $px->{model}, 'res.groups.privilege', '19: the privilege exists by xml id' );
    is( $grp->{$gf}[0], $px->{res_id}, '19: it is the shared one' );
    my $pc = $odoo->model('res.groups.privilege')->read_one( $px->{res_id}, ['category_id'] )->{category_id};
    if ($can_cat) { is( $pc->[0], $cx->{res_id}, '19: the privilege is in the category' ) } else { ok( !$pc, '19: the privilege is in no category' ) }
}
else {
    if ($can_cat) { is( $grp->{$gf}[0], $cx->{res_id}, "$series: the group is in the shared category" ) }
    else          { ok( !$grp->{$gf}, "$series: the group is in no category" ) }
}
diag "group $grp->{name}: $gf " . ( ref $grp->{$gf} ? $grp->{$gf}[1] : 'none' );
is( scalar( @{ $odoo->model('ir.model.access')->search_read( [ [ 'group_id', '=', $gx->{res_id} ] ], ['id'] ) } ), 5, 'five access rows hold the group' );
is( scalar( @{ $odoo->model('ir.rule')->search_read( [ [ 'groups', 'in', [ $gx->{res_id} ] ] ], ['id'] ) } ), 2, 'two rules hold the group' );
my $users = $odoo->model('res.users')->search_read( [ [ 'login', 'in', \@logins ] ], [ 'login', $gfield ] );
is( scalar( grep { grep { $_ == $gx->{res_id} } @{ $_->{$gfield} } } @$users ), 2, 'both users hold the role group' );

# a re-run, and an upgrade of an unchanged file, are quiet
is( $acc->( yes => 1 )->provision, 0, 're-run exits 0' );
like( $out, qr/stage 0 \(roles\): unchanged 8\n\s+nothing to do/, 're-run: stage 0 unchanged throughout' ) or diag $out;
is( $acc->( yes => 1 )->upgrade, 0, 'upgrade exits 0' );
unlike( $out, qr/applied:/, 'upgrade of an unchanged file applies nothing' );

# --- the probe proves the table -----------------------------------------------------------------------------------
is( $acc->()->probe, 0, 'probe exits 0' ) or diag $out;
like( $out, qr/\Q$logins[0]\E\n\s+key: connects as uid \d+; administrator no/, 'the key connects, not an administrator' );
like( $out, qr/product\.product\s+read allowed create refused write refused unlink refused/, 'products: read only' );
like( $out, qr/sale\.order\.line\s+read allowed create allowed write allowed unlink allowed/, 'lines: all four' );
like( $out, qr/sale\.order\s+read allowed create allowed write allowed unlink refused/, 'quotations: no unlink' );
like( $out, qr/res\.partner\s+read allowed create refused write refused unlink refused/, 'partners: read only' );
like( $out, qr/res\.users\s+.*create refused/, 'a model the role does not grant refuses create' );
unlike( $out, qr/MISMATCH/, 'nothing disagrees' );
$nothing_secret->('probe');

# --- the rights, used ----------------------------------------------------------------------------------------------------
my ( $conn, $other ) = ( $as->(0), $as->(1) );
my $pid = $odoo->model('res.partner')->create( { name => "OOM $stamp customer" } );
my $products = eval { $conn->model('product.product')->search_read( [], ['name'], limit => 3 ) };
ok( $products && @$products, 'reads products' ) or diag msg($@);
my $partner_name = eval { $conn->model('res.partner')->read_one( $pid, ['name'] )->{name} };
is( $partner_name, "OOM $stamp customer", 'reads a partner' ) or diag msg($@);
my $order = eval { $conn->model('sale.order')->create( { partner_id => $pid } ) };
ok( $order, 'creates its own draft quotation' ) or diag msg($@);
if ($order) {
    ok( eval { $conn->model('sale.order')->write( $order, { note => 'edited by the connection user' }); 1 }, 'edits it' ) or diag msg($@);
    my $line = eval { $conn->model('sale.order.line')->create( { order_id => $order, product_id => $products->[0]{id}, name => 'a line', product_uom_qty => 1, price_unit => 5 } ) };
    ok( $line, 'creates a line on it' ) or diag msg($@);
    my $mine = $conn->model('sale.order')->search_read( [ [ 'id', '=', $order ] ], [ 'state' ] );
    is( scalar(@$mine), 1, 'sees it' );
    my $theirs = eval { $other->model('sale.order')->search_read( [ [ 'id', '=', $order ] ], ['state'] ) };
    ok( !$theirs || !@$theirs, "the other user does not see it (the rule's domain)" ) or diag explain $theirs;
    my $e = caught { $other->model('sale.order')->read_one( $order, ['state'] ) };
    ok( ref $e || !$other->model('sale.order')->read_one( $order, ['state'] ), 'and cannot read it' );
    $e = caught { $other->model('sale.order')->write( $order, { note => 'not mine' } ) };
    ok( ref $e, 'nor write to it' ) or diag 'the write went through';
    $e = caught { $conn->model('sale.order')->unlink($order) };
    ok( ref $e && $e->is_access_denied, 'cannot delete a quotation' ) or diag msg($e);
}
my $e = caught { $conn->model('product.product')->create( { name => "OOM $stamp product" } ) };
ok( ref $e && $e->is_access_denied, 'cannot create a product' ) or diag msg($e);

# --- the file changes: res.partner dropped, unlink given on sale.order; upgrade --------------------------------------------------
my $y2 = YAML::PP->new( schema => ['Core'] )->load_string($file1);
$y2->{access} = [ grep { $_->{model} ne 'res.partner' } @{ $y2->{access} } ];
( grep { $_->{model} eq 'sale.order' } @{ $y2->{access} } )[0]{unlink} = 1;
spew( $rolefile, YAML::PP->new( schema => ['Core'] )->dump_string($y2) );
my $up = $acc->( yes => 1 );
is( $up->upgrade, 0, 'upgrade after the file changed exits 0' ) or diag "$out\n$err";
like( $out, qr/stage 0 \(roles\): .*access-remove 1.*access-update 1/, 'stage 0: res.partner removed, sale.order updated' ) or diag $out;
like( $out, qr/stage 1 .*nothing to do/, 'users: nothing to do' );
ok( !$imd->("access_${slug}_res_partner"), 'the res.partner xml id is gone' );
is( $acc->()->probe, 0, 'probe agrees with the changed file' ) or diag $out;
like( $out, qr/sale\.order\s+read allowed create allowed write allowed unlink allowed/, 'quotations: unlink now allowed' );
ok( !$conn->model('res.partner')->call( 'check_access_rights', [], operation => 'create', raise_exception => JSON::PP::false ), 'partners: create still refused' );
if ($order) {
    ok( eval { $conn->model('sale.order')->unlink($order); 1 }, 'the connection user deletes its draft quotation' ) or diag msg($@);
}
is( $acc->( yes => 1 )->upgrade, 0, 'a second upgrade' );
like( $out, qr/stage 0 \(roles\): unchanged 7\n\s+nothing to do/, 'is quiet' );

# --- revert the upgrade through the runner, approved like any plan -------------------------------------------------------------
my $journal = $up->stage_journal('stage 0 (roles)');
ok( $journal && -e $journal, 'the upgrade left a journal' );
{
    my $ctx  = Odoo::Ops::Context->new( config => $cfg );
    my $plan = Odoo::Ops::Runner->revert_plan( $ctx, $journal );
    like( join( ',', map { "$_=" . $plan->buckets->{$_} } sort keys %{ $plan->buckets } ), qr/undo-remove=1.*undo-write=1/, 'the revert recreates the removed row and undoes the update' )
        or diag explain $plan->buckets;
    my $dirr = $ctx->run_dir('revert');
    $plan->save( File::Spec->catfile( $dirr, 'plan.json' ) );
    Odoo::Ops::Runs->index_plan( $dirr, $plan, now => $ctx->now, ttl => $ctx->plan_ttl, by => $ctx->actor );
    Odoo::Ops::Runs->approve_plan( $dirr, $plan, by => $ctx->actor, note => 't/86 revert of the upgrade', ttl => $ctx->plan_ttl );
    my $res = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dirr );
    ok( $res->ok, 'the revert applied' ) or diag explain $res->to_hash;
}
ok( $imd->("access_${slug}_res_partner"), 'the res.partner row is back, with its xml id' );
{
    # the first file proves again
    spew( $rolefile, $file1 );
    is( $acc->()->probe, 0, 'after the revert the first file proves again' ) or diag $out;
    like( $out, qr/sale\.order\s+read allowed create allowed write allowed unlink refused/, 'quotations: unlink refused again' );
    like( $out, qr/res\.partner\s+read allowed create refused write refused unlink refused/, 'partners: read only again' );
    is( $acc->( yes => 1 )->upgrade, 0, 'upgrade with the first file' );
    like( $out, qr/stage 0 \(roles\): unchanged 8\n\s+nothing to do/, 'is quiet: the revert brought Odoo back to the first file' ) or diag $out;
}
is( $acc->()->list, 0, 'list exits 0' );
like( $out, qr/role \Q$role\E\s+group \d+/, 'list shows the role' );
unlike( $out, qr/orphan (?:role|access|rule)_\Q$slug\E/, 'and no orphan of it' );

# --- clean up ------------------------------------------------------------------------------------------------------------------
$odoo->model('res.partner')->write( $pid, { active => JSON::PP::false } );
for my $l (@logins) {
    my $id = $odoo->model('res.users')->search( [ [ 'login', '=', $l ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ], limit => 1 )->[0];
    $odoo->model('res.users')->write( $id, { active => JSON::PP::false } ) if $id;
}
{
    my $gid = $gx->{res_id};
    my $rules = $odoo->model('ir.rule')->search( [ [ 'groups', 'in', [$gid] ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ] );
    $odoo->model('ir.rule')->unlink($rules) if @$rules;
    my $acs = $odoo->model('ir.model.access')->search( [ [ 'group_id', '=', $gid ], [ 'active', 'in', [ JSON::PP::true, JSON::PP::false ] ] ] );
    $odoo->model('ir.model.access')->unlink($acs) if @$acs;
    $odoo->model('res.groups')->unlink( [$gid] );
    my $left = $odoo->model('ir.model.data')->search( [ [ 'module', '=', '__oom__' ], [ 'name', 'like', $slug ] ] );
    diag 'xml ids left after Odoo removed the records: ' . scalar(@$left) . " on $series";
    $odoo->model('ir.model.data')->unlink($left) if @$left;
}
ok( !$imd->("role_$slug"), 'cleaned up: the role is gone' );

done_testing;
