#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-10: "I do not want to allow cpu bursting because there is the issue of lack of
# predictability... we should keep as many things controlled as possible - please try doing like 2 minutes per step"):
# LONG-STEP instrumented no-tracing ramp of the upstream-matching Social Network. Identical to the control runs of the
# spike investigation (spikediag_chain.sh: snapshots off, compose, GOMAXPROCS per CPU limit, same nt images, every CPU
# LIMIT KEPT, NIC untouched, the unchanged runner) except --seconds-per-rate 120 (wrk2 -d 120s; it resets its histogram
# after its 10 s calibration, so each point reports its last ~110 s). Instrumentation as spikediag_unlimit_chain.sh:
# kernel samplers on node-0..14 (0.5 s), 10 ms cgroup sampler on node-5/10/11, tcpdump on node-0/7/4 and on the MongoDB
# traffic of post-db and urlshorten-db, MongoDB logs. Captures are copied to /storage/tomislav/spikediag/<root>/
# (symlinked into <root>/diag) because they are ~4x the size of the 30 s runs.
# Guard: the workload only adds state, 4x faster per rate with 4x longer steps; hometimeline-cache (Redis, no memory
# limit, upstream) on node-2 (11 GiB) reached 3.5 GiB in a 30 s ramp. If node-2's MemAvailable falls below 1 GiB the
# runner is stopped (the chain logs it), so the node never runs out of memory.
# Usage: spikediag_long_chain.sh [N]
set -uo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
NODES="0 1 2 3 4 5 6 7 8 9 10 11 12 13 14"; FAST="5 10 11"; CAPS="0 7 5 11 4"
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() {
  log "CHAIN FAILED: $*"
  for n in $NODES; do ssh -o BatchMode=yes node-$n 'touch /var/tmp/spikediag.stop' > /dev/null 2>&1 || true; done
  for n in $CAPS; do ssh node-$n "sudo -n pkill -INT -x tcpdump" > /dev/null 2>&1 || true; done
  exit 1
}
echo $$ > $ST/spikediag_long_chain.pid
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 120 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --probe-rate 500 --probe-seconds 60 --probe-cooldown 60 --rates $(seq -s ' ' 100 100 60000)"
SRC=$(cat $ST/snbd_nt_src_root.txt); [ -f $SRC/builds/nt/build-complete.json ] || fail "no nt build"

start_diag() {  # $1 = root
  local R=$1 B=$(basename $1)
  mkdir -p $R/diag
  for n in $NODES; do
    scp -q $REPO/utils/spikediag_sampler.sh $REPO/utils/spikediag_fastcg.py node-$n:/tmp/ || fail "scp node-$n"
    ssh -o BatchMode=yes node-$n 'rm -f /var/tmp/spikediag.txt /var/tmp/spikediag-fastcg.txt /var/tmp/spikediag.stop; setsid nohup bash /tmp/spikediag_sampler.sh 10800 0.5 > /dev/null 2>&1 < /dev/null &' || fail "sampler node-$n"
  done
  for n in $FAST; do ssh node-$n 'setsid nohup python3 /tmp/spikediag_fastcg.py 10800 0.01 > /dev/null 2>&1 < /dev/null &' || fail "fastcg node-$n"; done
  for n in $CAPS; do
    ssh node-$n "sudo -n mkdir -p /storage/spikediag && sudo -n chown $USER /storage/spikediag" || fail "capture dir node-$n"
    ! ssh node-$n "pgrep -x tcpdump > /dev/null" || fail "a tcpdump already runs on node-$n"
  done
  ssh node-0 "sudo -n setsid nohup tcpdump -Z root -i vxlan.calico -s 96 -B 65536 -n -w /storage/spikediag/$B-node-0.pcap 'tcp port 2000' > /storage/spikediag/$B-node-0.tcpdump.log 2>&1 < /dev/null &"
  ssh node-7 "sudo -n setsid nohup tcpdump -Z root -i vxlan.calico -s 96 -B 65536 -n -w /storage/spikediag/$B-node-7.pcap 'tcp port 2000 or tcp port 12345' > /storage/spikediag/$B-node-7.tcpdump.log 2>&1 < /dev/null &"
  # Tomislav-RetCtx (2026-11-09): node-4 (text-service): every cross-node gRPC packet, to tell a stall of composepost from
  # one of text-service or urlshorten-service (the 700 req/s stall of control run 2 froze the path above both databases)
  ssh node-4 "sudo -n setsid nohup tcpdump -Z root -i vxlan.calico -s 96 -B 65536 -n -w /storage/spikediag/$B-node-4.pcap 'tcp port 12345' > /storage/spikediag/$B-node-4.tcpdump.log 2>&1 < /dev/null &"
  sleep 2
  for n in 0 7 4; do ssh node-$n "pgrep -x tcpdump > /dev/null" || fail "tcpdump node-$n not running"; done
  log "diag started for $R"
}
mongo_caps() {  # $1 = root; waits for the two databases, captures their MongoDB traffic on the pod's host veth
  local B=$(basename $1)
  for i in $(seq 1 120); do
    local ok=1
    for db in post-db urlshorten-db; do kubectl -n dsb-sn get pods --no-headers 2>/dev/null | grep "^$db-" | grep -q " Running " || ok=0; done
    [ $ok = 1 ] && break; sleep 5
  done
  for db in post-db urlshorten-db; do
    local line=$(kubectl -n dsb-sn get pods -o wide --no-headers | grep "^$db-")
    local ipaddr=$(echo "$line" | awk '{print $6}') node=$(echo "$line" | awk '{print $7}')
    local dev=$(ssh $node "ip route get $ipaddr" | grep -o 'dev [^ ]*' | awk '{print $2}')
    ssh $node "sudo -n setsid nohup tcpdump -Z root -i $dev -s 128 -B 65536 -n -w /storage/spikediag/$B-$db.pcap 'tcp port 27017' > /storage/spikediag/$B-$db.tcpdump.log 2>&1 < /dev/null &"
    log "mongo capture $db on $node ($dev)"
  done
}
stop_diag() {  # $1 = root
  local R=$1 B=$(basename $1) PC=/storage/tomislav/spikediag/$(basename $1)
  mkdir -p $PC
  for n in $NODES; do ssh -o BatchMode=yes node-$n 'touch /var/tmp/spikediag.stop' || true; done
  for n in $CAPS; do ssh node-$n "sudo -n pkill -INT -x tcpdump" || true; done
  sleep 3
  for n in $NODES; do
    scp -q node-$n:/var/tmp/spikediag.txt $R/diag/sampler-node-$n.txt && gzip -f $R/diag/sampler-node-$n.txt || log "no sampler file from node-$n"
  done
  for n in $FAST; do scp -q node-$n:/var/tmp/spikediag-fastcg.txt $R/diag/fastcg-node-$n.txt && gzip -f $R/diag/fastcg-node-$n.txt || log "no fastcg file from node-$n"; done
  for n in $NODES; do ssh node-$n 'rm -f /var/tmp/spikediag.txt /var/tmp/spikediag-fastcg.txt /var/tmp/spikediag.stop' || true; done
  for n in $CAPS; do
    ssh node-$n "sudo -n chmod a+r /storage/spikediag/$B-* 2>/dev/null" || true
    for f in $(ssh node-$n "ls /storage/spikediag/ | grep '^$B-'"); do
      scp -q node-$n:/storage/spikediag/$f $PC/ && ln -sf $PC/$f $R/diag/$f && ssh node-$n "sudo -n rm -f /storage/spikediag/$f" || log "copy failed node-$n $f"
    done
  done
  kubectl get pods -A -o json > $R/diag/pods-all.json 2>/dev/null || true
  log "diag collected into $R/diag"
}

memguard() {  # $1 = runner pid: stops the runner's process group if node-2 runs low on memory
  while kill -0 $1 2>/dev/null; do
    local avail=$(ssh -o BatchMode=yes node-2 "awk '/MemAvailable/{print int(\$2/1024)}' /proc/meminfo" 2>/dev/null)
    if [ -n "$avail" ] && [ "$avail" -lt 1024 ]; then
      log "MEMORY GUARD: node-2 MemAvailable ${avail} MiB < 1024 MiB, stopping the runner"
      pkill -TERM -P $1; kill -TERM $1
      return
    fi
    sleep 10
  done
}

N=${1:-1}
for i in $(seq 1 $N); do
  TS=$(date -u +%Y%m%dT%H%M%SZ); R=$DH/retctx-snbd-diag-long-nt-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --redis-save '' --kinds nt --out $R --note "LONG-STEP RAMP run $i/$N (user 2026-11-10: 'please try doing like 2 minutes per step'; no CPU bursting, every limit kept): UPSTREAM-MATCHING Social Network (workflow snbounded), ComposePost only, NO TRACING, REDIS SNAPSHOTS OFF, GOMAXPROCS = ceil(CPU limit) at least 2, 120 s per rate; instrumentation of the spike investigation (spikediag_long_chain.sh)") > $ST/spikediag_long_derive.log 2>&1 || { tail -5 $ST/spikediag_long_derive.log; fail "derive $i"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/spikediag_long_derive.log 2>&1 || fail "fit $i"
  echo $R >> $ST/spikediag_roots.txt; log "derived and fitted $R"
  start_diag $R
  log "run $R"
  mongo_caps $R &
  (cd $REPO/utils && exec $PY run_dsb_sn_nw.py run --out $R --skip-smoke > $ST/spikediag_run_$(basename $R).log 2>&1) &
  RP=$!
  memguard $RP &
  wait $RP; rc=$?
  if [ $rc = 0 ]; then log "done $R"; else tail -5 $ST/spikediag_run_$(basename $R).log; log "RUN FAILED $R (rc $rc)"; fi
  wait
  stop_diag $R
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
done
log "CHAIN COMPLETE"
