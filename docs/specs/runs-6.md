---
title: "runs-6: a repeat-safe key on any write (O-10), and attachment bytes kept out of plans and journals (O-9)"
subtitle: "The owner's ruling of 2026-10-18 on inbox/2026-10-17-oom-lab-expense-app-findings.md: both into 0.32"
brand: plain
---

Read first:
- the filing;
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `lib/Odoo/Ops/Plan.pm`, `Runner.pm`, `Runs.pm` and `Journal.pm`;
- `lib/Odoo/Ops/Core/Attach.pm` and `Import.pm` (where bytes enter a plan);
- `lib/Odoo/Ops/Service.pm` and `bin/oomd` (the daemon passes the same calls);
- the lab's expense pack at `/srv/projects/odoo/oom/lazysite-oom-dev/apps/oom-expense/` (read-only).

# O-10: an idempotency key

A caller that may send the same request twice (an offline queue flushing on reconnect, a retried background job) gives a key, and a repeat is answered with the first result.

- **Where the key is given.** `--idem KEY` on `oom-ops run`, `apply` and `approve`, `idem => KEY` in the library and the daemon client, and `idem` in a daemon request. It is up to 128 printable characters. It is never derived by OOM: the caller chooses it, for example a UUID made on the device.
- **The registry.** It records the key with the run it made, keyed by (instance, login, key). A plan made with a key:
  - **Same key, same operation and the same parameters, with the run still open:** answers that run and makes no new one.
  - **Same key, run applied:** answers the applied result again, marked `repeat: 1`. Nothing is sent to Odoo.
  - **Same key, but a different operation or different parameters:** refused with `refused/idem-mismatch`, naming the run the key belongs to. A key means one request.
- **Per login.** A key from one login never answers another login.
- **Expiry.** A key is kept as long as its run is kept. `runs close` and the run's removal free it. The guide says a caller keeps its keys at least as long as it may retry.
- **The facts are stated.** The answer says `idem: KEY`, and `repeat: 1` when it is one. The audit records the key (it is not a secret, and it is the caller's own name for the request).
- **This is not a duplicate check on Odoo's data.** A record made outside OOM, or by a run without the key, is not found by it. A caller that also wants a field-level guard still uses `unique_by`. Say so in the guide in one sentence.

# O-9: blob references

A plan and its journal keep every value of a change, so a receipt photo's base64 sits in `plan.json` and the journal for as long as the run is kept.

- **Values held once.** A value over a threshold (default 64 KiB, config `blob_min`), and every `datas` and `raw` value of `ir.attachment` whatever its size, are written once to the run folder's `blobs/<sha256>`. They are replaced in `plan.json` and the journal by `{"blob": "sha256:<hex>", "bytes": N, "type": "base64"}`.
- **Apply** reads the blob back and checks its digest before sending. A missing or changed blob refuses the change, with the code `refused/blob`, naming it.
- **Mode.** Blobs are 0600 in the run folder, so they are removed with the run (`runs close --purge`, or the run folder's removal). `runs show` lists a run's blobs by digest and size, never their content.
- **Revert.** An attachment's revert is a delete, so it needs no blob. A write that replaced a large value keeps the old value as a blob in the same way, so the revert can put it back.
- **Daemon and service:** the same, since they share the runner.
- **Not here:** streaming a blob straight from the caller to Odoo without a copy at rest. The copy in the run folder is what lets an approved plan be applied later. A caller that wants no copy at rest uses `approval = none` and removes the run after apply. Say this in the guide.

# Tests

- **Offline:**
  - each key case: same request open, applied, mismatch, another login, expiry with the run;
  - the daemon and library paths;
  - blobs written, referenced, read back and checked;
  - a changed blob refused;
  - revert of a large write;
  - `runs show`;
  - no blob content in `plan.json`, the journal, the audit or the output.
- **Live on 16, 18 and 19 and hr18:**
  - a `core.attach` of a stamped 200 KiB file: the plan holds a reference, the attachment is made, and the bytes read back equal;
  - an idempotent `core.make` run twice with one key gives one record.

  Do not use `lzs16`.

# Documentation

- `docs/OPS.md`: "Repeat-safe requests" and "Large values".
- `docs/AGENT-GUIDE.md`: no new line (988 or fewer by `wc -l`).
- `debian/changelog`: bullets under the open 0.32 entry.
- Rebuild the registry index if modules are added.
- State the behaviour as it stands.
