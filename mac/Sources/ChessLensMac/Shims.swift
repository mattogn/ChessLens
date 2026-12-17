import Foundation

// The iPhone's chess files (linked in Shared/) mention two vision types; the Mac needs only these bits of them.

enum LensError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case let .message(text): return text }
    }
}

enum ChessQueriesRecognizer {
    static let classes: [Character?] = [nil, "P", "N", "B", "R", "\u{51}", "K", "p", "n", "b", "r", "q", "k"]
}

extension BoardPosition {
    init(squares: [Character?]) { self.squares = squares }
}
