---
title: "tidy-34: fast JSON, scope declared on custom changes, hr18 runs every live file"
subtitle: "S-1 of inbox/2026-10-18-where-a-scan-request-spends-its-time.md, and the queued follow-ups from the 0.33 build reports"
brand: plain
---

Read `docs/PURPOSE.md` and `docs/specs/README.md` first.

# T-1: fast JSON when it is installed (S-1)

OOM decodes every Odoo answer with pure-Perl `JSON::PP`. `Cpanel::JSON::XS` (Debian `libcpanel-json-xs-perl`) is 100 to 150 times faster on the same answers (the sites agent measured `fields_get` of five models, 50 KB: 42.8 ms against 0.36 ms).

- **One place picks the encoder.** `Odoo::Ops::json()` and a small `Odoo::JSON` used by the transports return a `Cpanel::JSON::XS` object when that loads, else `JSON::XS`, else `JSON::PP`.
- **Matching behaviour.** The same settings on each: canonical where OOM relies on it (plans, seals, digests), utf8, allow_nonref, and the same handling of booleans (`JSON::PP::true` and `false` and their XS equivalents must compare the same in OOM's code). Find every place that tests `JSON::PP::Boolean` or calls `JSON::PP::true` and make it encoder-neutral. A plan sealed under one encoder must verify under another, so seals depend on canonical bytes; prove it in a test.
- **Replace every direct `JSON::PP->new`** in lib/ and bin/ with the one place. Tests may keep `JSON::PP`.
- **Packaging.** `debian/control`: `libcpanel-json-xs-perl` under Recommends of `libodoo-oom-perl`, so OOM still works without it. `doctor` reports which encoder is in use.
- **Measure.** Time a decode of a `fields_get` answer and one full cold read on demo16 with each encoder, and record both in `docs/TEST-RESULTS.md`.

# T-2: custom changes declare their calls

stock-6 added a plan-time scope check. A custom change that declares `calls` is checked at plan; one that does not is checked at apply. Declare `calls` on every custom change in core and in `packs/` (documents, mailing, CRM, HR, Discuss, comms, crm-page) so every plan is scope-checked at plan time. Prove it with the suite: no `scope checked at apply` note remains for any shipped operation, and a test asserts that.

# T-3: hr18 runs the live files that need an API key

`t/35`, `t/48`, `t/50`, `t/71`, `t/84`, `t/87` and `t/96` skip or die on hr18 because `tmp/ops-hr18.conf` is a password config.
- Mint an API key for a dedicated hr18 test login with `oom-accounts` (a stamped user with the rights the files need, not admin), kept in a 0600 file under the main checkout's `tmp/` and never printed.
- Write `tmp/ops-hr18-key.conf` from it.
- Teach `live-proof.sh hr18` to hand the key config to the files that need one, as it hands `ops-session<series>.conf` today.
- Where a file builds a bare `Odoo::Client` that cannot take a password credential, give it the context's client or the key config.

Every live file then runs on hr18.

# Tests and documentation

- **Offline:** T-1's encoder choice (with each encoder present, and none of the XS ones), seals across encoders, and booleans; T-2's assertion.
- **Live:** the full live set on hr18, 16, 18 and 19 with the XS encoder present.
- **Docs:** `docs/OPS.md` for T-1 (what is recommended, what `doctor` says); `debian/changelog` bullets under the open 0.34 entry; no guide line.
- State the behaviour as it stands.
