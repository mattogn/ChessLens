import Foundation
import AppKit

/// Every game from the phone, kept on the Mac:
///  - ~/Library/Application Support/ChessLens/games/<id>.json   (the records, as on the phone)
///  - ~/Documents/ChessLens/Games/<date-players-id>.pgn          (one PGN per game, updated while it is recorded)
///  - ~/Documents/ChessLens/All games.pgn                        (everything in one file, for Lichess studies or ChessBase)
@MainActor
final class Library: ObservableObject {
    @Published private(set) var games: [GameRecord] = []
    @Published private(set) var lastChange: Date?
    let training = TrainingStore()

    let support: URL
    let pgnFolder: URL
    private var jsonFolder: URL { support.appendingPathComponent("games") }
    private var deletedFolder: URL { support.appendingPathComponent("deleted") }
    private let hiddenKey = "ChessLens.hiddenGames"
    private var hidden: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: hiddenKey) }
    }
    private var allPGNTask: Task<Void, Never>?

    init() {
        let fm = FileManager.default
        support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ChessLens")
        pgnFolder = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ChessLens/Games")
        for url in [support.appendingPathComponent("games"), support.appendingPathComponent("deleted"), pgnFolder] {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        load()
    }

    var documentsFolder: URL { pgnFolder.deletingLastPathComponent() }
    var allGamesURL: URL { documentsFolder.appendingPathComponent("All games.pgn") }

    func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: jsonFolder, includingPropertiesForKeys: nil)) ?? []
        games = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(GameRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    func game(_ id: UUID?) -> GameRecord? { id.flatMap { id in games.first { $0.id == id } } }

    static func pgnName(_ game: GameRecord) -> String { game.fileName + "-" + game.id.uuidString.prefix(4) + ".pgn" }
    func pgnURL(_ game: GameRecord) -> URL { pgnFolder.appendingPathComponent(Self.pgnName(game)) }

    /// New or changed games from the phone.
    func upsert(_ incoming: [GameRecord]) {
        let hidden = self.hidden
        var changed = false
        for game in incoming where !hidden.contains(game.id.uuidString) {
            let old = self.game(game.id)
            guard old != game else { continue }
            if let old, Self.pgnName(old) != Self.pgnName(game) { try? FileManager.default.removeItem(at: pgnURL(old)) }
            if let data = try? JSONEncoder().encode(game) {
                try? data.write(to: jsonFolder.appendingPathComponent(game.id.uuidString + ".json"), options: .atomic)
            }
            try? game.pgn.write(to: pgnURL(game), atomically: true, encoding: .utf8)
            if let index = games.firstIndex(where: { $0.id == game.id }) { games[index] = game } else { games.append(game) }
            changed = true
        }
        guard changed else { return }
        games.sort { $0.date > $1.date }
        lastChange = Date()
        writeAllGames()
    }

    /// Deleted on the phone: gone here too (the record is kept in Application Support/ChessLens/deleted, the PGN goes to the Bin).
    func removedOnPhone(_ id: UUID) { remove(id, hide: false) }

    /// Deleted on the Mac: also stays away when the phone sends its games again.
    func delete(_ game: GameRecord) { remove(game.id, hide: true) }

    private func remove(_ id: UUID, hide: Bool) {
        guard let game = game(id) else { return }
        let fm = FileManager.default
        let json = jsonFolder.appendingPathComponent(id.uuidString + ".json")
        try? fm.removeItem(at: deletedFolder.appendingPathComponent(id.uuidString + ".json"))
        try? fm.moveItem(at: json, to: deletedFolder.appendingPathComponent(id.uuidString + ".json"))
        try? fm.trashItem(at: pgnURL(game), resultingItemURL: nil)
        games.removeAll { $0.id == id }
        if hide { hidden.insert(id.uuidString) }
        lastChange = Date()
        writeAllGames()
    }

    private func writeAllGames() {
        allPGNTask?.cancel()
        let text = games.sorted { $0.date < $1.date }.map(\.pgn).joined(separator: "\n")
        let url = allGamesURL
        allPGNTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Training photos and their labels, copied from the phone into the repo where tools/improve.sh looks for them
/// (research/alldata/phone/train-games). Same layout as on the phone: <game id>/<time>.jpg + .txt, "confirmed".
@MainActor
final class TrainingStore: ObservableObject {
    @Published private(set) var games = 0
    @Published private(set) var confirmed = 0
    @Published private(set) var photos = 0
    @Published private(set) var lastFile: Date?
    private var countTask: Task<Void, Never>?

    static let repoKey = "ChessLens.repo"
    /// The ChessLens project folder (set by build.sh at build time; can be changed in Settings).
    var repo: URL? {
        let path = UserDefaults.standard.string(forKey: Self.repoKey) ?? (Bundle.main.object(forInfoDictionaryKey: "ChessLensRepo") as? String)
        guard let path, FileManager.default.fileExists(atPath: path + "/tools/improve.sh") else { return nil }
        return URL(fileURLWithPath: path)
    }

    var root: URL {
        if let repo { return repo.appendingPathComponent("research/alldata/phone/train-games") }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ChessLens/train-games")
    }

    init() { recount() }

    /// From the phone's list ("<id>/<name>|<mtime>"), the files this Mac doesn't have yet (or has an older copy of).
    func missing(_ entries: [String]) -> [String] {
        let fm = FileManager.default
        let root = self.root
        return entries.compactMap { entry in
            let parts = entry.split(separator: "|", maxSplits: 1).map(String.init)
            guard let path = parts.first, let safe = LinkFrame.safePath(path) else { return nil }
            let remote = Int(parts.count > 1 ? parts[1] : "0") ?? 0
            let url = root.appendingPathComponent(safe.folder).appendingPathComponent(safe.name)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  let date = attributes[.modificationDate] as? Date else { return path }
            return Int(date.timeIntervalSince1970) == remote ? nil : path
        }
    }

    @discardableResult
    func write(_ header: LinkFileHeader, data: Data) -> Bool {
        guard let safe = LinkFrame.safePath(header.path) else { return false }
        let fm = FileManager.default
        let dir = root.appendingPathComponent(safe.folder)
        let url = dir.appendingPathComponent(safe.name)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: header.modified.rounded(.down))], ofItemAtPath: url.path)
        } catch { return false }
        lastFile = Date()
        countTask?.cancel()
        countTask = Task { try? await Task.sleep(nanoseconds: 1_000_000_000); if !Task.isCancelled { recount() } }
        return true
    }

    func recount() {
        let fm = FileManager.default
        var g = 0, c = 0, p = 0
        for folder in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where UUID(uuidString: folder) != nil {
            let names = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
            g += 1
            if names.contains("confirmed") { c += 1 }
            p += names.filter { $0.hasSuffix(".jpg") }.count
        }
        games = g; confirmed = c; photos = p
    }

    /// Runs tools/improve.sh in Terminal (phone plugged in for the final install and tests).
    func improve() {
        guard let repo else { return }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("ChessLens-improve.command")
        let text = "#!/bin/bash\ncd \"\(repo.path)\" && tools/improve.sh\necho\nread -n 1 -s -r -p 'Done. Press any key to close.'\n"
        try? text.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }
}
