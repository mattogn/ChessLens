"""Auto-labels every saved board photo for fine-tuning the ChessCam piece detector.

Truth comes from the game the app tracked (Live/replay logs), from known Teach positions, or (for scans)
from the tracked game at the same moment. The current detector's own boxes are kept and relabelled with the
true piece; pieces it missed get a box synthesised from the board grid; detections on empty squares are dropped.
Output: YOLO-format crops (the board region the app actually feeds the detector) + manifest.json.
Usage (from the project root): .venv/bin/python research/train-det/autolabel.py
"""
import sys, os, json, glob, numpy as np, cv2
def _find_root():
    d = os.path.dirname(os.path.abspath(__file__))
    while d != os.path.dirname(d) and not os.path.isdir(os.path.join(d, 'ios', 'ChessLens')): d = os.path.dirname(d)
    return d
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.environ.get('CHESSLENS_ROOT') or _find_root()
os.chdir(ROOT); sys.path.insert(0, 'tools')
from otb import run, xpoints, fit_grid, apply, window, P

CLS = 'bknpqrBKNPQR'               # same order as the model's class names
R = os.environ.get('CHESSLENS_DATA', 'research')   # where the saved photos and logs are (private, not in the public repo)
OUT = os.path.join(HERE, os.environ.get('OUT', 'data'))
HOLDOUT = '1808'                   # one full game kept out of training, used as the test set

def stamp(name):                   # '20261024-182052-651...' -> seconds
    d, t, ms = name[:8], name[9:15], name[16:19]
    return int(d) * 86400 + int(t[:2]) * 3600 + int(t[2:4]) * 60 + int(t[4:6]) + int(ms) / 1000

def grid_of(fen):
    board = [[None] * 8 for _ in range(8)]
    for k, row in enumerate(fen.split()[0].split('/')):
        f = 0
        for ch in row:
            if ch.isdigit(): f += int(ch)
            else: board[7 - k][f] = ch; f += 1
    return board

# ---------- collect sources ----------
games = {'replay': R + '/alldata/phone/replay', '1808': R + '/live-data/20261024-1808',
         'live': R + '/alldata/phone/live', 'game3': R + '/live-data/game3/live', 'replay3': R + '/alldata/phone/replay3'}
# Your own games, confirmed as recorded correctly in the app (tools/improve.sh copies them from the phone).
for d in sorted(glob.glob(R + '/alldata/phone/train-games/*/')):
    if os.path.exists(os.path.join(d, 'confirmed')): games['g' + os.path.basename(d.rstrip('/'))[:8]] = d.rstrip('/')
items, seen, logframes = [], set(), []
for game, folder in games.items():
    rows = []
    for txt in sorted(glob.glob(folder + '/*.txt')):
        parts = [p.strip() for p in open(txt).read().split('\n')[0].split('|')]
        rows.append((txt[:-4] + '.jpg', parts[0], parts[1]))
    st = [r[2] for r in rows]
    for i, (jpg, fen, status) in enumerate(rows):
        base = os.path.basename(jpg)
        logframes.append((stamp(base), fen, status, game))
        if base in seen: continue
        seen.add(base)
        near = st[max(0, i - 1):i] + st[i + 1:i + 3]
        ok = status == 'unchanged' and not any(s.startswith(('waiting', 'moved', 'unclear')) for s in near)
        items.append(dict(path=jpg, fen=fen, game=game, src='live', skip=None if ok else 'move/hand nearby ' + status[:12]))
for js in sorted(glob.glob(R + '/alldata/phone/training/*.json')):
    base = os.path.basename(js)[:-5] + '.jpg'
    if base in seen: continue
    seen.add(base)
    items.append(dict(path=js[:-5] + '.jpg', fen=json.load(open(js))['fen'], game='teach', src='teach', skip=None))
lab = R + '/train-data/labels.json'
if os.path.exists(lab):
    for name, fen in json.load(open(lab)).items():
        base = os.path.basename(name)
        if base in seen or not isinstance(fen, str): continue
        seen.add(base)
        items.append(dict(path=R + '/train-data/' + base, fen=fen, game='teach', src='teach', skip=None))
logframes.sort()
for jpg in sorted(glob.glob(R + '/alldata/phone/scans/*-physical.jpg') + glob.glob(R + '/live-data/game3/scans/*-physical.jpg')):
    base = os.path.basename(jpg)
    if base in seen: continue
    seen.add(base)
    t = stamp(base)
    best = min(logframes, key=lambda r: abs(r[0] - t)) if logframes else None
    if best and abs(best[0] - t) < 4 and best[2] == 'unchanged':
        items.append(dict(path=jpg, fen=best[1], game=best[3], src='scan', skip=None))
    else:
        items.append(dict(path=jpg, fen=None, game='scan', src='scan', skip='no known position'))

# ---------- labelling ----------
SYM = [(t, a, b) for t in (0, 1) for a in (0, 1) for b in (0, 1)]
def to_square(i, j, s):
    t, a, b = s
    r, f = (j, i) if t else (i, j)
    return (7 - r if a else r), (7 - f if b else f)

def nms(det):
    if det.shape[1] == 0: return det
    conf = det[4:].max(0)
    boxes = [[float(x - w / 2), float(y - h / 2), float(w), float(h)] for x, y, w, h in det[:4].T]
    keep = cv2.dnn.NMSBoxes(boxes, conf.astype(float).tolist(), 0.15, 0.5)
    return det[:, np.array(keep).reshape(-1)] if len(keep) else det[:, :0]

ratio_h = {c: [] for c in CLS}
ratio_w = []

def label(img, fen):
    h, w = img.shape[:2]
    pts = xpoints(img); g = fit_grid(pts)
    if g is None:
        full = run(P, img); good = full[:, full[4:].max(0) > 0.3]
        if good.shape[1] < 2: return None, 'board not found'
        x0, y0, x1, y1 = good[0].min(), good[1].min(), good[0].max(), good[1].max(); m = 0.5 * max(x1 - x0, y1 - y0)
        g = fit_grid(xpoints(img, (x0 - m, y0 - m, x1 + m, y1 + m)))
        if g is None: return None, 'board not found'
    Hm, ints = g
    Hi = np.linalg.inv(Hm)
    uo = window(ints[:, 0], np.array([])); vo = window(ints[:, 1], np.array([]))
    c4 = apply(Hi, np.array([[uo - 1, vo - 1], [uo + 7, vo - 1], [uo + 7, vo + 7], [uo - 1, vo + 7]], float))
    bw, bh = np.ptp(c4[:, 0]), np.ptp(c4[:, 1])
    box = (c4[:, 0].min() - 0.15 * bw, c4[:, 1].min() - 0.3 * bh, c4[:, 0].max() + 0.15 * bw, c4[:, 1].max() + 0.225 * bh)
    g2 = fit_grid(xpoints(img, box))
    if g2 is not None and len(g2[1]) >= len(ints): Hm, ints = g2; Hi = np.linalg.inv(Hm)
    if len(ints) < 20: return None, 'grid too weak (%d)' % len(ints)
    det = run(P, img, box); det = nms(det[:, det[4:].max(0) > 0.1])
    anchors = np.c_[det[0], det[1] + det[3] / 2 - det[2] / 3]
    ga = apply(Hm, anchors) if len(anchors) else np.zeros((0, 2))
    uo = window(ints[:, 0], ga[:, 0]); vo = window(ints[:, 1], ga[:, 1])
    truth = grid_of(fen)
    conf = det[4:].max(0) if det.shape[1] else np.zeros(0)
    # Choose the board's offset in the lattice AND its orientation together, by how well the detections fit the
    # known position (occupied vs empty squares, then piece type). window() alone can be one file/rank off.
    def cells_for(u0, v0):
        out = []
        for k in range(det.shape[1]):
            i, j = int(np.floor(ga[k, 0] - (u0 - 1))), int(np.floor(ga[k, 1] - (v0 - 1)))
            out.append((i, j) if 0 <= i < 8 and 0 <= j < 8 else None)
        return out
    def score(cells, s):
        v = 0.0
        for k, c in enumerate(cells):
            if c is None or conf[k] < 0.3: continue
            r, f = to_square(*c, s); p = truth[r][f]
            v += -1.0 if p is None else (1.0 if CLS[int(det[4:, k].argmax())] == p else 0.4)
        return v
    lo_u, hi_u = ints[:, 0].min(), ints[:, 0].max(); lo_v, hi_v = ints[:, 1].min(), ints[:, 1].max()
    best = None
    for du in range(-2, 3):
        for dv in range(-2, 3):
            u0, v0 = uo + du, vo + dv
            # the 7x7 inner corners of the chosen board must overlap the corners actually seen
            if min(hi_u, u0 + 6) - max(lo_u, u0) < 3 or min(hi_v, v0 + 6) - max(lo_v, v0) < 3: continue
            cells = cells_for(u0, v0)
            for s_ in SYM:
                sc = score(cells, s_)
                if best is None or sc > best[0]: best = (sc, u0, v0, s_, cells)
    _, uo, vo, s, cells = best
    # best detection per square
    per = {}
    for k, c in enumerate(cells):
        if c is None: continue
        sq = to_square(*c, s)
        if sq not in per or conf[k] > conf[per[sq]]: per[sq] = k
    occupied = [(r, f) for r in range(8) for f in range(8) if truth[r][f]]
    covered = [q for q in occupied if q in per and conf[per[q]] >= 0.3]
    correct = [q for q in covered if CLS[int(det[4:, per[q]].argmax())] == truth[q[0]][q[1]]]
    false_pos = [q for q, k in per.items() if truth[q[0]][q[1]] is None and conf[k] >= 0.5]
    stats = dict(pieces=len(occupied), found=len(covered), right=len(correct), false_pos=len(false_pos), grid=int(len(ints)))
    if len(occupied) == 0: return None, 'empty board'
    why = None
    # Validity is judged on where pieces stand (grid + occupancy), not on whether the old model named them right:
    # the frames it gets wrong are exactly the ones worth learning from.
    # The tracked game can itself be wrong (missed moves), so the photo must clearly agree with it on where pieces
    # stand: at least 75% of the pieces seen and at most one piece on a square the game says is empty.
    if len(covered) < 0.75 * len(occupied) or len(false_pos) > 1 or len(correct) < 0.4 * len(occupied):
        why = 'position does not match photo'
    inv = {}
    for i in range(8):
        for j in range(8): inv[to_square(i, j, s)] = (i, j)
    boxes, synth = [], 0
    for (r, f) in occupied:
        p = truth[r][f]; i, j = inv[(r, f)]
        cell = apply(Hi, np.array([[uo - 1 + i + a, vo - 1 + j + b] for a, b in ((0, 0), (1, 0), (1, 1), (0, 1))], float))
        cw = max(4.0, np.ptp(cell[:, 0]))
        if (r, f) in per and conf[per[(r, f)]] >= 0.2:
            x, y, bw_, bh_ = det[:4, per[(r, f)]]
            ratio_h[p].append(bh_ / cw); ratio_w.append(bw_ / cw)
        else:
            cx, cy = cell.mean(0)
            rw = np.median(ratio_w[-400:]) if ratio_w else 0.85
            rh = np.median(ratio_h[p][-200:]) if ratio_h[p] else {'p': 1.1, 'k': 2.0, 'q': 1.8}.get(p.lower(), 1.5)
            bw_, bh_ = rw * cw, rh * cw
            bottom = cy + bw_ / 3
            x, y = cx, bottom - bh_ / 2
            synth += 1
        boxes.append((CLS.index(p), x, y, bw_, bh_))
    if why is None and synth > 0.25 * len(occupied): why = 'too many missing pieces (%d)' % synth
    stats['synth'] = synth
    x0, y0 = max(0, int(box[0])), max(0, int(box[1])); x1, y1 = min(w, int(box[2])), min(h, int(box[3]))
    if x1 - x0 < 64 or y1 - y0 < 64: why = why or 'board too small'
    grid = apply(Hi, np.array([[uo - 1 + a, vo - 1 + b] for a in range(9) for b in range(9)], float))
    return dict(stats=stats, crop=(x0, y0, x1, y1), boxes=boxes, grid=grid,
                synth_set=set(range(len(boxes) - synth, len(boxes))) if False else None), why

os.makedirs(OUT, exist_ok=True)
for split in ('train', 'test'):
    os.makedirs(f'{OUT}/images/{split}', exist_ok=True); os.makedirs(f'{OUT}/labels/{split}', exist_ok=True)
manifest = []
for n, it in enumerate(items):
    rec = dict(file=os.path.basename(it['path']), game=it['game'], src=it['src'])
    if it['skip'] or not os.path.exists(it['path']):
        rec['skip'] = it['skip'] or 'missing file'; manifest.append(rec); continue
    img = cv2.cvtColor(cv2.imread(it['path']), cv2.COLOR_BGR2RGB)
    try:
        res, why = label(img, it['fen'])
    except Exception as e:
        res, why = None, 'error ' + type(e).__name__
    if res and 'stats' in res: rec.update(res['stats'])
    if res and 'boxes' in res:
        os.makedirs(f'{OUT}/viz', exist_ok=True)
        x0, y0, x1, y1 = res['crop']; v = cv2.cvtColor(img[y0:y1, x0:x1].copy(), cv2.COLOR_RGB2BGR)
        for q in res['grid']: cv2.circle(v, (int(q[0] - x0), int(q[1] - y0)), 3, (0, 255, 0), -1)
        for c, x, y, bw_, bh_ in res['boxes']:
            col = (255, 255, 255) if CLS[c].isupper() else (40, 40, 40)
            cv2.rectangle(v, (int(x - bw_ / 2 - x0), int(y - bh_ / 2 - y0)), (int(x + bw_ / 2 - x0), int(y + bh_ / 2 - y0)), (0, 200, 255), 2)
            cv2.putText(v, CLS[c], (int(x - x0 - 6), int(y - bh_ / 2 - y0 + 16)), cv2.FONT_HERSHEY_SIMPLEX, 0.6, col, 2)
        cv2.putText(v, (why or 'OK') + ' ' + json.dumps(res['stats']), (8, 22), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (0, 0, 255), 1)
        cv2.imwrite(f"{OUT}/viz/{it['game']}_{os.path.splitext(rec['file'])[0]}.jpg", v, [cv2.IMWRITE_JPEG_QUALITY, 80])
    if why:
        rec['skip'] = why; manifest.append(rec); continue
    split = 'test' if it['game'] == HOLDOUT else 'train'
    x0, y0, x1, y1 = res['crop']; crop = img[y0:y1, x0:x1]
    name = f"{it['game']}_{os.path.splitext(rec['file'])[0]}"
    cv2.imwrite(f'{OUT}/images/{split}/{name}.jpg', cv2.cvtColor(crop, cv2.COLOR_RGB2BGR), [cv2.IMWRITE_JPEG_QUALITY, 92])
    W, H = x1 - x0, y1 - y0
    with open(f'{OUT}/labels/{split}/{name}.txt', 'w') as fh:
        for c, x, y, bw_, bh_ in res['boxes']:
            xa, xb = max(0, x - bw_ / 2 - x0), min(W, x + bw_ / 2 - x0); ya, yb = max(0, y - bh_ / 2 - y0), min(H, y + bh_ / 2 - y0)
            if xb - xa < 2 or yb - ya < 2: continue
            fh.write(f'{c} {(xa + xb) / 2 / W:.6f} {(ya + yb) / 2 / H:.6f} {(xb - xa) / W:.6f} {(yb - ya) / H:.6f}\n')
    rec.update(split=split, name=name); manifest.append(rec)
    if n % 25 == 0: print(n, len(items), rec, flush=True)
json.dump(manifest, open(f'{OUT}/manifest.json', 'w'), indent=0)
with open(f'{OUT}/data.yaml', 'w') as fh:
    fh.write(f"path: {os.path.abspath(OUT)}\ntrain: images/train\nval: images/test\nnc: 12\nnames: ['black-bishop', 'black-king', 'black-knight', 'black-pawn', 'black-queen', 'black-rook', 'white-bishop', 'white-king', 'white-knight', 'white-pawn', 'white-queen', 'white-rook']\n")
print('DONE', len(items))
