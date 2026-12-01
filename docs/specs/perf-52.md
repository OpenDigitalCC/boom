---
title: "perf-52: a key login pays no password hash"
subtitle: "From perf-51's Q-5 (docs/TEST-RESULTS.md, 2026-12-01): on Odoo 18 a key call whose worker has not cached the check pays the user's 600,000-round password hash first, about 1 s. The owner, 01/12/2026: do it now, before clients use boom directly; disruptive changes are acceptable"
brand: plain
---

Read first: `docs/specs/README.md`; `docs/PURPOSE.md`; the perf-51 entry of `docs/TEST-RESULTS.md` and its `docs/MAPPER-SPEC.md` section 9 rows; `lib/Odoo/Ops/Core/User.pm` (actions `create`, `password`, `api-key`, `groups`); `bin/oom-accounts` and `lib/Odoo/Tools/Accounts.pm` (`provision`, `probe`, `rotate`); `lib/Odoo/Transport.pm`, `Transport/JSONRPC.pm`, `Transport/JSON2.pm`, `Transport/Session.pm`; `bin/oom-ops` (`doctor`). Odoo source: `git -C /srv/projects/odoo/OCB show <series>:<path>` (16.0, 17.0, 18.0, 19.0; the working tree is 19.0, never check out or modify it).

# Why

perf-51 read on Odoo 18.0:
- `/jsonrpc` reaches `res.users.check`, which is cached per worker (`ormcache('uid','passwd')`).
- On a miss, the check verifies the user's own password hash first (pbkdf2, `MIN_ROUNDS` 600,000; about 1 s measured). Only when that fails does it verify the API key (6,000 rounds, about 8 ms).
- Every boom login that only ever uses a key still has a password, because a key is minted by signing in with one. So every call that lands on a worker without the cached check pays about 1 s.
- Cache misses are frequent: workers recycle, and the cache is cleared hundreds of times an hour on a busy day.

The owner wants this fixed now, while a disruptive change costs nothing.

# K-1: the facts first

Establish these on each series (16, 17, 18, 19), from the source and live on the lab instances. On 18 that is lab18, `/srv/projects/odoo/boomlab/sites/lab18.conf`, with the admin config `/srv/projects/odoo/boomlab/tmp/odoo-lab18/admin.conf`. For 16, 17 and 19 use the demo instances `docs/specs/README.md` lists, with the configs under `/srv/projects/odoo/boom/tmp/`. Write each as a MAPPER-SPEC section 9 row with its grade.

1. **The order of the credential check.** Does `_check_credentials`, or the series' equivalent, verify the password hash before the key on every series? What does it do with a user whose stored password is empty or NULL: a fast refusal, or a hash of the empty string?
2. **Clearing a password through the public ORM.** Can it be emptied by Odoo's public ORM and nothing else?
   - for example, `write({'password': False})` or `''` as an administrator;
   - or a public method of `res.users`, or a wizard (`change.password.wizard`, `change.password.user`).

   What is stored afterwards: NULL, empty, or a hash of the empty string? Check it by the cost of the next cold key check and by `_check_credentials`'s behaviour, **never by SQL**. A user whose password was cleared must still authenticate with its key, and must be refused with any password.
3. **The bearer route.** On 18 (and 19), which routes accept `auth='bearer'`? Can `execute_kw`, or a `call_kw` equivalent, be reached with `Authorization: Bearer <key>`? Does that path skip the password hash and the per-worker cache? 19 has `/json/2`, which boom already supports as `transport = json2`; say whether it skips the hash.
4. **What a cleared password breaks.** The web sign-in (it should refuse, which is wanted for a service or connection login), `oom-accounts probe`, `rotate` (minting a new key needs a sign-in), and anything else boom does with the login's password.

If K-1.2 finds no public ORM path on a series, do not use SQL, `sudo` tricks or a private method. Record the fact. On that series, K-2's key-only state is not available, and K-3 is the answer there if it exists.

# K-2: key-only logins

Build what K-1 allows:

1. **`core.user` gains an action `key-only`.** For a login that holds an API key, it clears the password through the public path K-1.2 found.
   - It refuses (hold `no-key`) when the login holds no key, because a login with neither would be locked out.
   - Its plan names what it makes impossible: web sign-in and minting a key with a password.
   - It cannot be reverted except by setting a password, so the plan says so.
2. **Minting a key for a key-only login.** `rotate`, and `api-key` on a key-only login, set a fresh random password (0600 file, never printed), mint the key, revoke the old one, and clear the password again. All of this is one plan, one run.
3. **`oom-accounts provision` defaults.** An account whose role is a connection or service login (the accounts file's `kind` or role; check what the file has, and add a field if needed) ends key-only by default. This is the disruptive change the owner accepts. A person's login keeps its password. Document the field and the default in the tools guide.
4. **Probing.** `oom-accounts probe` and `oom-ops doctor`:
   - report a key login that still has a password (`key login with a password: about 1 s per cold check (perf-52)`), at warning level;
   - report key-only as `ok`;
   - read this through the public API only. If the password's presence cannot be read without SQL, report that instead and probe by timing two cold checks.

# K-3: the bearer route, where it skips the hash

If K-1.3 finds that a bearer route on 18 reaches the ORM without the password hash:
- give boom a transport for it, as `JSON2` is for 19, chosen by `transport = <name>` in the config;
- keep `jsonrpc` working;
- report it in `doctor`;
- prove it on lab18 with the existing live tests that run over a transport;
- measure a cold key check over it.

If no such route exists on 18, say so and build nothing here.

# K-4: measure and record

On lab18, as the connection login (`lzlab-connection@lab18.local`, key file `/srv/projects/odoo/boomlab/tmp/odoo-lab18/connection.key`), with perf-51's bench `scripts/bench-inprocess.pl`, measure the cold key check (the perf-51 method: a read-only `odoo shell` timing, or calls that land on cold workers):
- before;
- after K-2 on a **copy** login (make `lab-keyonly@lab18.local` for this; do not change the lab's own logins, the BOOM Lab owner does that);
- over K-3's transport if built.

Record everything in `docs/TEST-RESULTS.md`, under load stated.

# Tests and proof

- Offline:
  - `core.user key-only` (planned, held without a key, the plan's words);
  - `rotate` on a key-only login (password set, key minted, old revoked, password cleared, one run);
  - the provision default;
  - the doctor and probe lines;
  - K-3's transport against the fake if built.
- Live on lab18 with the copy login, and on 16 or 19 where K-1 allows.
- The full offline suite passes, with each JSON encoder.

# Documentation

- `docs/OPS.md`: `key-only`, the cost it removes and what it breaks.
- The tools guide: provision defaults and the role field.
- `docs/MAPPER-SPEC.md` section 9: K-1's facts.
- `docs/TEST-RESULTS.md`.
- `debian/changelog`: a new 0.52 UNRELEASED entry on top.

# Out of scope

- Changing the cluster (workers, `max_requests`, cache clears). perf-51 ranked those for the cluster owner.
- Changing the BOOM Lab's or any project's logins. Their owners adopt key-only with the new tools.
- Any SQL, and any change to Odoo's code.
