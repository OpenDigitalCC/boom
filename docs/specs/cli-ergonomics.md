---
title: "CLI ergonomics: what oom-ops prints, says and accepts, for a person or an agent at the other end"
subtitle: "The generic half of the try-out's friction list (docs/use-cases/mailshot.md, items 1 to 7, 13, 14, 17, 20)"
brand: plain
---

# Where this comes from

The try-out of 2026-10-15 (`docs/use-cases/mailshot.md`, section "What the orchestrator needs from OOM") ran the whole mailshot through `oom-ops` alone and listed twenty points of friction. The ones in this piece are about the command-line tool and the operations layer in general, not about mailing; they would be met by any pack. The owner's ruling of the same day frames the work: OOM stays contained (the mapper, the operations layer, its CLI); workflow and business logic live in tools and helpers that use it. So nothing here adds a rule about what a user should do next; it makes what the tool already does visible, addressable and machine-readable.

Read first: `docs/specs/README.md`; `bin/oom-ops` in full; `lib/Odoo/Ops/Plan.pm`, `Runner.pm`, `Result.pm`, `Runs.pm`, `Registry.pm`, `Operation.pm` (perldoc), `lib/Odoo/Error.pm`; `t/39-runs.t` and `t/40-cli-*.t` or whichever tests drive the CLI today (find them); the friction items named above, verbatim.

# Help (items 1, 2)

`oom-ops <subcommand> --help` prints the subcommand's help and exits 0 without a config: the config is loaded only when the subcommand runs. `oom-ops --help` lists every subcommand with one line each and says: `list` names the operations, `describe <op>` gives their parameters (the `--set` keys), buckets and holds, and `matrix` says what is known per series. `run --help` says the same about `describe`. A test runs each `--help` with no config and asserts exit 0 and a non-empty usage.

# describe (item 3)

An operation may declare `buckets` and `holds` beside `params`: each a list of `{ name, meaning }` (one line each, in the voice of OPS.md). `describe` prints them under `buckets` and `holds`. Every operation in the registry declares both (a test enforces it: an operation with an empty declaration fails unless it also declares `buckets_from => 'dynamic'` with a reason, which no shipped operation needs). The declarations are written from `docs/OPS.md` and from each operation's code: the names must be the bucket strings the code uses (a test cross-checks: every bucket or hold name that an offline test observes in a plan must be declared by the operation that produced it; collect them through `Plan` in a test hook or by grepping the test outputs). Reads declare no buckets; they declare `fields` as the descriptor keys they return.

# What run prints (items 5, 6, 7)

The plan summary on stdout becomes:

```
plan 20261015102350-mailing.send  (mailing.send on local16, series 16)
  will write  1    send: 1
  skip        0
  hold        0
notes:
  audience now: 5 reachable address(es) of 5 subscription(s); 0 opted out, 0 blacklisted
  a send cannot be taken back
then: oom-ops approve --conf ... --plan ...
      oom-ops apply   --conf ... --plan ...
```

`will write` counts create, write, unlink, call and custom changes; `skip` counts `skip`; `hold` counts `hold`. Each line lists its buckets with counts. `notes` prints every `$plan->note` line. Held rows print their reasons (`hold  exists: a draft with this subject and these lists exists: mailing 24; pass mailing=24 to change it`), at most ten rows then "and N more (oom-ops show ...)". When `will write` is 0, the two `then:` commands are not printed; the summary says `nothing to apply` and `result.json` of the run (the plan's record) carries `nothing_to_apply: 1`; the exit code stays 0 (a hold is not an error; the caller reads the flag). `revert` prints the same shape as `run`, including both next commands. `--json` on `run` prints the same summary as one object (`will_write`, `skip`, `hold`, `buckets`, `notes`, `held`, `nothing_to_apply`, `plan`, `run_id`). `input_count` and the buckets keep their meaning; the support rows a plan adds beyond its inputs (tags made for contacts) are counted under `support` in the summary so `will write + skip + hold = input_count + support` is visible.

# What apply prints (item 4)

The apply result on stdout and in `result.json` carries `created` (`{ model => [ids] }` in journal order), `written` (`{ model => [ids] }`), `unlinked` likewise, and for each custom change its `returned` value under `custom: [ { key, kind, returned } ]`. The journal already holds all of this; the result gathers it. `--json` on `apply` prints the result object.

# Reads (item 17)

A read's report prints `rows` first. The `fields` descriptor block is printed only with `--set fields=1` or `--schema`; without it, a one-line hint says where it is. In plans, the behaviour `effects` text is emitted once per model under `effects: { model => [lines] }` at the top of the plan, and each change carries only `effects_ref: model`. `show` renders accordingly. Fingerprints do not change meaning (the seal covers the changes, not the annotation; confirm from `Plan.pm` and keep it so).

# Runs (items 13, 14)

`oom-ops withdraw --conf <c> --run <id>`: marks a `planned` or `approved` run `withdrawn` (a new state, computed like the others, recorded in `run.json` with `withdrawn_by` and `at`); apply refuses a withdrawn plan by name; `runs` shows it. `run --check` and `revert --check` plan and print without recording a run (no folder). `runs` gains `--actor <name>`, `--record <model>:<id>` (a run touched that record: from the journal for applied runs, from the plan's changes for planned ones) and a `touched` column (`model:id` pairs, up to three then `+N`). The `--since` filter stays.

# Errors (item 20)

`Odoo::Error` gains `fix` (what to do, one line) beside `kind`, `code`, `message`. Every `refused` thrown by the runner, the runs registry and the CLI carries a `fix` (a stale plan: "re-plan with oom-ops run ...; the fields that differ: state (draft, now done)" - the field list is the runner-fixes piece's job, the slot is yours; an unapproved plan: the approve command; an expired plan: re-plan; unknown operation: `oom-ops list`; unknown parameter: `oom-ops describe <op>`). The CLI prints errors as `oom-ops: <kind>/<code>: <message>` then `fix: <fix>` on the next line, and with `--json` as `{ error: { kind, code, message, fix } }` on stdout with the same exit code. Exit codes are listed in `oom-ops --help` (0 ok, 1 refused or failed, 2 usage or config, 3 transport, unchanged from today if they already exist; state them).

# Tests and documentation

Offline tests for every item above (`t/44-cli-ergonomics.t` or extended existing CLI tests): help without config, describe with buckets and holds for a sample of operations and the cross-check over all, the summary shape with a will-write plan and an all-hold plan (`nothing_to_apply`), apply's `created`, a read with and without `fields`, effects once per model, withdraw and the refusal after it, `--check` leaving no folder, `runs --actor` and `--record`, the error shape with `fix` in text and JSON. The suite stays green; existing tests that asserted the old stdout are updated to the new shape. Docs: `docs/OPS.md` (the shared section on plans, apply, runs, errors), `docs/USAGE.md`, the POD of `bin/oom-ops`, `debian/changelog` under `0.13 UNRELEASED` (open at the top; other pieces add their own bullets in parallel). No live run is needed; if you run one, 16 only.

# Out of scope

A one-shot plan-approve-apply (that is a workflow decision and lives in the tools package, a separate piece); anything mailing-specific (the mailing-2 piece); the runner's revert semantics (the runner-fixes piece).
