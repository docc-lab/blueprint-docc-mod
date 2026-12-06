#!/usr/bin/env bash
# One status line for the no-work arena chain: current run, stage, last point (delivered, p99, collector spans/s accepted/refused).
ST=/users/tomislav/deployments/dsb-hotel/state; C=$ST/nw_arena_chain_r1.log
camp=$(ls -t $ST/nw_arena_*-r1.log 2>/dev/null | grep -v -e chain -e failed | head -1)
root=$(grep -oE '/users/tomislav/deployments/dsb-sn/retctx-snnw-trace-2026[0-9]+T[0-9]+Z' $camp 2>/dev/null | tail -1)
prog=""
if [ -n "$root" ]; then
  stage=$(python3 -c "import json;print(json.load(open('$root/run-status.json')).get('stage',''))" 2>/dev/null)
  last=$(ls -d $root/run/*/rate-* 2>/dev/null | sort | while read d; do [ -f $d/result.json ] && echo $d; done | tail -1)
  res=""; [ -n "$last" ] && res=$(python3 - "$last/result.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); c = r['collector_deltas']
tot = lambda k: sum(c.get(k, {}).values()) if isinstance(c.get(k), dict) else (c.get(k) or 0)
s = r['wrk_seconds']
print(f"{r['offered_rps']}: {r['completed_rps']:.0f} req/s p99 {r['p99_ms']:.0f} ms, spans/s accepted {tot('otelcol_receiver_accepted_spans_total')/s:.0f} refused {tot('otelcol_receiver_refused_spans_total')/s:.0f}")
PY
)
  prog="$(basename $root): stage $stage; last point $res; pods ready $(kubectl -n dsb-sn get pods --no-headers 2>/dev/null | awk '{split($2,a,"/"); if (a[1]==a[2]) r++} END{print r+0"/"NR}')"
fi
echo "$(date -u +%H:%M) $(tail -1 $C | cut -c10-70) | $prog"
