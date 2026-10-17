package Odoo::Ops::Registry;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use File::Basename ();
use File::Spec;
use JSON::PP ();

use Odoo::Cache;
use Odoo::Error;

=head1 NAME

Odoo::Ops::Registry - discover named operations by namespace

=head1 SYNOPSIS

    my $reg = Odoo::Ops::Registry->new;              # default namespaces
    say for $reg->names;                             # crm.export, ... (loads nothing)
    my $class = $reg->class_for('crm.export');       # loads that one module

=head1 DESCRIPTION

Knows the operations of each namespace (the C<.pm> files directly under its
directory on C<@INC> that are L<Odoo::Ops::Operation> subclasses, keyed by
C<op_name>) from an index, and loads a module only when its operation is
asked for, so a process that runs one operation pays for one module. A new
function pack is a new namespace - pass C<namespaces>, or add it to
C<$ENV{ODOO_OPS_NAMESPACES}> (comma-separated). Two operations claiming one
name is an error, not a last-one-wins.

The index of the shipped namespaces is C<registry-index.json> beside this
module, written by C<scripts/build-registry-index.pl> when the package is
built. A namespace the shipped index does not cover is scanned once and its
index kept in C<registry-index.json> in the cache directory
(L<Odoo::Cache>), checked against the module files' names and times on every
start, so an added or changed module is seen. A namespace whose directory
holds modules the shipped index does not list is treated the same way.

C<names> needs no module loaded. C<list>, C<describe> and C<matrix> load every
operation by asking C<class_for> for each name. A name the index does not hold
is looked for by scanning every namespace, and that is said once on standard
error.

=cut

my @DEFAULT = qw(Odoo::Ops::Core Odoo::Ops::CRM Odoo::Ops::Comms Odoo::Ops::Stock Odoo::Ops::Mailing Odoo::Ops::Documents Odoo::Ops::Discuss);

my $SAID;       # the full scan has been announced in this process
my $SHIPPED;    # the shipped index, read once per process (a plan's changes each ask for a registry)
my %CHECKED;    # shipped namespaces whose file names agreed with the index, once per process

sub default_namespaces ($class) { @DEFAULT }

sub new ($class, %args) {
    my @ns = @{ $args{namespaces} // [
        @DEFAULT, grep { length } split /\s*,\s*/, $ENV{ODOO_OPS_NAMESPACES} // ''
    ] };
    my $self = bless {
        ops    => {},
        ns     => \@ns,
        cache  => $args{cache_dir} ? Odoo::Cache->new( dir => $args{cache_dir} ) : Odoo::Cache->new,
        loaded => {},
    }, $class;
    my $shipped = $class->_shipped_index;
    for my $ns (@ns) {
        my $ops = $self->_known( $ns, $shipped );
        $self->_merge($ops);
    }
    return $self;
}

sub _merge ($self, $ops) {
    for my $name ( sort keys %$ops ) {
        my $pkg = $ops->{$name};
        Odoo::Error->throw(
            kind    => 'config',
            message => "operation '$name' claimed by both $self->{ops}{$name} and $pkg",
        ) if $self->{ops}{$name} && $self->{ops}{$name} ne $pkg;
        $self->{ops}{$name} = $pkg;
    }
}

sub _shipped_path ($class) {
    return File::Spec->catfile( File::Basename::dirname( $INC{'Odoo/Ops/Registry.pm'} // __FILE__ ), 'registry-index.json' );
}

sub _shipped_index ($class) {
    return $SHIPPED //= do {
        my $path = $class->_shipped_path;
        my $raw  = do { open my $fh, '<:raw', $path or return {}; local $/; <$fh> };
        my $idx  = eval { JSON::PP->new->utf8->decode($raw) };
        ref $idx eq 'HASH' && ref $idx->{namespaces} eq 'HASH' ? $idx->{namespaces} : {};
    };
}

# the .pm files of a namespace across @INC: [ dir, file ] pairs in a stable order
sub _files ($class, $ns) {
    my $rel = File::Spec->catdir( split /::/, $ns );
    my ( %seen, @out );
    for my $inc ( grep { !ref } @INC ) {
        my $dir = File::Spec->catdir( $inc, $rel );
        next if !-d $dir;
        opendir my $dh, $dir or next;
        for my $f ( sort grep { /^\w+\.pm\z/ } readdir $dh ) {
            next if $seen{$f}++;
            push @out, [ $dir, $f ];
        }
        closedir $dh;
    }
    return @out;
}

sub _names_of ($class, $ns) { join ',', sort map { $_->[1] } $class->_files($ns) }

# the file names and times of a namespace: what a kept index is checked against
sub _signature ($class, $ns) {
    return join ';', map {
        my @st = stat File::Spec->catfile(@$_);
        "$_->[1]:" . ( $st[9] // 0 ) . ':' . ( $st[7] // 0 )
    } $class->_files($ns);
}

# name => package for one namespace, without loading anything when an index answers
sub _known ($self, $ns, $shipped) {
    my $s = $shipped->{$ns};
    return $s->{ops} if $s && ( $CHECKED{$ns} ||= ( $s->{files} // '' ) eq $self->_names_of($ns) );

    my $kept = $self->{cache}->recall('registry-index.json');
    my $sig  = $self->_signature($ns);
    return $kept->{$ns}{ops} if ref $kept eq 'HASH' && ref $kept->{$ns} eq 'HASH' && ( $kept->{$ns}{signature} // '' ) eq $sig;

    my $ops = $self->scan_namespace($ns);
    $kept = {} if ref $kept ne 'HASH';
    # the signature is taken after the scan loaded the modules: nothing else changes the files
    $kept->{$ns} = { signature => $self->_signature($ns), ops => $ops };
    $self->{cache}->keep( 'registry-index.json', $kept );
    return $ops;
}

=head2 scan_namespace($ns)

Loads every module of the namespace and answers name => package for the
operations in it. The index builder and the fallback use it.

=cut

sub scan_namespace ($class, $ns) {
    my $rel = File::Spec->catdir( split /::/, $ns );
    my %ops;
    for my $pair ( $class->_files($ns) ) {
        my $f   = $pair->[1];
        my $pkg = $ns . '::' . ( $f =~ s/\.pm\z//r );
        require( File::Spec->catfile( $rel, $f ) );
        next if !$pkg->isa('Odoo::Ops::Operation');
        my $name = $pkg->op_name;
        Odoo::Error->throw(
            kind    => 'config',
            message => "operation '$name' claimed by both $ops{$name} and $pkg",
        ) if $ops{$name} && $ops{$name} ne $pkg;
        $ops{$name} = $pkg;
    }
    return \%ops;
}

sub names ($self) { sort keys %{ $self->{ops} } }

sub _load ($self, $name) {
    my $pkg = $self->{ops}{$name} or return undef;
    return $pkg if $self->{loaded}{$pkg};
    ( my $file = "$pkg.pm" ) =~ s{::}{/}g;
    my $ok = eval { require $file; 1 };
    # an index that names a module that is gone, or one that no longer holds the operation, is stale
    return undef if !$ok || !$pkg->isa('Odoo::Ops::Operation') || $pkg->op_name ne $name;
    return $self->{loaded}{$pkg} = $pkg;
}

# every namespace scanned: the way back from an index that does not know the name
sub _scan_all ($self) {
    if ( !$SAID++ ) {
        print {*STDERR} "oom: operation index does not hold the name asked for; scanning every namespace (slow once)\n";
    }
    $self->{ops} = {};
    $self->{loaded} = {};
    $self->_merge( $self->scan_namespace($_) ) for @{ $self->{ns} };
}

sub class_for ($self, $name) {
    my $pkg = $self->_load($name);
    if ( !$pkg ) {
        $self->_scan_all;
        $pkg = $self->_load($name);
    }
    return $pkg // Odoo::Error->throw(
        kind    => 'usage',
        message => "no operation '$name' (known: " . join( ', ', $self->names ) . ')',
        fix     => 'oom-ops list names the operations',
    );
}

1;
