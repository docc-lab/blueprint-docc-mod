#!/usr/bin/env bash
# Tomislav-RetCtx (2026-11-09): after spikediag_chain.sh (control run 2) ends: collect that run's extra data (10 ms
# cgroup samples and MongoDB captures on node-5 / node-11), then start the intervention chain (2 runs).
ST=/users/tomislav/deployments/dsb-hotel/state
while kill -0 $(cat $ST/spikediag_chain.pid) 2>/dev/null; do sleep 10; done
R=/users/tomislav/deployments/dsb-sn/retctx-snbd-diag-nt-20261109T224816Z; B=$(basename $R)
for n in 5 11; do
  ssh node-$n "sudo -n pkill -INT -x tcpdump"; sleep 2
  ssh node-$n "sudo -n chmod a+r /storage/spikediag/$B-*"
  for f in $(ssh node-$n "ls /storage/spikediag/ | grep '^$B-'"); do scp -q node-$n:/storage/spikediag/$f $R/diag/ && ssh node-$n "sudo -n rm -f /storage/spikediag/$f"; done
  scp -q node-$n:/dev/shm/spikediag-fastcg.txt $R/diag/fastcg-node-$n.txt && gzip -f $R/diag/fastcg-node-$n.txt && ssh node-$n 'rm -f /dev/shm/spikediag-fastcg.txt'
done
ls -la $R/diag | grep -E "fastcg|db\.pcap|db\.tcpdump"
echo "$(date -u +%H:%M:%S) control run 2 extras collected; starting intervention chain"
exec bash $ST/spikediag_unlimit_chain.sh 2 > $ST/spikediag_unlimit_chain.log 2>&1
