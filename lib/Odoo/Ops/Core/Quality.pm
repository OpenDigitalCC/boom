package Odoo::Ops::Core::Quality;

use strict;
use warnings;
use feature qw(signatures fc);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::JSON ();
use Odoo::Ops::Modules;
use Odoo::Ops::Core::ReadContext;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::Quality - a data-quality read of one model: counts and record ids, never a value

=head1 SYNOPSIS

    oom-ops run core.quality --conf ops.conf --set model=res.partner
    oom-ops run core.quality --conf ops.conf --set model=res.partner --set checks=duplicates,format --set fields=email,vat
    oom-ops run core.quality --conf ops.conf --set model=crm.lead --set 'domain=[["type","=","opportunity"]]' --set ids_per_finding=50

=head1 DESCRIPTION

C<core.quality> is the read to run before a migration rehearsal: it counts what is wrong in one
model's records and names the records by id, so a person can open them. It returns counts and
record ids only. A value of a record (a name, an email, a VAT number) is compared in memory and
never reaches the answer, a message, an error or the audit trail; a duplicate group is named by its
position, not by its value. Nothing is written and nothing is fixed.

C<model> is required. C<checks> is a comma-separated list of C<duplicates>, C<required>, C<dangling>
and C<format> (all four by default); another name is a usage error naming it. C<fields> narrows the
fields looked at. Without it C<duplicates> and C<format> look at the model's stored char fields
called C<email>, C<email_from>, C<email_normalized>, C<vat>, C<ref>, C<barcode>, C<default_code>,
C<phone>, C<mobile> or C<login>, and C<required> and C<dangling> at every stored field of the right
kind. A named field the model lacks is a usage error naming it; a named field of another kind than a
check looks at is not looked at by that check (C<duplicates> and C<format> take char and text
fields). C<domain> (a JSON domain, default C<[]>) and C<archived> are as in L<core.read|Odoo::Ops::Core::Read>:
the records checked. C<ids_per_finding> (default 20, at most 200) is how many ids a finding lists
(for C<duplicates>, how many groups and how many ids of each group). C<batch> (default 2000) is the
records read per C<search_read> page.

=head2 The checks

=over

=item duplicates

Per field, the records whose values are equal once trimmed, inner whitespace collapsed and case-folded
(an email field also loses a C<mailto:> prefix). An empty value is not a duplicate. A finding carries
C<field>, C<groups> (distinct values met more than once), C<records> (records in those groups) and
C<sample>: up to C<ids_per_finding> groups, largest first, each a list of record ids.

=item required

Per stored field that C<fields_get> marks required (not a boolean, and not one for which C<default_get>
gives a value), the records where it is empty (C<search_count> of C<[field = False]> within C<domain>).
A finding carries C<field>, C<records> and C<sample>.

=item dangling

Per stored many2one, the records that point at a record of the comodel that does not exist. C<read_group>
by the field gives the ids pointed at; the comodel's C<search>, with C<active_test> off (an archived target
exists), says which of them exist. The comodel is read as the signed-in user: a record that user may not
see (a record rule, another company) looks missing, so run it as a user who sees them all. A finding carries
C<field>, C<comodel>, C<targets> (missing ids), C<records> and C<sample>.

=item format

For an email field, a value with no C<@>, with more than one, or with whitespace inside (kind C<email>;
a C<Name E<lt>addressE<gt>> value is judged on the part in the brackets). For every field checked, a value
with leading or trailing whitespace (kind C<whitespace>). A finding carries C<field>, C<kind>, C<records>
and C<sample>.

=back

A value is empty when it is absent, a boolean, the empty string or the text C<0>. The answer holds
C<model>, C<series>, C<checked> (the records in C<domain>), C<findings> (each with C<check>) and C<clean>
(true when there is none). A check that cannot run on the model (no field of its kind) gives no finding
and is named in C<skipped> with its reason. Above 200,000 records in C<domain> the operation is refused
C<refused/too-large> naming the count; narrow C<domain>. Odoo's own refusals come back as Odoo gave them,
except a refusal of C<read_group>, which is reported by model, field and fault class only because that is
the one call whose message could name a value.

C<oom-ops run core.quality> prints one finding per line as a JSON object, then C<clean> or the number of
findings; C<--json> prints the whole answer. The read scope is the model's C<search_count>, C<search_read>,
C<read_group>, C<default_get> and C<fields_get>, and for C<dangling> the C<search> of each many2one's comodel.

=cut

my @CHECKS = qw(duplicates required dangling format);
my @DEFAULT_FIELDS = qw(email email_from email_normalized vat ref barcode default_code phone mobile login);
my $MAX_CHECKED = 200_000;

sub op_name ($class) { 'core.quality' }
sub summary ($class) { 'Data-quality read of one model before a migration: duplicates, empty required fields, dangling links, malformed values; counts and record ids, never a value' }
sub pack    ($class) { undef }
sub params ($class) {
    {   model          => { type => 'str',  required => 1, help => 'physical model, e.g. res.partner' },
        checks         => { type => 'list', default => join( ',', @CHECKS ), help => 'comma-separated: duplicates, required, dangling, format (default all four)' },
        fields         => { type => 'list', help => 'comma-separated fields the checks look at (default: the identifier-like char fields for duplicates and format, every stored field of the right kind for required and dangling)' },
        domain         => { type => 'json', default => '[]', help => 'a JSON domain: the records checked' },
        archived       => { type => 'bool', default => 0, help => 'include inactive (archived) records' },
        ids_per_finding => { type => 'int', default => 20, help => 'record ids listed per finding, at most 200' },
        batch          => { type => 'int',  default => 2000, help => 'records read per page' },
    };
}
sub read_scope ($class) { {} }    # built per run: the model's reads and each comodel's search

sub fields ($class) {
    return [
        { name => 'model',    meaning => 'The model checked' },
        { name => 'series',   meaning => 'The Odoo series of the server' },
        { name => 'checked',  meaning => 'Records in the domain' },
        { name => 'findings', meaning => 'One object per finding: check, field and the counts and sample ids of that check; never a value' },
        { name => 'skipped',  meaning => 'The checks that could not run on this model, each with its reason' },
        { name => 'clean',    meaning => 'true when there is no finding' },
    ];
}

sub _names ($list) { return grep { length } map { s/^\s+|\s+\z//gr } @{ $list // [] } }
sub _stored ($d) { return ( !exists $d->{store} || $d->{store} ) ? 1 : 0 }
sub _text   ($d) { return ( $d->{type} // '' ) =~ /\A(?:char|text)\z/ ? 1 : 0 }
sub _is_email ($name) { return $name =~ /(?:\A|_)email(?:_|\z)/ ? 1 : 0 }

sub _dangling_fields ($self, $f) {
    my @named = _names( $self->param('fields') );
    return grep { $f->{$_} && ( $f->{$_}{type} // '' ) eq 'many2one' && _stored( $f->{$_} ) && $f->{$_}{relation} } @named ? @named : sort keys %$f;
}

sub scope_for ($self, $phase) {
    my $m = $self->param('model');
    return {} if !defined $m || !$self->is_model_name($m);
    my %s = ( $m => { map { $_ => 1 } qw(search_count search_read read_group default_get) } );
    if ( grep { $_ eq 'dangling' } _names( $self->param('checks') ) ) {
        # fields_get is open to every read; the comodels are known only from it
        my $f = eval { $self->client->model($m)->fields } || {};
        $s{ $f->{$_}{relation} }{search} = 1 for $self->_dangling_fields($f);
    }
    return { map { $_ => [ sort keys %{ $s{$_} } ] } keys %s };
}

sub _empty ($v) { return !defined $v || ref $v || $v eq '' || $v eq '0' ? 1 : 0 }

# the one form two values are compared in: never printed
sub _norm ($v, $email) {
    my $s = $v =~ s/\A\s+|\s+\z//gr;
    $s =~ s/\s+/ /g;
    $s =~ s/\Amailto:\s*//i if $email;
    return fc $s;
}

sub _bad_email ($v) {
    my $s = $v =~ s/\A\s+|\s+\z//gr;
    return 0 if $s eq '';
    $s = $1 if $s =~ /<([^<>]*)>\z/;
    $s =~ s/\A\s+|\s+\z//g;
    return 1 if $s !~ /\@/ || $s =~ /\s/ || ( () = $s =~ /\@/g ) > 1;
    return 0;
}

sub report ($self) {
    my $model = $self->param('model');
    my $bad = sub ($why) { Odoo::Error->throw( kind => 'usage', message => "core.quality: $why", fix => 'oom-ops describe core.quality lists the parameters' ) };
    $bad->("model must be a model name such as res.partner or website, got '$model'") if !$self->is_model_name($model);
    my $m = $self->client->model($model);
    my $f = eval { $m->fields } || Odoo::Ops::Modules->absent_model( $self->ctx, 'core.quality', $model, $@ );

    my %known = map { $_ => 1 } @CHECKS;
    my %want;
    for my $c ( _names( $self->param('checks') ) ) {
        $bad->( "unknown check '$c' (the checks are: " . join( ', ', @CHECKS ) . ')' ) if !$known{$c};
        $want{$c} = 1;
    }
    $bad->( 'checks is empty: give one or more of ' . join( ', ', @CHECKS ) ) if !%want;
    my @checks = grep { $want{$_} } @CHECKS;

    my @named = do { my %s; grep { !$s{$_}++ } _names( $self->param('fields') ) };
    for my $n (@named) { $bad->("$model has no field '$n'") if !$f->{$n} }

    my $dom = $self->param('domain');
    $bad->('domain must be a JSON list, e.g. [["active","=",true]]') if ref $dom ne 'ARRAY';
    my $per = $self->param('ids_per_finding');
    $bad->('ids_per_finding must be a whole number from 1 to 200') if !defined $per || $per !~ /\A\d+\z/ || $per < 1 || $per > 200;
    my $batch = $self->param('batch');
    $bad->('batch must be a whole number above 0') if !defined $batch || $batch !~ /\A\d+\z/ || $batch < 1;

    my ($send) = Odoo::Ops::Core::ReadContext->resolve( 'core.quality', archived => $self->param('archived') );
    my @ctx = %$send ? ( context => $send ) : ();

    my $checked = $m->search_count( $dom, @ctx );
    Odoo::Error->throw( kind => 'refused', code => 'too-large',
        message => "core.quality: $model has $checked records in the domain; the most one run reads is $MAX_CHECKED",
        fix     => 'narrow domain, for example by create_date or company_id, and run it once per slice' ) if $checked > $MAX_CHECKED;

    my ( @findings, @skipped );
    my $skip = sub ( $check, $reason ) { push @skipped, { check => $check, reason => $reason } };
    my $false = JSON::PP::false;

    # the text fields duplicates and format look at, and one pass over the records for both
    my @text = @named ? grep { _text( $f->{$_} ) && _stored( $f->{$_} ) } @named : grep { $f->{$_} && _text( $f->{$_} ) && _stored( $f->{$_} ) } @DEFAULT_FIELDS;
    my $why_text = @named ? 'none of the fields named is a stored char or text field' : "$model has none of the usual identifier fields (" . join( ', ', @DEFAULT_FIELDS ) . ') as a stored char field';
    my ( %groups, %fmt );
    if ( ( $want{duplicates} || $want{format} ) && @text ) {
        my $offset = 0;
        while (1) {
            my $rows = $m->search_read( $dom, [@text], limit => $batch, offset => $offset, order => 'id', @ctx );
            last if ref $rows ne 'ARRAY' || !@$rows;
            for my $row (@$rows) {
                my $id = 0 + $row->{id};
                for my $fld (@text) {
                    my $v = $row->{$fld};
                    next if _empty($v);
                    if ( $want{duplicates} ) {
                        my $n = _norm( $v, _is_email($fld) );
                        push @{ $groups{$fld}{$n} }, $id if length $n;
                    }
                    if ( $want{format} ) {
                        push @{ $fmt{$fld}{whitespace} }, $id if $v =~ /\A\s|\s\z/;
                        push @{ $fmt{$fld}{email} }, $id if _is_email($fld) && _bad_email($v);
                    }
                }
            }
            $offset += @$rows;
            last if @$rows < $batch;
        }
    }

    for my $check (@checks) {
        if ( $check eq 'duplicates' ) {
            if ( !@text ) { $skip->( $check, $why_text ); next }
            for my $fld ( sort @text ) {
                my @dup = sort { @$b <=> @$a || $a->[0] <=> $b->[0] } grep { @$_ > 1 } values %{ $groups{$fld} // {} };
                next if !@dup;
                my $records = 0;
                $records += @$_ for @dup;
                push @findings, { check => 'duplicates', field => $fld, groups => scalar @dup, records => $records,
                    sample => [ map { [ @$_ > $per ? @$_[ 0 .. $per - 1 ] : @$_ ] } @dup > $per ? @dup[ 0 .. $per - 1 ] : @dup ] };
            }
        }
        elsif ( $check eq 'format' ) {
            if ( !@text ) { $skip->( $check, $why_text ); next }
            for my $fld ( sort @text ) {
                for my $kind (qw(email whitespace)) {
                    my $ids = $fmt{$fld}{$kind} or next;
                    push @findings, { check => 'format', field => $fld, kind => $kind, records => scalar @$ids,
                        sample => [ @$ids > $per ? @$ids[ 0 .. $per - 1 ] : @$ids ] };
                }
            }
        }
        elsif ( $check eq 'required' ) {
            my @cand = grep { $f->{$_} && $f->{$_}{required} && _stored( $f->{$_} ) && ( $f->{$_}{type} // '' ) ne 'boolean' && $_ ne 'id' }
                @named ? @named : sort keys %$f;
            # a field Odoo fills with a default is never empty on a new record
            my $defaults = @cand ? ( $m->default_get( [@cand] ) // {} ) : {};
            $defaults = {} if ref $defaults ne 'HASH';
            @cand = grep { my $d = $defaults->{$_}; !defined $d || ( Odoo::JSON::is_bool($d) && !$d ) } @cand;
            if ( !@cand ) { $skip->( $check, "$model has no stored required field without a default" . ( @named ? ' among the fields named' : '' ) ); next }
            for my $fld (@cand) {
                my @d = ( @$dom, [ $fld, '=', $false ] );
                my $n = $m->search_count( \@d, @ctx );
                next if !$n;
                push @findings, { check => 'required', field => $fld, records => 0 + $n, sample => $self->_ids( $m, \@d, $per, @ctx ) };
            }
        }
        else {    # dangling
            my @fk = $self->_dangling_fields($f);
            if ( !@fk ) { $skip->( $check, "$model has no stored many2one field" . ( @named ? ' among the fields named' : '' ) ); next }
            for my $fld (@fk) {
                my $f1 = $self->_dangling( $m, $model, $f, $fld, $dom, $per, @ctx ) or next;
                push @findings, $f1;
            }
        }
    }

    return {
        model => $model, series => $self->client->server_series, checked => 0 + $checked,
        findings => \@findings, skipped => \@skipped, clean => ( @findings ? JSON::PP::false : JSON::PP::true ),
    };
}

sub _ids ($self, $m, $domain, $n, @ctx) {
    my $rows = $m->search_read( $domain, ['id'], limit => $n, order => 'id', @ctx );
    return [ map { 0 + $_->{id} } @{ ref $rows eq 'ARRAY' ? $rows : [] } ];
}

sub _dangling ($self, $m, $model, $f, $fld, $dom, $per, @ctx) {
    my $rows = eval { $m->read_group( $dom, ['__count'], [$fld], lazy => JSON::PP::false, @ctx ) };
    if ( my $e = $@ ) {
        die $e if !( ref $e && eval { $e->isa('Odoo::Error') } ) || $e->kind ne 'fault';
        # the message of this one call is not passed on: a grouped read may word a value into it
        Odoo::Error->throw( kind => 'fault', message => "core.quality: Odoo refused read_group of $model by $fld"
                . ( defined $e->fault_class ? " ($e->{fault_class})" : '' ), fix => 'narrow domain, or leave this field out with fields=' );
    }
    my %n;
    for my $row ( @{ ref $rows eq 'ARRAY' ? $rows : [] } ) {
        my $v = $row->{$fld};
        next if ref $v ne 'ARRAY' || !defined $v->[0];
        $n{ 0 + $v->[0] } += $row->{__count} // $row->{"${fld}_count"} // 0;
    }
    return undef if !%n;
    my $co    = $f->{$fld}{relation};
    my $other = $self->client->model($co);
    my @ids   = sort { $a <=> $b } keys %n;
    my %there;
    while (@ids) {
        my @chunk = splice @ids, 0, 1000;
        my $got = $other->search( [ [ 'id', 'in', \@chunk ] ], context => { active_test => JSON::PP::false } );
        $there{ 0 + $_ } = 1 for @{ ref $got eq 'ARRAY' ? $got : [] };
    }
    my @missing = sort { $a <=> $b } grep { !$there{$_} } keys %n;
    return undef if !@missing;
    my $records = 0;
    $records += $n{$_} for @missing;
    my @probe = @missing > 5000 ? @missing[ 0 .. 4999 ] : @missing;
    return { check => 'dangling', field => $fld, comodel => $co, targets => scalar @missing, records => $records,
        sample => $self->_ids( $m, [ @$dom, [ $fld, 'in', \@probe ] ], $per, @ctx ) };
}

1;
