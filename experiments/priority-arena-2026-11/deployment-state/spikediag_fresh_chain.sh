#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-11: "perhaps we need to reset every single time and then run a warmup and then just the
# main rate ... Let's try a grid starting at 500 RPS maybe"): FRESH-POINTS PILOT, no tracing. Every ramp point gets its own
# fresh deployment (run_dsb_sn_nw setup(): teardown, deploy, seeding, 20 s settle, 100 s warm-up, prefill to 128 posts per
# posting user), then 30 s at the point's own rate (not measured), then the measured 120 s point (wrk2 discards its
# first 10 s: ~110 s reported). Grid 500, 600, ... req/s until the plateau stop (3 points without +1 %). No probes.
# Everything else as the control runs of the spike investigation: snapshots off, compose, GOMAXPROCS per CPU limit, same
# nt images, every CPU LIMIT KEPT, NIC untouched. Instrumentation as spikediag_long_chain.sh (samplers on node-0..14,
# 10 ms cgroup sampler on node-5/10/11, tcpdump on node-0/7/4, MongoDB logs), adapted to one pod set per point: a pod
# watcher stores every pod set (diag/pods-<time>.json.gz, so the per-pod counters keep their names) and restarts the
# post-db / urlshorten-db captures and the database log streams for every new database pod. node-2 memory guard kept.
# Usage: spikediag_fresh_chain.sh [N]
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
echo $$ > $ST/spikediag_fresh_chain.pid
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 120 --fresh-points 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 500 100 60000)"
SRC=$(cat $ST/snbd_nt_src_root.txt); [ -f $SRC/builds/nt/build-complete.json ] || fail "no nt build"

start_diag() {  # $1 = root
  local R=$1 B=$(basename $1)
  mkdir -p $R/diag
  for n in $NODES; do
    scp -q $REPO/utils/spikediag_sampler.sh $REPO/utils/spikediag_fastcg.py node-$n:/tmp/ || fail "scp node-$n"
    ssh -o BatchMode=yes node-$n 'rm -f /var/tmp/spikediag.txt /var/tmp/spikediag-fastcg.txt /var/tmp/spikediag.stop; setsid nohup bash /tmp/spikediag_sampler.sh 36000 0.5 > /dev/null 2>&1 < /dev/null &' || fail "sampler node-$n"
  done
  for n in $FAST; do ssh node-$n 'setsid nohup python3 /tmp/spikediag_fastcg.py 36000 0.01 > /dev/null 2>&1 < /dev/null &' || fail "fastcg node-$n"; done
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
pod_watch() {  # $1 = root, $2 = runner pid: pod sets, per-pod database captures and log streams, while the runner lives
  local R=$1 B=$(basename $1) RP=$2 last="" js set line pod ipaddr node dev
  declare -A CAP LOGP
  while kill -0 $RP 2>/dev/null; do
    js=$(kubectl -n dsb-sn get pods -o json 2>/dev/null) || { sleep 5; continue; }
    set=$(echo "$js" | python3 -c "import json,sys; print(sorted(p['metadata']['uid'] for p in json.load(sys.stdin)['items']))" | md5sum)
    if [ "$set" != "$last" ]; then echo "$js" | gzip > $R/diag/pods-$(date -u +%Y%m%dT%H%M%SZ).json.gz; last=$set; fi
    for db in post-db urlshorten-db usertimeline-db user-db social-db; do
      line=$(kubectl -n dsb-sn get pods -o wide --no-headers 2>/dev/null | grep "^$db-" | grep " Running " | head -1)
      [ -n "$line" ] || continue
      pod=$(echo "$line" | awk '{print $1}')
      if [ "${LOGP[$db]:-}" != "$pod" ]; then
        setsid nohup kubectl -n dsb-sn logs -f --timestamps $pod > $R/diag/dblog-$db-$pod.txt 2>&1 < /dev/null &
        LOGP[$db]=$pod
      fi
      case $db in post-db|urlshorten-db) ;; *) continue ;; esac
      if [ "${CAP[$db]:-}" != "$pod" ]; then
        ipaddr=$(echo "$line" | awk '{print $6}'); node=$(echo "$line" | awk '{print $7}')
        dev=$(ssh $node "ip route get $ipaddr" | grep -o 'dev [^ ]*' | awk '{print $2}')
        # [c]ali: the pattern must not match this ssh command's own shell
        ssh $node "sudo -n pkill -INT -f 'tcpdump -Z root -i [c]ali'; sudo -n setsid nohup tcpdump -Z root -i $dev -s 128 -B 65536 -n -w /storage/spikediag/$B-$db-$pod.pcap 'tcp port 27017' > /storage/spikediag/$B-$db-$pod.tcpdump.log 2>&1 < /dev/null &"
        CAP[$db]=$pod; log "mongo capture $db $pod on $node ($dev)"
      fi
    done
    sleep 5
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
  gzip -f $R/diag/dblog-*.txt 2>/dev/null || true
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
  TS=$(date -u +%Y%m%dT%H%M%SZ); R=$DH/retctx-snbd-diag-fresh-nt-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --redis-save '' --kinds nt --out $R --note "FRESH-POINTS PILOT run $i/$N (user 2026-11-11: 'reset every single time and then run a warmup and then just the main rate'; grid from 500 req/s): UPSTREAM-MATCHING Social Network (workflow snbounded), ComposePost only, NO TRACING, REDIS SNAPSHOTS OFF, GOMAXPROCS = ceil(CPU limit) at least 2, every CPU limit kept; per point: fresh deployment + seeding + warm-up + prefill, 30 s at the point rate, 120 s measured; instrumentation of the spike investigation (spikediag_fresh_chain.sh)") > $ST/spikediag_fresh_derive.log 2>&1 || { tail -5 $ST/spikediag_fresh_derive.log; fail "derive $i"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/spikediag_fresh_derive.log 2>&1 || fail "fit $i"
  echo $R >> $ST/spikediag_roots.txt; log "derived and fitted $R"
  start_diag $R
  log "run $R"
  (cd $REPO/utils && exec $PY run_dsb_sn_nw.py run --out $R --skip-smoke > $ST/spikediag_run_$(basename $R).log 2>&1) &
  RP=$!
  memguard $RP &
  pod_watch $R $RP &
  wait $RP; rc=$?
  if [ $rc = 0 ]; then log "done $R"; else tail -5 $ST/spikediag_run_$(basename $R).log; log "RUN FAILED $R (rc $rc)"; fi
  wait
  stop_diag $R
  last=$(ls $R/run/*/setup-*/applied.yaml 2>/dev/null | tail -1)
  [ -n "$last" ] && kubectl delete -f $last -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true
done
log "CHAIN COMPLETE"
