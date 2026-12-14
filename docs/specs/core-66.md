---
title: "core-66: an internal note on any record, and with core.set and core.import"
subtitle: "From a client session on Odoo 16 with boom 0.64 (14/12/2026). A write on live carries a note saying who instructed it, when and why"
brand: plain
---

Read first:

- `docs/specs/README.md`, all of it;
- how `crm.note`, `crm_page.note`, `helpdesk.note` and `credit.note` post their notes (they share the posting, or should after this);
- `core.set`, `core.import` and `core.action`, and how a plan carries more than one change;
- the note this answers: `inbox/2026-12-14-from-client-development-note-on-any-record-and-receipt-invariant.md` (F1).

# Why

A client's rule is that every write on a live database carries an internal note on the record: who instructed it, when and why. boom posts notes only on CRM, CRM page, helpdesk and credit records. Nothing posts one on a `stock.picking` or any other model with a chatter, so `core.set` and `core.import` can make the write and not its note.

# 1. core.note

- A new operation `core.note`: a model, one record or a list of records, and a body.
- It posts an internal note only (subtype note, no followers notified, no mail sent) on each record, through the model's `message_post`.
- Plan first: the plan names each record and the body; `apply` posts. A model without a chatter (`mail.thread` not inherited) is refused at plan time, naming the model.
- The existing notes (`crm.note` and the rest) keep their names and parameters. They may call the same posting underneath.

# 2. A note parameter on core.set and core.import

- `core.set` and `core.import` take an optional `note` (a body). When given, the plan carries one note per written record, beside its write, so the write and its note are approved and applied as one plan.
- A record whose write is skipped or held gets no note. A failed write posts no note.
- The note is posted after the write, so it records a change that happened.
- A model without a chatter: the plan says so, per model, and the writes go ahead without a note only if the caller says `note_optional`. Without it, the plan refuses.

# Tests

- FakeOdoo: `core.note` on two pickings posts two internal notes, no mail; on a model without a chatter it is refused.
- `core.set` with `note` on three records, one skipped: two writes, two notes, in order write then note.
- `core.import` with `note`: one note per written row.
- Live on 16 and 19: a note on a `stock.picking` appears in its chatter as an internal note, and no mail is queued.
