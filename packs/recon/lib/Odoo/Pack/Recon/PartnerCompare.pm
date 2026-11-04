package Odoo::Pack::Recon::PartnerCompare;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Text::CSV_XS ();
use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Recon::Items;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::PartnerCompare - recon.partner_compare: a partner's items against the partner's own statement

=head1 DESCRIPTION

The partner's items (L<Odoo::Pack::Recon::Items>, the same read as C<recon.partner_items>) set against the rows of the counterparty's statement the
caller supplies (C<rows>, or a CSV C<file>: date, reference, amount). Nothing is written, and nothing is decided: the tolerance and the date window are the caller's.

=over 4

=item * B<matched>: a statement row and an item with the same reference (the row's reference, or the item's number found inside it, compared in lower case without punctuation; the item's number, its reference and its label are tried), the amounts within C<tolerance> and the dates within C<window> days. Each item is used once; the closest amount, then date, wins.

=item * B<amount_differences>: the reference matches within the window and the amount is out of tolerance (the difference is given); or the reference matches and both are out.

=item * B<date_differences>: the reference and amount match and the date is outside the window.

=item * B<only_odoo>: items nothing on the statement matches. B<only_theirs>: statement rows no item matches.

=back

Both balances at the end date: Odoo's (opening balance plus the items in range) and the statement's (C<opening_theirs>, else Odoo's opening balance, said in the answer, plus its rows in
range). Their difference is explained by the lists: items only in Odoo, rows only on the statement, the amount differences and the difference of the opening balances;
what is not explained is shown as C<unexplained> (rounding, or rows outside the range). Rows outside the date range are listed apart.

C<statement_sign> C<same> compares amounts as they are (a customer's statement of what they owe: an invoice is positive in both); C<opposite> turns the statement's sign (a supplier's statement of what we owe: their
invoice is positive, ours is a payable item and negative).

=cut

sub op_name ($class) { 'recon.partner_compare' }
sub summary ($class) { 'A partner\'s items against the counterparty\'s statement (rows or a CSV): matched pairs, amount differences, items only in Odoo, rows only on the statement, and both balances at the end date' }
sub params ($class) {
    return {
        partner   => { type => 'int',  required => 1, help => 'the partner (id)' },
        kind      => { type => 'str',  default => 'both', help => 'receivable, payable or both' },
        date_from => { type => 'str',  help => 'items and statement rows dated on or after this day (YYYY-MM-DD)' },
        date_to   => { type => 'str',  help => 'items and statement rows dated on or before this day, and the day the balances are at (YYYY-MM-DD; default today)' },
        currency  => { type => 'str',  help => 'a currency code (EUR): only items in it' },
        tolerance => { type => 'str',  required => 1, help => 'amounts within this of each other match (0 for exact)' },
        window    => { type => 'int',  required => 1, help => 'dates within this many days of each other match (0 for the same day)' },
        statement_sign => { type => 'str', default => 'same', help => 'same or opposite: whether the statement shows amounts with the sign Odoo\'s items have' },
        opening_theirs => { type => 'str', help => 'the statement\'s balance before date_from; without it Odoo\'s opening balance is taken (and said)' },
        rows      => { type => 'rows', max => 5000, row => { date => 'str', reference => 'str?', amount => 'str', text => 'str?' }, help => 'the statement rows' },
        file      => { type => 'file', max_bytes => 5_000_000, help => 'the statement as a CSV file (--file file=PATH)' },
        col_date  => { type => 'str',  default => 'date', help => 'CSV: the date column (its header, or its number from 1)' },
        col_reference => { type => 'str', default => 'reference', help => 'CSV: the reference column' },
        col_amount => { type => 'str', default => 'amount', help => 'CSV: the amount column' },
        col_credit => { type => 'str', help => 'CSV: a credit column, when the statement has debit and credit columns (col_amount is then the debit column; the amount is debit minus credit)' },
        date_format => { type => 'str', default => 'ymd', help => 'ymd (2026-09-30), dmy (30/09/2026) or mdy' },
        decimal   => { type => 'str',  default => '.', help => 'the decimal separator of the amounts, . or ,' },
        delimiter => { type => 'str',  help => 'CSV: the separator (default: the first of , ; or tab the header holds)' },
        max_items => { type => 'int',  default => 5000, help => 'most items read' },
    };
}
sub read_scope ($class) { return Odoo::Pack::Recon::Items::scope() }
sub fields ($class) {
    return [
        { name => 'partner',   meaning => 'id and name' },
        { name => 'rule',      meaning => 'The matching rule and the tolerance, window and sign used, in words' },
        { name => 'counts',    meaning => 'items, rows, matched, amount_differences, date_differences, only_odoo, only_theirs, unreadable, out_of_range' },
        { name => 'matched',   meaning => 'Pairs: row (n, date, reference, amount) and item (item, number, date, balance, open_at_end, matching key), matched_on, amount_difference, days' },
        { name => 'amount_differences', meaning => 'Pairs as matched, with the amount difference (Odoo minus the statement)' },
        { name => 'date_differences',   meaning => 'Pairs as matched, with the days between them' },
        { name => 'only_odoo', meaning => 'Items with no statement row' },
        { name => 'only_theirs', meaning => 'Statement rows with no item' },
        { name => 'unreadable', meaning => 'Statement rows that could not be read: n and why' },
        { name => 'out_of_range', meaning => 'Statement rows outside the date range' },
        { name => 'balances',  meaning => 'ours and theirs (opening, closing, opening_assumed), difference, explained (only_odoo, only_theirs, amount_differences, within_tolerance, opening, total) and unexplained' },
    ];
}

# ---- days -------------------------------------------------------------------------------------------------------

sub _days ($iso) {
    my ( $y, $m, $d ) = $iso =~ /\A(\d{4})-(\d{2})-(\d{2})\z/ or return undef;
    $y -= $m <= 2;
    my $era = int( ( $y >= 0 ? $y : $y - 399 ) / 400 );
    my $yoe = $y - $era * 400;
    my $doy = int( ( 153 * ( $m + ( $m > 2 ? -3 : 9 ) ) + 2 ) / 5 ) + $d - 1;
    my $doe = $yoe * 365 + int( $yoe / 4 ) - int( $yoe / 100 ) + $doy;
    return $era * 146097 + $doe;
}
sub _valid_date ($iso) {
    my ( $y, $m, $d ) = $iso =~ /\A(\d{4})-(\d{2})-(\d{2})\z/ or return 0;
    return 0 if $m < 1 || $m > 12 || $d < 1 || $d > 31;
    my @len = ( 31, ( $y % 4 == 0 && ( $y % 100 != 0 || $y % 400 == 0 ) ? 29 : 28 ), 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 );
    return $d <= $len[ $m - 1 ] ? 1 : 0;
}

sub _date ($s, $fmt) {
    $s =~ s/\A\s+|\s+\z//g;
    my ( $y, $m, $d );
    if ( $s =~ /\A(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T].*)?\z/ ) { ( $y, $m, $d ) = ( $1, $2, $3 ) }
    elsif ( $s =~ m{\A(\d{1,2})[/.\-](\d{1,2})[/.\-](\d{2,4})\z} ) {
        my ( $a, $b, $c ) = ( $1, $2, $3 );
        $c += 2000 if length $c == 2;
        if ( $fmt eq 'mdy' ) { ( $m, $d, $y ) = ( $a, $b, $c ) }
        elsif ( $fmt eq 'dmy' ) { ( $d, $m, $y ) = ( $a, $b, $c ) }
        else { return undef }
    }
    else { return undef }
    my $iso = sprintf '%04d-%02d-%02d', $y, $m, $d;
    return _valid_date($iso) ? $iso : undef;
}

sub _amount ($s, $dec) {
    return undef if !defined $s;
    $s =~ s/\A\s+|\s+\z//g;
    return 0 if $s eq '';
    my $neg = 0;
    if ( $s =~ s/\A\((.*)\)\z/$1/ ) { $neg = 1 }
    $s =~ s/\s//g;
    $s =~ s/\A([A-Za-z]{3}|[\$\x{20ac}\x{a3}])//;
    $neg = 1 if $s =~ s/\A-// ;
    $s =~ s/-\z// and $neg = 1;
    $s =~ s/\A\+//;
    if ( $dec eq ',' ) { $s =~ s/\.//g; $s =~ s/,/./ } else { $s =~ s/,//g }
    return undef if $s !~ /\A\d+(?:\.\d+)?\z|\A\.\d+\z/;
    return $neg ? -$s : 0 + $s;
}

sub _norm ($s) { ( my $x = lc( $s // '' ) ) =~ s/[^a-z0-9]//g; return $x }

# ---- the statement ---------------------------------------------------------------------------------------------

sub _statement ($self) {
    my ( $rows, $file ) = ( $self->param('rows'), $self->param('file') );
    my $bad = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "recon.partner_compare: $why", fix => 'oom-ops describe recon.partner_compare lists the parameters' ) };
    $bad->('give the statement as rows or as a file') if !$rows && !$file;
    $bad->('give the statement as rows or as a file, not both') if $rows && $file;
    my ( $fmt, $dec ) = ( $self->param('date_format'), $self->param('decimal') );
    $bad->('date_format is ymd, dmy or mdy') if $fmt !~ /\A(?:ymd|dmy|mdy)\z/;
    $bad->('decimal is . or ,') if $dec !~ /\A[.,]\z/;
    my ( @ok, @bad );
    my $n = 0;
    my $take = sub ($date, $ref, $amt, $text, $num) {
        my $d = _date( $date // '', $fmt );
        my $a = _amount( $amt, $dec );
        if    ( !defined $d ) { push @bad, { n => $num, why => "the date '" . ( $date // '' ) . "' is not a $fmt date" } }
        elsif ( !defined $a ) { push @bad, { n => $num, why => "the amount '" . ( $amt // '' ) . "' is not a number" } }
        else { push @ok, { n => $num, date => $d, reference => $ref // '', amount => $a, text => $text // '' } }
    };
    if ($rows) {
        $n++, $take->( $_->{date}, $_->{reference}, $_->{amount}, $_->{text}, $n ) for @$rows;
        return ( \@ok, \@bad );
    }
    my $bytes = $file->{bytes};
    Odoo::Ops::check_input_text( $bytes, 'the statement file', 'recon.partner_compare' );
    $bytes =~ s/\A\xEF\xBB\xBF//;
    my $delim = $self->param('delimiter');
    if ( !defined $delim ) {
        ( my $head ) = split /\r?\n/, $bytes, 2;
        $head //= '';
        my %c = map { $_ => scalar( () = $head =~ /\Q$_\E/g ) } ( ',', ';', "\t" );
        ($delim) = sort { $c{$b} <=> $c{$a} || $a cmp $b } keys %c;
        $delim = ',' if !$c{$delim};
    }
    my $csv = Text::CSV_XS->new( { binary => 1, auto_diag => 0, sep_char => $delim, allow_whitespace => 1 } );
    open my $fh, '<:encoding(UTF-8)', \$bytes or $bad->('the file cannot be read');
    my $header = $csv->getline($fh) or $bad->('the file is empty');
    my %at;
    $at{ lc $header->[$_] =~ s/\A\s+|\s+\z//gr } = $_ for 0 .. $#$header;
    my $col = sub ($name) {
        return undef if !defined $name;
        return $name - 1 if $name =~ /\A\d+\z/ && $name >= 1 && $name <= @$header;
        return $at{ lc $name };
    };
    my ( $cd, $cr, $ca, $cc ) = ( $col->( $self->param('col_date') ), $col->( $self->param('col_reference') ), $col->( $self->param('col_amount') ), $col->( $self->param('col_credit') ) );
    $bad->( "the file has no column '" . $self->param('col_date') . "' for the date; its columns are " . join( ', ', @$header ) . ' (col_date names the right one)' ) if !defined $cd;
    $bad->( "the file has no column '" . $self->param('col_amount') . "' for the amount; its columns are " . join( ', ', @$header ) . ' (col_amount names the right one)' ) if !defined $ca;
    $bad->( "the file has no column '" . $self->param('col_credit') . "' for the credit" ) if defined $self->param('col_credit') && !defined $cc;
    my $line = 1;
    while ( my $r = $csv->getline($fh) ) {
        $line++;
        next if !grep { defined && length } @$r;
        $n++;
        my $amt = $r->[$ca];
        if ( defined $cc ) {
            my ( $d, $c ) = ( _amount( $r->[$ca], $dec ), _amount( $r->[$cc], $dec ) );
            $amt = defined $d && defined $c ? $d - $c : undef;
        }
        $take->( $r->[$cd], defined $cr ? $r->[$cr] : '', $amt, '', $line );
    }
    return ( \@ok, \@bad );
}

# ---- the comparison ---------------------------------------------------------------------------------------------

sub report ($self) {
    my $bad = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "recon.partner_compare: $why", fix => 'oom-ops describe recon.partner_compare lists the parameters' ) };
    my $tol = $self->param('tolerance');
    $bad->('tolerance is a number, 0 for exact') if $tol !~ /\A\d+(?:\.\d+)?\z/;
    my $win = $self->param('window');
    $bad->('window is 0 or more days') if $win < 0;
    my $sign = $self->param('statement_sign');
    $bad->('statement_sign is same or opposite') if $sign !~ /\A(?:same|opposite)\z/;
    my $open_theirs = $self->param('opening_theirs');
    $bad->('opening_theirs is a number') if defined $open_theirs && !defined _amount( $open_theirs, '.' );
    my ( $stmt, $unreadable ) = $self->_statement;
    my $it = Odoo::Pack::Recon::Items->fetch( $self, map { $_ => $self->param($_) } qw(partner kind date_from date_to currency max_items) );
    my ( $from, $to ) = ( $it->{date_from}, $it->{date_to} );
    my $flip = $sign eq 'opposite' ? -1 : 1;
    my ( @rows, @out_of_range );
    for my $r (@$stmt) {
        $r->{amount} *= $flip;
        if ( ( defined $from && $r->{date} lt $from ) || $r->{date} gt $to ) { push @out_of_range, $r; next }
        push @rows, $r;
    }
    @rows = sort { $a->{date} cmp $b->{date} || $a->{n} <=> $b->{n} } @rows;
    my @items = @{ $it->{rows} };
    for my $i (@items) {
        $i->{_keys} = [ grep { length } map { _norm($_) } $i->{number}, $i->{reference}, $i->{label} ];
        $i->{_number} = _norm( $i->{number} );
    }
    my %used;
    my ( @matched, @amount_diff, @date_diff, @only_theirs );
    my $view_i = sub ($i) { +{ item => $i->{item}, number => $i->{number}, reference => $i->{reference}, date => $i->{date}, due => $i->{due}, balance => $i->{balance}, open_at_end => $i->{open_at_end}, matching_key => $i->{matching}{key} } };
    my $view_r = sub ($r) { +{ n => $r->{n}, date => $r->{date}, reference => $r->{reference}, amount => money( $r->{amount} ), text => $r->{text} } };
    for my $r (@rows) {
        my $ref = _norm( $r->{reference} );
        my @cand;
        if ( length $ref ) {
            for my $i (@items) {
                next if $used{ $i->{item} };
                my $on;
                for my $k ( @{ $i->{_keys} } ) {
                    if ( $k eq $ref ) { $on = $k; last }
                }
                $on //= $i->{_number} if length $i->{_number} >= 4 && index( $ref, $i->{_number} ) >= 0;
                next if !defined $on;
                my $diff = $i->{balance} - $r->{amount};
                my $days = _days( $i->{date} ) - _days( $r->{date} );
                push @cand, { i => $i, on => $on, diff => $diff, days => $days, amt_ok => abs($diff) <= $tol + 1e-9 ? 1 : 0, date_ok => abs($days) <= $win ? 1 : 0 };
            }
        }
        if ( !@cand ) { push @only_theirs, $view_r->($r); next }
        my $pick = sub (@l) { ( sort { abs( $a->{diff} ) <=> abs( $b->{diff} ) || abs( $a->{days} ) <=> abs( $b->{days} ) || $a->{i}{item} <=> $b->{i}{item} } @l )[0] };
        my ($both) = $pick->( grep { $_->{amt_ok} && $_->{date_ok} } @cand );
        my $pair = sub ($c) { $used{ $c->{i}{item} } = 1; +{ row => $view_r->($r), item => $view_i->( $c->{i} ), matched_on => $c->{on}, amount_difference => money( $c->{diff} ), days => $c->{days} } };
        if    ($both) { push @matched, $pair->($both) }
        elsif ( my ($ad) = $pick->( grep { $_->{date_ok} && !$_->{amt_ok} } @cand ) ) { push @amount_diff, $pair->($ad) }
        elsif ( my ($dd) = $pick->( grep { $_->{amt_ok} && !$_->{date_ok} } @cand ) ) { push @date_diff, $pair->($dd) }
        else { my ($x) = $pick->(@cand); push @amount_diff, $pair->($x) }
    }
    my @only_odoo = map { $view_i->($_) } grep { !$used{ $_->{item} } } @items;
    # balances
    my $sum_theirs = 0;
    $sum_theirs += $_->{amount} for @rows;
    my $open_o = $it->{opening_balance};
    my $assumed = defined $open_theirs ? 0 : 1;
    my $open_t = defined $open_theirs ? _amount( $open_theirs, '.' ) : $open_o;
    my ( $close_o, $close_t ) = ( $it->{closing_balance}, $open_t + $sum_theirs );
    my $diff = $close_o - $close_t;
    my ( $e_odoo, $e_theirs, $e_amt ) = ( 0, 0, 0 );
    $e_odoo += $_->{balance} for grep { !$used{ $_->{item} } } @items;
    $e_theirs += $_->{amount} for grep { 1 } @only_theirs;
    $e_amt += $_->{amount_difference} for @amount_diff;
    my $e_tol = 0;
    $e_tol += $_->{amount_difference} for @matched, @date_diff;
    my $e_open = $open_o - $open_t;
    my $explained = $e_odoo - $e_theirs + $e_amt + $e_tol + $e_open;
    return {
        series => $it->{series}, partner => $it->{partner}, date_from => $from, date_to => $to, currency => $it->{currency},
        rule => "a row and an item match when the row's reference equals the item's number, reference or label (lower case, punctuation dropped) or holds the item's number; matched: amount within $tol and date within $win day(s); "
            . "the statement's amounts are taken " . ( $sign eq 'opposite' ? 'with their sign turned' : 'as they are' ),
        counts => { items => scalar @items, rows => scalar @rows, matched => scalar @matched, amount_differences => scalar @amount_diff, date_differences => scalar @date_diff,
            only_odoo => scalar @only_odoo, only_theirs => scalar @only_theirs, unreadable => scalar @$unreadable, out_of_range => scalar @out_of_range },
        matched => \@matched, amount_differences => \@amount_diff, date_differences => \@date_diff, only_odoo => \@only_odoo, only_theirs => \@only_theirs,
        unreadable => $unreadable, out_of_range => [ map { $view_r->($_) } @out_of_range ],
        balances => {
            ours   => { opening => money($open_o), closing => money($close_o) },
            theirs => { opening => money($open_t), closing => money($close_t), opening_assumed => bool($assumed) },
            difference => money($diff),
            explained => { only_odoo => money($e_odoo), only_theirs => money(-$e_theirs), amount_differences => money($e_amt), within_tolerance => money($e_tol), opening => money($e_open), total => money($explained) },
            unexplained => money( $diff - $explained ),
        },
        truncated => $it->{truncated},
    };
}

1;
