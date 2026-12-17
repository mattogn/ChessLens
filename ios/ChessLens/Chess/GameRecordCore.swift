import Foundation


/// One recorded game: the start position, every move (UCI), the PGN header and, once reviewed, the engine's view.
struct GameRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var white = ""
    var black = ""
    var event = "Casual game"
    var site = ""
    var round = ""
    var timeControl = ""
    var result = "*"                 // "1-0", "0-1", "1/2-1/2" or "*"
    var startFEN = ChessGame.start.fen
    var moves: [String] = []         // UCI
    var mySide = "w"
    var finished = false
    /// Engine review: white's winning chance (0...100) before each move and after the last, and the best move per position.
    var review: [Double]?
    var reviewBest: [String?]?
    var reviewDepthMillis: Int?
    /// Starred in the Games list.
    var favorite: Bool?

    var line: GameLine { GameLine(startFEN: startFEN, moves: moves) }
    var isStandardStart: Bool { startFEN.split(separator: " ").first == ChessGame.start.fen.split(separator: " ").first }

    var title: String { whiteName + " – " + blackName }
    /// Player names for display: an empty name on your side is "You".
    var whiteName: String { white.isEmpty ? (mySide == "w" ? "You" : "White") : white }
    var blackName: String { black.isEmpty ? (mySide == "b" ? "You" : "Black") : black }
    var isFavorite: Bool { favorite ?? false }
    var movesText: String {
        let n = (moves.count + 1) / 2
        return n == 0 ? "No moves" : n == 1 ? "1 move" : "\(n) moves"
    }
    /// Result in words, from your side when you played.
    var resultText: String {
        switch result {
        case "1-0": return "1–0"
        case "0-1": return "0–1"
        case "1/2-1/2": return "½–½"
        default: return "Ongoing"
        }
    }

    // MARK: PGN

    var pgn: String {
        let line = self.line
        let date = Self.pgnDate.string(from: self.date)
        var tags: [(String, String)] = [
            ("Event", event.isEmpty ? "?" : event), ("Site", site.isEmpty ? "?" : site), ("Date", date),
            ("Round", round.isEmpty ? "-" : round), ("White", white.isEmpty ? "?" : white), ("Black", black.isEmpty ? "?" : black),
            ("Result", result),
        ]
        if !timeControl.isEmpty { tags.append(("TimeControl", timeControl)) }
        if !isStandardStart { tags += [("SetUp", "1"), ("FEN", startFEN)] }
        tags.append(("Annotator", "ChessLens"))
        let header = tags.map { "[\($0.0) \"\($0.1.replacingOccurrences(of: "\"", with: "'"))\"]" }.joined(separator: "\n")
        return header + "\n\n" + line.movetext(result: result) + "\n"
    }

    var fileName: String {
        let stamp = Self.fileDate.string(from: date)
        let who = [white, black].map { $0.isEmpty ? "" : $0 }.filter { !$0.isEmpty }.joined(separator: "-")
        let safe = who.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        return "ChessLens-" + stamp + (safe.isEmpty ? "" : "-" + safe)
    }

    /// Opens the game on Lichess's analysis board (no account needed).
    var lichessURL: URL? {
        let text = line.movetext(result: "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if isStandardStart {
            var allowed = CharacterSet.urlPathAllowed; allowed.remove(charactersIn: "#?+")
            return URL(string: "https://lichess.org/analysis/pgn/" + (text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))
        }
        let fen = line.final.fen.replacingOccurrences(of: " ", with: "_")
        return URL(string: "https://lichess.org/analysis/standard/" + (fen.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""))
    }

    func writePGN() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName + ".pgn")
        do { try pgn.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }

    static let pgnDate: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy.MM.dd"; return f }()
    static let fileDate: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmm"; return f }()

    // MARK: Review

    /// Lichess-style move labels from the review (nil where not reviewed or fine).
    func grades() -> [String?] {
        guard let review, review.count == line.san.count + 1 else { return Array(repeating: nil, count: line.san.count) }
        let whiteFirst = line.start.whiteToMove
        return (0..<line.san.count).map { ply in
            let whiteMoved = (ply % 2 == 0) == whiteFirst
            let before = whiteMoved ? review[ply] : 100 - review[ply]
            let after = whiteMoved ? review[ply + 1] : 100 - review[ply + 1]
            if let best = reviewBest?[ply], best == line.uci[ply] { return "Best" }
            switch before - after {
            case ..<10: return nil
            case ..<20: return "Inaccuracy"
            case ..<30: return "Mistake"
            default: return "Blunder"
            }
        }
    }

    /// Average centipawn-free accuracy proxy per side: share of moves that were not inaccuracies or worse.
    func summary() -> (white: [String: Int], black: [String: Int]) {
        var w: [String: Int] = [:], b: [String: Int] = [:]
        let whiteFirst = line.start.whiteToMove
        for (ply, grade) in grades().enumerated() {
            guard let grade, grade != "Best" else { continue }
            if (ply % 2 == 0) == whiteFirst { w[grade, default: 0] += 1 } else { b[grade, default: 0] += 1 }
        }
        return (w, b)
    }
}
