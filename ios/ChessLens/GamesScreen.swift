import SwiftUI
import Charts

// MARK: - Games (library of recorded games)

struct GamesScreen: View {
    @ObservedObject var library = GameLibrary.shared
    @ObservedObject var model: ChessModel
    @State private var filter = "all"
    @Environment(\.openURL) private var openURL

    private var shown: [GameRecord] { filter == "starred" ? library.games.filter(\.isFavorite) : library.games }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        ScreenHeader(title: "Games", subtitle: subtitle)
                        if !library.games.isEmpty {
                            HStack(spacing: 4) {
                                filterChip("all", "All")
                                filterChip("starred", "Starred")
                            }
                            .padding(4).background(Theme.surface2, in: Capsule())
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
                    .listRowSeparator(.hidden)
                }
                if shown.isEmpty {
                    Section { emptyState.listRowBackground(Color.clear).listRowSeparator(.hidden) }
                } else {
                    Section {
                        ForEach(shown) { game in
                            NavigationLink(value: game.id) { GameRow(game: game, recording: model.recordingID == game.id) }
                                .listRowBackground(Theme.surface)
                                .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                                .swipeActions(edge: .leading, allowsFullSwipe: false) { actions(game) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) { delete(game) } label: { Label("Delete", systemImage: "trash") }
                                }
                                .contextMenu { menu(game) }
                        }
                    } footer: {
                        Text("Swipe left to delete. Swipe right to star or share.").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .bottom) { undoToast }
            .animation(.smooth(duration: 0.3), value: library.lastDeleted?.id)
            .navigationDestination(for: UUID.self) { id in GameDetailScreen(id: id, model: model) }
        }
    }

    /// "Game deleted · Undo", for a few seconds after a delete. No questions asked before.
    @ViewBuilder private var undoToast: some View {
        if let gone = library.lastDeleted {
            HStack(spacing: 12) {
                Image(systemName: "trash").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Game deleted").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(gone.title).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Undo") { withAnimation(.smooth(duration: 0.35)) { library.undoDelete() } }
                    .font(.subheadline.weight(.bold)).tint(Theme.accent)
                    .buttonStyle(.glass)
            }
            .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16).padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(gone.id)
        }
    }

    /// Kept for -uishots (design review renders).
    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(title: "Games", subtitle: subtitle)
            VStack(spacing: 0) {
                ForEach(library.games) { GameRow(game: $0, recording: false).padding(14) }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(.horizontal, 16)
    }

    private var subtitle: String {
        library.games.isEmpty ? "Your recorded games appear here"
            : "\(library.games.count) recorded" + (library.games.contains(where: \.isFavorite) ? " · \(library.games.filter(\.isFavorite).count) starred" : "")
    }

    private func filterChip(_ tag: String, _ title: String) -> some View {
        let selected = filter == tag
        return Button { withAnimation(.smooth(duration: 0.25)) { filter = tag } } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Theme.ink : Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(selected ? Theme.surface : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Theme.line : Color.clear, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func actions(_ game: GameRecord) -> some View {
        Button(role: .destructive) { delete(game) } label: { Label("Delete", systemImage: "trash") }
        Button { library.toggleFavorite(game) } label: {
            Label(game.isFavorite ? "Unstar" : "Star", systemImage: game.isFavorite ? "star.slash" : "star.fill")
        }
        .tint(Theme.amber)
        if let url = game.writePGN() {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }.tint(Theme.accent)
        }
    }

    @ViewBuilder private func menu(_ game: GameRecord) -> some View {
        Button { library.toggleFavorite(game) } label: {
            Label(game.isFavorite ? "Unstar" : "Star", systemImage: game.isFavorite ? "star.slash" : "star")
        }
        if let url = game.writePGN() { ShareLink(item: url) { Label("Share PGN", systemImage: "square.and.arrow.up") } }
        Button { UIPasteboard.general.string = game.pgn } label: { Label("Copy PGN", systemImage: "doc.on.doc") }
        Button { if let url = game.lichessURL { openURL(url) } } label: { Label("Open in Lichess", systemImage: "arrow.up.right.square") }
            .disabled(game.moves.isEmpty)
        Divider()
        Button(role: .destructive) { delete(game) } label: { Label("Delete", systemImage: "trash") }
    }

    private func delete(_ game: GameRecord) {
        if model.recordingID == game.id { model.stopLive() }
        guard let current = library.game(game.id) else { return }
        withAnimation(.smooth(duration: 0.3)) { library.delete(current, undoable: true) }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: filter == "starred" ? "star" : "list.number").font(.system(size: 36, weight: .light)).foregroundStyle(Theme.accent)
            Text(filter == "starred" ? "No starred games" : "No games yet").font(Theme.display(24)).foregroundStyle(Theme.ink)
            Text(filter == "starred" ? "Swipe right on a game and tap Star." : "Tap Record and play. Every move is written down for you.")
                .font(.callout).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }
}

/// The result from your side: win, loss, draw or still going.
private struct ResultBadge: View {
    let game: GameRecord
    var recording = false
    var body: some View {
        Text(label).font(.caption.weight(.bold))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }
    /// Whether you played this game: your side has no name, or your name (other games are shown neutrally).
    private var yours: Bool {
        let me = UserDefaults.standard.string(forKey: "ChessLens.playerName") ?? ""
        let mine = game.mySide == "w" ? game.white : game.black
        return mine.isEmpty || (!me.isEmpty && mine == me)
    }
    private var outcome: String {
        switch game.result {
        case "1/2-1/2": return "draw"
        case "1-0": return yours ? (game.mySide == "w" ? "win" : "loss") : "result"
        case "0-1": return yours ? (game.mySide == "b" ? "win" : "loss") : "result"
        default: return recording ? "live" : "paused"
        }
    }
    private var label: String {
        switch outcome {
        case "result": return game.resultText
        case "win": return "Won " + game.resultText
        case "loss": return "Lost " + game.resultText
        case "draw": return "Draw"
        case "live": return "Live"
        default: return "Paused"
        }
    }
    private var color: Color {
        switch outcome {
        case "win": return Theme.accent
        case "loss": return Theme.bad
        case "draw": return Theme.ink2
        case "live": return Theme.bad
        default: return Theme.muted
        }
    }
}

private struct GameRow: View {
    let game: GameRecord
    let recording: Bool

    var body: some View {
        HStack(spacing: 14) {
            BoardView(board: BoardPosition(squares: game.line.final.squares), blackBottom: game.mySide == "b",
                      uncertain: [], highlight: []) { _ in }
                .equatable()
                .frame(width: 58, height: 58)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(game.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if game.isFavorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(Theme.amber) }
                }
                Text(GameRow.date.string(from: game.date) + " · " + game.movesText)
                    .font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                HStack(spacing: 6) {
                    if recording {
                        Label("Recording", systemImage: "record.circle").font(.caption.weight(.bold)).foregroundStyle(Theme.bad)
                    } else {
                        ResultBadge(game: game)
                    }
                    if !game.event.isEmpty {
                        Text(game.event).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    static let date: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()
}

// MARK: - One game: header, board, notation, review, export, details

struct GameDetailScreen: View {
    let id: UUID
    @ObservedObject var model: ChessModel
    @ObservedObject var library = GameLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var ply: Int?            // number of moves shown on the board (nil = all)
    @State private var editPly: EditPly?
    @State private var reviewing: Double?
    @State private var copied = false
    @State private var showPGN = false

    private var game: GameRecord? { library.game(id) }

    /// For -uishots (design review renders).
    @ViewBuilder var snapshotContent: some View { if let game { content(game) } }

    var body: some View {
        Group {
            if let game {
                ScrollView { content(game) }
            } else {
                Text("This game was deleted.").foregroundStyle(Theme.muted)
            }
        }
        .background(Theme.paper)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let game {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { library.toggleFavorite(game) } label: {
                        Image(systemName: game.isFavorite ? "star.fill" : "star")
                    }
                    .tint(game.isFavorite ? Theme.amber : Theme.ink)
                    .accessibilityLabel(game.isFavorite ? "Unstar" : "Star")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let url = game.writePGN() { ShareLink(item: url) { Label("Share PGN", systemImage: "square.and.arrow.up") } }
                        Button { UIPasteboard.general.string = game.pgn } label: { Label("Copy PGN", systemImage: "doc.on.doc") }
                        Button { if let url = game.lichessURL { openURL(url) } } label: { Label("Open in Lichess", systemImage: "arrow.up.right.square") }
                        if let url = Scoresheet.pdf(for: game) { ShareLink(item: url) { Label("Scoresheet (PDF)", systemImage: "printer") } }
                        if TrainingFrames.count(game.id) > 0 && !TrainingFrames.isConfirmed(game.id) {
                            Button { TrainingFrames.confirm(game.id) } label: { Label("Moves are right: learn from this game", systemImage: "graduationcap") }
                        }
                        Divider()
                        Button(role: .destructive) { deleteGame(game) } label: { Label("Delete game", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis") }
                }
            }
        }
        .sheet(item: $editPly) { edit in
            if let game { ChangeMoveSheet(game: game, ply: edit.ply) { update($0) } }
        }
    }

    /// Back to the list, where "Game deleted · Undo" shows for a few seconds.
    private func deleteGame(_ game: GameRecord) {
        if model.recordingID == game.id { model.stopLive() }
        dismiss()
        if let current = library.game(game.id) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.smooth(duration: 0.3)) { library.delete(current, undoable: true) }
            }
        }
    }

    private func setResult(_ game: GameRecord, _ result: String) {
        guard var g = library.game(game.id) else { return }
        g.result = result; g.finished = true
        library.save(g)
    }

    // A stopped game without a result: carry on with it, or say how it ended.
    private func pausedCard(_ game: GameRecord) -> some View {
        let final = game.line.final
        let vsEngine = [game.white, game.black].contains { $0.hasPrefix("Stockfish") }
        return Card(padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: "pause.circle.fill").font(.title2).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Paused").font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text((final.whiteToMove ? "White" : "Black") + " to move" + (vsEngine ? " · vs Stockfish" : "")
                         + ". Carry on where you stopped, or set how it ended.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        model.prepareResume(game)
                        NotificationCenter.default.post(name: .chessLensShowTab, object: "play")
                    } label: {
                        Label("Continue game", systemImage: "play.fill").font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glassProminent).tint(Theme.accent)
                    .disabled(model.live)
                    Menu {
                        Button("White won (1–0)") { setResult(game, "1-0") }
                        Button("Draw (½–½)") { setResult(game, "1/2-1/2") }
                        Button("Black won (0–1)") { setResult(game, "0-1") }
                    } label: {
                        Label("Set result", systemImage: "flag.checkered").font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.glass).tint(Theme.ink)
                }
            }
            if model.live {
                Text("Stop the game you are recording first.").font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private func update(_ changed: GameRecord) {
        var g = changed
        if let result = g.line.boardResult { g.result = result } else if g.result != "*" && !g.finished { g.result = "*" }
        library.save(g)
        if model.recordingID == g.id { model.recordingEdited(g) }
    }

    @ViewBuilder private func content(_ game: GameRecord) -> some View {
        let line = game.line
        let shown = min(ply ?? line.san.count, line.san.count)
        VStack(alignment: .leading, spacing: 16) {
            header(game)
            if game.result == "*" && model.recordingID != game.id { pausedCard(game) }
            boardCard(game, line: line, shown: shown)
            SectionTitle(text: "Moves")
            movesCard(game, line: line, shown: shown)
            SectionTitle(text: "Review")
            reviewCard(game, line: line, shown: shown)
            SectionTitle(text: "Share")
            exportCard(game)
            SectionTitle(text: "Details")
            detailsCard(game)
        }
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 32)
    }

    // Players facing each other, result in the middle.
    private func header(_ game: GameRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                player(game.whiteName, white: true)
                VStack(spacing: 4) {
                    Text(game.result == "*" ? "–" : game.resultText).font(Theme.display(26, weight: .medium)).foregroundStyle(Theme.ink)
                    ResultBadge(game: game, recording: model.recordingID == game.id)
                }
                player(game.blackName, white: false)
            }
            Text([GameRow.date.string(from: game.date), game.event, game.movesText].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            if model.recordingID == game.id {
                Label("Recording now. New moves appear here as they are played.", systemImage: "record.circle")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.bad).frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 4)
    }

    private func player(_ name: String, white: Bool) -> some View {
        VStack(spacing: 8) {
            Circle().fill(white ? Color.white : Color.black)
                .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1.5))
                .frame(width: 30, height: 30)
            Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    // Board at the selected move, with step buttons.
    private func boardCard(_ game: GameRecord, line: GameLine, shown: Int) -> some View {
        let position = line.positions[shown]
        let last = shown > 0 ? GameDetailScreen.squares(line.uci[shown - 1]) : []
        let best = (game.reviewBest?.indices.contains(shown) ?? false) ? game.reviewBest?[shown] ?? nil : nil
        let arrow = best.map(GameDetailScreen.squares).flatMap { $0.count == 2 ? (from: $0[0], to: $0[1]) : nil }
        return Card(padding: 14) {
            HStack {
                Text(shown == 0 ? "Start position" : line.label(shown - 1) + " " + line.san[shown - 1])
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Spacer()
                if let review = game.review, review.indices.contains(shown) {
                    Text(String(format: "White %.0f%%", review[shown])).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            BoardView(board: BoardPosition(squares: position.squares), blackBottom: game.mySide == "b", uncertain: [],
                      highlight: Set(last), arrow: arrow, select: { _ in })
                .equatable()
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    step("backward.end.fill", "First move") { ply = 0 }.disabled(shown == 0)
                    step("chevron.backward", "Previous move") { ply = max(0, shown - 1) }.disabled(shown == 0)
                    step("chevron.forward", "Next move") { ply = min(line.san.count, shown + 1) }.disabled(shown >= line.san.count)
                    step("forward.end.fill", "Last move") { ply = nil }.disabled(shown >= line.san.count)
                }
            }
        }
    }

    private func step(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 26) }
            .buttonStyle(.glass).accessibilityLabel(label)
    }

    // Notation in two columns, like a scoresheet. Tap to show; hold to change or delete.
    private func movesCard(_ game: GameRecord, line: GameLine, shown: Int) -> some View {
        let grades = game.grades()
        let whiteFirst = line.start.whiteToMove
        let offset = whiteFirst ? 0 : 1
        let rows = (line.san.count + offset + 1) / 2
        return Card(padding: 12) {
            if line.san.isEmpty {
                Text("No moves yet.").foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 2) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: 6) {
                            Text("\(row + 1).").font(.callout.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 34, alignment: .leading)
                            cell(row * 2 - offset, line: line, grades: grades, shown: shown)
                            cell(row * 2 + 1 - offset, line: line, grades: grades, shown: shown)
                        }
                        .padding(.vertical, 1)
                        .background(row.isMultiple(of: 2) ? Theme.surface2.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                Text("Tap a move to see it. Hold a move to change it, or delete it and everything after.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            if line.uci.count != game.moves.count {
                Label("Some recorded moves were not legal here and were dropped.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.amber)
            }
        }
    }

    @ViewBuilder private func cell(_ index: Int, line: GameLine, grades: [String?], shown: Int) -> some View {
        if index >= 0 && index < line.san.count {
            let selected = index == shown - 1
            Button { ply = index + 1 } label: {
                HStack(spacing: 4) {
                    Text(line.san[index]).font(.callout.monospaced().weight(selected ? .bold : .regular))
                    if let grade = grades[index], grade != "Best" {
                        Circle().fill(GameDetailScreen.color(grade)).frame(width: 7, height: 7).accessibilityLabel(grade)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(selected ? Theme.accent : Theme.ink)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(selected ? Theme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .contextMenu {
                Button("Change this move", systemImage: "pencil") { editPly = EditPly(ply: index) }
                Button("Delete from here", systemImage: "scissors", role: .destructive) { truncate(at: index) }
            }
        } else {
            Color.clear.frame(maxWidth: .infinity, minHeight: 28)
        }
    }

    private func truncate(at index: Int) {
        guard var g = game else { return }
        g.moves = Array(g.line.uci.prefix(index))
        g.review = nil; g.reviewBest = nil
        if g.result != "*", g.line.boardResult == nil { g.result = "*" }
        if model.recordingID == g.id { model.recordingEdited(g) }
        library.save(g)
        ply = nil
    }

    // Engine review: winning-chance graph and mistake counts.
    @ViewBuilder private func reviewCard(_ game: GameRecord, line: GameLine, shown: Int) -> some View {
        Card {
            if let review = game.review, review.count == line.positions.count {
                Chart {
                    ForEach(Array(review.enumerated()), id: \.offset) { i, chance in
                        AreaMark(x: .value("Move", i), yStart: .value("Base", 0), yEnd: .value("White", chance))
                            .foregroundStyle(Theme.ink2.opacity(0.18))
                        LineMark(x: .value("Move", i), y: .value("White", chance))
                            .foregroundStyle(Theme.accent).lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    RuleMark(y: .value("Equal", 50)).foregroundStyle(Theme.line)
                    RuleMark(x: .value("Shown", shown)).foregroundStyle(Theme.amber.opacity(0.7))
                }
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
                .chartXAxis(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                guard let plot = proxy.plotFrame else { return }
                                let x = value.location.x - geo[plot].origin.x
                                if let i: Int = proxy.value(atX: x) { ply = max(0, min(line.san.count, i)) }
                            })
                    }
                }
                .frame(height: 140)
                .accessibilityLabel("Winning chances for White over the game")
                let s = game.summary()
                HStack(alignment: .top, spacing: 16) {
                    tally(game.whiteName, s.white)
                    tally(game.blackName, s.black)
                }
            } else if let reviewing {
                ProgressView(value: reviewing) { Text("Reviewing with Stockfish…").font(.subheadline) }.tint(Theme.accent)
            } else {
                HStack(spacing: 14) {
                    Image(systemName: "chart.xyaxis.line").font(.title3).foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44).background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review with Stockfish").font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                        Text(model.live ? "Available when the game is stopped" : "Who was better, and every mistake marked")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    Button("Start") { review(game) }
                        .buttonStyle(.glassProminent).tint(Theme.accent).font(.subheadline.weight(.semibold))
                        .disabled(line.san.isEmpty || model.live)
                }
            }
        }
    }

    private func tally(_ side: String, _ counts: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(side).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
            ForEach(["Inaccuracy", "Mistake", "Blunder"], id: \.self) { kind in
                HStack(spacing: 6) {
                    Circle().fill(GameDetailScreen.color(kind)).frame(width: 7, height: 7)
                    Text(kind == "Inaccuracy" ? "Inaccuracies" : kind + "s").font(.footnote).foregroundStyle(Theme.ink2)
                    Spacer()
                    Text("\(counts[kind] ?? 0)").font(.footnote.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.ink)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func review(_ game: GameRecord) {
        reviewing = 0
        Task {
            let reviewed = await GameReviewer.review(game) { reviewing = $0 }
            if var current = library.game(game.id), current.moves == reviewed.moves {
                current.review = reviewed.review; current.reviewBest = reviewed.reviewBest; current.reviewDepthMillis = reviewed.reviewDepthMillis
                library.save(current)
            }
            reviewing = nil
        }
    }

    // Share: four equal tools, and the PGN text on demand.
    private func exportCard(_ game: GameRecord) -> some View {
        Card(padding: 12) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if let url = game.writePGN() {
                        ShareLink(item: url) { toolLabel("square.and.arrow.up", "PGN") }.buttonStyle(.glass)
                    }
                    Button {
                        UIPasteboard.general.string = game.pgn
                        copied = true
                        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                    } label: { toolLabel(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy") }
                    .buttonStyle(.glass)
                    Button { if let url = game.lichessURL { openURL(url) } } label: { toolLabel("arrow.up.right.square", "Lichess") }
                        .buttonStyle(.glass).disabled(game.moves.isEmpty)
                    if let url = Scoresheet.pdf(for: game) {
                        ShareLink(item: url) { toolLabel("printer", "Scoresheet") }.buttonStyle(.glass)
                    }
                }
            }
            DisclosureGroup(isExpanded: $showPGN) {
                Text(game.pgn).font(.caption.monospaced()).foregroundStyle(Theme.ink2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            } label: {
                Text("Show PGN").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
            }
            .tint(Theme.muted)
        }
    }

    private func toolLabel(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(Theme.accent)
        .frame(maxWidth: .infinity, minHeight: 54)
    }

    // PGN header fields.
    private func detailsCard(_ game: GameRecord) -> some View {
        VStack(spacing: 0) {
            field("White", \.white, game, prompt: game.whiteName)
            Divider().overlay(Theme.line)
            field("Black", \.black, game, prompt: game.blackName)
            Divider().overlay(Theme.line)
            field("Event", \.event, game)
            Divider().overlay(Theme.line)
            field("Site", \.site, game, prompt: "Where it was played")
            Divider().overlay(Theme.line)
            field("Round", \.round, game, prompt: "-")
            Divider().overlay(Theme.line)
            field("Time control", \.timeControl, game, prompt: "e.g. 5400+30")
            Divider().overlay(Theme.line)
            HStack {
                Text("Result").foregroundStyle(Theme.ink2)
                Spacer()
                Picker("Result", selection: Binding(get: { game.result }, set: { r in
                    guard var g = library.game(game.id) else { return }
                    g.result = r; g.finished = true; library.save(g)
                })) {
                    Text("Not finished").tag("*")
                    Text("White won (1–0)").tag("1-0")
                    Text("Draw (½–½)").tag("1/2-1/2")
                    Text("Black won (0–1)").tag("0-1")
                }
                .pickerStyle(.menu).tint(Theme.accent)
            }
            .font(.callout)
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func field(_ title: String, _ key: WritableKeyPath<GameRecord, String>, _ game: GameRecord, prompt: String = "") -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.ink2).frame(width: 110, alignment: .leading)
            TextField(prompt.isEmpty ? title : prompt, text: Binding(get: { game[keyPath: key] }, set: { value in
                guard var g = library.game(game.id) else { return }
                g[keyPath: key] = value
                library.save(g)
            }))
            .textInputAutocapitalization(.words).autocorrectionDisabled()
            .multilineTextAlignment(.trailing)
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 13)
    }

    static func color(_ grade: String) -> Color {
        switch grade {
        case "Inaccuracy": return Theme.amber
        case "Mistake": return Color(light: 0xD9822B, dark: 0xF0A35C)
        default: return Theme.bad
        }
    }

    /// From and to squares (board indices) of a UCI move.
    static func squares(_ uci: String) -> [Int] {
        let c = Array(uci)
        guard c.count >= 4, let ff = ChessRules.fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = ChessRules.fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue else { return [] }
        return [ChessRules.index(ff, fr - 1), ChessRules.index(tf, tr - 1)]
    }
}

private struct EditPly: Identifiable { let ply: Int; var id: Int { ply } }

/// Pick the move that was really played; later moves are kept as long as they stay legal.
private struct ChangeMoveSheet: View {
    let game: GameRecord
    let ply: Int
    let apply: (GameRecord) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let line = game.line
        let position = line.positions[ply]
        let options = position.legalMoves().map { (uci: $0, san: position.san($0)) }.sorted { $0.san < $1.san }
        NavigationStack {
            List {
                Section {
                    ForEach(options, id: \.uci) { option in
                        Button {
                            var moves = Array(line.uci.prefix(ply)) + [option.uci]
                            var p = position.playing(option.uci) ?? position
                            for later in line.uci.dropFirst(ply + 1) {
                                guard let next = p.playing(later) else { break }
                                moves.append(later); p = next
                            }
                            var g = game
                            g.moves = moves; g.review = nil; g.reviewBest = nil
                            apply(g)
                            dismiss()
                        } label: {
                            HStack {
                                Text(option.san).font(.body.monospaced()).foregroundStyle(Theme.ink)
                                Spacer()
                                if option.uci == line.uci[ply] { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                } footer: { Text("Moves after this one are kept while they are still legal.") }
            }
            .navigationTitle(line.label(ply) + " was really…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
