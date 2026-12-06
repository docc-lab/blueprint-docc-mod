#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-09: "You need to figure out what is causing this. I want a detailed report.
# Unexplained spikes are utterly unacceptable"): INSTRUMENTED no-tracing ramps of the upstream-matching Social Network,
# protocol and stack identical to snbd_campaign_chain.sh (snapshots off, compose, GOMAXPROCS per CPU limit, same nt
# images), plus, for the whole run:
#   * spikediag_sampler.sh on node-0..14: TCP / softnet / NIC / conntrack / PSI / per-CPU / per-pod CFS counters, 0.5 s
#   * tcpdump (96-byte headers) on vxlan.calico of node-0 (load generator -> wrk2api, port 2000) and node-7 (wrk2api:
#     port 2000 in, gRPC port 12345 out)
# Everything lands in <root>/diag/. The runner itself is unchanged.
# Usage: spikediag_chain.sh N   (N instrumented nt ramps, one after another)
set -uo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
NODES="0 1 2 3 4 5 6 7 8 9 10 11 12 13 14"
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() {  # stops any sampler / capture this chain started, so nothing keeps running after a failure
  log "CHAIN FAILED: $*"
  for n in $NODES; do ssh -o BatchMode=yes node-$n 'touch /dev/shm/spikediag.stop' > /dev/null 2>&1 || true; done
  for n in 0 7; do ssh node-$n "sudo -n pkill -INT -x tcpdump" > /dev/null 2>&1 || true; done
  exit 1
}
echo $$ > $ST/spikediag_chain.pid
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --probe-rate 500 --probe-seconds 60 --probe-cooldown 60 --rates $(seq -s ' ' 100 100 60000)"
SRC=$(cat $ST/snbd_nt_src_root.txt); [ -f $SRC/builds/nt/build-complete.json ] || fail "no nt build"

start_diag() {  # $1 = root
  local R=$1
  mkdir -p $R/diag
  for n in $NODES; do
    scp -q $REPO/utils/spikediag_sampler.sh node-$n:/tmp/spikediag_sampler.sh || fail "scp node-$n"
    ssh -o BatchMode=yes node-$n 'rm -f /dev/shm/spikediag.txt; setsid nohup bash /tmp/spikediag_sampler.sh 10800 0.5 > /dev/null 2>&1 < /dev/null &' || fail "sampler node-$n"
  done
  # Tomislav-RetCtx (2026-11-09): node-0 is the machine this chain runs on, so never match tcpdump by command line
  # (pgrep/pkill -f would also match local shells and ssh commands quoting it): exact process name only (-x), and the
  # background launch is one command with every stream redirected, so ssh returns at once.
  for n in 0 7; do
    ssh node-$n "sudo -n mkdir -p /storage/spikediag && sudo -n chown $USER /storage/spikediag" || fail "capture dir node-$n"
    ! ssh node-$n "pgrep -x tcpdump > /dev/null" || fail "a tcpdump already runs on node-$n"
  done
  ssh node-0 "sudo -n setsid nohup tcpdump -Z root -i vxlan.calico -s 96 -B 65536 -n -w /storage/spikediag/$(basename $R)-node-0.pcap 'tcp port 2000' > /storage/spikediag/$(basename $R)-node-0.tcpdump.log 2>&1 < /dev/null &"
  ssh node-7 "sudo -n setsid nohup tcpdump -Z root -i vxlan.calico -s 96 -B 65536 -n -w /storage/spikediag/$(basename $R)-node-7.pcap 'tcp port 2000 or tcp port 12345' > /storage/spikediag/$(basename $R)-node-7.tcpdump.log 2>&1 < /dev/null &"
  sleep 2
  for n in 0 7; do ssh node-$n "pgrep -x tcpdump > /dev/null" || fail "tcpdump node-$n not running"; done
  log "diag started for $R"
}
stop_diag() {  # $1 = root
  local R=$1
  for n in $NODES; do ssh -o BatchMode=yes node-$n 'touch /dev/shm/spikediag.stop' || true; done
  for n in 0 7; do ssh node-$n "sudo -n pkill -INT -x tcpdump" || true; done
  sleep 3
  for n in $NODES; do
    scp -q node-$n:/dev/shm/spikediag.txt $R/diag/sampler-node-$n.txt && gzip -f $R/diag/sampler-node-$n.txt || log "no sampler file from node-$n"
    ssh node-$n 'rm -f /dev/shm/spikediag.txt /dev/shm/spikediag.stop' || true
  done
  for n in 0 7; do
    ssh node-$n "sudo -n chmod a+r /storage/spikediag/$(basename $R)-node-$n.*" || true
    scp -q node-$n:/storage/spikediag/$(basename $R)-node-$n.pcap $R/diag/ && scp -q node-$n:/storage/spikediag/$(basename $R)-node-$n.tcpdump.log $R/diag/ \
      && ssh node-$n "sudo -n rm -f /storage/spikediag/$(basename $R)-node-$n.*" || log "pcap copy failed node-$n"
  done
  kubectl get pods -A -o json > $R/diag/pods-all.json 2>/dev/null || true
  log "diag collected into $R/diag"
}

N=${1:-2}
for i in $(seq 1 $N); do
  TS=$(date -u +%Y%m%dT%H%M%SZ); R=$DH/retctx-snbd-diag-nt-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --redis-save '' --kinds nt --out $R --note "SPIKE DIAGNOSIS run $i/$N (user 2026-11-09: 'You need to figure out what is causing this'): UPSTREAM-MATCHING Social Network (workflow snbounded), ComposePost only, NO TRACING, REDIS SNAPSHOTS OFF, GOMAXPROCS = ceil(CPU limit) at least 2, protocol of snbd_campaign_chain.sh; plus kernel samplers on node-0..14 and tcpdump on node-0/node-7 (spikediag_chain.sh)") > $ST/spikediag_derive.log 2>&1 || { tail -5 $ST/spikediag_derive.log; fail "derive $i"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/spikediag_derive.log 2>&1 || fail "fit $i"
  echo $R >> $ST/spikediag_roots.txt; log "derived and fitted $R"
  start_diag $R
  log "run $R"
  if (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/spikediag_run_$(basename $R).log 2>&1; then
    log "done $R"
  else
    tail -5 $ST/spikediag_run_$(basename $R).log; log "RUN FAILED $R"
  fi
  stop_diag $R
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
done
log "CHAIN COMPLETE"
