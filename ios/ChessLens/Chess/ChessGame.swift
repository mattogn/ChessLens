import Foundation

/// A full game state with legal-move generation (castling, en passant, promotion).
/// Squares use BoardPosition order (a8 = 0 ... h1 = 63).
struct ChessGame: Sendable, Equatable {
    var squares: [Character?]
    var whiteToMove: Bool
    var castling: String          // subset of "KQkq"
    var enPassant: Int?           // square a pawn can capture onto
    var moves: [String] = []      // UCI history

    static var start: ChessGame {
        let board = try! BoardPosition(boardFEN: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR")
        return ChessGame(squares: board.squares, whiteToMove: true, castling: "KQkq", enPassant: nil)
    }

    init(squares: [Character?], whiteToMove: Bool, castling: String, enPassant: Int?) {
        self.squares = squares; self.whiteToMove = whiteToMove; self.castling = castling; self.enPassant = enPassant
    }

    /// Parses a full FEN (placement, side, castling, en passant).
    init?(fen: String) {
        let f = fen.split(separator: " ").map(String.init)
        guard f.count >= 4, let board = try? BoardPosition(boardFEN: f[0]) else { return nil }
        var ep: Int?
        if f[3] != "-", let file = ChessRules.fileLetters.firstIndex(of: Array(f[3])[0]), let rank = Array(f[3])[1].wholeNumberValue {
            ep = ChessRules.index(file, rank - 1)
        }
        self.init(squares: board.squares, whiteToMove: f[1] == "w", castling: f[2] == "-" ? "" : f[2], enPassant: ep)
    }

    var fen: String {
        let ep = enPassant.map { BoardPosition.name($0) } ?? "-"
        return BoardPosition(squares: squares).boardFEN + " " + (whiteToMove ? "w" : "b") + " "
            + (castling.isEmpty ? "-" : castling) + " " + ep + " 0 " + String(moves.count / 2 + 1)
    }

    private static func idx(_ f: Int, _ r: Int) -> Int { ChessRules.index(f, r) }
    private static func uci(_ ff: Int, _ fr: Int, _ tf: Int, _ tr: Int) -> String {
        String(ChessRules.fileLetters[ff]) + String(fr + 1) + String(ChessRules.fileLetters[tf]) + String(tr + 1)
    }

    var inCheck: Bool {
        guard let k = ChessRules.king(white: whiteToMove, squares) else { return false }
        return ChessRules.attacked(k.0, k.1, byWhite: !whiteToMove, squares)
    }

    func legalMoves() -> [String] {
        let white = whiteToMove
        let b = squares
        func at(_ f: Int, _ r: Int) -> Character?? {
            (0..<8).contains(f) && (0..<8).contains(r) ? .some(b[Self.idx(f, r)]) : .none
        }
        func enemy(_ p: Character?) -> Bool { p.map { $0.isUppercase != white } ?? false }
        var out: [String] = []
        for i in 0..<64 {
            guard let piece = b[i], piece.isUppercase == white else { continue }
            let f = i % 8, r = 7 - i / 8
            switch Character(piece.lowercased()) {
            case "p":
                let dir = white ? 1 : -1, home = white ? 1 : 6, last = white ? 7 : 0
                func add(_ tf: Int, _ tr: Int) {
                    if tr == last { for p in ["q", "r", "b", "n"] { out.append(Self.uci(f, r, tf, tr) + p) } }
                    else { out.append(Self.uci(f, r, tf, tr)) }
                }
                if case .some(nil) = at(f, r + dir) {
                    add(f, r + dir)
                    if r == home, case .some(nil) = at(f, r + 2 * dir) { out.append(Self.uci(f, r, f, r + 2 * dir)) }
                }
                for df in [-1, 1] {
                    guard case .some(let target) = at(f + df, r + dir) else { continue }
                    if enemy(target) || enPassant == Self.idx(f + df, r + dir) { add(f + df, r + dir) }
                }
            case "n", "k":
                let steps = piece.lowercased() == "n"
                    ? [(1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1)]
                    : [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)]
                for (df, dr) in steps {
                    guard case .some(let target) = at(f + df, r + dr) else { continue }
                    if target == nil || enemy(target) { out.append(Self.uci(f, r, f + df, r + dr)) }
                }
            default:
                let kind = Character(piece.lowercased())
                var dirs: [(Int, Int)] = []
                if kind != "b" { dirs += [(1, 0), (-1, 0), (0, 1), (0, -1)] }
                if kind != "r" { dirs += [(1, 1), (1, -1), (-1, 1), (-1, -1)] }
                for (df, dr) in dirs {
                    var tf = f + df, tr = r + dr
                    while case .some(let target) = at(tf, tr) {
                        if target == nil { out.append(Self.uci(f, r, tf, tr)) }
                        else { if enemy(target) { out.append(Self.uci(f, r, tf, tr)) }; break }
                        tf += df; tr += dr
                    }
                }
            }
        }
        // Castling: king and rook at home, squares between empty, king does not pass through check.
        let rank = white ? 0 : 7
        let king: Character = white ? "K" : "k", rook: Character = white ? "R" : "r"
        if b[Self.idx(4, rank)] == king && !inCheck {
            func safe(_ f: Int) -> Bool { !ChessRules.attacked(f, rank, byWhite: !white, b) }
            if castling.contains(white ? "K" : "k"), b[Self.idx(7, rank)] == rook,
               b[Self.idx(5, rank)] == nil, b[Self.idx(6, rank)] == nil, safe(5), safe(6) {
                out.append(Self.uci(4, rank, 6, rank))
            }
            if castling.contains(white ? "\u{51}" : "q"), b[Self.idx(0, rank)] == rook,
               b[Self.idx(1, rank)] == nil, b[Self.idx(2, rank)] == nil, b[Self.idx(3, rank)] == nil, safe(3), safe(2) {
                out.append(Self.uci(4, rank, 2, rank))
            }
        }
        return out.filter { move in
            guard let after = ChessRules.play(move, on: b), let k = ChessRules.king(white: white, after) else { return false }
            return !ChessRules.attacked(k.0, k.1, byWhite: !white, after)
        }
    }

    func playing(_ move: String) -> ChessGame? {
        guard let after = ChessRules.play(move, on: squares) else { return nil }
        let c = Array(move)
        let from = Self.idx(ChessRules.fileLetters.firstIndex(of: c[0])!, c[1].wholeNumberValue! - 1)
        let to = Self.idx(ChessRules.fileLetters.firstIndex(of: c[2])!, c[3].wholeNumberValue! - 1)
        var next = self
        next.squares = after
        next.whiteToMove.toggle()
        next.moves.append(move)
        next.enPassant = nil
        if let piece = squares[from], piece.lowercased() == "p", abs(from - to) == 16 { next.enPassant = (from + to) / 2 }
        var rights = castling
        func drop(_ s: String) { rights.removeAll { s.contains($0) } }
        for square in [from, to] {
            switch square {
            case 60: drop("K\u{51}")
            case 4: drop("kq")
            case 63: drop("K")
            case 56: drop("\u{51}")
            case 7: drop("k")
            case 0: drop("q")
            default: break
            }
        }
        next.castling = rights
        return next
    }
}

/// Follows a game from photos. Instead of trusting the recognizer square by square, it asks which legal
/// move (or pair of moves) best explains what the camera sees. Misread squares that did not change hurt
/// every candidate equally, so they cancel out.
struct GameTracker: Sendable {
    enum Outcome {
        case unclear(String)
        case unchanged
        case waiting            // a move is likely; confirming on the next photo
        case moved([String])    // confirmed moves, in order
    }

    private(set) var game: ChessGame
    private(set) var history: [ChessGame] = []
    private var pending: [String]?
    private var pendingCount = 0
    private var pendingScore: Float = 0
    private var pendingMargin: Float = 0
    /// Running average of how well each square's reading matches the known position. Squares the camera
    /// keeps misreading (glare, a piece hidden behind another) count for less.
    private var agreement = [Float](repeating: 0, count: 64)
    private func weight(_ s: Int) -> Float { min(1, max(0.2, 1 + agreement[s] / 2.5)) }

    private mutating func learn(_ probs: [[Float]]) {
        for s in 0..<64 { agreement[s] = 0.7 * agreement[s] + 0.3 * Self.fit(probs[s], game.squares[s]) }
    }
    let confirmations: Int
    /// Cost of each recapture in a quick exchange: almost none (two unrelated moves cost 5). Recaptures are what
    /// players do without thinking, and the square they land on tells them apart from a single move.
    static let exchangePenalty: Float = 0.25

    /// A quiet piece move (not a pawn) one square along its file: what a misread tall piece looks like.
    static func depthShift(_ move: String, on position: ChessGame) -> Bool {
        let c = Array(move)
        guard c.count >= 4, c[0] == c[2], let fr = c[1].wholeNumberValue, let tr = c[3].wholeNumberValue, abs(fr - tr) == 1,
              let file = ChessRules.fileLetters.firstIndex(of: c[0]) else { return false }
        let from = ChessRules.index(file, fr - 1), to = ChessRules.index(file, tr - 1)
        guard let piece = position.squares[from], piece.lowercased() != "p" else { return false }
        return position.squares[to] == nil
    }

    /// The same side's previous move undone: the piece goes straight back.
    static func goesBack(_ move: String, after moves: [String]) -> Bool {
        guard moves.count >= 2 else { return false }
        return reversed(moves[moves.count - 2]) == String(move.prefix(4))
    }

    static func reversed(_ move: String) -> String { String(move.dropFirst(2).prefix(2) + move.prefix(2)) }

    /// A move sequence in which a piece goes out and straight back (a8a7 … a7a8) only fakes a pass.
    static func fakesPass(_ moves: [String]) -> Bool {
        moves.indices.dropFirst(2).contains { reversed(moves[$0 - 2]) == String(moves[$0].prefix(4)) }
    }
    private(set) var debug = ""

    init(game: ChessGame, confirmations: Int) {
        self.game = game
        self.confirmations = confirmations
    }

    mutating func undo() {
        guard let previous = history.popLast() else { return }
        game = previous
        pending = nil
    }

    mutating func replace(with newGame: ChessGame) {
        history.append(game)
        game = newGame
        pending = nil
        stale = 0
        lastResync = nil
    }

    /// Frames in a row in which the board differs from the game and no move explains it.
    var lostFrames: Int { stale }

    /// The move(s) currently being confirmed, if any.
    var pendingMoves: [String]? { pending }

    /// The re-read position, once the same one has been found twice in a row (see `resynced`).
    private var lastResync: [Character?]?

    /// Re-reads the position (see `caughtUp`); only answers when two attempts in a row agree.
    mutating func resynced() -> ChessGame? {
        // Only legal move sequences: guessing pieces onto squares created impossible positions on real frames.
        guard let candidate = caughtUp() else { lastResync = nil; return nil }
        defer { lastResync = candidate.squares }
        return lastResync == candidate.squares ? candidate : nil
    }

    private var lastRollback: Int?

    /// The board shows an earlier position of this game again: a misread move was accepted (the camera now sees
    /// the piece where it really is), or the players took moves back. Answers how many steps of `history` to go
    /// back, once two attempts in a row agree; nil otherwise.
    mutating func rolledBack() -> Int? {
        let observed = observedGroups
        var answer: Int?
        if observed.filter({ $0 >= 0 }).count >= 40, Self.groupMismatches(observed, game.squares) > 0 {
            for (k, position) in history.reversed().prefix(4).enumerated()
            where Self.groupMismatches(observed, position.squares) == 0 { answer = k + 1; break }
        }
        defer { lastRollback = answer }
        return answer != nil && lastRollback == answer ? answer : nil
    }

    /// Go back `steps` positions (see `rolledBack`).
    mutating func rewind(_ steps: Int) {
        for _ in 0..<steps { guard let previous = history.popLast() else { break }; game = previous }
        pending = nil
        stale = 0
        lastResync = nil
        lastRollback = nil
    }

    private static func groupMismatches(_ observed: [Int], _ squares: [Character?]) -> Int {
        var n = 0
        for s in 0..<64 where observed[s] >= 0 {
            let have = squares[s].map { $0.isUppercase ? 1 : 2 } ?? 0
            if have != observed[s] { n += 1 }
        }
        return n
    }

    /// The board's empty / white / black reading for each recently seen square (-1 = not seen).
    private var observedGroups: [Int] {
        (0..<64).map { s in
            let row = memory[s]
            guard row.count == 13 else { return -1 }
            let g = [row[0], row[1...6].reduce(0, +), row[7...12].reduce(0, +)]
            let best = g.indices.max { g[$0] < g[$1] }!
            return g[best] >= 0.75 ? best : -1   // only squares the camera is sure about
        }
    }

    /// Searches for up to 3 legal moves from the followed game that lead to what the camera shows
    /// (pruned: one move changes at most 4 squares). Legal play also settles which piece is which.
    private func caughtUp() -> ChessGame? {
        let observed = observedGroups
        guard observed.filter({ $0 >= 0 }).count >= 40 else { return nil }
        func mismatches(_ squares: [Character?]) -> Int {
            var n = 0
            for s in 0..<64 where observed[s] >= 0 {
                let have = squares[s].map { $0.isUppercase ? 1 : 2 } ?? 0
                if have != observed[s] { n += 1 }
            }
            return n
        }
        var found: [(game: ChessGame, plies: Int, fit: Float)] = []
        var nodes = 0
        func search(_ position: ChessGame, _ depth: Int, _ limit: Int, _ path: [String] = []) {
            nodes += 1
            guard nodes < 150_000 else { return }
            let wrong = mismatches(position.squares)
            if wrong == 0, depth > 0 {
                found.append((position, depth, Self.total(memory, position.squares)))
                return
            }
            guard depth < limit, wrong <= 4 * (limit - depth) else { return }
            for move in position.legalMoves() where !Self.fakesPass(path + [move]) {
                if let next = position.playing(move) { search(next, depth + 1, limit, path + [move]) }
            }
        }
        // Iterative deepening: the shortest explanation wins. At most 3 moves: longer "explanations"
        // of a confusing view were nonsense in real games.
        for limit in 1...3 where found.isEmpty && nodes < 150_000 {
            search(game, 0, limit)
        }
        return found.max { $0.fit < $1.fit }?.game
    }

    /// Fallback without move search: vanished pieces are placed on newly occupied squares of their colour.
    private func reassigned() -> ChessGame? {
        let seen = (0..<64).filter { memory[$0].count == 13 }
        guard seen.count >= 52 else { return nil }   // most of the board must have been seen recently
        func group(_ row: [Float]) -> Int {
            let g = [row[0], row[1...6].reduce(0, +), row[7...12].reduce(0, +)]
            return g.indices.max { g[$0] < g[$1] }!
        }
        var squares = game.squares
        var pool: [(piece: Character, from: Int)] = []
        var targets: [Int] = []
        for s in 0..<64 where memory[s].count == 13 {
            let observed = group(memory[s])
            let have = game.squares[s].map { $0.isUppercase ? 1 : 2 } ?? 0
            guard observed != have else { continue }
            if let piece = game.squares[s] { pool.append((piece, s)); squares[s] = nil }
            if observed != 0 { targets.append(s) }
        }
        guard !targets.isEmpty || !pool.isEmpty, targets.count <= 8 else { return nil }
        func cost(_ piece: Character, from: Int, to: Int) -> Float {
            let rank = 7 - to / 8
            if piece.lowercased() == "p", rank == 0 || rank == 7 { return 1000 }
            if piece.lowercased() == "b", (from % 8 + from / 8) % 2 != (to % 8 + to / 8) % 2 { return 1000 }
            let row = memory[to]
            let k = ChessQueriesRecognizer.classes.firstIndex(of: piece) ?? 0
            let group = piece.isUppercase ? row[1...6].reduce(0, +) : row[7...12].reduce(0, +)
            return -log((row[k] + 0.002) / (group + 0.012))
        }
        // Each target square gets the cheapest unused piece of its colour (most confident squares first).
        var used = Set<Int>()
        for t in targets.sorted(by: { (memory[$0].max() ?? 0) > (memory[$1].max() ?? 0) }) {
            let white = group(memory[t]) == 1
            let options = pool.indices.filter { !used.contains($0) && pool[$0].piece.isUppercase == white }
            guard let pick = options.min(by: { cost(pool[$0].piece, from: pool[$0].from, to: t) < cost(pool[$1].piece, from: pool[$1].from, to: t) }),
                  cost(pool[pick].piece, from: pool[pick].from, to: t) < 1000 else { return nil }
            used.insert(pick)
            squares[t] = pool[pick].piece
        }
        // A king can never be captured: if one has nowhere to go, the reading is wrong.
        for i in pool.indices where !used.contains(i) && pool[i].piece.lowercased() == "k" { return nil }
        // Whoever's pieces arrived on new squares moved last.
        let whiteArrived = targets.contains { squares[$0]?.isUppercase == true }
        let blackArrived = targets.contains { squares[$0]?.isUppercase == false }
        let whiteToMove = whiteArrived == blackArrived ? game.whiteToMove : blackArrived
        guard ChessRules.problem(squares, whiteToMove: whiteToMove) == nil else { return nil }
        let likely = ChessRules.likelyCastling(squares)
        var rights = ""
        if game.castling.contains("K") && likely.whiteKing { rights += "K" }
        if game.castling.contains("\u{51}") && likely.whiteQueen { rights += "\u{51}" }
        if game.castling.contains("k") && likely.blackKing { rights += "k" }
        if game.castling.contains("q") && likely.blackQueen { rights += "q" }
        var result = ChessGame(squares: squares, whiteToMove: whiteToMove, castling: rights, enPassant: nil)
        result.moves = game.moves
        return result.squares == game.squares ? nil : result
    }

    /// Squares where what the camera saw recently disagrees with the game being followed.
    var disagreeing: Set<Int> {
        Set((0..<64).filter { memory[$0].count == 13 && weight($0) > 0.5 && Self.mismatches([memory[$0]], [game.squares[$0]]) > 0 })
    }

    /// Log-likelihood that a square holds `piece`, from 13 class probabilities (empty, P N B R Q K, p n b r q k).
    /// Colour and occupancy carry most of the weight: they are what the model reads reliably.
    static func fit(_ p: [Float], _ piece: Character?) -> Float {
        guard p.count == 13 else { return 0 }   // square not seen in this frame
        let eps: Float = 0.002
        let empty = p[0], white = p[1...6].reduce(0, +), black = p[7...12].reduce(0, +)
        guard let piece else { return log(empty + eps) }
        let group = piece.isUppercase ? white : black
        guard let k = ChessQueriesRecognizer.classes.firstIndex(of: piece) else { return log(group + eps) }
        return log(group + eps) + 0.25 * log((p[k] + eps) / (group + eps))
    }

    static func total(_ probs: [[Float]], _ squares: [Character?]) -> Float {
        (0..<64).reduce(0) { $0 + fit(probs[$1], squares[$1]) }
    }

    /// How many squares disagree (empty / white / black) with a position.
    static func mismatches(_ probs: [[Float]], _ squares: [Character?]) -> Int {
        probs.indices.filter { s in
            let p = probs[s]
            guard p.count == 13 else { return false }
            let groups = [p[0], p[1...6].reduce(0, +), p[7...12].reduce(0, +)]
            let seen = groups.indices.max(by: { groups[$0] < groups[$1] })!
            let expected = squares[s].map { $0.isUppercase ? 1 : 2 } ?? 0
            return seen != expected
        }.count
    }

    private func delta(_ probs: [[Float]], from a: [Character?], to b: [Character?]) -> Float {
        var d: Float = 0
        for s in 0..<64 where a[s] != b[s] { d += weight(s) * (Self.fit(probs[s], b[s]) - Self.fit(probs[s], a[s])) }
        return d
    }

    /// Picks the orientation of the probabilities that best fits the current game (the recognizer may turn the board).
    func oriented(_ probs: [[Float]]) -> [[Float]] {
        let turned = Array(probs.reversed())
        return Self.total(turned, game.squares) > Self.total(probs, game.squares) + 4 ? turned : probs
    }

    /// What each square looked like recently (a running average of the frames that showed it). Squares out of
    /// view keep their last evidence, so a move seen in pieces across several glances still adds up.
    private var memory = [[Float]](repeating: [], count: 64)
    /// Frames in a row in which the board clearly differs from the followed game but no move explains it.
    private var stale = 0

    mutating func observe(_ raw: [[Float]]) -> Outcome {
        guard raw.count == 64, raw.filter({ $0.count == 13 }).count >= 12 else { return .unclear("Board not in view") }
        let frame = oriented(raw)
        let current = game.squares
        // A hand over the board or a bad grid: many squares disagree at once. Keep such frames out of memory.
        let jumbled = (0..<64).filter { weight($0) > 0.5 && Self.mismatches([frame[$0]], [current[$0]]) > 0 }.count
        if jumbled > 12 {
            pending = nil
            debug = "jumbled \(jumbled)"
            return .unclear("Can't see the board clearly")
        }
        for s in 0..<64 where frame[s].count == 13 {
            memory[s] = memory[s].count == 13 ? (0..<13).map { 0.35 * memory[s][$0] + 0.65 * frame[s][$0] } : frame[s]
        }
        let probs = memory
        var best: (moves: [String], score: Float, squares: [Character?])? = nil
        var second: Float = -.infinity
        func consider(_ moves: [String], _ squares: [Character?], penalty: Float) {
            let score = delta(probs, from: current, to: squares) - penalty
            if let b = best, score <= b.score {
                // Promotions to different pieces are near-identical; only count truly different squares.
                if b.squares.indices.contains(where: { (b.squares[$0] == nil) != (squares[$0] == nil) || b.squares[$0]?.isUppercase != squares[$0]?.isUppercase }) {
                    second = max(second, score)
                }
                return
            }
            if let b = best, b.squares.indices.contains(where: { (b.squares[$0] == nil) != (squares[$0] == nil) || b.squares[$0]?.isUppercase != squares[$0]?.isUppercase }) {
                second = max(second, b.score)
            }
            best = (moves, score, squares)
        }
        let firsts = game.legalMoves().compactMap { move in game.playing(move).map { (move, $0) } }
        for (move, after) in firsts { consider([move], after.squares, penalty: 0) }
        // Two moves between photos only when no single move explains the change well.
        var seconds: [([String], ChessGame)] = []
        if (best?.score ?? 0) <= 4 || (best?.score ?? 0) - second <= 2.5 {
            for (move, after) in firsts {
                for reply in after.legalMoves() {
                    guard let twice = after.playing(reply) else { continue }
                    consider([move, reply], twice.squares, penalty: 5)
                    if stale >= 6, stale % 4 == 2 { seconds.append(([move, reply], twice)) }
                }
            }
        }
        // Quick exchanges: a capture answered at once by a recapture on the same square (and maybe another),
        // all before the camera could confirm the first move. Very common and cheap to search (only captures
        // on that one square), so it runs on every frame and costs less than two unrelated moves.
        if (best?.score ?? 0) <= 4 || (best?.score ?? 0) - second <= 2.5 {
            func recaptures(_ moves: [String], _ position: ChessGame, on square: Substring) {
                guard moves.count < 4 else { return }
                for reply in position.legalMoves() where reply.dropFirst(2).prefix(2) == square {
                    guard let next = position.playing(reply) else { continue }
                    consider(moves + [reply], next.squares, penalty: Self.exchangePenalty * Float(moves.count))
                    recaptures(moves + [reply], next, on: square)
                }
            }
            for (move, after) in firsts { recaptures([move], after, on: move.dropFirst(2).prefix(2)) }
        }
        // Lost track for a while (a move was missed): also try three moves, so the game can catch up
        // (every 4th frame only: it is the expensive search).
        if stale >= 6, (best?.score ?? 0) <= 4 || (best?.score ?? 0) - second <= 2.5 {
            for (moves, position) in seconds {
                for third in position.legalMoves() where !Self.fakesPass(moves + [third]) {
                    if let next = position.playing(third) { consider(moves + [third], next.squares, penalty: 8) }
                }
            }
        }
        let explained = best.map { $0.score > 0 ? $0.squares : current } ?? current
        let bad = (0..<64).filter { weight($0) > 0.5 && Self.mismatches([probs[$0]], [explained[$0]]) > 0 }.count
        let differs = (0..<64).filter { weight($0) > 0.5 && Self.mismatches([probs[$0]], [current[$0]]) > 0 }.count
        debug = (best?.moves.joined(separator: "+") ?? "-") + String(format: " %.1f second %.1f bad %d stale %d", best?.score ?? 0, second, bad, stale)
        // Weak but consistent evidence (far ranks, dim light) still counts: it adds up over consecutive frames.
        // The evidence is already averaged over recent frames; a move must stay the clear favourite for a moment.
        guard let found = best, found.score > 3.5, found.score - second > 2 else {
            pending = nil
            stale = differs >= 2 ? stale + 1 : 0
            // Only learn the camera's quirks when nothing at all hints at a move.
            if (best?.score ?? 0) < 1, differs < 2 { learn(frame) }
            return .unchanged
        }
        if pending != found.moves { pending = found.moves; pendingCount = 0; pendingScore = 0; pendingMargin = 0 }
        pendingCount += 1
        pendingScore += min(found.score, 12)
        pendingMargin += min(found.score - second, 8)
        // A tall piece seen one square further or nearer on its file is the camera's most common illusion (its head
        // covers the next square; real games: a queen on d2 "moved" to d3 while the player was thinking, then back).
        // Such quiet moves, and a piece going straight back where it came from, need a slightly longer look (~1 s more).
        let shy = found.moves.count == 1 && (Self.depthShift(found.moves[0], on: game) || Self.goesBack(found.moves[0], after: game.moves))
        guard pendingCount >= confirmations + min(found.moves.count - 1, 1) + (shy ? 2 : 0),
              pendingScore >= (shy ? 18 : 11), pendingMargin >= (shy ? 11 : 7) else { return .waiting }
        stale = 0
        history.append(game)
        for move in found.moves { if let next = game.playing(move) { game = next } }
        pending = nil
        return .moved(found.moves)
    }

    /// After a take-back: no move search, only whether the given squares now look like the followed game.
    /// nil = board not seen clearly. Cheap, so the app stays smooth while the pieces are put back.
    mutating func settle(_ raw: [[Float]], watching: [Int]) -> Bool? {
        guard raw.count == 64, raw.filter({ $0.count == 13 }).count >= 12 else { return nil }
        let frame = oriented(raw)
        let jumbled = (0..<64).filter { weight($0) > 0.5 && Self.mismatches([frame[$0]], [game.squares[$0]]) > 0 }.count
        guard jumbled <= 16 else { return nil }
        for s in 0..<64 where frame[s].count == 13 {
            memory[s] = memory[s].count == 13 ? (0..<13).map { 0.35 * memory[s][$0] + 0.65 * frame[s][$0] } : frame[s]
        }
        pending = nil
        stale = 0
        let seen = watching.filter { frame[$0].count == 13 }
        guard seen.count >= watching.count - 1 else { return false }
        return seen.allSatisfy { Self.mismatches([memory[$0]], [game.squares[$0]]) == 0 }
    }

    /// Turns a plain reading (screen boards) into class probabilities.
    static func probabilities(squares: [Character?], uncertain: Set<Int>) -> [[Float]] {
        (0..<64).map { s in
            let sure: Float = uncertain.contains(s) ? 0.6 : 0.94
            var row = [Float](repeating: (1 - sure) / 12, count: 13)
            row[ChessQueriesRecognizer.classes.firstIndex(of: squares[s]) ?? 0] = sure
            return row
        }
    }
}
