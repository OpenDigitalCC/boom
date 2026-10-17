---
title: "Discuss through OOM, first on 16: channels, messages, reply, mark read, delete"
subtitle: "The owner's ruling of 2026-10-17 on the inbox filing 2026-10-17-a-discuss-interface.md: manage messages in channels (read, post, reply, mark read, delete), starting with Odoo 16"
brand: plain
---

# Scope

A Discuss pack that lets a caller work with Odoo's channels as the login OOM runs as:
- list the channels it belongs to;
- read their messages;
- post;
- reply to a message;
- mark as read;
- delete a message.

**Series 16 first.** 17 to 19 rename the models (`discuss.channel`) and are a later piece. Build the pack so a series profile maps the names, as the other packs do, but prove 16 only. Write 18 and 19 as not probed.

Record chatter (messages on a record such as a lead) is out of scope here.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- the inbox filing;
- `lib/Odoo/Ops/Mailing/*.pm` and `lib/Odoo/Ops/Comms/*.pm` (a pack's shape, profiles, reads that name their fields);
- `lib/Odoo/Ops/Operation.pm`;
- the 16 source of `mail.channel`, `mail.channel.member`, `mail.message` and the mail controllers (`/mail/message/post`, `/mail/message/update_content`, `channel_seen`, `channel_fetch_message`), in the odoo16 image through `./scripts/cluster.sh src 16 ...`.

# Survey first (write it into MAPPER-SPEC section 9, with evidence)

On 16, find out:
- **Channel types** (`channel`, `chat`, `group`), and how membership is held (`mail.channel.member`).
- **How a message is posted:** `message_post` on the channel, with `message_type='comment'`, the subtype, and `parent_id` for a reply.
- **How "read" is held:** the member's `seen_message_id`, `fetched_message_id` and `message_unread_counter`, and which public method moves them (`channel_seen`, `_channel_seen`, or the controller).
- **How Odoo deletes a channel message from its own client.** In 16 the web client empties the body and attachments through `_message_update_content` rather than unlinking. Find the public path an RPC caller may use, and what it leaves behind.
- **Who may delete:** the author, a channel admin, a system administrator. Find what Odoo refuses.
- **Mentions** (`partner_ids`) and attachments (`attachment_ids`) on a post.

A method Odoo marks private cannot be called over RPC. When the client's path is a controller route, see whether OOM's session transport can call it (it carries the session and CSRF as for the TOTP form). Choose the public RPC path when one exists. State the choice in MAPPER-SPEC with its evidence.

# Operations

| Op | Kind | What |
|---|---|---|
| `discuss.channels` | read | The channels the login is a member of: id, name, type, member count, unread count, last message id. |
| `discuss.messages` | read | One channel's messages, newest first or since an id (`--set since=ID`), with `--set limit`. Each has id, author, date, body as text and as HTML, `parent_id` (the message replied to), attachments by name, and whether the login has seen it. |
| `discuss.post` | write | Post to a channel: body, optional `reply_to` (a message id in that channel), `mentions` (partner ids or logins), and `attachments` (files, through the same rules as `core.attach`). The plan shows the channel, the reply target and the text. Apply posts through Odoo's own path, reads the new message back, and names it (`made: mail.message N`). |
| `discuss.seen` | write | Mark a channel read up to a message (default: the latest), through Odoo's own path. Reads back the member's seen message. |
| `discuss.delete` | write | Delete a message through the path Odoo's own client uses on 16 (the survey decides). Reads back what is left and says it in Odoo's terms (for example "body and attachments removed; the message record stays"). Odoo's refusals come back in Odoo's words. |

- **Revert.** `discuss.post` reverts by `discuss.delete` of the message it made. Its plan says what Odoo leaves. `discuss.seen` reverts to the previous seen message, when Odoo's path allows going back. Otherwise it is held as `irreversible`, saying why. `discuss.delete` is `irreversible`.
- **Audit.** Bodies, mentions and file contents are values, so they are never logged. The audit names the channel and message ids.
- **Plan and approval** are as for every write. A caller that wants chat speed sets `approval = none` on its config: that is its choice, and the guide says so in one sentence.

# Tests

- **Offline:** FakeOdoo gains `mail.channel`, `mail.channel.member` and `mail.message` with what the operations need. Cover each operation, reply threading, since and limit, the seen read-back, delete's read-back, refusals, revert, and that no body reaches the audit.
- **Live on 16:**
  - Use `lzs16.localhost` only if the sites agent is not using it at that moment; otherwise demo16 (`tmp/ops-local16.conf`).
  - Make two stamped users and a stamped channel with both as members.
  - Post, reply, read as the other user, mark seen, delete, and check what remains.
  - Remove the channel and users at the end.
- `./scripts/live-proof.sh 16` with the new file and the usual 16 files.

# Documentation

- `docs/OPS.md`: a "Discuss" section.
- `docs/AGENT-GUIDE.md`: at most two lines (cap 990).
- `docs/MAPPER-SPEC.md` section 9: the survey's rows.
- `debian/changelog`: bullets under the open 0.28 entry.
- State the behaviour as it stands, with no history. Write 17 to 19 as not probed.
