#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-28: "WE ALREADY HAVE BASELINE RESULTS DO WE NOT!!??"): synthetic part of the packed
# test, against the existing unpacked results (ramp400/sizeratio, v2/<scenario>/sizeratio: binary eeb0c01db4c5, the
# same as ~/prioab/prioritycol.unpacked). Waits for packed_chain.sh to finish its Social Network runs, stops it (it
# would wait for a baseline build that is not needed), then runs the packed binary through ramp400, outage60, slowdown
# and lowoutage, and the unpacked binary through lowoutage only (the one new scenario).
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $O/synthetic_packed.pid
until grep -q "zero work sb:" $O/packed_chain.log; do
  kill -0 $(cat $O/packed_chain.pid) 2>/dev/null || break
  sleep 30
done
if kill -0 $(cat $O/packed_chain.pid) 2>/dev/null; then
  pg=$(ps -o pgid= -p $(cat $O/packed_chain.pid) | tr -d ' '); kill -- -$pg; log "stopped packed_chain.sh (pgid $pg)"
fi
run() {  # $1 = binary label, $2 = scenario, $3 = HP fraction
  log "synthetic $2 $1"
  python3 $AB/run_ab.py sizeratio $2 --out $O/packing/$1/$2 --hp-fraction $3 --drain 30 --binary prioritycol.$1 \
    || log "FAILED synthetic $2 $1"
}
run packed ramp400 0.5
run packed outage60 0.33
run packed slowdown 0.33
run packed lowoutage 0.33
run unpacked lowoutage 0.33
log "SYNTHETIC COMPLETE"
