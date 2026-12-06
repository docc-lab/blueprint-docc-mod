#!/usr/bin/env python3
"""Arena timeline of one synthetic A/B run: every STEP seconds, blocks in use, LP's own blocks, the LP limit and
ceiling, the learnt share, and the cumulative LP refused/evicted and checkpoints admitted by eviction or refused,
with the load's per-second HP and LP p99 latency. Usage: arena_timeline.py RUN_DIR [STEP]"""
import json
import math
import pathlib
import sys

run = pathlib.Path(sys.argv[1])
step = int(sys.argv[2]) if len(sys.argv) > 2 else 5
rows, ceiling = [], None
for line in (run / 'agent.log').read_text(errors='replace').splitlines():
    if 'priority_arena_metrics' in line and '{' in line:
        rows.append(json.loads(line[line.index('{'):]))
    elif 'receiver listening' in line and '{' in line:
        ceiling = json.loads(line[line.index('{'):]).get('lp_ceiling_blocks')
load = [json.loads(l) for l in (run / 'load.jsonl').read_text().splitlines() if l.startswith('{')]
total = rows[0]['blocks_total'] if rows else 0
cont = total / 0.7  # container in blocks: the arena is 70 % of it
print(f'{run.parent.name}/{run.name}: arena {total} blocks, LP ceiling {ceiling} blocks; % below are of the container')
print(f'{"t":>4} {"used%":>6} {"LP%":>5} {"LPlim%":>6} {"shr/r":>6} {"LPrefSpans":>10} {"LPrefReqs":>9} {"LPevicted":>10} '
      f'{"HPbyEvict":>10} {"HPrefused":>9} {"HPp99":>7} {"LPp99":>7}')
for i in range(0, len(rows), step):
    m = rows[i]
    s = m.get('checkpoint_share', m.get('size_ratio'))  # share-based or size-ratio build
    s = '' if s is None or s == 'NaN' or (isinstance(s, float) and math.isnan(s)) else f'{float(s):.3f}'
    l = load[i] if i < len(load) else {}
    hp99 = round(l['hp']['p99_ms']) if l.get('hp', {}).get('p99_ms') else ''
    lp99 = round(l['lp']['p99_ms']) if l.get('lp', {}).get('p99_ms') else ''
    print(f'{i:>4} {100 * m["blocks_used"] / cont:>6.1f} {100 * m.get("lp_used_blocks", 0) / cont:>5.1f} '
          f'{100 * min(m["lp_limit_blocks"], ceiling or total) / cont:>6.1f} {s:>6} {m["lp_refused"]:>10} '
          f'{m.get("lp_refused_requests_predecode", 0):>9} {m["lp_evicted"]:>10} '
          f'{m["hp_admitted_by_eviction"]:>10} {m["hp_refused"] + m.get("hp_refused_requests_predecode", 0):>9} '
          f'{hp99!s:>7} {lp99!s:>7}')
