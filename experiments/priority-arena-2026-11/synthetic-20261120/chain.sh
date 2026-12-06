#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-20, "how about in a synthetic test where you drive spans to the collector?"): the
# fixed and the adaptive LP limit under stalls that fill the arena. Rig of prioab-20261116 (run_ab.py: load node-3,
# collector node-1 in 256 MiB / 0.5 CPU / GOMAXPROCS 1, sink node-2), collector bin/prioritycol built from the
# priority-arena tree with the adaptive limit (sha256 f2fc271835e2...), configs testbed/ab/{fixed,adaptive}.yaml,
# GOMEMLIMIT 40MiB, 40k spans/s from 16 clients, a third of the spans checkpoints (as in the Social Network).
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
echo $$ > $O/chain.pid
for sc in outage60 slowdown lpsurge; do
  for v in fixed adaptive; do
    echo "$(date -u +%H:%M:%S) $sc $v"
    python3 $AB/run_ab.py $v $sc --out $O/$sc --hp-fraction 0.33 --drain 30 || echo "$(date -u +%H:%M:%S) FAILED $sc $v"
  done
done
echo "$(date -u +%H:%M:%S) AB COMPLETE"
