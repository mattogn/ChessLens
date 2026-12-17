import SwiftUI
import AppKit

/// The big screen while you play: camera, board and moves side by side, remote buttons for the phone.
struct LiveView: View {
    @ObservedObject var server: LinkServer
    @ObservedObject var library: Library
    let openGame: (UUID) -> Void

    var body: some View {
        if let state = server.state {
            live(state)
        } else {
            WaitingView(server: server)
        }
    }

    private func live(_ state: LiveState) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 16) {
                CameraCard(feed: server.camera, state: state)
                StatusCard(state: state)
                Spacer(minLength: 0)
            }
            .frame(minWidth: 280, idealWidth: 360, maxWidth: 440)

            BoardView(squares: squares(state.boardFEN), blackBottom: state.mySide == "b", highlight: Squares.move(state.lastMove))
                .overlay {
                    if state.boardFEN == nil {
                        Text("The position shows up here once the board is read")
                            .font(.callout).foregroundStyle(Theme.heroInk)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Theme.boardFrame.opacity(0.92), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .layoutPriority(1)

            VStack(spacing: 16) {
                Card(padding: 0) {
                    HStack {
                        Eyebrow(text: state.recording ? "This game" : "Last position")
                        Spacer()
                        Text(state.moves.isEmpty ? "" : "\((state.moves.count + 1) / 2) moves").font(.caption).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 14).padding(.top, 14)
                    NotationView(san: state.moves, whiteFirst: true)
                        .frame(maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
                Actions(server: server, state: state, game: library.game(state.gameID), openGame: openGame)
            }
            .frame(width: 290)
        }
        .padding(20)
    }

    private func squares(_ fen: String?) -> [Character?] {
        guard let fen, let board = try? BoardPosition(boardFEN: fen) else { return Array(repeating: nil, count: 64) }
        return board.squares
    }
}

private struct CameraCard: View {
    @ObservedObject var feed: CameraFeed
    let state: LiveState

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image = feed.image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .overlay { BoardOutline(outline: feed.outline) }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            if context.date.timeIntervalSince(feed.lastFrame) > 2.5 {
                                RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.45))
                                    .overlay(Text("Camera paused").font(.callout).foregroundStyle(.white))
                            }
                        }
                    }
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface2)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: state.source == "phone" ? "iphone.rear.camera" : "eyeglasses").font(.system(size: 30, weight: .light))
                            Text(state.cameraOn ? "Waiting for the picture…" : "Camera off — start it on the phone").font(.callout)
                        }.foregroundStyle(Theme.muted)
                    }
            }
            HStack(spacing: 6) {
                Circle().fill(state.cameraOn ? Color.green : Theme.muted).frame(width: 7, height: 7)
                Text(state.source == "phone" ? "iPhone camera" : "Meta glasses").font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(10)
        }
    }
}

/// The board the phone found in the picture: outline and grid (corners in a8, h8, h1, a1 order of the image).
private struct BoardOutline: View {
    let outline: [CGPoint]
    var body: some View {
        GeometryReader { geometry in
            if outline.count == 4 {
                let size = geometry.size
                let p = outline.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                Path { path in
                    func at(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                        let top = CGPoint(x: p[0].x + (p[1].x - p[0].x) * u, y: p[0].y + (p[1].y - p[0].y) * u)
                        let bottom = CGPoint(x: p[3].x + (p[2].x - p[3].x) * u, y: p[3].y + (p[2].y - p[3].y) * u)
                        return CGPoint(x: top.x + (bottom.x - top.x) * v, y: top.y + (bottom.y - top.y) * v)
                    }
                    for k in 1..<8 {
                        let t = CGFloat(k) / 8
                        path.move(to: at(t, 0)); path.addLine(to: at(t, 1))
                        path.move(to: at(0, t)); path.addLine(to: at(1, t))
                    }
                }
                .stroke(Color.white.opacity(0.4), lineWidth: 0.8)
                Path { path in path.addLines(p); path.closeSubpath() }
                    .stroke(Color(red: 0.62, green: 0.86, blue: 0.70), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                    .shadow(color: Color(red: 0.4, green: 0.9, blue: 0.6).opacity(0.6), radius: 4)
            }
        }
    }
}

private struct StatusCard: View {
    let state: LiveState
    var body: some View {
        Card {
            HStack(spacing: 7) {
                if state.recording {
                    Circle().fill(Theme.bad).frame(width: 8, height: 8)
                    Eyebrow(text: "Recording", color: Theme.bad)
                } else {
                    Eyebrow(text: "Not recording")
                }
                Spacer()
                if state.engine { Text("vs Stockfish " + String(state.engineElo)).font(.caption.weight(.medium)).foregroundStyle(Theme.ink2) }
            }
            Text(state.status.isEmpty ? (state.recording ? "Watching the board…" : "Press Start recording when the board is in view.") : state.status)
                .font(Theme.display(21))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let move = state.engineMove {
                HStack {
                    Image(systemName: "cpu")
                    Text("Stockfish plays ") + Text(move).bold() + Text(" — make it on the board")
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10))
            }
            if let hint = state.hint {
                Text("Training hint: " + hint).font(.callout).foregroundStyle(Theme.amber)
            }
            Text(state.mySide == "b" ? "You play Black" : "You play White").font(.caption).foregroundStyle(Theme.muted)
        }
    }
}

private struct Actions: View {
    @ObservedObject var server: LinkServer
    let state: LiveState
    let game: GameRecord?
    let openGame: (UUID) -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button { server.command(.record) } label: {
                Label(state.recording ? "Stop recording" : "Start recording", systemImage: state.recording ? "stop.fill" : "record.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(state.recording ? Theme.bad : Theme.hero)
            .controlSize(.large)

            HStack(spacing: 8) {
                Button { server.command(.undo) } label: { Label("Take back", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity) }
                    .disabled(!state.recording || state.moves.isEmpty)
                Button { server.command(.pocket) } label: { Label("Pocket screen", systemImage: "moon.fill").frame(maxWidth: .infinity) }
            }
            .controlSize(.regular)

            if let game {
                HStack(spacing: 8) {
                    Button { copy(game.pgn) } label: { Label("Copy PGN", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                    Button { if let url = game.lichessURL { NSWorkspace.shared.open(url) } } label: {
                        Label("Lichess", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity)
                    }
                }
                Button("Open in Games") { openGame(game.id) }.buttonStyle(.link).font(.callout)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct WaitingView: View {
    @ObservedObject var server: LinkServer
    var body: some View {
        VStack(spacing: 18) {
            Logo(size: 84).shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            Text("Waiting for your iPhone").font(Theme.display(34, weight: .medium)).foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 10) {
                step(1, "Open ChessLens on your iPhone, on the same Wi-Fi as this Mac.")
                step(2, "The first time, tap Connect when it asks about “\(server.macName)”.")
                step(3, "Put on the glasses. The board, the camera and every move show up here.")
            }
            .padding(20)
            .frame(maxWidth: 520, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
            if let problem = server.problem {
                Text(problem).font(.callout).foregroundStyle(Theme.bad)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(server.listening ? "Visible on your network as “\(server.macName)”" : "Starting…").font(.callout).foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)").font(.callout.weight(.semibold)).foregroundStyle(Theme.heroInk)
                .frame(width: 22, height: 22).background(Theme.hero, in: Circle())
            Text(text).font(.body).foregroundStyle(Theme.ink2)
        }
    }
}
