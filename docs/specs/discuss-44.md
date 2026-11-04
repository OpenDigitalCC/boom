---
title: "discuss-44: channels made, joined, pinned and left"
subtitle: "The discuss pack gains the verbs a project chat needs, and discuss.channel gets a behaviour file"
brand: plain
---

Read first: `docs/specs/README.md`; the filing `inbox/2026-10-27-non-ascii-set-and-wizard-listing.md` (section HR-486); `lib/Odoo/Ops/Discuss/*.pm` and `profiles/discuss/*.yaml`; `behaviours/mail.activity/18.yaml` for the file shape; the HR-client operations that were written in its place, under `/srv/projects/clients/hr-client/` (find them with `grep -rl discuss.channel /srv/projects/clients/hr-client/tools /srv/projects/clients/hr-client/tmp/agent 2>/dev/null`; read only).

# C-1: a behaviour file for `discuss.channel`

`core.action` refuses every method on `discuss.channel` (`mail.channel` on 16) because there is no behaviour file. Write `behaviours/discuss.channel/18.yaml` and `19.yaml` and `behaviours/mail.channel/16.yaml` (17 from source, marked not probed) from the series' source: `channel_create` or `create`, `add_members`, `action_unfollow` (leave), `_action_remove_members` where public, `channel_pin` / `set_message_pin` (the pinned-message method differs by series: find it), `channel_rename`, `action_archive`. Each with its `to`, `creates` (members, the notification messages Odoo posts on join and leave) and evidence. Record the facts the filing names: the creator becomes a member; any internal user can add themselves to a sub-channel and still cannot read it; a mention invites the person. Private methods are not listed.

# C-2: pack verbs

Add to the discuss pack, following its existing operations' shape and the profile's logical names:

- `discuss.channel_create`: name, type (`channel` or `group`; the series' selection values), members by login or partner, description; creates the channel and names the members Odoo added (the creator among them).
- `discuss.members`: add and remove members by login or partner on a named channel; the plan says who is already a member.
- `discuss.pin`: pin or unpin a message by id on a channel, through the series' own method.
- `discuss.leave`: the acting user leaves a channel; Odoo's own method, with the notification message it posts named in `creates`.

Each is planned, applied through the Runner, read back and revertible where Odoo allows (a create by archive or unlink as the behaviour file says; members by the inverse; a pin by unpin; leave has no revert, and the plan says so).

# C-3: `id_ref` chaining is documented

Chaining onto a record made earlier in the same plan (`id_ref`) works for `call` changes but the guide documents it for `custom` ones only. State it where `id_ref` is documented, for every action that takes it, with one example that makes a channel and adds members in one plan. Add an offline test that proves it for a `call`.

# Tests and documentation

- Offline tests in `t/169-discuss44.t`; live in `t/170-discuss44-live.t`, gated, on 16 and 18, with a stamped channel made, joined, pinned, left and reverted.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- `docs/OPS.md` for the verbs; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines, at the cap now); `debian/changelog` under the open 0.44 entry.
