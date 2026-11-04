---
title: "quiet-43: quiet means no mail, and live tests leave nothing behind"
subtitle: "Assignment and password mails sent under quiet flags; a test mail server and over-privileged test logins left on hr18"
brand: plain
---

Read first: `docs/specs/README.md`; the filings `inbox/2026-10-27-task-assignment-mail-and-clearing-a-field-on-import.md` (gap 1 and "also noticed") and `inbox/2026-10-27-non-ascii-set-and-wizard-listing.md` (the 'also found' sections on Technical Features and project chat); `lib/Odoo/Ops/Core/Import.pm` (the quiet context near line 322), `lib/Odoo/Ops/Core/User.pm`, `lib/Odoo/Ops/Mailing/Subscribe.pm` and `ContactCountry.pm` (their own `$QUIET`); `t/lib/Odoo/Test/HelpdeskMail.pm` and `t/lib/Odoo/Test/ResetLive.pm`.

# Q-1: the quiet context includes the assignment-mail switch

Loading 429 `project.task` rows with `user_ids` through `core.import` on hr18 sent 394 "You have been assigned to" mails with the quiet flags set. Odoo 18 skips that mail when the context carries `mail_auto_subscribe_no_notify`; OOM's quiet contexts do not carry it.

- Read the 16, 17, 18 and 19 source in the cluster (`mail_thread._message_auto_subscribe_notify` and callers, `project_task` create and write) and record which key silences assignment notification on each series. Write the fact in the `project.task` behaviour files (16 and 18 at least) as an effect on create and on write of the assignee field, with its `suppress` context, in the shape `mail.activity` already uses.
- Make one shared quiet context (a single sub in a small module, for example `Odoo::Ops::Context`, if it fits there) holding every flag OOM sends when quiet, including the new key, and use it at every place that builds its own today (`grep -rn tracking_disable lib`). The flag set must not shrink at any site.
- `core.make`, `core.set` and `core.action` send the same quiet context when the caller asks for quiet, if they have a quiet option; if one has none, do not add one in this spec, but list it in the commit message.
- Offline test: the fake records the context of each write; assert the new key reaches Odoo from `core.import` and from each converted site.

# Q-2: setting a password through `core.user` and the "Password Changed" mail

Setting a password with `core.user` makes Odoo 18 send the user a "Password Changed" security mail. Read the 16 and 18 source (`res_users` write of `password`, `_notify_security_setting_update` or its 16 equivalent). If a context key suppresses it, `core.user` passes it when it sets a password for a login it is creating in the same plan, and states the mail in the plan otherwise. If nothing suppresses it, the plan says that Odoo mails the user, in a note naming the mail; nothing is hidden. Record the effect in a `res.users` behaviour file for the series read. Offline test of the plan note or the context.

# Q-3: a live test removes the mail server it makes

`HelpdeskMail.pm` and `ResetLive.pm` create an `ir.mail_server` named `oom-test-<stamp>-catcher`. One made by stamp `oomu2440874` is still active on hr18, so a test died before its cleanup. Make the removal certain: register the cleanup the moment the server is made (a guard object whose `DESTROY` unlinks, or an `END` block keyed on the stamp), so a die, a skip or a failed assertion still removes it. Add `scripts/test-leftovers.sh <conf>` that lists, read-only, `ir.mail_server` rows whose name starts `oom-test-` and active `res.users` whose login matches the stamped test patterns (`oomu*`, `oomacc*`, `p2-*`, `td*-test`) on the instance named; it removes nothing, and its output says what it found. Do not run it against hr18 with writes; a read is fine. Do not delete the hr18 leftover yourself: report it.

# Q-4: test logins hold only the groups the test needs

On hr18 the 13 OOM test logins were made with Odoo's default groups and each held about 50 groups, including Payroll / Manager and Employees / Administrator. Find every live test and helper that creates a `res.users` (`grep -rn "res.users" t | grep -i create`, and `core.user` creates in live tests). Give each an explicit group set: Internal User or Portal as the test needs, plus the named groups the test exercises. On Odoo 18 the default template adds groups on create unless `groups_id` is given; check the 16 and 18 source for how an explicit `groups_id` on create interacts with the template, and write what you found in the commit message. Where a test needs an administrator, it says so in a comment and uses the config's admin, not a new login.

# Tests and documentation

- Offline tests in `t/159-quiet43.t`; any live test in `t/160-quiet43-live.t`, gated as the README says, on 16 and 18 (the cluster instances). The hr18 key login is archived at the moment, so do not rely on `live-proof.sh hr18`.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- `docs/OPS.md` where a parameter or plan note changes; `docs/AGENT-GUIDE.md` only where an existing line changes (it is at its cap of 988 lines); `debian/changelog` under the open 0.43 entry.
