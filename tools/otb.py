# Reference pipeline for on-device OTB recognition (ported to Swift afterwards).
import sys, json, itertools
import numpy as np, cv2, onnxruntime as ort
M = 'ios/ChessLens/Models/'
P = ort.InferenceSession(M + 'chesscam_pieces.onnx', providers=['CPUExecutionProvider'])
X = ort.InferenceSession(M + 'chesscam_xcorners.onnx', providers=['CPUExecutionProvider'])
CLS = 'bknpqrBKNPQR'
W, H = 480, 288

def run(sess, img, box=None):
    x0, y0 = 0, 0
    if box is not None:
        x0, y0, x1, y1 = [int(v) for v in box]
        x0, y0 = max(0, x0), max(0, y0)
        img = img[y0:min(img.shape[0], y1), x0:min(img.shape[1], x1)]
    h, w = img.shape[:2]
    s = min(W / w, H / h); nw, nh = int(w * s), int(h * s); px, py = (W - nw) // 2, (H - nh) // 2
    pad = np.full((H, W, 3), 114, np.uint8); pad[py:py + nh, px:px + nw] = cv2.resize(img, (nw, nh), interpolation=cv2.INTER_AREA)
    blob = (pad.astype(np.float32) / 255).transpose(2, 0, 1)[None]
    out = sess.run(None, {'images': blob})[0][0].astype(np.float32)
    out[0] = (out[0] - px) / s + x0; out[1] = (out[1] - py) / s + y0; out[2] /= s; out[3] /= s
    return out

def xpoints(img, box=None, thr=0.3):
    o = run(X, img, box)
    keep = o[4] >= thr
    pts, conf = o[:2, keep].T, o[4, keep]
    order = np.argsort(-conf); sel = []
    r = 0.006 * max(img.shape[:2]) if box is None else 0.006 * max(box[2] - box[0], box[3] - box[1])
    for i in order:
        if all(np.hypot(*(pts[i] - pts[j])) > r for j in sel): sel.append(i)
    return pts[sel]

def homog(src, dst):
    A = []
    for (x, y), (u, v) in zip(src, dst):
        A.append([x, y, 1, 0, 0, 0, -u * x, -u * y]); A.append([0, 0, 0, x, y, 1, -v * x, -v * y])
    A = np.array(A, np.float64); b = np.array(dst, np.float64).reshape(-1)
    h = np.linalg.lstsq(A, b, rcond=None)[0]
    return np.append(h, 1).reshape(3, 3)

def apply(Hm, pts):
    p = np.c_[pts, np.ones(len(pts))] @ Hm.T
    return p[:, :2] / p[:, 2:3]

def fit_grid(pts):
    n = len(pts)
    if n < 12: return None
    d = np.hypot(*(pts[:, None] - pts[None]).transpose(2, 0, 1)); np.fill_diagonal(d, 1e9)
    best = None
    for i in range(n):
        nb = np.argsort(d[i])[:4]
        for a, b in itertools.combinations(nb, 2):
            p, pa, pb = pts[i], pts[a], pts[b]
            cross = (pa - p)[0] * (pb - p)[1] - (pa - p)[1] * (pb - p)[0]
            if abs(cross) < 0.3 * d[i, a] * d[i, b]: continue
            c = pa + pb - p
            k = np.argmin(np.hypot(*(pts - c).T))
            if np.hypot(*(pts[k] - c)) > 0.35 * min(d[i, a], d[i, b]): continue
            try: Hm = homog([p, pa, pts[k], pb], [(0, 0), (1, 0), (1, 1), (0, 1)])
            except Exception: continue
            g = apply(Hm, pts)
            err = np.abs(g - np.round(g)).max(1)
            inl = (err < 0.2).sum()
            if best is None or inl > best[0]: best = (inl, Hm)
    if best is None or best[0] < 12: return None
    Hm = best[1]
    for _ in range(3):
        g = apply(Hm, pts); r = np.round(g); inl = np.abs(g - r).max(1) < 0.25
        Hm = homog(pts[inl], r[inl])
    g = apply(Hm, pts); r = np.round(g); inl = np.abs(g - r).max(1) < 0.25
    return Hm, r[inl].astype(int)

def window(vals, anchors_axis):
    lo, hi = vals.min(), vals.max()
    best = None
    for o in range(hi - 6, lo + 1) if hi - lo <= 6 else range(lo, hi - 5):
        inside = ((vals >= o) & (vals <= o + 6)).sum()
        pcs = ((anchors_axis > o - 1) & (anchors_axis < o + 7)).sum() if len(anchors_axis) else 0
        key = (inside, pcs, -abs((o + 3) - (lo + hi) / 2))
        if best is None or key > best[0]: best = (key, o)
    return best[1]

def recognize(img, white_bottom=True, debug=None):
    h, w = img.shape[:2]
    full = run(P, img)
    pts = xpoints(img)
    g = fit_grid(pts)
    if g is None:
        good = full[:, full[4:].max(0) > 0.3]
        if good.shape[1] >= 2:
            x0, y0, x1, y1 = good[0].min(), good[1].min(), good[0].max(), good[1].max(); m = 0.5 * max(x1 - x0, y1 - y0)
            box = (x0 - m, y0 - m, x1 + m, y1 + m); pts = xpoints(img, box); g = fit_grid(pts)
    if g is None: return {'error': 'board not found', 'xcorners': len(pts)}
    Hm, ints = g
    # refine on a crop around the found board
    Hi = np.linalg.inv(Hm)
    uo = window(ints[:, 0], np.array([])); vo = window(ints[:, 1], np.array([]))
    corners = apply(Hi, np.array([[uo - 1, vo - 1], [uo + 7, vo - 1], [uo + 7, vo + 7], [uo - 1, vo + 7]], float))
    bw, bh = np.ptp(corners[:, 0]), np.ptp(corners[:, 1])
    box = (corners[:, 0].min() - 0.15 * bw, corners[:, 1].min() - 0.3 * bh, corners[:, 0].max() + 0.15 * bw, corners[:, 1].max() + 0.225 * bh)
    pts2 = xpoints(img, box); g2 = fit_grid(pts2)
    if g2 is not None and len(g2[1]) >= len(ints): Hm, ints = g2
    det = run(P, img, box)
    keep = det[4:].max(0) > 0.1; det = det[:, keep]
    anchors = np.c_[det[0], det[1] + det[3] / 2 - det[2] / 3]
    ga = apply(Hm, anchors) if len(anchors) else np.zeros((0, 2))
    uo = window(ints[:, 0], ga[:, 0]); vo = window(ints[:, 1], ga[:, 1])
    Hi = np.linalg.inv(Hm)
    # which grid direction points toward the camera (largest image y)
    c = np.array([uo + 3, vo + 3], float)
    dirs = {'+u': (1, 0), '-u': (-1, 0), '+v': (0, 1), '-v': (0, -1)}
    yy = {k: apply(Hi, np.array([c + 4 * np.array(v)]))[0, 1] for k, v in dirs.items()}
    near = max(yy, key=yy.get); nvec = np.array(dirs[near])
    tvec = np.array([nvec[1], nvec[0]]) if near in ('+u', '-u') else np.array([nvec[1], nvec[0]])
    tvec = np.array([-nvec[1], nvec[0]])
    p0 = apply(Hi, np.array([c + 4 * nvec - 3 * tvec]))[0]; p1 = apply(Hi, np.array([c + 4 * nvec + 3 * tvec]))[0]
    if p1[0] < p0[0]: tvec = -tvec
    scores = np.zeros((64, 12), np.float32)
    for k in range(det.shape[1]):
        gu, gv = ga[k]
        i, j = int(np.floor(gu - (uo - 1))), int(np.floor(gv - (vo - 1)))
        if not (0 <= i < 8 and 0 <= j < 8): continue
        rel = np.array([i - 3.5, j - 3.5])
        dnear = 3.5 - rel @ nvec; lat = rel @ tvec + 3.5
        dist, lat = int(round(dnear - 0.5 + 0.5)), int(round(lat))
        dist = int(np.floor(3.5 - rel @ nvec + 0.5)); lat = int(np.floor(rel @ tvec + 3.5 + 0.5))
        dist = min(7, max(0, dist)); lat = min(7, max(0, lat))
        rank, file = (dist, lat) if white_bottom else (7 - dist, 7 - lat)
        sq = rank * 8 + file
        scores[sq] = np.maximum(scores[sq], det[4:, k])
    board = [None] * 64
    for sq in range(64):
        if scores[sq].max() >= 0.3: board[sq] = CLS[int(scores[sq].argmax())]
    for king in 'Kk':
        ci = CLS.index(king)
        ks = [s for s in range(64) if board[s] == king]
        if len(ks) > 1:
            best = max(ks, key=lambda s: scores[s, ci])
            for s in ks:
                if s != best:
                    alt = scores[s].copy(); alt[ci] = 0; board[s] = CLS[int(alt.argmax())]
        if not ks:
            s = int(scores[:, ci].argmax())
            if scores[s, ci] > 0.02: board[s] = king
    rows = []
    for r in range(7, -1, -1):
        row, e = '', 0
        for f in range(8):
            p = board[r * 8 + f]
            if p is None: e += 1
            else: row += (str(e) if e else '') + p; e = 0
        rows.append(row + (str(e) if e else ''))
    fen = '/'.join(rows)
    if debug:
        vis = img.copy()
        for q in apply(Hi, np.array([[uo - 1 + a, vo - 1 + b] for a in range(9) for b in range(9)], float)): cv2.circle(vis, tuple(int(t) for t in q), 4, (0, 255, 0), -1)
        for q in pts: cv2.circle(vis, tuple(int(t) for t in q), 3, (255, 0, 0), -1)
        cv2.imwrite(debug, cv2.cvtColor(vis, cv2.COLOR_RGB2BGR))
    return {'fen': fen, 'xcorners': len(pts), 'inliers': len(ints), 'near': near}

if __name__ == '__main__':
    for path in sys.argv[1:]:
        img = cv2.cvtColor(cv2.imread(path), cv2.COLOR_BGR2RGB)
        print(path.split('/')[-1], json.dumps(recognize(img, debug='/tmp/otb_debug.jpg')))
