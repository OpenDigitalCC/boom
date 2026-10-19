---
title: "lab-36: a light rows check, and the OOM Lab's HR-apps findings"
subtitle: "From inbox/2026-10-19-lazysite-check-rows-without-the-registry.md (lazysite SM1180) and inbox/2026-10-19-oom-lab-hr-apps-findings.md (O-24 to O-31)"
brand: plain
---

Read first: both filings; `docs/PURPOSE.md`; `docs/specs/README.md`; `lib/Odoo/Ops/Operation.pm` (`check_rows`), `lib/Odoo/Ops/File.pm`, `lib/Odoo/Model.pm`, `lib/Odoo/Ops/Runner.pm`, `lib/Odoo/Ops/Pack.pm`, `lib/Odoo/Ops/Core/Wizard.pm`, `Core/Action.pm`, `lib/Odoo/Ops/Discuss/` (the `discuss.seen` route pattern), `bin/oom-ops`.

Another agent is building core-36 (`Operation.pm`, `Pack.pm`, `Runner.pm` get new code for `acts_for`) at the same time; keep your changes to those files small and local so the merge is easy.

# L-1: `check_rows` without the tree (lazysite SM1180)

lazysite's endpoint now calls `oomd` loading only the light daemon client (61 ms against 250 ms for OOM's tree); a `rows` parameter is the one path that still loads the tree, for `Odoo::Ops::Operation->check_rows`.

- Move the rows rule into a module that loads nothing of OOM but `Odoo::Error` (as `Odoo::Ops::File` already does): `Odoo::Ops::Rows->check($decl, $value, $label)`, the same rules, the same error objects and words.
- `Odoo::Ops::Operation->check_rows` stays and calls it, so nothing that calls it today changes.
- `Odoo::Ops::File->check` is already light: prove it with the same test.
- A test that loads each of `Odoo::Ops::Rows`, `Odoo::Ops::File` and `Odoo::Ops::Client::Daemon` in a fresh `perl` and asserts which `Odoo::` modules end up in `%INC` (no Registry, no Operation, no Client).

# The lab's findings

| Ref | Do |
|---|---|
| O-24 | `Odoo::Model->search_count` as Odoo's own name for what `count` does (both stay), in the POD. |
| O-25 | Ids that are strings of digits (from Perl hash keys) in a domain's value for `id` or a many2one/one2many/many2many field, or in `ids`, are sent as integers; a non-numeric string there is refused `usage`, naming the field and value. Where the type comes from fields_get, use it; for `id` always. |
| O-26 | An apply that stops on a failed change carries in its answer (library, `--json`, oomd) the failed change's `key`, `model`, `action` and Odoo's own message (`message`), as the journal holds it. `apply-incomplete` keeps its kind. |
| O-27 | A pack's plan can add the changes `core.wizard` and `core.action` make (a wizard: create, then a method on it; an action: a public method on records or the model), through `Odoo::Ops::Pack`'s public interface, with the same journal, read-back and revert as those operations. Prove with a pack test that cancels a leave window as the lab did by hand (`hr.holidays.cancel.leave` then `action_cancel_leave`) offline, and live on hr18 under a stamp. |
| O-28 | A first-class `route` change: a call to an Odoo web route (as `discuss.seen` makes) with `path`, `params`, an optional `precondition` (a read: model, ids, fields and the values they must hold at apply, refused `stale` otherwise) and an optional `verify` read-back. It counts as a write without a fake `write_scope`; the routes an operation may call are declared (`routes => [...]`) and the Guard holds it to them. `discuss.seen` uses it. |
| O-29 | `Odoo::Ops::Pack` gives an operation `may($model, $operation)` (read, write, create, unlink): the person's own answer from Odoo's public access check on each series (find it on 16, 18 and 19: `check_access_rights` with `raise_exception=False`, or `has_access` where that replaces it), never a guess; and the library form of `core.has_groups`. |
| O-30 | With `--json`, `oom-ops run` writes nothing to stderr that belongs in the answer: the fields hint goes in the JSON (`hints`), and stderr carries only what is not the answer (a warning). |
| O-31 | A pack operation that is not found where its name says names the pack, the folder it looked in and the file it expected, in place of "scanning every namespace". |

# Tests and documentation

- Offline for each item; L-1's `%INC` test; O-25 with strings, integers and a non-numeric string; O-26 through the library, `--json` and the daemon wire.
- Live: O-25, O-26 and O-28 on 16, 18 and 19; O-27 on hr18 under a stamp (the lab writes on hr18 too: touch only your stamped records); O-29 on 16, 18 and 19 as an ordinary login (`Odoo::Test::GroupOperator`). One series at a time.
- `docs/OPS.md`, `docs/MAPPER-SPEC.md` section 9 rows for the access check per series, `debian/changelog` bullets under the open 0.36 entry, no `docs/AGENT-GUIDE.md` line. State behaviour as it stands.
