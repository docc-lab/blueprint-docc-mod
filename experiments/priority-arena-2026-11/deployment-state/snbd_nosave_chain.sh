#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-06: "investigate if avoiding snapshots or altering snapshotting settings changes the
# intermittent bad points ... do not spend too much time on it"): ONE no-tracing ramp of the upstream-matching Social
# Network with the Redis caches' RDB snapshots OFF (CONFIG SET save "" right after the deploy, derive --redis-save ''),
# otherwise identical to snbd_ramps_chain.sh's nt ramp (retctx-snbd-nt-20261106T073101Z, snapshots at the image default
# "3600 1 300 100 60 10000", as upstream). Reuses the built images.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/snbd_nosave_chain.pid
# Tomislav-RetCtx (2026-11-05): the collector is PINNED to the validated Oct 29 build. Registry tags were rewritten from
# the internet (state/registry_cleanup_*.json); never resolve a tag here. The digest pull verifies the content.
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
curl -sf -o /dev/null -H "Accept: application/vnd.docker.distribution.manifest.v2+json" "http://$REG/v2/otelcontribcol/manifests/${COL#*@}" || fail "pinned collector missing from registry"
[ -f $ST/sn_provenance/plan.json ] && [ -f $ST/sn_provenance/monitor_nw.py ] || fail "no provenance"
[ -f $ST/sn-backend-manifest.yaml ] || fail "no backend manifest"
kubectl get ns dsb-sn > /dev/null 2>&1 || kubectl create ns dsb-sn > /dev/null
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --probe-rate 500 --probe-seconds 60 --probe-cooldown 60 --rates $(seq -s ' ' 100 100 60000)"
build_stage() {  # $1 = tag (nt | trace), $2 = kinds (comma)
  local TAG=$1 PK=$2 TS=$(date -u +%Y%m%dT%H%M%SZ) SRC=""
  if [ -f $ST/snbd_${TAG}_src_root.txt ]; then
    SRC=$(cat $ST/snbd_${TAG}_src_root.txt)
    for k in ${PK//,/ }; do [ -f $SRC/builds/$k/build-complete.json ] || SRC=""; done
  fi
  if [ -n "$SRC" ]; then log "reusing built source $SRC"; return; fi
  SRC=$DH/retctx-snbd-$TAG-src-$TS; mkdir -p $SRC/logs
  log "prepare $TAG ($PK) -> $SRC"
  (cd $REPO && $PY utils/prepare_dsb_sn_nw.py --bounded --out $SRC --collector-image "$COL" --kinds $PK --provenance $ST/sn_provenance) > $ST/snbd_${TAG}_prepare.log 2>&1 || { tail -5 $ST/snbd_${TAG}_prepare.log; fail "prepare $TAG"; }
  echo $SRC > $ST/snbd_${TAG}_src_root.txt
  log "build $TAG"
  (cd $REPO && $PY utils/build_dsb_sn_nw.py --out $SRC --backend-manifest $ST/snbd-backend-manifest.yaml) > $ST/snbd_${TAG}_build.log 2>&1 || { tail -5 $ST/snbd_${TAG}_build.log; fail "build $TAG"; }
  log "built $TAG"
}
run_stage() {  # $1 = tag, $2 = kinds (space), $3 = note
  local TAG=$1 DK=$2 NOTE=$3 TS=$(date -u +%Y%m%dT%H%M%SZ); local SRC=$(cat $ST/snbd_${TAG}_src_root.txt)
  local R=$DH/retctx-snbd-$TAG-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK "${EXTRA[@]}" --kinds $DK --out $R --note "$NOTE") > $ST/snbd_${TAG}_derive.log 2>&1 || { tail -5 $ST/snbd_${TAG}_derive.log; fail "derive $TAG"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/snbd_${TAG}_derive.log 2>&1 || { tail -5 $ST/snbd_${TAG}_derive.log; fail "fit $TAG"; }
  echo $R >> $ST/snbd_roots.txt; log "derived and fitted $R"
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/snbd_run_$(basename $R).log 2>&1 || { tail -5 $ST/snbd_run_$(basename $R).log; for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done; fail "run $R"; }
  log "done $R"
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
}
EXTRA=(--redis-save '')
build_stage nt nt                 # reuses the built images
run_stage nt nt "UPSTREAM-MATCHING Social Network (workflow snbounded), ComposePost only, NO TRACING, REDIS SNAPSHOTS OFF (CONFIG SET save '' after the deploy; investigation of the intermittent bad ramp points, user 2026-11-06), n=1: pre-fill to at least 128 posts per posting user, 500 req/s probe, 100 req/s steps from 100 to the plateau, 60 s cool-down, closing 500 req/s probe; September final stack; placement fit_cluster_8core_sn"
log "CHAIN COMPLETE"
