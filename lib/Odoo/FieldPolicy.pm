package Odoo::FieldPolicy;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Scalar::Util qw(blessed);

use Odoo::Error;

our $VERSION = '0.48';

=head1 NAME

Odoo::FieldPolicy - fields a config may never read, checked where every call passes

=head1 SYNOPSIS

    my $policy = Odoo::FieldPolicy->load('/etc/oom/policy.yaml');
    $policy->denied('hr.employee');          # [ 'ssnid', 'private_*', ... ]
    $policy->is_denied( 'hr.employee', 'private_street' );    # 1

    # Odoo::Client does this for every execute_kw when given field_policy => $policy
    my ( $args, $kw ) = $policy->enforce( $client, $model, $method, $args, $kw );

=head1 DESCRIPTION

A policy file is YAML, mode 0600 or 0640:

    deny:
      hr.employee: [identification_id, ssnid, private_*]
      "*": [password, api_key]       # every model
    reports: [hr_payroll.report_payslip]

A model name is exact; C<*> is every model. A field name is exact, and a trailing
C<*> makes it a prefix. C<reports> names reports that C<core.report> refuses. Anything
else in the file is a C<config> error naming the file and the line, and nothing connects.

C<enforce> is the one function the client calls before any transport call; it is
fail-closed: it refuses (kind C<refused>, code C<field-denied>, naming the model, the field,
the method and the policy file, never a value) or returns the call with a missing field list
filled in. See L<Odoo::Client/Field policy> for what it covers.

C<id> is never denied.

=head1 METHODS

=head2 load($path)

The policy of that file; C<config> error for a bad mode or a malformed file.

=head2 denied($model)

The deny patterns for the model, the C<*> list added.

=head2 is_denied($model, $field)

True when the field of that model matches a deny pattern.

=head2 reports, report_denied($name), path, counts

The refused reports, whether a report is refused, the file, and C<< { models, fields } >>.

=cut

sub load ($class, $path) {
    Odoo::Error->throw( kind => 'config', message => 'field_policy must be a path, not empty' ) if !defined $path || $path eq '';
    my @st = stat $path or Odoo::Error->throw( kind => 'config', message => "cannot read field_policy $path: $!" );
    my $mode = $st[2] & 07777;
    Odoo::Error->throw( kind => 'config', message => sprintf( 'field_policy %s is mode %04o; it must be 0600 or 0640 (chmod 600)', $path, $mode ) )
        if $mode != 0600 && $mode != 0640;
    open my $fh, '<', $path or Odoo::Error->throw( kind => 'config', message => "cannot read field_policy $path: $!" );
    my $text = do { local $/; <$fh> };
    close $fh;
    require YAML::PP;
    my $data = eval { YAML::PP->new( schema => ['Core'] )->load_string($text) };
    if ( my $e = $@ ) {
        my $line = ( "$e" =~ /line:?\s*(\d+)/i )[0] // 1;
        Odoo::Error->throw( kind => 'config', message => "field_policy $path line $line: not valid YAML" );
    }
    my $bad = sub ( $needle, $why ) {
        my $line = 1;
        if ( defined $needle ) {
            my $n = 0;
            for my $l ( split /\n/, $text ) { $n++; if ( index( $l, $needle ) >= 0 ) { $line = $n; last } }
        }
        Odoo::Error->throw( kind => 'config', message => "field_policy $path line $line: $why" );
    };
    $bad->( undef, 'the file must be a map with deny (and optionally reports)' ) if ref $data ne 'HASH';
    for my $k ( sort keys %$data ) {
        $bad->( $k, "unknown key '$k' (only deny and reports are known)" ) if $k ne 'deny' && $k ne 'reports';
    }
    my %deny;
    my $deny = $data->{deny};
    $bad->( 'deny', 'deny must be a map of model to a list of fields' ) if !exists $data->{deny} || ref $deny ne 'HASH';
    for my $model ( keys %$deny ) {
        $bad->( $model, 'a model name must be a string' ) if !defined $model || $model eq '';
        my $list = $deny->{$model};
        $bad->( $model, "the fields of $model must be a list of strings" ) if ref $list ne 'ARRAY';
        for my $f (@$list) {
            $bad->( $model, "the fields of $model must be a list of strings" ) if !defined $f || ref $f || $f eq '';
        }
        $deny{$model} = [ map { "$_" } @$list ];
    }
    my @reports;
    if ( exists $data->{reports} ) {
        $bad->( 'reports', 'reports must be a list of report names' ) if ref $data->{reports} ne 'ARRAY';
        for my $r ( @{ $data->{reports} } ) { $bad->( 'reports', 'reports must be a list of report names' ) if !defined $r || ref $r || $r eq '' }
        @reports = map { "$_" } @{ $data->{reports} };
    }
    return bless { path => $path, deny => \%deny, reports => \@reports }, $class;
}

sub path    ($self) { $self->{path} }
sub reports ($self) { @{ $self->{reports} } }
sub report_denied ($self, $name) { defined $name && ( grep { $_ eq $name } @{ $self->{reports} } ) ? 1 : 0 }

sub counts ($self) {
    my %fields;
    my $n = 0;
    for my $m ( keys %{ $self->{deny} } ) { $n += @{ $self->{deny}{$m} } }
    return { models => scalar( keys %{ $self->{deny} } ), fields => $n };
}

sub denied ($self, $model) {
    return [ @{ $self->{deny}{$model} // [] }, ( $model ne '*' ? @{ $self->{deny}{'*'} // [] } : () ) ];
}

sub _match ( $pats, $field ) {
    for my $p (@$pats) {
        return 1 if $p eq $field;
        if ( $p =~ /\A(.*)\*\z/s ) { return 1 if index( $field, $1 ) == 0 }
    }
    return 0;
}

sub is_denied ($self, $model, $field) {
    return 0 if !defined $field || $field eq 'id';
    return 1 if _match( $self->denied($model), $field );
    # an attachment's datas and raw are the same bytes: denying one denies both
    return _match( $self->denied($model), $field eq 'datas' ? 'raw' : 'datas' ) if $model eq 'ir.attachment' && ( $field eq 'datas' || $field eq 'raw' );
    return 0;
}

=head2 check_report($operation, $report_name)

Dies C<refused/report-denied>, naming the report and the policy file, when the policy's C<reports> list names it.

=head2 refuse_daemon($want, $have)

Dies C<refused/policy-mismatch>: a client whose config names the policy file C<$want> will not send to a
daemon that holds C<$have> (undef: none).

=cut

sub check_report ($self, $operation, $name) {
    return if !$self->report_denied($name);
    Odoo::Error->throw( kind => 'refused', code => 'report-denied',
        message => "$operation: report $name is refused by the field policy $self->{path}",
        fix => 'use a config whose policy does not name this report' );
}

sub refuse_daemon ($class, $want, $have) {
    Odoo::Error->throw( kind => 'refused', code => 'policy-mismatch',
        message => "this client's config names the field policy $want, which the daemon does not hold"
            . ( defined $have && length $have ? " (it holds $have)" : ' (it holds none)' ) . '; nothing was sent',
        fix => 'start the daemon with a config that names the same field_policy, or reload it after the config changed' );
}

sub _refuse ($self, $model, $field, $method) {
    Odoo::Error->throw(
        kind    => 'refused',
        code    => 'field-denied',
        message => "field-denied: $model.$field may not be used by $method; the field policy $self->{path} denies it",
        fix     => 'ask for another field, or use a config whose policy allows it',
    );
}

sub _deny_field ($self, $model, $field, $method) {
    $self->_refuse( $model, $field, $method ) if $self->is_denied( $model, $field );
}

# ---- the check ---------------------------------------------------------------------------------------------------

my %READ_LIST  = map { $_ => 1 } qw(read search_read search_fetch fetch);
my %WEB_SPEC   = map { $_ => 1 } qw(web_read web_search_read);
my %GROUP      = map { $_ => 1 } qw(read_group formatted_read_group web_read_group);
my %DOMAIN_POS = map { $_ => 1 } qw(search search_count search_read search_fetch read_group formatted_read_group web_read_group web_search_read);

=head2 enforce($client, $model, $method, \@args, \%kwargs)

Checks one call and returns C<( \@args, \%kwargs )>, the call as it is to be sent: the same,
or with a missing field list filled in. C<$client> answers C<< fields_of($model) >> through its
own C<model> handle (the C<fields_get> of the model, which is not a value and is never refused).
Dies C<refused/field-denied> before anything is sent.

=cut

sub enforce ($self, $client, $model, $method, $args, $kw) {
    $args = [ @{ $args // [] } ];
    $kw = ref $kw eq 'HASH' ? { %$kw } : {};
    my $fields = sub ($m) {
        my $f = $client->model($m)->fields;
        return ref $f eq 'HASH' ? $f : {};
    };
    my $any = sub ($m) { scalar @{ $self->denied($m) } };

    # a domain keyword of any call
    $self->_domain( $fields, $model, $kw->{domain}, $method ) if defined $kw->{domain};
    $self->_order( $fields, $model, $kw->{order}, $method ) if defined $kw->{order} && !ref $kw->{order};
    if ( $DOMAIN_POS{$method} && ref $args->[0] eq 'ARRAY' ) { $self->_domain( $fields, $model, $args->[0], $method ) }

    if ( $READ_LIST{$method} ) {
        # read(ids, fields) and search_read(domain, fields): the list is positional or a keyword
        my $slot_pos = 1;
        # search_fetch and fetch (17+) name their list field_names
        my $key = $method =~ /fetch\z/ ? 'field_names' : 'fields';
        my $list = exists $kw->{$key} ? $kw->{$key} : $args->[$slot_pos];
        if ( ref $list eq 'ARRAY' && @$list ) {
            $self->_deny_field( $model, $_, $method ) for grep { defined && !ref } @$list;
        }
        elsif ( $any->($model) ) {
            my @names = $self->_allowed_names( $fields->($model), $model );
            @names = ('id') if !@names;
            if   ( exists $kw->{$key} || !defined $args->[$slot_pos] ) { $kw->{$key} = \@names }
            else                                                         { $args->[$slot_pos] = \@names }
        }
    }
    elsif ( $WEB_SPEC{$method} ) {
        my $spec = $kw->{specification};
        if ( ref $spec eq 'HASH' ) { $self->_spec( $fields, $model, $spec, $method ) }
        elsif ( !defined $spec && $any->($model) ) {
            $kw->{specification} = { map { $_ => {} } $self->_allowed_names( $fields->($model), $model ) };
        }
    }
    elsif ( $GROUP{$method} ) {
        $self->_grouping( $fields, $model, $method, $args, $kw );
    }
    elsif ( $method eq 'export_data' || $method eq 'onchange' ) {
        # onchange returns field values of a record under a spec this check does not read: refused on a model with denied fields
        $self->_refuse( $model, ( $self->denied($model) )->[0] // '*', $method ) if $any->($model);
    }
    elsif ( $method eq 'create' ) {
        my $v = $args->[0];
        $self->_vals( $fields, $model, $_, $method ) for ref $v eq 'ARRAY' ? @$v : ($v);
    }
    elsif ( $method eq 'write' ) {
        $self->_vals( $fields, $model, $args->[1], $method );
    }
    return ( $args, $kw );
}

sub _allowed_names ($self, $fields, $model) {
    return sort grep { !$self->is_denied( $model, $_ ) } keys %$fields;
}

sub _vals ($self, $fields, $model, $vals, $method) {
    return if ref $vals ne 'HASH';
    for my $f ( sort keys %$vals ) {
        $self->_deny_field( $model, $f, $method );
        # the commands of a one2many or many2many create or change records of the comodel
        my $meta = $fields->($model)->{$f};
        next if ref $meta ne 'HASH' || !$meta->{relation} || ref $vals->{$f} ne 'ARRAY';
        for my $cmd ( @{ $vals->{$f} } ) {
            next if ref $cmd ne 'ARRAY' || !defined $cmd->[0] || $cmd->[0] !~ /\A[01]\z/;
            $self->_vals( $fields, $meta->{relation}, $cmd->[2], $method );
        }
    }
}

# a web specification: each key, and the nested specification of a relation against the comodel
sub _spec ($self, $fields, $model, $spec, $method) {
    for my $f ( sort keys %$spec ) {
        $self->_deny_field( $model, $f, $method );
        my $sub  = $spec->{$f};
        my $meta = $fields->($model)->{$f};
        next if ref $sub ne 'HASH';
        my $rel = ref $meta eq 'HASH' ? $meta->{relation} : undef;
        for my $k ( grep { ref $sub->{$_} eq 'HASH' } sort keys %$sub ) {
            # fields => { ... } is the nested specification; context, limit and the like are not
            next if $k ne 'fields';
            $self->_spec( $fields, $rel, $sub->{fields}, $method ) if defined $rel;
        }
    }
}

# a domain, leaf by leaf; the operators | & ! are skipped
sub _domain ($self, $fields, $model, $domain, $method) {
    return if ref $domain ne 'ARRAY';
    for my $leaf (@$domain) {
        next if ref $leaf ne 'ARRAY' || @$leaf < 3;
        my ( $path, $op, $val ) = @$leaf;
        next if !defined $path || ref $path || $path !~ /\A[A-Za-z_][\w.:]*\z/;
        my @hop = split /\./, $path;
        my $m   = $model;
        for my $i ( 0 .. $#hop ) {
            ( my $name = $hop[$i] ) =~ s/:.*\z//s;
            $self->_deny_field( $m, $name, $method );
            my $meta = $fields->($m)->{$name};
            my $rel  = ref $meta eq 'HASH' ? $meta->{relation} : undef;
            if ( $i < $#hop ) { last if !defined $rel; $m = $rel }
            elsif ( defined $rel && defined $op && !ref $op && $op =~ /\A(?:not )?any\z/ && ref $val eq 'ARRAY' ) {
                $self->_domain( $fields, $rel, $val, $method );
            }
        }
    }
}

sub _order ($self, $fields, $model, $order, $method) {
    for my $part ( split /,/, $order ) {
        my ($name) = $part =~ /\A\s*([A-Za-z_]\w*)/ or next;
        $self->_deny_field( $model, $name, $method );
    }
}

# the aggregate and group-by lists of read_group, formatted_read_group and web_read_group
sub _grouping ($self, $fields, $model, $method, $args, $kw) {
    my $new = $method ne 'read_group';
    my $ag = sub ($spec) {
        return if !defined $spec || ref $spec;
        # field, field:agg, alias:agg(field), name:granularity
        my $name = $spec =~ /\A\w+:\w+\((\w+)\)\z/ ? $1 : ( $spec =~ /\A(\w+)/ )[0];
        $self->_deny_field( $model, $name, $method ) if defined $name && $name ne '__count';
    };
    my $pos = sub ($i, $key) { exists $kw->{$key} ? $kw->{$key} : $args->[$i] };
    my $groupby    = $new ? $pos->( 1, 'groupby' )    : $pos->( 2, 'groupby' );
    my $aggregates = $new ? $pos->( 2, 'aggregates' ) : $pos->( 1, 'fields' );
    $groupby = [$groupby] if defined $groupby && !ref $groupby;
    $ag->($_) for ref $groupby eq 'ARRAY' ? @$groupby : ();
    $ag->($_) for ref $aggregates eq 'ARRAY' ? @$aggregates : ();
    $ag->( $kw->{fields} ) if $new && !ref $kw->{fields};
    $ag->($_) for $new && ref $kw->{fields} eq 'ARRAY' ? @{ $kw->{fields} } : ();
    $self->_domain( $fields, $model, $kw->{having}, $method ) if ref $kw->{having} eq 'ARRAY';
    $self->_order( $fields, $model, $kw->{orderby}, $method ) if defined $kw->{orderby} && !ref $kw->{orderby};
    # read_group with no list sums every numeric field: name the ones that may be summed
    if ( !$new && ( ref $aggregates ne 'ARRAY' || !@$aggregates ) && @{ $self->denied($model) } ) {
        my $f = $fields->($model);
        my @sum = sort grep { !$self->is_denied( $model, $_ ) && ( $f->{$_}{type} // '' ) =~ /\A(?:integer|float|monetary)\z/ && ( $f->{$_}{store} // 1 ) } keys %$f;
        @sum = ('id') if !@sum;
        if   ( exists $kw->{fields} || !defined $args->[1] ) { $kw->{fields} = \@sum }
        else                                                 { $args->[1] = \@sum }
    }
}

1;
