#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-20: "how about also ramping past 200k to see when the arena-based thing saturates?"):
# the synthetic ramp continued to 500k spans/s, half the spans checkpoints as in the 2026-11-16 ramp, on the
# size-ratio build at the deployed marks (sizeratio.yaml; same rig, 16 clients).
set -uo pipefail
O=/users/tomislav/deployments/prioab-20261120
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
echo $$ > $O/chain_ramp.pid
echo "$(date -u +%H:%M:%S) ramp400 sizeratio"
python3 $AB/run_ab.py sizeratio ramp400 --out $O/ramp400 --hp-fraction 0.5 --drain 30 || echo "$(date -u +%H:%M:%S) FAILED"
echo "$(date -u +%H:%M:%S) RAMP COMPLETE"
