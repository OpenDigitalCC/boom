use strict;
use warnings;
use Test::More;

use_ok($_) for qw(
    Odoo::Error
    Odoo::Transport
    Odoo::Transport::XMLRPC
    Odoo::Transport::JSONRPC
    Odoo::Client
    Odoo::Model
    Odoo::Commands
    Odoo::Record
    Odoo::RecordSet
    Odoo::Ops
    Odoo::Ops::Audit
    Odoo::Ops::Config
    Odoo::Ops::Context
    Odoo::Ops::Credential
    Odoo::Ops::Guard
    Odoo::Ops::Blob
    Odoo::Ops::Journal
    Odoo::Ops::Operation
    Odoo::Ops::Plan
    Odoo::Ops::PlanPrint
    Odoo::Ops::Profile
    Odoo::Ops::Quiet
    Odoo::Ops::Registry
    Odoo::Ops::Matrix
    Odoo::Ops::Result
    Odoo::Ops::Runner
    Odoo::Ops::Trail
    Odoo::Ops::Core::Check
    Odoo::Ops::Core::Rights
    Odoo::Ops::Runs
    Odoo::Ops::Core::User
    Odoo::Ops::Core::Attach
    Odoo::Ops::Core::Fetch
    Odoo::Ops::Core::Reports
    Odoo::Ops::Core::Report
    Odoo::Ops::Rows
    Odoo::Ops::Source
    Odoo::Ops::Match
    Odoo::Ops::CRM::Inspect
    Odoo::Ops::CRM::Export
    Odoo::Ops::CRM::Import
    Odoo::Ops::CRM::Select
    Odoo::Ops::CRM::Tag
    Odoo::Ops::CRM::Assign
    Odoo::Ops::CRM::Attach
    Odoo::Ops::CRM::Set
    Odoo::Ops::CRM::Dossier
    Odoo::Ops::CRM::Update
    Odoo::Ops::CRM::Lost
    Odoo::Ops::CRM::Activity
    Odoo::Ops::CRM::Note
    Odoo::Ops::Comms::Render
    Odoo::Ops::Comms::Send
    Odoo::Ops::Mailing::Common
    Odoo::Ops::Discuss::Common
    Odoo::Ops::Discuss::Channels
    Odoo::Ops::Discuss::Messages
    Odoo::Ops::Discuss::Post
    Odoo::Ops::Discuss::Seen
    Odoo::Ops::Discuss::Delete
    Odoo::Ops::Mailing::Lists
    Odoo::Ops::Mailing::Contacts
    Odoo::Ops::Mailing::Status
    Odoo::Ops::Mailing::Subscribe
    Odoo::Ops::Mailing::Blacklist
    Odoo::Ops::Mailing::Create
    Odoo::Ops::Mailing::Test
    Odoo::Ops::Mailing::Send
    Odoo::Ops::Mailing::Process
    Odoo::Ops::Mailing::Cancel
    Odoo::Ops::Mailing::Preview
    Odoo::Ops::Mailing::Delete
    Odoo::Ops::Mailing::Archive
    Odoo::Ops::Documents::Common
    Odoo::Ops::Documents::SaleConfirm
    Odoo::Ops::Documents::SaleCancel
    Odoo::Ops::Documents::PurchaseConfirm
    Odoo::Ops::Documents::PurchaseCancel
    Odoo::Ops::Documents::AccountPost
    Odoo::Ops::Documents::AccountCancel
    Odoo::Ops::Documents::AccountDraft
    Odoo::Tools::Accounts
    Odoo::Tools::Mailshot
);

# CLI smoke: --version and list run without a config or network.
my $out = `$^X -Ilib bin/oom-ops --version`;
like( $out, qr/^oom-ops \d/, 'oom-ops --version' );
like( `$^X -Ilib bin/oom-ops list`, qr/^core\.check\s+read/m, 'oom-ops list shows core.check' );

done_testing;
