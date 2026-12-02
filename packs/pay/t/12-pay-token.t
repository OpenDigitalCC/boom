use strict;
use warnings;
use feature qw(signatures);

use Test::More;
use Cwd ();
use File::Find ();
use File::Temp qw(tempdir);
use JSON::PP ();
use lib 't/lib', 'packs/pay/t/lib';

BEGIN { $ENV{ODOO_OOM_PACK_DIRS} = Cwd::abs_path('packs') // 'packs' }

use Odoo::Test::PayFixture;
use Odoo::Ops::Config;
use Odoo::Ops::Service;
use Odoo::Ops::Trail;

# pay-54: the basket path's access token is a secret. pay.payable declares it in secret_fields, so the caller's answer carries it and no
# file a run writes does: not report.json, not the audit log, not any other file under the runs directory or beside it. The search reads
# every file the run wrote, as the key-only test of docs/OPS.md does. Run from the repository root: ./scripts/run-tests.sh --pack pay

{
    package T::PayTokenFake;
    our $FAKE;
    sub context_args { return ( credential => { login => 'alice@x.example', api_key => $Odoo::Test::PayFixture::KEY{'alice@x.example'} }, transport => $FAKE, retries => [0],
        service_args => { transport => $FAKE, retries => [0] } ) }
    $INC{'T/PayTokenFake.pm'} = 1;
}
$ENV{OOM_OPS_TEST_TRANSPORT} = 'T::PayTokenFake';

my $tmp = tempdir( CLEANUP => 1 );
sub spew ( $path, $text ) { open my $fh, '>', $path or die "$path: $!"; print {$fh} $text; close $fh; chmod 0600, $path; $path }
sub slurp ($path) { open my $fh, '<:raw', $path or die "$path: $!"; local $/; my $t = <$fh>; close $fh; $t }
spew( "$tmp/svc.key", "$Odoo::Test::PayFixture::KEY{paysvc}\n" );
my $svc_conf = spew( "$tmp/svc.conf", "url = https://odoo.example\ndb = d\nlogin = paysvc\napi_key_file = $tmp/svc.key\n" );
spew( "$tmp/key", "k\n" );

sub files_under (@dirs) {
    my @f;
    File::Find::find( { no_chdir => 1, wanted => sub { push @f, $File::Find::name if -f } }, grep { -d } @dirs );
    return sort @f;
}

for my $reads ( 1, 0 ) {
    my $dir = "$tmp/r$reads";
    mkdir $dir;
    mkdir "$dir/runs";
    spew( "$dir/audit.jsonl", '' );
    $T::PayTokenFake::FAKE = Odoo::Test::PayFixture->world();
    Odoo::Ops::Trail->reset;
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'alice@x.example', api_key_file => "$tmp/key", runs_dir => "$dir/runs",
        allow_writes => 1, approval => 'none', pack_dirs => 'packs', audit_log => "$dir/audit.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0,
        act_as_conf => $svc_conf, record_reads => $reads );
    my $svc = Odoo::Ops::Service->new( config => $cfg );
    my $res = $svc->execute( { op => 'pay.payable', phase => 'run', params => {} } );
    is( $res->{kind}, 'report', "record_reads = $reads: pay.payable on the basket path answers a report" );
    is( $res->{report}{access_token}, 'TOK-ALICE-NINE', '... and the caller\'s answer carries the token' );
    is( $res->{report}{order}, 'S00009', '... of the order it names' );
    ok( !exists $res->{report}{access_token} || length $res->{report}{access_token}, '... which is not empty' );
    my @files = files_under($dir);
    ok( scalar( grep { /report\.json\z/ } @files ) == $reads, $reads ? '... the run leaves its report.json' : '... a run with record_reads = 0 leaves no report.json' );
    my @hits = grep { slurp($_) =~ /TOK-ALICE-NINE/ } @files;
    is_deeply( \@hits, [], '... and the token is in no file the run wrote (report.json, audit log, run folder)' );
    if ($reads) {
        my ($rep) = grep { /report\.json\z/ } @files;
        my $kept = JSON::PP->new->decode( slurp($rep) );
        is( $kept->{order}, 'S00009', '... the kept report holds the rest of the answer' );
        ok( !exists $kept->{access_token}, '... without the secret field' );
    }
    my @all = grep { slurp($_) =~ /TOK-ALICE-NINE/ } files_under( $dir, $tmp );
    is_deeply( \@all, [], '... nor anywhere under the test directory' );
}

# the named path adds nothing and the secret list does not touch other operations
{
    $T::PayTokenFake::FAKE = Odoo::Test::PayFixture->world();
    Odoo::Ops::Trail->reset;
    my $dir = "$tmp/named";
    mkdir $dir;
    mkdir "$dir/runs";
    spew( "$dir/audit.jsonl", '' );
    my $cfg = Odoo::Ops::Config->new( url => 'https://odoo.example', db => 'd', login => 'alice@x.example', api_key_file => "$tmp/key", runs_dir => "$dir/runs",
        allow_writes => 1, approval => 'none', pack_dirs => 'packs', audit_log => "$dir/audit.jsonl", audit_level => 'transaction', actor => 'caller', cache => 0, act_as_conf => $svc_conf );
    my $svc = Odoo::Ops::Service->new( config => $cfg );
    my $res = $svc->execute( { op => 'pay.payable', phase => 'run', params => { order => 'S00001', access_token => 'TOK-ALICE-ONE' } } );
    ok( !exists $res->{report}{access_token}, 'an order named with its token: the answer does not add it' );
    my $c = $svc->execute( { op => 'pay.choices', phase => 'run', params => {} } );
    is( $c->{kind}, 'report', 'pay.choices is unaffected' );
}

done_testing;
