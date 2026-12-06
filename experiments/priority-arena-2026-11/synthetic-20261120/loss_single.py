#!/usr/bin/env python3
"""One chart: spans lost per class during a gateway stall, as a share of the spans that class sent during the stall;
priority arena vs the previous priority processor pipeline vs a standard collector (memory_limiter). Lost = refused at intake (incl. not accepted in time) + lost after the ack (arena: LP evicted; standard: exporter
drops, split between classes by their final after-ack totals). Usage: loss_single.py SCENARIO OUT_PREFIX"""
import json
import pathlib
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import loss_points as lp  # noqa: E402


def on_grid(t, c, t0, grid):
    i = np.searchsorted(t, t0 + grid, side='right') - 1
    v = np.where(i >= 0, c[np.clip(i, 0, None)], 0.0)
    return v - lp.at(t, c, t0)


def series(sc):
    ar, sr, stall, length = lp.RUNS[sc]
    grid = np.arange(-round(max(30, 0.1 * length)), length + 1, 1.0)
    out = {}
    a = lp.analyze(ar, stall, length, 'arena')
    out['arena'] = {
        'hp': on_grid(a['L']['t'], a['L']['hp_intake'], stall, grid) + on_grid(a['A']['t'], a['A']['hp'], stall, grid),
        'lp': on_grid(a['L']['t'], a['L']['lp_intake'], stall, grid) + on_grid(a['A']['t'], a['A']['lp'], stall, grid),
        'r': a}
    o = lp.analyze(lp.P / f'old/{sc}/old', stall, length, 'old')
    out['old'] = {c: on_grid(o['L']['t'], o['L'][c + '_intake'], stall, grid) + on_grid(o['A']['t'], o['A'][c], stall, grid)
                  for c in ('hp', 'lp')}
    out['old']['r'] = o
    s = lp.analyze(sr, stall, length, 'standard')
    tot = sum(s['lost_after_ack'].values()) or 1
    anyc = on_grid(s['A']['t'], s['A']['any'], stall, grid)
    out['standard'] = {c: on_grid(s['L']['t'], s['L'][c + '_intake'], stall, grid) + anyc * s['lost_after_ack'][c] / tot
                       for c in ('hp', 'lp')}
    out['standard']['r'] = s
    return grid, out, length


def main():
    sc, prefix = sys.argv[1], sys.argv[2]
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    plt.rcParams.update({'font.size': 8, 'axes.labelsize': 8, 'xtick.labelsize': 8, 'ytick.labelsize': 8,
                         'legend.fontsize': 8, 'font.family': 'sans-serif', 'axes.spines.top': False,
                         'axes.spines.right': False, 'axes.linewidth': 0.6, 'xtick.major.width': 0.6,
                         'ytick.major.width': 0.6, 'pdf.fonttype': 42})
    HP, LP = '#257de0', '#f47230'
    grid, S, length = series(sc)
    stall = lp.RUNS[sc][2]
    fig, ax = plt.subplots(figsize=(3.33, 2.6))
    ax.grid(axis='y', color='#e3e3e3', linewidth=0.5)
    ax.set_axisbelow(True)
    summary = {}
    pct = {}
    for kind in ('arena', 'old', 'standard'):
        r = S[kind]['r']
        for c in ('hp', 'lp'):
            L = r['L']
            sent = lp.at(L['t'], L[c + '_offered'], stall + length) - lp.at(L['t'], L[c + '_offered'], stall)
            pct[kind, c] = 100 * S[kind][c] / sent
            nz = np.nonzero(S[kind][c] > 0)[0]
            summary[f'{kind}/{c}'] = {'first_loss_s': float(grid[nz[0]]) if len(nz) else None,
                                      'lost_pct_of_stall': float(pct[kind, c][-1]), 'sent_in_stall': float(sent)}
    sd = S['standard']['r']['delivered']
    # the standard collector loses both classes alike: one line in alternating class colours
    ax.plot(grid, pct['standard', 'hp'], color=HP, lw=1.5, ls=(0, (3, 3)))
    ax.plot(grid, pct['standard', 'lp'], color=LP, lw=1.5, ls=(3, (3, 3)))
    OLD = (0, (6, 1.5, 1.5, 1.5))
    ax.plot(grid, pct['old', 'lp'], color=LP, lw=1.5, ls=OLD)
    ax.plot(grid, pct['old', 'hp'], color=HP, lw=1.5, ls=OLD)
    ad = S['arena']['r']['delivered']
    ax.plot(grid, pct['arena', 'lp'], color=LP, lw=1.5)
    ax.plot(grid, pct['arena', 'hp'], color=HP, lw=1.5)
    from matplotlib.lines import Line2D
    from matplotlib.legend_handler import HandlerTuple
    hs = [Line2D([], [], color=HP, lw=1.5), Line2D([], [], color=LP, lw=1.5),
          Line2D([], [], color=HP, lw=1.5, ls=OLD), Line2D([], [], color=LP, lw=1.5, ls=OLD),
          (Line2D([], [], color=HP, lw=1.5, ls=(0, (3, 3))), Line2D([], [], color=LP, lw=1.5, ls=(3, (3, 3))))]
    ls = ['Priority arena: checkpoints', 'Priority arena: LP', 'Previous priority processor: checkpoints',
          'Previous priority processor: LP', 'Standard (memory_limiter): both classes alike']
    ax.legend(hs, ls, handler_map={tuple: HandlerTuple(ndivide=None, pad=0)}, loc='lower left',
              bbox_to_anchor=(-0.2, 1.03), frameon=False, handlelength=2.0, borderaxespad=0.1)
    marks = [('standard', 'hp', HP, 'o'), ('arena', 'lp', LP, 'o'), ('arena', 'hp', HP, 'o'),
             ('old', 'lp', LP, 'D'), ('old', 'hp', HP, 'D')]
    placed = []  # (x, row) of first-loss labels already drawn; a label too close to one in its row goes a row up
    span = grid[-1] - grid[0]
    for kind, c, col, mk in sorted(marks, key=lambda m: summary[f'{m[0]}/{m[1]}']['first_loss_s'] or 1e9):
        f = summary[f'{kind}/{c}']['first_loss_s']
        if f is None:
            continue
        f = max(f, 1.0)
        ax.plot([f], [0], marker=mk, ms=4.5 if mk == 'o' else 4, color=col, mec='white', mew=0.8, zorder=5,
                clip_on=False)
        row = 0
        while any(r == row and abs(f - x) < 0.11 * span for x, r in placed):
            row += 1
        placed.append((f, row))
        ax.annotate(f'{f:.0f} s', (f, 0), xytext=(0, 5 + 10 * row), textcoords='offset points',
                    fontsize=7, color='#3d3d3d', ha='center', va='bottom', zorder=6,
                    bbox=dict(boxstyle='square,pad=0.1', fc='white', ec='none'))
    ax.set_xlim(grid[0], grid[-1])
    ax.set_ylim(0, 100)
    ax.set_xlabel(f'Seconds into the {length:.0f} s gateway stall')
    ax.set_ylabel('Spans lost (% of the class\'s\nspans sent during the stall)')
    ends = sorted(((pct[k][-1], k) for k in (('arena', 'lp'), ('arena', 'hp'), ('old', 'lp'), ('old', 'hp'),
                                             ('standard', 'hp'))), reverse=True)
    shown, last = [], None
    for v, k in ends:  # one label per distinct value; labels at least 7 points apart
        if shown and round(v) == round(shown[-1][0]):
            continue
        y = v if last is None else min(v, last - 7)
        shown.append((v, y))
        last = y
    for v, y in shown:
        ax.annotate(f'{v:.0f} %', (grid[-1], v), xytext=(grid[-1] + 0.01 * span, y), textcoords='data', fontsize=7.5,
                    color='#3d3d3d', ha='left', va='center', annotation_clip=False)
    fig.tight_layout(pad=0.3)
    for ext in ('pdf', 'png'):
        fig.savefig(f'{prefix}.{ext}', dpi=250, bbox_inches='tight', pad_inches=0.03)
    print(json.dumps(summary, indent=1))


if __name__ == '__main__':
    main()
