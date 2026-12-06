#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-16, "yeah do it" to an end-to-end run of the priorityarena receiver on the Social Network):
# pb twice, back to back, with the protocol and stack of the Nov 6 campaign (snbd_campaign_chain.sh: ramp, Redis
# snapshots off, NIC tuning verified), on one collector image built from the contrib fork's priority-arena branch:
#   1. baseline: the priority processor pipeline exactly as in the Nov 6 campaign;
#   2. arena:    --priority-arena (priorityarena receiver on the agents and the gateway, marks 55 % / 80 % of the
#                container as the profile's soft / hard percentages).
# Usage: arena_e2e_chain.sh <collector image digest reference> [RUN LABEL SUFFIX]
set -uo pipefail
ST=/users/tomislav/deployments/dsb-hotel/state
IMG=${1:?collector image digest reference}; SUF=${2:-r1}
case $IMG in *@sha256:*) ;; *) echo "image must be a digest reference"; exit 1;; esac
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $ST/arena_e2e_chain.pid
log "baseline pb ($IMG)"
COLLECTOR_IMAGE=$IMG NIC_CHECK=1 NOTE_EXTRA="priorityarena end-to-end A/B, baseline: the Nov 6 priority processor pipeline on the priority-arena image" \
  bash $ST/snbd_campaign_chain.sh off pb:arena-base-$SUF > $ST/arena_e2e_base_$SUF.log 2>&1
log "baseline: $(tail -1 $ST/arena_e2e_base_$SUF.log)"
log "arena pb"
COLLECTOR_IMAGE=$IMG NIC_CHECK=1 DERIVE_EXTRA=--priority-arena NOTE_EXTRA="priorityarena end-to-end A/B: priorityarena receiver on agents and gateway (LP 55 %, all 80 % of the container)" \
  bash $ST/snbd_campaign_chain.sh off pb:arena-$SUF > $ST/arena_e2e_arena_$SUF.log 2>&1
log "arena: $(tail -1 $ST/arena_e2e_arena_$SUF.log)"
log "ARENA E2E COMPLETE"
