---
title: "A Source for lazysite data tables"
subtitle: "Reading a site's data tables through its manager API, so a stock or CRM operation can plan from them"
brand: plain
---

# Where this comes from

The stock pack filing's "Sources" section: the dispatch facts live in a lazysite site's data tables (`recon_question`, `recon_answer`, `recon_pick`, `recon_so`), read through the site's manager API action `data-export` and written back with `data-row-save`. OOM gets the read side as a `Source` reader; a write-back operation is a later piece. The protocol is in `/srv/projects/odoo/dispatch-reconciliation/lib/portal.py` (read it; do not run it, and do not use its token - that is another project's credential against a live site with customer data). Everything here is tested offline against a fake HTTP server; no live run.

# The reader

```yaml
source: recon-portal
target: stock.dispatch-rows       # whatever the consuming operation expects
reader:
  kind: lazysite-table
  api: https://example.lazysite.example/manager-api     # the site's manager API URL
  credential: recon-portal                               # a Credential of kind lazysite_token
  table: recon_so
  key: so                                                # a column
  where: { status: ready }                               # optional: equality filters applied client-side
fields: ...
```

Protocol, as `portal.py` does it: `POST <api>?action=data-export&table=<table>` with `Authorization: Basic base64(<partner>:<token>)`, response JSON `{ ok: true, rows: [ {...}, ... ] }`; `ok: false` with `error` is a refusal (`Odoo::Error` kind `fault`, category `lazysite`, never retried); a transport failure is retried with the transport's own policy. The token comes from a `Credential` of a new kind `lazysite_token`: a 0600 JSON file `{ "partner": "...", "token": "...", "expires": "..." }`; the reader refuses an inline token in the mapping or config. Token rotation (`portal.py rotate_if_needed`) is out of scope: an expired token is a refusal naming the file.

Implement as `Odoo::Ops::Source::Lazysite` (the HTTP in one place, `rows($table)` returning the list), wired into `Odoo::Ops::Source::_read` as kind `lazysite-table`, the rows then mapped like any other reader's. The HTTP client is `Odoo::Transport::http_client` with the same TLS options as the Odoo connection (a `ssl_ca_file` for a private CA).

# A joined read

The dispatch rows need four tables joined (questions by order, answers by question id, picks by delivery, the order row). Rather than a join language, let a mapping name several tables and expose them to templates and `hold_when` as `tables.<name>` (lists), with the reader's own table as the record:

```yaml
reader:
  kind: lazysite-table
  api: ...
  credential: recon-portal
  table: recon_so
  key: so
  also: { questions: recon_question, answers: recon_answer, picks: recon_pick }
```

A `template` field then has `tables.questions` in scope, filtered as the template likes (Template Toolkit can loop and filter). Document one worked example in the POD: the dispatch row (the `stock.dispatch` input shape in `docs/specs/stock-dispatch-and-link-stranded.md`) built from the four tables for one order. The example must run in the offline test against fixture tables.

# Tests

`t/27-source-lazysite.t`: a fake HTTP (as `t/15` fakes the web session) answering `data-export` per table from fixtures; the reader returns rows; `where` filters; a refusal (`ok: false`) raises the right error; an inline token refuses at load; the joined example produces the dispatch rows. No live test.

# Documentation

`perldoc Odoo::Ops::Source` (the reader list and the joined read), `docs/OPS.md` sources paragraph, `docs/use-cases/lazysite.md` gains two sentences (a site's data tables are a Source; the platform's manager API is the protocol), the changelog.

# Out of scope

Writing back (`data-row-save`), token rotation, any run against a real site.
