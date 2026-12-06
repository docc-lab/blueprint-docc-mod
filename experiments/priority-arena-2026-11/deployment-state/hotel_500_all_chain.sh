#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-30 05:15 UTC): "kill this whole set of runs and try 500 hotels" (the 1k set was killed
# after nt and v, both at the ~1,175 req/s plateau).  Five variants on a 500-hotel seed (users 5,000, Poisson(20)
# reservation rows per hotel-night unchanged): nt from the no-tracing source tree, then v pb cgpb sb (interceptor
# builds) from the tracing source tree.  Same stack and placement; 100 req/s steps from 100 to the plateau, 30 s, n=1.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/hotel_500_all_chain.pid
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"
SRC_NT=$(cat $ST/hotelds_src_root.txt); SRC_TR=$(cat $ST/hotelds_trace_src_root.txt)
[ -f $SRC_NT/builds/nt/build-complete.json ] || fail "nt build missing"; [ -f $SRC_TR/builds/sb/build-complete.json ] || fail "tracing builds missing"
SEED="--hotel-seed hotels=500,users=5000,reservations=20"
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 100 100 60000)"
TS=$(date -u +%Y%m%dT%H%M%SZ); RN=$DH/retctx-hotelds-500-nt-$TS; RT=$DH/retctx-hotelds-500-trace-$TS
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_NT --provenance-from $SRC_NT $STACK --kinds nt $SEED --out $RN --note "HotelReservation real work, seeded 500 hotels (5000 users, Poisson(20) reservation rows per hotel-night), SearchHandler only, NO TRACING, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core") > $ST/hotelds_500_derive.log 2>&1 || { tail -5 $ST/hotelds_500_derive.log; fail "derive nt"; }
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_TR --provenance-from $SRC_TR $STACK --kinds v pb cgpb sb $SEED --out $RT --note "HotelReservation real work, seeded 500 hotels (5000 users, Poisson(20) reservation rows per hotel-night), SearchHandler only, vanilla then PB, CGPB, SB tracing through gRPC interceptors, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core") >> $ST/hotelds_500_derive.log 2>&1 || { tail -5 $ST/hotelds_500_derive.log; fail "derive trace"; }
(cd $REPO/utils && $PY fit_cluster_8core.py $RN $RT) >> $ST/hotelds_500_derive.log 2>&1 || fail fit
for m in $RN/builds/nt $RT/builds/v $RT/builds/pb $RT/builds/cgpb $RT/builds/sb; do grep -q '^kind: Job' $m/manifest.yaml || fail "$m lacks the seeding Job"; grep -q 'HOTELS=500' $m/manifest.yaml || fail "$m lacks HOTELS=500"; done
echo "$RN $RT" > $ST/hotelds_500_roots.txt; log "derived and fitted $RN $RT"
for R in $RN $RT; do
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/hotelds_run_$(basename $R).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $R).log; fail "run $R"; }
  log "done $R"
done
log "CHAIN COMPLETE"
