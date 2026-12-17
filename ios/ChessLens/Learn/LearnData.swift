import Foundation

// MARK: - Learn: data from Lichess (CC0), thank you Lichess.
//   Learn/openings.tsv: named opening lines (github.com/lichess-org/chess-openings)
//   Learn/puzzles.tsv:  a selection of the Lichess puzzle database (database.lichess.org), made by research/learn/make_puzzles.py

/// A named opening line: "B90 Sicilian Defense: Najdorf Variation" and its moves (SAN, without +/#).
struct NamedLine: Sendable {
    let eco: String
    let name: String
    let san: [String]
}

enum OpeningNames {
    static let lines: [NamedLine] = {
        guard let url = Bundle.main.url(forResource: "openings", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { row in
            guard !row.hasPrefix("#") else { return nil }
            let f = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 3 else { return nil }
            return NamedLine(eco: String(f[0]), name: String(f[1]), san: sanTokens(String(f[2])))
        }
    }()

    /// "1. e4 e5 2. Nf3+" → ["e4", "e5", "Nf3"]
    static func sanTokens(_ pgn: String) -> [String] {
        pgn.split(separator: " ").filter { !$0.hasSuffix(".") }.map { clean(String($0)) }
    }

    static func clean(_ san: String) -> String { san.trimmingCharacters(in: CharacterSet(charactersIn: "+#!? ")) }

    /// The most specific named line the game (SAN) is in.
    static func name(for san: [String]) -> NamedLine? {
        let moves = san.map(clean)
        return lines.filter { $0.san.count <= moves.count && Array(moves.prefix($0.san.count)) == $0.san }
            .max { $0.san.count < $1.san.count }
    }

    /// All named lines as one tree (SAN keyed), built once.
    static let tree: OpeningNode = {
        let root = OpeningNode(san: "", depth: 0)
        for line in lines {
            var node = root
            for (i, move) in line.san.enumerated() {
                if let next = node.children.first(where: { $0.san == move }) { node = next }
                else { let next = OpeningNode(san: move, depth: i + 1); node.children.append(next); node = next }
                node.size += 1
            }
            node.names.append(line)
        }
        return root
    }()
}

final class OpeningNode: @unchecked Sendable {
    let san: String
    let depth: Int
    var children: [OpeningNode] = []
    var names: [NamedLine] = []
    /// How many named lines go through here: a stand-in for how often it is played.
    var size = 0
    init(san: String, depth: Int) { self.san = san; self.depth = depth }

    func node(at path: [String]) -> OpeningNode? {
        var node = self
        for move in path { guard let next = node.children.first(where: { $0.san == move }) else { return nil }; node = next }
        return node
    }
}

// MARK: - Your repertoire

/// One opening you play: your side, how it starts, and your move wherever the book has more than one.
struct Chapter: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let side: String          // "w" or "b"
    let root: [String]        // SAN from the start, ends with your first move here
    let fixed: [String: String]   // path → your move, where the opening itself decides (QGD: 2...e6)

    static let all: [Chapter] = [
        Chapter(id: "english", title: "English Opening", subtitle: "White · 1.c4", side: "w", root: ["c4"], fixed: [:]),
        Chapter(id: "qgd", title: "Queen's Gambit Declined", subtitle: "Black against 1.d4", side: "b", root: ["d4", "d5"],
                fixed: ["d4 d5 c4": "e6"]),
        Chapter(id: "sicilian", title: "Sicilian Defence", subtitle: "Black against 1.e4", side: "b", root: ["e4", "c5"], fixed: [:]),
    ]

    func isMine(ply: Int) -> Bool { (ply % 2 == 0) == (side == "w") }
}

/// Your choices (where you'd play something else than the most common book move) and your memory of each move.
@MainActor
final class Repertoire: ObservableObject {
    static let shared = Repertoire()

    struct Memory: Codable {
        var box = 0               // 0 = new; higher = known longer
        var due = Date.distantPast
        var right = 0
        var wrong = 0
    }

    @Published private(set) var picks: [String: String]
    @Published private(set) var memory: [String: Memory]
    @Published private(set) var newToday: (day: String, count: Int)

    static let newPerDay = 15
    /// Days until a move is asked again, by box.
    static let intervals: [Double] = [0, 1, 3, 7, 16, 35, 80]

    private init() {
        picks = (UserDefaults.standard.dictionary(forKey: "ChessLens.repPicks") as? [String: String]) ?? [:]
        memory = (UserDefaults.standard.data(forKey: "ChessLens.repMemory")).flatMap { try? JSONDecoder().decode([String: Memory].self, from: $0) } ?? [:]
        let day = UserDefaults.standard.string(forKey: "ChessLens.repNewDay") ?? ""
        newToday = (day, day == Repertoire.today ? UserDefaults.standard.integer(forKey: "ChessLens.repNewCount") : 0)
    }

    private static var today: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }

    static func key(_ path: [String], _ move: String) -> String { path.joined(separator: " ") + "|" + move }

    /// Your move after `path` (SAN): your own pick, the opening's, or the book's most common one.
    func myMove(after path: [String], in chapter: Chapter) -> String? {
        let p = path.joined(separator: " ")
        if let pick = picks[p] ?? chapter.fixed[p] { return pick }
        if path.count < chapter.root.count { return chapter.root[path.count] }
        return OpeningNames.tree.node(at: path)?.children.max { $0.size < $1.size }?.san
    }

    func choose(_ move: String, after path: [String]) {
        picks[path.joined(separator: " ")] = move
        cache = [:]
        UserDefaults.standard.set(picks, forKey: "ChessLens.repPicks")
    }

    func resetPick(after path: [String]) {
        picks[path.joined(separator: " ")] = nil
        cache = [:]
        UserDefaults.standard.set(picks, forKey: "ChessLens.repPicks")
    }

    /// Every line of the chapter, from the first move to where the book ends (it ends on your move).
    func lines(_ chapter: Chapter, maxPlies: Int = 24) -> [[String]] {
        var out: [[String]] = []
        if let cached = cache[chapter.id] { return cached }
        func walk(_ path: [String]) {
            if path.count < chapter.root.count { walk(path + [chapter.root[path.count]]); return }
            let node = OpeningNames.tree.node(at: path)
            if path.count >= maxPlies { out.append(trimmed(path, chapter)); return }
            if chapter.isMine(ply: path.count) {
                guard let move = myMove(after: path, in: chapter) else { out.append(trimmed(path, chapter)); return }
                if node?.children.contains(where: { $0.san == move }) ?? false { walk(path + [move]) }
                else { out.append(path + [move]) }   // your own move, beyond the book
            } else {
                let replies = (node?.children ?? []).filter { $0.size > 0 }
                if replies.isEmpty { out.append(trimmed(path, chapter)); return }
                for reply in replies { walk(path + [reply.san]) }
            }
        }
        walk([])
        // Lines that are only the start of a longer line add nothing.
        let unique = Set(out.filter { $0.count >= chapter.root.count })
        let result = unique.filter { line in !unique.contains { $0.count > line.count && Array($0.prefix(line.count)) == line } }
            .sorted { $0.joined(separator: " ") < $1.joined(separator: " ") }
        cache[chapter.id] = result
        return result
    }
    private var cache: [String: [[String]]] = [:]

    /// A line should end with your move: drop an opponent move nobody answered.
    private func trimmed(_ path: [String], _ chapter: Chapter) -> [String] {
        guard let last = path.indices.last, !chapter.isMine(ply: last) else { return path }
        return Array(path.dropLast())
    }

    /// Your moves in the chapter (one per position), for progress.
    func myMoves(_ chapter: Chapter) -> [String] {
        var keys = Set<String>()
        for line in lines(chapter) {
            for i in line.indices where chapter.isMine(ply: i) { keys.insert(Repertoire.key(Array(line.prefix(i)), line[i])) }
        }
        return Array(keys)
    }

    func progress(_ chapter: Chapter) -> (learned: Int, total: Int, due: Int) {
        let keys = myMoves(chapter)
        let now = Date()
        let learned = keys.filter { (memory[$0]?.box ?? 0) >= 2 }.count
        let due = keys.filter { if let m = memory[$0] { return m.box > 0 && m.due <= now } else { return false } }.count
        return (learned, keys.count, due)
    }

    var newLeft: Int { max(0, Repertoire.newPerDay - (newToday.day == Repertoire.today ? newToday.count : 0)) }

    /// The next line to drill: the one with the most moves due, then new moves (a few per day), otherwise nil.
    func nextLine(_ chapter: Chapter) -> [String]? {
        let now = Date()
        var best: (line: [String], score: Int)?
        for line in lines(chapter).shuffled() {
            var due = 0, fresh = 0
            for i in line.indices where chapter.isMine(ply: i) {
                let k = Repertoire.key(Array(line.prefix(i)), line[i])
                if let m = memory[k], m.box > 0 { if m.due <= now { due += 1 } } else { fresh += 1 }
            }
            let score = due * 10 + min(fresh, newLeft)
            if score > 0 && score > (best?.score ?? 0) { best = (line, score) }
        }
        return best?.line
    }

    func isNew(_ path: [String], _ move: String) -> Bool { (memory[Repertoire.key(path, move)]?.box ?? 0) == 0 }

    /// You played your move: right (first try) or wrong.
    func answered(_ path: [String], _ move: String, right: Bool) {
        let k = Repertoire.key(path, move)
        var m = memory[k] ?? Memory()
        if m.box == 0 && right {
            if newToday.day != Repertoire.today { newToday = (Repertoire.today, 0) }
            newToday.count += 1
            UserDefaults.standard.set(newToday.day, forKey: "ChessLens.repNewDay")
            UserDefaults.standard.set(newToday.count, forKey: "ChessLens.repNewCount")
        }
        if right {
            if m.due <= Date() || m.box == 0 { m.box = min(m.box + 1, Repertoire.intervals.count - 1) }
            m.right += 1
        } else {
            m.box = 1
            m.wrong += 1
        }
        m.due = Date().addingTimeInterval(Repertoire.intervals[m.box] * 86_400 + (right ? 0 : 600))
        memory[k] = m
        if let data = try? JSONEncoder().encode(memory) { UserDefaults.standard.set(data, forKey: "ChessLens.repMemory") }
    }
}

// MARK: - Puzzles

struct Puzzle: Identifiable, Sendable {
    let id: String
    let fen: String           // before the opponent's move
    let moves: [String]       // UCI: opponent, you, opponent, you…
    let rating: Int
    let themes: [String]
    let openings: [String]
}

struct PuzzleSet: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let themes: [String]      // any of these
    let opening: String?      // Lichess opening tag family

    static let tactics = ["fork", "pin", "skewer", "discoveredAttack", "doubleCheck", "deflection", "attraction", "sacrifice",
                          "hangingPiece", "trappedPiece", "intermezzo", "xRayAttack", "clearance", "interference",
                          "capturingDefender", "quietMove", "defensiveMove", "zugzwang", "promotion", "kingsideAttack"]

    static let all: [PuzzleSet] = [
        PuzzleSet(id: "mix", title: "Mixed", detail: "A bit of everything", symbol: "shuffle", themes: [], opening: nil),
        PuzzleSet(id: "tactics", title: "Tactics", detail: "Forks, pins, skewers…", symbol: "bolt.fill", themes: tactics, opening: nil),
        PuzzleSet(id: "mates", title: "Checkmates", detail: "Mate in 1, 2 and 3", symbol: "crown.fill",
                  themes: ["mateIn1", "mateIn2", "mateIn3", "backRankMate", "smotheredMate"], opening: nil),
        PuzzleSet(id: "middlegame", title: "Middlegame", detail: "Plans and attacks", symbol: "square.grid.3x3.middle.filled", themes: ["middlegame"], opening: nil),
        PuzzleSet(id: "endgame", title: "Endgames", detail: "Pawn, rook, minor pieces", symbol: "flag.checkered",
                  themes: ["endgame", "pawnEndgame", "rookEndgame", "bishopEndgame", "knightEndgame", "queenEndgame"], opening: nil),
        PuzzleSet(id: "opening", title: "Opening traps", detail: "Punish early mistakes", symbol: "sparkles", themes: ["opening"], opening: nil),
        PuzzleSet(id: "op-english", title: "From the English", detail: "Real games in your opening", symbol: "book.closed.fill", themes: [], opening: "English_Opening"),
        PuzzleSet(id: "op-qgd", title: "From the QGD", detail: "Real games in your opening", symbol: "book.closed.fill", themes: [], opening: "Queens_Gambit_Declined"),
        PuzzleSet(id: "op-sicilian", title: "From the Sicilian", detail: "Real games in your opening", symbol: "book.closed.fill", themes: [], opening: "Sicilian_Defense"),
    ]

    func contains(_ p: Puzzle) -> Bool {
        if let opening { return p.openings.contains { $0.hasPrefix(opening) } }
        return themes.isEmpty || p.themes.contains { themes.contains($0) }
    }

    /// Lichess theme names in plain words, for the solved card.
    static func words(_ theme: String) -> String? {
        let names = ["fork": "Fork", "pin": "Pin", "skewer": "Skewer", "discoveredAttack": "Discovered attack", "doubleCheck": "Double check",
                     "deflection": "Deflection", "attraction": "Attraction", "sacrifice": "Sacrifice", "hangingPiece": "Hanging piece",
                     "trappedPiece": "Trapped piece", "intermezzo": "In-between move", "xRayAttack": "X-ray", "clearance": "Clearance",
                     "interference": "Interference", "capturingDefender": "Remove the defender", "quietMove": "Quiet move",
                     "defensiveMove": "Defensive move", "zugzwang": "Zugzwang", "promotion": "Promotion", "kingsideAttack": "Kingside attack",
                     "mateIn1": "Mate in 1", "mateIn2": "Mate in 2", "mateIn3": "Mate in 3", "backRankMate": "Back-rank mate",
                     "smotheredMate": "Smothered mate", "endgame": "Endgame", "middlegame": "Middlegame", "opening": "Opening",
                     "pawnEndgame": "Pawn endgame", "rookEndgame": "Rook endgame", "bishopEndgame": "Bishop endgame",
                     "knightEndgame": "Knight endgame", "queenEndgame": "Queen endgame", "advantage": "Winning advantage",
                     "crushing": "Crushing", "equality": "Save the draw", "mate": "Checkmate"]
        return names[theme]
    }
}

enum PuzzleBank {
    static let all: [Puzzle] = {
        guard let url = Bundle.main.url(forResource: "puzzles", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { row in
            guard !row.hasPrefix("#") else { return nil }
            let f = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 6, let rating = Int(f[3]) else { return nil }
            return Puzzle(id: String(f[0]), fen: String(f[1]), moves: f[2].split(separator: " ").map(String.init), rating: rating,
                          themes: f[4].split(separator: " ").map(String.init), openings: f[5].split(separator: " ").map(String.init))
        }
    }()
}

/// Your puzzle rating (Elo-style, like Lichess's idea) and what you solved.
@MainActor
final class PuzzleStats: ObservableObject {
    static let shared = PuzzleStats()
    @Published private(set) var rating: Double
    @Published private(set) var played: Int
    @Published private(set) var solvedToday: Int
    @Published private(set) var streak: Int
    private var seen: [String]
    private var day: String

    private init() {
        let d = UserDefaults.standard
        rating = d.object(forKey: "ChessLens.puzzleRating") as? Double ?? 1200
        played = d.integer(forKey: "ChessLens.puzzlePlayed")
        streak = d.integer(forKey: "ChessLens.puzzleStreak")
        seen = d.stringArray(forKey: "ChessLens.puzzleSeen") ?? []
        day = d.string(forKey: "ChessLens.puzzleDay") ?? ""
        solvedToday = day == PuzzleStats.today ? d.integer(forKey: "ChessLens.puzzleToday") : 0
    }

    private static var today: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }

    func next(in set: PuzzleSet) -> Puzzle? {
        let pool = PuzzleBank.all.filter(set.contains)
        let recent = Set(seen.suffix(4000))
        for width in [120.0, 250, 450, 900, 5000] {
            let near = pool.filter { abs(Double($0.rating) - rating) <= width && !recent.contains($0.id) }
            if let p = near.randomElement() { return p }
        }
        return pool.randomElement()
    }

    func count(in set: PuzzleSet) -> Int { PuzzleBank.all.filter(set.contains).count }

    /// Solved without a mistake (and without the solution shown) or not.
    func record(_ puzzle: Puzzle, solved: Bool) {
        let expected = 1 / (1 + pow(10, (Double(puzzle.rating) - rating) / 400))
        let k: Double = played < 20 ? 40 : 20
        rating = max(400, rating + k * ((solved ? 1 : 0) - expected))
        played += 1
        streak = solved ? streak + 1 : 0
        if day != PuzzleStats.today { day = PuzzleStats.today; solvedToday = 0 }
        if solved { solvedToday += 1 }
        seen.append(puzzle.id)
        if seen.count > 6000 { seen.removeFirst(seen.count - 6000) }
        let d = UserDefaults.standard
        d.set(rating, forKey: "ChessLens.puzzleRating"); d.set(played, forKey: "ChessLens.puzzlePlayed")
        d.set(streak, forKey: "ChessLens.puzzleStreak"); d.set(seen, forKey: "ChessLens.puzzleSeen")
        d.set(day, forKey: "ChessLens.puzzleDay"); d.set(solvedToday, forKey: "ChessLens.puzzleToday")
    }
}

// MARK: - Your own mistakes (from reviewed games)

struct OwnMistake: Identifiable, Sendable {
    let id: String
    let gameID: UUID
    let title: String         // "vs Stockfish (1500) · move 14"
    let before: ChessGame     // position where you went wrong
    let played: String        // your move (UCI)
    let best: String          // Stockfish's move (UCI)
    let grade: String         // Mistake or Blunder
}

enum OwnMistakes {
    /// Mistakes and blunders on your side in reviewed games, newest games first.
    static func all(_ games: [GameRecord]) -> [OwnMistake] {
        var out: [OwnMistake] = []
        for game in games where game.review != nil {
            let line = game.line
            let grades = game.grades()
            let whiteFirst = line.start.whiteToMove
            for (ply, grade) in grades.enumerated() {
                guard let grade, grade == "Mistake" || grade == "Blunder" else { continue }
                let whiteMoved = (ply % 2 == 0) == whiteFirst
                guard (whiteMoved ? "w" : "b") == game.mySide,
                      let best = game.reviewBest?[ply] ?? nil, line.positions.indices.contains(ply) else { continue }
                let opponent = game.mySide == "w" ? game.blackName : game.whiteName
                out.append(OwnMistake(id: game.id.uuidString + "-\(ply)", gameID: game.id,
                                      title: "vs \(opponent) · \(line.label(ply))", before: line.positions[ply],
                                      played: line.uci[ply], best: best, grade: grade))
            }
        }
        return out
    }
}
