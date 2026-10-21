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
use Odoo::Ops::Registry;
use Odoo::Test::ReconFixture;

# acct-40 G-1 and G-2: core.group (Odoo's read_group as a read operation: groupby with date granularity, aggregates, the
# group's own domain, orderby, limit, offset) and the paging of core.read (offset and total), on a fake that keeps the row
# shape met live on 16 and 18 (t/lib/Odoo/Test/FakeOdoo.pm).

my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/runs";
my $reg = Odoo::Ops::Registry->new;
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : $@ }

for my $series ( 16, 18 ) {
    note "=== series $series";
    my ( $fake, $fx ) = Odoo::Test::ReconFixture->fake( series => $series );
    my $other = $fake->insert( 'res.partner', { name => 'Other Ltd' } );
    # seven items: four in October for the buyer (two accounts), two in September for the buyer, one in October for Other
    my %made;
    my $add = sub ($key, %o) {
        my $id = $fx->item(%o);
        my $l  = $fx->line($id);
        $l->{date} = $o{date};
        $l->{partner_id} = $o{partner} if $o{partner};
        $made{$key} = $id;
    };
    $add->( a => debit  => 100, date => '2026-10-02' );
    $add->( b => credit => 40,  date => '2026-10-09' );
    $add->( c => debit  => 15,  date => '2026-10-20', account => $fx->{sales} );
    $add->( d => debit  => 10,  date => '2026-10-21', account => $fx->{sales} );
    $add->( e => debit  => 5,   date => '2026-09-02' );
    $add->( f => debit  => 7,   date => '2026-09-30' );
    $add->( g => debit  => 3,   date => '2026-10-05', partner => $other );

    my $ctx = Odoo::Ops::Context->new(
        config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
        credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
    my $run = sub (%p) { $reg->class_for('core.group')->new( ctx => $ctx, params => {%p} )->run };
    my $read = sub (%p) { $reg->class_for('core.read')->new( ctx => $ctx, params => {%p} )->run };

    # --- core.group
    my $c = $reg->class_for('core.group');
    ok( !$c->writes, 'core.group is a read operation' );
    is( $c->pack, undef, '... of no pack' );
    my $r = $run->( model => 'account.move.line', groupby => 'partner_id,date:month', fields => 'balance:sum' );
    is( $r->{count}, 3, 'by partner and month: three groups' ) or diag explain $r;
    my ($oct) = grep { $_->{partner_id}[0] == $fx->{partner} && $_->{'date:month'} eq 'October 2026' } @{ $r->{rows} };
    is( $oct->{__count}, 4, '... the buyer\'s October holds four items' );
    is( $oct->{balance}, 100 - 40 + 15 + 10, '... and sums to their balance' );
    is_deeply( $oct->{__range}{'date:month'}, { from => '2026-10-01', to => '2026-11-01' }, '... with the month\'s range' );
    ok( ref $oct->{__domain} eq 'ARRAY' && @{ $oct->{__domain} }, '... and the domain that selects the group' );
    is( $oct->{partner_id}[1], 'OOM Buyer Ltd', '... a many2one as [id, label]' );
    is_deeply( $r->{groupby}, [ 'partner_id', 'date:month' ], '... the answer names the grouping' );
    is_deeply( $r->{aggregates}, ['balance:sum'], '... and the aggregates' );

    my $plain = $run->( model => 'account.move.line', groupby => 'account_id', domain => [ [ 'partner_id', '=', $fx->{partner} ] ] );
    is( $plain->{count}, 2, 'a domain narrows what is grouped: two accounts for the buyer' );
    ok( !grep( { exists $_->{balance} } @{ $plain->{rows} } ), 'no fields asked: only the group, its size and its domain' ) or diag explain $plain->{rows};
    is_deeply( [ map { $_->{__count} } @{ $plain->{rows} } ], [ 4, 2 ], '... sizes' ) or diag explain $plain->{rows};

    my $cnt = $run->( model => 'account.move.line', groupby => 'account_id', fields => 'id:count' );
    if ( $series == 18 ) { ok( exists $cnt->{rows}[0]{id}, '18: id:count is read under id' ) }
    else                 { ok( !exists $cnt->{rows}[0]{id} && $cnt->{rows}[0]{__count}, '16: id:count adds nothing, __count is the size' ) }

    my $ord = $run->( model => 'account.move.line', groupby => 'account_id', fields => 'balance:sum', orderby => 'balance desc' );
    ok( $ord->{rows}[0]{balance} >= $ord->{rows}[1]{balance}, 'orderby balance desc puts the larger sum first' ) or diag explain $ord->{rows};
    my $lim = $run->( model => 'account.move.line', groupby => 'account_id', limit => 1 );
    is( $lim->{count}, 1, 'limit 1: one group' );
    ok( $lim->{limit_reached}, '... limit_reached says there may be more' );
    my $off = $run->( model => 'account.move.line', groupby => 'account_id', limit => 5, offset => 1 );
    is( $off->{count}, 1, 'offset 1 skips the first group' );
    ok( !$off->{limit_reached}, '... and the limit was not reached' );

    # --- refusals
    my $e = caught { $run->( model => 'account.move.line', groupby => 'nonesuch' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /no field 'nonesuch'/, 'a field the model lacks: usage, naming it' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'account_id', fields => 'balance:median' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /aggregate is one of/, 'an aggregate Odoo has no: usage' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'account_id', fields => 'balance' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /field:aggregate/, 'a field with no aggregate: usage, saying the form' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'date:fortnight' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /granularity/, 'an unknown granularity: usage' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'name:month' ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /no granularity/, 'a granularity on a char field: usage' );
    $e = caught { $run->( model => 'account.move.line', groupby => '' ) };
    ok( $e && $e->kind eq 'usage', 'no groupby: usage' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'account_id', domain => 'x' ) };
    ok( $e && $e->kind eq 'usage', 'a domain that is not a list: usage' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'account_id', limit => 0 ) };
    ok( $e && $e->kind eq 'usage', 'limit 0: usage' );
    $e = caught { $run->( model => 'account.move.line', groupby => 'account_id', context => { colour => 'red' } ) };
    ok( $e && $e->kind eq 'usage' && $e->message =~ /colour/, 'a context key off the list: usage, naming it' );
    $e = caught { $run->( model => 'Not A Model', groupby => 'x' ) };
    ok( $e && $e->kind eq 'usage', 'a model name that is none: usage' );
    my @calls = grep { $_->[6] eq 'read_group' } @{ $fake->object_calls };
    ok( @calls, 'the read went to read_group' );
    ok( !( grep { ref $_->[8] eq 'HASH' && exists $_->[8]{lazy} && $_->[8]{lazy} } @calls ), '... with lazy off' );

    # --- core.read paging
    my $mine = [ [ 'partner_id', '=', $fx->{partner} ] ];
    my $first = $read->( model => 'account.move.line', domain => $mine, fields => 'id', order => 'id', limit => 3 );
    ok( !exists $first->{total} && !exists $first->{offset}, 'core.read with no offset and no total answers as before' );
    my $t = $read->( model => 'account.move.line', domain => $mine, fields => 'id', order => 'id', limit => 3, total => 1 );
    is( $t->{total}, 6, 'total=1 adds total, the whole domain\'s size' );
    is( $t->{count}, 3, '... count stays the rows of this answer' );
    my @seen;
    my $pages = 0;
    for ( my $o = 0 ; ; $o += 3 ) {
        my $p = $read->( model => 'account.move.line', domain => $mine, fields => 'id', order => 'id', limit => 3, offset => $o, total => 1 );
        $pages++;
        is( $p->{total}, 6, "offset $o: total is the whole domain's" );
        push @seen, map { $_->{id} } @{ $p->{rows} };
        last if $o + $p->{count} >= $p->{total};
    }
    is( $pages, 2, 'six items at three a page: two pages' );
    is_deeply( \@seen, [ sort { $a <=> $b } @seen ], '... in order' );
    is( scalar( keys %{ { map { $_ => 1 } @seen } } ), 6, '... none twice, none missed' );
    my $past = $read->( model => 'account.move.line', domain => $mine, fields => 'id', order => 'id', limit => 3, offset => 6 );
    is( $past->{count}, 0, 'an offset past the end: no rows' );
    is( $past->{total}, 6, '... and total still says six' );
    is( $past->{offset}, 6, '... and the offset skipped' );
    $e = caught { $read->( model => 'account.move.line', fields => 'id', offset => -1 ) };
    ok( $e && $e->kind eq 'usage', 'a negative offset: usage' );
    is_deeply( $reg->class_for('core.read')->new( ctx => $ctx, params => { model => 'account.move.line', total => 1 } )->scope_for('read'), { 'account.move.line' => [ 'search_read', 'search_count' ] }, 'the scope adds search_count only when a total is asked' );
    is_deeply( $reg->class_for('core.read')->new( ctx => $ctx, params => { model => 'account.move.line' } )->scope_for('read'), { 'account.move.line' => ['search_read'] }, '... and is search_read otherwise' );
}

done_testing;
