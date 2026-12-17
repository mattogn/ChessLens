# Copies a finished clip set into the app with unique file names (Xcode flattens resources) and an index named after the voice.
import json, os, shutil, sys
voice = sys.argv[1]
src = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'voices', voice)
here = os.path.dirname(os.path.abspath(__file__))
root = here
while root != os.path.dirname(root) and not os.path.isdir(os.path.join(root, 'ios', 'ChessLens')): root = os.path.dirname(root)
dst = os.path.join(root, 'ios', 'ChessLens', 'Voices')
os.makedirs(dst, exist_ok=True)
index = json.load(open(os.path.join(src, 'index.json')))
out = {}
for phrase, name in index.items():
    new = f'{voice}_{name}'
    shutil.copy(os.path.join(src, name + '.m4a'), os.path.join(dst, new + '.m4a'))
    out[phrase] = new
json.dump(out, open(os.path.join(dst, voice + '.json'), 'w'))
print(voice, len(out))
