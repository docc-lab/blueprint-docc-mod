#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-06: "run the 3 bridge variants... and then run everything again so we at least have
# n=2"): ramps of the upstream-matching Social Network (workflow snbounded, specs docker_<kind>_es_bd, app snbd) with the
# protocol of snbd_ramps_chain.sh (pre-fill, 500 req/s probe, 100 req/s steps to the plateau, 30 s, cool-down, closing
# probe, n=1 per run, September final stack), reusing the built images; each run is torn down afterwards.
# Usage: snbd_campaign_chain.sh SAVE RUN...   SAVE = off (Redis snapshots off: CONFIG SET save '' after the deploy) or
# default (the image default "3600 1 300 100 60 10000", as upstream); RUN = <kind>:<repetition label>, e.g. pb:r1.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/snbd_campaign_chain.pid
# Tomislav-RetCtx (2026-11-05): the collector is PINNED to the validated Oct 29 build. Registry tags were rewritten from
# the internet (state/registry_cleanup_*.json); never resolve a tag here. The digest pull verifies the content.
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
# Tomislav-RetCtx (user 2026-11-16, priorityarena end-to-end): COLLECTOR_IMAGE (env) overrides the collector, as a digest
# reference only; DERIVE_EXTRA (env) appends derive flags to every run (e.g. --priority-arena).
if [ -n "${COLLECTOR_IMAGE:-}" ]; then
  case $COLLECTOR_IMAGE in *@sha256:*) COL=$COLLECTOR_IMAGE;; *) fail "COLLECTOR_IMAGE must be a digest reference";; esac
fi
curl -sf -o /dev/null -H "Accept: application/vnd.docker.distribution.manifest.v2+json" "http://$REG/v2/otelcontribcol/manifests/${COL#*@}" || fail "pinned collector missing from registry"
[ -f $ST/sn_provenance/plan.json ] && [ -f $ST/sn_provenance/monitor_nw.py ] || fail "no provenance"
[ -f $ST/sn-backend-manifest.yaml ] || fail "no backend manifest"
kubectl get ns dsb-sn > /dev/null 2>&1 || kubectl create ns dsb-sn > /dev/null
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --probe-rate 500 --probe-seconds 60 --probe-cooldown 60 --rates $(seq -s ' ' 100 100 60000)"
# Tomislav-RetCtx (user 2026-11-11: "reset every single time and then run a warmup and then just the main rate";
# "a grid starting at 500 RPS"; after the nt pilot spikediag_fresh_chain.sh: "let's keep going with this"):
# PROTOCOL=fresh (env) = one fresh deployment per point (derive --fresh-points 30: seeding, warm-up, prefill, 30 s at
# the point rate, then 120 s measured), grid 500, 600, ... to the plateau stop, no probes. Unset = the ramp above.
PROTONOTE="pre-fill to at least 128 posts per posting user, 500 req/s probe, 100 req/s steps from 100 to the plateau, 60 s cool-down, closing 500 req/s probe"
if [ "${PROTOCOL:-}" = fresh ]; then
  STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 120 --fresh-points 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 500 100 60000)"
  PROTONOTE="FRESH POINTS: every point its own fresh deployment (seeding, settle, warm-up, pre-fill to at least 128 posts per posting user), 30 s at the point rate, then 120 s measured; 100 req/s steps from 500 to the plateau; no probes"
fi
cleanup() {  # $1 = root: deletes whatever deployment the run left (a fresh-points run: its last point's)
  local a
  for a in $1/run/*/applied.yaml $(ls $1/run/*/setup-*/applied.yaml 2>/dev/null | tail -1); do
    [ -f "$a" ] && kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true
  done
}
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
  # Tomislav-RetCtx (user 2026-11-11, NIC enlargement): NIC_CHECK=1 (env) = every run first verifies the fixed receive
  # tuning (nic_tuning.sh: RX ring 2040, RPS over all CPUs) on every node, so a reboot cannot silently drop it
  if [ "${NIC_CHECK:-}" = 1 ]; then bash $ST/nic_tuning.sh verify > $ST/snbd_nic_verify.log 2>&1 || fail "NIC tuning missing (see snbd_nic_verify.log)"; fi
  local TAG=$1 DK=$2 NOTE=$3 TS=$(date -u +%Y%m%dT%H%M%SZ); local SRC=$(cat $ST/snbd_${TAG}_src_root.txt)
  local R=$DH/retctx-snbd-$TAG-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK "${EXTRA[@]}" ${DERIVE_EXTRA:-} --kinds $DK --out $R --note "$NOTE") > $ST/snbd_${TAG}_derive.log 2>&1 || { tail -5 $ST/snbd_${TAG}_derive.log; fail "derive $TAG"; }
  (cd $REPO/utils && $PY fit_cluster_8core_sn.py $R) >> $ST/snbd_${TAG}_derive.log 2>&1 || { tail -5 $ST/snbd_${TAG}_derive.log; fail "fit $TAG"; }
  echo $R >> $ST/snbd_roots.txt; log "derived and fitted $R"
  log "run $R"
  # Tomislav-RetCtx (2026-11-06, after cgpb r1 failed at seeding with HTTP 500s and its pods were deleted unread): a
  # failed run keeps every pod's log (current and previous container) in $R/failure-logs, is torn down, is reported as
  # RUN FAILED, and the campaign goes on with the next run.
  if ! (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/snbd_run_$(basename $R).log 2>&1; then
    tail -5 $ST/snbd_run_$(basename $R).log
    mkdir -p $R/failure-logs
    kubectl -n dsb-sn get pods -o wide > $R/failure-logs/pods.txt 2>&1 || true
    for p in $(kubectl -n dsb-sn get pods -o name 2>/dev/null); do
      kubectl -n dsb-sn logs $p --all-containers --timestamps > $R/failure-logs/${p#pod/}.log 2>&1 || true
      kubectl -n dsb-sn logs $p --all-containers --timestamps --previous > $R/failure-logs/${p#pod/}.previous.log 2>/dev/null || rm -f $R/failure-logs/${p#pod/}.previous.log
    done
    cleanup $R
    FAILED_RUNS="$FAILED_RUNS $DK:$R"; log "RUN FAILED $R (logs in $R/failure-logs)"; return 0
  fi
  log "done $R"
  cleanup $R
}
FAILED_RUNS=""

SAVE=$1; shift
case $SAVE in
  off) EXTRA=(--redis-save ''); SAVENOTE="REDIS SNAPSHOTS OFF (CONFIG SET save '' after the deploy)";;
  default) EXTRA=(); SAVENOTE="Redis snapshots at the image default, as upstream";;
  *) fail "SAVE must be off or default";;
esac
# Tomislav-RetCtx (user 2026-11-06: "an n=1 run of all the configs for the mixed workload"): WORKLOAD=mixed (env) runs
# DeathStarBench's 60/30/10 home-timeline/user-timeline/compose mix (derive --workload mixed); the pre-fill still uses
# ComposePost. Unset = ComposePost only.
WLNOTE="ComposePost only"
# Tomislav-RetCtx (user 2026-11-09: "make it run with the updated method"): NOTE_EXTRA (env) is appended to every
# root's note, e.g. the GOMAXPROCS rule the fit applies since 2026-11-08.
if [ -n "${WORKLOAD:-}" ]; then EXTRA+=(--workload "$WORKLOAD"); WLNOTE="workload $WORKLOAD (DSB mix: read home timeline 60 %, read user timeline 30 %, compose 10 %; pre-fill with ComposePost)"; fi
log "campaign: snapshots $SAVE; workload ${WORKLOAD:-compose}; protocol ${PROTOCOL:-ramp}; collector $COL; derive extra '${DERIVE_EXTRA:-}'; runs $*"
build_stage nt nt                 # reuses the built images
build_stage trace v,pb,cgpb,sb    # reuses the built images
for RUN in "$@"; do
  K=${RUN%%:*}; REP=${RUN#*:}; TAG=trace; [ $K = nt ] && TAG=nt
  log "start $K ($REP)"
  run_stage $TAG $K "UPSTREAM-MATCHING Social Network (workflow snbounded), $WLNOTE, kind $K, $SAVENOTE, campaign repetition $REP (user 2026-11-06): $PROTONOTE; September final stack; placement fit_cluster_8core_sn${NOTE_EXTRA:+; $NOTE_EXTRA}"
done
log "CHAIN COMPLETE${FAILED_RUNS:+ (failed runs:$FAILED_RUNS)}"
