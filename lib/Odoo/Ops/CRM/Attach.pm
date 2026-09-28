package Odoo::Ops::CRM::Attach;

use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';

use File::Basename qw(basename);
use MIME::Base64 qw(encode_base64);

use Odoo::Error;
use Odoo::Ops::CRM::Select;

use parent 'Odoo::Ops::Operation';

=head1 NAME

Odoo::Ops::CRM::Attach - attach files (card photos, documents) to one lead

=head1 DESCRIPTION

C<crm.attach>: plans one attachment per file on exactly one selected
lead - a selector matching none or several is refused. A file already
attached to that lead under the same name is C<unchanged>, so re-runs
add nothing. The read-back checks name and owner, not the content.

=cut

my %MIME = ( jpg => 'image/jpeg', jpeg => 'image/jpeg', png => 'image/png', pdf => 'application/pdf',
    webp => 'image/webp', heic => 'image/heic', gif => 'image/gif' );

sub op_name ($class) { 'crm.attach' }
sub summary ($class) { 'Attach files to one selected lead' }
sub pack    ($class) { 'crm' }
sub params ($class) {
    +{  Odoo::Ops::CRM::Select->params,
        files => { type => 'list', required => 1, help => 'comma list of file paths' },
    };
}
sub read_scope  ($class) { { lead => ['search_read'], tag => ['search_read'], 'ir.attachment' => ['search_read'] } }
sub write_scope ($class) { { 'ir.attachment' => ['create'] } }

sub plan ($self) {
    my $p     = $self->profile;
    my $model = $p->model_name('lead');
    my $leads = $self->model('lead')->search_read( Odoo::Ops::CRM::Select->domain_for($self), ['id'] );
    Odoo::Error->throw( kind => 'usage', message => 'crm.attach needs exactly one lead; the selector matches ' . scalar(@$leads) )
        if @$leads != 1;
    my $id    = $leads->[0]{id};
    my @files = @{ $self->param('files') };
    my %have  = map { $_->{name} => 1 } @{ $self->model('ir.attachment')->search_read(
        [ [ 'res_model', '=', $model ], [ 'res_id', '=', $id ] ], ['name'] ) };

    my $plan = $self->new_plan( input_count => scalar @files );
    for my $f (@files) {
        my $name = basename($f);
        if ( $have{$name} ) {
            $plan->add( bucket => 'unchanged', action => 'skip', key => $name, id => $id );
            next;
        }
        open my $fh, '<:raw', $f or Odoo::Error->throw( kind => 'config', message => "cannot read $f: $!" );
        my $bytes = do { local $/; <$fh> };
        close $fh;
        my ($ext) = lc($name) =~ /\.(\w+)\z/;
        $plan->add(
            bucket => 'attach', action => 'create', model => 'ir.attachment', key => $name,
            vals   => { name => $name, datas => encode_base64( $bytes, '' ), res_model => $model, res_id => $id,
                ( $ext && $MIME{$ext} ? ( mimetype => $MIME{$ext} ) : () ) },
            readback => [qw(name res_model res_id)],
        );
    }
    return $plan;
}

1;
