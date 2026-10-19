---
title: "fixes-37: the owner's rulings on three 0.33 defaults"
subtitle: "Owner rulings, 2026-10-20"
brand: plain
---

Read first: `docs/PURPOSE.md`, `docs/specs/README.md`, `docs/specs/groups-1.md`, `docs/specs/params-2.md`, `lib/Odoo/Ops/Rows.pm`, `lib/Odoo/Ops/Core/HasGroups.pm` (or wherever `core.has_groups` lives), `Odoo::Ops::Pack->has_groups`.

# R-1: `core.has_groups` drops `unknown`

The answer is `{ groups => { XMLID => 1|0 } }` only. A group Odoo does not know answers `0`, like a group the person does not hold. The `unknown` list is gone from `core.has_groups`, `Odoo::Ops::Pack->has_groups`, the daemon's answer, the docs and the tests. The `ir.model.data` `check_object_reference` call is not needed for the answer any more: drop it and its declared scope if nothing else uses it, so the operation makes one call fewer.

# R-2: rows text holds lines and tabs, and a key can be longer

A `rows` value of type `str` today is at most 4,096 characters with no control character, so a multi-line note or address is refused.
- Newline (`\n`), carriage return (`\r`) and tab (`\t`) are allowed; every other control character is still refused, naming the row and key.
- The default stays 4,096 characters. A rows declaration may name a longer maximum for a key (`max => N` on that key, at most 1,048,576), and the refusal names the key's own limit.
- The light check (`Odoo::Ops::Rows->check`) and the daemon apply the same rule; the `%INC` test still holds.

# Tests and documentation

Offline for both; live: `core.has_groups` on 16, 18 and 19 with an unknown group (answers 0, one call fewer in the transaction audit). `docs/OPS.md`, `debian/changelog` under the open 0.37 entry. State behaviour as it stands.
