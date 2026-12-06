#!/usr/bin/env python3
"""Where each design starts losing checkpoints and LP through a gateway stall: arena receiver vs a standard collector
(memory_limiter, batch, exporter queue; no classes). Cumulative spans lost since the stall began, per class:
refused at intake (load: refused + not accepted in time) and lost after the ack (arena: LP evicted; standard: exporter
drops, class unknown). All clocks aligned to the sink's, where the stall is exact.
Usage: loss_points.py OUT_PREFIX"""
import json
import pathlib
import re
import sys

import numpy as np

P = pathlib.Path('/users/tomislav/deployments/prioab-20261120/packing')
RUNS = {  # scenario: (arena run, standard run, stall start, stall length in the sink's clock)
    'evict900': (P / 'packed/evict900/sizeratio', P / 'standard/evict900/standard', 60.0, 900.0),
    'outage60': (P / 'packed/outage60/sizeratio', P / 'standard/outage60/standard', 45.0, 60.0),
}
TITLE = {'evict900': '4k spans/s, 900 s stall', 'outage60': '40k spans/s, 60 s stall'}


def jl(path):
    return [json.loads(l) for l in path.read_text().splitlines() if l.startswith('{')]


def fit_offset(t_a, c_a, t_s, c_s, lo, hi):
    """d such that series a at time t matches the sink at t + d (both cumulative), over sink times [lo, hi]."""
    best = None
    x0 = 0.5 * np.interp(lo + 0.5 * (hi - lo), t_s, c_s)  # coarse: when both passed the same count
    d0 = np.interp(x0, c_s, t_s) - t_a[np.argmax(c_a >= x0)]
    for d in d0 + np.arange(-8, 8, 0.05):
        x = t_a + d
        m = (x >= lo) & (x <= hi)
        if m.sum() < 5:
            continue
        err = np.mean((np.interp(x[m], t_s, c_s) - c_a[m]) ** 2)
        if best is None or err < best[0]:
            best = (err, d)
    return best[1]


def load_series(run, sink_t, sink_c, stall):
    L = [r for r in jl(run / 'load.jsonl') if not r.get('final')]
    t = np.array([r['t'] for r in L])
    acked = np.array([r['hp']['acked'] + r['lp']['acked'] for r in L], float)
    d = fit_offset(t, acked, sink_t, sink_c, 10, stall - 3)
    out = {'t': t + d}
    for c in ('hp', 'lp'):
        out[c + '_intake'] = np.array([sum(r[c]['refused'].values()) + r[c]['dropped'] for r in L], float)
        out[c + '_offered'] = np.array([r[c]['offered'] for r in L], float)
        out[c + '_answered'] = np.array([r[c]['acked'] + sum(r[c]['refused'].values()) + r[c]['dropped'] for r in L], float)
    fin = jl(run / 'load.jsonl')[-1]
    out['offered'] = {c: fin[c]['offered'] for c in ('hp', 'lp')}
    out['acked'] = {c: fin[c]['acked'] for c in ('hp', 'lp')}
    return out


def arena_after_ack(run, sink_t, sink_c, stall):
    rows = []
    for line in (run / 'agent.log').read_text(errors='replace').splitlines():
        if 'priority_arena_metrics' in line and '{' in line:
            m = json.loads(line[line.index('{'):])
            ts = line.split('\t', 1)[0]
            hh, mm, ss = ts[11:23].split(':')
            m['_w'] = int(hh) * 3600 + int(mm) * 60 + float(ss)
            rows.append(m)
    w = np.array([r['_w'] for r in rows])
    sent = np.array([r['hp_sent'] + r['lp_sent'] for r in rows], float)
    d = fit_offset(w, sent, sink_t, sink_c, 10, stall - 3)
    return {'t': w + d,
            'lp': np.array([r['lp_evicted'] + r.get('lp_failed', 0) for r in rows], float),
            'hp': np.array([r.get('hp_failed', 0) for r in rows], float)}


def old_after_ack(run, sink_t, sink_c, stall):
    """The old priority processor pipeline: its queue stage logs per-class losses after the ack (LP evicted, incl.
    ultrasoft wipes; failed sends)."""
    rows = []
    for line in (run / 'agent.log').read_text(errors='replace').splitlines():
        if 'priority_queue_metrics' in line and '{' in line:
            m = json.loads(line[line.index('{'):])
            ts = line.split('\t', 1)[0]
            hh, mm, ss = ts[11:23].split(':')
            m['_w'] = int(hh) * 3600 + int(mm) * 60 + float(ss)
            rows.append(m)
    w = np.array([r['_w'] for r in rows])
    sent = np.array([r['hp_sent'] + r['lp_sent'] for r in rows], float)
    d = fit_offset(w, sent, sink_t, sink_c, 10, stall - 3)
    return {'t': w + d,
            'lp': np.array([r['lp_evicted_spans'] + r['lp_send_failed'] for r in rows], float),
            'hp': np.array([r['hp_send_failed'] for r in rows], float)}


def standard_after_ack(run, sink_t, sink_c, stall):
    by_t = {}
    for line in (run / 'metrics.txt').read_text().splitlines():
        parts = line.split(' ')
        if len(parts) < 3:
            continue
        t, name, v = float(parts[0]), parts[1], float(parts[-1])
        k = re.match(r'(\w+)', name).group(1)
        by_t.setdefault(t, {}).setdefault(k, 0.0)
        by_t[t][k] += v
    ts = sorted(by_t)
    t = np.array(ts)
    sent = np.array([by_t[x].get('otelcol_exporter_sent_spans_total', 0) for x in ts])
    lost = np.array([by_t[x].get('otelcol_exporter_send_failed_spans_total', 0)
                     + by_t[x].get('otelcol_exporter_enqueue_failed_spans_total', 0) for x in ts])
    d = fit_offset(t, sent, sink_t, sink_c, 10, stall - 3)
    return {'t': t + d, 'any': lost}


def at(t, c, t0):
    """Cumulative value at time t0 (step: last sample at or before)."""
    i = np.searchsorted(t, t0, side='right') - 1
    return c[i] if i >= 0 else 0.0


def first_rise(t, c, t0, thresh=1):
    base = at(t, c, t0)
    m = (t >= t0) & (c - base >= thresh)
    return float(t[m][0] - t0) if m.any() else None


def analyze(run, stall, length, kind):
    S = [r for r in jl(run / 'sink.jsonl')]
    st = np.array([r['t'] for r in S])
    sc = np.array([r['hp_spans'] + r['lp_spans'] for r in S], float)
    L = load_series(run, st, sc, stall)
    A = {'arena': arena_after_ack, 'old': old_after_ack, 'standard': standard_after_ack}[kind](run, st, sc, stall)
    res = {'L': L, 'A': A, 'sink': S[-1]}
    ev = {}
    for c in ('hp', 'lp'):
        ev[c + '_intake'] = first_rise(L['t'], L[c + '_intake'], stall)
    if kind in ('arena', 'old'):
        ev['lp_after_ack'] = first_rise(A['t'], A['lp'], stall)
        ev['hp_after_ack'] = first_rise(A['t'], A['hp'], stall)
    else:
        ev['any_after_ack'] = first_rise(A['t'], A['any'], stall)
    res['events'] = ev
    res['delivered'] = {c: S[-1][f'{c}_spans'] / L['offered'][c] for c in ('hp', 'lp')}
    res['lost_after_ack'] = {c: L['acked'][c] - S[-1][f'{c}_spans'] for c in ('hp', 'lp')}
    return res


def main():
    out = sys.argv[1]
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    plt.rcParams.update({'font.size': 8, 'axes.titlesize': 8, 'axes.labelsize': 8, 'xtick.labelsize': 8,
                         'ytick.labelsize': 8, 'legend.fontsize': 8, 'font.family': 'sans-serif',
                         'axes.spines.top': False, 'axes.spines.right': False, 'axes.linewidth': 0.6,
                         'xtick.major.width': 0.6, 'ytick.major.width': 0.6, 'pdf.fonttype': 42})
    HP, LP, ANY = '#257de0', '#f47230', '#6b6b6b'
    have = {sc: [k for k, r in (('arena', RUNS[sc][0]), ('standard', RUNS[sc][1])) if (r / 'sink.jsonl').exists()
                 and (k == 'arena' or (r / 'metrics.txt').exists())] for sc in RUNS}
    scen = [sc for sc in RUNS if have[sc]]
    fig, axes = plt.subplots(len(scen), 2, figsize=(5.3, 1.95 * len(scen) + 0.45), squeeze=False)
    summary = {}
    for i, sc in enumerate(scen):
        ar, sr, stall, length = RUNS[sc]
        ymax = 0
        for j, (kind, run) in enumerate((('arena', ar), ('standard', sr))):
            ax = axes[i][j]
            ax.grid(axis='y', color='#e3e3e3', linewidth=0.5)
            ax.set_axisbelow(True)
            if j == 0:
                ax.set_ylabel(f'{TITLE[sc]}\nspans lost (millions)')
            if kind not in have[sc]:
                ax.text(0.5, 0.5, 'running', transform=ax.transAxes, ha='center', va='center', color=ANY)
                continue
            r = analyze(run, stall, length, kind)
            summary[f'{sc}/{kind}'] = {k: r[k] for k in ('events', 'delivered', 'lost_after_ack')}
            L, A = r['L'], r['A']
            end = L['t'][-1] - stall
            for c, col, lab in (('hp', HP, 'Checkpoints refused'), ('lp', LP, 'LP refused')):
                m = L['t'] >= stall - 20
                y = (L[c + '_intake'][m] - at(L['t'], L[c + '_intake'], stall)) / 1e6
                ax.plot(L['t'][m] - stall, y, color=col, lw=1.2, label=lab)
                ymax = max(ymax, y.max())
            m = A['t'] >= stall - 20
            if kind == 'arena':
                y = (A['lp'][m] - at(A['t'], A['lp'], stall)) / 1e6
                ax.plot(A['t'][m] - stall, y, color=LP, lw=1.2, ls=(0, (3, 1.5)), label='LP evicted after ack')
            else:
                y = (A['any'][m] - at(A['t'], A['any'], stall)) / 1e6
                ax.plot(A['t'][m] - stall, y, color=ANY, lw=1.2, ls=(0, (3, 1.5)),
                        label='Dropped after ack (either class)')
            ymax = max(ymax, y.max())
            ax.axvline(length, color='#9c9c9c', lw=0.6, ls=':')
            ax.set_xlim(-20, end)
            name = 'Priority arena' if kind == 'arena' else 'Standard collector'
            dl = r['delivered']
            ax.set_title(f"{name}\ndelivered: checkpoints {dl['hp']:.0%}, LP {dl['lp']:.0%}", loc='left')
            if i == len(scen) - 1:
                ax.set_xlabel('Seconds since the gateway stalled')
            if j == 0:
                ax.set_ylabel(f'{TITLE[sc]}\nspans lost (millions)')
        for j in range(2):
            axes[i][j].set_ylim(0, ymax * 1.18 if ymax else 1)
    hs, ls = [], []
    for ax in axes.flat:
        for h, l in zip(*ax.get_legend_handles_labels()):
            if l not in ls:
                hs.append(h)
                ls.append(l)
    fig.legend(hs, ls, loc='upper center', ncol=2, frameon=False, bbox_to_anchor=(0.5, 1.0),
               handlelength=2.2, columnspacing=1.2)
    fig.tight_layout(rect=(0, 0, 1, 1 - 0.42 / fig.get_figheight()))
    for ext in ('pdf', 'png'):
        fig.savefig(f'{out}.{ext}', dpi=200)
    print(json.dumps(summary, indent=1, default=float))


if __name__ == '__main__':
    main()
