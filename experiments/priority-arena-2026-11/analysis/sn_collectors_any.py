#!/usr/bin/env python3
"""Collector and SDK totals of a Social Network run from its final pod logs: the last priority processor or
priorityarena metrics line of every agent and the gateway, the SDK processors' sent/refused/dropped counts, and GC
counts from the collectors' gctrace-less logs (forced GCs for the processor, runtime/metrics for the arena).
Usage: sn_collectors.py ROOT..."""
import glob
import gzip
import json
import os
import sys

KEYS = ('hp_admitted', 'lp_admitted', 'hp_refused', 'lp_refused', 'hp_refused_requests_predecode',
        'lp_refused_requests_predecode', 'lp_evicted', 'hp_sent', 'lp_sent', 'send_errors', 'gc_count', 'gc_cycles',
        'gc_cpu_seconds', 'blocks_used_max')


def last_metrics(path, names):
    last = None
    for line in gzip.open(path, 'rt', errors='replace'):
        if any(n in line for n in names) and '{' in line:
            last = line
    if last is None:
        return None
    try:
        return json.loads(last[last.index('{'):])
    except ValueError:
        return None


def main():
    for root in sys.argv[1:]:
        final = os.path.join(glob.glob(os.path.join(root, 'run', '01-*'))[0], 'final')
        print(f'\n== {os.path.basename(root)}')
        for role, pattern in (('agents', 'logs-otelcol-*'), ('gateway', 'logs-otelgw-*')):
            totals, n = {}, 0
            for f in glob.glob(os.path.join(final, pattern)):
                m = last_metrics(f, ('priority_processor_metrics', 'priority_arena_metrics'))
                if not m:
                    continue
                n += 1
                for k in KEYS:
                    if isinstance(m.get(k), (int, float)):
                        totals[k] = totals.get(k, 0) + m[k]
            print(f'  {role} ({n} pods): ' + ', '.join(f'{k} {round(v, 2)}' for k, v in totals.items()))
        sdk = {}
        import re
        for f in glob.glob(os.path.join(final, 'logs-*-service-*')):
            m = None
            for line in gzip.open(f, 'rt', errors='replace'):
                if 'pb_processor_metrics' in line or 'cgpb_processor_metrics' in line or 'sb_processor_metrics' in line:
                    m = line
            if m:
                for k, v in re.findall(r'(\w+)=(-?\d+)', m):
                    if k in ('spans_sent', 'spans_dropped', 'cp_received', 'lp_received', 'cp_sent', 'lp_sent', 'cp_dropped',
                             'lp_dropped', 'send_unavailable', 'send_exhausted', 'send_deadline', 'send_other'):
                        sdk[k] = sdk.get(k, 0) + int(v)
        print('  SDK: ' + ', '.join(f'{k} {int(v)}' for k, v in sorted(sdk.items())))


if __name__ == '__main__':
    main()
