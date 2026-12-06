#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-30 ~11:35 UTC): "now try 500 hotels and 2k hotels and let's see if anything changes".
# Same as hotel_200_stay3_chain.sh (nt only, SearchHandler with stays bounded to 1..3 nights via STAY_MAX_NIGHTS=3,
# September final stack, fit_cluster_8core placement, 100 req/s steps to the plateau) for 500 and then 2,000 hotels.
# Expectation from the packet-budget model: identical plateau (~2,670) since every search reaches 5 bookable hotels.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/hotel_stay3_sizes_chain.pid
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"
SRC_NT=$(cat $ST/hotelds_src_root.txt); [ -f $SRC_NT/builds/nt/build-complete.json ] || fail "nt build missing"
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 100 100 60000)"
: > $ST/hotelds_stay3_sizes_roots.txt
for H in 500 2000; do
  TS=$(date -u +%Y%m%dT%H%M%SZ); R=$DH/retctx-hotelds-$H-stay3-nt-$TS
  (cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_NT --provenance-from $SRC_NT $STACK --kinds nt --hotel-seed hotels=$H,users=5000,reservations=20 --workload search --lua-env STAY_MAX_NIGHTS=3 --out $R --note "HotelReservation real work, seeded $H hotels (5000 users, Poisson(20) reservation rows per hotel-night), SearchHandler only with stays bounded to 1..3 nights (STAY_MAX_NIGHTS=3; DSB default 1..15), NO TRACING, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core. Dataset-size check of the short-stay workload (200 hotels: knee 2,700, plateau ~2,670)") > $ST/hotelds_${H}_stay3_derive.log 2>&1 || { tail -5 $ST/hotelds_${H}_stay3_derive.log; fail "derive $H"; }
  (cd $REPO/utils && $PY fit_cluster_8core.py $R) >> $ST/hotelds_${H}_stay3_derive.log 2>&1 || fail "fit $H"
  grep -q '^kind: Job' $R/builds/nt/manifest.yaml || fail "$H: no seeding Job"; grep -q "HOTELS=$H\b" $R/builds/nt/manifest.yaml || fail "$H: no HOTELS=$H"
  python3 -c "import json;p=json.load(open('$R/plan.json'));w=p['workload'];assert w['lua_env']=={'STAY_MAX_NIGHTS':'3'},w" || fail "$H: plan lacks the lua env"
  echo "$R" >> $ST/hotelds_stay3_sizes_roots.txt; log "derived and fitted $R"
  log "run $R"
  (cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $R --skip-smoke) > $ST/hotelds_run_$(basename $R).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $R).log; fail "run $R"; }
  log "done $R"
  kubectl delete -f $R/run/01-nt/applied.yaml -n dsb-hotel --ignore-not-found > /dev/null 2>&1 || true
done
log "CHAIN COMPLETE"
