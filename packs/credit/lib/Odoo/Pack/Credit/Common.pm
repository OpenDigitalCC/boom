package Odoo::Pack::Credit::Common;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Exporter 'import';
use JSON::PP ();
use MIME::Base64 ();
use Time::Piece ();
use Time::Seconds ();

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Pack;

=head1 NAME

Odoo::Pack::Credit::Common - what the operations of the credit pack share

=head1 DESCRIPTION

Dates, the receivable items domain, the age buckets, the scope the operations declare, the rows form of
C<credit.remind> and C<credit.statement>, template lookup, and the chatter lines the pack writes and reads. Nothing here
decides who is chased: the pack lists and sends.

=cut

our @EXPORT_OK = qw(text num id_of name_of round today date add_days days_between day ids boolean bounds buckets bucket_terms open_items scope need
    currencies company module_installed template note_subtype rows html plain subject_domain read_subject items);

my $T = JSON::PP::true;
my $F = JSON::PP::false;

# --- values as Odoo gives them ----------------------------------------------------------------------------------------

sub text ($v) { return ( !defined $v || ref $v || $v eq '' ) ? '' : "$v" }
sub num  ($v) { return ( !defined $v || ref $v || $v eq '' ) ? 0 : 0 + $v }
sub id_of ($v) { return ref $v eq 'ARRAY' ? $v->[0] : ( ( !defined $v || ref $v || $v eq '' ) ? undef : 0 + $v ) }
sub name_of ($v) { return ref $v eq 'ARRAY' ? text( $v->[1] ) : '' }

# an amount to the places of its currency, as a number
sub round ( $x, $places = 2 ) { return 0 + sprintf( '%.*f', $places, $x ) }

# --- dates -------------------------------------------------------------------------------------------------------------

sub today () { return Time::Piece::localtime()->ymd }

sub date ( $who, $name, $v ) {
    return today() if !defined $v || $v eq '';
    Odoo::Error->throw( kind => 'usage', message => "$who: $name must be a date, YYYY-MM-DD, got '$v'" )
        if $v !~ /\A(\d{4})-(\d\d)-(\d\d)\z/ || !eval { Time::Piece->strptime( $v, '%Y-%m-%d' ); 1 } || Time::Piece->strptime( $v, '%Y-%m-%d' )->ymd ne $v;
    return $v;
}

sub add_days ( $date, $n ) { return ( Time::Piece->strptime( $date, '%Y-%m-%d' ) + $n * Time::Seconds::ONE_DAY )->ymd }
sub days_between ( $from, $to ) {
    return int( ( Time::Piece->strptime( $to, '%Y-%m-%d' )->epoch - Time::Piece->strptime( $from, '%Y-%m-%d' )->epoch ) / 86400 );
}
sub day ($v) { my $t = text($v); return $t =~ /\A(\d{4}-\d\d-\d\d)/ ? $1 : '' }

# --- parameters ------------------------------------------------------------------------------------------------------------

sub ids ( $who, $name, $v ) {
    my @v = ref $v eq 'ARRAY' ? @$v : defined $v && length $v ? split( /,/, $v ) : ();
    @v = grep { length } map { s/^\s+|\s+\z//gr } @v;
    my @bad = grep { !/\A[1-9]\d*\z/ } @v;
    Odoo::Error->throw( kind => 'usage', message => "$who: $name must be record ids (whole numbers), got '$bad[0]'" ) if @bad;
    return map { 0 + $_ } @v;
}

sub boolean ($v) { return $v && !( ref $v && !$v ) ? 1 : 0 }

# the age buckets: the upper bounds in days past due (30, 60, 90) and the labels they make
sub bounds ( $who, $v ) {
    my @b = ref $v eq 'ARRAY' ? @$v : split( /,/, $v // '30,60,90' );
    @b = grep { length } map { s/^\s+|\s+\z//gr } @b;
    Odoo::Error->throw( kind => 'usage', message => "$who: buckets are whole days in rising order, such as 30,60,90" )
        if !@b || grep( { !/\A[1-9]\d*\z/ } @b ) || grep( { $b[$_] <= $b[ $_ - 1 ] } 1 .. $#b );
    return map { 0 + $_ } @b;
}

# [ { label, from, to } ] with from and to the days past due (to undef: no upper end); current is from 0 to 0
sub buckets (@bounds) {
    my @out = ( { label => 'current', from => undef, to => 0 } );
    my $lo = 1;
    for my $b (@bounds) { push @out, { label => "$lo-$b", from => $lo, to => $b }; $lo = $b + 1 }
    push @out, { label => "over $bounds[-1]", from => $lo, to => undef };
    return @out;
}

# the domain terms that select a bucket's items by due date as at a date
sub bucket_terms ( $as_at, $bucket ) {
    return ( '|', [ 'date_maturity', '>=', $as_at ], [ 'date_maturity', '=', $F ] ) if !defined $bucket->{from};
    my @t;
    push @t, [ 'date_maturity', '<=', add_days( $as_at, -$bucket->{from} ) ];
    push @t, [ 'date_maturity', '>=', add_days( $as_at, -$bucket->{to} ) ] if defined $bucket->{to};
    return @t;
}

# --- the receivable items ------------------------------------------------------------------------------------------------------

# open receivable items of posted entries, dated up to the date; partners narrows them
sub open_items ( $as_at, @partners ) {
    return ( [ 'parent_state', '=', 'posted' ], [ 'account_type', '=', 'asset_receivable' ], [ 'reconciled', '=', $F ], [ 'date', '<=', $as_at ],
        ( @partners ? ( [ 'partner_id', 'in', [@partners] ] ) : ( [ 'partner_id', '!=', $F ] ) ) );
}

# --- scope -------------------------------------------------------------------------------------------------------------------

# merge declared scopes: { model => [methods] } maps
sub scope (@maps) {
    my %m;
    for my $map (@maps) { for my $model ( keys %$map ) { $m{$model}{$_} = 1 for @{ $map->{$model} } } }
    return { map { $_ => [ sort keys %{ $m{$_} } ] } keys %m };
}

sub need ( $name, %o ) { return Odoo::Ops::Pack->needs( $name, %o ) }

# --- currencies and the company ---------------------------------------------------------------------------------------------

# { id => { name, places } }
sub currencies ( $op, @ids ) {
    my %seen;
    @ids = grep { defined && !$seen{$_}++ } @ids;
    return {} if !@ids;
    my $rows = $op->client->model('res.currency')->search_read( [ [ 'id', 'in', \@ids ] ], [ 'id', 'name', 'decimal_places' ], context => { active_test => $F } );
    return { map { $_->{id} => { name => text( $_->{name} ), places => defined $_->{decimal_places} && !ref $_->{decimal_places} ? 0 + $_->{decimal_places} : 2 } } @$rows };
}

# the login's company and its currency: { id, name, currency_id, currency, places }
sub company ($op) {
    my $u = $op->client->model('res.users')->read_one( $op->client->uid, ['company_id'] );
    my $cid = id_of( $u->{company_id} );
    my $c = $op->client->model('res.company')->read_one( $cid, [ 'name', 'currency_id' ] );
    my $cur = id_of( $c->{currency_id} );
    my $cc = currencies( $op, $cur );
    return { id => $cid, name => text( $c->{name} ), currency_id => $cur, currency => $cc->{$cur}{name} // '', places => $cc->{$cur}{places} // 2 };
}

sub module_installed ( $op, $name ) {
    return scalar @{ $op->client->model('ir.module.module')->search_read( [ [ 'name', '=', $name ], [ 'state', '=', 'installed' ] ], ['name'] ) } ? 1 : 0;
}

# --- templates ------------------------------------------------------------------------------------------------------------------

# a mail.template by id or xml id: { id, name, model } or undef
sub template ( $op, $ref ) {
    return undef if !defined $ref || $ref eq '';
    my $m = $op->client->model('mail.template');
    if ( $ref =~ /\A\d+\z/ ) {
        my ($t) = @{ $m->search_read( [ [ 'id', '=', 0 + $ref ] ], [ 'id', 'name', 'model' ] ) };
        return $t ? { id => $t->{id}, name => text( $t->{name} ), model => text( $t->{model} ) } : undef;
    }
    return undef if $ref !~ /\A(\w+)\.([\w.]+)\z/;
    my $d = $op->client->model('ir.model.data')->search_read( [ [ 'module', '=', $1 ], [ 'name', '=', $2 ], [ 'model', '=', 'mail.template' ] ], ['res_id'] );
    return undef if !@$d;
    my ($t) = @{ $m->search_read( [ [ 'id', '=', $d->[0]{res_id} ] ], [ 'id', 'name', 'model' ] ) };
    return $t ? { id => $t->{id}, name => text( $t->{name} ), model => text( $t->{model} ) } : undef;
}

# the internal note subtype (mail.mt_note), the way a chatter note is made
sub note_subtype ($op) {
    my $d = $op->client->model('ir.model.data')->search_read( [ [ 'module', '=', 'mail' ], [ 'name', '=', 'mt_note' ], [ 'model', '=', 'mail.message.subtype' ] ], ['res_id'] );
    Odoo::Error->throw( kind => 'usage', message => 'the server has no internal note subtype (mail.mt_note); the chatter cannot take a note' ) if !@$d;
    return $d->[0]{res_id};
}

# --- the rows form ----------------------------------------------------------------------------------------------------------------

# the rows of rows (a .jsonl, .json or .csv path) or items (a list), as maps; none when neither is given
sub rows ( $who, $path, $items ) {
    Odoo::Error->throw( kind => 'usage', message => "$who: give rows or items, not both" ) if defined $path && defined $items;
    if ( defined $items ) {
        Odoo::Error->throw( kind => 'usage', message => "$who: items is a list of maps" ) if ref $items ne 'ARRAY' || grep { ref $_ ne 'HASH' } @$items;
        return @$items;
    }
    return () if !defined $path;
    Odoo::Error->throw( kind => 'usage', message => "$who: cannot read $path", fix => 'check the path exists and this user can read it' ) if !-r $path;
    open my $fh, '<:raw', $path or Odoo::Error->throw( kind => 'usage', message => "$who: cannot read $path: $!" );
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $json = Odoo::Ops::json();
    if ( $path =~ /\.jsonl\z/i ) {
        my $n = 0;
        return map { $n++; my $r = eval { $json->decode($_) }; Odoo::Error->throw( kind => 'usage', message => "$who: $path line $n is not a JSON map" ) if ref $r ne 'HASH'; $r } grep { /\S/ } split /\n/, $raw;
    }
    if ( $path =~ /\.json\z/i ) {
        my $r = eval { $json->decode($raw) };
        Odoo::Error->throw( kind => 'usage', message => "$who: $path must hold a list of maps" ) if ref $r ne 'ARRAY' || grep { ref $_ ne 'HASH' } @$r;
        return @$r;
    }
    if ( $path =~ /\.csv\z/i ) {
        require Text::CSV_XS;
        my $csv = Text::CSV_XS->new( { binary => 1, auto_diag => 0 } );
        open my $in, '<:encoding(UTF-8)', \$raw or Odoo::Error->throw( kind => 'usage', message => "$who: cannot read $path" );
        my $head = $csv->getline($in) or Odoo::Error->throw( kind => 'usage', message => "$who: $path has no header row" );
        s/^\x{FEFF}// for $head->[0];
        my @out;
        while ( my $cells = $csv->getline($in) ) {
            next if !grep { defined && /\S/ } @$cells;
            my %r;
            @r{@$head} = @$cells;
            push @out, { map { $_ => $r{$_} } grep { defined $r{$_} && length $r{$_} } keys %r };
        }
        return @out;
    }
    Odoo::Error->throw( kind => 'usage', message => "$who: rows is a .jsonl, .json or .csv file, got $path" );
}

# --- the items of customers ---------------------------------------------------------------------------------------------------

our $LINE_FIELDS = 'move_id,partner_id,date,date_maturity,amount_residual,amount_residual_currency,amount_currency,currency_id,name';

# the line rows core.read gave ($LINE_FIELDS), with their entries read, as item maps in the order of the lines:
# line, move, name, ref, move_type, invoice_date, date, due, days_past_due, age_days, original, paid, residual,
# residual_company, currency, payment_state; with payments => 1 the payments applied, with pdf => 1 the invoice PDF
sub items ( $op, $lines, $as_at, %o ) {
    return [] if !@$lines;
    my %mv = map { $_ => 1 } grep { defined } map { id_of( $_->{move_id} ) } @$lines;
    my @mids = sort { $a <=> $b } keys %mv;
    my @mf = qw(name ref invoice_date move_type payment_state);
    push @mf, 'invoice_payments_widget' if $o{payments};
    my $mr = Odoo::Ops::Pack->page( $op, model => 'account.move', ids => \@mids, fields => join( ',', @mf ), limit => scalar @mids, archived => 1 );
    my %move = map { $_->{id} => $_ } @{ $mr->{rows} };
    my %pdf;
    if ( $o{pdf} ) {
        my $att = $op->client->model('ir.attachment')->search_read( [ [ 'res_model', '=', 'account.move' ], [ 'res_id', 'in', \@mids ], [ 'mimetype', '=', 'application/pdf' ] ],
            [ 'id', 'res_id', 'name' ], order => 'id' );
        $pdf{ $_->{res_id} } = $_ for @$att;
    }
    my $cur = currencies( $op, map { id_of( $_->{currency_id} ) } @$lines );
    my @out;
    for my $l (@$lines) {
        my $mid = id_of( $l->{move_id} );
        my $m = $move{$mid} // {};
        my $c = id_of( $l->{currency_id} );
        my $places = $cur->{ $c // 0 }{places} // 2;
        my $due = day( $l->{date_maturity} );
        my $from = day( $m->{invoice_date} ) || day( $l->{date} );
        my ( $orig, $res ) = ( round( num( $l->{amount_currency} ), $places ), round( num( $l->{amount_residual_currency} ), $places ) );
        my %item = (
            line => 0 + $l->{id}, move => $mid, name => text( $l->{move_id_name} ), ref => text( $m->{ref} ), move_type => text( $m->{move_type} ),
            invoice_date => day( $m->{invoice_date} ), date => day( $l->{date} ), due => $due,
            days_past_due => ( $due ne '' && $due lt $as_at ? days_between( $due, $as_at ) : 0 ),
            age_days => ( $from ne '' && $from le $as_at ? days_between( $from, $as_at ) : 0 ),
            original => $orig, paid => round( $orig - $res, $places ), residual => $res, residual_company => num( $l->{amount_residual} ),
            currency => $cur->{ $c // 0 }{name} // '', payment_state => text( $m->{payment_state} ),
        );
        if ( $o{payments} ) {
            my $w = $m->{invoice_payments_widget};
            $w = eval { Odoo::Ops::json()->decode($w) } if defined $w && !ref $w && length $w;
            $item{payments} = [ map { +{ date => day( $_->{date} ), amount => num( $_->{amount} ), ref => text( $_->{ref} ), journal => text( $_->{journal_name} ),
                    method => text( $_->{payment_method_name} ), move => id_of( $_->{move_id} ), payment => id_of( $_->{account_payment_id} ) } }
                    @{ ref $w eq 'HASH' && ref $w->{content} eq 'ARRAY' ? $w->{content} : [] } ];
        }
        if ( $o{pdf} ) {
            my $a = $pdf{$mid};
            $item{pdf} = { report => 'account.account_invoices', available => ( $item{move_type} =~ /\Aout_(?:invoice|refund)\z/ ? 1 : 0 ), stored => $a ? 0 + $a->{id} : undef, stored_name => $a ? text( $a->{name} ) : '' };
        }
        push @out, \%item;
    }
    return \@out;
}

# --- the chatter ---------------------------------------------------------------------------------------------------------------------

sub html ($s) {
    my $t = $s // '';
    $t =~ s/&/&amp;/g;
    $t =~ s/</&lt;/g;
    $t =~ s/>/&gt;/g;
    $t =~ s/"/&quot;/g;
    my @p = grep { length } map { s/^\s+|\s+\z//gr } split /\n{2,}/, $t;
    return join '', map { '<p>' . ( s/\n/<br\/>/gr ) . '</p>' } @p;
}

sub plain ($h) {
    my $t = text($h);
    $t =~ s{<br\s*/?>}{\n}gi;
    $t =~ s{</p>\s*<p>}{\n\n}gi;
    $t =~ s{<[^>]*>}{}g;
    $t =~ s/&lt;/</g;
    $t =~ s/&gt;/>/g;
    $t =~ s/&quot;/"/g;
    $t =~ s/&#39;/'/g;
    $t =~ s/&amp;/&/g;
    $t =~ s/^\s+|\s+\z//g;
    return $t;
}

# the subject of each line the pack writes in a chatter; credit.followup reads them back by these prefixes
our @PREFIX = ( 'Credit reminder sent:', 'Credit statement sent:', 'Credit note', 'Credit call', 'Credit promise' );

sub subject_domain () {
    my @terms = map { [ 'subject', '=like', "$_%" ] } @PREFIX;
    return ( ( ('|') x $#terms ), @terms );
}

# a subject the pack wrote: { kind, template, template_name } or { kind, promise_* } or undef
sub read_subject ($s) {
    $s = text($s);
    return { kind => 'reminder',  template_name => $1, template => 0 + $2 } if $s =~ /\ACredit reminder sent: (.*) \[(\d+)\]\z/s;
    return { kind => 'statement', template_name => $1, template => 0 + $2 } if $s =~ /\ACredit statement sent: (.*) \[(\d+)\]\z/s;
    return { kind => 'note' } if $s =~ /\ACredit note\b/;
    return { kind => 'call' } if $s =~ /\ACredit call\b/;
    if ( $s =~ /\ACredit promise\b/ ) {
        my %r = ( kind => 'promise' );
        @r{qw(promise_amount promise_currency promise_date)} = ( 0 + $1, $2 // '', $3 ) if $s =~ /\ACredit promise: ([0-9.]+)(?: (\S+))? by (\d{4}-\d\d-\d\d)\z/;
        return \%r;
    }
    return undef;
}

1;
