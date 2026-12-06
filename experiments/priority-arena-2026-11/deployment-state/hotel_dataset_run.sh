#!/usr/bin/env bash
# Tomislav-RetCtx (2026-10-29): the run step of hotel_dataset_chain.sh on its already-derived roots (the chain's
# manifest check had the Job name wrong; the manifests were verified by hand: 2k has the Job + 6 wait-seed init
# containers, baseline has none).  Baseline first, then the 2,000-hotel root.
set -uo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
ST=/users/tomislav/deployments/dsb-hotel/state
log() { echo "$(date -u +%H:%M:%S) $*"; }
echo $$ > $ST/hotel_dataset_run.pid
for R in ${@:-$(cat $ST/hotelds_roots.txt)}; do
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/hotelds_run_$(basename $R).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $R).log; log "RUN FAILED: $R"; exit 1; }
  log "done $R"
done
log "RUN COMPLETE"
