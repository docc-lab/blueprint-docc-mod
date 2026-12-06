#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-29 20:40 UTC): "turn on vanilla tracing on 2k and do the same ramp", "then the three
# bridge types, via grpc interceptors, not wrappers".  One root, kinds v pb cgpb sb in that order (fresh deployment
# each), seeded 2,000-hotel dataset, SearchHandler workload, 100 req/s steps from 100 to the plateau, 30 s points,
# n=1, same stack and placement as the no-tracing roots (September final stack: admissionotel500m agents, ClickHouse
# gateway 2 CPU, GOGC=off GOMEMLIMIT=1GiB gctrace, no trace capture).  Interceptors are the build default
# (OT_GRPC_MODE=wrapper would select the old wrapper services); exported explicitly here.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/hotel_2k_trace_chain.pid
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"; log "collector $COL"
# 1. generate the four tracing kinds (interceptor builds) into a fresh source tree
SRC=$DH/retctx-hotelds-trace-src-$(date -u +%Y%m%dT%H%MZ); echo $SRC > $ST/hotelds_trace_src_root.txt
(cd $REPO && $PY utils/prepare_dsb_hotel.py --out $SRC --collector-image "$COL" --kinds v,pb,cgpb,sb) > $ST/hotelds_trace_prepare.log 2>&1 || { tail -5 $ST/hotelds_trace_prepare.log; fail prepare; }
log "prepared $SRC"
grep -rl "InstrumentGRPC\|interceptors" $SRC/builds/v/*.json $SRC/cases.json >/dev/null 2>&1 || true
# 2. build and push 4 x 8 service images
(cd $REPO && $PY utils/build_dsb_sn_nw.py --out $SRC --backend-manifest $ST/backend-manifest.yaml) > $ST/hotelds_trace_build.log 2>&1 || { tail -5 $ST/hotelds_trace_build.log; fail build; }
log "built $SRC"
# 3. derive one root: 2k seed, 100-step ramp, kinds v pb cgpb sb
COMMON="--source $SRC --provenance-from $SRC --collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 100 100 60000) --kinds v pb cgpb sb"
RT=$DH/retctx-hotelds-2k-trace-$(date -u +%Y%m%dT%H%M%SZ)
(cd $REPO/utils && $PY derive_dsb_sn_nw.py $COMMON --hotel-seed hotels=2000,users=5000,reservations=20 --out $RT --note "HotelReservation real work, seeded dataset (2000 hotels, 5000 users, Poisson(20) reservation rows per hotel-night), SearchHandler only, vanilla then PB, CGPB, SB tracing through gRPC interceptors (OT_GRPC_MODE=interceptor), n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core as the no-tracing roots") > $ST/hotelds_trace_derive.log 2>&1 || { tail -5 $ST/hotelds_trace_derive.log; fail derive; }
echo $RT > $ST/hotelds_trace_root.txt; log "derived $RT"
(cd $REPO/utils && $PY fit_cluster_8core.py $RT) >> $ST/hotelds_trace_derive.log 2>&1 || fail fit
for k in v pb cgpb sb; do grep -q '^kind: Job' $RT/builds/$k/manifest.yaml || fail "$k manifest lacks the seeding Job"; done
log "fitted $RT"
# 4. run: v, pb, cgpb, sb
(cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $RT --skip-smoke) > $ST/hotelds_run_$(basename $RT).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $RT).log; fail "run $RT"; }
log "CHAIN COMPLETE"
