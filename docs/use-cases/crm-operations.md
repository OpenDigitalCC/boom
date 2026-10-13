---
title: "CRM operations from the command line"
subtitle: "Leads from a web-form source, activities with a brief, follow-up mail - the crm pack in use"
brand: plain
---

# Purpose

The crm pack grew out of running a live Odoo 16 CRM by hand from `oom-ops`: leads arriving from a website's forms, assignment and tagging, activities for the salespeople, one-to-one follow-up mail. Each operation plans, a person reviews, the plan is applied once and journalled. This note is the shape of that work; `docs/OPS.md` has every operation and parameter.

# Leads from a source

A website writes one JSON file per enquiry. A mapping file says where the rows are, how they are keyed, which flags hold a row, and how each logical lead field is built:

```yaml
source: web-enquiries
target: lead
reader:
  kind: json-dir
  path: ../../site/leads
  record: data
  key: source.key
  flags: flags
hold_flags: [self_test]
hold_when:
  - if: "company == 'Another Brand'"
    reason: belongs in the other company's CRM
overrides: overrides.yaml
fields:
  email: { from: email, transform: [trim, lower] }
  title: { template: "Web enquiry - [% name %]" }
  tags: { from: interest, transform: ["split:;", trim], add: [Website] }
  notes: { template: "[% message %]", on_match: append }
  type: { const: lead }
```

```bash
oom-ops run   crm.import --conf crm.conf --set mapping=sources/web/mapping.yaml
oom-ops apply --conf crm.conf --plan runs/<stamp>-crm.import/plan.json
```

Rows match existing leads - archived included - on normalised email and phone, exactly. Each lands in one bucket: `create`, `update` (field policies: fill by default, tags added never removed, notes appended), `unchanged`, or a hold with its reason: `no-key`, `ambiguous`, `matches-archived`, `duplicate-in-source`, `unresolved` (a stage or team that does not exist), `held-flag`, `held-rule`, `held-override`. The overrides file is where a person's decisions about particular rows live (`"2b2a": { hold: spam, why: "SEO solicitation" }`); a stale override is an error, so a decision never lingers unseen.

The same mapping format feeds `core.import` for any other model; the lead path adds the profile (logical names, series mapping) and the CRM's own holds.

# Activities with a brief

The owner's rule: an activity note is one line; the background goes into the lead's Internal Notes. `crm.activity` takes one JSON line per lead and does both in the same plan:

```json
{"id": 4821, "action": "schedule", "summary": "Call back re timesheets",
 "note": "Asked for a demo slot next week.", "due": "2026-10-20",
 "user": "sales@example.com",
 "brief": "Met at the expo. Runs 40 field staff on paper timesheets; wants to see approvals on mobile."}
```

`edit` changes summary, note, due or assignee with a before-image; `done` goes through Odoo's `action_feedback` so the feedback stays in the chatter; `cancel` removes it. An activity is named by id or by its summary; none or several matching is a hold.

# Reads for a display

`crm.inspect` and `crm.export` answer `rows` beside `fields` - the descriptors of every column with a portable type (`text`, `integer`, `decimal`, `boolean`, `date`, `datetime`, `enum` with its values) - so a consumer draws the table without knowing Odoo's field types. `crm.export` also writes the rows as JSON lines for a spreadsheet or another system.

# Follow-up mail

A template in YAML (`campaign`, `subject`, `body` in Template Toolkit over the lead's logical fields) is rendered to one message per lead with a preview to read:

```bash
oom-ops run comms.render --conf crm.conf --set template=followup.yaml <lead selection>

oom-ops run comms.send   --conf crm.conf --set messages=runs/<render>/messages.jsonl --set test=1
oom-ops apply ...                                     # arrives in your own inbox
oom-ops run comms.send   --conf crm.conf --set messages=runs/<render>/messages.jsonl
oom-ops apply ...
```

Sending uses Odoo's own composer on each lead, so Odoo addresses, blacklists, queues and keeps the copy in the lead's history. Leads without an email, blacklisted, or already holding a mail with that subject are set aside; a campaign cannot be sent twice. One-to-one follow-up only - bulk marketing belongs in Odoo's mass mailing with its unsubscribe handling.

# What every operation shares

```datatable
columns: Step | What happens
widths: 3cm | X
bold: 1
---
run | reads under the operation's declared scope; a plan is written, nothing else
review | buckets that sum to the input; every hold with its reason; before-images on writes
apply | refused unless the config allows writes and the plan is for this instance and not stale; one change at a time, read back, journalled; stops at a failure
revert | a plan of the undo from the journal, applied the same way
audit | every call, its outcome and timing, in `audit.jsonl` beside the plan
```
