#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-20: "run some end-to-end tests. You can also use no-work applications to try to drive
# higher app-based tracing loads"): zero-work Social Network ramps (snnw_campaign_chain.sh), one collector image built
# from the contrib fork's priority-arena branch with the size-ratio LP limit (uncommitted; patch
# deployments/prioab-20261120/sizeratio-0642cdf5.patch):
#   base:   the Nov 6 priority processor pipeline (no --priority-arena);
#   fixed:  --priority-arena (LP refused at 50 % of the container, checkpoints at 70 %);
#   ratio:  --priority-arena --arena-checkpoint-reserve 10 (checkpoint band 10 % x max(1, checkpoint/LP bytes per span)).
# PB in all three first, then CGPB and SB with the size ratio, then their baselines.
# Usage: nw_arena_chain.sh <collector image digest reference> [RUN LABEL SUFFIX]
set -uo pipefail
ST=/users/tomislav/deployments/dsb-hotel/state
IMG=${1:?collector image digest reference}; SUF=${2:-r1}
case $IMG in *@sha256:*) ;; *) echo "image must be a digest reference"; exit 1;; esac
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $ST/nw_arena_chain.pid
NOTE="priorityarena on the zero-work Social Network (image $IMG)"
run() {  # $1 = kind:label, $2 = derive flags, $3 = note
  log "$1 ($2)"
  COLLECTOR_IMAGE=$IMG NIC_CHECK=1 DERIVE_EXTRA="$2" NOTE_EXTRA="$NOTE: $3" \
    bash $ST/snnw_campaign_chain.sh default $1 > $ST/nw_arena_${1/:/_}.log 2>&1
  log "$1: $(tail -1 $ST/nw_arena_${1/:/_}.log)"
}
BASE="baseline: the Nov 6 priority processor pipeline"
FIXED="priorityarena, fixed LP limit 50 % / 70 % of the container"
RATIO="priorityarena, LP limit below a checkpoint band of 10 % x max(1, checkpoint/LP bytes per span)"
run pb:base-$SUF "" "$BASE"
run pb:fixed-$SUF "--priority-arena" "$FIXED"
run pb:ratio-$SUF "--priority-arena --arena-checkpoint-reserve 10" "$RATIO"
run cgpb:ratio-$SUF "--priority-arena --arena-checkpoint-reserve 10" "$RATIO"
run sb:ratio-$SUF "--priority-arena --arena-checkpoint-reserve 10" "$RATIO"
run cgpb:base-$SUF "" "$BASE"
run sb:base-$SUF "" "$BASE"
log "NW ARENA COMPLETE"
