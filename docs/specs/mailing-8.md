---
title: "The mailing pack and oom-mailshot held to their purpose, and the ninth try-out's mailing facts"
subtitle: "From docs/reviews/scope-review-2026-10-16.md (the owner's decisions at its head) and the ninth try-out"
brand: plain
---

# Where this comes from

The owner ruled on OOM's purpose (`docs/PURPOSE.md`): OOM is a layer with thin helpers, and the calling program runs the workflow. A review of 0.18 to 0.22 sorted every added behaviour, and the owner accepted it with two changes, written at the head of the review. This spec holds the mailing pack's rows and `oom-mailshot`'s. The core rows are in docs/specs/primitives-9.md, built beside this one: do not edit `lib/Odoo/Ops/Core/` or `lib/Odoo/Ops/Runner.pm` here. If primitives-9 needs a `covers($series)` from the mailing pack for `doctor`, add it here, in `Mailing/Common.pm`.

The guide is rewritten after both land (docs/specs/guide-10.md): do not edit `docs/AGENT-GUIDE.md` or the use cases here, except the "With the tool" section of `docs/use-cases/mailshot.md` where a command's output changes. Update `docs/OPS.md`, stating the behaviour as it now stands. Write no "no longer", no "used to", no "from 0.2x", and no history. History goes in `debian/changelog` only.

Read first:
- `docs/PURPOSE.md`;
- `docs/specs/README.md`;
- `docs/reviews/scope-review-2026-10-16.md`, the head and every row named here;
- the ninth try-out section of `docs/use-cases/mailshot.md`.

# Rows to change

Row numbers are the review's.

1. **Rows 47 and 48: cleanup's policy goes.** Remove the cross-login logic (`_is_admin`, `_foreign_login`, `_foreign_why` and the `%foreign` branches), and remove `force_for`, `_mailings_let_go` and the `in-use` prediction from `cleanup` and `mailing.delete`.
   - `cleanup` reverts the stamp's subscribe runs and deletes the stamp's other records.
   - Where the runner refuses (another login, a list in use), `cleanup` reports the refusal with its `fix:` and carries on with the rest. It exits non-zero if anything was refused.
   - `--check` lists what it will plan, not predictions of Odoo's answers.
   - `mailing.delete` keeps `force=1`, as before 0.22.
2. **Row 37.** `cleanup` finds subscribe runs with the run registry's record index (`runs --record` on the stamped lists and contacts), in any state that wrote something, plus the stamp in the parameters. No other search.
3. **Row 44.** The `then:` line after `test` always names `send`. Remove the `mail.mail` readability check and `send_now` from `--json`.
4. **Row 35.** `prepare`'s `held:` lines print each held reason as the hold wrote it, grouped by kind with count and addresses. Remove `%HELD_WAY`.
5. **Row 22.** Simplify `read_named` and `search_read_named` to one diagnostic pass per call. On an access refusal, find which asked fields are refused (one at a time, once), then read the rows without them. A refused field is null on every row, with Odoo's text in `unreadable`. Remove the per-row loop.
6. **Row 17.** `Common::denied` and the null-plus-note reads take the model and groups from Odoo's own refusal text. Remove the `%NEEDS` table.
7. **Row 45.** `tag-not-allowed` stays. It asks `check_access_rights`. Its reason carries no hard-coded group names: `this user may not create partner tags (Odoo's access check says no)`, plus what to do, which is to make the tag with a config that may, or to leave the column empty.

# The ninth try-out's mailing facts

- **Item 10.** The subscribe plan's `outside the N input row(s)` counts the rows of the file, not the list. `Subscribe.pm` near line 225 adds the list to `input_count`.
- Check items 11 to 14 of the try-out against the code. Fix any that is a wrong fact in output. Leave wording to guide-10.

# Tests and checks

- Change the tests that pinned the removed behaviour; do not leave them skipped.
- Offline: `./scripts/run-tests.sh --summary`. `t/47` and `t/99` pass. If a hold or code disappears, take its row out of the guide's section 5 table: that one table edit in `docs/AGENT-GUIDE.md` is allowed.
- Live, by the worktree's absolute script path: `live-proof.sh 16 t/85-mailing-live.t t/83-mailshot-tool-live.t`. Before a live run, check with an anchored `pgrep -f '^/bin/bash .*live-proof.sh'` that no other live proof is running. If one is, do offline work and check later.

Docs: OPS.md, the "With the tool" section of the mailshot use case, TEST-RESULTS, and a `debian/changelog` bullet under `0.23 UNRELEASED` (append). Never touch other stamps on demo16: mailing 24, tryout-1015, live-test, OOMT, OOMM, g1015, ag1015, t2-1309, t2b1015, t3-1705, t4-2017, t5-0510, t6-1016, t7-1016, t8-1016, t9-1016, m5r-1016, m4guide, oomR*, oomA*, r3p*, p8d*, HR Demo.
