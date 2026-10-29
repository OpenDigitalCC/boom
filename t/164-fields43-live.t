use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';
use utf8;
use Test::More;
use Encode ();
use File::Temp qw(tempdir);
use IPC::Open3 qw(open3);
use Symbol qw(gensym);
use JSON::PP ();

# docs/specs/fields-43.md live, on a disposable Odoo (16 and 18 of the local cluster):
#
#   ODOO_OOM_LIVE_IMPORT=1 ODOO_OOM_OPS_CONF=<administrator ops config> prove -l t/164-fields43-live.t
#
# D-1 a title with an accent, a dash and an emoji given to `oom-ops ... --set` is stored as typed.
# D-2 core.set and core.make take a many2many by ids and by names; the revert puts the old set back.
# D-3 core.set and core.import clear a many2many and a many2one on purpose, with the before value in the plan; a created
#     calendar.event, whose attendees Odoo defaults to the organiser, has them cleared after the create in the same run.
# D-4 a record a record rule hides from a salesman reads as refused/access, a missing id as refused/missing.
# D-5 core.make of an hr.employee, whose resource_id Odoo makes.
# Everything is stamped; the records are removed by the reverts, the user and the order at the end. D-6 (an act_url answer) needs a
# method that returns a URL, which no installed module here has: offline only.

my $conf_path = $ENV{ODOO_OOM_OPS_CONF} // '';
plan skip_all => 'set ODOO_OOM_OPS_CONF to an ops config for a disposable Odoo' if !-r $conf_path;
plan skip_all => 'set ODOO_OOM_LIVE_IMPORT=1 to run the live fields-43 test' if ( $ENV{ODOO_OOM_LIVE_IMPORT} // '' ) ne '1';

use Odoo::Client;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

$ENV{OOM_STRICT_CALLS} = 1;
my $cfg = Odoo::Ops::Config->load($conf_path);
plan skip_all => 'config does not set allow_writes = 1' if !$cfg->allow_writes;
my $runs = $cfg->get('runs_dir') or plan skip_all => 'config has no runs_dir';
my $reg  = Odoo::Ops::Registry->new;

sub ctx (%o) { Odoo::Ops::Context->new( config => $cfg, %o ) }
sub run_op ( $op, %p ) { $reg->class_for($op)->new( ctx => ctx(), params => \%p )->run }
sub apply ($plan) {
    my $dir = tempdir( 'f43-XXXX', DIR => $runs );
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => 'live-test' );
    my $res = Odoo::Ops::Runner->apply( ctx(), $plan, dir => $dir );
    return ( $res, $dir );
}
sub revert ($dir) {
    my $undo = Odoo::Ops::Runner->revert_plan( ctx(), "$dir/journal.jsonl" );
    my $udir = tempdir( 'f43-XXXX', DIR => $runs );
    $undo->save("$udir/plan.json");
    Odoo::Ops::Runs->index_plan( $udir, $undo, now => time, by => 'live-test' );
    my ($res) = apply($undo);
    return $res;
}
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? join( '/', $e->kind, $e->code // '' ) : "not an error: " . ( $e // 'none' ) }
sub change ( $plan, $action ) { ( grep { $_->{action} eq $action } @{ $plan->changes } )[0] }
sub ok_run ( $res, $what ) { ok( $res->ok, $what ) or diag explain $res->to_hash->{failed_changes} }

my $odoo = Odoo::Client->new( map { $_ => $cfg->get($_) } grep { defined $cfg->get($_) } qw(url db login api_key_file transport ssl_ca_file) );
my $series = $odoo->server_series;
my $stamp  = 'F43' . substr( time, -6 );
ok( $odoo->uid, "signed in on Odoo $series, stamp $stamp" );
my $partner = $odoo->model('res.partner');
my $cat     = $odoo->model('res.partner.category');
my %c       = map { $_ => $cat->create( { name => "$stamp $_" } ) } qw(Red Green Blue);
sub cats ($id) { [ sort { $a <=> $b } @{ $partner->read( [$id], ['category_id'] )->[0]{category_id} } ] }
sub ids (@n)   { [ sort { $a <=> $b } map { $c{$_} } @n ] }

# ---- D-1 + D-2: oom-ops core.make, text from the command line and a many2many by names --------------------------------------
my $text = "$stamp Zoë – café 😀";
my ( $made, $made_dir );
{
    local $ENV{PERL5LIB} = join ':', 'lib', grep { defined } $ENV{PERL5LIB};
    my $oom = sub (@a) {
        my $err = gensym;
        my $pid = open3( my $in, my $out, $err, $^X, 'bin/oom-ops', map { Encode::encode( 'UTF-8', $_ ) } @a );
        close $in;
        my $o = do { local $/; <$out> } // '';
        my $x = do { local $/; <$err> } // '';
        waitpid $pid, 0;
        return ( $o, $x, $? >> 8 );
    };
    my ( $out, $err, $rc ) = $oom->( 'run', 'core.make', '--conf', $conf_path, '--set', 'model=res.partner', '--set', "set.name=$text",
        '--set', qq(set.category_id=["$stamp Red","$stamp green"]) );
    is( $rc, 0, 'oom-ops run core.make plans a partner with a typed name and categories by name' ) or diag "$out$err";
    unlike( $err, qr/Wide character/, '... with no wide character warning' );
    my ($plan) = $out =~ m{--plan (\S+)};
    ( $out, $err, $rc ) = $oom->( 'approve', '--conf', $conf_path, '--plan', $plan, '--actor', 'live-test' );
    is( $rc, 0, 'approve' ) or diag "$out$err";
    ( $out, $err, $rc ) = $oom->( 'apply', '--conf', $conf_path, '--plan', $plan );
    is( $rc, 0, 'apply' ) or diag "$out$err";
    unlike( $err, qr/Wide character/, '... with no wide character warning' );
    ($made) = $out =~ /made: res\.partner (\d+)/;
    ok( $made, "the partner is made ($made)" );
    ($made_dir) = $plan =~ m{(.*)/plan\.json};
    is( $partner->read( [$made], ['name'] )->[0]{name}, $text, 'D-1: Odoo holds the name as typed (accent, dash, emoji)' );
    is_deeply( cats($made), ids(qw(Red Green)), 'D-2: core.make set the categories by their names' );
}

# ---- D-2: core.set by ids, by names, with the revert ------------------------------------------------------------------------
{
    my $p = run_op( 'core.set', model => 'res.partner', id => $made, 'set.category_id' => "[$c{Blue}]" );
    like( change( $p, 'write' )->{line}, qr/category_id \[$c{Red}, $c{Green}\] -> \[$c{Blue}\]/, 'core.set by id plans the replacement, before and after' );
    my ( $res, $dir ) = apply($p);
    ok_run( $res, 'applied' );
    is_deeply( cats($made), ids('Blue'), 'the set is replaced' );
    ok_run( revert($dir), 'reverted' );
    is_deeply( cats($made), ids(qw(Red Green)), 'the revert puts the old set back' );

    $p = run_op( 'core.set', model => 'res.partner', id => $made, 'set.category_id' => "$stamp Blue; $c{Red}" );
    ( $res, $dir ) = apply($p);
    ok_run( $res, 'by a name and an id, split on ;' );
    is_deeply( cats($made), ids(qw(Blue Red)), 'both landed' );
    is( change( run_op( 'core.set', model => 'res.partner', id => $made, 'set.category_id' => "$c{Red},$c{Blue}" ), 'skip' )->{bucket}, 'unchanged', 'the same ids are unchanged' );
    ok_run( revert($dir), 'reverted' );
}

# ---- D-3: core.set clears a many2many and a many2one; the revert puts them back ---------------------------------------------
my $parent = $partner->create( { name => "$stamp parent" } );
{
    $partner->write( [$made], { parent_id => $parent } );
    my $p = run_op( 'core.set', model => 'res.partner', id => $made, 'set.category_id' => '[]', 'set.parent_id' => 'false' );
    my $w = change( $p, 'write' );
    is_deeply( $w->{vals}{category_id}, [ [ 6, 0, [] ] ], 'core.set [] plans none' );
    ok( !$w->{vals}{parent_id}, '... and false an empty many2one' );
    is( $w->{before}{parent_id}[0], $parent, '... with the before value' );
    my ( $res, $dir ) = apply($p);
    ok_run( $res, 'applied' );
    my $row = $partner->read( [$made], [qw(category_id parent_id)] )->[0];
    is_deeply( [ $row->{category_id}, $row->{parent_id} ], [ [], undef ], 'both are empty' );
    ok_run( revert($dir), 'reverted' );
    $row = $partner->read( [$made], [qw(category_id parent_id)] )->[0];
    is( $row->{parent_id}[0], $parent, 'the revert puts the parent back' );
    is_deeply( [ sort { $a <=> $b } @{ $row->{category_id} } ], ids(qw(Red Green)), '... and the categories' );
}

# ---- D-3: core.import ----------------------------------------------------------------------------------------------------------
{
    my %imp = ( model => 'res.partner', key => 'name', on_match => 'overwrite', policy => { category_id => 'overwrite' } );
    my $name = $text;
    my $p = run_op( 'core.import', %imp, records => [ { name => $name, category_id => [], parent_id => JSON::PP::false } ] );
    my $w = change( $p, 'write' );
    is_deeply( $w->{vals}{category_id}, [ [ 6, 0, [] ] ], 'core.import: [] with overwrite plans none' );
    ok( !$w->{vals}{parent_id}, '... false on the many2one plans empty' );
    unlike( JSON::PP->new->encode( $p->changes ), qr/\[0\]|"parent_id":0\b/, '... and never the id 0' );
    my ( $res, $dir ) = apply($p);
    ok_run( $res, 'applied' );
    my $row = $partner->read( [$made], [qw(category_id parent_id)] )->[0];
    is_deeply( [ $row->{category_id}, $row->{parent_id} ], [ [], undef ], 'cleared in Odoo' );
    is( change( run_op( 'core.import', %imp, records => [ { name => $name, category_id => [], parent_id => JSON::PP::false } ] ), 'skip' )->{bucket}, 'unchanged', 'a re-run is unchanged' );
    ok_run( revert($dir), 'reverted' );
    $row = $partner->read( [$made], [qw(category_id parent_id)] )->[0];
    is_deeply( [ $row->{parent_id}[0], [ sort { $a <=> $b } @{ $row->{category_id} } ] ], [ $parent, ids(qw(Red Green)) ], 'the revert writes the before values back' );
    # without overwrite the empty values leave the fields alone
    $p = run_op( 'core.import', model => 'res.partner', key => 'name', records => [ { name => $name, category_id => [], parent_id => JSON::PP::false } ] );
    is( change( $p, 'skip' )->{bucket}, 'unchanged', 'under the default policies empty values leave the fields alone' );
}

# a created record whose default the row clears: a calendar event's attendees default to the organiser
{
    my $when = { start => '2031-03-01 10:00:00', stop => '2031-03-01 11:00:00' };
    my $keep = "$stamp keep";
    my $drop = "$stamp drop";
    my %row  = ( policy => { partner_ids => 'overwrite' } );
    my $p = run_op( 'core.import', model => 'calendar.event', key => 'name', policy => $row{policy},
        records => [ { name => $keep, %$when }, { name => $drop, %$when, partner_ids => [] } ] );
    my @w = grep { $_->{action} eq 'write' } @{ $p->changes };
    is( scalar @w, 1, 'one row clears: one change after its create' );
    like( $w[0]{line}, qr/after the create, clears partner_ids/, '... the plan states the step' );
    my ( $res, $dir ) = apply($p);
    ok_run( $res, 'applied' );
    is( $res->to_hash->{counts}{done}, 3, 'two creates and the clear' );
    my $ev = $odoo->model('calendar.event');
    my %att = map { $_->{name} => $_->{partner_ids} } @{ $ev->search_read( [ [ 'name', 'in', [ $keep, $drop ] ] ], [qw(name partner_ids)] ) };
    ok( scalar @{ $att{$keep} // [] }, 'the control: Odoo defaulted the attendees of the event made without the clear' ) or diag explain \%att;
    is_deeply( $att{$drop}, [], 'the event whose row cleared them has none' );
    ok_run( revert($dir), 'reverted: the events are removed' );
    is( scalar @{ $ev->search_read( [ [ 'name', 'in', [ $keep, $drop ] ] ], ['name'] ) }, 0, 'both are gone' );
}

# ---- D-5: core.make of an hr.employee -----------------------------------------------------------------------------------------
{
    my $p = run_op( 'core.make', model => 'hr.employee', 'set.name' => "$stamp Employee" );
    my ($note) = grep { /^left for Odoo to fill/ } @{ $p->notes };
    like( $note // '', qr/resource_id/, 'core.make plans hr.employee; the plan names resource_id as left for Odoo' ) or diag explain $p->notes;
    my ( $res, $dir ) = apply($p);
    ok_run( $res, 'applied' );
    my $e = $odoo->model('hr.employee')->search_read( [ [ 'name', '=', "$stamp Employee" ] ], [ 'name', 'resource_id' ] );
    is( scalar @$e, 1, 'the employee exists' );
    ok( $e->[0]{resource_id}, '... with the resource Odoo made' );
    ok_run( revert($dir), 'reverted' );
}

# ---- D-4: a refusal is not a missing record ------------------------------------------------------------------------------------
{
    my $users = $odoo->model('res.users');
    my ( $g1, $g2 ) = map { $odoo->execute_kw( 'ir.model.data', 'check_object_reference', [ @$_ ] )->[1] } [ 'base', 'group_user' ], [ 'sales_team', 'group_sale_salesman' ];
    my $login = lc("$stamp-sm") . '@example.com';
    my $pw    = 'Pw-' . $stamp . '-x9';
    my $uid   = $users->create( { name => "$stamp salesman", login => $login, email => $login, password => $pw, groups_id => [ [ 6, 0, [ $g1, $g2 ] ] ] } );
    my $order = $odoo->model('sale.order')->create( { partner_id => $parent, user_id => 2 } );
    my $ctx   = ctx( credential => { login => $login, password => $pw } );
    my $get   = sub (%p) { $reg->class_for('core.get')->new( ctx => $ctx, params => \%p ) };
    my $e = caught { $get->( model => 'sale.order', id => $order )->run };
    is( code_of($e), 'refused/access', 'core.get of an order the salesman may not see is refused/access' ) or diag "$e";
    like( $e->message, qr/Odoo refuses to show sale\.order $order to this login: .*access/si, '... with Odoo\'s own text (its wording differs by series)' ) if $e && $e->can('message');
    $e = caught { $get->( model => 'sale.order', id => 2_000_000_000 )->run };
    is( code_of($e), 'refused/missing', 'an id no record has is refused/missing' );
    $e = caught { $reg->class_for('core.set')->new( ctx => $ctx, params => { model => 'sale.order', id => $order, 'set.note' => 'x' } )->run };
    is( code_of($e), 'refused/access', 'core.set shares it' );
    my $mine = $odoo->model('sale.order')->create( { partner_id => $parent, user_id => $uid } );
    is( $get->( model => 'sale.order', id => $mine, fields => 'id' )->run->{rows}[0]{id}, $mine, 'an order of his own reads' );
    $odoo->model('sale.order')->unlink( [ $order, $mine ] );
    $users->write( [$uid], { active => JSON::PP::false } );
}

# ---- tidy ----------------------------------------------------------------------------------------------------------------------
ok_run( revert($made_dir), 'the partner made through the command line is removed by its revert' );
is( scalar @{ $partner->search_read( [ [ 'id', '=', $made ] ], ['id'] ) }, 0, '... and is gone' );
$partner->unlink( [$parent] );
$cat->unlink( [ values %c ] );

done_testing;
