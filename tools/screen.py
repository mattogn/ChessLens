import sys, json
import numpy as np, cv2, onnxruntime as ort
M = 'ios/ChessLens/Models/'
Q = ort.InferenceSession(M + 'screen_quad.onnx', providers=['CPUExecutionProvider'])
B = ort.InferenceSession(M + 'screen_position.onnx', providers=['CPUExecutionProvider'])
SYM = 'PNBRQKpnbrqk'

def norm(img, size, center):
    t = cv2.resize(img, (size, size), interpolation=cv2.INTER_CUBIC).astype(np.float32) / 255
    lo, hi = t.min(), t.max()
    t = (t - lo) / max(hi - lo, 1e-6)
    if center: t = t - t.mean()
    return t.transpose(2, 0, 1)[None]

def corners(img):
    m = Q.run(None, {'image': norm(img, 512, False)})[0][0, 0] > 0
    n, lab, stats, _ = cv2.connectedComponentsWithStats(m.astype(np.uint8))
    if n < 2: return None
    k = 1 + int(np.argmax(stats[1:, 4]))
    if stats[k, 4] < 512 * 512 * 0.04: return None
    ys, xs = np.nonzero(lab == k)
    s, d = xs + ys, ys - xs
    c = np.array([[xs[s.argmin()], ys[s.argmin()]], [xs[d.argmin()], ys[d.argmin()]], [xs[s.argmax()], ys[s.argmax()]], [xs[d.argmax()], ys[d.argmax()]]], np.float32) + 0.5
    c[:, 0] *= img.shape[1] / 512; c[:, 1] *= img.shape[0] / 512
    return c

def recognize(img, black_bottom=False):
    c = corners(img)
    if c is None: return {'error': 'no board'}
    w = (np.linalg.norm(c[1] - c[0]) + np.linalg.norm(c[2] - c[3])) / 2; h = (np.linalg.norm(c[3] - c[0]) + np.linalg.norm(c[2] - c[1])) / 2
    if w < 0.7 * img.shape[1] or h < 0.7 * img.shape[0]:
        x0, y0 = c.min(0); x1, y1 = c.max(0); dx, dy = (x1 - x0) * 0.1, (y1 - y0) * 0.1
        x0, y0 = int(max(0, x0 - dx)), int(max(0, y0 - dy)); crop = img[y0:int(min(img.shape[0], y1 + dy)), x0:int(min(img.shape[1], x1 + dx))]
        c2 = corners(crop)
        if c2 is not None: c = c2 + np.array([x0, y0], np.float32)
    T = cv2.getPerspectiveTransform(c, np.float32([[0, 0], [256, 0], [256, 256], [0, 256]]))
    board = cv2.warpPerspective(img, T, (256, 256), flags=cv2.INTER_CUBIC)
    sc = B.run(None, {'image': norm(board, 256, True)})[0][0]
    lab = sc.argmax(1)
    sy = [SYM[i] if i < 12 else None for i in lab]
    if black_bottom: sy = sy[::-1]
    rows = []
    for r in range(8):
        row, e = '', 0
        for p in sy[r * 8:r * 8 + 8]:
            if p is None: e += 1
            else: row += (str(e) if e else '') + p; e = 0
        rows.append(row + (str(e) if e else ''))
    return {'fen': '/'.join(rows)}

if __name__ == '__main__':
    for p in sys.argv[1:]:
        img = cv2.cvtColor(cv2.imread(p), cv2.COLOR_BGR2RGB)
        print(p.split('/')[-1], recognize(img, 'black' in p))
