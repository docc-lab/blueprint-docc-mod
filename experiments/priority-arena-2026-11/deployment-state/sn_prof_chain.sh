#!/usr/bin/env bash
# Tomislav-RetCtx (2026-10-30): the Social Network counterpart of hotel_prof_chain.sh (user: "the same measurement for
# social network" + the per-component breakdown): in-app CPU profiles of every service (BRIDGES_PPROF) and every
# collector (pprof extension) for nt, v, pb, cgpb, sb at a fixed 1,000 req/s (below the ~1,500 knee), one 90 s point,
# 60 s profiles (25 s for collectors).  Waits for sn_realwork_chain3.sh to finish and the namespace to empty; holds
# state/sn_prof.lock meanwhile.  nt services have no pprof server (expected empty profiles).
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-sn; ST=/users/tomislav/deployments/dsb-hotel/state; REG=10.10.1.1:30000
SC=/tmp/claude-36637/-users-tomislav/a88fe9df-0a45-4997-b41a-2ae80fce2665/scratchpad
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; rm -f $ST/sn_prof.lock; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/sn_prof_chain.pid
log "waiting for Social Network chain 3 to finish"
until grep -qE 'CHAIN (COMPLETE|FAILED)' $ST/sn_realwork_chain3.log 2>/dev/null; do sleep 15; done
until [ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = "0" ]; do sleep 5; done
touch $ST/sn_prof.lock
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"
SRC_NT=$(cat $ST/snrw_nt_src_root.txt); SRC_TR=$(cat $ST/snrw_trace_src_root.txt)
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 90 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --app-pprof --pprof --repetitions 1 --rates 1000"
TS=$(date -u +%Y%m%dT%H%M%SZ); RN=$DH/retctx-snrw-prof-nt-$TS; RT=$DH/retctx-snrw-prof-trace-$TS
NOTE="Social Network real work, ComposePost only, ONE 90 s point at 1000 req/s with in-app pprof (BRIDGES_PPROF :6060 on every service) and the collector pprof extension (:1777); 60 s CPU profiles captured from every service, agent and gateway during the point (scratchpad/pprof_capture.sh -> <root>/profiles/<case>/). September final stack; placement fit_cluster_8core_sn. Purpose: per-component cost breakdown of the tracing bridges on Social Network"
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_NT --provenance-from $SRC_NT $STACK --kinds nt --out $RN --note "$NOTE (nt)") > $ST/snrw_prof_derive.log 2>&1 || { tail -5 $ST/snrw_prof_derive.log; fail "derive nt"; }
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_TR --provenance-from $SRC_TR $STACK --kinds v pb cgpb sb --out $RT --note "$NOTE (v pb cgpb sb)") >> $ST/snrw_prof_derive.log 2>&1 || { tail -5 $ST/snrw_prof_derive.log; fail "derive trace"; }
(cd $REPO/utils && $PY fit_cluster_8core_sn.py $RN $RT) >> $ST/snrw_prof_derive.log 2>&1 || fail fit
for m in $RN/builds/nt $RT/builds/v $RT/builds/pb $RT/builds/cgpb $RT/builds/sb; do grep -q 'BRIDGES_PPROF' $m/manifest.yaml || fail "$m lacks BRIDGES_PPROF"; done
echo "$RN $RT" > $ST/snrw_prof_roots.txt; log "derived and fitted $RN $RT"
for R in $RN $RT; do
  N=$(python3 -c "import json;print(len(json.load(open('$R/cases.json'))))")
  (setsid bash -c "for i in \$(seq $N); do $SC/pprof_capture.sh $R dsb-sn 60; sleep 20; done" > $ST/snrw_prof_capture_$(basename $R).log 2>&1 < /dev/null &)
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/snrw_run_$(basename $R).log 2>&1 || { tail -5 $ST/snrw_run_$(basename $R).log; fail "run $R"; }
  sleep 70   # let the last case's capture finish
  log "done $R: $(find $R/profiles -name '*.pprof' -size +1k 2>/dev/null | wc -l) profiles"
  for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
done
until [ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = "0" ]; do sleep 5; done
rm -f $ST/sn_prof.lock
log "CHAIN COMPLETE"
