---
title: "sbom-44: a bill of materials with every release, and bounded input from outside"
subtitle: "scripts/sbom.sh writes a CycloneDX file into dist/ at release; the files OOM parses from outside callers are bounded in size"
brand: plain
---

Read first: `docs/specs/README.md`; `scripts/release.sh`; `/srv/projects/billing/scripts/sbom.sh` (the seed shape) and `/srv/projects/ctrl-exec/core/sbom.json` (the CycloneDX shape used in the house; read only); `lib/Odoo/Ops/Rows.pm`, `lib/Odoo/Ops/Source.pm`, `packs/recon/lib/Odoo/Pack/Recon/PartnerCompare.pm`, `packs/credit/lib/Odoo/Pack/Credit/Common.pm` (where CSV and JSON from outside are read); `lib/Odoo/JSON.pm`; `lib/Odoo/Ops/Core/Doctor.pm`.

Why now: a check on 4 November 2026 found open advisories against the installed trixie versions of `libtext-csv-xs-perl` 1.60 (eight: memory exhaustion, a use-after-free, record splitting), `libcpanel-json-xs-perl` 4.39 (seventeen, fixed upstream in 4.80), `libdbi-perl` 1.652 (five), `libtemplate-perl` 2.27 (`Template::Plugin::HTML`), `perl` 5.40.1 and `libxml2`. None has a fix in trixie yet. OOM parses CSV from counterparties (`recon.partner_compare` takes a partner's own statement) and JSON and CSV files from callers, so the bounded-input part is the mitigation OOM can make itself; the package upgrade is the host's.

# S-1: `scripts/sbom.sh`

Offline, from the worktree root: reads the binary stanzas of `debian/control` (the three packages, their `Depends` and `Recommends`), the installed version of each from `dpkg-query`, perl itself, and the C libraries the XS modules bind (`libxml2`, `libssl3t64`, `libexpat1` where present, from `dpkg-query -W -f '${Depends}'` of the module package), and writes `dist/sbom-<version>.json` in CycloneDX 1.6 (the ctrl-exec file is the shape: metadata component = `libodoo-oom-perl` at the changelog version, one component per package with `purl` `pkg:deb/debian/<name>@<version>?distro=trixie`, the three OOM packages as components with their licence from `debian/copyright`). A text form on stdout as the billing script prints. No network. `release.sh` calls it after the build; `t/47` or a new offline test checks the script exists, runs, and the file validates against the shape (keys present, one component per dependency, versions non-empty).

# S-2: bounded input from outside

Every place OOM parses a file or body that an outside party can supply gets a size bound before the parser sees it: a CSV read by `Rows.pm` and `Source.pm` (imports, mappings), the counterparty statement in `recon.partner_compare`, the credit pack's reads, a JSON file given with `--set @file` or a `rows` parameter. The bound is a config key (`max_input_bytes`, default 64 MiB; the number is a starting point, say in the commit why that one) with a per-operation override where an operation already takes one; a file over the bound is `refused/input-too-large` naming the size and the bound, before any byte is parsed. Record the refusal code where t/47 says. A row count bound is not asked. Offline tests with a file one byte over.

# S-3: the doctor names the parser versions

`doctor` reports the JSON backend already. Add one `deps` line: the installed versions of `Text::CSV_XS`, the JSON backend, `XML::LibXML` with its `libxml2` runtime version (`XML::LibXML::LIBXML_RUNTIME_VERSION`), `IO::Socket::SSL` with its OpenSSL version, and `Template`. Facts only; no judgement of them (OOM does not keep an advisory list). `ODOO_OOM_JSON=pp` already exists for choosing `JSON::PP`; say in `docs/OPS.md`, beside it, that it is the switch to use when the XS backend is under an advisory.

# Tests and documentation

- Offline tests in `t/173-sbom44.t` (the three items; `sbom.sh` run into a temporary dir). No live test.
- The full offline suite passes (`./scripts/run-tests.sh --summary`), t/47 included.
- `docs/OPS.md` for the config key, the refusal and the doctor line; `docs/AGENT-GUIDE.md` only where an existing line changes (cap 988 lines, at the cap now); `debian/changelog` under the open 0.44 entry.
