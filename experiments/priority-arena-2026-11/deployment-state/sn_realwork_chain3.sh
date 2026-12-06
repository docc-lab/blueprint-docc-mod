#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-30 ~17:00 UTC): "can you also do the same measurement for social network?"
# CHAIN 3 (resumes chain 1 after the hotel profiling pass; builds first, runs after the lock): REAL-WORK Social Network (app snrw: Blueprint DSB Social Network, MongoDB + Redis, social graph seeded after every
# deploy) on this cluster with the hotel campaign's stack and protocol: ComposePost only, 100 req/s steps from 100 to
# the plateau, 30 s, n=1, September final stack, --no-trace-capture, interceptor builds.  nt first (prepare, build,
# derive, fit, run), then v pb cgpb sb from a second source root.  Each root's deployment is torn down after its run.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
mkdir -p $DH
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/sn_realwork_chain3.pid
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"
[ -f $ST/sn_provenance/plan.json ] && [ -f $ST/sn_provenance/monitor_nw.py ] || fail "no provenance"
[ -f $ST/sn-backend-manifest.yaml ] || fail "no backend manifest"   # 12 backends: 5 mongo, 5 redis, jaeger, elasticsearch (registry digests)
kubectl get ns dsb-sn > /dev/null 2>&1 || kubectl create ns dsb-sn > /dev/null
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 100 100 60000)"
build_stage() {  # $1 = tag (nt | trace), $2 = kinds for prepare (comma): prepare + build into SRC (host only)
  local TAG=$1 PK=$2
  local TS=$(date -u +%Y%m%dT%H%M%SZ); local SRC=""
  # resume: a source root whose every kind is built is reused (images already in the registry)
  if [ -f $ST/snrw_${TAG}_src_root.txt ]; then
    SRC=$(cat $ST/snrw_${TAG}_src_root.txt)
    for k in ${PK//,/ }; do [ -f $SRC/builds/$k/build-complete.json ] || SRC=""; done
  fi
  if [ -n "$SRC" ]; then log "reusing built source $SRC"; else
    [ -f $ST/snrw_${TAG}_src_root.txt ] && [ -d "$(cat $ST/snrw_${TAG}_src_root.txt)" ] && { log "removing incomplete source $(cat $ST/snrw_${TAG}_src_root.txt)"; rm -rf "$(cat $ST/snrw_${TAG}_src_root.txt)"; rm -rf $REPO/examples/dsb_sn/build_*_rw_$(basename $(cat $ST/snrw_${TAG}_src_root.txt) | sed 's/.*-//' | tr 'A-Z' 'a-z'); }
    SRC=$DH/retctx-snrw-$TAG-src-$TS
    mkdir -p $SRC/logs   # prepare_dsb_sn_nw.py writes into an existing root (prepare_dsb_hotel.py creates its own)
    log "prepare $TAG ($PK) -> $SRC"
    (cd $REPO && $PY utils/prepare_dsb_sn_nw.py --realwork --out $SRC --collector-image "$COL" --kinds $PK --provenance $ST/sn_provenance) > $ST/snrw_${TAG}_prepare.log 2>&1 || { tail -5 $ST/snrw_${TAG}_prepare.log; fail "prepare $TAG"; }
    echo $SRC > $ST/snrw_${TAG}_src_root.txt
    log "build $TAG"
    (cd $REPO && $PY utils/build_dsb_sn_nw.py --out $SRC --backend-manifest $ST/sn-backend-manifest.yaml) > $ST/snrw_${TAG}_build.log 2>&1 || { tail -5 $ST/snrw_${TAG}_build.log; fail "build $TAG"; }
  fi
}
run_stage() {  # $1 = tag, $2 = kinds for derive (space), $3 = note: derive + fit, wait for the hotel lock, run, tear down
  local TAG=$1 DK=$2 NOTE=$3
  local TS=$(date -u +%Y%m%dT%H%M%SZ); local SRC=$(cat $ST/snrw_${TAG}_src_root.txt)
  local R=$DH/retctx-snrw-$TAG-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --kinds $DK --out $R --note "$NOTE") > $ST/snrw_${TAG}_derive.log 2>&1 || { tail -5 $ST/snrw_${TAG}_derive.log; fail "derive $TAG"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/snrw_${TAG}_derive.log 2>&1 || { tail -5 $ST/snrw_${TAG}_derive.log; fail "fit $TAG"; }
  echo $R >> $ST/sn_realwork_roots.txt; log "derived and fitted $R"
  while [ -f $ST/hotel_prof.lock ]; do sleep 30; done   # the hotel profiling pass owns the cluster while this exists
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/snrw_run_$(basename $R).log 2>&1 || { tail -5 $ST/snrw_run_$(basename $R).log; fail "run $R"; }
  log "done $R"
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
}
# the first nt root (retctx-snrw-nt-20261030T174203Z) ran under the first placement (user-timeline db at 1000m -> wall at ~250 req/s); rerun
build_stage nt nt
build_stage trace v,pb,cgpb,sb
run_stage nt nt "Social Network real work (Blueprint DSB Social Network, MongoDB + Redis, socfb-Reed98 graph: 962 users, 37624 follows), ComposePost only, NO TRACING, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core_sn (September pinning sized for 8-thread nodes). Counterpart of the hotel cost measurement (user 2026-10-30)"
run_stage trace "v pb cgpb sb" "Social Network real work (Blueprint DSB Social Network, MongoDB + Redis, socfb-Reed98 graph: 962 users, 37624 follows), ComposePost only, vanilla then PB, CGPB, SB tracing through gRPC interceptors, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core_sn. Counterpart of the hotel cost measurement (user 2026-10-30)"
log "CHAIN COMPLETE"
