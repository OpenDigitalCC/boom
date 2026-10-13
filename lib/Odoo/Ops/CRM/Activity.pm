package Odoo::Ops::CRM::Activity;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::Ops;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::CRM::Activity - schedule reviewed to-do activities on leads

=head1 DESCRIPTION

C<crm.activity>: C<file> is JSON lines, one reviewed to-do per lead:

    {"id": 92, "summary": "Follow up: timesheet integration",
     "note": "<ul><li>salient point</li>...</ul>", "due": "2026-10-02",
     "user": "Sam Reddy", "type": "Grant review"}

C<type> names an activity type (default: Odoo's To-Do). A type
configured in Odoo to trigger a next activity chains by itself: when
the assignee marks it done, Odoo creates the next one for that type's
default user - how a review hands back to the person who follows up.

The to-do goes to C<user> if given (login or name), otherwise to the
lead's salesperson - the owner's rule is that the person the contact
knows follows up. Held, never scheduled: a lead with no one to assign
(C<no-assignee>), a won lead (C<won>), a lead carrying the C<block_tag>
(default "OCA - do not canvass"). A lead that already has an open
activity with the same summary is C<unchanged>, so re-runs add nothing.

Scheduling goes through the lead's own C<activity_schedule> (Odoo
resolves the model and the To-Do type itself) with
C<mail_activity_quick_update>, so Odoo does not email an "activity
assigned" notice from the configured user - the to-do still appears in
the assignee's activities. Activities are created as not automated, so
Odoo checks the assignee can read the lead and refuses the change if
not (e.g. a salesperson with "Own Documents Only" on someone else's
lead). Held as irreversible by C<revert>; an activity is removed in
Odoo by marking it done or cancelling it.

=cut

sub op_name ($class) { 'crm.activity' }
sub summary ($class) { 'Schedule reviewed to-do activities for each lead\'s salesperson' }
sub pack    ($class) { 'crm' }
sub params ($class) {
    {   file      => { type => 'path', required => 1, help => 'JSON lines: {id, summary, note, due, user?}' },
        block_tag => { type => 'str', default => 'OCA - do not canvass', help => 'leads with this tag are never scheduled' },
    };
}
sub read_scope ($class) {
    {   lead            => [qw(search_read read)],
        tag             => [qw(search_read read)],
        stage           => ['search_read'],
        'mail.activity'      => [qw(search_read read)],    # read: the verify read-back
        'mail.activity.type' => ['search_read'],
        'res.users'          => ['search_read'],
    };
}
sub write_scope ($class) { { lead => ['activity_schedule'] } }

sub plan ($self) {
    my $p    = $self->profile;
    my @rows = $self->_read_file( $self->param('file') );
    my ( $sp_f, $tags_f, $stage_f ) = map { $p->field( lead => $_ ) } qw(salesperson tags stage);
    my %lead = map { $_->{id} => $_ } @{ $self->model('lead')->read( [ map { 0 + $_->{id} } @rows ], [ $sp_f, $tags_f, $stage_f ] ) };

    my $won = $self->model('stage')->search_read( [ [ $p->field( stage => 'won' ), '=', JSON::PP::true ] ], ['id'] );
    my %won = map { $_->{id} => 1 } @$won;
    my $nf  = $p->field( tag => 'name' );
    my ($block) = map { $_->{id} } @{ $self->model('tag')->search_read( [ [ $nf, '=ilike', $self->param('block_tag') ] ], [$nf] ) };

    my %open;
    push @{ $open{ $_->{res_id} } }, lc( $_->{summary} // '' ) for @{ $self->model('mail.activity')->search_read(
        [ [ 'res_model', '=', $p->model_name('lead') ], [ 'res_id', 'in', [ map { 0 + $_->{id} } @rows ] ] ],
        [qw(res_id summary)] ) };

    my $plan = $self->new_plan( input_count => scalar @rows );
    for my $r (@rows) {
        my $l   = $lead{ $r->{id} };
        my $key = "lead:$r->{id}";
        if ( !$l ) { $plan->add( bucket => 'lead-gone', action => 'hold', key => $key, reason => 'lead not readable' ); next }
        if ( ref $l->{$stage_f} && $won{ $l->{$stage_f}[0] } ) {
            $plan->add( bucket => 'won', action => 'hold', key => $key, reason => 'won - no re-contact activity' );
            next;
        }
        if ( $block && grep { $_ == $block } @{ $l->{$tags_f} // [] } ) {
            $plan->add( bucket => 'blocked', action => 'hold', key => $key, reason => 'tagged ' . $self->param('block_tag') );
            next;
        }
        Odoo::Error->throw( kind => 'usage', message => "lead $r->{id}: needs summary and due (YYYY-MM-DD)" )
            if !$r->{summary} || ( $r->{due} // '' ) !~ /^\d{4}-\d\d-\d\d\z/;
        my $uid = $r->{user} ? $self->_user_id( $r->{user} ) : ref $l->{$sp_f} ? $l->{$sp_f}[0] : undef;
        if ( !$uid ) { $plan->add( bucket => 'no-assignee', action => 'hold', key => $key, reason => 'no salesperson and no user given' ); next }
        if ( grep { $_ eq lc $r->{summary} } @{ $open{ $r->{id} } // [] } ) {
            $plan->add( bucket => 'unchanged', action => 'skip', id => $r->{id}, key => $key, reason => 'same open activity exists' );
            next;
        }
        my %type = $r->{type}
            ? ( act_type_xmlid => '', activity_type_id => $self->_type_id( $r->{type} ) )
            : ( act_type_xmlid => 'mail.mail_activity_data_todo' );
        $plan->add(
            bucket => 'schedule', action => 'call', model => $p->model_name('lead'), id => $r->{id}, ids => [ 0 + $r->{id} ],
            method => 'activity_schedule', key => $key,
            # read back after the call: the activity Odoo returns must
            # sit on this lead, for this user, on this date
            verify => {
                model  => 'mail.activity',
                fields => {
                    res_id        => 0 + $r->{id},
                    user_id       => 0 + $uid,
                    date_deadline => $r->{due},
                    summary       => $r->{summary},
                    ( $r->{type} ? ( activity_type_id => $type{activity_type_id} ) : () ),
                },
            },
            kwargs => {
                %type,
                date_deadline  => $r->{due},
                summary        => $r->{summary},
                note           => $r->{note} // '',
                user_id        => 0 + $uid,
                # Not "automated": Odoo then checks the assignee can read the
                # lead and refuses otherwise, rather than leaving someone a
                # to-do they cannot open or mark done.
                automated      => JSON::PP::false,
                context        => { mail_activity_quick_update => JSON::PP::true },
            },
            before => { $sp_f => $l->{$sp_f}, $tags_f => $l->{$tags_f} },
        );
    }
    return $plan;
}

sub _read_file ($self, $path) {
    open my $fh, '<:raw', $path or Odoo::Error->throw( kind => 'config', message => "cannot read $path: $!" );
    my @rows;
    while ( my $line = <$fh> ) {
        next if $line !~ /\S/;
        my $r = eval { Odoo::Ops::json()->decode($line) }
            // Odoo::Error->throw( kind => 'config', message => "$path line $.: not JSON" );
        Odoo::Error->throw( kind => 'config', message => "$path line $.: needs a numeric id" ) if ( $r->{id} // '' ) !~ /^\d+\z/;
        push @rows, $r;
    }
    close $fh;
    return @rows;
}

sub _type_id ($self, $name) {
    my $t = $self->model('mail.activity.type')->search_read( [ [ 'name', '=ilike', $name ] ], [qw(res_model)] );
    Odoo::Error->throw( kind => 'usage', message => "activity type '$name' matches " . scalar(@$t)
            . ' (activity types are created in Odoo Settings by an administrator)' ) if @$t != 1;
    my $m = $t->[0]{res_model};
    Odoo::Error->throw( kind => 'usage', message => "activity type '$name' is for $m, not leads" )
        if $m && $m ne $self->profile->model_name('lead');
    return $t->[0]{id};
}

sub _user_id ($self, $name) {
    my $u = $self->model('res.users')->search_read( [ '|', [ 'login', '=ilike', $name ], [ 'name', '=ilike', $name ] ], ['id'] );
    Odoo::Error->throw( kind => 'usage', message => "user '$name' matches " . scalar(@$u) ) if @$u != 1;
    return $u->[0]{id};
}

1;
