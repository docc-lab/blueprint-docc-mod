#!/usr/bin/env bash
# Tomislav-RetCtx (2026-11-09, spike investigation): stream the MongoDB logs (checkpoint progress, slow queries) of every
# database pod of each intervention run into <root>/diag/dblog-<db>.txt (kubectl logs -f until the pod goes away).
ST=/users/tomislav/deployments/dsb-hotel/state
done_roots=""
PIDFILE=${1:-$ST/spikediag_unlimit_chain.pid}  # Tomislav-RetCtx (2026-11-10): the chain to follow
while kill -0 $(cat $PIDFILE) 2>/dev/null; do
  R=$(tail -1 $ST/spikediag_roots.txt)
  case " $done_roots " in *" $R "*) sleep 10; continue;; esac
  ok=1
  for db in post-db urlshorten-db usertimeline-db user-db social-db; do
    kubectl -n dsb-sn get pods --no-headers 2>/dev/null | grep "^$db-" | grep -q " Running " || ok=0
  done
  [ $ok = 1 ] || { sleep 5; continue; }
  mkdir -p $R/diag
  for db in post-db urlshorten-db usertimeline-db user-db social-db; do
    P=$(kubectl -n dsb-sn get pods --no-headers | awk -v d="^$db-" '$0 ~ d {print $1}')
    setsid nohup kubectl -n dsb-sn logs -f --timestamps $P > $R/diag/dblog-$db.txt 2>&1 < /dev/null &
  done
  echo "$(date -u +%H:%M:%S) streaming database logs for $R"
  done_roots="$done_roots $R"
done
