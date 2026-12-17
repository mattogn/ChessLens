import Foundation

struct BoardPosition {
    // Canonical order: a8...h8, a7...h7, ..., a1...h1. Display rotation never changes FEN.
    var squares: [Character?] = Array(repeating: nil, count: 64)
    static let symbols: [Character: String] = ["K":"♔", "Q":"♕", "R":"♖", "B":"♗", "N":"♘", "P":"♙",
                                                "k":"♚", "q":"♛", "r":"♜", "b":"♝", "n":"♞", "p":"♟"]
    static let choices: [Character] = Array("KQRBNPkqrbnp")

    init(boardFEN: String) throws {
        let rows = boardFEN.split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { throw LensError.message("Recognition returned an invalid board: expected eight ranks.") }
        var parsed: [Character?] = []
        for row in rows {
            var rank: [Character?] = []
            for character in row {
                if let count = character.wholeNumberValue, (1...8).contains(count) {
                    rank += Array(repeating: nil, count: count)
                } else if Self.symbols[character] != nil { rank.append(character) }
                else { throw LensError.message("Recognition returned an invalid piece.") }
            }
            guard rank.count == 8 else { throw LensError.message("Recognition returned an invalid rank.") }
            parsed += rank
        }
        squares = parsed
    }

    var boardFEN: String {
        (0..<8).map { row in
            var result = "", empty = 0
            for index in (row * 8)..<(row * 8 + 8) {
                if let piece = squares[index] {
                    if empty > 0 { result += String(empty); empty = 0 }
                    result.append(piece)
                } else { empty += 1 }
            }
            if empty > 0 { result += String(empty) }
            return result
        }.joined(separator: "/")
    }

    var hasBothKings: Bool {
        squares.filter { $0 == "K" }.count == 1 && squares.filter { $0 == "k" }.count == 1
    }

    /// Asset catalog image for a piece (cburnett set): wK, bQ, ...
    static func assetName(_ piece: Character) -> String {
        (piece.isUppercase ? "w" : "b") + piece.uppercased()
    }

    static func name(_ index: Int) -> String {
        "\(Array("abcdefgh")[index % 8])\(8 - index / 8)"
    }

    static func pieceName(_ piece: Character?) -> String {
        guard let piece else { return "empty" }
        let names: [Character: String] = ["k":"king", "q":"queen", "r":"rook", "b":"bishop", "n":"knight", "p":"pawn"]
        return "\(piece.isUppercase ? "White" : "Black") \(names[Character(piece.lowercased())] ?? "piece")"
    }
}
