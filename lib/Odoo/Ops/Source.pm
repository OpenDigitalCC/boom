package Odoo::Ops::Source;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use File::Basename qw(dirname);
use File::Spec;
use Template;
use Text::CSV_XS;
use YAML::PP;

use Odoo::Error;
use Odoo::Ops;

=head1 NAME

Odoo::Ops::Source - read an input and map it to logical fields

=head1 SYNOPSIS

    my $src  = Odoo::Ops::Source->load('sources/expo-2026/mapping.yaml');
    for my $row (@{ $src->rows }) {
        $row->{key};       # stable source key
        $row->{held};      # e.g. 'flag:self_test' - never imported
        $row->{error};     # a mapping problem, by name
        $row->{values};    # { email => ..., tags => [...], ... } logical
    }

=head1 DESCRIPTION

A mapping file says where the rows are, how each is keyed, and how
logical fields are built from it. Paths are relative to the mapping
file.

    source: expo-2026                  # a name for reports and plans
    target: lead                       # logical model in the profile
    reader:
      kind: json-dir                   # json-dir | jsonl | csv
      path: ../../opendigital/leads    # a directory (json-dir) or file
      record: data                     # dotted path to the record (json)
      key: source.key                  # dotted path (json) / column (csv)
      flags: flags                     # dotted path to a list of flags
    hold_flags: [self_test]            # rows carrying these are held
    fields:
      email:
        from: email                    # dotted path within the record
        transform: [trim, lower]
      tags:
        from: company
        transform: [split:;, trim]
        map: { "Open Digital": "Open Digital" }   # rename values; unmapped kept
        add: [Expo 2026]               # constants appended (lists)
      title:
        template: "Expo 2026 - [% name %]"         # Template Toolkit, over the record
      type: { const: lead }
      notes:
        template: |
          [% interest %]
        on_match: append               # used by import: fill|add|append|overwrite|ignore

Transforms, applied in order to a scalar or to each element of a
list: C<trim>, C<lower>, C<upper>, C<collapse> (runs of whitespace to
one space), C<split:SEP> (scalar to list), C<digits> (keep 0-9 and a
leading +), C<blank_undef> (empty string to undef). A template is
rendered with the whole record as its variables (plus C<source_key>, the row's source key - Template Toolkit hides names starting with an underscore), and
its output trimmed.

Two ways to hold rows, beside source flags:

    hold_when:                         # rules, over the raw record (TT)
      - if: "company == 'Contoso'"
        reason: Contoso-only enquiry - belongs in the Contoso CRM
    overrides: overrides.yaml          # a person's per-record decisions

The overrides file is keyed by source key; each entry may C<set> raw
record fields before mapping (C<~> blanks one) and/or C<hold> the row
with a reason:

    "0008": { set: { note: ~ }, why: "note is bookkeeping only" }
    "2b2a2e041a6734b8": { hold: spam, why: "SEO solicitation" }

An override for a key the source does not have is an error (a stale
decision must not linger silently). C<held> is C<flag:NAME>,
C<rule:REASON> or C<override:WHAT - WHY>.

Every row comes back - a row that cannot be mapped carries C<error>,
a held row carries C<held>; nothing is dropped.

=cut

my %TRANSFORM = (
    trim        => sub ($v) { defined $v ? $v =~ s/^\s+|\s+\z//gr : $v },
    lower       => sub ($v) { defined $v ? lc $v : $v },
    upper       => sub ($v) { defined $v ? uc $v : $v },
    collapse    => sub ($v) { defined $v ? $v =~ s/\s+/ /gr : $v },
    digits      => sub ($v) { defined $v ? ( ( $v =~ /^\s*\+/ ? '+' : '' ) . ( $v =~ s/\D//gr ) ) : $v },
    blank_undef => sub ($v) { defined $v && $v =~ /\S/ ? $v : undef },
);

sub load ($class, $path) {
    my $m = eval { YAML::PP->new( schema => ['Core'] )->load_file($path) }
        or Odoo::Error->throw( kind => 'config', message => "cannot load mapping $path: $@" );
    for my $req (qw(source target reader fields)) {
        Odoo::Error->throw( kind => 'config', message => "mapping $path missing '$req'" )
            if !$m->{$req};
    }
    my $self = bless { mapping => $m, path => $path, base => dirname( File::Spec->rel2abs($path) ) }, $class;
    for my $lf ( sort keys %{ $m->{fields} } ) {
        my $spec = $m->{fields}{$lf};
        Odoo::Error->throw( kind => 'config', message => "mapping field '$lf' needs one of from, template, const" )
            if ref $spec ne 'HASH' || !grep { exists $spec->{$_} } qw(from template const);
        for my $t ( @{ $spec->{transform} // [] } ) {
            my ($name) = $t =~ /^([a-z_]+)/;
            Odoo::Error->throw( kind => 'config', message => "mapping field '$lf': unknown transform '$t'" )
                if !$TRANSFORM{ $name // '' } && ( $name // '' ) ne 'split';
        }
    }
    return $self;
}

sub name    ($self) { $self->{mapping}{source} }
sub target  ($self) { $self->{mapping}{target} }
sub mapping ($self) { $self->{mapping} }
sub path    ($self) { $self->{path} }

sub field_policy ($self, $lf) { $self->{mapping}{fields}{$lf}{on_match} }
sub fields ($self) { sort keys %{ $self->{mapping}{fields} } }

sub rows ($self) {
    return $self->{rows} //= do {
        my @in  = $self->_read;
        my $ovr = $self->_overrides;
        my %have = map { ( "$_->{key}" => 1 ) } @in;
        my @stale = grep { !$have{$_} } sort keys %$ovr;
        Odoo::Error->throw( kind => 'config',
            message => 'overrides name keys the source does not have: ' . join( ', ', @stale ) ) if @stale;
        [ map { $self->_map_row( $_, $ovr->{ "$_->{key}" } ) } @in ];
    };
}

sub _overrides ($self) {
    my $file = $self->{mapping}{overrides} or return {};
    my $path = $self->_abs($file);
    my $o = eval { YAML::PP->new( schema => ['Core'] )->load_file($path) } // {};
    Odoo::Error->throw( kind => 'config', message => "cannot load overrides $path: $@" ) if $@;
    Odoo::Error->throw( kind => 'config', message => "overrides $path must map keys to entries" )
        if ref $o ne 'HASH';
    for my $k ( sort keys %$o ) {
        my $e = $o->{$k};
        Odoo::Error->throw( kind => 'config', message => "override '$k' needs set and/or hold" )
            if ref $e ne 'HASH' || ( !$e->{set} && !$e->{hold} );
        Odoo::Error->throw( kind => 'config', message => "override '$k' needs a why" ) if !$e->{why};
    }
    return $o;
}

#--- readers ---------------------------------------------------------------------

sub _abs ($self, $p) { File::Spec->rel2abs( $p, $self->{base} ) }

sub _read ($self) {
    my $r    = $self->{mapping}{reader};
    my $kind = $r->{kind} // '';
    my $path = $self->_abs( $r->{path} // Odoo::Error->throw( kind => 'config', message => 'reader needs path' ) );
    return $self->_read_json_dir( $r, $path ) if $kind eq 'json-dir';
    return $self->_read_jsonl( $r, $path )    if $kind eq 'jsonl';
    return $self->_read_csv( $r, $path )      if $kind eq 'csv';
    Odoo::Error->throw( kind => 'config', message => "unknown reader kind '$kind'" );
}

sub _envelope ($self, $r, $doc, $fallback_key) {
    my $rec   = defined $r->{record} ? _dig( $doc, $r->{record} ) : $doc;
    my $key   = defined $r->{key}    ? _dig( $doc, $r->{key} )    : $fallback_key;
    my $flags = defined $r->{flags}  ? _dig( $doc, $r->{flags} )  : [];
    return { key => $key // $fallback_key, record => $rec, flags => ref $flags eq 'ARRAY' ? $flags : [] };
}

sub _read_json_dir ($self, $r, $dir) {
    opendir my $dh, $dir or Odoo::Error->throw( kind => 'config', message => "cannot open $dir: $!" );
    my @files = sort grep { /\.json\z/ && -f File::Spec->catfile( $dir, $_ ) } readdir $dh;
    closedir $dh;
    return map {
        my $file = File::Spec->catfile( $dir, $_ );
        my $doc  = _read_json($file);
        +{ %{ $self->_envelope( $r, $doc, $_ =~ s/\.json\z//r ) }, file => $file }
    } @files;
}

sub _read_jsonl ($self, $r, $file) {
    open my $fh, '<:raw', $file or Odoo::Error->throw( kind => 'config', message => "cannot read $file: $!" );
    my @out;
    while ( my $line = <$fh> ) {
        next if $line !~ /\S/;
        my $doc = eval { Odoo::Ops::json()->decode($line) }
            // Odoo::Error->throw( kind => 'config', message => "$file line $.: not JSON" );
        push @out, $self->_envelope( $r, $doc, "line$." );
    }
    close $fh;
    return @out;
}

sub _read_csv ($self, $r, $file) {
    my $csv = Text::CSV_XS->new( { binary => 1, auto_diag => 0, sep_char => $r->{sep} // ',' } );
    open my $fh, '<:encoding(UTF-8)', $file
        or Odoo::Error->throw( kind => 'config', message => "cannot read $file: $!" );
    my $head = $csv->getline($fh) or Odoo::Error->throw( kind => 'config', message => "$file has no header row" );
    s/^\x{FEFF}// for $head->[0];
    my ( @out, $n );
    while ( my $cells = $csv->getline($fh) ) {
        $n++;
        next if !grep { defined && /\S/ } @$cells;
        my %rec;
        @rec{@$head} = @$cells;
        my $key = defined $r->{key} ? $rec{ $r->{key} } : undef;
        push @out, { key => $key // "row$n", record => \%rec, flags => [] };
    }
    Odoo::Error->throw( kind => 'config', message => "$file: " . ( $csv->error_diag )[1] )
        if !$csv->eof;
    close $fh;
    return @out;
}

sub _read_json ($file) {
    open my $fh, '<:raw', $file or Odoo::Error->throw( kind => 'config', message => "cannot read $file: $!" );
    my $raw = do { local $/; <$fh> };
    close $fh;
    return eval { Odoo::Ops::json()->decode($raw) }
        // Odoo::Error->throw( kind => 'config', message => "$file is not valid JSON" );
}

sub _dig ($doc, $path) {
    my $v = $doc;
    for my $k ( split /\./, $path ) {
        return undef if ref $v ne 'HASH';
        $v = $v->{$k};
    }
    return $v;
}

#--- mapping -----------------------------------------------------------------------

sub _map_row ($self, $in, $ovr = undef) {
    my $m   = $self->{mapping};
    my %row = ( key => "$in->{key}", flags => $in->{flags}, ( $in->{file} ? ( file => $in->{file} ) : () ) );
    my %hold = map { $_ => 1 } @{ $m->{hold_flags} // [] };
    if ( my ($f) = grep { $hold{$_} } @{ $in->{flags} } ) {
        $row{held} = "flag:$f";
    }
    my $rec = $in->{record};
    if ( ref $rec ne 'HASH' ) {
        $row{error} = 'no record at ' . ( $m->{reader}{record} // 'top level' );
        return \%row;
    }
    if ($ovr) {
        $rec = { %$rec, %{ $ovr->{set} // {} } };
        $row{overridden} = $ovr->{why};
        $row{held} //= "override:$ovr->{hold} - $ovr->{why}" if $ovr->{hold};
    }
    if ( !$row{held} ) {
        for my $rule ( @{ $m->{hold_when} // [] } ) {
            my $out = '';
            my $tt  = $self->{tt} //= Template->new( { ENCODING => 'utf8' } );
            $tt->process( \"[% IF ($rule->{if}) %]1[% END %]", {%$rec}, \$out )
                or Odoo::Error->throw( kind => 'config', message => "hold_when '$rule->{if}': " . $tt->error );
            if ( $out eq '1' ) { $row{held} = "rule:$rule->{reason}"; last }
        }
    }
    my %values;
    for my $lf ( sort keys %{ $m->{fields} } ) {
        my $spec = $m->{fields}{$lf};
        my $v = eval { $self->_value( $spec, $rec, $row{key} ) };
        if ( !defined $v && $@ ) {
            $row{error} = "field $lf: " . ( $@ =~ s/\s+\z//r );
            last;
        }
        $values{$lf} = $v;
    }
    $row{values} = \%values;
    return \%row;
}

sub _value ($self, $spec, $rec, $key) {
    my $v;
    if    ( exists $spec->{const} ) { $v = $spec->{const} }
    elsif ( exists $spec->{from} )  { $v = _dig( $rec, $spec->{from} ) }
    else {
        my $out = '';
        my $tt  = $self->{tt} //= Template->new( { ENCODING => 'utf8' } );
        $tt->process( \$spec->{template}, { %$rec, source_key => $key }, \$out )
            or die $tt->error . "\n";
        $v = $out =~ s/^\s+|\s+\z//gr;
    }
    for my $t ( @{ $spec->{transform} // [] } ) {
        if ( $t =~ /^split:(.+)\z/s ) {
            my $sep = $1;
            $v = defined $v && !ref $v ? [ split /\Q$sep\E/, $v ] : $v;
            next;
        }
        my $fn = $TRANSFORM{$t};
        $v = ref $v eq 'ARRAY' ? [ map { $fn->($_) } @$v ] : $fn->($v);
    }
    if ( ref $v eq 'ARRAY' ) {
        my $map = $spec->{map} // {};
        $v = [ grep { defined && length } map { exists $map->{$_} ? $map->{$_} : $_ } @$v ];
        push @$v, grep { my $a = $_; !grep { $_ eq $a } @$v } @{ $spec->{add} // [] };
    }
    elsif ( defined $v && $spec->{map} && exists $spec->{map}{$v} ) {
        $v = $spec->{map}{$v};
    }
    $v = undef if defined $v && !ref $v && $v eq '';
    return $v;
}

1;
