#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-11: "ok wonderful, let's keep going with this"; then "Sure, go ahead and do the
# enlargement ... Let's run it"): once the fresh-points nt pilot (spikediag_fresh_chain.sh) has finished and the cluster
# is idle, apply the fixed NIC receive tuning on every node (nic_tuning.sh: RX ring 255 -> 2040, RPS over all 8 CPUs),
# verify it, snapshot every node's NIC counters, then the fresh-points protocol for every kind, uninstrumented, n=1:
# nt, v, pb, cgpb, sb (nt again so all five run the identical protocol, with the tuning, without captures).
ST=/users/tomislav/deployments/dsb-hotel/state
echo $$ > $ST/fresh_campaign_after_pilot.pid
log() { echo "$(date -u +%H:%M:%S) $*"; }
while kill -0 "$(cat $ST/spikediag_fresh_chain.pid)" 2>/dev/null; do sleep 30; done
log "pilot finished: $(tail -1 $ST/spikediag_fresh_chain.log)"
for i in $(seq 1 60); do [ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = 0 ] && break; sleep 10; done
[ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = 0 ] || { log "cluster not idle, not tuning"; exit 1; }
log "applying NIC tuning"
bash $ST/nic_tuning.sh apply
sleep 10
kubectl get nodes --no-headers | awk '{print $1, $2}' | tr '\n' ';'; echo
bash $ST/nic_tuning.sh verify || { log "NIC tuning not in place, campaign not started"; exit 1; }
kubectl get nodes --no-headers | grep -v " Ready " && { log "a node is not Ready after the tuning, campaign not started"; exit 1; }
for n in $(seq 0 14); do echo "node-$n $(ssh node-$n 'IF=$(ip -o -4 addr show | awk "/10\.10\.1\./{print \$2}"); sudo -n ethtool -S $IF | awk "/rx_fw_discards|rx_ftq_discards|rx_discards/{printf \"%s%s \", \$1, \$2}"; cat /sys/class/net/$IF/statistics/rx_missed_errors')"; done > $ST/nic_counters_campaign_start.txt
log "NIC counters at campaign start in nic_counters_campaign_start.txt"
PROTOCOL=fresh NIC_CHECK=1 NOTE_EXTRA="GOMAXPROCS = ceil(CPU limit), at least 2, per service (fit_cluster_8core_sn.py, user 2026-11-08/09); fresh-points protocol (user 2026-11-11), after the instrumented nt pilot retctx-snbd-diag-fresh-nt-20261111T223728Z; NIC RECEIVE TUNING on every node (user 2026-11-11, state/nic_tuning.sh): RX ring 2040 (was 255), RPS over all 8 CPUs (was off)" \
  exec bash $ST/snbd_campaign_chain.sh off nt:fresh-r1 v:fresh-r1 pb:fresh-r1 cgpb:fresh-r1 sb:fresh-r1
