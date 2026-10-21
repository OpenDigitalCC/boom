package Odoo::Pack::Recon::Evidence;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Recon::Common;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::Evidence - recon.evidence: reconciled history grouped, with a draft reconciliation model

=head1 DESCRIPTION

The statement lines already reconciled in a journal and date range, grouped by a key the caller chooses, and for each group
what was done: its size, amount range and date span, each distinct counterpart signature with its share (a
signature is the list of the entry's other items, C<match@CODE> for an item matched to an invoice, bill or payment and
C<writeoff@CODE> for one that was not, with C<+tax:IDS> when it carries taxes), the lines that differ from the majority, the models
already named on the items, and a draft model built from the dominant signature, in the fields C<account.reconcile.model> takes.

The key is built from the parts named in C<by>: C<journal>, C<sign> (money in or out), C<label> (the normalised label: its first
C<label_words> words up to the first placeholder, or with C<label_mode=tokens> its set of letter-only words of four or more characters),
C<partner> and C<amount> (a band of C<amount_band> wide on the absolute amount). The operation chooses no threshold: how alike lines
must be to group, the smallest group listed (C<min_count>, default 1) and the number of words are the caller's. The draft is what the dominant
signature says, never a verdict: it leaves C<auto_reconcile> off, and C<recon.model_test> says how it would have behaved on this history.

The draft's label condition is C<match_regex> with the prefix as a pattern anchored at the start (Odoo applies the pattern with
C<re.match>), or C<contains> with the longest word every line of the group shares when the key is a set of words. A group with one partner gets
C<match_partner> and that partner in C<match_partner_ids>. A group keyed with an amount band gets C<match_amount> C<between> the band's ends.
The write-off lines are C<amount_type> C<percentage>, 100 for a single write-off item (with C<force_tax_included> when it carries taxes);
with several, each item's share of the statement amount, to two places, the last taking the rest. Odoo 18's C<counterpart_type> is C<general>.

Nothing is written.

=cut

sub op_name ($class) { 'recon.evidence' }
sub summary ($class) { 'Reconciled history grouped by a key you choose: each group\'s counterpart signatures with their shares, the exceptions, the models involved, and a draft reconciliation model from the dominant signature' }
sub params ($class) {
    return {
        journal    => { type => 'int',  help => 'the journal (id); without it every journal' },
        date_from  => { type => 'str',  help => 'statement lines dated on or after this day (YYYY-MM-DD)' },
        date_to    => { type => 'str',  help => 'statement lines dated on or before this day (YYYY-MM-DD)' },
        by         => { type => 'list', default => 'sign,label', help => 'the parts of the group key: journal, sign, label, partner, amount (comma-separated)' },
        label_mode => { type => 'str',  default => 'prefix', help => 'prefix (the first label_words words of the normalised label) or tokens (its letter-only words of four or more characters)' },
        label_words => { type => 'int', default => 2, help => 'words of the normalised label that make a prefix key' },
        amount_band => { type => 'str', help => 'width of an amount band on the absolute amount (with by=...,amount)' },
        min_count  => { type => 'int',  default => 1, help => 'list only groups of at least this many lines' },
        limit      => { type => 'int',  default => 50, help => 'most groups listed, largest first (1-500)' },
        examples   => { type => 'int',  default => 5, help => 'sample lines per signature and exceptions listed per group (0-100)' },
        max_lines  => { type => 'int',  default => 5000, help => 'most history lines read (the answer says when the history was longer)' },
        line_ids   => { type => 'bool', default => 1, help => 'list the ids of every line of a group (to hand to recon.model_test as its lines)' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Recon::Common::scope( Odoo::Pack::Recon::Common::S_LINES(), Odoo::Pack::Recon::Common::S_ITEMS(), { 'account.tax' => ['search_read'] } );
}
sub fields ($class) {
    return [
        { name => 'series',   meaning => 'The Odoo series read' },
        { name => 'filter',   meaning => 'journal, date_from, date_to as asked' },
        { name => 'lines',    meaning => 'Reconciled lines read' },
        { name => 'history_lines', meaning => 'Reconciled lines the filter matches (more than lines when max_lines cut the read)' },
        { name => 'truncated', meaning => 'true when the history was longer than max_lines' },
        { name => 'key',      meaning => 'The key parts, label mode, words and band used' },
        { name => 'group_count', meaning => 'Groups found (before limit and min_count)' },
        { name => 'groups',   meaning => 'One object per group: key, parts, count, amount (min, max, sum), dates (from, to), partner (id or null), line_ids, signatures (signature, count, share, elements, sample_lines), dominant, exceptions, models, label_fragments, draft (a model dict, or null with a reason)' },
        { name => 'normalisation', meaning => 'The rule that makes the normalised label, in words' },
    ];
}

my $RULE = 'lower case; dates become <date>, amounts with two decimals <amt>, other runs of three or more digits <n>; every other character that is not a letter or digit becomes a space; spaces collapse';

sub report ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my $bad    = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "recon.evidence: $why", fix => 'oom-ops describe recon.evidence lists the parameters' ) };
    my %by     = map { $_ => 1 } @{ $self->param('by') };
    my @unknown = grep { !/\A(?:journal|sign|label|partner|amount)\z/ } keys %by;
    $bad->("by names journal, sign, label, partner or amount, not '$unknown[0]'") if @unknown;
    $bad->('by is empty') if !%by;
    my $mode = $self->param('label_mode');
    $bad->('label_mode is prefix or tokens') if $mode !~ /\A(?:prefix|tokens)\z/;
    my $words = $self->param('label_words');
    $bad->('label_words is 1 or more') if $words < 1;
    my $band = $self->param('amount_band');
    if ( $by{amount} ) {
        $bad->('by names amount: give amount_band, the width of a band, such as 100') if !defined $band;
        $bad->('amount_band is a number above 0') if $band !~ /\A\d+(?:\.\d+)?\z/ || $band <= 0;
    }
    for my $d (qw(date_from date_to)) {
        my $v = $self->param($d);
        $bad->("$d must be YYYY-MM-DD") if defined $v && $v !~ /\A\d{4}-\d{2}-\d{2}\z/;
    }
    my ( $limit, $examples, $max ) = ( $self->param('limit'), $self->param('examples'), $self->param('max_lines') );
    $bad->('limit is 1 to 500') if $limit < 1 || $limit > 500;
    $bad->('examples is 0 to 100') if $examples < 0 || $examples > 100;
    $bad->('max_lines is 1 or more') if $max < 1;
    $bad->('min_count is 1 or more') if $self->param('min_count') < 1;

    my @dom = ( [ 'is_reconciled', '=', JSON::PP::true ] );
    push @dom, [ 'journal_id', '=', $self->param('journal') ] if defined $self->param('journal');
    push @dom, [ 'date', '>=', $self->param('date_from') ] if defined $self->param('date_from');
    push @dom, [ 'date', '<=', $self->param('date_to') ] if defined $self->param('date_to');
    my $total = $self->client->model('account.bank.statement.line')->count( \@dom );
    my $sts   = $C->all_rows( $self, 'account.bank.statement.line', \@dom, [ $C->st_fields($series) ], order => 'date, id', max => $max );

    my $acct_j = $C->journal_accounts( $self, [ map { idof( $_->{journal_id} ) } @$sts ] );
    my $items  = $C->items_of_moves( $self, [ uniq( map { idof( $_->{move_id} ) } @$sts ) ] );
    my $acct   = $C->accounts( $self, [ map { idof( $_->{account_id} ) } map { @$_ } values %$items ] );
    my $tax    = $C->taxes( $self, [ map { @{ ids( $_->{tax_ids} ) } } map { @$_ } values %$items ] );

    my %group;
    for my $s (@$sts) {
        my $row   = $C->st_row( $s, $series );
        my $split = $C->split_items( $items->{ idof( $s->{move_id} ) } // [], $acct_j->{ idof( $s->{journal_id} ) } // {} );
        my $sig   = $C->signature( $split, $acct );
        my $n     = $C->norm_label( $row->{label} );
        my @parts;
        my %part;
        if ( $by{journal} ) { $part{journal} = $row->{journal}; push @parts, "journal $row->{journal}" }
        if ( $by{sign} )    { $part{sign} = $row->{amount} < 0 ? 'out' : 'in'; push @parts, $part{sign} }
        if ( $by{label} ) {
            $part{label} = $mode eq 'prefix' ? join( ' ', @{ $n->{prefix} }[ 0 .. ( @{ $n->{prefix} } < $words ? $#{ $n->{prefix} } : $words - 1 ) ] ) : join( ' ', @{ $n->{tokens} } );
            push @parts, $part{label} eq '' ? '(no text)' : $part{label};
        }
        if ( $by{partner} ) { $part{partner} = $row->{partner}; push @parts, defined $row->{partner} ? "partner $row->{partner}" : '(no partner)' }
        if ( $by{amount} ) {
            my $i = int( abs( $row->{amount} ) / $band + 1e-9 );
            $part{band} = [ 0 + sprintf( '%.2f', $i * $band ), 0 + sprintf( '%.2f', ( $i + 1 ) * $band ) ];
            push @parts, "$part{band}[0]-$part{band}[1]";
        }
        my $key = join ' | ', @parts;
        my $g = $group{$key} //= { key => $key, parts => \%part, lines => [] };
        push @{ $g->{lines} }, { row => $row, sig => $sig, norm => $n, split => $split };
    }

    my @groups = sort { @{ $b->{lines} } <=> @{ $a->{lines} } || $a->{key} cmp $b->{key} } grep { @{ $_->{lines} } >= $self->param('min_count') } values %group;
    my $gcount = scalar @groups;
    @groups = @groups[ 0 .. $limit - 1 ] if @groups > $limit;
    my $out = [ map { $self->_group( $_, $series, $acct, $tax, $examples, \%by, $mode, $band ) } @groups ];
    return {
        series => 0 + $series, filter => { journal => $self->param('journal'), date_from => $self->param('date_from'), date_to => $self->param('date_to') },
        lines => scalar @$sts, history_lines => 0 + $total, truncated => ( $total > @$sts ? JSON::PP::true : JSON::PP::false ),
        key => { by => [ grep { $by{$_} } qw(journal sign label partner amount) ], label_mode => $mode, label_words => 0 + $words, amount_band => defined $band ? 0 + $band : undef, min_count => 0 + $self->param('min_count') },
        group_count => 0 + keys %group, listed => scalar @$out, groups => $out, normalisation => $RULE,
    };
}

sub _group ($self, $g, $series, $acct, $tax, $examples, $by, $mode, $band) {
    my $C     = 'Odoo::Pack::Recon::Common';
    my @lines = @{ $g->{lines} };
    my ( @amt, %dates, %partner, %models );
    for my $l (@lines) {
        push @amt, $l->{row}{amount};
        $dates{ $l->{row}{date} } = 1;
        $partner{ $l->{row}{partner} // 0 } = 1;
        $models{$_} = $l->{sig}{models}{$_} for keys %{ $l->{sig}{models} };
    }
    my @d = sort keys %dates;
    my ( $min, $max ) = ( ( sort { $a <=> $b } @amt )[0], ( sort { $b <=> $a } @amt )[0] );
    my $sum = 0;
    $sum += $_ for @amt;
    # the signatures, largest first
    my %sig;
    push @{ $sig{ $_->{sig}{signature} } }, $_ for @lines;
    my @sigs = sort { @{ $sig{$b} } <=> @{ $sig{$a} } || $a cmp $b } keys %sig;
    my $dominant = $sigs[0];
    my @sv = map {
        my $k = $_;
        my $ls = $sig{$k};
        my $first = $ls->[0]{sig}{elements};
        +{
            signature => $k, count => scalar @$ls, share => 0 + sprintf( '%.4f', @$ls / @lines ),
            elements => [ map { +{
                kind => $_->{kind}, account => $acct->{ $_->{account} // 0 } // { id => $_->{account} }, taxes => [ map { $tax->{$_} // { id => $_ } } @{ $_->{taxes} } ],
            } } @$first ],
            sample_lines => [ map { $_->{row}{line} } grep { defined } @$ls[ 0 .. ( $examples < @$ls ? $examples : scalar @$ls ) - 1 ] ],
        }
    } @sigs;
    my @exc = grep { $_->{sig}{signature} ne $dominant } @lines;
    my @exv = map { +{ line => $_->{row}{line}, date => $_->{row}{date}, label => $_->{row}{label}, amount => $_->{row}{amount}, signature => $_->{sig}{signature} } }
        grep { defined } @exc[ 0 .. ( $examples < @exc ? $examples : scalar @exc ) - 1 ];
    my $single_partner = keys %partner == 1 && !exists $partner{0} ? ( keys %partner )[0] : undef;
    my $fragments = $mode eq 'tokens' ? $self->_common_tokens( \@lines ) : [];
    my ( $draft, $why ) = $self->_draft( $g, \@lines, $sig{$dominant}, $series, $acct, $by, $mode, $band, $single_partner, $fragments );
    return {
        key => $g->{key}, parts => $g->{parts}, count => scalar @lines, amount => { min => 0 + $min, max => 0 + $max, sum => 0 + sprintf( '%.2f', $sum ) },
        dates => { from => $d[0], to => $d[-1] }, partner => $single_partner,
        ( $self->param('line_ids') ? ( line_ids => [ map { $_->{row}{line} } @lines ] ) : () ),
        signatures => \@sv, dominant => $dominant, exceptions => { count => scalar @exc, lines => \@exv },
        models => [ map { my $mid = $_; +{ id => 0 + $mid, name => $models{$mid}, lines => scalar( grep { exists $_->{sig}{models}{$mid} } @lines ) } } sort { $a <=> $b } keys %models ],
        label_fragments => $fragments,
        draft => $draft, ( $draft ? () : ( draft_reason => $why ) ),
    };
}

# the letter-only words every line of the group holds, longest first
sub _common_tokens ($self, $lines) {
    my %n;
    for my $l (@$lines) { $n{$_}++ for @{ $l->{norm}{tokens} } }
    return [ sort { length($b) <=> length($a) || $a cmp $b } grep { $n{$_} == @$lines } keys %n ];
}

sub _draft ($self, $g, $lines, $dom_lines, $series, $acct, $by, $mode, $band, $partner, $fragments) {
    my $sig = $dom_lines->[0]{sig};
    return ( undef, 'the dominant signature is no counterpart at all (an entry with only its liquidity and suspense items)' ) if !@{ $sig->{elements} };
    my @match = grep { $_->{kind} eq 'match' } @{ $sig->{elements} };
    my @write = grep { $_->{kind} eq 'writeoff' } @{ $sig->{elements} };
    my $rule  = @match ? 'invoice_matching' : 'writeoff_suggestion';
    my %signs = map { ( $_->{row}{amount} < 0 ? 'out' : 'in' ) => 1 } @$lines;
    my $nature = keys %signs > 1 ? 'both' : $signs{in} ? 'amount_received' : 'amount_paid';
    my %jr = map { ( $_->{row}{journal} // 0 ) => 1 } @$lines;
    my $label_part = '';
    my %d = ( rule_type => $rule, auto_reconcile => JSON::PP::false, match_nature => $nature, match_journal_ids => [ grep { $_ } sort { $a <=> $b } keys %jr ] );
    if ( $by->{label} ) {
        if ( $mode eq 'prefix' && length $g->{parts}{label} ) {
            my @w = split / /, $g->{parts}{label};
            $d{match_label} = 'match_regex';
            $d{match_label_param} = '[^a-z0-9]*' . join( '[^a-z0-9]+', @w );
            $label_part = $g->{parts}{label};
        }
        elsif ( $mode eq 'tokens' && @$fragments ) {
            $d{match_label} = 'contains';
            $d{match_label_param} = $fragments->[0];
            $label_part = $fragments->[0];
        }
    }
    if ( $by->{amount} && $g->{parts}{band} ) {
        @d{qw(match_amount match_amount_min match_amount_max)} = ( 'between', $g->{parts}{band}[0], $g->{parts}{band}[1] );
    }
    if ( defined $partner ) { $d{match_partner} = JSON::PP::true; $d{match_partner_ids} = [$partner] }
    $d{counterpart_type} = 'general' if $series == 18;
    $d{name} = join ' ', grep { length } 'Draft', ( $nature eq 'amount_received' ? 'in' : $nature eq 'amount_paid' ? 'out' : '' ), $label_part || ( @write ? $write[0]{code} : $match[0]{code} );
    # the write-off lines
    my @lines_out;
    if (@write) {
        my $example = $dom_lines->[0];
        my $amount  = abs $example->{row}{amount};
        my $pcts = $self->_percentages( $example, \@write, $amount );
        my $i = 0;
        for my $w (@write) {
            my $label = $self->_common_label( $dom_lines, $w );
            push @lines_out, {
                account_id => $w->{account}, label => $label, amount_type => 'percentage', amount_string => $pcts->[$i], tax_ids => $w->{taxes},
                force_tax_included => @{ $w->{taxes} } ? JSON::PP::true : JSON::PP::false, sequence => $i + 1,
            };
            $i++;
        }
    }
    $d{line_ids} = \@lines_out;
    $d{partner_mapping_line_ids} = [];
    return ( \%d, undef );
}

# each write-off item's share of the statement amount (the item and the tax items of its taxes), 100 for a single item
sub _percentages ($self, $example, $write, $amount) {
    my $C = 'Odoo::Pack::Recon::Common';
    return ['100'] if @$write == 1;
    my @items = @{ $example->{split}{other} };
    my @tax   = @{ $example->{split}{tax} };
    my @p;
    my $used = 0;
    for my $i ( 0 .. $#$write ) {
        my $w = $write->[$i];
        if ( $i == $#$write ) { push @p, sprintf( '%.2f', 100 - $used ); last }
        my $gross = abs( Odoo::Pack::Recon::Common::num( $w->{line}{balance} ) );
        for my $t (@tax) {
            my $tid = Odoo::Pack::Recon::Common::idof( $t->{tax_line_id} );
            $gross += abs( Odoo::Pack::Recon::Common::num( $t->{balance} ) ) if grep { $_ == $tid } @{ $w->{taxes} };
        }
        my $pct = $amount ? sprintf( '%.2f', 100 * $gross / $amount ) : '0.00';
        $used += $pct;
        push @p, $pct;
    }
    return \@p;
}

# the write-off item's label when every line of the signature carries the same one
sub _common_label ($self, $dom_lines, $w) {
    my %l;
    for my $x (@$dom_lines) {
        for my $e ( @{ $x->{sig}{elements} } ) {
            next if $e->{kind} ne 'writeoff' || $e->{text} ne $w->{text};
            $l{ Odoo::Pack::Recon::Common::text( $e->{line}{name} ) } = 1;
        }
    }
    return keys %l == 1 ? ( keys %l )[0] : '';
}

1;
