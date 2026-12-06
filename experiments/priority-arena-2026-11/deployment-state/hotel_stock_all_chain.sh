#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-06: "run the missing variants"): HotelReservation on the STOCK dataset (no extra
# hotels, no seeding Job) with the protocol of the 200 / 500 / 2,000-hotel sets of 2026-10-29/30
# (hotel_200_all_chain.sh): SearchHandler workload (DSB default stays, 1..15 nights), 100 req/s steps from 100 to the
# plateau, 30 s points, n=1, September final stack, placement fit_cluster_8core.  Only a no-tracing stock run existed
# (retctx-hotelds-base-*: 1,000-step 2,000..9,000, plus 100..1,200 of an interrupted 100-step ramp), so: vanilla, PB,
# CGPB, SB (interceptor builds) first, then a complete 100-step no-tracing ramp last.
#
# The October images were deleted in the 2026-11-05 registry cleanup, so everything is rebuilt from the current
# worktree (perf-own-code 2499461d + uncommitted processor invariant checks): the tracing behaviour of 507ac6fb, which
# the October builds ran, plus checks only.  The collector is pinned by digest (registry-compromise rule).
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin GOCACHE=/storage/tomislav/go-build OT_GRPC_MODE=interceptor
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
echo $$ > $ST/hotel_stock_all_chain.pid
COL=$REG/otelcontribcol@sha256:c917434b43412c55d52a21b674580d5950b3c5ec24ca57deffafbe24c0993153
curl -sf -o /dev/null -H "Accept: application/vnd.docker.distribution.manifest.v2+json" "http://$REG/v2/otelcontribcol/manifests/${COL#*@}" || fail "pinned collector missing from registry"
[ -f $ST/backend-manifest.yaml ] || fail "no backend manifest"
kubectl get ns dsb-hotel > /dev/null 2>&1 || kubectl create ns dsb-hotel > /dev/null

# 1. prepare and build all five kinds (8 service images each) into one fresh source tree
SRC=$DH/retctx-hotelstock-src-$(date -u +%Y%m%dT%H%MZ); echo $SRC  # prepare_dsb_hotel.py creates it > $ST/hotelstock_src_root.txt
log "prepare $SRC"
(cd $REPO && $PY utils/prepare_dsb_hotel.py --out $SRC --collector-image "$COL" --kinds nt,v,pb,cgpb,sb) > $ST/hotelstock_prepare.log 2>&1 || { tail -5 $ST/hotelstock_prepare.log; fail prepare; }
log "build $SRC"
(cd $REPO && $PY utils/build_dsb_sn_nw.py --out $SRC --backend-manifest $ST/backend-manifest.yaml) > $ST/hotelstock_build.log 2>&1 || { tail -5 $ST/hotelstock_build.log; fail build; }
log "built $SRC"

# 2. derive and fit: one root for the tracing kinds (v pb cgpb sb, in that order), one for no-tracing
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 100 100 60000)"
TS=$(date -u +%Y%m%dT%H%M%SZ); RT=$DH/retctx-hotelstock-trace-$TS; RN=$DH/retctx-hotelstock-nt-$TS
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --kinds v pb cgpb sb --out $RT --note "HotelReservation real work, STOCK dataset (no extra hotels), SearchHandler only (1..15 nights), vanilla then PB, CGPB, SB tracing through gRPC interceptors, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core (user 2026-11-06: run the missing variants)") > $ST/hotelstock_derive.log 2>&1 || { tail -5 $ST/hotelstock_derive.log; fail "derive trace"; }
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC --provenance-from $SRC $STACK --kinds nt --out $RN --note "HotelReservation real work, STOCK dataset (no extra hotels), SearchHandler only (1..15 nights), NO TRACING, n=1, 100 req/s steps from 100 to the plateau (completes the interrupted 100-step stock ramp); September final stack; placement fit_cluster_8core") >> $ST/hotelstock_derive.log 2>&1 || { tail -5 $ST/hotelstock_derive.log; fail "derive nt"; }
(cd $REPO/utils && $PY fit_cluster_8core.py $RT $RN) >> $ST/hotelstock_derive.log 2>&1 || fail fit
for m in $RT/builds/v $RT/builds/pb $RT/builds/cgpb $RT/builds/sb $RN/builds/nt; do
  ! grep -q 'HOTELS=' $m/manifest.yaml || fail "$m seeds hotels (stock dataset expected)"
done
echo "$RT $RN" > $ST/hotelstock_roots.txt; log "derived and fitted $RT $RN"

# 3. run: v, pb, cgpb, sb, then nt
for R in $RT $RN; do
  log "run $R"
  if ! (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/hotelds_run_$(basename $R).log 2>&1; then
    tail -5 $ST/hotelds_run_$(basename $R).log
    # keep every pod's log for the failure (the invariant checks panic with the rule they broke), then tear down
    mkdir -p $R/failure-logs
    kubectl -n dsb-hotel get pods -o wide > $R/failure-logs/pods.txt 2>&1 || true
    for p in $(kubectl -n dsb-hotel get pods -o name 2>/dev/null); do
      kubectl -n dsb-hotel logs $p --all-containers --timestamps > $R/failure-logs/${p#pod/}.log 2>&1 || true
      kubectl -n dsb-hotel logs $p --all-containers --timestamps --previous > $R/failure-logs/${p#pod/}.previous.log 2>/dev/null || rm -f $R/failure-logs/${p#pod/}.previous.log
    done
    for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-hotel --ignore-not-found > /dev/null 2>&1 || true; done
    fail "run $R (logs in $R/failure-logs)"
  fi
  log "done $R"
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-hotel --ignore-not-found > /dev/null 2>&1 || true; done
done
log "CHAIN COMPLETE"
