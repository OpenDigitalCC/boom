package Odoo::Model;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use Odoo::Error;

=head1 NAME

Odoo::Model - a lazy, introspected handle on one Odoo model

=head1 SYNOPSIS

    my $so = $odoo->model('sale.order');

    # discovery - no pre-knowledge of the schema needed
    my @names  = $so->field_names;
    my $state  = $so->describe('state');
    my $values = $so->selections('state');    # [[value, label], ...]
    my $rels   = $so->relations;              # field => {type, relation}

    # read path
    my $ids  = $so->search([['state', '=', 'sale']], limit => 10);
    my $rows = $so->search_read([['state', '=', 'sale']],
                                ['name', 'partner_id'], limit => 10);
    my $row  = $so->read_one($ids->[0], ['name', 'date_order']);
    my $all  = $so->all([['state', '=', 'sale']], ['name']);

    # write path (x2many values via Odoo::Commands)
    my $id = $so->create({ partner_id => 7, note => 'from Perl' });
    $so->write($id, { note => 'updated' });
    $so->unlink($id);

=head1 DESCRIPTION

Field metadata comes from the server's own C<fields_get> and is
cached per handle for the life of the process (C<refresh_fields>
drops it). There is no generated class to go stale: a field added in
Odoo yesterday is visible here today.

All read results are plain hashrefs; typed record objects are a later
milestone. Relational values arrive as Odoo sends them: many2one as
C<[id, display_name]> or false, x2many as an arrayref of ids.

Every method accepts a trailing C<< context => \%ctx >> option which
is merged over the client's default context.

=cut

# The attribute subset worth caching; fields_get silently ignores
# names a given Odoo version doesn't know.
my @FIELD_ATTRS = qw(
    string help type required readonly store
    relation relation_field selection
);

my %RELATIONAL = map { $_ => 1 } qw(many2one one2many many2many);

sub new ($class, %args) {
    for my $req (qw(client name)) {
        Odoo::Error->throw(kind => 'config', message => "$req required")
            if !$args{$req};
    }
    return bless { client => $args{client}, name => $args{name} }, $class;
}

sub name   ($self) { $self->{name} }
sub client ($self) { $self->{client} }

#--- schema discovery ---------------------------------------------------------

sub fields ($self) {
    return $self->{fields} //= $self->{client}->execute_kw(
        $self->{name}, 'fields_get',
        [],
        { attributes => \@FIELD_ATTRS },
    );
}

sub refresh_fields ($self) {
    delete $self->{fields};
    return $self->fields;
}

sub field_names ($self) {
    return sort keys %{ $self->fields };
}

sub describe ($self, $field) {
    return $self->fields->{$field} // Odoo::Error->throw(
        kind    => 'usage',
        message => "model $self->{name} has no field '$field'",
    );
}

sub selections ($self, $field) {
    my $d = $self->describe($field);
    Odoo::Error->throw(
        kind    => 'usage',
        message => "field '$field' on $self->{name} is type '$d->{type}', not selection",
    ) if ($d->{type} // '') ne 'selection';
    return $d->{selection} // [];
}

sub relations ($self) {
    my $fields = $self->fields;
    return {
        map {
            $_ => {
                type     => $fields->{$_}{type},
                relation => $fields->{$_}{relation},
            }
        }
        grep { $RELATIONAL{ $fields->{$_}{type} // '' } }
        keys %$fields
    };
}

sub required_fields ($self) {
    my $fields = $self->fields;
    return sort grep { $fields->{$_}{required} } keys %$fields;
}

#--- read path ----------------------------------------------------------------

sub search ($self, $domain = [], %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'search',
        [$domain],
        _kwargs(\%opts, qw(offset limit order)),
    );
}

sub count ($self, $domain = [], %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'search_count',
        [$domain],
        _kwargs(\%opts),
    );
}

sub search_read ($self, $domain = [], $fields = undef, %opts) {
    my $kw = _kwargs(\%opts, qw(offset limit order));
    $kw->{fields} = $fields if $fields;
    return $self->{client}->execute_kw(
        $self->{name}, 'search_read',
        [$domain],
        $kw,
    );
}

sub read ($self, $ids, $fields = undef, %opts) {
    Odoo::Error->throw(
        kind    => 'usage',
        message => 'read takes an arrayref of ids (see read_one)',
    ) if ref $ids ne 'ARRAY';
    return [] if !@$ids;
    my $kw = _kwargs(\%opts);
    $kw->{fields} = $fields if $fields;
    my $rows = $self->{client}->execute_kw(
        $self->{name}, 'read',
        [$ids],
        $kw,
    );
    # Odoo does not promise result order; restore input order.
    my %by_id = map { $_->{id} => $_ } @$rows;
    return [ grep { defined } map { $by_id{$_} } @$ids ];
}

sub read_one ($self, $id, $fields = undef, %opts) {
    my $rows = $self->read([$id], $fields, %opts);
    return $rows->[0];
}

=head2 all(\@domain, \@fields, %opts)

Fetches every matching row, paging on C<id> so the walk is stable
even while other sessions insert rows. Options: C<page_size>
(default 500), C<context>. Returns an arrayref ordered by id.

=cut

sub all ($self, $domain = [], $fields = undef, %opts) {
    my $page_size = delete $opts{page_size} // 500;
    my (@rows, $last_id);
    while (1) {
        my $page_domain =
            defined $last_id ? [ @$domain, [ 'id', '>', $last_id ] ] : $domain;
        my $page = $self->search_read(
            $page_domain, $fields,
            limit => $page_size,
            order => 'id asc',
            %opts,
        );
        last if !@$page;
        push @rows, @$page;
        $last_id = $page->[-1]{id};
        last if @$page < $page_size;
    }
    return \@rows;
}

sub name_get ($self, $ids, %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'name_get',
        [$ids],
        _kwargs(\%opts),
    );
}

sub name_search ($self, $text, %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'name_search',
        [$text],
        _kwargs(\%opts, qw(operator limit)),
    );
}

sub default_get ($self, $fields, %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'default_get',
        [$fields],
        _kwargs(\%opts),
    );
}

sub read_group ($self, $domain, $fields, $groupby, %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'read_group',
        [ $domain, $fields, $groupby ],
        _kwargs(\%opts, qw(offset limit orderby lazy)),
    );
}

#--- write path ---------------------------------------------------------------

=head2 create(\%vals, %opts) / create(\@vals_list, %opts)

Creates a record and returns its id. With an arrayref of hashrefs,
batch-creates and returns an arrayref of ids (Odoo's own semantics,
passed through). Values for x2many fields take command triplets -
build them with L<Odoo::Commands> rather than writing bare numbers.
To clear a field, pass C<undef>: it goes to the server as false/null,
which is Odoo's empty value.

=cut

sub create ($self, $vals, %opts) {
    Odoo::Error->throw(
        kind    => 'usage',
        message => 'create takes a hashref of values, or an arrayref of them',
    ) if ref $vals ne 'HASH' && ref $vals ne 'ARRAY';
    return $self->{client}->execute_kw(
        $self->{name}, 'create',
        [$vals],
        _kwargs(\%opts),
    );
}

=head2 write($ids, \%vals, %opts)

Writes the same values to one id or an arrayref of ids. Returns true
on success (a failure is a fault, not a return value).

=cut

sub write ($self, $ids, $vals, %opts) {
    Odoo::Error->throw(
        kind    => 'usage',
        message => 'write takes a hashref of values',
    ) if ref $vals ne 'HASH';
    return $self->{client}->execute_kw(
        $self->{name}, 'write',
        [ _ids($ids), $vals ],
        _kwargs(\%opts),
    );
}

=head2 unlink($ids, %opts)

Deletes one id or an arrayref of ids. Named after the Odoo method.

=cut

sub unlink ($self, $ids, %opts) {
    return $self->{client}->execute_kw(
        $self->{name}, 'unlink',
        [ _ids($ids) ],
        _kwargs(\%opts),
    );
}

=head2 copy($id, \%defaults, %opts)

Duplicates one record, optionally overriding fields, and returns the
new id.

=cut

sub copy ($self, $id, $defaults = undef, %opts) {
    my $kw = _kwargs(\%opts);
    $kw->{default} = $defaults if $defaults;
    return $self->{client}->execute_kw(
        $self->{name}, 'copy',
        [ _ids($id) ],
        $kw,
    );
}

sub _ids ($ids) {
    return $ids if ref $ids eq 'ARRAY';
    Odoo::Error->throw(
        kind    => 'usage',
        message => 'expected a record id or an arrayref of ids',
    ) if !defined $ids || ref $ids;
    return [$ids];
}

=head2 execute($method, \@args, \%kwargs)

Escape hatch for any other model method, pre-filled with the model
name - button actions (C<action_confirm>), wizards, and the rest.

=cut

sub execute ($self, $method, $args = [], $kwargs = {}) {
    return $self->{client}->execute_kw($self->{name}, $method, $args, $kwargs);
}

# Build kwargs from %opts: pass through context plus the listed keys,
# and refuse anything else so a typo fails loudly instead of being
# silently dropped.
sub _kwargs ($opts, @allowed) {
    my %allowed = map { $_ => 1 } @allowed, 'context';
    my %kw;
    for my $k (keys %$opts) {
        Odoo::Error->throw(
            kind    => 'usage',
            message => "unknown option '$k' (allowed: " . join(', ', sort keys %allowed) . ')',
        ) if !$allowed{$k};
        $kw{$k} = $opts->{$k} if defined $opts->{$k};
    }
    return \%kw;
}

1;
