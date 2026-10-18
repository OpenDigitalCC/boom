---
title: "Caching common data in OOM: options with numbers"
subtitle: "Measured on the local Odoo 18 with Odoo under load, for the owner to rule on. 2026-10-17. Specification docs/specs/caching-1.md; the filing is inbox/2026-10-17-explore-caching-common-data.md"
brand: plain
---

> **Ruled by the owner 2026-10-18:** see the rulings at the end of this paper.

# The answer

::: widebox
Cache the reads that name rarely-changing data (products, prices, countries, taxes, locations, a model's `fields_get`) in a local file store keyed by login, and keep it true with a short-lived shared change signal (method `sigs` below): one check of the model's newest `write_date` per two seconds for all processes. Leave stock, reservations and order state live, as the filing says. The measured gain grows as Odoo slows: at 16 concurrent callers the shop workload ran 4.6 times faster than uncached with Odoo as it is, and 7.3 times faster with Odoo held to a quarter of its CPU. The price is a staleness bound the caller chooses and sees on every answer.
:::

What is for the owner to rule on is at the end (section 9). Nothing here is built into OOM. The prototype and the harness are in `scripts/` on branch `build/ca1` and are not in any package.

# What was measured

Odoo 18 on the local cluster, database `demo18`, through the TLS proxy, the container `odoo-cluster-odoo18-a-1` (shared with hr18 and demo18). Its normal limits are 2.0 CPUs, 4 GiB of memory, no block-I/O weight. The harness `scripts/cache-bench.pl` replays two named workloads through `Odoo::Ops::Context`, so each call goes through the guard and is counted.

```datatable
columns: Workload | Pages (one pass of each) | Reads
widths: 2.4cm | 4.6cm | X
bold: 1
---
Shop | category page; product page; checkout | product list of a category with prices (60 rows); one product with attribute lines, variants, attribute values and optional products (the "alternative" field of the filing is not installed on this instance, so the optional-products field stands in); countries (250) and the states of one country; sale taxes; stock availability of a variant (live)
Warehouse | lot scan; package scan; picking page | a lot by name, then its quants (live); a package by name, then its contents (live); internal locations; one picking, its moves and its move lines (live)
```

The shop catalogue is 80 stamped products and one shirt with nine variants, added for the measurement under the stamp `ca1-1018` and removed afterwards (a count of zero was read back). Product choices follow a skewed popularity (the first products are asked for most), so hit rates depend on that choice; a larger catalogue with the same shape holds more distinct keys and warms more slowly. The warehouse side uses the 14 lots, 10 packages and 35 pickings already on the instance.

## The windows

Each constrained run sat inside one window in which the container's CPU limit was lowered with `docker update --cpus` and put back by a trap. The window script is `scripts/cache-window.sh`. The database container was never touched and nothing was restarted. The originals, read with `docker inspect` before the first change: `NanoCpus 2000000000` (2.0 CPUs), `Memory 4294967296`, `MemorySwap 8589934592`, `BlkioWeight 0`, no CPU quota or shares.

```datatable
columns: Label | Start–end (UTC, 2026-10-17) | Limit | Content | Restored
widths: 2.2cm | 3.6cm | 2.4cm | X | 2.2cm
bold: 1
---
unconstrained | 12:32:11–12:42:25 | none (2.0 CPUs) | all phases, both workloads | n/a
c10-shop | 12:42:48–12:47:59 | 1.0 CPU | shop, one caller and 1/4/16 callers | yes
c10-wh | 12:47:59–12:52:54 | 1.0 CPU | warehouse, same | yes
c10-mix | 12:52:54–12:55:00 | 1.0 CPU | writer mix, staleness, membership | yes
c05-shop | 12:55:00–13:01:14 | 0.5 CPU | shop, same as c10-shop | yes
c05-wh | 13:01:14–13:06:51 | 0.5 CPU | warehouse | yes
c05-mix | 13:06:51–13:09:43 | 0.5 CPU | writer mix, staleness, membership | yes
blkio100 | 13:09:45–13:10:29 | blkio weight 100 | shop, one caller, none and ttl only | no, see below
```

The last window, `blkio100`, left a difference that is not put back. `docker update --blkio-weight 0` is how the script restores the original, and Docker reads a zero in an update as "leave unchanged", so the container still carries `BlkioWeight 100` (cgroup `io.weight` 910 against a default of 100) and the CPU limit is back to 2.0. A direct `docker update` to correct it was refused by this session's permission check, and a restart is out of bounds, so the owner needs to decide: the weight can only be reset by recreating the container, or lowered by another `docker update --blkio-weight` to a value near the default. The effect on the other users of the container is a higher share of block I/O, which nothing observed showed to matter. Lesson for the script: apply a block-I/O weight only with the owner's agreement, since the API has no way back to unset.

The cgroup confirmed each CPU limit (`cpu.max` read 100000 and 50000 per 100000 microseconds). The I/O weight took effect (`io.weight` read 910 afterwards) and changed nothing that could be seen: Odoo's reads are served from the database container, whose I/O was out of bounds, and the Odoo container's own disk use during these reads is negligible. No device read or write limit was set, for the same reason. I/O contention at the database is therefore not measured here.

Two things limit how far the constrained numbers can be trusted:

- A sibling agent ran live tests on hr18 in the same container. Several windows began with the container already at 49 to 64 per cent of a CPU (`windows.log` records the reading before and after each window). Its load was lighter in the unconstrained run (0 per cent at both ends).
- The writer mix and staleness phases under constraint are small samples (as few as 13 scored reads and 0 to 7 writes); treat their figures as direction only.

Every number below is in `docs/reviews/caching-options-2026-10-data/` (the JSON of each run, `windows.log`, `fields-get.txt`). `scripts/cache-bench.pl --report <file>` prints the tables.

# The cost of one call, and why it shapes everything

A read of two tax rows (600 bytes) takes 57 ms. Reading 60 products with eight fields (15 KB) takes 86 ms. Reading 250 countries (26 KB) and one country's states takes 130 ms for two calls. A call costs about 50 to 60 ms before any payload, and that floor does not move when Odoo's CPU is cut: one caller's whole shop pass took 631 ms unconstrained, 677 ms at 1.0 CPU and 654 ms at 0.5 CPU. The CPU limit shows only when callers compete for it (section 4).

Two consequences follow:

- A method that makes one cheap call to check the data costs as much as the read it avoids, when the read is small. Saving bytes does not save time.
- Only a read that makes no call at all, or a check shared by many callers, saves latency.

# The numbers

## One caller, warm cache

Median and 95th percentile of a whole pass, with the RPC calls and bytes received per pass. The cache was warmed with eight uncounted passes first. `hit` is hits over cacheable lookups; the live reads are never counted. Methods are defined in section 6.

```datatable
columns: Workload and Odoo | Method | Median ms | p95 ms | RPC per pass | Bytes per pass | Hit
widths: 3.4cm | 1.6cm | 1.8cm | 1.8cm | 2cm | 2.2cm | 1.4cm
bold: 1
---
Shop, 2.0 CPUs | none | 631 | 833 | 10.7 | 47,220 | -
 | ttl | 322 | 386 | 4.2 | 1,469 | 65%
 | wd | 634 | 812 | 12.0 | 18,110 | 82%
 | sig | 651 | 821 | 12.1 | 1,491 | 78%
 | sigg | 649 | 676 | 9.8 | 1,509 | 70%
 | sigs | 351 | 555 | 4.9 | 1,241 | 66%
Shop, 1.0 CPU | none | 677 | 1,123 | 10.8 | 45,123 | -
 | ttl | 338 | 395 | 3.8 | 1,033 | 69%
 | sigs | 322 | 530 | 5.2 | 904 | 67%
 | sig | 725 | 1,809 | 12.2 | 3,712 | 77%
Shop, 0.5 CPU | none | 654 | 1,008 | 10.5 | 44,301 | -
 | ttl | 335 | 392 | 3.8 | 839 | 70%
 | sigs | 263 | 437 | 4.2 | 619 | 79%
 | sig | 560 | 856 | 11.5 | 2,286 | 84%
Warehouse, 2.0 CPUs | none | 444 | 689 | 8.2 | 5,310 | -
 | ttl | 316 | 394 | 5.8 | 1,498 | 75%
 | sigs | 295 | 443 | 6.0 | 1,510 | 75%
 | sig | 462 | 516 | 8.8 | 1,716 | 75%
Warehouse, 0.5 CPU | none | 451 | 635 | 8.2 | 5,262 | -
 | ttl | 336 | 405 | 5.7 | 1,514 | 78%
 | sigs | 301 | 458 | 6.0 | 1,393 | 83%
 | sig | 456 | 512 | 8.8 | 1,667 | 72%
```

The check-per-read methods (`wd`, `sig`) leave the time of a single caller unchanged and cut the bytes by 56 to 97 per cent (`wd` keeps more, because its check returns an id and a date for every row: 14 KB for the 250 countries). The methods that skip the call (`ttl`, `sigs`) halve the shop pass and cut the warehouse pass by about a third. The warehouse gains little because most of its reads are the live ones: a lot scan is one cacheable lookup and one live read of quants.

## Per read, shop, unconstrained

Median ms and RPC calls per read (the full tables for every window are in the data files).

```datatable
columns: Read | none | ttl | wd | sig | sigs
widths: 3.6cm | 2.4cm | 2.4cm | 2.4cm | 2.4cm | 2.4cm
bold: 1
---
product list (60 rows) | 86 ms, 1.0 | 12 ms, 0.1 | 63 ms, 1.0 | 59 ms, 1.0 | 11 ms, 0.2
product detail (5 reads) | 230 ms, 4.5 | 217 ms, 3.0 | 261 ms, 6.0 | 303 ms, 6.0 | 223 ms, 3.3
countries and states | 130 ms, 2.1 | 19 ms, 0.1 | 134 ms, 2.0 | 109 ms, 2.1 | 19 ms, 0.2
taxes | 57 ms, 1.0 | 0 ms, 0.0 | 51 ms, 1.0 | 51 ms, 1.0 | 0 ms, 0.1
stock availability (live) | 76 ms, 1.0 | 69 ms, 1.0 | 67 ms, 1.0 | 68 ms, 1.0 | 72 ms, 1.0
```

The product detail page gains least: its random product choice has a long tail of keys, and four of its five reads are on other models. `sig` there makes more calls than no cache, because it checks each model once per request and fills what it has not seen.

## Many callers

Passes per second reached by 1, 4 and 16 concurrent callers, each running for five seconds after a four-second uncounted warm-up. The 95th-percentile pass time at 16 callers follows in brackets (ms).

```datatable
columns: Workload and Odoo | Method | 1 caller | 4 callers | 16 callers (p95 ms)
widths: 3.6cm | 1.8cm | 2.2cm | 2.2cm | 4cm
bold: 1
---
Shop, 2.0 CPUs | none | 1.38 | 5.20 | 7.78 (5,314)
 | ttl | 4.38 | 24.86 | 55.20 (890)
 | wd | 1.37 | 5.53 | 14.27 (1,473)
 | sig | 1.37 | 5.61 | 14.08 (1,744)
 | sigg | 1.60 | 7.39 | 18.11 (1,538)
 | sigs | 3.07 | 20.56 | 35.45 (999)
Shop, 1.0 CPU | none | 1.34 | 4.73 | 4.34 (9,824)
 | ttl | 3.80 | 15.77 | 26.05 (1,403)
 | wd | 1.25 | 2.65 | 7.97 (2,482)
 | sig | 1.31 | 5.23 | 9.16 (2,569)
 | sigg | 1.55 | 6.71 | 6.05 (5,500)
 | sigs | 3.00 | 14.13 | 18.29 (1,491)
Shop, 0.5 CPU | none | 1.38 | 3.60 | 1.53 (18,599)
 | ttl | 3.85 | 17.78 | 17.61 (1,800)
 | wd | 1.25 | 4.77 | 5.70 (3,271)
 | sig | 1.37 | 5.89 | 6.60 (3,010)
 | sigg | 1.58 | 6.49 | 7.42 (2,826)
 | sigs | 2.97 | 14.09 | 11.14 (2,484)
Warehouse, 2.0 CPUs | none | 2.09 | 7.47 | 11.72 (4,778)
 | ttl | 3.22 | 13.56 | 32.22 (661)
 | wd | 2.20 | 9.56 | 31.00 (589)
 | sig | 2.25 | 9.76 | 24.25 (778)
 | sigs | 3.18 | 14.10 | 38.62 (551)
Warehouse, 1.0 CPU | none | 2.09 | 6.00 | 4.80 (9,924)
 | ttl | 3.17 | 11.54 | 19.18 (1,198)
 | wd | 2.08 | 7.83 | 13.59 (1,500)
 | sig | 2.08 | 8.70 | 11.42 (3,162)
 | sigs | 2.81 | 9.88 | 14.59 (1,622)
Warehouse, 0.5 CPU | none | 2.04 | 6.00 | 2.17 (18,121)
 | ttl | 3.24 | 11.90 | 15.74 (1,805)
 | wd | 2.03 | 5.34 | 13.51 (1,507)
 | sig | 2.25 | 6.83 | 10.16 (2,285)
 | sigs | 2.95 | 7.87 | 11.28 (2,285)
```

Without a cache, sixteen callers made the shop slower as Odoo's CPU fell: 7.78 passes per second at 2.0 CPUs, 4.34 at 1.0 and 1.53 at 0.5, with the 95th percentile of a pass at 18.6 seconds. That is the state the owner asked to see, and it is where a cache earns most:

```datatable
columns: Shop, 16 callers, speed-up over none | 2.0 CPUs | 1.0 CPU | 0.5 CPU
widths: 5cm | 2.6cm | 2.6cm | 2.6cm
bold: 1
---
ttl | 7.1 times | 6.0 times | 11.5 times
sigs | 4.6 times | 4.2 times | 7.3 times
sig | 1.8 times | 2.1 times | 4.3 times
wd | 1.8 times | 1.8 times | 3.7 times
```

The check-per-read methods, which do nothing for one caller, still relieve a loaded server because each check is a cheaper query than the read it replaces and returns a few bytes. Warehouse figures at 0.5 CPU show the same shape: 2.17 passes per second uncached against 11.3 to 15.7 cached.

## Readers while another process writes

Four shop callers and one writer changing one product's price about twice a second (11 to 13 writes in the five-second run). These runs are the smallest samples (0 to 13 writes), and the constrained ones are dominated by the sibling's load; the rate column is shown for direction.

```datatable
columns: Odoo | none | ttl | wd | sig | sigg | sigs
widths: 3cm | 2.2cm | 2.2cm | 2.2cm | 2.2cm | 2.2cm | 2.2cm
bold: 1
---
2.0 CPUs (passes per second) | 5.30 | 11.28 | 3.21 | 3.52 | 4.12 | 5.92
1.0 CPU | 2.53 | 0.83 | 1.02 | 2.42 | 1.69 | 2.30
0.5 CPU | 1.02 | 1.39 | 0.82 | 1.01 | 1.10 | 1.04
```

The 2.0 CPU row is the reliable one: a writer on the products moves the model's signal every time, so `wd`, `sig` and `sigg` refill often (hit rates of 37 to 48 per cent against 70 for `ttl`) and run slower than no cache. This is the cost of a signal per model. It matters for models that are written all the time (quants, pickings), which are the live ones, and for a shop whose product table is edited continually. Product edits are rare in a real shop, so the writer here is a worst case.

# Where each way of keeping the cache true stands

The prototype implements three methods for the three ways in the specification, plus two variants of the third that came out of the numbers. The cache is a file store shared by processes, one file per named read, written by rename so a reader never sees half a file.

```datatable
columns: Method | How it decides | Cost on a hit | Staleness
widths: 1.6cm | 5.6cm | 3.6cm | X
bold: 1
---
ttl | entry younger than N seconds (15 here) | none; no call | up to N seconds, whatever Odoo did
wd | re-run the query for ids and `write_date` only; re-read only rows that changed | one call, ids and dates | none seen; rows leave and enter the answer at once; blind to the name of a related record changed elsewhere
sig | read the model's newest `write_date` and row count (archived rows counted) once per request; refill on any change | one call per model per request | none seen; archive, create and unlink move it
sigg | sig, with the signal read on one model named by the caller for the whole page | one call per page | none seen on that model; a change on any other model is missed
sigs | sig, with the signal kept in the shared store for two seconds | none inside the window; one call per model per two seconds for all processes | at most the window (1.7 s seen)
```

A note on the clock: Odoo reports `write_date` to the second. A second write in the same second as a fill could be missed by `wd`, `sig` and `sigs`, so the prototype distrusts an entry whose newest `write_date` is within two seconds of its fill and refills it once. That is why these methods show low hit rates while a writer writes every 1.5 seconds.

## What each kept true

The staleness run: one writer raised one product's price every 1.5 seconds for 30 seconds while one reader per method asked for the category list every 0.2 seconds, all at once. A read is stale when it shows a price older than the last write that had finished when it began.

```datatable
columns: Odoo | Method | Reads scored | Stale | Median age of staleness | Oldest | Hit rate
widths: 2.4cm | 1.6cm | 2.4cm | 2.2cm | 2.8cm | 2cm | 1.8cm
bold: 1
---
2.0 CPUs | ttl (15 s) | 126 | 117 (93%) | 6.5 s | 13.4 s | 98%
 | wd | 65 | 0 | - | - | 3%
 | sig | 75 | 0 | - | - | 4%
 | sigg | 75 | 0 | - | - | 3%
 | sigs | 103 | 28 (27%) | 0.6 s | 1.7 s | 55%
1.0 CPU | ttl | 118 | 111 (94%) | 6.0 s | 13.4 s | 98%
 | wd | 48 | 0 | - | - | 0%
 | sig | 56 | 0 | - | - | 2%
 | sigs | 78 | 21 (27%) | 0.4 s | 1.5 s | 56%
0.5 CPU | ttl | 66 | 65 (98%) | 7.0 s | 13.9 s | 97%
 | wd | 13 | 0 | - | - | 71%
 | sig | 13 | 0 | - | - | 71%
 | sigs | 36 | 1 (3%) | 0.6 s | 0.6 s | 89%
```

A write every 1.5 seconds is a hard test. It shows what each method guarantees: `ttl` serves old prices for as long as its window, and `sigs` for no longer than its signal window; `wd` and `sig` never served an old price and, under that write rate, almost never served a cached one either.

## Archive, create and unlink

After a warm read, one item was archived, one created and one unlinked, and the very next read was checked. `wd`, `sig` and `sigg` showed all three at once, in all three windows run. `ttl` showed neither the archive nor the create (the unlink reading is vacuous, because the created record had never appeared). `sigs` showed none of the three at once, as its bound allows; they appear within two seconds. A deleted or archived record therefore never stays in an answer longer than the method's own bound.

# What is worth caching and what is not

```datatable
columns: Data | Verdict | Reason from the numbers
widths: 4cm | 2.6cm | X
bold: 1
---
`fields_get` of a model | cache | 78 to 151 ms and 21 to 101 KB per model, paid by every new process; lazysite starts a process per request, and OOM's own per-process memory (`Odoo::Model`) lasts only that long. Per login, as Odoo hides fields a login's groups cannot see.
Countries and states | cache | 130 ms and 26 KB uncached, 19 ms cached; changes in years
Taxes | cache | a floor-cost read; one call saved per page
Product list with list prices | cache | 86 ms, 15 KB; the largest single saving after the countries
Product detail with variants | cache, lower yield | five reads on four models, a long tail of keys
Internal locations | cache | 52 ms to 1 ms
Lot or package header | cache, small | saves one call of two in a scan
Stock levels, quants, reservations | live, always | read from Odoo in every run; a stale quantity is a wrong answer
Pickings, moves, move lines, order state | live, always | same
A price for a given customer (pricelist rules, quantity, date) | not measured | a function of the login and the context; needs a key that includes both before it is cached
```

The list price in these tests is the template's own field. A customer-specific price comes from the pricelist and needs more in its key; that read was not part of this measurement.

# Where the cache should live

```datatable
columns: Place | For | Against
widths: 3.2cm | X | X
bold: 1
---
In OOM | one correct implementation; every caller (shop, warehouse app, mailshot) gets the same rights and freshness rules; the cached answer can carry its own `cached` and `age`; it can read the model's `write_date` and archive state itself | a store, a clock and a purge rule to maintain; two decisions that `docs/PURPOSE.md` gives to the caller (what may be stale, for how long)
In the caller | the caller knows which reads are cacheable and how stale a page may be; lazysite already caches pages and per-viewer rules | every caller rebuilds the same keying and invalidation, and the rights rule is easy to get wrong in each
Both | OOM supplies the mechanism and the report (key by login, file store, signal, flags); the caller supplies the name of each read, the method and the bound | two layers to document
```

The boundary that fits `docs/PURPOSE.md`: OOM says what is true and how old it is; the caller decides whether that is good enough. So OOM should not choose a default time to live, should not guess which models are cacheable, and should leave page caching (a rendered page, per viewer) to lazysite. A page cache above this answers a different question, whether the same page can be sent again, and cannot supply a fresh product list to a page that is built per request.

# The rights question

The cache is keyed by login, and the store is a directory per login, so one login never reads another's entries; the offline test `t/63-cache-bench.t` shows a second login missing the first's entry and still hitting its own. A live check with a second login of narrower rights was not run in this piece (a second Odoo user needs a key for it); the test is against the keying rule only.

Beyond the key:

- A site-level connection user (one login serving all visitors) gives one cache for everyone, which is the intended use for a public shop; the rights of that user decide what any visitor can see, as they do uncached.
- A cache filled as a person must stay per person. Odoo's record rules and field groups apply to each login; a shared entry would hand one person another's view.
- The store needs owner-only permissions, and an entry should be dropped when its login's key is replaced or revoked.
- `fields_get` varies with the login's groups, so it is keyed the same way.

# How a cached answer reports itself

The prototype returns each answer with `cached` (1 or 0), `age` in seconds (undef when fresh), and `method`; `wd` also says how many rows it reused. Per `docs/PURPOSE.md` a read states what is true, and a cached read says it is cached and how old. Suggested for any shipped form:

- `cached` and `age` on every result, and in the audit record as a field, so a person reading a log can tell a cached answer from a live one;
- for a signal method, the age of the signal as well (the bound of the answer);
- a caller option naming the longest age it accepts, with OOM refusing, not guessing, when it cannot meet it;
- a live read that never goes through the store, which the prototype enforces by giving live data its own call (`live`) with no cache argument.

# Recommendation

::: recommendation
Build an opt-in read-through in the mapper for named reads, keyed by login, in a file store, with `sigs` as its method (a model signal kept for a window the caller states, two seconds suggested) and `ttl` as the alternative the caller may choose for data that is allowed to age. Every answer carries `cached`, `age` and `method`. The first deliverable is the cache of `fields_get` and the profile reads, which every new process pays for and which asks for nothing the caller must decide.
:::

Why `sigs` first:

- It keeps the benefit of caching where Odoo is slow: 4.6 times the uncached rate at 16 callers with Odoo as it is, 7.3 times with a quarter of its CPU.
- Its staleness is a number the caller sets and OOM reports; 1.7 seconds was the longest seen against a writer every 1.5 seconds.
- It sees archive, create and unlink within that window, which `ttl` does not.
- It costs one small call per model per window for all processes together.

Why not `wd` or `sig` alone: for small reads they cost the call they avoid, so a single caller sees no gain and a slow Odoo sees only a third to a half of the gain. They are the right choice when a caller needs no staleness at all; the prototype shows that costs the hit rate when the data is being written.

Why not `ttl` alone: it is the fastest and the simplest, and it served an outdated price on 93 to 98 per cent of reads when the price changed every 1.5 seconds. It suits data that is allowed to age (countries, taxes) with a window the caller chooses.

Why not `sigg`: it saves a few calls and misses a change on any model but the named one.

# For the owner to rule on

1. Whether OOM may hold a cache at all (the layer holds only what it reads from the server or the journal; a stored answer is a statement made earlier). The alternative is to leave the mechanism to the callers and put the keying rule and the `cached` and `age` shape in the guide.
2. If it may: whether the staleness bound is the caller's to name, with no default, as suggested.
3. Whether the signal may be a read of `write_date` on the model, or whether a signal pushed by Odoo (the bus, or an automated action) should be explored. A pushed signal removes the check but needs a module or an automation on every Odoo, which the layer does not otherwise require; it was not measured.
4. The store: files (measured), or an embedded database if a dependency is allowed. Files were enough at these sizes; no other store was tried.
5. Whether customer-specific prices belong in a first version (they were not measured).

# What was not done, and how far the numbers go

- One instance, one host, an idle database buffer cache, 80 products. Larger catalogues make the product list read larger and the saving per hit larger; they also lower the hit rate for a fixed run length.
- The call floor of 50 to 60 ms comes from this host's proxy and Odoo's per-call authentication. A remote Odoo adds network time to every call, which raises the value of a method that makes no call.
- Constraint was by CPU only. The I/O weight set in the last window changed nothing visible, and no device limit was set. The database container, where Odoo's reads land, was never constrained.
- A sibling agent's load overlapped several windows; the unconstrained run and the first constrained window were the quietest.
- The writer and staleness phases under constraint are small samples.
- A second login was tested offline only.
- Series 17 was not probed (the host's one spare name is shared with 18).
- Pricelist prices, images, the bus, automated actions and any store other than files were not measured.

# How to repeat it

```bash
scripts/cache-window.sh LABEL CPUS - \
  --phases serial,conc --workloads shop
scripts/cache-bench.pl --report FILE.json
```

The first limits the 18's container and restores it by a trap; the second prints the tables from a result file. The offline test is `t/63-cache-bench.t`. Seed and clean-up of the stamped records were done with throwaway scripts under `tmp/` (not committed): a category, 80 products, two attributes with three values each and one product with nine variants, all named `ca1-1018 ...`.

# The owner's rulings, 2026-10-18

| Question | Ruling |
|---|---|
| May OOM hold a data cache? | **Yes, opt-in.** A read-through cache for named reads, off unless a config turns it on. Every cached answer says `cached`, its age and how it was checked. Stock, reservations, pickings and order state never go through it. |
| Who sets staleness? | **The caller, per read.** The caller names the bound on each read; `0` means it must be live. OOM sets no default. |
| How is it kept true? | **The shared signal ("sigs").** A model's last-change date and count, checked once and shared between processes for the caller's bound. |
| Odoo-pushed signals? | **Later, if needed.** Measure on the real shop first. A push needs a listener, and the owner has ruled out an event loop in oomd. |
| Where is it held? | **Files, per login,** owner-only, in OOM's cache directory. Works in-process and under oomd, with no new dependency. |
| Customer prices? | **Per customer only.** A price read is cached keyed by the login and the pricelist it resolves to, never shared across customers. Checkout always re-reads live. |
