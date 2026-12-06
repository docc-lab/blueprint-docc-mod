#!/usr/bin/env bash
# One status line for the packed test: chain stage, current Social Network run and its last point, or synthetic stage.
O=/users/tomislav/deployments/prioab-20261120
camp=$(ls -t $O/packed_snbd_*.log $O/packed_snnw_*.log $O/control_pb_*.log 2>/dev/null | head -1)
root=$(grep -oE '/users/tomislav/deployments/dsb-sn/retctx-sn(bd|nw)-trace-2026[0-9]+T[0-9]+Z' $camp 2>/dev/null | tail -1)
prog=""
if [ -n "$root" ] && [ "$(kubectl -n dsb-sn get pods --no-headers 2>/dev/null | wc -l)" != 0 ]; then
  stage=$(python3 -c "import json;print(json.load(open('$root/run-status.json')).get('stage',''))" 2>/dev/null)
  last=$(ls -d $root/run/*/rate-* 2>/dev/null | sort | while read d; do [ -f $d/result.json ] && echo $d; done | tail -1)
  res=""; [ -n "$last" ] && res=$(python3 -c "import json;r=json.load(open('$last/result.json'));print(f\"{r['offered_rps']}: {r['completed_rps']:.0f} req/s p99 {r['p99_ms']:.0f} ms\")" 2>/dev/null)
  prog="$(basename $root): stage $stage; last $res; pods ready $(kubectl -n dsb-sn get pods --no-headers 2>/dev/null | awk '{split($2,a,"/"); if (a[1]==a[2]) r++} END{print r+0"/"NR}')"
fi
echo "$(date -u +%H:%M) chain: $(tail -1 $O/packed_chain.log | cut -c10-60) | control: $(tail -1 $O/control.log 2>/dev/null | cut -c10-70) | $prog"
