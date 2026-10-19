use strict;
use warnings;
use feature qw(signatures);
no warnings 'experimental::signatures';
use Test::More;
use File::Temp qw(tempdir);
use lib 't/lib';

use Odoo::Test::FakeOdoo;
use Odoo::Ops;
use Odoo::Ops::Config;
use Odoo::Ops::Context;
use Odoo::Ops::Registry;
use Odoo::Ops::Source;

my $tmp = tempdir( CLEANUP => 1 );
sub caught :prototype(&) ($code) { my $r = eval { $code->(); 1 }; return $r ? undef : "$@" }
sub spew ($path, $text) { open my $fh, '>', $path or die $!; print {$fh} $text; close $fh }

my $c = sub { { type => 'char', store => 1 } };
my %fields = (
    'res.partner' => {
        id => { type => 'integer', store => 1, readonly => 1 },
        name => { %{ $c->() }, required => 1 }, ref => $c->(), email => $c->(),
        country_id  => { type => 'many2one', relation => 'res.country', store => 1 },
        parent_id   => { type => 'many2one', relation => 'res.partner', store => 1 },
        category_id => { type => 'many2many', relation => 'res.partner.category', store => 1 },
        user_id     => { type => 'many2one', relation => 'res.users', store => 1, required => 1 },
        # required, and Odoo fills it: a default (default_get) means the load need not
        state       => { type => 'selection', store => 1, required => 1, default => 'draft', selection => [ [ draft => 'Draft' ] ] },
        company_id  => { type => 'many2one', relation => 'res.company', store => 1, required => 1, default => 1 },
        child_ids   => { type => 'one2many', relation => 'res.partner', store => 1 },
        is_company  => { type => 'boolean', store => 1 },
        credit_limit => { type => 'float', store => 1, digits => [ 16, 2 ] },
        comment     => { type => 'html', store => 1 },
        type        => { type => 'selection', store => 1, selection => [ [ contact => 'Contact' ], [ invoice => 'Invoice Address' ] ] },
        date        => { type => 'date', store => 1 },
        display_name => { type => 'char', store => 0, readonly => 1 },
        create_date => { type => 'datetime', store => 1, readonly => 1 },
        complete_name => { type => 'char', store => 1, readonly => 1 },
        barcode_computed => { type => 'char', store => 0 },
    },
    'res.country'          => { code => $c->(), name => $c->() },
    'res.partner.category' => { name => $c->() },
    'res.users'            => { login => $c->() },
    'crm.lead' => { name => { %{ $c->() }, required => 1 }, email_from => $c->(), country_id => { type => 'many2one', relation => 'res.country', store => 1 },
        internal_only => $c->(), tag_ids => { type => 'many2many', relation => 'crm.tag', store => 1 } },
    'crm.tag' => { name => $c->() },
);

my $fake = Odoo::Test::FakeOdoo->new( fields => \%fields, records => {} );
my $ctx  = Odoo::Ops::Context->new(
    config => Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'tester', runs_dir => "$tmp/runs" ),
    credential => { login => 'tester', api_key => 'k' }, transport => $fake, retries => [0] );
sub skeleton (%p) { Odoo::Ops::Registry->new->class_for('core.skeleton')->new( ctx => $ctx, params => \%p )->run->{mapping} }

my $reg = Odoo::Ops::Registry->new;
ok( !$reg->class_for('core.skeleton')->writes, 'core.skeleton is a read operation' );

my $m = skeleton( model => 'res.partner' );
like( $m, qr/^source: res\.partner-import /m, 'a source name' );
like( $m, qr/^target: res\.partner$/m, 'the target is the model' );
like( $m, qr/^fields:$/m, 'a fields section' );
like( $m, qr/^  # name  char \(portable text\)  REQUIRED\n  # name: \{ from: SOURCE_COLUMN \}$/m, 'a required char field: type, portable type, marked' );
like( $m, qr/^  # country_id  many2one -> res\.country  \(a value names a record by name; core\.import lookup: \{"country_id":"name"\}\)$/m,
    'a many2one: comodel and the lookup the import would need' );
like( $m, qr/^  # country_id  many2one -> res\.country .*\n  # country_id: \{ from: SOURCE_COLUMN \}$/m, 'and its entry' );
like( $m, qr/^  # category_id  many2many -> res\.partner\.category/m, 'a many2many names its comodel' );
like( $m, qr/^  # user_id  many2one -> res\.users .*REQUIRED$/m, 'a required relation is marked' );
like( $m, qr/^  # type  selection \(portable enum\)  values: contact \| invoice$/m, 'selection values are listed' );
like( $m, qr/^  # state  selection \(portable enum\)  values: draft$/m, 'a required field Odoo gives a default is not marked REQUIRED' );
like( $m, qr/^  # company_id  many2one -> res\.company [^\n]*\)$/m, 'nor a required relation with a default' );
like( $m, qr/^  # credit_limit  float \(portable decimal\)$/m, 'a float shows the portable type' );
like( $m, qr/^  # comment  html$/m, 'a type with no portable reading shows only the Odoo type' );
unlike( $m, qr/^  # (id|display_name|create_date|complete_name|barcode_computed|child_ids)\b/m, 'id, magic, read-only, unstored and one2many fields are not offered' );
like( $m, qr/not listed \(load res\.partner with its own import\): child_ids/, 'the one2many names are listed at the foot' );
my @names = $m =~ /^  # (\w+)  /mg;
is_deeply( [ @names[ 0, 1 ] ], [ 'name', 'user_id' ], 'required fields come first' );
is_deeply( [ @names[ 2 .. $#names ] ], [ sort @names[ 2 .. $#names ] ], 'then the rest by name' );

# the commented entries are in the mapping's shape: uncomment two and Source loads it
my $live = $m =~ s/^  # (name|ref): /  $1: /gmr =~ s/SOURCE_COLUMN/NAME/gr;
spew( "$tmp/p.yaml", $live );
spew( "$tmp/input.csv", "ID,NAME\n1,Acme\n" );
my $src = Odoo::Ops::Source->load("$tmp/p.yaml");
is_deeply( [ $src->fields ], [ 'name', 'ref' ], 'uncommented entries are fields of a loadable mapping' );
is( $src->rows->[0]{values}{name}, 'Acme', 'and map a row' );

# a pack: logical names, only the pack's fields
$m = skeleton( model => 'lead', pack => 'crm' );
like( $m, qr/^target: lead$/m, 'with a pack the target is the logical model' );
like( $m, qr/^  # title  char \(portable text\)  REQUIRED\n  # title: \{ from: SOURCE_COLUMN \}$/m, 'physical name becomes the logical one' );
like( $m, qr/^  # email  char/m, 'email_from is email' );
like( $m, qr/^  # country  many2one -> res\.country  \(a value names a record of it\)$/m, 'a relation under its logical name' );
unlike( $m, qr/internal_only/, 'a field the pack does not map is not offered' );
unlike( $m, qr/lookup: /, 'no core.import lookup hint under a pack' );
is( skeleton( model => 'crm.lead', pack => 'crm' ), $m, 'the pack accepts the physical model name too' );

like( caught { skeleton( model => 'Lead Page' ) }, qr/must be a model name/, 'a name of the wrong shape is refused' );
like( caught { skeleton( model => 'lead' ) }, qr/unknown model lead/, 'a name without a dot and without a pack is a model: Odoo says whether the server has it' );
like( caught { skeleton( model => 'nope', pack => 'crm' ) }, qr/pack 'crm' has no model 'nope' \(its models: /, 'an unknown logical model names the pack' );
$fake->no_such_model('no.such');
like( caught { skeleton( model => 'no.such' ) }, qr/no model 'no\.such' on this server/, 'a model the server does not have is named' );

# out=: the mapping as a file (0600), a reprint is refused/exists, overwrite=1 replaces it
{
    my $path = "$tmp/written.mapping.yaml";
    my $r = Odoo::Ops::Registry->new->class_for('core.skeleton')->new( ctx => $ctx, params => { model => 'res.partner', out => $path, overwrite => 0 } )->run;
    is( $r->{out}, $path, 'out= names the file written' );
    ok( !exists $r->{mapping}, '... and the report does not repeat the text' );
    is( sprintf( '%04o', ( stat $path )[2] & 07777 ), '0600', 'the file is mode 0600' );
    open my $fh, '<', $path or die $!;
    my $text = do { local $/; <$fh> };
    close $fh;
    is( $text, skeleton( model => 'res.partner' ), 'it holds the same text the report gives without out=' );
    is( $r->{bytes}, length $text, 'bytes says how much' );
    my $e = eval { Odoo::Ops::Registry->new->class_for('core.skeleton')->new( ctx => $ctx, params => { model => 'res.partner', out => $path, overwrite => 0 } )->run; 1 } ? undef : $@;
    ok( $e && $e->is_refused && $e->code eq 'exists', 'a reprint is refused/exists' );
    like( $e->message, qr/cannot write \Q$path\E: it exists; overwrite=1 replaces it/, '... naming the path' );
    is( $e->fix, 'pass --set overwrite=1', '... with the fix' );
    spew( $path, "old\n" );
    Odoo::Ops::Registry->new->class_for('core.skeleton')->new( ctx => $ctx, params => { model => 'res.partner', out => $path, overwrite => 1 } )->run;
    like( do { open my $h, '<', $path or die; local $/; <$h> }, qr/^target: res\.partner$/m, 'overwrite=1 replaces it' );
}

done_testing;
