#!/usr/bin/env python3
"""Adaptive LP limit runs: throughput, and per hop the arena's admitted spans/bytes/blocks per class, refusals,
evictions, peak use, and the checkpoint share and LP limit over the run (from the full collector logs in final/).
Usage: adaptive_report.py ROOT..."""
import glob
import gzip
import json
import math
import os
import sys

COUNTERS = ('hp_admitted', 'lp_admitted', 'hp_admitted_bytes', 'lp_admitted_bytes', 'hp_admitted_blocks',
            'lp_admitted_blocks', 'hp_refused', 'lp_refused', 'hp_refused_requests_predecode',
            'lp_refused_requests_predecode', 'lp_evicted', 'hp_admitted_by_eviction', 'hp_sent', 'lp_sent',
            'hp_failed', 'lp_failed', 'send_errors')


def lines(path):
    out = []
    for line in gzip.open(path, 'rt', errors='replace'):
        if 'priority_arena_metrics' in line and '{' in line:
            try:
                m = json.loads(line[line.index('{'):])
            except ValueError:
                continue
            m['_t'] = line[:24]
            out.append(m)
    return out


def share_of(m):
    v = m.get('checkpoint_share', m.get('size_ratio'))  # share-based build, or the size-ratio build's r
    if v is None or v == 'NaN' or (isinstance(v, float) and math.isnan(v)):
        return None
    return float(v)


def hop(files, label):
    tot = {k: 0 for k in COUNTERS}
    peak, limits, shares, firsts, finals, n = 0, [], [], [], [], 0
    for f in files:
        ms = lines(f)
        if not ms:
            continue
        n += 1
        last = ms[-1]
        for k in COUNTERS:
            tot[k] += last.get(k, 0) or 0
        peak = max(peak, max(m.get('blocks_used_max', 0) for m in ms))
        limits.append(last.get('lp_limit_blocks'))
        s = [x for x in (share_of(m) for m in ms) if x is not None]
        if s:
            shares += s
            firsts.append(next(m['_t'] for m in ms if share_of(m) is not None))
            finals.append(s[-1])
    blocks_total = ms[-1].get('blocks_total') if n else None
    hp_b, lp_b = tot['hp_admitted_bytes'], tot['lp_admitted_bytes']
    hp_k, lp_k = tot['hp_admitted_blocks'], tot['lp_admitted_blocks']
    hp_s, lp_s = tot['hp_admitted'], tot['lp_admitted']
    print(f'  {label} ({n}): spans HP {hp_s:,} LP {lp_s:,} (HP {hp_s / max(1, hp_s + lp_s):.1%}); '
          f'bytes/span HP {hp_b / max(1, hp_s):.0f} LP {lp_b / max(1, lp_s):.0f}; '
          f'HP share of bytes {hp_b / max(1, hp_b + lp_b):.1%}, of blocks {hp_k / max(1, hp_k + lp_k):.1%}; '
          f'bytes/block HP {hp_b / max(1, hp_k):.0f} LP {lp_b / max(1, lp_k):.0f}')
    bad = {k: tot[k] for k in ('hp_refused', 'lp_refused', 'hp_refused_requests_predecode',
                               'lp_refused_requests_predecode', 'lp_evicted', 'hp_admitted_by_eviction',
                               'hp_failed', 'lp_failed', 'send_errors') if tot[k]}
    print(f'    refusals/evictions/failures: {bad or "none"}; peak blocks in use {peak} of {blocks_total}; '
          f'final LP limit blocks {min(limits)}..{max(limits)}')
    if shares:
        print(f'    learnt share or size ratio over the run: min {min(shares):.3f} max {max(shares):.3f}; final {min(finals):.3f}..'
              f'{max(finals):.3f}; first learnt {min(firsts)[11:19]}')
    else:
        print('    nothing learnt (fixed limit)')


def main():
    for root in sys.argv[1:]:
        run = glob.glob(os.path.join(root, 'run', '01-*'))[0]
        plan = json.load(open(os.path.join(root, 'plan.json')))
        stop = json.load(open(os.path.join(run, 'plateau-stop.json')))
        pts = {}
        for d in sorted(glob.glob(os.path.join(run, 'rate-*'))):
            r = json.load(open(os.path.join(d, 'result.json')))
            pts[r['offered_rps']] = (r['completed_rps'], r['p99_ms'])
        print(f'\n== {os.path.basename(root)} {os.path.basename(run)}: best {stop["best_delivered"]:.0f} req/s, '
              f'stopped after {stop["stopped_after"]}')
        print('  ' + '  '.join(f'{k}: {v[0]:.0f}/{v[1]:.0f}ms' for k, v in pts.items() if k % 500 == 0 or k >= 1900))
        arena = [c for c in plan.get('cases', [plan]) if isinstance(c, dict)]
        note = next((c.get('collector_pipeline_arena') for c in arena if c.get('collector_pipeline_arena')), None)
        print(f'  arena: {note}')
        final = os.path.join(run, 'final')
        hop(glob.glob(os.path.join(final, 'logs-otelcol-*')), 'agents')
        hop(glob.glob(os.path.join(final, 'logs-otelgw-*')), 'gateway')


main()
