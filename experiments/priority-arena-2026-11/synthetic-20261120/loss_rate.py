#!/usr/bin/env python3
"""One chart, per time step: of the spans each class got an answer for in each interval (acked, refused, or not
accepted in time), the share refused or not accepted; for the arena also the LP it evicted after accepting it, as a
share of the LP answered in the same interval.
Priority arena vs a standard collector (memory_limiter). Usage: loss_rate.py SCENARIO BIN_SECONDS OUT_PREFIX"""
import json
import pathlib
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import loss_points as lp  # noqa: E402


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
    pre = min(60.0, stall - 5)
    edges = stall + np.arange(-pre, length + 60 + bw / 2, bw)
    mid = (edges[:-1] + edges[1:]) / 2 - stall
    R = {}
    for kind, run in (('arena', ar), ('old', lp.P / f'old/{sc}/old'), ('standard', sr)):
        r = lp.analyze(run, stall, length, kind)
        L = r['L']
        for c in ('hp', 'lp'):
            sent = binned(L['t'], L[c + '_answered'], edges)
            R[kind, c] = 100 * binned(L['t'], L[c + '_intake'], edges) / np.maximum(sent, 1)
            if kind == 'arena' and c == 'lp':
                R['evicted'] = 100 * binned(r['A']['t'], r['A']['lp'], edges) / np.maximum(sent, 1)
    fig, ax = plt.subplots(figsize=(3.33, 2.6))
    ax.grid(axis='y', color='#e3e3e3', linewidth=0.5)
    ax.set_axisbelow(True)
    for x in (0, length):
        ax.axvline(x, color='#9c9c9c', lw=0.6, ls=':')
    ax.step(mid, R['standard', 'hp'], where='mid', color=HP, lw=1.4, ls=(0, (3, 3)))
    ax.step(mid, R['standard', 'lp'], where='mid', color=LP, lw=1.4, ls=(3, (3, 3)))
    ax.step(mid, R['evicted'], where='mid', color=LP, lw=0.9, ls=(0, (1, 1.2)))
    OLD = (0, (6, 1.5, 1.5, 1.5))
    ax.step(mid, R['old', 'lp'], where='mid', color=LP, lw=1.4, ls=OLD)
    ax.step(mid, R['old', 'hp'], where='mid', color=HP, lw=1.4, ls=OLD)
    ax.step(mid, R['arena', 'lp'], where='mid', color=LP, lw=1.4)
    ax.step(mid, R['arena', 'hp'], where='mid', color=HP, lw=1.4)
    hs = [Line2D([], [], color=HP, lw=1.4), Line2D([], [], color=LP, lw=1.4),
          Line2D([], [], color=LP, lw=0.9, ls=(0, (1, 1.2))),
          Line2D([], [], color=HP, lw=1.4, ls=OLD), Line2D([], [], color=LP, lw=1.4, ls=OLD),
          (Line2D([], [], color=HP, lw=1.4, ls=(0, (3, 3))), Line2D([], [], color=LP, lw=1.4, ls=(3, (3, 3))))]
    labels = ['Priority arena: checkpoints refused', 'Priority arena: LP refused',
              'Priority arena: accepted LP evicted for checkpoints',
              'Previous priority processor: checkpoints refused', 'Previous priority processor: LP refused',
              'Standard (memory_limiter): both classes refused']
    ax.legend(hs, labels, handler_map={tuple: HandlerTuple(ndivide=None, pad=0)}, loc='lower left',
              bbox_to_anchor=(-0.2, 1.1), frameon=False, handlelength=2.0, borderaxespad=0.1)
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
        name = '/'.join(k) if isinstance(k, tuple) else k
        on = np.nonzero(stall_bins & (v >= 50))[0]
        out[name] = {'first_bin_over_50pct_s': float(mid[on[0]]) if len(on) else None,
                     'max_pct': float(v.max()), 'mean_pct_in_stall': float(v[stall_bins].mean())}
    print(json.dumps(out, indent=1))


if __name__ == '__main__':
    main()
