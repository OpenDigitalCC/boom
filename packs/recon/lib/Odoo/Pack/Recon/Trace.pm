package Odoo::Pack::Recon::Trace;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';
use Odoo::Error;
use Odoo::Pack::Recon::Common;
BEGIN { Odoo::Pack::Recon::Common->export_to(__PACKAGE__) }

=head1 NAME

Odoo::Pack::Recon::Trace - recon.trace: a statement line and what it was reconciled to

=head1 DESCRIPTION

One or many statement lines traced to their journal items: the liquidity and suspense items of the line's entry, and every other
item with its account, partner, label, taxes and amount; for a reconciled line, the partials that join each item to an invoice, a bill
or a payment and the document each is (number, type, partner, date, amount), the write-off items (the ones with no partial, with the
reconciliation model that made them when one is named) and the matching key, the same on 16 and 18 (see
L<Odoo::Pack::Recon::Common/matching_groups>) with Odoo's own C<matching_number> text beside it. Nothing is written; no line is
opened in a way that could reconcile it.

=cut

sub op_name ($class) { 'recon.trace' }
sub summary ($class) { 'Statement lines traced: liquidity, suspense and counterpart items, the partials and the documents matched, the write-offs and the model that made them, a matching key the same on 16 and 18' }
sub params ($class) {
    return { lines => { type => 'list', required => 1, help => 'statement line ids, comma-separated (at most 200)' } };
}
sub read_scope ($class) {
    return Odoo::Pack::Recon::Common::scope( Odoo::Pack::Recon::Common::S_LINES(), Odoo::Pack::Recon::Common::S_ITEMS(), Odoo::Pack::Recon::Common::S_PARTIALS(),
        Odoo::Pack::Recon::Common::S_DOCS(), { 'account.tax' => ['search_read'] } );
}
sub fields ($class) {
    return [
        { name => 'series', meaning => 'The Odoo series read' },
        { name => 'count',  meaning => 'Lines traced' },
        { name => 'missing', meaning => 'The ids that are no statement line' },
        { name => 'rows',   meaning => 'One object per line: line, statement (the line as recon.queue gives it), entry (move, name), liquidity, suspense, counterparts, documents, write_offs, models, matching_keys, signature' },
    ];
}

my %DOC_TYPE = ( out_invoice => 'invoice', in_invoice => 'bill', out_refund => 'credit_note', in_refund => 'vendor_credit_note', entry => 'entry', out_receipt => 'receipt', in_receipt => 'receipt' );

sub report ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my @ids    = uniq( map { /\A[1-9]\d*\z/ ? 0 + $_ : Odoo::Error->throw( kind => 'usage', message => "recon.trace: lines must be statement line ids (whole numbers), got '$_'", fix => 'oom-ops describe recon.trace lists the parameters' ) } @{ $self->param('lines') } );
    Odoo::Error->throw( kind => 'usage', message => 'recon.trace: give at least one statement line id', fix => 'oom-ops describe recon.trace lists the parameters' ) if !@ids;
    Odoo::Error->throw( kind => 'usage', message => 'recon.trace: at most 200 lines at a time', fix => 'trace them in pages' ) if @ids > 200;

    my $sts = $C->by_ids( $self, 'account.bank.statement.line', \@ids, [ $C->st_fields($series) ] );
    my %st  = map { $_->{id} => $_ } @$sts;
    my @missing = grep { !$st{$_} } @ids;
    my $accts_j = $C->journal_accounts( $self, [ map { idof( $_->{journal_id} ) } @$sts ] );
    my $items   = $C->items_of_moves( $self, [ uniq( map { idof( $_->{move_id} ) } @$sts ) ] );

    # the counterpart items of every line, then their partials, the items on the other side and their entries
    my %split;
    my @cp;
    for my $s (@$sts) {
        my $sp = $C->split_items( $items->{ idof( $s->{move_id} ) } // [], $accts_j->{ idof( $s->{journal_id} ) } // {} );
        $split{ $s->{id} } = $sp;
        push @cp, map { $_->{id} } @{ $sp->{other} }, @{ $sp->{tax} };
    }
    my $partials = $C->partials_of( $self, [ uniq(@cp) ] );
    my %cp = map { $_ => 1 } @cp;
    my @other = uniq( grep { defined && !$cp{$_} } map { ( idof( $_->{debit_move_id} ), idof( $_->{credit_move_id} ) ) } @$partials );
    my $other_rows = @other ? $C->by_ids( $self, 'account.move.line', \@other, [ $C->ml_fields ] ) : [];
    my %orow = map { $_->{id} => $_ } @$other_rows;
    my $moves = @$other_rows ? $C->by_ids( $self, 'account.move', [ uniq( map { idof( $_->{move_id} ) } @$other_rows ) ], [qw(id name move_type ref partner_id date amount_total state)] ) : [];
    my %move = map { $_->{id} => $_ } @$moves;
    my $own_rows = [ map { @{ $_->{other} }, @{ $_->{tax} } } values %split ];
    my $groups = $C->matching_groups( $self, [ @$own_rows, @$other_rows ] );
    my $all_items = [ map { @{ $_->{other} }, @{ $_->{tax} }, @{ $_->{liquidity} }, @{ $_->{suspense} } } values %split ];
    my $acct = $C->accounts( $self, [ map { idof( $_->{account_id} ) } @$all_items, @$other_rows ] );
    my $tax  = $C->taxes( $self, [ map { @{ ids( $_->{tax_ids} ) }, idof( $_->{tax_line_id} ) } @$all_items ] );
    my %by_cp;
    for my $p (@$partials) {
        for my $side (qw(debit_move_id credit_move_id)) {
            my $mine = idof( $p->{$side} );
            push @{ $by_cp{$mine} }, $p if defined $mine && $cp{$mine};
        }
    }
    my %full_name;
    if ( $series == 16 ) {
        my @fids = uniq( grep { defined } map { idof( $_->{full_reconcile_id} ) } @$partials );
        $full_name{ $_->{id} } = text( $_->{name} ) for @fids ? @{ $C->by_ids( $self, 'account.full.reconcile', \@fids, [qw(id name)] ) } : ();
    }

    my $doc = sub ($row, $p, $mine_side) {
        my $mv = $move{ idof( $row->{move_id} ) // 0 } // {};
        my $pay = idof( $row->{payment_id} );
        return {
            move => idof( $row->{move_id} ), number => text( $mv->{name} // labelof( $row->{move_id} ) ), type => $pay ? 'payment' : ( $DOC_TYPE{ $mv->{move_type} // '' } // text( $mv->{move_type} ) || 'entry' ),
            payment => $pay ? { id => $pay, name => text( labelof( $row->{payment_id} ) ) } : undef,
            reference => text( $mv->{ref} ), partner => idof( $row->{partner_id} ), partner_name => text( labelof( $row->{partner_id} ) ),
            date => text( $mv->{date} // $row->{date} ), amount => money( $mv->{amount_total} // $row->{balance} ), state => text( $mv->{state} ),
            item => $row->{id}, item_balance => money( $row->{balance} ), item_residual => money( $row->{amount_residual} ),
        };
    };
    my $item_view = sub ($l) {
        return { item => $l->{id}, account => $acct->{ idof( $l->{account_id} ) // 0 } // { id => idof( $l->{account_id} ) }, partner => idof( $l->{partner_id} ), label => text( $l->{name} ),
            balance => money( $l->{balance} ), residual => money( $l->{amount_residual} ) };
    };

    my @rows;
    for my $id (@ids) {
        my $s = $st{$id} or next;
        my $sp = $split{$id};
        my ( @cps, %docs, @write, %models, %keys );
        for my $l ( @{ $sp->{other} }, @{ $sp->{tax} } ) {
            my $is_tax = idof( $l->{tax_line_id} ) ? 1 : 0;
            my @ps = sort { $a->{id} <=> $b->{id} } @{ $by_cp{ $l->{id} } // [] };
            my $key = $groups->{key_of}{ $l->{id} };
            my @pv;
            for my $p (@ps) {
                my ( $d, $c ) = ( idof( $p->{debit_move_id} ), idof( $p->{credit_move_id} ) );
                my $other = $d == $l->{id} ? $c : $d;
                my $orow = $orow{$other};
                my $dv = $orow ? $doc->( $orow, $p, $l->{id} ) : undef;
                push @pv, { id => $p->{id}, amount => money( $p->{amount} ), date => text( $p->{max_date} ), with_item => $other, role => $d == $l->{id} ? 'debit' : 'credit',
                    full_reconcile => idof( $p->{full_reconcile_id} ), document => $dv };
                $docs{ $dv->{item} } = $dv if $dv;
            }
            my $kind = $is_tax ? 'tax' : @ps ? 'matched' : 'writeoff';
            push @write, $l->{id} if $kind eq 'writeoff';
            my $mid = idof( $l->{reconcile_model_id} );
            $models{$mid} = text( labelof( $l->{reconcile_model_id} ) ) if $mid;
            $keys{$key} = 1 if defined $key;
            my $fid = idof( $l->{full_reconcile_id} );
            push @cps, {
                %{ $item_view->($l) }, kind => $kind, tax_line => bool($is_tax), tax => $is_tax ? ( $tax->{ idof( $l->{tax_line_id} ) } // { id => idof( $l->{tax_line_id} ) } ) : undef,
                taxes => [ map { $tax->{$_} // { id => $_ } } @{ ids( $l->{tax_ids} ) } ],
                reconcile_model => $mid ? { id => $mid, name => text( labelof( $l->{reconcile_model_id} ) ) } : undef,
                matching => { key => $key, raw => ( text( $l->{matching_number} ) ne '' ? text( $l->{matching_number} ) : undef ),
                    full_reconcile => $fid ? { id => $fid, name => $series == 16 ? ( $full_name{$fid} // undef ) : undef } : undef },
                partials => \@pv,
            };
        }
        my $sig = $C->signature( $sp, $acct );
        push @rows, {
            line => $id, statement => $C->st_row( $s, $series, tokens => 1 ), entry => { move => idof( $s->{move_id} ), name => text( labelof( $s->{move_id} ) ) },
            liquidity => [ map { $item_view->($_) } @{ $sp->{liquidity} } ], suspense => [ map { $item_view->($_) } @{ $sp->{suspense} } ],
            counterparts => \@cps, documents => [ map { $docs{$_} } sort { $a <=> $b } keys %docs ], write_offs => \@write,
            models => [ map { { id => 0 + $_, name => $models{$_} } } sort { $a <=> $b } keys %models ], matching_keys => [ sort keys %keys ],
            signature => $sig->{signature},
        };
    }
    return { series => 0 + $series, count => scalar @rows, missing => \@missing, rows => \@rows };
}

1;
