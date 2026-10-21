---
title: "stock18-42: a stock profile for Odoo 18"
subtitle: "profiles/stock has 16, 17 and 19; on 18 the doctor warns profile.stock and the stock operations map through 17's file"
brand: plain
---

Read first: `docs/specs/README.md`; `profiles/stock/16.yaml`, `17.yaml`, `19.yaml`; `profiles/sale_stock/18.yaml`; `behaviours/stock.*/18.yaml`; the stock pack (`lib/Odoo/Ops/Stock/`); `docs/MAPPER-SPEC.md` section 9 (stock rows); `oom-ops run core.check` (how a profile is validated against a server).

# What happens

`oom-ops doctor --conf tmp/ops-local18.conf` warns `profile.stock: no stock profile for series 18, using 17`. Odoo 18 is one of the two series OOM focuses on, and the stock pack and the lab's picking and stock apps run on it.

# S-1: `profiles/stock/18.yaml`

Write it from Odoo 18's source in the cluster image (`./scripts/cluster.sh src odoo18 <path>`) and from the live demo18 (`fields_get`), field by field against 17's and 19's files: the same portable names, each mapped to what 18 has. Every difference from 17 is a row in `docs/MAPPER-SPEC.md` section 9, with the source line or live read that shows it. A field 18 lacks is left out and said, never guessed.

# S-2: proved

- `core.check` with the stock pack on demo18 validates the new file with no unmapped or unknown field.
- The doctor on demo18 no longer warns `profile.stock`.
- The stock pack's live tests on 18 pass: `ODOO_OOM_LIVE_STOCK=1 ./scripts/live-proof.sh 18` with the stock live test files (find them: `grep -l LIVE_STOCK t/*live*.t`). Report the counts.
- The offline suite passes (`./scripts/run-tests.sh --summary`); add the 18 file to any offline test that walks the profiles per series.

# Documentation

`docs/MAPPER-SPEC.md` section 9; `debian/changelog` under the open 0.42 entry. State behaviour as it stands.
