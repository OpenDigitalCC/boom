# Odoo::Ops — operating guide

Named, previewable, journalled operations over Odoo, run from
`bin/oom-ops`. The mapper (`Odoo::Client` and friends, `docs/USAGE.md`)
is how the tools talk to Odoo; this layer is how a person changes live
business data safely: **every write is planned, reviewed, applied once,
journalled, read back, and — where Odoo allows — revertible.**

## The cycle

```
oom-ops run <op> --conf C [--set k=v ...]   read op  -> report.json
                                            write op -> plan.json (nothing written)
oom-ops approve --conf C --plan P           records who approved this plan
oom-ops apply --conf C --plan P             writes; journal.jsonl + result.json
oom-ops revert --conf C --journal J         plans the undo (approve and apply it like any plan)
oom-ops withdraw --conf C --run ID          closes a planned or approved run that will not be applied
oom-ops runs close --conf C --run ID --reason T  records that a failed run is ended; nothing goes to Odoo
oom-ops runs --conf C [--state S] [--op O] [--since D] [--actor A] [--planned-by A] [--approved-by A] [--applied-by U] [--record M:ID] [--json]
oom-ops show <run-id> --conf C              the record, its files, the plan's notes, effects and held rows
oom-ops resume --conf C --journal J         plans the rest of a run that failed or stopped
oom-ops <command> --help                    that command's help; needs no config
oom-ops guide                            where the agent guide is (docs/AGENT-GUIDE.md) and its first section
```

- A plan says `applied: 0`, a result `applied: 1`. Never report a write
  from a plan, and verify a result against Odoo itself.
- `apply` refuses: a config without `allow_writes = 1`; a plan made
  against another instance; a plan edited after planning (fingerprint);
  a second apply from the same run folder; a plan whose before-images no
  longer match live data (stale — re-plan); a plan nobody approved
  (`unapproved`), approved as a different plan (`approval-stale`) or
  past its time (`expired`).
- The first failed change stops the run; the rest are `not_attempted`
  (`--continue-on-error` to override). A row's failure (Odoo refused
  that row) and a dead connection are told apart: with
  `--continue-on-error` the run goes on past a refused row, but a
  `transport` fault stops it whatever was asked, so a server that went
  away never marks every remaining row `failed`.
- `apply --stop-after N` carries on past failed rows until N have
  failed, then stops (`--stop-after 1` is the default stop).
  `apply --only KEY,KEY` applies just the changes with those keys (the
  `key` each change carries in `plan.json`); the rest are
  `not_attempted` and are not checked for staleness. Together they are
  how a big plan is worked in parts and one row retried.
- `resume --journal J` reads the journal and the `plan.json` beside it
  and plans the changes whose outcome was `failed` or `not_attempted`
  (not the holds and skips), in their original order with their keys.
  The before-image of each write is read again from the server: a row
  whose record changed since planning is held `stale` in the new plan,
  so one changed row does not block the rest. A `$ref` to a record the
  first run created becomes its id; a create keeps `unique_by`, so a
  row the failed attempt left behind is found and skipped. The plan
  notes and carries (`params.resumes`) the journal it resumes; apply it
  like any plan. `Runner->resume_plan($ctx, $journal)` is the same call
  for a program.
  A change whose outcome was `unknown` (see "A change whose answer never
  came") is read back before anything is repeated. A create with
  `unique_by` looks for the record; a write compares the fields it wrote
  with the record; an unlink looks for the record; a `call`, `route` or
  `custom` change with a `verify` (its `ids` named) reads the verify
  fields, and a custom handler may answer `unknown_outcome($client,
  $change)`. What reads as made is appended to the journal as `done`
  with the reason `found made on resume` (the journal keeps the
  `unknown` line; a reader takes the last line of each change) and is not
  carried; what reads as not made is journalled `not_attempted` (`read on
  resume: not made`) and carried to be applied. A change with no read-back
  refuses the resume `refused/unknown-outcome`, naming it and saying that a
  person must look in Odoo; nothing is journalled by the refusal.
  `resume --assume-done KEY` and `--assume-not-done KEY` (repeatable; the
  change's `key`, or its number when it has none; `assume_done` and
  `assume_not_done` in the library and in an `oomd` request's `options`)
  are the operator's decision for such a change: it is journalled `done`
  or `not_attempted` with `assumed by <actor>` and the actor, and the
  decision wins over a read. A name that is no unknown change of the run is
  `usage`.
- Every plan puts each input row in exactly one bucket; bucket counts
  sum to the input. Held rows (`hold`) wait for a person.
- A result counts `verified` (done changes read back and matching)
  and `not_verified` (done changes nothing read back: an unlink, a
  call without a `verify`); the two can never be confused. A `call`
  change declares `verify => { model, fields => { field => expected
  } }` and is read back by the ids its method returned (ints, or
  Odoo's `model(1,2,)` string); `crm.activity` does. A `call` without a
  `verify` on a model whose behaviour file names a state field
  (`state.field`; `stock.picking` does, on every series) is read back by
  that state: the state is read before the call and after it, the journal
  entry says `state_read` (`state confirmed -> assigned`) and the change
  counts `verified`. Nothing is compared: it says what Odoo now holds. A
  call on a model with no state field stays `not verified`, and the journal
  entry says so in `unverified` (`not verified: stock.move names no state
  field in its behaviour file, and the call named no verify`).
- `verified` on a write means the after-image holds what was asked, not
  that the read-back answered. After a write, and after a create that names
  `readback` fields, each field asked is compared with what Odoo now holds,
  by its type: a scalar equal; a many2one by id; a many2many command list as
  the commands say (4 present, 3 and 2 absent, 6 and 5 the whole set); a
  float to the places Odoo kept; a text without the blanks round it; a
  selection by key. A field that does not hold what was asked makes the change
  `not_verified`: the journal line carries `not_held` (the field, what was
  asked, what was found; for a x2many the ids `missing` and `still_present`),
  `unverified` says it in words, and the result lists it under `custom` as
  `not held`. The change is still `done`: Odoo accepted the write and an
  override reset the value inside it (OCA `base_user_role` resets a user's
  groups from the roles). A field that cannot be compared (a binary, an html
  Odoo sanitises, a field that is not stored, a one2many create or update
  command) is named in the journal line's `unchecked` with the reason, and is
  never counted held. A `core.user` `groups` row is read back on `groups_id`
  (`group_ids` on 19) and names the groups missing or still present by xml
  id; where `base_user_role` is installed and the user has an enabled role
  line, its plan note says the groups come from the roles, that a direct change
  is reset by the module's write, and that the fix is to change the role or add
  the group to it. The plan still goes on: the caller decides. Proved offline
  (`t/167-verify44.t`) and live on 16 and 18 for a group add and remove
  (`t/168-verify44-live.t`); the module itself is not on those instances.
- The scope an operation declares is checked when its plan is made. After
  `plan`, OOM lists the (model, method) pairs the changes will call at apply
  (a create is `create` and the `read` of its read-back, with `search_read`
  for a `unique_by`; a write `write` and `read`; an unlink `unlink` and
  `read`; a call its method; a `verify` reads its model) and refuses the
  plan as `refused/scope`, naming each pair outside the operation's
  `read_scope`, `write_scope` and the invariants' reads, and the changes
  that need it. A `custom` change lists its own calls as
  `calls => [[model, method], ...]` (physical model names, the `read` of its
  read-backs included). Every custom change the shipped operations plan
  does, the core, documents, mailing, CRM, HR, Discuss, comms and stock
  ones and their undo changes, so each of their plans is checked when it is
  made. A change of another pack that lists none is checked by the guard at
  apply, and the plan says `scope checked at apply for <handlers>`. Under
  `OOM_STRICT_CALLS=1` (the offline suite and `scripts/live-proof.sh` set it)
  an apply that makes a call its change did not declare is refused as
  `usage`, naming the call.
- A `custom` change says whether it can be undone. The plan line of a custom
  change whose operation has no `undo_custom` ends `revert: none`, and
  `oom-ops revert` holds it `irreversible` with the operation's name and
  `defines no undo_custom`.
- A custom change may be held at apply, not failed, when Odoo asks for a
  choice only the caller can make: validating a picking that opens the
  backorder wizard with no `backorder` chosen (see Stock). The change's
  outcome is `held`, the journal entry has `hold: backorder-choice` and the
  reason (the moves short), the result has `held_changes: [ { seq, key,
  bucket, hold, reason } ]`, and `apply` prints `held: change #N [key]:
  reason`. What the change did before it asked stays done.
- A create's `unique_by` is exact (`=`) when it is a field name, and
  `{ field => 'email', fold => 1 }` for an email or a login where case is
  not a difference: that look-up is `=ilike` with `_`, `%` and `\`
  escaped, so `first_last@x.com` never matches `firstXlast@x.com`.
  Names stay exact. (Odoo 16: t/84.)
  A `unique_by` that is neither a field name nor a hash (a list, for one) is refused when the change is added (`usage`, naming the change's key and the forms allowed), not at apply inside Odoo.
- A change that makes a record may carry `ref => 'name'`. A later change names that record in either of two ways. In its `vals` (any
  depth, a many2one value or inside an x2many command) it writes `{ '$ref' => 'name' }`. As a whole it carries `id_ref => 'name'`
  in place of `id`, and `id_ref` is taken by every action that acts on one record: a `write`, a `call` and a `custom` change.
  The runner resolves both once the create is done, and a `call` or a `custom` change then runs on the new id; the journal entry
  of the later change carries the id it resolved. A name no earlier change makes is refused when the change is added (`usage`,
  `id_ref 'name' is not created by an earlier change`). A `call` has no inverse, so a revert unlinks the create and holds the
  call `irreversible` (a `message_post` is the exception; see Discuss). One plan that makes a channel and adds two members to it:

        my $plan = Odoo::Ops::Plan->new( op => 'mine', instance => $ctx->instance );
        $plan->add( bucket => 'make', action => 'create', model => 'discuss.channel', ref => 'chan', key => 'chan',
            vals => { name => 'Project chat', channel_type => 'group' }, readback => ['name'] );
        $plan->add( bucket => 'members', action => 'call', model => 'discuss.channel', id_ref => 'chan', key => 'members',
            method => 'add_members', kwargs => { partner_ids => [ 102, 103 ] } );
        $plan->set_scope( { 'discuss.channel' => [ 'create', 'add_members', 'read' ] } );
        $plan->finalize;

  `t/169-discuss44.t` runs it on the fake. `discuss.channel_create` and `discuss.members` are the operations that do this with
  the reads, the holds and the inverses around it.
- Reads meant for display return `rows` beside `fields`, the
  descriptors of those rows keyed by logical field with a portable
  type (`Operation->fields_for`; `crm.export --set inline=1`).
- `revert` undoes creates (unlink) and writes (write back the
  before-image); deletes and sends are held as irreversible. Unlinking
  a lead needs Sales Manager rights in Odoo.
- A journal is bound to the url, db and login that wrote it, with one
  exception: an administrator may undo another
  user's run on the same instance. `revert` of a journal made by another
  login on the same url and db is planned when the reverting user is a
  member of `base.group_system`, as Odoo answers `has_group` at plan time
  (the check is `Runner->is_admin`; an answer that cannot be had counts as
  no). Otherwise it is refused `refused/instance`, and the fix line says an
  administrator's config may revert it. A `resume` of a revert follows the
  same rule; a `resume` of an ordinary apply stays bound to its login (it
  finishes someone else's write, which is not undoing it), and a different
  url or db is always refused, administrator or not. When the rule lets an
  administrator through, the plan notes `this run was applied by <login>;
  you revert it as an administrator (<your login>)` and carries
  `reverted_for`; the revert's run record carries `reverted_for: <login>`;
  the audit line of each write names both logins (`login` is the
  administrator, `for_login` the run's owner); and the original run reads
  `reverted` (or `partly-reverted`) as for its own login. `oom-mailshot
  cleanup` asks the runner to revert the stamp's subscribe runs: with an
  administrator's config the runs of another login are reverted as its own
  are; otherwise the runner's refusal and its fix are printed and the cleanup
  goes on. (t/50-runner-4.t, t/46; live on 16, t/85, t/83.)
- A revert checks the live record first (Odoo 16, t/84). A create is
  undone only while the record is as it was made, a write only while the
  fields it set are as it left them; otherwise the row is held in bucket
  `changed-since` with the fields named (`state: draft -> done`,
  `contact_list_ids: [8] -> []`). The comparison covers the fields the
  journal image holds, not `write_date`, `write_uid`, `__last_update`,
  `message_ids` or `activity_ids`, and not the model's `volatile` fields
  (the behaviour file names the counters Odoo maintains itself: a partner's
  `customer_rank` and `supplier_rank`, which posting an invoice or bill
  bumps, and its message and activity bookkeeping; a confirm moves none of
  them); the plan note says so. The stale
  refusal at apply (the gap between plan and apply) names the same
  fields in its message and gives a `fix` line.
- An undo-create of a record that other records point at is still
  planned, with `effects` naming them: `5 mailing.trace rows point here
  (res_id), ...`; a many2many link names the records that hold it,
  `mailing.mailing 521 names this record through contact_list_ids
  (many2many): the links are removed with it` (five ids at most, then `and N
  more`). No hold follows from it: the delete is Odoo's to refuse. They are found through `ir.model.fields` (stored
  many2one and many2many fields whose `relation` is the model, and the
  `many2one_reference` pairs, matched on the model name beside `res_id`),
  with the field's `ondelete`: set null (they lose the link), cascade
  (they are deleted with it). Rows the same revert unlinks are not
  "others", and message, follower, activity, attachment and xml-id rows
  are left out (Odoo clears them itself). A `restrict` reference holds
  the row in bucket `referenced`, because Odoo would refuse (the screens print
  a held change as `<bucket>: <reason>`, so a reason never opens with its own
  bucket name: `referenced: 3 stock.move row(s) point at ...`, not
  `referenced: referenced: ...`; the `stale` hold of a resume reads the same
  way, and `t/99-declared-buckets.t` prints every hold the suite plans to keep
  it so). The plan note
  totals the rows and names the models it could not read, each with why
  (`inbound references not counted: hr.x (access refused), y.z (UserError)`:
  `access refused`, or the kind of fault Odoo gave). Transient models
  (`ir.model` `transient`), abstract ones (the `abstract` flag where the
  series has it, which 19 does) and models with no table are not walked and
  never named: no stored row can point from them. A model this user may not
  read is named in the note with Odoo's reason (`access refused`).
  Cost: one `search_read` per referencing field for all
  the records of a model together.
- An undo-create of a record whose model Odoo deletes only from certain
  states (the behaviour file's `unlink_requires`: a purchase order from
  `cancel`, a sale order from `draft` or `cancel`, an account move from
  `draft` or `cancel`) reads the record's state at plan time. When it is in
  another state the plan carries a note stating the fact and naming the state
  operations the pack has for the model (the behaviour file's `state`
  block): `purchase.order 3 is in state purchase; Odoo deletes an order only
  from cancel; state operations for purchase.order: purchase.confirm,
  purchase.cancel`. The delete is planned, and Odoo refuses it at apply if it
  must: the run reads `failed` or `partly-applied` with Odoo's words, and
  `resume` finishes it once the cause is removed (`purchase.cancel`, for
  instance, then `resume`). The state is never written (see "Confirming,
  cancelling and posting"). One `read` of the state field per such model.
- A line has no state of its own: Odoo deletes `sale.order.line`,
  `purchase.order.line` and `account.move.line` by the state of the parent.
  Their behaviour files say `unlink_requires: { parent: order_id, state: [...] }`
  (`move_id` on a move line), and the revert reads the parent's state and
  name at plan time (one `read` of the lines for the parent field, one of
  the parents) and states it in a note: `account.move.line 150: its move
  INV/2026/00005 (54) is posted; Odoo deletes a line only from draft or
  cancel; state operations for account.move: account.post, account.cancel,
  account.draft`. The delete is planned. The rules, from the source: a sale
  line is refused while its order is `sale` (and `done` on 16), a purchase
  line while its order is `purchase` (and `done` on 16 and 18), a move line
  while its move is `posted`; the note also appears for the cases Odoo
  lets through (a section or note line, a zero line of a posted move on 18
  and 19). `core.import` deletes nothing, so it makes no such look;
  `mailing.delete` has no parent rule.
- A revert that would write groups back onto the default user template is
  refused, `refused/template-groups-propagate`. On Odoo 16 and 18 the user
  `base.default_user` (found by its xml id) is the template new internal
  users copy their groups from, and `res.users.write` links every group
  added to the template to every other internal user. Taking a group off
  the template reaches no one; putting it back (the revert) hands it to
  everyone. The refusal names the groups (eight at most, then `and N more`),
  the count of internal users who would receive them, and the fix: add the
  groups wanted to the users who need them, explicitly (a `core.user`
  `groups` row). It is raised by `revert` and `revert --check`, before any
  plan exists, and only for a template that still holds what the run left
  (one that moved on is `changed-since`). A forward write that adds groups
  to the template (`core.user`, a `groups` row for the login `default`)
  is planned, and its `effects` state the propagation with the count (`1
  group added to the default user template are given by Odoo to the 20
  internal users who exist`). Odoo 19 has no template user (the defaults
  are the implied groups of `base.default_user_group`) and 17 was not
  probed, so neither is checked. (`res.users` behaviour file, `only_for:
  default-user-template`; t/161, live t/162 on 16 and 18: 20 of 20 and 30
  of 30 internal users received the group the plan counted.)
- A behaviour file's `guards:` list writes Odoo refuses once something
  exists (`field`, `value`, `refused_when` a model and a domain with
  `"$record"` for the record, `message` Odoo's sentence, `evidence`). The
  revert of a write whose restored value is the guard's value holds the
  change when `refused_when` finds a record: bucket `refused-by-odoo`,
  reason `Odoo refuses this: "<message>" (account.journal 5,
  restrict_mode_hash_table back to off)`, with the other fields of the same
  write named as held with it. `account.journal` 16 and 18 carry the one
  guard so far: "secure posted entries with hash" cannot be turned off once
  a posted entry of the journal carries a hash (16: a
  `secure_sequence_number`; 18: an `inalterable_hash`). Before such an entry
  exists the revert is planned as before. If the look fails the plan notes
  it and Odoo decides at apply. (t/161; live t/162 on 16 and 18, in Odoo's
  words.)
- An action entry may carry `undo_when: { field, note }`: a revert that
  undoes it on a record whose `field` is set adds `note` to the undo's
  line. `hr.payslip` `action_payslip_done` names `action_payslip_draft` as
  its undo and notes, for a payslip with an entry (`move_id`), that the
  undo leaves the entry in place and that an instance whose record rules
  lock a done payslip with an entry refuses it as an access error. hr18's
  four such rules (`ir.rule` 477 to 480, global, write and unlink, no
  xml id, made by hand on 2026-10-27) are that instance's configuration,
  not the payroll module's: the undo is planned, and Odoo's refusal at
  apply is the answer.
- The records Odoo makes beside a created row are named. A behaviour
  file's effect `on: create` may carry `creates:` (the list an action
  carries: `model`, `link`, and `removed_with: record` for a record Odoo
  deletes with its parent) and `creates_evidence`. Apply reads the highest
  id of each listed model before the first create of the model, and after
  each create names the records above it that the session's login made,
  moving the mark up so the next row is not given them. They are kept
  as `created` on the journal change, shown by `oom-ops show` under the
  change, and listed in the result's `custom` as a `made alongside` entry
  (`made: res.partner 42561 (Name)`); a plan of such creates declares the
  reads in its apply scope, and the creates are sent one at a time, not
  in a batch. The revert of the import lists each record as left behind
  (an `effects` line on the unlink, `Odoo made res.partner 42561 (Name)
  when it made this row; the revert does not remove it`, and the
  per-model note) and plans no change to it; a record marked `removed_with:
  record` is not listed. Listed so far: `hr.employee` on 18 (the work
  contact, `work_contact_id`, which stays; the resource, `resource_id`,
  which goes with the employee) and on 16 (the resource only);
  `hr.attendance` on 18 (`hr.attendance.overtime` rows, from the source;
  not run live, `hr_attendance` is not installed on the cluster
  instances). A bare `hr.employee` create made no `resource.calendar` on
  16 or 18: the company's calendar is linked. (t/161; live t/162 on 16
  and 18.)
- The applicant's Send Interview window (`survey.invite`, method
  `action_invite`, from `hr.applicant` `action_send_survey`) is listed in
  the `hr.applicant` behaviour file, with the applicant set from the
  record (`default_applicant_id`) and the mail layout the button sets, so
  `core.wizard` reaches it without a hand-built context; it and the
  `survey.survey` window name what they make (`survey.user_input`, one per
  person not already invited, and `mail.mail`), so the run names them and
  a revert lists them. From the source; not run live (`hr_recruitment_survey`
  and `survey` are not installed on the cluster instances). An attendance
  revert that leaves overtime holding the reverted hours is not
  reproduced: the 18 source recomputes the overtime on `unlink`, and
  skips an employee on a fully flexible calendar.
- A revert's unlink is read back as absence and counts `verified`; an
  undo-write compares what it read back with the values it meant to
  restore, and a field that did not take is named (`unrestored` in the
  journal, `not_verified` in the result).
- A `custom` change is undone by its operation: the class method
  `undo_custom($journal_entry)` returns a change (a `custom` change of
  the same handler, or a plain write or unlink) or `(undef, $reason)`,
  and `revert` adds the change or holds the row with the reason.
  Today: a stock transfer (`stock.net`, `stock.relocate`) is undone by
  the opposite transfer (a transfer that stopped at reserved is undone by
  cancelling its picking; `stock.validate` and `stock.cancel` are refused, a
  validated picking being undone by a return and a cancelled one not at all);
  `stock.dispatch` and `stock.link_stranded` are
  held "undone by a return picking - plan one with stock.return";
  `core.configure` settings, chart and language installs are held (no
  inverse); any other handler without `undo_custom` is held, naming the
  operation (`comms.send has no inverse: the operation defines no
  undo_custom`). The revert
  plan carries `params.reverts` (the journal) and each undo names the
  journal entry it undoes (`undoes`). The 16 package rule applies to
  the opposite transfer too: where the original left a package split,
  Odoo 16 refuses the undo at apply and the change's reason says so.
  `reverse=<journal>` on `stock.net` and `stock.relocate` is the same
  code behind a parameter.

### Runs and approval

Each run folder is a record. `run` writes `run.json` beside `plan.json`
(op, instance, params, fingerprint, buckets, who planned it and when,
when it expires); approve and apply update it; a folder with no
`run.json` is read from the files in it, and gets one
the first time it is looked at. `oom-ops runs` lists them newest first,
with the buckets and who planned and approved each; `--json` gives the
full records. `Odoo::Ops::Runs` is the same thing as a library
(`list`, `get`, `record`, `approve`, `mark_applied`, `mark_reverted`).

States, in order: `planned`, `approved`, `applied` (every change applied,
held or skipped), `failed` (the apply ended on a change that failed, or
left changes not attempted, and applied none: `resume` is the way
forward), `partly-applied` (some changes applied, then one failed or was
not attempted: `resume` again), `nothing` (the plan had nothing to apply,
every row held or skipped: the run is closed when it is planned, so it is
not live and `runs` leaves it out unless asked with `--all` or `--state
nothing`; `approve` and `apply` of it say so and exit 0 without a write),
`withdrawn` (a planned or approved run ended with `withdraw`), `closed` (a
`failed`, `partly-applied` or `partly-reverted` run ended with `runs close`;
listed only with `--state closed` or `--all`),
`reverted` (a revert
run names the run it undoes; it is marked when that revert applies
and at least one of its changes was applied and none was held or failed),
`partly-reverted` (a revert applied some changes and held or lost others;
the revert run's `held` lists the reasons). A `resume` of a revert carries
on the same undo: its run names the run it undoes (`reverts`) and the run it
resumes (`resumes`), and when it leaves nothing failed the original is
marked `reverted` (`partly-reverted` when a change stays held) exactly as if the
revert had applied at once, and the revert run it finished ends `applied`
(`resumed_by`). A revert whose changes were
all holds (a sent email, say) undoes nothing: the run it names keeps its
state and the revert run records `outcome: held` with the reasons. Every
revert run records its `outcome` (`reverted`, `partly-reverted`, `held`,
`failed`). Two more are worked out when the record is read: `expired` (a
planned or approved run past `expires`, 24 hours after planning unless
`plan_ttl` in the config says other seconds) and `superseded` (a later
plan of the same op, instance and params exists; `expired` wins when
both hold). A superseded run can still be applied: the state tells a
person there is a newer plan.

`oom-ops approve --plan P [--note T]` checks the plan's fingerprint and
instance against the config and records `approval: { at, by, note,
fingerprint }`; `by` is the config's `actor`. `apply` then needs it.
Refusals, all `refused`: `unapproved` (no approval, or a folder with no
run record), `approval-stale` (the plan being applied is not the one
approved), `expired`. They come after the Runner's own refusals
(read-only, instance, already applied) and before anything is sent. A
program calling `Odoo::Ops::Runner->apply` is gated the same way and
approves first: `Odoo::Ops::Runs->approve_plan($dir, $plan, by => ...)`
(it creates the folder's record from the plan when there is none).

`approval = none` in the config turns the approval requirement off
(`required` is the default). Expiry still applies to a folder that has
a record. The offline tests set `approval = none`; the live tests keep
the default and approve through the API (`t/96` also through the
command line).

### Repeat-safe requests

A caller that may send the same request twice (an offline queue flushing on reconnect, a retried background job) gives a key, and a repeat is answered with the first result. The key is the caller's own name for the request, up to 128 printable characters, made by the caller (a UUID made on the device, say) and never derived by OOM. It goes as `--idem KEY` on `oom-ops run`, `apply` and `approve`, as `idem => KEY` in the library (`Odoo::Ops::Service`, `Odoo::Ops::Client::Daemon`) and as `idem` in a daemon request. It belongs to a write operation: a read, an operation applied at once, `--check`, `revert` and `resume` refuse it (`usage`).

The registry is the `.idem` folder of the `runs_dir`: one owner-only file for each (instance, login, key), naming the run the key made, and the run's own `run.json` holds `idem` (`key`, `owner`, `request`). `request` is a digest of the operation and its checked parameters. A request is answered by what the key already made:

- **Same key, same operation, same parameters, the run still open.** The answer is that run's plan, and no new run is made.
- **Same key, the run applied (or failed, or partly applied).** The answer is the result again, with nothing sent to Odoo.
- **Same key with another operation or other parameters** is `refused/idem-mismatch`, naming the run the key belongs to. A key means one request. The same holds for `apply` and `approve` named for a run other than the key's.
- **Per login.** A key from one login never answers another login: the owner is the login the request runs as (a session credential's, the Odoo user it belongs to).
- **Expiry.** A key is kept as long as its run is kept. `runs close`, `withdraw` and the removal of the run folder free it, and a free key makes a new run. A caller keeps its keys at least as long as it may retry.
- **Two at once.** The key's file is locked while a request holds it, so two requests with one key are answered one after the other: the second finds the run the first made.

`apply` and `approve` take the key too: the first use binds it to the run being worked on (the run already made with it, or this one), and a repeat of an apply answers the applied result with `repeat: 1`, a repeat of an approve the approval record.

A daemon request with phase `run-apply` (below, "oomd") requires the key, and the key binds all of it: a repeat answers what the first request answered, whichever step it reached, and nothing is planned, approved or applied again. A key first bound by a `run`, `approve` or `apply` is `refused/idem-phase` for `run-apply`, naming the phase it was bound to, so the one-request and the three-request ways never share a key. The registry's file names the phase that bound the key (`phase`; an older registry file has none, and its key is named as bound by a run, approve or apply).

The facts are stated. The answer says `idem: KEY` and, when it is a repeat, `repeat: 1` (`oom-ops` prints both lines, and `--json` carries them as `idem` and `repeat`; a library or daemon answer has them beside `kind`). The audit records the key on the `command`, `plan`, `approve` and `apply` lines (`idem`, and `repeat` on the `command` line): it is not a secret, and it is the caller's name for the request.

The key is not a duplicate check on Odoo's data. A record made outside OOM, or by a run without the key, is not found by it. A caller that also wants a field-level guard uses `unique_by`.

### Large values

A plan and its journal keep every value of a change, so a receipt photo's base64 would sit in `plan.json` and the journal for as long as the run is kept. A value over `blob_min` (a config key, bytes, default 65536), and every `datas` and `raw` value of an `ir.attachment` whatever its size, is written once to `blobs/<sha256>` in the run folder and replaced in `plan.json` and the journal by `{ "blob": "sha256:<hex>", "bytes": N, "type": "base64" }` (`type` is `text` for a value that is not base64). The values of the plan's params are held the same way. The plan's fingerprint covers the digest, so a changed blob is a changed plan.

- **Apply** reads each blob back and checks its digest and size before it sends anything; a missing or changed blob refuses the apply, `refused/blob`, naming it. The journal holds the same references, written after the blob is on disk.
- **Mode.** The folder `blobs/` is 0700 and each blob 0600, so a blob goes with its run: `oom-ops runs close --purge` removes the blobs of the run it closes, and removing the run folder removes them with the rest. `oom-ops show RUN` lists a run's blobs by digest and size, never their content. The plan, the journal, the audit and everything `oom-ops` prints carry no blob content (a difference between two long values is printed as its length).
- **Revert.** An attachment's revert is a delete, so it needs no blob: a create is compared with its after-image without the fields held as blobs. A write that replaced a large value keeps the old value as a blob in the same way, and the revert reads it back to put it there.
- **The daemon and the library** share the runner, so they behave the same.
- **Not done here.** A blob is not streamed from the caller to Odoo without a copy at rest: the copy in the run folder is what lets an approved plan be applied later. A caller that wants no copy at rest sets `approval = none` and removes the run after the apply. `core.attach` given a path keeps the path, size and SHA-1 of the file in its plan and reads the file again at apply, so its plan holds no bytes at all; given a file value ("File parameters") its bytes are a blob.

### What the command line prints

`oom-ops --help` lists every command with one line each, says that
`list` names the operations, that `describe <op>` gives their
parameters (the `--set` keys of `run`), buckets and holds, and that
`matrix` says what is known per series, and states the exit codes:
0 ok; 1 refused or failed; 2 usage or config; 3 apply stopped before the end
(`doctor` has its own: 0, 1 a warning, 2 a failure). `oom-ops <command>
--help` prints that command's help and exits 0; the config is read only
when the command runs.

`list --conf F` marks each operation, and then each `core.action` method, `applies` or
`not applicable here (module X)`; `describe <op> --conf F` says the same of one
operation (see "What the installed modules decide"). `describe <op>` prints, beside the parameters and scopes, the `buckets`
a plan of a write operation sorts rows into and the `holds` that wait
for a person, each `{ name, meaning }` in one line; a read declares the
keys of its `fields` block instead. A name may carry a placeholder
(`held-<kind>`, `new-<model>`) for the part the code fills in.
`t/44-cli-ergonomics.t` fails an operation that declares none, and
`t/99-declared-buckets.t` (whole suite, `scripts/run-tests.sh`) fails a
bucket or hold that any offline test plans and its operation does not
declare. An operation whose names cannot be listed declares
`buckets_from => 'dynamic'`; none ships with that.

`run`, `revert` and `resume` print a plan the same way:

```
plan 20261015102350-mailing.send  (mailing.send on local16, series 16)
  will write  1    send: 1
  skip        0
  hold        0
notes:
  audience now: 5 reachable address(es) of 5 subscription(s); 0 opted out, 0 blacklisted
  a send cannot be taken back
then: oom-ops approve --conf C --plan P
      oom-ops apply   --conf C --plan P
```

`will write` counts create, write, unlink, call and custom changes;
`skip` the skips; `hold` the holds; each line lists its buckets with
counts. A change may carry a line of its own, and the summary prints each under
`changes:` as it stands: the state operations say what moves,

```
changes:
  sale.order 135 (S00134): draft -> sale
```

and `core.archive` says `res.partner 189 (Name): active -> archived`. The
same lines are `lines` in `--json` and in the plan summary
(`Odoo::Ops::Plan::summary`); a change that carries a `line => '...'` gets
it printed verbatim, so any operation may add one. A plan may add support rows beyond its inputs (a tag made for
the contacts that carry it): they are inside `will write` and shown on an
`of which` line, so `will write + skip + hold = input rows + support`.
The `side effects: N standing, M suppressed by context` note is followed by
one `  standing: <text>` line for each effect that stands (the behaviour
file's effect text, once each), so the person approving reads the consumed
sequence number or the cancelled delivery without running `oom-ops show`;
`--json` carries the same effects in the plan, and `show` prints them as it did.
Held rows print their bucket, key and reason, ten at most and then `and
N more (oom-ops show ...)`. When `will write` is 0 the summary says
`nothing to apply`, prints neither command, exits 0 (a hold is not an
error) and the run's `run.json` carries `nothing_to_apply: 1`; a caller
reads the flag. `--json` prints the same as one object (`will_write`,
`skip`, `hold`, `buckets` as ever, `by_group`, `notes`, `lines`, `held`,
`nothing_to_apply`, `support`, `plan`, `run_id`, `fingerprint`).
`--check` plans and prints without recording a run: no folder, no
`plan.json`, no commands to apply it. On a read, `--check` prints the rows
and keeps no `report.json`; the config key `record_reads = 0` does that for
every read (default `1`: a read is registered like a write, and leaves its
folder, unless `record_reads = 0` or `--check`; the folder is the registry's,
not the reader's to open).

**Secret report fields.** An operation may declare `secret_fields`, a list of report keys that are secrets (`pay.payable` declares `access_token`, pay-54; `pay.link` declares `url` and `access_token`, shop-62, as a write's `secret` that the result lists by key and never by value). The caller's answer (`oom-ops` standard output, a library or daemon reply) keeps them. The `report.json` the run keeps is written without them, and the audit's `read` detail never holds a report value, so no file a run writes holds one. A test runs the operation and searches every file under the runs directory and the audit log for the value. The field is for the caller, who must keep it server-side. A read prints one stderr line, once per
invocation: `fields (what each row key means): oom-ops run <op> --schema
--conf <conf>`. `oom-ops run <op> --quiet` drops that line (it was chosen over
printing it once per run directory, which needs state kept between calls and
still surprises the second reader); `--json` never prints it, since its
document holds the `fields` block itself. The hint is not part of the answer:
it is written after the answer has been flushed, so the two streams read
together give the answer and then the hint. With `--json`, `oom-ops run` and
`oom-ops apply` write nothing to standard error that belongs in the answer: a
note the screen prints there (`applied. Verify against Odoo itself; journal:
...`) is `hints` in the JSON document, and standard error keeps what is a
warning (a violated or unchecked invariant, an error).

`oom-ops run` of a write prints the plan as text, and `--json` gives it as JSON for a script to parse; a read prints its rows as JSON either way.

Which stream carries what: `run` of a write, `revert` and `resume` print the
plan summary (or, with `--json`, one object) on stdout; a read prints its
rows there. `apply` prints the result on stdout and `applied. Verify ...` and
any `INVARIANT` lines on stderr. `approve` prints `approved. Apply with: ...`
on stdout and then the approval record; `approve --json` prints the record
alone. An error is `oom-ops: kind/code: message` and a `fix:` line on stderr
(with `--json`, `{ "error": { kind, code, message, fix } }` on stdout alone);
`code` is never null: a usage error carries `usage`, and any error with no
finer code repeats its kind. `docs/AGENT-GUIDE.md` has the table.

What each kind means: `usage` is the caller's mistake in the command line or
the parameters themselves (a missing parameter, two that exclude each other,
a value of the wrong shape), and every parameter usage error carries the fix
`oom-ops describe <op> lists the parameters`. A refusal that is about the data or the parameters,
and not the config file, is `usage` too, each with a fix that matches its
message: a one2many field in a row of `core.import` (`load <model> with its own
import: oom-ops describe core.import`), a text field as key (`use a char,
integer or many2one field as key`), a rows file or mapping that cannot be read or parsed. `refused` is a thing that was
named correctly and cannot be had or done: a record that does not exist
(`unknown-mailing`, `unknown-list`, `unknown-contact`, `unknown-tag`,
`unknown-product`, `unknown-lot`, `unknown-record`, each with the command that
lists what does exist), an archived mailing read without `archived=1`
(`archived`), a file that would be overwritten (`exists`: `core.report`,
`core.fetch` and `core.skeleton` with `out=` refuse a reprint onto a file
that is there, exit 1, fix `pass --set overwrite=1`; a wrong call stays
`usage`), a gate (`unapproved`, `expired`, `state`). `config` is a file
(the connection config, a credential file, a behaviour or profile, the
transport) that is wrong; `fault` is Odoo saying no; `transport` is no usable
answer. An id with no row behind it is a refusal, exit 1, never a usage
error.

The behaviour effects of a plan (what Odoo does beside the values) are
stated once per model at the top of `plan.json` (`effects: { model => [
{ effect, evidence, requires?, changes, suppressed } ] }`) and each change
carries only `effects_ref`; `show` prints them. The seal (the
fingerprint) covers the changes, not this commentary.

`apply` prints the counts and what was made, and `result.json` carries the
same: `created`, `written` and `unlinked` as `{ model => [ids] }` in
journal order, and `custom: [ { key, kind, returned, created } ]` for each custom
change done (`created`, `[ { model, id, name, state } ]`, is there when the change made
records: a `core.action` or `core.wizard`, and the picking of every `stock.transfer`). A custom
change that made a record also puts its id in `created` beside the creates, so a caller finds a
transfer's picking in `created{'stock.picking'}` and need not know the path into `custom`.
`--json` prints the result object.

A change that fails says why on the screen, under the counts: one line
`failed: <model> <id or key>: <Odoo's message, its first line>` per failed
change, then `fix: remove the cause, then plan the rest: oom-ops resume
--journal <run>/journal.jsonl --conf <conf>`; where the message is Odoo's state
rule on a delete (a purchase order must be cancelled before it can be deleted)
a second line says the record must be cancelled first. The journal still
carries the message, and `--json` carries `failed_changes: [ { seq, key,
action, model, id, message, code } ]` beside the counts (`code` when the
change was refused with one, such as `not-yours`). An apply that stops on a
failed change carries them in every form of its answer: the result object of
the library (`failed_changes`, and `to_hash`), the `--json` document, and the
result an `oomd` request answers (`result.result.failed_changes`, and the
client's result object). `message` is Odoo's own text, whole, as the
journal's `error` holds it (the journal's `error` also has `kind`,
`category` and, for a refusal, `code`: a change whose precondition did not
hold at apply is `refused` with code `stale`). The run's own kind is the caller's to
name: OOM says `failed` in the counts and `stopped_by`.

A change whose answer never came. A write change (`create`, `write`,
`unlink`, `call`, `custom`, `route`) whose request was sent and whose
answer did not come back (a read timeout, or a connection closed after the
request was written) is `unknown`, not `failed`: Odoo may have made it. The
transport says which: a failure to connect, to pass TLS, or to finish writing
the request is not sent, and anything after (a timeout waiting to read, a
closed or reset connection, an unreadable answer, an HTTP error from a proxy
in front of Odoo) is sent. The journal entry has `outcome: unknown`, `error`
with `kind: transport` and the transport's words, and `reason: the request
was sent and no answer came; Odoo may have made this change`. The run stops
there, as for a failure, whatever `--continue-on-error` says. The screen
prints `unknown: <model> <id or key>: <words> (<reason>)` and a `fix:` line
naming `resume`, and the result carries `unknown_changes: [ { seq, key,
action, model, id, message, reason } ]` beside `failed_changes`, and
`counts.unknown` beside `counts.failed` (the key is there only when a change
is unknown, so the counts of any other run keep their shape), in the library's
result, the `--json` document and the answer of an `oomd` request. The
run's state counts it as lost: `failed` or `partly-applied`, as for a failed
change. An answer Odoo gave (a fault, a refusal) is always `failed`; so is a
read-back that failed after a write that was answered. The client never
sends a write again once its request may have left: its retry ladder
walks again only for a read, or for a write that the transport says was not
sent. A batch of creates (`--batch`) that gets no answer is journalled unknown
change by change, and none is made again one at a time. A write whose transport
does not say whether the request left is not sent again and is reported
`failed`.

A read prints `rows` first. Its `fields` block (what each key means) is
printed with `--schema` or `--set fields=1`, and always with `--json`;
`report.json` keeps it.

`oom-ops withdraw --conf C --run ID [--run ID ...] [--note T]` takes several
runs (repeat `--run`, or a comma list), printing one line each; a run that
cannot be withdrawn is named on stderr and the exit is 1 after the others are
done. It ends a `planned` or
`approved` run (also one worked out as `expired` or `superseded`) that
will not be applied: state `withdrawn`, `run.json` records `withdrawn: {
by, at, note }`, `runs --state withdrawn` lists it, and `apply` refuses
it by name (`refused/withdrawn`). `runs` also takes `--actor` (who planned or
approved it: the applier is recorded as the operating-system user that ran
`apply`, which says nothing about who decided the run, so `--actor` leaves it out), one filter per role (`--planned-by`, `--approved-by`,
`--applied-by`; `--actor` is the union of the first two; `Odoo::Ops::Runs->list`
takes the same keys) and `--record model:id` (the run touched that
record: from the journal for an applied run, from the plan's changes for
the others), and shows a `TOUCHED` column of up to three `model:id` pairs
then `+N`.

`oom-ops runs close --conf C --run ID [--run ID ...] --reason TEXT [--json]`
ends a run OOM cannot finish and the caller will not. It records `state:
closed` and `closed: { by, at, reason, was }` in `run.json`, `was` being the
state it left; the folder, the journal and the `TOUCHED` column stay as they
are, and nothing goes to Odoo. It is allowed from `failed`, `partly-applied`
and `partly-reverted`. From `planned` or `approved` it is refused `state` with
a fix naming `withdraw`; from `applied`, `state` with a fix naming `revert`;
from any other state, `state`. An unknown run is `refused/unknown-run`; an empty
`--reason` is `usage`. `runs` leaves a closed run out unless `--state closed` or `--all`
asks, and `apply`, `resume` and `revert` of it are refused `closed`, with the
reason in the message. Several runs are closed one line each; a run that
cannot be closed is named on stderr and the exit is 1 after the others are
done. The reason is the record of the decision; closing does not check
whether `resume` could have finished the run, and it does not change the run
a closed revert was undoing.

An error prints as `oom-ops: kind/code: message` and, when there is
one, `fix: what to do` on the next line (`Odoo::Error` has a `fix` slot
beside `kind`, `code`, `message`). Refusals of the runner, the runs
registry and the command line carry one: an unapproved plan names the
approve command, an expired, stale or withdrawn plan says to plan again
with `oom-ops run <op> ...`, an unknown operation points at `oom-ops
list`, an unknown parameter at `oom-ops describe <op>`. With `--json`
the error is `{ "error": { kind, code, message, fix } }` on stdout with
the same exit code.

## Configuration

Over `xmlrpc`, a method that answers nothing is done, not failed. Odoo runs an object call in its own transaction, commits it, and only
then marshals the answer; a method that returns `None` (`button_cancel`, `account.payment` `action_post`) therefore makes its change and
then the endpoint fails with `cannot marshal None unless allow_none is enabled`. OOM reads that one fault, on `object` `execute_kw` of a
method that is not a read, as the call having run with no answer (`undef`, as JSON-RPC answers `null`); the call is never made again, and
the Runner journals the change with `answered: none (over XML-RPC Odoo cannot marshal an empty answer; the call ran)`. The proof is the
change's read-back (`verify`, or the state the operation reads); a `call` change with neither is reported as not verified, with that
reason, not as proven. The same fault from a read method, with other text, or from another service stays an error. Commit order read in
the Odoo source on 16.0 and 18.0 (`docs/MAPPER-SPEC.md` section 9); live proof in `t/185-marshal47-live.t` (`docs/TEST-RESULTS.md`).

`key = value` file (`perldoc Odoo::Ops::Config`); unknown keys are
refused, so a typo cannot silently change behaviour. `transport` is `jsonrpc` (default), `xmlrpc` or `json2` (Odoo 19
and later, `/json/2`; the key file must hold an API key, a password is
refused, and the transport refuses a server older than 19 before sending
any credential). Over json2 a `Model->call` with positional arguments
beyond the ids is refused by name: pass them as keywords. The API key lives
in its own file, mode 600, referenced by `api_key_file` (or, with
`credential = password`, the password in `password_file`, same mode; see
"Credentials"). `runs_dir`
is where each run gets its folder (`<UTC stamp>-<op>/`), holding the
plan, `run.json`, journal, result and `audit.jsonl` — one line per RPC call,
never payload, never key. `approval` is `required` (default), `self` or
`none`: `self` is the same gate and lets a workflow tool (`oom-mailshot`)
record the approval of the plan it has just made, as the actor, so that one
call plans, approves and applies; `oom-ops` itself treats it as `required`.
`mailcatcher` (optional) is the URL of a mail catcher's JSON API
(`http://127.0.0.1:8025`, Mailpit) that `oom-mailshot` reads to show a test
mail; a development aid, never a target. `oom-ops doctor` reports it as
`config.mailcatcher`. `record_reads` is `1` (default) or `0`: whether
`oom-ops run` of a read leaves a run folder with its `report.json`. `plan_ttl` is how many seconds a
plan stays applicable (default 86400). `blob_min` is the size in bytes over which a value is kept once in the run folder (default 65536; "Large values").
`max_inline_bytes` caps the bytes `core.report` returns in one report when it is
asked `inline=1` (default 10485760, 10 MiB); a larger document is
`refused/too-large`.
`max_input_bytes` bounds every file or body an outside party can supply, before any parser sees a byte (default 67108864, 64 MiB; "Bounded input").
 The audit keys (`audit_log`, `audit_syslog`, `audit_syslog_facility`, `audit_level`, `audit_required`) are described under "Audit".
 The cache keys (`cache`, `cache_dir`, `cache_ttl_version`, `cache_ttl_fields_stamp`, `cache_ttl_stamp_denied`, `cache_ttl_fields_unstamped`, `cache_stamp_conf`, `cache_ttl_session`) are described under "Speed" and "oomd", and `data_cache` and `data_cache_max_mb` under "Data cache".
 `field_policy` (a YAML file of fields the config never reads, mode 0600 or 0640) is described under "Field policy".
 The pack keys (`pack_dirs`, `pack`) are described under "Packs". `namespaces` (a comma list of extra operation namespaces, as `ODOO_OPS_NAMESPACES` gives them; the registry reads the config's, then the environment's) is described under "oomd", "Reloading". `act_as_conf` names the service credential of an operation that acts for a person, described under "Acting for a person". `pay_settle` (`on`, the default, or `off`) turns off the pay pack's `pay.settle`, a payment recorded with no person, described under "Acting for no person". The keys of a daemon's config (`workers`, `max_requests`, `shutdown_deadline`, `socket`, `log`, `credentials`, `act_as`, `warm`, `warm_models`, `warm_timeout`, `pack_check`) are described under "oomd".

## Field policy (`field_policy`)

A config can name fields that OOM never reads. `field_policy = <path>` points at a YAML file of mode 0600 or 0640 (any other mode is a `config` error naming the file and the mode):

```yaml
deny:
  hr.employee: [identification_id, ssnid, passport_id, private_street, private_email, bank_account_id]
  hr.payslip.line: [amount, total]
  "*": [password, api_key]       # every model
reports: [hr_payroll.report_payslip]
```

A model name is exact and `*` is every model. A field name is exact; a trailing `*` is a prefix (`private_*` matches `private_street`). `id` is never denied. `reports` names reports `core.report` refuses. Anything else in the file (a key other than `deny` and `reports`, a model that is not a string, a field list that is not a list of strings) is a `config` error naming the file and the line, and nothing connects. A config without the key has no policy and behaves as it always did. `oom-ops doctor` reports the file under `config.field_policy`.

The check sits in `Odoo::Client::execute_kw`, before the transport is called, so no operation and no generic call goes round it, in process or in `oomd` (the daemon's workers build their clients from the same config). It is fail-closed. It refuses with `refused/field-denied`, naming the model, the field, the method and the policy file, never a value, before anything is sent:

- `read`, `search_read`, `search_fetch`, `fetch` (17+, whose list is `field_names`), `web_read` and `web_search_read` naming a denied field (a `specification` is checked key by key, nested ones included). With no field list, or an empty one, the model's field names minus the denied ones are asked for: Odoo is never asked for "all fields". A policy that denies every field leaves `id`.
- A domain anywhere: the first argument of `search`, `search_count`, `search_read`, `read_group`, `formatted_read_group`, `web_read_group` and `web_search_read`, and the `domain` keyword of any call, leaf by leaf (`|`, `&` and `!` skipped). A dotted path is checked hop by hop through the relations in `fields_get`, against the deny list of each hop's model, and an `any` sub-domain against its comodel. An `order` naming a denied field is refused too.
- `read_group`, `formatted_read_group` and `web_read_group` grouping or aggregating a denied field (grouping or summing would let a denied value be inferred). A `read_group` with no field list, which Odoo takes as "sum every numeric field", names only the numeric fields that are not denied.
- `export_data` and `onchange` on a model that has any denied field (`onchange` returns field values under a spec OOM does not read, so it is refused rather than checked).
- `create` and `write` with a denied field in the values (the commands of a one2many or many2many are checked against the comodel). OOM cannot make the before-image of a field it may not read, so `core.set` is refused at plan time, as `core.make` is (it asks the policy when it plans).
- `core.fetch` and `core.attach` read `ir.attachment`; a policy that denies `datas` (or `raw`: the two are the same bytes, so denying either denies both) refuses `core.fetch` with no special case.
- `core.report` is a rendered document, not a field read: the policy's `reports` list names the reports it refuses (`refused/report-denied`), and `doctor` names them.

What it does not cover, plainly. `name_search` is allowed: it returns display names, which the policy does not cover. Every other method passes, because OOM cannot know what an arbitrary method returns (`default_get`, `copy`, a button, an action): the behaviour files (`behaviours/`) are the list of the methods OOM calls. `fields_get` metadata (names and types) is not a value and is never refused. The policy refuses; it never blanks a value. There are no per-record rules and no default policy.

`Odoo::Client` offers `denied_fields($model)` (the denied names of a model), so an operation that chooses fields for itself can skip them instead of being refused, and `check_policy($model, $method, \@args, \%kw)` to ask without calling. A daemon client (`Odoo::Ops::Client::Daemon`) whose config names a policy sends nothing to a daemon that does not report the same `field_policy` in its health answer (`refused/policy-mismatch`); when it falls back in process the call runs under the policy as any other.

## Speed: what a cold process pays

A program that starts a new process for each call (a web page, a cron job, `oom-ops` itself) pays for everything OOM would otherwise keep: loading the operation modules, the version probe, `authenticate`, TLS and `fields_get`. Odoo checks an API key with a deliberately slow hash, so `authenticate` is the largest single item. OOM remembers what it can between processes and asks Odoo again only when the answer may have changed.

- **The operations.** `Odoo::Ops::Registry` reads an index of operation name to module (`lib/Odoo/Ops/registry-index.json`, written when the package is built by `scripts/build-registry-index.pl`) and loads only the module of the operation it runs. `oom-ops list`, `describe` and `matrix` load them all. A namespace the shipped index does not cover (the config's `namespaces`, `ODOO_OPS_NAMESPACES`, a function pack) is scanned once and its index kept in the cache directory; it is checked against the modules' names and times on every start, so an added or changed module is seen. A name no index holds is looked for by scanning every namespace, and `oom: operation index does not hold the name asked for; scanning every namespace (slow once)` is printed once on standard error.
- **An extra namespace costs nothing on a cold or read-only cache (perf-51).** An embedding program that names its own operation namespace (`namespaces`, `ODOO_OPS_NAMESPACES`; the BOOM Lab's `odoo_packs`) ships the index of it beside its modules, so the first process, a process with no cache directory and one whose cache directory cannot be written scan nothing. Write it when the modules are built or installed, with the program's `lib` directory (the one on `@INC`) as the argument: `perl scripts/build-registry-index.pl --namespace LzLab::Ops::Crm --lib apps/oom-crm/lib` writes `apps/oom-crm/lib/LzLab/Ops/Crm/registry-index.json`; the BOOM Lab runs it once for each namespace its `apps/*/lib` directories hold (here the app `oom-crm`, whose modules are `LzLab::Ops::Crm::*`), and ships each file with its app. The file names the namespace, its operations, and a signature: the names, sizes and times of its module files. The registry reads it before the cache directory and uses it only while the signature is what the files give now, so it must travel with the modules with their times kept (`cp -p`, `rsync -t`, a package, a container layer) and be built again after any change to one of them; a stale or unreadable file, or one for another namespace, is ignored and the namespace is scanned as before. The package's own index (`registry-index.json` beside `Registry.pm`) answers first, the program's second, the cache directory's third. Where a scan is still needed, a module that declares its operation name as a literal (`sub op_name { 'x.y' }`, with or without `($class)`) and says `use parent 'Odoo::Ops::Operation'` is not compiled: the name is read from the text. A module the reader is not sure of is compiled, as it always was: its name appears anywhere else in the text, it holds a here-document or a quote-like string over several lines, its name is computed or inherited. The index builders compile everything, so an index is what the modules answer. Offline: `t/188-registry-program-index.t`.
- **What a read loads (perf-51).** `require Odoo::Ops::Core::Read` (and `core.get`, `core.group`, `core.check`, `core.report`, `core.reports`, `core.whoami`) loads none of the import, source, zone, date, template or YAML machinery (`Core::Import`, `Source`, `Zone`, `DateTime`, `Template`, `Text::CSV_XS`, `YAML::PP`): they load where a write coerces a value, an import reads a file, or a profile, behaviour, pack or matrix file is first read. `t/187-load-set.t` fails if one comes back.
- **Installed packs are not parsed in every process (perf-51).** The discovery of the packs of `pack_dirs` (each `pack.yaml` parsed and checked, about 100 ms with five packs) is kept in `pack-discover.json` in the cache directory and used while the manifests' sizes, times and content digests, the running OOM version and the names of the model directories the "a pack may not replace core" check compares (the pack's `behaviours/` and `profiles/`, and core's) are as they were. A changed manifest, a model directory added to a pack, or a new release is read again. Offline: `t/190-pack-discover-cache.t`.
- **A key login that has a password pays about a second for each cold check (perf-52); a key-only login does not (perf-53).** Odoo checks an API key given as the password of an RPC call by first verifying the user's own password hash (600 000 rounds of pbkdf2-sha512, 0.8 to 1.5 s measured on 16, 18 and 19) and only then the key (6 000 rounds). The answer is kept in the worker that made it, so a call that reaches a worker without it, after a worker restart or a cache clear, pays the hash again; `common.authenticate` is never cached and pays it every time. A key is made by signing in with a password, so every key login has one, and the password cannot be emptied through Odoo's public ORM on any series (`password` is a computed field whose inverse always hashes; MAPPER-SPEC section 9, perf-52 rows). What skips the hash is **two-factor on the login** (`auth_totp`: Odoo then accepts only API keys over RPC and does not check the password), and **on 19 `transport = json2`** (the bearer route checks the key alone). **Key-only** is the name of the first for a login that no person uses (a connection, a service): the owner's ruling is that such logins need no interactive access, so boom turns two-factor on with a random secret that it generates, confirms once and keeps nowhere. Nobody holds a code, so the login signs in by its key only, never on the web. Measured on lab18 (cold, six fresh processes, `bench-inprocess.pl --cold`, load average 6-7): `common.authenticate` 974 and 1 025 ms for a login with a password and a key, 134 and 128 ms for the same login made key-only. What it costs: no web sign-in (the intent), and minting a key needs an administrator whose config's secret is a password (`credential = password`, or an `api_key_file` that holds the password) to turn two-factor off and on again, which `core.user api-key` with `key_only: yes` and `oom-accounts rotate` do in one run (see "Key-only logins"). **To move an existing connection or service login to key-only:** (1) name it in the accounts file with `use: connection` or `use: service` (or `key_only: on`), with its `password` and `api_key` settings, and run `oom-accounts provision` as an administrator: stage 3 turns it key-only, reading its password file (the identity check), and holds `no-key` if the login holds no unexpired key; or (2) run `core.user` with `{"action":"key-only","login":"L","key_only":"on","password_file":"F"}`; then `oom-accounts probe` (it prints `key cost: ok (key-only)`) and `oom-ops doctor` (`auth.key_cost`: `ok (key-only)`). The consumer keeps its key file and needs no change. A login that still pays the hash is `warn` in `doctor` (`key login with a password: about 1 s per cold check (perf-52)`) and a `WARNING` under `key cost:` in `probe`, never a mismatch (unless the file says key-only). Whether a login holds a password cannot be read over the public API (the field reads empty), so both **measure**: `common.version` for the floor of the host and proxy, then two `common.authenticate` calls with the key; more than half a second over the floor is the hash. Where the login's own two-factor flag is readable (`totp_enabled`, the login reading its own row) `doctor` says `ok (key-only)`. The figures are of one moment on one host, which is why the floor is taken in the same run; a busy host moves them by hundreds of milliseconds, never to the 20-100 ms of a login that skips the hash.
- **The uid.** The uid of an API key is kept per url, db, login and a SHA-256 fingerprint of the key (the key itself is never stored, and neither is anything that gives it back short of guessing it). A new client uses it and skips `authenticate`. The first call Odoo refuses for credentials, access or a missing user record (Odoo's answer to a uid it does not know, read on 16, 18 and 19), while the uid is only remembered, authenticates once and keeps the uid it learns; when that is another uid the call is made again once, and when it is the same the refusal is the call's own and is raised as Odoo gave it. A wrong key has no remembered uid, so `authenticate` refuses it in Odoo's words as before, and a key revoked since is refused the same way at that second step. Only RPC transports with a key do this: a web session carries its own identity, so a `credential = password` or `session` context remembers no uid.
- **The version and the fields.** The server version is kept per url for `cache_ttl_version` seconds (default 300; `0` keeps nothing). `fields_get` is kept per url, db, model, login and language, and used while the state of `ir.model.fields` is the one it was kept at: its newest row (a module installed or a field made adds rows), its number of rows (an uninstall removes them) and its newest `write_date` (an upgrade changes rows in place). The state is three cheap reads, made once per process for every model together, because a read per model would cost what the `fields_get` it saves costs. `write_date` alone cannot serve: Odoo leaves it empty on the rows a module loads (read on 16, 18 and 19, 2026-10-17). The state is shared between processes for `cache_ttl_fields_stamp` seconds (default 5; `0`: every process reads it; "Data cache"). When the state moves, each model is read again when next used. A session keeps the fields of the login it signed in as. A login that may not read `ir.model.fields` (an ordinary user) cannot read the state itself, and the state is a fact about the server, not about the person: `cache_stamp_conf = /path/to/ops.conf` names an ops config whose login may read it, and the state is read through that login for every login. `oomd` does the same with its own connection credential and needs no key. The definitions stay per login: a person's `fields_get` answer is kept under their login, checked against the shared state, and never read for another login. With neither, a login that may not read `ir.model.fields` has no state to check its definitions against, and they are kept by time (next bullet). `oom-ops doctor` reports `config.fields_cache`: the path this login's definitions take, `stamped`, `stamped via <config name>` (or `the daemon's own connection login`) or `by time (<n> s; this login may not read ir.model.fields)`, never a credential.
- **A login with no readable state: the refusal and the definitions are kept by time (perf-50).** Odoo's refusal to read `ir.model.fields` is itself kept, in the stamp file (`{ at, denied }`) and in a resident program's `stamp_memory`, for `cache_ttl_stamp_denied` seconds (default 300; `0` asks every time), so a process does not ask a question it knows the answer to. The login's `fields_get` answers are kept, with no state, for `cache_ttl_fields_unstamped` seconds (default 300; `0` fetches them every time, as before this key). The trade: for such a login a changed schema (a module installed or upgraded, a field made) is seen within `cache_ttl_fields_unstamped` seconds, at once after `forget_fields` (`$model->refresh_fields`), and at once wherever a state is read for it (`cache_stamp_conf`, `stamp_source`, `oomd`), which stays preferred and unchanged. An answer kept with a real state is never taken for one kept by time, nor the reverse. A transport failure while asking for the state is not kept as a refusal.
- **Who a person is (perf-50).** `Odoo::Ops::Acting::person` reads the commercial partner of the person's partner; that answer is kept in `person-<digest>.json` in the cache directory, keyed by url, db, uid and partner id, for `cache_ttl_version` seconds (`0` keeps nothing). It is Odoo's answer read as that person and never a parameter; a read Odoo refuses, or that answers another partner, is not kept. The file holds ids and a time, no key or session id. For a key credential the person itself (`login`, `name` and `partner_id` of its `res.users` row, which a session carries) is kept in the same directory, in `person-key-<digest>.json`, named by url, db and a digest of the key (never the key), for `cache_ttl_version` seconds (perf-51): a new process asks `res.users` nothing. The file holds the uid it answered for; a key whose uid has changed finds a file that is not its own, forgets it and reads again, and a read Odoo refuses (or a row that names no partner or login) is not kept. Offline: `t/189-person-key.t`.
- **A session the program already knows (perf-50).** A program that holds a session id and who it is passes the identity, and `Odoo::Client` then makes no `get_session_info` call: `Odoo::Transport::Session->new( session => $id, identity => { uid => 11 } )`, or `Odoo::Ops::Context->new( credential => { session => $id }, session_identity => {...} )`. Read live on Odoo 18 (lab18, 2026-12-01, `hr.department` `search_read`): with no identity a read makes 3 requests (`get_session_info`, the read, `fields_get`); with `uid` alone, `uid` and `login`, or `uid`, `login`, `name` and `partner_id`, 2 and no `get_session_info`. The least is `uid`. `login` is also needed for the definitions to be kept in the cache directory (they are kept per login; without it each process reads `fields_get`), and `login`, `partner_id` (and `name`) for `Acting::person` to need no read of `res.users`. The identity is the caller's claim and is trusted for who the session is (so never pass one a visitor chose); it is not trusted beyond that: a session Odoo refuses (ended or expired) still fails on the first real call as category `session` (read live, the session ended with an identity given: one request, no `get_session_info`, fault category `session`), and the transport forgets the identity then. `oomd` never takes an identity from a request: it remembers its own (`cache_ttl_session`). The files hold field definitions only.
- **The directory.** `cache_dir` (default `$XDG_CACHE_HOME/oom`, else `~/.cache/oom`) is made mode 0700 and each file in it 0600; a file that is not the caller's, or that group or other can read, is not read. It holds `registry-index.json`, `uid.json`, `version.json` and `fields-<model>-<digest>.json`: ids, names, definitions and dates, never a key, a password, a session id or the value of a field. `cache = 0` in a config turns off the uid, the version and the fields for it (the operation index is not a credential and stays); delete the directory at any time and the next process fills it again. `oom-ops doctor` reports it as `config.cache` (the directory, its mode and the file names, never what is in them) and asks Odoo for the login and the version itself, whatever is remembered.
- **The JSON encoder.** Every answer Odoo gives, and each file OOM reads, is decoded with `Cpanel::JSON::XS` when it loads, else `JSON::PP` (`Odoo::JSON`). The first is native code and decodes the `fields_get` of five stock models (185 KB) in 3 ms where `JSON::PP` takes 140 ms. `JSON::XS` is never chosen: its 4.04 writes a number that has been printed once as a string. `libcpanel-json-xs-perl` is a Recommends of `libodoo-oom-perl`: OOM works without it, on `JSON::PP`, and gives the same results. `ODOO_OOM_JSON=pp` (or `cpanel`) names the encoder instead. What a digest covers is always the text `JSON::PP` writes (a plan's fingerprint, a run's key), so a plan made under one encoder verifies under another, and a plan made by an earlier release still verifies. `oom-ops doctor` reports the encoder in use as `config.json`: its name and version, or `JSON::PP (pure Perl)` with the package that would speed it up. Neither is a fault. When the XS encoder is under a published advisory and the host has no fixed package yet, `ODOO_OOM_JSON=pp` is the switch to use: OOM then decodes with `JSON::PP` (pure Perl, slower, the same results). `oom-ops doctor` also reports `config.deps`, one `info` line of facts: the installed versions of `Text::CSV_XS`, the JSON encoder in use, `XML::LibXML` with the `libxml2` it runs on, `IO::Socket::SSL` with its OpenSSL, and `Template`. OOM keeps no advisory list and judges none of them; the host's package tracker names the advisories.
- **A long-running caller** keeps one client (one `Odoo::Ops::Context`) for its calls: the connection stays open and it signs in once, where a new client for each call signs in each time and, with the cache, only skips that work. A caller that starts a process for each call (a web page, a cron job) can leave the keeping to `oomd` ("oomd", below).

Measured times for a cold and a warm read are in `docs/TEST-RESULTS.md` (`scripts/perf-cold.pl`).

## Data cache (`data_cache`, `max_age`)

A read can be answered from a file, not from Odoo. The data cache is off unless the config says `data_cache = 1` (it needs `cache = 1`, the default). Even then a read is live unless it names how old an answer it accepts.

- **`max_age`** is a parameter (an integer, seconds) of `core.read` and `core.get`, and of any pack operation that declares it and passes it to `Odoo::Ops::Pack->read(..., max_age => $self->param('max_age'))`. Absent or `0`, the read is live: nothing is looked up and nothing is stored. OOM sets no default. A read that names `max_age` accepts an answer that is at most that many seconds behind Odoo, and no more.
- **The signal.** For the model a read is of, the newest `write_date` and the number of records, archived ones counted (one `read_group` with `active_test` off), so a write, a create, an unlink and an archive each move it. The signal is kept in a small file per model, shared by every process of the login, and is read from Odoo again when that file is older than the read's `max_age`. A kept answer is served only if the signal it was filled under is the signal now. Odoo reports `write_date` to the second, so an answer filled less than 2 seconds after the newest `write_date` is not trusted and is filled again by the next read. A read that names `pricelist` (an id, which Odoo prices the read with, as the context key `pricelist`) also depends on the signals of `product.pricelist` and `product.pricelist.item`. A login that cannot read a model's signal gets the read live.
- **What an answer says.** `cached` (1 or 0) on every `core.read` and `core.get` report; when it is 1, `age` (seconds since the rows were read from Odoo) and `checked` (`signal`); when the read had to be live, `live: required`. The audit line of a read carries `cached` and, when cached, `age`, never a row.
- **Held in files, per login.** `<cache_dir>/data/<digest of url, db and login>/`, mode 0700, files 0600. The key of an answer is the url, db, login, model, domain, fields, order, limit, the language, the pricelist and whether archived records are in. One login never reads another's files, and the files of a person are the person's. The files hold rows, so the directory is owner-only and is yours to protect like the keys' directory; delete it at any time. Writes are a temporary file and a rename, so a reader sees a whole file or none.
- **A size cap per login.** `data_cache_max_mb` (default 200): when a login's directory is over it, the oldest answers are removed first. The sweep runs at most every 10 seconds, so the directory can pass the cap by what is filled in that time.
- **Never cached.** A read of these models, or that names one of these fields in `fields`, the domain or the order, is live whatever `max_age` says, and says `cached: 0`, `live: required`: `stock.quant`, `stock.move`, `stock.move.line`, `stock.picking` and `sale.order`; the quantity fields of `product.product` and `product.template` (`qty_available`, `virtual_available`, `free_qty`, `incoming_qty`, `outgoing_qty`); `stock.lot.product_qty`; `account.move` `state` and `payment_state`; `sale.order.line` `state`, `invoice_status`, `qty_delivered`, `qty_invoiced` and `qty_to_invoice`. The list is data in `Odoo::Cache::Data->never_list`. Reservations, availability and order state are live in a checkout; a customer's price is read with `pricelist` and cached for that login and pricelist only, and the caller reads it with `max_age=0` where the answer must be exact.
- **An answer that is not rows.** A pack may keep a value it makes of several calls (the shop pack's price, two `onchange` answers) through `Odoo::Ops::Pack->keep` (as the login) or `service_keep` (as the service credential, an operation that declares `acts_for`), which `Odoo::Cache::Data->answer` serves: the same signals, `max_age`, files and words, the models it depends on named by the pack and the key naming whom it is for. The never-cached list is not consulted there: the pack keeps no stock figure, reservation or order state (the shop pack's stock is read live beside it, `packs/shop/README.md`, "max_age: the data cache").
- **What the signal does not see.** A field computed from another model (a price that follows a pricelist rule, a name of a related record) follows the signal of the model read, which moves when that model's records change. A caller that needs such a field exact at once reads it with `max_age=0`. After the caller's own write, a read with a `max_age` longer than the time since the write can still be answered from before it (the signal is not read again until it is `max_age` old): the caller reads live, or names a `max_age` shorter than the time since.
- **The state of `ir.model.fields`** (the stamp `fields_get` is checked against) is shared between processes for `cache_ttl_fields_stamp` seconds (default 5; `0` makes every process read it), in `fields-stamp-<digest>.json`, so a burst of short-lived processes pays its three reads once. A resident `oomd` keeps its own memory of it for `cache_ttl_version`.
- **`oom-ops doctor`** reports `config.data_cache`: whether it is on, the directory, how many files and bytes it holds and the cap; never contents.

```
data_cache = 1
data_cache_max_mb = 200
cache_ttl_fields_stamp = 5
```

## Audit

A config can ask for one audit trail that every command run with it appends to: a file, syslog, or both. It is set per config, by the config's owner, in these keys:

| Key | Values | Meaning |
|---|---|---|
| `audit_log` | a path | One JSON-lines file, appended to. It is created owner-only (0600) when absent. A file other users can write is refused at load, as a key file is. |
| `audit_syslog` | `0` (default), `1` | Send each line to syslog as well, through `Sys::Syslog`. |
| `audit_syslog_facility` | `user` (default), `auth`, `authpriv`, `daemon`, `local0` to `local7` | The facility. Anything else is refused at load. |
| `audit_level` | `core` (default), `transaction` | `core`: one line per event. `transaction`: the core lines and one line per RPC call. |
| `audit_required` | `0` (default), `1` | A command does not start unless every destination named can be written, and stops before the next call to Odoo if a line cannot be written. |

`audit_required = 1` with neither `audit_log` nor `audit_syslog = 1` is refused at load (`config: audit_required needs audit_log or audit_syslog = 1`). A config with no destination writes the run folder's `audit.jsonl` and nothing else; that file keeps every call, whatever these keys say, so a run folder is complete in itself.

### Who

Every line carries `actor`, the name the calling program gives for the person it serves, and `actor_from`, which of the four sources gave it: `--actor NAME` on the command line (`option`), `ODOO_OOM_ACTOR` in the environment (`env`), the config's `actor` (`config`), or `$USER` (`user`). `--actor` is a global option of `oom-ops`, `oom-mailshot` and `oom-accounts`, and stands before or after the command; `oom-ops runs` keeps its own `--actor` filter (the runs a person planned or approved) after the command, and takes the global one before it. OOM cannot verify a person: the name is the caller's, recorded beside what OOM reads for itself: `os_user`, the Unix user of the process, read from the system and never from the environment; `login` and `uid`, the Odoo login and the Odoo user id once the session has one; `host` and `pid`; `instance`, the config's `name` or else the URL's host; and `db`. A write an administrator makes undoing another login's run also carries `for_login`. Every line of a run of an operation that acts for a person ("Acting for a person") carries that person's `login` and `uid`, `via` (the service login that made the writes) and `acts_for` (`1`); a call line also says `client`, `person` or `service`, whose connection made the call. The identity calls that find out who the person is are lines of the run too, and say `via` and `acts_for`.

### The core events

One line per event, with `ts`, `event`, the fields above, `op` and `run` where there are one, and `outcome`:

| event | When | Also carries |
|---|---|---|
| `command` | every command, when it ends (also when it dies) | `command`, `outcome` (`ok`, `refused`, `fault`, `transport`, `usage`, `config`), `code` for a refusal, `exit`, `ms`, `calls` (RPC calls made), `params`, `idem` and `repeat` when the request had a key |
| `plan` | a plan is written | `buckets`, `input_count`, `models`, `params`, `idem` |
| `read` | a read operation or `--check` reports | `models`, `rows` (a count), `params`; `report` and `bytes` for `core.report` (the report name and the bytes returned or written, never the content); `groups_asked` for `core.has_groups` (the count of groups asked, not which) |
| `approve`, `withdraw`, `close` | the run registry records it | `reason` for `close`; `idem` for `approve` |
| `apply`, `revert`, `resume` | the runner finishes a pass | `outcome` (the run's state), `changes` (done, failed, held), `touched` (each record written as `model:id`; over 200, the first 200 and `touched_count`), `idem` for `apply` |
| `action` | a `core.action` or `core.wizard` change is applied | `model`, `ids`, `method`, `args_count` (a model-level call), `state_before`, `state_after`, `answer` (one line of what Odoo returned), `created` when the action made records |
| `refused` | OOM refuses before calling Odoo | `code` |
| `credential` | a `core.credential` action ends | `action`, `outcome`, `fault_category` for a fault; never a value, nor the length of one |

`list`, `describe`, `guide` and `matrix` without `--conf` make no line, as they touch no instance. A command that ends non-zero with no error of its own (an apply that stopped) is `fault` for exit 3, `refused` for exit 1 and `config` for exit 2; `doctor` is `ok` for exit 1 (a warning in its report) and `fault` for exit 2.

No value is ever logged: no field value, parameter value, row content, password or key. Each event has a fixed set of keys and the trail refuses any other; parameters are logged by name only.

### The transaction level

`audit_level = transaction` adds one line per RPC call, `event: call`, with the fields the run folder's `audit.jsonl` holds (`service`, `model`, `method`, `op`, `outcome`, `fault_category`, `ms`, `fields`, `refused_fields`) and the fields that say who. A report fetched over the web session is a `web` call as in the run folder.

### Syslog

Ident `oom-ops`, `oom-mailshot` or `oom-accounts`, following the program; option `pid`. Priority `info` for outcomes `ok`, `answered` and `applied`, `warning` for `refused`, `err` for `fault` and `transport`. The message is the line's JSON and stays under 4,000 bytes: a `fields` list or a `touched` list that would pass that is replaced in the syslog copy by its count (`fields_count`, `touched_count`); the file keeps the full list. A syslog outside the reach of the user running OOM is what puts the trail beyond that user's power to rewrite it.

### When the audit cannot be written

`refused/audit-unavailable`, naming the destination and the system's words (`cannot open /var/log/oom/hr.jsonl: Permission denied`; `syslog: no connection to /dev/log`). With `audit_required`, it is raised before any call to Odoo when a destination cannot be opened at the start. When a line fails during a command, the change being applied is finished and journalled, the next call is not made, and the run stops as for any failed change; `oom-ops resume` carries on once the audit is writable. The check is made whenever a line is written: at the `transaction` level at each call, at the `core` level at each event (a plain apply writes its line at the end; an `action` change writes one as it is applied). Without `audit_required`, a line that cannot be written is reported once on standard error (`audit: cannot write to <destination>: <reason>`) and the command goes on. Making the destination writable, or taking `audit_required` out, is for the person who owns the config.

### The library route

A Perl program that builds `Odoo::Ops::Context->new( config => ... )` and uses `$ctx->client` goes through the Guard. It gets the same audit, the same levels and the same `audit_required`, and names the person with `actor => ...` passed to `new` (else `ODOO_OOM_ACTOR`, the config's `actor`, `$USER`). `Odoo::Client->new` used directly has no Guard and no audit; the Context is the audited route.

## Credentials

`credential = file` (default) names an API key file, mode 600. A
consumer acting as a signed-in person builds the config in memory
with `credential => 'session', session => $sid` (see USAGE.md, the
session transport); the context then runs every operation as that
person through the same Guard, scopes, plan, journal and audit.

`credential = password` is for a service that has a login and a password
file and no session of its own. The config carries `login` and `password_file`
(a file holding the password alone on its first line, owner-only: a file
readable by group or other is refused, naming the file and never the
content, like the key file and like `core.user`'s `password_file`). The
context opens `Odoo::Transport::Session` with `authenticate` at start, and
every operation then runs as that user over the web session, RPC calls
included; the session is opened again from the file when the session is
gone from Odoo. An API key cannot open a web session on any series (Odoo's web
login takes the password), which is why this strategy exists: `core.report`
renders documents over a web session only. Nothing prints the password and a
journal names the file. A user with two-factor authentication gets no
session (`is_no_session`). `oom-ops doctor` shows the file on
`credential.password_file` and the opened session on `transport.session`.

### A key in memory

A calling program that holds a person's API key builds the context with it and
no key file:

    my $ctx = Odoo::Ops::Context->new(
        config     => $config,    # url, db, login (the service's), audit_log ...
        credential => { login => 'jane@example.com', api_key => $key },
        actor      => 'jane@example.com',
    );

The context authenticates as `login` with `api_key`, and every operation, guard
decision and audit line is that person's: the audit's `login` is
`jane@example.com`, and `actor` is whatever the program passes. The key stays in
the hash and the client. It is in no error message, audit line, plan, journal
or report (`t/62-keys.t` searches the audit, the run folder and the reports
for it). `$ctx->credential_kind` says which credential the context uses:
`api_key`, `password` or `session`. This is the route a lazysite sign-in takes
when it keeps the person's key for the session.

### What a key does when its account changes

Odoo checks an API key on every call: the key belongs to a user, and the user's
own state decides. The facts below were proved with stamped users on a
disposable instance (live 2026-10-17, `t/62-keys-live.t`; Odoo's
`res.users.apikeys` read in the images of 16, 17, 18 and 19). 17 is not probed:
its source for each fact is the 16 source.

| Fact | What Odoo does |
|---|---|
| The user is archived | The key is refused. A login call answers false (OOM raises a `credential` fault: `authentication failed for 'L' on 'DB' (Odoo answered false and gave no reason)`); a client already signed in is answered `Odoo Server Error: Access Denied` on its next call. Odoo's check joins `res_users` on `active` (16 to 19). |
| The user is active again | The same key works again. |
| The user's groups are removed | The key still authenticates; every model refuses it by its rights (`You are not allowed to access 'Contact' (res.partner) records.`), including the user's own key rows. |
| Two-factor is on | The key works for RPC. A password gets no web session (`second_factor`). |
| Expiry | 16 and 17 keys carry none. From 18 a key has `expiration_date`; the wizard's one day is the next UTC midnight. An expired key is refused as above, with no word of the expiry. Odoo deletes expired keys on a schedule: the daily cron "Base: Auto-vacuum internal data" runs `_gc_user_apikeys` (18, 19), so an expired key is still in the table until the cron runs; run on hr18 (18) with no other expired key present, the cron deleted the expired key. A system user can make a key whose date is already past. |
| An administrator deletes the key | Odoo takes the removal only as `res.users.apikeys.remove` over a web session with the identity check; `unlink` over RPC is refused for everyone (access). A new sign-in is refused at once. A client already signed in is refused at once on 19. On 16 and 18 a worker that has already checked that key goes on answering until Odoo's caches clear, so the same client is answered on some calls and refused on others: on 16, of eight keys deleted after a warm-up, five were answered on all six calls straight after and three on some of them; one key was answered ten of ten at 0 s and at 20 s and refused ten of ten at 40 s; on 18, of six, four were answered on all six calls and two on five of six; on 19 all six were refused on every call. Archiving the user clears the caches at once on 16 and 18. |
| The user deletes their own key | The same as an administrator's deletion. |
| A session opened by password | Unaffected by the deletion of a key: it goes on answering. |
| What a user may read of keys | Their own rows: `name`, `scope` (empty for a key that serves any RPC), `create_date`, and from 18 `expiration_date`. There is no field that holds the key. A user sees no one else's rows; an administrator sees everyone's. A user with no group at all may not read the table. |

A process that remembers the uid ("Speed") is a client already signed in: it makes no new sign-in, so
a deleted key does not stop it on 16 to 18 until Odoo's caches clear. A config that must notice a deleted key
at once says `cache = 0`, which signs in on every process.

Revoking a person's access at once therefore archives the login; deleting the key
stops new sign-ins and, on 19, every call. `oom-accounts rotate --api-key`
removes the old key as the user over the web session, and it stops as above.

## Scheduled runs

OOM runs no timer. A scheduler the caller owns (cron, a systemd timer, a CI job) calls `oom-ops`; the config below makes each call run as a login of its own and leave a trail. The caller decides what to run, when to stop, whether to retry and whom to tell.

    # /etc/oom/nightly.conf, mode 600
    url = https://odoo.example
    db = main
    login = svc-nightly@example.com
    api_key_file = /etc/oom/secrets/svc-nightly@example.com.key
    allow_writes = 1
    approval = none
    runs_dir = /var/lib/oom/runs
    audit_log = /var/log/oom/audit.jsonl
    audit_required = 1
    cache = 0

- **A login of its own.** An internal user made for the job (`oom-accounts provision`), holding only the groups the job's operations need. The job reaches what that user's rights reach and no more. Its key is the key of that user.
- **A key file with a duration.** The accounts file gives the account `api_key: { name: nightly, duration: 90 }` (or `expiration: 2027-06-30`, or `expiration: none` for a key that never expires where Odoo allows it) and provision writes `<secrets_dir>/<login>.key`, mode 600. On 18 and later the key carries the expiry date; on 16 and 17 a key has none, and `duration` has nothing to set.
- **`approval = none`, with a trail.** `apply` needs no approval, so one scheduled command plans and the next applies. The plan, its fingerprint, the journal and the read-back stay as for any run, and `revert` is the way back. `approval = self` serves the workflow tools; `oom-ops` treats it as `required`.
- **`cache = 0`.** Each command signs in with the key, so a key deleted or expired is refused by the next command and not answered from a remembered uid ("What a key does when its account changes", "Speed").
- **`audit_log` and `audit_required = 1`.** The job starts only when the trail can be written (`refused/audit-unavailable` otherwise). See "Audit".
- **The actor.** `--actor scheduled:<job>` before the command, or `ODOO_OOM_ACTOR=scheduled:<job>`. Every audit line then carries `actor` (`scheduled:<job>`), `actor_from` (`option` or `env`), the job's `login`, `os_user` and `host`. The run registry records the same name as planner and approver.

A job is two commands (the `run` prints the path of the `plan.json` it wrote):

    oom-ops --actor scheduled:nightly run core.import --conf /etc/oom/nightly.conf --set model=res.partner --set key=ref --set rows=/var/lib/oom/in/today.jsonl
    oom-ops --actor scheduled:nightly apply --conf /etc/oom/nightly.conf --plan /var/lib/oom/runs/<run>/plan.json

What the caller checks afterwards:

- **The exit status** of each command: 0 done; 1 refused or failed; 2 usage or config; 3 the apply stopped before the end.
- **`oom-ops runs --conf C --state applied`** (and `failed`, `partly-applied`) for the runs of the registry; `oom-ops show <run>` for one, with its held rows.
- **The audit lines** of the job: `command` (outcome, exit, calls), `plan`, `apply` (the run state, the counts, the records touched) and `revert`. A line is written for a refusal too.

Before the key expires, `oom-accounts rotate --conf C --accounts F --login L --api-key` (the account keeps a password file: the key is minted over a web session as the user) mints a new key into `<login>.key` (the old one is kept as `.previous`) and removes the older keys of that description. Run it from a schedule at a fraction of the duration (60 days for a 90-day key, say); `oom-accounts probe` prints `key expiry:` for each account, which the caller reads. Only the caller knows how long the key must outlive a slow run.

When the key has expired, or the login is archived, or the key was deleted, the next command ends with `fault: authentication failed for '<login>' on '<db>' (Odoo answered false and gave no reason)`, a `fix:` line naming `oom-accounts probe`, and exit 1, before any write. Odoo gives one answer for the three, and an administrator's `oom-accounts probe` reads which: the login archived, no key of that description held, or the key's expiry against the clock. A plan already made stays applicable for `plan_ttl` seconds; once the key is rotated the caller applies it, or plans again. The live proof is `t/62-keys-live.t`, scheduled section: a stamped login with a key file and `approval = none` plans, applies and reverts an import through `oom-ops --actor scheduled:...`, and the audit lines carry that actor and login.

## Operations

| Op | Kind | What |
|---|---|---|
| `core.check` | read | version, identity; `--set pack=crm` validates the profile |
| `core.doctor` | read | one report on whether the config can do what it claims (`oom-ops doctor`) |
| `crm.inspect` | read | profile check, modules, lead counts by stage/tag/source/team/type — aggregates only |
| `crm.export` | read | leads as JSON lines under logical names (take one before writing) |
| `crm.import` | write | a mapped source → create / update (fill-only) / hold, by exact email/phone match |
| `core.skeleton` | read | a commented Source mapping for a model (`oom-ops skeleton`), as text or written to a file |
| `core.archive` | write | records of any model archived through Odoo's own `action_archive` (see "Archiving and reading back"); `mailing.archive` is the mailing's own |
| `core.unarchive` | write | the mirror: archived records brought back through `action_unarchive` |
| `core.delete` | write | named records of a model whose behaviour file has a `delete:` rule, removed through Odoo's own `unlink` in the states the rule names, with the cascade named; no revert (see "Deleting records") |
| `core.action` | write | one of Odoo's own methods (a button's action) called on records of any model, as the model's behaviour file lists it; the state before and after and Odoo's answer reported (see "Odoo's own actions") |
| `core.wizard` | write | what a button's wizard does: the transient record created with values and the button's context, its method called, the target records read back |
| `core.read` | read | records of any model read back (`search_read`), a many2one as id and label; the plain read, which an import's `--check` is not |
| `core.get` | read | one record by id with plain parameters, a many2one as id and label (see "One record") |
| `core.quality` | read | a data-quality read of one model for before a migration rehearsal: duplicates, empty required fields, dangling many2ones and malformed emails or whitespace, as counts and record ids only, never a value (see "Data quality") |
| `core.set` | write | fields of one record, each `set.<field>` typed from `fields_get`; the plan shows before and after |
| `core.make` | write | one record created from `set.<field>` pairs; a required field with no default is refused by name |
| `core.note` | write | an internal note (subtype Note, no mail) on records of any model with a chatter, through its `message_post`; `note` on `core.set` and `core.import` posts one after each write of the same plan (see "An internal note on any record") |
| `core.user` | write | users and portal users through Odoo's flows: create, password and API key from files, reset, reset-take (a reset link becomes a password), activate, groups |
| `core.access` | write | an app's groups, model access and record rules from its role file (see "Roles"), the stage 0 of `oom-accounts provision` |
| `core.whoami` | read | the identity the connection acts as and the groups that user holds, by name (see "The groups a session holds") |
| `core.has_groups` | read | whether the login the context carries holds each of up to 50 groups, by xml id, as `{ groups }` (see "Whether the person holds a group") |
| `core.credential` | now | your own password changed, or two-factor turned on or off, at once, with nothing planned, stored or echoed (see "Credential changes") |
| `core.attach` | write | files onto any record (path and checksum in the plan, never the bytes); `replace` swaps one of the same name |
| `core.fetch` | read | a record's attachments written to files (0600), checksums compared |
| `core.reports` | read | the reports an instance has for a model, with the `report_name` core.report takes (see "Documents") |
| `core.report` | read | a rendered report (over a web session) or its stored copy written to files (0600), sha1 and pages, per record |
| `crm.tag` | write | add/remove tags on selected leads |
| `crm.assign` | write | set stage / team / salesperson on selected leads |
| `comms.render` | read | a message per selected lead to files + `preview.html` |
| `comms.send` | write | send the rendered files through Odoo's composer (`test=1` first) |
| `mailing.lists` | read | the mailing lists with who is on, opted out and reachable (see "Mailing") |
| `mailing.contacts` | read | the mailing contacts with their lists, opt-outs and blacklisting |
| `mailing.status` | read | how a mailing is getting on, from Odoo's counters, per recipient with `traces=1` |
| `mailing.subscribe` | write | put contacts on a list, opt them out or take them off, from a file |
| `mailing.contact_country` | write | set the country of mailing contacts in bulk, from a file of email and country code |
| `mailing.partition` | read | do the country-filtered parts of one message cover every contact of the lists once, and where a part is cut into slices |
| `mailing.blacklist` | write | add addresses to Odoo's mail blacklist or take them off |
| `mailing.blacklisted` | read | the rows of Odoo's mail blacklist with their reason and the contacts that have the address |
| `mailing.delete` | write | delete a draft mailing, mailing contacts or mailing lists |
| `mailing.create` | write | a mailshot as a draft to lists, or a change to a draft |
| `mailing.test` | write | a test send of a draft to a few addresses |
| `mailing.send` | write | send a tested draft (`now=1` in the apply, or into Odoo's queue) |
| `mailing.process` | write | push Odoo's mass-mailing and mail queues now |
| `mailing.cancel` | write | take a queued mailing back to draft |
| `sale.confirm` | write | a quotation (draft or sent) into a sales order, through `action_confirm` (see "Confirming, cancelling and posting") |
| `sale.cancel` | write | cancel a sale order through `action_cancel`; `draft=1` makes it editable again |
| `purchase.confirm` | write | a request for quotation into a purchase order, through `button_confirm` |
| `purchase.cancel` | write | cancel a purchase order through `button_cancel`; `draft=1` returns it to draft |
| `account.post` | write | post a draft journal entry or invoice through `action_post`; the number is read back |
| `account.cancel` | write | cancel a draft account move through `button_cancel` |
| `account.draft` | write | return a posted or cancelled account move to draft through `button_draft` |

`oom-ops describe <op>` prints params and the exact models/methods the
op may touch; the guard refuses anything else before it leaves.

Selecting leads (`crm.tag`, `crm.assign`, `comms.render`): `tag=NAME`,
`domain=JSON`, `run=path/journal.jsonl` (the leads a run created or
wrote), `ids=1,2,3` — at least one, combined with AND.

## First thing to run (`oom-ops doctor`)

`oom-ops doctor --conf F [--json]` (the read operation `core.doctor`,
which also runs as `oom-ops run core.doctor`) checks a config end to end
and writes nothing. Each check reports `ok`, `warn`, `fail`, `info` (a fact
that is not a warning; the exit code ignores it) or `skipped` with one line a
person acts on; the report ends with a
summary line and the exit code: 0 all ok, 1 a warning, 2 a failure.
`--json` prints `{ checks: [ { name, status, detail } ], summary, series, uid }`.

The checks run in this order, and a failure skips only what cannot run
after it (a skipped check says which failure it waits on):

- `config.*`: the file loads, every key is known (an unknown key is a
  `config.keys` failure, not a thrown error), `url` is `http(s)://host`,
  `db` and `login` are present, `transport` is known, `runs_dir` exists
  and is writable, `config.json` names the JSON encoder in use ("Speed"), `config.deps` the versions of the parsers and libraries OOM binds,
  `allow_writes` is stated (a warning when it is not:
  the config reads only). `config.mailcatcher` is `info` when the key is
  absent (`no mailcatcher key: oom-mailshot test shows mailing.preview's
  rendering instead; on a development cluster add ...`), `ok` with the URL
  when the catcher answers `/api/v1/info` within two seconds, and `warn` when
  the key is set and nothing answers. Adding that one key to a copy of the
  config you were given is allowed, and `oom-mailshot test` may be run again
  after it.
- `config.field_policy`: only when the config names a `field_policy`. `ok` with the file and the number of models, field patterns and refused reports, or `fail` with the reason (a mode other than 0600 and 0640, a malformed file with its line). "Field policy" has the rules.
- `posture`: an `info` line, made without a connection, to read before pointing an agent at a config. It says whether writes are allowed, how many write operations the registry offers by namespace (`core 13, helpdesk 11, ...`), whether an actor is set (`--actor`, `ODOO_OOM_ACTOR`, the config's `actor`, or only the OS user), the field policy (`none`, or the file with the models and field patterns it denies), and the transport and whether TLS is verified.
- `credential.key_file`: the key file exists, is a regular file, is
  mode 0600 or stricter, and is not empty. The file is named, never
  its content. A failure here skips authentication and everything that
  needs the key; the TLS and reachability checks still run.
  With `credential = password` the same rules apply to `credential.password_file`
  (the line names the strategy, the login and the file).
- `tls.ca`, `tls.chain`: `ssl_ca_file` holds a certificate; the server's
  certificate verifies against it (one TLS connection); its subject and
  expiry. The time left is judged against the certificate's own lifetime
  (`not_after` less `not_before`): a warning when under a sixth is left,
  because renewal at about a third left is overdue by then. It reads in
  hours under two days, else days, with the lifetime beside it (`8.2 hours
  left of a 12-hour certificate`), so the local cluster's 12-hour proxy
  certificates are ok. A certificate whose start the probe cannot read
  warns under 14 days.
- `reach.*`: `common.version` answers (the series), `/web/login`
  answers 200, and the server clock against the `Date` header (a warning
  over 60 seconds).
- `auth.*`: `json2` is served on 19 only; the login authenticates (the
  uid); the user's name and email (a warning when the email is empty,
  which the behaviour files of `crm.lead` and `stock.picking` tie to
  mail-sending actions); membership of `base.group_system`,
  `base.group_user` and `base.group_portal`.
- `transport.session`: `ok` with the login when the credential is `password`
  and its web session opened (a refused login is a `fail`, with the password
  never named); `info` for any other credential, saying `core.report` render
  needs a web session and `source=attachment` needs none.
- `db.*`: the configured database is the one served (`res.company`
  readable); `db/list` refused is the good case (`LIST_DB` closed), open is
  a warning.
- `profile.<pack>`, `behaviour.<model>`, `probe.*`: every pack under
  `profiles/` validated against the server (missing fields by name,
  "using N" fallbacks as warnings), every behaviour file of the pack's
  models with its warnings, and the behaviour probes as `core.check`
  runs them. A pack whose own module is not installed (`mass_mailing` for the
  mailing pack, `sale`, `purchase`, `account`, `stock`, `crm` for theirs) is one
  `info` line before any series question, `profile.mailing not applicable here:
  module mass_mailing is not installed`, and is not validated. A mapped field
  or model whose module (`module:` in the profile) is not installed is one
  `info` line of its own, `profile.stock.lot.expiration  lot.expiration: not
  applicable here, module product_expiry is not installed`, and the pack
  line stays `ok` (it counts them: `1 not applicable here`); a field whose
  module is installed, or that names none, is still a `fail`. A pack whose own readiness test (the `ready` the mailing
  operations call) refuses the server's series by name (`refused/series`: the
  mailing pack on 19, whose profiles are for 16 and 18) is one `info` line, `profile.mailing not covered on 19: the mailing pack
  has no profile for this series (the nearest below is 18's); its operations are refused by name`, with its
  behaviour lines left out, because nothing is broken: a healthy
  19 exits 0 or 1. `profile.stock no stock profile for series 20;
  using 19` is a warning, because the confirms make stock moves. Models without a behaviour file are named on one line. For
  each model doctor reads beyond the login has one `probe.rights:<model>` line
  (`ir.model.data`, `ir.cron`, `ir.mail_server`, `ir.config_parameter`):
  `ok` when the acting user can read it, `info` with Odoo's own refusal
  text (the model, and the groups Odoo lists) when not, `warn` when the
  read failed for another reason.
  A user who may not read a model is a fact about that user, not a fault of the
  instance. Where a probe cannot be made because the user may not read the
  model, the line is `info` and carries Odoo's refusal text; a probe that read something and found it wrong stays `warn`. So a
  mailing operator's `doctor` on a healthy instance exits 0, or 1 only for a
  real warning such as `tls.chain`: the module lines (one `info` line, `modules`, replaces
  them), and `write.base_url` (and `write.mail_server`) read `ir.module.module not
  readable by this user: ...: <Odoo's refusal>`, and
  `write.catchall` is `skipped`. Proved live on 16 as a user with the
  mass-mailing group only (`t/37-doctor-operator-live.t`, 2026-10-16).
- `module.<name>`: one line for each module the behaviour files and profiles
  name (a model's `module:`, an action's or wizard's `module:`, a `module:X`
  probe, a profile's pack, model and field `module:`), read once from
  `ir.module.module` (state installed, to upgrade or to remove): `ok` when it is installed, `info`
  when it is not, saying what names it (`module fleet: not installed; not
  applicable here: fleet.vehicle`). There is no list in `doctor`: a module
  appears because a file names it. A user who may not read `ir.module.module`
  gets one `info` line, `modules`, carrying Odoo's refusal, and nothing is
  claimed about any module.
- `server.wkhtmltopdf`: the state Odoo reports for its pdf renderer
  (`ir.actions.report.get_wkhtmltopdf_state`): `ok` for `ok` and `upgrade`,
  `warn` for `workers`, `broken` or `install` (naming the state and that
  `core.report` pdf will fail), `info` when the series refuses the call.
- `write.*` (only with `allow_writes = 1`): `web.base.url` against the
  config's host (a warning when they differ: mails carry the wrong
  links), `mail.catchall.domain`, outgoing mail servers (a warning when
  there are none), the acting user's `notification_type`.
- `runs`: the newest folder under `runs_dir`, its state in the words
  `oom-ops runs` uses (`planned`, `applied`, `failed`, `partly-applied`,
  `closed`, a journal with no result) and, for a run whose apply stopped,
  the counts (`partly-applied (done 1, failed 1, not attempted 5)`); a
  warning for a `failed` or `partly-applied` run, and when its plan was
  made against another instance.

No secret appears in the report. The unauthenticated checks run even
when the key file is the fault, so the first report of a new site
names the credential and still says whether the server answers.

## Configuration as code (`core.configure`)

One desired-state file (`docs/examples/configure.yaml`), one plan that
is the difference from the live instance, one apply:

    oom-ops run   core.configure --conf site.conf --set file=configure.yaml
    oom-ops apply --conf site.conf --plan runs/<stamp>-core.configure/plan.json

Sections: `modules.install`, `params`, `settings` (the Settings page's
switches, compared through `default_get` - a field related to the company,
which `default_get` leaves out, is read from a new unsaved settings record
(`onchange`) - and applied as one executed `res.config.settings` record), `company` (plain fields, `country` and
`currency` by code, `chart: generic` to load a chart where there is
none - a module on 16, a template on 17+), `users` (login, name,
groups by xml id, `active: false` to deactivate; created without a
password - set one with the instance tool), `languages`. A second run
plans nothing. Parameters and company and user writes carry
before-images and revert; module, settings, chart and language
installs are held as irreversible. The serving container of a
consumer still needs its restart after a module install (the cluster's
module-install does that).

`modules.install` calls
`ir.module.module.update_list` once, before the search, when a named
module is not found (an addon mounted since the last update is then
seen; one still absent is `unknown-module`); that is the one call at
planning that is not a read, it only refreshes the list, and it is
declared in the read scope. A `params` value of `~` means the
parameter must not exist: a present one plans `param-unset` (an
`unlink` with the key and value as its before-image), an absent one
`unchanged`. The `ldap` section is a list of servers for `auth_ldap`
(model `res.company.ldap`):

    ldap:
      - name: corporate                 # the plan's label; Odoo keeps no name
        server: ldap.example.org
        base: "OU=Users,DC=example,DC=org"
        filter: "(sAMAccountName=%s)"   # default (objectClass=*)
        bind_user: "CN=odoo,DC=example,DC=org"
        bind_password_file: /srv/secrets/odoo-ldap.pw   # mode 600; never a value
        user_template: default.user     # a login, archived users included
        company: Example Ltd            # by name; default the first company

`port` defaults to 389 and `create_user` to true. A server is
recognised by its company and `server`. The password is read from its
file at apply and compared with the stored one at planning; it is not
in the plan or the journal, and a second run plans `unchanged`. Holds:
`module-missing` (`auth_ldap` neither installed nor in this file's
`modules.install`), `unknown-template`, `unknown-company`, `ambiguous`.
An LDAP host that does not answer is not an error: Odoo stores the
record and tries the host at login.

The `company` block acts on one company, and the file says which:

    company:
      company: Example Branch Ltd     # a name or an id; the one company of a one-company instance when absent
      country: BE
      chart: country                  # generic | country | a template code (us, be, fr...)

The plan reads and writes that company and no other, and never switches
the signed-in user's company to reach it. With one company on the
instance the key may be left out; with several, a block that names none
is refused `refused/company-ambiguous`, naming the companies (name and id)
and saying to add `company:`. A name that matches no company is
`unknown-record`; a name that matches two is `usage`. `res.config.settings`
acts on the signed-in user's own company and cannot be pointed at another,
so on an instance with several companies the `settings` section is refused
`company-ambiguous` unless the block names the user's own company; the
message says whose company the settings would have written.

`chart` values: `generic` loads `generic_coa`; any other value is a template
code passed to Odoo as it is; `country` passes no code, and Odoo chooses the
template from the company's country, which the plan names (the country the
block sets in the same file, or else the one the company holds; a company
with none is held `no-country`, naming it). On 17 to 19 the call is
`account.chart.template.try_loading([], code, company=<id>, install_demo=false)`:
the method is not `.model`, so over RPC its first argument is the record
ids, and a code placed there is what Odoo answered with
`missing 1 required positional argument: 'template_code'`. On 16 the generic
chart is the module `l10n_generic_coa`, installed as before, and it is the
only chart 16 gives: any other `chart:` value is refused there (a country's
chart on 16 is its `l10n_` module, through `modules.install`). The chart row is
planned after the company write, so a `country` set in the same file is the
one used. The read-back proves the company's chart field is set and that the
company has at least one `account.journal`; the journal count is in the
change's `returned` block. Odoo itself loads a country's own chart when a
company is made with that country (and on 18, when a company is given one),
so a company that has a country with a localisation usually has its chart
already, and the row is `unchanged`; `account.chart.template` `try_loading` is
also listed as an action (`behaviours/account.chart.template/17..19.yaml`),
for an instance where configure is not wanted:
`oom-ops run core.action --set model=account.chart.template --set method=try_loading --set args='[[],"generic_coa",<company id>,false]'`.
It needs an administrator and has no revert.

A plan whose company write changes `name` says so in its first note
(`renames company id N: 'old' becomes 'new'`), so a rename is not read only
out of the field diff.

## Loading records (`core.import`)

Records already in a model's own field names, keyed, planned as the
difference, applied once. The mapping from wherever the data came
from is the caller's - middleware, a `Source` mapping, a spreadsheet;
this operation owns everything after it: types, relations by name,
matching, before-images, read-back, journal, revert.

    oom-ops run   core.import --conf site.conf --set model=res.partner \
        --set key=ref --set rows=partners.csv \
        --set 'lookup={"country_id":"code"}' \
        --set create_missing=res.partner.category
    oom-ops apply --conf site.conf --plan runs/<stamp>-core.import/plan.json

Three ways in, one per run: `records` (in-process, for a program),
`rows` (a `.jsonl`, `.json` list or `.csv` with field names as its
header), `mapping` (a `Source` mapping whose `target` is the model;
its `match.keys` may name the key). A record is `{ key, values,
held?, error? }` - the shape `Source` rows have - or a flat
`{ field => value }`; a caller that has judged a row bad passes it
`held` with a reason and the plan carries the hold.

The middleware case, in Perl:

    my $plan = Odoo::Ops::Core::Import->new(
        ctx    => $ctx,            # Odoo::Ops::Context from the site config
        params => {
            model   => 'res.partner',
            key     => ['ref'],
            records => \@rows,     # { key, values } or { field => value }
            lookup  => { country_id => 'code' },
            create_missing => ['res.partner.category'],
            on_match => 'overwrite',
        },
    )->run;                        # plans; nothing written
    my $result = Odoo::Ops::Runner->apply( $ctx, $plan, dir => $run_dir );

Values are in the field's terms: relations by name (or by the field
`lookup` names; `id` to pass ids), many2many as a list or a `;`/`,`
string, booleans as true/false/yes/no/1/0 (a JSON `true` or `false` is a
boolean), selections by value or
label, dates `YYYY-MM-DD`, datetimes `YYYY-MM-DD HH:MM:SS` in UTC, html from
plain text. An empty value is
never written and never clears, with two exceptions that say empty on purpose: a
JSON `[]` for a many2many and a JSON `false` for a many2one (or a many2many).
Under the policy `overwrite` for that field - a many2one takes `on_match`, a
many2many needs `policy` to say `overwrite`, its default is `add` - the row
clears the field: the plan has an `update` that writes the empty value with the
field's before value, `unchanged` when the field is empty already, and `revert`
writes the before value back. Under any other policy the value leaves the field
alone. `false` is never the id 0. A row that creates a record writes what it
clears in a second, support change on the record just made (`after the create,
clears user_ids`, with an `id_ref` to the create): Odoo may fill the field again
in the create itself (a task's assignee), which no value in the create can stop;
the revert of the run removes the record and so the second change. A value of the wrong type is held `invalid`
with a reason that names the field's type (`nick: a boolean true where one char
value is expected`, `tags: a list where one char value is expected`). Buckets: `create`, `update`,
`unchanged`, `no-key`, `ambiguous` (the key matches more than one record, or a
value that names a related record matches more than one: the hold names the
field, the value and the ids, `skill_level_id 'Expert' matches hr.skill.level
11, 15 by name; give the id of the one meant (lookup {"skill_level_id":"id"})`,
and the first is never taken; the records searched are the active and the
archived ones), `duplicate-in-source`,
`matches-archived` (`archived=update` to update), `unresolved`
(a related name that does not exist and is not in `create_missing`),
`invalid` (a value that does not fit its type, named), `state-field`
(the row sets `state` on a model whose behaviour says Odoo changes the state
through its own action - `sale.order`, `purchase.order`, `account.move` - held,
naming the operation that does it: `sale.confirm`, `purchase.confirm`,
`account.post`; take `state` out of the row), `held-*`.
Unknown, one2many and read-only computed fields refuse the plan by
name before anything is read. A re-run after apply is all
`unchanged`: that is the test that the load is keyed.

`key` is a list of char, integer, date, datetime or many2one fields. A date or
datetime part compares as Odoo stores it: a date as `YYYY-MM-DD`, a datetime in
UTC as `YYYY-MM-DD HH:MM:SS` (the row's `T` separator is read as a space, and
no time zone is applied). `hr.attendance` is keyed on `employee_id,check_in`
and `hr.leave` on `employee_id,request_date_from`. A value that is not a date or
datetime is held `invalid`.

A composite key works end to end: the lines of an order
are keyed by `order_id,product_id` (`--set key=order_id,product_id`, the order
by its name or the field `lookup` names, the product likewise). The rows'
many2one parts are resolved to the ids Odoo's own records carry, so a second
line of the same order does not match the first; the plan's `existing records
considered` counts only the records whose first key field (when it is a
many2one) holds a value the rows name, so a line import of one order considers
that order's lines and not every line on the instance; each create carries the
composite as its `unique_by` (`{ fields => [...] }`), so at apply a line made
since planning is reused, not made twice; a re-run is all `unchanged`; and a
row with a part empty is held `no-key` naming the field (`key field product_id
is empty`). Live on 16 and 19 (t/96, sale order lines). The lines of an order
are not written through the order: a one2many in a row is refused (`usage`),
and the order's lines are loaded by their own import. Writes carry
the mail-silencing context (`quiet`, the one set in `Odoo::Ops::Quiet`:
`tracking_disable`, `mail_create_nolog`, `mail_notrack`,
`mail_create_nosubscribe` and `mail_auto_subscribe_no_notify`), so a load
leaves no chatter and sends no "You have been assigned to" mail. The last
key silences an assignment on a record that uses the mail thread's own
notification (a `crm.lead`, any series) and a `project.task` on 17 to 19;
on 16 a task's mail tests no key and is sent whatever the context
(`behaviours/project.task`).

Variants: `product.template` keyed by `default_code` creates the
templates and their variants; a second import on `product.product`
with the same key writes what lives on the variant (barcode). Live on
16 and 19 (t/96).

## Users and portal users (`core.user`)

Users made, secured and managed through the flows Odoo itself uses, one
row per user with an `action`. Rows come as `records` (in-process) or
`rows` (`.jsonl`, `.json` list, `.csv`; a cell holding a list separates
items with `;` or `,`), the same shapes as `core.import`.

    oom-ops run   core.user --conf site.conf --set rows=users.jsonl
    oom-ops apply --conf site.conf --plan runs/<stamp>-core.user/plan.json

    {"action":"create","login":"ana@acme.example","name":"Ana","groups":"base.group_user"}
    {"action":"create","login":"cara@client.example","kind":"portal","partner":"ref=C001"}
    {"action":"password","login":"ana@acme.example","password_file":"/run/keys/ana.pw"}
    {"action":"api-key","login":"ana@acme.example","password_file":"/run/keys/ana.pw","key_file":"/run/keys/ana.key"}

Actions: `create` (`kind` internal or portal; internal takes `groups` as
xml ids, `email`, `company`, `lang`, `tz`; portal takes `partner`
- `ref=C001`, `email=a@b.example` or a bare value - or makes a partner
from `name`), `password`, `reset`, `api-key`, `api-key-revoke`, `totp`, `reset-take`,
`deactivate`, `activate`, `groups` (`add` and `remove` lists of xml ids), `delete`. Logins match
case-insensitively. A portal user is made by Odoo's portal wizard
(`portal.wizard` and `portal.wizard.user.action_grant_access`), so the
wizard's rules apply - a portal login is the partner's email address,
the invitation email is sent - and the plan says so; an instance
without the wizard gets a `res.users` create with the portal group.

Odoo 18 and later mail a user whose password is written a "Security
Update: Password Changed" message, and no context key silences it
(`behaviours/res.users`); a plan that sets a password there says so in a
note naming the mail. 16 sends none.

`./scripts/test-leftovers.sh <ops conf>` is a read-only report of what OOM's live
tests left on an instance: `ir.mail_server` rows named `oom-test-*` and active
users whose login is `oomu*`, `oomacc*`, `p2-*` or `td*-test`, each with its
number of groups. It removes nothing.

## Bounded input

A CSV, JSON or YAML file that an outside party can supply (a counterparty's statement, a rows file, a mapping, a plan handed to `apply`) is read by parsers that have had memory-exhaustion advisories. OOM refuses an oversized one before the parser sees a byte: `refused/input-too-large`, the message naming the file, its size and the bound (`is 11 bytes; the limit is 10 (max_input_bytes)`). The bound is the ops config's `max_input_bytes`, default 67108864 (64 MiB, chosen above any statement or import file a business sends by hand, and well under the memory a parser needs to hold ten times that; lower it for an instance that only ever reads small files). A row count is not bounded. The sites: the `rows` readers (`.json`, `.jsonl`, `.csv`) and the text of a `rows` parameter, the Source readers (`jsonl`, `csv`, `json`, `json_dir`) and the mapping and overrides files, `--rows` on the command line, a plan file given to `apply`, `stock.link_stranded`, the credit pack's `rows` file and `recon.partner_compare`'s statement. An operation that declares a smaller bound of its own keeps it and answers first with its own code: `recon.partner_compare`'s `file` is `max_bytes` 5 MB (`refused/too-large`); the bound here is the ceiling behind it.

## The bill of materials

`./scripts/release.sh` ends with `./scripts/sbom.sh`, which writes `dist/sbom-<version>.json` (CycloneDX 1.6) and prints the same as a table. It reads `debian/control` (the three binary packages with their `Depends` and `Recommends`), `debian/copyright` for the licence, and `dpkg-query` for the installed version of each package, of `perl`, and of the C libraries the XS modules bind (`libxml2`, `libssl3t64`, `libexpat1` where a dependency names them; each carries the package that binds it). The subject is `libodoo-oom-perl` at the changelog version; a package is `pkg:deb/debian/<name>@<version>?distro=trixie`, a package that is not installed on the building host has version `not-installed` and no purl. It makes no network call. `./scripts/sbom.sh <dir>` writes into another directory.

No password is ever a row value. `password` and `api-key` read a file
(mode 0600, first line) at apply: the plan names the file, never the
secret, and the journal records the file name and `verified`, which is
a real authentication afterwards (`verify_credentials`) - the proof
that does not print the password. `api-key` mints the key as the user,
through the web session and Odoo's own identity check, so it needs the
user's password (`password_file`) and a new file for the key
(`key_file`, created 0600 before the key is minted; `name` is the key's
description). Internal users, and portal users where the instance's config
parameter `portal.allow_api_keys` is set (Odoo's portal module lets them
make a key then; the plan reads the parameter and never writes it, and
holds `not-internal` naming it where it is unset). On 18 and 19 a key
expires after one day by default, whoever it is for (Odoo's first choice
of duration), and the plan says so. A caller chooses with `expiration`
(a date, `YYYY-MM-DD`, midnight UTC, which Odoo refuses beyond the longest
`api_key_duration` of the user's groups; or `none`, a key that never
expires, which Odoo allows an administrator only) or `duration` (the days
Odoo's wizard offers: 1, 7, 30, 90, 180, 365, and 0 and -1 for an
administrator), not both. On 16 and 17 a key never expires, so a date is
held `invalid` and `none` is what a key is. Read live on lab18
2026-12-01 (a portal login, a date past the limit refused with Odoo's
words, tomorrow's accepted). `reset` is Odoo's own reset
email: on 16 it needs an outgoing mail server (the call raises the SMTP
error); a user with no email is held.

`totp` (`two_factor` on or off) turns two-factor authentication on or off
through `auth_totp`. On is Odoo's own flow as the user: over the user's
web session (`password_file`, for the identity check) `res.users`
`action_totp_enable_wizard` opens the `auth_totp.wizard`, whose `secret`
the user may read; the code for it is computed in Perl
(`Odoo::Ops::Totp`: RFC 6238, HMAC-SHA1, 30-second step, 6 digits,
base32 decoded in the module, no new dependency) and the wizard's
`enable` is called (the code goes in the wizard's `code` field on 16 to
18, in the call's context on 19). The secret is forgotten at once - in no
plan, journal, audit line or file - so the account is one that a
password alone is refused for and this tool cannot sign in to again.
Off is `action_totp_disable`, called over the connection's own web
session (a user with two-factor on cannot open a password session): the
connection must be an administrator whose secret is a password, as in
the local cluster's configs; a real API key does not open a web session.
Internal, active users only, and the instance needs `auth_totp`
(`no-totp` otherwise). A user with two-factor on holds `api-key` rows
(`two-factor-on`): the mint needs a password session. `password` for a
two-factor user is still proved: RPC refuses the password, the web login
answers "accepted, no session" for the right one and a credential
fault for a wrong one, and the plan reads that answer
(`Odoo::Error->is_no_session`). `api-key-revoke` (`name`, `password_file`)
removes the user's keys of that description except the newest, as the
user over a web session (the model's access list refuses an
administrator's unlink of another user's key); one key of that name is
`unchanged`.

## Key-only logins (`key-only`, and `api-key` with `key_only`)

A connection or service login never has a person using it, so it needs no web sign-in. **Key-only** is two-factor on with a secret nobody holds, and it is how boom lets such a login skip the password hash (see "Speed").

`{"action":"key-only","login":"svc@oom.example","key_only":"on","password_file":"/run/keys/svc.pw"}` turns it on through the same Odoo flow as `totp` (the wizard as the user; the secret is generated, confirmed once and forgotten: it is in no plan, journal, audit line or file, and a test searches every file a run writes for it). The login must hold an unexpired API key (`no-key` otherwise: made key-only with no key it would have no way in) and a password file (the identity check needs it). The plan says what it makes impossible: web sign-in, and minting a key without an administrator; `key_only: off` is the only way back. A login already key-only is `unchanged`; a portal user is `not-internal`; an instance without `auth_totp` holds `not-applicable`, naming the module and the series. `{"action":"key-only","login":"svc@oom.example","key_only":"off"}` turns two-factor off through `action_totp_disable`, as an administrator whose secret is the administrator's password (`credential = password`, or an `api_key_file` that holds the password); with a real API key as the connection's secret the row is held `admin-password-needed`, because Odoo's web login refuses a key.

**Rotating the key of a key-only login** is one run: `{"action":"api-key","login":"svc@oom.example","key_only":"yes","revoke_old":"yes","name":"svc key","password_file":"F","key_file":"F.new"}` (`oom-accounts rotate --api-key` plans it for a key-only account). Its four steps are (1) two-factor off, as the administrator, (2) the new key into `key_file` (honouring `duration` or `expiration`), (3) with `revoke_old` the login's older keys of that name removed, as the user, (4) two-factor on again with a fresh secret that is not kept. Every step reads the login's state first, so the run is idempotent: a `key_file` that already holds a working key is not minted again, two-factor already on is not turned on, keys already removed are not removed. If a step fails the apply stops, and the journal's error names the step and the state the login is left in (`stopped at step 3 (remove the older keys) ... State now: two-factor off, new key file written, done: two-factor off, key minted`); planning the same row again, or applying the same plan again, finishes what is left. A login with two-factor on and no `key_only` on its `api-key` row is held `two-factor-on` as before: it may be a person's, and turning its two-factor off and on again would replace the secret in their authenticator.

`reset-take` takes a password-reset link, the artefact Odoo hands out when
an administrator makes a user for an integration:

    {"action":"reset-take","link":"https://office.example.com/web/reset_password?db=office&token=...","password_file":"conf/odoo.password"}

It is what a person's "forgot password" page does, so it holds on every
series (read in the sources of 16, 18 and 19 and live on all three): the
form of `/web/reset_password` is read with a GET (a public route: the plan
and the apply make no authenticated call, so any config that names the
instance's `url` and CA will do, and `describe` says so), the password is
made (24 characters of a 64-character alphabet) and written to
`password_file` first (mode 0600, the password alone on the first line, read
back), the form is posted as a browser posts it, and the password is proved
by signing in with it from a fresh session; a post that changed nothing is a
failed change, not a success with a dead file, and the file stays, named in
the message, so a second attempt can read it. An existing owner-only
`password_file` is the password to set instead. The row is `link` (the whole
URL) or `token` (the instance and database are then the config's), and
optionally `login`, which must be the one the form names. The plan says the
form's `login`, `name`, the database and the series, and the first six
characters of the token; the journal carries the login, the database, the
file's path, the uid read back and that prefix, never the password or the
token. The plan file does carry the link, because the apply needs it, so
treat a runs directory as you do the password file. Odoo consumes the token
(16 clears it; 18 and 19 clear the signup type, and a signed token also stops
matching once the user signs in), so the change is irreversible (a
`password` row with a new file is the way forward) and a second use of the
link is held `invalid-token`. Odoo's page does not tell an unknown token
from a used one (both read "Invalid signup token"); an expired one on 16
opens the form and is refused at the post with Odoo's message about the expired token, on 18 and 19
it reads as invalid at once. `res.users` has no behaviour file, so the
effect is stated here and in the plan's note: the signup token is consumed
and the link stops working. A signup link (`/web/signup`) makes a user and is
held `not-a-reset-form`, as is any URL that is not the reset page. A link for
another instance is held `url-mismatch`, one for another database
`db-mismatch`. `oom-accounts take-reset` is the workflow around the row.

`delete` (`{"action":"delete","login":"oomu123-test"}`) is Odoo's own `unlink` on
`res.users`, for a login that never did anything (a test login). The plan reads
the user and says whether it has ever signed in (`login_date`, and the rows of
`res.users.log`), its partner, which stays (Odoo's unlink does not remove it,
and the result names it as `partner_left`), and any `hr.employee` linked to it.
The change carries the user's before-image (`login`, `name`, `active`, `partner_id`),
which the journal keeps. There is no revert: a deleted user cannot be made again
as it was, the plan line ends `there is no revert`, and `revert` holds it
`irreversible`. Odoo decides what it refuses: a row it refuses fails alone,
with Odoo's words, and the rows after it go on whether or not `apply` was given
`--continue-on-error` (a delete change is marked `independent`; a dead connection
still stops the run). Read live on 16 and 18 (`t/166-people43-live.t`, 2026-10-29):
the superuser row is refused with "You can not remove the admin user as it is used
internally ..."; the user that activities are assigned to is refused on 16
(`mail_activity_user_id_fkey`: "another model requires the record being deleted")
and deleted on 18, which cascades the activities (17.0, 18.0 and 19.0 declare
`ondelete='cascade'` on `mail.activity.user_id`; 16.0 does not). Two logins are
refused before anything is planned, `refused/protected-user`: the login the
config signs in as, and the admin user (id 2, or the user `base.user_admin`
names); archive those with `deactivate`. A login that no user has is the hold
`unknown-user`.

Buckets: `create`, `password`, `reset`, `api-key`, `api-key-revoke`,
`totp`, `key-only`, `reset-take`, `deactivate`, `activate`, `groups`, `delete`, `unchanged`, and holds named for the reason:
`unknown-user`, `exists`, `unknown-group`, `unknown-partner`,
`ambiguous-partner`, `unknown-company`, `no-email`, `login-not-email`,
`password-file-missing` (the reason says missing, unreadable or a file
open to group or other), `not-internal`, `key-file-exists`, `no-totp`,
`no-key`, `not-applicable`, `admin-password-needed`,
`inactive-user`, `two-factor-on`, `invalid-token`, `not-a-reset-form`,
`url-mismatch`, `db-mismatch`, `login-mismatch`, `invalid`, `held-flag`. A re-run is quiet: a password that already authenticates, a
key file whose key authenticates, a user already inactive and a group
already held are `unchanged`. A `create` row and a `password` row for the same
login may stand in one file: the password change depends on the create, as a
line depends on its header in `core.import`, and the user's id is bound when
the create is applied (the plan shows the `password` change with an `id_ref`
naming the create and no id; the plan was chosen over refusing the file
`refused/two-plans`, so no new refusal code exists). Because the user does not
exist at plan time, that password row is planned without the
"already authenticates" test, and the apply sets the password and proves it by
signing in. Any other action on a user the same file creates (`groups`,
`deactivate`, `api-key`, `reset`) is held `unknown-user`, and the reason says the
row waits for the apply: plan it afterwards. A row that creates a user and one
that deactivates it are the pair to plan in two steps; `describe core.user`
shows the row shape for `deactivate`
(`{"action":"deactivate","login":"ana@acme.example"}`) and for a create
followed by its password. Writes carry before-images
(`active`, the groups); a created user is read back (`login`, `name`,
`share`, groups). Live on 16, 18 and 19 (`t/35-core-user-live.t`).

## Tools (`odoo-oom-tools`)

OOM is the mapper, the operations layer (primitives that plan, apply, journal
and read back) and its command line, `oom-ops`. A tool composes those
primitives into a workflow and carries the rules a business wants around it:
which step comes first, what must be true before a send, what a person is
shown, when the three-command loop may collapse into one call. Tools are a
second binary package, `odoo-oom-tools`, built from the same source (it
depends on `libodoo-oom-perl` of the same version); their modules are
`Odoo::Tools::*`. Every write a tool makes is still a plan of an operation,
in the run registry, behind the approval gate, with a journal: `oom-ops runs`
shows it.

- `oom-accounts` (`Odoo::Tools::Accounts`): see "Accounts" below.
- The plan printer's two shared pieces are `Odoo::Ops::PlanPrint`:
  `standing_effects` (the lines `oom-ops run` and `oom-mailshot` print under
  `side effects: N standing`) and `failed_lines` / `fix_lines` (what an apply
  that failed prints). `oom-ops` and `oom-mailshot` call the same code.
- `oom-mailshot` (`Odoo::Tools::Mailshot`): a mailing from contacts to
  progress (`audience`, `prepare`, `partition`, `test`, `send`, `drip`, `watch`,
  `status`, `open-check`, `click-check`, `cleanup`), in the order and with the rules of
  `docs/use-cases/mailshot.md` ("With the tool"). `perldoc oom-mailshot` has
  the options and exit codes. `prepare --slices N --first T --every MINUTES`
  (with `--parts` and `--part`, or alone for the whole of the lists) makes a
  draft for each slice of a part, each scheduled in Odoo's queue: it runs
  `mailing.partition` with `slices` first and refuses `not-a-partition` unless
  the parts cover the lists once, prints one plan for all the slices (each
  slice's range in words, Odoo's contact count, the addresses it would mail, its
  time; `--max` is the limit per slice, `over-max` before any draft with
  `--yes`), makes the drafts as any `prepare` does and, with `--yes`, queues
  each with `mailing.send` without `now`. The slice is named `SUBJECT [part
  NAME, slice k of m]` in the tool's step and approval note only; the subject
  Odoo holds is unchanged. `status` of a slice also lists the other slices of
  its part, found as the mailings of the same subject and lists whose domains
  differ in the id range only, read up to 5000 of them; when that cut the group
  a note says slices of older mailings can be missing. After a send, `prepare` of the same subject and
  list prints `mailing.create`'s `sent before` note, and `audience` of a list
  a mailing already uses ends with `then: ... status --mailing <id>` instead
  of `prepare`. `cleanup` prints a revert's counts as it does a delete's
  (`applied <run>: ok, undone 5, verified 5, not verified 0 (undo-create 5)`).
  `no mailing N` fixes with `oom-ops run mailing.status --conf C lists the
  mailings`. `cleanup` reverts the stamp's subscribe runs, found by the run
  registry's record index (a run whose journal holds a stamped list or
  contact, in any state that wrote something) and by the stamp in the run's
  parameters, and deletes the stamp's other records through `mailing.delete`.
  `--check` lists what it will plan. Where the runner or `mailing.delete`
  refuses a step (a run of another login, a list a mailing still names), the
  refusal and its `fix:` print under `stayed:`, the rest goes on, and the exit
  is 1; a change that failed part-way exits 3. `prepare` prints, for each
  kind of held row, `held: N <kind> (addresses)` and then each reason as the
  hold wrote it. `test` always ends with `then: ... send`; `send --now`
  pushes the mails left outgoing, which reads `mail.mail`.

A tool may approve its own plan when `approval = self` is in the ops config or
`--yes` is passed; otherwise it stops after planning and prints the
`oom-ops approve` and `oom-ops apply` lines. It never prints a secret.

## Accounts (`oom-accounts`)

One YAML file describes the accounts an instance should hold; the tool
brings the instance to it through `core.user` plans and proves each
account from the consumer's side.

    secrets_dir: /srv/site/secrets          # created 0700; one 0600 file per secret
    models: [product.product, sale.order]   # what probe checks rights on
    roles: [roles/]                         # role files, or directories of them (see "Roles")
    accounts:
      - login: svc@oom.example
        name: Service connection
        role: lazysite-connection           # one role; groups: may add built-in groups beside it
        groups: [sales_team.group_sale_salesman]
        password: generate                  # generate | keep | file:<path>
        api_key: { name: connection key, duration: 90 }
      - login: lazysite-svc@oom.example
        name: Service login
        use: service                        # person | connection | service; a connection or service ends key-only
        password: generate
        api_key: { name: service key, expiration: 2027-06-30 }
        # key_only: off                     # opts one out
      - login: person-2fa@oom.example
        name: Two-factor person
        password: generate
        two_factor: on
      - login: gone@oom.example
        name: Archived person
        password: generate
        active: false

    oom-accounts provision --conf C --accounts F [--yes]
    oom-accounts upgrade   --conf C --accounts F [--yes]
    oom-accounts probe     --conf C --accounts F
    oom-accounts rotate    --conf C --accounts F --login L [--password] [--api-key] [--forget]
    oom-accounts handover  --conf C --accounts F [--for lazysite] [--out F]
    oom-accounts take-reset --link URL --password-file F [--conf C] [--login L] [--ca-file CA] [--check] [--yes]
    oom-accounts list      --conf C --accounts F

`--conf` is an ops config (`allow_writes = 1` for provision and rotate).
The approval gate stays on: each stage prints its buckets and held rows,
asks (`--yes` answers), is recorded as approved by the actor with
`Odoo::Ops::Runs->approve_plan` and applied by the Runner - one run
folder per stage, visible in `oom-ops runs`. A secret is a file under
`secrets_dir` named `<login>.password` or `<login>.key`; no command
prints one and none is in a plan or journal (the plan names the file).

The accounts file's `use` says who signs in as an account: `person`, `connection` or `service` (none, the default, is provisioned as it always was). A `connection` or `service` account ends **key-only** unless it says `key_only: off`: it needs an `api_key` and a password (key-only holds the key and nothing else), is an internal user, and may not also name `two_factor` (the same switch; with `key_only: off` it may). A `person` never gets key-only, and `key_only: on` on an account with no `use` asks for it by name.

`provision` has four stages. Stage 0 (only when the file lists `roles`)
brings the roles to their files with `core.access`; an account's `role`
adds the role's group (`__oom__.role_<role>`) to its groups, so it
resolves once stage 0 has run. `upgrade` is an alias of `provision`: the
same file applied again brings roles and accounts to it, quiet when
nothing changed. Stage 1 creates the users Odoo lacks. Stage
2 acts on every account, in an order that keeps each step possible:
activate, add groups, set the password (a `generate` setting writes a
24-character file when none exists, as the stage is planned; it stays if
the stage is declined), mint the key where `api_key` is given and its
file is absent, turn two-factor on or off, archive. Stage 3 makes the key-only accounts key-only, once their passwords and keys exist (the plan reads the keys a login holds, so it follows stage 2): `no-key` is held where the key is missing. A stage with nothing
to do is skipped, and a second run is every row `unchanged`: a password
that authenticates, a key file whose key connects, two-factor already as
asked. `keep` never touches an existing file's password (no file: a
warning, exit 1). An archived account cannot sign in, so its password
is set once, when its file is made, and not proved again. Exit 1 when a
row was held, an apply failed or a stage was declined.

`probe` reads what each account can do, as the consumer would meet it:
the connection by key (uid; administrator or not; `check_access_rights`
for read, create, write, unlink on the file's `models`), the sign-in
over the web session (signed in with its group count; refused as
`credential`; or refused as `second_factor`, which means the password
was right and Odoo opened no session), and the key's expiry. Exit 1 when
an account is not as the file says: a password account that cannot sign
in, a `two_factor: on` account that can (or whose Odoo flag is off), an
`active: false` account that can, a key that does not connect or
connects as an administrator, a missing key file, and an account the file says is key-only whose two-factor is off. Each key line ends with `key cost:`: `ok (key-only)` for a key-only login, `WARNING key login with a password: about 1 s per cold check` for a login that still pays the hash (a warning, never a mismatch unless the file says key-only). The result, without
secrets, is kept as `probe.last.json` in `secrets_dir`. An account with a
`role` is held to the role's table: for every model in it,
`check_access_rights` as the account (by its key, else over its own
password session) must agree with the file on read, create, write and
unlink, and a model the file does not grant - `res.users` and `ir.rule`
as canaries, and the file's `models` - must refuse create; a
disagreement is named (`MISMATCH: product.product create is allowed and
role 'x' says refused`) and the exit code is 1.

`take-reset` is the mirror of `handover`: where handover gives a person a
reset link, take-reset lets an agent take one. It needs no accounts file
and, with `--link` alone, no config (the url comes from the link, the
database from its `db`):

    oom-accounts take-reset --link 'https://office.example.com/web/reset_password?db=office&token=...' \
        --password-file conf/odoo.password --conf conf/odoo.conf --yes

Each step is a line on the screen: the form is read (the `reset-take` plan:
login, name, database, series and the holds; `--check` stops there and uses
nothing up), a config that already says otherwise is refused as
`refused/conf-differs` before the link is used (`url is https://a and the
link says https://b`; the keys checked are `url`, `db`, `login`,
`credential`, `password_file` and, with `--ca-file`, `ssl_ca_file`), the
plan is approved (`--yes`, or `approval = self` in the config) and applied,
the config is written or completed, and `oom-ops doctor` runs on it and its
summary line is printed above the `then:` line. A new config is made mode
0600 with a comment naming the tool and the date; an existing one gets only
the keys it lacks, appended, and no other line is touched. `password_file`
is written as an absolute path: the credential reads a relative one from
the process's directory, not the config's. Without `--conf` the values a
config needs are printed. `--login` must be the login the form names
(`login-mismatch` otherwise). The password and the token are not printed
(the token as its first six characters). The runs go to the config's
`runs_dir`, or a throwaway folder without one.

`rotate` writes a new generated password to `<login>.password.new`, sets
it through `core.user`, proves it, and moves the files (the old one
becomes `<login>.password.previous`). `--api-key` mints a new key as the
user into `<login>.key.new`, proves it, moves the files, and a last
stage (`api-key-revoke`) removes the account's older keys of that
description as the user over the web session. `--forget` removes the
`.previous` files. A two-factor account rotates its password, not its
key (the mint needs a password session), except a key-only account, whose
key rotates in one stage (two-factor off, the key, the older keys removed,
two-factor on; see "Key-only logins"): the connection must be an
administrator whose secret is a password, a run that stopped leaves its new
key in `<login>.key.new`, and running `rotate` again uses it and finishes. An administrator cannot remove
another user's key over RPC on 16, 18 or 19 (`unlink` is refused by the
model's access list; `remove` answers "can only be accessed over HTTP"),
which is why revocation runs as the user.

`handover` writes the sheet for the people who will use the accounts, in
house markdown (a `datatable` of the instance's URL, database and CA file,
one of logins with the rights from the last probe (a key-only login is
listed as "API key only; no web sign-in") and the
secret-file paths, and for each role in use its access table and record
rules as the rights summary). `list` shows the accounts as Odoo has them against
the file: present or missing, active, two-factor, keys with expiry, and
`extra` - users in the same mail domain as a login of the file that the
file does not name; and for each role its group, access rows and rules as
Odoo holds them, and each xml id under `__oom__` that no role file names
(`orphan`).

Two-factor off needs the connection to be an administrator whose secret
is a password (the web login refuses an API key on 16, 18 and 19). Live
on 16, 18 and 19 (`t/87-accounts-live.t`); 17 not probed. Key-only: live
on 16, 18 and 19 (docs/TEST-RESULTS.md, perf-53). Offline:
`t/38-accounts.t`, `t/39-totp.t`, `t/192-key-only.t`.

## Roles (`core.access`)

An external application ships the Odoo rights its user needs as a role
file (`docs/examples/roles/lazysite-connection.yaml`); the administrator
runs `oom-accounts provision` (or `oom-ops run core.access --set
file=...`) once at setup and again at every upgrade, and nobody opens
Odoo to set permissions.

    role: lazysite-connection        # stable id; xml id __oom__.role_lazysite_connection
    name: lazysite connection        # the group's name as Odoo shows it
    implied: [base.group_user]       # groups it implies, by xml id (base.group_portal for a portal user)
    access:                          # a model not listed is not granted by this role
      - { model: sale.order, read: true, create: true, write: true }
    rules:
      - label: own-draft-quotations
        model: sale.order
        domain: "[('create_uid', '=', user.id), ('state', 'in', ['draft', 'sent'])]"
        read: true
        write: true
        create: true
        unlink: false

`core.access` takes `file` (one role file), `dir` (every `*.yaml` in it)
or, in-process, `roles` (parsed). It plans the difference for each role:
the group (`res.groups` by xml id `__oom__.role_<role>`), each access row
(`ir.model.access`, `__oom__.access_<role>_<model>`, name
`oom:<role>:<model>`) and each rule (`ir.rule`, `__oom__.rule_<role>_<label>`,
name `oom:<role>:<label>`, the role's group only, never global); dots and
dashes in the ids become underscores. A role is the truth for what it
names: an access row or rule that carries the role's group and an
`__oom__` xml id but is absent from the file is removed, with its
before-image in the journal so `oom-ops revert` recreates it; nothing
without an `__oom__` xml id is touched. Rights flags on an access row
default to refused; on a rule they default to applying (Odoo's default).

A role may name a group that exists already instead of making one, with
`group: <module.name>` (for example `hr_payroll.group_hr_payroll_user`, Payroll /
Officer). Its `access` rows and `rules` are then made for that group, by the same
`__oom__` xml ids, and nothing about the group changes: `name` and `implied`
beside `group` are a `config` error, the plan has one `unchanged` line naming the
group by xml id and display name, and `oom-ops revert` removes only the rows and
rules the role added, never the group. A `group` xml id the instance does not have
is refused (`config`) with its name. Removal considers only rows named
`oom:<role>:...`, so two roles on one existing group do not remove each other's
rows. Live on 16 and 18 (`t/166-people43-live.t`, 2026-10-29, on `base.group_partner_manager`).

Buckets: `role-create`, `role-update`, `access-create`, `access-update`,
`access-remove`, `rule-create`, `rule-update`, `rule-remove`, `unchanged`;
holds `unknown-model`, `unknown-implied-group`, `invalid-domain` (with the
reason) and `role-held` (the rows of a role whose group is held). They sum to
the groups, access rows and rules the files name plus the removals; the
shared category or privilege and every `ir.model.data` row are
supporting changes, not counted. Two roles with one `role` id in a run are
refused by name, as are two ids that map to one xml id.

Odoo checks a rule's domain when the rule is written. Planning cannot write,
so `core.access` holds a domain it can see Odoo would refuse (not a list,
an unclosed bracket or string, a field the model lacks - followed through
relations - an operator Odoo does not know, a name Odoo's evaluation
context does not provide) as `invalid-domain` with that reason; a domain
this check passes and Odoo still refuses stops the run at that change with
Odoo's own message. The check is a screen, not a parser: it is checked
live against what Odoo says (MAPPER-SPEC section 9).

Where the series groups groups: 16 and 18 hold `res.groups.category_id`
(`ir.module.category`); 19 holds `res.groups.privilege_id`
(`res.groups.privilege`) and has no `category_id`. The shared grouping is
`__oom__.category_external` ("External applications", 16 and 18) and
`__oom__.privilege_external` (19). An administrator has read only on
`ir.module.category` on all three series, so `core.access` asks
`check_access_rights` and, where create is refused, makes no category: the
group is created without one (16 and 18: no category, shown under "Other"
on the user form; 19: the privilege is made, with no category), and the
plan says so in a note that quotes Odoo's words (filing 2026-10-27, read live on 16 and 18
2026-10-29: "You are not allowed to create 'Application' (ir.module.category)
records. No group currently allows this operation."). The access list gives
`group_erp_manager` read on `ir.module.category` and nothing more (16.0, 18.0
and 19.0 `ir.model.access.csv`), so no RPC login can make one, `core.make`
included; the fix is a module's data file, which can.

`oom-accounts probe` proves a role from the consumer's side and `list`
shows it as Odoo holds it (see "Accounts"). Offline: `t/41-core-access.t`,
`t/38-accounts.t`; live: `t/86-roles-live.t` on 16, 18 and 19.

## The groups a session holds (`core.whoami`, `session_groups`)

`Odoo::Client->session_groups` returns the groups of the user the client
acts as - for a session transport, the person whose session is carried -
as `[ { id, name, xmlid? } ]` sorted by name; an empty list for a user
with none. `session_groups_report` adds `groups_readable` and `field`.
The field is `group_ids` from 19 and `groups_id` before, chosen from
`fields_get`; the row is read with `res.users.read` (inside the Guard's
base scope) and the names with `res.groups.read` (`full_name`, else
`display_name`, else `name`). Where Odoo refuses a user the read of
`res.groups` the answer is the empty list with `groups_readable` 0, not a
fault (any other fault still dies). `xmlid` is present only for a user
who may read `ir.model.data`, which a person is not: the key is left out,
never guessed. `core.whoami` (`oom-ops run core.whoami --conf C`) is the
same read as an operation under its declared scope: `uid`, `login`,
`name`, `credential`, `groups`, `groups_readable`, `groups_field`, `keys_readable`
and `keys`.

`credential` is the credential the context uses: `api_key`, `password` or
`session`, never its value. `keys` lists the login's own API keys as Odoo holds
them: `name`, `scope` (undef for a key that serves any RPC), `create_date` and,
on 18 and later, `expiration_date` (undef for a key with none). The key itself is
held by Odoo as a hash and is in no report. A user reads their own rows and an
administrator everyone's; `core.whoami` asks for the login's own. Where Odoo
refuses the read (a user with no group at all) `keys_readable` is 0 and `keys`
is empty, an answer and not a fault. The list holds every key of the login; the
report names none as the one in use. Probed live on 16, 18, 19 and hr18
(`t/62-keys-live.t`, 2026-10-17); 17 not probed.

`core.rights` (`oom-ops run core.rights --conf C [--set model=M] [--set groups=base.group_user]`)
explains where those groups come from. `roots` are the groups no other group
of the user implies, `traced` has for each group of interest (the admin
groups, and any named in `groups`) its chain from a root, and with `model` the
access rows that grant it (`model_access`) say which apply to this user and
through what. A chain reads by group name, root first, then each group it
implies down to the one asked about, with the xml id in brackets where the
user may read it:
`Sales / Administrator [sales_team.group_sale_manager] -> Administration / Settings [base.group_system]`.
A group nothing implies is its own chain. What the user may not read is
reported unreadable, never guessed. Probed live on 16 and 18
(`t/54-empty-values-live.t`); 17 and 19 not probed.

## Whether the person holds a group (`core.has_groups`)

`core.has_groups` (`oom-ops run core.has_groups --conf C --set groups=base.group_user,sales_team.group_sale_salesman`)
asks Odoo whether the login the context carries holds each of a list of groups.
A program that serves a person gives its context that person's credential (their
session, password or API key), so the answer is the person's, and never the connection
user's. It needs no administrator right and reads no `ir.model.data` row, and a portal
user may ask it as well as an internal one.

`groups` is a comma list of group xml ids, `module.name`, at most 50. An id that is not
exactly `module.name`, an empty list and a list over 50 are `usage` errors, raised
before Odoo is asked. Duplicates are asked once. The answer is:

```
{ "groups": { "base.group_user": 1, "x_none.group_x": 0 } }
```

`1` is held and `0` is not held. An id Odoo has no group for is answered `0`, like a
group the person does not hold; Odoo's `has_group` answers false for it and does not
raise, and the operation asks nothing else, so it makes one call for each id and none to
`ir.model.data`. A fault of `has_group` is raised.

Odoo's own method is used as the series gives it. Before 18 `res.users.has_group(xmlid)`
is a model method that answers for the calling user. From 18 it is a record method called
on the user's own id (`[[uid], xmlid]`); an internal user may ask about another user's
record there and a portal user is refused. The `has_groups` method of 18 and 19 takes one
comma spec and answers one boolean for all of it, so it cannot say which group is held, and
the operation makes one `has_group` call for each id (about 50 ms each on the local
cluster: 4 ids in about 0.2 s, 50 ids in about 2.4 to 3.3 s). `base.group_no_one` answers `0` on 18 and 19 outside debug mode, which an RPC call
never is.

The audit line of the read records the operation and `groups_asked`, the count; the groups
are not recorded. A read; nothing is written. Offline: `t/79-core-has-groups.t`; live:
`t/79-core-has-groups-live.t` on 16, 18, 19 and hr18 (2026-10-18), with a stamped internal
user and a stamped portal user each on their own session; the count of calls in the
transaction audit (one for each id, none to `ir.model.data`) was proved on 16 and 18
(2026-10-19); 17 not probed, 19 not probed for the count.

## Two-factor sign-in through the session transport

A user with Odoo's two-factor authentication (`auth_totp`) is signed in in two
steps, the two Odoo's own login page takes.

    my $r = $t->authenticate( $db, $login, $password );
    # { second_factor => 'totp', pending => 1 }   the password was right; Odoo wants a code
    my $id = $t->complete_totp( $code, remember => 1 );   # the identity, as for any user

`authenticate` keeps the half-open session's cookies. A wrong password stays a
`credential` fault. Until the code is given a call over the transport dies as
a fault of category `second-factor-required`, with a `fix:` line that says to ask the
person for their Odoo authenticator code and complete the sign-in with
`complete_totp`. `$err->is_no_session` is true for that category.

`complete_totp` reads the form Odoo serves at `/web/login/totp`, posts
`csrf_token`, `totp_token` (the code) and, with `remember`, `remember=1`, then
reads the session back and returns the identity. A wrong code is a fault of
category `second-factor` (`$err->is_wrong_code`), in Odoo's own words, and the
pending sign-in stays open for another try. Odoo's rate limit on codes is
Odoo's: it answers in the same words, and OOM counts nothing. A pending
sign-in that Odoo does not know dies as category `session` and is forgotten.
A caller that asks for the code in a later request carries `session_id`
and builds the transport with `$t->resume_pending( session => $sid )`, which
takes `complete_totp`; nothing is kept by the transport itself.

With `remember => 1` Odoo sets its trusted-device cookie `td_id`. The identity
carries it as `trusted_device => { name, value }` and the transport does not
keep it. A later `authenticate( $db, $login, $password, trusted_device => $value )`
sends it: if Odoo still trusts the device it opens the session without a code and
the identity comes back as for any user; if not, the answer is
`second_factor => 'totp'` again. Whether to offer `remember` on a device other
people use is the caller's decision. Odoo names the device after the browser and
platform of the request's User-Agent and fails with HTTP 500 for one it cannot
place, so with `remember` the code is posted with `user_agent => $ua` (the
person's own browser, when the caller has it) or a generic browser string.

A session `Odoo::Ops::Context` for a user with two-factor on dies at
`open_session` with `kind fault`, category `second-factor-required` and the `fix:`
line; with `defer_login => 1` the caller then calls `$ctx->complete_totp($code)`,
or passes `open_session( $password, trusted_device => $value )`. The audit
records the sign-in that needed a code and each code step as `web` calls
(`session.authenticate`, `session.totp`) with `second_factor: totp`, the outcome
and, for a refused code, `fault_category: second-factor`. The password, the code
and the trusted-device value are never in it.

Probed live on 16, 18, 19 and hr18, 2026-10-17 (`t/62-session-totp-live.t`):
the route is `/web/login/totp` and the fields `csrf_token`, `totp_token`,
`remember` on each; 17 not probed.

## Credential changes (`core.credential`)

A plan and its journal are files, so a password given to one would be kept at
rest. `core.credential` is the operation that changes a person's own
credential and keeps nothing: it is `immediate`, a kind of its own. It has no
plan, no run folder, no journal and no approval; it does the action at once, as
the person whose credential the context holds, and answers what is now true.
`oom-ops list` marks it `now`, where an operation is otherwise `read` or
`write`, and `oom-ops describe core.credential` says `immediate`. Password
change and two-factor only; it changes your own login, never another's.

| Action | Takes | Does |
|---|---|---|
| `change-password` | `old`, `new` | Odoo's `res.users.change_password(old, new)` as the user. Answers Odoo's answer (`answer: 1`); the password is not read back. |
| `totp-enable` | step one: `password`; step two (`wizard=N`): `password`, `code` | Odoo's own enable wizard. Step one answers `wizard`, `secret` and `uri` once, to the caller only, for the person to scan. Step two gives the authenticator's code and reads `totp_enabled` back. |
| `totp-disable` | `password` | `action_totp_disable` through Odoo's identity check; reads `totp_enabled` back. |

The secrets are not parameters. A Perl program gives them to `perform` in
memory:

    my $op = Odoo::Ops::Core::Credential->new( ctx => $ctx, params => { action => 'change-password' } );
    my $now = $op->perform( old => $old, new => $new );
    # { action => 'change-password', answer => 1 }

`oom-ops run core.credential --set action=change-password --conf F` reads them
from standard input, one per line (`old` then `new`; `password` then, for step
two, `code`), and asks for them without echo when standard input is a terminal.
A secret given as `--set old=...` is refused by name (it would sit in shell
history), `--check` has nothing to plan, and a line missing from standard input
is refused naming it. The answer is printed as JSON; with `totp-enable` step
one it holds the secret and the URI, and nothing else the command prints holds
a secret.

The context's credential is the person's: a `password` or `session` credential
(`Odoo::Ops::Context->new( config => $c, credential => { login => $l, session => $sid } )`),
or a key given in memory for `change-password`. The two-factor actions need a
web session, because Odoo's identity check belongs to one: over an API key they
are `refused/needs-session`, and on an instance without the `auth_totp` module
`refused/not-applicable`.

What Odoo answers is passed on in Odoo's words, with its category: a wrong old
password is the `credential` fault `Access Denied`; a blank new password is
`Setting empty passwords is not allowed for security reasons!`; a wrong code is
a `validation` fault, `Verification failed, please double-check the 6-digit
code`, and the wizard stays so the code can be given again; a wrong password at
the identity check is `Incorrect Password, try again or click on Forgot Password
to reset your password.` A password policy the instance has is Odoo's to
enforce and arrives the same way.

Odoo ends the session a password was changed on: the next call on it is
refused, and the person signs in with the new password (and, with two-factor
on, the code, through the session transport's `complete_totp`).

The audit holds one `credential` event for each action, whatever its outcome:
the `action`, the login (who), the `outcome` and, for a fault, its
`fault_category`. No password, code, secret or URI is in it, and no length of
one; the command line's `command` event names `action` among the parameters
and gives no value. The answers, the errors and the output carry none either.

The Odoo path on every series probed (16, 18, 19 and hr18; 17 not probed) is
the same calls, as the user: `res.users.change_password` (a model method;
`@api.model`); `res.users.action_totp_enable_wizard`, then the wizard's
`secret` and `url` read from `auth_totp.wizard`; `auth_totp.wizard.enable`
(16 and 18 read the code from the wizard's `code`, written first; 19 from
the call's `context.code`); `res.users.action_totp_disable`; each of the last
three answers `res.users.identitycheck` when the session has not just been
checked, and `run_check` finishes it (16 and 18 read the password from the
wizard's `password`; 19 from `context.password`); `totp_enabled` read back
from `res.users`. Proved 2026-10-17 by `t/65-core-credential-live.t`: 47
checks on each of 16, 18, 19 and hr18, with a stamped user who changes the
password (the new one signs in, the old one does not), turns two-factor on with
a computed code, signs in through the TOTP step, turns it off and changes the
password again through `oom-ops` with the secrets on standard input; the
instances have no password policy that refuses a one-character password.

## Files on records (`core.attach`, `core.fetch`)

`core.attach` puts files on any record; `crm.attach` is its wrapper for
leads.

    oom-ops run core.attach --conf site.conf --set rows=files.jsonl
    {"model":"res.partner","record":"ref=C001","file":"/data/contract.pdf","replace":true}

A row is `model` (physical), `record` (an id, or `field=value`), `file`,
and optionally `name`, `mimetype` (else from the extension) and
`replace`. Buckets: `attach`, `unchanged` (an attachment of that name
with that content is already there), and holds `exists` (that name,
other content, no `replace`), `unknown-record`, `ambiguous-record`,
`file-missing`, `too-large` (`max_bytes`, default 25 MB),
`duplicate-in-source`, `invalid`. The plan never carries a file's bytes,
only its path, size and SHA-1 (a file given as bytes, see "File parameters", is a blob
reference and a digest); apply reads the file again and refuses
(`changed-since-plan`) when the checksum differs, and reads back id,
`file_size` and `checksum`, never the content. With `replace` the new
attachment is made first and the old one of that name is removed after
it, with its name, size and checksum as the before-image. `revert` holds the
new attachments as `irreversible`: OOM defines no inverse for an attachment,
and Odoo deletes an attachment with the record it is on, so the hold says the
attachment goes when its record is deleted.

`core.fetch` is the other direction: `model` and `record` (or
`attachment` by id), optionally `name`, and `dir`. Each attachment is
written to `dir` (made 0700) as a 0600 file named by its attachment name
made safe (base name, odd characters `_`), never overwriting unless
`overwrite=1`. The report's `rows` give id, name, path, size, Odoo's
checksum and `checksum_ok`; content is never printed. A link attachment
is listed as skipped. Odoo's own access rules decide what may be
fetched: an attachment on a record the acting user cannot read is
refused. Live on 16, 18 and 19 (`t/36-core-attach-live.t`).

## Documents (`core.reports`, `core.report`)

A command that prints a report, or downloads an attachment, is two things:
fetching the document from the remote end to the calling service, and what
is done with it there. OOM does the first; the second (printing, running a
command) is a later tool's. Both operations are reads.

    oom-ops run core.reports --conf site.conf --set model=sale.order
    oom-ops run core.report  --conf site.conf --set report=sale.report_saleorder \
        --set model=sale.order --set record=name=S00042 --set dir=out/

`core.reports` lists the reports an instance has: `model`, or `name` (a
substring of the report's name or `report_name`, case-insensitive), or both.
Each row has `id`, `name`, `report_name` (the value `core.report` takes),
`report_type` (`qweb-pdf`, `qweb-html`, `qweb-text`), `model`, `attachment`
(the attachment name expression as Odoo holds it, or null), `attachment_use`
(as Odoo holds it; null where the series has no such field),
`print_report_name` and `binding` (bound to the model's print menu). `fields`
(`--schema`) says what each is.

`core.report` writes one file per record under `dir` (made 0700), mode 0600,
named by `name` (one document only) or, by default, Odoo's `print_report_name`
when that is a plain quoted string, else `<report_name>-<id>.<format>` (dots of
the report name kept), made safe the way `core.fetch` makes names safe. A file
already there is refused (`refused/exists`, exit 1, fix `pass --set overwrite=1`)
unless `overwrite=1`, before anything is rendered. The file is the last thing
looked at: the report, the record, the source and the session are answered
first, so `source=attachment` into a directory that already holds the file is
`refused/no-stored-copy` (the report has no attachment expression, or the record holds no attachment) and
a render without a web session is `refused/needs-session`, whether or not the
file is there; `refused/exists` comes only when the answer would otherwise be
written.
`report` is a `report_name` (`sale.report_saleorder`) or the xml id of the
report action (`sale.action_report_saleorder`); the records are `model` with
`record` (an id or `field=value`) or `ids` (comma-separated), exactly one of
`record` and `ids`; `format` is `pdf` (default), `html` or `text`. The row
carries `report`, `report_name`, `model`, `id`, `display_name`, `format`,
`source`, `path`, `size`, `sha1` (of what was written) and, for a pdf, `pages`
(the `/Type /Page` objects counted in the bytes: approximate, a pdf that packs
its page objects counts fewer). The report carries the report and the ids, so
a reviewer sees which documents a run fetched; nothing of the content is
printed or journalled. `record_reads` and `--check` apply as to any read. The
render is audited as a `web` call (`report.render`) with its outcome.

`source` says where the bytes come from.

- `render` (default): a GET of `/report/<format>/<report_name>/<id>` over the
  web session, one request per record, accepted only when the answer is the
  format asked for (status 200; `application/pdf` and a leading `%PDF-` for a
  pdf; `text/html` for html; text for text). Odoo renders in that answer and
  its render method is private on 16 and later, so no RPC call can do it: the
  connection must hold a web session, which a config with `credential =
  password` opens (see "Credentials"). Over any other transport the call is
  refused `refused/needs-session`, with the fix. An HTTP error whose page
  carries Odoo's message is a `fault` naming the report and the record with
  that message as Odoo worded it (`core.report: report X for account.move 92:
  HTTP 400 Bad Request: ...`), and no fix about the url or the CA file. A
  timeout, no answer, a TLS failure or an error page with no message from
  Odoo is a `transport` error naming the report and the record; a timeout adds that the render runs inside
  one worker under the server's time limit.
- `attachment`: the newest stored `ir.attachment` of the record of the
  format's mimetype, read as `core.fetch` reads one, with Odoo's checksum
  compared (`checksum_ok`). Odoo looks a stored copy up by the name its report's
  `attachment` expression gives; when that expression is a plain quoted string
  the copy of that name is chosen. Otherwise the report names its stored file
  with an expression OOM does not evaluate, so OOM takes the newest PDF
  attached to the record, and the row's `note` says so: `stored_name` is the
  file it took. The row carries `stored` (the attachment id) and `stored_name`
  (its file name) as a render row does, beside `source` (`attachment N`),
  `stored_at` and `checksum_ok`. A report with no `attachment` expression is
  `refused/no-stored-copy` (`report X has no attachment expression`), and so is
  a record without an attachment (`no attachment on account.move 92 for report
  X`); the fix names `source=render`. No session is needed.
- `auto`: the stored copy when the report stores one and the record holds one,
  else render.

`inline=1` returns each document in its row instead of writing a file, for a
program that hands the bytes on (a page that sends a pdf to a browser):

    oom-ops run core.report --conf site.conf --set report=sale.report_saleorder \
        --set model=sale.order --set record=name=S00042 --set inline=1 --json

The row carries `content_base64` (the bytes, base64 on one line), `name` (the
file name the document would have had; `name` sets it for one document),
`mimetype` (`application/pdf`, `text/html` or `text/plain`), `bytes`, `sha1`
and, for a pdf, `pages`; it has no `path`, and the report has `inline: 1` and
no `dir`. `dir` and `inline` are exclusive (`usage`), and one of them is
needed. `source`, `format`, `ids` and the session rules are as for a file.
`max_inline_bytes` in the config (default 10 MiB) caps the bytes of one
report, all its documents together: a larger render or stored copy is
`refused/too-large`, naming the size, the cap and the fix (`dir=`, or a larger
cap), so a page cannot pull an unbounded file through memory. The audit line
of the read (`read`, op `core.report`) names the report and the bytes and holds
no content. A pack calls `core.report` inline through `Odoo::Ops::Pack->read`
(its operation declares the models in its `read_scope`: `ir.actions.report`,
`ir.model.data`, `ir.attachment` and the model printed) and needs no render of
its own; the composed read is audited as a read of its own.

`options` (a map) is the data a report is printed with, sent to the report route as Odoo's own print action sends it (`?options=<json>`, which the route merges into the data of the render). A report that renders from a wizard's data needs it: the statements of OCA `partner_statement` are printed with the map the module's wizard builds (`date_end`, `company_id`, `partner_ids`, `show_aging_buckets`, `show_only_overdue`, `filter_non_due_partners`, `filter_negative_balances`, `account_type`, `aging_type`, `excluded_accounts_ids`, and `is_outstanding` or `is_activity` with `date_start`). A render with options is always a render: `source` other than `render` is `usage`, since a stored copy was made without them. Proved on 16 and 18 by `packs/credit/t/20-credit-live.t` (2026-10-21), offline by `t/48-core-report.t`.

A record that is a draft (the model has a `state` field and it reads `draft`)
printed through a report that stores a copy makes the result carry `notes: [
"the stored copy is this draft's; Odoo keeps the first stored copy and does not
refresh it after posting (MAPPER-SPEC section 9)" ]`, and `fields` says so for
`stored`. Odoo cannot say, once the record is posted, that its stored copy was
made while it was a draft, so a row that has a stored copy (a render that
stored one, `source=attachment` or `auto`) carries `stored_at`, the copy's
`create_date`, for a caller to compare with the record's `write_date`.

A render of a report that has `attachment` set may leave a PDF stored on the
record (or reload one when `attachment_use` is on); the row's `stored`, when
present, is the attachment id Odoo created or reloaded, read from the record
after the render, and
`stored_name` is that attachment's name (the name a person finds it by in Odoo;
`stored` is the id, `stored_name` the name). A
report with `attachment` set and `attachment_use` off stores on the first render
only: Odoo keeps that copy and makes no other while it exists, so a later
render's row has no `stored` (live on 16, the invoice).
The report's template must carry `data-oe-model` and `data-oe-id` on the div of
class `article`, or Odoo refuses to store it and answers 400 with that reason.

Identity: the file name carries the record's id and the report, the row
carries the sha1, and each response is accepted only when it is the format
asked for, so two services fetching the same record at once each get their own
response; one document is never taken for another's.

The multi-host caveat. A web session is a file in the data directory of the
host that opened it, and an attachment's bytes live in that host's filestore
unless it is shared. Where Odoo runs several workers or hosts without a shared
session directory or a sticky session cookie, a request that lands on another
host is answered with a login redirect. The session transport keeps every
cookie any response sets (a balancer's sticky cookie too) and sends them all
back, so the calls and the report route stay on the host that holds the
session. A lost session (a login redirect, or an HTML page where a pdf was
expected) is opened again once from the password file and the request retried
once; if that fails too the call is refused `transport/session-lost`, and the
fix is on the server: a sticky session cookie or a shared session directory.
The same reopening covers an RPC call that meets an expired session: Odoo
refuses such a call before it runs the method, so it is sent again once on the
new session. A session the caller holds (`credential = session`) has no
password to open another with, so its loss is refused without a retry. A
filestore that is not shared leaves a stored copy's bytes on the host that
wrote them, so `source=attachment` from another host may find none.

### Worked example: an invoice, a sale order, a purchase order

The question a service asks is "print this invoice and give me the file". Ask
the instance which report, then print; the three documents the live test
prints (`t/48-core-report-live.t`) are these. `C` is a config with
`credential = password`.

    oom-ops run core.reports --conf C --set model=account.move
    oom-ops run core.report  --conf C --set report=account.report_invoice_with_payments \
        --set model=account.move --set record=name=INV/2026/00005 --set dir=out/
    oom-ops run core.report  --conf C --set report=sale.report_saleorder \
        --set model=sale.order --set record=name=S00042 --set dir=out/
    oom-ops run core.report  --conf C --set report=purchase.report_purchaseorder \
        --set model=purchase.order --set record=name=P00007 --set dir=out/

`core.reports` shows which reports the Print menu binds (`binding`) and each
one's `attachment` expression, so choose
the report by the document (`t/48-core-report-live.t` read the bindings on 16,
18 and 19 on 2026-10-16: for `account.move` on 18, `account.report_invoice` and
`account.report_original_vendor_bill` are bound and
`account.report_invoice_with_payments` is not). Use
`source=render` for all three (the default; an order or invoice that is still a
draft prints as a quotation or a draft invoice, so confirm or post first: `sale.confirm`, `purchase.confirm`, `account.post`). The
row says `source: render`, the `path`, `size`, `sha1`, `pages`, and the record's
`id` and `display_name` (the invoice's number). Where `core.reports` shows
`attachment` set and `attachment_use` off, which is the invoice on 16, the row
also says `stored`, the copy Odoo made on the move the first time; Odoo keeps
that copy and makes no other while it exists, so a later render names none and
`source=attachment` (or `auto`) returns the first print, not a fresh one. On 18
and 19 the invoice, sale order and purchase order reports store nothing, and
`source=attachment` is `refused/no-stored-copy` (`no attachment on <model> <id> for
report <name>`). A draft purchase
order prints as a request for quotation with `purchase.report_purchasequotation`.

Live on 16, 18 and 19 (`t/48-core-report-live.t`, which also prints a sale order, an
invoice and a purchase order, see `docs/use-cases/documents.md`); 17 is not probed.

## Confirming, cancelling and posting (`sale.*`, `purchase.*`, `account.*`)

A state is changed through Odoo's own action, never written. A sale order's
`state`, a purchase order's and an account move's are driven by methods that
make the delivery, the receipt, the number and the accounting entries; a
write of `state` skips all of that and leaves a record Odoo does not
recognise. Seven operations run the actions, each as one change in bucket
`transition` with the state before and the state it must read afterwards:

    oom-ops run sale.confirm     --conf C --set order=12          # or order=name=S00012
    oom-ops run sale.cancel      --conf C --set order=12 [--set draft=1]
    oom-ops run purchase.confirm --conf C --set order=7
    oom-ops run purchase.cancel  --conf C --set order=7  [--set draft=1]
    oom-ops run account.post     --conf C --set move=31           # or move=name=INV/2026/00005
    oom-ops run account.cancel   --conf C --set move=31
    oom-ops run account.draft    --conf C --set move=31

The record is an id or `name=` with the number Odoo shows. The transitions,
the states each works from, the context and the method names are in
`profiles/sale|purchase|account/<series>.yaml` (16, 18 and 19; 17 and 20 are
refused by name, code `series`), so a series is a profile and a probe away.

| Operation | Odoo's action | Works from | Ends in | Undo (a revert runs) |
|---|---|---|---|---|
| `sale.confirm` | `action_confirm` | `draft`, `sent` | `sale` (`done` where the company locks on confirmation, 16 and 18) | `action_cancel` then `action_draft`: a draft again; the deliveries it made stay, cancelled |
| `sale.cancel` | `action_cancel`, with `disable_cancel_warning` | `draft`, `sent`, `sale` | `cancel`; with `draft=1` also `action_draft`, ending `draft` | a plain cancel: `action_draft`; with `draft=1`: held, nothing to take back |
| `purchase.confirm` | `button_confirm` | `draft`, `sent` | `purchase` (`done` where locked); with double validation `to approve`, reported unverified | `button_cancel` then `button_draft`; the vendor price line stays |
| `purchase.cancel` | `button_cancel` | `draft`, `sent`, `to approve`, `purchase` | `cancel`; with `draft=1` also `button_draft` | a plain cancel: `button_draft` |
| `account.post` | `action_post` | `draft` | `posted`, with its number | `button_draft`; the number stays consumed |
| `account.cancel` | `button_cancel` | `draft` | `cancel` | `button_draft` |
| `account.draft` | `button_draft` | `posted`, `cancel` | `draft` | a move that was posted: `action_post` (the same number); one that was cancelled: `button_cancel` |

`sale.cancel` sends the context that skips the confirmation wizard Odoo 16
and 18 open for an order that is not a draft (`disable_cancel_warning`):
without it the call returns the wizard's action, changes nothing, and the
state would not read `cancel`. 19 has no wizard and refuses a locked order.
With `draft=1` the plan is still one change (cancel then draft); on a
cancelled order it is `action_draft` alone. Cancelling is the step before
deleting: Odoo deletes a purchase order only from `cancel`, a sale order
from `draft` or `cancel`, an account move from `draft` or `cancel` (and a
posted move not at all).

Holds, each with the reason a person acts on:

- `already`: the record is in a state the operation ends in.
- `state`: Odoo's action does not work from this state. The reason names the
  state, the states it works from and what gets there: `sale.order 12
  (S00012) is in state cancel; sale.confirm works from draft, sent: oom-ops
  run sale.cancel --set order=12 --set draft=1`. Also a locked order on 19
  (`locked` set; unlock it in Odoo), and a purchase order in `to approve`
  (it waits for an approver in Odoo; OOM has no operation for approval).
- `posted` (`account.cancel`): the move is posted; `account.draft` returns it
  to draft first. Odoo 18 and 19 would take it through draft themselves; OOM
  puts the step in its own operation so the plan shows it.
- `ambiguous`: `name=` matches more than one record; give the id.
- `unknown-<model>`: no record matches (`unknown-sale.order`,
  `unknown-purchase.order`, `unknown-account.move`).

`sale.confirm` also says what the confirm reserved. After the action, in the
same run and through the operation's own client, it reads the moves of the
order's lines (`stock.move` with the `sale_line_id` of the order, those not
cancelled counted) and their move lines, and the change's `returned.reservation`
(in the result's `custom` and in the journal) is

    { fully_reserved: 1|0, moves: N,
      order_lines: [ { order_line, product_id, demand, reserved, state,
                       moves: [ { id, state, demand, reserved } ],
                       lines: [ { lot, lot_name, location, location_name, quantity } ] } ] }

`demand` and `reserved` are in the product's unit of measure: the sum of the
moves' `product_qty` and of their move lines' reserved quantity (`reserved_qty`
on 16, `quantity_product_uom` on 18 and 19, from `profiles/sale_stock/`).
`state` is the state the line's moves share, `mixed` when they differ.
`fully_reserved` is `1` when the order has at least one move and every line's
`reserved` reaches its `demand`; an order with no move (a service, a product
that is not stocked) reads `0` with `moves` `0`, which tells it from a short
one. It decides nothing: a confirm that left a line short is a confirm, and
what to do with a short order is the caller's. The read is made only where the
server has the module `sale_stock`; where it has not, nothing is read and
nothing is said, and where its profile does not match the server the plan notes
why. If the read fails the result says so (`returned.reservation_not_read`,
Odoo's words) and the confirm stands. In a warehouse that delivers in one step
the order's move is reserved at once; in two or three steps the order's move is
the last step and the report says what the line's moves hold: on the 16 demo
(`pick_ship`) the move is `waiting` with nothing reserved (the picking upstream
holds the reservation), on the 18 and 19 demos the same warehouse reserves on
the order's move. Probed live on 16, 18 and 19 and on shop16 against the move
lines read by hand (`t/112-core36-live.t`, 2026-10-19).

Apply reads the state back and verifies it. A purchase order that Odoo left
in `to approve` (double validation) is reported unverified with the state it
reached in the journal's `returned`. `account.post` records the number Odoo
assigned in `returned.name`; a draft carries `/` (16) or no name (18, 19)
until it is posted.

What each action makes Odoo do is in the behaviour files
(`behaviours/sale.order|purchase.order|account.move/<series>.yaml`) and shown
on the plan like any effect: a sale confirm makes the deliveries of the
warehouse's route for the goods lines and invoices nothing; a purchase
confirm makes a receipt and adds the vendor's price line to each product
(it stays after a cancel); a post takes the number and consumes the sequence
for good. The undo cannot restore these: a revert of a confirm returns the
record to draft, and the delivery or receipt it made stays, cancelled.

Not here: invoicing an order (the invoicing wizard), receiving or delivering
(`stock.dispatch`), payments, approval of a purchase order, unlocking.

Live on 16, 18 and 19 (`t/49-documents-pack-live.t`, offline `t/49-documents-pack.t`;
the live runs are in `docs/TEST-RESULTS.md`); 17 is not probed.

### Reconciling (`account.reconcile`, `account.unreconcile`, `account.statement_undo`)

Odoo reconciles journal items (`account.move.line`) against each other with `reconcile()`, takes a reconciliation back with `remove_move_reconcile()` and puts a bank statement line back to liquidity plus suspense with `action_undo_reconciliation()`. The three operations plan those calls with what Odoo holds about the items and read the result back. Each takes `lines`, comma-separated ids, and plans one change; series 16 and 18 (any other is refused `series`). They add no rule of their own: where a plan holds the call the reason is a fact read from the items, in Odoo's words where Odoo words it, and Odoo is still the authority at apply.

    oom-ops run account.reconcile       --conf C --set lines=696,698
    oom-ops run account.unreconcile     --conf C --set lines=696
    oom-ops run account.statement_undo  --conf C --set lines=7

`account.reconcile` shows each item (its entry, account, partner, residual) and the outcome the residuals point to: `full` (they net to zero) or `partial` with the amount left open and on which side (items in different currencies say the outcome follows Odoo's rate and is read back). It holds, naming the fact: `unknown-line`; `not-posted` ("You can only reconcile posted entries."); `already-reconciled` ("You are trying to reconcile some entries that are already reconciled."); `not-reconcilable` ("Account X does not allow reconciliation. First change the configuration of this account to allow it."); `different-account` ("Entries are not from the same account: A != B"); `different-company`. Apply refuses `stale` when an item's residual or reconciled state is not the plan's, calls `reconcile`, and reads back each item (`reconciled`, `residual`, `matching_number`, `full_reconcile_id`), the partial reconciles made (id, the two items, amount, date), the full reconcile if one was made and the `outcome` (`full`, `partial` or `none`, with `residual_left`). It is verified when a partial was made and the outcome is the one planned. Odoo's own answer to the call is not read (16 answers with record sets, 18 with nothing; the items are the evidence). A revert removes the partial reconciles this run made (`unlink` on them, which is what `remove_move_reconcile` does to the items' own) and leaves one the items held before; a run that made none is held `irreversible`.

`matching_number` differs by series. On 16 it is the full reconcile's name (`A17`) or the literal `P` for any partial; on 18 it is the full reconcile's id as text (`9`) or `P` and a number for each connected group of partials (`P15`). The full reconcile has a `name` on 16 and none on 18. Read the partial reconciles and the full reconcile for what is matched with what.

`account.unreconcile` names every partial that goes (id, the two items, amount, date, the full reconcile it belongs to), the full reconciles dissolved and the items those partials joined that were not named (released as well). Holds: `unknown-line`, `not-reconciled` (an item with no partial). Apply refuses `stale` when the partials are not the ones planned, calls `remove_move_reconcile` and reads back that they are gone, the full reconciles dissolved and every item the partials joined (`reconciled`, `residual`, `matching_number`). Revert reconciles the items the partials joined again; Odoo allocates the amounts as it does for any reconcile, so when the items had several partials the ones made may differ from the ones removed.

`account.statement_undo` names what Odoo will remove: each counterpart line of the statement line's entry (the lines on neither the journal's liquidity nor its suspense account: account, partner, balance, matching number), each payment made for the line (`payment_ids`) and the partials. Holds: `unknown-line`; `not-reconciled` (the entry holds only liquidity and suspense and no payment). Apply refuses `stale` when a counterpart line is gone, calls the action and reads back `removed_lines`, `partials_removed`, `payments_removed`, `remaining_lines` and each statement line's `is_reconciled` and check flag (`to_check` on 16, `checked` on 18, with the meaning inverted: 16 flags a line that needs checking, 18 a line that has been checked). It cannot be reverted: Odoo deletes the counterpart lines and the payments and OOM does not recreate them; `oom-ops revert` holds it `irreversible` and says what was removed. To match the line again, reconcile its items with `account.reconcile`.

The live login of the demo instances may not create a bank statement line (it does not hold Odoo's Accountant group), so `account.statement_undo` was met live as far as its hold and its plan against the server; the apply is proved offline (`t/154-acct40-recon.t`) and from Odoo's source, and the behaviour file says so. Live on 16 and 18 for `account.reconcile` and `account.unreconcile` (`t/153-acct40-live.t`, 2026-10-21); offline `t/154-acct40-recon.t`.

## What an empty value is

Odoo answers `false` for an empty char, text, html, date, datetime,
selection, binary, reference and many2one. OOM decides by the field's type
from `fields_get`, never by the value: a field of one of those types that
Odoo sends as `false` is empty, and every read gives it as `null` (undef in
Perl). That holds for `core.read`, for the `--json` output of every read
operation, and for the mapper's rows, records and sets, because all of them
are the one read (`Odoo::Client::execute_kw` for `read` and `search_read`).
What stays as it is:

- a string `"0"` is a value. As JSON it is quoted, and an empty field is
  `null`, so the two are told apart;
- an integer or float `0` is `0`;
- a boolean reads `1` or `0`, as every read of one has. A boolean is never
  `null`: an unset one is `0`. `core.import` takes `true`, `false`, `1`, `0`,
  `yes` and `no` for a boolean field;
- a many2one that is set is `[id, label]`, and `core.read` prints it as its id
  and `<field>_name`.

A before-image records an empty field as `null`, and the undo writes Odoo's
`false` back: a `revert` of a write over an empty char, html or date leaves it
empty, never `0` or `"0"`. A journal written when the empty field was recorded
as `0` reverts the same way: for a field of those types the undo reads that
`0` as empty. A `0` recorded for an integer, float or boolean field is a `0`.
In a difference between a before-image and the live record (`stale`,
`changed-since`) a number `0` and an empty are the same, and the string `"0"`
is not. Probed live on 16 and 18 (`t/54-empty-values-live.t`: a partner's
`function`, `phone`, `comment` and, on 16, `date`) and on hr18 (`hr.employee`
`mobile_phone`, `departure_description`, `birthday`).

## Archiving and reading back (`core.archive`, `core.unarchive`, `core.read`)

An archive is Odoo's own: `core.archive` calls `action_archive` on the
records and `core.unarchive` calls `action_unarchive`. `active` is never
written (a write skips what the model does when it archives), the apply reads
`active` back and the change is verified only when it reads as planned.

    oom-ops run core.archive   --conf C --set model=res.partner --set record=ref=C001
    oom-ops run core.archive   --conf C --set model=product.product --set ids=99,100
    oom-ops run core.unarchive --conf C --set model=res.partner --set ids=189
    oom-ops run core.read      --conf C --set model=sale.order --set 'domain=[["name","=","S00134"]]'

The records are `record` (an id, or `field=value` such as `ref=C001`; a value
that matches more than one record is refused with the ids named, give `ids`)
or `ids` (comma-separated), exactly one of them. One change per record, in
bucket `archive` (`unarchive` for the mirror), a `custom` change whose line
reads `res.partner 189 (Name): active -> archived` and whose journal and result
entry carry the kind `archive` (`unarchive` for the mirror). The holds:

- `already`: the record is archived already (active already, for
  `core.unarchive`);
- `unknown-record`: no record has that id or matches that `field=value`;
- `no-active-field`: the model has no `active` field (`res.country`, for one).

A revert takes either back through the opposite action (`undo-unarchive`,
`undo-archive`). Archiving is the end state for what a revert holds as
`referenced` or `changed-since`: a partner an order was confirmed for, a
product a confirm left stock moves on. Odoo's counters and the cancelled
stock moves are not undone; the revert's fix line for such a record ends
`or archive it: oom-ops run core.archive --conf <conf> --set model=<m> --set ids=<id>`.
Archiving a partner that has contacts does not archive them (probed on 16, 18
and 19: the contacts stay active). `mailing.archive` stays as it is, with its
own holds for a mailing; `core.archive` is the general one.

`core.read` is the plain read: `search_read` on any model, nothing written.
It is not an import's `--check` (that compares a file with Odoo). `model` is
required; `domain` is a JSON domain (default `[]`); `fields` is a
comma-separated list (default `id,display_name` and the model's `state` when it
has one); `ids` narrows to those ids; `limit` defaults to 80 and the report
says `limit_reached` when the rows ran out of limit, not of records; `order` is
Odoo's order string; `archived=1` includes inactive records. `offset` skips that
many matching rows (in the order asked) so a caller can page through a queue
larger than one answer: with `total=1`, or any `offset` above 0, the report adds
`total`, the number of records the whole domain matches now (Odoo's
`search_count`, read live and never from the data cache), and `offset` says the
rows skipped; the last page is the one where `offset` plus `count` reaches
`total`, and an order that ends in `id` keeps rows from moving between pages
(without `offset` and `total` the answer is what it was; `count` is always the
rows of this answer). Rows are as Odoo
returns them, except a many2one, which is its id under the field's name and its
label under `<field>_name` (both null when empty; the label is
`portable_type: text`). `--schema` prints the
`fields` block for the fields asked: type, portable type, label, comodel,
selection values. An unknown model or field is a `usage` error naming it, with
the fix `oom-ops describe core.read` and `fields_get`. The read scope is the
model's `search_read` and `fields_get` (and `search_count` when a total is asked), nothing else; with `max_age` it adds the
model's `read_group` (and that of the pricelist models for `pricelist`), the
signal of "Data cache", which also says what `cached`, `age`, `checked` and
`live` in the report mean. `core.get` takes `max_age`, `pricelist` and `context` the same way.

`context` is a JSON object of Odoo context keys, sent with the read, from a short list: `warehouse`, `location`, `lot_id`, `pricelist` and `partner_id` (a whole number above 0, an id), `quantity` (a number), `lang` and `tz` (text), `active_test` (true or false) and `to_date` and `from_date` (`YYYY-MM-DD` or `YYYY-MM-DD HH:MM:SS`). Odoo computes some fields for a context, so the read is how a caller asks for them: `free_qty` and `qty_available` of a product for one `warehouse`, `location` or `lot_id`. A key outside the list is a `usage` error naming it and the list; a value of the wrong kind names the key. `pricelist` is the same as `context.pricelist`: both given and different is refused, and `archived=1` is `active_test` false (with `context.active_test` true it is refused). The data cache keys on the context: a read for one warehouse is not answered from the file of another, and the order of the keys is no difference. Probed live on 16, 18 and 19 (`t/112-core36-live.t`, 2026-10-19): `qty_available` with `warehouse` and with `location` equals the figure read by hand; on shop16 the survey's almonds read 37.75 for the shop warehouse and 137.75 with no context.

Series: probed live on 16, 18 and 19 (`t/50-core-archive-read-live.t`,
2026-10-16); 17 not probed.

## Deleting records (`core.delete`)

`core.delete` removes named records of a model whose behaviour file says they may be removed, in the states it names, through Odoo's own `unlink`. There is no
revert: Odoo removes the records and what cascades from them, and a delete is the one change `oom-ops revert` cannot take back.

    oom-ops run core.delete --conf C --set model=hr.payslip --set ids=41,42 --set marker="TEST COPY"
    oom-ops run core.delete --conf C --set model=mailing.mailing --set ids=9

What may be deleted is a behaviour fact, in a `delete:` key of `behaviours/<model>/<series>.yaml`, distinct from `unlink_requires` (what Odoo allows): `states` (the
values of the state field in which a record may go), `noun`, `evidence`, and an optional `parent` (a many2one: the parent's state is read instead, so a timesheet line is
judged by its sheet, and a line on no sheet may go). The file is refused (`config`, naming the file) when `states` are not among `unlink_requires` states for the same
rule. The shipped rules: `hr.payslip` and `hr.payslip.run` in `draft` (18), `mailing.mailing` in `draft` (16, 18) and `account.analytic.line` on a sheet in `new` or `draft`
(18; where `hr_timesheet_sheet` is not installed the line has no `sheet_id` and no rule applies). A model with no `delete:` key is refused `refused/not-deletable`, naming
the series and the models that are deletable on it.

With `marker`, every record's display name must contain it (case-sensitive), else the record is held `no-marker`: the guard that makes clearing test leftovers safe by
construction. Without it, more than 20 records in one call is refused `refused/too-many` as a whole, with a fix line saying to name a marker or split the call.

The plan names each record and what Odoo does beside it. The line reads `hr.payslip 41 (TEST COPY a): deleted for good through Odoo's unlink; deleted with it: 6
hr.payslip.line (101, 102, ...); goes with it: 1 attachment and 2 messages; stays: ...; it has no revert`. The records that go with it are read from `ir.model.fields`:
every many2one that points at the record's model with `on_delete = cascade`, named by model, id and display name in `vals.cascade` and counted, to three levels. The
attachments (`ir.attachment` by `res_model` and `res_id`) and messages (`mail.message` by `model` and `res_id`) of each record are counted. A record that points at it
with `on_delete = set null` stays and loses its link, and the plan says so: deleting a payslip batch leaves its payslips (`hr.payslip.payslip_run_id` has no `ondelete`),
named in `vals.stays`. A reference Odoo restricts is left to Odoo (its refusal comes at apply).

The before-image of each change is a full read of the record's stored fields, kept in the journal; a binary field is recorded by name and byte length in `vals.binary`
and its content is never read into the plan or the journal. A field this login may not read is named in a plan note.

The holds:

- `unknown-record`: no record has that id;
- `not-deletable-state`: the record's state (or its parent's) is outside `delete.states`; the reason names the record, the state and the allowed states;
- `no-marker`: a marker was given and the record's name does not contain it;
- `cascade-state`: a record Odoo would delete with it is in a state its own model cannot be deleted from (its `unlink_requires`), so Odoo would refuse the whole unlink;
- `cascade-deep`: Odoo would delete records more than three levels below it; the reason names the path.

Apply is one `unlink` call on the ids that go, so Odoo's own checks see the set; a refusal (a payslip Odoo will not delete, a posted-locked payslip) is a `fault`
carrying Odoo's message as Odoo gave it, the run stops and nothing is deleted. Each id is read back as gone. A revert holds each change `irreversible`, naming the
record and the journal entry whose `before` keeps what was read first. A journal that ended with the answer unknown is settled by the record's absence on resume.

## Grouped reads (`core.group`)

`core.group` is Odoo's `read_group` as a read operation: one row per group, nothing written. Use it for the questions a list of records answers badly (how many, how much, per what) and then drill into a group with `core.read`.

    oom-ops run core.group --conf C --set model=account.move.line \
        --set 'domain=[["parent_state","=","posted"]]' --set groupby=partner_id,date:month \
        --set fields=balance:sum,id:count --set orderby='balance desc' --set limit=20

`model` and `groupby` are required. `groupby` is a comma-separated list of fields, each with Odoo's date granularity where it is a date or datetime (`date:month`; also `day`, `week`, `quarter`, `year`); every level is grouped at once (`lazy` is off), so two fields give one row per pair. `fields` is a comma-separated list of aggregates written `field:aggregate` (`balance:sum`, `amount:avg`, `partner_id:count_distinct`; also `min`, `max`). `orderby` is Odoo's order string for the groups (`balance desc`, `__count desc`), `limit` defaults to 80 groups, `offset` skips groups, `domain` is a JSON domain (default `[]`), `archived=1` includes inactive records and `context` is the JSON object of the keys `core.read` takes. A row is as Odoo returns it: the group-by values (a many2one as `[id, label]`; a date as the granularity's label, with its range under `__range`), the aggregates under their field names, `__count` (the size of the group) and `__domain`, the domain that selects exactly the group's records, so `core.read --set 'domain=<__domain>'` lists them. The report holds `count` (the groups returned), `rows` and `limit_reached` when `count` equals `limit`.

An unknown model or field, an aggregate that is not Odoo's or a granularity on a field that is not a date is a `usage` error naming it; what Odoo itself refuses (a field that cannot be grouped on) comes back in its words. The read scope is the model's `read_group`.

Series 16 and 18 take the same syntax and answer the same row keys. Two differences are met: with no `fields`, Odoo 16 sums every numeric field of the model and 18 sums none, so `core.group` asks for `__count` alone and a row carries the group and its size on both; and `id:count` is read under `id` on 18 and is absent on 16, where `__count` is the size, so read `__count`. Proved live on 16 and 18 by `t/153-acct40-live.t` (2026-10-21), offline by `t/152-core-group-page.t`.

## Data quality (`core.quality`)

`core.quality` is the read to run before a migration rehearsal: it counts what is wrong in one model's records and names the records by id, so a person can open them. It returns counts and record ids only. A value of a client's record (a name, an email, a VAT number) is compared in memory and never reaches the answer, a message, an error or the audit trail; a group of duplicates is named by its position, not by its value. Nothing is written and nothing is fixed.

    oom-ops run core.quality --conf C --set model=res.partner
    oom-ops run core.quality --conf C --set model=res.partner --set checks=duplicates,format --set fields=email,vat
    oom-ops run core.quality --conf C --set model=crm.lead --set 'domain=[["type","=","opportunity"]]' --set ids_per_finding=50

`model` is required. `checks` is a comma-separated list of `duplicates`, `required`, `dangling` and `format` (all four by default; another name is a `usage` error naming it). `fields` narrows the fields looked at: without it `duplicates` and `format` look at the model's stored char fields called `email`, `email_from`, `email_normalized`, `vat`, `ref`, `barcode`, `default_code`, `phone`, `mobile` or `login`, and `required` and `dangling` at every stored field of the right kind; a named field the model lacks is a `usage` error naming it. `domain` and `archived` are as in `core.read`: the records checked. `ids_per_finding` (default 20, at most 200) is how many ids a finding lists, and `batch` (default 2000) the records read per page.

`duplicates`
: per field, the records whose values are equal once trimmed, inner whitespace collapsed and case-folded (an email field also loses a `mailto:` prefix); an empty value is not a duplicate. A finding gives `field`, `groups`, `records` and `sample`: up to `ids_per_finding` groups, largest first, each a list of record ids (capped the same).

`required`
: per stored field `fields_get` marks required, other than a boolean and any field `default_get` gives a value for, the records where it is empty. A finding gives `field`, `records` and `sample`.

`dangling`
: per stored many2one, the records that point at a record of the comodel that does not exist. `read_group` by the field gives the ids pointed at; the comodel's `search` with `active_test` off says which exist, so an archived target is not dangling. The comodel is read as the signed-in user: a record that user may not see (a record rule, another company) looks missing, so run it as a user who sees them all. A finding gives `field`, `comodel`, `targets`, `records` and `sample`.

`format`
: for an email field, a value with no `@`, with more than one or with whitespace inside (kind `email`; a `Name <address>` value is judged on the part in the brackets); for every field checked, a value with leading or trailing whitespace (kind `whitespace`). A finding gives `field`, `kind`, `records` and `sample`.

A value is empty when it is absent, false, the empty string or the text `0`. The answer holds `model`, `series`, `checked` (the records in `domain`), `findings` (each with its `check`), `skipped` (a check with no field of its kind on the model, named with its reason) and `clean`. Above 200,000 records in `domain` it is refused `refused/too-large`, naming the count: narrow `domain` and run it once per slice. Odoo's own refusals come back as Odoo gave them, except a refusal of `read_group`, which is reported by model, field and fault class only, the one call whose message could word a value. `oom-ops run core.quality` prints one finding per line as a JSON object and then `clean` or the number of findings (`--json` prints the whole answer). The read scope is the model's `search_count`, `search_read`, `read_group`, `default_get` and `fields_get`, and for `dangling` the `search` of each many2one's comodel.

It reports and decides nothing: which duplicate is the one to keep, and whether a record with no name is an error, is the caller's. Odoo stores some derived fields (`res.partner.email_normalized`), so a duplicate email shows under both. Proved live on 16 and 18 by `t/181-quality47-live.t` (2026-11-18), offline by `t/180-quality47.t`. A many2one cannot be made to dangle on a live server (Odoo's foreign keys refuse it), so `dangling` is proved offline and, live, asserted to find nothing on `res.partner`.

## One record (`core.get`, `core.set`, `core.make`)

Three operations take one record and nothing but strings and whole numbers, so
a page binding (lazysite feeds only `str`, `int` and `bool` from a request) can
call them (`core.make`'s `lines.<field>` is the one rows parameter, below; `core.get`'s optional `context` is JSON text, see `core.read`). Each value is typed from the model's `fields_get`.
`model` is a model name: `crm.lead`, or one without a dot such as `website`. A name of lower case letters, digits and `_` in dotted segments is a model; whether the server has it is Odoo's answer (`fields_get`), then the module that provides it, as for any model. The same holds for `core.read`, `core.archive`, `core.unarchive`, `core.action`, `core.wizard`, `core.import`, `core.fetch`, `core.attach` and `core.skeleton`. On the demo instances of 16, 18 and 19 the only models without a dot are `base` (abstract) and `_unknown`; `website` reads, writes and reverts through `core.get`, `core.set` and `core.read` on shop16 (`t/112-core36-live.t`, 2026-10-19).

```bash
oom-ops run core.get  --conf C --set model=crm.lead --set id=12 --set fields=name,stage_id,expected_revenue
oom-ops run core.set  --conf C --set model=crm.lead --set id=12 --set set.stage_id=3 --set set.priority=2
oom-ops run core.make --conf C --set model=crm.lead --set set.name='Expo enquiry' --set set.type=opportunity
```

`core.get` (`model`, `id`, `fields`) reads one record, an archived one too.
The row has the fields asked, a many2one as its id under the field and its
label under `<field>_name`; `fields` in the report gives every field its type
and portable type (the label is `text`, a many2one's id `integer`, a selection
`enum` with its keys). An id no record has is `refused/missing`, naming the
model and the id. A record that exists but that Odoo does not show to this
login (a record rule hides it from a search, which then comes back empty as it
does for a missing id) is `refused/access`, with Odoo's own text from reading
it: the id is read once to tell the two apart. `core.set` does the same for its
record; only a record that is not there is held `unknown-record`.

`core.set` (`model`, `id`, and one `set.<field>` for each field) and
`core.make` (`model` and the `set.<field>` pairs) plan one `write` or one
`create` and go through the plan, the journal, the read-back, `revert` and the
audit like every write. The audit holds the model, the method and the outcome,
never a value. A value is read as its field's type:

| Field type | The value |
|---|---|
| integer, many2one_reference | a whole number (a many2one_reference is the id half of a res_model and res_id pair) |
| float, monetary | a number |
| boolean | `1 0 true false yes no` |
| date, datetime | `YYYY-MM-DD`, `YYYY-MM-DD HH:MM:SS` |
| selection | the key |
| many2one | an id, or `false` (empty) |
| many2many | a list: `[3,4]` (ids), `["Sales","HR"]` (names; a JSON number is an id, a string a name) or `3,4` / `3;Sales` (a whole number is an id, anything else a name); `[]`, `false` or nothing means none |
| char, text | the text |
| html | text that starts with a tag is kept; other text becomes paragraphs |

An empty value clears a char, text, html, date, datetime, selection or
many2one, and is refused for a number or a boolean. A many2many is replaced as a
whole: the change is Odoo's replace command (`[[6, 0, ids]]`), the before-image
is the ids the record has, so `revert` puts the old set back, and a record that
holds exactly the ids is `unchanged`. A name is looked up by the related
model's `name`, without case, archived records included, as `core.import` looks
a many2many name up; a name no record has, or several have, is a usage error
(the ids are named, and the fix says to give the id). In `core.make`, `[]` is
written in the create and so overrides the default Odoo would give. The plan of `core.set`
carries the before-image of the fields that differ, and a line for each
(`crm.lead 12: stage_id 1 -> 3; priority 1 -> 2`, a value over 40 characters
cut for the line); a field already holding its value is left out, and a record
that holds every value is `unchanged`. The apply is refused `stale` when the
record changed between the plan and the apply. `core.make` names the record it
made (`created:` and `made:` on `oom-ops apply`, `created` in `--json`); a
revert removes it.

A usage error with a `fix:` line names the field: a field the model does not have,
a value that is not the field's type, a one2many field (`core.make` takes it as
`lines.<field>`; reference, json and properties are a later piece; a binary field takes a file, see "File parameters"), and for `core.make` a
required, stored field that nothing sets and that Odoo does not fill (every such
field is named). Odoo fills a required field when `default_get` gives it a value,
when it computes the stored field at create (the field names what it `depends`
on), and, for a model that delegates to another, by making the record the field
points at: `hr.employee` and its `resource_id`, found by other fields of the model
being `related` to it; on 19 also `hr.employee`'s required `version_ids`, the one2many
of the `hr.version` records that the delegate `version_id` makes in the same create (the
model has a many2one to the same comodel that other fields are `related` to). The plan names those fields in a note (`left for Odoo to
fill: company_id (computed by Odoo when the record is made); resource_id (the record
Odoo makes with this one (fields of hr.employee are read through it))`) and does not
ask for them; `core.import` makes no such check, Odoo decides at the create. Held:
`unknown-record` (`core.set`, no record has that id) and `state-field` (the pair
sets the state of a model whose behaviour file says Odoo changes it by its own
actions, as `core.import` holds it; the reason names the operation). Odoo's own
rules, a constraint or an access rule, are Odoo's to refuse, and its answer is
reported as it gave it. A model whose required field Odoo fills through
inheritance (`res.users` and its `partner_id`) is refused by name for that field.

`core.make`, `core.set` and `core.action` take `quiet` (default off), by one rule: the
context sent is the shared quiet context (`Odoo::Ops::Quiet`: no tracking message, no
"created" message, no follower, no assignment mail) joined with the
`suppress: { context: ... }` of every effect the model's behaviour file records for the
write (`create` for `core.make`, `write` for `core.set`, the method for `core.action`).
For a `mail.activity` created with a `user_id` that adds `mail_activity_quick_update`, so
Odoo does not email the assignee ("activity assigned", from the signed-in user); for a
`crm.lead` assignee the shared `mail_auto_subscribe_no_notify` is the recorded key. The
plan line names the keys and the effect: `quiet: sends mail_activity_quick_update, ...
(silences: emails "activity assigned" to the assignee ...)`. When no recorded effect
applies to what is written (a model with none, or no `user_id` on an activity) the
shared context is sent all the same, as it does no harm, and the line says `no
recorded effect applies, so only the shared context is sent`; no `quiet` is refused
for that (`core.make` refused it before 0.44). A create that is not quiet and has a
recorded effect says `not quiet: ... (--set quiet=1 sends ...)`. On `core.action` a key
given in `context` wins over the quiet one. The context rides on the planned change
only; a revert is planned without it. The keys hold on 16, 17, 18 and 19 (the source
of each; live 2026-10-29 on 16 and 18, `t/166-people43-live.t`: no `user_notification`
message after the quiet create, one after the same create without `quiet`; live
2026-11-04 on 16 and 18, `t/172-import44-live.t`: a `crm.lead` assignee written with
`core.set` and `quiet=1` posts none, the same write without `quiet` posts one).
`core.import`'s quiet flags are the same shared set.

`core.make` also takes `lines.<field>`: the lines of one of the model's
one2many fields, created in the same create. The value is a JSON array of flat
objects (at most 200), or a file given with `--rows lines.order_line=FILE`:

```bash
oom-ops run core.make --conf C --set model=sale.order --set set.partner_id=7 \
    --set 'lines.order_line=[{"product_id":3,"product_uom_qty":2},{"product_id":4,"product_uom_qty":1}]'
```

The field must be a one2many of the model, and each key of a line a field of
the comodel, typed as a `set.` value of that field is (`fields_get` of both
is read at plan); a one2many inside a line is refused by name, a many2many takes ids or names as in a `set.` value.
A usage error names the row and the key (`lines.order_line row 2:
sale.order.line.product_uom_qty: 'many' is not a number`). The plan has one
`create` whose line says `order_line 2 lines of sale.order.line`; the apply
sends Odoo's own `(0, 0, vals)` commands in that one create, the read-back
holds the lines' ids, and `revert` removes the record and so its lines. What
the lines themselves need (a required field, a rule) is Odoo's to refuse, in
its words. The keys of a line are known only once the model is, so `describe`
shows `lines.<field>` as a rows parameter with `row` naming where its keys
come from.

A binding that passes `set.*` pairs gives each as a parameter whose name starts
with `set.` and whose value is the field's text. `oom-ops describe core.set`
lists the parameters.

## Rows parameters

A parameter can be a list of small rows, so a caller (a lazysite page that
sends a quotation's lines) can check a value without knowing the operation.
`json` stays for the operator: a domain is code. The declaration, in an
operation's `params`:

```perl
lines => { type => 'rows', max => 50, required => 1,
           row => { product_id => 'int', qty => 'int', discount => 'int?' } }
```

Each row field is `str`, `int` or `bool`, with `?` for an optional key, and
`max` is required (the number of rows). `oom-ops describe <op>` prints the declaration as it
stands (the same object, under `params`), and a caller reads `type`, `max` and
`row` from there.

- **The value.** In the library and the daemon, an array of hashes. On the
  command line, `--set lines=JSON` with a JSON array of flat objects, or
  `--rows lines=FILE` with the same JSON in a file (a name given by both is
  refused).
- **The checks**, before anything else: the value is an array of at most `max`
  rows; each row is a hash with only the declared keys, every required key
  present and each value of its type with no nesting. An `int` is a whole
  number; a `bool` is `1 0 yes no true false` (or a JSON true or false); a
  `str` is a plain value of at most 4096 characters holding no control
  character other than newline, carriage return and tab, so a note or an address
  may run over several lines. A key that may be longer is declared as a hash,
  `note => { type => 'str?', max => 20000 }`, with a `max` of at most 1,048,576
  (a `max` on an `int` or `bool` key, or one out of range, is a `config` error),
  and the refusal names that key's own limit: `row 2: key 'note' must be at most
  20000 characters`. A `null` leaves an optional key out. A breach
  is `usage`, naming the parameter, the row number from 1 and the key:
  `test.quote: parameter 'lines' row 2: key 'qty' is required`.
- **The same rule for a caller.** `Odoo::Ops::Rows->check($decl, $value,
  $label)` runs the check, returns the typed rows and throws the same error, so
  a caller can run it before it sends. `Odoo::Ops::Rows` loads `Odoo::Error`,
  `Odoo::JSON` and `Odoo::Ops` and nothing else (a fresh `perl` that loads it
  has no registry, no operation and no client in `%INC`), as `Odoo::Ops::File`
  (`Odoo::Ops::File->check`, the file parameters below) and the daemon client
  `Odoo::Ops::Client::Daemon` do. `Odoo::Ops::Operation->check_rows` calls it
  and answers the same, and the daemon checks a rows value through it, so a value
  is allowed or refused alike in the library, on the command line and over `oomd`. A declaration without a `max`, a row field of another
  type or an empty `row` is a `config` error. `t/76-rows-light.t` loads each
  of the three in a fresh `perl` and lists what it brought in.

`core.make` uses it for `lines.<field>` (see "One record"); an operation of a
pack declares its own.

## File parameters

A parameter can be a file, so a caller (a lazysite page that takes a receipt photo) hands an operation bytes with no path on the OOM host. The declaration, in an operation's `params`:

```perl
file  => { type => 'file',  max_bytes => 5_000_000, required => 1 }
files => { type => 'files', max => 10, max_bytes => 5_000_000 }
```

`type => 'files'` is a list of file values, at most `max` (default 10). `oom-ops describe <op>` prints the declaration as it stands.

- **The value.** In the library and the daemon client, `{ name => 'receipt.jpg', bytes => $raw, mimetype => 'image/jpeg' }`. `mimetype` is optional; when it is absent OOM reads it from the first bytes for JPEG, PNG, GIF, WebP and PDF, else `application/octet-stream`. On the daemon's socket the bytes travel as base64, `{"name","base64","mimetype"}`, and the daemon decodes them before the operation sees them; they are never in its log. On the command line a file parameter takes `--file name=PATH`, the operator's own file (its file name is the path's base name; a name given more than once is a list for a `files` parameter); a `--set` value for a file parameter is refused, `usage`, with a fix naming `--file`.
- **The checks**, before anything is connected: `bytes` is present and at most the declaration's `max_bytes` (default 25 MB), else `refused/too-large` naming the size and the cap; `name` is a plain file name (not empty, no slash or backslash, no NUL, not `.` or `..`, at most 255 bytes); the list has at most `max` files.
- **In the plan,** the parameter shows `{name, bytes: N, sha256, mimetype}` and nothing else. The bytes go once to the run's blob store (`blobs/<sha256>`, see "Large values") and apply checks their digest and the file's own SHA-1 before it sends. They are in no `plan.json`, journal, `run.json`, audit line, `--json` output or error. A repeat-safe request (`--idem`) counts a file by its name, size, digest and type.
- **The same rule for a caller.** `Odoo::Ops::File->check($op, $name, $value, \%decl)` returns the checked value and throws the same error; `Odoo::Ops::File->slim($value)` is the form a plan shows.

The operations that take a file:

- **`core.attach`:** `file` with `model` and `record` (and optionally `name`, `mimetype`, `replace`) in place of `records` and `rows`; exactly one of the three is given. The attachment's name is the file's name unless `name` is given, and `datas` comes from the blob at apply. A row of `records` may hold a file value as its `file`. `crm.attach` takes `file` the same way in place of `files`.
- **`discuss.post`:** `files`, a list of file values, beside `attachments` (paths); the two together are at most 10.
- **`core.make` and `core.set`:** a binary field takes a file value as `set.<field>`, and `--file set.<field>=PATH` on the command line. `core.make` holds the bytes as a blob reference in the create and leaves the field out of the read-back, so the journal holds none. `core.set` plans the file as its own change beside the record's other fields; apply writes it, reads the field back and compares its SHA-256, and the journal holds the digest and size. A binary field is written whatever it holds (comparing would read the old content), and OOM keeps no copy of the content it replaces, so `revert` restores the other fields and holds the file's change as `irreversible`.

Live on 16, 18, 19 and hr18 (`t/121-file-param-live.t`): a 35 KB JPEG through `core.attach` onto a partner, a `discuss.post` with one file, and `core.make` and `core.set` of an attachment's `datas`, each read back byte for byte. Offline `t/120-file-param.t`, including the daemon's wire and the command line.

## What the installed modules decide (`not-applicable`)

OOM is the shape of the modules a server has. What a missing module would
need is not applicable here: a stated fact, never a failure, and everything
the server has still works. The one code for it is `refused/not-applicable`
(exit 1), with the module named: `not applicable here: module X is not
installed`.

The installed modules are read once per run, from `ir.module.module` with
state installed, to upgrade or to remove, and only when a decision needs them (a profile with no
field missing never asks). A user who may not read that table, or a server
that answers it empty, gives no claim: no module is called missing, the
operations run as if every module were present and Odoo's own answer decides,
and `doctor` says so on one `info` line.

Where it applies:

- A **model of an absent module** is refused by `core.read`, `core.import`,
  `core.skeleton`, `core.archive`, `core.unarchive`, `core.action`,
  `core.wizard` and `describe core.action|core.wizard --conf`:
  `core.read: model fleet.vehicle is not on this server: module fleet is not
  installed`. The module comes from the model's behaviour file (`module:`) or a
  profile model that maps to it; `behaviours/fleet.vehicle/16.yaml`,
  `lunch.order` and `planning.slot` hold nothing else. When OOM does not know
  which module provides the model the refusal says `no model 'x' on this server
  (no installed module provides it, or this user may not read it)`. It is still
  `not-applicable` and not `usage`. A model that exists and that this user may
  not describe keeps Odoo's access text (`fault`, access).
- A **profile model or field** can carry `module:` (a model's key, or the map
  form of a field: `expiration: { name: expiration_date, module: product_expiry
  }`). When the module is not installed the missing field is listed in
  `validation.not_applicable` (`lot.expiration: not applicable here, module
  product_expiry is not installed`), not in `missing`, and the profile reads it
  as known-absent (`field` gives undef, `fields` and `has_field` leave it out).
  `doctor` and `core.check` call it information. A missing field whose module is
  installed, or that names none, is still a mismatch.
- A **pack's own module** (`module:` at the top of the profile): `mailing`
  needs `mass_mailing`, `sale` needs `sale`, `purchase` needs `purchase`,
  `account` needs `account`, `stock` needs `stock`, `crm` needs `crm`. Every
  operation of the pack is refused `not-applicable` before the series check, so
  `mailing.lists` on a server without `mass_mailing` names `mass_mailing` and
  not the series. `core.check pack=mailing` there says the pack is not
  applicable and validates nothing; `doctor` says `info profile.mailing not
  applicable here: module mass_mailing is not installed`.
- A **pack OOM does not have**: `core.check pack=hr` is a `usage` error, `no hr
  pack: OOM has no profile for hr; core.read, core.import and core.action reach
  its models`.
- A **method or wizard** whose module (the entry's own, else the model's) is not
  installed is refused `not-applicable` by `core.action` and `core.wizard`.
- `doctor` has one `module.<name>` line for each module the behaviour files and
  profiles name, `ok` or `info` (see its section).

With a config, `list`, `describe` and `matrix` read the instance's modules and
mark what applies:

```
oom-ops list --conf site.conf                 every operation: applies | not applicable here (module X)
                                              then every core.action method, the same way
oom-ops describe mailing.lists --conf site.conf    "here": "not applicable here (module mass_mailing)"
oom-ops describe core.action --set model=hr.leave --conf site.conf
oom-ops matrix --conf site.conf               a last column, "here"; --json carries it as "here"
```

An operation needs its pack's module; a `core.*` operation and a pack with no
`module:` apply. A `core.action` method needs the module of its entry, else of
its model's file, and applies when it names none. Without `--conf` the three
commands show everything and say nothing of a server. Proved live on hr18
(no `mass_mailing`, `fleet` or `product_expiry`), 16 and 18
(`t/56-modules-live.t`).

## Odoo's own actions (`core.action`, `core.wizard`)

Odoo changes a state by the method behind a button, not by a write. OOM makes
those methods available through two general operations, and the behaviour file
of each model lists which methods and wizards it has. There is no operation per
action: the calling program decides which to call and when.

    oom-ops run core.action --conf C --set model=hr.leave --set record=101 --set method=action_approve
    oom-ops run core.action --conf C --set model=hr.payslip --set records=4,5 --set method=compute_sheet
    oom-ops run core.wizard --conf C --set model=hr.holidays.cancel.leave --set for=hr.leave \
        --set records=101 --set 'values={"reason":"booked in error"}' --set method=action_cancel_leave
    oom-ops describe core.action --set model=hr.leave [--conf C]
    oom-ops describe core.wizard --set for=hr.leave [--conf C]

`core.action` takes `model`, `method` and the records: `record` (an id, or
`field=value` such as `name=X`; a value that matches more than one record is
refused with the ids named) or `records` (comma-separated ids), exactly one of
them. `context` is a JSON object merged over the connection's, `args` the
arguments after the ids (a JSON list, or an object for keywords). One change per
record, in bucket `call`, a `custom` change. The plan line is the record, the
method and the state as read now:

    hr.leave 101 (Name): action_approve; state confirm; creates: account.analytic.line, resource.calendar.leaves, calendar.event

The plan does not say what the method will do. `from` and `to` in the behaviour
file are for `describe` and the reader; Odoo decides what a state allows, and a
refusal comes back in its words. Apply calls the method on the record, reads it
back and reports the state before and after as a fact, with what Odoo answered:

    hr.leave 101 (Name): action_approve; state confirm -> validate; Odoo answered with true

An answer is `nothing`, `true` or `false` (a server boolean arrives as 1 or 0, so
those two numbers read as the words), `Odoo answered with a window: <res_model>
(<view_mode>)`, `Odoo answered with a URL: <url> (target <target>)` (an
`ir.actions.act_url`: the link whole, and `url` in the change's returned facts as
`{ url, target }`; the audit line keeps the link without its query or fragment, which may carry a token),
`Odoo answered with an action: <type>`, or the value. A window
means Odoo wants a wizard or shows a record; OOM does not follow it. When the
behaviour file names the wizard for the method, the line goes on `; it is a
wizard: use core.wizard --set model=... --set for=... --set method=...`. The
apply result's `custom` entry for the change carries `says`, `state_before`,
`state_after` and `window`. If Odoo refuses, the change fails with Odoo's
words and `resume` works as for any failed change.

`core.wizard` does what the button does. `model` is the transient model, `for`
the model it acts on, `records` its records (ids, or `field=value`; not for an `on: model` entry, below), `values` the
wizard's fields as a JSON object, `method` its method. It creates the transient
record with the values and the context the button gives (`active_model`,
`active_id`, `active_ids`, any keys the behaviour file names for that wizard,
then `context`) and calls the method on it. One change, bucket `wizard`; the
plan shows the values, the context and the records with their state. Apply
reports what the method returned as `core.action` does, and the state of the
target records before and after.

### A method on the model

Some public methods take no records: they are `@api.model` methods, called on
the model with their own arguments. A behaviour entry with `on: model` (the
default is `on: records`) lists one, and `params` names and types its
positional arguments in order (`str`, `int`, `bool`, `json`); an entry without
`params` takes none:

    oom-ops run core.action --conf C --set model=hr.employee --set method=register_attendance --set 'args=["C-1007"]'
    oom-ops run core.action --conf C --set model=dms.field.template --set method=create_dms_directory \
        --set 'context={"res_model":"hr.employee","res_id":101}'

For an `on: model` entry `record` and `records` are refused with `usage` (the
method takes no records), and `args` is a JSON list checked against `params`: a
count or type that differs is refused with `usage`, naming the parameter
(`argument 1 (card_code) must be str, got int`). For an `on: records` entry an
`args` list follows the ids, as above. The plan is one `custom` change, in bucket
`call`, that shows the model, the method and the arguments; it does not predict
the result:

    hr.employee: register_attendance(card_code="C-1007"); no records; creates: hr.attendance

Apply calls `execute_kw(model, method, args, {context})` with no ids and reports
Odoo's answer as for a record method: `nothing`, `true`, a window, or a value (a
dict or list is summarised in one line, and the whole value is `value` in the
change's `returned` block). A model-level method has no record to read before and
after, so there is no state to report. When the entry lists `creates:`, the
`made:` lines are the read-back (the records this login made in each listed model
while the call ran); a call that made none says `no record made in M by this login
while it ran`. An entry with no `creates:` says `nothing read back: a model-level
method has no record`. `revert` plans the entry's `undo` when it names one (a
model-level entry too, called with the same arguments), or holds `irreversible`,
naming the method and what the call made. The audit `action` event carries
`ids: []` and `args_count`; argument values are never logged.

A wizard that a menu opens, not a button on a record, has no records either. Its
`wizards:` entry says `on: model` (the default is `on: records`), and `core.wizard`
then takes no `records`: it is refused `usage` for such an entry
(`opened from a menu, not from a record`), and an `on: records` entry without
`records` is refused `usage` too. `for` still names the model whose behaviour
file lists the entry (the payroll send wizard is listed under `ir.attachment`):

    oom-ops run core.wizard --conf C --set model=payroll.management.wizard --set for=ir.attachment \
        --set method=send_payrolls --set 'values={"subject":"June","payrolls":[[6,0,[2929]]]}'

The wizard is created with the values and the entry's own context, and no
`active_model`, `active_id` or `active_ids`. There is no record to read before
and after: when the entry lists `creates:` the `made:` lines are the read-back,
and an entry with none says `nothing read back: a wizard opened with no records
has none`. The change carries `ids: []`. An `on: model` wizard entry has no
`context_from_record` and no `undo`; `revert` holds it `irreversible`.

Both hold one thing, `unknown-record`, and refuse by name before any record is
read:

- `refused/unlisted-action`: the method is private (starts with `_`) or the
  model's behaviour file does not list it. The fix names the file to add it to
  and the `describe` command that lists what is there;
- `refused/unlisted-wizard`: the wizard model and method are not listed for the
  target model;
- `refused/not-applicable`: the model's module, or the module that adds the entry,
  is not installed on this server (`not applicable here: module X is not
  installed`; see "What the installed modules decide"). A server that does
  not let the user read the module table is not asked: the call is planned.

`describe` prints the behaviour file's state block and each entry with its
`from`, `to`, `undo`, `wizard`, `creates`, `note` and `evidence`. With `--conf` the server's
series picks the file and each entry carries `here`: `applies`, or `not applicable
here (module X)` when its module is not installed; a model the server does not
have is refused `not-applicable`. Without it the newest file is read and
nothing is said about a server.

A revert follows the file. When the entry names an `undo` (another listed
action of the model: `action_approve` has `action_refuse`), the revert plans
that action on the record, as bucket `undo-action`, compared against the state
the run left. An entry with none is held `irreversible`, naming the method; OOM
does not guess an inverse. A wizard's `undo` is an action of the target model
and is planned for a wizard that acted on one record.

### An activity marked done (`mail.activity`)

`mail.activity` lists `action_feedback` (keywords `feedback`, optional
`attachment_ids`; pass them in `args` as an object, `--set 'args={"feedback":"seen"}'`)
and `action_done` (the same with no feedback). The entry's `done_as` says what
Odoo does to the activity, and the plan line reads the activity's type and says
which will happen to this one: `the activity will be deleted (type 'To Do' does
not keep done activities)`, or `archived`. 16: always deleted (the type has no
`keep_done`). 17 and 18: archived when the type has `keep_done`, deleted
otherwise. 19: always archived (the type has no `keep_done`; the feedback is
stored on the activity). The line also names the assignee (and whether that is
the signed-in user), the record the done note is posted on, whether the type
chains a next activity (`the chain makes the next activity of type 'X'`, made by
the signed-in login and so named in `made:`), and ends `there is no revert`
(`revert` holds it `irreversible`). The activity's `active` flag is the state read
back: gone (deleted) or `active true -> false` (archived).

Access: on 17, 18 and 19 the record is browsed with `sudo` while the done note is
posted, so the assignee may close their own activity without rights on the record;
16 browses the record as the signed-in user and posts through `mail.message`
create, which needs the post right of the record's model (`_mail_post_access`,
write by default), so an assignee without it is refused by Odoo in its words
(source; not probed live with such a login). The call runs as the signed-in user,
or the person acted for, like every `core.action`. Live on 16 and 18, with
activities assigned to the config user (`t/166-people43-live.t`, 2026-10-29).

### What an action made

Some of Odoo's methods make records as a side effect: `hr.expense`
`action_submit_expenses` makes an `hr.expense.sheet`, `create_employee_from_applicant`
an `hr.employee`. A revert cannot take those back, so OOM names them and the caller
decides what to do with them. An entry of `actions:` or `wizards:` lists the models
the method is known to make records in, with `creates_evidence` saying how that was
shown:

```yaml
- method: create_employee_from_applicant
  creates:
  - model: hr.employee
    link: employee_id        # optional: the field of the record acted on that names what was made
  creates_evidence: source 18.0 ...; live <date> <test>
```

The plan line ends with what is looked for, `creates: hr.employee`, or `creates: not
listed` when the entry names nothing, so a caller can tell "nothing listed" from
"nothing made". At apply, for each listed model that is not transient (`ir.model`
says), OOM reads the highest id before the call, with `active_test` off; after the
call it searches that model for ids above it with `create_uid` equal to the session's
uid, and reads their `display_name` and the first non-empty state field of the model's
behaviour file. Those are reported as **made by this login in M while the action ran**
and no more: a record another process made as the same login in the same moment would
match, and a record made by another login does not. The result of the change carries
them as `created: [ { model, id, name, state } ]` (in the apply result's `custom`
entry, in the change's `returned` block and in the journal), and the printed result
shows one line each:

    made: hr.expense.sheet 20 (EX0020, draft)

When the entry names a `link`, the acted-on record's value of that field is read back
and reported beside them (`returned.links`, `{ field, model, id, name, made }`): the
record it names that the search found is `employee_id set to hr.employee 63`; one it
names that the search did not find is `meeting_id names calendar.event 12 (...):
linked, not made in this call (it is not among the records this login made while the
action ran)`. Odoo makes a leave's calendar event as the employee's own login, so that
is the line a leave approved by another login gets. A window answer that names a
`res_id` in a model the search did not cover adds `Odoo's answer names M <id>` to the
`says` line; it does not say the record was made. An action with no `creates:` entry
reports nothing new. A model that could not be read before or after the call is
named in `returned.unread` with Odoo's words; the call is not undone by it.

A revert of a change that made records says so on the line it plans, whether it plans
the named `undo` or holds `irreversible`: `irreversible: hr.expense 43:
action_submit_expenses has no undo named in the behaviour file of hr.expense, so OOM
does not guess one; Odoo made hr.expense.sheet 20 (EX0020, draft) when it ran; the
revert does not remove it`. The revert plan's notes end with one line per model
(`Odoo made hr.expense.sheet 20 while the run's actions ran; the revert plans no
change to them`), and no change to those records is ever planned. `oom-ops show`
lists them under the change. Whether to keep them, cancel them through their own
action (`core.action`) or archive them (`core.archive`) is the caller's choice; Odoo
refuses to delete some of them, such as a posted journal entry.

`creates:` lists the records a caller would act on. It does not list chatter
messages, tracking values, activities, outgoing mail or login logs, nor the rows a
listed record owns (an employee's resource, resume line and calendar). Which records
exist depends on the modules installed: with the OCA `hr_expense_invoice` an
own-account report makes its journal entry at post, not at approve.

### The behaviour file's keys

```yaml
model: hr.leave
series: 18
module: hr_holidays            # the module that provides the model
state:
  field: state
  also: []                     # fields Odoo computes from it, read beside it
  written_by: actions          # actions: Odoo changes it by its methods; write: a status bar
  operations:
  - core.action
actions:
- method: action_approve
  module: hr_holidays          # only when another module adds the method
  from: [confirm]
  to: [validate1, validate]
  on: records                  # records (the default), or model for an @api.model method with no ids
  undo: action_refuse
  wizard: hr.holidays.cancel.leave   # the wizard a window answer means
  creates:                    # the models the method makes records in (see "What an action made")
  - model: calendar.event
    link: meeting_id           # optional: the field of the record acted on that names what was made
  creates_evidence: source 18.0 ...; live <date> <test>
  note: needs the acting user to be an employee   # printed on the plan
  evidence: source 18.0 ...; live <date> <test>
- method: register_attendance
  module: hr_attendance_rfid
  on: model
  params:                      # the positional arguments, in order (an on: model entry only)
  - name: card_code
    type: str                  # str, int, bool or json
  creates:
  - model: hr.attendance
  creates_evidence: source 18.0 ...; live <date> <test>
  evidence: source 18.0 ...; live <date> <test>
wizards:
- model: hr.holidays.cancel.leave
  method: action_cancel_leave
  button: action_cancel
  values: [reason]
  context_from_record: [default_leave_id]   # keys the button sets to the record's id
  context: {}                  # keys the button always sets
  undo: action_reset_confirm
  evidence: ...
```

`state.written_by: actions` makes `core.import` hold a row that sets any of the
state fields (`state-field`, naming `core.action`). `written_by: write` records a
state that is a plain write (a contract's status bar, an attendance's overtime
status): it is known to `core.action`'s plan line and not held. A method is
listed once per model, never starts with `_`, and every entry has its evidence.
`perldoc Odoo::Ops::Core::Action`, `Odoo::Ops::Core::Wizard` and
`Odoo::Ops::Behaviour` have the rest.

### HR on Odoo 18

The files for Odoo 18 are `hr.leave`, `hr.leave.allocation`, `hr.expense`,
`hr.expense.sheet`, `hr.applicant`, `hr.candidate`, `hr.appraisal` (OCA),
`hr_timesheet.sheet` (OCA), `hr.payslip` and `hr.payslip.run` (OCA payroll),
`hr.contract`, `hr.attendance`, `hr.employee`, `hr.work.entry`,
`hr.course.schedule`, `hr.shift.planning`, `document.page.history`,
`gamification.challenge`, `gamification.badge`, `slide.channel` and
`survey.survey`. `docs/MAPPER-SPEC.md` section 9 has a row for each with its
evidence. A method that sends mail says so in its note. Some actions need more
than the call: Odoo approves with the acting user's employee, cancels a leave
only for the acting user's own employee (`can_cancel`), reviews a timesheet
sheet with the reviewer's rights, and posts an expense report's journal entry
for good (a reset reverses it and Odoo keeps both entries). The payslip
`compute_sheet` takes a number from the sequence that stays taken.
`docs/use-cases/hr.md` takes the HR areas one at a time, with the reads, the keyed
imports and the actions as run on hr18.

## Stock (`stock.inspect`, `stock.net`)

The stock pack repairs a stock record from what the quants say,
under the same cycle. `stock.inspect` (read only) validates the stock
profile (16; 17+; 19 with `stock.package`), reports the modules, the
picking types with their reservation method and the valuation
method, then classifies: negatives matched to their counterparts
(`same-place`, `same-package`, `unknown`, `output`, `none`), packages
in two places (`mirror`, `partial`, `neg-only`, `other`), stock
stranded in output locations, open reservations and how many a
person made later. Aggregates only; `list=1` names every row. The
"location unknown" bin and the output prefix are parameters.

`stock.net` plans one internal transfer per negative whose
counterpart is certain - `same-place` and `mirror` by default,
`unknown` and `same-package` on request - and holds the rest by name:
`uncovered`, `partial`, `reserved-counterpart`, `split-package` (a
partial take that would put a package in two places, which Odoo
refuses). Each transfer predicts the two quants it changes; apply
creates the picking, stages the line with its done quantity (never
the wizard's guess), validates, refuses any wizard, posts a note and
reads the quants back. `reverse=<journal>` plans the opposite
transfers - where Odoo allows them: undoing a mirror netting
recreates a package in two places, which 16 refuses. It is the same
code as `oom-ops revert --journal J` (see the cycle above). Live on 16 and
19 (t/94, which seeds its own anomalies; a `stock.relocate` journal
reverted through `oom-ops revert` and `oom-ops apply`).

### `stock.transfer`: one transfer of several lines

`stock.transfer` plans one internal transfer from one location to another with
a list of lines, and is the code `stock.net` and `stock.relocate` apply their
transfers with (one line each). Parameters: `from` and `to` (complete names of
internal locations), `reason` (the note on the transfer) and `lines`, a
[rows parameter](#rows-parameters) of at most 50 rows:

```bash
oom-ops run stock.transfer --conf $C --set from=WH/Stock --set to='WH/Stock/Bay A' \
  --set reason='PAL-6 to Bay A' \
  --set lines='[{"product":"C40","quantity":"4","package":"PAL-6","result_package":"PAL-6"},
                {"product":"P30","lot":"L3","quantity":"5","package":"PAL-6","result_package":"PAL-6"}]'
```

A row is `product` (a `default_code`), `lot` (a lot name of that product),
`quantity` (a positive number, as text), `package` (the package the stock
leaves) and `result_package` (the package it arrives in); the same package as
both moves it whole. `--rows lines=FILE` reads the same JSON from a file. Rows
that name one product are one move; each row is one move line; the picking is
created, confirmed, staged with the done quantities, validated and read back as
for any transfer. Each row that is exactly one quant of the source is predicted:
that quant must read back at its old quantity less the row's. An unknown
product, lot or package, or a quantity that is not a positive number, is refused
at plan naming the row. Odoo's own refusals (stock that is not there, a package
in two places) come at apply in Odoo's words. A transfer is undone by the
opposite transfer of the same lines (`oom-ops revert`). Live on 16, 18, 19 and
hr18 (`t/81-stock-6-live.t`, a pallet of three quants moved and put back).

#### `stop`: a transfer that stays reserved

`stock.transfer` takes one more setting, `stop`: `validated` (the default, everything above, unchanged) or
`reserved`. With `stop=reserved` the transfer is planned and approved as before, but the apply creates the
picking and asks Odoo to reserve it (`action_confirm`, then `action_assign`) and does not validate it:

```bash
oom-ops run stock.transfer --conf $C --set from=WH/Stock --set to='WH/Stock/Bay A' \
  --set reason='bay A fills tomorrow' --set stop=reserved \
  --set lines='[{"product":"C40","quantity":"10"}]'
```

The picking is not an immediate transfer (on 16 an immediate transfer reserves nothing). A row that names a
product and a quantity leaves the choice to Odoo, which reserves what it likes; a row that names a `package` or
a `lot` is reserved as named (below). A `result_package` alone, with neither, is refused at plan, naming the
row. The change's `returned` holds the picking (`pickings`:
`id`, `name`, `state`, and `moves`), and per move `planned`, `reserved` and `short`. A move Odoo reserved
short is reported as short: it is not an error and nothing is decided for the caller (the picking reads
whatever Odoo says it is, `assigned` on 16 when anything is held). The change is read back as verified while
the picking is open (`assigned`, `confirmed`, `waiting`). It is journalled like every transfer.

##### A named package or lot

With `stop=reserved` a row may name what to reserve, for a caller that moves named pallets (a wall display
shows the pallet about to move, and `stock.validate` later moves exactly that pallet):

```bash
oom-ops run stock.transfer --conf $C --set from=WH/Stock --set to='WH/Stock/Bay A' \
  --set reason='pallet 7 to the bay' --set stop=reserved \
  --set lines='[{"package":"PAL-7"},{"product":"C40","lot":"L2","quantity":"5"}]'
```

The plan reads the quants of `from` that match the row (the package and the lot when named, the product when
given, a positive quantity) and the apply creates one move line per quant, with the quant's lot, its package
and the result package, and does not call `action_assign` for it. A row that names a `package` and no
`product` or `quantity` is the whole package: every quant in it, each at its full quantity, into the same
package (a `result_package` in the row says another one). With a `product` and a `quantity` the quants that
match are taken in order, and a package or lot with it leaves the result package as the row says (none:
loose). A `lot` needs the `product`; a `quantity` needs the `product`. One product may not be both named and
unnamed in one transfer (Odoo's own reservation would take the same stock): that is a usage error naming the
product.

A row the named stock cannot cover is held, with a reason that names the row, and nothing else is reserved in
its place: never another lot, never another package. The other rows of the transfer go on. The holds are
`needs-17` (Odoo 16, below), `no-match` (no quant of `from` has that package, lot and product with stock), `short-stock` (the unreserved
quantity is less than the row's: the reason says how much is free) and `reserved-quant` (what matches is
reserved already, or a quant of a whole package is: the reason names the quant). A quant that an earlier row
of the same transfer has taken counts as reserved for a later one. The answer's `lines` say, per line,
which quant it took (`quant`, `product`, `lot`, `package`, `result_package`, `quantity`) beside the usual
`moves` of planned against reserved. The picking reads `assigned`, and `stock.validate` moves exactly what
the lines name.

A held row does not block the transfer: the rows that stand are reserved as one picking, and each held row is
a hold beside it in the plan (the plan's buckets sum to the transfer plus the held rows). If every row is held
there is no picking.

Series: named rows need 17 or later (live on 18 and 19), where a move line made by hand with a `quantity`
(not picked) is the reservation and Odoo does the rest. On 16 a row that names a package or lot is held
`needs-17`: 16 reserves only through Odoo's own `action_assign`, which chooses the quant and lets a caller
name none, and a move line made by hand with `reserved_uom_qty` reserves nothing there. OOM does not write
the quants' `reserved_quantity` or the move's state to make it so, and the reason says that 17 or later is
needed. A row that names nothing is reserved by Odoo on 16 as ever. A caller that moves named pallets on 16
validates the transfer directly (`stop=validated`).

The revert of a transfer that stopped at reserved is `stock.cancel` of its picking: it let goes of the
reservation. If the picking has been done since, the revert is refused at apply, naming the picking and
saying Odoo cannot cancel a done picking; a done transfer is undone by a return. The reserved picking is
finished by id with `stock.validate` or `stock.cancel`.

#### The picking in `created`, and `origin`

Every picking a `stock.transfer` creates is in the apply result's `created` (`{ 'stock.picking' => [ids] }`),
for every `stop` and for a transfer that makes more than one picking, and in the change's `created` list in
`custom` as `{ model => 'stock.picking', id, name, state }` (the same shape `core.action` gives). `custom`
still carries what it returned, with the picking under `returned` as before, so no caller breaks. A transfer
whose rows are all held creates no picking, and `created` has none of it. The journal line holds the picking
as `id`.

`stock.transfer` takes one more optional setting, `origin`: text of at most 64 characters, the picking's
`origin` in Odoo, for a caller that wants to find its own pickings again (`--set origin='wallboard demo'`).
Not given, the picking's origin is the change key (`transfer:FROM>TO`, cut to 64 characters), as before.
A longer `origin` is refused at plan time (`stock.transfer: origin is N characters; the picking holds at
most 64`), never cut; a blank one is refused too. The plan shows the origin in its notes and in the change.
`reason` still goes to the picking's chatter note only.

`origin` is a label and not the idempotency key. The change key (`transfer:FROM>TO`) is held as the change's
`key` in the plan and in the journal, where the journal line also holds the picking's id; `origin` does not
alter it, so the same transfer with the same key is the same change whatever its origin. Nothing reads the
picking's `origin` back to recognise a change (no check did before this), so a caller may set it freely.
Odoo 16, 17, 18 and 19 are alike in this; on 16 a row held `needs-17` is held as before and what 16 does
create takes both changes.

### `stock.validate`: validate pickings by id

`stock.validate` validates pickings that already exist and are reserved, the ones `stop=reserved` leaves.
Parameters: `pickings` (one or more ids, comma separated or a JSON list) and, both optional, the two
decisions Odoo may ask for, passed to `Odoo::Ops::Stock::Validate` exactly as `stock.dispatch` passes
its own: `backorder` (`create`: the remainder of a short picking becomes a backorder; `cancel`: it is
closed) and `allow_expired` (answers Odoo's expiry question yes).

    oom-ops run stock.validate --conf C --set pickings=41,42
    oom-ops run stock.validate --conf C --set pickings=43 --set backorder=create
    oom-ops run stock.validate --conf C --set pickings=44 --set allow_expired=1

What is reserved is what is validated: on 16 the reserved quantity of each move line is staged as its done
quantity first (a line that already has a done quantity is left as it is); on 17 and later Odoo takes the
reserved lines itself. One change (`validate`) is planned per picking. A picking that cannot be validated as
asked is a hold, named per picking, and nothing is written for it:

```datatable
columns: Hold | The picking
widths: 3.2cm | X
bold: 1
---
`not-found` | no picking has that id
`already-done` | the picking is done
`cancelled` | the picking is cancelled
`not-reserved` | the picking is in a state other than `assigned`; the state is named (`confirmed`, `waiting`, `draft`)
`backorder` | a move is reserved short, Odoo will open `stock.backorder.confirmation`, and the plan has no `backorder`; the reason names the wizard and the setting that answers it
`expiry` | a reserved lot is past its expiry, Odoo will open `expiry.picking.confirmation`, and the plan has no `allow_expired`; the reason names the lot, the wizard and the setting
```

The last two are read from the picking as it stands. If Odoo asks at apply what the plan did not expect, the
change is held then (`backorder-choice` or `expiry-choice`, as the backorder choice is above), the
quantities staged on 16 are put back, and no wizard is answered for the caller. The change's `returned` is
the answer per picking: `state` after, `backorders` (`id` and `name` of each backorder Odoo made, only with
`backorder=create`) and `wizards` answered.

The revert is refused: a validated picking is undone by a return, which is a separate, later operation, not part
of this one, and `oom-ops revert` holds the change `irreversible` saying so.

### `stock.cancel`: cancel pickings by id

`stock.cancel` cancels pickings by id (`pickings`), through Odoo's `action_cancel`: what the picking reserved
is let go. One change (`cancel`) is planned per picking. The holds are named per picking, with nothing
written for them: `not-found`, `done` (Odoo cannot cancel a done picking; a return undoes it) and
`already-cancelled` (reported as such; a hold, so not an error for the rest of the batch). The change's
`returned` is the state after (`state`) and the state it had (`state_before`).

The revert is refused: Odoo has no un-cancel, so `oom-ops revert` holds the change `irreversible` and
says so. A transfer that was cancelled and is wanted after all is a new transfer. Live on 16, 18 and 19
(`t/194-stock-55-live.t`).

### `stock.adjust`: a count through Odoo's inventory mode

`stock.adjust` sets what is on hand to what was counted, as Odoo's Physical
Inventory screen does. Parameters: `reason` (it names the inventory move) and
`rows` (at most 50), each row a `product` (`default_code`), a `location` (a
complete name, an internal one), optionally a `lot` (a lot name of the product)
and a `package` (a package name), and `quantity`, the counted quantity (0 or
more).

    oom-ops run stock.adjust --conf C --set reason='count 2026-10-19' \
        --set 'rows=[{"product":"ALM-1","location":"SHOP/Stock/A1","quantity":"24.500"}]'

A row whose quant holds that quantity is `unchanged` (skipped); a row whose
product, location, lot and package match more than one quant (another owner) is
the hold `ambiguous`; any other is one `custom` change of kind `adjust`, bucket
`adjust`. The apply creates the quant in the quant's inventory mode
(`stock.quant.create` with `inventory_quantity`, context `inventory_mode`, as
the Physical Inventory screen does: Odoo finds the quant or makes it and sets
the counted quantity), then calls `action_apply_inventory`. Odoo makes the
inventory move, named by the context `inventory_name` (the `reason`); the
quantity is never written. The quant is read back and the change is verified
when it holds the count; the change's `returned` says `on_hand`, `counted`,
`quantity` and the total of the product and lot over the internal locations
before and after (`lot_total_before`, `lot_total_after`). A count changes a
lot's total by its difference, so the invariant `lot-totals-internal` (each
total changes only by what a picking carried across the internal boundary) is
not applied to it; the plan says so.

A revert is a counter-adjustment: a change of kind `adjust` (bucket
`undo-adjust`) counting the quantity that was on hand before, planned from the
quantity the run left, so a count that moved since is a stale plan, not applied
over. Where Odoo asks something instead of applying (the inventory conflict
wizard, the tracked-product wizard) the change fails naming the wizard's model
and nothing further is applied; the quant is left with its counted quantity set,
as Odoo's screen leaves it before Apply. The login needs Odoo's inventory
rights (`stock.group_stock_user`): without them Odoo takes the create for an
ordinary one and refuses it. Count lines below what is reserved are applied;
the plan line says `(reserved N)`. Probed live on 16, 18 and 19 and on shop16
(`t/112-core36-live.t`, 2026-10-19; offline `t/111-core36.t`): two counts, one
of them making the quant, read back, a re-plan finding both `unchanged`.

### Validating with a backorder choice

`Odoo::Ops::Stock::Validate->run($client, $profile, $picking_id, backorder =>
'create' | 'cancel')` validates a staged picking through Odoo's own wizards. When
Odoo opens the backorder wizard (done below demand) it is answered the way Odoo
does it: `stock.backorder.confirmation` made with the action's context, then
`process` (`create`: the remainder becomes a backorder picking) or
`process_cancel_backorder` (`cancel`: the remainder is closed). There is no
default. With no `backorder` the wizard is left unanswered and the call refuses
`refused/backorder-choice`, naming the picking, its id and the moves short
(`short Compost 40L demand 10 done 6`); the picking stays staged and not
validated. A change applied by the runner that meets this is held, not failed
(see the cycle). `stock.dispatch` closes the remainder (`cancel`). The expiry
wizard is answered only when the plan allowed it, and the immediate-transfer
wizard is always refused. On 16 a picking made immediate (`immediate_transfer`)
is validated with no backorder question even when done is below demand; the
choice arises on a picking that is not immediate.

## Stock dispatch (`stock.dispatch`, `stock.link_stranded`)

`stock.dispatch` records dispatches that left without being recorded.
It takes rows already in its own shape - `rows=<file.jsonl>` or
`records=` (a list) - one per sale order: `{ key, values: { order,
date, lines: [ { product, qty, lots: { lot: qty } } ], note, allow } }`
(`product` is `default_code`; the lots' sum is what the paper says
left; `date` is the paper's dispatch date; `allow` names the holds the
owner ruled through: `expired`, `stage-out`, `reserved`; a row with
`held` is held `held-<kind>`). It reads no portal; that is a Source's
business.

Per order the plan finds the sale order, its pick and delivery, the
move of each paper line, and chooses the quants each lot quantity is
drawn from: one pool per lot drawn down across the lines; tiers in
order - stock the move already reserves, free stock, stock another
move reserved; within a tier loose before packages, largest first;
output never counts for a pick (SE4); a partial take from a package
arrives loose (SA8, SE2). One `custom` change of kind `dispatch`
carries the staged lines, the expected `qty_delivered` and the
reservations it releases. Holds, by name: `no-order`, `invoiced` (SA4),
`multi-out`, `no-delivery`, `already-done`, `stage-out`,
`quantity-differs`, `no-move`, `reserved`, `shortfall`, `expired`,
`paper-date`, `staff-edit`, `blocker` (the acting user has no email
address, SA1) and `held-*`. The first problem of a row names its
bucket; the reason names all of them. A lot whose expiration equals its
creation was never given one (SC4) and is not held, but the plan answers
Odoo's expiry wizard for it, which Odoo still opens once the instant
has passed.

Apply stages the pick, validates it, stages the same lots on the
delivery and validates that (the wizards: the remainder closed with no
backorder, the expiry wizard only when the plan allowed it, the
immediate-transfer wizard always a refusal, a wizard's list of ids
unwrapped), backdates both transfers, their moves and lines to the
paper date, posts an internal note on each (what the paper said, what
the system held, what changed, the note from the row) and reads back
both pickings and each sale line's `qty_delivered`. The first failure
stops it and says what was done; nothing is rolled back. A dispatch is
irreversible: a validated picking is undone by a return, a separate
write. From Odoo 18 the delivery of a two-step warehouse does not
exist until the pick is validated (a push rule makes it); an order with
one open pick and no delivery plans through the pick and apply finds the
delivery it made. The invariant `lot-totals-internal` judges a dispatch:
the change names one picking, and the apply reports both it validated,
so the stock the delivery takes out of internal locations is expected.

`stock.link_stranded` repairs what staff leave behind when they add a
line to a pick that is already done (SA3): a done move into output with
no sale line and no onward move, the goods stuck there and the order
"nothing to invoice". `orders=S02591,S02577` (or `rows=`) plans one
`link` per stranded move: the lots of its lines put on the order's done
delivery, the new move tied to the sale line and to the stranded move,
backdated to the delivery's done date (or `date=`), a note on the
delivery, `qty_delivered` read back. Holds: `no-order`, `no-stranded`,
`invoiced`, `no-sale-line`, `delivery-not-done` (validate it normally),
`not-free` (the stock left output), `over-delivery` (`allow_over=1`
permits) and `already-linked`. Irreversible. Live on 16, 18 and 19
(t/93).

## Behaviours

`behaviours/<model>/<series>.yaml` records what a model does when
touched - the lessons that each operation would otherwise carry alone: effects per
trigger with the precondition they need, the context that suppresses
them and their evidence; routes; probes; invariants (`perldoc
Odoo::Ops::Behaviour`). Every plan is annotated: each change carries
its model's effects for that action and those fields, marked
`suppressed` when the context carries the key, and the plan notes
how many stand. `core.check --set pack=<pack>` lists the behaviours
known for the pack's models and reports their probes as instance
facts (`acting_user_email`, `module:<name>`). Shipped: `crm.lead`,
`mail.activity`, `stock.move.line`, `stock.picking`, `stock.quant` and
`res.partner`, each for 16, 17, 18 and 19; `sale.order`, `purchase.order` and
`account.move` for 16, 18 and 19, which also say that the model's state is
action-driven (`state:`) and from which states Odoo deletes a record
(`unlink_requires:`, which a revert plan states as a note). Every rule carries its evidence line: `source` with the
series' own file and symbol, `live <date>` with the test or run that
met it, or "inherited from 16, not read". 17 is not reachable on this
host, so no 17 rule is live. Where a series changed a rule the file
says what changed (on 19 a sender with no email address stops
neither a note nor an assignment; from 17 the "package in two places"
refusal ignores negative quants; on 19 a vat written on a contact
travels up to its company).

Behaviour files also list a model's actions and wizards for `core.action` and
`core.wizard`, name its module and say how its state changes (see "Odoo's own
actions"). The HR models have files for 18, with the gamification, course, eLearning, survey and shift-planning models beside them.

### Invariants

A behaviour file may declare `invariants`: what must hold around an
apply. `oom-ops apply` reads each one of every model the plan writes
(the models of its changes, plus those a custom change's handler
names in `models_touched`) before the first change and after the
last, and puts `invariants` and `invariants_failed` in the result,
the journal footer and stderr. A violation makes the result not ok
(exit 3); nothing is reverted. Two kinds:

```yaml
invariants:
  - name: probability-manual
    text: no open lead's probability equals its automated_probability
    model: crm.lead
    domain: [["active","=",true],["probability","=",{"field":"automated_probability"}]]
    expect: 0                  # a number, or unchanged
  - name: lot-totals-internal
    check: sum                 # per group_by value; unchanged or crossings
    model: stock.quant
    domain: [["location_id.usage","=","internal"]]
    field: quantity
    group_by: [product_id, lot_id]
    expect: crossings
    crossings:
      model: stock.move.line   # the rows that carry stock across the boundary
      of: stock.picking        # of the records the apply names or makes
      by: picking_id
      done: [["state","=","done"]]
      quantity: qty_done       # quantity from 17 on
      from: location_id
      to: location_dest_id
      places: stock.location
      inside: [["usage","=","internal"]]
      labels: [receipts, deliveries]
```

A sum with `expect: unchanged` expects every group's total as it was.
With `expect: crossings` each group's total must change by exactly
what the apply carried across the boundary of the sum: plus each done
row of the pickings the plan names or the apply made that goes from a
place outside `inside` to one inside it, minus each that goes the other
way; a row between two internal locations counts for nothing, so an
internal transfer still expects every total unchanged, and an apply
that touches no picking expects the same. A receipt of 24 of a lot
expects that lot's internal total 24 higher; a delivery of 10 expects
it 10 lower; anything else is a violation (a receipt of 24 that leaves
the total 48 higher, a delivery that moves a lot it did not carry).
The rows are read before and after the apply, so a row done before
counts for nothing; a picking the apply made (a delivery made by
validating its pick, a backorder) has no rows before, and every done
row of it counts. A `custom` change names one record; its handler
reports the other pickings it validated or Odoo made as `touched`
(`[ { model, id, name } ]`, kept in the journal entry) or `created`,
and the runner reads their rows too: `stock.dispatch` reports the pick
and the delivery it validated and any backorder, `stock.validate` the
backorder it made. The plan's scope gains `search_read` on the row
and place models; a plan saved without it is applied and the invariant
is marked `skipped`. A crossings row of the result carries `expected`
(`change`, `in`, `out` and the two labels) and each changed group its
`expected` change; the stderr line names it beside before and after:
`INVARIANT VIOLATED lot-totals-internal (stock.quant): before 552628.43,
after 552700.43, expected +24.00 (receipts 24.00, deliveries 0.00)`.

`{"field": "other"}` on the right of a domain term compares two fields
of the record (Odoo's domains cannot); it is evaluated here, on the
rows read, and is refused under `|` or `!`. Records are read with
`search_read` and totalled here, whatever the series. An invariant
already broken before the apply and left as it was shows as `ok: 0,
preexisting: 1` and does not fail the run: a default CRM has leads
whose probability equals their automated score. An invariant with a `pack` (`pack: crm` on `probability-manual`) is a rule of that pack:
it judges only the writes of an operation of that pack (its `pack`, or the packs
its `invariant_packs` names), and a `core.make` of a lead is not judged by it. An
invariant with no `pack` judges every write to its model. The plan lists the
invariants it will check in a note, `invariants checked at apply: ...`. A plan saved before
its scope named the read is applied and its invariants are marked
`skipped`. The sum is instance-wide unless the domain narrows it, so a
stock move made by someone else between the two reads is reported as
a moved group (`changed`) and fails the run; on a busy instance
narrow the domain or re-run.

### Routes

The crm operations read how to do a thing from the lead's behaviour
and fall back to their old literal when it has no route:
`crm.note` reads `log_note` (`mail.message.create`, the default, or
`message_post` as an internal note, read back by the message id Odoo
returns), `crm.activity` reads `schedule_todo` (`via: activity_schedule`
and `args.automated`), `comms.send` reads `send_email`
(`mail.compose.message mass_mail`, or `comment`, which no run has
met). A route an operation
cannot follow is refused by name. `comms.send` stays 16 only whatever
the route says: the composer lost `auto_delete_message` in 17.

## Batch apply

`oom-ops apply --batch N` sends runs of up to N consecutive creates
on one model as one create call, with the `unique_by` re-check as one
search and the read-back as one read; every change keeps its own
journal line in plan order. A batch that fails as a whole is retried
one change at a time, so the failing row is named. Writes, calls and
custom changes are never batched.

## Activities (`crm.activity`)

One JSON line per lead with an `action`: `schedule` (default: summary,
one-line note, due, user, type, and an optional `brief` that goes into
the lead's Internal Notes in the same plan), `edit` (`set` of summary,
note, due, user; before-image kept), `done` (`feedback`; Odoo's own
action_feedback, the activity goes and the feedback stays in the
chatter), `cancel` (unlink). Name the activity by `activity` id or by
`summary`; none or several match → held. Odoo allows the creator or
the assignee to edit or cancel.

## Sources and mappings (`crm.import`)

A mapping file per source says where rows are (`json-dir`, `jsonl`,
`csv`), how they are keyed, which source flags hold a row, and how each
logical lead field is built (`from`, `const`, `template`; transforms
`trim lower upper collapse split:SEP digits blank_undef`; `map`, `add`;
per-field `on_match: fill|add|append|overwrite|ignore`). See
`perldoc Odoo::Ops::Source` and `perldoc Odoo::Ops::CRM::Import` for
the buckets. Matching is exact on normalised keys only; archived
matches, ambiguous matches, in-source duplicates, unknown stages and
rows with no key are held. Missing tags/sources are created as support
changes; a re-plan after apply is all `unchanged`.

A mapping can also read a legacy database and check its
values; `core.import` takes the same mappings, targeting a physical
model. The reader `kind: dbi` runs one `SELECT` through DBI
(`credential:` names a 600-mode file of `dsn`, `user`, `password`
lines; `key:` is the column that keys a row). DBI is loaded only then,
and `libdbi-perl` plus the database's driver are Recommends of the
package. New transforms: `title_case`, `strip_html`, `round:N`,
`regex:PATTERN:REPLACEMENT`, `vat:CC` (GB numbers get the modulus-97
check), `phone:CC` (a calling code, `phone:44`), `datetime:FORMAT:ZONE` (below). A field may carry
`require: present|email|number|date|regex:PATTERN`, or a list of them; a
value that fails it, or a `vat:` number that cannot be one, holds the row
as `rule:FIELD REQUIRE failed` (every failure listed), which both imports
report as `held-rule`. An empty value passes every check but `present`:
`require: email` is "optional, valid when given" and `require: [present,
email]` is "mandatory and valid".

`datetime:FORMAT:ZONE` turns a local date and time into the UTC text Odoo stores,
`YYYY-MM-DD HH:MM:SS`. Time clocks export local time, often on a 12-hour clock or with
an offset:

    attended:
      from: CLOCK_IN
      transform: ["datetime:%m/%d/%Y %I:%M %p:America/New_York"]
    stamped:
      from: STAMP
      transform: ["datetime:%Y-%m-%dT%H:%M:%S%z"]      # +05:30, -0800 or Z is in the value
    seen:
      from: SEEN
      transform: ["datetime:%Y-%m-%d %H:%M:@TZ"]        # the zone is in the row's TZ column

FORMAT reads `%Y %y %m %d %e %H %I %M %S %p %b %B %z %T` and `%%`; a space in it
matches any run of spaces. It must give a year, a month and a day; `%I` needs `%p`
(12 AM is midnight, 12 PM noon); a missing time is 00:00:00. ZONE is an IANA name
(`America/New_York`), `UTC`, a fixed offset (`+05:30`) or `@column`, the zone read from
that column of the same row in any of those forms. With `%z` in FORMAT the offset comes
from the value, ZONE may be left out, and an offset in the value wins over a ZONE
given as well. A FORMAT, an unknown zone or a missing zone is refused when the mapping
loads, by field. A row is held, as `rule:FIELD invalid:datetime ...` (and `core.import`
reports it `held-rule`), when the value does not match the format or is not a real date,
when the `@column` is empty or names an unknown zone, or when the local time is
ambiguous: the message names the value, the zone and what is wrong. A time the clocks
skip (02:30 on the spring change) and a time they repeat (01:30 on the autumn change)
are not guessed; the message gives the two UTC instants it could be, and the caller
chooses (write the offset in the source, or correct it). The zone rules come from
`DateTime::TimeZone`, which reads the tz database of the host's `tzdata`; the package
now depends on `libdatetime-perl` and `libdatetime-timezone-perl` for it (an offset
needs neither). Offline in `t/171-import44.t`.

A site's data tables are a Source too: `reader: kind: lazysite-table`
reads one table of a lazysite site through its manager API
(`data-export`, read only), with a `credential` that is a 600-mode JSON
file of `partner`, `token` and `expires` (never inline; an expired token
is a refusal naming the file), an optional client-side `where`, and
`also: {name: table}` to fetch more tables that templates and `hold_when`
see as `tables.name`. That is how the dispatch rows for `stock.dispatch`
are built from a portal's question, answer, pick and order tables; the
worked mapping is in `perldoc Odoo::Ops::Source` and runs in
`t/27-source-lazysite.t`. A `json` transform turns a template's text into
a list of records. Offline only so far: no run against a live site.

`oom-ops skeleton --conf C --set model=res.partner [--set pack=crm]
[--set out=FILE [--set overwrite=1]] [--json]` (the read operation
`core.skeleton`) prints a mapping with every stored, writable field of the
model commented out, its Odoo and portable type beside it, relations with
their comodel and the `lookup` an import would need, required fields first and
selection values listed; with `pack` the names are the pack's logical ones.
A field is marked `REQUIRED` when Odoo requires it and gives it no default
(`fields_get` `required`, and `default_get` names no value for it): a required
field Odoo fills itself, such as `company_id` or `state`, is listed unmarked.
When `default_get` cannot be read, a required field is marked `REQUIRED (its
default could not be read)`.
The mapping is plain text on stdout (`oom-ops run core.skeleton` the same); JSON
only with `--json`. With `out=FILE` the text is written to the file, mode 0600,
and one line says where; a file that is there is `refused/exists` unless
`overwrite=1`. `skeleton` is the one name `oom-ops --help` lists;
`mapping-skeleton` is the old name, still accepted and not listed.

## Messages (`comms.*`)

Template: YAML with `campaign`, `subject`, `body` (Template Toolkit;
variables `lead.*` in logical names, `sender.name/email`). Render,
read `preview.html`, edit any single message file if needed, then:

```
oom-ops run comms.send --conf C --set messages=runs/<render>/messages.jsonl --set test=1
oom-ops apply ...        # arrives in YOUR inbox
oom-ops run comms.send --conf C --set messages=runs/<render>/messages.jsonl
oom-ops apply ...
```

Leads without email, blacklisted, or already holding an email with the
same subject are set aside; a campaign cannot be sent twice. Sending
uses Odoo's own mail composer on each lead (series 16, 18 and 19 probed
live; 17 written from the composer source and said so in the plan; any
other series refuses by name), so Odoo addresses, blacklists, queues and
keeps a copy in the lead's history. From 17 the composer is told the lead
in `res_ids` and not to send at once, so each mail waits in Odoo's queue
for its cron; on 16 the composer sends at once. One-to-one follow-up only — bulk
marketing belongs in Odoo mass mailing with its unsubscribe handling.

## A templated mail on any record (`core.mail`)

`comms.send` is shaped for leads. `core.mail` sends one `mail.template` on one record of any model through Odoo's own mail composer (`mail.compose.message`, comment mode), as the config's login: Odoo renders the template for the record, posts it on the record's history and mails the recipients the template names, through the instance's outgoing mail server (on the development cluster, the mail catcher).

    oom-ops run core.mail --conf C --set model=account.move --set record=name=INV/2026/00006 \
        --set template=account.email_template_edi_invoice
    oom-ops run core.mail --conf C --set model=account.move --set records=12,13 \
        --set template=account.email_template_edi_invoice --set reports=account.account_invoices --set partners=44
    oom-ops run core.mail --conf C --set rows=mails.jsonl

`model` and `record` (an id, or `field=value`) or `records` (ids) name the records and `template` the template (an xml id such as `account.email_template_edi_invoice`, or an id). `reports` adds attachments Odoo renders: each entry is a report's xml id or `report_name`, rendered for the same record, or `report:ID`, rendered for that record of the report's own model (an account statement of the partner sent with the invoice). The report is rendered by `core.report` when the plan is made, inline, and the plan carries the document, so what is sent is what was approved; `report_source` says `render`, `attachment` or `auto` (default), and rendering needs a web session unless the report has a stored copy. `partners` are extra recipients (`res.partner` ids) beside the ones the template names. `documents` attaches files the caller holds, a list of `{ name, mimetype, content_base64 }` (a statement rendered with the `options` of `core.report`, a PDF read from disk); a malformed document holds the row `invalid`, and a row of a rows file may carry its own. A `report:ID` entry of `reports` is rendered for that record of the report's own model, also when the id equals the mailed record's own (`reports=account.account_invoices:12` on customer 12 prints invoice 12). `rows` (a `.jsonl`, `.json` or `.csv` file) or `items` (a list, in a program) gives one mail per row, `{ model, record, template, reports?, partners? }`, with the parameters above as defaults for a row that leaves one out.

The plan is the dry run: `oom-ops run core.mail` renders the template for each record and shows the subject, the body as text, the recipients (name and address) and the attachments; nothing is sent until the plan is applied. Holds: `unknown-record`, `unknown-template`, `template-model` (the template is made for another model), `unknown-report`, `unknown-partner`, `no-recipient` (the template names nobody for the record and no partner was given) and, for a rows file, `invalid`. Apply renders the template again and refuses `stale` when the subject or body is not what the plan showed, makes the composer, adds the extra recipients and the report attachments, sends, and reads back the comment Odoo posted (id, subject, recipients, attachments), the notification Odoo made for each recipient (`sent`, `exception` or `ready`, with Odoo's `failure_type` and `failure_reason` when it gave them) and the `mail.mail` it queued, if one remains (Odoo deletes a template mail it sent when the template says `auto_delete`). A mail Odoo could not send is reported as the state Odoo gives it and is still a posted message. There is no revert: a sent mail cannot be taken back (`oom-ops revert` holds it `irreversible`).

The composer differs by series, and the operation follows each: on 16 the template is rendered by `generate_email_for_composer` (and its report by `generate_email`) and the composer is created with the result; on 18 the composer computes subject, body, recipients and attachments from the template when it is created, and the plan reads the same through Odoo's `onchange`. The template's own report is attached by the template on 16 (the invoice template carries it) and not on 18 (the invoice PDF is the account module's own send action there), so on 18 name the report in `reports`. Odoo may post a note about the attachments after the mail; the message read back is the comment with the rendered subject. Series 16 and 18 (any other is refused `series`). Live on 16 and 18 (`t/153-acct40-live.t`, 2026-10-21): the invoice template with the invoice PDF to a stamped partner, an extra recipient, the mail and its PDF found in the catcher; offline `t/155-acct40-mail.t`.

## An internal note on any record (`core.note`, and `note` on `core.set` and `core.import`)

A record of any model with a chatter takes an internal note: who asked for a change, when and why, beside the change itself. `core.note` posts one on each record named, through the model's own `message_post` with `message_type` `comment` and the subtype `mail.mt_note`: the subtype is internal and no follower is subscribed to it by default, and the call names no partner, so nobody is notified and no mail is made.

    oom-ops run core.note --conf C --set model=stock.picking --set id=12 --set body="Receipt corrected: instructed by the warehouse lead, 14/12"
    oom-ops run core.note --conf C --set model=stock.picking --set ids=12,13 --set body="..."
    oom-ops run core.set  --conf C --set model=stock.picking --set id=12 --set set.origin=P0042 --set note="Origin corrected on the supplier's call"
    oom-ops run core.import --conf C --set model=stock.picking --set key=name --set rows=pickings.csv --set note="Loaded from the receipts sheet"

`core.note` takes `model`, `id` or `ids` (comma-separated) and `body`, plain text put in one paragraph with its markup escaped and its new lines as breaks (`html=1` sends it as given). The plan is one change per record in bucket `note`, naming the record and the body; a record that is not there is held `unknown-record`. A model without a chatter (it does not inherit `mail.thread`, so `fields_get` shows no `message_ids`) is refused when planning, `refused/no-chatter`, naming the model. Apply posts each note and reads the message Odoo returns back: a `comment` on that record.

`core.set` and `core.import` take `note` (a text, as `body` above). The plan carries one note per record it writes, straight after that record's last change, so the write and its note are read, approved and applied as one plan. The note is a support change in bucket `note` (outside the input rows) and carries `follows`, the number of the change it is about: the runner posts it only when that change ended `done`. So a record skipped `unchanged`, a held row, a write that failed (the run stops before the note; with `continue_on_error` the note is `skipped` with the reason) and a create whose record was found made since planning (`unique_by`) get no note, and the note is posted after its write, recording a change that happened. A created record's note names it by the create's `ref`, and the journal names the id it was posted on. `resume` carries a note whose write it carries, or whose write was done before, on the same record. A model without a chatter is refused `refused/no-chatter` unless `note_optional=1`: then the plan says `note: <model> has no chatter ...; the write goes ahead without it (note_optional)` and the writes are planned without a note. `core.import`'s quiet context (no tracking message) is for the writes; the note is the message the caller asked for.

The revert of a note empties the message, as `discuss.delete` does (the record stays, its body removed); the revert of a write and its note undoes both, the note first.

By series: 17, 18 and 19 escape a body given to `message_post` as a string unless `body_is_html` is true, and OOM sends it there; 16 reads a string body as HTML and takes no such argument (source 16.0 to 19.0 `mail_thread.py`). Odoo refuses a note from a login with no email address on 16, 17 and 18 (`crm.lead` behaviour files): the run reads `failed` in Odoo's words. `crm.note` posts through the same change when a behaviour's `log_note` route names `message_post`; `crm.note` (by default), `crm_page.note` and `credit.note` create the `mail.message` directly, which needs no sender address, and `helpdesk.note` posts with files through the helpdesk profile, so each keeps its own posting. Offline `t/203-core-note66.t`; live on 16 and 19 (`t/204-core-note66-live.t`, `ODOO_OOM_LIVE_NOTE=1`, 2026-12-14: 25/25 each): a note on a stamped `stock.picking` reads as an internal note in its chatter with no mail queued and no notification made.

## What runs where (`oom-ops matrix`)

`oom-ops matrix` answers "what can I do on which Odoo series, and how is
that known". It reads `matrix.yaml` (at the repository root, installed to
`/usr/share/odoo-oom/matrix.yaml`, found the way profiles are; set
`ODOO_OOM_MATRIX` to a file to use another) and needs no config:

```
operation          16    17    18    19    20
comms.send         live  src   live  live  ref
transport.json2    n/a   ref   n/a   live  -
```

`live` is proved on that series by a named live test or a dated run in
`docs/TEST-RESULTS.md`; `src` is written from that series' source and not
run; `ref` is refused by name (the operation or transport throws a
`refused` error for it); `n/a` is a series that does not have the feature;
`-` is not probed: nothing known, the operation does not refuse, it has not
been tried. Where the file is unsure the cell is `-`.

```
oom-ops matrix --series 16            what runs on series 16
oom-ops matrix --kind tool            operation | transport | tool | feature
oom-ops matrix --pack stock           the operations of one pack
oom-ops matrix --name comms.send      one row, the evidence of every cell
oom-ops matrix --verbose              the evidence under every row
oom-ops matrix --json                 the rows as a list (what an agent reads)
oom-ops matrix --conf site.conf       the column of the instance the config names
```

`--conf` asks the instance for its version, as `oom-ops doctor` does, and
prints `series 16 (demo16)` above that series' column. It reads the instance's
installed modules too, and adds a last column, `here`: `applies` or `not
applicable here (module X)` for each operation (`--json` carries it as `here`). `--series` and `--conf` may be given together when they agree; when
they differ the command is refused by name (`--series 16 and --conf's series
19 differ`, exit 2).

The listing is in `matrix.yaml`'s own order, which is the order a person
meets the operations: by family (`core`, `comms`, `crm`, `stock`, `mailing`,
`sale`, `purchase`, `account`, then the transports, the `accounts` tool, the
`mailshot` tool), the core family by name (so `core.report` and `core.reports`
sit among the core reads and the state operations with their packs), and the
features last. `oom-mailshot` runs on the mailing pack, so where the pack's
operations are refused by name (17, 19 and 20: the pack has profiles for 16 and 18 only) the
`mailshot.*` rows are `ref` with the same reason, not `-`; `t/43-matrix.t`
holds them to the grade of the pack. The file carries the order; `Matrix.pm` does not sort, and
`t/43-matrix.t` fails a row put out of place.

Adding a row: a new operation, transport, tool or feature gets a row in
`matrix.yaml` in the commit that adds it. `t/43-matrix.t` fails when a
registered operation has no row, when an operation row names nothing
registered, when a series is missing from a row, when a `live` cell does
not name an existing test file or a dated heading of `docs/TEST-RESULTS.md`,
and when a `refused`, `source` or `n/a` cell has no evidence. The spec of
a new operation says which series it was proved on; the merge writes the
row from that. A live run on a new series upgrades the cell, with the test
and the date, in the same commit as its `docs/TEST-RESULTS.md` entry.
A pack operation is not graded `live` or `source` on a series below every
profile of its pack: the loader falls back to the nearest lower profile, so
"has a profile" means one at or below the series.
## Mailing (`mailing.*`)

Odoo's own mass mailing (the `mass_mailing` module) driven from outside:
manage the contacts of a list, make a mailshot, test it, send it, and read
how it is getting on from Odoo's own counters. Fifteen operations, pack
`mailing`, all `oom-ops run mailing.<name> --conf C --set k=v`; the ten
that write plan first and go through approve and apply like every other
(`docs/use-cases/mailshot.md` is the walk-through, with the catcher).
`comms.send` stays the one-to-one follow-up; this is the bulk mail, with
Odoo's unsubscribe handling.

**Series.** Odoo 16 and 18. Written from the 16.0 source and proved live on 16
(demo16, `t/85-mailing-live.t`, 2026-10-15), and from the 18.0 source and proved
live on 18 (demo18, `t/85`, `t/83`, `t/139`, `t/143`, 2026-10-20).
`profiles/mailing/16.yaml` and `profiles/mailing/18.yaml` map the models, fields
and the names of the methods and cron xml ids the pack calls;
`behaviours/mailing.mailing/`, `mailing.list/` and `mailing.contact/` (a file for
each series) say what a create or an action does beyond the record. 17, 19 and
20 have no profile: every `mailing.*` operation refuses them by name (`series`,
"not probed on Odoo 19"), and does not borrow another series' file. A later
series is a profile and a probe. What 18 does differently, and how the pack
follows it:

- The subscription model is `mailing.subscription`, with the contact's
  `subscription_ids` and the opt-out time `opt_out_datetime`; the profile maps
  them under the same logical names (`subscription`, `since`), so
  `mailing.subscribe`, `mailing.contacts`, `mailing.lists` and
  `mailing.delete` (with the memberships a revert recreates) run unchanged.
- The unsubscribe link of a sent mail reads
  `/mailing/<id>/confirm_unsubscribe?document_id=&email=&hash_token=` and the
  opt-out is `GET /mailing/<id>/unsubscribe` with the same query (16:
  `res_id`, `token`, `/mail/mailing/<id>/unsubscribe`). The anchor a body
  carries is the same on both, `/unsubscribe_from_list`, which Odoo rewrites at
  send, so `mailing.create`'s check is unchanged.
- `mailing.test` mails the mailing with the subject prefixed `[TEST] ` and
  leaves the unsubscribe anchor as Odoo's generic link (a test mail has no
  recipient to sign one for); 16 rewrites it to a test link (`res_id=0`).
  `oom-mailshot test` says so under `unsubscribe link:`.
- The placeholder the text part keeps, `<base_url>/unsubscribe_from_list`,
  answers differently: on 16 the route is a dummy that raises `NotFound` (404);
  on 18 it redirects (301) to `/mailing/my`, a page that needs a login, so an
  anonymous recipient reaches the login page and unsubscribes nobody. The
  `/view` placeholder answers 404 on 16 and redirects to the login page on 18.
  Read on demo16 and demo18, 2026-10-20 (`t/146-mail39-live.t`).
- The `List-Unsubscribe` header of a sent mail is the recipient's own one-click
  address: `https://<host>/mail/mailing/<id>/unsubscribe_oneclick?res_id=&email=&token=`
  on 16, `/mailing/<id>/unsubscribe_oneclick?document_id=&email=&hash_token=`
  on 18, with `List-Unsubscribe-Post: List-Unsubscribe=One-Click`. The route
  takes POST only (a GET answers 405); a POST opts the address out (200). Odoo
  writes the header as RFC 2047 encoded words (it is long), which the catcher
  hands over as written and which `mailing.test`'s read-back decodes. A test
  mail carries the header too, with `res_id=0` (16) or `document_id=1` (18).
  Proved on demo16 and demo18, 2026-10-20 (`t/146-mail39-live.t`).
- `mailing.preview` renders nothing on 18: Odoo 18 has no public method that
  renders a mass mail for a recipient (16's `get_mail_values` is the private
  `_prepare_mail_values` there, and private methods cannot be called over RPC),
  and OOM does not imitate Odoo's rendering. The report says
  `rendered_by: none` and gives the recipient, `state`, and after a send
  `tracking` and `tracked_links`; `mailing.test` is the way to see the mail.
  The `text` part is the one thing derived there, from the mailing's stored
  `body_html` (local links made absolute): `text_basis` says it is
  unpersonalised and without the layout Odoo wraps round the body, and
  `text_links` gives the same verdicts as on 16.
  `oom-mailshot click-check` needs only the links and works.
- A cancelled recipient (opted out, blacklisted, repeated address) has a trace in
  `cancel` and a `mail.mail` in `cancel` on both series; a delivered mail's row
  is deleted on both.
- Sending: 16 creates and sends a mass mailing in slices of `mail.batch_size`
  (default 500) within one `action_send_mail`; 18 creates the mails in the
  same slices and sends at once only up to `mail.mail.force.send.limit`
  (default 100) recipients, else leaves them `outgoing` for the mail queue
  cron, which drains a queued mailing without a pause (a job that reports
  progress is re-run up to ten times in a row, then rescheduled at once). The
  parameters are unset on the cluster's instances. MAPPER-SPEC section 9 has
  each difference with its source and its evidence.

**Reads**

- `mailing.lists` (`name` contains, `archived`): one row per list with
  `id`, `name`, `active`, `contacts` (the subscriptions), `subscribed`,
  `opted_out`, `blacklisted`, `reachable` and `mailings`, as Odoo counts
  them.
- `mailing.contacts` (`list` by name or id, `email`, `name` contain,
  `opted_out`, `blacklisted`, `limit` 200): one row per contact with
  `id`, `name`, `email`, `company`, `tags`, `blacklisted` and `lists`, a
  list of `{ name, opt_out, since }`. The report says `matching` and `shown`,
  so a cut-off is never silent.
- `mailing.status` (`mailing` id, `subject` contains, neither for the
  latest 20; `traces`, `queue`, `archived`; `limit`, a whole number of at
  least 1 and else `usage`, the most mailings read: 100 with a filter, 20
  without, and when `limit` is given and that many come back the report
  carries `limit_note`): per mailing the state, lists,
  dates, `active`, `recipients` and every counter Odoo computes (`expected`,
  `scheduled`, `sent`, `delivered`, `opened`, `clicked`, `replied`,
  `bounced`, `failed`, `canceled`, `received_ratio`, `opened_ratio`) and
  Odoo's own `write_date` and `create_date` (UTC, the form of the other
  datetimes), so a caller that must know whether a mailing changed since
  something needs no read of its own. One
  shape: `rows` is a list of mailings and what a mailing has more of is in
  its own row. `traces` puts a `traces` list in each row, one entry per
  recipient: `id` (the trace), `mail_id` (the `mail.mail`; absent once Odoo
  deleted a delivered mail), `contact_id` (the `mailing.contact`), `email`,
  `status`, `failure_type`, and the `sent`, `opened`, `clicked`, `replied`
  times when Odoo recorded them, with `traces_total` beside it. `queue` puts
  a `queue` list in each row, the `mail.mail` rows of the mailing as
  `{ state, count, failure_reason? }`. `archived=1` includes archived
  mailings (a mailing named by `mailing` that is archived is refused with
  that advice). `queue_due` (the one thing left at the top, because it is
  the instance's and not a mailing's) says when Odoo
  will next move a queued mailing by itself: each cron's interval, next
  scheduled call and any pending one-off trigger. Three things read as
  bugs and are not: `expected` counts traces, so it is 0 on a draft;
  `recipients` (Odoo's `total`) counts every contact of the lists, opted-out
  and blacklisted included, and `recipients_now` counts the contacts of the
  lists today, so after a cleanup a done mailing reads `recipients: 0,
  recipients_now: 0` beside `sent: 5`, which stays the record; and a delivered mass mail deletes its own
  `mail.mail` row, so `queue` shows only what waits or failed. `domain` is
  the mailing's `mailing_domain` as Odoo stores it. For a mailing to one
  region of its lists (a country filter on `mailing.create`) `recipients` is
  Odoo's total for that domain and `recipients_now` counts the contacts the
  domain gives today; with the default domain both are the lists' contacts.
  A mailing Odoo calls `done` carries `still_to_go`, because `done` is every
  recipient having a trace and not every mail having gone (see "A done
  mailing with mail to go" below): `outgoing` and `error`, each
  `{ count, emails }` with the first five addresses (`error` also
  `failure_types`), `exception` (the `mail.mail` rows in state exception; null
  with `exception_note` for a user Odoo does not let read `mail.mail`) and a
  `note` in words when any is not zero. The counts come from the traces and
  agree with Odoo's own `scheduled` and `failed`.
  With `remaining=1` a mailing to lists also carries `remaining`: the recipients
  Odoo would send to now, worked out the way its private
  `_get_remaining_recipients` does (the contacts of the mailing's domain that
  have no trace of it); null with `remaining_note` for a domain OOM cannot
  read. A mailing sent in chunks is `done` with `remaining` above 0 until its
  last chunk.
- `mailing.partition` (`lists`, `parts` JSON or `parts_file`, `check`): the
  parts of one message, each a name and `country_in` or `country_not_in`
  (ISO codes, unknown ones refused `usage`, naming them), and whether they
  cover every contact of the lists once. Each part reports `contacts` (the
  number of `mailing.contact` records Odoo's own domain for the lists and
  that filter gives, which is the part's mailing `total`), `blacklisted` and
  `recipients`; `whole` reports the lists' `contacts`, `blacklisted`,
  `recipients` (after the blacklist), `without_address`, `in_no_part`,
  `in_several_parts` and `addresses_in_several_parts` (addresses held by
  contacts that fall in different parts, who would get a mail from each),
  each `{ count, emails }` with up to 20 addresses, and `ok`. A blacklisted
  contact or one without an address is never mailed, so it is not a problem
  when no part has it. `check=1` refuses `not-a-partition` (exit 1) when a
  contact is in no part or in two, or an address is in two parts; the message
  carries the counts and the first addresses. A read; the ownership of the
  filters stays with the caller.
  `slices` (a whole number N, at least 1) cuts each part into slices of at
  most N contacts, for a part too big for one mailing: each slice is its own
  draft (`mailing.create` `slice`) with its own schedule. Odoo's domains have
  no modulo, so a slice is a contact id range. The contacts Odoo's domain gives
  for the part now are taken in id order and cut every N, and each part
  carries `slices`, a list of `{ n, from_id, before_id, count, first_email,
  last_email }`: the contacts with `id >= from_id` and `id < before_id`, and
  `count` what Odoo's `search_count` gives for the part's domain and that range
  (the contacts the domain gives, opted-out and blacklisted ones included, as
  its `total` counts them). The first slice has no `from_id` and the last no
  `before_id` (null), and a slice ends where the next begins, so every contact
  of the part, one made after the cut points were read included, is in
  exactly one slice. `slices_note` says so and gives the last slice's headroom
  (N less its count): contacts added before the send can take that slice
  over N, and a slice's plan shows the count at plan time only. With
  `slices` the parts may be left out and the whole of the lists is one part,
  named `all`. `addresses_in_several_parts` then also holds an address on
  contacts in two slices: Odoo drops a repeated address within one mailing
  only, so each slice mails it, and `ok` is false and `check=1` refuses
  `not-a-partition` for it. A `slices` below 1 is `usage`.

**Contacts**

- `mailing.subscribe` (`list`, `rows` or `records` or `mapping` or `email`,
  `mode` `subscribe`/`unsubscribe`/`remove`, `create_list` on): rows with
  `name`, `email`, `company` and `tags` (names; made when absent). `email`
  is one address or a comma-separated list, in every mode, for a handful of
  addresses with no file: each is a row with an address and no name. A
  contact made from an address alone is named from its local part
  (`ann.smith@example.com` becomes `ann.smith`; the plan note says so); an
  existing contact keeps its name; `unsubscribe` and `remove` only need the
  address to match. `names` beside `email` is a comma-separated list in the
  same order, one name per address, so a contact is named as a person and not
  by its local part (a count that differs from `email`'s, or `names` without
  `email`, is `usage`; an empty entry leaves that address named from its local
  part). Giving two of `rows`, `records`, `mapping`, `email` is
  refused, naming them. A contact is
  found by its normalised address (trimmed, lower-cased) against Odoo's
  `email_normalized`. Buckets: `list-create`, `contact-create`
  (`unique_by` email), `subscribe`, `resubscribe`, `contact-update`
  (name or company overwritten by the file, tags only added),
  `already-subscribed`, `unsubscribe` (opt out; the subscription stays),
  `already-unsubscribed`, `remove` (the subscription row goes),
  `not-subscribed`, and the holds `blacklisted` (the address is on the
  blacklist, so Odoo would never mail it; the reason names
  `mailing.blacklist mode=remove`), `invalid-email`, `duplicate-in-input`
  (the later row), `ambiguous` (two contacts have the address and neither is
  the one on the list), `held-*` and `invalid-row`. `input_count` is the rows
  of the file; the list made and the tags made are support changes, outside
  it (`of which N support rows ... outside the M input row(s)`). A row that needs a subscription change and
  also differs in name, company or tags lands in its subscription bucket with
  the update as a support change of the same row. A second run of the same
  file is `already-subscribed` throughout. A revert undoes creates and
  writes; a `remove` is an unlink and is held as irreversible.
- `mailing.contact_country` (`rows` a `.csv` with `email,country`, or a
  `.json`/`.jsonl` file, `records` or `mapping`): writes the country, an ISO
  3166 alpha-2 code, on the `mailing.contact` records that have the address
  (found by `email_normalized`, whatever their lists, case-insensitively),
  so a country filter can see them. Buckets `set`, `same` (already that
  country), `no-contact`, and the holds `unknown-country` (the code is
  named), `ambiguous` (the address is on contacts whose countries differ
  now; each is named with its country), `invalid-email`, `invalid-row` (no
  country, or unmappable), `duplicate-in-input` and `held-*`. An address on
  several contacts that agree is one row: the first contact is the row's
  change and the others are changes of the same row, outside the bucket
  count. Writes carry the quiet context and the before-image of
  `country_id`; a revert puts each contact's country back, or none. A
  contact's linked partner is not consulted or written. A second run of the
  same file plans `same` throughout.
- `mailing.blacklist` (`email`, or `rows`/`records`/`mapping`; `mode`
  `add`/`remove`; `reason`): buckets `add`, `already-listed`, `remove`,
  `not-listed`, `invalid-email`, `duplicate-in-input`. A removal archives the
  row, as Odoo's unblacklisting does; an add brings an archived row back. The
  reason is posted on the row's own thread ("Blacklisting Reason: ...",
  "Unblacklisting Reason: ..."). A revert of one is the other.
  The apply result names the row where ids are: `created: mail.blacklist ID`
  when Odoo made it, `written: mail.blacklist ID` when an archived row was
  made active again or a removal archived one (`custom:` still prints the
  same id as `returned`). A `custom` change says which by returning
  `reported` (`create` or `write`) from `apply_custom`; the runner files the
  id under that block.

**The mailshot**

- `mailing.create` (`subject`, `lists`, `body_file` or `body`, `from`,
  `reply_to`, `schedule`; `mailing` to change a draft;
  `allow_no_unsubscribe`; `country_in` or `country_not_in`): one draft to the lists, the body kept as
  `body_html` and `body_arch`. `from` left out leaves Odoo's default (the
  creating user's formatted email). Buckets `mailing-create`,
  `mailing-update` (before-images), `unchanged`, and the holds
  `unknown-list`, `exists` (a draft with this subject and these lists; the
  reason gives its id and `mailing=ID`) and `no-unsubscribe-link` (no anchor
  whose `href` is `/unsubscribe_from_list`, the path Odoo rewrites to the
  recipient's own link at send time; `allow_no_unsubscribe=1` lets it through
  and the plan says recipients would have no way to opt out). A mailing that
  is not a draft is refused (`not-draft`). The plan note says how many
  addresses would receive it now. When the body's unsubscribe anchor will stay
  a placeholder in the plain-text part (Odoo makes that part before it swaps
  the recipient's own link into the HTML part), the plan carries one line:
  the text part's unsubscribe link will 404 on 16 (a redirect to a login page
  on 18), the HTML part and the `List-Unsubscribe` header work, see Odoo fault
  001; a note and not a hold, because nothing in the body changes it. When a
  mailing in any state but draft carries the same subject and lists, the plan
  notes it: `sent before: mailing N (done, 2026-10-15 13:12) has this subject
  and these lists; this plan makes a new draft` (archived mailings included;
  `oom-mailshot prepare` prints the note under `ids:`).
  `country_in` or `country_not_in` (one of the two; a list of ISO codes)
  sends the mailing to one region of its lists: the contacts whose own
  country (`mailing.contact.country_id`; a linked partner is not consulted)
  is one of the codes, or, for `country_not_in`, none of them and every
  contact with no country. It is written as the mailing's `mailing_domain`:
  Odoo's default for the lists (`[('list_ids', 'in', [ids])]`) and the clause
  on `country_id` (`('country_id', 'in', [...])`, or `'|', ('country_id', '=',
  False), ('country_id', 'not in', [...])`). An unknown code is `usage`,
  naming it. The plan states the filter in words, the domain, the number of
  contacts Odoo's own domain gives at plan time (what the mailing's `total`
  will read) and the audience of that part alone. Odoo recomputes the domain
  whenever the lists are written (even to the same lists), so on `mailing=ID`
  the filter is part of the same write as the lists, or asked for again; a plan
  that changes the lists of a filtered draft without a filter says it is lost.
  The domain is read back after apply: one Odoo stored other than written is
  listed under the result's `custom` as `read-back differs`, with what was
  stored, and the change counts as not verified. The parts of one message share
  subject and lists and differ in the filter, so a draft counts as the same one
  (`exists`) and a mailing as sent before only when its domain is the same too.
  `mailing=ID` with a filter on a mailing to another model is refused
  `not-a-list-mailing`.
  `slice` (`{ "from_id": N, "before_id": M }`; either may be left out, not both)
  sends the mailing to one slice of its lists, or of the part a country filter
  gives: the contacts with `id >= from_id` and `id < before_id`
  (`mailing.partition` `slices` gives the cut points; the first slice has no
  `from_id` and the last no `before_id`). The domain written is Odoo's default
  for the lists, the country clause when there is one, and the id clause
  (`[('list_ids', 'in', [ids]), ('country_id', 'in', [...]), ('id', '>=', N),
  ('id', '<', M)]`). The plan states the range in words (`slice: contacts with
  id 1 or more and below 4,812 of the part`), the domain and the number of
  contacts Odoo's own domain gives at plan time, and the domain is read back
  after apply as for a filter. A `from_id` that is not below `before_id`, a
  `slice` that holds neither bound or anything else, and a bound that is not a
  contact id are `usage`; `mailing=ID` on a mailing to another model is
  `not-a-list-mailing`. Slices of one message share subject and lists and
  differ in the range, so none is `exists` or `sent before` because of
  another. Odoo recomputes the domain when the lists, the model, the type or
  the filter of a mailing are written, so a slice is written with the lists or
  asked for again, as a filter is; a slice written without the country filter
  a draft has replaces it, and the plan says so. Each slice has its own
  `schedule` and is queued by `mailing.send` without `now`: Odoo's mass-mailing
  queue job takes mailings that are `in_queue` or `sending` and whose
  `schedule_date` has passed, and sends the contacts of the stored domain
  that have no trace (Odoo 16 and 18, read from `_process_mass_mailing_queue`
  and `_get_remaining_recipients`), so nothing of ours runs at the time.
- `mailing.test` (`mailing`, `to`: addresses, default the connected user's;
  without `to` the plan notes that the address is the connected user's own
  mailbox, a real one on a real instance, and that `to=` names a test address):
  drives Odoo's test wizard. The mail is the mailing as a recipient gets it,
  under the mailing's own subject, sent at once, and no counter moves. Apply
  reads the outcome Odoo logs on the mailing and fails the change if any
  address did not get it. A mailing that is not draft or in_queue is refused
  (`not-testable`). A test cannot be recalled, so a revert holds it. On 18 the
  mail's subject is prefixed `[TEST] ` and its unsubscribe anchor is Odoo's
  generic link. With a mail catcher named in the config (`mailcatcher`, a
  Mailpit address), apply reads each address's mail back from the catcher
  (only the mail this test sent: the catcher is asked before the send) and
  answers, under `read_back.mails`, for each address: `text` and `html` (both
  parts), `list_unsubscribe` and `list_unsubscribe_post` (the headers,
  decoded), `one_click_url` and `text_links`, the verdicts of the text part's
  links (see `mailing.preview`). Without a catcher `read_back` says `made: 0`
  and why. Either way the answer's `note` says that a test mail is not a
  recipient's: Odoo has no recipient to sign a link for, so the HTML part's
  unsubscribe link is the test link (16: `res_id=0`) or the generic
  `/unsubscribe_from_list` (18), the text part keeps the generic link, and a
  sent mail carries each recipient's own in the HTML part and in the
  `List-Unsubscribe` header.
- `mailing.send` (`mailing`, `now`, `max` 500): refuses by name
  `not-draft`, `not-a-list-mailing`, `no-recipients` (the refusal counts
  opted-out, blacklisted and address-less contacts) and `over-max`, and
  nothing else: it sends or queues what it is given. Whether a mailing was
  tested first is a workflow rule, and `oom-mailshot` (the tools package)
  enforces it from the run registry with `Odoo::Ops::Runs->find( op =>
  'mailing.test', param => { mailing => $id }, since => $write_date, state
  => 'applied', ok => 1 )`; the pack only notes: when no applied `mailing.test` of the
  mailing is newer than the mailing's `write_date` in this registry, the plan
  carries `no applied mailing.test of mailing N since it was last written is in
  this registry (oom-mailshot send refuses to send untested; this primitive
  does not)`. A note and not a hold: the rule stays in the tool. When the text
  part Odoo will make from the body keeps the generic unsubscribe or view
  link, the plan carries one more line (the same as `mailing.create`'s: the
  text part's link will 404 on 16, lead to a login page on 18, and the HTML
  part and the `List-Unsubscribe` header work); a warning, never a refusal.
  With `chunk` the plan carries it too. Who would be mailed is worked out as Odoo's send does it: distinct addresses,
  subscribed to some list, not blacklisted (Odoo's `total` and `expected`
  cannot say). A mailing with its own domain (one region of its lists) is
  counted over the contacts that domain gives, so `over-max` and the plan
  note are about that part and not about every contact of its lists; a domain
  OOM cannot read leaves the count over the lists and the plan says so.
  `mailing.preview` with no recipient named takes the first reachable contact
  of the domain too. One `custom` change with the state and `total` as its
  before-image, so a mailing edited, or whose lists grew, between plan and
  apply is stale. With `now`, apply sends the draft at once (Odoo makes a
  trace and a mail per recipient and hands the mails to the mail server) and
  pushes any of this mailing's mails a down server left outgoing. It does
  not put the mailing in the queue first: on 16 queueing makes a cron trigger
  due at once and a running cron worker would send the same mailing in its
  own transaction at the same time (a recipient was mailed twice when that
  was tried). Without `now` the mailing is put in the queue and Odoo's cron
  worker sends it within seconds, at its schedule date for a scheduled one;
  the daily interval of the queue cron matters only with no cron worker.
  A send cannot be taken back; a revert holds it.
  **`chunk=N`** sends the next N of the mailing's remaining recipients and
  leaves the rest, for a caller that keeps under a mail server's hourly
  limit (`oom-mailshot drip` is the helper that repeats it). Who remains is
  what Odoo's `_get_remaining_recipients` gives: the contacts the mailing's
  domain gives, less those with a trace of the mailing (that method is
  private, so OOM works the same out; `mailing.status remaining=1` reads it).
  The N are the first by contact id. The plan names the chunk's size and
  how many remain before and after, and counts who of the chunk Odoo will
  mail and who it cancels (opted out, blacklisted). Apply passes exactly
  those contacts to `action_send_mail(res_ids)` (public on 16 and 18, and
  sending only the contacts given), reads the new traces back, and reports
  `traces_made`, `traces_by_status` and `remaining`; the change is verified
  when the traces made equal the chunk and the mailing is `done`. A chunk
  over Odoo 18's `mail.mail.force.send.limit` is left `outgoing` by Odoo and
  pushed by the apply, as `now` does. The mailing is a `draft`, or `done` with
  recipients left (`not-draft` otherwise); `in_queue` and `sending` are
  refused `queued`. Other refusals: `nothing-remaining`, `ab-testing` (Odoo
  picks a random share of an A/B test's recipients, so the remaining set is not
  the domain's), `unreadable-domain`, `over-max` (`max` limits the chunk), and
  a plan applied after another chunk gave its recipients traces, which is
  `stale` (or refused at apply naming the recipients that already have one).
  **Odoo does not send the rest in the meantime.** `action_send_mail` ends every
  send with the mailing `done`, whatever recipients remain (16
  `mailing.py` 1045-1075; 18 `_action_send_mail` 1100-1155), so the mailing is
  `done` between chunks and not `sending`. The mass-mailing queue job,
  `_process_mass_mailing_queue` (cron `mass_mailing.ir_cron_mass_mailing_queue`),
  searches `state in ('in_queue', 'sending')` only (16: 1108; 18: 1175), so it
  never takes a done mailing; a mailing put `in_queue` (by `action_put_in_queue`,
  which a chunk never calls) would be taken, and its job sends every recipient
  that remains in one run (18 re-runs it up to ten times in a row). The mail
  queue cron sends the `mail.mail` rows that exist, and the recipients not yet
  given to a chunk have none. `t/143-mail38-live.t` ran `mailing.process` (the
  job in the request, then the mail queue) after each chunk on demo16 and
  demo18: the catcher and the traces held exactly the chunks sent. Odoo's own
  state therefore says `done` for a partly sent mailing; `remaining` says how
  many are left.
- `mailing.process` (`mailing` optional): pushes Odoo's two queues now, as
  two changes in order: the mass-mailing cron
  (`mass_mailing.ir_cron_mass_mailing_queue` through
  `ir.cron.method_direct_trigger`, which runs the job in the request) and
  `mail.mail.process_email_queue` (this mailing's outgoing mails, or all).
  The first cannot be narrowed: Odoo's job takes every queued mailing that is
  due, and the plan note names them. Each change reads back the mailing's
  counters. For an instance with no cron worker, a mailing whose schedule was
  moved into the past, or mails a down server left behind. Not reversible.
- `mailing.cancel` (`mailing`): `action_cancel` on a mailing that is
  in_queue, as a verified call: back to draft, schedule cleared. Any other
  state is refused (`not-queued`). Note that an unscheduled mailing leaves
  the queue within seconds; cancel is for one scheduled ahead.
- `mailing.preview` (`mailing`, `email` or `contact`, `archived`, `html`; a read):
  the mail one recipient would get, without sending and without a catcher
  (Odoo 16; on 18 `rendered_by` is `none`, see "Series" above, and what follows
  about the rendered keys is 16's).
  The recipient is the contact with that address (or id), else the first
  reachable subscription. Returns `subject`, `from`, `sent_from`, `from_note`,
  `reply_to`, `text` and `html` (text first), `recipient`, `unsubscribe_url`,
  `placeholders` and, after a send,
  `tracking` (the recipient's trace, and the mail while Odoo still has it)
  and `tracked_links` (`url`, `short_url`, `clicks`: a click on a trace is
  its `short_url` followed by `/m/<trace id>`). `rendered_by: odoo`: Odoo's
  rendering methods are private over RPC, but the composer's public
  `get_mail_values` is the method Odoo's own send calls for each recipient,
  and preview asks it for one (a transient composer, nothing kept: no
  trace, no mail, no link tracker). Three things differ from the mail that
  goes out, and the report lists them: the unsubscribe link's token (an
  HMAC under `database.secret`, which OOM does not read) is a placeholder;
  tracked links are shortened only when a send runs, so before it they read
  as written; the tracking image is appended to the sent body (and the sent
  text part lists it last as `blank [n]`). The `text` part is derived by OOM
  (`text_derived_by: oom`) with a port of Odoo's `html2plaintext`
  (`Odoo::Ops::Mailing::Plaintext`: libxml2's HTML parser, the same
  serialisation and the same replacements, in the same order) from the HTML
  before the unsubscribe rewrite, so it keeps the raw
  `/unsubscribe_from_list` URL exactly as Odoo's does: links become `text [n]`
  with `[n] url` listed after, `<br>` and `</p>` become newlines, a no-break
  space stays one. `text_links` lists each link of the text part (`n`, `url`,
  `verdict`): `unsubscribe-placeholder` and `view-placeholder` mark a link that
  Odoo's own route does not serve (`answers` says what it does on this series,
  `fault` cites Odoo fault 001), anything else is `ok`; when one remains,
  `placeholders` carries the one line saying the HTML part and the
  `List-Unsubscribe` header work. The port gives the text Odoo 16 and Odoo 18
  make for 23 of 24 fixtures (`t/data/html2plaintext/`), read back from the
  catcher on 2026-10-20 (`t/146-mail39-live.t`); the one other is a
  malformed `<![CDATA[` in HTML, which the Odoo image's libxml2 reads
  differently from this host's. `from` is the mailing's `email_from` as rendered;
  `sent_from` is what the `From` header will read once Odoo's sender rewrite
  has run, and `from_note` is one sentence naming the case. The rule (Odoo 16,
  `ir.mail_server._find_mail_server` and `_prepare_email_message`): the
  active outgoing servers are tried in sequence order for one whose
  `from_filter` is the author's address, then the author's domain, so the
  author stands; failing that, one whose `from_filter` covers the default
  sender (`mail.default.from` when it holds an `@`, else
  `mail.default.from` at `mail.catchall.domain`); failing that, the first
  server with no `from_filter` (or the first server at all). In the last three
  cases the mail goes as the default sender, the author's name (or the local
  part of the author's address) kept as the display name; with no default
  sender set the author stands. `html=0` leaves the html string out (the
  rest stays); `html=inner` returns the mailing's own `body_html` (local links
  made absolute, the unsubscribe link rewritten, not rendered per recipient)
  without the layout wrapper that the mail Odoo sends carries; the default
  `html=1` is the full rendering. Refused: `unknown-mailing`, `archived`
  (without `archived=1`), `unknown-contact` (an id, or an address no contact
  has), `not-a-list-mailing`, `no-recipients`, `email` with `contact` (usage).

**Deleting and archiving**

A sent mailing is the record of what went out and is kept.

- `mailing.delete` (exactly one of `mailing`, `contact`, `email`, `list`;
  two together are refused by name; `force` with `list`): 
  - `mailing`: a mailing in `draft` (which includes one `mailing.cancel`
    took back from the queue) is unlinked: bucket `delete`, one change with
    a before-image. A mailing that is `in_queue`, `sending` or `done` is
    held as `sent-kept`: a sent mailing is kept as the record of what went
    out, archive it with `mailing.archive`; the hold names its traces and
    the contacts they point at, because Odoo deletes a mailing's traces
    with it (ondelete cascade, proved on demo16). A revert recreates a
    deleted draft from the before-image (subject, body, sender, reply-to,
    schedule, lists); the recreated mailing is a new record with a new id.
  - `contact` (ids) and `email` (addresses, matched on the normalised
    address, so every contact with it): one change per contact in bucket
    `delete`. The contact's subscriptions go with it and the lists stay;
    mailing traces that point at it keep their email and lose the contact,
    and the change's effects say so per mailing. Holds: `unknown-contact`,
    `unknown-email` (also for text that is not an address).
  - `list` (names or ids, archived lists too): one change per list in bucket
    `delete`; its subscription rows go and the contacts stay. A list a
    mailing still names (archived mailings included) is held `in-use`,
    naming the mailings, unless `force=1`, when the effects say each
    mailing will lose the list. Holds: `unknown-list`, `ambiguous-list` (a
    name shared by lists; give the id).
  - A contact or list delete is a `custom` change, because the runner holds
    a plain `unlink` as irreversible. Each carries what a revert needs: a
    contact its name, address, company, tags and memberships (the lists it
    was on, with `opt_out`), a list its name, `active` and its subscription
    rows (contact and `opt_out`). A revert recreates the record with a new
    id and its memberships. It does not re-attach the traces that pointed at
    the old contact, give a mailing back a list it lost under `force`, or
    keep the date of an opt-out (Odoo stamps the revert's).
- `mailing.archive` (`mailing`, `active` 0): `active` false on the mailing,
  a plain write with a before-image (bucket `archive`); `active=1` restores
  it (bucket `restore`); a mailing already as asked is `unchanged`. An
  archived mailing keeps its traces and counters and drops out of the
  default lists and of Odoo's queue (the plan says so for a queued one);
  `mailing.status` and `mailing.preview` take `archived=1` to include it.

**As a mailing operator.** The pack works for a user whose only group is
mass-mailing: none of an administrator's, an accountant's or an access-rights
administrator's rights. Three rules make it so.

- Every read names its fields. A `search_read` or `read` that passes no
  field list lets Odoo choose them, which asks for every stored and computed
  field of the model, so a module installed beside `mass_mailing` can add one
  whose compute this user may not run (`mass_mailing_sale` adds
  `sale_invoiced_amount`, over `account.move`). The reads of the pack ask for
  the fields the profile maps and the operation reports, nothing else, and so
  does every other read of the operation layer and the tools:
  `t/51-reads-name-fields.t` fails for any model call without a field list, and
  the mailing fixture's fake refuses one (`require_fields`) while `t/42` and
  `t/46` run every operation. On demo16 (2026-10-16, a user with the
  mass-mailing group, `mass_mailing_sale` and `mass_mailing_crm` installed)
  the unnamed read answered: those computes run as sudo in that build
  (MAPPER-SPEC section 9).
- What a mailing operator may not read and the operation can do without
  degrades to a null and a note, never a fault. `mailing.status`: `queue_due`
  (the cron records, through `ir.model.data` and `ir.cron`) is null with a
  `queue_due_note` (at the top of the report and on each queued row) reading
  `queue_due not readable by this user (ir.model.data needs
  Administration/Access Rights); the counters are Odoo's own`; the `queue=1`
  list (the `mail.mail` rows) is null with a `queue_note` in the same form,
  naming `mail.mail`. The model and the groups in a note are the ones Odoo's
  refusal text names. `mailing.preview`:
  `sent_from` is the From as written and `from_note` says the outgoing servers
  and the sender parameters are not readable (`ir.mail_server` or
  `ir.config_parameter`); `tracking` keeps the
  trace's `mail_id` and its note says whether the mail still exists is
  unchecked (`mail.mail`). `mailing.send`: the plan's note leaves out the next
  cron call and says so. A fault that is not an access refusal is never turned
  into a null. `oom-mailshot test`, `send`, `watch`, `status` and `open-check`
  therefore work for such a user. `mailing.process`, which pushes the cron
  and the mail queue, is an administrator's operation and still refuses with
  Odoo's own text. `core.doctor` has a `probe.rights:<model>` line for `ir.model.data`,
  `ir.cron`, `ir.mail_server` and `ir.config_parameter`: `ok` when readable,
  `info` with Odoo's refusal text when not.
- A field this user may not compute is named, not a fault. `total` is
  computed by searching the mailing's target model with its `mailing_domain`,
  so a mailing on partners whose domain filters on invoices
  (`[('invoice_ids.state', '=', 'posted')]`) makes Odoo check access to
  `account.move`, and a user with none is refused the read of every row it
  is among. When a multi-field read of `mailing.status`, `mailing.lists`,
  `mailing.contacts` or the `mailing.send` plan is refused with Odoo's access
  text (`Odoo::Ops::Mailing::Common::search_read_named`), OOM reads the same
  ids one computed field at a time, once, to find which fields are refused,
  then reads the rows without them. A refused field is null on every row. The
  row carries `unreadable`, `{ recipients =>
  "recipients not readable by this user: its compute reads account.move
  (needs Purchase/User or Accounting/Billing or ...)" }`, and the report
  `unreadable_fields`. In `mailing.status` a refused `total` makes
  `recipients` null with that note and `recipients_now`, counted from the
  subscriptions, is still given; a refused counter is null with the note,
  never 0. A reader who needs the rows that do read asks for `mailing=<id>`.
  A refused `id`, `subject` or `state` (or a refusal no computed field
  explains) is the fault, with the fix line below. The helper makes at most
  one read per computed field asked, once per call.
- The audit names the fields. Every `read` and `search_read` line carries
  `fields`, the list asked (null when it named none); the line of a refused
  read the tolerant helper looked into also carries `refused_fields`. The
  retry reads are written as usual. An access fault (`fault_category:
  access`) never has `fix: null`: `Odoo::Error` words it for every pack, as
  `this user may not read account.move (needs Accounting/Billing or Sales/User:
  Own Documents Only); the call was mailing.mailing.search_read fields
  subject,state,total,...; ask the administrator for the group, or narrow the
  call to records and fields that do not reach it`.
- `mailing.send` with `now=1` as a mailing operator. The push of the mails
  `action_send_mail` left outgoing reads `mail.mail`, which only
  Administration/Settings opens. A refused push or read is dropped: the
  change is applied, not verified, and what it returns carries `note` (`the
  push of the mails left outgoing not readable by this user (mail.mail needs
  Administration/Settings); the mailing was sent; queued mails are sent by
  Odoo's cron`). The change fails when Odoo refuses the send itself
  (`action_send_mail`, or `action_put_in_queue` without `now`), and any
  other fault of the push is the change's. `oom-mailshot send` prints the
  note under its `applied` line. The `oom-ops apply` print shows it in
  `custom:`.
- `mailing.subscribe`, a tags column for a user who may not create tags.
  When a row names a tag that does not exist, the plan asks Odoo once
  (`check_access_rights('create', raise_exception=False)` on
  `res.partner.category`, read scope `tag`). If this user may not, the row
  is held `tag-not-allowed` with `<address> names the tag 'x', which does
  not exist: this user may not create partner tags (Odoo's access check says
  no): make the tag with a config that may, or leave the tags column empty`;
  the held row makes no contact. A row whose tags all exist is planned as
  usual (existing tags are linked), and no `tag-create` is planned. A server
  that cannot be asked is not taken for a refusal.
- `mailing.delete` with `list`: a list a mailing still names is held
  `in-use`, naming the mailings; `force=1` deletes it, and Odoo's
  many2many row `mail_mass_mailing_list_rel` cascades (source 16.0), so the
  mailing keeps its subject, body and traces and loses the list.
- **A done mailing with mail to go.** Odoo sets a mailing `done` once every
  recipient has a trace. A trace is `outgoing` until its mail is sent, so a
  `done` mailing can have mail still to go. Odoo 16 ends a mass-mailing queue
  run when the mail server drops the SMTP session: `mail.mail._send` re-raises
  `smtplib.SMTPServerDisconnected` (and `psycopg2.Error`), the mails the run
  had not reached stay `outgoing`, and they go only at the next run of the
  mail queue cron (`mailing.process` runs it now). Evidence: read from the
  16.0 source (`mail/models/mail_mail.py`); reported on 2026-10-19
  from a production instance (Odoo 16.0, a mail server that allowed
  about 500 mails an hour: three runs ended that way, and a `done` mailing of
  3,428 contacts had 228 traces `outgoing`, 36 in `error` and 12 mails in
  `exception`); not reproduced on the cluster, where the disconnect was not
  provoked. `mailing.status` reports it (`still_to_go`, above) and
  `oom-mailshot watch --until done` waits for no trace to be `outgoing`, then
  says why it stopped if the time ends first. The read itself was proved live
  on demo16 on 2026-10-19 (`t/139-mail37-live.t`), with traces set
  `outgoing` and `error` and a mail made `exception` on a done mailing.
- A mailing to one region of its lists (16.0). `mailing_domain` is stored and
  writable; Odoo's default after a create is `[('list_ids', 'in', [ids])]`
  with no blacklist term (that term is added only when the model named by
  `mailing_model_name` has `is_blacklisted`, and for a list mailing that is
  `mailing.list`); writing `contact_list_ids` recomputes it, even to the same
  lists, and a domain given in the same create or write is kept; `total` and
  the send follow the stored domain. An unsubscribe link of a part opts the
  address out of every list the mailing names, whatever the domain. Proved
  live on demo16, 2026-10-19 (`t/139-mail37-live.t`). On 18 the same code
  reads the same from the 18.0 source and was proved live on demo18,
  2026-10-20 (`t/139-mail37-live.t`).
- `mailing.preview`'s derived text decodes HTML entities as Odoo's does, in
  the parser (named, decimal and hex): `&middot;` is `·`, and a `&nbsp;` stays
  a no-break space (U+00A0), as in the text Odoo sends.

**`--json` and `--set`.** Every `--json` output of `oom-ops` and the tools is
one strict JSON document in UTF-8 (the JSON encoder in use, with `utf8`; control characters
escaped, `html` strings included), never a `Wide character` warning or a lone
Latin-1 byte. One `--set` takes one `key=value`; give several parameters as
several options. A second pair after one `--set` (`--set subject=... lists=...`)
is refused `one --set takes one key=value; give --set lists=... as its own
option` (usage, exit 2) before anything runs, for `run` and `skeleton`; a value
may hold an equals sign.

**Text on the command line.** `oom-ops`, `oom-mailshot` and `oom-accounts` read
their arguments as UTF-8 text, decoded once before anything else
(`Odoo::Ops::Utf8`), and write standard output and error as UTF-8: a title with
an accent, a dash or an emoji given with `--set` is stored as typed (it was
stored double-encoded, with a `Wide character` warning, and a JSON file was
right). An argument that is not valid UTF-8 is a usage error (exit 2) naming its
position. Proved offline in `t/163-fields43.t` through `oom-ops` into the fake,
and live on 16 and 18 in `t/164-fields43-live.t`.

Live: `t/85` and `t/83` each make a user with only the mass-mailing group
through `core.user` under the stamp, a password credential config copy at
`$ODOO_OOM_LIVE_MAILOP_CONF` (`live-proof.sh` sets it to the main checkout's
`tmp/ops-mailop<series>.conf`; never committed, removed with the user) and run
the reads and the tool as that user (`t/lib/Odoo/Test/MailOperator.pm`).

Offline: `t/42-mailing.t` on `t/lib/Odoo/Test/MailingFixture.pm` (a fake
mass_mailing that keeps the facts above); the regional parts, the contacts'
country, the partition and a done mailing's mail to go in `t/137-mail37.t`
and, through the tool, `t/138-mail37-tool.t` (live: `t/139-mail37-live.t`,
same gates; mail-41: slices of a part in `t/157-mail41.t`, live `t/158-mail41-live.t`
on 16 and 18, the slices queued for a day months ahead and cancelled, one
sent to the catcher; mail-38: the chunked send in `t/141-mail38-chunk.t` and
`oom-mailshot drip` in `t/142-mail38-drip.t` on both fakes, the pack's own tests
run again against the 18 shapes by `t/140-mail38.t` (the fixture takes
`series => 18`, and `OOM_MAILING_FAKE_SERIES=18` makes `t/42`, `t/46`, `t/137`
and `t/138` use it), live `t/143-mail38-live.t` on 16 and 18). Live: `t/85-mailing-live.t`,
gated by `ODOO_OOM_OPS_CONF` and `ODOO_OOM_LIVE_MAILING=1`, with the mail
catcher at `ODOO_OOM_MAILCATCHER` (default `http://127.0.0.1:8025`). The
workflow on top of these operations is `oom-mailshot` (see "Tools"): offline
`t/46-mailshot-tool.t`, live `t/83-mailshot-tool-live.t` (same gates).

## Discuss (`discuss.*`)

Odoo's channels and their messages, worked as the login the config runs as:
`discuss.channels` lists the channels it belongs to, `discuss.messages` reads one
channel, `discuss.post` posts or replies, `discuss.seen` marks a channel read,
`discuss.delete` deletes a message. Messages on a record's chatter (a lead's
notes) belong to `core.read` and `core.action`; the pack works on channels only.
The pack serves Odoo 16, 18 and 19, each with a profile (`profiles/discuss/16.yaml`,
`18.yaml`, `19.yaml`): 16 calls the models `mail.channel` and `mail.channel.member`,
18 and 19 call them `discuss.channel` and `discuss.channel.member`, and the profile
also names the two web routes and how the series takes a post's HTML and a
message's new content. The five operations run unchanged on all three. 17 is not
probed: each operation refuses it `refused/series`, naming the series the pack
serves.

A message is posted by the login the config signs in as. With a per-person
session or key (a config with `credential = password`, or a session carried by
the caller) it is that person. A write is a plan like any other, approved and
applied once; a caller that wants chat speed sets `approval = none` on its config.

`discuss.channels` prints one row per channel: `id`, `name`, `type` (`channel`,
`chat`, `group`), `members`, `unread` (Odoo's own counter for the login),
`last_message` and `seen` (the last message the login has read). `type=` keeps one type.

`discuss.messages --set channel=ID` prints the newest messages first (`limit`,
default 20; `since=MESSAGE_ID` keeps the later ones). Each row has `id`, `author`,
`author_id`, `date`, `body_text`, `body_html`, `parent_id` (the message replied to),
`attachments` (names), `type` and `seen`. A public channel reads for a login that
is no member; nothing in it reads as seen. A message Odoo keeps for the system
(`user_notification`) is left out, as Odoo's client leaves it out.

`discuss.post --set channel=ID --set body=TEXT` posts through Odoo's own
`message_post` on the channel, as a `comment` with the `mail.mt_comment` subtype.
`body` is plain text (escaped, line breaks kept); `html=1` sends it as HTML. On
18 and 19 Odoo escapes a text body unless the call says it is HTML, so the pack
sends `body_is_html` (the profile's `post_html_flag`) with the HTML it made; Odoo
logs a warning for that on the server, and its own client sends the same HTML
through a web route instead. 19 answers the post as a list holding the new id;
the pack reads the id from it. On 19, a mention of a partner who has no access to
the channel (any partner who is no member of a chat or a group, or outside the
group of a restricted channel) is dropped by Odoo; the read-back then does not
find the mention and the post is not verified.
`reply_to` is a message id in the same channel: Odoo drops a parent from another
channel and posts without it, so that reply is held `reply-elsewhere`.
`mentions` lists partner ids and logins; each becomes a recipient, and Odoo
notifies it the way the user's settings say (by email for most). `attachments`
lists files, put on the channel as `core.attach` puts a file on a record: the plan
holds the path, size and SHA-1, never the bytes; apply refuses a file that changed
(`changed-since-plan`); `max_bytes` holds a larger one (`too-large`). The plan line
names the channel, the reply target, the mentions, the files and the text. Apply
reads the message back (channel, parent, recipients, attachments) and names it
(`made: mail.message 11744 (general, comment)`). A post that Odoo refuses removes
the attachments made for it.

`discuss.seen --set channel=ID [--set message=ID]` marks the channel read up to a
message (default: the newest). Odoo keeps this on the member's row
(`seen_message_id`; `fetched_message_id` and the unread counter follow). Its
client uses a web route because the method behind it is private
(`/mail/channel/set_last_seen_message` on 16, `/discuss/channel/mark_as_read` on 18
and 19), so the plan holds a `route` change (see Packs) and apply runs that route over a
web session as the login: the member's seen message is its precondition, read again at apply (another
client of the login that marked the channel read since is refused `stale`, and the route is not called), and
its verify, read back. The route moves the seen message forward only; a
message at or before the current one is planned `already-seen` and skipped, and a
revert is held `irreversible` with that reason. 16 answers 404 Not Found to a
login with no member row; 18 and 19 return without a word and change nothing, so
apply reads the row back, finds none, and says `this login has no membership row
there; Odoo answered and moved nothing` (the change is not verified). On 18 and 19
the route also moves the member's new-message marker, which is what Odoo's unread
counter counts from.

`discuss.delete --set message=ID` deletes a channel message the way Odoo's client
does: the web route `/mail/message/update_content` empties the body and deletes
the attachments, and the message record stays on the channel with its author and
date. 16 and 18 take the new content as `message_id`, `body` and
`attachment_ids`; 19 takes `message_id` and `update_data` holding `body` and
`attachment_ids` (the profile's `empty_shape`). On 18 and 19 the emptied body is
Odoo's edited marker (`<span class="o-mail-Message-edited"></span>`) with no text,
which the pack reads as empty, and 19 also clears the message's parent link. Apply
reads it back and says so: `body and attachments removed; the message record
stays`, with `; Odoo also cleared its parent (message N)` on 19 when the message
had one. Odoo's route answers 404 Not Found unless the
login wrote the message or holds Access Rights (an administrator), and refuses a
message that is not a `comment` in its words (`Only messages type comment can have
their content updated`); the plan names the author and the type and Odoo decides.
A plain `unlink` or `write` of a channel message over RPC is allowed to any internal
user who can reach the channel, which is why that path is not used. The
revert of a delete is held `irreversible` (the text and files are gone for good);
the revert of a post is a `discuss.delete` of the message it made, and its plan
says what Odoo leaves.

`discuss.delete` also empties a note on a record's chatter (a message whose `model` is a
record's model, not the channel's): the same route, so the record's history shows the note
removed. The plan names the record (`model`, id and the name Odoo keeps on the message), the
author, the subtype and the date, and says the delete has no revert. Odoo's rule by series
(`behaviours/mail.message/`): 16 empties a comment of subtype Note only (a comment people
are mailed is refused: `Only logged notes can have their content updated on model 'M'`);
17, 18 and 19 empty a comment of any subtype; none empties a message with tracking values or
one that is not a `comment`; on every series the route answers 404 unless the login wrote the
message or is an administrator. The plan holds what it can say beforehand: `not-author` when
the author is not the login and the login is no administrator (naming the author), and
`series` on 16 for a comment that is not a note (Odoo's words, the subtype named). The
read-back proves the body is empty (Odoo's edited marker alone on 18 and 19).

The revert of a `call` change whose method is `message_post` is the same `discuss.delete`: the
journal keeps what the call returned (the message id on 16 and 18, a list of one id on 19), and
`oom-ops revert` plans the delete of that message as the login that reverts, so a note the login
may not empty is held (`not-author`, `series`) in the revert's plan. A journal that holds no
message id (a `call` journalled by a version that did not keep a return value) is held
`irreversible`, saying the id was not recorded. The message record stays, emptied.

The two web routes need a web session as the login. A config with
`credential = password` (or a session the caller carries) has one. A config with
a key opens one from its login and the key, which works where the key is the
login's password (the local cluster); an API key is refused by Odoo's web login,
and the operation says so with a `fix:` line (`use a config with credential =
password`). The audit names the channel and the message ids and never a body: the
`action` line of a post carries the channel model (`mail.channel` on 16,
`discuss.channel` on 18 and 19), `ids [channel]` and the
message id in `answer`; the apply line `touched` lists the channel as `MODEL:ID`.

Live on 16 (demo16), 18 (demo18), 19 (demo19) and hr18, 2026-10-17:
`t/64-discuss-live.t`, gated by `ODOO_OOM_OPS_CONF` and `ODOO_OOM_LIVE_DISCUSS=1`,
with three stamped internal users (`ODOO_OOM_STAMP` names the stamp) and a stamped
channel; `live-proof.sh SERIES t/64-discuss-live.t` sets the gate (a key config and
a password config both run it). 17 is not probed. Offline: `t/64-discuss.t` (16)
and `t/64-discuss-series.t` (18, 19 and the 17 refusal) on
`t/lib/Odoo/Test/DiscussFixture.pm`.

### Channels, members, pins and leaving (`discuss.channel_create`, `discuss.members`, `discuss.pin`, `discuss.leave`)

Four verbs for a project chat, each a plan, applied through the runner and read back. They run as the login the config runs as and need
no web session (all four use public methods or plain rows). 17 is refused `refused/series` as it is for the rest of the pack.

`discuss.channel_create --set name=N [--set type=channel|group] [--set members=LOGIN,PARTNER-ID,...] [--set description=TEXT]` makes
the channel with a plain create and one link command (`[4, id, 0]`) per member; Odoo's create reads a set command (`[6, 0, ids]`) as a list inside a set
and faults `unhashable type: 'list'` (16.0 to 19.0 source; live on 16). Odoo makes a member row for every partner named and for the
creator whether named or not, and posts no message; the plan names them all, the creator first, and the apply names the rows Odoo
made. A chat is Odoo's own (between two people) and is refused by name. A channel of that name and type this login can read is
skipped `exists`; a member that matches no login or partner is held `unknown-member`. The revert unlinks the channel (Odoo lets
only an administrator unlink one; the member rows go with it).

`discuss.members --set channel=ID [--set add=LIST] [--set remove=LIST]`: one change per person, with `already-member` and
`not-a-member` skipped and the unknown channel or person held. An add is Odoo's public `add_members`; a remove is the member row's
unlink, because no public method takes someone else out of a channel (`action_unfollow` is the acting user leaving). Odoo's record
rule lets a login delete its own row and an administrator any, and refuses anyone else in its words on apply. What an add posts
differs by series: 16 and 18 post `joined the channel` (the acting user) or `invited NAME to the channel` on every channel type;
19 posts it on a group or a chat only and nothing on a channel. A remove posts nothing. The revert of an add is a remove and of a
remove an add; a notice Odoo posted stays, and the revert says so.

`discuss.pin --set channel=ID --set message=ID [--set pinned=0]` is Odoo's `set_message_pin` (17 to 19; 17 is not probed). It sets
`pinned_at`, posts `NAME pinned a message to this channel.` when pinning and nothing when unpinning, and returns without a word for
a message on another channel or in the state asked, so the plan holds the first (`message-elsewhere`) and skips the second
(`already-pinned`, `already-unpinned`). The revert is the opposite pin. Odoo 16 has no pinned message (no `pinned_at` field, no
method; its `channel_pin` pins the channel in one member's sidebar), so the operation is refused `series` there with that reason.

`discuss.leave --set channel=ID` is Odoo's `action_unfollow` for the acting user: the member row goes and the partner stops following.
Odoo posts `left the channel` as the leaver on 16 and 18 on every type and on 19 on a group or a chat only. A login that is no
member is skipped. There is no revert: the plan says so, and a revert holds the row `irreversible`; `discuss.members` with `add`
brings the person back. After a leave the login may not be able to read a group, so the notice is listed when it can be read and
the journal says when it could not.

The channel models have behaviour files (`behaviours/mail.channel/16.yaml`, `behaviours/discuss.channel/17.yaml`, `18.yaml`, `19.yaml`),
so `core.action` plans `add_members`, `action_unfollow`, `channel_pin`, `channel_rename`, `channel_change_description`,
`action_archive` and `action_unarchive` on a channel (and `set_message_pin` from 17), each with the records and notices it makes. A
create of a channel makes member rows: the file says so, and every plan of a create names them. Source facts (the filing of
2026-10-28): the creator becomes a member; any internal user can add themselves to a sub-channel (18 and later) and still cannot
read it; a mention in a sub-channel invites the person (`_message_post_after_hook`). `_create_sub_channel` is private; a plain
create with a `parent_channel_id` works.

Add to a channel: Odoo 16 refuses a partner who is not in the channel's group (a new channel defaults to Internal User; a create does not check) in its
words, `Channel "X" only accepts members of group "Internal User". Forbidden for: P`; 18 and 19 check nothing in `add_members`. The plan does not
predict it; Odoo decides on apply and the failure is in the result.

Live on 16, 18 and 19, 2026-11-04: `t/170-discuss44-live.t` (54, 61 and 61 checks), gated by `ODOO_OOM_OPS_CONF` and `ODOO_OOM_LIVE_DISCUSS=1`
(`live-proof.sh SERIES t/170-discuss44-live.t`), with a stamped open channel, a stamped group, one stamped internal user and two stamped partners, all
removed at the end. 17 is not probed. Offline: `t/169-discuss44.t` on `t/lib/Odoo/Test/DiscussFixture.pm`.

## Helpdesk (`helpdesk.*`)

The OCA `helpdesk_mgmt` tickets, with `helpdesk_mgmt_sla` and `helpdesk_mgmt_stage_validation`, on Odoo 16 and 18
(`profiles/helpdesk/16.yaml` and `18.yaml`; `core.check --set pack=helpdesk` validates one). Any other series is refused
`refused/not-applicable`, naming it, and a server without `helpdesk_mgmt` is refused the same way, naming the module. The pack
serves any caller: the library, `oom-ops` or `oomd`. It has two kinds of operation, for two kinds of person, each with their own
Odoo login.

**Operator operations** run as the login of the config, like the CRM ones: a support user's own login or key.

- `helpdesk.teams`, `helpdesk.stages`, `helpdesk.categories`, `helpdesk.tags` read the reference lists with what a caller chooses
  by: a team's members, a stage's closed flag, portal-close flag, email template and the fields it requires.
- `helpdesk.tickets` reads tickets, filtered and paged: team, stage, user, partner, category, tag, priority, open or closed, SLA
  expired or due before a date, text. `helpdesk.ticket` reads one in full: fields, SLA, the conversation (replies, notes, emails, authors,
  files named) and followers.
- `helpdesk.create` makes tickets (partner or sender, team, category, tags, priority, channel, user, description, files),
  `helpdesk.update` sets priority, category, tags, team, subject or description with the before-image, `helpdesk.assign` gives a user
  and/or team, `helpdesk.stage` moves tickets to a stage; each takes `rows` for many tickets in one plan. The revert of a ticket
  that `helpdesk.create` made closes it; it never deletes it ("Never deleting" below).
- `helpdesk.close` and `helpdesk.reopen` move to the first closed (open) stage the ticket's team may use, or the one named.
- `helpdesk.reply` is a message to the customer (mailed) and `helpdesk.note` an internal note (no mail), both with `files`.

**Customer operations** are for a customer who signs in with an Odoo portal login. The caller keeps no user database: the customer
is the person Odoo knows the request's own credential as (see "Acting for a person"). The reads run as the customer, so Odoo's
record rules decide what they see; the writes a portal login cannot make run through a helpdesk service login named in the config
(`act_as_conf`), scoped to the verified person.

- `helpdesk.my_tickets` (as the customer) reads the tickets Odoo gives the login, filtered and paged.
- `helpdesk.my_ticket` (acts for) reads one ticket and its public conversation as the customer; the service login reads only the
  names of the files whose ids the customer's own read of the messages returned.
- `helpdesk.raise` (acts for) makes a ticket for the person (never a parameter): team, category, subject, description, files; the
  customer follows it. The ticket is made in the team's first stage, so Odoo mails that stage's template to the customer, as the
  portal's form does. Its revert closes the ticket.
- `helpdesk.my_reply` (acts for) posts a public message on a ticket the customer can read, with files, authored by the
  customer's partner.
- `helpdesk.my_close` (acts for) closes a ticket of the customer's company to a stage with `close_from_portal` on.

### What a plan holds

A write is a plan like any other (approved where the config says, applied once, journalled, read back, revertible where Odoo
allows). `helpdesk.create` reads back the ticket Odoo made: its number, team, stage, user, partner and SLA fields. A message posted
is held `irreversible` by a revert, as `discuss.post` is. A record is named by an id or a name; a name that matches nothing or several
is held in its own bucket (`unknown-team`, `unknown-category`, `unknown-tag`, `unknown-user`, `unknown-partner`, `unknown-ticket`,
`unknown-stage`, `ambiguous-stage`), and a read that cannot find one is refused `unknown-record` (`unknown-tag` for a tag). A ticket
is an id or its number (`HT00012`). The operations with `rows` take `rows` (a flat object each) or the parameters of one ticket, never
both, and hold what cannot be done row by row.

- **A message to the customer.** The customer is not a follower of a ticket made through the API, so `helpdesk.reply` names the
  ticket's partner in `partner_ids` (`to_customer`, on by default); Odoo mails the followers too. A body is plain text, in a paragraph
  with its markup escaped, or HTML with `html`. 18 escapes a str body unless `body_is_html` is sent; the profile says so.
- **The stage rule.** With `helpdesk_mgmt_stage_validation` a stage can require fields. Odoo refuses to put a ticket in it while
  they are empty, in the words `Ticket <title> can't be moved to the stage <stage> until the following fields are set: <labels>.`
  The plan reads the stage's fields and the ticket's values and holds the row `missing-fields` with those words (the labels are
  the field labels Odoo gives), so the caller sets the fields (`helpdesk.update`) and plans again. One write that sets the fields and
  the stage together passes in Odoo; here they are two operations. Closing is the stage write: there is no close method, and a stage
  with an email template makes Odoo mail the ticket's partner, which the plan line says. A reopen leaves `closed_date` as it was.
- **Assigning.** Odoo accepts any user as a ticket's user, a member of the team or not; its form offers only members, so
  `helpdesk.assign` and `helpdesk.create` hold a user outside the team (`not-a-member`), naming the team and its members. The
  assignment mail is off unless `notify`. A change of team has the series' effects, which the plan carries: on 16 the ticket goes
  back to the new team's first stage and keeps its user, on 18 it keeps its stage and loses a user who is not in the new team.
- **SLA.** On 16 the ticket's `sla_deadline` and `sla_expired` are written only by the module's cron (`helpdesk.sla.check_sla`,
  every 5 minutes; an administrator can call it through `core.action`), so a ticket made after the rule has no deadline until it
  runs. On 18 the ticket has a row per rule (`helpdesk.ticket.sla`: state, deadline, hours, consumed time), made when the ticket is
  made; a rule made later reaches a ticket through `refresh_sla`. `helpdesk.ticket` reports the deadline and, on 18, the rows;
  `helpdesk.tickets` filters on `sla_expired` and `sla_due_before`.
- **Raising.** `helpdesk.raise` makes the ticket the way the module's portal form does: the customer's partner, name and address,
  the channel Web, the customer's company, the customer a follower, and on 18 `user_id` false (18 gives a new ticket to its creator
  otherwise). A portal login reads only the teams with `show_in_portal`; the category list has no rule on 16 or 18.
- **The acknowledgement.** The module's portal form sends `stage_id` in the create (the first stage the team may use), so that Odoo
  tracks the stage on creation and mails the stage's `mail_template_id` to the ticket's partner. `helpdesk.raise` sends the same
  stage on 16 and 18, read as Odoo's `_get_applicable_stages` gives it (the stages with no team or the team, whose company is none
  or the team's company, in sequence order), and the plan line names the template or says the stage has none. The stock first
  stage (New) has no template, so a raised ticket mails nothing until a stage first in the team's order carries one; a team's own
  stage with a template and the lowest sequence is the way. When a team has no stage open to it, or no team is given (16 takes the
  category's default team; 18 has none), no stage is sent and Odoo's own default applies. `helpdesk.create` sends the same first
  stage, by the same code, unless the caller names a `stage` (an id or a name; `unknown-stage` holds one that does not exist), so an
  operator's ticket gets the acknowledgement on 16 and 18 alike, and its plan line says which template Odoo mails.
  Odoo refuses a template mail that has no sender: the template's sender is the company's email, so an instance whose company has
  no email and which sets neither `mail.catchall.domain` nor `mail.default.from` leaves the mail in state `exception`.
- **Never deleting.** The service login holds "User: Team tickets", and Odoo does not let that group delete a ticket. A ticket
  that `helpdesk.create` or `helpdesk.raise` makes is a `custom` change of the operation (kind `ticket`), not a plain create, so the
  revert is the operation's own: it moves the ticket to the team's closed stage (the stage that names the team, else the first
  closed stage the team may use, in sequence order) and removes the files the run attached. The plan line says the ticket is closed,
  not deleted, and Odoo mails the closed stage's template to the ticket's partner when it has one. A ticket already in a closed
  stage is left as it is. The stage rule of `helpdesk_mgmt_stage_validation` applies to that move, and a stage that requires
  fields the ticket lacks is Odoo's refusal at apply, in its words. No helpdesk operation plans an `unlink` of a ticket.

### What Odoo gives a portal login

Read as the customer on both series (the helpdesk rows of `docs/MAPPER-SPEC.md` section 9 hold the evidence):

- **Visibility.** The module's rule "Portal Personal Tickets" gives a login the tickets whose partner is its company (the
  commercial partner) or one of the company's contacts, and the tickets whose followers include the company. Nothing crosses
  companies by the first clause. The second clause reads wider than "a follower sees the ticket": a ticket another company's customer
  follows is seen by every login of the follower's company. OOM adds no rule of its own to either. The change that gives exactly "the
  company's tickets and the tickets the login follows" is the rule domain `['|', ('partner_id', 'child_of',
  [user.commercial_partner_id.id]), ('message_partner_ids', 'in', [user.partner_id.id])]`, set on the rule record through Odoo's own
  models.
- **Writes.** A portal login cannot create or write a ticket, post a note, or read or create an attachment. On 16 its own
  `message_post` is refused (`Access Denied`: the portal mixin's notification calls a method an internal user only may); on 18 it
  posts a comment but cannot attach a file. So `helpdesk.my_reply` serves both series through the service login, with the customer's
  partner as the author, as Odoo's own portal chatter does through the superuser.
- **Reading.** A login reads the ticket's fields by name (a read naming all fields faults on `attachment_ids`), the public messages
  but not the notes, the ids of a message's attachments but not their records, and on 18 the field `notes` (Internal notes),
  `helpdesk.sla` and `helpdesk.ticket.sla`. `helpdesk.my_tickets` and `helpdesk.my_ticket` read none of these. The follower field
  `message_partner_ids` is not in a portal login's `fields_get`, so it is not in the profile.
- **Closing.** The portal page closes a ticket through `/ticket/close`, a session route that writes the stage as the superuser after
  checking only that the stage has `close_from_portal`; it does not check that the ticket is the caller's. `helpdesk.my_close` checks
  (`own` on the ticket's commercial partner: another company's ticket, a ticket the customer only follows, and a ticket that does not
  exist are refused `not-yours` alike).

### The service login

A login in the Helpdesk "User: Team tickets" group, a member of each team it serves, does everything the customer operations ask:
create and write tickets, post for a customer, attach files. That is the group the service login holds (not "User", which sees
all tickets): it cannot delete a ticket, and nothing in the pack asks it to. "Personal tickets" is not enough where a ticket's user
is not the login. Odoo caches a record rule's domain, which reads the user's
teams, so a member added to a team is not seen by that user's rules until a group of the user is written again (or the server restarts). Proved on 16 and 18 (2026-10-20, `t/130-helpdesk-live.t`): a member added to a team did not see its ticket, and saw it once the same group was added to the user again. The cache is per worker process: on a pool of several workers a worker that has not cached the user's rules computes them fresh and sees the membership at once (16 and 18, 2026-11-17), so whether the user sees it before the write depends on the worker that answers; after the write every worker does.

Live on 16 and 18 (2026-10-20): `t/130-helpdesk-live.t` (the operator operations) and `t/131-helpdesk-customer-live.t` (the customer
operations, two companies), gated by `ODOO_OOM_LIVE_HELPDESK=1`, `ODOO_OOM_OPS_CONF` and `ODOO_OOM_HD_DIR` (the directory of the
portal and service configs); `live-proof.sh SERIES t/130-helpdesk-live.t t/131-helpdesk-customer-live.t` sets the gates. Offline:
`t/132-helpdesk.t` on `t/lib/Odoo/Test/HelpdeskFixture.pm` (16 and 18, and the refusal of 17 and 19) and `t/143-helpdesk-2.t` (the first stage at raise; the revert closes a ticket and never deletes it).


## Acting for a person (`acts_for`)

Odoo's own shop reads as the customer and writes with elevated rights that its code scopes to the signed-in customer. OOM gives a pack the means to work the same way; the scoping is the pack's. An operation that acts for a person declares `sub acts_for ($class) { 1 }` (`oom-ops describe` shows `acts_for`). A read operation may declare it too.

- **The service credential.** Named in the config. `act_as_conf = /path/to/ops.conf` in an ops config names another ops config of the same Odoo url and database (anything else is a `config` error): its login and its credential are the service's, nothing else of that file is read. `act_as = LABEL` in an oomd config names one of its `credentials` (or `conn`). Without either the operation is `refused/no-service-credential` before any call to Odoo, naming both keys. `oom-ops doctor` reports `act_as`: the label or the config's name, whether it signs in and its login, never the credential. A login's rights are Odoo's: on 16 a Sales/User may create and write orders and unlink the lines of a draft one, and only a Sales/Administrator may delete an order. An operation that has to undo a made order for a Sales/User login cancels it instead (the shop pack does, "shop" under "Packs").
- **The person.** The request's own credential (a session or a key) is asked who it is: `uid`, `login`, `name`, `partner_id` and `commercial_partner_id`, as Odoo answers them (a session carries its own identity; the partner is then read through the person, so Odoo answers for the session at least once; `oomd` remembers the commercial partner it was told with the session's identity, for `cache_ttl_session` seconds, and asks again for another partner). A credential Odoo does not accept, a user with no partner, a user who cannot read their own partner, and a request that runs as the service login itself are `refused/no-person`, before anything else. No parameter names the person: `$self->person` has no other source, and a `partner_id`, `login` or `uid` parameter an operation takes is data.
- **What the operation sees.** `$self->person`; `$self->client`, the person's own, for reads Odoo's rules scope to them; `$self->service_client`, the service credential's, for writes and for reads the person may not make; and `Odoo::Ops::Pack->service_read($self, 'core.read', %params)`, a core read as the service credential. The operation's `read_scope` and `write_scope` bind both clients: a call outside them is refused by the guard whichever client made it. An operation that does not declare `acts_for` has none of these (`usage`), and a pack file that names `person`, `service_client`, `own` or `service_read` without declaring `acts_for` fails the pack lint.
- **Scoping.** `$self->own( model => 'sale.order', ids => \@ids, field => 'partner_id' )` reads the records through the service client and returns the ids when every record's `field` is the person's partner or their commercial partner (a business contact owns the company's orders). Otherwise it is `refused/not-yours`: `sale.order 101 is not yours`, naming the model and the ids that failed. A record that does not exist is refused in the same words, and neither the message nor the fix names another customer. A pack calls it before any write to a record the person names; OOM cannot know which records a pack's operation means to touch, so the call is the pack's. The operation declares `read` of the model. `fields => [...]` reads more fields in the same call and keeps the rows in `$self->{own_rows}{MODEL}{ID}` when every record is the person's, so a pack that needs the rows does not read them again; a refusal keeps nothing.
- **The plan and the runner.** A plan made by such an operation records `acts_for` (the person's `uid`, `login`, `name`, `partner_id`, `commercial_partner_id` and the service login `via`) in its seal, and says so in a note. Apply, revert and resume of such a run use the service credential, and are `refused/not-yours` ("made for another person", naming nobody) unless the person who asks is the person who planned: a person's plan is theirs. The journal's header records whom the run was for, so `oom-ops revert` and `resume` follow the same rule and a revert plan is for the same person. A plan is also bound to its config's instance (url, db and login), so with a config for each person that refusal comes first; with one config and a credential for each person (oomd's labels and sessions) the person is the wall. The seal is a digest, as for every plan: it is no defence against someone who can write the runs directory.
- **The audit.** Every line of such a run has `login` and `uid` of the person, `via` and `acts_for`, and a transaction-level call line says `client` (see "Audit"). The service credential is in no line, plan, journal, report or error, and no parameter or file holds it: it is a key file or password file as any credential is.
- **What it does not do.** It does not decide what a shop may do for a customer, scope a pack's calls for it, or work around Odoo's rights for the service login. The data cache keeps the service login's files apart from the person's; a pack that caches a service read keys it by what it asks, so it never answers one person with another's rows.

Probed live on 16 (shop16, 2026-10-19, `t/112-core36-live.t`): the consumer's draft quotation made by the service login (`create_uid`) for her own partner, the business customer's order refused as `not-yours` for the consumer and written by the business contact (commercial partner), a plan applied and a run reverted only by its own person, the audit naming the person and the service login, no password in any file. Offline: `t/110-acting.t` (a key in memory, a session label through the daemon's `act_as`), `t/111-core36.t`. 17, 18 and 19 are not probed for it (the shop is 16).

### Acting for no person (`service_only`)

A payment the provider confirmed arrives with no customer signed in. An operation that declares `sub service_only ($class) { 1 }` (and never `acts_for`) runs as the service credential alone, for no person (`oom-ops describe` shows `service_only`). It is a separate operation from any person-bound one, so the audit and the operator always see that a write was made with no person; one call is never both.

- **The service credential.** The same as for a person: `act_as_conf` (in-process) or `act_as` (`oomd`). Without one the operation is `refused/no-service-credential` before any call to Odoo. Nothing else enables it: it is available wherever a service credential is configured. The request's own credential, a person's session included, is accepted and not used; no person is asked for or verified.
- **What the operation sees.** `$self->service_client`, the service credential's; `$self->person` and `$self->own` do not exist for it. Its `read_scope` and `write_scope` bind that client. `service_reason` is the word the audit gives for needing no person.
- **The audit.** Every line of such a run has the service login as `login` and `via` (and the service login's `uid`), `person: none` and `reason` (`provider-confirmed` for `pay.settle`), and no `acts_for`; a transaction-level call line says `client: service`. The plan records `acts_for` as `{ person: none, reason, login, uid, via }` in its seal. Apply, revert and resume of it use the service credential and ask for no person: whoever holds the plan applies it, as for any plan whose approval the config allows.
- **Which operations may.** An operation that declares `service_only` runs only when it is allowed: `pay.settle` always (unless `pay_settle = off`), and any other only when the config's `service_only_allow` (a comma list of operation names) names it. Otherwise it is `refused/not-permitted`, at run and again at apply, revert and resume: a pack gains no write for no person by declaring `service_only`; the operator decides. The `service_only` operations shipped: `pay.settle` (`provider-confirmed`, allowed by default) and, in 0.63, `shop.abandoned` (`abandoned-basket`), `shop.guest_match` (`guest-email-confirmed`), `shop.confirm_paid` (`payment-handoff`) and `pay.link` (`staff-pay-link`), each allowed only when `service_only_allow` names it. The first three before 0.63 checked the calling login's `share` flag themselves and answered `refused/service-only`; that refusal and its helpers are gone, and a caller that ran them with a service login's own credential now needs `act_as` (or `act_as_conf`) and `service_only_allow`.
- **Turning it off.** `pay_settle = off` in the config refuses `pay.settle` (`refused/not-permitted`, naming the key) at plan and again at apply: for an instance that wants no person-less payment write. The default is `on`. An operation of a pack may refuse a plan its config does not allow at apply time by declaring a class method `apply_gate($ctx)`, which the runner calls before an apply.
- **The secret that binds the call.** `pay.settle` takes the order's customer access token as a parameter, proves it in constant time when it plans and keeps it in no plan, journal, audit line, note or answer. A caller sends it to `oomd` in the request; it is never put on a command line a shell history keeps.

## oomd

`oomd` is OOM kept resident: a host for the operations that exist, reached over a unix socket. It adds no behaviour. A request produces the report, the plan or the result `oom-ops` produces in its own process, through the same guard, plans, journals, audit and refusals (`Odoo::Ops::Service` answers both). What it saves is what a new process pays ("Speed"): loading OOM and the operations, the sign-in, the TLS connection and the field definitions are paid once, by a worker that stays.

- **Names.** `oomd --name NAME --config FILE [--foreground]`. A daemon has a name (letters, digits, dot, dash and underscore, at most 64) and the name keys everything it owns, all owner-only: the socket (`$XDG_RUNTIME_DIR/oomd/NAME.sock`, else `/tmp/oomd-UID/NAME.sock`, in a directory of mode 0700 that must be the user's own; or the config's `socket`), the pid file beside it, the log (`$XDG_STATE_HOME/oomd/NAME.log`) and the cache directory (`$XDG_CACHE_HOME/oomd/NAME`). Starting a name that is running is refused, naming the pid (`refused/exists`). A caller is configured with a daemon's name or its socket path; nothing scans for one. A socket may be anywhere (the config's `socket`, an absolute path in a directory that exists), and a site that keeps its own can name its daemon for the site. Each running daemon keeps a small owner-only record, `NAME.pid` (its pid, its socket and its name), in the runtime directory and removes it when it exits. `oomd status [--name NAME]` lists the user's running daemons from those records, with their health, so a daemon with a socket of its own is listed beside the rest; a record whose pid is gone is removed, not listed. `oomd --check --name NAME` (found through the record) or `oomd --check --socket PATH` asks one daemon's health and exits 0 or 1.
- **The boundary.** A socket is guarded by its file mode (0600) and its directory (0700, the user's own). Anyone running as the same Unix user can open it, and can equally read the key files the daemon reads, so a peer check or a per-socket token adds nothing between programs that share a user: several lazysite sites that run as one user (`www-data`) share one trust, whatever their sockets. Sites that must be kept apart run as different Unix users, each with its own daemons. Beyond the mode, the daemon reads the connecting process's uid (`SO_PEERCRED`, with core Perl's `Socket`, on Linux) and closes a connection from another uid than its own, writing a line to the log; that defends against a mistake in a mode or a directory, not against the same user. Where the platform gives no peer uid the file mode is the whole guard.
- **One instance, several daemons.** A daemon serves the one Odoo database its config names and refuses a request for another (`refused/instance`, naming both): by `instance` in the request, or `url` or `db` among its parameters. Any number of daemons may serve the same instance, each with its own name, config, Unix user, credentials and packs: one per lazysite site, one for an agent, one for a scheduled job. A daemon holds no lock and no state another needs, so two daemons on one instance behave as two in-process callers do, and Odoo's own rules and the stale-plan check (`refused/stale`) arbitrate between them.
- **The config.** An ops config (the same keys, including `pack_dirs`, `audit_*`, `cache_*` and `runs_dir`) with `workers` (default 4), `max_requests` (requests a worker serves before it is replaced, default 500), `shutdown_deadline` (seconds SIGTERM waits, default 30), `socket`, `log` (absolute paths) and `credentials`: `label:/path/to/key-file`, comma separated (`label=` is read the same), or `label:login:/path` for a key that is another login's. An unknown key is refused, and so is a key written inline: a credential is a path to a file that group and other cannot read, checked at start and again each time a request names it. The label `conn` without an entry is the config's own `api_key_file`. `warm`, `warm_models` and `warm_timeout` are described under "Warm workers" below.
- **A service credential.** `act_as = LABEL` in the daemon's config names one of its `credentials` (or `conn`) as the service credential of an operation that acts for a person ("Acting for a person"); the daemon builds it when a request first needs it, from the key file the label names, and a request that runs as that label is no person (`refused/no-person`). An `act_as` that names no label the daemon holds is refused when the daemon starts.
- **The protocol.** One JSON object per line in, one per line out. A request is `{"v":1, "op":"core.get", "phase":"run", "params":{...}, "credential":{"label":"conn"} or {"session":"ID"}, "actor":"...", "id":"..."}`; `idem` (on `run`, `apply` and `approve`) is the caller's key ("Repeat-safe requests"); `phase` is `run` (a read is answered, a write is planned), `check` (the same without a run folder), `apply` and `approve` (with `plan`: a run id or a path under `runs_dir`, and for apply `options`: `continue_on_error`, `batch`, `stop_after`, `only`; for approve `note`), `revert` and `resume` (with `journal`, a path under `runs_dir`, and `check`). `run-apply` is described below. `{"v":1, "verb":"health"}` answers the daemon's name, OOM version, pid, uptime, instance, workers (total, busy, idle and their pids), request counts (served, recycled, crashed), the generation, the namespaces, the packs and their versions, the credential labels and `phases` (the phases a request may name, `run-apply` among them); `{"v":1, "verb":"reload"}` is described under "Reloading". A response is `{"id", "ok":true, "result":{...}}` or `{"id", "ok":false, "error":{"kind","code","message","fix"}}`, the structures the library returns: `result.kind` is `plan` (with `plan`, `path`, `run_id`), `report`, `now`, `result`, `approved`, `nothing` or `needs-secrets` (an operation applied at once, `core.credential`, names the secrets it needs; the request is sent again with `secrets`). A plan or a journal outside `runs_dir` is refused (`refused/path`).
- **One request for an immediate write: `run-apply`** (`docs/specs/core-67.md`). A caller that approves its own plan at once (an `apply: immediate` binding of a site) sends one request instead of `run`, `approve` and `apply`: `{"v":1, "op":"shop.line", "phase":"run-apply", "params":{...}, "credential":{...}, "actor":"binding:basket", "note":"...", "options":{...}, "idem":"KEY", "id":"..."}`, the fields of a `run` with `note` (the approval's note), `options` (as `apply` takes them) and `idem`, which is required (`usage` without it). The daemon plans as `run` does, into a run folder (`plan.json`, `run.json`: the run is listed, shown and reverted as any other); approves as `approve` does (the same record in `run.json`, the request's `actor` resolved as `approve` resolves it, the note, the plan's fingerprint, the instance check); and applies as `apply` does (with `options`, `result.json`, the journal). The answer is `apply`'s (`kind: result`, `result`, `path`, `dir`, `idem`) with `run_id`, `fingerprint` (the plan's) and `approval` (`id`, `state`, `approval` with `at`, `by`, `note` and `fingerprint`, `expires`). A plan with nothing to do answers `kind: nothing` (`run_id`, `dir`, `fingerprint`, `idem`) and is not approved. A refusal while planning or approving is answered as `run` or `approve` answers it, and nothing is applied; a refusal at apply (a stale plan, say) leaves the run approved and unapplied, and a repeat of the key then answers its plan (`kind: plan`, `repeat: 1`, with the approval). A read, an operation applied at once, and a config without `runs_dir` or without `allow_writes = 1` are refused before anything is planned or written: `run-apply` grants nothing that `run`, `approve` and `apply` from the same caller would not. The key binds the whole request ("Repeat-safe requests"): a repeat, also one sent while the first is still running (it waits on the key), answers the first answer with `repeat: 1`; a key bound by a `run`, `approve` or `apply` is `refused/idem-phase`. The audit has one `command` line, `command: run-apply`, with the run id, the actor and the key, beside the run's own `plan`, `approve` and `apply` lines. A caller tells whether a daemon offers it from the health answer's `phases`, and keeps the three requests for a daemon whose health has no `phases` or does not list `run-apply`. `run`, `approve` and `apply` are unchanged, and a plan made earlier and approved later by a person still goes through `approve`.
- **Credentials.** A key is never sent: a request names a label of the config. A person's session id is used for that request only and kept nowhere (not in the log, the audit, a run folder or the cache). No data is held across logins: a worker keeps the open connection of a key label (and the web session of the label `conn` when the config's credential is `password`, opened once and opened again when Odoo ends it), and uid, version and field definitions come from the cache directory, which is keyed by login as "Speed" says. A worker also remembers, per login, the state of `ir.model.fields` it last read, for `cache_ttl_version` seconds (default 300) instead of reading it for each request: a module installed while the daemon runs is seen within that time, at once with `cache_ttl_version = 0` or after a SIGHUP. A person's request is answered with the cost of its queries and no more ("What a request costs", below). The actor of a request is the audit's actor for it.
- **What a request costs.** Through `oomd` the Odoo queries an operation makes are the round trips a request makes, as a person as much as as the connection login. Three things are kept in a worker, none on disk and none across logins:
  - *The state of `ir.model.fields`* is read through the daemon's own connection credential, once per `cache_ttl_version`, and every login's field definitions are checked against it. A person who may not read `ir.model.fields` keeps their definitions; they are kept under their own login. A config with `cache_stamp_conf` names the login to read it through instead; the daemon's credential is used when it names none. A daemon whose connection login may not read it either keeps nothing for a person.
  - *Who a session is* (uid, login, language, companies and, for an operation that acts for a person, the commercial partner Odoo gave for their partner; not Odoo's whole answer) is remembered for `cache_ttl_session` seconds (default 60; `0` asks Odoo each time), keyed by the SHA-256 of the session id, in the worker's memory only. A call Odoo refuses as a session fault (the session expired or was ended) forgets the entry, and the refusal is the request's answer as Odoo gave it; nothing is retried. A session ended at Odoo is seen at the next call that reaches Odoo, which is refused.
  - *One kept-alive connection* for the Odoo URL and TLS settings of the config, shared by every request the worker serves. It holds no cookie jar and no credential: the session id, a balancer's sticky cookie and `td_id` live in each request's own transport, so a request sends its own cookies and no other, and a request with no session sends none. A connection Odoo or the proxy closed is reopened once for a call that only reads (`search_read`, `read`, `search`, `search_count`, `fields_get`, `read_group`, `name_search`, `name_get`, `default_get`) and for who the session is; a write is sent once and its failure is the answer (the run's journal says whether it happened).
  Held against raw JSON-RPC, `t/70-latency-live.t` (a login that is not an administrator, a fixed read of four queries, 20 runs after 3 warm-ups, alternating with the same four calls on one kept-alive connection) fails when OOM makes more requests than the queries, or when the median is more than 40 ms (`ODOO_OOM_LATENCY_MARGIN_MS`) above raw; the figures are in `docs/TEST-RESULTS.md`. Offline: `t/70-perf-2.t`.
- **The log** holds the request id, the operation, the outcome and the milliseconds, one line each, and the daemon's start, reload and stop. A worker has no standard error. The audit is the config's, written by the worker that served the request, with one `command` line per request.
- **Warm workers (perf-61).** A worker forked cold would make its first request pay for everything a worker keeps: the sign-in of each credential it uses, the server version, the state of `ir.model.fields` (or the refusal to read it) and every `fields_get` the operation needs (measured on the BOOM Lab shop, Odoo 18, four workers: the first `shop.catalogue` on a worker 2.4 to 6.6 s against about 0.9 s warm). With `warm = 1` (the default) a worker now pays that itself, after its operations load and before it says `READY`: for `conn` and for the `act_as` credential it builds the connection the way a request with that credential does (the same code, the worker's own kept-alive connection) and asks for the uid, the version and the state of `ir.model.fields`, so the uid and version files of the cache directory and the worker's memory hold what a request reads; for each model of `warm_models` (a comma list, default none) it reads the `fields_get`, which the cache directory then holds for each of those logins. A session credential is a person's and is never warmed: there is none at start, so the first request of a session still reads its own identity and its own login's definitions (`warm_models` primes the connection's and the service credential's files, not a person's). Three keys: `warm` (`1` or `0`; `0` makes no call before `READY`), `warm_models` and `warm_timeout` (seconds the whole warm-up may take, 1 to 600, default 20); a bad value is refused naming the key. A warm-up never stops a worker: a failure (Odoo down, a key refused, the limit reached) is swallowed and the worker says `READY` as before, the first request meeting the real error in its own words, and no failure of the connection is kept as a refusal to read `ir.model.fields`. Nothing it does is logged or audited. A reload's new generation and a worker that replaces one retired by `max_requests` warm the same way, and a worker is handed no request until it has said `READY`, so a replacement still warming does not hold a request while another worker is free. The trade: the workers of a start (or of a reload) warm side by side, so a start takes up to `warm_timeout` seconds longer, not that much per worker, and the ready line is printed when the slowest worker is ready; the 30 seconds `oomd` allows the workers at a start and a reload include the warm-up, so a `warm_timeout` above about 25 can end a reload against a slow Odoo (set `warm = 0` or a lower limit). Measured times are in `docs/TEST-RESULTS.md` (perf-61). Offline `t/199-oomd-warm.t`; live `t/200-oomd-warm-live.t` (`ODOO_OOM_LIVE_SHOP_LATENCY=1`).
- **Workers.** The master process accepts the connections and hands each request line to an idle worker over a socketpair; it never runs an operation. A worker runs one request at a time and is replaced after `max_requests`. A worker that dies is replaced and the request it held is answered with a `transport` fault naming the daemon ("the request may or may not have been done": read what is true before asking again). A line is limited to 64 MiB.
- **Signals.** With `--foreground` for a supervisor, oomd prints one line on standard output when its socket accepts, `oomd NAME ready SOCKET`; without it, it detaches after that line and the parent exits 0. SIGTERM finishes the requests in hand (until `shutdown_deadline`, after which they are answered with a fault), removes the socket at once, waits for every worker it started to exit (the retired ones included; one still there after 3 seconds is killed) and exits 0. SIGHUP reloads the config and the packs as the `reload` verb does ("Reloading", below), keeping the socket. A pack whose version or files changed is loaded again, that pack alone, by the same worker, at its next look at its packs: a worker keeps one registry of operations and looks at its packs (every pack file stamped) at its first request and then at most once every `pack_check` seconds (a key of the daemon's config, 0 to 86400, default 60; `0` looks on every request, as before 0.64), so a pack changed on disk is served from its new code within `pack_check` seconds; a `reload` or SIGHUP takes effect at once (new workers). Between two looks a request builds no registry and reads no pack file (WORKLIST B4, `docs/specs/shop-64.md`; `t/202-oomd-registry.t`, measured in `docs/TEST-RESULTS.md`). The version of the OOM that is running is in the health answer, so a caller that sees another version installed can ask its supervisor for a restart.
- **The client.** `Odoo::Ops::Client::Daemon->new(name => N)` (or `socket => PATH`) gives `run`, `check`, `apply`, `approve`, `revert` and `resume` with the arguments and the answers of the same methods of `Odoo::Ops::Service`, a plan or a result as the objects `oom-ops` prints from, and refusals as `Odoo::Error` with the same `kind`, `code` and `fix`. Given `config` it runs the call in-process when the socket is absent or the health check fails (made at most every five seconds), and the answer says `via => 'in-process'` (`'daemon'` otherwise); a request that reached a daemon is never repeated in-process. Without `config`, or with `fallback => 0`, it never falls back: a call made while the socket is absent or nothing answers on it dies with an `Odoo::Error` of kind `transport` and code `daemon-down`, whose message names the daemon and its socket and whose `fix` says how to start it. That is the way to refuse rather than run slowly in-process (a test that must prove the daemon path, a page that would rather fail than take seconds). The client is light: `Odoo::Ops::Client::Daemon` loads JSON, `IO::Socket::UNIX`, `Odoo::Error` and three small modules (`Odoo::Ops::Daemon::Path`, `Odoo::Ops::Wire`, `Odoo::Ops::Calls`), and nothing of `Odoo::Ops::Service`, the registry, `Odoo::Client` or `Odoo::Ops::Context`; the in-process tree is `require`d only by a call that falls back. `oom-ops --daemon NAME run|check|apply|approve|revert|resume ...` (before the command) sends that command to the daemon and prints what the command prints in-process, byte for byte on both streams, with the exit status; the other commands run in the process. Of the one line a process prints once on standard error when its operation index lacks a name, a daemon's workers say nothing.
- **The installed version.** `Odoo::Ops::Version` is a module that holds `our $VERSION` and loads nothing else, and `/usr/share/odoo-oom/VERSION` (installed by `libodoo-oom-perl`) is one line with the same string. Either reads the installed version without loading OOM; the health verb's `version` is that string too, so a supervisor restarts a daemon whose reported version differs from the installed one.
- **Reloading.** A running daemon takes a changed config, a changed `namespaces` list and changed packs without a restart, and a request sent while it does so is answered.
  - *What is read.* On every reload the daemon reads its config again: `namespaces` (a comma list of operation namespaces, as `ODOO_OPS_NAMESPACES` gives them; the registry takes the config's, then the environment's), `pack_dirs`, `pack`, `workers`, `credentials` and the rest. The socket and the log keep their paths. The Perl library path is the one the daemon started with: a namespace is found on that `@INC`, so a module installed into a directory on it is found, and one in a new directory needs a daemon started with that directory in its `PERL5LIB`.
  - *The swap.* The master forks the new workers from the new config. Each builds its registry (every namespace, every pack) and reports that it can answer. Until all have, the old workers go on with the requests they hold and no request is handed to any worker: a request that arrives waits in the queue. When every new worker has answered, the new workers take every request not yet with a worker, the old workers finish the request in hand and exit, and the generation rises by one. A request is served by a worker of one generation from its first byte to its answer; one that arrives after the swap is never served by an old worker. A reload takes as long as the slowest new worker needs to load (milliseconds for packs already scanned; the first scan of a namespace loads its modules).
  - *A reload that fails.* A config that does not load, one that names another instance, a namespace with no module on `@INC` or whose modules do not load, a pack that is refused, or a new worker that does not answer within 30 seconds ends the reload: the new workers are stopped, the old workers go on, the generation stays, and the log (`reload refused: ...`) and the verb's answer say why. Requests that waited are then served by the old workers. A daemon started with a namespace that does not load does not start (`oomd: config: ...`, exit 2).
  - *The verb.* `{"v":1, "verb":"reload"}` does what SIGHUP does and answers when the new workers serve (or the reload is refused): `result` holds `reloaded`, `generation` (1 at start, rising by one on each successful reload), `namespaces` (those the registry reads beyond the shipped ones, the config's then the environment's), `packs` (name to `version` and `oom_min`) and `workers`. A refusal is `error` of kind `config` whose message names the cause and the generation that keeps serving. A reload asked for while another builds runs once the first ends, reading the config as it then is, and is answered with that one. The verb is held to the same peer-uid rule as every request. The health answer carries the same `generation`, `namespaces` and `packs`.
  - *The caller.* A program that adds an app writes the config, calls `reload` and has its answer only once the operations of the new namespace are served: `Odoo::Ops::Client::Daemon->new(name => N)->reload` returns the answer (an `Odoo::Error` for a refusal), and `oom-ops --daemon NAME reload [--json]` prints it. No restart is needed, and no call for the new operation reaches a daemon that does not have it.
- **systemd.** `/usr/lib/systemd/user/oomd@.service` is a template for a user unit: `ExecStart=/usr/bin/oomd --name %i --config %h/.config/oomd/%i.conf --foreground`, `Type=notify` (oomd sends `READY=1` to `NOTIFY_SOCKET` when its socket accepts and `STOPPING=1` when it begins to stop, with no module beyond Perl's own), reloading with SIGHUP. Two instances of the template are two daemons. The package does not enable one.
- **What it does not do.** It decides nothing for the caller and keeps no cache of Odoo's rules; one request is answered at a time by a worker, so a page that needs several calls at once sends several requests; it does not start itself.

Measured times for a read through oomd, cold and warm, are in `docs/TEST-RESULTS.md` (`scripts/perf-oomd.pl`). Offline: `t/72-oomd.t` (names, modes, the protocol, refusals, the log, workers, signals, pack reload, the client and its fallback, two daemons on one instance), `t/73-oomd-equivalence.t` (the same `oom-ops` commands in-process and through a daemon, compared byte for byte) and `t/75-oomd-sockets.t` (explicit sockets, records and `status`, the peer uid, the light client and its `%INC`, no fallback, the version, `unique_by`) and `t/150-oomd-reload.t` (the config's namespaces, the `reload` verb and SIGHUP, the generation, a reload that fails, a request that waits for the new workers, and requests sent without pause across twelve reloads: none fails and none sent after a reload answered reaches an old worker).

## Packs

A pack is a directory of operations for a kind of app or a customer, loaded at run time and released on its own, so base OOM stays generic: the mapper, the guard, plans, the runner, the journal, the audit and the primitives (`core.*`) are core's, and a pack composes them. `packs/README.md` (installed in `/usr/share/odoo-oom/packs/README.md` by the package `odoo-oom-packs`) states the format and the contract; this section is what a person running OOM needs.

- **Naming a pack.** `pack_dirs` in the ops config is a colon list of directories that hold pack directories (or `ODOO_OOM_PACK_DIRS`; the default is `/usr/share/odoo-oom/packs` when `odoo-oom-packs` is installed, and nothing else). `pack = a,b` limits which packs of those directories load; the default is all. A site that wants one pack points `pack_dirs` at a directory that holds just it.
- **The installed share root.** Behaviours, profiles and `matrix.yaml` are found in the source tree OOM was loaded from, then in `/usr/share/odoo-oom`. `ODOO_OOM_SHARE` names another share root, and an empty `ODOO_OOM_SHARE` names none, so a caller's tests read nothing installed on the host (as `ODOO_OOM_PACK_DIRS=/nonexistent` does for packs). `ODOO_OOM_BEHAVIOURS`, `ODOO_OOM_PROFILES` and `ODOO_OOM_MATRIX` still come first.
- **What a pack is.** `packs/<name>/` holds `pack.yaml` (`name`, `version`, `oom_min`, `namespace`, `series`, `summary`), `lib/Odoo/Pack/<Name>/*.pm` (its operations, named `<name>.<op>`), optionally `behaviours/` and `profiles/`, its tests in `t/` and its own `CHANGES`. `oom-ops list` shows its operations with `(pack <name> <version>)`, `oom-ops describe <op>` has `oom_pack` with the name and version, and `oom-ops matrix` has a row for each, graded `not-probed` on every series (the matrix file grades what OOM proved; a pack's own tests hold its evidence).
- **The name rule.** A pack's name, and each dotted segment of an operation's name, is lower case letters, digits and `_`, starting with a letter (`[a-z][a-z0-9_]*`), which is what a lazysite binding accepts. A pack named otherwise is refused with the rule and the fix (`pack crm-page: a pack name is lower case letters, digits and _, starting with a letter (rename it crm_page)`), and the lint names any operation of a pack that is not `<pack>.<segment>` in that form.
- **What is refused.** A pack is refused, by name, when its `pack.yaml` is wrong (the name is not the directory's, the version is not dotted numbers, the namespace is not `Odoo::Pack::<Name>`, `series` is not a list), when its `oom_min` is newer than the OOM running (`pack crm_page needs OOM 0.31, this is 0.30`), when one of its operations is not named `<pack>.<op>`, when two pack directories hold the same name (both are refused, naming both), and when its `behaviours/` or `profiles/` hold what core already has (`core lists hr.leave; a pack may not replace it`). The other packs and core load as usual. `oom-ops list` prints `pack refused: <reason>`, `oom-ops doctor` has a line `pack.<name>` for each pack (`ok` with its version, `oom_min`, series and operations; `warn` with the reason for a refused one, `fail` when the config's `pack` names it), and asking for an operation of a refused pack answers with its reason.
- **Behaviours and profiles.** A pack's `behaviours/` and `profiles/` are search roots after core's: a pack adds models and actions for models core does not list.
- **Loading.** The registry keeps its scan of a pack in `pack-index.json` in the cache directory (0600), checked on every start against the pack's version and its files' names, sizes and times, so a new version or a changed file is seen on the next start. A pack's `lib/` joins `@INC` and its module loads only when one of its operations is asked for. A replaced pack directory with a higher version is the whole of an update; core is untouched.
- **The contract.** A pack uses `Odoo::Ops::Operation`, the change kinds of `Odoo::Ops::Plan`, `Odoo::Error`, `Odoo::Util` (`const_eq`, a constant-time comparison for a secret a caller sent), the helpers of `Odoo::Ops` and `Odoo::Ops::Pack`: `read`, which runs a core read operation (`core.get`, `core.read`, `core.group`, `core.report`) on the operation's own context, `group` and `page` (the same read under the names a grouped and a paged read use), `wizard` and `action`, `reconcile`, `unreconcile`, `statement_undo` and `mail`, `needs`, `has_groups` and `may` (below); and, for an operation that declares `acts_for`, `person`, `service_client`, `own` and `Odoo::Ops::Pack->service_read`, which the lint allows only to a file that declares `acts_for` ("Acting for a person"). `t/66-packs.t` reads every `packs/*/lib/**.pm` and fails on any other `Odoo::` module and on a call into a core `_private` sub.
- **A wizard or an action in a pack's plan.** `Odoo::Ops::Pack->wizard($op, $plan, model => ..., for => ..., records => ..., values => {...}, method => ...)` and `Odoo::Ops::Pack->action($op, $plan, model => ..., record => ..., method => ...)` add to the pack's plan the changes `core.wizard` and `core.action` plan for those parameters (their own: `oom-ops describe core.wizard` and `core.action` list them) and answer how many rows they planned. A wizard is created and a method called on it; an action is a public method on records or on the model. The change is the core one, so the behaviour file's listing, the module check, the plan line (the state as read now), the apply's journal line, the read-back (state before and after, what Odoo made) and `revert` (by the behaviour file's `undo`, or held `irreversible`) are core's, unchanged. The pack's operation declares what the changes call: in `read_scope` the model acted on (`search_read`, `read`) and `ir.module.module` (`search_read`); in `write_scope` the wizard model (`create` and the method) or the model and the method, and any model the behaviour entry's `creates:` lists (`search_read`); the `buckets` the changes land in (`wizard`, `call`, `unknown-record`, or the one `bucket => NAME` names). A call outside what it declared is refused `scope` at plan time, naming each call. `t/124-pack-compose.t` cancels a leave through `hr.holidays.cancel.leave` and `action_cancel_leave` on a fake; `t/129-pack-compose-live.t` does it on hr18.
- **What a pack calls for groups, reconciliation and mail.** The pieces a bank reconciliation, a debtor follow-up and a counterparty statement are built on are core's, and a pack reaches each through `Odoo::Ops::Pack`: `Pack->group($op, model => ..., groupby => 'partner_id,date:month', fields => 'balance:sum', domain => [...])` is `core.group` (rows with `__count` and `__domain`, to drill in with the group's own domain); `Pack->page($op, model => ..., domain => ..., order => '... id', limit => N, offset => N, total => 1)` is `core.read` with `total` the whole domain's size (stop when `offset` plus `count` reaches it); `Pack->reconcile($op, $plan, lines => [...])`, `Pack->unreconcile(...)` and `Pack->statement_undo(...)` add to the pack's plan the change `account.reconcile`, `account.unreconcile` or `account.statement_undo` plans, and `Pack->mail($op, $plan, model => ..., records => [...], template => ..., reports => [...], partners => [...])` the change `core.mail` plans (each answers the rows it planned, for `input_count`; `bucket => NAME` puts the changes in the bucket named). The change is the core operation's own, so its holds, apply, read-back and revert are core's (`account.reconcile` reverts by removing the partials it made, `account.unreconcile` by reconciling again, `account.statement_undo` and `core.mail` never). `Pack->needs($name, %o)` answers what the pack operation declares to call it, `{ read => {model => [methods]}, write => {...} }` with physical model names, ready for `read_scope` and `write_scope`: `Pack->needs('account.reconcile')`, `Pack->needs('core.mail', model => 'account.move', report_model => 'res.partner')`, `Pack->needs('core.group', model => 'account.move.line')`, `Pack->needs('core.read', model => ..., total => 1)`. The holds each can plan go in the operation's `holds`. `t/156-acct40-pack.t` is a pack that does all of it, offline, and passes the lint.
- **A web route as a change.** Some of Odoo's own client works over a web route because the method behind it is private (Odoo refuses a private method over RPC) or its record rule refuses a plain write. `$plan->add( action => 'route', bucket => ..., key => ..., path => '/discuss/channel/mark_as_read', params => { ... }, precondition => { model, ids, fields => { field => value } }, verify => { model, ids, fields => { field => value } } )` is that call as a change of a plan: it is journalled (`path`, `params`), counted as a write, and has no inverse (a revert holds it `irreversible`, naming the path). The operation declares the paths it may call, `sub routes { [ '/discuss/channel/mark_as_read' ] }`; declaring one makes it a write operation with no `write_scope`, the plan is refused `scope` at plan time for a path it did not declare, and the guard refuses any other path at apply, before a byte leaves (the audit line is `route PATH`, never the parameters or the answer). The `precondition` is a read made at apply: each record's fields must hold those values (a `null` is an empty field; a many2one is its id), or the change fails refused `stale` with what changed, and the route is not called. The `verify` is read back after the route; the change counts as verified when it holds, and says `the read-back differs from the plan` when it does not. A change with no `verify` claims nothing was read back. The route needs a web session as the login (`credential = password`, or a login whose key is its password; the error names the fix). An optional `fault_note` is text that follows Odoo's own message when the route faults. `discuss.seen` is one: its precondition is the member's seen message and its verify the message it marks. `t/125-route-change.t` offline; `t/64-discuss-live.t` on 16, 18 and 19.
- **Taking a reset token.** `Odoo::Ops::Pack->take_reset($op, token => ..., password => ...)` reads Odoo's own `/web/reset_password` form for the token and submits it with the password (`Odoo::Ops::ResetForm` over the request's web session), then proves the password by signing in with it; it answers `{ok, login, verified}`. An expired, used or unknown token is `refused/token-invalid` (the message says only that the link is not valid or has expired), and a password Odoo's form refuses is `refused/password-refused` with Odoo's words; neither message holds the token or the password. It is for an `immediate` operation that receives the password as a secret (`secret_names`, `read_secrets`; `shop.password`).
- **State kept beside Odoo, and a secret from an apply.** A `custom` change's handler is called `apply_custom($class, $client, $change)`; one that has a `wants_ctx` class method returning true is called `apply_custom($class, $client, $change, $ctx)` with the run's context, so it can keep a per-person bound in `$ctx->cache` (`shop.signup`). A handler may return `secret => {...}` with its answer: the caller gets it in the custom entry's `returned`, and the runner keeps it out of the journal and of `result.json` (the entry lists the secret keys as `secret`), so a token made by an apply (`shop.guest_basket`'s `access_token`) reaches only the caller.
- **What the login may do.** `Odoo::Ops::Pack->may($op, $model, $operation)` answers 1 or 0 for `read`, `write`, `create` or `unlink` of the physical model `$model`, as Odoo's own access check answers for the login the operation runs as; nothing is guessed. The check is Odoo's public one, and differs by series: on 16 (and 17, from its source) `check_access_rights(operation, raise_exception=False)`, from 18 `has_access(operation)` on an empty recordset (it replaces it; 18 and 19 keep the old name as a deprecated alias, and it is not used there). It answers for the model's access list (the groups of the login); a record rule restricts which records and `may` does not say which. A model the server does not have is Odoo's own fault. The operation declares both names in `read_scope`, `{ 'hr.leave' => [ 'check_access_rights', 'has_access' ] }`. `Odoo::Ops::Pack->has_groups($op, @xmlids)` is `core.has_groups` as a library call, answering `{ groups => { XMLID => 1|0 } }` (declare `res.users` `has_group`). Proved on 16, 18 and 19 by `t/128-lab36-live.t`: the answers for an ordinary login (`base.group_user` only) are compared with what Odoo does when that login tries.
- **An operation not found in its pack.** An operation named for a loaded pack that the pack's folder does not hold is `usage`: `pack lab31 has no operation 'lab31.time_off_request': it looked in <pack>/lib/Odoo/Pack/Lab31/, which holds Hello.pm, and expected a module there (such as TimeOffRequest.pm) whose op_name is 'lab31.time_off_request'`, with a fix naming the folder. No other namespace is scanned for it. A name no loaded pack owns is looked for in every namespace once, and that is still said once on standard error.
- **Testing.** `./scripts/run-tests.sh --pack <name>` runs `packs/<name>/t/` with the fake Odoo of `t/lib`; the whole suite runs every pack's offline tests. A pack's live tests are gated like core's and run by `./scripts/live-proof.sh <series> packs/<name>/t/<file>`.
- **crm_page.** The CRM as a web page needs it, by id and plain `str`, `int` and `bool` parameters. Reads: `crm_page.leads` (the pipeline: `kind`, `stage` by name, `q`, `mine`, `limit`), `crm_page.stages` (the stages in order with the opportunities in each), `crm_page.lead` (one lead by `id`; none is `count` 0) and `crm_page.messages` (its notes and messages, newest first). Writes: `crm_page.stage` (`id`, `stage` by name; held `lead-gone` or `no-stage`), `crm_page.note` (`id`, `body`; an internal note created as a `mail.message` on the lead, as `crm.note` does, because the lead's `message_post` refuses a sender with no email address on 16 and 18 and escapes a string body on 19; `revert` removes it; held `empty` or `lead-gone`) and `crm_page.create` (`name`, `contact`, `company`, `email`, `phone`, `website`, `notes`, `source`, `kind`; an opportunity with a stated probability of 10, held `empty` when nothing names it). Its reads give html as text and an empty text, date or selection as the empty string, a many2one as its id and its label under `<field>_name` (`text`), and a monetary field with `digits` 16 and `places` 2 where Odoo states none. Its operations take no profile, so the invariants of the `crm` pack, which judge the writes of the `crm` pack's own operations, do not judge them (the plan of `crm_page.create` names none to check). Series 16, 18 and 19 are proved live by `packs/crm_page/t/20-crm_page-live.t` (`docs/TEST-RESULTS.md`).
- **shop.** The online shop as a web page needs it, on Odoo 16 and 18.0 (17 and 19 are `refused/not-applicable`): `shop.catalogue`, `shop.categories` (the website's category tree, with the product counts if asked), `shop.product`, `shop.availability`, `shop.basket`, `shop.addresses` (the customer's own addresses and the ones Odoo would choose for a new order), `shop.delivery_methods`, `shop.orders` and `shop.order` read; `shop.basket_from`, `shop.line`, `shop.address`, `shop.delivery`, `shop.confirm`, `shop.signup` and `shop.guest_basket` write, and `shop.password` takes a password at once (it is `immediate`, like `core.credential`; the password is a secret of the request and is in no plan, journal, note or report). A visitor with no account signs up with `shop.signup` (`name`, `email`, `return_url`): a portal customer made through Odoo's own portal wizard and Odoo's own mail; an address that has a portal account gets the same answer, Odoo's own invitation mail again (the portal wizard's `action_invite_again`) and no new account; one mail an address in 10 minutes, kept in the pack's cache directory, never in Odoo; `refused/return-url` for a host that is not the website's own (the config's base for a site with no domain). `shop.password` (`token`, and the `password` as a secret) takes the mailed token through Odoo's own reset form and proves it by signing in; an expired or used token is `refused/token-invalid` and says no more. `shop.guest_basket` makes a new partner and a priced quotation for each guest order and answers `order`, `name` and `access_token`, the token in the result's custom entry only. `shop.basket`, `shop.line`, `shop.delivery_methods`, `shop.delivery` and `shop.confirm` take an optional `access_token`: with it, for a request as the visitor login only, the order must carry the token (constant-time compare), else `refused/not-yours`; `shop.confirm` also takes `invite` (off by default) for Odoo's own invitation of a guest's address that has no account. It also takes `notify` (off by default): with the outcome `confirmed`, Odoo's own order confirmation mail goes to the order's partner, a guest or a customer, and the answer says `notified`; a short order sends nothing. `shop.signup` and `shop.guest_basket` make the partner with the website (so a mailed link is on the website's domain), and `shop.signup`'s answer carries `valid_hours`, the shorter of Odoo's two link validities (the series' defaults, 4 and 144, since the service login cannot read the settings). `pay.payable` and `pay.settle` take a guest's order by the same token. The mailed link opens Odoo's own sign-up or reset page, not the shop's `return_url`: that needs a mail-template or module change, which the pack does not make. The shop login holds Sales User, not Sales Administrator: nothing in the pack deletes an order (the revert of a basket the pack made cancels it). Every operation acts for a person ("Acting for a person"): the customer is the request's credential, a price is Odoo's own `onchange` of a new order for their partner, the bands read `free_qty` for the website's warehouse against `available_threshold` and the reorder rule maximum, and `shop.confirm` answers `confirmed` or, when a stocked line is not fully reserved, cancels the order and answers `short`. `shop.abandoned` (1.10.0, `docs/specs/shop-62.md`) cancels the website's draft and sent quotations untouched for `days` days (at least 1, default 30; `limit` default 200, at most 1000) that carry no payment (no `payment.transaction` pending, authorized or done, and no draft one that already holds a provider's reference): Odoo's own `action_cancel` for each, never a delete, an order that changed between the plan and the apply skipped with a note, and the revert is `action_draft`. The site's scheduler runs it; it acts for no person: it is `service_only` (reason `abandoned-basket`) and the config's `service_only_allow` must name it, else `refused/not-permitted`. `shop.guest_match` (`guest-email-confirmed`) moves a guest's order to the one existing customer holding the email address the site confirmed. 1.11.0 (`docs/specs/shop-63.md`): `shop.confirm_paid` (`service_only`, `payment-handoff`: the site's payment hand-off by order name and token, confirming a draft or sent order once, reading a confirmed one as it stands, flagging a short one with one activity and never cancelling), `shop.guest_basket` from an email or a phone alone and with the caller's own `access_token` (a repeat finds the same quotation; another order's token is `refused/token-in-use`), `shop.guest_address` (the guest's name and address on their own partner while the order is a draft, Odoo working the order out again), `shop.basket`'s `version` (the value `pay.payable` gives, from the shared `Odoo::Ops::OrderVersion`) and `shop.price_lines` (rows priced as `shop.basket_from` prices them, no order made, a variant not sold a row error). 1.12.0 (`docs/specs/shop-64.md`): `shop.catalogue` rows carry `free_qty` (the first variant's free stock in the website's warehouse, live, shown or not), and `shop.catalogue`, `shop.product` and `shop.categories` take `max_age`: with `data_cache = 1` the product, price and category data may come from the data cache ("Data cache"), the stock is always read live, a price is kept per login and pricelist only, and the answer says `cached`, `age`, `checked` and `parts`. Each operation's parameters, report fields, refusals and plan lines are in `packs/shop/README.md` (installed with the pack). What 18.0 does differently, and the few report fields that differ (a ribbon's `position`, and its `class` null on 18.0), are in that README. Proved live on shop16 and shop18 by `packs/shop/t/20-shop-live.t` and `packs/shop/t/30-shop-latency-live.t` (`docs/TEST-RESULTS.md`).
- **pay.** What a card payment taken outside Odoo needs from Odoo 18.0 (`packs/pay/README.md`, installed with the pack; any other series is `refused/not-applicable`): `pay.payable` (whether a quotation named with the portal token its customer holds, or the signed-in customer's basket, can be paid now: `payable`, the `refusal` when it cannot, the facts beside it, the amount, currency, partner name and the quotation's `version`; a wrong token is `refused/not-found`, the same answer as a missing order) `pay.link` (1.3.0, `docs/specs/shop-62.md`: the address of the site's pay page for an order, `https://<the website's domain><path>?order=<name>&access_token=<token>` URL-encoded, for an order payable as `pay.payable` decides it; an order with no token is given a random UUID when the plan is applied; the url and the token are in the caller's answer alone; a website with no domain is `refused/no-domain`; a service_only operation as `pay.settle` is, 1.4.0, which the config's `service_only_allow` must name, else `refused/not-permitted`) and `pay.choices` (the payment journals, their inbound method lines with each line's provider id, and the providers where the login may read them: a site selects its postings from these). Postings are the caller's configuration: OOM holds no journal, method line or account, defaults none, and a call that needs one without it is refused `usage`. `pay.record` (with `acts_for`, idempotent on the PaymentIntent) creates the transaction as a draft and writes it `done`; Odoo's own post-processing cron then posts the payment on the provider's journal (OOM never runs it), and the caller's postings are checked against the provider's, never applied or defaulted. The service login needs a read-only group on `payment.provider` that the operator makes (`packs/pay/README.md`); without it the call is `refused/not-permitted`.
- **credit.** Debtor follow-up as a simple review, on Odoo 16 and 18 (`packs/credit/README.md`, installed with the pack): `credit.aged` (the open receivable balance of each customer in age buckets by days past due as at a date, per currency, each bucket one `core.group` read; the credit limit and how far over it), `credit.followup` (the customers with overdue items for a minimum of days and amount, oldest, largest or by name, each with the overdue total, oldest due date, items, notes and promises logged, scheduled activities, unapplied credit and the last reminder or statement sent for the templates named, read from the chatter) and `credit.items` (one customer's open items with age, payments applied and the invoice PDF) read; `credit.remind` (a `mail.template` on `res.partner` sent through `core.mail`, the overdue invoices' PDFs attached or not), `credit.statement` (OCA `partner_statement`'s outstanding or activity statement rendered by Odoo with `core.report` options and attached to a template, or a PDF the caller supplies; refused `needs-partner-statement` without the module and without a file) and `credit.note` (a note, a call or a promise to pay with a date and an amount logged as an internal note, and an activity scheduled) write. `credit.remind` and `credit.statement` take many customers in `rows` or `items`, each with its own preview, and log a support line in the customer's chatter once the mail is sent, which `credit.followup` reads as the last contact. The pack lists and sends; who is chased, how and when is the caller's, and no dunning level is invented. It runs as the operator's own login. Proved live on demo16 and demo18 by `packs/credit/t/20-credit-live.t`, against figures worked out by hand (`docs/TEST-RESULTS.md`).
- **recon.** Bank reconciliation evidence and counterparty statements on Odoo 16 and 18 (any other series is `refused/series`): `recon.queue` (the unreconciled statement lines, with a count and total per journal), `recon.trace` (a line's liquidity, suspense and counterpart items, the partials and the documents matched, the write-offs and the model that made them, and a matching key that is the same on both series), `recon.evidence` (reconciled history grouped by a key the caller chooses, each group's counterpart signatures with their shares, the exceptions, the models involved and a draft reconciliation model), `recon.model_test` (a model replayed against history: lines selected, agreeing, disagreeing, missed; and the queue lines it selects with what it proposes), `recon.partner_items` and `recon.partner_compare` (a partner's items with what each is matched to, set against the partner's statement) read; `recon.model_save`, `recon.model_auto` (the plan carries the model's test counts and what applies models on the instance) and `recon.apply` (reconcile statement lines to journal items, a write-off or a model's counterpart; through OCA `account_reconcile_oca` on a 16 that has it, else by Odoo's own calls on the statement entry and `reconcile()`) write. OOM reports facts, groups, a draft and a replay; the thresholds, the accounts and whether a model validates by itself are the caller's. A read never reads OCA's `reconcile_data_info`, which can reconcile a line as a side effect. Each operation's parameters, answer fields with portable types, refusals and plan lines are in `packs/recon/README.md` (installed with the pack). Proved live on demo16 (with OCA 16.0.2.5.1) and demo18 by `packs/recon/t/20-recon-live.t` (`docs/TEST-RESULTS.md`).

## Series

Operations speak logical names; `profiles/<pack>/<series>.yaml` maps
them per Odoo series and is validated against the live `fields_get`.
A new series: add a profile, run `core.check --set pack=crm`, fix what
it names, and add probes to `docs/TEST-PLAN.md`. Behaviour that
differs beyond field names (sending) is dispatched per series and
refuses on a series nobody has probed.

## Adding a function pack

For a kind of app, or a customer's rules, a pack (see "Packs") is released on its own. A function pack of OOM itself is a namespace of `Odoo::Ops::Operation` subclasses (registered by
`Odoo::Ops::Registry`; name it in the config's `namespaces`, or add it to `ODOO_OPS_NAMESPACES`, if outside the
defaults), a profile under `profiles/<pack>/`, tests against
`t/lib/Odoo/Test/FakeOdoo.pm`. Declare `read_scope`/`write_scope`
honestly — the guard enforces them.
Name the module the pack needs with `module:` at the top of each profile file
(and `module:` on a model or field that comes from an optional module): a server
without it then refuses the pack's operations `not-applicable` and `doctor` says
so without a failure (see "What the installed modules decide").
