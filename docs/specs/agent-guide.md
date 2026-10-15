---
title: "The agent guide: one document an AI agent reads to drive OOM and its tools"
subtitle: "Shipped with the package, written against the real surface, proved by a try-out that has nothing else"
brand: plain
---

# Where this comes from

The owner, 2026-10-15: "will there be documentation for the AI agent to understand how to use the mailshot system?" The try-out of that morning (`docs/use-cases/mailshot.md`, friction list) showed what an agent lacks when it has only `--help`, the run-book and the manual: where ids come from, what a plan summary means, when to approve, how to read an error, what is known per series. The pieces `cli-ergonomics`, `runner-fixes`, `mailing-2` and `tools-package` changed the surface to answer those; this piece writes the one document that tells an agent how to use it, and proves the document by a second try-out.

Read first: `docs/specs/README.md`; the four specifications above and the code and docs they produced (`bin/oom-ops --help` and every subcommand's help, `oom-ops describe` of a few operations, `oom-ops matrix`, `bin/oom-mailshot --help`, `docs/OPS.md`, `docs/USAGE.md`, `docs/use-cases/mailshot.md`); the friction list in full. Then run things: every claim in the guide is checked by running the command on demo16 (series 16, `/srv/projects/odoo/oom/tmp/ops-local16.conf`, read-only commands freely, writes under a fresh stamp with cleanup) and quoting its real output, trimmed. A command the guide shows must print what the guide shows.

# The document

`docs/AGENT-GUIDE.md`, shipped in `libodoo-oom-perl`'s `/usr/share/doc/libodoo-oom-perl/` (add to `debian/libodoo-oom-perl.docs`) and mirrored by `oom-ops guide`, which prints the installed path and the first section. Plain Markdown with the house front matter, British English, no em-dashes, no pitching, facts only, each with the command that proves it. Sections, in this order:

1. What OOM is, in five lines: mapper and primitives; every write plans first, is approved, applied once, journaled, read back; a tool composes primitives into a workflow and carries the rules. What the agent is expected to do and not do (never work around a refusal; a hold is information; secrets stay in files).
2. The loop: `run` (plan) then `approve` then `apply`, with one real transcript; what `will write`, `skip`, `hold`, `notes` and `nothing_to_apply` mean; where ids appear (`created` in the apply result); `--json` shapes for `run`, `apply`, reads; the run registry (`runs`, `show`, `withdraw`, `--record`) as the memory an agent can rely on across calls.
3. Finding out before acting: `doctor` (and its exit codes), `matrix --conf` (what is known on this instance), `list`, `describe <op>` (params, buckets, holds, fields), `--check`.
4. Reading: `rows` first, `fields` on request, the vocabulary that differs from Odoo's (recipients, expected, contacts) with the one-line meanings.
5. Errors: the `kind/code: message` and `fix` shape, the known codes (`stale` with the fields named, `unapproved`, `expired`, `withdrawn`, `series`, `usage`, `config`, `transport`), what to do for each, and which never to retry.
6. Undo: `revert`, what is reversible, `changed-since`, `irreversible`, `partly-reverted`, effects on referenced records.
7. The mailshot, two ways: with `oom-mailshot` (seven commands, one transcript, the rules it enforces and how to override them deliberately) and with the primitives (`mailing.*`, for an agent that composes its own flow), including preview, trace ids, the catcher when there is one, and the ruling on sent mailings.
8. The other tool: `oom-accounts` in ten lines, pointing at its POD and `docs/use-cases/lazysite.md`.
9. For an MCP consumer: the one-paragraph map from this guide's calls to the tool surface a server would expose (one call per workflow step; reads without descriptors; structured errors; run lookup by record), as a pointer, not a design.

Length: as short as it can be and still carry every transcript; under 600 lines.

# The proof

After the guide is written and committed, the owner's agent runs a second try-out with the guide only (no OPS.md, no run-book, no source): a fresh agent, the guide, `oom-ops`, `oom-mailshot`, the 16 config and the catcher. That is not your task; your task is to make it pass. So before you finish, read your guide as that agent would and run its mailshot section yourself end to end, exactly as written, under a fresh stamp; where you had to know something the guide did not say, add it.

# Tests and documentation

`t/47-agent-guide.t`: the guide exists, every fenced command in it names a subcommand or operation that exists in the registry or the tools (parse the fences; a command the suite cannot find fails the test), and `oom-ops guide` prints the path. `debian/changelog` under `0.13 UNRELEASED` (own bullet). `docs/USAGE.md` points at the guide in its first ten lines; `README.md` too.

# Out of scope

Writing an MCP server; rewriting OPS.md (the manual stays the reference; the guide is the way in).
