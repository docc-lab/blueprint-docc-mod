#!/usr/bin/env python3
"""One chart, per time step, three designs through the same gateway stall: the priority arena receiver, the previous
priority processor pipeline (pre-decode receiver, three-watermark priority memory limiter, LP-evicting export queue) and
a standard collector (memory_limiter). Thick lines: share of each class's spans answered in the interval that were
refused or not accepted in time. Thin lines: LP the design had accepted and evicted later, as a share of the LP answered
in the same interval. Usage: loss_rate3.py SCENARIO BIN_SECONDS OUT_PREFIX"""
import json
import pathlib
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import loss_points as lp  # noqa: E402

OLD = {sc: lp.P / f'old/{sc}/old' for sc in lp.RUNS}


def binned(t, c, edges):
    # cumulative counters sampled about once a second; interpolated linearly across skipped samples
    return np.diff(np.interp(edges, t, c))


def main():
    sc, bw, prefix = sys.argv[1], float(sys.argv[2]), sys.argv[3]
    ar, sr, stall, length = lp.RUNS[sc]
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.legend_handler import HandlerTuple
    from matplotlib.lines import Line2D
    plt.rcParams.update({'font.size': 8, 'axes.labelsize': 8, 'xtick.labelsize': 8, 'ytick.labelsize': 8,
                         'legend.fontsize': 8, 'font.family': 'sans-serif', 'axes.spines.top': False,
                         'axes.spines.right': False, 'axes.linewidth': 0.6, 'xtick.major.width': 0.6,
                         'ytick.major.width': 0.6, 'pdf.fonttype': 42})
    HP, LP = '#257de0', '#f47230'
    STYLE = {'arena': '-', 'old': (0, (6, 1.5, 1.5, 1.5)), 'standard': None}
    NAME = {'arena': 'Priority arena', 'old': 'Priority processor (previous)', 'standard': 'Standard (memory_limiter)'}
    pre = min(60.0, stall - 5)
    edges = stall + np.arange(-pre, length + 60 + bw / 2, bw)
    mid = (edges[:-1] + edges[1:]) / 2 - stall
    R = {}
    for kind, run in (('arena', ar), ('old', OLD[sc]), ('standard', sr)):
        r = lp.analyze(run, stall, length, kind)
        L = r['L']
        for c in ('hp', 'lp'):
            ans = np.maximum(binned(L['t'], L[c + '_answered'], edges), 1)
            R[kind, c] = 100 * binned(L['t'], L[c + '_intake'], edges) / ans
            if kind != 'standard':
                R[kind, c + '_evicted'] = 100 * binned(r['A']['t'], r['A'][c], edges) / ans
                ev = np.interp(stall + length, r['A']['t'], r['A'][c]) - np.interp(stall, r['A']['t'], r['A'][c])
                R[kind, c + '_evicted_matters'] = ev > 0.01 * ans.sum()
    fig, ax = plt.subplots(figsize=(3.33, 2.6))
    ax.grid(axis='y', color='#e3e3e3', linewidth=0.5)
    ax.set_axisbelow(True)
    for x in (0, length):
        ax.axvline(x, color='#9c9c9c', lw=0.6, ls=':')
    hs, labels = [], []
    ax.step(mid, R['standard', 'hp'], where='mid', color=HP, lw=1.4, ls=(0, (2, 2)))
    ax.step(mid, R['standard', 'lp'], where='mid', color=LP, lw=1.4, ls=(2, (2, 2)))
    for kind in ('old', 'arena'):
        ls = STYLE[kind]
        if R[kind, 'lp_evicted_matters']:
            ax.step(mid, R[kind, 'lp_evicted'], where='mid', color=LP, lw=0.7, ls=ls)
        ax.step(mid, R[kind, 'lp'], where='mid', color=LP, lw=1.5, ls=ls)
        ax.step(mid, R[kind, 'hp'], where='mid', color=HP, lw=1.5, ls=ls)
    for kind in ('arena', 'old'):
        ls = STYLE[kind]
        hs += [Line2D([], [], color=HP, lw=1.5, ls=ls), Line2D([], [], color=LP, lw=1.5, ls=ls)]
        labels += [f'{NAME[kind]}: checkpoints refused', f'{NAME[kind]}: LP refused']
        if R[kind, 'lp_evicted_matters']:
            hs.append(Line2D([], [], color=LP, lw=0.7, ls=ls))
            labels.append(f'{NAME[kind]}: accepted LP evicted for checkpoints')
    hs.append((Line2D([], [], color=HP, lw=1.4, ls=(0, (2, 2))), Line2D([], [], color=LP, lw=1.4, ls=(2, (2, 2)))))
    labels.append(f"{NAME['standard']}: both classes refused")
    ax.legend(hs, labels, handler_map={tuple: HandlerTuple(ndivide=None, pad=0)}, loc='lower left',
              bbox_to_anchor=(-0.2, 1.05), frameon=False, handlelength=2.6, borderaxespad=0.1, labelspacing=0.3)
    ax.set_xlim(mid[0] - bw / 2, mid[-1] + bw / 2)
    ax.set_ylim(0, 105)
    ax.set_yticks([0, 25, 50, 75, 100])
    ax.set_xlabel(f'Seconds since the gateway stalled (stall: 0 to {length:.0f} s)')
    ax.set_ylabel(f"Spans lost (% of the class's\nspans answered in each {bw:g} s)")
    fig.tight_layout(pad=0.3)
    for ext in ('pdf', 'png'):
        fig.savefig(f'{prefix}.{ext}', dpi=250, bbox_inches='tight', pad_inches=0.03)
    stall_bins = (mid > 0) & (mid < length)
    out = {}
    for k, v in R.items():
        if k[1].endswith('_matters'):
            continue
        on = np.nonzero(stall_bins & (v >= 50))[0]
        first = np.nonzero(stall_bins & (v > 0))[0]
        out['/'.join(k)] = {'first_bin_over_0_s': float(mid[first[0]]) if len(first) else None,
                            'first_bin_over_50pct_s': float(mid[on[0]]) if len(on) else None,
                            'max_pct': float(v.max()), 'mean_pct_in_stall': float(v[stall_bins].mean())}
    print(json.dumps(out, indent=1))


if __name__ == '__main__':
    main()
