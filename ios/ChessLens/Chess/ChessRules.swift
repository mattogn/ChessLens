import Foundation

/// Minimal rules needed to keep Stockfish safe and to describe its move out loud.
/// Squares use BoardPosition order (a8 = 0 ... h1 = 63); file 0...7 = a...h, rank 0...7 = 1...8.
enum ChessRules {
    static let fileLetters: [Character] = Array("abcdefgh")

    static func index(_ file: Int, _ rank: Int) -> Int { (7 - rank) * 8 + file }

    static func attacked(_ file: Int, _ rank: Int, byWhite: Bool, _ b: [Character?]) -> Bool {
        func at(_ f: Int, _ r: Int) -> Character? {
            (0..<8).contains(f) && (0..<8).contains(r) ? b[index(f, r)] : nil
        }
        func mine(_ symbol: Character) -> Character { byWhite ? Character(symbol.uppercased()) : symbol }
        let pawnRank = byWhite ? rank - 1 : rank + 1
        if at(file - 1, pawnRank) == mine("p") || at(file + 1, pawnRank) == mine("p") { return true }
        let knight = [(1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1)]
        for (df, dr) in knight where at(file + df, rank + dr) == mine("n") { return true }
        for df in -1...1 {
            for dr in -1...1 where !(df == 0 && dr == 0) && at(file + df, rank + dr) == mine("k") { return true }
        }
        let rays: [(Int, Int, Character)] = [(1, 0, "r"), (-1, 0, "r"), (0, 1, "r"), (0, -1, "r"),
                                             (1, 1, "b"), (1, -1, "b"), (-1, 1, "b"), (-1, -1, "b")]
        for (df, dr, kind) in rays {
            var f = file + df, r = rank + dr
            while (0..<8).contains(f) && (0..<8).contains(r) {
                if let p = b[index(f, r)] {
                    if p == mine(kind) || p == mine("q") { return true }
                    break
                }
                f += df
                r += dr
            }
        }
        return false
    }

    static func king(white: Bool, _ b: [Character?]) -> (Int, Int)? {
        let target: Character = white ? "K" : "k"
        guard let i = b.firstIndex(where: { $0 == target }) else { return nil }
        return (i % 8, 7 - i / 8)
    }

    /// Returns a problem description, or nil when Stockfish can safely analyse the position.
    static func problem(_ b: [Character?], whiteToMove: Bool) -> String? {
        let whiteKings = b.filter { $0 == "K" }.count, blackKings = b.filter { $0 == "k" }.count
        if whiteKings != 1 || blackKings != 1 {
            return "The board needs exactly one white king and one black king. Tap a square to fix it."
        }
        for file in 0..<8 {
            for rank in [0, 7] {
                if let p = b[index(file, rank)], p == "P" || p == "p" {
                    return "There is a pawn on the first or last rank. Tap it to fix the board."
                }
            }
        }
        let white = b.compactMap { $0 }.filter { $0.isUppercase }, black = b.compactMap { $0 }.filter { $0.isLowercase }
        if white.count > 16 || black.count > 16 || white.filter({ $0 == "P" }).count > 8 || black.filter({ $0 == "p" }).count > 8 {
            return "Too many pieces were detected. Check the board and remove extras."
        }
        if let k = king(white: !whiteToMove, b), attacked(k.0, k.1, byWhite: whiteToMove, b) {
            return "The side that is not to move is in check, which is impossible. Check whose turn it is or fix the board."
        }
        return nil
    }

    /// Castling rights implied by kings and rooks still on their starting squares.
    static func likelyCastling(_ b: [Character?]) -> (whiteKing: Bool, whiteQueen: Bool, blackKing: Bool, blackQueen: Bool) {
        let wk = b[index(4, 0)] == "K", bk = b[index(4, 7)] == "k"
        return (wk && b[index(7, 0)] == "R", wk && b[index(0, 0)] == "R",
                bk && b[index(7, 7)] == "r", bk && b[index(0, 7)] == "r")
    }

    static func pieceWord(_ piece: Character) -> String {
        switch Character(piece.lowercased()) {
        case "k": return "King"
        case "q": return "Queen"
        case "r": return "Rook"
        case "b": return "Bishop"
        case "n": return "Knight"
        default: return "Pawn"
        }
    }

    static func spoken(_ file: Int, _ rank: Int) -> String {
        String(fileLetters[file]).uppercased() + " " + String(rank + 1)
    }

    /// Plays a UCI move on a copy of the board (castling, promotion, en passant included).
    static func play(_ uci: String, on b: [Character?]) -> [Character?]? {
        let c = Array(uci)
        guard c.count >= 4, let ff = fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue,
              (1...8).contains(fr), (1...8).contains(tr) else { return nil }
        var next = b
        let from = index(ff, fr - 1), to = index(tf, tr - 1)
        guard let piece = next[from] else { return nil }
        let kind = Character(piece.lowercased())
        if kind == "p" && ff != tf && next[to] == nil { next[index(tf, fr - 1)] = nil }
        if kind == "k" && abs(tf - ff) == 2 {
            let rookFrom = index(tf > ff ? 7 : 0, fr - 1), rookTo = index(tf > ff ? 5 : 3, fr - 1)
            next[rookTo] = next[rookFrom]
            next[rookFrom] = nil
        }
        next[to] = c.count >= 5 ? (piece.isUppercase ? Character(c[4].uppercased()) : c[4]) : piece
        next[from] = nil
        return next
    }

    /// Short algebraic notation for display (e.g. "Nf3", "exd5", "O-O", "e8=Q"); no disambiguation or check marks.
    static func short(_ uci: String, on b: [Character?]) -> String {
        let c = Array(uci)
        guard c.count >= 4, let ff = fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue,
              (1...8).contains(fr), (1...8).contains(tr), let piece = b[index(ff, fr - 1)] else { return uci }
        let kind = Character(piece.lowercased())
        if kind == "k" && abs(tf - ff) == 2 { return tf > ff ? "O-O" : "O-O-O" }
        let capture = b[index(tf, tr - 1)] != nil || (kind == "p" && ff != tf)
        var text = kind == "p" ? (capture ? String(fileLetters[ff]) : "") : String(piece.uppercased())
        if capture { text += "x" }
        text += String(fileLetters[tf]) + String(tr)
        if c.count >= 5 { text += "=" + String(c[4]).uppercased() }
        return text
    }

    /// Plain-language move for text-to-speech, e.g. "Knight G 1 to F 3. Check."
    static func describe(_ uci: String, on b: [Character?], mateIn: Int?) -> String {
        let c = Array(uci)
        guard c.count >= 4, let ff = fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue,
              (1...8).contains(fr), (1...8).contains(tr), let piece = b[index(ff, fr - 1)] else { return uci }
        let kind = Character(piece.lowercased())
        var text: String
        if kind == "k" && abs(tf - ff) == 2 {
            text = tf > ff ? "Castle kingside." : "Castle queenside."
        } else {
            let capture = b[index(tf, tr - 1)] != nil || (kind == "p" && ff != tf)
            text = pieceWord(piece) + " " + spoken(ff, fr - 1) + (capture ? " takes " : " to ") + spoken(tf, tr - 1) + "."
            if c.count >= 5 { text += " Promote to " + pieceWord(c[4]).lowercased() + "." }
        }
        if mateIn == 1 {
            text += " Checkmate."
        } else if let after = play(uci, on: b), let k = king(white: !piece.isUppercase, after),
                  attacked(k.0, k.1, byWhite: piece.isUppercase, after) {
            text += " Check."
        }
        return text
    }
}
