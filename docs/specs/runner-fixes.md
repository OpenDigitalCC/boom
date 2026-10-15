---
title: "Runner fixes: unique_by matches exactly, a held revert is not a revert, and undoing a create that moved on"
subtitle: "Two bugs found during the mailing build and the try-out's items 11 and 12 (docs/use-cases/mailshot.md)"
brand: plain
---

# Where this comes from

The mailing build agent (2026-10-15) noticed two defects outside its piece, and the try-out of the same day hit the second's consequence and two more. All four are in the runner and the run registry, so they are one piece. Read first: `docs/specs/README.md`; `lib/Odoo/Ops/Runner.pm` in full (`apply`, `_existing`, `revert_plan`, the stale check), `lib/Odoo/Ops/Runs.pm` (`record_applied`, the states), `lib/Odoo/Ops/Plan.pm`, `lib/Odoo/Ops/Behaviour.pm` (effects), `t/lib/Odoo/Test/FakeOdoo.pm` (its `=ilike` and `=like`), the runner and revert tests (`t/2x`, `t/29`, `t/30`, find them), and the two friction items verbatim.

# unique_by matches exactly (bug 1)

`Runner::_existing` looks a create's `unique_by` field up with `=ilike` and the raw value. In Odoo's `like` operators `_` and `%` are wildcards, so `first_last@x.com` matches `firstXlast@x.com` and a create is wrongly reused. Fix: compare with `=` on the value when the field is not meant to be case-folded, and where case-insensitivity is wanted (email), escape `_` and `%` with a backslash before `=ilike` (Odoo's SQL `LIKE` honours `\` as the escape by default; prove it against the fake and live on 16: an address with an underscore must not match its lookalike, and `First@X.com` must still match `first@x.com` where the operation asked for case-folding). Make the choice explicit in the change: `unique_by => { field => 'email', fold => 1 }` or the plain string for exact. Update every operation that passes `unique_by` on an email or a login to `fold => 1`; names stay exact. Teach the fake the escape.

# A held revert is not a revert (bug 2)

`Runs->record_applied` marks the original run `reverted` when the revert's apply returns ok, even when every change in the revert plan was a hold (an irreversible send). Fix: a run becomes `reverted` only when at least one change of the revert plan was applied and none failed; when all were held it stays in its state and the revert run records `outcome: held` with the reasons; when some applied and some were held the original is `partly-reverted` (a new computed state) and `runs` shows it. `oom-ops runs` and `show` print these states. The try-out's item 6 (an all-hold plan) is handled by the CLI piece; here the registry must not misstate what happened.

# Undoing a create whose record moved on (item 11)

Today `revert_plan` of a create plans an `unlink` with the journal's after-image as the before-image; at apply the stale check refuses because the live record differs (a mailing sent since), and a re-plan reads the same journal and loops. Fix, at plan time: `revert_plan` reads the live record for every undo-create and undo-write, compares it with the journal's image, and when fields differ holds the row as `changed-since` with the differing fields named (`state: draft -> done`, `contact_list_ids: [8] -> []`). The hold's reason says the rule: a create is undone only while the record is as it was made; a write is undone only while the fields it set are as it left them. The stale refusal at apply (which still exists, for the gap between plan and apply) names the differing fields in its message and in `fix` (the CLI piece gives `Odoo::Error` a `fix` slot; if it is not merged yet, add the slot yourself in the same shape: `fix => 'one line'`, and say so in the changelog so the merge keeps one). Fields that Odoo moves on its own (`write_date`, `__last_update`, computed stored counters) are not compared: the comparison covers the fields the journal image holds, minus a list the runner keeps (`write_date`, `write_uid`, `__last_update`, `message_ids`, `activity_ids`), and the plan note names the comparison set.

# Undoing a create that others point at (item 12)

An undo-create of a record that other records reference since it was made (a mailing's traces pointing at contacts; a tag given to other contacts; a list used by a mailing) deletes or orphans silently. Fix: `revert_plan` lists, for every undo-create, the inbound references found through `ir.model.fields` (many2one fields of other models targeting this model, `ondelete` cascade, set null or restrict) and counts the live rows that point at the record; a row with inbound references is still planned (the owner may want it) but carries `effects` naming them (`5 mailing.trace rows point here (res_id), ondelete set null: they will keep the email and lose the contact`; `2 res.partner.category links on other contacts`), and the plan note totals them. A `restrict` reference holds the row (`referenced`) because Odoo would refuse. Keep the cost bounded: one `search_count` per referencing field per record, and skip models the user cannot read (count them as `unknown`).

A revert's apply reads back absence: after an unlink, a `search_count([('id','=',id)])` of 0 is `verified`, so the result says `verified` instead of `not_verified` with "verify yourself". For undo-writes the read-back compares the restored fields.

# Tests and documentation

Offline: `t/45-runner-fixes.t` (or extend the runner and revert tests): the underscore lookalike is not reused and the case-folded match still is; a revert whose plan is all holds leaves the original run's state and records `outcome: held`; a partly held revert gives `partly-reverted`; `changed-since` with the fields named, and the stale refusal naming fields; inbound references listed as effects, a restrict reference held, absence read back as verified. Teach the fake what it needs (`ir.model.fields` rows with `relation` and `on_delete`, a `restrict` refusal on unlink). Live: `t/84-runner-fixes-live.t` gated like `t/94` on 16 only, proving the escape and the inbound-reference count against real `ir.model.fields` (one stamped partner with a stamped tag and a stamped lead pointing at it). Docs: `docs/OPS.md` (revert section), MAPPER-SPEC section 9 (the `like` escape fact, graded), TEST-RESULTS, `debian/changelog` under `0.13 UNRELEASED` (open at the top; other pieces add their own bullets in parallel).

# Out of scope

Deleting sent mailings (the mailing-2 piece), the CLI's printing (the cli-ergonomics piece), cascade deletes on purpose.
