package Odoo::Pack::Recon::ModelTest;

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

Odoo::Pack::Recon::ModelTest - recon.model_test: a reconciliation model replayed against history

=head1 DESCRIPTION

A model (an existing one by id, or a draft dict such as C<recon.evidence> gives) replayed against the reconciled history of a journal and
date range. The conditions are Odoo 16's C<_is_applicable_for>, term by term (journals, amount nature and band, partner and its categories,
then label, note and transaction type compared in lower case, C<match_regex> with C<re.match> anchored at the start); on 18 Community Odoo has no code that
applies them and this is the replay of what the fields state. For each line the model selects it compares the model's counterpart with what was done:

=over 4

=item * a C<writeoff_suggestion> model agrees when the line's other items are exactly the model's write-off items (the same accounts and taxes, and the same amounts when no tax is involved) and nothing was matched to a document;

=item * an C<invoice_matching> model agrees when the line was matched to documents (and, if the model has write-off lines, anything written off is on its accounts). The search for the invoice (the tokens of the label, the amounts, the partner) is Odoo's engine and is not replayed.

=item * a C<writeoff_button> model is applied by a button and selects nothing.

=back

The counts are C<selected>, C<agreeing>, C<disagreeing> and, when C<lines> names the lines of a group, C<missed> (the group's lines the model did not select) and
C<selected_outside> (lines outside the group it selected). They are facts for the operator, never a verdict. C<applied_with_model> counts the history lines whose items name the model. With
C<queue> on, the unreconciled lines the model selects come with what the model proposes for each (a write-off model: the items its lines make; an
invoice-matching model: the open items of the partner, or with the same amount, that could be matched, for the first C<candidates_for> lines), to hand to C<recon.apply>.

Nothing is written, and no statement line is opened in a way that could reconcile it.

=cut

sub op_name ($class) { 'recon.model_test' }
sub summary ($class) { 'A reconciliation model (id or draft) replayed against reconciled history: lines selected, agreeing, disagreeing, missed; and the queue lines it selects with what it proposes' }
sub params ($class) {
    return {
        model    => { type => 'int',  help => 'an existing account.reconcile.model (id); give this or draft' },
        draft    => { type => 'json', help => 'a model as a dict of account.reconcile.model fields (the draft of recon.evidence)' },
        journal  => { type => 'int',  help => 'read the history of this journal only; default the model\'s journals, else all' },
        date_from => { type => 'str', help => 'history dated on or after this day (YYYY-MM-DD)' },
        date_to  => { type => 'str',  help => 'history dated on or before this day (YYYY-MM-DD)' },
        lines    => { type => 'list', help => 'the statement lines of the group the model is for (the line_ids of a group of recon.evidence), to count the missed' },
        examples => { type => 'int',  default => 20, help => 'lines described behind each count (0-200); the ids are always all listed' },
        max_lines => { type => 'int', default => 5000, help => 'most history lines read' },
        queue    => { type => 'bool', default => 1, help => 'also list the unreconciled lines the model selects, with what it proposes' },
        queue_from => { type => 'str', help => 'the queue: lines dated on or after this day (default: all unreconciled lines)' },
        queue_to => { type => 'str',  help => 'the queue: lines dated on or before this day' },
        queue_max => { type => 'int', default => 500, help => 'most queue lines read' },
        candidates_for => { type => 'int', default => 20, help => 'queue lines an invoice-matching model lists open items for' },
    };
}
sub read_scope ($class) {
    return Odoo::Pack::Recon::Common::scope( Odoo::Pack::Recon::Common::S_LINES(), Odoo::Pack::Recon::Common::S_ITEMS(), Odoo::Pack::Recon::Common::S_MODELS() );
}
sub fields ($class) {
    return [
        { name => 'series',  meaning => 'The Odoo series read' },
        { name => 'model',   meaning => 'The model tested, in the shape recon.model_save takes (id when it exists)' },
        { name => 'applies', meaning => 'What applies models on this instance: applies (enterprise, oca or neither), oca_version, words' },
        { name => 'history', meaning => 'lines tested, history_lines (all the filter matches) and truncated' },
        { name => 'counts',  meaning => 'selected, agreeing, disagreeing, missed (null without lines), selected_outside (null without lines), not_selected, applied_with_model' },
        { name => 'lines',   meaning => 'agreeing, disagreeing, missed, selected_outside: each the full list of ids (ids) and a described sample (rows: line, date, label, amount, signature, reason)' },
        { name => 'queue',   meaning => 'selected (count of unreconciled lines the model selects), proposals (per line: the line, and proposal items for a write-off model, candidates for an invoice-matching one), not_proposed' },
        { name => 'notes',   meaning => 'What is not replayed, in words' },
    ];
}

sub report ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my $bad    = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "recon.model_test: $why", fix => 'oom-ops describe recon.model_test lists the parameters' ) };
    my ( $id, $draft ) = ( $self->param('model'), $self->param('draft') );
    $bad->('give a model (id) or a draft, not both') if defined $id && defined $draft;
    $bad->('give a model (id) or a draft') if !defined $id && !defined $draft;
    for my $d (qw(date_from date_to queue_from queue_to)) {
        my $v = $self->param($d);
        $bad->("$d must be YYYY-MM-DD") if defined $v && $v !~ /\A\d{4}-\d{2}-\d{2}\z/;
    }
    $bad->('examples is 0 to 200') if $self->param('examples') < 0 || $self->param('examples') > 200;
    my $model;
    if ( defined $id ) {
        $model = $C->model_view( $self, $series, $id ) or Odoo::Error->throw( kind => 'refused', code => 'unknown-model', message => "recon.model_test: there is no reconciliation model $id", fix => 'oom-ops run core.read --set model=account.reconcile.model lists them' );
    }
    else { $model = $C->draft_model( $draft, $series, 'recon.model_test' ) }
    my @journals = defined $self->param('journal') ? ( $self->param('journal') ) : @{ $model->{match_journal_ids} };
    my $group = defined $self->param('lines') ? { map { $_ => 1 } map { /\A\d+\z/ ? 0 + $_ : $bad->("lines must be statement line ids, got '$_'") } @{ $self->param('lines') } } : undef;

    my $h    = $C->history( $self, $series, journals => \@journals, date_from => $self->param('date_from'), date_to => $self->param('date_to'), max => $self->param('max_lines') );
    my $need_cat = @{ $model->{match_partner_category_ids} };
    my $partners = $need_cat ? $C->partners_of( $self, [ map { $_->{row}{partner} } @{ $h->{lines} } ] ) : {};
    my $button   = $model->{rule_type} eq 'writeoff_button';
    my ( @agree, @disagree, @selected, @missed, @outside, $applied );
    my %detail;
    for my $x ( @{ $h->{lines} } ) {
        my $row = $x->{row};
        $applied++ if defined $model->{id} && exists $x->{sig}{models}{ $model->{id} };
        next if $button;
        my ( $ok, $why ) = $self->_selects( $model, $row, $partners );
        if ( !defined $ok ) { Odoo::Error->throw( kind => 'usage', message => "recon.model_test: $why", fix => 'a regex in a model is applied with Python\'s re.match; write it so that Perl reads it the same way' ) }
        if ($ok) {
            push @selected, $row->{line};
            my ( $same, $reason ) = $self->_compare( $model, $x, $h->{acct} );
            $detail{ $row->{line} } = { line => $row->{line}, date => $row->{date}, label => $row->{label}, amount => $row->{amount}, signature => $x->{sig}{signature}, reason => $reason };
            push @{ $same ? \@agree : \@disagree }, $row->{line};
            push @outside, $row->{line} if $group && !$group->{ $row->{line} };
        }
        elsif ( $group && $group->{ $row->{line} } ) {
            push @missed, $row->{line};
            $detail{ $row->{line} } = { line => $row->{line}, date => $row->{date}, label => $row->{label}, amount => $row->{amount}, signature => $x->{sig}{signature}, reason => "not selected: $why" };
        }
    }
    # group lines that are not in the history read at all
    my %in = map { $_->{row}{line} => 1 } @{ $h->{lines} };
    my @absent = $group ? grep { !$in{$_} } sort { $a <=> $b } keys %$group : ();
    my $ex = $self->param('examples');
    my $desc = sub ($ids) { [ map { $detail{$_} } grep { defined $detail{$_} } @$ids[ 0 .. ( $ex < @$ids ? $ex : scalar @$ids ) - 1 ] ] };
    my $notes = [
        $model->{rule_type} eq 'invoice_matching' ? 'invoice_matching: the lines the model selects are compared with whether they were matched to documents; the search for the invoice (label tokens, amounts, partner) is Odoo\'s engine and is not replayed'
            : $button ? 'writeoff_button: the model is applied by a button, so its conditions select nothing' : 'writeoff_suggestion: the lines are compared with the model\'s own items',
        ( $series == 18 ? 'Odoo 18 Community has no code that applies a reconciliation model: the conditions are replayed from the model\'s fields as Odoo 16 states them' : () ),
        ( @absent ? scalar(@absent) . ' line(s) of the group are not in the history read (' . join( ', ', @absent[ 0 .. ( @absent < 10 ? $#absent : 9 ) ] ) . ( @absent > 10 ? ', ...' : '' ) . '): not reconciled, outside the filter or past max_lines' : () ),
    ];
    my $out = {
        series => 0 + $series, model => $model, applies => $C->appliers($self),
        history => { lines => scalar @{ $h->{lines} }, history_lines => 0 + $h->{total}, truncated => $h->{total} > @{ $h->{lines} } ? JSON::PP::true : JSON::PP::false },
        counts => {
            selected => scalar @selected, agreeing => scalar @agree, disagreeing => scalar @disagree,
            missed => $group ? 0 + @missed + @absent : undef, selected_outside => $group ? scalar @outside : undef,
            not_selected => scalar( @{ $h->{lines} } ) - scalar(@selected), applied_with_model => 0 + ( $applied // 0 ),
        },
        lines => {
            agreeing => { ids => \@agree, rows => $desc->( \@agree ) }, disagreeing => { ids => \@disagree, rows => $desc->( \@disagree ) },
            missed => { ids => [ @missed, @absent ], rows => $desc->( \@missed ) }, selected_outside => { ids => \@outside, rows => $desc->( \@outside ) },
        },
        notes => $notes,
    };
    $out->{queue} = $self->_queue( $model, $series, \@journals, $partners, $h ) if $self->param('queue') && !$button;
    return $out;
}

# Whether the model's conditions select the line: (1), (0, reason) or (undef, why not decidable)
sub _selects ($self, $m, $row, $partners) {
    my $C = 'Odoo::Pack::Recon::Common';
    my $partner;
    if ( defined $row->{partner} ) { $partner = $partners->{ $row->{partner} } // { id => $row->{partner}, categories => [] } }
    elsif ( defined( my $p = $C->partner_of_mapping( $m, $row ) ) ) { $partner = $partners->{$p} // { id => $p, categories => [] } }
    return $C->applicable( $m, $row, $partner );
}

# What the model would have made against what was done: (1) or (0, reason)
sub _compare ($self, $m, $x, $acct) {
    my $sig = $x->{sig};
    my @match = grep { $_->{kind} eq 'match' } @{ $sig->{elements} };
    my @write = grep { $_->{kind} eq 'writeoff' } @{ $sig->{elements} };
    if ( $m->{rule_type} eq 'invoice_matching' ) {
        return ( 0, 'it was not matched to a document' . ( @write ? ' (written off to ' . join( ', ', map { $_->{code} } @write ) . ')' : '' ) ) if !@match;
        my %ok = map { $_->{account_id} => 1 } @{ $m->{line_ids} };
        my @extra = grep { !$ok{ $_->{account} // 0 } } @write;
        return ( 0, 'it was matched to documents and also written off to ' . join( ', ', map { $_->{code} } @extra ) . ', which the model does not make' ) if @extra;
        return (1);
    }
    return ( 0, 'it was matched to documents, not written off' ) if @match;
    return ( 0, 'nothing was written off' ) if !@write;
    my $p = Odoo::Pack::Recon::Common->proposal( $m, $x->{row}{amount} );
    my @want = $p->{unsupported} ? map { { account => $_->{account_id}, taxes => [ sort { $a <=> $b } @{ $_->{tax_ids} } ] } } @{ $m->{line_ids} }
        : map { { account => $_->{account}, taxes => [ sort { $a <=> $b } @{ $_->{taxes} } ], amount => $_->{amount} } } @{ $p->{lines} };
    my $name = sub ($ac, $t) { my $code = $acct->{ $ac // 0 }{code} // $ac // '?'; return $code . ( @$t ? ' with tax ' . join( '+', @$t ) : '' ) };
    my ( %want, %got );
    $want{ $name->( $_->{account}, $_->{taxes} ) }++ for @want;
    $got{ $name->( $_->{account}, $_->{taxes} ) }++ for @write;
    for my $k ( sort keys %{ { %want, %got } } ) {
        return ( 0, "the model makes " . ( $want{$k} // 0 ) . " item(s) on account $k, " . ( $got{$k} // 0 ) . ' were made' ) if ( $want{$k} // 0 ) != ( $got{$k} // 0 );
    }
    # amounts, where no tax is involved
    if ( !$p->{unsupported} && !grep { @{ $_->{taxes} } } @want ) {
        my @w = sort { $a <=> $b } map { $_->{amount} } @want;
        my @g = sort { $a <=> $b } map { 0 + sprintf( '%.2f', num( $_->{line}{balance} ) ) } @write;
        for my $i ( 0 .. $#w ) { return ( 0, "the model makes $w[$i], $g[$i] was made" ) if abs( $w[$i] - ( $g[$i] // 0 ) ) > 5e-3 }
    }
    return (1);
}

sub _queue ($self, $m, $series, $journals, $partners, $h) {
    my $C = 'Odoo::Pack::Recon::Common';
    my @dom = ( [ 'is_reconciled', '=', JSON::PP::false ] );
    push @dom, [ 'journal_id', 'in', $journals ] if @$journals;
    push @dom, [ 'date', '>=', $self->param('queue_from') ] if defined $self->param('queue_from');
    push @dom, [ 'date', '<=', $self->param('queue_to') ] if defined $self->param('queue_to');
    my $rows = $C->all_rows( $self, 'account.bank.statement.line', \@dom, [ $C->st_fields($series) ], order => 'date desc, id desc', max => $self->param('queue_max') );
    my $parts = $m->{match_partner_category_ids} && @{ $m->{match_partner_category_ids} } ? $C->partners_of( $self, [ map { idof( $_->{partner_id} ) } @$rows ] ) : {};
    my ( @prop, $n, $given );
    my $lim = $self->param('candidates_for');
    for my $s (@$rows) {
        my $row = $C->st_row( $s, $series );
        my ( $ok, $why ) = $self->_selects( $m, $row, $parts );
        next if !$ok;
        $n++;
        my %p = ( line => $row->{line}, date => $row->{date}, label => $row->{label}, amount => $row->{amount}, partner => $row->{partner} );
        if ( $m->{rule_type} eq 'writeoff_suggestion' ) {
            my $pr = $C->proposal( $m, $row->{amount} );
            if   ( $pr->{unsupported} ) { $p{proposal} = undef; $p{reason} = $pr->{unsupported} }
            else { $p{proposal} = [ map { +{ account => $_->{account}, label => $_->{label} || $row->{label}, amount => $_->{amount}, taxes => $_->{taxes} } } @{ $pr->{lines} } ]; $p{left} = $pr->{left} }
        }
        elsif ( $m->{rule_type} eq 'invoice_matching' ) {
            if ( $given++ < $lim ) { $p{candidates} = $self->_candidates( $row ) }
            else { $p{candidates} = undef; $p{reason} = 'candidates_for reached' }
        }
        push @prop, \%p;
    }
    return { selected => 0 + ( $n // 0 ), read => scalar @$rows, proposals => \@prop };
}

# the open receivable and payable items that could be matched to a queue line, with why
sub _candidates ($self, $row) {
    my $C = 'Odoo::Pack::Recon::Common';
    my @dom = ( [ 'parent_state', '=', 'posted' ], [ 'reconciled', '=', JSON::PP::false ], [ 'account_id.account_type', 'in', [qw(asset_receivable liability_payable)] ],
        [ 'balance', $row->{amount} > 0 ? '>' : '<', 0 ] );
    if   ( defined $row->{partner} ) { push @dom, [ 'partner_id', '=', $row->{partner} ] }
    else                             { push @dom, [ 'amount_residual', '=', $row->{amount} ] }
    my $items = $self->client->model('account.move.line')->search_read( \@dom, [qw(id move_id partner_id date date_maturity name balance amount_residual account_id)], order => 'date, id', limit => 30 );
    my $label = lc( $row->{label} );
    ( my $flat = $label ) =~ s/[^a-z0-9]//g;
    return [ map {
        my $number = text( labelof( $_->{move_id} ) );
        ( my $n = lc $number ) =~ s/[^a-z0-9]//g;
        my @why;
        push @why, 'partner' if defined $row->{partner};
        push @why, 'reference in label' if length $n >= 4 && index( $flat, $n ) >= 0;
        push @why, 'amount equals the residual' if abs( num( $_->{amount_residual} ) - $row->{amount} ) < 5e-3;
        +{ item => $_->{id}, number => $number, partner => idof( $_->{partner_id} ), date => text( $_->{date} ), due => text( $_->{date_maturity} ), residual => money( $_->{amount_residual} ), why => \@why }
    } @$items ];
}

1;
