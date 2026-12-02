# pay-54: a basket's `pay.payable` answer carries the order's access token

Owner, 02/12/2026, answering lazysite's question of the same day (its pay.settle hand-off, ruling 353): yes, in 0.54.

## Why

lazysite's scheduled hand-off settles a payment in Odoo with `pay.settle`, which needs the order's `access_token` (pay-51). It keeps the token that `pay.payable` accepted for the order. A payment started from a basket has no token: `pay.payable` found the order through the caller's basket, with no `order` and no `access_token`. So those payments stay recorded by hand. The owner's rule is that a payment must be recorded in Odoo without fragile manual steps.

## The change

- `pay.payable` called **without `order`** (the basket path, S-1 of pay-48) adds `access_token` to its report: the found order's portal token.
- Called with `order` and `access_token`, the report is unchanged (the caller already holds the token).
- The token is returned only when an order was found and belongs to the caller by the basket rule. Every refusal answers as today, with no token, `not-found` included.
- Where the order has no `access_token` yet, generate it the way Odoo's portal does (`_portal_ensure_token`), as the service credential would need to. Report this as a write in the plan if boom's read/write split requires it. If it cannot be done within a read operation, stop and report the options rather than bending the split.
- The token is a secret:
  - boom must not write it into its own logs, run records or debug output. Find how boom treats secret values in reports (search the code, OPS.md and the pack README), and use that mechanism. If none exists, report the fact and add the narrowest one that keeps this field out.
  - The pack README names the field and says it goes only to the basket's owner and must be kept server-side.
- Bump the pay pack's minor version and add a CHANGELOG entry under 0.54 (UNRELEASED).

## Decision after the first look (02/12/2026)

The build found two facts:
- `pay.payable` is a read; `_portal_ensure_token` is private, and a token can only be made by a write.
- boom writes every report whole to the run folder's `report.json`.

So:
- **C. The shop pack sets the token when it creates a basket order.** That is already a write in the cart flow, so give the new order an `access_token`: a fresh `secrets.token`-strength UUID, as Odoo's `_portal_ensure_token` makes (`str(uuid.uuid4())`). Bump the shop pack's minor version and document it in its README.
- **`pay.payable` stays a pure read.** On the basket path it returns `access_token` only when the order has one. An older basket without a token answers as today, with no token, and its payment stays hand-recorded. Do not backfill.
- **D. Secret fields.**
  - An operation may declare `secret_fields`. `Odoo::Ops::Service` strips them from the `report.json` it keeps and from any audit detail. The caller's answer (stdout or the daemon's reply) keeps them.
  - `pay.payable` declares `access_token`.
  - Add a test that runs the basket path and searches every file the run writes for the token, on the pattern of the key-only test in OPS.md. Document `secret_fields` in OPS.md.
- Option A (a separate token operation) and B (a hybrid read/write) are not taken.

## Tests

- In the pay pack's offline tests:
  - the basket path returns the token;
  - the `order` + `access_token` path does not add it;
  - each refusal carries no token;
  - the token does not appear in any log or run record the operation writes.
- One live check on shop18 through oom-ops: a basket owner's `pay.payable` answer carries a token that equals what `pay.settle` accepts in its plan mode, with nothing applied. Do not run the pp suite: the release runs it once.
