import Foundation

/// Openings Stockfish can steer into in Play vs Stockfish: its side follows the main line while you stay in it.
struct Opening: Identifiable, Hashable {
    let id: String
    let name: String
    let line: [String]     // SAN, from the starting position

    static let any = Opening(id: "any", name: "Any opening", line: [])

    static let all: [Opening] = [
        any,
        Opening(id: "italian", name: "Italian Game", line: "e4 e5 Nf3 Nc6 Bc4 Bc5 c3 Nf6 d3 d6 O-O O-O".words),
        Opening(id: "ruy", name: "Ruy Lopez", line: "e4 e5 Nf3 Nc6 Bb5 a6 Ba4 Nf6 O-O Be7 Re1 b5 Bb3 d6 c3 O-O".words),
        Opening(id: "scotch", name: "Scotch Game", line: "e4 e5 Nf3 Nc6 d4 exd4 Nxd4 Nf6 Nxc6 bxc6 e5 Qe7".words),
        Opening(id: "kingsgambit", name: "King's Gambit", line: "e4 e5 f4 exf4 Nf3 g5 h4 g4 Ne5 Nf6".words),
        Opening(id: "najdorf", name: "Sicilian Najdorf", line: "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 a6 Be3 e5".words),
        Opening(id: "dragon", name: "Sicilian Dragon", line: "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 g6 Be3 Bg7 f3 O-O".words),
        Opening(id: "french", name: "French Defence", line: "e4 e6 d4 d5 Nc3 Nf6 Bg5 Be7 e5 Nfd7 Bxe7 Qxe7".words),
        Opening(id: "carokann", name: "Caro-Kann Defence", line: "e4 c6 d4 d5 Nc3 dxe4 Nxe4 Bf5 Ng3 Bg6 h4 h6".words),
        Opening(id: "scandi", name: "Scandinavian Defence", line: "e4 d5 exd5 Qxd5 Nc3 Qa5 d4 Nf6 Nf3 c6".words),
        Opening(id: "pirc", name: "Pirc Defence", line: "e4 d6 d4 Nf6 Nc3 g6 f4 Bg7 Nf3 O-O".words),
        Opening(id: "qgd", name: "Queen's Gambit Declined", line: "d4 d5 c4 e6 Nc3 Nf6 Bg5 Be7 e3 O-O Nf3 h6".words),
        Opening(id: "qga", name: "Queen's Gambit Accepted", line: "d4 d5 c4 dxc4 Nf3 Nf6 e3 e6 Bxc4 c5 O-O a6".words),
        Opening(id: "slav", name: "Slav Defence", line: "d4 d5 c4 c6 Nf3 Nf6 Nc3 dxc4 a4 Bf5 e3 e6".words),
        Opening(id: "kid", name: "King's Indian Defence", line: "d4 Nf6 c4 g6 Nc3 Bg7 e4 d6 Nf3 O-O Be2 e5".words),
        Opening(id: "nimzo", name: "Nimzo-Indian Defence", line: "d4 Nf6 c4 e6 Nc3 Bb4 e3 O-O Bd3 d5 Nf3 c5".words),
        Opening(id: "london", name: "London System", line: "d4 d5 Bf4 Nf6 e3 e6 Nf3 c5 c3 Nc6 Nbd2 Bd6".words),
        Opening(id: "english", name: "English Opening", line: "c4 e5 Nc3 Nf6 g3 d5 cxd5 Nxd5 Bg2 Nb6".words),
    ]

    /// A line from your repertoire (Learn → Play it on my board): Stockfish plays its side of it.
    nonisolated(unsafe) static var custom: Opening?

    static func named(_ id: String) -> Opening {
        if let custom, custom.id == id { return custom }
        return all.first { $0.id == id } ?? any
    }

    /// The engine's next book move, if the game so far (SAN) is still on this line.
    func next(after played: [String], in position: ChessGame) -> String? {
        guard played.count < line.count, zip(played, line).allSatisfy({ strip($0) == strip($1) }) else { return nil }
        return position.move(forSAN: line[played.count])
    }

    /// Whether the game left the line (and where), for the status text.
    func stillInBook(_ played: [String]) -> Bool {
        played.count <= line.count && zip(played, line).allSatisfy { strip($0) == strip($1) }
    }

    private func strip(_ san: String) -> String { san.trimmingCharacters(in: CharacterSet(charactersIn: "+#")) }
}

private extension String {
    var words: [String] { split(separator: " ").map(String.init) }
}
