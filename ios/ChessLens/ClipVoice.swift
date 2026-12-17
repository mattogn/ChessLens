import Foundation
import AVFoundation

/// Natural-sounding voices: every phrase ChessLens says was pre-rendered with Kokoro-82M (Apache-2.0)
/// and is played back clip by clip ("They played" · "Knight G 8" · "to F 6." · "Inaccuracy." …).
/// Anything not covered (rare messages) falls back to the system voice.
@MainActor
final class ClipVoice {
    let name: String
    private let index: [String: String]       // phrase -> file name (without extension)
    private let fixed: [String]               // phrases matched by prefix, longest first
    private static var cache: [String: ClipVoice] = [:]

    static func named(_ name: String) -> ClipVoice? {
        if let voice = cache[name] { return voice }
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        let voice = ClipVoice(name: name, index: index)
        cache[name] = voice
        return voice
    }

    private init(name: String, index: [String: String]) {
        self.name = name
        self.index = index
        fixed = index.keys.sorted { $0.count > $1.count }
    }

    /// The clips that say `text`, or nil if some part has no clip.
    func clips(for text: String) -> [URL]? {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var names: [String] = []
        let move = /^(King|Queen|Rook|Bishop|Knight|Pawn) ([A-H]) ([1-8]) (to|takes) ([A-H]) ([1-8])\./
        while true {
            rest = rest.drop { $0 == " " }
            if rest.isEmpty { break }
            if let m = rest.prefixMatch(of: move),
               let from = index["\(m.1) \(m.2) \(m.3)"], let to = index["\(m.4) \(m.5) \(m.6)."] {
                names += [from, to]
                rest = rest[m.range.upperBound...]
                continue
            }
            guard let phrase = fixed.first(where: { rest.hasPrefix($0) }), let file = index[phrase] else { return nil }
            names.append(file)
            rest = rest.dropFirst(phrase.count)
        }
        let urls = names.compactMap { Bundle.main.url(forResource: $0, withExtension: "m4a") }
        return urls.count == names.count && !urls.isEmpty ? urls : nil
    }
}
