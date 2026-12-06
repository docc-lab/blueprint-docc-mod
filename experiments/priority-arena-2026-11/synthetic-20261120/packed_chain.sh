#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-28: "Yes please [build the packed version]. And then in order to test things we can do
# both real-app loads AND synthetic ones that push the limits of capacity"): packed against unpacked arena. The Social
# Network runs go first, while the unpacked baseline is built; then the synthetic comparisons.
#   1. synthetic (run_ab.py, sizeratio.yaml, deployed marks): ramp to 500k spans/s, 60 s outage and 90 s slowdown at
#      40k spans/s, and a 300 s outage at 4k spans/s (small requests); the unpacked binary is built from 9078c3901a,
#      the packed one from the same tree plus the packing change (patch packed-<hash>.patch);
#   2. Social Network, packed image: upstream-matching real work, then zero work, PB, CGPB and SB with the size-ratio
#      LP limit (unpacked runs of 2026-11-20 are the comparison).
# Usage: packed_chain.sh <packed collector image digest reference>
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
ST=/users/tomislav/deployments/dsb-hotel/state
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
IMG=${1:?packed collector image digest reference}
case $IMG in *@sha256:*) ;; *) echo "image must be a digest reference"; exit 1;; esac
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $O/packed_chain.pid
RATIO="--priority-arena --arena-checkpoint-reserve 10"
NOTE="priorityarena PACKED (image $IMG), LP limit below a checkpoint band of 10 % x max(1, checkpoint/LP bytes per span)"
for k in pb cgpb sb; do
  log "real work $k packed"
  COLLECTOR_IMAGE=$IMG NIC_CHECK=1 DERIVE_EXTRA="$RATIO" NOTE_EXTRA="$NOTE" \
    bash $ST/snbd_campaign_chain.sh off $k:packed-r1 > $O/packed_snbd_$k.log 2>&1
  log "real work $k: $(tail -1 $O/packed_snbd_$k.log)"
done
for k in pb cgpb sb; do
  log "zero work $k packed"
  COLLECTOR_IMAGE=$IMG NIC_CHECK=1 DERIVE_EXTRA="$RATIO" NOTE_EXTRA="$NOTE" \
    bash $ST/snnw_campaign_chain.sh default $k:packed-r1 > $O/packed_snnw_$k.log 2>&1
  log "zero work $k: $(tail -1 $O/packed_snnw_$k.log)"
done
# the unpacked baseline is built from 9078c3901a while the Social Network runs; it is installed on node-1 as
# prioritycol.unpacked, and baseline.ok holds its sha256
for i in $(seq 1 360); do [ -f $O/baseline.ok ] && break; sleep 10; done
[ -f $O/baseline.ok ] || { log "NO BASELINE"; exit 1; }
log "baseline $(cat $O/baseline.ok)"
for sc in ramp400 outage60 slowdown lowoutage; do
  hpf=0.33; [ $sc = ramp400 ] && hpf=0.5
  for v in unpacked packed; do
    log "synthetic $sc $v"
    python3 $AB/run_ab.py sizeratio $sc --out $O/packing/$v/$sc --hp-fraction $hpf --drain 30 --binary prioritycol.$v \
      || log "FAILED synthetic $sc $v"
  done
done
log "SYNTHETIC DONE"
log "PACKED COMPLETE"
