---
title: "shop-62: abandoned baskets, oversold after payment, a guest matched to a customer, the pay link"
subtitle: "SM1480 decisions 5, 7, 8 and 9, whose Odoo side is OOM's. Answers inbox note from lazysite of 10/12/2026 (shop items that are OOM's)"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it, and `docs/specs/agent-guide.md`;
- `docs/specs/shop-59.md`, `shop-60.md` and `pay-54.md`;
- `packs/shop/README.md` and `packs/pay/README.md`, all of them;
- `packs/shop/lib/Odoo/Pack/Shop/Confirm.pm`, `GuestBasket.pm`, `Common.pm`, `BasketFrom.pm` (how a basket gets its `access_token`);
- `packs/pay/lib/Odoo/Pack/Pay/Payable.pm`, `Settle.pm`, `Record.pm`, `Common.pm`;
- the existing tests under `packs/shop/t` and `packs/pay/t` (the offline fake and the gated live files): copy their shape.

The site (lazysite) owns the scheduler, the pages and Stripe. OOM never runs a job of its own and never takes a payment.
Every operation below is a plan then an apply, like the rest of the pack, with the pack's refusal words.

# 1. `shop.abandoned` (decision 7)

- Parameters: `website` (as elsewhere in the pack: default the first website), `days` (integer, default 30, at least 1),
  `limit` (integer, default 200, at most 1000).
- Picks the website's quotations (`sale.order` with that `website_id`, `state` draft or sent) whose `write_date` is older
  than `days` and that carry no payment. "No payment" means: no `payment.transaction` on the order in state pending,
  authorized or done, and nothing that `pay.settle` leaves on an order it recorded (read `Settle.pm`/`Record.pm` for
  what that is and test against it). Oldest first, at most `limit`.
- Plan: one line per order (`order`, `name`, `partner` display name, `amount_total`, last change). Bucket `cancel`.
- Apply: Odoo's own `action_cancel` per order, with the context that stops Odoo asking for confirmation (as
  `shop.confirm` does). Never `unlink`. An order that changed between the plan and the apply (its `write_date` moved, its
  state left draft/sent, or it gained a payment) is skipped with a note, not cancelled.
- Revert: Odoo's own `action_draft` on the orders the apply cancelled.
- Runs as the service login only; a request as the visitor login is refused (`refused/not-yours` words are wrong here:
  use the pack's refusal for an operation a visitor may not run, or add one and document it).
- Tests: offline (selection, the changed-between skip, never unlink, refused as visitor); live on 16 and 18.0: a quotation
  made by the run, its `write_date` aged by `days: 0`-style means is not allowed (days is at least 1), so make the live
  test select with a fixed `now` the operation accepts only under the test harness, or prove the selection offline and
  run the live apply with a quotation the run made and `days: 1` after setting nothing in Odoo. Pick the honest route
  and say which in the report. Never cancel an order the run did not make.

# 2. `shop.confirm` with `paid` (decision 8)

- New optional parameter `paid` (boolean, off by default). Off: nothing changes (`short` cancels, as now).
- On (the customer has paid: the site calls this after its payment provider says paid): Odoo's `action_confirm` runs
  and reserves what is free as now; if any line is short the order is **not** cancelled. The outcome is `oversold`, with
  the same `lines` detail as `short`, and `cancelled` false.
- Staff flag on `oversold`: one `mail.activity` on the order, type To Do (`mail.mail_activity_data_todo`), assigned to
  the order's salesperson, else the sales team's leader, else left unassigned; summary `Oversold: paid order short of
  stock`, note naming each short line and quantity. The answer carries `flagged` (1, or 0 when Odoo refused the
  activity: the order stays confirmed and the report says why).
- Never refund, void or cancel on the `paid` path. `notify` applies to `oversold` as to `confirmed` (the customer paid;
  the order is confirmed).
- Tests: offline (paid + short → oversold, no cancel, activity asked; paid + enough → confirmed; off → unchanged);
  live on 16 and 18.0: a stocked product with less free stock than the line, `paid` on, reads back confirmed with one
  activity.

# 3. `shop.guest_match` (decision 9)

- Parameters: `order` and `access_token` (required, as the token rule of the pack's README, constant-time compare),
  `website`. The site calls it only after it has confirmed the guest's email address itself; OOM takes that on the
  site's word and says so in the README.
- Runs as the service login (the site's server), never as the visitor login.
- Finds the existing customer: active `res.partner` records other than the guest's own partner whose `email`, trimmed
  and compared without case, equals the guest partner's; reduce them to their `commercial_partner_id`. Exactly one
  distinct commercial partner: match. None or more than one: no change, answer `outcome` `none` or `ambiguous`.
- Match: the order's `partner_id` and `partner_invoice_id` become the customer; the guest partner becomes a delivery
  address of the customer (`parent_id` the customer, `type` delivery) and stays the order's `partner_shipping_id`, so the
  address the guest typed is kept and nothing is archived. The order must still be a draft or sent quotation, or a
  confirmed order of the website (a guest may have paid already); anything else is refused with the pack's words.
- Answer: `outcome` (`matched`, `none`, `ambiguous`), `order`, `partner` (the customer's id when matched). Never the
  customer's name or email in the answer or the report (a guest must not learn who holds an address).
- Revert: the order's partners and the guest partner's `parent_id`/`type` as they were.
- Tests: offline (one, none, two commercial partners, case and spaces in the email, wrong token, visitor login refused);
  live on 16 and 18.0 with a customer and a guest order the run made.

# 4. `pay.link` (decision 5)

- In the pay pack (18.0, the pack's series). Parameters: `order` (required, by name as `pay.payable` takes it),
  `path` (required: the site's pay page path, starting with `/`), `website`.
- Answers `url`: `https://<the website's domain><path>?order=<name>&access_token=<token>`, values URL-encoded; refused
  with the pack's words when the website has no `domain`. The order must be payable as `pay.payable` decides it.
- An order with no `access_token` gets one made as the shop pack makes a basket's (a random UUID), in the apply.
- `url` and the token are `secret_fields` of the operation (OPS.md, "Secret report fields"), as `pay.payable`'s token is.
- Runs as the service login (staff tooling or the site's operator page), never as the visitor login.
- Tests: offline (url shape, encoding, token made when missing, secret kept out of report.json); live on 18.0.

# Versions

Open a new 0.62 entry in `debian/changelog` (leave `$VERSION` alone). Shop goes to 1.10.0, pay to 1.3.0, each with an
entry in its `CHANGES`. Add each operation to its pack's README and to `pack.yaml`, and to the shop README's "how a
site uses it" paragraph (the `sale.cancel` sentence becomes `shop.abandoned`).

# Tests

As above, then the whole offline suite (`./scripts/run-tests.sh --summary`). Live runs use the instances named in
`docs/specs/README.md`. Run every test command under
`flock -o /srv/projects/odoo/boom/tmp/heavy.lock nice -n 19 taskset -c 0,1 timeout 1800`. Live tests restore every setting
they change and leave nothing `./scripts/test-leftovers.sh` would name; never delete or change a record the run did not
create.

# Done

- One branch, `build/shop62`, in its worktree (`scripts/worktree-add.sh shop62`).
- Commits end with `Assisted-by: Claude Sonnet 5.5`.
- Do not merge, release or push. Report the commits, the offline and live totals, the doc places changed, and any
  route you chose where this spec left one open.
