#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-19, "yup yup, do it" to the adaptive LP limit, then "continue" to build the image, switch
# agents and gateway to the reserve and run the Social Network pair): Nov 6 campaign protocol (snbd_campaign_chain.sh:
# ramp, Redis snapshots off, NIC tuning verified), one collector image built from the contrib fork's priority-arena
# branch with the adaptive limit (uncommitted; patch in deployments/prioab-20261116/adaptive-lp-4348adcb.patch):
#   1. pb, fixed:    --priority-arena (LP refused at 50 % of the container, checkpoints at 70 %);
#   2. pb, adaptive: --priority-arena --arena-checkpoint-reserve 10 (top 10 % for checkpoints alone, LP below it
#                    limited to its share of the blocks admitted; 50 % until known);
#   3, 4. cgpb and sb, adaptive: the checkpoints' share each bridge learns.
# The trace images are rebuilt first: the Nov 6 build predates the SDK's config discovery change, and the runner now
# checks the configuration on every SDK metrics line before each load run.
# Usage: arena_adaptive_chain.sh <collector image digest reference> [RUN LABEL SUFFIX]
set -uo pipefail
ST=/users/tomislav/deployments/dsb-hotel/state
IMG=${1:?collector image digest reference}; SUF=${2:-r1}
case $IMG in *@sha256:*) ;; *) echo "image must be a digest reference"; exit 1;; esac
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $ST/arena_adaptive_chain.pid
# Rebuilt once, 2026-11-20 00:52 (retctx-snbd-trace-src-20261120T005253Z, OT_BRIDGE fixed); REBUILD=1 rebuilds again.
if [ "${REBUILD:-}" = 1 ] && [ -f $ST/snbd_trace_src_root.txt ]; then
  mv $ST/snbd_trace_src_root.txt $ST/snbd_trace_src_root.txt.before-adaptive-$SUF
  log "trace images will be rebuilt (previous source: $(cat $ST/snbd_trace_src_root.txt.before-adaptive-$SUF))"
fi
NOTE="priorityarena adaptive LP limit end to end (image $IMG)"
run() {  # $1 = kind:label, $2 = derive flags, $3 = note
  log "$1 ($2)"
  COLLECTOR_IMAGE=$IMG NIC_CHECK=1 DERIVE_EXTRA="$2" NOTE_EXTRA="$NOTE: $3" \
    bash $ST/snbd_campaign_chain.sh off $1 > $ST/arena_adaptive_${1/:/_}.log 2>&1
  log "$1: $(tail -1 $ST/arena_adaptive_${1/:/_}.log)"
}
run pb:arenafix-$SUF "--priority-arena" "fixed LP limit, 50 % / 70 % of the container"
run pb:arenaadapt-$SUF "--priority-arena --arena-checkpoint-reserve 10" "adaptive LP limit, reserve 10 % of the container"
run cgpb:arenaadapt-$SUF "--priority-arena --arena-checkpoint-reserve 10" "adaptive LP limit, reserve 10 % of the container"
run sb:arenaadapt-$SUF "--priority-arena --arena-checkpoint-reserve 10" "adaptive LP limit, reserve 10 % of the container"
log "ARENA ADAPTIVE COMPLETE"
