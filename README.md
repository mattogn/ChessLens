# ChessLens

**Turn any chess board into a smart board.** ChessLens watches a real game through Meta smart glasses or an iPhone camera, follows every move, says it out loud and writes the notation for you. When the game is over you have a clean PGN, ready for Lichess.

Everything runs on the iPhone: board recognition, move tracking and Stockfish. No account, no server, no API keys.

![ChessLens for Mac following a game recorded through Meta glasses](docs/images/mac-live.png)

> Demo video: coming with the first release.

## What it does

- **Hands-free game recording.** Wear the glasses (or put the phone on a stand) and play. ChessLens reads the board, checks every move against the rules of chess and announces it, so you can keep your eyes on the game.
- **Automatic notation.** Moves are written in SAN as they happen. Edit any move afterwards, fill in the game header, and export as PGN, copy to Lichess, or print a PDF scoresheet.
- **Game library and review.** Every game is saved on the phone. Stockfish reviews it with an evaluation graph and marks mistakes and blunders.
- **Play Stockfish on your real board.** Choose a strength and an opening; Stockfish's moves are spoken and you play them for it on the board. Pause, take back, continue later.
- **Learn.** Opening trainer with spaced repetition (built on the Lichess opening names), 17,000 Lichess puzzles grouped by theme, and puzzles made from your own mistakes.
- **ChessLens for Mac.** An optional big-screen companion: the iPhone keeps doing the seeing and streams the live board, notation and games to the Mac over your local Wi-Fi.
- **Natural voices.** Move announcements are pre-recorded with Kokoro-82M, so they sound human and play instantly.

<img src="docs/images/learn.png" alt="The Learn tab: openings, puzzles and your mistakes" width="320">

## How it works

```mermaid
flowchart LR
    A[Camera frame<br/>glasses or iPhone] --> B[Board finder<br/>grid corners]
    B --> C[Piece detector<br/>every square]
    C --> D[Move tracker<br/>legal moves only]
    D --> E[Notation<br/>SAN + PGN]
    D --> F[Voice<br/>move announced]
    D --> G[Stockfish 17<br/>review / opponent]
```

1. **Board finder.** ChessCam's grid model finds the 49 inner corners of the board, so the board can be seen from any angle.
2. **Piece detector.** A LeYOLO detector (from ChessCam, fine-tuned on boards recorded with ChessLens) reads the pieces on the squares.
3. **Move tracker.** A single frame is never trusted on its own. The tracker only accepts positions that a legal move (or a short legal sequence, such as a quick capture and recapture) can explain, waits for the board to settle, and undoes a move if the board later shows it was misread. This is what turns a noisy detector into a reliable game record.
4. **Notation and engine.** Moves become SAN and PGN; Stockfish 17 (NNUE) runs on the phone through ChessKitEngine.

The glasses' camera comes through Meta's official Wearables Device Access Toolkit; the glasses' firmware is untouched.

## Accuracy, honestly

On a held-out recorded game, the fine-tuned detector reads **75% of squares** and **53% of pieces** correctly from a single frame (up from 72% and 45% with the original model). That is why the move tracker exists: it combines many frames with the rules of chess, so most moves are picked up on their own and the rest are fixed with a tap in the move list. Lighting, a side-on view and hands over the board make it worse. A proper benchmark on more players' boards is planned; contributions are welcome.

## Getting started

Requirements: a Mac with Xcode 26, an iPhone (iOS 26), optionally Ray-Ban Meta glasses.

```bash
git clone https://github.com/mattogn/ChessLens.git
cd ChessLens
scripts/fetch-models.sh        # downloads the models (about 220 MB) and checks their hashes
open ios/ChessLens.xcodeproj
```

In Xcode, pick your team and a bundle id under *Signing & Capabilities*, then build the **Release** configuration to your iPhone (Stockfish is too slow in Debug). The first launch walks you through the fair-play terms, the camera and a quick board check.

**Meta glasses:** turn on Developer Mode in the Meta AI app, then choose *Meta glasses* in the setup tour. Building with Meta's toolkit means accepting the Meta Wearables Developer Terms.

**Mac companion:** `mac/build.sh --open`, allow local network access, and tap *Connect* on the iPhone once. See [mac/README.md](mac/README.md).

## Repository layout

| Folder | What's inside |
|---|---|
| `ios/` | The iPhone app (SwiftUI): recognition, tracker, notation, Stockfish, Learn |
| `mac/` | ChessLens for Mac (SwiftPM), shares the chess code with the iPhone app |
| `tools/` | Python reference pipelines used to validate the Swift port, voice and puzzle builders |
| `training/` | Auto-labelling, fine-tuning and evaluation of the piece detector |
| `scripts/` | Model download |

## Fair play

ChessLens is for recording, reviewing and learning. Never use it for help during a game against another person unless they know and agree, and follow the rules of your club or tournament. Best-move hints only exist in an opt-in training mode. See [TERMS.md](TERMS.md).

## Privacy

Nothing leaves your phone. If you switch on *Help improve ChessLens*, a few photos per game are kept, cropped to the board, to train recognition. Details in [PRIVACY.md](PRIVACY.md).

## Contributing

Bug reports, board photos that fail, and pull requests are all welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits and licence

ChessLens stands on great open work: [ChessCam](https://github.com/Pbatch/CameraChessWeb), [LeYOLO](https://github.com/LilianHollard/LeYOLO), [Chess_diagram_to_FEN](https://github.com/tsoj/Chess_diagram_to_FEN), [Stockfish](https://github.com/official-stockfish/Stockfish), [ChessKitEngine](https://github.com/chesskit-app/chesskit-engine), [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) and the [Lichess](https://lichess.org) open databases. Full list in [THIRD_PARTY.md](THIRD_PARTY.md).

Licensed under the **GNU AGPL-3.0** ([LICENSE](LICENSE)), because it builds on AGPL models and GPL Stockfish.
