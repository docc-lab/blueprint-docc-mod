# Fixed vs adaptive LP limit, synthetic load (2026-11-20)

Rig of prioab-20261116 (`run_ab.py`): load on node-3 (16 clients, 40k spans/s, a third of the spans checkpoints;
172 / 148 bytes per span on the wire), collector on node-1 (`bin/prioritycol`, 256 MiB, 0.5 CPU, GOMAXPROCS 1,
GOMEMLIMIT 40MiB, forward mode), sink on node-2. Arena 70 % of the container. Scenarios: `outage60` (sink takes
nothing for 60 s), `slowdown` (sink at 24k spans/s for 90 s), `lpsurge` (the slowdown plus an LP-only load of 20k
spans/s during it). LP numbers include the surge load.

* `fixed`: LP refused once the arena holds 50 % of the container.
* `adaptive` (first build, superseded): LP limited to 60 % x (1 - checkpoints' share of the blocks admitted) of its
  own blocks; learnt share 0.364, so LP at 38.2 %. Runs in `outage60/`, `slowdown/`, `lpsurge/` (`chain.sh`).
* `sizeratio` (the design asked for): a checkpoint band of 10 % x max(1, r), r = checkpoint bytes per span / LP bytes
  per span; LP refused once the arena reaches the band. Measured r = 1.164, so LP at 58.4 %. Runs in `v2/`
  (`chain2.sh`), each against `fixed` on the same binary.

| Scenario | Variant | LP refused | LP lost after ack | LP delivered | Checkpoints lost | Worst 1 s checkpoint p99 |
|---|---|---:|---:|---:|---:|---:|
| outage60 | fixed | 1,128,284 (23.4 %) | 324,944 | 3,369,269 (69.9 %) | 0 | 19 ms |
| outage60 | sizeratio | 1,043,191 (21.6 %) | 411,551 | 3,368,089 (69.8 %) | 0 | 20 ms |
| slowdown | fixed | 662,051 (11.8 %) | 0 | 4,965,281 (88.2 %) | 0 | 20 ms |
| slowdown | sizeratio | 533,143 (9.5 %) | 0 | 5,094,356 (90.5 %) | 0 | 25 ms |
| lpsurge | fixed | 2,419,852 (32.6 %) | 0 | 5,006,979 (67.4 %) | 0 | 17 ms |
| lpsurge | sizeratio | 2,276,906 (30.7 %) | 0 | 5,151,010 (69.3 %) | 0 | 19 ms |
| slowdown | adaptive (share) | 843,256 (15.0 %) | 0 | 4,783,241 (85.0 %) | 0 | 18 ms |
| lpsurge | adaptive (share) | 2,513,961 (33.8 %) | 0 | 4,912,867 (66.2 %) | 0 | 24 ms |
| outage60 | adaptive (share) | 1,025,430 (21.3 %) | 425,954 | 3,372,616 (69.9 %) | 0 | 22 ms |

* No checkpoint was lost in any run; checkpoints never had to be refused (the arena was never all checkpoints).
* When the sink still drains (slowdown, surge) it takes checkpoints first, so the queue is all LP: the size-ratio
  limit lets LP buffer up to 58.4 % instead of 50 %, delivering 129k (2.6 %) and 144k (2.9 %) more LP spans, with the
  11.6-point band left free. The share-based build held LP at 38.2 % there and lost LP against `fixed`.
* In a full outage the arena's total size bounds LP: the higher limit moves about 85k spans of LP loss from refusal
  (visible to the sender) to eviction after the ack; LP delivered is the same within 0.1 %.
* With the Social Network's span sizes (Nov 20 runs) r is larger: 1.40 (PB), 1.42 (CGPB), 1.73 (SB), so LP would be
  refused at 56.0, 55.8 and 52.7 % (band 14.0, 14.2, 17.3 points), a smaller step up from 50 % than here.

# Zero-work Social Network end to end (2026-11-20)

Zero-work Social Network (workflow `snnw`: the real call graph, services do no DB/cache I/O and no app compute; 23 spans
per ComposePost), November stack (agents 500m / 256 MiB, ClickHouse gateway 2 CPU / 2 GiB, 30 s points from 500 req/s in
steps of 500, plateau stop), one run per configuration, collector image `otelcontribcol@sha256:61d16da8` (size-ratio
build). Chain `state/nw_arena_chain.sh` (`snnw_campaign_chain.sh`); roots `dsb-sn/retctx-snnw-trace-20261120T…`.

| Bridge | Pipeline (root) | Best req/s | p99 at 5,000 / 6,000 | Spans refused (agents + gateway) | Agent CPU ms/req at 3,000 / 5,000 |
|---|---|---:|---|---|---|
| PB | old (`111143Z`) | 6,259 | 178 / 443 ms | 3,108,198: 2,956,887 LP + 151,311 checkpoints at the gateway | 0.13 / 0.11 |
| PB | arena fixed (`113004Z`) | 5,926 | 106 / 746 ms | 0 | 0.10 / 0.08 |
| PB | arena size ratio (`114740Z`) | 6,091 | 117 / 619 ms | 0 | 0.10 / 0.08 |
| CGPB | old (`124245Z`) | 6,064 | 116 / 402 ms | 2,717,991 LP at the gateway | 0.13 / 0.11 |
| CGPB | arena size ratio (`120639Z`) | 5,944 | 110 / 845 ms | 0 | 0.10 / 0.07 |
| SB | old (`130147Z`) | 6,092 | 110 / 389 ms | 2,563,297 LP: 351,799 at agents, 2,211,498 at the gateway | 0.14 / 0.11 |
| SB | arena size ratio (`122504Z`) | 6,175 | 125 / 263 ms | 0 | 0.10 / 0.08 |

* The application saturates at 5,900-6,300 req/s (about 140-148k spans/s into the agents), its hot services at their
  CPU limits; the plateaus differ by up to 5 % in no consistent direction (n = 1).
* The old pipeline's gateway refuses LP from 6,000-6,500 req/s, up to 30 % of LP in a point, 5-8 % of all LP over a
  run. PB's gateway also refused 151,311 checkpoints at 7,000-7,500 req/s; the agents retried them (Unavailable) and
  all were delivered (gateway checkpoints admitted = agents'). LP refusals are not retried (ResourceExhausted): lost.
* With the arena nothing was refused, evicted or failed at any hop in any run: every span the agents admitted reached
  the gateway's exporter. Peak arena use: agents up to 3,275 of 45,875 blocks (7 %), gateway up to 83,036 of 367,001
  (23 %, SB), so neither limit came into play.
* Agents with the arena use 20-40 % less CPU per request (busiest agent, node-1: 0.12-0.14 cores vs 0.19-0.21); the
  gateway uses about the same or up to 20 % more (0.26-0.28 vs 0.23-0.27 ms/req at 5,000-6,000).
* Size ratios learnt: gateway 1.41 (PB), 1.44 (CGPB), 1.71 (SB), so LP limits of 55.9, 55.6 and 52.9 % of its
  container; agents 1.24-1.54 (PB), 1.26-1.56 (CGPB), 1.39-1.89 (SB) depending on the services on the node.
* Just past the knee (6,000 req/s) p99 is higher with the arena for PB and CGPB (619-845 vs 402-443 ms) and lower for
  SB (263 vs 389 ms); at 7,000 SB with the arena delivers 6,175 vs 5,943. Not attributable with one run each.

Harness fixes needed for zero-work on this cluster (blueprint-perf, uncommitted): prepare writes the plan, source
hashes and monitor for the zero-work build too (`write_provenance`, `--provenance`); the zero-work build uses
`state/sn-backend-manifest.yaml` (the snbounded one pins memcached for two caches the zero-work spec wires as Redis);
`fit_cluster_8core_sn.py` places userid-service on node-6 (500m) instead of node-11, which has no collector agent.

# Ramp past 200k spans/s (2026-11-20)

`chain_ramp.sh`, scenario `ramp400`: 30 s steps from 150k to 500k spans/s, half the spans checkpoints, 16 clients,
size-ratio build at the deployed marks (`sizeratio.yaml`), sink unlimited. Last 20 s of each step measured.

| spans/s offered | agent CPU (cores) | throttled | checkpoints acked | LP acked | p99 |
|---:|---:|---:|---:|---:|---:|
| 150k | 0.3 | 0 | 100 % | 100 % | 31 ms |
| 200k | 0.4 | 0 | 100 % | 100 % | 37 ms |
| 250k | 0.4 | 0 | 100 % | 100 % | 44 ms |
| 300k | 0.5 | 0.1 | 100 % | 100 % | 51 ms |
| 350k | 0.5 | 0.6 | 100 % | 97.5 % | 112 ms |
| 400k | 0.5 | 0.6 | 100 % | 88.7 % | 116 ms |
| 500k | 0.5 | 0.6 | 99.6 % | 61.0 % | 133 ms |

* The agent reaches its 0.5-core limit at about 300k spans/s (the deployed old pipeline: about 125k).
* Past that the receiver refused nothing: the losses are the clients' own drops when 8 requests per client were already
  in flight, as responses slowed. Checkpoints were dropped less because each client sends its checkpoint request first
  every 100 ms, so that split comes from the load generator, not from the receiver.
* Everything admitted was delivered (sink totals = acknowledged spans). The arena held up to 30,326 of 45,875 blocks,
  below the LP limit (38,259 blocks, r = 1.16), so no LP was refused or evicted.

# Packed arena (2026-11-28/29)

Each class now packs its requests back to back into its own chain of blocks from the shared pool, instead of one or
more whole blocks per request; a block shared by two requests is freed when both are gone (patch
`packed-de8a0f0f.patch`, image `otelcontribcol@sha256:e97f0e24`, slim binary `prioritycol.packed` 80c3381b5905). The
unpacked comparison is the 2026-11-20 size-ratio build (`prioritycol.unpacked` = eeb0c01db4c5, image `61d16da8`).

## Synthetic (`reorder.sh`; results in `packing/<binary>/<scenario>/`, unpacked baselines in `ramp400/`, `v2/`)

| Scenario | Unpacked | Packed |
|---|---|---|
| Agent ramp (forward mode): CPU at 200k / 250k / 300k spans/s | 0.351 / 0.414 / 0.477 cores | 0.333 / 0.395 / 0.456 |
| Agent ramp: LP dropped by clients at 350k / 400k | 2.5 % / 11.3 % | 0 / 0.1 % |
| Gateway ramp (pipeline mode, nop exporter): CPU at 50k / 100k / 150k | 0.187 / 0.314 / 0.442 | 0.196 / 0.326 / 0.458 |
| 60 s outage at 40k spans/s: spans held at full arena, block use | 1,018,435, 87 % | 1,174,032, 100 % |
| 60 s outage: LP delivered | 3,368,089 | 3,533,245 (+4.9 %) |
| 90 s slowdown: spans queued at the LP limit, block use | 904,985, 85 % | 1,039,974, 98 % |
| 90 s slowdown: LP refused / delivered | 9.5 % / 90.5 % | 7.0 % / 93.0 % |
| 300 s outage at 4k spans/s: spans held, block use | 540,467, 47 % | 1,046,057, 100 % |
| 300 s outage at 4k spans/s: LP refused from | 113 s into the stall | 228 s |
| 300 s outage at 4k spans/s: LP evicted / checkpoints refused | 319,303 (all) / 18,184 (3.3 %) | 0 / 0 |
| 300 s outage at 4k spans/s: LP delivered | 28 % | 86 % |

* Agents: 4–5 % less CPU per span, saturation about 400k instead of about 330k spans/s (a send now hands gRPC one view
  per run of adjacent memory instead of one per block).
* Gateway mode: 3.6–5.8 % more CPU per span, saturation unchanged (150–200k on 0.5 core). Not yet explained; it gains
  nothing from fewer views (it decodes) and pays the per-class intake lock and reference counting. A CPU profile of both
  binaries would show where.
* In the low-rate outage the packed arena never filled: checkpoints had used 3,237 of the 7,756 blocks above the LP
  limit when the stall ended, so no eviction was needed. The unpacked arena, half empty space, filled in half the time.
* Clients' drops (load generator, 8 requests in flight per client) are requests the receiver never read.

## Social Network (packed image; unpacked comparisons from 2026-11-20 and a same-day control)

| | Unpacked best req/s | Packed best req/s | Refused/evicted, any hop |
|---|---:|---:|---|
| Real work PB (vs 2026-11-20 share-based build) | 1,986 | 1,890 | none |
| Real work CGPB | 1,893 | 1,893 | none |
| Real work SB | 1,992 | 1,891 | none |
| Real work PB, same-day control (2026-11-29: unpacked `…T024137Z`, then packed again `…T030856Z`) | 1,896 | 1,892 | none |
| No work PB | 6,091 | 5,977 | none |
| No work CGPB | 5,944 | 6,055 | none |
| No work SB | 6,175 | 5,969 | none |

* All three packed real-work runs failed the 2,000 req/s step on 2026-11-29, which the 2026-11-20 unpacked PB and SB runs
  passed. The same-day unpacked control failed it too (1,829 req/s, p99 2.4 s): the cluster that day, not packing.
* No-work plateaus differ by −3.3 to +1.9 % in no consistent direction. Agent CPU per request unchanged, gateway within
  ±0.04 ms (the receiver is a small part of the gateway's work next to the ClickHouse exporter).
* Nothing reached a limit in any Social Network run; packing matters when data builds up (the synthetic stalls).
* Under packing, bytes per allocated block no longer measures held waste: a class gives up its open block as soon as
  nothing in it is live, so when queues drain between requests every request starts a new block (agents 94–96 %,
  gateway 100 %). What matters is block use while data is held (100 % in the synthetic stalls).

## Through eviction: 900 s stall at 4k spans/s (`evict_chain.sh`, scenario `evict900`)

| | Unpacked | Packed |
|---|---:|---:|
| LP refused from (s into the stall) | 119 | 243 |
| Arena full, checkpoints start evicting LP | 168 | 377 |
| No LP left; checkpoints refused from | 287 | 794 |
| Spans held when the arena filled | 540,467 (47 % of the block space used) | 1,074,284 (93 %) |
| Checkpoints delivered | 536,180 of 1,346,364 (39.8 %) | 1,204,869 (89.5 %) |
| LP refused at the door / evicted after ack / delivered | 76.6 % / 319,252 / 11.7 % | 64.5 % / 650,568 / 11.7 % |

Times corrected 2026-12-01: first computed by counting metrics rows, but the 0.5-CPU collector skipped 50 of its 1 s metrics ticks in the packed run (fewer in the unpacked), so row counts ran up to 40 s short. Now every clock is aligned to the sink's (loss_points.py).

* Both builds go through the same stages in the same order, and in both no checkpoint is refused while any LP is
  left (checkpoints are first refused exactly when the last LP is evicted).
* The packed arena holds twice the spans, so every stage comes about twice as late: checkpoints were admitted for
  794 s of the stall instead of 287 s, and 89.5 % instead of 39.8 % of them got through the 15 minutes.
* LP delivered is the same in both (11.7 %, about what was sent outside the stall): everything LP put into the arena
  during the stall was later evicted for checkpoints, as designed. The packed arena took more LP in (refused 64.5 %
  instead of 76.6 %) and so evicted more of it after the acknowledgement (650,568 against 319,252 spans).

## Arena vs a standard collector: when each class starts losing data (`standard_chain.sh`, 2026-12-01)

Standard = OTLP receiver, memory_limiter (Helm chart settings: check 5 s, limit 80 %, spike 25 %), batch, OTLP
exporter with its default queue (1,000 requests) and retry (300 s), GOMEMLIMIT 204MiB, no compression; config
`testbed/ab/standard.yaml`, same binary (`prioritycol.packed`), container, load (hp-fraction 0.33) and sink schedule
as the arena's packed runs. The class header is carried through batch only so the sink can count per class.
Figure `figures/loss_points.{pdf,png}` (`loss_points.py`, clocks aligned to the sink's); numbers `figures/loss_points.json`.

| Seconds into the stall | 900 s @ 4k: arena | 900 s @ 4k: standard | 60 s @ 40k: arena | 60 s @ 40k: standard |
|---|---:|---:|---:|---:|
| LP refused from | 243 | 59 | 25 | 8 |
| LP lost after ack from | 377 (evicted) | 261 (retry expiry, class-blind) | 40 (evicted) | never |
| Checkpoints refused from | 794 | 59 | never | 8 |
| Checkpoints delivered | 89.5 % | 17.7 % | 100 % | 67.0 % |
| LP delivered | 11.7 % | 17.7 % | 73.3 % | 66.9 % |
| Spans delivered, all | 1.52M of 4.08M | 0.72M of 4.08M | 5.91M of 7.20M | 4.82M of 7.20M |

* The standard collector refuses both classes from the same second, in proportion, and delivers the same share of
  each; it fills its memory limit with about a quarter of what the arena holds (refusing from 59 s vs 243 s at 4k/s).
* In the 60 s outage the arena never refused a checkpoint; the standard collector refused a third of them.
* The standard collector also kept refusing for ~8 s after the stall ended (memory_limiter checks every 5 s), and
  the load lost 349k spans client-side (acks too slow); both are in its "refused" curves.

## Arena vs a standard collector (2026-12-01, `standard_chain.sh`, figure `figures/loss_points.{pdf,png}`)

Standard collector (`standard.yaml`, same binary prioritycol.packed, same container, load and hp-fraction 0.33 as the
arena's packed runs): OTLP receiver, memory_limiter as in the collector's Helm chart (check every 5 s, limit 80 %,
spike 25 %), batch (defaults), OTLP exporter with its default sending queue (1,000 requests, 10 consumers) and retry
(5 s to 30 s, given up after 300 s), GOMEMLIMIT 204MiB (80 %), no compression. The class header is carried through
batch only so the sink can count per class. Times in seconds since the gateway stalled, all clocks aligned to the sink.

| | Arena, 900 s stall at 4k/s | Standard, same | Arena, 60 s stall at 40k/s | Standard, same |
|---|---:|---:|---:|---:|
| First LP lost | 243 (refused) | 59 | 25 (refused) | 8 |
| LP lost after ack from | 377 (evicted) | 261 (either class) | 40 (evicted) | none |
| First checkpoint lost | 794 (no LP left) | 59 (with LP) | none | 8 (with LP) |
| Checkpoints delivered | 89.5 % | 17.7 % | 100 % | 67.0 % |
| LP delivered | 11.7 % | 17.7 % | 73.3 % | 66.9 % |
| All spans delivered | 1,524,005 (37.4 %) | 723,225 (17.7 %) | 5,908,166 (82.1 %) | 4,818,557 (66.9 %) |

* The standard collector loses both classes from the same second and in the same proportion; the arena loses only
  LP until no LP is left, and delivers twice (900 s) or 1.23x (60 s) the spans in total.
* Standard, 900 s: the memory limiter refuses everything from 59 s on. Its exporter drops batches whose 300 s of
  retries ran out (12,000 spans after ack: 3,952 checkpoints, 8,048 LP); after the first 4,000 (262-301 s) memory fell
  under the limit at the next 5 s check and it accepted 16k spans (311-315 s), then refused again. It held about
  270k spans in the stall; the arena about 1.07M.

Single-chart versions (`loss_single.py`, `figures/loss_single_{evict900,outage60}.{pdf,png}`): x is the stall only, y is
each class's spans lost so far as a share of the spans it sent during the stall. 900 s stall: arena LP 100 % (from
244 s), arena checkpoints 12 % (from 795 s), standard 93 % of both classes (from 60 s). 60 s stall: arena LP 77 % (from
26 s), arena checkpoints 0 %, standard 84 % of both (from 9 s). Over the whole run (incl. 60 s before and after the
stall) the arena delivered 11.7 % of LP: exactly the LP sent outside the stall.

Per-timestep versions (`loss_rate.py`, `figures/loss_rate_{evict900,outage60}.{pdf,png}`; 5 s and 2 s intervals): share
of each class's spans answered in the interval that were refused or not accepted in time, plus the arena's evictions of
accepted LP as a share of LP answered. 900 s stall: standard 100 % of both from ~60 s (two one-interval dips where its
memory_limiter's forced GC got under the soft limit, e.g. GC 18:03:09, refusing again 18:03:14); arena LP 100 % from
244 s, evicting ~58 % of arriving LP's worth from 377 s; checkpoints 100 % refused only from 795 s. 60 s stall: standard
100 % of both from ~10 s until ~10 s after recovery; arena LP 100 % from 26 s, no checkpoint refused.

## Three designs: arena vs the previous priority processor pipeline vs standard (`old_chain.sh`, 2026-12-01)

Previous = `old.yaml` (pre-decode priorityotlp receiver, three-watermark priority processor, batch, LP-evicting queue
stage; processor code unchanged since 2026-09-25), same binary, container, load and sink schedule. Its queue stage logs
per-class after-ack losses (LP evicted incl. ultrasoft wipes, failed sends). Lane charts `figures/loss_lanes_{evict900,
outage60}` (`loss_lanes.py`); line version `figures/loss_rate3_evict900` (`loss_rate3.py`).

| | 900 s @ 4k: arena | previous | standard | 60 s @ 40k: arena | previous | standard |
|---|---:|---:|---:|---:|---:|---:|
| LP refused from (s into the stall) | 243 | ~1 | 59 | 25 | ~1 | 8 |
| Checkpoints refused from | 794 | 187 | 59 | never | 18 | 8 |
| Checkpoints lost in the stall | 12 % | 78 % | 93 % | 0 % | 67 % | 84 % |
| LP lost in the stall | 100 % | 100 % | 93 % | 77 % | 97 % | 84 % |
| Checkpoints delivered (whole run) | 89.5 % | 30.5 % | 17.7 % | 100 % | 76.0 % | 67.0 % |
| LP delivered (whole run) | 11.7 % | 11.2 % | 17.7 % | 73.3 % | 61.2 % | 66.9 % |

* The previous pipeline sheds LP within a second of the stall (its all-spans mark), then holds only ~254k checkpoint
  spans before refusing checkpoints from 187 s; it evicted only 290 LP spans after accepting them.
