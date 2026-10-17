---
title: "Caching common data: measure first, with Odoo under load"
subtitle: "The owner's ruling of 2026-10-17 on the inbox filing 2026-10-17-explore-caching-common-data.md: deploy testing for caching; local testing will be faster than real life, so constrain Odoo's CPU and I/O to emulate load and competition for resources"
brand: plain
---

# What this piece is

A measurement, plus a prototype to measure, ending in an options paper with numbers for the owner to rule on. Nothing ships in the packages from this piece: the prototype lives under `tmp/` or on the branch, behind no shipped option. The filing's questions are the brief: `inbox/2026-10-17-explore-caching-common-data.md`. Read it first, then `docs/PURPOSE.md` and `docs/specs/README.md`.

The owner's warning: a local Odoo on an idle host answers faster than a production one, so a cache shows less benefit in a test than in real life. The test must therefore also run with Odoo constrained.

# 1. The harness

Write a load harness in Perl under `scripts/` as `scripts/cache-bench.pl`, offline-testable in its arithmetic. It replays a read workload through `Odoo::Ops::Context` and reports the timings. There are two workloads, each a named list of reads:
- **Shop:** the reads an e-commerce page would make:
  - the product list of a category with prices;
  - one product with its variants, attributes and alternative products;
  - countries and states;
  - taxes;
  - stock availability for a product.
- **Warehouse:** the reads a warehouse app scan would make:
  - a lot by name with its quants;
  - a package with its contents;
  - internal locations;
  - one picking's detail.

The harness reports, per read and per workload:
- the median and 95th-percentile time;
- the RPC calls made;
- bytes received;
- the rate it reached at 1, 4 and 16 concurrent callers.

Use real records on the test instance: the local 18 has sale, stock and product data. Add stamped products where a category is too small, and remove them at the end.

# 2. Odoo under constraint

Run every measurement twice: unconstrained, and constrained.
- The constrained run limits the Odoo container of the slot under test with `docker update`:
  - CPU: `--cpus`, at two levels, for example 1.0 and 0.5;
  - I/O, if the host's cgroup allows it: `--blkio-weight`, or a device read and write limit.

  Record which limits took effect.
- Optionally add competing load: a second harness hitting the same Odoo with writes, so reads compete with writes as they would in a shop.
- **The cluster is shared.**
  - Read and record the container's limits before changing them.
  - Restore them in a trap, so they come back even if the run dies.
  - Never constrain the shared database container (`odoo-cluster-db-1`): every stack uses it.
  - Never restart a container or the Docker daemon.
  - Keep each constrained window short.
  - Before the first `docker update`, say in the report which container and which limits will be used.
- The slot under test is the local 18 (`odoo-cluster-odoo18-a-1`). hr18 and demo18 share it, so their answers slow while it is constrained. That is acceptable for a short window, but write the window's start and end in the report.

# 3. The prototype

A read-through cache for named reads, held in a local file store shared by processes (lazysite runs one process per request). There are three ways to keep it true, each measured:
- **(a) Time to live.**
- **(b) A `write_date` check:** read ids and `write_date` only, then re-read what changed.
- **(c) A cheap change signal:** read the model's latest `write_date` once per request, and refill only when it moved.

Rules the prototype keeps, as the filing says:
- **Rights:** the cache is keyed by login, so no answer crosses logins.
- **Freshness:** a cached answer carries `cached: 1` and its age.
- **Live data:** stock, reservations and order state are never cached. The harness reads them live in every run.

Measure:
- the hit rate on each workload;
- the time saved;
- the RPC calls and bytes saved;
- the staleness seen when another process writes, as a count of stale answers and how old they were.

# 4. The options paper

Write `docs/reviews/caching-options-2026-10.md`:
- the numbers, unconstrained and constrained, in tables;
- what is worth caching and what is not;
- where the cache should live (OOM, the caller, both);
- the three ways of keeping it true, with their costs;
- the rights question;
- how a cached answer reports itself;
- a recommendation for the owner to rule on.

It is not shipped, and it is not added to the packages.

# Finish

The harness and its offline test are committed. The paper is written, with every number traced to a run. Every container limit is restored and the restore is recorded. Every stamped record is removed. The report names the commits, the windows and the limits used.
