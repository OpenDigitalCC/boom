package Odoo::Pack::Recon::Common;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Odoo::Error;

=head1 NAME

Odoo::Pack::Recon::Common - what the operations of the recon pack share

=head1 DESCRIPTION

Not an operation: the plain functions the nine operations use. They read the facts Odoo holds about bank
statement lines, their journal items and the partials between items, put them in the one shape both series
answer in (C<matching_number> is the series' own text, the key is one rule), and hold the rules the pack states
for a person to read: the normalised label, a line's counterpart signature, the conditions of a reconciliation
model as Odoo 16's C<_is_applicable_for> applies them.

Series 16 and 18. Another series is refused C<series> by name.

=cut

my $T = JSON::PP::true;
my $F = JSON::PP::false;

# ---- the series ------------------------------------------------------------------------------------------------

sub need ($class, $op) {
    my $s = $op->client->server_series;
    Odoo::Error->throw( kind => 'refused', code => 'series',
        message => $op->op_name . " is met on Odoo 16 and 18 and this server is $s",
        fix => 'run it against an Odoo 16 or 18 instance' ) if $s != 16 && $s != 18;
    return $s;
}

# the small value helpers a module of the pack uses by name: Odoo::Pack::Recon::Common->export_to(__PACKAGE__)
sub export_to ($class, $into) {
    no strict 'refs';
    *{"${into}::$_"} = \&{"${class}::$_"} for qw(idof labelof num money text bool ids chunks uniq is_zero plain);
    return;
}

# ---- values ------------------------------------------------------------------------------------------------------

sub idof ($v) { return ref $v eq 'ARRAY' ? $v->[0] : ( defined $v && !ref $v && $v ne '' && $v ne '0' ? 0 + $v : undef ) }
sub labelof ($v) { return ref $v eq 'ARRAY' ? $v->[1] : undef }
sub num ($v) { return defined $v && !ref $v && $v =~ /\A-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?\z/ ? 0 + $v : 0 }
sub money ($v) { my $n = sprintf '%.2f', num($v); return 0 + $n }
sub text ($v) { return defined $v && !ref $v && $v ne '0' && $v ne '' ? "$v" : '' }
sub bool ($v) { return $v && !( ref $v && !$v ) ? $T : $F }
sub ids ($v) { return ref $v eq 'ARRAY' ? [ grep { !ref } @$v ] : [] }
sub is_zero ($v) { return abs( num($v) ) < 5e-3 }
sub chunks ($n, @l) { my @o; push @o, [ splice @l, 0, $n ] while @l; return @o }
sub uniq (@l) { my %s; return grep { !$s{$_}++ } @l }

# the plain text of an html note, as a person reads it
sub plain ($html) {
    my $s = text($html);
    $s =~ s{<\s*br\s*/?>}{\n}gi;
    $s =~ s{</p\s*>}{\n}gi;
    $s =~ s{<[^>]*>}{}g;
    $s =~ s/&nbsp;/ /g;
    $s =~ s/&lt;/</g;
    $s =~ s/&gt;/>/g;
    $s =~ s/&quot;/"/g;
    $s =~ s/&#0?39;/'/g;
    $s =~ s/&amp;/&/g;
    $s =~ s/[ \t]+\n/\n/g;
    $s =~ s/\s+\z//;
    $s =~ s/\A\s+//;
    return $s;
}

# ---- the normalised label ----------------------------------------------------------------------------------------

=head2 norm_label($text)

The rule, stated and deterministic: lower case; a date (C<2026-09-30>, C<30/09/2026>, C<30.09.26>, C<30 Sep 2026>)
becomes C<E<lt>dateE<gt>>; an amount with two decimals (C<1,234.50>, C<12.50>) becomes C<E<lt>amtE<gt>>; every other run of
three or more digits becomes C<E<lt>nE<gt>>; every other character that is not a letter, a digit or one of those
placeholders becomes a space; spaces are collapsed and trimmed.

Answers C<< { norm, words, prefix, tokens, odoo_tokens } >>: C<words> the words of C<norm>; C<prefix> the leading
words before the first placeholder; C<tokens> the letter-only words of four or more characters, sorted and each
once (what stays the same when the numbers in a label change); C<odoo_tokens> Odoo 16's own matching rule
(each whitespace-separated word of the label with every character that is not a letter or digit dropped, kept at four
characters or more, lower case, in order).

=cut

my $MON = 'jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec';

sub norm_label ($class, $text) {
    my $raw = text($text);
    my $s   = lc $raw;
    $s =~ s{\b\d{4}[-/.]\d{1,2}[-/.]\d{1,2}\b}{<date>}g;
    $s =~ s{\b\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}\b}{<date>}g;
    $s =~ s{\b\d{1,2}\s+(?:$MON)[a-z]*\.?\s+\d{2,4}\b}{<date>}g;
    $s =~ s{(?<![\d.,])[-+]?\d{1,3}(?:[,.]\d{3})*[.,]\d{2}(?![\d])}{<amt>}g;
    $s =~ s{\d{3,}}{<n>}g;
    $s =~ s{[^a-z0-9<>]+}{ }g;
    $s =~ s/\A\s+|\s+\z//g;
    $s =~ s/\s+/ /g;
    my @words = $s eq '' ? () : split / /, $s;
    my @prefix;
    for my $w (@words) { last if $w =~ /[<>]/; push @prefix, $w }
    my %tok = map { $_ => 1 } grep { /\A[a-z]{4,}\z/ } @words;
    my @odoo;
    for my $w ( split ' ', lc $raw ) {
        ( my $t = $w ) =~ s/[^0-9a-z]//g;
        push @odoo, $t if length $t >= 4;
    }
    return { norm => $s, words => \@words, prefix => \@prefix, tokens => [ sort keys %tok ], odoo_tokens => \@odoo };
}

# ---- statement lines ---------------------------------------------------------------------------------------------

sub st_fields ($class, $series) {
    return ( qw(id date payment_ref narration ref partner_id partner_name account_number transaction_type amount amount_residual
        journal_id move_id is_reconciled currency_id foreign_currency_id), $series == 16 ? 'to_check' : 'checked' );
}

# a statement line as a page shows it
sub st_row ($class, $r, $series, %o) {
    my $label = text( $r->{payment_ref} );
    my $n     = $class->norm_label($label);
    return {
        line         => $r->{id}, date => text( $r->{date} ), label => $label, note => plain( $r->{narration} ), reference => text( $r->{ref} ),
        partner      => idof( $r->{partner_id} ), partner_name => text( labelof( $r->{partner_id} ) // $r->{partner_name} ),
        bank_partner_name => text( $r->{partner_name} ), account_number => text( $r->{account_number} ), transaction_type => text( $r->{transaction_type} ),
        amount       => money( $r->{amount} ), residual => money( $r->{amount_residual} ), currency => text( labelof( $r->{currency_id} ) ),
        journal      => idof( $r->{journal_id} ), journal_name => text( labelof( $r->{journal_id} ) ), move => idof( $r->{move_id} ),
        reconciled   => bool( $r->{is_reconciled} ),
        to_check     => $series == 16 ? bool( $r->{to_check} ) : undef,
        checked      => $series == 18 ? bool( $r->{checked} ) : undef,
        label_norm   => $n->{norm},
        ( $o{tokens} ? ( label_tokens => $n->{tokens}, odoo_tokens => $n->{odoo_tokens} ) : () ),
    };
}

# every row of a domain on a model, in pages of $page (the search_read order must end in id)
sub all_rows ($class, $op, $model, $domain, $fields, %o) {
    my ( $page, $max, $order ) = ( $o{page} // 400, $o{max} // 100_000, $o{order} // 'id' );
    my @rows;
    my $m = $op->client->model($model);
    while ( @rows < $max ) {
        my $take = $max - @rows < $page ? $max - @rows : $page;
        my $got = $m->search_read( $domain, $fields, order => $order, limit => $take, offset => scalar @rows, ( $o{context} ? ( context => $o{context} ) : () ) );
        push @rows, @$got;
        last if @$got < $take;
    }
    return \@rows;
}

# rows of $model with ids among $ids, batched
sub by_ids ($class, $op, $model, $ids, $fields, %o) {
    my @rows;
    for my $c ( chunks( 300, @$ids ) ) {
        push @rows, @{ $op->client->model($model)->search_read( [ [ 'id', 'in', $c ] ], $fields, order => 'id' ) };
    }
    return \@rows;
}

# rows of $model whose $field is among $ids, batched
sub where_in ($class, $op, $model, $field, $ids, $fields, %o) {
    my @rows;
    for my $c ( chunks( 300, @$ids ) ) {
        push @rows, @{ $op->client->model($model)->search_read( [ [ $field, 'in', $c ] ], $fields, order => 'id' ) };
    }
    return \@rows;
}

# ---- journal items -----------------------------------------------------------------------------------------------

my @ML = qw(id move_id account_id partner_id name balance amount_residual reconciled matching_number full_reconcile_id
    matched_debit_ids matched_credit_ids tax_ids tax_line_id reconcile_model_id payment_id date currency_id);

sub ml_fields ($class) { return @ML }

# journal => { liquidity, suspense } account ids
sub journal_accounts ($class, $op, $jids) {
    my %out;
    return \%out if !@$jids;
    for my $j ( @{ $class->by_ids( $op, 'account.journal', [ uniq(@$jids) ], [qw(id name default_account_id suspense_account_id)] ) } ) {
        $out{ $j->{id} } = { name => text( $j->{name} ), liquidity => idof( $j->{default_account_id} ), suspense => idof( $j->{suspense_account_id} ) };
    }
    return \%out;
}

# account id => { id, code, name }
sub accounts ($class, $op, $ids) {
    my @want = uniq( grep { defined } @$ids );
    my %out;
    for my $a ( @{ $class->by_ids( $op, 'account.account', \@want, [qw(id code name)] ) } ) {
        $out{ $a->{id} } = { id => $a->{id}, code => text( $a->{code} ), name => text( $a->{name} ) };
    }
    return \%out;
}

# tax id => { id, name }
sub taxes ($class, $op, $ids) {
    my @want = uniq( grep { defined } @$ids );
    my %out;
    return \%out if !@want;
    for my $t ( @{ $class->by_ids( $op, 'account.tax', \@want, [qw(id name)] ) } ) { $out{ $t->{id} } = { id => $t->{id}, name => text( $t->{name} ) } }
    return \%out;
}

# the journal items of the entries, by entry
sub items_of_moves ($class, $op, $move_ids) {
    my %by;
    for my $l ( @{ $class->where_in( $op, 'account.move.line', 'move_id', $move_ids, \@ML ) } ) { push @{ $by{ idof( $l->{move_id} ) } }, $l }
    return \%by;
}

# split an entry's items by what they are: the journal's liquidity item, its suspense item, tax items and the others
sub split_items ($class, $items, $acct) {
    my %o = ( liquidity => [], suspense => [], tax => [], other => [] );
    for my $l (@$items) {
        my $a = idof( $l->{account_id} ) // 0;
        if    ( defined $acct->{liquidity} && $a == $acct->{liquidity} ) { push @{ $o{liquidity} }, $l }
        elsif ( defined $acct->{suspense} && $a == $acct->{suspense} )   { push @{ $o{suspense} }, $l }
        elsif ( idof( $l->{tax_line_id} ) )                              { push @{ $o{tax} },       $l }
        else                                                             { push @{ $o{other} },     $l }
    }
    return \%o;
}

sub has_partials ($l) { return @{ ids( $l->{matched_debit_ids} ) } || @{ ids( $l->{matched_credit_ids} ) } ? 1 : 0 }

=head2 signature($split, $acct_by_id)

What a reconciled statement line was reconciled to, as one text a person can read and group by: its other items,
sorted, each C<match@CODE> (items with partials to an invoice, bill or payment on that account) or
C<writeoff@CODE> (an item with no partial), with C<+tax:IDS> when the item carries taxes. Several matched items on one account are one
element. Answers C<< { signature, elements, models } >>.

=cut

sub signature ($class, $split, $acct) {
    my ( %match, @write, %models );
    for my $l ( @{ $split->{other} } ) {
        my $ac   = idof( $l->{account_id} );
        my $code = $acct->{ $ac // 0 }{code} // ( $ac // '?' );
        if ( my $m = idof( $l->{reconcile_model_id} ) ) { $models{$m} = labelof( $l->{reconcile_model_id} ) }
        if ( has_partials($l) ) { $match{$ac} //= { kind => 'match', account => $ac, code => $code, taxes => [], lines => [] }; push @{ $match{$ac}{lines} }, $l->{id}; next }
        my @tx = sort { $a <=> $b } @{ ids( $l->{tax_ids} ) };
        push @write, { kind => 'writeoff', account => $ac, code => $code, taxes => \@tx, lines => [ $l->{id} ], line => $l };
    }
    my @els = ( ( map { $match{$_} } sort { $a <=> $b } keys %match ), @write );
    for my $e (@els) { $e->{text} = $e->{kind} . '@' . $e->{code} . ( @{ $e->{taxes} } ? '+tax:' . join( ',', @{ $e->{taxes} } ) : '' ) }
    @els = sort { $a->{text} cmp $b->{text} } @els;
    return { signature => ( join ' ', map { $_->{text} } @els ) || 'none', elements => \@els, models => \%models };
}

# ---- partials and the matching key -------------------------------------------------------------------------------

my @PARTIAL = qw(id debit_move_id credit_move_id amount debit_amount_currency credit_amount_currency max_date full_reconcile_id);

sub partial_fields ($class) { return @PARTIAL }

# the partials that touch these items
sub partials_of ($class, $op, $line_ids) {
    my %seen;
    my @out;
    for my $c ( chunks( 200, @$line_ids ) ) {
        my $rows = $op->client->model('account.partial.reconcile')->search_read( [ '|', [ 'debit_move_id', 'in', $c ], [ 'credit_move_id', 'in', $c ] ], \@PARTIAL, order => 'id' );
        for my $p (@$rows) { push @out, $p if !$seen{ $p->{id} }++ }
    }
    return \@out;
}

=head2 matching_groups($op, \@item_rows)

The matching of journal items, the same on both series. Items joined by partials form a group; a group holds the
partials between its items. The key of a group is C<F> and the full reconcile's id when the group was fully reconciled, else C<P> and
the smallest partial id of the group; an item with no partial has no key. The raw C<matching_number> Odoo
stored (16: the full reconcile's name or C<P>; 18: the full reconcile's id as text or C<P> and a number) is kept beside it. The
groups are followed through partials to items outside C<@item_rows> up to 400 items.

Answers C<< { key_of => { item => key }, group => { key => { items => [ids], partials => [rows], full => id|undef } }, partials => { id => row } } >>.

=cut

sub matching_groups ($class, $op, $rows) {
    my %known = map { $_->{id} => 1 } @$rows;
    my ( %part, %adj );
    my @frontier = grep { $known{$_} } sort { $a <=> $b } keys %known;
    my %done;
    my $rounds = 0;
    while ( @frontier && $rounds++ < 6 ) {
        my @todo = grep { !$done{$_}++ } @frontier;
        last if !@todo;
        my $ps = $class->partials_of( $op, \@todo );
        @frontier = ();
        for my $p (@$ps) {
            $part{ $p->{id} } = $p;
            my ( $d, $c ) = ( idof( $p->{debit_move_id} ), idof( $p->{credit_move_id} ) );
            for my $x ( $d, $c ) { next if !defined $x; push @frontier, $x if keys %done < 400 && !$done{$x} }
        }
    }
    # connected components over the partials (union-find on item ids)
    my %root;
    my $find;
    $find = sub ($x) { $root{$x} //= $x; $root{$x} = $find->( $root{$x} ) if $root{$x} != $x; return $root{$x} };
    for my $p ( values %part ) {
        my ( $d, $c ) = ( idof( $p->{debit_move_id} ), idof( $p->{credit_move_id} ) );
        next if !defined $d || !defined $c;
        my ( $ra, $rb ) = ( $find->($d), $find->($c) );
        $root{$rb} = $ra if $ra != $rb;
    }
    my %members;
    push @{ $members{ $find->($_) } }, $_ for keys %root;
    my ( %key_of, %group );
    for my $r ( keys %members ) {
        my @items = sort { $a <=> $b } @{ $members{$r} };
        my @ps    = sort { $a->{id} <=> $b->{id} } grep { my $d = idof( $_->{debit_move_id} ); defined $d && $find->($d) == $find->($items[0]) } values %part;
        next if !@ps;
        my ($full) = grep { defined } map { idof( $_->{full_reconcile_id} ) } @ps;
        my $key = defined $full ? "F$full" : "P$ps[0]{id}";
        $group{$key} = { items => \@items, partials => \@ps, full => $full };
        $key_of{$_} = $key for @items;
    }
    return { key_of => \%key_of, group => \%group, partials => \%part };
}

# ---- reconciliation models ---------------------------------------------------------------------------------------

sub model_fields ($class, $series) {
    return ( qw(id name rule_type auto_reconcile to_check matching_order match_journal_ids match_nature match_amount match_amount_min match_amount_max
        match_label match_label_param match_note match_note_param match_transaction_type match_transaction_type_param match_partner match_partner_ids
        match_partner_category_ids match_same_currency past_months_limit allow_payment_tolerance payment_tolerance_type payment_tolerance_param
        match_text_location_label match_text_location_note match_text_location_reference sequence active company_id line_ids partner_mapping_line_ids),
        $series == 18 ? ('counterpart_type') : () );
}

sub model_line_fields ($class) { return qw(id model_id sequence account_id label amount_type amount_string tax_ids force_tax_included analytic_distribution) }
sub mapping_fields ($class) { return qw(id model_id partner_id payment_ref_regex narration_regex) }

# a reconciliation model, with its lines and mapping, as a portable hash (many2one as id, many2many as ids)
sub model_view ($class, $op, $series, $id) {
    my $m = $class->by_ids( $op, 'account.reconcile.model', [$id], [ $class->model_fields($series) ] )->[0] or return undef;
    my $lines = @{ ids( $m->{line_ids} ) } ? $class->by_ids( $op, 'account.reconcile.model.line', ids( $m->{line_ids} ), [ $class->model_line_fields ] ) : [];
    my $maps  = @{ ids( $m->{partner_mapping_line_ids} ) } ? $class->by_ids( $op, 'account.reconcile.model.partner.mapping', ids( $m->{partner_mapping_line_ids} ), [ $class->mapping_fields ] ) : [];
    return $class->model_hash( $m, $lines, $maps, $series );
}

sub model_hash ($class, $m, $lines, $maps, $series) {
    my %h;
    for my $f (qw(name rule_type matching_order match_nature match_amount match_label match_label_param match_note match_note_param match_transaction_type
        match_transaction_type_param payment_tolerance_type counterpart_type)) {
        $h{$f} = text( $m->{$f} ) if exists $m->{$f};
    }
    $h{$_} = bool( $m->{$_} ) for grep { exists $m->{$_} } qw(auto_reconcile to_check match_partner match_same_currency allow_payment_tolerance
        match_text_location_label match_text_location_note match_text_location_reference);
    $h{$_} = num( $m->{$_} ) for grep { exists $m->{$_} } qw(match_amount_min match_amount_max payment_tolerance_param);
    $h{$_} = 0 + ( $m->{$_} || 0 ) for grep { exists $m->{$_} } qw(past_months_limit sequence);
    $h{$_} = ids( $m->{$_} ) for grep { exists $m->{$_} } qw(match_journal_ids match_partner_ids match_partner_category_ids);
    $h{id}  = $m->{id} if defined $m->{id};
    $h{line_ids} = [ map { {
        account_id => idof( $_->{account_id} ), label => text( $_->{label} ), amount_type => text( $_->{amount_type} ), amount_string => text( $_->{amount_string} ),
        tax_ids => ids( $_->{tax_ids} ), force_tax_included => bool( $_->{force_tax_included} ), sequence => 0 + ( $_->{sequence} || 0 ),
        ( defined $_->{id} ? ( id => $_->{id} ) : () ),
    } } sort { ( $a->{sequence} // 0 ) <=> ( $b->{sequence} // 0 ) || $a->{id} <=> $b->{id} } @$lines ];
    $h{partner_mapping_line_ids} = [ map { { partner_id => idof( $_->{partner_id} ), payment_ref_regex => text( $_->{payment_ref_regex} ), narration_regex => text( $_->{narration_regex} ), ( defined $_->{id} ? ( id => $_->{id} ) : () ) } } @$maps ];
    return \%h;
}

=head2 py_match($pattern, $text)

Python's C<re.match(pattern, text)> for the patterns a model holds: anchored at the start. An invalid pattern is C<undef>
(and C<$@> says why).

=cut

sub py_match ($class, $pattern, $text) {
    my $re = eval { qr/\A(?:$pattern)/s };
    return undef if !$re;
    return $text =~ $re ? 1 : 0;
}

=head2 applicable($model, $line, $partner)

Whether Odoo 16's C<account.reconcile.model._is_applicable_for> selects the statement line for the model, term by term
(journals, amount nature, amount band, partner, partner categories, then label, note and transaction type, each compared in lower case;
C<match_regex> with C<re.match>, anchored at the start). C<$model> is a C<model_hash>, C<$line> a C<st_row> with C<note>, C<$partner>
C<< { id, categories => [ids] } >> or undef. Answers C<< ( 1 ) >> or C<< ( 0, reason ) >>; an invalid regex is C<< ( undef, reason ) >>.
The same conditions are the model's on 18, where Community Odoo has no code that applies them: this is the replay of what the fields state.

=cut

sub applicable ($class, $m, $l, $partner) {
    my $amt = $l->{amount};
    if ( @{ $m->{match_journal_ids} // [] } && !grep { $_ == ( $l->{journal} // 0 ) } @{ $m->{match_journal_ids} } ) { return ( 0, 'journal' ) }
    my $nat = $m->{match_nature} // 'both';
    return ( 0, 'nature' ) if ( $nat eq 'amount_received' && $amt < 0 ) || ( $nat eq 'amount_paid' && $amt > 0 );
    my $ma = $m->{match_amount} // '';
    return ( 0, 'amount' )
        if ( $ma eq 'lower' && abs($amt) >= ( $m->{match_amount_max} // 0 ) )
        || ( $ma eq 'greater' && abs($amt) <= ( $m->{match_amount_min} // 0 ) )
        || ( $ma eq 'between' && ( abs($amt) > ( $m->{match_amount_max} // 0 ) || abs($amt) < ( $m->{match_amount_min} // 0 ) ) );
    if ( $m->{match_partner} ) {
        return ( 0, 'partner' ) if !$partner;
        return ( 0, 'partner' ) if @{ $m->{match_partner_ids} // [] } && !grep { $_ == $partner->{id} } @{ $m->{match_partner_ids} };
        return ( 0, 'partner category' )
            if @{ $m->{match_partner_category_ids} // [] }
            && !grep { my $c = $_; grep { $_ == $c } @{ $partner->{categories} // [] } } @{ $m->{match_partner_category_ids} };
    }
    for my $t ( [ 'label', $l->{label} ], [ 'note', $l->{note} ], [ 'transaction_type', $l->{transaction_type} ] ) {
        my ( $name, $value ) = @$t;
        my $mode = $m->{"match_$name"} // '';
        next if $mode eq '';
        my $term = lc( $m->{"match_${name}_param"} // '' );
        my $rec  = lc( $value // '' );
        if ( $mode eq 'contains' )     { return ( 0, $name ) if index( $rec, $term ) < 0 }
        elsif ( $mode eq 'not_contains' ) { return ( 0, $name ) if index( $rec, $term ) >= 0 }
        elsif ( $mode eq 'match_regex' ) {
            my $r = $class->py_match( $term, $rec );
            return ( undef, "match_${name}_param '$term' is not a pattern Perl reads like Python: " . ( $@ =~ s/ at .*//sr ) ) if !defined $r;
            return ( 0, $name ) if !$r;
        }
    }
    return (1);
}

=head2 partner_of_mapping($model, $line)

The partner a model's own partner mapping lines give the statement line (the first line whose label and note patterns both
match with C<re.match>), as Odoo's C<_get_partner_from_mapping>: undef when the model is a button rule or nothing matches.

=cut

sub partner_of_mapping ($class, $m, $l) {
    return undef if ( $m->{rule_type} // '' ) !~ /\A(?:invoice_matching|writeoff_suggestion)\z/;
    for my $map ( @{ $m->{partner_mapping_line_ids} // [] } ) {
        my $ok1 = 1;
        if ( length $map->{payment_ref_regex} ) { $ok1 = length $l->{label} ? $class->py_match( $map->{payment_ref_regex}, $l->{label} ) : 0 }
        my $ok2 = 1;
        if ( length $map->{narration_regex} ) { $ok2 = $class->py_match( $map->{narration_regex}, $l->{note} ) }
        return $map->{partner_id} if $ok1 && $ok2;
    }
    return undef;
}

=head2 draft_model($dict, $series, $who)

A reconciliation model given as a dict (the C<draft> of C<recon.evidence>, a hand-made one, or what C<recon.model_save> is given),
checked against what C<account.reconcile.model> takes and put in the portable shape of C<model_hash>. An unknown key, an
enumeration Odoo does not have or a line without an account is C<usage>, naming it; Odoo is still the authority at save.

=cut

my %ENUM = (
    rule_type => [qw(writeoff_button writeoff_suggestion invoice_matching)],
    matching_order => [qw(old_first new_first)],
    match_nature => [qw(amount_received amount_paid both)],
    match_amount => [qw(lower greater between)],
    match_label => [qw(contains not_contains match_regex)],
    match_note => [qw(contains not_contains match_regex)],
    match_transaction_type => [qw(contains not_contains match_regex)],
    payment_tolerance_type => [qw(percentage fixed_amount)],
    counterpart_type => [qw(general sale purchase)],
);
my %BOOL = map { $_ => 1 } qw(auto_reconcile to_check match_partner match_same_currency allow_payment_tolerance match_text_location_label match_text_location_note match_text_location_reference);
my %NUMBER = map { $_ => 1 } qw(match_amount_min match_amount_max payment_tolerance_param past_months_limit sequence);
my %IDS = map { $_ => 1 } qw(match_journal_ids match_partner_ids match_partner_category_ids);
my %TEXT = map { $_ => 1 } qw(name match_label_param match_note_param match_transaction_type_param);
my %LINE_AMOUNT = map { $_ => 1 } qw(fixed percentage percentage_st_line regex);

sub draft_model ($class, $d, $series, $who) {
    my $bad = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "$who: $why", fix => "oom-ops describe $who lists the parameters; recon.evidence gives a draft in this shape" ) };
    $bad->('a model is a JSON object (a dict of account.reconcile.model fields)') if ref $d ne 'HASH';
    my %h;
    for my $k ( sort keys %$d ) {
        my $v = $d->{$k};
        if ( $k eq 'id' ) { $h{id} = 0 + $v; next }
        if ( $k eq 'counterpart_type' && $series != 18 ) { $bad->("counterpart_type is a field of Odoo 18; this server is $series") }
        if    ( $ENUM{$k} ) {
            $bad->("$k is one of " . join( ', ', @{ $ENUM{$k} } ) . ", not '" . ( $v // '' ) . "'") if !defined $v || !grep { $_ eq $v } @{ $ENUM{$k} };
            $h{$k} = "$v";
        }
        elsif ( $BOOL{$k} )   { $h{$k} = $v && !( ref $v && !$v ) && "$v" ne '0' ? $T : $F }
        elsif ( $NUMBER{$k} ) { $bad->("$k is a number") if !defined $v || ref $v || $v !~ /\A-?\d+(?:\.\d+)?\z/; $h{$k} = 0 + $v }
        elsif ( $IDS{$k} )    { $bad->("$k is a list of ids") if ref $v ne 'ARRAY' || grep { ref $_ || $_ !~ /\A\d+\z/ } @$v; $h{$k} = [ map { 0 + $_ } @$v ] }
        elsif ( $TEXT{$k} )   { $h{$k} = defined $v && !ref $v ? "$v" : '' }
        elsif ( $k eq 'rule_type' ) { }
        elsif ( $k eq 'line_ids' ) {
            $bad->('line_ids is a list of lines') if ref $v ne 'ARRAY';
            my $i = 0;
            $h{line_ids} = [ map {
                my $l = $_;
                $i++;
                $bad->("line $i is an object") if ref $l ne 'HASH';
                my @u = grep { !/\A(?:id|account_id|label|amount_type|amount_string|tax_ids|force_tax_included|analytic_distribution|sequence)\z/ } sort keys %$l;
                $bad->("line $i has no field '$u[0]'") if @u;
                $bad->("line $i needs an account_id") if !defined $l->{account_id} || ref $l->{account_id} || $l->{account_id} !~ /\A[1-9]\d*\z/;
                my $at = $l->{amount_type} // 'percentage';
                $bad->("line $i: amount_type is one of " . join( ', ', sort keys %LINE_AMOUNT ) . ", not '$at'") if !$LINE_AMOUNT{$at};
                my $as = defined $l->{amount_string} ? "$l->{amount_string}" : '100';
                $bad->("line $i: amount_string is a number for $at") if $at =~ /\A(?:fixed|percentage|percentage_st_line)\z/ && $as !~ /\A-?\d+(?:\.\d+)?\z/;
                $bad->("line $i: tax_ids is a list of ids") if defined $l->{tax_ids} && ( ref $l->{tax_ids} ne 'ARRAY' || grep { ref $_ || $_ !~ /\A\d+\z/ } @{ $l->{tax_ids} } );
                +{
                    ( defined $l->{id} ? ( id => 0 + $l->{id} ) : () ),
                    account_id => 0 + $l->{account_id}, label => defined $l->{label} ? "$l->{label}" : '', amount_type => $at, amount_string => $as,
                    tax_ids => [ map { 0 + $_ } @{ $l->{tax_ids} // [] } ], force_tax_included => $l->{force_tax_included} && "$l->{force_tax_included}" ne '0' ? $T : $F,
                    sequence => defined $l->{sequence} ? 0 + $l->{sequence} : $i,
                    ( defined $l->{analytic_distribution} ? ( analytic_distribution => $l->{analytic_distribution} ) : () ),
                }
            } @$v ];
        }
        elsif ( $k eq 'partner_mapping_line_ids' ) {
            $bad->('partner_mapping_line_ids is a list of lines') if ref $v ne 'ARRAY';
            my $i = 0;
            $h{partner_mapping_line_ids} = [ map {
                my $l = $_;
                $i++;
                $bad->("partner mapping line $i is an object") if ref $l ne 'HASH';
                my @u = grep { !/\A(?:id|partner_id|payment_ref_regex|narration_regex)\z/ } sort keys %$l;
                $bad->("partner mapping line $i has no field '$u[0]'") if @u;
                $bad->("partner mapping line $i needs a partner_id") if !defined $l->{partner_id} || ref $l->{partner_id} || $l->{partner_id} !~ /\A[1-9]\d*\z/;
                +{ ( defined $l->{id} ? ( id => 0 + $l->{id} ) : () ), partner_id => 0 + $l->{partner_id}, payment_ref_regex => defined $l->{payment_ref_regex} ? "$l->{payment_ref_regex}" : '', narration_regex => defined $l->{narration_regex} ? "$l->{narration_regex}" : '' }
            } @$v ];
        }
        else { $bad->("account.reconcile.model has no field '$k' that a model takes here") }
    }
    $bad->('rule_type is one of ' . join( ', ', @{ $ENUM{rule_type} } ) . ", not '" . ( $d->{rule_type} // '' ) . "'") if exists $d->{rule_type} && ( !defined $d->{rule_type} || !grep { $_ eq $d->{rule_type} } @{ $ENUM{rule_type} } );
    $h{rule_type} = exists $d->{rule_type} ? "$d->{rule_type}" : 'writeoff_suggestion';
    $h{match_nature} //= 'both';
    $h{$_} //= [] for qw(match_journal_ids match_partner_ids match_partner_category_ids);
    $h{line_ids} //= [];
    $h{partner_mapping_line_ids} //= [];
    $h{$_} //= $F for qw(auto_reconcile match_partner);
    for my $s (qw(label note transaction_type)) { $h{"match_${s}_param"} //= '' if exists $h{"match_$s"} }
    return \%h;
}

=head2 proposal($model, $amount)

The counterpart items a model's lines make for a statement line of C<$amount> (positive: money received), as Odoo's
C<_get_write_off_move_lines_dict> allots them: the amount to be counterparted is minus the statement amount; a C<percentage> line takes
that share of what is still to be counterparted, a C<fixed> line its amount with the sign of what is left, in the order of the lines,
each rounded to two places, a line that comes to zero left out. Answers C<< { lines => [ { account, label, amount, taxes,
force_tax_included, line } ], left => N } >> with C<amount> the item's balance (a received statement amount gives credit items, so negative), or
C<< { unsupported => reason } >> for an C<amount_type> this does not replay (C<percentage_st_line>, C<regex>). Taxes are named and not computed:
the tax items are Odoo's (C<account.tax> C<compute_all>) at apply.

=cut

sub proposal ($class, $m, $amount) {
    my $residual = -$amount;
    my @out;
    my $i = 0;
    for my $l ( @{ $m->{line_ids} // [] } ) {
        $i++;
        my $t = $l->{amount_type} // 'percentage';
        my $bal;
        if    ( $t eq 'percentage' ) { $bal = sprintf( '%.2f', $residual * ( num( $l->{amount_string} ) / 100 ) ) }
        elsif ( $t eq 'fixed' )      { $bal = sprintf( '%.2f', num( $l->{amount_string} ) * ( $residual > 0 ? 1 : -1 ) ) }
        else                         { return { unsupported => "line $i has amount_type $t, which is Odoo's to work out from the statement line (a percentage of the line or an amount read from its label)" } }
        $bal += 0;
        next if abs($bal) < 5e-3;
        push @out, { account => $l->{account_id}, label => $l->{label} // '', amount => $bal, taxes => [ @{ $l->{tax_ids} // [] } ],
            force_tax_included => $l->{force_tax_included} ? $T : $F, line => $i };
        $residual -= $bal;
    }
    return { lines => \@out, left => 0 + sprintf( '%.2f', $residual ) };
}

=head2 history($op, $series, %filter)

The reconciled statement lines of a journal (or several) and date range, each with its portable row, its entry's items split and its signature:
C<< { lines => [ { row, split, sig } ], total, acct, tax } >>. C<max> cuts the read (default 5000); C<total> is what the filter matches.

=cut

sub history ($class, $op, $series, %o) {
    my @dom = ( [ 'is_reconciled', '=', JSON::PP::true ] );
    my @j = @{ $o{journals} // [] };
    push @dom, [ 'journal_id', 'in', \@j ] if @j;
    push @dom, [ 'date', '>=', $o{date_from} ] if defined $o{date_from};
    push @dom, [ 'date', '<=', $o{date_to} ] if defined $o{date_to};
    my $total = $op->client->model('account.bank.statement.line')->count( \@dom );
    my $sts = $class->all_rows( $op, 'account.bank.statement.line', \@dom, [ $class->st_fields($series) ], order => 'date, id', max => $o{max} // 5000 );
    my $acct_j = $class->journal_accounts( $op, [ map { idof( $_->{journal_id} ) } @$sts ] );
    my $items  = $class->items_of_moves( $op, [ uniq( map { idof( $_->{move_id} ) } @$sts ) ] );
    my $acct   = $class->accounts( $op, [ map { idof( $_->{account_id} ) } map { @$_ } values %$items ] );
    my $tax    = $class->taxes( $op, [ map { @{ ids( $_->{tax_ids} ) } } map { @$_ } values %$items ] );
    my @lines;
    for my $s (@$sts) {
        my $split = $class->split_items( $items->{ idof( $s->{move_id} ) } // [], $acct_j->{ idof( $s->{journal_id} ) } // {} );
        push @lines, { row => $class->st_row( $s, $series ), split => $split, sig => $class->signature( $split, $acct ) };
    }
    return { lines => \@lines, total => $total, acct => $acct, tax => $tax };
}

=head2 partners_of($op, \@ids)

C<< { id => { id, categories => [ids] } } >> for the partners.

=cut

sub partners_of ($class, $op, $ids) {
    my %out;
    my @want = uniq( grep { defined } @$ids );
    return \%out if !@want;
    $out{ $_->{id} } = { id => $_->{id}, categories => ids( $_->{category_id} ) } for @{ $class->by_ids( $op, 'res.partner', \@want, [qw(id category_id)] ) };
    return \%out;
}

# ---- instance facts ----------------------------------------------------------------------------------------------

=head2 appliers($op)

What applies reconciliation models on this instance, read from the installed modules: C<< { enterprise => 0|1, oca => 0|1,
oca_version => text|undef, applies => 'enterprise'|'oca'|'neither', words } >>. Community Odoo 16 and 18 apply none. A login that
cannot read the installed modules gets C<applies> C<unknown> and the flags undef.

=cut

sub appliers ($class, $op) {
    my $mods = eval { $op->client->model('ir.module.module')->search_read( [ [ 'name', 'in', [qw(account_accountant account_reconcile_oca)] ], [ 'state', '=', 'installed' ] ], [qw(name latest_version installed_version)] ) };
    if ( !$mods ) {
        # a login that may not read the installed modules: said, not guessed
        return { enterprise => undef, oca => undef, oca_version => undef, applies => 'unknown',
            words => 'what applies reconciliation models here is not known: this login cannot read the installed modules (ir.module.module)' };
    }
    my %m = map { $_->{name} => $_ } @$mods;
    my ( $ent, $oca ) = ( $m{account_accountant} ? 1 : 0, $m{account_reconcile_oca} ? 1 : 0 );
    my $ver = $oca ? ( text( $m{account_reconcile_oca}{installed_version} ) || text( $m{account_reconcile_oca}{latest_version} ) || undef ) : undef;
    my $words =
        $ent && $oca ? "Enterprise accounting (account_accountant) and OCA account_reconcile_oca " . ( $ver // '' ) . " are installed: Enterprise's reconciliation screen applies models, and OCA applies them at statement-line creation and when a line is opened"
      : $ent         ? 'Enterprise accounting (account_accountant) applies models in its reconciliation screen'
      : $oca         ? "OCA account_reconcile_oca " . ( $ver // '' ) . " applies models with auto_reconcile when a statement line is created (an import) and when a line is opened in its screen; there is no scheduled job"
      :                'neither Enterprise accounting nor OCA account_reconcile_oca is installed: Odoo applies no model on this instance, the model is stored and recon.apply applies it';
    return { enterprise => $ent, oca => $oca, oca_version => $ver, applies => $ent ? 'enterprise' : $oca ? 'oca' : 'neither', words => $words };
}

# the scopes the pack's reads share, merged per operation
sub scope (@parts) {
    my %s;
    for my $p (@parts) { for my $m ( keys %$p ) { $s{$m}{$_} = 1 for @{ $p->{$m} } } }
    return { map { $_ => [ sort keys %{ $s{$_} } ] } keys %s };
}

sub S_LINES () { { 'account.bank.statement.line' => [qw(search_read search_count read read_group)] } }
sub S_ITEMS () { { 'account.move.line' => [qw(search_read read)], 'account.account' => ['search_read'], 'account.journal' => ['search_read'] } }
sub S_PARTIALS () { { 'account.partial.reconcile' => ['search_read'], 'account.full.reconcile' => ['search_read'] } }
sub S_DOCS () { { 'account.move' => ['search_read'], 'account.payment' => ['search_read'] } }
sub S_MODELS () {
    { 'account.reconcile.model' => [qw(search_read read)], 'account.reconcile.model.line' => ['search_read'], 'account.reconcile.model.partner.mapping' => ['search_read'],
      'account.tax' => ['search_read'], 'res.partner' => ['search_read'], 'ir.module.module' => ['search_read'] }
}

1;
