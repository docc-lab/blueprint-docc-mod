#!/usr/bin/env python3
"""Per-point CPU ms/request by group (app services, databases and caches, agents, gateway, ClickHouse and shim),
for two Social Network runs, from the kubelet /stats/summary snapshots in <point>/before|after.
Usage: sn_compare.py ROOT_A ROOT_B POINT... (POINT = probe-pre, probe-post or a rate)"""
import glob
import gzip
import json
import os
import re
import sys
from datetime import datetime


def ts(s):
    return datetime.fromisoformat(s.replace('Z', '+00:00')).timestamp()


def load(d):
    pods = {}
    for f in glob.glob(os.path.join(d, 'node-node-*.txt.gz')):
        try:
            j = json.load(gzip.open(f))
        except Exception:
            continue
        for p in j.get('pods', []):
            if p['podRef'].get('namespace') != 'dsb-sn':
                continue
            c = p.get('cpu', {})
            if 'usageCoreNanoSeconds' in c:
                pods[p['podRef']['name']] = (ts(c['time']), c['usageCoreNanoSeconds'], j['node']['nodeName'])
    return pods


def group(name):
    base = re.sub(r'-(pb|cgpb|sb|v|nt)-es.*', '', name)
    if base.endswith('-service'):
        return 'app'
    if base.endswith(('-db', '-cache')):
        return 'db+caches'
    return {'otelcol': 'agents', 'otelgw': 'gateway', 'clickhouse': 'store', 'jaeger': 'store'}.get(base, 'other')


def point(root, p):
    d = os.path.join(glob.glob(os.path.join(root, 'run', '01-*'))[0], p if p.startswith('probe') else 'rate-%05d' % int(p))
    res = json.load(open(os.path.join(d, 'result.json')))
    b, a = load(os.path.join(d, 'before')), load(os.path.join(d, 'after'))
    groups, agents = {}, {}
    for name, (t1, c1, node) in a.items():
        if name not in b:
            continue
        t0, c0, _ = b[name]
        if t1 <= t0:
            continue
        cores = (c1 - c0) / 1e9 / (t1 - t0)
        g = group(name)
        groups[g] = groups.get(g, 0) + cores
        if g == 'agents':
            agents[node] = cores
    return res, groups, agents


def main():
    roots = sys.argv[1:3]
    for p in sys.argv[3:]:
        print(f'\n== {p}')
        print(f'{"run":>10} {"offered":>7} {"done":>6} {"p50":>7} {"p99":>8} | ms/req: {"app":>6} {"db+cache":>8} {"agents":>6} {"gateway":>7} {"store":>6} | max agent cores')
        for label, root in zip(('baseline', 'arena'), roots):
            try:
                res, g, agents = point(root, p)
            except FileNotFoundError:
                print(f'{label:>10} (no point)')
                continue
            rps = res['completed_rps']
            ms = {k: 1000 * v / rps for k, v in g.items()}
            print(f'{label:>10} {res["offered_rps"]:>7} {rps:>6.0f} {res["p50_ms"]:>7.1f} {res["p99_ms"]:>8.1f} | '
                  f'        {ms.get("app", 0):>6.2f} {ms.get("db+caches", 0):>8.2f} {ms.get("agents", 0):>6.2f} '
                  f'{ms.get("gateway", 0):>7.2f} {ms.get("store", 0):>6.2f} | {max(agents.values()):.2f} ({max(agents, key=agents.get)})')


if __name__ == '__main__':
    main()
