#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-29): HotelReservation NO-TRACING ramps, stock dataset ("baseline") vs the seeded
# dataset (2,000 hotels, 5,000 users, ~20 reservation rows per hotel and night; examples/dsb_hotel/scripts/
# seed_hotels.js via utils/dsb_hotel_seed.py), SAME SearchHandler workload and SAME stack as the September final
# campaign (admissionotel500m agents, ClickHouse gateway 2 CPU, GOGC=off GOMEMLIMIT=1GiB gctrace, 30 s points,
# 1k steps from 2,000 to the kind's plateau, no trace capture), n=1 each, fresh deployment per root.
# The cluster registry was empty (rebuilt October 9), so the collector and every base image were rebuilt / re-pushed
# first (collector: ~/opentelemetry-collector-contrib HEAD b8407ec848 build-and-push.sh; bases: docker pull + push).
# usage: setsid nohup hotel_dataset_chain.sh > state/hotel_dataset_chain.log 2>&1 &
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/hotel_dataset_chain.pid
# 0. the collector image (built and pushed separately: state/collector_build.log)
until [ -n "$(digest otelcontribcol latest)" ]; do sleep 30; done
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); log "collector $COL"
docker image inspect "$COL" >/dev/null 2>&1 || docker pull "$COL" >/dev/null
# 1. every base image the manifests pin by registry digest
for r in mongo:4.4 memcached:latest clickhouse-server:24.8 python:3.12-slim jaegertracing-all-in-one:latest docker.elastic.co-elasticsearch-elasticsearch:7.17.20; do
  [ -n "$(digest ${r%%:*} ${r##*:})" ] || fail "registry lacks $r"
done
# 2. pin the ClickHouse server and the Jaeger-API shim (prepare_dsb_sn_nw constants) to the rebuilt registry
CH="$REG/clickhouse-server@$(digest clickhouse-server 24.8)"; SHIM="$REG/python@$(digest python 3.12-slim)"
CH="$CH" SHIM="$SHIM" $PY - <<'PYEOF'
import os, pathlib, re
p = pathlib.Path('/users/tomislav/blueprint-perf/utils/prepare_dsb_sn_nw.py'); s = p.read_text()
s, n1 = re.subn(r"'image': '10\.10\.1\.1:30000/clickhouse-server@sha256:[0-9a-f]+'", f"'image': '{os.environ['CH']}'", s)
s, n2 = re.subn(r"^SHIM_IMAGE = '10\.10\.1\.1:30000/python@sha256:[0-9a-f]+'", f"SHIM_IMAGE = '{os.environ['SHIM']}'", s, flags=re.M)
assert n1 == 1 and n2 == 1, (n1, n2)
note = "# Tomislav-RetCtx (2026-10-29): the registry was rebuilt empty on October 9; clickhouse/clickhouse-server:24.8 and\n# python:3.12-slim were pulled from Docker Hub and pushed, these are their digests there (state/hotel_dataset_chain.sh).\n"
if note not in s:
    s = s.replace("CLICKHOUSE = {", note + "CLICKHOUSE = {", 1)
p.write_text(s); print('pinned', os.environ['CH'], os.environ['SHIM'])
PYEOF
# 3. prepare: Blueprint code generation + manifests, no-tracing kind only
SRC=$DH/retctx-hotelds-src-$(date -u +%Y%m%dT%H%MZ); echo $SRC > $ST/hotelds_src_root.txt
(cd $REPO && $PY utils/prepare_dsb_hotel.py --out $SRC --collector-image "$COL" --kinds nt) > $ST/hotelds_prepare.log 2>&1 || { tail -5 $ST/hotelds_prepare.log; fail prepare; }
log "prepared $SRC"
# 4. a backend manifest holding the Jaeger and Elasticsearch digests build_dsb_sn_nw pins (never deployed: ClickHouse backend)
J="$REG/jaegertracing-all-in-one@$(digest jaegertracing-all-in-one latest)"; E="$REG/docker.elastic.co-elasticsearch-elasticsearch@$(digest docker.elastic.co-elasticsearch-elasticsearch 7.17.20)"
cat > $ST/backend-manifest.yaml <<EOF2
apiVersion: apps/v1
kind: Deployment
metadata: {name: jaeger-v-es-x-ctr}
spec: {template: {spec: {containers: [{name: jaeger, image: "$J"}]}}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: elasticsearch-v-es-x-ctr}
spec: {template: {spec: {containers: [{name: elasticsearch, image: "$E"}]}}}
EOF2
# 5. build and push the eight no-tracing service images, pin every digest
(cd $REPO && $PY utils/build_dsb_sn_nw.py --out $SRC --backend-manifest $ST/backend-manifest.yaml) > $ST/hotelds_build.log 2>&1 || { tail -5 $ST/hotelds_build.log; fail build; }
log "built $SRC"
# 6. derive the two campaign roots
COMMON="--source $SRC --provenance-from $SRC --collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 2000 1000 60000) --kinds nt"
TS=$(date -u +%Y%m%dT%H%M%SZ); RB=$DH/retctx-hotelds-base-$TS; R2=$DH/retctx-hotelds-2k-$TS
(cd $REPO/utils && $PY derive_dsb_sn_nw.py $COMMON --out $RB --note "HotelReservation real work, NO TRACING, stock dataset (80 hotels, 27 rate plans, 501 users), SearchHandler only, n=1, 1k steps from 2000 to the plateau; September final stack") > $ST/hotelds_base_derive.log 2>&1 || { tail -5 $ST/hotelds_base_derive.log; fail "derive base"; }
(cd $REPO/utils && $PY derive_dsb_sn_nw.py $COMMON --hotel-seed hotels=2000,users=5000,reservations=20 --out $R2 --note "HotelReservation real work, NO TRACING, seeded dataset: 2000 hotels over the query box, a rate plan per hotel, 5000 users, Poisson(20) reservation rows per hotel and night, DSB indexes; SearchHandler only, n=1, 1k steps from 2000 to the plateau; September final stack") > $ST/hotelds_2k_derive.log 2>&1 || { tail -5 $ST/hotelds_2k_derive.log; fail "derive 2k"; }
echo "$RB $R2" > $ST/hotelds_roots.txt; log "derived $RB and $R2"
grep -q '^kind: Job' $R2/builds/nt/manifest.yaml || fail "2k manifest lacks the seeding Job"
! grep -q '^kind: Job' $RB/builds/nt/manifest.yaml || fail "baseline manifest has a seeding Job"
# 7. run, baseline first
for R in $RB $R2; do
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/hotelds_run_$(basename $R).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $R).log; fail "run $R"; }
  log "done $R"
done
log "CHAIN COMPLETE"
