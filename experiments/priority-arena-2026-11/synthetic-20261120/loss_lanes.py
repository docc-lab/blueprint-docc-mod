#!/usr/bin/env python3
"""One chart, per time step, as lanes: for each design and class, the share of the class's spans answered in each
interval that were refused (filled), through the same gateway stall. Lanes: priority arena, the previous priority
processor pipeline, a standard collector (memory_limiter); the arena's lane for LP it accepted and evicted later is
drawn separately. Right: each lane's spans lost over the stall, as a share of the class's spans sent during it.
Usage: loss_lanes.py SCENARIO BIN_SECONDS OUT_PREFIX"""
import json
import pathlib
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import loss_points as lp  # noqa: E402

OLD = {sc: lp.P / f'old/{sc}/old' for sc in lp.RUNS}


def binned(t, c, edges):
    return np.diff(np.interp(edges, t, c))


def main():
    sc, bw, prefix = sys.argv[1], float(sys.argv[2]), sys.argv[3]
    ar, sr, stall, length = lp.RUNS[sc]
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    plt.rcParams.update({'font.size': 8, 'axes.labelsize': 8, 'xtick.labelsize': 8, 'ytick.labelsize': 8,
                         'font.family': 'sans-serif', 'axes.spines.top': False, 'axes.spines.right': False,
                         'axes.spines.left': False, 'axes.linewidth': 0.6, 'xtick.major.width': 0.6,
                         'pdf.fonttype': 42})
    HP, LP, LPL = '#257de0', '#f47230', '#f9b48f'
    pre = min(60.0, stall - 5)
    edges = stall + np.arange(-pre, length + 60 + bw / 2, bw)
    x = edges - stall
    lanes, totals = [], {}
    for kind, run, name in (('arena', ar, 'Priority arena'), ('old', OLD[sc], 'Previous priority processor'),
                            ('standard', sr, 'Standard memory_limiter')):
        r = lp.analyze(run, stall, length, kind)
        L = r['L']
        A = r['A']
        for c, cname, col in (('hp', 'checkpoints', HP), ('lp', 'LP', LP)):
            ans = np.maximum(binned(L['t'], L[c + '_answered'], edges), 1)
            ref = 100 * binned(L['t'], L[c + '_intake'], edges) / ans
            sent = lp.at(L['t'], L[c + '_offered'], stall + length) - lp.at(L['t'], L[c + '_offered'], stall)
            lost = lp.at(L['t'], L[c + '_intake'], stall + length) - lp.at(L['t'], L[c + '_intake'], stall)
            ev = None
            if kind == 'standard':
                tot = sum(r['lost_after_ack'].values()) or 1
                share = r['lost_after_ack'][c] / tot
                lost += share * (lp.at(A['t'], A['any'], stall + length) - lp.at(A['t'], A['any'], stall))
            else:
                ev_total = lp.at(A['t'], A[c], stall + length) - lp.at(A['t'], A[c], stall)
                lost += ev_total
                if ev_total > 0.01 * sent:
                    ev = 100 * binned(A['t'], A[c], edges) / ans
            totals[f'{kind}/{c}'] = 100 * lost / sent
            lanes.append((name, cname, col, ref, f'{100 * lost / sent:.0f} %'))
            if ev is not None:
                lanes.append((name, 'LP evicted later', LPL, ev, None))
    n = len(lanes)
    gap = 0.75
    fig, ax = plt.subplots(figsize=(4.2, 0.27 * n + 1.2))
    y, ypos, groups = 0.0, [], {}
    for i, (name, cname, col, v, tot) in enumerate(lanes):
        if i and lanes[i - 1][0] != name:
            y -= gap
        base = y - 1
        ax.fill_between(x[:-1].repeat(2)[1:], 0, 0, color='none')
        xs = np.column_stack([x[:-1], x[1:]]).ravel()
        vs = np.repeat(np.clip(v, 0, 100), 2)
        ax.fill_between(xs, base, base + 0.86 * vs / 100, color=col, lw=0, step=None)
        ax.plot([x[0], x[-1]], [base, base], color='#c8c8c8', lw=0.5)
        ax.text(x[0] - 0.02 * (x[-1] - x[0]), base + 0.43, cname, ha='right', va='center', fontsize=7.5,
                color='#3d3d3d', linespacing=0.9)
        if tot:
            ax.text(x[-1] + 0.02 * (x[-1] - x[0]), base + 0.43, tot, ha='left', va='center', fontsize=7.5,
                    color='#3d3d3d')
        groups.setdefault(name, []).append(base)
        y -= 1
    for name, bases in groups.items():
        ax.text(x[0], max(bases) + 1.08, name, ha='left', va='bottom', fontsize=8, fontweight='bold',
                color='#1f1f1f')
    for xx in (0, length):
        ax.axvline(xx, color='#9c9c9c', lw=0.6, ls=':')
    ax.text(x[-1] + 0.02 * (x[-1] - x[0]), 0.15, 'lost in\nthe stall', ha='left', va='bottom', fontsize=7,
            color='#6b6b6b', linespacing=0.9)
    ax.set_xlim(x[0], x[-1])
    ax.set_ylim(y - 0.1, 1.2)
    ax.set_yticks([])
    ax.set_xlabel(f'Seconds since the gateway stalled (stall: 0 to {length:.0f} s)\n'
                  f'Lane height: share of the spans in each {bw:g} s that were lost')
    fig.tight_layout(pad=0.3)
    for ext in ('pdf', 'png'):
        fig.savefig(f'{prefix}.{ext}', dpi=250, bbox_inches='tight', pad_inches=0.03)
    print(json.dumps(totals, indent=1))


if __name__ == '__main__':
    main()
