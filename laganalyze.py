"""Lag probe analysis: two proxy logs (host, client) from test=lagprobe.
usage: python -I laganalyze.py <host.log> <client.log>
Pairs: client avatar on host vs client's own position; host avatar on client vs host's own; each moving guard
(host = owner/truth, client = proxy)."""
import sys, re, math, bisect, statistics as st

TS = re.compile(r'^(\d\d):(\d\d):(\d\d)\.(\d\d\d) script: (lp|lg) (.*)$')

def parse(path):
    me, av, g, frames = [], [], {}, []
    for line in open(path, encoding='utf-8', errors='replace'):
        m = TS.match(line)
        if not m: continue
        t = ((int(m[1]) * 60 + int(m[2])) * 60 + int(m[3])) * 1000 + int(m[4])
        f = m[6].split()
        if m[5] == 'lp':
            frames.append((t, int(f[0])))
            me.append((t, tuple(map(float, f[3:6]))))
            if len(f) >= 10 and f[6] == 'av': av.append((t, tuple(map(float, f[7:10]))))
        else:
            r = f[1:]
            for i in range(0, len(r) - 3, 4):
                g.setdefault(int(r[i]), []).append((t, tuple(map(float, r[i + 1:i + 4]))))
    return me, av, g, frames

def dist(a, b): return math.sqrt(sum((x - y) ** 2 for x, y in zip(a, b)))

def dedupe(s):   # several lines per frame share a ms stamp: keep the last sample per ms
    out = {}
    for t, p in s: out[t] = p
    return sorted(out.items())

def interp(s, ts, t):
    i = bisect.bisect_left(ts, t)
    if i <= 0 or i >= len(s): return None
    (t0, a), (t1, b) = s[i - 1], s[i]
    k = (t - t0) / (t1 - t0) if t1 > t0 else 0
    return tuple(x + (y - x) * k for x, y in zip(a, b))

def speed_at(s, ts, t):
    a, b = interp(s, ts, t - 50), interp(s, ts, t + 50)
    return dist(a, b) / 0.1 if a and b else 0

def analyse(name, truth, seen):
    truth, seen = dedupe(truth), dedupe(seen)
    if len(truth) < 50 or len(seen) < 50: return None
    tt = [t for t, _ in truth]
    moving = [(t, p) for t, p in seen if speed_at(truth, tt, t) > 0.5]
    path = sum(dist(truth[i][1], truth[i - 1][1]) for i in range(1, len(truth)))
    if len(moving) < 30: return None
    best = None
    for d in range(-300, 3001, 5):
        e = [dist(p, q) for t, p in moving if (q := interp(truth, tt, t - d))]
        if len(e) < 20: continue
        m = sum(e) / len(e)
        if not best or m < best[1]: best = (d, m)
    now = [dist(p, q) for t, p in moving if (q := interp(truth, tt, t))]
    # delivery: while the truth moves, how long does the remote copy stand still between changes?
    holds, run = [], 0
    for i in range(1, len(seen)):
        t, p = seen[i]
        if speed_at(truth, tt, t) <= 0.5: run = 0; continue
        if dist(p, seen[i - 1][1]) < 0.0005: run += t - seen[i - 1][0]
        else:
            if run: holds.append(run)
            run = 0
    # step evenness: per-frame displacement of the remote copy over the truth's (both per ms), moving frames
    ratios = []
    for i in range(1, len(seen)):
        t0, a = seen[i - 1]; t1, b = seen[i]
        v = speed_at(truth, tt, t1)
        if v > 1.0 and t1 > t0: ratios.append((dist(a, b) / ((t1 - t0) / 1000)) / v)
    return dict(name=name, path=path, n=len(moving), delay=best[0], fit=best[1],
                err_mean=sum(now) / len(now), err_p95=sorted(now)[int(len(now) * .95)], err_max=max(now),
                holds=len(holds), hold_med=st.median(holds) if holds else 0,
                hold_p95=sorted(holds)[int(len(holds) * .95)] if holds else 0, hold_max=max(holds) if holds else 0,
                step_cv=(st.pstdev(ratios) / st.mean(ratios)) if len(ratios) > 5 and st.mean(ratios) > 0 else 0)

def frame_stats(label, fr):
    d = [fr[i][0] - fr[i - 1][0] for i in range(1, len(fr))]
    d = [x for x in d if x > 0]
    print(f"{label}: {len(fr)} frames, {1000 * len(fr) / (fr[-1][0] - fr[0][0]):.0f} fps, frame ms median {st.median(d)}, p99 {sorted(d)[int(len(d) * .99)]}, max {max(d)}")

h, c = parse(sys.argv[1]), parse(sys.argv[2])
frame_stats('host  ', h[3]); frame_stats('client', c[3])
rows = [analyse('client seen on host (avatar)', c[0], h[1]), analyse('host seen on client (avatar)', h[0], c[1])]
for gid in sorted(h[2]):
    if gid in c[2]: rows.append(analyse(f'guard {gid} on client', h[2][gid], c[2][gid]))
print(f"{'pair':32} {'path ft':>7} {'delay ms':>8} {'fit ft':>6} | {'err now ft mean/p95/max':>24} | {'holds':>5} {'hold ms med/p95/max':>20} | step cv")
for r in rows:
    if not r: continue
    print(f"{r['name']:32} {r['path']:7.1f} {r['delay']:8d} {r['fit']:6.2f} | {r['err_mean']:7.2f} {r['err_p95']:7.2f} {r['err_max']:7.2f}  | {r['holds']:5d} {r['hold_med']:6.0f} {r['hold_p95']:6.0f} {r['hold_max']:6.0f} | {r['step_cv']:.2f}")
