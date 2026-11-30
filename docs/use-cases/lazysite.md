---
title: "A web platform on Odoo"
subtitle: "How lazysite, or any Perl web application, consumes OOM without binding itself to Odoo's shape"
brand: plain
---

# Purpose

lazysite is a Perl web platform: it serves sites, takes form submissions, keeps per-site data, signs people in and lets them maintain what is theirs. Where a site's business lives in Odoo - its contacts, its pipeline, its orders - lazysite reaches Odoo through `libodoo-oom-perl` and nothing else. This note sets out the patterns for that, in terms that hold whatever lazysite's own tools, pages and extension mechanism become. Nothing here names a lazysite internal; the contract is the deb's surface, recorded in `docs/MAPPER-SPEC.md` and `debian/changelog`.

::: widebox
The platform knows its own concepts - a form, a person, a page, a table on a page. OOM knows Odoo. The seam between them is a small set of named operations with typed inputs and portable outputs, so either side can change without the other knowing.
:::

# The patterns

## A form becomes a record

A visitor submits an enquiry; the platform has a record in its own shape. The platform maps it to Odoo field names - or to the crm profile's logical names - and hands OOM the record in-process:

```perl
my $plan = Odoo::Ops::Core::Import->new( ctx => $ctx, params => {
    model   => 'res.partner', key => ['email'],
    records => [ { key => $submission_id, values => \%mapped } ],
} )->run;
Odoo::Ops::Runner->apply( $ctx, $plan, dir => $run_dir );
```

For leads, `crm.import` adds the CRM's matching on email and phone, archived matches, the tag and source handling and the field policies. Either way the platform keeps its own copy of the submission and OOM's journal says what landed; a re-run of the same submission is `unchanged`, so a retry is safe. A batch of submissions is the same call with more records; a submission the platform has judged (a spam rule, a test flag) is passed `held` with the reason and appears in the plan without being written.

## A person acts as themselves

A signed-in person who also exists in Odoo - a portal user, a customer - acts through the session transport, so Odoo attributes every call to them and applies its own access rules:

```perl
my $t = Odoo::Transport::Session->new( url => $url );
my $identity = $t->authenticate( $db, $login, $password );   # once, at sign-in
# later requests carry $t->session_id; the platform stores it with its own session
my $as_them = Odoo::Client->new( url => $url, db => $db,
    transport => Odoo::Transport::Session->new( url => $url, session => $sid ) );
```

What Odoo refuses them (writing their own contact, reading the pipeline) it refuses here too. For the writes a portal is expected to allow - their address, their preferences - the platform does what Odoo's portal does: checks that the record is theirs through `session_identity` (`partner_id`, companies, groups) and applies the change through its service connection. The service connection is a user of its own with an API key in a file the web server can read and nobody else; it is never the administrator. Expiry is a fault of category `session` and is never retried: the platform asks the person to sign in again.

A site's accounts on Odoo are provisioned and handed over the same way every time: one YAML file lists the logins the site needs (a service connection with an API key, a test person, a two-factor person, an archived one), `oom-accounts provision` brings the instance to it through approved `core.user` plans and writes the secrets into 0600 files, `oom-accounts probe` proves each account from the site's side (the key's rights on the models the site uses, the sign-in over the web session, the key's expiry) and exits non-zero when an account is not as the file says, and `oom-accounts handover --for <site>` writes the sheet of URLs, logins, rights and secret-file paths - never a secret value - for the people building the site. `rotate` replaces a password or a key and revokes the old key.

The mirror of `handover` is `oom-accounts take-reset`: when an administrator makes a user for an integration and hands over Odoo's password-reset link instead of a password, the agent takes the link with `oom-accounts take-reset --link '<link>' --password-file <file> [--conf <config>] --yes`. It reads Odoo's reset form, makes a password, writes it to the 0600 file, submits the form as a person's browser does, proves the password by signing in, writes `url`, `db`, `login`, `credential = password` and `password_file` into the config (only the keys it lacks) and runs `oom-ops doctor`. The password is never typed or shown, and the link works once. Two things the sign-in page needs are in the client: `session_groups` lists the groups of the person whose session is carried (for presentation only; Odoo still refuses), and a sign-in that Odoo accepted but opened no session for is `$err->is_no_session` (category `second_factor`), so the page can say "this account uses two-factor authentication" without reading Odoo's message.

## A page shows Odoo data

A display read answers `rows` beside `fields`: for every column, a portable type (`text`, `integer`, `decimal` with its places, `boolean`, `date`, `datetime`, `enum` with its values and labels) and a label. The platform draws the table from the descriptors and never from Odoo's own field types, so a column Odoo changes between series changes nothing on the page. Relations and binaries carry no portable type and are not for a plain table; a page that needs them asks a named operation for the shape it wants.

## A page changes Odoo data

Every write goes through a named operation: the page builds the operation's input, OOM plans, the platform shows the plan (buckets, holds with reasons, before-images) or applies it at once where the operation is small and the person has already confirmed. The journal is the platform's audit of what it did to Odoo; `revert` is available for the operations that allow it. A page never calls `execute_kw` with a method name of its own - the guard refuses a call outside the operation's declared scope, which is the property the platform relies on.

## An app ships the Odoo rights its user needs

An application that consumes OOM ships its role file or files with it - the groups, model access and record rules its Odoo user needs, as one YAML per role (`docs/examples/roles/lazysite-connection.yaml` is the example: a service user that reads products and partners, creates and edits its own draft quotations and their lines, and sees no one else's). Its installer or its README tells the operator to run `oom-accounts provision --conf <site config> --accounts <accounts file>` as the Odoo administrator, once at setup and again, the same command, at every upgrade of the application: stage 0 brings the role to the file (a changed file is a changed group, a dropped row is a removed row, nothing else is touched), the accounts that name the role hold its group, and `oom-accounts probe` proves from the account's side that it has exactly the file's table. Nobody sets permissions in Odoo, and an upgrade is quiet when the file did not change. The role file belongs to the application; OOM ships only the example.

## A site's data tables feed an operation

A lazysite site's own data tables are a Source: the `lazysite-table` reader reads them through the platform's manager API (`data-export`, read only) with a token kept in a 600-mode file, and several tables can be joined in a mapping so an operation such as `stock.dispatch` plans from what the site's users recorded. The manager API is the protocol and the only coupling; OOM holds no copy of the tables and writes nothing back.

## A shop sells from Odoo

The `shop` pack (Odoo 16 and 18.0, `packs/shop/README.md`) gives a shop page what Odoo's own website shop has:
- the catalogue, a product, and stock as bands;
- the signed-in customer's basket, address, delivery method and confirmation;
- their orders.

Every call acts for the customer: the request's credential is theirs, and a service login with Sales User writes what Odoo's shop code would write for them. Prices are Odoo's own, from an `onchange` of a new order for their partner. The platform renders and keeps the session; Odoo keeps the order.

## A payment taken outside Odoo

The platform takes the card through Stripe-hosted Checkout, and Odoo keeps the accounts. The `pay` pack (Odoo 18.0, `packs/pay/README.md`) carries the facts between them:
- `pay.payable` says whether a quotation can be paid now and for how much. It also gives the quotation's `version`, which the platform carries into Checkout.
- `pay.record` records the provider's payment as Odoo's own transaction after Stripe confirms it. It is idempotent on the PaymentIntent and refused if the quotation changed since its `version`. Odoo's post-processing cron then posts the payment and confirms the order, and Odoo's own Refund works from it.

The postings (the journal and the payment method line) are the site's configuration, picked once from what `pay.choices` lists and stored by the platform. OOM checks them against the provider's own and never holds or defaults one. The operator gives the service login one read-only group on payment providers and enables the provider in Odoo; the README says exactly what to make.

## A page lists the runs

Every run is a record the platform can read without a database: `Odoo::Ops::Runs->new( dir => $runs_dir )->list( state => 'planned' )` answers the plans waiting, with the operation, the bucket counts, who planned each and when it expires, and `get` one run with the paths of its plan, journal and result. A page that shows a plan for confirmation calls `approve` with the signed-in person as `by` and a note, then applies; an apply of a plan nobody approved, approved as a different plan or left past its time is refused by code (`unapproved`, `approval-stale`, `expired`), so the page can say which. The registry is the page's list; the journal stays the audit.

## Configuration

One config per site or per tenant: `url`, `db`, `login`, `api_key_file`, `ssl_ca_file` where the certificate authority is private, `allow_writes` only where writing is intended, `runs_dir` for plans and journals. The platform never holds a password for Odoo; the key is minted for the service user and rotated by replacing the file. A config pointing at a production instance without `allow_writes` is a safe default for every read-only page.

# What changes safely

```datatable
columns: If this changes | Then
widths: 5cm | X
bold: 1
---
the Odoo series | profiles and the series table in MAPPER-SPEC absorb it; the platform's inputs and outputs are unchanged
a field Odoo renames | the profile's logical name stays; a physical-model import names the new field in its mapping
the platform's form engine, pages or extension mechanism | the records it hands OOM and the descriptors it reads back are the same
the operation's surface | `debian/changelog` names it; the platform's lint compares its expectations against MAPPER-SPEC
```

# What the platform does not do

- build Odoo screens, wizards or domains of its own: it asks for the operation that does the job and files for one that does not exist;
- keep a second copy of Odoo's data as its truth: Odoo keeps the books, the platform keeps its own submissions, sessions and pages;
- bypass the plan for a write that affects more than the signed-in person's own record.
