#!/usr/bin/env python3
"""Collector process metrics per point of two Social Network runs, from the Prometheus snapshots the runner stores in
<point>/before|after: per request, the CPU and the bytes the Go runtime allocated, for the eight agents together and for
the gateway; and the largest heap (Go's HeapAlloc, garbage included) and RSS seen at the end of the point.
Usage: sn_runtime.py ROOT_BASELINE ROOT_ARENA POINT..."""
import glob
import gzip
import json
import os
import re
import sys

NAMES = ('otelcol_process_cpu_seconds_total', 'otelcol_process_runtime_total_alloc_bytes_total',
         'otelcol_process_runtime_heap_alloc_bytes', 'otelcol_process_memory_rss_bytes')


def read(path):
    values = {}
    for line in gzip.open(path, 'rt', errors='replace'):
        m = re.match(r'^(otelcol_process_[a-z_]+)(?:\{[^}]*\})?\s+(\S+)', line)
        if m and m.group(1) in NAMES:
            values[m.group(1)] = float(m.group(2))
    return values


def side(directory, pattern):
    return {re.sub(r'.*-ctr-?', '', os.path.basename(f)): read(f) for f in glob.glob(os.path.join(directory, pattern))}


def point(root, p):
    d = os.path.join(root, 'run', '01-pb', p if p.startswith('probe') else 'rate-%05d' % int(p))
    res = json.load(open(os.path.join(d, 'result.json')))
    n = res['completed_requests']
    out = {'res': res}
    for role, pattern in (('agents', 'prometheus-otelcol-*'), ('gateway', 'gateway-otelgw-*')):
        before, after = side(os.path.join(d, 'before'), pattern), side(os.path.join(d, 'after'), pattern)
        cpu = alloc = 0.0
        heap = rss = 0.0
        for pod, a in after.items():
            b = before.get(pod)
            if not b:
                continue
            cpu += a.get(NAMES[0], 0) - b.get(NAMES[0], 0)
            alloc += a.get(NAMES[1], 0) - b.get(NAMES[1], 0)
            heap = max(heap, a.get(NAMES[2], 0))
            rss = max(rss, a.get(NAMES[3], 0))
        out[role] = {'cpu_ms_per_req': 1000 * cpu / n, 'alloc_kb_per_req': alloc / n / 1024,
                     'heap_mb': heap / 2**20, 'rss_mb': rss / 2**20}
    return out


def main():
    roots = sys.argv[1:3]
    print(f'{"point":>10} {"run":>8} {"done":>6} | agents: {"cpu ms/req":>10} {"alloc KB/req":>12} {"heap MB":>8} {"rss MB":>7} | '
          f'gateway: {"cpu ms/req":>10} {"alloc KB/req":>12} {"heap MB":>8} {"rss MB":>7}')
    for p in sys.argv[3:]:
        for label, root in zip(('baseline', 'arena'), roots):
            try:
                o = point(root, p)
            except FileNotFoundError:
                continue
            a, g = o['agents'], o['gateway']
            print(f'{p:>10} {label:>8} {o["res"]["completed_rps"]:>6.0f} | '
                  f'        {a["cpu_ms_per_req"]:>10.3f} {a["alloc_kb_per_req"]:>12.1f} {a["heap_mb"]:>8.1f} {a["rss_mb"]:>7.1f} | '
                  f'         {g["cpu_ms_per_req"]:>10.3f} {g["alloc_kb_per_req"]:>12.1f} {g["heap_mb"]:>8.1f} {g["rss_mb"]:>7.1f}')


if __name__ == '__main__':
    main()
