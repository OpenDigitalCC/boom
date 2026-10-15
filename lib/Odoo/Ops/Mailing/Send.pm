package Odoo::Ops::Mailing::Send;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use JSON::PP ();

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Mailing::Common;
use Odoo::Ops::Runs;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::Mailing::Send - send a tested draft mailing

=head1 SYNOPSIS

    oom-ops run mailing.send --conf ops.conf --set mailing=7 --set now=1
    oom-ops approve --plan <run>/plan.json
    oom-ops apply --conf ops.conf --plan <run>/plan.json

=head1 DESCRIPTION

C<mailing.send> plans the send of mailing C<mailing>. Planning refuses,
by name, a send that should not go:

    not-draft      the mailing is not a draft (already queued, sending or sent)
    not-a-list-mailing  the mailing is to a model other than mailing lists
    no-recipients  nobody would be mailed: the lists are empty, or everyone is opted out
                   or blacklisted (the refusal says how many of each)
    over-max       more than C<max> (default 500) would be mailed; raise it deliberately
    untested       C<require_test> (default on) and the run registry holds no applied,
                   successful C<mailing.test> run for this mailing since the mailing was
                   last written; the refusal gives the command

"Would be mailed" is worked out as Odoo's send does it (distinct
addresses, subscribed to some list, not blacklisted); Odoo's own
C<expected> is 0 on a draft and its C<total> counts opted-out and blacklisted contacts.

The plan is one C<custom> change (kind C<send>) with the state and the
C<total> read at planning as its before-image, so a mailing edited, or
whose lists changed, between plan and apply is stale. With C<now> apply
sends the draft at once: C<action_send_mail> makes a trace and a mail per
recipient, hands the mails to the mail server and ends in state C<done>,
and the mails it left C<outgoing> (a server that was down) are pushed.
It deliberately does not put the mailing in the queue first: on Odoo 16
C<action_put_in_queue> makes a cron trigger due at once, and a running
cron worker then sends the same mailing in its own transaction while
this one does - proved on demo16, where one recipient was mailed twice.
Without C<now> apply puts the mailing in the queue and Odoo's cron worker
sends it within seconds (at its schedule date, for a scheduled mailing);
the daily interval of the mass-mailing queue cron matters only when no
cron worker runs, and C<mailing.process> pushes it from here. The
after-image is C<state>, C<sent>, C<failed>, C<scheduled>, C<canceled>
and C<expected>, read back; a queued mailing may already read
C<sending> or C<done>, and a state other than the one asked for is not
verified.

A send cannot be taken back (a mail that left is gone), so a revert
holds it.

Series: written for Odoo 16; another series is refused by name until its
profile is probed.

=cut

sub op_name ($class) { 'mailing.send' }
sub summary ($class) { 'Plan sending a tested draft mailing to its lists (now, or into Odoo\'s queue)' }
sub pack    ($class) { 'mailing' }
# What a plan of this operation sorts rows into (oom-ops describe prints them;
# t/99-declared-buckets.t checks them against what the tests plan).
sub buckets ($class) {
    return [
        { name => 'send', meaning => 'the mailing is sent now (now=1) or put in the queue for the cron worker; this cannot be taken back' },
    ];
}
sub holds ($class) { [] }

sub params ($class) {
    {   mailing      => { type => 'int',  required => 1, help => 'the mailing id' },
        now          => { type => 'bool', default => 0, help => 'send in this apply, not at Odoo\'s next queue run' },
        require_test => { type => 'bool', default => 1, help => 'refuse unless a mailing.test run succeeded since the mailing was last written' },
        max          => { type => 'int',  default => 500, help => 'refuse to send to more recipients than this' },
    };
}
sub read_scope ($class) {
    {   mailing      => [qw(read)],
        subscription => ['search_read'],
        contact      => ['search_read'],
        cron         => ['read'],
        'ir.model.data' => ['search_read'],
    };
}
sub write_scope ($class) {
    {   mailing => [qw(read &put_in_queue &send_mail)],
        mail    => [qw(search_read &process_mail_queue)],
    };
}

sub scope_for ($self, $phase) { Odoo::Ops::Mailing::Common::scope( $self, $phase, $self->SUPER::scope_for($phase) ) }

my @AFTER = qw(state sent failed scheduled canceled expected);

sub plan ($self) {
    my $p = Odoo::Ops::Mailing::Common::ready($self);
    my $f = sub ($lf) { $p->field( mailing => $lf ) };
    my $id = $self->param('mailing');
    my $m  = $self->model('mailing')->read( [$id], [ map { $f->($_) } qw(subject state lists model_real total updated) ] )->[0]
        or Odoo::Error->throw( kind => 'usage', message => "mailing.send: no mailing $id" );
    my $state = $m->{ $f->('state') };
    Odoo::Error->throw( kind => 'refused', code => 'not-draft',
        message => "mailing $id is $state, not draft: only a draft is sent (mailing.cancel returns a queued one to draft)" )
        if $state ne 'draft';
    Odoo::Error->throw( kind => 'refused', code => 'not-a-list-mailing',
        message => "mailing $id is to " . $m->{ $f->('model_real') } . ', not to mailing lists; mailing.send does lists only' )
        if $m->{ $f->('model_real') } ne $p->model_name('contact');

    my @lists = @{ $m->{ $f->('lists') } // [] };
    my $aud = Odoo::Ops::Mailing::Common::audience( $self, \@lists );
    Odoo::Error->throw( kind => 'refused', code => 'no-recipients',
        message => "mailing $id has no one to mail: $aud->{subscriptions} subscription(s) on its lists, $aud->{opted_out} address(es) opted out, $aud->{blacklisted} blacklisted, $aud->{no_email} contact(s) without an address" )
        if !$aud->{reachable};
    Odoo::Error->throw( kind => 'refused', code => 'over-max',
        message => "mailing $id would mail $aud->{reachable} addresses, over max=" . $self->param('max') . '; raise max deliberately' )
        if $aud->{reachable} > $self->param('max');

    my $tested = $self->_tested( $id, $m->{ $f->('updated') } );
    if ( $self->param('require_test') && !$tested ) {
        my $conf = $self->ctx->config->path;
        Odoo::Error->throw( kind => 'refused', code => 'untested',
            message => "mailing $id has not been tested since it was last written (" . Odoo::Ops::Mailing::Common::text( $m->{ $f->('updated') } )
                . " UTC). Run: oom-ops run mailing.test --conf " . ( $conf // '<conf>' ) . " --set mailing=$id --set to=<your address>, approve and apply it, read the mail, then plan this again; or --set require_test=0" );
    }

    my $plan = $self->new_plan( input_count => 1 );
    $plan->note("mailing $id ('$m->{ $f->('subject') }') to $aud->{reachable} address(es): $aud->{subscriptions} subscription(s), $aud->{opted_out} opted out, $aud->{blacklisted} blacklisted, $aud->{no_email} without an address");
    $plan->note( $tested ? "tested by run $tested->{id} at $tested->{applied}{at}" : 'NOT tested (require_test is off)' );
    if ( $self->param('now') ) {
        $plan->note('now: the mailing is sent and its mails handed to the mail server in this apply; a send cannot be taken back');
    }
    else {
        my $due = $self->_next_call($p);
        $plan->note( 'the mailing is put in the queue. Odoo makes a one-off cron trigger for it at once (at its schedule date, if it has one), so a running cron worker sends it within seconds; '
            . 'with no cron worker it waits for the mass-mailing queue cron' . ( $due ? " (next scheduled call $due UTC)" : '' ) . '. mailing.process pushes it from here' );
    }
    $plan->add(
        bucket => 'send', action => 'custom', handler => $self->op_name, kind => 'send',
        model => $p->model_name('mailing'), id => $id, key => "send:mailing $id",
        before => { $f->('state') => $state, $f->('total') => $m->{ $f->('total') } },
        vals => {
            now            => $self->param('now') ? JSON::PP::true : JSON::PP::false,
            put_in_queue   => $p->action('put_in_queue'),
            send_mail      => $p->action('send_mail'),
            mail_model     => $p->model_name('mail'),
            mail_queue     => $p->action('process_mail_queue'),
            mail_mailing   => $p->field( mail => 'mailing' ),
            mail_state     => $p->field( mail => 'state' ),
            state_field    => $f->('state'),
            after_fields   => { map { $_ => $f->($_) } @AFTER },
            reachable      => $aud->{reachable},
        },
        reason => $self->param('now') ? 'send now' : 'put in the queue',
    );
    return $plan;
}

# the applied, successful mailing.test run of this mailing since it was last written
sub _tested ($self, $id, $written) {
    my $dir = $self->ctx->config->get('runs_dir')
        or Odoo::Error->throw( kind => 'refused', code => 'untested',
            message => 'this config has no runs_dir, so no mailing.test run can be found; give the config a runs_dir, or --set require_test=0' );
    my $since = Odoo::Ops::Mailing::Common::epoch($written);
    my $inst  = $self->ctx->instance;
    # a test run whose revert was applied is 'reverted' to the registry, though a held revert recalled nothing
    for my $r ( Odoo::Ops::Runs->new( dir => $dir )->list( op => 'mailing.test' ) ) {
        next if $r->{state} !~ /^(?:applied|reverted)\z/;
        next if ( $r->{params}{mailing} // -1 ) != $id;
        next if !$r->{result} || !$r->{result}{ok};
        next if $r->{instance}{url} ne $inst->{url} || ( $r->{instance}{db} // '' ) ne $inst->{db};
        my $at = Odoo::Ops::Mailing::Common::epoch( $r->{applied}{at} );
        next if defined $since && $at < $since;
        return $r;
    }
    return undef;
}

sub _next_call ($self, $p) {
    my $cid = Odoo::Ops::Mailing::Common::xmlid_id( $self, $p->action('mass_queue_cron') ) or return undef;
    my $n = $p->field( cron => 'next_call' );
    my $r = $self->model('cron')->read( [$cid], [$n] )->[0];
    return $r ? $r->{$n} : undef;
}

sub apply_custom ($class, $client, $c) {
    Odoo::Error->throw( kind => 'usage', message => "mailing.send cannot apply kind '" . ( $c->{kind} // '' ) . "'" ) if ( $c->{kind} // '' ) ne 'send';
    my $v  = $c->{vals};
    my $mm = $client->model( $c->{model} );
    if ( $v->{now} ) {
        # Not put in the queue first, as one would expect: action_put_in_queue makes a cron trigger due at
        # once, and a running cron worker then sends the same mailing in its own transaction while this one
        # does (live 2026-10-15: one recipient was mailed twice and a serialisation error was logged). A
        # draft is not in the queue the cron reads, so a direct send has the mailing to itself.
        $mm->call( $v->{send_mail}, [ [ $c->{id} ] ] );
        # action_send_mail hands the mails to the mail server itself; this takes what it left outgoing
        # (a server that was down), this mailing's own mails and not every one on the instance
        my $mail = $client->model( $v->{mail_model} );
        my $ids  = [ map { $_->{id} } @{ $mail->search_read( [ [ $v->{mail_mailing}, '=', $c->{id} ], [ $v->{mail_state}, '=', 'outgoing' ] ], ['id'] ) } ];
        $mail->call( $v->{mail_queue}, [$ids] ) if @$ids;
    }
    else {
        $mm->call( $v->{put_in_queue}, [ [ $c->{id} ] ] );
    }
    my $row = $mm->read_one( $c->{id}, [ values %{ $v->{after_fields} } ] );
    my %after = map { $_ => $row->{ $v->{after_fields}{$_} } } keys %{ $v->{after_fields} };
    # queued, Odoo's cron worker may already have it (sending) or have sent it (done)
    my $ok = $v->{now} ? $after{state} eq 'done' : $after{state} =~ /^(?:in_queue|sending|done)\z/;
    return { returned => { %after }, after => $ok ? { %after } : undef };
}

sub undo_custom ($class, $entry) {
    return ( undef, 'a mailing that was sent cannot be taken back (an unsent one is returned to draft by mailing.cancel)' );
}

1;
