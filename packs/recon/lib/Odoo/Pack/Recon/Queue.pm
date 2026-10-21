package Odoo::Pack::Recon::Queue;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Ops::Pack;
use Odoo::Pack::Recon::Common;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::Queue - recon.queue: the unreconciled bank statement lines

=head1 DESCRIPTION

The statement lines waiting to be reconciled (C<is_reconciled> false), newest first, filtered by journal, date range, sign,
amount band (on the absolute amount), partner and text (the label, the bank's partner name or the note). Each line has its date, label,
note, reference, partner, the bank's partner name, account number, transaction type, amount, residual, journal, the
check flag and its normalised label (the rule is in L<Odoo::Pack::Recon::Common/norm_label>). The answer also holds the count and
total per journal over the whole filter, so a page can show how much waits where. Nothing is written, and no
line is opened in a way that could reconcile it: the lines are read as records.

=cut

sub op_name ($class) { 'recon.queue' }
sub summary ($class) { 'The unreconciled bank statement lines: date, label, note, partner, amount, residual, check flag, normalised label; the count and total per journal' }
sub params ($class) {
    return {
        journal    => { type => 'int',  help => 'only this journal (id)' },
        date_from  => { type => 'str',  help => 'statement lines dated on or after this day (YYYY-MM-DD)' },
        date_to    => { type => 'str',  help => 'statement lines dated on or before this day (YYYY-MM-DD)' },
        sign       => { type => 'str',  default => 'both', help => 'in (money received), out (money paid) or both' },
        amount_min => { type => 'str',  help => 'the absolute amount is at least this' },
        amount_max => { type => 'str',  help => 'the absolute amount is at most this' },
        partner    => { type => 'int',  help => 'only this partner (id)' },
        text       => { type => 'str',  help => 'the label, the bank\'s partner name or the note contains this (case-insensitive)' },
        tokens     => { type => 'bool', default => 0, help => 'add each line\'s tokens (the letter-only words and Odoo 16\'s own matching tokens)' },
        sort       => { type => 'str',  default => 'date', help => 'date, amount or label' },
        asc        => { type => 'bool', default => 0, help => 'oldest, smallest or first first (default: newest, largest or last first)' },
        limit      => { type => 'int',  default => 80, help => 'lines in the answer (1-1000)' },
        offset     => { type => 'int',  default => 0, help => 'lines to skip, to page (the order ends in id)' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Recon::Common::scope( Odoo::Pack::Recon::Common::S_LINES(), Odoo::Ops::Pack->needs( 'core.group', model => 'account.bank.statement.line' )->{read} );
}
sub fields ($class) {
    return [
        { name => 'series',   meaning => 'The Odoo series read (16 or 18)' },
        { name => 'count',    meaning => 'How many unreconciled lines match the filter (all pages)' },
        { name => 'limit',    meaning => 'The page size asked' },
        { name => 'offset',   meaning => 'Lines skipped' },
        { name => 'rows',     meaning => 'One object per line: line, date, label, note, reference, partner (id or null), partner_name, bank_partner_name, account_number, transaction_type, amount, residual, currency, journal, journal_name, move, reconciled, to_check (16: the flag; null on 18), checked (18: the flag; null on 16), label_norm' },
        { name => 'journals', meaning => 'One object per journal over the whole filter: journal, name, count and total (the sum of the amounts)' },
        { name => 'total',    meaning => 'count and amount (the sum) over the whole filter' },
        { name => 'normalisation', meaning => 'The rule that makes label_norm, in words' },
    ];
}

my $RULE = 'lower case; dates become <date>, amounts with two decimals <amt>, other runs of three or more digits <n>; every other character that is not a letter or digit becomes a space; spaces collapse';

sub report ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my $bad    = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "recon.queue: $why", fix => 'oom-ops describe recon.queue lists the parameters' ) };
    my ( $limit, $offset ) = ( $self->param('limit'), $self->param('offset') );
    $bad->('limit is 1 to 1000') if $limit < 1 || $limit > 1000;
    $bad->('offset is 0 or more') if $offset < 0;
    my $sign = $self->param('sign');
    $bad->('sign is in, out or both') if $sign !~ /\A(?:in|out|both)\z/;
    my $sort = $self->param('sort');
    $bad->('sort is date, amount or label') if $sort !~ /\A(?:date|amount|label)\z/;
    for my $d (qw(date_from date_to)) {
        my $v = $self->param($d);
        $bad->("$d must be YYYY-MM-DD") if defined $v && $v !~ /\A\d{4}-\d{2}-\d{2}\z/;
    }
    for my $a (qw(amount_min amount_max)) {
        my $v = $self->param($a);
        $bad->("$a must be a number") if defined $v && $v !~ /\A-?\d+(?:\.\d+)?\z/;
    }

    my @dom = ( [ 'is_reconciled', '=', JSON::PP::false ] );
    push @dom, [ 'journal_id', '=', $self->param('journal') ] if defined $self->param('journal');
    push @dom, [ 'date', '>=', $self->param('date_from') ] if defined $self->param('date_from');
    push @dom, [ 'date', '<=', $self->param('date_to') ] if defined $self->param('date_to');
    push @dom, [ 'partner_id', '=', $self->param('partner') ] if defined $self->param('partner');
    push @dom, [ 'amount', '>', 0 ] if $sign eq 'in';
    push @dom, [ 'amount', '<', 0 ] if $sign eq 'out';
    # the band is on the absolute amount: a received amount in [min, max], a paid one in [-max, -min]
    my ( $lo, $hi ) = ( $self->param('amount_min'), $self->param('amount_max') );
    if ( defined $lo || defined $hi ) {
        my @pos = ( ( defined $lo ? ( [ 'amount', '>=', 0 + $lo ] ) : () ), ( defined $hi ? ( [ 'amount', '<=', 0 + $hi ] ) : () ) );
        my @neg = ( ( defined $hi ? ( [ 'amount', '>=', -$hi ] ) : () ), ( defined $lo ? ( [ 'amount', '<=', -$lo ] ) : () ) );
        if    ( $sign eq 'in' )  { push @dom, @pos }
        elsif ( $sign eq 'out' ) { push @dom, @neg }
        else {
            my @p = map { $_ } @pos;
            push @dom, '|', ( @p > 1 ? ( '&', @p ) : @p ), ( @neg > 1 ? ( '&', @neg ) : @neg );
        }
    }
    if ( defined( my $t = $self->param('text') ) ) {
        push @dom, '|', '|', [ 'payment_ref', 'ilike', $t ], [ 'partner_name', 'ilike', $t ], [ 'narration', 'ilike', $t ] if length $t;
    }
    my $dir   = $self->param('asc') ? 'asc' : 'desc';
    my $field = { date => 'date', amount => 'amount', label => 'payment_ref' }->{$sort};
    my $order = "$field $dir, id $dir";

    my $m     = $self->client->model('account.bank.statement.line');
    my $count = $m->count( \@dom );
    my $rows  = $m->search_read( \@dom, [ $C->st_fields($series) ], order => $order, limit => $limit, ( $offset ? ( offset => $offset ) : () ) );
    my $g = Odoo::Ops::Pack->group( $self, model => 'account.bank.statement.line', domain => \@dom, groupby => 'journal_id', fields => 'amount:sum', limit => 200 );
    my @journals = map { +{
        journal => idof( $_->{journal_id} ), name => text( labelof( $_->{journal_id} ) ),
        count => 0 + ( $_->{__count} // 0 ), total => money( $_->{amount} ),
    } } @{ $g->{rows} };
    my $sum = 0;
    $sum += $_->{total} for @journals;
    return {
        series => 0 + $series, count => 0 + $count, limit => 0 + $limit, offset => 0 + $offset,
        rows => [ map { $C->st_row( $_, $series, tokens => $self->param('tokens') ) } @$rows ],
        journals => \@journals, total => { count => 0 + $count, amount => 0 + sprintf( '%.2f', $sum ) }, normalisation => $RULE,
    };
}

1;
