---
title: "chatter-45: a note a run posted can be taken back"
subtitle: "discuss.delete reaches a logged note on a record's chatter, and revert gains the inverse of message_post"
brand: plain
---

Read first: `docs/specs/README.md`; the filing `inbox/2026-11-06-remove-a-chatter-note-posted-by-a-run.md` (refer to it by its date only; never copy a client name, task id or path from it into the tree); `lib/Odoo/Ops/Discuss/Delete.pm` (or wherever `discuss.delete` lives) and its section in `docs/OPS.md` ("`discuss.delete` deletes a message"); `lib/Odoo/Ops/Runner.pm` around the "has no inverse" reasons; `behaviours/mail.message/*` if any, and `behaviours/discuss.channel/18.yaml` for the file shape.

# C-1: what Odoo allows, by series

From the sources of 16, 17, 18 and 19 (the cluster checkouts and `git show <series>:path` on the OCB tree, which is on 18.0 now; do not switch its branch): the route Odoo's own client uses to empty a message (`/mail/message/update_content` and the model method behind it), and what `mail.thread._check_can_update_message_content` (or its equivalent) requires: the message is a comment of subtype note on 16, and whatever 17 to 19 require; the author or an administrator. Record the facts in the `mail.message` behaviour file for each series (make `behaviours/mail.message/<series>.yaml` where none exists; 17 from source, marked not probed) with evidence lines. State plainly which series lets a note on a record be emptied and which refuse, and whether a plain comment (not a note) can be.

# C-2: `discuss.delete` on a record's chatter

Today `discuss.delete` holds `not-a-channel-message` for a message on a record's chatter. Drop the hold where the series allows the message to be emptied (C-1): the plan names the record (`model`, id, display name), the message's author, subtype and date, and says it will be emptied the way Odoo's client empties it, so the record's history shows it removed. Keep the hold, with Odoo's own reason, where the series refuses (a comment that is not a note on 16; a message whose author is not the login and the login is not an administrator: `refused/not-author`, naming the author). The read-back proves the body is empty. The revert stays as it is for channel messages (none, or whatever it is today); a chatter note has no revert either and the plan says so.

# C-3: revert of `message_post`

A `call` or `method` change whose method is `message_post` on a thread currently reverts as "method message_post has no inverse". Give the Runner the inverse: the journal entry of such a change carries the id of the message it made (the method's return value is the message id; where a change already records it, use that), and the revert is a `discuss.delete` of that message by the C-2 path, held `not-author` or `series` where Odoo refuses. Follow the existing pattern that reverts a `discuss.post` by a `discuss.delete` (OPS.md "the revert of a post is a `discuss.delete`"). A journal entry from before 0.45 with no message id reverts as before, with the reason saying the id was not recorded.

# Tests and documentation

- Offline tests in `t/171-chatter45.t` on the fake; live in `t/172-chatter45-live.t`, gated, on 16 and 18 (19 if a config is at hand): post a note on a stamped record through `core.action` or a pack op, revert it, and prove the body is empty; post as one login and delete as another to prove `not-author`; on 16 a plain comment proves the series refusal.
- `docs/OPS.md` (`discuss.delete` section, the revert section), `docs/AGENT-GUIDE.md` (net-zero lines; it is at its cap), the behaviour files, `docs/TEST-RESULTS.md` (append), `debian/changelog` (0.45 entry is open: add your bullets under it), the refusal code table if `not-author` is new.
