---
title: "helpdesk-1: OCA helpdesk through OOM on Odoo 16 and 18"
subtitle: "Owner, 2026-10-20: add helpdesk to OOM; helpdesk_mgmt with SLA and stage validation; for a product that integrates OOM (on 16 now, maybe 18); OOM stays agnostic of its caller"
brand: plain
---

Read first: `docs/PURPOSE.md`; `docs/specs/README.md`; the CRM pack as the model to follow (`profiles/crm/`, `lib/Odoo/Ops/CRM/`, `docs/OPS.md` CRM sections, `behaviours/crm.lead/`); `docs/specs/file-1.md` (file parameters), `cache-2.md`, `lab-36.md` (pack wizard/action composition, `route` changes).

# Scope

- **Modules:** OCA `helpdesk_mgmt`, `helpdesk_mgmt_sla`, `helpdesk_mgmt_stage_validation` (the cluster has the OCA `helpdesk` repository, 16.0 and 18.0 branches of 2026-10-19, under `custom/odoo16/helpdesk` and `custom/odoo18/helpdesk`, and the three modules are installed on `demo16.localhost` and `demo18.localhost`). Odoo Enterprise's `helpdesk` is not in scope; where a model name would clash, OOM's names say `helpdesk_mgmt`'s models.
- **Series:** 16 and 18 (the owner focuses on 16 and 18 from now on). 19 is not probed; the profile has no 19 file, and the operations refuse 19 with `not-applicable`.
- **Agnostic.** The caller is any program using the library, `oom-ops` or `oomd` (the first is a Perl web application in another product). Nothing here is shaped for one product or for lazysite.
- **Who calls, as whom (owner rulings 2026-10-20).** Two kinds of person, each with their own Odoo login, one login per person as everywhere in OOM:
  - **Operators** (support staff, back office) are internal Odoo users with their own login or key. The operator operations below run as that login, like the CRM ones.
  - **Customers** sign in with an **Odoo portal login** (the email is the login), through OOM's own web-session sign-in (Odoo's two-factor where on). The calling application keeps no user database of its own; a customer's contact data is theirs to keep in Odoo. **Reads run as the customer**, so Odoo's own record rules decide what they see. **Writes a portal login may not make** run through a **helpdesk service login acting for the verified customer** (core-36 `acts_for`: the person is verified through their own session, never taken from a parameter; `own` scopes every record; the audit names the person and `via`).
- **Visibility (owner ruling 2026-10-20): the same company.** Everyone in a customer's company (the commercial partner) sees the company's tickets, and anyone added as a follower sees that ticket; nothing crosses companies. H-1 finds what `helpdesk_mgmt`'s own portal record rules do on 16 and 18. If they already give exactly this, nothing is added. If not, the gap and the least change that closes it within Odoo (a module from OCA's `helpdesk` repository such as `helpdesk_mgmt_portal_follower`, or a record rule set through Odoo's own models, as the owner approves) go in the findings for the owner; OOM never adds its own visibility rule in code. The `acts_for` writes check with `own` against the same rule (the ticket's partner within the person's commercial partner).

# H-1: the survey (first)

On demo16 and demo18, read and record (`docs/MAPPER-SPEC.md` section 9, with evidence grades) the models and fields the modules give on each series: `helpdesk.ticket` (name, description, partner and contact fields, team, user, stage, category, tags, priority, channel, closed, dates, the SLA fields: deadline, expired, the SLA records), `helpdesk.ticket.team` (members, the assign method if any), `helpdesk.ticket.stage` (closed, fold, sequence, the stage-validation required fields), `helpdesk.ticket.category`, `helpdesk.ticket.tag`, `helpdesk.ticket.channel`, `helpdesk.sla`; the public methods and actions the ticket form uses (assign to me, close, reopen), which wizards exist, how the ticket number is made, how mail in and out works (mail aliases per team, `message_post` with `subtype` comment vs note), and what `stage_validation` refuses and in what words. Note every difference between 16 and 18.

# H-2: the profile and behaviour files

`profiles/helpdesk/16.yaml` and `18.yaml` (logical names to physical fields, as `profiles/crm/` does); `behaviours/<model>/16.yaml` and `18.yaml` for the ticket, team, stage, category, tag and SLA models, with the actions and wizards found (`creates:`, `undo`), so `core.action` and `core.wizard` already work on tickets. `core.check pack=helpdesk` validates both series.

# H-3: the operations

**Operator operations** (as the operator's own login):

| Op | Kind | Does |
|---|---|---|
| `helpdesk.teams`, `helpdesk.stages`, `helpdesk.categories`, `helpdesk.tags` | read | the reference lists, with what a caller needs to choose (a stage's closed flag and validation fields; a team's members) |
| `helpdesk.tickets` | read | tickets by team, stage, user, partner, category, tag, priority, open or closed, SLA expired or due before a date, text; order and page |
| `helpdesk.ticket` | read | one ticket in full: fields, SLA state and deadline, the conversation (messages and notes, authors, dates, attachments named), followers |
| `helpdesk.create` | write | a ticket: partner (or name and email for an unknown sender, the way the module's own portal and mail gateway make one), team, category, tags, priority, channel, description, `files` (file-1); names what Odoo made (the number, the SLA lines) |
| `helpdesk.update` | write | set fields (priority, category, tags, team, description), before-image checked |
| `helpdesk.assign` | write | user and/or team; an unknown or non-member user refused, naming them |
| `helpdesk.stage` | write | move to a stage; a stage whose validation requires fields the ticket lacks is refused at plan, naming the fields (as the module would refuse at apply; the module's own refusal at apply is reported in its words if the plan missed one) |
| `helpdesk.reply` | write | a message to the customer (comment subtype, so Odoo mails the followers), with optional `files` |
| `helpdesk.note` | write | an internal note (note subtype, no mail) |
| `helpdesk.close`, `helpdesk.reopen` | write | to the team's (or the first) closed stage and back, through the stage rules above |

**Customer operations** (`acts_for` where Odoo refuses the portal login, plain reads as the customer otherwise; H-1 says which, from what a portal login may do on each series):

| Op | Kind | Does |
|---|---|---|
| `helpdesk.my_tickets`, `helpdesk.my_ticket` | read | as the customer: the tickets Odoo's rules let them see (their company's), and one with its public conversation (no internal notes) |
| `helpdesk.raise` | write | a ticket for the verified customer (partner from the session, never a parameter): team or category, subject, description, `files`; the customer follows it |
| `helpdesk.my_reply` | write | a public message on a ticket they may see, with `files` (as the customer through Odoo's own portal message path if that works for a portal login, else `acts_for` with `own`); never a note |
| `helpdesk.my_close` | write | close their own ticket where the team allows customers to (H-1 says whether `helpdesk_mgmt` has such a setting; if not, leave it out) |

Every write is planned, approved where the config says, applied, journalled and revertible where Odoo allows (a message posted is held `irreversible`, as `discuss.post` is). Each answer names what Odoo made. Rows forms (`rows`) for `helpdesk.create`, `update`, `assign` and `stage` so a caller can act on many tickets in one plan, as the CRM ops do.

# Tests

- Offline: every op against the fake (add the helpdesk models to it, strict as ever), both series' field shapes from H-1.
- Live on demo16 and demo18, under a stamp: a team, a category and a stamped partner made; a ticket made with a file, read, updated, assigned, replied to (the mail reaches the cluster's catcher), noted, moved through a validated stage (refused first, then with the field set), closed and reopened; the SLA deadline read against the SLA rule; a rows plan on three tickets; revert of the run. Remove what the test made.
- Run live sets one series at a time.

# Documentation

`docs/OPS.md` (a "Helpdesk" section in the voice of the CRM ones), `docs/MAPPER-SPEC.md` section 9, `docs/TEST-RESULTS.md`, `debian/changelog` under the open 0.37 entry, the registry index rebuilt, `matrix.yaml` rows, no `docs/AGENT-GUIDE.md` line. State behaviour as it stands.
