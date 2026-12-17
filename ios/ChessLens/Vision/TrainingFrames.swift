import UIKit

/// Your own games teach your own recognition model. While a game is recorded, a couple of camera frames of every
/// settled position are kept (Documents/train-games/<game id>/, same format as the live log: .jpg + "FEN | unchanged | ply N").
/// Labels follow the saved game: when moves are corrected on the Games tab, every frame is relabelled from the
/// corrected moves. Only games you confirm as recorded correctly are used (tools/improve.sh on the Mac).
/// Nothing is uploaded; the frames stay on this phone until the Mac copies them.
enum TrainingFrames {
    static let key = "ChessLens.learnFromGames"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
    static let keepGames = 40

    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("train-games")
    }
    static func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

    static func count(_ id: UUID) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder(id).path)) ?? []).filter { $0.hasSuffix(".jpg") }.count
    }
    static func isConfirmed(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: folder(id).appendingPathComponent("confirmed").path)
    }

    /// Keeps one full frame of a settled position (`ply` = moves played so far in the recorded game).
    static func save(_ box: ImageBox, game id: UUID, ply: Int, fen: String) {
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let dir = folder(id)
            let fresh = !fm.fileExists(atPath: dir.path)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let name = formatter.string(from: Date())
            guard let jpeg = box.image.jpegData(compressionQuality: 0.85) else { return }
            try? jpeg.write(to: dir.appendingPathComponent(name + ".jpg"))
            try? (fen + " | unchanged | ply " + String(ply)).write(to: dir.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            if fresh { prune() }
        }
    }

    /// The game's moves changed (recorded, taken back or corrected): relabel every frame from the saved moves.
    /// Frames of positions that are no longer in the game are removed.
    static func relabel(_ id: UUID, fens: [String]) {
        guard FileManager.default.fileExists(atPath: folder(id).path) else { return }
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let dir = folder(id)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".txt") {
                let txt = dir.appendingPathComponent(name)
                guard let line = try? String(contentsOf: txt, encoding: .utf8),
                      let ply = line.components(separatedBy: "| ply ").last.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { continue }
                if ply < fens.count {
                    let fixed = fens[ply] + " | unchanged | ply " + String(ply)
                    if fixed != line { try? fixed.write(to: txt, atomically: true, encoding: .utf8) }
                } else {
                    try? fm.removeItem(at: txt)
                    try? fm.removeItem(at: txt.deletingPathExtension().appendingPathExtension("jpg"))
                }
            }
        }
    }

    static func confirm(_ id: UUID) {
        try? Data().write(to: folder(id).appendingPathComponent("confirmed"))
    }
    static func discard(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Keeps the newest games only, so the phone does not fill up.
    private static func prune() {
        let fm = FileManager.default
        let dirs = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .sorted { ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
        for old in dirs.dropFirst(keepGames) { try? fm.removeItem(at: old) }
    }
}
