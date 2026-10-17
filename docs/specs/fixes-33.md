---
title: "fixes-33: core.import's many2one_reference on 19, and the intermittent t/66"
subtitle: "From the 0.32 build reports (runs-6 finding; the fx72 report's unconfirmed t/66 failure). Facts only."
brand: plain
---

Read `docs/PURPOSE.md` and `docs/specs/README.md` first.

# F-1: `core.import` and `many2one_reference` on Odoo 19

`core.import` sends a `many2one_reference` field (such as `ir.attachment.res_id`) as a string. Odoo 19 then refuses the attachment with "not allowed to access this document"; 16 and 18 accept it.

- Type `many2one_reference` as an integer in OOM's portable typing (`Odoo::Portable` and wherever `core.import`, `core.set` and `core.make` type values), on every series.
- Find every other place a field type is mapped to a wire value and check `many2one_reference` there.
- Prove it live on 16, 18, 19 and hr18: a `core.import` of an attachment linked to a stamped partner (`res_model` and `res_id`) is made, linked and read back, then removed.
- Write a row in `docs/MAPPER-SPEC.md` section 9.

# F-2: an intermittent t/66 failure

During one full offline run, `t/66-packs.t` tests 60 and 61 failed, then passed alone and on the rerun.
1. Reproduce it: run the full suite in a loop (a script under `tmp/`) and `t/66` alone in a loop, 20 runs each.
2. Find the cause. Likely shared state between test files running in parallel: the user cache directory, `XDG_CACHE_HOME`, a registry index cache, or a pack scan cache keyed by time.
3. Fix it in the test's isolation, or in the code if the code is at fault (a cache that two processes can corrupt is a code fault: write it atomically, as the CLI fake's state file now is).

If it does not reproduce in 40 runs, say so, and harden the obvious shared paths in `t/66` anyway (its own `XDG_CACHE_HOME`, its own temporary pack directories).

# Tests and documentation

- **Offline:** F-1's typing on every path, and F-2's fix.
- **Live:** F-1 on the four instances, and the usual files.
- **Docs:** `debian/changelog` bullets under the open 0.33 entry. No guide change.
