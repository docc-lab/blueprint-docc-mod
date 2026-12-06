#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-20: "I meant to size that based on the ratio between the SIZES of LP and HP"): the
# fixed limit and the size-ratio band (checkpoint band 10 % x max(1, checkpoint/LP bytes per span), LP refused below
# it), both on the rebuilt bin/prioritycol; otherwise as chain.sh (same rig, 40k spans/s, a third checkpoints).
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
echo $$ > $O/chain2.pid
for sc in outage60 slowdown lpsurge; do
  for v in fixed sizeratio; do
    echo "$(date -u +%H:%M:%S) $sc $v"
    python3 $AB/run_ab.py $v $sc --out $O/v2/$sc --hp-fraction 0.33 --drain 30 || echo "$(date -u +%H:%M:%S) FAILED $sc $v"
  done
done
echo "$(date -u +%H:%M:%S) AB COMPLETE"
