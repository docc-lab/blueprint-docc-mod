#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-09: "You need to figure out what is causing this. I want a detailed report.
# Unexplained spikes are utterly unacceptable"): INTERVENTION runs of the spike investigation. Identical to
# spikediag_chain.sh (no-tracing snbd ramps, snapshots off, GOMAXPROCS per limit, same nt images, the unchanged runner,
# kernel samplers on node-0..14, tcpdump on node-0 / node-7 / node-4) except that post-db and urlshorten-db have NO CPU LIMIT
# (no CFS quota; their CPU request and node stay: utils/spikediag_unlimit.py). Additionally: 10 ms cgroup sampler
# (spikediag_fastcg.py) on node-5 / node-10 / node-11 and captures of the MongoDB traffic of post-db and urlshorten-db.
# The CONTROL runs are the two spikediag_chain.sh runs of 2026-11-09 (limits on).
# Usage: spikediag_unlimit_chain.sh N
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
echo $$ > $ST/spikediag_unlimit_chain.pid
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --probe-rate 500 --probe-seconds 60 --probe-cooldown 60 --rates $(seq -s ' ' 100 100 60000)"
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
  local R=$1 B=$(basename $1)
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
      scp -q node-$n:/storage/spikediag/$f $R/diag/ && ssh node-$n "sudo -n rm -f /storage/spikediag/$f" || log "copy failed node-$n $f"
    done
  done
  kubectl get pods -A -o json > $R/diag/pods-all.json 2>/dev/null || true
  log "diag collected into $R/diag"
}

N=${1:-2}
for i in $(seq 1 $N); do
  TS=$(date -u +%Y%m%dT%H%M%SZ); R=$DH/retctx-snbd-diag-unl-nt-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --redis-save '' --kinds nt --out $R --note "SPIKE DIAGNOSIS INTERVENTION run $i/$N (user 2026-11-09: 'You need to figure out what is causing this'): as spikediag_chain.sh (UPSTREAM-MATCHING Social Network, ComposePost only, NO TRACING, REDIS SNAPSHOTS OFF, GOMAXPROCS per CPU limit) but post-db and urlshorten-db WITHOUT CPU LIMIT (request and node kept; spikediag_unlimit.py)") > $ST/spikediag_unlimit_derive.log 2>&1 || { tail -5 $ST/spikediag_unlimit_derive.log; fail "derive $i"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/spikediag_unlimit_derive.log 2>&1 || fail "fit $i"
  (cd $REPO/utils && $PY spikediag_unlimit.py $R post-db urlshorten-db) >> $ST/spikediag_unlimit_derive.log 2>&1 || fail "unlimit $i"
  echo $R >> $ST/spikediag_roots.txt; log "derived, fitted and unlimited $R"
  start_diag $R
  log "run $R"
  mongo_caps $R &
  if (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/spikediag_run_$(basename $R).log 2>&1; then
    log "done $R"
  else
    tail -5 $ST/spikediag_run_$(basename $R).log; log "RUN FAILED $R"
  fi
  wait
  stop_diag $R
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
done
log "CHAIN COMPLETE"
