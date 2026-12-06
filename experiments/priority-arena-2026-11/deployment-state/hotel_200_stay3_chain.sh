#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-10-30 ~10:40 UTC): "figure out what about the app is really causing this [the ~1.2k
# ceiling] ... and how to introduce more real work than the stock 81 hotels without crashing performance".
# Mechanism under test: the reservation service does two sequential cache round trips per hotel-night, every
# seeded search reaches 5 bookable hotels, and the reservation node's one VXLAN receive core handles ~100k
# packets/s, so throughput = that packet budget / packets per request (stock ~17 -> 5,800; seeded 1..15-night
# stays ~92 -> 1,170).  This run keeps the 200-hotel seed and bounds stays to 1..3 nights (mean 2, the realistic
# hotel stay) via search-hotels.lua STAY_MAX_NIGHTS=3: ~20 lookups per request, predicted plateau ~2,400-2,600.
# nt only; per-core /proc/stat sampled on node-8 (reservation) and node-13 (caches) for the softirq share.
set -euo pipefail
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
REPO=/users/tomislav/blueprint-perf; PY="$HOME/blueprint-docc-mod/.venv/bin/python -B -u"
DH=/users/tomislav/deployments/dsb-hotel; ST=$DH/state; REG=10.10.1.1:30000
SC=/tmp/claude-36637/-users-tomislav/a88fe9df-0a45-4997-b41a-2ae80fce2665/scratchpad
log() { echo "$(date -u +%H:%M:%S) $*"; }
fail() { log "CHAIN FAILED: $*"; exit 1; }
digest() { curl -s -I -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.index.v1+json' "http://$REG/v2/$1/manifests/$2" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'; }
echo $$ > $ST/hotel_200_stay3_chain.pid
COL=$REG/otelcontribcol@$(digest otelcontribcol latest); [ -n "$(digest otelcontribcol latest)" ] || fail "no collector in registry"
SRC_NT=$(cat $ST/hotelds_src_root.txt); [ -f $SRC_NT/builds/nt/build-complete.json ] || fail "nt build missing"
SEED="--hotel-seed hotels=200,users=5000,reservations=20"
STACK="--collector admissionotel500m --backend clickhouse --gateway-cpu 2 --reverse on --seconds-per-rate 30 --collector-image $COL --gomaxprocs auto --us-margin-mode backlog --gateway-lp-refusal resource_exhausted --agent-compression none --app-gc-memlimit 1GiB --app-gctrace --no-trace-capture --plateau-stop --repetitions 1 --rates $(seq -s ' ' 100 100 60000)"
TS=$(date -u +%Y%m%dT%H%M%SZ); RN=$DH/retctx-hotelds-200-stay3-nt-$TS
(cd $REPO/utils && $PY derive_dsb_sn_nw.py --source $SRC_NT --provenance-from $SRC_NT $STACK --kinds nt $SEED --workload search --lua-env STAY_MAX_NIGHTS=3 --out $RN --note "HotelReservation real work, seeded 200 hotels (5000 users, Poisson(20) reservation rows per hotel-night), SearchHandler only with stays bounded to 1..3 nights (STAY_MAX_NIGHTS=3; DSB default 1..15), NO TRACING, n=1, 100 req/s steps from 100 to the plateau; September final stack; placement fit_cluster_8core. Mechanism test: reservation does 2 sequential cache round trips per hotel-night over the overlay; predicted plateau ~2,400-2,600 (was 1,170 with 1..15-night stays)") > $ST/hotelds_200_stay3_derive.log 2>&1 || { tail -5 $ST/hotelds_200_stay3_derive.log; fail "derive nt"; }
(cd $REPO/utils && $PY fit_cluster_8core.py $RN) >> $ST/hotelds_200_stay3_derive.log 2>&1 || fail fit
grep -q '^kind: Job' $RN/builds/nt/manifest.yaml || fail "no seeding Job"; grep -q 'HOTELS=200' $RN/builds/nt/manifest.yaml || fail "no HOTELS=200"
python3 -c "import json,sys;p=json.load(open('$RN/plan.json'));w=p['workload'];assert w['lua_env']=={'STAY_MAX_NIGHTS':'3'},w;print('plan workload',w['name'],w['lua_env'])" || fail "plan lacks the lua env"
echo "$RN" > $ST/hotelds_200_stay3_root.txt; log "derived and fitted $RN"
for n in node-8 node-13; do setsid timeout 5400 ssh -o BatchMode=yes $n 'while true; do date -u +%T; grep ^cpu /proc/stat; sleep 5; done' > $SC/procstat_stay3_$n.log 2>&1 < /dev/null & echo $! >> $ST/hotel_200_stay3_samplers.pid; done
log "run $RN"
(cd $REPO/utils && $PY run_dsb_sn_nw.py run --out $RN --skip-smoke) > $ST/hotelds_run_$(basename $RN).log 2>&1 || { tail -5 $ST/hotelds_run_$(basename $RN).log; for p in $(cat $ST/hotel_200_stay3_samplers.pid); do kill -- -$p 2>/dev/null || true; done; fail "run $RN"; }
for p in $(cat $ST/hotel_200_stay3_samplers.pid); do kill -- -$p 2>/dev/null || true; done
log "done $RN"; log "CHAIN COMPLETE"
