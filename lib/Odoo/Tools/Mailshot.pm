package Odoo::Tools::Mailshot;

use strict;
use warnings;
use feature qw(signatures say);
no warnings 'experimental::signatures';

use File::Basename qw(basename);
use File::Spec;
use HTTP::Tiny;
use JSON::PP ();
use Scalar::Util qw(blessed);
use Time::HiRes ();

use Odoo::Error;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Journal;
use Odoo::Ops::Plan;
use Odoo::Ops::Registry;
use Odoo::Ops::Runner;
use Odoo::Ops::Runs;

our $VERSION = '0.14';

=head1 NAME

Odoo::Tools::Mailshot - a mailing from contacts to progress, composed from the mailing operations

=head1 SYNOPSIS

    my $m = Odoo::Tools::Mailshot->new( conf => 'ops.conf', yes => 1 );
    $m->prepare( list => 'Newsletter', contacts => 'people.csv', subject => 'Autumn news', body => 'news.html' );
    $m->test( mailing => 24, to => 'me@example.com' );
    $m->send( mailing => 24, now => 1 );
    $m->watch( mailing => 24, until => 'done' );

=head1 DESCRIPTION

The library behind C<oom-mailshot>. OOM's C<mailing.*> operations are
primitives: each plans one thing, and a person or a program decides the
order. This module is that decision for a mailshot: the order of the steps,
the rule that a mailing is tested before it is sent, what a person is
shown at each, and the one call that plans, approves and applies a step
when the config allows it. Every write is still a plan of an operation, a
run folder, an approval line, a journal and a read-back, exactly as
C<oom-ops> makes them; nothing here writes to Odoo any other way.

Each command method prints for a person (or, with C<json>, prints one
object for a program) and returns the exit status: 0 ok, 1 refused,
failed, held or timed out, 3 a change failed part-way. A refusal is an
L<Odoo::Error> with a C<fix> line, thrown to the caller.

=head2 Approval

A step is approved and applied in the same call when C<yes> is passed
(C<--yes>) or the ops config says C<approval = self> (or C<none>, which has
no gate to pass). The approval is recorded in the run folder as the config's
actor, with a note that names the command, so the registry shows who allowed
what. With neither, the tool stops after planning and prints the
C<oom-ops approve> and C<oom-ops apply> lines for a person; a command that
needs a planned step to have happened first (C<prepare> makes the list
before the mailing) says so and stops there.

=head2 new(%args)

C<conf> (an ops config path) or C<config>; C<yes>; C<json>; C<out> and
C<err> (handles); C<context> (a code ref returning a fresh
L<Odoo::Ops::Context>, for a test); C<http> (an object with C<get($url)>
that reads the mail catcher; default L<HTTP::Tiny>); C<instance_http> (the
same, for the instance's own web address, used by C<open_check>); C<sleep>
and C<clock> (code refs, so a test can advance time without waiting).

=cut

sub new ($class, %a) {
    my $config = $a{config} // ( defined $a{conf} ? Odoo::Ops::Config->load( $a{conf} )
        : Odoo::Error->throw( kind => 'usage', message => 'oom-mailshot needs the ops config (--conf C)', fix => 'oom-mailshot --help' ) );
    my $runs_dir = $config->get('runs_dir')
        or Odoo::Error->throw( kind => 'config', message => 'the config has no runs_dir', fix => 'add runs_dir = /path to the ops config' );
    return bless {
        config   => $config,
        conf     => $a{conf} // $config->path // '<conf>',
        yes      => $a{yes},
        json     => $a{json},
        out      => $a{out} // \*STDOUT,
        err      => $a{err} // \*STDERR,
        context  => $a{context} // sub { Odoo::Ops::Context->new( config => $config ) },
        http     => $a{http},
        instance_http => $a{instance_http},
        sleep    => $a{sleep} // sub ($s) { Time::HiRes::sleep($s) },
        clock    => $a{clock} // sub { time },
        reg      => Odoo::Ops::Registry->new,
        runs     => Odoo::Ops::Runs->new( dir => $runs_dir, ttl => $config->plan_ttl ),
        steps    => [],
    }, $class;
}

# --- plumbing -------------------------------------------------------------------------------

sub _p ($self, @lines) {
    return if $self->{json};
    my $fh = $self->{out};
    print {$fh} "$_\n" for @lines;
    return;
}

sub _ctx ($self) { $self->{context}->() }

sub _auto ($self) {
    return 1 if $self->{yes};
    return $self->{config}->approval =~ /^(?:self|none)\z/ ? 1 : 0;
}

# a report of a read operation
sub _read ($self, $op, %params) {
    my $class = $self->{reg}->class_for($op);
    my $p     = $class->check_params( \%params );
    return $class->new( ctx => $self->_ctx, params => $p )->run;
}

sub _fix_for ($self, $e, %o) {
    return $e if !blessed($e) || !$e->isa('Odoo::Error');
    my $conf = $self->{conf};
    # an operation's own fix names <conf>; the tool knows which config it runs with
    if ( defined $e->fix && length $e->fix ) { $e->{fix} =~ s/<conf>/$conf/g; return $e }
    my %fix = (
        'not-draft'     => "oom-mailshot status --conf $conf --mailing $o{mailing}; a queued mailing goes back to draft with oom-ops run mailing.cancel",
        'no-recipients' => "oom-mailshot audience --conf $conf --list <name>: nobody on the lists can be mailed",
        'over-max'      => 'raise the limit deliberately: oom-mailshot send ... --max N',
        'not-testable'  => "oom-mailshot status --conf $conf --mailing $o{mailing}: only a draft or queued mailing is tested",
    );
    $e->{fix} = $fix{ $e->code // '' } if $e->code && $fix{ $e->code };
    $e->{fix} //= "oom-ops run mailing.status --conf $conf lists the mailings" if $e->kind eq 'usage' && ( $e->message // '' ) =~ /no mailing/;
    return $e;
}

sub _bucket_list ($b) { join '  ', map { "$_: $b->{$_}" } sort keys %$b }

# what oom-ops run prints: will write / skip / hold, notes, held rows
sub _print_summary ($self, $plan, $run_id) {
    my $s    = $plan->summary;
    my $inst = $plan->instance->{db} // $plan->instance->{url};
    $self->_p( 'plan ' . ( $run_id // '(not recorded)' ) . '  (' . $plan->op . " on $inst)" );
    my $row = sub ( $label, $n, $text ) { my $l = sprintf( '  %-12s%-5s%s', $label, $n, $text // '' ); $l =~ s/\s+\z//; $self->_p($l) };
    $row->( 'will write', $s->{will_write}, _bucket_list( $s->{by_group}{will_write} ) );
    $row->( 'skip',       $s->{skip},       _bucket_list( $s->{by_group}{skip} ) );
    $row->( 'hold',       $s->{hold},       _bucket_list( $s->{by_group}{hold} ) );
    if ( @{ $s->{notes} } ) {
        $self->_p('notes:');
        $self->_p("  $_") for @{ $s->{notes} };
    }
    if ( @{ $s->{held} } ) {
        $self->_p('held:');
        my @h = @{ $s->{held} };
        for my $h ( @h[ 0 .. ( @h > 10 ? 9 : $#h ) ] ) {
            $self->_p( "  $h->{bucket}" . ( defined $h->{key} ? " [$h->{key}]" : '' ) . ': ' . ( $h->{reason} // '' ) );
        }
        $self->_p( '  and ' . ( @h - 10 ) . ' more (--json lists them all)' ) if @h > 10;
    }
    return $s;
}

=head2 A step

Every write goes through one private routine: plan the operation, show the
plan, and when nothing is to be written say so (no run folder is made for a
plan that is all holds and skips, so the registry holds no orphans); else
record the run, approve it as the actor when the tool may, apply through
L<Odoo::Ops::Runner>, save C<result.json> and report what was made. The
step it returns is a hash: C<op>, C<run_id>, C<plan>, C<buckets>, C<notes>,
C<held>, C<nothing_to_apply>, and when applied C<applied>, C<ok>, C<created>,
C<written>, C<custom>, C<verified>.

=cut

sub _step ($self, $label, $op, $params, %o) {
    my $class = $self->{reg}->class_for($op);
    my $p     = $class->check_params($params);
    my $ctx   = $self->_ctx;
    my $plan  = eval { $class->new( ctx => $ctx, params => $p )->run } // do { die $self->_fix_for( $@, mailing => $p->{mailing} ) };
    $self->_p("== $label ($op)");
    my $s = $plan->summary;
    my %step = (
        label => $label, op => $op, buckets => $s->{buckets}, notes => $s->{notes}, held => $s->{held},
        will_write => $s->{will_write}, skip => $s->{skip}, hold => $s->{hold}, nothing_to_apply => $s->{nothing_to_apply} ? 1 : 0,
    );
    push @{ $self->{steps} }, \%step;
    if ( $s->{nothing_to_apply} ) {
        $self->_print_summary( $plan, undef );
        $self->_p('   nothing to apply');
        return \%step;
    }
    my $dir  = $ctx->run_dir($op);
    my $path = $plan->save( File::Spec->catfile( $dir, 'plan.json' ) );
    Odoo::Ops::Runs->index_plan( $dir, $plan, now => $ctx->now, ttl => $ctx->plan_ttl, by => $ctx->actor );
    $step{run_id} = basename($dir);
    $step{plan}   = $path;
    $self->_print_summary( $plan, $step{run_id} );

    if ( !$self->_auto ) {
        $step{pending} = 1;
        $step{approve} = "oom-ops approve --conf $self->{conf} --plan $path";
        $step{apply}   = "oom-ops apply   --conf $self->{conf} --plan $path";
        # the command's _finish prints the then: lines once; printing them here too showed them twice
        return \%step;
    }
    Odoo::Ops::Runs->approve_plan( $dir, $plan, by => $ctx->actor, note => $o{note} // "oom-mailshot $label", ttl => $ctx->plan_ttl, now => $ctx->now )
        if $ctx->approval ne 'none';
    my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
    $result->save( File::Spec->catfile( $dir, 'result.json' ) );
    my $h = $result->to_hash;
    @step{qw(applied ok verified not_verified created written unlinked custom journal result)} =
        ( 1, $result->ok ? 1 : 0, @$h{qw(verified not_verified created written unlinked custom journal)}, File::Spec->catfile( $dir, 'result.json' ) );
    my $c = $h->{counts};
    $self->_p( "applied $step{run_id}: done $c->{done}, verified $h->{verified}, not verified $h->{not_verified}"
        . ( $c->{failed} ? ", FAILED $c->{failed}" : '' ) . ( $c->{not_attempted} ? ", not attempted $c->{not_attempted}" : '' ) );
    for my $sect (qw(created written unlinked)) {
        my $m = $h->{$sect} // {};
        $self->_p("   $sect $_: " . join( ' ', @{ $m->{$_} } ) ) for sort keys %$m;
    }
    if ( !$result->ok ) {
        my ( undef, $changes ) = Odoo::Ops::Journal->read( $h->{journal} );
        for my $ch ( grep { $_->{error} } @$changes ) {
            my $msg = ref $ch->{error} ? $ch->{error}{message} : $ch->{error};
            $self->_p( "   FAILED $ch->{bucket} " . ( $ch->{key} // '' ) . ": $msg" );
            push @{ $step{failures} }, $msg;
        }
    }
    return \%step;
}

# the id a created-hash holds for a model, first one
sub _created ($step, $model) { $step->{created} && $step->{created}{$model} ? $step->{created}{$model} : [] }

sub _finish ($self, $command, $res, $status) {
    $res->{command} = $command;
    $res->{ok}      = $status == 0 ? 1 : 0;
    $res->{steps}   = [ map { +{ %$_ } } @{ $self->{steps} } ];
    if ( $self->{json} ) {
        my $fh = $self->{out};
        print {$fh} JSON::PP->new->utf8->canonical->pretty->encode($res);
    }
    else {
        $self->_p( 'then: ' . ( $res->{then}[0] ), map { '      ' . $_ } @{$res->{then}}[ 1 .. $#{ $res->{then} } ] ) if @{ $res->{then} // [] };
    }
    $self->{steps} = [];
    $self->{result} = $res;
    return $status;
}

=head2 result

The object the last command built (the one C<json> prints), for a program
using the module.

=cut

sub result ($self) { $self->{result} }

sub _step_status ($step) { !$step->{applied} ? 0 : $step->{ok} ? 0 : 3 }

# --- audience ---------------------------------------------------------------------------------

=head2 audience(list => $name_or_id, limit => N)

C<mailing.lists> and C<mailing.contacts> for one list: the counts, then a
table of name, email and state (subscribed, opted out, blacklisted).

=cut

sub audience ($self, %a) {
    my $ref = $a{list} // Odoo::Error->throw( kind => 'usage', message => 'audience needs --list', fix => 'oom-mailshot audience --conf C --list <name|id>' );
    my $row = $self->_list_row($ref);
    my $c   = $self->_read( 'mailing.contacts', list => $row->{id}, ( $a{limit} ? ( limit => $a{limit} ) : () ) );
    my @people = map {
        my $x  = $_;
        my ($sub) = grep { $_->{name} eq $row->{name} } @{ $x->{lists} };
        +{ id => $x->{id}, name => $x->{name}, email => $x->{email},
           state => $x->{blacklisted} ? 'blacklisted' : $sub && $sub->{opt_out} ? 'opted out' : 'subscribed' };
    } @{ $c->{rows} };
    my %res = (
        list => { map { $_ => $row->{$_} } qw(id name contacts subscribed opted_out blacklisted reachable mailings) },
        people => \@people, matching => $c->{matching}, shown => $c->{shown},
        then => [ "oom-mailshot prepare --conf $self->{conf} --list " . _q( $row->{name} ) . ' --subject <subject> --body <file.html> [--contacts <file.csv>]' ],
    );
    # A list a mailing already used leads to that mailing's record, not to a second draft (item 8).
    my $used = $row->{mailings} ? $self->_newest_mailing_of($row) : undef;
    if ($used) {
        $res{used_by} = { id => $used->{id}, state => $used->{state}, subject => $used->{subject} };
        $res{then} = [ "oom-mailshot status --conf $self->{conf} --mailing $used->{id}" ];
    }
    $self->_p(
        "list $row->{id}: $row->{name}",
        "  subscriptions $row->{contacts}, subscribed $row->{subscribed}, opted out $row->{opted_out}, blacklisted $row->{blacklisted}, reachable $row->{reachable} (the addresses a send would mail), used by $row->{mailings} mailing(s)",
    );
    $self->_table( [qw(name email state)], [ map { [ @$_{qw(name email state)} ] } @people ] );
    $self->_p("  showing $c->{shown} of $c->{matching}; --limit N shows more") if $c->{matching} > $c->{shown};
    $self->_p("this list is used by mailing $used->{id} ($used->{state}); a new prepare with a subject makes a new draft, not a change to it") if $used;
    return $self->_finish( 'audience', \%res, 0 );
}

# The newest mailing (archived ones too) whose lists include this list, from the
# twenty newest mailings that mailing.status reads; undef when none is among them.
sub _newest_mailing_of ($self, $row) {
    my $rep = $self->_read( 'mailing.status', archived => 1 );
    my ($hit) = sort { $b->{id} <=> $a->{id} } grep { my $m = $_; grep { $_ eq $row->{name} } @{ $m->{lists} } } @{ $rep->{rows} };
    return $hit;
}

sub _q ($s) { $s =~ /^[\w.@-]+\z/ ? $s : q(') . ( $s =~ s/'/'\\''/gr ) . q(') }

sub _list_row ($self, $ref) {
    my $rep = $self->_read( 'mailing.lists', ( $ref =~ /^\d+\z/ ? () : ( name => $ref ) ) );
    my @hit = $ref =~ /^\d+\z/ ? grep { $_->{id} == $ref } @{ $rep->{rows} } : @{ $rep->{rows} };
    my @exact = grep { lc $_->{name} eq lc $ref } @hit;
    @hit = @exact if @exact;
    Odoo::Error->throw( kind => 'usage', message => "no list '$ref'", fix => "oom-ops run mailing.lists --conf $self->{conf} shows the lists" ) if !@hit;
    Odoo::Error->throw( kind => 'usage', message => "'$ref' names " . scalar(@hit) . ' lists (ids ' . join( ', ', map { $_->{id} } @hit ) . ')', fix => 'give the id with --list' ) if @hit > 1;
    return $hit[0];
}

sub _table ($self, $head, $rows) {
    return if $self->{json};
    my @w = map { length } @$head;
    for my $r (@$rows) { for my $i ( 0 .. $#$r ) { my $l = length( $r->[$i] // '' ); $w[$i] = $l if $l > $w[$i] } }
    my $fmt = join( '  ', map { "%-${_}s" } @w[ 0 .. $#w - 1 ] ) . "  %s";
    $self->_p( '  ' . sprintf( $fmt, @$head ) =~ s/\s+\z//r );
    $self->_p( '  ' . sprintf( $fmt, map { $_ // '' } @$_ ) =~ s/\s+\z//r ) for @$rows;
    return;
}

# --- prepare ----------------------------------------------------------------------------------

=head2 prepare(list, contacts, subject, body, from, reply_to, schedule)

C<mailing.subscribe> then C<mailing.create>, each planned and (when the
tool may) approved and applied. Prints the ids made (list, contacts,
mailing) and the reachable audience. A second call with the same subject
and list finds the draft the C<exists> hold names and updates it (C<mailing=ID>),
saying so.

=cut

sub prepare ($self, %a) {
    for my $need (qw(list subject body)) {
        Odoo::Error->throw( kind => 'usage', message => "prepare needs --$need", fix => 'oom-mailshot prepare --help' ) if !defined $a{$need};
    }
    my %ids = ( list => undef, contacts => [], mailing => undef );
    my %res = ( ids => \%ids, then => [] );
    my $status = 0;

    if ( defined $a{contacts} ) {
        my $s = $self->_step( 'contacts', 'mailing.subscribe', { list => $a{list}, rows => $a{contacts} }, note => 'oom-mailshot prepare: contacts' );
        $status = _step_status($s);
        push @{ $ids{contacts} }, @{ _created( $s, 'mailing.contact' ) };
        $ids{list} = _created( $s, 'mailing.list' )->[0];
        $res{held} = $s->{held} if @{ $s->{held} };
        if ( $s->{pending} ) {
            $res{pending} = 1;
            $res{then} = [ $s->{approve}, $s->{apply}, "oom-mailshot prepare ... again once it is applied: the mailing needs the list to exist" ];
            return $self->_finish( 'prepare', \%res, 0 );
        }
        return $self->_finish( 'prepare', \%res, $status ) if $status;
    }

    my %create = ( subject => $a{subject}, lists => $a{list}, body_file => $a{body},
        map { defined $a{$_} ? ( $_ => $a{$_} ) : () } qw(from reply_to schedule) );
    my $s = $self->_step( 'mailing', 'mailing.create', \%create, note => 'oom-mailshot prepare: mailing' );
    if ( !$s->{applied} && !$s->{pending} ) {
        my ($ex) = grep { $_->{bucket} eq 'exists' } @{ $s->{held} };
        if ($ex) {
            my ($id) = $ex->{reason} =~ /mailing (\d+)/;
            $self->_p("   the draft already exists: mailing $id; updating it in place (mailing=$id)");
            $res{existing} = 0 + $id;
            $s = $self->_step( 'mailing (update)', 'mailing.create', { %create, mailing => $id }, note => "oom-mailshot prepare: update of mailing $id" );
            $ids{mailing} = 0 + $id;
            $self->_p("   mailing $id already reads as asked") if $s->{nothing_to_apply};
        }
        else {
            $res{held} = [ @{ $res{held} // [] }, @{ $s->{held} } ];
            $self->_p('   the mailing was not made: see held above');
            return $self->_finish( 'prepare', \%res, 1 );
        }
    }
    $status ||= _step_status($s);
    $ids{mailing} //= _created( $s, 'mailing.mailing' )->[0];
    $ids{mailing} //= $s->{written} && $s->{written}{'mailing.mailing'} ? $s->{written}{'mailing.mailing'}[0] : undef;
    if ( $s->{pending} ) {
        $res{pending} = 1;
        $res{then} = [ $s->{approve}, $s->{apply} ];
        return $self->_finish( 'prepare', \%res, $status );
    }
    return $self->_finish( 'prepare', \%res, $status ) if $status;

    my $row = $self->_list_row( $ids{list} // $a{list} );
    $ids{list} //= $row->{id};
    $res{audience} = { map { $_ => $row->{$_} } qw(contacts subscribed opted_out blacklisted reachable) };
    $self->_p(
        'ids: list ' . $ids{list} . ( @{ $ids{contacts} } ? ', contacts ' . join( ' ', @{ $ids{contacts} } ) : '' ) . ', mailing ' . ( $ids{mailing} // '(none)' ),
        "audience: $row->{reachable} reachable address(es) of $row->{contacts} subscription(s); $row->{opted_out} opted out, $row->{blacklisted} blacklisted",
    );
    my @sent = grep { /^sent before:/ } @{ $s->{notes} // [] };
    if (@sent) {
        $res{sent_before} = \@sent;
        $self->_p(@sent);
    }
    $res{then} = [ "oom-mailshot test --conf $self->{conf} --mailing $ids{mailing} --to <your address>" ] if $ids{mailing};
    return $self->_finish( 'prepare', \%res, 0 );
}

# --- test ---------------------------------------------------------------------------------------

=head2 test(mailing, to)

C<mailing.test>, then the mail itself: from the catcher when the config
names one (C<mailcatcher>), else C<mailing.preview>'s rendering. Says which.

=cut

sub test ($self, %a) {
    my $id = $self->_mailing_id( \%a, 'test' );
    my $row = $self->_mailing_row($id);
    my $s = $self->_step( 'test', 'mailing.test', { mailing => $id, ( defined $a{to} ? ( to => $a{to} ) : () ) }, note => 'oom-mailshot test' );
    my %res = ( mailing => $id, then => [] );
    if ( $s->{pending} ) {
        $res{pending} = 1;
        $res{then} = [ $s->{approve}, $s->{apply} ];
        return $self->_finish( 'test', \%res, 0 );
    }
    my $status = _step_status($s);
    return $self->_finish( 'test', \%res, $status ) if $status || !$s->{applied};

    my ($first) = split /\s*,\s*/, $a{to} // '';
    my $mail = $self->_catcher ? $self->_caught( $row->{subject}, $first ) : undef;
    if ($mail) {
        $res{mail} = { %$mail, source => 'catcher' };
        $self->_p( "the mail, as the catcher at $self->{config}{mailcatcher} holds it (a delivered test, read back):" );
    }
    elsif ( $self->_catcher ) {
        $self->_p("the catcher at $self->{config}{mailcatcher} has no mail for '$row->{subject}' to $first yet; mailing.preview's rendering instead (not the delivered mail):");
    }
    else {
        $self->_p( Odoo::Ops::Config->no_catcher_sentence . '; what follows is what Odoo renders for the first reachable recipient, not a delivered mail (add the key to the config you were given and run test again to see the caught copy):' );
    }
    if ( !$mail ) {
        my $pv = eval { $self->_read( 'mailing.preview', mailing => $id ) };
        if ($pv) {
            $res{mail} = { source => 'preview', subject => $pv->{subject}, from => $pv->{from}, text_head => _head( $pv->{text} ),
                unsubscribe_link => _no_token( $pv->{unsubscribe_url} ) };
            $mail = $res{mail};
        }
        else { $self->_p("   no preview either: $@") ; $res{mail} = { source => 'none' } }
    }
    if ( $mail && $mail->{subject} ) {
        $self->_p( "   subject: $mail->{subject}", '   from:    ' . ( $mail->{from} // '' ), '   text:' );
        $self->_p("     $_") for @{ $mail->{text_head} };
        $self->_p( '   unsubscribe link: ' . ( $mail->{unsubscribe_link} // 'NOT FOUND: the mail carries no way to opt out' ) );
    }
    $res{then} = [ "oom-mailshot send --conf $self->{conf} --mailing $id --now" ];
    return $self->_finish( 'test', \%res, 0 );
}

sub _head ($text) {
    my @l = grep { length } map { s/^\s+|\s+$//gr } split /\n/, $text // '';
    return [ @l[ 0 .. ( $#l > 7 ? 7 : $#l ) ] ];
}

sub _no_token ($url) { defined $url ? $url =~ s/(token=)[^&"\s]+/$1<signed>/gr : undef }

sub _mailing_id ($self, $a, $cmd) {
    my $id = $a->{mailing};
    Odoo::Error->throw( kind => 'usage', message => "$cmd needs --mailing", fix => "oom-mailshot $cmd --help" ) if !defined $id;
    Odoo::Error->throw( kind => 'usage', message => "--mailing must be an id, not '$id'", fix => "oom-ops run mailing.status --conf $self->{conf} lists the mailings" ) if $id !~ /^\d+\z/;
    return 0 + $id;
}

sub _mailing_row ($self, $id, %o) {
    my $rep = eval { $self->_read( 'mailing.status', mailing => $id, %o ) } // do { die $self->_fix_for( $@, mailing => $id ) };
    return $rep->{rows}[0];
}

# --- the catcher ----------------------------------------------------------------------------------

sub _catcher ($self) { $self->{config}->get('mailcatcher') }

sub _http ($self) { $self->{http} //= HTTP::Tiny->new( timeout => 15 ) }

sub _urlenc ($s) { $s =~ s/([^A-Za-z0-9_.~-])/sprintf '%%%02X', ord $1/ger }

# the newest caught message for a subject (and recipient), or undef
sub _caught ($self, $subject, $to) {
    my $base = $self->_catcher =~ s{/+\z}{}r;
    my $q = qq(subject:"$subject") . ( $to ? qq( to:"$to") : '' );
    my $hit;
    for my $try ( 1 .. 8 ) {
        my $r = $self->_http->get( "$base/api/v1/search?query=" . _urlenc($q) );
        if ( $r->{success} ) {
            my $d = eval { JSON::PP::decode_json( $r->{content} ) } // {};
            $hit = ( $d->{messages} // [] )->[0];
            last if $hit;
        }
        $self->{sleep}->(0.5);
    }
    return undef if !$hit;
    my $r = $self->_http->get("$base/api/v1/message/$hit->{ID}");
    return undef if !$r->{success};
    my $m = eval { JSON::PP::decode_json( $r->{content} ) } or return undef;
    my $html = $m->{HTML} // '';
    my ($unsub) = $html =~ m{href="([^"]*confirm_unsubscribe[^"]*)"};
    my ($track) = $html =~ m{src="(https?://[^"]*/mail/track/[^"]+/blank\.gif)"};
    $unsub =~ s/&amp;/&/g if $unsub;
    return {
        id => $hit->{ID}, subject => $m->{Subject}, from => ( ref $m->{From} ? $m->{From}{Address} : $m->{From} ),
        text_head => _head( $m->{Text} ), unsubscribe_link => _no_token($unsub),
        ( $track ? ( tracking_image => 1 ) : () ), _track_url => $track,
    };
}

# --- send -----------------------------------------------------------------------------------------

=head2 send(mailing, now, max, force_untested)

The rule lives here. Refuses C<untested> unless the run registry holds an
applied C<mailing.test> run for this mailing since the mailing was last
written; C<force_untested> overrides and the approval note records that it
did. C<mailing.send> then refuses C<over-max> and the rest by name. The
plan's notes (the audience) are printed before anything is applied.

=cut

sub send ($self, %a) {
    my $id  = $self->_mailing_id( \%a, 'send' );
    my $row = $self->_mailing_row($id);
    my %res = ( mailing => $id, then => [] );
    my $test = $self->_test_run($id);
    my $note;
    if ($test) {
        $res{tested_by} = $test->{id};
        $self->_p("tested by run $test->{id} at $test->{applied}{at}");
        $note = "oom-mailshot send: tested by run $test->{id}";
    }
    elsif ( $a{force_untested} ) {
        $res{tested_by} = undef;
        $res{forced_untested} = 1;
        $self->_p('NOT TESTED: sending anyway because of --force-untested');
        $note = 'oom-mailshot send --force-untested: sent with no applied mailing.test since the mailing was last written';
    }
    else {
        Odoo::Error->throw( kind => 'refused', code => 'untested',
            message => "mailing $id has no applied mailing.test run in this registry since it was last written ($self->{_written})",
            fix => "oom-mailshot test --conf $self->{conf} --mailing $id --to <your address>, then send again; --force-untested overrides" );
    }
    my $s = $self->_step( 'send', 'mailing.send',
        { mailing => $id, ( $a{now} ? ( now => 1 ) : () ), ( defined $a{max} ? ( max => $a{max} ) : () ) }, note => $note );
    if ( $s->{pending} ) {
        $res{pending} = 1;
        $res{then} = [ $s->{approve}, $s->{apply} ];
        return $self->_finish( 'send', \%res, 0 );
    }
    my $status = _step_status($s);
    return $self->_finish( 'send', \%res, $status ) if !$s->{applied};
    my $after = $self->_mailing_row($id);
    $res{status} = $after;
    $self->_p( _counters_line($after) );
    $res{then} = $a{now} && $after->{state} eq 'done'
        ? [ "oom-mailshot status --conf $self->{conf} --mailing $id --traces", "oom-mailshot open-check --conf $self->{conf} --mailing $id --email <a recipient>" ]
        : [ "oom-mailshot watch --conf $self->{conf} --mailing $id --until done" ];
    return $self->_finish( 'send', \%res, $status );
}

# the newest applied, ok test run of this mailing since the mailing was last written
sub _test_run ($self, $id) {
    # write_date is a column of the status read, so the tool needs no scope of its own on the model
    my $written = $self->_mailing_row($id)->{write_date};
    Odoo::Error->throw( kind => 'usage', message => "mailing $id has no write date to compare a test with", fix => "oom-mailshot status --conf $self->{conf} --mailing $id" ) if !defined $written;
    $self->{_written} = $written;
    return $self->{runs}->find( op => 'mailing.test', param => { mailing => $id }, since => $written, state => 'applied', ok => 1 );
}

sub _counters_line ($r) {
    return "mailing $r->{id}: $r->{state}; recipients $r->{recipients}, expected $r->{expected}, sent $r->{sent}, delivered $r->{delivered}, opened $r->{opened}, clicked $r->{clicked}, bounced $r->{bounced}, cancelled $r->{canceled}, failed $r->{failed}";
}

# --- watch ----------------------------------------------------------------------------------------

=head2 watch(mailing, until, timeout, interval)

Polls C<mailing.status> until the state is reached, printing each change of
counters. C<until> is C<done> (the state is done) or C<sent> (some mail has
gone and none is still waiting). Exit 0 when reached, 1 on timeout with the
last status.

=cut

sub watch ($self, %a) {
    my $id = $self->_mailing_id( \%a, 'watch' );
    my $until = $a{until} // 'done';
    Odoo::Error->throw( kind => 'usage', message => "--until must be done or sent, not '$until'", fix => 'oom-mailshot watch --help' ) if $until !~ /^(?:done|sent)\z/;
    my ( $timeout, $every ) = ( $a{timeout} // 300, $a{interval} // 3 );
    my $t0 = $self->{clock}->();
    my ( $last_key, $row, $reached ) = ('');
    while (1) {
        $row = $self->_mailing_row($id);
        my $key = join '|', map { $row->{$_} // '' } qw(state expected scheduled sent delivered opened clicked bounced canceled failed);
        $self->_p( sprintf '[+%ds] %s', $self->{clock}->() - $t0, _counters_line($row) ) if $key ne $last_key;
        $last_key = $key;
        $reached = $until eq 'done' ? $row->{state} eq 'done' : ( $row->{sent} > 0 && !$row->{scheduled} );
        last if $reached || $self->{clock}->() - $t0 >= $timeout;
        $self->{sleep}->($every);
    }
    my %res = ( mailing => $id, until => $until, reached => $reached ? 1 : 0, status => $row, then => [] );
    if ($reached) {
        $self->_p("reached: $until");
        $res{then} = ["oom-mailshot status --conf $self->{conf} --mailing $id --traces"];
        return $self->_finish( 'watch', \%res, 0 );
    }
    # a schedule that lies ahead is not a stuck queue: say so instead of pointing at mailing.process
    my $now_odoo = Odoo::Ops::iso_time( $self->{clock}->() );
    $now_odoo =~ s/T/ /;
    $now_odoo =~ s/Z\z//;
    my $ahead = $row->{state} eq q(in_queue) && $row->{schedule_date} && $row->{schedule_date} gt $now_odoo;
    $self->_p( "timed out after ${timeout}s, still $row->{state}"
        . ( $ahead ? ": scheduled for $row->{schedule_date} (UTC); wait, or oom-ops run mailing.cancel puts it back to draft"
          : $row->{state} eq 'in_queue' ? ': Odoo\'s queue has not taken it; oom-ops run mailing.process pushes it from here' : '' ) );
    $res{then} = $ahead ? ["oom-ops run mailing.cancel --conf $self->{conf} --set mailing=$id"]
        : $row->{state} eq 'in_queue' ? ["oom-ops run mailing.process --conf $self->{conf} --set mailing=$id"] : [];
    return $self->_finish( 'watch', \%res, 1 );
}

# --- status ---------------------------------------------------------------------------------------

=head2 status(mailing, traces, queue)

C<mailing.status> as a table; C<traces> adds one line per recipient and
C<queue> the mail still waiting in Odoo's mail queue.

=cut

sub status ($self, %a) {
    my $id = $self->_mailing_id( \%a, 'status' );
    my $r = $self->_mailing_row( $id, ( $a{traces} ? ( traces => 1 ) : () ), ( $a{queue} ? ( queue => 1 ) : () ) );
    my %res = ( mailing => $r, then => [] );
    $self->_p( _counters_line($r), "  subject: $r->{subject}", '  lists: ' . join( ', ', @{ $r->{lists} } ) );
    $self->_p( "  scheduled for $r->{schedule_date}" ) if $r->{schedule_date};
    $self->_p( "  sent on $r->{sent_date}" ) if $r->{sent_date};
    if ( $a{traces} ) {
        $self->_table( [qw(trace email status sent opened clicked)],
            [ map { [ $_->{id}, $_->{email}, $_->{status} . ( $_->{failure_type} ? " ($_->{failure_type})" : '' ), $_->{sent} // '-', $_->{opened} // '-', $_->{clicked} // '-' ] } @{ $r->{traces} } ] );
        $self->_p( '  ' . $r->{traces_note} ) if $r->{traces_note};
    }
    if ( $a{queue} ) {
        $self->_p( @{ $r->{queue} } ? ( '  mail queue: ' . join( '; ', map { "$_->{state} $_->{count}" . ( $_->{failure_reason} ? " ($_->{failure_reason})" : '' ) } @{ $r->{queue} } ) ) : '  mail queue: empty' );
    }
    if    ( $r->{state} eq 'draft' )    { $res{then} = [ "oom-mailshot test --conf $self->{conf} --mailing $id --to <your address>" ] }
    elsif ( $r->{state} eq 'in_queue' ) { $res{then} = [ "oom-mailshot watch --conf $self->{conf} --mailing $id --until done" ] }
    elsif ( !$a{traces} )               { $res{then} = [ "oom-mailshot status --conf $self->{conf} --mailing $id --traces" ] }
    return $self->_finish( 'status', \%res, 0 );
}

# --- open-check -----------------------------------------------------------------------------------

=head2 open_check(mailing, email)

Finds the recipient's caught mail, fetches its tracking image through the
instance (the config's C<url> and C<ssl_ca_file>) and reads the status back,
so a tester sees C<opened> move without reading the HTML by hand. Needs the
config's C<mailcatcher>.

=cut

sub open_check ($self, %a) {
    my $id = $self->_mailing_id( \%a, 'open-check' );
    my $email = $a{email} // Odoo::Error->throw( kind => 'usage', message => 'open-check needs --email', fix => 'oom-mailshot open-check --help' );
    Odoo::Error->throw( kind => 'config', message => 'open-check reads the tracking image out of the delivered mail, and the config names no mail catcher',
        fix => 'add mailcatcher = http://127.0.0.1:8025 to the ops config (a development catcher behind the instance\'s outgoing mail)' ) if !$self->_catcher;
    my $before = $self->_mailing_row($id);
    my $mail = $self->_caught( $before->{subject}, $email )
        // Odoo::Error->throw( kind => 'refused', code => 'no-mail',
            message => "the catcher holds no mail for '$before->{subject}' to $email",
            fix => "oom-mailshot status --conf $self->{conf} --mailing $id --traces shows who was mailed; a recipient who was opted out or blacklisted has no mail" );
    my $track = $mail->{_track_url}
        // Odoo::Error->throw( kind => 'refused', code => 'no-tracking-image', message => "the mail to $email carries no tracking image",
            fix => 'a test mail has none; open-check is for a recipient of a send' );
    ( my $path = $track ) =~ s{^https?://[^/]+}{};
    $path =~ s/&amp;/&/g;
    my $cfg = $self->{config};
    ( my $base = $cfg->get('url') ) =~ s{/+\z}{};
    my $http = $self->{instance_http} // HTTP::Tiny->new( timeout => 30, max_redirect => 0,
        verify_SSL => ( $cfg->get('ssl_verify') // 1 ) ? 1 : 0,
        ( $cfg->get('ssl_ca_file') ? ( SSL_options => { SSL_ca_file => $cfg->get('ssl_ca_file') } ) : () ) );
    my $r = $http->get( $base . $path );
    $self->_p("fetched the tracking image of the mail to $email through $base: HTTP $r->{status}");
    my $after = $self->_mailing_row( $id, traces => 1 );
    my ($tr) = grep { lc( $_->{email} // '' ) eq lc $email } @{ $after->{traces} };
    $self->_p( "opened: $before->{opened} -> $after->{opened}", ( $tr ? "that recipient's trace: $tr->{status}" . ( $tr->{opened} ? ", opened $tr->{opened}" : '' ) : () ) );
    my %res = ( mailing => $id, email => $email, http_status => $r->{status}, opened_before => $before->{opened}, opened_after => $after->{opened},
        trace => $tr, then => [] );
    my $ok = $r->{status} == 200 && $after->{opened} > $before->{opened} ? 0 : 1;
    $self->_p('the counter did not move (an address that was already counted as opened does not count twice)') if $ok;
    return $self->_finish( 'open-check', \%res, $ok );
}

# --- cleanup --------------------------------------------------------------------------------------

=head2 cleanup(stamp, keep_sent)

Removes what a stamp made: drafts (C<mailing.delete>), blacklist rows
(C<mailing.blacklisted> finds them, with or without a contact, and
C<mailing.blacklist> remove takes them off), the lists and contacts a
C<mailing.subscribe> run of this registry made (C<revert> of the run),
and then whatever still carries the stamp that no run of this registry
made, deleted outright by C<mailing.delete> (contacts by address, lists by
id; a list a mailing still names is held and stays, and the report says
so). The report names what was deleted outright. A sent mailing is archived (C<mailing.archive>), or
left live with C<keep_sent>; it is the record of what went out, and the
report says what stayed and why. Needs a tool that may approve (C<--yes> or
C<approval = self>), since it applies several plans.

=cut

sub cleanup ($self, %a) {
    my $stamp = $a{stamp} // Odoo::Error->throw( kind => 'usage', message => 'cleanup needs --stamp', fix => 'oom-mailshot cleanup --help' );
    Odoo::Error->throw( kind => 'usage', message => "a stamp of fewer than 4 characters would match too much ('$stamp')", fix => 'use the token the stamped records carry' ) if length $stamp < 4;
    Odoo::Error->throw( kind => 'refused', code => 'needs-approval',
        message => 'cleanup applies several plans in one call and the tool is not allowed to approve them',
        fix => 'pass --yes, or put approval = self in the ops config' ) if !$self->_auto;
    my ( @removed, @kept, $failed );
    my $do = sub ( $what, $op, $params ) {
        my $s = $self->_step( $what, $op, $params, note => "oom-mailshot cleanup --stamp $stamp: $what" );
        if ( $s->{applied} && !$s->{ok} ) { $failed = 1; push @kept, { what => $what, why => 'the apply failed: ' . join( '; ', @{ $s->{failures} // [] } ) }; return }
        push @removed, $what if $s->{applied};
        push @kept, { what => $what, why => join '; ', map { "$_->{bucket}: $_->{reason}" } @{ $s->{held} } } if @{ $s->{held} };
        return $s;
    };

    my $ms = $self->_read( 'mailing.status', subject => $stamp, archived => 1 );
    for my $m ( grep { index( lc $_->{subject}, lc $stamp ) >= 0 } @{ $ms->{rows} } ) {
        my $what = "mailing $m->{id} ($m->{subject})";
        if ( $m->{state} eq 'draft' ) { $do->( "delete $what", 'mailing.delete', { mailing => $m->{id} } ) }
        elsif ( $m->{state} eq 'in_queue' ) {
            $do->( "cancel $what", 'mailing.cancel', { mailing => $m->{id} } );
            $do->( "delete $what", 'mailing.delete', { mailing => $m->{id} } );
        }
        elsif ( $a{keep_sent} ) { push @kept, { what => $what, why => "$m->{state}: the record of what went out, kept live (--keep-sent)" } }
        elsif ( !$m->{active} ) { push @kept, { what => $what, why => "$m->{state}: the record of what went out, already archived; its traces are kept" } }
        elsif ( $m->{state} eq 'done' ) {
            $do->( "archive $what", 'mailing.archive', { mailing => $m->{id} } );
            push @kept, { what => $what, why => 'done: the record of what went out, archived and kept with its traces' };
        }
        else { push @kept, { what => $what, why => "$m->{state}: Odoo is still sending it; cleanup again when it is done" } }
    }

    # the blacklist is read as itself, so a stamped row with no contact is found too
    my $bl = $self->_read( 'mailing.blacklisted', contains => $stamp, limit => 5000 );
    for my $b ( @{ $bl->{rows} } ) {
        $do->( "unblacklist $b->{email}", 'mailing.blacklist', { email => $b->{email}, mode => 'remove' } );
    }

    # the lists and contacts a subscribe run of this registry made, newest first
    for my $r ( $self->{runs}->list( op => 'mailing.subscribe', state => 'applied' ) ) {
        next if index( lc( $r->{params}{list} // '' ), lc $stamp ) < 0;
        my $journal = File::Spec->catfile( $self->{runs}->dir, $r->{id}, 'journal.jsonl' );
        next if !-e $journal;
        my $ctx  = $self->_ctx;
        my $plan = $ctx->guard->with_scope( {}, 'revert', sub { Odoo::Ops::Runner->revert_plan( $ctx, $journal ) } );
        my $what = "revert $r->{id}";
        $self->_p("== $what (mailing.subscribe)");
        my $s = $plan->summary;
        my %step = ( label => $what, op => 'revert', buckets => $s->{buckets}, held => $s->{held} );
        if ( $s->{nothing_to_apply} ) {
            $self->_print_summary( $plan, undef );
            push @kept, { what => $what, why => join '; ', map { "$_->{bucket}: $_->{reason}" } @{ $s->{held} } };
            push @{ $self->{steps} }, \%step;
            next;
        }
        my $dir = $ctx->run_dir('revert');
        $self->_print_summary( $plan, basename($dir) );
        $plan->save( File::Spec->catfile( $dir, 'plan.json' ) );
        Odoo::Ops::Runs->index_plan( $dir, $plan, now => $ctx->now, ttl => $ctx->plan_ttl, by => $ctx->actor, reverts => $r->{id} );
        Odoo::Ops::Runs->approve_plan( $dir, $plan, by => $ctx->actor, note => "oom-mailshot cleanup --stamp $stamp: $what", ttl => $ctx->plan_ttl, now => $ctx->now )
            if $ctx->approval ne 'none';
        my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $dir );
        $result->save( File::Spec->catfile( $dir, 'result.json' ) );
        @step{qw(run_id applied ok)} = ( basename($dir), 1, $result->ok ? 1 : 0 );
        push @{ $self->{steps} }, \%step;
        # the same counts a delete prints, so a revert is not the one write of a cleanup without a verified count
        my $h = $result->to_hash;
        my $undone = join ', ', map { "$_ $h->{by_bucket}{$_}{done}" } grep { $h->{by_bucket}{$_}{done} } sort keys %{ $h->{by_bucket} // {} };
        @step{qw(verified not_verified)} = @$h{qw(verified not_verified)};
        $self->_p( "applied $step{run_id}: " . ( $result->ok ? 'ok' : 'FAILED' ) . ", undone $h->{counts}{done}, verified $h->{verified}, not verified $h->{not_verified}"
            . ( length $undone ? " ($undone)" : '' )
            . ( $h->{counts}{failed} ? ", FAILED $h->{counts}{failed}" : '' ) . ( $h->{counts}{not_attempted} ? ", not attempted $h->{counts}{not_attempted}" : '' ) );
        if ( $result->ok ) { push @removed, $what } else { $failed = 1; push @kept, { what => $what, why => 'the revert failed' } }
        push @kept, { what => $what, why => join '; ', map { "$_->{bucket}: $_->{reason}" } @{ $s->{held} } } if @{ $s->{held} };
    }

    # whatever still carries the stamp and no run of this registry made it is deleted outright, by what it
    # is called: its address or its name. A list a mailing still names is held by mailing.delete (in-use)
    # and stays, with the hold as the reason.
    my $own_c = $self->_read( 'mailing.contacts', email => $stamp, limit => 5000 );
    if ( @{ $own_c->{rows} } ) {
        my @addr = map { $_->{email} } grep { length $_->{email} } @{ $own_c->{rows} };
        my @ids = map { $_->{id} } grep { !length $_->{email} } @{ $own_c->{rows} };
        $do->( 'delete ' . join( ', ', map { "contact $_" } @addr ) . ' outright (no mailing.subscribe run of this registry made them)', 'mailing.delete', { email => join( ',', @addr ) } ) if @addr;
        $do->( 'delete contact ' . join( ', ', @ids ) . ' outright', 'mailing.delete', { contact => join( ',', @ids ) } ) if @ids;
    }
    my $own_l = $self->_read( 'mailing.lists', name => $stamp, archived => 1 );
    for my $l ( @{ $own_l->{rows} } ) {
        $do->( "delete list $l->{id} ($l->{name}) outright (no mailing.subscribe run of this registry made it)", 'mailing.delete', { list => $l->{id} } );
    }
    my $left_l = $self->_read( 'mailing.lists', name => $stamp, archived => 1 );
    push @kept, { what => "list $_->{id} ($_->{name})", why => 'still there: deleting it was held (mailing.delete says why above)' } for @{ $left_l->{rows} };
    my $left_c = $self->_read( 'mailing.contacts', email => $stamp );
    push @kept, { what => "contact $_->{id} ($_->{email})", why => 'still there: deleting it was held (mailing.delete says why above)' } for @{ $left_c->{rows} };

    $self->_p( 'removed:', ( @removed ? map { "  $_" } @removed : '  nothing' ) );
    $self->_p( 'stayed:',  ( @kept ? map { "  $_->{what}: $_->{why}" } @kept : '  nothing' ) );
    return $self->_finish( 'cleanup', { stamp => $stamp, removed => \@removed, stayed => \@kept, then => [] }, $failed ? 3 : 0 );
}

1;

__END__

=head1 SEE ALSO

L<oom-mailshot>, L<Odoo::Ops::Mailing::Create>, L<Odoo::Ops::Mailing::Send>,
L<Odoo::Ops::Runs>, F<docs/use-cases/mailshot.md>.

=cut
