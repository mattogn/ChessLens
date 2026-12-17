# Training the piece detector

How the bundled `chesscam_pieces.onnx` was made: ChessCam's LeYOLO piece detector, fine-tuned on photos of a real game and set. The photos are private and not in this repository; the scripts show the method.

1. `autolabel.py` turns saved Live frames (each with the position the game tracker knew at that moment) and Teach photos (known positions) into YOLO labels. It keeps the detector's own boxes, renames them to the true piece, adds boxes for missed pieces from the board grid, and drops frames where the tracked position and the photo disagree, a hand is in view, or a move is in progress.
2. `train.py` fine-tunes with LeYOLO (https://github.com/LilianHollard/LeYOLO, AGPL-3.0): `train.py baseline`, `train.py train`, `train.py export`. Train on CPU; MPS fails in this Ultralytics version.
3. `square_eval.py` measures the whole recognition pipeline (`tools/otb.py`) per square on a held-out game.

Result on the held-out game: squares read correctly 72.0% → 75.1%, pieces 44.8% → 53.4%. Games are still followed far more reliably than single frames suggest, because the tracker only accepts legal moves and remembers squares it cannot see.
