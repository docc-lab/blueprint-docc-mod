# Priority arena receiver experiments, November-December 2026

Record of the experiments behind the priority arena receiver (collector fork, `receiver/priorityarenareceiver`):
synthetic A/B runs on one collector container and end-to-end DeathStarBench Social Network campaigns.

| Directory | What |
|---|---|
| `synthetic-20261120/RESULTS.md` | All results and conclusions, newest sections last |
| `synthetic-20261120/figures/` | Figures; `loss_rate_*` (per time step) and `loss_single_*` (stall-only, cumulative) compare the arena, the previous priority processor pipeline and a standard memory_limiter collector |
| `synthetic-20261120/*.py` | Analysis and figure scripts (`loss_points.py` aligns all clocks to the sink's) |
| `synthetic-20261120/*.sh` | Run chains (`standard_chain.sh`, `old_chain.sh`, `evict_chain.sh`, ...) |
| `synthetic-20261120/packing/<binary or variant>/<scenario>/<config>/` | Raw runs: load and sink counters per second, collector log, cgroup samples, internal metrics |
| `synthetic-20261120/*.patch` | Patches of the receiver builds that were run |
| `synthetic-20261116/` | First A/B runs: old pipeline, arena, old pipeline without queue stage |
| `social-network/` | Social Network campaign roots (real work `snbd`, zero work `snnw`) for the arena runs |
| `deployment-state/` | Chain scripts and logs from the deployment state directory (all campaigns, Oct-Nov 2026) |
| `analysis/` | Further report scripts (adaptive limit, arena timelines, eviction phases, campaign comparisons) |

The harness that produced the synthetic runs is `receiver/priorityarenareceiver/testbed` in the collector fork
(`testbed/ab/run_ab.py`, configs in `testbed/ab/*.yaml`). Paths inside the scripts are those of the cluster the runs
were made on.

Not included (too large for the repository): Blueprint build trees, the October-November Social Network campaigns
before the arena (about 1.1 GB), the gRPC interceptor work directory (37 GB) and the spike-diagnosis captures (46 GB).
