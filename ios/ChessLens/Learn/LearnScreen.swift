import SwiftUI

// MARK: - Learn tab: your openings (spaced repetition), puzzles and your own mistakes. Data: Lichess (CC0).

private enum LearnRoute: Hashable {
    case chapter(String)
    case drill(String)
    case puzzles(String)
    case mistakes
}

struct LearnScreen: View {
    @ObservedObject var model: ChessModel
    @ObservedObject private var repertoire = Repertoire.shared
    @ObservedObject private var stats = PuzzleStats.shared
    @ObservedObject private var library = GameLibrary.shared

    var body: some View {
        NavigationStack {
            ScrollView { content }
                .background(Theme.paper)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: LearnRoute.self) { route in
                    switch route {
                    case .chapter(let id): ChapterScreen(chapter: Chapter.all.first { $0.id == id }!, model: model)
                    case .drill(let id): DrillScreen(chapter: Chapter.all.first { $0.id == id }!, model: model)
                    case .puzzles(let id): PuzzleScreen(set: PuzzleSet.all.first { $0.id == id }!, model: model)
                    case .mistakes: MistakesScreen(model: model)
                    }
                }
        }
    }

    var content: some View {
        let due = Chapter.all.map { repertoire.progress($0).due }.reduce(0, +)
        let mistakes = OwnMistakes.all(library.games)
        return VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(title: "Learn", subtitle: "Your openings, tactics and endgames")
            HStack(spacing: 10) {
                stat("\(Int(stats.rating.rounded()))", "Puzzle rating")
                stat("\(stats.solvedToday)", "Solved today")
                stat("\(due)", due == 1 ? "Move to review" : "Moves to review")
            }
            SectionTitle(text: "Your openings", trailing: "\(repertoire.newLeft) new today")
            VStack(spacing: 10) {
                ForEach(Chapter.all) { chapter in
                    NavigationLink(value: LearnRoute.chapter(chapter.id)) { chapterRow(chapter) }.buttonStyle(.plain)
                }
            }
            SectionTitle(text: "Puzzles")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(PuzzleSet.all.filter { $0.opening == nil }) { set in
                    NavigationLink(value: LearnRoute.puzzles(set.id)) { setTile(set) }.buttonStyle(.plain)
                }
            }
            SectionTitle(text: "From your games")
            NavigationLink(value: LearnRoute.mistakes) {
                HStack(spacing: 14) {
                    icon("arrow.uturn.backward.circle.fill", Theme.bad)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your mistakes").font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                        Text(mistakes.isEmpty ? "Review a game with Stockfish, then find the better moves here"
                             : "\(mistakes.count) positions where a better move was there")
                            .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                }
                .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Text("Puzzles and opening names come from Lichess, free and open to everyone (CC0). Thank you, Lichess.")
                .font(.footnote).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.bottom, 24)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.display(26, weight: .medium)).foregroundStyle(Theme.ink).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func icon(_ symbol: String, _ tint: Color) -> some View {
        Image(systemName: symbol).font(.title3).foregroundStyle(tint)
            .frame(width: 44, height: 44).background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func chapterRow(_ chapter: Chapter) -> some View {
        let p = repertoire.progress(chapter)
        return HStack(spacing: 14) {
            ChapterMark(side: chapter.side)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(chapter.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    Spacer(minLength: 4)
                    if p.due > 0 {
                        Text("\(p.due) due").font(.caption.weight(.bold)).foregroundStyle(Theme.amber)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(Theme.amber.opacity(0.14), in: Capsule())
                    }
                }
                Text(chapter.subtitle).font(.footnote).foregroundStyle(Theme.muted)
                ProgressView(value: Double(p.learned), total: Double(max(1, p.total))).tint(Theme.accent)
                Text("\(p.learned) of \(p.total) moves learned").font(.caption).foregroundStyle(Theme.muted)
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
        }
        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func setTile(_ set: PuzzleSet) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: set.symbol).font(.headline).foregroundStyle(set.opening == nil ? Theme.accent : Theme.amber)
                .frame(width: 36, height: 36)
                .background((set.opening == nil ? Theme.accent : Theme.amber).opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(set.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(set.detail).font(.caption).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

private struct ChapterMark: View {
    let side: String
    var body: some View {
        Circle().fill(side == "w" ? Color.white : Color.black)
            .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1.5))
            .frame(width: 30, height: 30)
            .frame(width: 44, height: 44)
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - A board you play on by tapping: a piece, then where it goes.

struct TapBoard: View {
    let game: ChessGame
    let blackBottom: Bool
    var lastMove: String?
    var arrow: String?
    var enabled = true
    let onMove: (String) -> Void
    @State private var selected: Int?

    var body: some View {
        let last = lastMove.map(TapBoard.squares) ?? []
        let a = arrow.map(TapBoard.squares).flatMap { $0.count == 2 ? (from: $0[0], to: $0[1]) : nil }
        BoardView(board: BoardPosition(squares: game.squares), blackBottom: blackBottom, uncertain: [],
                  highlight: Set(last + (selected.map { [$0] } ?? [])), arrow: a) { tap($0) }
            .equatable()
            .onChange(of: game.fen) { _, _ in selected = nil }
    }

    private func tap(_ square: Int) {
        guard enabled else { return }
        let mine: (Character?) -> Bool = { p in p.map { $0.isUppercase == game.whiteToMove } ?? false }
        if let from = selected {
            let moves = game.legalMoves().filter { TapBoard.squares($0) == [from, square] }
            if let move = moves.first(where: { $0.count == 4 || $0.hasSuffix("q") }) ?? moves.first {
                selected = nil
                onMove(move)
                return
            }
            selected = mine(game.squares[square]) && square != from ? square : nil
        } else if mine(game.squares[square]) {
            selected = square
        }
    }

    /// "e2e4" → BoardPosition indices of e2 and e4.
    static func squares(_ uci: String) -> [Int] {
        let c = Array(uci)
        guard c.count >= 4 else { return [] }
        return [0, 2].compactMap { i in
            guard let f = ChessRules.fileLetters.firstIndex(of: c[i]), let r = c[i + 1].wholeNumberValue, (1...8).contains(r) else { return nil }
            return ChessRules.index(f, r - 1)
        }
    }
}

/// The SAN of a move without check marks, to compare with book moves.
private func cleanSAN(_ game: ChessGame, _ uci: String) -> String { OpeningNames.clean(game.san(uci)) }

// MARK: - One opening: your moves, the replies you meet, train

private struct ChapterScreen: View {
    let chapter: Chapter
    @ObservedObject var model: ChessModel
    @ObservedObject private var repertoire = Repertoire.shared
    @State private var path: [String] = []

    var body: some View {
        let position = Self.position(path)
        let node = OpeningNames.tree.node(at: path)
        let p = repertoire.progress(chapter)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(chapter.title).font(Theme.display(30, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("\(chapter.subtitle) · \(p.learned) of \(p.total) moves learned" + (p.due > 0 ? " · \(p.due) due" : ""))
                        .font(.subheadline).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 4)
                NavigationLink(value: LearnRoute.drill(chapter.id)) {
                    Label(p.due > 0 ? "Review \(p.due) moves" : "Train this opening", systemImage: "play.fill")
                        .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
                Button {
                    playOnBoard()
                } label: {
                    Label("Play it on my board vs Stockfish", systemImage: "checkerboard.rectangle")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(.glass).tint(Theme.accent)
                NavigationLink(value: LearnRoute.puzzles("op-" + chapter.id)) {
                    Label("Puzzles from real games in this opening", systemImage: "puzzlepiece.extension")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(.glass).tint(Theme.accent)

                SectionTitle(text: "Explore", trailing: OpeningNames.name(for: path)?.name.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces))
                Card(padding: 14) {
                    Text(path.isEmpty ? "Start position" : GameLine(startFEN: ChessGame.start.fen, moves: Self.uci(path)).movetext(result: ""))
                        .font(.callout.monospaced()).foregroundStyle(Theme.ink2).lineLimit(3)
                    BoardView(board: BoardPosition(squares: position.squares), blackBottom: chapter.side == "b", uncertain: [], highlight: []) { _ in }
                        .equatable().allowsHitTesting(false)
                    HStack(spacing: 8) {
                        Button { path = [] } label: { Image(systemName: "backward.end.fill").frame(maxWidth: .infinity, minHeight: 24) }
                            .buttonStyle(.glass).disabled(path.isEmpty)
                        Button { path.removeLast() } label: { Image(systemName: "chevron.backward").frame(maxWidth: .infinity, minHeight: 24) }
                            .buttonStyle(.glass).disabled(path.isEmpty)
                    }
                    moves(node: node, position: position)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .background(Theme.paper)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func moves(node: OpeningNode?, position: ChessGame) -> some View {
        let mine = chapter.isMine(ply: path.count)
        let children = (node?.children ?? []).sorted { $0.size > $1.size }
        if path.count < chapter.root.count {
            row(chapter.root[path.count], detail: "How this opening starts", chosen: true) { path.append(chapter.root[path.count]) }
        } else if children.isEmpty {
            Text("End of the book line. From here, play it out.").font(.footnote).foregroundStyle(Theme.muted)
        } else if mine {
            let pick = repertoire.myMove(after: path, in: chapter)
            Text("Your move here").font(.caption.weight(.bold)).foregroundStyle(Theme.muted).textCase(.uppercase)
            ForEach(children.prefix(6), id: \.san) { child in
                row(child.san, detail: child.names.first?.name ?? "\(child.size) book lines", chosen: child.san == pick) { path.append(child.san) }
                    .contextMenu {
                        if child.san != pick {
                            Button("Play \(child.san) instead", systemImage: "checkmark.circle") { repertoire.choose(child.san, after: path) }
                        }
                        if repertoire.picks[path.joined(separator: " ")] != nil {
                            Button("Back to the most common move", systemImage: "arrow.uturn.backward") { repertoire.resetPick(after: path) }
                        }
                    }
            }
            Text("Your move is ticked. Hold another move to play it instead.").font(.footnote).foregroundStyle(Theme.muted)
        } else {
            Text("Their replies").font(.caption.weight(.bold)).foregroundStyle(Theme.muted).textCase(.uppercase)
            ForEach(children.prefix(10), id: \.san) { child in
                row(child.san, detail: child.names.first?.name ?? "\(child.size) book lines", chosen: false) { path.append(child.san) }
            }
        }
    }

    private func row(_ san: String, detail: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen ? Theme.accent : Theme.line)
                Text(san).font(.callout.monospaced().weight(.semibold)).foregroundStyle(Theme.ink).frame(width: 56, alignment: .leading)
                Text(detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Stockfish plays the other side of one of your lines (the one with most to learn), on the real board.
    private func playOnBoard() {
        let line = repertoire.nextLine(chapter) ?? repertoire.lines(chapter).randomElement() ?? chapter.root
        Opening.custom = Opening(id: "repertoire", name: chapter.title, line: line)
        model.playEngine = true
        model.engineOpening = "repertoire"
        model.colourSetting = chapter.side
        NotificationCenter.default.post(name: .chessLensShowTab, object: "play")
    }

    static func position(_ path: [String]) -> ChessGame {
        var game = ChessGame.start
        for san in path { guard let m = game.move(forSAN: san), let next = game.playing(m) else { break }; game = next }
        return game
    }

    static func uci(_ path: [String]) -> [String] {
        var game = ChessGame.start, out: [String] = []
        for san in path { guard let m = game.move(forSAN: san), let next = game.playing(m) else { break }; out.append(m); game = next }
        return out
    }
}

// MARK: - Drill: Stockfish… no, the book plays their moves; you play yours. Each move comes back when it's due.

private struct DrillScreen: View {
    let chapter: Chapter
    @ObservedObject var model: ChessModel
    @ObservedObject private var repertoire = Repertoire.shared
    @State private var line: [String] = []
    @State private var ply = 0
    @State private var game = ChessGame.start
    @State private var last: String?
    @State private var arrow: String?
    @State private var status = ""
    @State private var detail = ""
    @State private var tone = Theme.ink
    @State private var missed = false
    @State private var done = false
    @State private var empty = false
    @State private var linesDone = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(chapter.title).font(Theme.display(26, weight: .medium)).foregroundStyle(Theme.ink)
                    Text(OpeningNames.name(for: Array(line.prefix(ply)))?.name ?? chapter.subtitle)
                        .font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
                }
                .padding(.horizontal, 4)
                if empty {
                    Card {
                        Label("All caught up", systemImage: "checkmark.seal.fill").font(.headline).foregroundStyle(Theme.accent)
                        Text("Nothing is due and today's new moves are learned. Come back tomorrow, or practise a random line.")
                            .font(.callout).foregroundStyle(Theme.muted)
                        Button("Practise a random line") { start(repertoire.lines(chapter).randomElement()) }
                            .buttonStyle(.glassProminent).tint(Theme.accent)
                    }
                } else {
                    TapBoard(game: game, blackBottom: chapter.side == "b", lastMove: last, arrow: arrow,
                             enabled: !done && ply < line.count && chapter.isMine(ply: ply)) { played($0) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(status).font(.headline).foregroundStyle(tone)
                        if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Theme.muted) }
                    }
                    .padding(.horizontal, 4)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if done {
                                Button { start(repertoire.nextLine(chapter)) } label: {
                                    Label("Next line", systemImage: "arrow.right").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                                }
                                .buttonStyle(.glassProminent).tint(Theme.accent)
                            } else {
                                Button { hint() } label: {
                                    Label("Show the move", systemImage: "lightbulb").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                                }
                                .buttonStyle(.glass).disabled(ply >= line.count || !chapter.isMine(ply: ply) || arrow != nil)
                            }
                        }
                    }
                    if linesDone > 0 {
                        Text("\(linesDone) line\(linesDone == 1 ? "" : "s") this session · \(repertoire.newLeft) new moves left today")
                            .font(.caption).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .background(Theme.paper)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .onAppear { if line.isEmpty && !empty { start(repertoire.nextLine(chapter)) } }
    }

    private func start(_ next: [String]?) {
        guard let next, !next.isEmpty else { empty = true; return }
        empty = false; done = false
        line = next; ply = 0; game = .start; last = nil; arrow = nil
        advance()
    }

    /// Plays their moves from the book, then waits for yours.
    private func advance() {
        missed = false
        guard ply < line.count else { finish(); return }
        if chapter.isMine(ply: ply) {
            let path = Array(line.prefix(ply))
            if repertoire.isNew(path, line[ply]) {
                arrow = game.move(forSAN: line[ply])
                status = "New move: \(line[ply])"; tone = Theme.amber
                detail = "Play it on the board to learn it."
            } else {
                arrow = nil
                status = "Your move"; tone = Theme.ink
                detail = ply == 0 ? "" : "They played \(line[ply - 1])."
            }
            return
        }
        status = "…"; tone = Theme.muted; detail = ""
        let delay: UInt64 = ply == 0 ? 300_000_000 : 450_000_000
        Task {
            try? await Task.sleep(nanoseconds: delay)
            guard let move = game.move(forSAN: line[ply]), let next = game.playing(move) else { finish(); return }
            withAnimation(.smooth(duration: 0.2)) { game = next; last = move }
            ply += 1
            advance()
        }
    }

    private func played(_ move: String) {
        guard ply < line.count else { return }
        let path = Array(line.prefix(ply))
        let wanted = line[ply]
        let isNew = repertoire.isNew(path, wanted)
        if cleanSAN(game, move) == wanted {
            if !(isNew && missed) { repertoire.answered(path, wanted, right: !missed) }
            guard let next = game.playing(move) else { return }
            game = next; last = move; arrow = nil
            ply += 1
            advance()
        } else {
            // A different move: say which one it is here, and have it played.
            if !missed && !isNew { repertoire.answered(path, wanted, right: false) }
            missed = true
            arrow = game.move(forSAN: wanted)
            status = "Here you play \(wanted)"; tone = Theme.bad
            detail = "\(cleanSAN(game, move)) is not your move in this line. Play \(wanted)."
        }
    }

    private func hint() {
        guard ply < line.count else { return }
        let path = Array(line.prefix(ply))
        if !missed && !repertoire.isNew(path, line[ply]) { repertoire.answered(path, line[ply], right: false) }
        missed = true
        arrow = game.move(forSAN: line[ply])
        status = "Play \(line[ply])"; tone = Theme.amber
    }

    private func finish() {
        done = true
        linesDone += 1
        arrow = nil
        status = "Line done"; tone = Theme.accent
        detail = OpeningNames.name(for: line).map { "\($0.eco) · \($0.name)" } ?? ""
    }
}

// MARK: - Puzzles

private struct PuzzleScreen: View {
    let set: PuzzleSet
    @ObservedObject var model: ChessModel
    @ObservedObject private var stats = PuzzleStats.shared
    @Environment(\.openURL) private var openURL
    @State private var puzzle: Puzzle?
    @State private var game = ChessGame.start
    @State private var step = 0           // index into puzzle.moves of the next move
    @State private var last: String?
    @State private var arrow: String?
    @State private var failed = false
    @State private var finished = false
    @State private var change: Int?
    @State private var status = ""
    @State private var tone = Theme.ink
    @State private var mySide = "w"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(set.title).font(Theme.display(26, weight: .medium)).foregroundStyle(Theme.ink)
                        Text("Your rating \(Int(stats.rating.rounded()))" + (stats.streak > 1 ? " · \(stats.streak) in a row" : ""))
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if let puzzle { Text("\(puzzle.rating)").font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.muted) }
                }
                .padding(.horizontal, 4)
                if puzzle == nil {
                    Card { Text("No puzzles here yet.").foregroundStyle(Theme.muted) }
                } else {
                    TapBoard(game: game, blackBottom: mySide == "b", lastMove: last, arrow: arrow,
                             enabled: !finished && game.whiteToMove == (mySide == "w")) { played($0) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(status).font(.headline).foregroundStyle(tone)
                        if finished, let puzzle {
                            Text(puzzle.themes.compactMap(PuzzleSet.words).prefix(4).joined(separator: " · "))
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(.horizontal, 4)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if finished {
                                Button { load() } label: {
                                    Label("Next puzzle", systemImage: "arrow.right").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                                }
                                .buttonStyle(.glassProminent).tint(Theme.accent)
                            } else {
                                Button { showSolution() } label: {
                                    Label("Solution", systemImage: "lightbulb").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    }
                    if finished, let puzzle {
                        HStack(spacing: 20) {
                            Button("On my board vs Stockfish") { playOnBoard(puzzle) }
                            Spacer()
                            Button("Lichess") { if let url = URL(string: "https://lichess.org/training/\(puzzle.id)") { openURL(url) } }
                        }
                        .font(.subheadline.weight(.medium)).tint(Theme.accent).padding(.horizontal, 4)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .background(Theme.paper)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .onAppear { if puzzle == nil { load() } }
    }

    private func load() {
        guard let next = stats.next(in: set), let start = ChessGame(fen: next.fen) else { puzzle = nil; return }
        puzzle = next; game = start; step = 0; last = nil; arrow = nil; failed = false; finished = false; change = nil
        mySide = start.whiteToMove ? "b" : "w"
        status = "…"; tone = Theme.muted
        opponent()
    }

    /// Their move, then it's yours.
    private func opponent() {
        guard let puzzle, step < puzzle.moves.count else { solved(); return }
        Task {
            try? await Task.sleep(nanoseconds: step == 0 ? 500_000_000 : 350_000_000)
            let move = puzzle.moves[step]
            guard let next = game.playing(move) else { return }
            withAnimation(.smooth(duration: 0.2)) { game = next; last = move }
            step += 1
            if step >= puzzle.moves.count { solved(); return }
            status = (mySide == "w" ? "White" : "Black") + " to play. Find the best move."
            tone = Theme.ink
        }
    }

    private func played(_ move: String) {
        guard let puzzle, step < puzzle.moves.count else { return }
        let wanted = puzzle.moves[step]
        let after = game.playing(move)
        // The puzzle's move, or any checkmate on the last move (as on Lichess).
        let mates = step == puzzle.moves.count - 1 && (after.map { $0.legalMoves().isEmpty && $0.inCheck } ?? false)
        if move == wanted || mates || (move.prefix(4) == wanted.prefix(4) && wanted.count == 5) {
            guard let next = game.playing(move == wanted || mates ? move : wanted) else { return }
            game = next; last = move; arrow = nil
            step += 1
            status = "Good. Keep going."; tone = Theme.accent
            opponent()
        } else {
            if !failed { failed = true; record(false) }
            status = "Not this one. Try again."; tone = Theme.bad
        }
    }

    private func showSolution() {
        guard let puzzle, step < puzzle.moves.count else { return }
        if !failed { failed = true; record(false) }
        arrow = puzzle.moves[step]
        status = "Play the arrow."; tone = Theme.amber
    }

    private func solved() {
        finished = true
        if !failed { record(true) }
        status = failed ? "Done. This one counts as missed." : "Solved!" + (change.map { " \($0 >= 0 ? "+" : "")\($0)" } ?? "")
        tone = failed ? Theme.ink2 : Theme.accent
    }

    private func record(_ solved: Bool) {
        guard let puzzle else { return }
        let before = stats.rating
        stats.record(puzzle, solved: solved)
        change = Int((stats.rating - before).rounded())
    }

    private func playOnBoard(_ puzzle: Puzzle) {
        guard let start = ChessGame(fen: puzzle.fen), let move = puzzle.moves.first, let position = start.playing(move) else { return }
        model.importFEN(position.fen)
        model.playEngine = true
        model.colourSetting = mySide
        NotificationCenter.default.post(name: .chessLensShowTab, object: "board")
    }
}

// MARK: - Your mistakes: find the better move, from your reviewed games

private struct MistakesScreen: View {
    @ObservedObject var model: ChessModel
    @ObservedObject private var library = GameLibrary.shared
    @State private var index = 0
    @State private var game = ChessGame.start
    @State private var arrow: String?
    @State private var status = ""
    @State private var detail = ""
    @State private var tone = Theme.ink
    @State private var done = false
    @State private var checking = false

    private var all: [OwnMistake] { OwnMistakes.all(library.games) }

    var body: some View {
        let list = all
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your mistakes").font(Theme.display(26, weight: .medium)).foregroundStyle(Theme.ink)
                    Text(list.isEmpty ? "None yet" : "\(min(index + 1, list.count)) of \(list.count) · " + list[min(index, list.count - 1)].title)
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 4)
                if list.isEmpty {
                    Card {
                        Text("Open a game in Games and tap Review with Stockfish. Every mistake and blunder you made shows up here as a position to solve.")
                            .font(.callout).foregroundStyle(Theme.muted)
                    }
                } else {
                    let m = list[min(index, list.count - 1)]
                    TapBoard(game: game, blackBottom: !m.before.whiteToMove, lastMove: nil, arrow: arrow,
                             enabled: !done && !checking) { played($0, m) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(status).font(.headline).foregroundStyle(tone)
                        if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Theme.muted) }
                    }
                    .padding(.horizontal, 4)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button { show(m) } label: {
                                Label("Show", systemImage: "lightbulb").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                            }
                            .buttonStyle(.glass).disabled(done)
                            Button { index = (index + 1) % list.count; reset(list[index]) } label: {
                                Label("Next", systemImage: "arrow.right").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 30)
                            }
                            .buttonStyle(done ? AnyPrimitiveButtonStyle(.glassProminent) : AnyPrimitiveButtonStyle(.glass)).tint(Theme.accent)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 32)
        }
        .background(Theme.paper)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .onAppear { if let first = list.first { reset(first) } }
    }

    private func reset(_ m: OwnMistake) {
        game = m.before; arrow = nil; done = false; checking = false
        status = (m.before.whiteToMove ? "White" : "Black") + " to play. Find a better move."
        tone = Theme.ink
        detail = "In the game you played \(cleanSAN(m.before, m.played)) (\(m.grade.lowercased()))."
    }

    private func played(_ move: String, _ m: OwnMistake) {
        if move == m.best { solved(move, m, note: "That's Stockfish's move."); return }
        if move == m.played { status = "That's the move from the game. Try another."; tone = Theme.bad; return }
        // Another move: as good as Stockfish's? Ask Stockfish.
        checking = true
        status = "Checking…"; tone = Theme.muted
        Task {
            let close = await Self.nearlyAsGood(move, best: m.best, in: m.before)
            checking = false
            if close { solved(move, m, note: "Good too. Stockfish's choice was \(cleanSAN(m.before, m.best)).") }
            else { status = "Not quite. Try again."; tone = Theme.bad }
        }
    }

    private func solved(_ move: String, _ m: OwnMistake, note: String) {
        if let next = m.before.playing(move) { game = next }
        done = true
        status = "Better!"; tone = Theme.accent
        detail = note
    }

    private func show(_ m: OwnMistake) {
        arrow = m.best
        status = "Stockfish plays \(cleanSAN(m.before, m.best))"; tone = Theme.amber
    }

    /// Your move's winning chance is within 4 points of the best move's.
    private static func nearlyAsGood(_ move: String, best: String, in position: ChessGame) async -> Bool {
        guard let a = position.playing(move), let b = position.playing(best),
              let ra = try? await StockfishService.shared.bestMove(fen: a.fen, millis: 600),
              let rb = try? await StockfishService.shared.bestMove(fen: b.fen, millis: 600) else { return false }
        // Both results are from the opponent's side: lower is better for you.
        let ca = GameReviewer.winChance(ra, whiteToMove: a.whiteToMove), cb = GameReviewer.winChance(rb, whiteToMove: b.whiteToMove)
        let mine = position.whiteToMove
        let youA = mine ? ca : 100 - ca, youB = mine ? cb : 100 - cb
        return youA >= youB - 4
    }
}
