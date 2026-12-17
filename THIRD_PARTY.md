# Third-party components

ChessLens itself is released under the **GNU Affero General Public License v3.0** (see `LICENSE`).
It is AGPL because it bundles ChessCam's AGPL-3.0 models (and a model fine-tuned from one of them), and links Stockfish (GPL-3.0). GPL-3.0 code may be combined with AGPL-3.0 code (GPL-3.0 section 13).

| Component | Used for | Licence | Source |
|---|---|---|---|
| Stockfish 17 | Chess engine | GPL-3.0 | https://github.com/official-stockfish/Stockfish |
| Stockfish NNUE networks (`nn-1111cefa1111.nnue`, `nn-37f18f62d772.nnue`) | Engine evaluation | CC0-1.0 | https://tests.stockfishchess.org/nns |
| ChessKitEngine | Runs Stockfish inside the app | MIT | https://github.com/chesskit-app/chesskit-engine |
| ChessCam grid detector (`chesscam_xcorners.onnx`) | Finds the board on real boards | AGPL-3.0 | https://github.com/Pbatch/CameraChessWeb |
| ChessCam piece detector, fine-tuned (`chesscam_pieces.onnx`) | Reads pieces on real boards | AGPL-3.0 (derivative of ChessCam's LeYOLO model, fine-tuned with LeYOLO) | https://github.com/Pbatch/CameraChessWeb, https://github.com/LilianHollard/LeYOLO |
| Chess_diagram_to_FEN models (`screen_quad.onnx`, `screen_position.onnx`, converted to ONNX) | Reads boards on screens and diagrams | MIT | https://github.com/tsoj/Chess_diagram_to_FEN |
| ONNX Runtime | Runs the ONNX models | MIT | https://github.com/microsoft/onnxruntime-swift-package-manager |
| Kokoro-82M | Pre-recorded natural voices (`Voices/`) | Apache-2.0 | https://huggingface.co/hexgrad/Kokoro-82M |
| cburnett chess pieces | Board pieces | GPLv2+ (author Colin M.L. Burnett) | https://github.com/lichess-org/lila/blob/master/COPYING.md |
| Lichess chess-openings (`Learn/openings.tsv`) | Opening names and the book lines in Learn | CC0-1.0 | https://github.com/lichess-org/chess-openings |
| Lichess puzzle database, a selection (`Learn/puzzles.tsv`, picked by `tools/learn/make_puzzles.py`) | Puzzles in Learn | CC0-1.0 | https://database.lichess.org/#puzzles |
| Meta Wearables Device Access Toolkit | Connects to Meta glasses (fetched by Swift Package Manager, not included in this repository) | Meta Wearables Developer Terms | https://github.com/facebook/meta-wearables-dat-ios |

## Not included: ChessQueries

The author's personal build also used ChessQueries (Seytre 2026) for single-photo scans of real boards. Its code is PolyForm Noncommercial 1.0.0 and its data CC BY-NC 4.0. Those licences forbid commercial use, which is incompatible with the AGPL, so ChessQueries is **not** part of this repository. The app works without it: scans then use the ChessCam models. If you build ChessLens for yourself and add a Core ML `ChessQueries.mlpackage` to `ios/ChessLens/Models/`, the app uses it for scans; you are then bound by its licence. See https://github.com/JSeytre/chessqueries.

## Meta glasses

Building with the Meta Wearables Device Access Toolkit means accepting the Meta Wearables Developer Terms and Acceptable Use Policy (https://wearables.developer.meta.com/terms). Using the glasses also needs the Meta AI app with Developer Mode on.
