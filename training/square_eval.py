"""Per-square accuracy of the full recognition pipeline (tools/otb.py) on the held-out game, for a given piece model.
Usage (project root): .venv/bin/python research/train-det/square_eval.py <pieces.onnx>"""
import sys, os, json, glob
import numpy as np, cv2, onnxruntime as ort
def _find_root():
    d = os.path.dirname(os.path.abspath(__file__))
    while d != os.path.dirname(d) and not os.path.isdir(os.path.join(d, 'ios', 'ChessLens')): d = os.path.dirname(d)
    return d
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.environ.get('CHESSLENS_ROOT') or _find_root(); os.chdir(ROOT); sys.path.insert(0, 'tools')
import otb
otb.P = ort.InferenceSession(sys.argv[1], providers=['CPUExecutionProvider'])
m = json.load(open(os.path.join(HERE, os.environ.get('OUT', 'data'), 'manifest.json')))
steady = {r['file'] for r in m if r['game'] == '1808' and not r.get('skip', '').startswith(('move/hand', 'board not', 'grid', 'error'))}
def expand(fen):
    out = []
    for row in fen.split()[0].split('/'):
        for ch in row: out += [None] * int(ch) if ch.isdigit() else [ch]
    return out
tot = right = occ = occ_right = full = n = 0
TEST_GAME = os.environ.get('TEST_GAME', 'research/live-data/20261024-1808')   # folder of Live frames (.jpg + .txt log)
for txt in sorted(glob.glob(TEST_GAME + '/*.txt')):
    jpg = txt[:-4] + '.jpg'
    if os.path.basename(jpg) not in steady: continue
    truth = expand(open(txt).read().split('|')[0])
    img = cv2.cvtColor(cv2.imread(jpg), cv2.COLOR_BGR2RGB)
    best = None
    for wb in (True, False):
        try: r = otb.recognize(img, white_bottom=wb)
        except Exception: r = {}
        got = expand(r['fen']) if 'fen' in r else [None] * 64
        ok = sum(a == b for a, b in zip(got, truth))
        if best is None or ok > best[0]: best = (ok, got)
    ok, got = best
    n += 1; tot += 64; right += ok; full += ok == 64
    occ += sum(t is not None for t in truth); occ_right += sum(t is not None and g == t for g, t in zip(got, truth))
print(f'{os.path.basename(sys.argv[1])}: frames {n}  squares {right / tot:.4f}  pieces {occ_right / occ:.4f}  perfect boards {full}/{n}')
