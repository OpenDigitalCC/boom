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

## Tests

- In the pay pack's offline tests:
  - the basket path returns the token;
  - the `order` + `access_token` path does not add it;
  - each refusal carries no token;
  - the token does not appear in any log or run record the operation writes.
- One live check on shop18 through oom-ops: a basket owner's `pay.payable` answer carries a token that equals what `pay.settle` accepts in its plan mode, with nothing applied. Do not run the pp suite: the release runs it once.
