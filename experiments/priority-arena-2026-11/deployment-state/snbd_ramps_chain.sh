#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-06: "after this, run the no-tracing and vanilla ramps"): waits for snbd_chain.sh (build
# + nt validation of the upstream-matching Social Network) to finish; if it completed, runs one no-tracing ramp and one
# vanilla ramp with the same protocol (pre-fill, 500 req/s probe, 100 req/s steps to the plateau, 30 s, cool-down,
# closing probe, n=1, September final stack), reusing the images that chain built. Each run is torn down afterwards.
# Tomislav-RetCtx (user 2026-11-06): UPSTREAM-MATCHING Social Network (workflow examples/dsb_sn/workflow/snbounded, specs
# docker_<kind>_es_bd, app snbd): the Blueprint implementation reimplements upstream DeathStarBench's handlers
# operation for operation (timelines grow without limit, as upstream's), user and post caches on memcached, and
# upstream's user<->social-graph call cycle over gRPC (no userid service; Blueprint cycle support added 2026-11-06).
# Earlier runs of this chain: v1 no read-back (retctx-snbd-nt-20261105T222458Z, files *.v1-noreadback.*), v2 capped
# upstream write path (retctx-snbd-nt-20261105T235735Z, files *.v2-capped.*). Builds nt and v/pb/cgpb/sb images, then
# runs ONE validation ramp (nt only): deploy + seed (registrations exercise user->social-graph, follows by username
# social-graph->user), warm-up, pre-fill until every posting user has at least 128 posts (verified in MongoDB), a 500
# req/s probe, the ramp (100 req/s steps from 100 to the plateau, 30 s, September final stack, --no-trace-capture), a
# 60 s cool-down and a closing 500 req/s probe; app state (timeline sizes, Redis memory) recorded at every point.
# The five-kind campaign is NOT started here (user decides after the validation).
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/snbd_ramps_chain.pid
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
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --kinds $DK --out $R --note "$NOTE") > $ST/snbd_${TAG}_derive.log 2>&1 || { tail -5 $ST/snbd_${TAG}_derive.log; fail "derive $TAG"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/snbd_${TAG}_derive.log 2>&1 || { tail -5 $ST/snbd_${TAG}_derive.log; fail "fit $TAG"; }
  echo $R >> $ST/snbd_roots.txt; log "derived and fitted $R"
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/snbd_run_$(basename $R).log 2>&1 || { tail -5 $ST/snbd_run_$(basename $R).log; for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done; fail "run $R"; }
  log "done $R"
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
}
log "waiting for snbd_chain.sh (build + nt validation)"
until grep -q "CHAIN COMPLETE\|CHAIN FAILED" $ST/snbd_chain.log 2>/dev/null; do sleep 30; done
grep -q "CHAIN COMPLETE" $ST/snbd_chain.log || fail "snbd_chain.sh did not complete; ramps not started"
build_stage nt nt                 # reuses the images snbd_chain.sh built
build_stage trace v,pb,cgpb,sb    # reuses the images snbd_chain.sh built
run_stage nt nt "UPSTREAM-MATCHING Social Network (workflow snbounded: upstream DeathStarBench handlers operation for operation, no cap, memcached user/post caches, user<->social-graph cycle over gRPC; 962 users, 37624 follows), ComposePost only, NO TRACING, n=1: pre-fill to at least 128 posts per posting user, 500 req/s probe, 100 req/s steps from 100 to the plateau, 60 s cool-down, closing 500 req/s probe; September final stack; placement fit_cluster_8core_sn (user 2026-11-06: no-tracing ramp)"
run_stage trace v "UPSTREAM-MATCHING Social Network (workflow snbounded: upstream DeathStarBench handlers operation for operation, no cap, memcached user/post caches, user<->social-graph cycle over gRPC; 962 users, 37624 follows), ComposePost only, VANILLA OpenTelemetry tracing through gRPC interceptors, n=1: pre-fill to at least 128 posts per posting user, 500 req/s probe, 100 req/s steps from 100 to the plateau, 60 s cool-down, closing 500 req/s probe; September final stack; placement fit_cluster_8core_sn (user 2026-11-06: vanilla ramp)"
log "CHAIN COMPLETE"
