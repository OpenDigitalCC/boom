use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Error;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;

# docs/specs/core-66.md on the strict fake: core.note posts an internal note (subtype Note, no mail) through the
# model's message_post and refuses a model without a chatter; core.set and core.import take note=, planned after
# each write and posted only when that write was done (a skipped, held, failed or since-made record gets none).

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }
sub code_of ($e) { ref $e && $e->can('code') ? ( $e->code // '' ) : '' }
sub msg_of ($e)  { ref $e && $e->can('message') ? $e->message : "$e" }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'stock.picking' => {
        id => { type => 'integer', store => 1 }, name => $c->(), display_name => { type => 'char', store => 0 }, origin => $c->(),
        message_ids => { type => 'one2many', relation => 'mail.message', store => 1 },
    },
    'res.partner.bank' => { id => { type => 'integer', store => 1 }, acc_number => $c->(), display_name => { type => 'char', store => 0 } },
    'mail.message' => {
        model => $c->(), res_id => { type => 'integer', store => 1 }, body => { type => 'html', store => 1 }, message_type => $c->(),
        subtype_xmlid => $c->(), author_id => { type => 'integer', store => 1 }, partner_ids => { type => 'many2many', relation => 'res.partner', store => 1 },
    },
    'mail.mail' => { mail_message_id => { type => 'integer', store => 1 }, recipient_partner_id => { type => 'integer', store => 1 } },
);
sub make_fake ($series = 16) {
    return Odoo::Test::FakeOdoo->new( series => $series, fields => \%fields, records => {
        'stock.picking' => [ map { { id => $_, name => "WH/IN/0000$_", display_name => "WH/IN/0000$_", origin => "P0$_", follower_partner_ids => [ 40 + $_ ] } } 1 .. 3 ],
        'res.partner.bank' => [ { id => 1, acc_number => 'GB00 0000', display_name => 'GB00 0000' } ],
    } );
}
sub ctx_for ($fake, %conf) {
    return Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs", %conf ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
}
sub run_op ($fake, $op, %p) { $reg->class_for($op)->new( ctx => ctx_for($fake), params => \%p )->run }
sub apply ($fake, $plan, %o) {
    my $dir = tempdir( DIR => $tmp );
    $plan->save("$dir/plan.json");    # resume reads the plan beside its journal
    return Odoo::Ops::Runner->apply( ctx_for( $fake, allow_writes => 1, approval => 'none' ), $plan, dir => $dir, %o );
}
sub counts ($res) { my $c = $res->to_hash->{counts}; return { map { $_ => $c->{$_} } grep { $c->{$_} } keys %$c } }
sub journal ($res) { my ( undef, $l ) = Odoo::Ops::Journal->read( $res->to_hash->{journal} ); return $l }
sub messages ($fake) { [ map { $fake->record( 'mail.message', $_ ) } @{ $fake->all_ids('mail.message') } ] }
sub mails ($fake) { scalar @{ $fake->all_ids('mail.mail') } }
# the order of the object calls that wrote or posted, as "model.method"
sub writes_in_order ($fake) { [ map { "$_->[5].$_->[6]" } grep { $_->[6] =~ /\A(?:write|create|message_post)\z/ } @{ $fake->object_calls } ] }

ok( $reg->class_for('core.note'), 'core.note is registered' );
ok( $reg->class_for('core.note')->writes, '... and writes' );

# ---- core.note on two pickings, on 16 and 19 ------------------------------------------------------------------------------
for my $series ( 16, 19 ) {
    subtest "core.note on $series" => sub {
        my $f = make_fake($series);
        my $plan = run_op( $f, 'core.note', model => 'stock.picking', ids => [ 1, 2 ], body => "Instructed by the warehouse lead, 14/12\n<checked>" );
        is_deeply( $plan->buckets, { note => 2 }, 'two notes planned' );
        my @ch = @{ $plan->changes };
        is_deeply( [ map { [ @{$_}{qw(action model id method)} ] } @ch ], [ [ 'call', 'stock.picking', 1, 'message_post' ], [ 'call', 'stock.picking', 2, 'message_post' ] ],
            'each a message_post on its picking' );
        like( $ch[0]{line}, qr/internal note on stock\.picking 1 \(WH\/IN\/00001\): "Instructed by the warehouse lead, 14\/12 <checked>"/, 'the plan names the record and the body' );
        is( $ch[0]{kwargs}{subtype_xmlid}, 'mail.mt_note', 'as an internal note' );
        is( $ch[0]{kwargs}{message_type}, 'comment', 'a comment' );
        ok( !exists $ch[0]{kwargs}{partner_ids}, 'naming no partner' );
        is( $ch[0]{kwargs}{body}, '<p>Instructed by the warehouse lead, 14/12<br>&lt;checked&gt;</p>', 'the text escaped, its new line a break' );
        if   ( $series >= 17 ) { ok( $ch[0]{kwargs}{body_is_html}, 'body_is_html on 17 and later, so Odoo keeps the markup' ) }
        else                   { ok( !exists $ch[0]{kwargs}{body_is_html}, '16 takes no body_is_html' ) }
        is( scalar @{ messages($f) }, 0, 'the plan posts nothing' );

        my $res = apply( $f, $plan );
        ok( $res->ok, 'applied' ) or diag explain $res->to_hash->{failed_changes};
        is( $res->verified, 2, 'both read back as a comment on their picking' );
        my @m = @{ messages($f) };
        is( scalar @m, 2, 'two messages' );
        is_deeply( [ map { [ @{$_}{qw(model res_id message_type subtype_xmlid)} ] } @m ],
            [ [ 'stock.picking', 1, 'comment', 'mail.mt_note' ], [ 'stock.picking', 2, 'comment', 'mail.mt_note' ] ], 'internal notes on pickings 1 and 2' );
        is( $m[0]{body}, '<p>Instructed by the warehouse lead, 14/12<br>&lt;checked&gt;</p>', 'the body as planned, not escaped again' );
        is( mails($f), 0, 'no mail queued, though each picking has a follower' );
        my @j = grep { $_->{action} eq 'call' } @{ journal($res) };
        like( "$j[0]{returned}", qr/\A\d+\z|ARRAY/, 'the journal holds the message id Odoo answered' );
    };
}

# a comment to the followers would queue mail on the fake: the no-mail check above is a real one
{
    my $f = make_fake();
    $f->call( 'object', 'execute_kw', 'd', 2, 'k', 'stock.picking', 'message_post', [ [1] ], { body => 'x', message_type => 'comment', subtype_xmlid => 'mail.mt_comment' } );
    is( mails($f), 1, 'the fake queues a mail for a follower of a public comment' );
}

# ---- refusals and holds ------------------------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $e = caught { run_op( $f, 'core.note', model => 'res.partner.bank', id => 1, body => 'x' ) };
    is( code_of($e), 'no-chatter', 'a model without a chatter is refused' );
    like( msg_of($e), qr/res\.partner\.bank has no chatter \(it does not inherit mail\.thread\)/, '... naming the model' );
    is( scalar @{ messages($f) }, 0, '... and nothing is posted' );
    my $p = run_op( $f, 'core.note', model => 'stock.picking', ids => [ 1, 99 ], body => 'x' );
    is_deeply( $p->buckets, { note => 1, 'unknown-record' => 1 }, 'an id no record has is held' );
    like( msg_of( caught { run_op( $f, 'core.note', model => 'stock.picking', body => 'x' ) } ), qr/give exactly one of id and ids/, 'a record is named' );
    like( msg_of( caught { run_op( $f, 'core.note', model => 'stock.picking', id => 1, body => '  ' ) } ), qr/body is empty/, 'an empty body is refused' );
    my $h = run_op( $f, 'core.note', model => 'stock.picking', id => 1, body => '<b>kept</b>', html => 1 );
    is( $h->changes->[0]{kwargs}{body}, '<b>kept</b>', 'html=1 sends the body as given' );
}

# ---- core.set with note: three records, one skipped ----------------------------------------------------------------------------
{
    my $f = make_fake(18);
    my @plans = map { run_op( $f, 'core.set', model => 'stock.picking', id => $_->[0], 'set.origin' => $_->[1], note => 'Origin corrected on the client\'s instruction' ) }
        [ 1, 'P01-fixed' ], [ 2, 'P02-fixed' ], [ 3, 'P03' ];
    is_deeply( [ map { $_->buckets } @plans ], [ { set => 1, note => 1 }, { set => 1, note => 1 }, { unchanged => 1 } ], 'two writes with a note each; the unchanged record gets none' );
    for my $i ( 0, 1 ) {
        my ( $w, $n ) = @{ $plans[$i]->changes };
        is_deeply( [ $w->{action}, $n->{action}, $n->{method} ], [ 'write', 'call', 'message_post' ], "plan $i: the write, then the note" );
        is( $n->{follows}, $w->{seq}, '... the note follows the write' );
        ok( $n->{support}, '... as a support change (one record, one input row)' );
        is( $n->{id}, $w->{id}, '... on the same record' );
    }
    is( $plans[0]->summary->{input_count} // 1, 1, 'the input is one record' );
    my @res = map { apply( $f, $_ ) } @plans;
    ok( ( !grep { !$_->ok } @res ), 'all three applied' );
    is_deeply( writes_in_order($f), [ 'stock.picking.write', 'stock.picking.message_post', 'stock.picking.write', 'stock.picking.message_post' ], 'two writes, two notes, each note after its write' );
    my @m = @{ messages($f) };
    is_deeply( [ map { $_->{res_id} } @m ], [ 1, 2 ], 'the notes are on the two written pickings' );
    is( $f->record( 'stock.picking', 1 )->{origin}, 'P01-fixed', 'the write was made' );
    is( mails($f), 0, 'no mail' );
    is_deeply( [ map { $_->{outcome} } @{ journal( $res[0] ) } ], [ 'done', 'done' ], 'the journal: write done, note done' );
}

# ---- a write that fails posts no note --------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.set', model => 'stock.picking', id => 1, 'set.origin' => 'X', note => 'n' );
    $f->{fail}{'stock.picking.write'} = Odoo::Error->new( kind => 'fault', message => 'ValidationError: not now' );
    my $res = apply( $f, $plan );
    is_deeply( counts($res), { failed => 1, not_attempted => 1 }, 'the write fails and the run stops before the note' );
    is( scalar @{ messages($f) }, 0, 'no note' );
    my $again = apply( $f, run_op( $f, 'core.set', model => 'stock.picking', id => 1, 'set.origin' => 'X', note => 'n' ), continue_on_error => 1 );
    is_deeply( counts($again), { failed => 1, skipped => 1 }, 'carrying on past the failure, the note is skipped' );
    like( ( grep { $_->{action} eq 'call' } @{ journal($again) } )[0]{reason}, qr/change 1, which this one follows, ended failed; nothing was sent/, '... with the reason' );
    is( scalar @{ messages($f) }, 0, '... and posts nothing' );

    # resume: the write carried, the note after it
    delete $f->{fail}{'stock.picking.write'};
    my $rp = Odoo::Ops::Runner->resume_plan( ctx_for($f), $res->to_hash->{journal} );
    my @rc = @{ $rp->changes };
    is_deeply( [ map { $_->{action} } @rc ], [ 'write', 'call' ], 'resume carries the write and its note' );
    is( $rc[1]{follows}, $rc[0]{seq}, '... the note following the write in the new plan' );
    my $rr = apply( $f, $rp );
    ok( $rr->ok, 'the resume applies' ) or diag explain $rr->to_hash->{failed_changes};
    is( scalar @{ messages($f) }, 1, '... and posts the note after the write' );

    # the note fails, the write was done: resume carries the note alone, on the same record
    my $f2 = make_fake();
    $f2->{fail}{'stock.picking.message_post'} = Odoo::Error->new( kind => 'fault', message => 'ValueError: no email' );
    my $r2 = apply( $f2, run_op( $f2, 'core.set', model => 'stock.picking', id => 2, 'set.origin' => 'Y', note => 'n' ) );
    is_deeply( counts($r2), { done => 1, failed => 1 }, 'a note Odoo refuses fails after the write' );
    delete $f2->{fail}{'stock.picking.message_post'};
    my $rp2 = Odoo::Ops::Runner->resume_plan( ctx_for($f2), $r2->to_hash->{journal} );
    is_deeply( [ map { [ $_->{action}, $_->{id}, exists $_->{follows} ? 1 : 0 ] } @{ $rp2->changes } ], [ [ 'call', 2, 0 ] ], 'resume carries the note alone, its write done before' );
    ok( apply( $f2, $rp2 )->ok, '... and posts it' );
}

# ---- core.set: a model without a chatter ---------------------------------------------------------------------------------------
{
    my $f = make_fake();
    my $e = caught { run_op( $f, 'core.set', model => 'res.partner.bank', id => 1, 'set.acc_number' => 'GB11', note => 'n' ) };
    is( code_of($e), 'no-chatter', 'a note on a model without a chatter is refused' );
    like( msg_of($e), qr/core\.set: res\.partner\.bank has no chatter/, '... naming the model' );
    my $p = run_op( $f, 'core.set', model => 'res.partner.bank', id => 1, 'set.acc_number' => 'GB11', note => 'n', note_optional => 1 );
    is_deeply( $p->buckets, { set => 1 }, 'note_optional: the write alone' );
    ok( ( grep { /note: res\.partner\.bank has no chatter .*the write goes ahead without it \(note_optional\)/ } @{ $p->notes } ), '... and the plan says so' );
    is_deeply( run_op( $f, 'core.set', model => 'res.partner.bank', id => 1, 'set.acc_number' => 'GB11' )->buckets, { set => 1 }, 'without note nothing is asked of the chatter' );
}

# ---- core.import with note: one note per written row -----------------------------------------------------------------------------
{
    my $f = make_fake(19);
    my $plan = run_op( $f, 'core.import', model => 'stock.picking', key => ['name'], on_match => 'overwrite', note => 'Loaded from the receipts sheet',
        records => [
            { name => 'WH/IN/00001', origin => 'P01-new' },    # update
            { name => 'WH/IN/00002', origin => 'P02' },        # unchanged
            { name => 'WH/IN/00009', origin => 'P09' },        # create
            { name => '', origin => 'P10' },                   # held: no key
        ] );
    is_deeply( $plan->buckets, { update => 1, unchanged => 1, create => 1, 'no-key' => 1, note => 2 }, 'two written rows, two notes; the skipped and held rows none' );
    my @ch = @{ $plan->changes };
    my @order = map { $_->{action} eq 'call' ? 'note' : $_->{action} } grep { $_->{action} ne 'hold' && $_->{action} ne 'skip' } @ch;
    is_deeply( \@order, [qw(write note create note)], 'each note straight after its write' );
    my ($cn) = grep { $_->{action} eq 'call' && $_->{id_ref} } @ch;
    my ($cr) = grep { $_->{action} eq 'create' } @ch;
    ok( $cn && $cr->{ref} && $cn->{id_ref} eq $cr->{ref}, 'the created record\'s note names it by the create\'s ref' );
    is( $cn->{follows}, $cr->{seq}, '... and follows the create' );
    my $res = apply( $f, $plan );
    ok( $res->ok, 'applied' ) or diag explain $res->to_hash->{failed_changes};
    is( $res->verified, 4, 'every change read back, the notes included' );
    my $made = $res->to_hash->{created}{'stock.picking'}[0];
    is_deeply( [ map { $_->{res_id} } @{ messages($f) } ], [ 1, $made ], 'one note on the updated picking, one on the new one' );
    is( mails($f), 0, 'no mail' );
    my ($jn) = grep { $_->{action} eq 'call' && $_->{id_ref} } @{ journal($res) };
    is( $jn->{id}, $made, 'the journal names the record the note was posted on' );
}

# a record made since planning is reused, not written: its note is not posted
{
    my $f = make_fake();
    my $plan = run_op( $f, 'core.import', model => 'stock.picking', key => ['name'], note => 'n', records => [ { name => 'WH/IN/00007', origin => 'P07' } ] );
    $f->insert( 'stock.picking', { name => 'WH/IN/00007', origin => 'someone else' } );
    my $res = apply( $f, $plan );
    is_deeply( counts($res), { skipped => 2 }, 'the create finds the record and is skipped, and so is its note' );
    is( scalar @{ messages($f) }, 0, 'nothing posted on a record this plan did not write' );
}

# core.import: a model without a chatter
{
    my $f = make_fake();
    my %p = ( model => 'res.partner.bank', key => ['acc_number'], note => 'n', records => [ { acc_number => 'GB22' } ] );
    is( code_of( caught { run_op( $f, 'core.import', %p ) } ), 'no-chatter', 'core.import refuses a note on a model without a chatter' );
    my $p = run_op( $f, 'core.import', %p, note_optional => 1 );
    is_deeply( $p->buckets, { create => 1 }, 'note_optional: the rows without a note' );
    ok( ( grep { /res\.partner\.bank has no chatter .*written without it \(note_optional\)/ } @{ $p->notes } ), '... and the plan says so' );
}

# a follows that names no earlier change is refused when the change is added
{
    my $p = Odoo::Ops::Plan->new( op => 't', instance => {} );
    like( msg_of( caught { $p->add( bucket => 'b', action => 'call', model => 'm', id => 1, method => 'x', follows => 3 ) } ), qr/follows '3' is not the number of an earlier change/, 'follows is checked' );
}

done_testing;
