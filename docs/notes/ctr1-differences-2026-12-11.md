# Why five live checks fail on aidev-ctr-1 and passed on the ai-dev cluster (11/12/2026)

Scope: the five checks the 0.63 release proof listed (docs/TEST-RESULTS.md, "0.63 shop-63 proof" and "0.63 release proof").
Nothing in the tests or in OOM was changed; every fix below is a proposal.

## Method, and what is void

- Baseline: the ai-dev cluster over loopback, with the `.aidev` confs (copied under `tmp/ctr1diff-aidev/`). Cluster: aidev-ctr-1, TLS checked against the cluster CA.
- One test file at a time, under `flock -o tmp/heavy.lock nice -n 19 taskset -c 0,1`, the old cluster and ctr-1 alternating. The scripts are `tmp/ctr1diff-*.sh` and `tmp/ctr1diff-*.pl`; the logs and timelines `tmp/ctr1diff-*.log` and `.timeline`. A scratch copy of `lib`, `bin`, `packs` and `t/lib` (`tmp/ctr1diff-tree`) carries an `Odoo::Test::HttpCount` that also writes a timeline (absolute start and end of each HTTP request and of each `Odoo::Ops::Daemon->ask`); the repository is untouched.
- **Outage.** The host of ctr-1 restarted at about 20:35 UTC (second outage of the day). ctr-1 did not resolve until about 21:54 UTC, when `odoo-query status` answered `render: in sync`. A first connection diagnostic at about 21:25 UTC failed on DNS and produced no timing. Every ctr-1 figure below was taken after 21:54 UTC; the first ctr-1 run (the connection diagnostic) was a warm-up and is not used. A failure seen between 20:35 and 21:54 UTC is the outage and means nothing.
- The 0.63 proof of 11/12 and the matrix runs of 10/12 are read from their logs, not rerun.

## Premise corrections

- t/30 test 9 did **not** pass on the ai-dev cluster in the last weeks: it failed on 0.60, 0.61 and 0.62 there (70 to 99 ms, `proof-0.61-ab-*.log`, `proof-0.62-shop16.log` 83 ms), and fails there today (69 ms). It passed at 29 ms on 10/19 (docs/TEST-RESULTS.md, shop-3). t/70, t/74, t/143 and t/60 did pass on ai-dev in 0.62 and pass there today.
- The mechanisms below are not TLS, DNS or a second connection. Measured: oomd keeps one connection (1 new connection of 188 requests, on both clusters); DNS to ctr-1 is 1.5 to 2.5 ms per lookup (0.03 ms on loopback) and paid once per connection; a TLS handshake is 7 to 9 ms against 3 ms; a first request on a new connection is 95 ms against 68 ms. Together that is under 50 ms once per connection.

## One fact under three of the checks: a plain HTTP::Tiny POST waits 40 ms unless the server answers within 40 ms

`lib/Odoo/Transport/HTTP.pm` sets TCP_NODELAY, so OOM does not wait for the peer's delayed ACK between a request's headers and its body. The tests' own "raw JSON-RPC" clients (t/30, t/70) are plain `HTTP::Tiny` and do wait. Measured with a trivial POST, 20 kept-alive requests, medians (`tmp/ctr1diff-conn2.out`):

| target | plain HTTP::Tiny | TCP_NODELAY |
|---|---|---|
| ai-dev, loopback proxy | 44.6 / 45.0 ms | 18.0 / 18.6 ms |
| ctr-1, lab proxy | 52.0 / 56.1 ms | 16.4 / 17.6 ms |

So the "raw" side carries a 38 to 40 ms stall per request on both clusters. The stall exists only while the server answers quickly. A loopback server of the diagnostic's own that answers after S ms (`tmp/ctr1diff-nagle.pl`, 15 kept-alive requests per row):

| server answers after | plain | NODELAY | stall |
|---|---|---|---|
| 0 ms | 44.0 | 0.5 | 43.5 |
| 20 ms | 64.0 | 20.7 | 43.3 |
| 50 ms | 50.9 | 50.9 | 0 |
| 100 ms | 100.9 | 100.8 | 0.1 |
| 150 ms | 150.9 | 150.9 | 0 |
| 300 ms | 300.9 | 300.9 | 0 |

(The kernel leaves delayed-ACK mode once the application takes longer than the ACK timer to answer.) Where Odoo answers a query in about 10 to 30 ms, the raw baseline in t/70 is handicapped by 4 x 40 ms, which hides OOM's own cost. Where Odoo answers in 100 ms or more, the handicap is gone.

How fast Odoo answers differs by cluster and by hour:

- ai-dev, any time: a query is 20 to 30 ms (t/143 request median 25.6 ms; t/70 raw 202 ms for four queries).
- ctr-1 today after 21:54 UTC: 28.6 ms per request in t/143, t/74 revert 75 ms per request, t/70 raw 242 to 272 ms for four queries.
- ctr-1 during the 0.62/0.63 proofs of 10 and 11/12: t/70 raw 583 to 747 ms for four queries (146 to 187 ms per query, with no stall in it), `matrix-step-shop16.log` raw call 138 ms and a change of 2.5 s, `proof-0.63-shop16.log` raw call 87.7 ms.

Why Odoo on ctr-1 answered three to six times slower in those windows than it does now is **not settled**: there is no CPU, disk or load figure of ctr-1 for those windows. Candidates: other work on the same container host (the lazysite project also builds there), caches cold after the imports of 10/12, a host busy with the move. The fixes below do not depend on the answer.

## 1. packs/shop/t/30-shop-latency-live.t test 9, "OOM adds at most 40 ms to the requests of a change"

What it measures: the time of one change (plan ask, apply ask, through a private oomd) minus the summed HTTP::Tiny time of the requests oomd made for it (`HttpCount`, measured inside `HTTP::Tiny::request`). So it is the time outside the wire: oomd's own work. The raw client is not in this figure.

Cause: OOM's own cost per ask, the same on both clusters. Timeline of the last 48 asks (`tmp/ctr1diff-t30tl-aidev.timeline`, `tmp/ctr1diff-t30tl-ctr1.timeline`, medians):

| | ai-dev | ctr-1 |
|---|---|---|
| OOM adds (the test's figure) | 69 ms (load 3.5), 71 ms (load 70) | 79 ms (load 3.5) |
| ask received to first HTTP request | 25.4 ms | 26.0 ms |
| between two requests | 1.0 ms | 1.0 ms |
| last response to the answer | 2.6 ms | 5.7 ms |

Two asks per change put about 2 x 25 ms before the first request of each. `strace` of the worker in that window (`tmp/ctr1diff-t30st-aidev.strace`) shows what fills it: the pack directories are scanned again and again (stat of `packs/`, a read of each of the five `pack.yaml`, a listing of each pack's module directory, a read of `cache/oom/pack-index.json`), 270 reads of `packs/shop/pack.yaml` over 49 asks, about five scans per ask. Callers that build a fresh `Odoo::Ops::Registry->new` per use: `lib/Odoo/Ops/Pack.pm` lines 118, 169 and 254, `lib/Odoo/Ops/Operation.pm` line 507, `lib/Odoo/Ops/Invariant.pm` lines 148 and 160. That cost came in after the 29 ms of 10/19 (more packs, more per-ask registry builds); it is not a cluster difference. The 8 to 10 ms ctr-1 adds over ai-dev is the answer path (5.7 against 2.6 ms) and a request median 6 ms slower; neither is a connection cost.

Why "at most 7 requests" read 9 on 10/12 and 7 on 11/12: the shop pack keeps the website row for 60 seconds (`Common.pm`, line 73); a run that lasts longer than that refreshes it once, which adds requests to one change. On 10/12 ctr-1 was slow (`matrix-step-shop16.log`: first change 9.1 s, median change 2.5 s, shop18 3.6 s), so the 3 + 20 changes ran longer than 60 s. Today the same test takes about 10 s of changes. Inferred from the numbers; not re-run on a slow ctr-1.

Proposed fix, in OOM (`lib/Odoo/Ops/Registry.pm`, with the callers above): build the registry once per worker (or per process) and key it on the pack directories and their modification times, so an ask does not rescan. That is what the test's 40 ms is meant to hold OOM to; it should then pass on both clusters. In the test: `$WANT_RT` could count only changes made inside the website's 60 s, or the test could pass `workers` a longer-lived website row; the simplest is to leave it, since it only reads 9 on a cluster that is slow.

## 2. t/70-latency-live.t test 9, the median through oomd within 40 ms of raw

What it measures: `oomd median - raw median`, four queries each, alternating. Raw is plain `HTTP::Tiny` (see above).

Cause: the test compares OOM, which does not wait, with a raw client that does, and the wait is present only while Odoo answers quickly. Today, warm, both clusters, passes 2 passes x series 16 and 18 (`tmp/ctr1diff-t70-all.sh`):

| | oomd | raw | gap |
|---|---|---|---|
| ai-dev 16 | 73.3 / 81.5 ms | 201.9 / 202.3 | -128.7 / -120.8 |
| ai-dev 18 | 87.7 / 87.3 | 208.3 / 211.3 | -120.5 / -124.0 |
| ctr-1 16 | 134.6 / 129.5 | 247.8 / 242.2 | -113.2 / -112.7 |
| ctr-1 18 | 137.0 / 152.4 | 253.7 / 272.0 | -116.7 / -119.6 |

The raw side includes four stalls of about 40 ms (about 160 ms credit). In the proof windows Odoo answered in 146 to 187 ms per query: `proof-0.63-proof18.log` oomd 721.2 against raw 644.0 (gap 77.3), `proof-0.63-proof16.log` 622.8 against 583.5 (39.3), `matrix-step-redo16.log` 705.9 against 658.3 (47.6), `matrix-step-proof18.log` 771.3 against 747.4 (24.0). There the raw client had no stall left to hide OOM's cost, and the gap read OOM's own 25 to 75 ms per ask (check 1). t/70 passes against ai-dev because of the handicap, not because OOM costs less there. 0.63's ctr-1 oomhr18 run read -9.1 ms for the same reason, between the two states.

Proposed fix, in the test: build the raw client as `Odoo::Transport::HTTP` (the class OOM uses) in `t/70-latency-live.t` line 99 and `packs/shop/t/30-shop-latency-live.t` line 130, so both sides send the same way; then the figure is OOM's real cost on any cluster. Expect it to read the registry cost of check 1 (about 25 ms) until that is fixed; set the margin after the OOM fix, not before. In OOM: the fix of check 1.

## 3. t/143-mail38-live.t test 50, "it waited twice"

What it measures: `oom-mailshot drip` of 25 recipients in chunks of 10 with `every => 0.1` (minutes, so 6 s). `drip` (`lib/Odoo/Tools/Mailshot.pm` 1177 to 1267) sends a chunk, records its time, reads the mailing twice (`_mailing_row` after the chunk and again at the top of the loop), and sleeps only for the part of the 6 s not yet gone. The test counts the sleeps and wants two (before chunks 2 and 3).

Cause: the two status reads take longer than the interval when Odoo is slow. Each read is about 17 requests, 34 for the pair. Timeline (`tmp/ctr1diff-t143-aidev16.timeline`, `tmp/ctr1diff-t143-ctr1-16.timeline`): ai-dev request median 25.6 ms, ctr-1 today 28.6 ms; in both the pair takes about 0.96 s and `drip` waits 5.04 s twice, 2 sleeps, test passes (56 of 56 on both, 54 s and 58 s). At the per-request time of the proof windows (about 150 to 180 ms), the pair takes 5.1 to 6.1 s: the interval is gone before the check, one sleep or none. Proofs read got 1 (16 and 18, 11/12; 18, 10/12) and got 0 (16, 10/12, the slowest hour: `matrix-step-redo16.log`). The failure begins at 34 x 176 ms = 6 s.

Proposed fix, in the test: the sleep count is the wrong thing to assert; assert the chunk times already checked by the next test (`at[1] - at[0] >= 5`), or give `every` a value large against the status reads (`every => 1`, 60 s, adds two minutes), or count sleeps with `every` set from the measured time of one status read. In OOM (optional): `drip` could take the time of the last chunk from the apply instead of after both reads; as written, a slow cluster makes `drip` send faster than `--every`, which is the safe direction for the interval but means a tool that spaces mail by waiting does not wait when the reads are slow. That is arguably a defect in the tool: it should read once, not twice, per cycle.

## 4. t/74-oomd-live.t, "oomd: no answer within 30 s"

What it measures: test 20 is `oomd_ask(... phase => 'revert', ...)` of the partner the test made, with the helper's default 30 s timeout (`t/lib/Odoo/Test/Oomd.pm` `oomd_ask`).

Cause: the revert plans an inbound-reference walk (`lib/Odoo/Ops/Runner.pm` `_inbound`, 1491 to 1561): one `search_read` per stored field that points at `res.partner`, in series. On oomhr18 that is 96 fields on 70 models after the exclusions (74 on demo16, 78 on demo18; `tmp/ctr1diff-refs.pl`). Timeline of the revert ask on oomhr18 (`tmp/ctr1diff-t74-*.timeline`, `tmp/ctr1diff-tl3.pl`):

| | requests | time | per request |
|---|---|---|---|
| ai-dev | 171 | 8.00 s | 46 ms |
| ctr-1 today | 171 | 13.09 s | 75 ms |

The test passes on both today. 30 s is reached at 175 ms per request, the figure of the proof windows (check 2), so the same slowdown fails it. In the proofs it failed on 16 and 18 on 10/12 (the slowest hour) and on oomhr18 on 11/12, where the walk is longest. ctr-1 is 1.6 times slower per request even today (a request's wire time median 75 against 46 ms; Odoo and the proxy, not a connection: one connection, kept alive).

Proposed fix, in the test: give that one ask a timeout sized to the walk (`oomd_ask( ..., timeout => 120 )`; the helper already takes `timeout`). In OOM, optional: the walk could be a few batched requests (several fields of one model in one call, or `ir.model.fields` and a `read_group` per target), or the plan could carry a `max` and note `inbound references not counted`, which `_inbound` already knows how to say.

## 5. t/60-hr-coverage-live.t, "nothing the test made is left", on oomhr18

Read only. Nothing was changed on oomhr18; the records are in place.

What the final sweep checks: `t/60` lines 840 to 861 search each model by the **fixed stamps** `hx2-1017` and `ac4-1017` (`ilike`), not by the run's own tail (the five digits `$tail` after the stamp). So any stamped record from any earlier run fails the check of every later run.

What is left, read from oomhr18 on ctr-1 at 21:55 UTC (`tmp/ctr1diff-t60-left.pl`): 16 records named `hx2-1017 56953 ...` and `ac4-1017 56953 ...`, all created on 11/12 between 02:42:33 and 02:46:30 UTC:

- hr.employee 210 (Employee, with res.users 497), 212 (DMS Employee), 211 (Badge Employee), 213 (Directory Employee): all still active.
- res.partner 1230 to 1236 (seven; the five of the first list and 1233, 1236).
- resource.resource 234, 235, 237; resource.booking.type 24.
- hr.candidate 40, hr.job 30 (hr.applicant 30 still points at it, and the applicant is not in the sweep), survey.survey 21.
- dms.storage 39 and 40, dms.access.group 77 to 80 (no dms.directory, dms.file or dms.field.template of the stamps remains).

These are one run's leftovers (tail 56953). The four runs after it have other tails (57411 at 02:56, 67377 at 06:02, 99174 and 01234 on 11/12 afternoon, `grep -o "hx2-1017 [0-9]\{5\}"` on their logs) and none of their own records is left: ids above 213 are absent from every later LEFT line. So the clean-up of `t/60` does work on ctr-1, four times out of five; what fails every later run is the stale set.

The DMS lead: the line `FACT dms.field.template create_dms_directory twice: Odoo Server Error: There is already a linked directory created.` is the test's own expected second call (line 830 to 835) and prints in every run, on the ai-dev cluster too (`proof-0.61-rerun-oomhr18-t60-admin.log`). It is not the cause. That the run died or was cut at about 02:46:40 UTC is consistent with the newest record: `ac4-1017 56953 Directory Employee`, made at 02:46:30 by the `create_dms_directory` section, whose template, storage and group the test makes just before.

Not settled: why the run of tail 56953 left them. Its output is lost: it was the t/60 of `matrix-step-oomhr18.log`, whose log the matrix worktree did not keep (`cat: .../matrix-ctr1/tmp/live-proof-oomhr18.log: No such file`). Two candidates: the run was killed (the matrix steps overlapped at that hour), or it ran as the key login, which has no right to delete employees (the same class as `LEFT 18: hr.employee 146; res.users 377 ...` of the ai-dev 0.61 proofs, which were removed by hand over RPC on 08/12: `tmp/oomhr18-t60-leftovers.sh`).

Proposed fix, in the test: (a) sweep by `"$stamp $tail"` so a run reports only its own records; (b) a "no stamped records before the test" check beside the existing holiday one at line 214, so a stale run is named at the start and not at the end of every later run. In the cluster (the owner's step, not done here): delete the 16 records the way `tmp/oomhr18-t60-leftovers.sh` did (extend its order list with hr.applicant, hr.candidate, hr.job, survey.survey, dms.storage, dms.access.group), then t/60 should pass. The Iceland 2087 public holiday from before the move (TEST-RESULTS) is a second stale record of the same kind and fails test 22 in the admin run.

## What could not be settled

- Why Odoo on ctr-1 answered three to six times slower in the proof windows than it does after 21:54 UTC. It needs the host's load for those hours, or a rerun of t/70 and t/74 on ctr-1 while the host is under the load of a release proof (a rerun under load of my own is not allowed here).
- Why the run of tail 56953 left its records (log lost).
- Whether registry caching alone brings check 1 under 40 ms: the strace shows the scans fill the window; the saving was not measured, since that needs the change.
