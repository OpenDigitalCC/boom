package Odoo::Pack::Recon::ModelSave;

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

Odoo::Pack::Recon::ModelSave - recon.model_save: create or update a reconciliation model from a draft

=head1 DESCRIPTION

Creates an C<account.reconcile.model> from a draft dict (the C<draft> of C<recon.evidence>, edited), with its counterpart lines and partner
mapping lines, or with C<id> updates that model to the draft. C<auto_reconcile> is off unless the draft says otherwise; turning it on
is C<recon.model_auto>'s, which shows the model's test counts at the decision. A create is held when a model of that name exists (C<name-exists>,
naming it: give its C<id> to update it, or another name). An update writes the header fields the draft names; when the draft names
C<line_ids> (or C<partner_mapping_line_ids>) they replace the model's, line by line in order: a line is written in place, a
surplus line removed, a new one made. The plan holds a record (an account, a tax, a journal, a partner) that does not exist
(C<unknown-record>), by name. Revert removes a model this run made, and puts back the fields and lines it wrote; lines it removed are not made again.

The answer's plan note says what applies the model on this instance (Enterprise accounting, OCA C<account_reconcile_oca> and its version, or
neither, in which case the model is stored and C<recon.apply> applies it).

=cut

sub op_name ($class) { 'recon.model_save' }
sub summary ($class) { 'Create or update a reconciliation model from a draft dict, with its counterpart lines and partner mapping; auto_reconcile stays off unless the draft sets it' }
sub params ($class) {
    return {
        draft => { type => 'json', required => 1, help => 'the model as a dict of account.reconcile.model fields, with line_ids and partner_mapping_line_ids (the draft of recon.evidence)' },
        id    => { type => 'int',  help => 'update this model (id) instead of creating one' },
    };
}
sub buckets ($class) {
    return [
        { name => 'create',      meaning => 'a new reconciliation model is made, with its lines' },
        { name => 'update',      meaning => 'the header fields of the model are written' },
        { name => 'unchanged',   meaning => 'the model already holds what the draft names' },
        { name => 'line-create', meaning => 'a counterpart or partner mapping line is added to the model' },
        { name => 'line-update', meaning => 'a line is written in place' },
        { name => 'line-remove', meaning => 'a surplus line is removed (revert does not make it again)' },
    ];
}
sub holds ($class) {
    return [
        { name => 'name-exists',    meaning => 'a model of that name exists: update it by id or choose another name' },
        { name => 'unknown-model',  meaning => 'no reconciliation model has the id given to update' },
        { name => 'unknown-record', meaning => 'an account, tax, journal or partner the draft names does not exist' },
        { name => 'no-name',        meaning => 'a new model needs a name' },
    ];
}
sub read_scope ($class) {
    return Odoo::Pack::Recon::Common::scope( Odoo::Pack::Recon::Common::S_MODELS(), { 'account.account' => ['search_read'], 'account.journal' => ['search_read'], 'res.partner.category' => ['search_read'] } );
}
sub write_scope ($class) {
    return {
        'account.reconcile.model' => [qw(create write unlink)], 'account.reconcile.model.line' => [qw(create write unlink)],
        'account.reconcile.model.partner.mapping' => [qw(create write unlink)],
    };
}

# the model's header fields in the form Odoo is written
sub _header ($self, $d, $series) {
    my %v;
    for my $k ( sort keys %$d ) {
        next if $k =~ /\A(?:id|line_ids|partner_mapping_line_ids)\z/;
        my $x = $d->{$k};
        if    ( ref $x eq 'ARRAY' ) { $v{$k} = [ [ 6, 0, $x ] ] }
        elsif ( ref $x )            { $v{$k} = $x ? JSON::PP::true : JSON::PP::false }
        else                        { $v{$k} = $x }
    }
    return \%v;
}

sub _line_vals ($l) {
    return {
        account_id => $l->{account_id}, label => $l->{label}, amount_type => $l->{amount_type}, amount_string => $l->{amount_string},
        tax_ids => [ [ 6, 0, $l->{tax_ids} ] ], force_tax_included => $l->{force_tax_included}, sequence => $l->{sequence},
        ( defined $l->{analytic_distribution} ? ( analytic_distribution => $l->{analytic_distribution} ) : () ),
    };
}
sub _map_vals ($l) { return { partner_id => $l->{partner_id}, payment_ref_regex => $l->{payment_ref_regex}, narration_regex => $l->{narration_regex} } }

# the records the draft names must exist
sub _missing ($self, $d) {
    my $C = 'Odoo::Pack::Recon::Common';
    my %want = (
        'account.account' => [ map { $_->{account_id} } @{ $d->{line_ids} // [] } ],
        'account.tax'     => [ map { @{ $_->{tax_ids} } } @{ $d->{line_ids} // [] } ],
        'account.journal' => $d->{match_journal_ids} // [],
        'res.partner'     => [ @{ $d->{match_partner_ids} // [] }, map { $_->{partner_id} } @{ $d->{partner_mapping_line_ids} // [] } ],
        'res.partner.category' => $d->{match_partner_category_ids} // [],
    );
    my @out;
    for my $model ( sort keys %want ) {
        my @ids = uniq( grep { defined } @{ $want{$model} } );
        next if !@ids;
        my %have = map { $_->{id} => 1 } @{ $C->by_ids( $self, $model, \@ids, ['id'] ) };
        push @out, map { "$model $_" } grep { !$have{$_} } @ids;
    }
    return @out;
}

sub plan ($self) {
    my $C      = 'Odoo::Pack::Recon::Common';
    my $series = $C->need($self);
    my $d      = $C->draft_model( $self->param('draft'), $series, 'recon.model_save' );
    my $id     = $self->param('id') // $d->{id};
    my $plan   = $self->new_plan( input_count => 1 );
    my $app    = $C->appliers($self);
    $plan->note( $app->{words} );
    my @missing = $self->_missing($d);
    my $key = defined $id ? "model $id" : 'model ' . ( $d->{name} // '' );
    if (@missing) {
        $plan->add( bucket => 'unknown-record', action => 'hold', key => $key, reason => 'the draft names ' . join( ', ', @missing ) . ', which does not exist' );
        return $plan;
    }
    my $hdr = $self->_header($d, $series);
    if ( !defined $id ) {
        if ( !length( $d->{name} // '' ) ) { $plan->add( bucket => 'no-name', action => 'hold', key => $key, reason => 'a new model needs a name' ); return $plan }
        my $same = $self->client->model('account.reconcile.model')->search_read( [ [ 'name', '=', $d->{name} ] ], ['id'], limit => 1 );
        if (@$same) {
            $plan->add( bucket => 'name-exists', action => 'hold', key => $key, reason => "reconciliation model $same->[0]{id} is called '$d->{name}'; give id=$same->[0]{id} to update it, or another name" );
            return $plan;
        }
        my %vals = %$hdr;
        $vals{auto_reconcile} //= JSON::PP::false;
        $vals{line_ids} = [ map { [ 0, 0, _line_vals($_) ] } @{ $d->{line_ids} } ];
        $vals{partner_mapping_line_ids} = [ map { [ 0, 0, _map_vals($_) ] } @{ $d->{partner_mapping_line_ids} } ];
        $plan->add(
            bucket => 'create', action => 'create', model => 'account.reconcile.model', key => $key, vals => \%vals, unique_by => 'name',
            readback => [ 'name', 'rule_type', 'auto_reconcile' ],
            line => "create reconciliation model '$d->{name}' ($d->{rule_type}, auto_reconcile " . ( $vals{auto_reconcile} ? 'on' : 'off' ) . ') with ' . scalar( @{ $d->{line_ids} } ) . ' counterpart line(s)',
            reason => 'a draft model is stored; it applies nothing until something on the instance applies it or recon.apply is given it',
        );
        return $plan;
    }
    my $cur = $C->by_ids( $self, 'account.reconcile.model', [$id], [ $C->model_fields($series) ] )->[0];
    if ( !$cur ) { $plan->add( bucket => 'unknown-model', action => 'hold', key => $key, reason => "there is no reconciliation model $id" ); return $plan }
    # an update changes what the draft names: the defaults a draft is given for a new model are not a statement about an old one
    my %named = map { $_ => 1 } keys %{ $self->param('draft') };
    delete $hdr->{$_} for grep { !$named{$_} } keys %$hdr;
    # header: the fields the draft names that differ
    my ( %vals, %before );
    for my $k ( sort keys %$hdr ) {
        next if !exists $cur->{$k};
        my ( $want, $have ) = ( $hdr->{$k}, $cur->{$k} );
        if ( ref $want eq 'ARRAY' ) {
            my @w = sort { $a <=> $b } @{ $want->[0][2] };
            my @h = sort { $a <=> $b } @{ ids($have) };
            next if "@w" eq "@h";
        }
        elsif ( ref $want ) { next if ( $want ? 1 : 0 ) == ( $have ? 1 : 0 ) }
        elsif ( $k =~ /\A(?:match_amount_min|match_amount_max|payment_tolerance_param|past_months_limit|sequence)\z/ ) { next if abs( num($have) - num($want) ) < 1e-9 }
        else { next if text($have) eq text($want) }
        $vals{$k} = $want;
        $before{$k} = $have;
    }
    if (%vals) {
        $plan->add( bucket => 'update', action => 'write', model => 'account.reconcile.model', id => $id, key => $key, vals => \%vals, before => \%before,
            line => "update reconciliation model $id: " . join( ', ', sort keys %vals ), reason => 'the draft names these fields differently' );
    }
    else {
        $plan->add( bucket => 'unchanged', action => 'skip', key => $key, reason => "model $id already holds the header fields the draft names" );
    }
    for my $spec ( [ 'line_ids', 'account.reconcile.model.line', 'model_line_fields', \&_line_vals, 'line' ],
                   [ 'partner_mapping_line_ids', 'account.reconcile.model.partner.mapping', 'mapping_fields', \&_map_vals, 'partner mapping line' ] ) {
        my ( $field, $model, $fm, $tovals, $word ) = @$spec;
        next if !exists $self->param('draft')->{$field};
        my @cur = @{ $C->by_ids( $self, $model, ids( $cur->{$field} ), [ $C->$fm ] ) };
        @cur = sort { ( $a->{sequence} // 0 ) <=> ( $b->{sequence} // 0 ) || $a->{id} <=> $b->{id} } @cur;
        my @new = @{ $d->{$field} };
        for my $i ( 0 .. ( @cur > @new ? $#cur : $#new ) ) {
            my ( $c, $n ) = ( $cur[$i], $new[$i] );
            my $k2 = "$key $word " . ( $i + 1 );
            if ( $c && $n ) {
                my $v = $tovals->($n);
                my ( %w, %b );
                for my $f ( sort keys %$v ) {
                    next if !exists $c->{$f};
                    my ( $want, $have ) = ( $v->{$f}, $c->{$f} );
                    if ( ref $want eq 'ARRAY' ) { my @a = sort { $a <=> $b } @{ $want->[0][2] }; my @b2 = sort { $a <=> $b } @{ ids($have) }; next if "@a" eq "@b2" }
                    elsif ( ref $want && ref $want ne 'HASH' ) { next if ( $want ? 1 : 0 ) == ( $have ? 1 : 0 ) }
                    elsif ( $f eq 'account_id' || $f eq 'partner_id' ) { next if ( idof($have) // 0 ) == $want }
                    elsif ( $f eq 'sequence' ) { next if 0 + ( $have || 0 ) == $want }
                    elsif ( !ref $want ) { next if text($have) eq text($want) }
                    else { next }
                    $w{$f} = $want;
                    $b{$f} = $f eq 'account_id' || $f eq 'partner_id' ? idof($have) : $have;
                }
                if (%w) { $plan->add( bucket => 'line-update', action => 'write', model => $model, id => $c->{id}, key => $k2, vals => \%w, before => \%b, support => 1,
                    line => "update $word $c->{id} of model $id: " . join( ', ', sort keys %w ), reason => 'the draft names it differently' ) }
            }
            elsif ($n) {
                $plan->add( bucket => 'line-create', action => 'create', model => $model, key => $k2, vals => { %{ $tovals->($n) }, model_id => $id }, support => 1,
                    line => "add a $word to model $id", reason => 'the draft has more lines than the model' );
            }
            else {
                $plan->add( bucket => 'line-remove', action => 'unlink', model => $model, id => $c->{id}, key => $k2, support => 1,
                    line => "remove $word $c->{id} from model $id", reason => 'the draft has fewer lines than the model; revert does not make it again' );
            }
        }
    }
    return $plan;
}

1;
