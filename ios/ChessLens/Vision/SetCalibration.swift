import Foundation

/// On-device adaptation to the user's own board and pieces (the Teach step).
/// From photos of a known position it learns how the detector's 13-class readings
/// (empty, P N B R Q K, p n b r q k) relate to what is really on each square, and corrects later readings with it.
struct SetCalibration: Codable, Sendable {
    /// counts[t][k]: summed reading of class k on squares whose true class is t. Starts as a strong identity prior.
    var counts: [[Double]] = (0..<13).map { t in (0..<13).map { $0 == t ? 4 : 0.02 } }
    var photos = 0

    static let key = "ChessLens.calibration"

    static func load() -> SetCalibration {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(SetCalibration.self, from: data) else { return SetCalibration() }
        return saved
    }

    func save() { if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) } }

    static func reset() { UserDefaults.standard.removeObject(forKey: key) }

    static func classIndex(_ piece: Character?) -> Int {
        guard let piece else { return 0 }
        return ChessQueriesRecognizer.classes.firstIndex(of: piece) ?? 0
    }

    mutating func learn(rows: [[Float]], truth: [Character?]) {
        for s in 0..<64 where rows[s].count == 13 {
            let t = Self.classIndex(truth[s])
            for k in 0..<13 { counts[t][k] += Double(rows[s][k]) }
        }
        photos += 1
    }

    /// How strongly the learned correction is trusted (grows with the number of photos).
    private var weight: Double { min(0.65, 0.2 * Double(photos)) }

    /// Corrected class probabilities. For each class k the detector reports, the learned share of squares that
    /// really held class t when it reported k: P(true t | read k). The reading is mapped through that table and
    /// blended with the raw reading (more trust with more photos).
    func apply(_ rows: [[Float]]) -> [[Float]] {
        guard photos > 0 else { return rows }
        var given = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 13)   // given[k][t]
        for k in 0..<13 {
            let total = (0..<13).reduce(0.0) { $0 + counts[$1][k] }
            for t in 0..<13 { given[k][t] = counts[t][k] / max(1e-9, total) }
        }
        let a = weight
        return rows.map { p in
            guard p.count == 13 else { return p }
            var out = [Float](repeating: 0, count: 13)
            for t in 0..<13 {
                var mapped = 0.0
                for k in 0..<13 { mapped += Double(p[k]) * given[k][t] }
                out[t] = Float((1 - a) * Double(p[t]) + a * mapped)
            }
            return out
        }
    }
}
