#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-05): the in-cluster image registry (Service registry/docker-registry, NodePort 30000)
# answered on every node's PUBLIC address (eno1, 155.98.38.x) without authentication, and all its tags were rewritten
# from the internet. This drops new connections to port 30000 arriving on the public interface of every node, so only
# the cluster (10.10.1.0/24, pods) can read or write the registry. iptables rules do not survive a reboot: re-run this.
set -euo pipefail
RULE=(-i eno1 -p tcp --dport 30000 -m comment --comment "Tomislav-RetCtx: registry cluster-only" -j DROP)
for i in $(seq 0 14); do
  ssh -o ConnectTimeout=8 -o BatchMode=yes node-$i "sudo iptables -C INPUT ${RULE[*]@Q} 2>/dev/null || sudo iptables -I INPUT 1 ${RULE[*]@Q}; echo \"\$(hostname -s): \$(sudo iptables -S INPUT | grep -c 'registry cluster-only') rule(s)\""
done
