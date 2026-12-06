#!/usr/bin/env bash
# Tomislav-RetCtx (2026-10-30 20:05 UTC): rerun the SB case of the Social Network trace root (its seeding failed on a
# cold social-graph path: 9,830 of 37,624 follows returned HTTP 500 right after the deploy; the seed script now retries),
# then start the Social Network profiling chain.
set -uo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"; ST=/users/tomislav/deployments/dsb-hotel/state
R=/users/tomislav/deployments/dsb-sn/retctx-snrw-trace-20261030T190559Z
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $ST/sn_sb_rerun.pid
until [ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = "0" ]; do sleep 5; done
log "rerun sb in $R"
(cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/snrw_run_$(basename $R)_sb.log 2>&1 && log "done sb" || { tail -5 $ST/snrw_run_$(basename $R)_sb.log; log "CHAIN FAILED: sb rerun"; }
for a in $R/run/*/applied.yaml; do kubectl delete -f $a -n dsb-sn --ignore-not-found > /dev/null 2>&1 || true; done
until [ "$(kubectl get pods -n dsb-sn --no-headers 2>/dev/null | wc -l)" = "0" ]; do sleep 5; done
echo "$(date -u +%H:%M:%S) CHAIN COMPLETE" >> $ST/sn_realwork_chain3.log   # lets sn_prof_chain.sh proceed
(cd $ST && setsid nohup ./sn_prof_chain.sh > sn_prof_chain.log 2>&1 < /dev/null &)
log "started sn_prof_chain"; log "CHAIN COMPLETE"
