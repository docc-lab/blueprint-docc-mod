#!/usr/bin/env python3
"""Phases of a long stall for one or more synthetic runs: when LP was first refused, when the arena filled, when
checkpoints first evicted LP, when the last LP left the arena, when checkpoints were first refused; what the arena held
at the full point; and what the load got (acked, refused, lost after the ack, delivered).
Usage: evict_report.py RUN_DIR..."""
import json
import pathlib
import sys


def rows(run):
    out = []
    for line in (run / 'agent.log').read_text(errors='replace').splitlines():
        if 'priority_arena_metrics' in line and '{' in line:
            out.append(json.loads(line[line.index('{'):]))
    return out


def final(p):
    rs = [json.loads(l) for l in p.read_text().splitlines() if l.startswith('{')]
    f = [r for r in rs if r.get('final')] or rs[-1:]
    return f[-1]


for arg in sys.argv[1:]:
    run = pathlib.Path(arg)
    rs = rows(run)
    total = rs[0]['blocks_total']
    start = next(i for i, m in enumerate(rs) if m['blocks_used'] > 100)  # the stall: data starts to build up

    def first(cond):
        i = next((i for i, m in enumerate(rs) if i >= start and cond(m)), None)
        return None if i is None else i - start

    t_lp = first(lambda m: m['lp_refused'] + m.get('lp_refused_requests_predecode', 0) > 0)
    t_full = first(lambda m: m['blocks_used'] >= total)
    t_evict = first(lambda m: m['lp_evicted'] > 0)
    t_nolp = first(lambda m: m['lp_evicted'] > 0 and m.get('lp_used_blocks', 1) == 0)
    t_hp = first(lambda m: m['hp_refused'] + m.get('hp_refused_requests_predecode', 0) > 0)
    peak = max(rs, key=lambda m: (m['blocks_used'], m['hp_queued_spans'] + m['lp_queued_spans']))
    last = rs[-1]
    hb = last['hp_admitted_bytes'] / max(1, last['hp_admitted'])
    lb = last['lp_admitted_bytes'] / max(1, last['lp_admitted'])
    full = next((m for m in rs[start:] if m['blocks_used'] >= total), peak)
    held = full['hp_queued_spans'] * hb + full['lp_queued_spans'] * lb
    L = final(run / 'load.jsonl')
    sink = [json.loads(l) for l in (run / 'sink.jsonl').read_text().splitlines() if l.startswith('{')][-1]
    print(f'== {run.parent.parent.name}/{run.parent.name}')
    print(f'  seconds into the stall: LP refused {t_lp}, arena full {t_full}, first eviction {t_evict}, '
          f'no LP left {t_nolp}, checkpoints refused {t_hp}')
    print(f"  arena when full: {full['hp_queued_spans'] + full['lp_queued_spans']:,} spans "
          f"({full['hp_queued_spans']:,} checkpoints), {held / (total * 4096):.0%} of the block space used")
    for c in ('hp', 'lp'):
        off, ack = L[c]['offered'], L[c]['acked']
        ref = sum(L[c]['refused'].values())
        dlv = sink[f'{c}_spans']
        print(f"  {'checkpoints' if c == 'hp' else 'LP':>11}: offered {off:,}, refused {ref:,} ({ref / off:.1%}), "
              f"lost after ack {ack - dlv:,}, delivered {dlv:,} ({dlv / off:.1%})")
    print(f"  arena counters: LP evicted {last['lp_evicted']:,} spans, checkpoints admitted by eviction "
          f"{last['hp_admitted_by_eviction']:,}, checkpoints refused {last['hp_refused']:,} spans + "
          f"{last.get('hp_refused_requests_predecode', 0):,} requests before reading")
