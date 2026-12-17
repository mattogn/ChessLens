import Foundation
import UIKit

/// All recorded games, saved as JSON files on the phone (Documents/games).
@MainActor
final class GameLibrary: ObservableObject {
    static let shared = GameLibrary()
    @Published private(set) var games: [GameRecord] = []

    private let folder: URL = {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("games")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    init() { load() }

    func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        games = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(GameRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    func save(_ game: GameRecord) {
        TrainingFrames.relabel(game.id, fens: game.line.positions.map(\.fen))
        if let index = games.firstIndex(where: { $0.id == game.id }) { games[index] = game } else { games.insert(game, at: 0) }
        if let data = try? JSONEncoder().encode(game) {
            try? data.write(to: folder.appendingPathComponent(game.id.uuidString + ".json"), options: .atomic)
        }
    }

    /// The last game deleted from Games, while it can still be brought back (about 5 s).
    @Published private(set) var lastDeleted: GameRecord?
    private var undoToken = UUID()

    /// `undoable`: the game disappears at once but can be brought back with `undoDelete()` for a few seconds
    /// (its training photos are only removed after that).
    func delete(_ game: GameRecord, undoable: Bool = false) {
        games.removeAll { $0.id == game.id }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(game.id.uuidString + ".json"))
        guard undoable else { TrainingFrames.discard(game.id); return }
        commitDelete()
        lastDeleted = game
        let token = UUID()
        undoToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.undoToken == token else { return }
            self.commitDelete()
        }
    }

    func undoDelete() {
        guard let game = lastDeleted else { return }
        undoToken = UUID()
        lastDeleted = nil
        save(game)
        games.sort { $0.date > $1.date }
    }

    /// The undo time is over: the deleted game's training photos go too.
    private func commitDelete() {
        guard let game = lastDeleted else { return }
        lastDeleted = nil
        if self.game(game.id) == nil { TrainingFrames.discard(game.id) }
    }

    func game(_ id: UUID) -> GameRecord? { games.first { $0.id == id } }

    func toggleFavorite(_ game: GameRecord) {
        guard var g = self.game(game.id) else { return }
        g.favorite = !g.isFavorite
        save(g)
    }
}

/// Engine review of a whole game: every position analysed briefly, winning chances for White.
enum GameReviewer {
    static func winChance(_ r: EngineResult, whiteToMove: Bool) -> Double {
        var cp: Double
        if let mate = r.mate { cp = mate > 0 ? 10000 : -10000 } else { cp = r.centipawns ?? 0 }
        if r.move == nil && r.mate == nil && r.centipawns == nil { cp = 0 }
        if !whiteToMove { cp = -cp }
        let c = max(-1500, min(1500, cp))
        return 50 + 50 * (2 / (1 + exp(-0.00368208 * c)) - 1)
    }

    static func review(_ game: GameRecord, millis: Int = 250, progress: @MainActor (Double) -> Void) async -> GameRecord {
        let line = game.line
        var chances: [Double] = [], best: [String?] = []
        for (i, position) in line.positions.enumerated() {
            if position.legalMoves().isEmpty {
                chances.append(position.inCheck ? (position.whiteToMove ? 0 : 100) : 50); best.append(nil)
            } else if let r = try? await StockfishService.shared.bestMove(fen: position.fen, millis: millis) {
                chances.append(winChance(r, whiteToMove: position.whiteToMove)); best.append(r.move)
            } else {
                chances.append(chances.last ?? 50); best.append(nil)
            }
            await progress(Double(i + 1) / Double(line.positions.count))
        }
        var out = game
        out.review = chances
        out.reviewBest = best
        out.reviewDepthMillis = millis
        return out
    }
}

/// A printable scoresheet (A4 PDF): header, then the moves in numbered columns.
enum Scoresheet {
    static func pdf(for game: GameRecord) -> URL? {
        let line = game.line
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(game.fileName + ".pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        let serif = UIFont(descriptor: UIFont.systemFont(ofSize: 22).fontDescriptor.withDesign(.serif)!, size: 22)
        let small = UIFont.systemFont(ofSize: 9, weight: .medium)
        let body = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        let ink = UIColor(white: 0.1, alpha: 1), muted = UIColor(white: 0.45, alpha: 1), rule = UIColor(white: 0.82, alpha: 1)
        do {
            try renderer.writePDF(to: url) { context in
                var rows: [(String, String, String)] = []
                let whiteFirst = line.start.whiteToMove
                var ply = 0
                var number = 1
                if !whiteFirst, !line.san.isEmpty { rows.append(("1", "…", line.san[0])); ply = 1; number = 2 }
                while ply < line.san.count {
                    rows.append((String(number), line.san[ply], ply + 1 < line.san.count ? line.san[ply + 1] : ""))
                    ply += 2; number += 1
                }
                let perColumn = 40, columns = 2
                let perPage = perColumn * columns
                let pages = max(1, Int(ceil(Double(rows.count) / Double(perPage))))
                for p in 0..<pages {
                    context.beginPage()
                    var y: CGFloat = 48
                    ("ChessLens scoresheet" as NSString).draw(at: CGPoint(x: 48, y: y), withAttributes: [.font: serif, .foregroundColor: ink])
                    y += 36
                    let fields = [("White", game.white), ("Black", game.black), ("Event", game.event), ("Date", GameRecord.pgnDate.string(from: game.date)),
                                  ("Round", game.round), ("Result", game.result)]
                    for (i, field) in fields.enumerated() {
                        let x: CGFloat = i % 2 == 0 ? 48 : 320
                        if i > 0 && i % 2 == 0 { y += 26 }
                        (field.0.uppercased() as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: small, .foregroundColor: muted])
                        (field.1.isEmpty ? "—" : field.1 as NSString).draw(at: CGPoint(x: x, y: y + 11), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: ink])
                    }
                    y += 40
                    if !game.isStandardStart {
                        ("Started from FEN " + game.startFEN as NSString).draw(at: CGPoint(x: 48, y: y), withAttributes: [.font: small, .foregroundColor: muted])
                        y += 16
                    }
                    let top = y
                    for c in 0..<columns {
                        let x0 = 48 + CGFloat(c) * 255
                        for r in 0..<perColumn {
                            let i = p * perPage + c * perColumn + r
                            let yy = top + CGFloat(r) * 16.5
                            let path = UIBezierPath(rect: CGRect(x: x0, y: yy + 15.5, width: 240, height: 0.5)); rule.setFill(); path.fill()
                            guard i < rows.count else { continue }
                            (rows[i].0 as NSString).draw(at: CGPoint(x: x0, y: yy + 2), withAttributes: [.font: body, .foregroundColor: muted])
                            (rows[i].1 as NSString).draw(at: CGPoint(x: x0 + 34, y: yy + 2), withAttributes: [.font: body, .foregroundColor: ink])
                            (rows[i].2 as NSString).draw(at: CGPoint(x: x0 + 134, y: yy + 2), withAttributes: [.font: body, .foregroundColor: ink])
                        }
                    }
                    ("Recorded with ChessLens · page \(p + 1) of \(pages)" as NSString)
                        .draw(at: CGPoint(x: 48, y: 806), withAttributes: [.font: small, .foregroundColor: muted])
                }
            }
            return url
        } catch { return nil }
    }
}
