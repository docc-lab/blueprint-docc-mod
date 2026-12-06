#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-29: "cpu went up? is this measurable? perhaps running the synthetic workload would be good
# so we can see if peak throughput dropped"): the synthetic tests move ahead of the zero-work Social Network runs. Waits
# for packed_chain.sh to finish real-work SB, stops it and synthetic_packed.sh, tears down anything it started, then:
#   synthetic: ramp400 packed (agent, forward mode; unpacked result exists), rampgw unpacked and packed (pipeline mode
#   into a nop exporter, new), outage60, slowdown, lowoutage packed (unpacked results exist except lowoutage), lowoutage
#   unpacked;
#   then zero-work Social Network PB, CGPB, SB with the packed image.
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
ST=/users/tomislav/deployments/dsb-hotel/state
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
IMG=10.10.1.1:30000/otelcontribcol@sha256:e97f0e24e8c371cac6573b7c2b2785e1c927e4cc8d2ad3b28cf58d40953a6357
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $O/reorder.pid
stop() { [ -f $1 ] && kill -0 $(cat $1) 2>/dev/null && { pg=$(ps -o pgid= -p $(cat $1) | tr -d ' '); kill -- -$pg; log "stopped $(basename $1 .pid) (pgid $pg)"; }; }
stop $O/synthetic_packed.pid
until grep -q "real work sb:" $O/packed_chain.log; do
  kill -0 $(cat $O/packed_chain.pid) 2>/dev/null || break
  sleep 3
done
stop $O/packed_chain.pid
sleep 5
for r in $(grep -ohE '/users/tomislav/deployments/dsb-sn/retctx-snnw-trace-2026112[89]T[0-9]+Z' $O/packed_snnw_*.log 2>/dev/null | sort -u); do
  for a in $r/run/*/applied.yaml; do [ -f "$a" ] && kubectl delete -f $a -n dsb-sn --ignore-not-found >/dev/null 2>&1; done
  echo "Not a measurement: the chain was stopped here to run the synthetic tests first (2026-11-29)." > $r/STOPPED.txt
  log "tore down $r"
done
for i in $(seq 1 60); do [ "$(kubectl -n dsb-sn get pods --no-headers 2>/dev/null | wc -l)" = 0 ] && break; sleep 5; done
log "dsb-sn pods: $(kubectl -n dsb-sn get pods --no-headers 2>/dev/null | wc -l)"
syn() {  # $1 = binary label, $2 = variant, $3 = scenario, $4 = HP fraction
  log "synthetic $3 $1 ($2)"
  python3 $AB/run_ab.py $2 $3 --out $O/packing/$1/$3 --hp-fraction $4 --drain 30 --binary prioritycol.$1 \
    || log "FAILED synthetic $3 $1"
}
syn packed sizeratio ramp400 0.5
syn unpacked gwpipe rampgw 0.5
syn packed gwpipe rampgw 0.5
syn packed sizeratio outage60 0.33
syn packed sizeratio slowdown 0.33
syn packed sizeratio lowoutage 0.33
syn unpacked sizeratio lowoutage 0.33
log "SYNTHETIC COMPLETE"
RATIO="--priority-arena --arena-checkpoint-reserve 10"
NOTE="priorityarena PACKED (image $IMG), LP limit below a checkpoint band of 10 % x max(1, checkpoint/LP bytes per span)"
for k in pb cgpb sb; do
  log "zero work $k packed"
  COLLECTOR_IMAGE=$IMG NIC_CHECK=1 DERIVE_EXTRA="$RATIO" NOTE_EXTRA="$NOTE" \
    bash $ST/snnw_campaign_chain.sh default $k:packed-r1 > $O/packed_snnw_$k.log 2>&1
  log "zero work $k: $(tail -1 $O/packed_snnw_$k.log)"
done
log "REORDER COMPLETE"
