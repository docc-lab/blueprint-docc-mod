#!/usr/bin/env bash
# Tomislav-RetCtx (2026-11-29): same-day control for the real-work 2,000 req/s step. All three packed real-work runs
# (PB, CGPB, SB) collapsed at 2,000 on 2026-11-29; on 2026-11-20 the unpacked PB and SB runs passed it. To tell packing
# from the day: after reorder.sh, PB real work with the unpacked size-ratio image (61d16da8), then packed PB again.
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
ST=/users/tomislav/deployments/dsb-hotel/state
UNPACKED=10.10.1.1:30000/otelcontribcol@sha256:61d16da81047bcdfdae1bb27617baf187159d431da58f77343c790c5a556859a
PACKED=10.10.1.1:30000/otelcontribcol@sha256:e97f0e24e8c371cac6573b7c2b2785e1c927e4cc8d2ad3b28cf58d40953a6357
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $O/control.pid
until grep -q "REORDER COMPLETE" $O/reorder.log; do
  kill -0 $(cat $O/reorder.pid) 2>/dev/null || { log "reorder.sh ended without completing"; break; }
  sleep 30
done
RATIO="--priority-arena --arena-checkpoint-reserve 10"
run() {  # $1 = label, $2 = image
  log "real work pb $1"
  COLLECTOR_IMAGE=$2 NIC_CHECK=1 DERIVE_EXTRA="$RATIO" NOTE_EXTRA="same-day control, $1 arena (image $2), size-ratio LP limit" \
    bash $ST/snbd_campaign_chain.sh off pb:control-$1-r1 > $O/control_pb_$1.log 2>&1
  log "real work pb $1: $(tail -1 $O/control_pb_$1.log)"
}
run unpacked $UNPACKED
run packed $PACKED
log "CONTROL COMPLETE"
