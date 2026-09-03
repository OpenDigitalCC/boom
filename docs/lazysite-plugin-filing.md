# DRAFT filing: lazysite odoo-bridge plugin (consumes OOM)

Status: draft, not filed. When the operator decides to proceed, this
goes to the lazysite dev inbox. Nothing here is built; the OOM
library referenced is `/srv/projects/odoo/oom/`.

## What is being asked for

A lazysite plugin ("odoo-bridge") that gives site data apps
server-side, real-time access to a configured Odoo instance, so apps
like a stock-corrections portal can show live facts (available
stock per product/lot/location, sales-order state, dispatch status)
instead of working purely from exported snapshots.

## How the plugin would consume OOM

- OOM is plain Perl 5.36+, no Moose/Moo, and every dependency is
  either core (HTTP::Tiny, JSON::PP, Time::Piece) or already packaged
  (XML::LibXML, IO::Socket::SSL). It can be consumed as a `.deb`
  (`libodoo-oom-perl`, per rules/packaging-debian.md) or vendored;
  no CPAN needed either way.
- The plugin holds one `Odoo::Client` per site, built from site
  config outside the docroot (url, db, service login, api_key file
  path, transport choice, default context). Credentials never reach
  page scripts or the browser.
- Browser-facing surface: **named queries only**. Site config
  declares each query as model + domain template + field list +
  parameter types (e.g. `stock_on_hand(product_code)` →
  `stock.quant` search_read). Page scripts call the named query over
  the existing data endpoint conventions; the plugin binds
  parameters server-side. Raw `execute_kw`/model/method passthrough
  is never exposed to callers.
- Reads map to `$client->model(...)->search_read/read/count`; the
  library's lean default field policy and typed errors
  (fault vs transport) are designed for exactly this kind of
  unattended service use. Writes, if ever wanted, would be named
  operations with the same declare-first shape - not part of the
  first ask.
- Optional: `$client->verify_credentials($login, $secret)` lets a
  site authenticate members against Odoo users (uid or undef;
  transport failure distinct from wrong password; 2FA users need an
  API key).

## Requirements sketch

| Ref | Requirement |
|-----|-------------|
| OB1 | Plugin config: per-site Odoo connection (credentials outside docroot, never logged) |
| OB2 | Named read-only queries declared in site config; parameters typed and bound server-side |
| OB3 | No raw model/method/domain passthrough from the browser, ever |
| OB4 | Caller gating via lazysite's native permission model (same as data tables) |
| OB5 | Timeouts and a per-site rate cap; Odoo faults surface as clean JSON errors, transport errors as retryable ones |
| OB6 | Optional Odoo-credential login (verify_credentials) behind its own config switch |
| OB7 | OOM delivered as a versioned .deb; plugin pins a minimum version, never a copy of the code |

## For the stock-corrections app specifically

First useful queries: available quantity by (product, lot, location);
sales-order + picking state by S/O name; "was this order validated in
Odoo since the last export". These replace the periodic
stock-refresh idea (bin/87) with on-page live checks.
