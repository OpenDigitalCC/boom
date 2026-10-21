use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP ();
use lib 't/lib';

use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Pack;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;
use Odoo::Test::ReconFixture;
use Odoo::Test::MailFixture;

# acct-40: what a pack calls. A pack (recon, credit) reads groups and pages through Odoo::Ops::Pack->group and ->page,
# plans reconciliations with ->reconcile, ->unreconcile and ->statement_undo, sends a template with ->mail, and declares
# what it calls from ->needs. The changes are the core operations' own, so the apply, the journal and the revert are theirs.

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
sub put ( $path, $text ) { make_path( ( $path =~ m{\A(.*)/[^/]+\z} )[0] ); open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh }
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

my $root = "$tmp/packs";
put( "$root/acct/pack.yaml", "name: acct\nversion: 1.0.0\noom_min: \"0.30\"\nnamespace: Odoo::Pack::Acct\nseries: [16, 18]\nsummary: composes the acct-40 pieces\n" );
put( "$root/acct/lib/Odoo/Pack/Acct/Queue.pm", <<'PM' );
package Odoo::Pack::Acct::Queue;
use strict; use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use parent 'Odoo::Ops::Operation';
use Odoo::Ops::Pack;
sub op_name { 'acct.queue' }
sub summary { 'the items of a partner, grouped by month, with the first page of each group' }
sub params { { partner => { type => 'int', required => 1 }, page => { type => 'int', default => 2 } } }
sub read_scope { { 'account.move.line' => [ 'read_group', 'search_read', 'search_count' ] } }
sub report ($self) {
    my $g = Odoo::Ops::Pack->group( $self, model => 'account.move.line', domain => [ [ 'partner_id', '=', $self->param('partner') ] ],
        groupby => 'date:month', fields => 'balance:sum' );
    my @out;
    for my $row ( @{ $g->{rows} } ) {
        my $pg = Odoo::Ops::Pack->page( $self, model => 'account.move.line', domain => $row->{__domain}, fields => 'id,balance', order => 'id',
            limit => $self->param('page'), total => 1 );
        push @out, { month => $row->{'date:month'}, balance => $row->{balance}, count => $row->{__count}, total => $pg->{total}, first => [ map { $_->{id} } @{ $pg->{rows} } ] };
    }
    return { months => \@out };
}
1;
PM
put( "$root/acct/lib/Odoo/Pack/Acct/Settle.pm", <<'PM' );
package Odoo::Pack::Acct::Settle;
use strict; use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use parent 'Odoo::Ops::Operation';
use Odoo::Ops::Pack;
sub op_name { 'acct.settle' }
sub summary { 'reconcile, unreconcile or undo a statement line' }
sub params { { lines => { type => 'list', required => 1 }, how => { type => 'str', default => 'reconcile' } } }
sub buckets { [ { name => 'matched', meaning => 'the items are reconciled' }, { name => 'unreconcile', meaning => 'the partials are removed' }, { name => 'undo', meaning => 'the statement line is put back' } ] }
sub holds { [ { name => 'not-reconciled', meaning => 'nothing to remove' }, { name => 'already-reconciled', meaning => 'already' }, { name => 'unknown-line', meaning => 'no such item' } ] }
sub read_scope { my %n = ( %{ Odoo::Ops::Pack->needs('account.reconcile')->{read} }, %{ Odoo::Ops::Pack->needs('account.unreconcile')->{read} }, %{ Odoo::Ops::Pack->needs('account.statement_undo')->{read} } ); \%n }
sub write_scope { my %n = ( %{ Odoo::Ops::Pack->needs('account.reconcile')->{write} }, %{ Odoo::Ops::Pack->needs('account.unreconcile')->{write} }, %{ Odoo::Ops::Pack->needs('account.statement_undo')->{write} } ); \%n }
sub plan ($self) {
    my $plan = $self->new_plan( input_count => 1 );
    my $how = $self->param('how');
    if    ( $how eq 'reconcile' )   { Odoo::Ops::Pack->reconcile( $self, $plan, lines => $self->param('lines'), bucket => 'matched' ) }
    elsif ( $how eq 'unreconcile' ) { Odoo::Ops::Pack->unreconcile( $self, $plan, lines => $self->param('lines') ) }
    else                            { Odoo::Ops::Pack->statement_undo( $self, $plan, lines => $self->param('lines') ) }
    return $plan;
}
1;
PM
put( "$root/acct/lib/Odoo/Pack/Acct/Remind.pm", <<'PM' );
package Odoo::Pack::Acct::Remind;
use strict; use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use parent 'Odoo::Ops::Operation';
use Odoo::Ops::Pack;
sub op_name { 'acct.remind' }
sub summary { 'send the reminder template on invoices' }
sub params { { invoices => { type => 'list', required => 1 }, template => { type => 'str', required => 1 } } }
sub buckets { [ { name => 'mail', meaning => 'the reminder is sent' } ] }
sub holds { [ { name => 'unknown-record', meaning => 'no such invoice' }, { name => 'unknown-template', meaning => 'no such template' }, { name => 'no-recipient', meaning => 'nobody to send to' } ] }
sub read_scope { Odoo::Ops::Pack->needs( 'core.mail', model => 'account.move' )->{read} }
sub write_scope { Odoo::Ops::Pack->needs( 'core.mail', model => 'account.move' )->{write} }
sub plan ($self) {
    my $plan = $self->new_plan( input_count => 0 );
    my $n = Odoo::Ops::Pack->mail( $self, $plan, model => 'account.move', records => $self->param('invoices'), template => $self->param('template') );
    $plan->set_input_count($n);
    return $plan;
}
1;
PM
put( "$root/acct/lib/Odoo/Pack/Acct/Bad.pm", <<'PM' );
package Odoo::Pack::Acct::Bad;
use strict; use warnings;
use Odoo::Ops::Documents::Reconcile;
1;
PM

# the lint: the pack uses the interface and nothing else
{
    my @bad = Odoo::Ops::Pack->lint_pack("$root/acct");
    is( scalar @bad, 1, 'the lint finds the one module that reaches into core' ) or diag explain \@bad;
    like( $bad[0], qr/Bad\.pm:\d+: uses Odoo::Ops::Documents::Reconcile, which is not in the pack contract/, '... and names it' );
    unlink "$root/acct/lib/Odoo/Pack/Acct/Bad.pm";
    is_deeply( [ Odoo::Ops::Pack->lint_pack("$root/acct") ], [], 'without it the pack passes the lint: group, page, reconcile, unreconcile, statement_undo, mail and needs are the interface' );
}

# needs: what a pack declares
{
    my $r = Odoo::Ops::Pack->needs('account.reconcile');
    is_deeply( $r->{write}, { 'account.move.line' => [ 'read', 'reconcile' ], 'account.partial.reconcile' => [ 'read', 'unlink' ] }, 'needs(account.reconcile): the writes, with read on each written model' );
    ok( $r->{read}{'account.move.line'} && $r->{read}{'account.account'}, '... and the reads' );
    is_deeply( Odoo::Ops::Pack->needs( 'core.group', model => 'x.y' ), { read => { 'x.y' => ['read_group'] }, write => {} }, 'needs(core.group, model): read_group on the model' );
    is_deeply( Odoo::Ops::Pack->needs( 'core.read', model => 'x.y', total => 1 )->{read}, { 'x.y' => [ 'search_count', 'search_read' ] }, 'needs(core.read, total): search_count too' );
    my $mail = Odoo::Ops::Pack->needs( 'core.mail', model => 'account.move', report_model => 'res.partner' );
    is_deeply( $mail->{read}{'res.partner'}, [qw(read search_read)], 'needs(core.mail, report_model): the report\'s model is read' );
    ok( $mail->{read}{'account.move'} && $mail->{write}{'mail.compose.message'} && $mail->{write}{'ir.attachment'}, '... and the composer is written' );
    my $e = caught { Odoo::Ops::Pack->needs('core.wizard') };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /not an operation a pack composes here/, 'an operation not on the list: usage' );
    $e = caught { Odoo::Ops::Pack->needs('core.mail') };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /needs model/, 'core.mail without a model: usage' );
}

my $reg = Odoo::Ops::Registry->new( cache_dir => "$tmp/cache", pack_dirs => [$root], packs => 1 );
is( ( $reg->refused )[0], undef, 'the pack loads' ) or diag explain [ $reg->refused ];
my $n = 0;
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub apply ($fake, $plan) {
    my $d = sprintf '%s/runs/%04d', $tmp, ++$n;
    mkdir $d;
    $plan->save("$d/plan.json");
    Odoo::Ops::Runs->index_plan( $d, $plan, now => time, by => 'tester' );
    return ( Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $d ), $d );
}
sub journal ($dir) { my ( undef, $ch ) = Odoo::Ops::Journal->read("$dir/journal.jsonl"); return @$ch }

for my $series ( 16, 18 ) {
    note "=== series $series";
    my ( $fake, $fx ) = Odoo::Test::ReconFixture->fake( series => $series );
    my @ids = map { $fx->item(%$_) } { debit => 100 }, { credit => 40 }, { debit => 10 }, { debit => 5 };
    $fx->line($_)->{date} = '2026-10-0' . $_ for @ids[ 0, 1, 2 ];
    $fx->line( $ids[3] )->{date} = '2026-09-02';

    # --- group and page
    my $q = run_op( $fake, 'acct.queue', partner => $fx->{partner}, page => 2 );
    is( scalar @{ $q->{months} }, 2, 'acct.queue: two months through Pack->group' ) or diag explain $q;
    my ($oct) = grep { $_->{month} eq 'October 2026' } @{ $q->{months} };
    is_deeply( [ @$oct{qw(count total balance)} ], [ 3, 3, 70 ], '... October: three items, total three, balance 70' );
    is( scalar @{ $oct->{first} }, 2, '... Pack->page read the first two of the group by its own domain' );

    # --- reconcile through the pack, then its revert and an unreconcile
    my $plan = run_op( $fake, 'acct.settle', lines => [ $ids[0], $ids[1] ] );
    is_deeply( $plan->buckets, { matched => 1 }, 'Pack->reconcile: the change lands in the bucket asked for' ) or diag explain $plan->buckets;
    is( $plan->changes->[0]{handler}, 'account.reconcile', '... it is account.reconcile\'s own change' );
    is( $plan->input_count, 1, '... counted once' );
    my ( $res, $dir ) = apply( $fake, $plan );
    ok( $res->ok && $res->verified == 1, 'it applies under the pack operation\'s declared scope' ) or diag explain $res->to_hash->{failed_changes};
    is( ( grep { ( $_->{action} // '' ) eq 'custom' } journal($dir) )[0]{returned}{outcome}, 'partial', '... and reads back as account.reconcile does' );
    my $rev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$dir/journal.jsonl" );
    my ( $rres ) = apply( $fake, $rev );
    ok( $rres->ok, 'oom-ops revert takes it back' ) or diag explain $rres->to_hash->{failed_changes};
    is( $fx->line( $ids[0] )->{amount_residual}, 100, '... the item is open again' );
    apply( $fake, run_op( $fake, 'acct.settle', lines => [ $ids[0], $ids[1] ] ) );
    my $un = run_op( $fake, 'acct.settle', lines => [ $ids[0] ], how => 'unreconcile' );
    is_deeply( $un->buckets, { unreconcile => 1 }, 'Pack->unreconcile plans the removal' );
    my ( $ures ) = apply( $fake, $un );
    ok( $ures->ok, '... and applies' );
    is( $fx->line( $ids[0] )->{amount_residual}, 100, '... the partial is gone' );
    my $held = run_op( $fake, 'acct.settle', lines => [ $ids[0] ], how => 'unreconcile' );
    is_deeply( $held->buckets, { 'not-reconciled' => 1 }, 'a hold of the core operation comes through the pack\'s plan' );
    is( $held->input_count, 1, '... and counts' );

    # --- the statement undo through the pack
    my $st = $fx->statement_line( label => 'S', reconciled => 1, payments => 1 );
    my ( $sres, $sdir ) = apply( $fake, run_op( $fake, 'acct.settle', lines => [$st], how => 'undo' ) );
    ok( $sres->ok, 'Pack->statement_undo applies' ) or diag explain $sres->to_hash->{failed_changes};
    my $srev = Odoo::Ops::Runner->revert_plan( ctx_for($fake), "$sdir/journal.jsonl" );
    is_deeply( $srev->buckets, { irreversible => 1 }, '... and its revert is held irreversible' );

    # --- the mail through the pack
    my ( $mfake, $mfx ) = Odoo::Test::MailFixture->fake( series => $series );
    my @inv = map { $mfx->invoice( name => "INV/2026/0000$_" ) } 1 .. 2;
    my $mp = run_op( $mfake, 'acct.remind', invoices => \@inv, template => 'account.email_template_edi_invoice' );
    is_deeply( $mp->buckets, { mail => 2 }, 'Pack->mail: one mail per record' );
    is( $mp->input_count, 2, '... counted by the rows it planned' );
    my ( $mres ) = apply( $mfake, $mp );
    ok( $mres->ok && $mres->verified == 2, '... and both are sent and verified' ) or diag explain $mres->to_hash->{failed_changes};
    my $mh = run_op( $mfake, 'acct.remind', invoices => [ $inv[0], 999 ], template => 'account.email_template_edi_invoice' );
    is_deeply( $mh->buckets, { mail => 1, 'unknown-record' => 1 }, 'holds of core.mail come through' );
}

done_testing;
