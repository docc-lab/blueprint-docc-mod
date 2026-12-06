#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-29: "get to the point where we need eviction for LP and see what happens with the
# unpacked build and the packed build"): 4k spans/s, a third checkpoints, sink stalled for 900 s, so that both builds
# go through the LP limit, the band, eviction of LP for checkpoints and an arena of only checkpoints. Waits for the
# same-day control (control.sh) to free the nodes.
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $O/evict_chain.pid
until grep -q "CONTROL COMPLETE" $O/control.log; do
  kill -0 $(cat $O/control.pid) 2>/dev/null || break
  sleep 20
done
for i in $(seq 1 60); do [ "$(kubectl -n dsb-sn get pods --no-headers 2>/dev/null | wc -l)" = 0 ] && break; sleep 5; done
for v in unpacked packed; do
  log "evict900 $v"
  python3 $AB/run_ab.py sizeratio evict900 --out $O/packing/$v/evict900 --hp-fraction 0.33 --drain 30 --binary prioritycol.$v \
    || log "FAILED evict900 $v"
done
log "EVICT COMPLETE"
