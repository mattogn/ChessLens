import SwiftUI
import AppKit

/// Every game from the phone: list on the left, the game on the right (board, moves, ← → to step through).
struct GamesView: View {
    @ObservedObject var library: Library
    @Binding var selection: UUID?
    @State private var search = ""

    private var shown: [GameRecord] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return library.games }
        return library.games.filter {
            [$0.whiteName, $0.blackName, $0.event, $0.site, $0.resultText].joined(separator: " ").lowercased().contains(query)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(shown) { game in
                    GameRow(game: game).tag(game.id)
                        .contextMenu {
                            Button("Copy PGN") { copy(game.pgn) }
                            Button("Show PGN in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.pgnURL(game)]) }
                            Divider()
                            Button("Delete from this Mac", role: .destructive) { library.delete(game) }
                        }
                }
            }
            .listStyle(.inset)
            .frame(width: 330)
            .overlay {
                if library.games.isEmpty {
                    ContentUnavailableView("No games yet", systemImage: "list.number",
                                           description: Text("Games recorded on the iPhone appear here by themselves, and as PGN files in Documents › ChessLens."))
                }
            }
            Divider()
            if let game = library.game(selection) {
                GameDetail(game: game, library: library).id(game.id)
            } else {
                ContentUnavailableView("Choose a game", systemImage: "checkerboard.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Players, event…")
        .toolbar {
            ToolbarItemGroup {
                Button { NSWorkspace.shared.open(library.pgnFolder) } label: { Label("Games folder", systemImage: "folder") }
                    .help("Open Documents › ChessLens › Games")
                Button { NSWorkspace.shared.activateFileViewerSelecting([library.allGamesURL]) } label: { Label("All games PGN", systemImage: "doc.text") }
                    .help("All games in one PGN file")
            }
        }
        .onAppear { if selection == nil { selection = library.games.first?.id } }
    }
}

private struct GameRow: View {
    let game: GameRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(game.title).font(.headline).lineLimit(1)
                Spacer()
                Text(game.resultText).font(.callout.monospacedDigit()).foregroundStyle(game.result == "*" ? Theme.muted : Theme.ink)
            }
            Text([game.date.formatted(date: .abbreviated, time: .shortened), game.event, game.movesText].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

private struct GameDetail: View {
    let game: GameRecord
    @ObservedObject var library: Library
    @State private var ply = Int.max            // positions index; Int.max = follow the end
    @State private var confirmDelete = false

    var body: some View {
        let line = game.line
        let last = line.positions.count - 1
        let current = min(ply, last)
        HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 14) {
                header
                BoardView(squares: line.positions[current].squares, blackBottom: game.mySide == "b",
                          highlight: current > 0 ? Squares.move(line.uci[current - 1]) : [])
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 6) {
                    step("backward.end.fill", to: 0, key: .upArrow)
                    step("chevron.left", to: max(0, current - 1), key: .leftArrow)
                    Text(current == 0 ? "Start" : line.label(current - 1) + " " + line.san[current - 1])
                        .font(.callout.monospacedDigit()).frame(width: 110)
                    step("chevron.right", to: min(last, current + 1), key: .rightArrow)
                    step("forward.end.fill", to: Int.max, key: .downArrow)
                }
            }
            .layoutPriority(1)
            VStack(spacing: 14) {
                Card(padding: 0) {
                    Eyebrow(text: "Moves").padding(.horizontal, 14).padding(.top, 14)
                    NotationView(san: line.san, whiteFirst: line.start.whiteToMove, selected: current > 0 ? current - 1 : -1) { ply = $0 + 1 }
                        .frame(maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
                if game.review != nil { ReviewSummary(game: game) }
            }
            .frame(width: 290)
        }
        .padding(20)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { copy(game.pgn) } label: { Label("Copy PGN", systemImage: "doc.on.doc") }.help("Copy the PGN")
                Button { if let url = game.lichessURL { NSWorkspace.shared.open(url) } } label: { Label("Lichess", systemImage: "arrow.up.right.square") }
                    .help("Open on Lichess's analysis board")
                Button { NSWorkspace.shared.activateFileViewerSelecting([library.pgnURL(game)]) } label: { Label("Show in Finder", systemImage: "folder") }
                    .help("Show the PGN file")
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }.help("Delete from this Mac")
            }
        }
        .confirmationDialog("Delete this game from the Mac?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { library.delete(game) }
        } message: { Text("It stays on the iPhone. The PGN file goes to the Bin.") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(game.title).font(Theme.display(28, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                Text(game.resultText).font(Theme.display(26)).foregroundStyle(Theme.ink2)
            }
            Text([game.date.formatted(date: .long, time: .shortened), game.event, game.site, game.timeControl].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.callout).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ symbol: String, to target: Int, key: KeyEquivalent) -> some View {
        Button { ply = target } label: { Image(systemName: symbol).frame(width: 28, height: 20) }
            .keyboardShortcut(key, modifiers: [])
    }
}

private struct ReviewSummary: View {
    let game: GameRecord
    var body: some View {
        let summary = game.summary()
        Card {
            Eyebrow(text: "Review")
            ForEach([("White", summary.white), ("Black", summary.black)], id: \.0) { side, counts in
                HStack {
                    Text(side).frame(width: 50, alignment: .leading).foregroundStyle(Theme.ink2)
                    ForEach([("Inaccuracy", Theme.amber), ("Mistake", Color.orange), ("Blunder", Theme.bad)], id: \.0) { grade, color in
                        HStack(spacing: 3) {
                            Circle().fill(color).frame(width: 7, height: 7)
                            Text("\(counts[grade] ?? 0)").font(.callout.monospacedDigit())
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Text("Inaccuracies · mistakes · blunders").font(.caption).foregroundStyle(Theme.muted)
        }
    }
}

func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
