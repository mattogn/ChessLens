# ChessLens for Mac

The big-screen companion of the iPhone app. Meta's glasses toolkit only works on iPhone and Android, so the iPhone keeps doing the seeing and the Mac shows it big.

- **Live**: the camera view with the board outline, a large board with the last move, the moves as they are played, and Stockfish's move when you play against it. Start/stop recording, take back, and a black "pocket screen" for the phone are remote buttons.
- **Games**: every game from the phone; step through with ← →, Copy PGN, open in Lichess, show in Finder. Saved as `~/Documents/ChessLens/Games/*.pgn` plus `~/Documents/ChessLens/All games.pgn`, updated while you play.

## Setup (once)

    mac/build.sh --open

Installs `/Applications/ChessLens.app` and starts it. Click **Allow** when macOS asks about the local network. If you have an Apple Development certificate, the script signs with it; otherwise macOS may forget the local-network permission after each rebuild (turn it back on in System Settings › Privacy & Security › Local Network).

On the iPhone, open ChessLens on the same Wi-Fi and tap **Connect** once. After that it connects by itself whenever both apps are open.

## How it works

- The Mac advertises `_chesslens._tcp` (Bonjour). The iPhone finds it and connects over plain TCP on the local network. Nothing goes to the internet.
- Protocol: `ios/ChessLens/Link/LinkProtocol.swift`, shared by both apps. The phone side is `ios/ChessLens/Link/MacLink.swift`.
- The Mac reuses the iPhone's chess code through symlinks in `Sources/ChessLensMac/Shared`.
- `tools/fakephone.swift` (compiled with the shared files, see its header) pretends to be the phone, so you can test the Mac app without one.
