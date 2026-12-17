import Foundation

/// Standard algebraic notation (SAN) and PGN, as used on scoresheets, Lichess and chess.com.
extension ChessGame {
    private static func parse(_ uci: String) -> (ff: Int, fr: Int, tf: Int, tr: Int, promo: Character?)? {
        let c = Array(uci)
        guard c.count >= 4, let ff = ChessRules.fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = ChessRules.fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue,
              (1...8).contains(fr), (1...8).contains(tr) else { return nil }
        return (ff, fr - 1, tf, tr - 1, c.count >= 5 ? c[4] : nil)
    }

    /// SAN for a legal move in this position, e.g. "Nbd7", "exd5", "O-O", "e8=Q+", "Qh7#".
    func san(_ uci: String) -> String {
        guard let m = Self.parse(uci), let piece = squares[ChessRules.index(m.ff, m.fr)], let next = playing(uci) else { return uci }
        let kind = Character(piece.lowercased())
        let to = String(ChessRules.fileLetters[m.tf]) + String(m.tr + 1)
        var text: String
        if kind == "k" && abs(m.tf - m.ff) == 2 {
            text = m.tf > m.ff ? "O-O" : "O-O-O"
        } else {
            let capture = squares[ChessRules.index(m.tf, m.tr)] != nil || (kind == "p" && m.ff != m.tf)
            if kind == "p" {
                text = (capture ? String(ChessRules.fileLetters[m.ff]) + "x" : "") + to
                if let promo = m.promo { text += "=" + String(promo).uppercased() }
            } else {
                text = String(piece).uppercased()
                // Another piece of the same kind that can also reach the target square.
                let rivals = legalMoves().compactMap { other -> (Int, Int)? in
                    guard other != uci, let o = Self.parse(other), o.tf == m.tf, o.tr == m.tr,
                          squares[ChessRules.index(o.ff, o.fr)] == piece, !(o.ff == m.ff && o.fr == m.fr) else { return nil }
                    return (o.ff, o.fr)
                }
                if !rivals.isEmpty {
                    if !rivals.contains(where: { $0.0 == m.ff }) { text += String(ChessRules.fileLetters[m.ff]) }
                    else if !rivals.contains(where: { $0.1 == m.fr }) { text += String(m.fr + 1) }
                    else { text += String(ChessRules.fileLetters[m.ff]) + String(m.fr + 1) }
                }
                if capture { text += "x" }
                text += to
            }
        }
        if next.inCheck { text += next.legalMoves().isEmpty ? "#" : "+" }
        return text
    }

    /// The legal move with this SAN (tolerant of missing +/#), for PGN import or manual entry.
    func move(forSAN san: String) -> String? {
        let clean = san.trimmingCharacters(in: CharacterSet(charactersIn: "+#!? "))
        return legalMoves().first { self.san($0).trimmingCharacters(in: CharacterSet(charactersIn: "+#")) == clean }
    }
}

/// A recorded game replayed from its start: SAN for every move, and the positions in between.
struct GameLine {
    let start: ChessGame
    let uci: [String]
    let san: [String]
    let positions: [ChessGame]   // positions[i] is the position before move i; positions.last is the final one

    init(startFEN: String, moves: [String]) {
        let start = ChessGame(fen: startFEN) ?? .start
        var position = start
        var san: [String] = [], played: [String] = [], positions = [start]
        for move in moves {
            guard let next = position.playing(move) else { break }
            san.append(position.san(move))
            played.append(move)
            position = next
            positions.append(next)
        }
        self.start = start; self.uci = played; self.san = san; self.positions = positions
    }

    var final: ChessGame { positions.last ?? start }

    /// "1-0", "0-1", "1/2-1/2" when the game ended on the board (mate or stalemate), otherwise nil.
    var boardResult: String? {
        guard final.legalMoves().isEmpty else { return nil }
        if final.inCheck { return final.whiteToMove ? "0-1" : "1-0" }
        return "1/2-1/2"
    }

    /// Move number and side for ply i, e.g. "12." or "12…".
    func label(_ ply: Int) -> String {
        let whiteFirst = start.whiteToMove
        let index = ply + (whiteFirst ? 0 : 1)
        let number = index / 2 + startNumber
        return index % 2 == 0 ? "\(number)." : "\(number)…"
    }

    private var startNumber: Int { 1 }

    /// Movetext: "1. e4 e5 2. Nf3 Nc6 …" (a game starting with Black to move gets "1... ").
    func movetext(result: String) -> String {
        var parts: [String] = []
        let whiteFirst = start.whiteToMove
        for (ply, move) in san.enumerated() {
            let index = ply + (whiteFirst ? 0 : 1)
            if index % 2 == 0 { parts.append("\(index / 2 + 1). " + move) }
            else if ply == 0 { parts.append("\(index / 2 + 1)... " + move) }
            else { parts.append(move) }
        }
        parts.append(result)
        // Wrap at 80 columns like most PGN writers.
        var lines: [String] = [], line = ""
        for part in parts {
            if line.count + part.count + 1 > 80 { lines.append(line); line = part } else { line += line.isEmpty ? part : " " + part }
        }
        if !line.isEmpty { lines.append(line) }
        return lines.joined(separator: "\n")
    }
}
