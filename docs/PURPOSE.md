---
title: "What OOM is for"
subtitle: "The purpose of the Odoo Object Mapper, and where its work stops. The owner's ruling of 2026-10-16; read it before writing a spec"
brand: plain
---

# OOM is a layer

OOM exposes the workings of Odoo outside Odoo. A program that is not Odoo can use it to read what Odoo holds, ask Odoo to act, and know what is now true. It has three parts:

- **The mapper** (`libodoo-oom-perl`): models, fields, records and relations, read from the server at runtime.
- **The primitives** (`oom-ops`): one named operation per Odoo action. Each write is planned, approved, applied once through a journal, read back and recorded.
- **Some helpers to orchestrate** (`odoo-oom-tools`: `oom-mailshot`, `oom-accounts`): reference compositions of primitives for common jobs, kept thin.

# The calling program runs the work

The calling program is responsible for its workflows and for managing their execution: what to do, in what order, when to stop, when to retry, how to recover, and what to tell a person. This holds whether the caller is an application, a script or an agent. Only the caller knows how it is connected to the human or agent it serves, so only the caller can adapt to an exception well. Automating every exception inside OOM cannot be done, and trying creates more issues than it solves.

# What OOM does

- Does what Odoo was asked, through Odoo's own actions. A state is changed by its action, never written.
- Says exactly what is now true: what was written, what was read back, what Odoo answered, in Odoo's own words where it gave them.
- Says what it knows and no more. A claim is only made when it is read from the server or the journal, never inferred.
- Refuses what is unsafe or plainly wrong (an unapproved plan, an edited plan, a write over a change it did not make), with a stable code and a `fix:` line.
- Holds a row it cannot do, naming the fact that stops it. A hold is information for the caller, not a decision.
- Gives the caller the means to decide: a plan to read before approving, `--check`, the run registry, `revert`, and a way to close a run with a reason.

# What OOM does not do

- Decide for the caller. It does not choose what counts as done, what to archive instead of delete, which run a later run "really" meant, or what to do after a failure.
- Predict Odoo. When Odoo will refuse, OOM lets Odoo refuse and reports the answer plainly. It does not keep its own copy of Odoo's rules to refuse first.
- Guess. A heuristic about the server (which models are abstract, which packs cover which series) is a fact to read or something to leave unsaid.
- Grow a policy engine in a helper. A helper composes primitives for the common case. For an uncommon case it says what happened and stops, and the guide says what the caller can do.

# Testing a request against this

Every spec, try-out finding or filing is asked one question first: **is a fact missing, or wrong, or is OOM being asked to decide?**

- A missing or wrong fact is fixed: an unclear refusal, a field reported wrongly, an error that names the wrong cause.
- A request to decide is answered with a sentence in the guide on how the caller can do it with the primitives, or it is declined.
- A permission or a safety rule is the owner's to rule on.

Related: `docs/AGENT-GUIDE.md` section 1, `docs/specs/README.md`, and the containment ruling of 2026-10-15 (workflow and business rules go in tools, never in operations).
