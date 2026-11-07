package Odoo::Test::Ops::PostNote;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use parent 'Odoo::Ops::Operation';

# A message_post on a record as a plain call change, the way an operation of a profile pack posts a note
# (ODOO_OPS_NAMESPACES=Odoo::Test::Ops). note = 1 posts a logged note (subtype mail.mt_note), 0 a comment
# people are mailed (mail.mt_comment).

sub op_name ($class) { 'test.postnote' }
sub summary ($class) { 'Post a note or a comment on a record with message_post, for tests' }
sub pack    ($class) { undef }
sub params  ($class) {
    {   model => { type => 'str',  required => 1, help => 'the physical model of the record' },
        id    => { type => 'int',  required => 1, help => 'the record' },
        body  => { type => 'str',  default => 'a note', help => 'the HTML body' },
        note  => { type => 'bool', default => 1, help => 'a logged note (true) or a comment (false)' },
    };
}
sub read_scope  ($class) { {} }
sub write_scope ($class) { { 'x.y' => ['z'] } }
sub writes      ($class) { 1 }
sub buckets ($class) { [ { name => 'post', meaning => 'the message_post call' } ] }
sub holds   ($class) { [] }

sub scope_for ($self, $phase) {
    return {} if $phase ne 'apply';
    return { $self->param('model') => [ 'message_post', 'read' ] };
}

sub plan ($self) {
    my $plan = $self->new_plan( input_count => 1 );
    $plan->add( bucket => 'post', action => 'call', model => $self->param('model'), id => $self->param('id'),
        ids => [ $self->param('id') ], method => 'message_post', key => 'post:' . $self->param('id'),
        kwargs => { body => $self->param('body'), message_type => 'comment',
            subtype_xmlid => ( $self->param('note') ? 'mail.mt_note' : 'mail.mt_comment' ) } );
    return $plan;
}

1;
