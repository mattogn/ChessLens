"""Pre-renders every phrase ChessLens speaks with Kokoro-82M (Apache-2.0), one clip per phrase, for natural voices on the phone.
Usage: make_clips.py <voice> <out_dir> [speed]"""
import os, sys, json, subprocess, numpy as np, soundfile as sf
from kokoro_onnx import Kokoro

voice, out = sys.argv[1], sys.argv[2]
speed = float(sys.argv[3]) if len(sys.argv) > 3 else 1.0
os.makedirs(out, exist_ok=True)
here = os.path.dirname(os.path.abspath(__file__))
tts = Kokoro(os.path.join(here, 'kokoro-v1.0.onnx'), os.path.join(here, 'voices-v1.0.bin'))
lang = 'en-us' if voice[0] == 'a' else 'en-gb'
PIECES = ['King', 'Queen', 'Rook', 'Bishop', 'Knight', 'Pawn']
FILES = 'ABCDEFGH'
phrases = {}   # key -> spoken text
for s in ['New game.', 'You are White.', 'You are Black.', 'Waiting for White.', 'Best move.', 'Good move.', 'Inaccuracy.',
          'Mistake.', 'Blunder.', 'Check.', 'Checkmate.', 'Stalemate.', 'There are no legal moves.', 'Castle kingside.',
          'Castle queenside.', 'Promote to queen.', 'Promote to rook.', 'Promote to bishop.', 'Promote to knight.',
          'Evaluation: equal.', 'I re-read the board.', 'Nice move.', 'You are a little better now.',
          'I lost track. I think I see the new position. Check it on your phone and tap Continue.',
          'I lost track of the game. Fix the marked squares on your phone, then tap Continue from this board.']:
    phrases[s] = s
phrases['They played'] = 'They played'
phrases['Your best move:'] = 'Your best move:'
for p in PIECES:
    for f in FILES:
        for r in range(1, 9):
            phrases[f'{p} {f} {r}'] = f'{p} {f}{r}'
for verb in ['to', 'takes']:
    for f in FILES:
        for r in range(1, 9):
            phrases[f'{verb} {f} {r}.'] = f'{verb} {f}{r}.'
for sign in ['plus', 'minus']:
    for tenth in range(1, 100):
        x = f'{tenth / 10:.1f}'
        phrases[f'Evaluation: {sign} {x} for you.'] = f'Evaluation: {sign} {x} for you.'
for who in ['You', 'They']:
    for n in range(1, 21):
        phrases[f'{who} have mate in {n}.'] = f'{who} have mate in {n}.'

def trim(a, sr):
    thr = 0.012 * np.abs(a).max()
    idx = np.where(np.abs(a) > thr)[0]
    if len(idx) == 0: return a
    pad = int(0.035 * sr)
    return a[max(0, idx[0] - pad): min(len(a), idx[-1] + pad)]

index = {}
for i, (key, text) in enumerate(phrases.items()):
    name = f'c{i:04d}'
    wav = os.path.join(out, name + '.wav')
    audio, sr = tts.create(text, voice=voice, speed=speed, lang=lang)
    sf.write(wav, trim(np.asarray(audio), sr), sr)
    subprocess.run(['afconvert', '-f', 'm4af', '-d', 'aac', '-b', '64000', wav, os.path.join(out, name + '.m4a')], check=True)
    os.remove(wav)
    index[key] = name
    if i % 100 == 0: print(i, key, flush=True)
json.dump(index, open(os.path.join(out, 'index.json'), 'w'), indent=0)
print('done', len(index))
