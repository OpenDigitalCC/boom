---
title: "verify-44: verified means the after-image holds what was asked"
subtitle: "A group add Odoo dropped in the same write was reported verified; the read-back compares, everywhere a write is read back"
brand: plain
---

Read first: `docs/specs/README.md`; the filing `inbox/2026-10-30-core-user-verified-a-group-odoo-dropped.md`; `lib/Odoo/Ops/Runner.pm` (the read-back after a write, `verified` and `not_verified`), `lib/Odoo/Ops/Core/User.pm` (the `groups` row), `lib/Odoo/Ops/Result.pm`; the HR-client evidence under `/srv/projects/clients/hr-client/tmp/agent/HR-075/` (read only).

# V-1: a write is verified against what it asked

On hr18 a `core.user` `groups` row adding one group to a user with an OCA `base_user_role` line reported `done 1, verified 1`, and the journal's after-image shows the group absent: the module's `write` override reset the groups from the roles inside the same write. `verified` meant "the read-back answered", not "the read-back holds the asked value".

- In the Runner's read-back of a `write`, compare each field written with the after-image: a scalar equal; a many2one by id; a many2many command list resolved against the before-image (add present, remove absent, replace equal as a set). A field that does not hold its asked value makes the change `not_verified` with the field and the asked and found values named, in the result and the journal line. A field Odoo normalises (a float rounded, a text trimmed, a selection key) is compared after the same normalisation the field's description gives; where a comparison cannot be made (a binary, a computed field that was written through), the field is skipped and the skip is named.
- `core.user` `groups` reads back `groups_id` already; it goes through the same check, and its result names the groups missing or still present.
- The same for a `create` whose `readback` fields are read: a value that differs is `not_verified` with the field named.
- Offline tests with the fake dropping a written value; the existing suite stays green (find the tests that assert `verified` on writes whose read-back differs legitimately, and say why each does).

# V-2: a user whose groups come from roles

Where OCA `base_user_role` is installed (the module list is already read by `core.check` and `doctor`), a `groups` row on a user who has an enabled role line is told in the plan: the groups come from the roles, a direct add is reset by the module's write, and the fix is to change the role or add the group to it. The plan still goes on, because the caller decides; the result then says `not_verified` by V-1 when the module drops it. Record the module's effect in a `res.users` behaviour file entry marked for the module (the behaviour files carry a `module:` key already). Offline test with the fake holding the module and a role line.

# Tests and documentation

- Offline tests in `t/167-verify44.t`; live in `t/168-verify44-live.t`, gated, on 16 and 18 (a stamped user, a group add and a remove, both verified). `base_user_role` is not on 16 or 18 here; V-2 is offline only, and says so in the test.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- `docs/OPS.md` for what `verified` now means; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines, and it is at the cap); `debian/changelog` under the open 0.44 entry.
