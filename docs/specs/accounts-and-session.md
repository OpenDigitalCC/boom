---
title: "oom-accounts, and two session asks"
subtitle: "A tool that provisions, proves, rotates and hands over accounts on an instance through core.user; the groups a session holds; a named fault for a login that opened no session"
brand: plain
---

# Where this comes from

On 2026-10-13 four test accounts per series were made for lazysite by hand: secrets generated into 0600 files, three `core.user` runs (create; password + api-key + deactivate; a re-mint when 19 capped the key at 90 days), two-factor turned on through `odoo shell` because `totp_secret` is NO_ACCESS over RPC, a probe script proving each account from the consumer's side, and a hand-over file naming logins, URLs and secret-file paths. The owner's words: "seems like a tool that uses the oom would be useful for managing accounts". The scripts of that session are the reference: `tmp/lazysite-accounts-*.{sh,jsonl}`, `tmp/lazysite-accounts-probe.pl`, `tmp/lazysite-totp-enable.py`, and the reply `/srv/projects/lazysite/inbox/2026-10-13-test-accounts-on-the-local-odoo-16-and-19.md` (read them; they are not code to copy). Also lazysite's filing `inbox/2026-10-13-lazysite-asks-for-a-groups-read-and-a-no-session-fault.md` (two asks, answered here). Read `lib/Odoo/Ops/Core/User.pm`, `t/35-core-user.t`, `t/35-core-user-live.t`, `Odoo::Transport::Session`, `Odoo::Client` (`web_session`, `verify_credentials`), `Odoo::Error`, `docs/MAPPER-SPEC.md` section 7 and 9.

# oom-accounts

A CLI in `bin/oom-accounts` (packaged beside `oom-ops`, with a man page as `debian/rules` makes for `oom-ops`) over one YAML file describing the accounts an instance should hold, driven through `core.user` plans that are approved and applied in order:

```yaml
# accounts.yaml
secrets_dir: /srv/projects/odoo/oom/tmp/lazysite       # 0700; one 0600 file per secret, named <login>.<kind>
accounts:
  - login: lazysite-connection@oom.example
    name: lazysite connection (service)
    kind: internal
    groups: [sales_team.group_sale_salesman]
    password: generate              # generate | keep | file:<path>
    api_key: { name: lazysite connection key, duration: 90 }
  - login: lazysite-person@oom.example
    name: lazysite test person
    groups: [sales_team.group_sale_salesman]
    password: generate
  - login: lazysite-totp@oom.example
    name: lazysite test person (two-factor)
    groups: [sales_team.group_sale_salesman]
    password: generate
    two_factor: on
  - login: lazysite-disabled@oom.example
    name: lazysite disabled person
    password: generate
    active: false
```

Subcommands, each a plan the person sees before anything is written (the tool prints `core.user`'s buckets and asks for confirmation unless `--yes`; it approves and applies through `Odoo::Ops::Runs` and the Runner like `oom-ops` does, never with `approval = none`):

- `provision --conf C --accounts F`: stage 1 creates missing users; stage 2 sets passwords (generating secrets into `secrets_dir` where `generate` and no file exists yet; `keep` leaves an existing file's password alone), mints keys where `api_key` is given and the key file is absent, turns two-factor on or off, sets `active`. Each stage is one `core.user` run; a stage with nothing to do is skipped. Re-running is quiet (every row `unchanged`).
- `probe --conf C --accounts F`: for every account, what it can do, proven from the consumer's side and printed without secrets: the connection by key (uid, administrator yes/no, `check_access_rights` for read/create/write/unlink on a `models:` list from the file, default `product.product sale.order sale.order.line res.partner`), the sign-in over the web session (signed in / refused with the category and - for two-factor - the named fault below), the key's expiry. Exit 1 when any account does not behave as the file says (a `password` account that cannot sign in, a `two_factor: on` account that can, an `active: false` account that can).
- `rotate --conf C --accounts F --login L [--password] [--api-key]`: a new secret into a new file (the old file kept as `.previous` until `--forget`), the key re-minted and the old one revoked where the series lets the user revoke its own (19: an administrator cannot remove another user's key over RPC - "No group currently allows this operation" - so revocation runs as the user over the web session; record the fact per series).
- `handover --conf C --accounts F [--for lazysite]`: writes the hand-over sheet (house markdown, the shape of the 2026-10-13 reply): URL, database, CA file, each login with its rights summary from the last probe and the secret-file paths. Never a secret value.
- `list --conf C --accounts F`: the accounts as Odoo has them against the file: present / missing / extra, active, two-factor, keys with expiry.

# core.user gains two-factor

`two_factor: on|off` as a `core.user` action `totp`: on, through Odoo's own wizard as the user (`auth_totp.wizard` created over the user's web session with the user's password for the identity check - the same path `api-key` uses - then `enable` with a code computed from the wizard's secret: TOTP per RFC 6238, HMAC-SHA1 from `Digest::SHA`, 30-second step, 6 digits; base32 decode written in the module, no new dependency), which proves the flow a real person goes through; the secret is then forgotten by the tool (the account exists to be refused a password-only sign-in). Off: `action_totp_disable` (the user, or an administrator where the series allows). Per series, record which models and methods exist (`auth_totp.wizard`, `res.users.totp_secret` NO_ACCESS, `totp_enabled`) in section 9. The `odoo shell` route is not used.

# The two session asks

1. `Odoo::Client->session_groups` (and `Odoo::Ops::Core::Whoami`, a read operation `core.whoami` returning the identity plus `groups`): the groups of the user whose session is carried, as `[ { id, name, xmlid? } ]` sorted by name, through `res.users` read of `groups_id` (to 18) or `group_ids` (19) - the field chosen from `fields_get`, never guessed - under the Guard's base scope; an empty list for a user with none; the group names from `res.groups` `full_name`/`display_name` as the series offers. Live on 16, 18 and 19 for a person and for the portal user (whose read of `res.groups` may be refused: then the answer is the empty list with `groups_readable: 0`, not a fault).
2. `Odoo::Error->is_no_session`: true exactly for the error `Odoo::Transport::Session::authenticate` throws when the credentials were accepted and no session was opened (two-factor); its `fault_category` becomes `second_factor` (a new category in `Odoo::Error`'s map, documented in MAPPER-SPEC section 3), so a consumer tells it from a wrong password (`credential`) without reading the message. Live on 16 and 19 against the `lazysite-totp` account (it exists on both; its password file is `/srv/projects/odoo/oom/tmp/lazysite-<series>-totp.password`).

# Tests and documentation

Offline: `t/38-accounts.t` (the tool's stages over the fake, secrets written 0600 into a tempdir and never printed - grep the output; probe exit codes), `t/39-totp.t` (the TOTP computation against RFC 6238's test vectors, the wizard flow on the fake), `t/40-session-groups.t`. Live: `t/87-accounts-live.t` (gated like `t/35-live`): provision the file above under a fresh stamp on 16 and 19, probe, rotate the key, handover written, every account proven; the two session asks on both. Docs: `docs/OPS.md` (a section for the tool and the two session items), `docs/use-cases/lazysite.md` (one paragraph: how a site's accounts are provisioned and handed over), `docs/use-cases/headless-erp.md` (the portal section names `is_no_session`), MAPPER-SPEC sections 3, 7 and 9, TEST-RESULTS, the changelog (open `0.10 UNRELEASED` at the top if absent). Reply in place to the lazysite filing in `inbox/` ("Answered" section naming what shipped) and move it to `inbox/archive/2026-10-13-answered/`.

# Out of scope

OAuth, LDAP users, password policies, anything about the cluster's instance tool.
