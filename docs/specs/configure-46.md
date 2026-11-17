---
title: "configure-46: a chart of accounts on 17 to 19, for a named company"
subtitle: "core.configure loads a chart through the 17+ API, plans against the company it is told, and headlines a rename"
brand: plain
---

Read first: `docs/specs/README.md`; the filing `inbox/2026-11-17-configure-chart-template-fails-on-18.md` in `/srv/projects/odoo/inbox/` (refer to it by its date only; never copy an instance name, client name or path from it into the tree); `lib/Odoo/Ops/Core/Configure.pm` (`_plan_company`, the `chart` branch of `apply_custom`); its section in `docs/OPS.md` ("Configuration as code (`core.configure`)"); `docs/examples/configure.yaml`.

# The facts (checked 17 November from the stack images' sources)

On 17, 18 and 19 `account.chart.template.try_loading(self, template_code, company, install_demo=..., force_create=True)` (18 and 19; 17 has no `force_create`) is a plain method, not `@api.model`. Over RPC the first positional argument is the record ids, so today's `call('try_loading', [code], company => id)` hands the code to `self` and Odoo answers `missing 1 required positional argument: 'template_code'`. The method takes `company` as an int or a record (it browses an int), returns at once when `company` is falsy, and guesses the template from the company's country when `template_code` is falsy. Record these in `docs/MAPPER-SPEC.md` section 9 (source, 17/18/19) and in a behaviour file for `account.chart.template` per series (make `behaviours/account.chart.template/<series>.yaml`; 17 from source, not probed).

# K-1: the chart call on 17 to 19

Call `try_loading` with an empty id list first and the template code second, `company` and `install_demo => false` as keywords. The row's value: `generic` stays `generic_coa`; any other value is a template code passed through (`us`, `be`, `fr`...); a new value `country` passes a false code so Odoo guesses from the company's country, and the plan says which country that is (read it; a company with no country holds `no-country`, naming the company). 16 keeps its module path unchanged. The read-back proves the company's `chart_template` is set and that the company has at least one `account.journal` (count, in the result), so "loaded" means journals exist, not only the field.

# K-2: an explicit company

The `company:` block takes a key `company` (a name or an id) naming the company the block acts on; the plan reads and writes that company and no other. When the key is absent: with one company on the instance, that company (today's behaviour); with more than one, refuse `refused/company-ambiguous`, naming the companies (name and id), and say to add `company:`. A name matching no company is `unknown-record`, more than one is `usage`, as `_lookup` does. Wherever configure acts on a company today besides this block (settings, users' company, anything reading `res.users.company_id`), check whether it follows the same choice; if a section cannot (settings are `res.config.settings`, which acts on the user's current company), the plan says so plainly and the section refuses with `company-ambiguous` under the same rule, rather than silently writing the user's company. Do not switch the user's company to reach another one.

# K-3: a rename says so in the headline

A plan whose `company` write changes `name` puts the rename in its headline line (old name and new name), not only in the field diff. Follow how other plans headline a notable change; if there is no such mechanism, add the line with `$plan->note` at the top and test that the printed plan's first lines carry it.

# K-4: chart loading as an action

Add `account.chart.template` `try_loading` to the behaviour file as an action a caller may run through `core.action` (its arguments, that it is not revertable, that it needs an administrator), if `core.action` can carry a call with an empty id list and a keyword company; if it cannot without new machinery, record the fact in the behaviour file and the report instead and do not build the machinery.

# Tests and documentation

- Offline: `t/176-configure46.t` on the fake: the call shape on 17+ (empty ids, code, company keyword) and on 16; `country` with and without a country; two companies with and without `company:`; a rename in the headline; the journal count in the read-back.
- Live: `t/177-configure46-live.t`, gated like `t/95`-`t/99`, on 18 and 19 (16 for the unchanged path): make a stamped second company with a country through `core.make` (or the nearest op) with no chart, run `core.configure` with `company: <stamped name>` and `chart: generic` (and one run with `chart: country` on a company whose country has a template), prove journals exist for that company and none were made for the first, and prove a plan without `company:` is refused on that instance. Record runs in `docs/TEST-RESULTS.md`.
- `docs/OPS.md` (the configure section: `company`, `chart` values, the refusal), `docs/examples/configure.yaml` (a `company:` key), the refusal code table if it lists codes, `debian/changelog` (open 0.46 entry: add bullets under it), POD in the shape of its neighbours.
