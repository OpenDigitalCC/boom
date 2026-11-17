package Odoo::Ops::Core::Delete;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();
use Scalar::Util qw(blessed);

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Behaviour;
use Odoo::Ops::Modules;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Core::Delete - delete named records of a model the behaviour files list as deletable, through Odoo's own unlink

=head1 SYNOPSIS

    oom-ops run core.delete --conf ops.conf --set model=hr.payslip --set ids=41,42 --set marker="TEST COPY"
    oom-ops run core.delete --conf ops.conf --set model=mailing.mailing --set ids=9

=head1 DESCRIPTION

C<core.delete> is the general delete. What it may remove is a behaviour fact:
a model is deletable on a series when its behaviour file carries a C<delete>
key (see L<Odoo::Ops::Behaviour/delete_rule>), and a record only in the states
that key names. The key says what B<OOM> permits and is a subset of what
B<Odoo> allows (C<unlink_requires>). A model with no key is refused by name,
saying which models are deletable on this server's series.

    delete             the record is unlinked through Odoo's own unlink; it has no revert
    unknown-record     no record has that id - held
    not-deletable-state  the record's state (or its parent's) is outside delete.states - held
    no-marker          a marker was given and the record's display name does not contain it - held
    cascade-state      a record Odoo would delete with it is in a state its own model cannot be deleted from - held
    cascade-deep       Odoo would cascade deeper than three levels below the record - held

A call is refused as a whole, C<refused/not-deletable>, for a model with no
C<delete> key, and C<refused/too-many> for more than 20 records without a
C<marker>. With C<marker>, every record's display name must contain it
(case-sensitive): the guard that makes clearing test leftovers safe by
construction.

The plan names every record, with a before-image that is a full read of its
stored fields (a binary field is recorded by name and byte length, never its
content), and what Odoo does beside the record: the records that go with it
(each one2many whose inverse many2one has C<on_delete = cascade>, read from
C<ir.model.fields>, named by model, id and display name and counted, to three
levels), the attachments (C<res_model>, C<res_id>) and messages that go with it,
and the records that stay and lose their link (C<set null>). A record Odoo
keeps is never said to go.

Apply is one C<unlink> call on the ids together, so Odoo's own access rules
and C<_unlink_*> checks see the set; a refusal is a C<fault> carrying Odoo's
message as it gave it, and nothing is deleted. The read-back proves each id is
gone. A delete has no inverse: C<oom-ops revert> holds the change, naming the
record and the journal entry that holds its before-image.

A write operation: plans only; C<apply> carries it out.

=cut

sub op_name ($class) { 'core.delete' }
sub summary ($class) { 'Plan deleting named records of a model its behaviour file lists as deletable, in the states it names, through Odoo\'s own unlink (no revert)' }
sub pack    ($class) { undef }

sub params ($class) {
    {   model  => { type => 'str',  required => 1, help => 'physical model, e.g. hr.payslip; it must be deletable on this series (oom-ops describe core.delete says which)' },
        ids    => { type => 'list', required => 1, help => 'comma-separated record ids to delete (at least one)' },
        marker => { type => 'str',  help => 'text every record\'s display name must contain (case-sensitive); without it at most 20 records are deleted in one call' },
    };
}
sub buckets ($class) {
    [ { name => 'delete', meaning => 'the record is unlinked through Odoo\'s own unlink with the records Odoo cascades to; there is no revert' } ];
}
sub holds ($class) {
    [
        { name => 'unknown-record',      meaning => 'no record has that id' },
        { name => 'not-deletable-state', meaning => 'the record\'s state (or its parent\'s) is outside the states the behaviour file lets core.delete remove' },
        { name => 'no-marker',           meaning => 'a marker was given and the record\'s display name does not contain it' },
        { name => 'cascade-state',       meaning => 'a record Odoo would delete with this one is in a state its own model cannot be deleted from, so Odoo would refuse the unlink' },
        { name => 'cascade-deep',        meaning => 'Odoo would delete records more than three levels below this one; the plan names the path' },
    ];
}

# what an unmarked call may delete at most
use constant MAX_UNMARKED => 20;
# how many levels of cascade the plan names
use constant DEPTH => 3;
# models that only keep notes about every record: counted on their own, never as a cascade
my %NOISE = map { $_ => 1 } qw(mail.message mail.followers mail.activity ir.attachment ir.model.data mail.mail);

sub read_scope  ($class) { {} }    # built per run from the model
sub write_scope ($class) { {} }
sub writes      ($class) { 1 }

sub scope_for ($self, $phase) {
    my %s;
    if ( defined( my $m = $self->param('model') ) ) {
        $s{$m}{$_} = 1 for qw(search_read read);
        $s{$_}{search_read} = 1 for 'ir.model.fields', 'ir.attachment', 'mail.message';
        $s{$m}{$_} = 1 for $phase eq 'apply' ? qw(unlink) : ();
    }
    return { map { $_ => [ sort keys %{ $s{$_} } ] } keys %s };
}

# the plan's reads that name a model only known once the plan is made (a child, a parent): the read scope and these
sub _with ($self, $extra, $code) {
    my $scope = $self->scope_for('read');
    for my $m ( keys %$extra ) {
        my %h = map { $_ => 1 } @{ $scope->{$m} // [] }, @{ $extra->{$m} };
        $scope->{$m} = [ sort keys %h ];
    }
    return $self->ctx->guard->with_scope( $scope, $self->op_name, $code );
}

sub _deletable ($self) {
    my @dirs = @{ $self->ctx->{profile_dirs} // [] };
    return grep { my $b = $self->ctx->behaviour($_); $b->known && $b->delete_rule } Odoo::Ops::Behaviour->models(@dirs);
}

sub _short ($e) { blessed($e) && $e->can('message') ? $e->message : "$e" }

sub _list ( $ids, $n = 5 ) {
    my @i = @$ids;
    return join( ', ', @i[ 0 .. ( $#i < $n - 1 ? $#i : $n - 1 ) ] ) . ( @i > $n ? ' and ' . ( @i - $n ) . ' more' : '' );
}

sub _id_of ($v) { return ref $v eq 'ARRAY' ? $v->[0] : ( $v && !ref $v ? $v : undef ) }

sub plan ($self) {
    my $me    = $self->op_name;
    my $model = $self->param('model');
    Odoo::Error->throw( kind => 'usage', message => "$me: model must be a model name such as hr.payslip, got '$model'" ) if !$self->is_model_name($model);
    my @ids = @{ $self->param('ids') // [] };
    Odoo::Error->throw( kind => 'usage', message => "$me: ids must name at least one record" ) if !@ids;
    my @bad = grep { !/\A\d+\z/ } @ids;
    Odoo::Error->throw( kind => 'usage', message => "$me: ids must be whole numbers, got '$bad[0]'" ) if @bad;
    my %seen;
    @ids = grep { !$seen{$_}++ } map { 0 + $_ } @ids;
    my $marker = $self->param('marker');
    Odoo::Error->throw( kind => 'usage', message => "$me: marker must not be empty (leave it out to delete up to " . MAX_UNMARKED . ' records without one)' )
        if defined $marker && !length $marker;

    my $ctx    = $self->ctx;
    my $beh    = $ctx->behaviour($model);
    my $series = $ctx->config->get('profile_series') // eval { $self->client->server_series } // '?';
    my $rule   = $beh->delete_rule;
    if ( !$rule ) {
        my @ok = $self->_deletable;
        Odoo::Error->throw(
            kind => 'refused', code => 'not-deletable',
            message => "$me: $model is not deletable on series $series: no behaviour file gives it a delete rule; deletable here: "
                . ( @ok ? join( ', ', @ok ) : 'none' ),
            fix => 'a model becomes deletable when its behaviour file (behaviours/<model>/<series>.yaml) carries a delete: key with states and evidence; core.archive takes a record out of the lists without deleting it',
        );
    }
    Odoo::Error->throw(
        kind => 'refused', code => 'too-many',
        message => "$me: " . scalar(@ids) . ' records named and no marker given; more than ' . MAX_UNMARKED . ' records are not deleted without one',
        fix => 'name a marker (--set marker=TEXT, which every record\'s display name must contain) or split the call into ' . MAX_UNMARKED . ' records or fewer',
    ) if !defined $marker && @ids > MAX_UNMARKED;

    my $m = eval { $self->client->model($model) };
    my $fields = eval { $m->fields } || Odoo::Ops::Modules->absent_model( $ctx, $me, $model, $@ );
    my $noun   = $rule->{noun} // $model;
    my $sf     = ( $beh->state_info // {} )->{field} // 'state';
    my $pf     = $rule->{parent};
    my @allowed = @{ $rule->{states} };
    my $allowed = join( ' or ', @allowed );
    my %okstate = map { $_ => 1 } @allowed;
    my $plan = $self->new_plan( input_count => scalar @ids );
    my $all  = { active_test => JSON::PP::false };

    # the parent rule is dormant where the server's model has no such field (its module is not installed): Odoo then imposes none
    my $parent_dormant = defined $pf && !$fields->{$pf};
    Odoo::Error->throw( kind => 'config', message => "behaviour " . ( $beh->path // $model ) . ": delete names the state field $sf, which $model does not have" )
        if !defined $pf && !$fields->{$sf};
    my $pmodel = defined $pf && !$parent_dormant ? $fields->{$pf}{relation} : undef;

    # the records: every stored field except binary ones, which are measured and dropped
    my @stored = grep { $_ ne 'id' && ( $fields->{$_}{store} // 1 ) && $fields->{$_}{type} ne 'one2many' && $fields->{$_}{type} ne 'binary' } sort keys %$fields;
    my @binary = grep { ( $fields->{$_}{store} // 1 ) && $fields->{$_}{type} eq 'binary' } sort keys %$fields;
    my $dom = [ [ 'id', 'in', \@ids ] ];
    my %unread;
    my $rows = eval { $m->search_read( $dom, [ 'display_name', @stored ], context => $all ) };
    if ( !$rows ) {
        my $e = $@;
        die $e if !( blessed($e) && $e->isa('Odoo::Error') && $e->kind eq 'fault' );
        # a field this login may not read is named, never skipped quietly
        $rows = $m->search_read( $dom, ['display_name'], context => $all );
        my %by = map { $_->{id} => $_ } @$rows;
        for my $f (@stored) {
            my $r = eval { $m->search_read( $dom, [$f], context => $all ) };
            if ( !$r ) { $unread{$f} = _short($@); next }
            $by{ $_->{id} }{$f} = $_->{$f} for @$r;
        }
    }
    my %row = map { $_->{id} => $_ } @$rows;
    my %bytes;    # id => field => { bytes => N }
    for my $f (@binary) {
        my $r = eval { $m->search_read( $dom, [$f], context => $all ) };
        if ( !$r ) { $unread{$f} = _short($@); next }
        for my $x (@$r) {
            my $v = $x->{$f};
            my $n = defined $v && !ref $v && length $v ? length $v : 0;
            $n -= length $1 if $n && $v =~ /(=+)\z/;
            $bytes{ $x->{id} }{$f} = { bytes => int( $n * 3 / 4 ) };
        }
    }

    # the parents' states, one read
    my %parent;
    if ($pmodel) {
        my @pids = sort { $a <=> $b } keys %{ { map { $_ => 1 } grep { defined } map { _id_of( $_->{$pf} ) } values %row } };
        if (@pids) {
            my $psf = ( $ctx->behaviour($pmodel)->state_info // {} )->{field} // 'state';
            my $pr = $self->_with( { $pmodel => ['read'] }, sub { $ctx->client->model($pmodel)->read( \@pids, [ 'display_name', $psf ] ) } );
            %parent = map { $_->{id} => { state => $_->{$psf}, name => $_->{display_name} } } @$pr;
        }
    }

    my ( @keep, %name );
    for my $id (@ids) {
        my $r   = $row{$id};
        my $key = "$model:$id";
        if ( !$r ) {
            $plan->add( bucket => 'unknown-record', action => 'hold', key => $key, model => $model, reason => "$me: no $model has id $id" );
            next;
        }
        my $nm = defined $r->{display_name} && !ref $r->{display_name} && length $r->{display_name} ? $r->{display_name} : '';
        $name{$id} = $nm;
        my $what = "$model $id" . ( length $nm ? " ($nm)" : '' );
        my ( $st, $who );
        if ($pmodel) {
            my $pid = _id_of( $r->{$pf} );
            if ( defined $pid && $parent{$pid} ) {
                ( $st, $who ) = ( $parent{$pid}{state}, "$what: its " . ( $rule->{noun} // 'parent' ) . " $parent{$pid}{name} ($pid)" );
            }    # no parent: Odoo imposes no rule on a record with none
        }
        elsif ( !defined $pf ) {
            ( $st, $who ) = ( $r->{$sf}, $what );
        }
        if ( defined $who && !( defined $st && !ref $st && $okstate{$st} ) ) {
            my $is = defined $st && !ref $st && length $st ? "in state $st" : 'in no state';
            $plan->add( bucket => 'not-deletable-state', action => 'hold', key => $key, id => $id, model => $model,
                reason => "$who is $is; $me deletes " . ( $pmodel ? 'a record only when its ' . ( $rule->{noun} // 'parent' ) . " is" : "a $noun only" ) . " in state $allowed" );
            next;
        }
        if ( defined $marker && index( $nm, $marker ) < 0 ) {
            $plan->add( bucket => 'no-marker', action => 'hold', key => $key, id => $id, model => $model,
                reason => "$what: its name does not contain the marker '$marker'; $me deletes with a marker only the records whose name carries it" );
            next;
        }
        push @keep, $id;
    }

    my ( $casc, $kept, $cnotes ) = @keep ? $self->_cascade( $model, \@keep, \%name ) : ( {}, {}, [] );
    my ( $att, $msg, $cnt_notes ) = @keep ? $self->_counts( $model, \@keep ) : ( {}, {}, [] );

    for my $id (@keep) {
        my $key  = "$model:$id";
        my $what = "$model $id" . ( length $name{$id} ? " ($name{$id})" : '' );
        my $c    = $casc->{$id} // {};
        if ( my $why = $c->{state} ) {
            $plan->add( bucket => 'cascade-state', action => 'hold', key => $key, id => $id, model => $model, reason => "$what: $why" );
            next;
        }
        if ( my $why = $c->{deep} ) {
            $plan->add( bucket => 'cascade-deep', action => 'hold', key => $key, id => $id, model => $model, reason => "$what: $why" );
            next;
        }
        my @kids = @{ $c->{children} // [] };
        my %by;
        push @{ $by{ $_->{model} } }, $_->{id} for @kids;
        my @words = map { scalar( @{ $by{$_} } ) . " $_ (" . _list( $by{$_} ) . ')' } sort keys %by;
        my %stay;
        push @{ $stay{ $_->{model} }{ $_->{field} } }, $_->{id} for @{ $kept->{$id} // [] };
        my @stays = map { my $cm = $_; map { my $f = $_; scalar( @{ $stay{$cm}{$f} } ) . " $cm (" . _list( $stay{$cm}{$f} ) . ") keep existing with $f cleared" } sort keys %{ $stay{$cm} } } sort keys %stay;
        my @extra;
        push @extra, $att->{$id} ? "$att->{$id} attachment" . ( $att->{$id} == 1 ? '' : 's' ) : ();
        push @extra, $msg->{$id} ? "$msg->{$id} message" . ( $msg->{$id} == 1 ? '' : 's' ) : ();
        my $line = "$what: deleted for good through Odoo's unlink"
            . ( @words ? '; deleted with it: ' . join( ', ', @words ) : '; no record cascades from it' )
            . ( @extra ? '; goes with it: ' . join( ' and ', @extra ) : '' )
            . ( @stays ? '; stays: ' . join( ', ', @stays ) : '' )
            . '; it has no revert (the journal keeps what was read first)';
        my %binary = %{ $bytes{$id} // {} };
        my $before = { map { $_ => $row{$id}{$_} } grep { exists $row{$id}{$_} } @stored };
        $plan->add(
            bucket => 'delete', action => 'custom', handler => $me, kind => 'delete-record', key => $key, id => $id, model => $model,
            before => $before,
            calls  => [ [ $model, 'unlink' ], [ $model, 'read' ], [ $model, 'search_read' ] ],
            vals   => {
                name => $name{$id}, ( %binary ? ( binary => \%binary ) : () ), ( %unread ? ( unread => { %unread } ) : () ),
                cascade => [ map { { model => $_->{model}, id => $_->{id}, name => $_->{name}, level => $_->{level} } } @kids ],
                ( defined $att->{$id} ? ( attachments => $att->{$id} ) : () ), ( defined $msg->{$id} ? ( messages => $msg->{$id} ) : () ),
                ( @{ $kept->{$id} // [] } ? ( stays => [ map { { model => $_->{model}, id => $_->{id}, name => $_->{name}, field => $_->{field} } } @{ $kept->{$id} } ] ) : () ),
            },
            line   => $line,
            reason => "$what is removed by Odoo's own unlink; a delete cannot be taken back",
        );
    }
    # one unlink call carries the ids that go: the first change names them
    my @del = grep { $_->{bucket} eq 'delete' } @{ $plan->changes };
    if ( @del > 1 ) {
        $del[0]{vals}{ids} = [ map { $_->{id} } @del ];
        $_->{vals}{with} = $del[0]{key} for @del[ 1 .. $#del ];
    }
    $plan->note("$me has no revert: Odoo removes the records and what cascades; oom-ops revert holds each change and names the journal entry that keeps the record as it was read");
    $plan->note( defined $marker ? "marker '$marker': every record's display name must contain it" : 'no marker: at most ' . MAX_UNMARKED . ' records in one call' );
    $plan->note( "$pf is not a field of $model on this server (its module is not installed), so no parent rule applies: Odoo imposes none" ) if $parent_dormant;
    $plan->note( 'not read (Odoo refused): ' . join( '; ', map { "$_: $unread{$_}" } sort keys %unread ) . '; the before-image lacks them' ) if %unread;
    $plan->note($_) for @$cnotes, @$cnt_notes;
    return $plan;
}

# The cascade of the records, to DEPTH levels: ( { root_id => { children => [ {model,id,name,level} ], state => why, deep => why } },
# { root_id => [ {model,id,name,field} ] }  the records that stay and lose their link, [ notes ] ).
sub _cascade ($self, $model, $roots, $names) {
    my $ctx = $self->ctx;
    my ( %refs, %out, %kept, @notes, %unseen );
    my $refs_of = sub ($m) {
        return $refs{$m} //= do {
            my $T = JSON::PP::true;
            my $r = $ctx->client->model('ir.model.fields')->search_read(
                [ [ 'relation', '=', $m ], [ 'ttype', '=', 'many2one' ], [ 'store', '=', $T ] ], [qw(model name on_delete)] );
            [ grep { !$NOISE{ $_->{model} } } @$r ];
        };
    };
    my @level = map { { model => $model, id => $_, root => $_, path => "$model $_" } } @$roots;
    my %have;
    for my $depth ( 1 .. DEPTH + 1 ) {
        my %by_model;
        push @{ $by_model{ $_->{model} } }, $_ for @level;
        my @next;
        for my $pm ( sort keys %by_model ) {
            my %node = map { $_->{id} => $_ } @{ $by_model{$pm} };
            my @pids = sort { $a <=> $b } keys %node;
            for my $ref ( @{ $refs_of->($pm) } ) {
                my ( $cm, $cf, $od ) = ( $ref->{model}, $ref->{name}, $ref->{on_delete} || 'set null' );
                next if $od ne 'cascade' && $depth > 1;
                next if $od ne 'cascade' && $od ne 'set null';
                next if $unseen{$cm};
                my $cfields = eval { $ctx->client->model($cm)->fields } or do { $unseen{$cm} = 1; next };
                next if !$cfields->{$cf};
                my $cb = $ctx->behaviour($cm);
                my $ur = $cb->unlink_requires;
                my $csf = $ur && !$cb->parent_field && $cb->state_info ? $cb->state_info->{field} : undef;
                my @get = ( 'display_name', $cf, ( $csf && $cfields->{$csf} ? ($csf) : () ) );
                my $rows = eval { $self->_with( { $cm => ['search_read'] }, sub { $ctx->client->model($cm)->search_read( [ [ $cf, 'in', \@pids ] ], \@get, limit => 5000, context => { active_test => JSON::PP::false } ) } ) };
                if ( !$rows ) {
                    my $e = $@;
                    die $e if !( blessed($e) && $e->isa('Odoo::Error') && $e->kind eq 'fault' );
                    $unseen{$cm} = 1;
                    push @notes, "not looked at: $cm rows pointing at $pm through $cf (Odoo said: " . _short($e) . ')';
                    next;
                }
                for my $r (@$rows) {
                    my $parent = $node{ _id_of( $r->{$cf} ) // 0 } or next;
                    my $root = $parent->{root};
                    my $name = defined $r->{display_name} && !ref $r->{display_name} ? $r->{display_name} : '';
                    if ( $od ne 'cascade' ) {
                        push @{ $kept{$root} }, { model => $cm, id => $r->{id}, name => $name, field => $cf };
                        next;
                    }
                    next if $have{"$root\0$cm\0$r->{id}"}++;
                    my $child = { model => $cm, id => $r->{id}, name => $name, root => $root, level => $depth, path => "$parent->{path} > $cm $r->{id}" };
                    if ( $depth > DEPTH ) {
                        $out{$root}{deep} //= "Odoo would also delete $cm $r->{id}" . ( length $name ? " ($name)" : '' ) . ", more than " . DEPTH . " levels below it ($child->{path}); core.delete names the cascade to " . DEPTH . ' levels only';
                        next;
                    }
                    if ( $csf && defined $r->{$csf} && !grep { $_ eq $r->{$csf} } @{ $ur->{state} } ) {
                        $out{$root}{state} //= "Odoo would delete $cm $r->{id}" . ( length $name ? " ($name)" : '' ) . " with it, and that $cm is in state $r->{$csf}; Odoo deletes " . ( $ur->{noun} ? "a $ur->{noun}" : "a $cm" ) . ' only from ' . join( ' or ', @{ $ur->{state} } ) . ", so it would refuse the whole unlink ($child->{path})";
                    }
                    push @{ $out{$root}{children} }, $child;
                    push @next, $child;
                }
            }
        }
        @level = @next;
        last if !@level;
    }
    return ( \%out, \%kept, \@notes );
}

# attachments and messages that go with each record: { id => n }, { id => n }, [ notes ]
sub _counts ($self, $model, $ids) {
    my ( %att, %msg, @notes );
    my @spec = ( [ 'ir.attachment', 'res_model', 'res_id', 'attachment', \%att ], [ 'mail.message', 'model', 'res_id', 'message', \%msg ] );
    for my $s (@spec) {
        my ( $cm, $mf, $idf, $what, $into ) = @$s;
        my $rows = eval { $self->ctx->client->model($cm)->search_read( [ [ $mf, '=', $model ], [ $idf, 'in', $ids ] ], [$idf], limit => 50000, context => { active_test => JSON::PP::false } ) };
        if ( !$rows ) {
            my $e = $@;
            die $e if !( blessed($e) && $e->isa('Odoo::Error') && $e->kind eq 'fault' );
            push @notes, "${what}s not counted (Odoo said: " . _short($e) . ')';
            %$into = ();
            $into->{__none} = 1;
            next;
        }
        $into->{$_} = 0 for @$ids;
        $into->{ $_->{$idf} }++ for @$rows;
    }
    for my $h ( \%att, \%msg ) {
        if ( delete $h->{__none} ) { %$h = map { $_ => undef } @$ids }
    }
    return ( \%att, \%msg, \@notes );
}

=head2 apply_custom($class, $client, $change)

One C<unlink> call on the ids the first change names (the others of the plan are
read back only), so Odoo's checks see the set; a change applied alone unlinks its
own record. Odoo's refusal is thrown as it came. Verified when none of the ids is
left.

=cut

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "$c->{handler} cannot apply kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'delete-record';
    my $v     = ref $c->{vals} eq 'HASH' ? $c->{vals} : {};
    my $m     = $client->model( $c->{model} );
    my $all   = { active_test => JSON::PP::false };
    my @want  = $v->{ids} && @{ $v->{ids} } ? @{ $v->{ids} } : ( $c->{id} );
    my %there = map { $_->{id} => 1 } @{ $m->search_read( [ [ 'id', 'in', \@want ] ], ['id'], context => $all ) };
    my @go = grep { $there{$_} } @want;
    $m->unlink( \@go ) if @go && ( !$v->{with} || $there{ $c->{id} } );
    my %left = map { $_->{id} => 1 } @{ $m->search_read( [ [ 'id', 'in', \@want ] ], ['id'], context => $all ) };
    my $gone = !$left{ $c->{id} };
    return {
        id => $c->{id},
        returned => { says => "$c->{model} $c->{id}" . ( length( $v->{name} // '' ) ? " ($v->{name})" : '' ) . ( $gone ? ' deleted' : ' is still there' ),
            ran => 'unlink', ids => \@go, ( $v->{cascade} && @{ $v->{cascade} } ? ( cascaded => scalar @{ $v->{cascade} } ) : () ) },
        after => $gone ? { id => $c->{id}, absent => JSON::PP::true } : undef,
    };
}

=head2 unknown_outcome($class, $client, $change)

A delete whose answer never came is read back by the record's absence: made when
the record is gone.

=cut

sub unknown_outcome ($class, $client, $c) {
    my $rows = $client->model( $c->{model} )->search_read( [ [ 'id', '=', $c->{id} ] ], ['id'], context => { active_test => JSON::PP::false } );
    return @$rows ? ( 0, 'the record is still there' ) : ( 1, 'the record is gone' );
}

=head2 undo_custom($class, $entry)

None: a delete has no inverse. The revert holds the change, naming the record
and the journal entry that keeps its before-image.

=cut

sub undo_custom ($class, $e) {
    my $v    = ref $e->{vals} eq 'HASH' ? $e->{vals} : {};
    my $what = "$e->{model} $e->{id}" . ( length( $v->{name} // '' ) ? " ($v->{name})" : '' );
    return ( undef, "$what was deleted by core.delete and has no inverse (Odoo removed it, with what cascaded); its before-image, every stored field as read before the delete, is the 'before' of change "
        . ( $e->{seq} // '?' ) . " in this run's journal.jsonl" );
}

1;
