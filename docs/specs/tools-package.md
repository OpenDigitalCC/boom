---
title: "The tools package: workflow and business rules live beside OOM, not in it"
subtitle: "A second binary package, odoo-oom-tools, from the same source: oom-accounts moves there, oom-mailshot is born there"
brand: plain
---

# Where this comes from

The owner, 2026-10-15: "keep oom contained, workflow and business logic in tools or helpers, which can still be packaged." OOM is the mapper, the operations layer (model primitives that plan, apply, journal, read back) and its CLI. A tool composes those primitives into a workflow and carries the rules a business wants: which step comes first, what must be true before a send, what a person is shown, when the three-command loop can collapse into one call. `oom-accounts` (0.10, `docs/specs/accounts-and-session.md`) is already such a tool; it ships inside `libodoo-oom-perl` only because there was nowhere else. This piece makes the place.

Read first: `docs/specs/README.md`; `debian/control`, `debian/rules`, `debian/libodoo-oom-perl.install`, `.docs`, `.manpages`; `bin/oom-accounts` and `lib/Odoo/Accounts.pm` (the shape of a tool: a thin script over a library module that uses `Odoo::Ops::Config`, the registry, `Odoo::Ops::Runs` and the runner); `docs/specs/mailing.md`, `docs/specs/mailing-2.md` (the primitives the mailshot tool composes; `mailing.send` no longer carries the test-before-send rule, and `Odoo::Ops::Runs` has the method that finds an applied `mailing.test` run for a mailing); `docs/specs/cli-ergonomics.md` (the result shapes a tool reads: `created`, `nothing_to_apply`, notes, `fix`); `docs/use-cases/mailshot.md` (the run-book and the friction list, items 11, 15, 16 in particular).

# The package

`debian/control` gains a second binary package:

```
Package: odoo-oom-tools
Architecture: all
Depends: ${misc:Depends}, ${perl:Depends}, libodoo-oom-perl (= ${binary:Version})
Breaks: libodoo-oom-perl (<< 0.13)
Replaces: libodoo-oom-perl (<< 0.13)
Description: workflow tools over the Odoo object mapper (OOM)
 Command-line tools that compose OOM's operations into workflows and
 carry the rules a business wants around them: oom-accounts
 (accounts and roles for an external application) and oom-mailshot
 (a mailing from contacts to progress). OOM itself stays the mapper
 and the primitives; what a tool decides, a tool says.
```

`odoo-oom-tools.install`: `bin/oom-accounts`, `bin/oom-mailshot` to `usr/bin/`; `lib/Odoo/Tools/` (the tools' own modules; `Odoo::Accounts` moves to `Odoo::Tools::Accounts` with a one-line compatibility stub `Odoo::Accounts` that loads it and warns once, kept for one release) to `usr/share/perl5/`. `odoo-oom-tools.manpages`: `debian/oom-accounts.1`, `debian/oom-mailshot.1` (POD in the scripts, built as `oom-ops.1` is). `libodoo-oom-perl.install` and `.manpages` lose the accounts lines. The deb build (`dpkg-buildpackage -us -uc -b`) produces both; `tmp/build-deb.sh` in the main checkout moves both into `dist/` (you cannot edit the main checkout's tmp/: say in your report what the script must change). lintian clean for both. `t/00-load.t` loads the tools' modules; the install-in-a-clean-container check (`tmp/deb-install-test.sh`, read it in the main checkout) must install both debs: write the new version of that script into your worktree's `tmp/` and name it in the report.

# oom-mailshot

A script over `Odoo::Tools::Mailshot`, in the voice of `oom-accounts`: `oom-mailshot <command> --conf <ops conf> [options]`. Every write goes through the same primitives, plans, run registry, approval gate and journal as `oom-ops`; the tool adds the order of steps, the rules, and the one-call convenience. Commands:

- `audience --list <name|id>`: `mailing.lists` and `mailing.contacts` for one list, printed as a short table (name, email, state) with the counts the run-book explains (subscriptions, reachable, opted out, blacklisted). `--json` for an agent.
- `prepare --list <name> --contacts <csv> --subject <s> --body <html file> [--from] [--reply-to] [--schedule]`: `mailing.subscribe` then `mailing.create`, each planned, approved and applied in one go when the config allows (`approval = self` in the ops config, or `--yes`; without either the tool stops after planning and prints the `oom-ops approve` and `apply` lines for a person); prints the ids created (list, contacts, mailing) and the mailing's reachable audience; a second `prepare` with the same subject and list finds the existing draft and updates it (the `exists` hold's id), saying so.
- `test --mailing <id> --to <addresses>`: `mailing.test`, then reads the catcher when the config names one (`mailcatcher = http://127.0.0.1:8025` in the ops config, optional) and prints the subject, from, the first lines of the text part and the unsubscribe link found; without a catcher it prints `mailing.preview`'s rendering instead. Says plainly which it did.
- `send --mailing <id> [--now] [--max N]`: the rule lives here: refuses `untested` unless an applied `mailing.test` run for this mailing exists in the registry since the mailing was last written (`--force-untested` overrides and the run note records it); refuses over `max`; prints the audience and the plan notes; then `mailing.send`. With `--now` the mails go to the server in the call.
- `watch --mailing <id> [--until done|sent] [--timeout 300]`: polls `mailing.status` every few seconds until the state is reached or the timeout, printing each change of counters; exit 0 on reached, 1 on timeout, with the last status.
- `status --mailing <id> [--traces] [--queue]`: `mailing.status` as a table (and `--json`).
- `open-check --mailing <id> --email <addr>`: with a catcher, finds the recipient's caught mail, fetches its tracking image through the instance (the ops config's `url` and `ssl_ca_file`) and reads status back, so a tester can see `opened` move without a regular expression; says what it did.
- `cleanup --stamp <token> [--keep-sent]`: finds lists, contacts, blacklist rows and mailings whose names, emails or subjects carry the token, reverts or deletes what the primitives allow (drafts deleted, sent mailings archived unless `--keep-sent` keeps them live), reports what stayed and why (a sent mailing is kept as the record, item 11).

Every command prints `then:` lines naming the next command of the run-book, so a person or an agent is led through. `--json` everywhere an agent would read. Errors are the structured ones (`kind/code: message` and `fix:`) the CLI piece defines. The tool never prints a secret.

# Tests and documentation

Offline `t/46-mailshot-tool.t` on the mailing fixture: each command's plan and output, the `untested` refusal and `--force-untested`, `approval = self` and `--yes` against the gate, `prepare` finding the existing draft, `cleanup` keeping a sent mailing, `watch` reaching `done` on a fixture that advances. Live `t/83-mailshot-tool-live.t`, gated like `t/85`, on 16 with the catcher: the whole run-book through the tool under a fresh stamp, then `cleanup`; counts in TEST-RESULTS. `t/38-accounts.t` and `t/87` still pass after the move. Docs: `docs/use-cases/mailshot.md` gains a "With the tool" section before the friction list (the same seven steps as seven commands), `docs/OPS.md` gets a short "Tools" section pointing at the tools' own POD, `docs/USAGE.md` the install line for both packages, `README.md` the two-package shape, `debian/changelog` under `0.13 UNRELEASED` (your own bullet). `matrix.yaml`: tool rows `mailshot.*` for each command, live on 16, not probed elsewhere (`t/43` has the `tool` kind).

# Out of scope

An MCP server (a consumer of the tools and primitives, its own project); moving `oom-ops` (it is OOM's CLI and stays); any new primitive (ask for one in the report if the tool needed one it did not have).
