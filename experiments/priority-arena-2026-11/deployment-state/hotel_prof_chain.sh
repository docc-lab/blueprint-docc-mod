#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-30 ~17:45 UTC): "the breakdown between the different components like time spent
# dealing with bloom filters, lehmer coding, ordinals, child counting, etc".  In-app CPU profiles of every hotel
# service (BRIDGES_PPROF) and every collector agent + gateway (pprof extension) for nt, v, pb, cgpb, sb at a fixed
# 1,000 req/s on the 2,000-hotel dataset (DSB 1..15-night stays), the configuration of the tracing-cost table.
# Runs in the cluster's idle window: waits for the Social Network no-tracing ramp to finish, stops the Social
# Network chain (its trace builds are host-only and restart in sn_realwork_chain2.sh, which waits for this lock
# before deploying), profiles, then releases the lock.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
SC=/tmp/claude-36637/-users-tomislav/a88fe9df-0a45-4997-b41a-2ae80fce2665/scratchpad
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; rm -f $ST/hotel_prof.lock; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/hotel_prof_chain.pid
# 1. wait for the Social Network no-tracing ramp: chain 1 logs "prepare trace" only after tearing nt down
log "waiting for the Social Network nt ramp to finish"
until grep -q 'prepare trace\|CHAIN FAILED\|CHAIN COMPLETE' $ST/sn_realwork_chain.log 2>/dev/null; do sleep 10; done
grep -q 'done /users/tomislav/deployments/dsb-sn/retctx-snrw-nt-' $ST/sn_realwork_chain.log || fail "Social Network nt did not complete"
touch $ST/hotel_prof.lock
P=$(cat $ST/sn_realwork_chain.pid); kill -0 $P 2>/dev/null && { kill -- -$P 2>/dev/null || true; sleep 3; log "stopped Social Network chain 1 (pgid $P)"; }
until [ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = "0" ]; do sleep 5; done
log "Social Network chain 3 (sn_realwork_chain3.sh) builds meanwhile and deploys after this lock"
# 2. derive + fit the two profiling roots
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"
SRC_NT=$(cat $ST/hotelds_src_root.txt); SRC_TR=$(cat $ST/hotelds_trace_src_root.txt)
SEED="--hotel-seed hotels=2000,users=5000,reservations=20"
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 90 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --app-pprof --pprof --repetitions 1 --rates 1000"
TS=$(date -u +%Y%m%dT%H%M%SZ); RN=$DH/retctx-hotelds-2k-prof-nt-$TS; RT=$DH/retctx-hotelds-2k-prof-trace-$TS
NOTE="HotelReservation real work, seeded 2000 hotels (5000 users, Poisson(20) reservation rows per hotel-night), SearchHandler only, DSB 1..15-night stays, ONE 90 s point at 1000 req/s with in-app pprof (BRIDGES_PPROF :6060 on every service) and the collector pprof extension (:1777); 60 s CPU profiles captured from every service, agent and gateway during the point (scratchpad/pprof_capture.sh -> <root>/profiles/<case>/). September final stack; placement fit_cluster_8core. Purpose: per-component cost breakdown of the tracing bridges (bloom filter, Lehmer coding, ordinals, child counting, baggage/carrier, span lifecycle, export)"
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_NT --provenance-from $SRC_NT $STACK --kinds nt $SEED --out $RN --note "$NOTE (nt)") > $ST/hotelds_prof_derive.log 2>&1 || { tail -5 $ST/hotelds_prof_derive.log; fail "derive nt"; }
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_TR --provenance-from $SRC_TR $STACK --kinds v pb cgpb sb $SEED --out $RT --note "$NOTE (v pb cgpb sb)") >> $ST/hotelds_prof_derive.log 2>&1 || { tail -5 $ST/hotelds_prof_derive.log; fail "derive trace"; }
(cd $REPO/utils && $PY fit_cluster_8core.py $RN $RT) >> $ST/hotelds_prof_derive.log 2>&1 || fail fit
for m in $RN/builds/nt $RT/builds/v $RT/builds/pb $RT/builds/cgpb $RT/builds/sb; do grep -q '^kind: Job' $m/manifest.yaml || fail "$m lacks the seeding Job"; grep -q 'BRIDGES_PPROF' $m/manifest.yaml || fail "$m lacks BRIDGES_PPROF"; done
echo "$RN $RT" > $ST/hotelds_prof_roots.txt; log "derived and fitted $RN $RT"
# 3. run each root with the capturer alongside (one capture per case: the capturer exits after its case, so it is
#    restarted for every case of the trace root)
for R in $RN $RT; do
  N=$(python3 -c "import json;print(len(json.load(open('$R/cases.json'))))")
  ( for i in $(seq $N); do $SC/pprof_capture.sh $R dsb-hotel 60; sleep 20; done ) > $ST/hotelds_prof_capture_$(basename $R).log 2>&1 &
  CAP=$!
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/hotelds_run_$(basename $R).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $R).log; kill $CAP 2>/dev/null || true; fail "run $R"; }
  wait $CAP || true
  log "done $R: $(find $R/profiles -name '*.pprof' -size +1k 2>/dev/null | wc -l) profiles"
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-hotel --ignore-not-found > /dev/null 2>&1 || true; done
done
until [ "$(kubectl get pods -n dsb-hotel --no-headers 2>/dev/null | wc -l)" = "0" ]; do sleep 5; done
rm -f $ST/hotel_prof.lock
log "CHAIN COMPLETE"
