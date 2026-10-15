package Odoo::Ops::Mailing::Status;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Mailing::Common;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Mailing::Status - how a mailing is getting on, from Odoo's own counters

=head1 SYNOPSIS

    oom-ops run mailing.status --conf ops.conf --set mailing=7
    oom-ops run mailing.status --conf ops.conf --set subject="October news" --set traces=1 --set queue=1

=head1 DESCRIPTION

C<mailing.status> is the "check progress" read. One row per mailing
(C<mailing> an id, C<subject> a part of the subject, neither for the
latest 20): C<id>, C<subject>, C<state> (draft, in_queue, sending,
done), C<lists>, C<schedule_date>, C<sent_date>, C<recipients> and
every counter exactly as Odoo computes it - C<expected>, C<scheduled>,
C<sent>, C<delivered>, C<opened>, C<clicked>, C<replied>, C<bounced>,
C<failed>, C<canceled>, C<received_ratio>, C<opened_ratio>. No number
is made up here: a counter Odoo does not hold is not shown.

Two things that read as bugs and are not (Odoo 16, proved on demo16):
C<expected> is the number of traces, which a send makes, so it is 0 on
a draft; C<recipients> (Odoo's C<total>) is the contacts of the lists,
opted-out and blacklisted ones included, so it can be more than
C<sent>: opt-outs, blacklisted addresses and duplicate addresses are
cancelled as traces (C<canceled>, with C<failure_type> C<mail_optout>,
C<mail_bl> or C<mail_dup>).

C<queue_due> says when Odoo will next move a queued mailing by itself:
for the mass-mailing queue cron and the mail queue cron, the interval
(a day and an hour on a fresh instance), the next scheduled call and any
pending one-off C<triggers> (queueing a mailing makes one, due at once
or at its schedule date, which is why a running cron worker sends it
within seconds whatever the interval). It is on a mailing row when the
mailing is C<in_queue> or C<sending> and at the top of the report always,
so a reader can tell why C<in_queue> is not moving - and C<mailing.process>
pushes both.

With C<traces> every recipient is a row: C<mailing>, C<email>,
C<status>, C<failure_type>, and C<sent>, C<opened>, C<clicked>,
C<replied> as the datetimes Odoo recorded, or absent; C<bounced> is
true on a bounce (Odoo keeps no bounce time). With C<queue> the
C<mail.mail> rows of each mailing by state, with C<failure_reason>
where Odoo gives one; a delivered mass mail deletes its row, so what is
left there is waiting or failed.

=cut

sub op_name ($class) { 'mailing.status' }
sub summary ($class) { 'Read mailing progress from Odoo\'s counters: state, sent, opened, bounced, per recipient' }
sub pack    ($class) { 'mailing' }
# The keys of the descriptors this read returns in its fields block.
sub fields ($class) {
    return [
        { name => 'id', meaning => 'Id' },
        { name => 'subject', meaning => 'Subject' },
        { name => 'state', meaning => 'State' },
        { name => 'schedule_date', meaning => 'Scheduled for' },
        { name => 'sent_date', meaning => 'Sent on' },
        { name => 'recipients', meaning => 'Recipients addressed (opted-out included)' },
        { name => 'expected', meaning => 'Traces made' },
        { name => 'scheduled', meaning => 'Waiting to go' },
        { name => 'sent', meaning => 'Sent' },
        { name => 'delivered', meaning => 'Delivered' },
        { name => 'opened', meaning => 'Opened' },
        { name => 'clicked', meaning => 'Clicked' },
        { name => 'replied', meaning => 'Replied' },
        { name => 'bounced', meaning => 'Bounced' },
        { name => 'failed', meaning => 'Failed' },
        { name => 'canceled', meaning => 'Cancelled (opted out, blacklisted, duplicate)' },
        { name => 'received_ratio', meaning => 'Received %' },
        { name => 'opened_ratio', meaning => 'Opened %' },
    ];
}

sub params ($class) {
    {   mailing => { type => 'int',  help => 'a mailing by id' },
        subject => { type => 'str',  help => 'mailings whose subject contains this' },
        traces  => { type => 'bool', default => 0, help => 'one row per recipient' },
        queue   => { type => 'bool', default => 0, help => 'the mail.mail rows of the mailing, by state' },
    };
}
sub read_scope ($class) {
    {   mailing => [qw(search_read read)],
        list    => ['read'],
        trace   => [qw(search_read search_count)],
        mail    => ['search_read'],
        cron    => ['read'],
        cron_trigger => ['search_read'],
        'ir.model.data' => ['search_read'],
    };
}

sub scope_for ($self, $phase) { Odoo::Ops::Mailing::Common::scope( $self, $phase, $self->SUPER::scope_for($phase) ) }

my @COUNTERS = qw(expected scheduled sent delivered opened clicked replied bounced failed canceled received_ratio opened_ratio);
my $TRACE_LIMIT = 2000;

sub report ($self) {
    my $p = Odoo::Ops::Mailing::Common::ready($self);
    my $f = sub ( $lm, $lf ) { $p->field( $lm => $lf ) };
    my $mm = $self->model('mailing');
    my @read = map { $f->( mailing => $_ ) } qw(subject state lists schedule_date sent_date total), @COUNTERS;
    my @dom;
    push @dom, [ 'id', '=', $self->param('mailing') ] if defined $self->param('mailing');
    push @dom, [ $f->( mailing => 'subject' ), 'ilike', $self->param('subject') ] if defined $self->param('subject');
    my $rows = $mm->search_read( \@dom, \@read, order => 'id desc', limit => ( @dom ? 100 : 20 ) );
    Odoo::Error->throw( kind => 'usage', message => 'mailing.status: no mailing ' . $self->param('mailing') )
        if defined $self->param('mailing') && !@$rows;

    my $due = $self->_queue_due;
    my %lname;
    my @lids = keys %{ { map { $_ => 1 } map { @{ $_->{ $f->( mailing => 'lists' ) } // [] } } @$rows } };
    %lname = map { $_->{id} => $_->{ $f->( list => 'name' ) } } @{ $self->model('list')->read( [ sort { $a <=> $b } @lids ], [ $f->( list => 'name' ) ] ) } if @lids;

    my @out;
    for my $r (@$rows) {
        my $state = $r->{ $f->( mailing => 'state' ) };
        my %row = (
            id            => $r->{id},
            subject       => $r->{ $f->( mailing => 'subject' ) },
            state         => $state,
            lists         => [ map { $lname{$_} // "list $_" } @{ $r->{ $f->( mailing => 'lists' ) } // [] } ],
            schedule_date => _when( $r->{ $f->( mailing => 'schedule_date' ) } ),
            sent_date     => _when( $r->{ $f->( mailing => 'sent_date' ) } ),
            recipients    => $r->{ $f->( mailing => 'total' ) } // 0,
            ( map { $_ => $r->{ $f->( mailing => $_ ) } // 0 } @COUNTERS ),
        );
        $row{queue_due} = $due if $state eq 'in_queue' || $state eq 'sending';
        push @out, \%row;
    }
    my %rep = ( count => scalar @out, queue_due => $due, rows => \@out, fields => $self->_fields );
    my @ids = map { $_->{id} } @out;
    if ( $self->param('traces') && @ids ) {
        my %t = map { $_ => $f->( trace => $_ ) } qw(mailing email status failure_type sent opened clicked replied);
        my $tm = $self->model('trace');
        my $dom = [ [ $t{mailing}, 'in', \@ids ] ];
        my $all = $tm->count($dom);
        my $tr  = $tm->search_read( $dom, [ values %t ], order => 'id asc', limit => $TRACE_LIMIT );
        $rep{traces} = [ map { $self->_trace( $_, \%t ) } @$tr ];
        $rep{traces_total} = $all;
        $rep{traces_note} = "showing the first $TRACE_LIMIT of $all traces" if $all > @$tr;
    }
    if ( $self->param('queue') && @ids ) {
        my %m = map { $_ => $f->( mail => $_ ) } qw(mailing state failure_reason email_to);
        my $mails = $self->model('mail')->search_read( [ [ $m{mailing}, 'in', \@ids ] ], [ values %m ], order => 'id asc', limit => 5000 );
        my %q;
        for my $x (@$mails) {
            my $mid = Odoo::Ops::Mailing::Common::id_of( $x->{ $m{mailing} } );
            my $st  = Odoo::Ops::Mailing::Common::text( $x->{ $m{state} } ) || 'unknown';
            $q{$mid}{states}{$st}++;
            my $why = Odoo::Ops::Mailing::Common::text( $x->{ $m{failure_reason} } );
            push @{ $q{$mid}{failures} }, { mail => $x->{id}, email_to => Odoo::Ops::Mailing::Common::text( $x->{ $m{email_to} } ), failure_reason => $why }
                if length $why;
        }
        $rep{queue} = { map { $_ => $q{$_} // { states => {} } } @ids };
    }
    return \%rep;
}

sub _when ($v) { my $t = Odoo::Ops::Mailing::Common::text($v); length $t ? $t : undef }

sub _trace ($self, $r, $t) {
    my %o = (
        mailing => Odoo::Ops::Mailing::Common::id_of( $r->{ $t->{mailing} } ),
        email   => Odoo::Ops::Mailing::Common::text( $r->{ $t->{email} } ),
        status  => $r->{ $t->{status} },
    );
    my $ft = Odoo::Ops::Mailing::Common::text( $r->{ $t->{failure_type} } );
    $o{failure_type} = $ft if length $ft;
    for my $k (qw(sent opened clicked replied)) {
        my $v = Odoo::Ops::Mailing::Common::text( $r->{ $t->{$k} } );
        $o{$k} = $v if length $v;
    }
    $o{bounced} = JSON::PP::true if ( $r->{ $t->{status} } // '' ) eq 'bounce';
    return \%o;
}

# the next call of the two crons that move a queued mailing
sub _queue_due ($self) {
    my $p = $self->profile;
    my %due;
    for my $k ( [ mass_mailing => 'mass_queue_cron' ], [ mail => 'mail_queue_cron' ] ) {
        my $xml = $p->action( $k->[1] );
        my $id  = Odoo::Ops::Mailing::Common::xmlid_id( $self, $xml );
        if ( !$id ) { $due{ $k->[0] } = { cron => $xml, found => JSON::PP::false }; next }
        my %c = map { $_ => $p->field( cron => $_ ) } qw(interval_number interval_type next_call active);
        my $r = $self->model('cron')->read( [$id], [ values %c ] )->[0];
        # a one-off trigger (made when a mailing is queued) fires before the interval does
        my $call_at = $p->field( cron_trigger => 'call_at' );
        my @tr = map { $_->{$call_at} }
            @{ $self->model('cron_trigger')->search_read( [ [ $p->field( cron_trigger => 'cron' ), '=', $id ] ], [$call_at], order => 'id asc' ) };
        $due{ $k->[0] } = {
            cron      => $xml,
            ( @tr ? ( triggers => [ sort @tr ] ) : () ),
            next_call => $r->{ $c{next_call} },
            every     => "$r->{$c{interval_number}} $r->{$c{interval_type}}",
            active    => $r->{ $c{active} } ? JSON::PP::true : JSON::PP::false,
        };
    }
    return \%due;
}

sub _fields ($self) {
    my $int = sub ($s) { { portable_type => 'integer', string => $s } };
    return {
        id            => $int->('Id'),
        subject       => { portable_type => 'text',     string => 'Subject' },
        state         => { portable_type => 'enum',     string => 'State', values => [qw(draft in_queue sending done)] },
        schedule_date => { portable_type => 'datetime', string => 'Scheduled for' },
        sent_date     => { portable_type => 'datetime', string => 'Sent on' },
        recipients    => $int->('Recipients addressed (opted-out included)'),
        expected      => $int->('Traces made'),
        scheduled     => $int->('Waiting to go'),
        sent          => $int->('Sent'),
        delivered     => $int->('Delivered'),
        opened        => $int->('Opened'),
        clicked       => $int->('Clicked'),
        replied       => $int->('Replied'),
        bounced       => $int->('Bounced'),
        failed        => $int->('Failed'),
        canceled      => $int->('Cancelled (opted out, blacklisted, duplicate)'),
        received_ratio => $int->('Received %'),
        opened_ratio   => $int->('Opened %'),
    };
}

1;
