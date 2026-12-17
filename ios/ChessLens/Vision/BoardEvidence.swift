import Foundation
import CoreGraphics
import simd

/// One frame of a real board: the inner-corner lattice (one unit per square) and the detected pieces.
struct GridObservation: Sendable {
    let toLattice: Homography
    let toImage: Homography
    let lo: SIMD2<Int>
    let hi: SIMD2<Int>
    let width: Double
    let height: Double
    let pieces: [PhysicalRecognizer.Detection]
}

/// Turns a GridObservation into per-square evidence for one choice of board window and orientation.
/// Squares that are out of view get no evidence ([]): the game being followed remembers them.
struct BoardEvidence {
    let rows: [[Float]]          // 64 squares in BoardPosition order; [] = not seen; else 13 class probabilities
    let centers: [CGPoint]       // square centres in normalised image coordinates (BoardPosition order)
    let outline: [CGPoint]
    let fit: Float

    var visible: Int { rows.filter { !$0.isEmpty }.count }

    /// The 8 ways the board can lie on the lattice: (i, j) lattice cell -> (file, rank).
    private static func place(_ i: Int, _ j: Int, _ sym: Int) -> (Int, Int) {
        switch sym {
        case 0: return (i, j)
        case 1: return (7 - i, j)
        case 2: return (i, 7 - j)
        case 3: return (7 - i, 7 - j)
        case 4: return (j, i)
        case 5: return (7 - j, i)
        case 6: return (j, 7 - i)
        default: return (7 - j, 7 - i)
        }
    }

    /// ChessCam class order b k n p q r B K N P Q R -> ChessQueries class index (1...12).
    private static let classMap = [9, 12, 8, 7, 11, 10, 3, 6, 2, 1, 5, 4]

    static func make(_ obs: GridObservation, uo: Int, vo: Int, sym: Int) -> (rows: [[Float]], centers: [CGPoint]) {
        var rows = [[Float]](repeating: [], count: 64)
        var centers = [CGPoint](repeating: .zero, count: 64)
        let lo = obs.lo, hi = obs.hi
        func row(empty: Float, white: Float, black: Float, scores: [Float]?) -> [Float] {
            var r = [Float](repeating: 0, count: 13)
            r[0] = empty
            let ws = scores.map { Array($0[6..<12]) } ?? [Float](repeating: 1, count: 6)
            let bs = scores.map { Array($0[0..<6]) } ?? [Float](repeating: 1, count: 6)
            let wsum = max(1e-6, ws.reduce(0, +)), bsum = max(1e-6, bs.reduce(0, +))
            for t in 0..<6 {
                r[classMap[6 + t]] = white * (0.5 / 6 + 0.5 * ws[t] / wsum)
                r[classMap[t]] = black * (0.5 / 6 + 0.5 * bs[t] / bsum)
            }
            return r
        }
        for i in 0..<8 {
            for j in 0..<8 {
                let u = Double(uo - 1 + i) + 0.5, v = Double(vo - 1 + j) + 0.5
                let c = obs.toImage.apply(Pt(u, v))
                let (f, r) = place(i, j, sym)
                let k = (7 - r) * 8 + f
                if c.x.isFinite, c.y.isFinite { centers[k] = CGPoint(x: c.x / obs.width, y: c.y / obs.height) }
                guard c.x >= 0, c.x < obs.width, c.y >= 0, c.y < obs.height,
                      u >= Double(lo.x) - 1.5, u <= Double(hi.x) + 1.5, v >= Double(lo.y) - 1.5, v <= Double(hi.y) + 1.5 else { continue }
                rows[k] = row(empty: 0.92, white: 0.04, black: 0.04, scores: nil)
            }
        }
        for d in obs.pieces {
            let g = obs.toLattice.apply(d.base)
            // Points near the horizon map to huge lattice coordinates: skip them (Int() would trap).
            guard g.x.isFinite, g.y.isFinite, abs(g.x) < 1000, abs(g.y) < 1000 else { continue }
            let i = Int((g.x - Double(uo - 1)).rounded(.down)), j = Int((g.y - Double(vo - 1)).rounded(.down))
            guard (0..<8).contains(i), (0..<8).contains(j) else { continue }
            let (f, r) = place(i, j, sym)
            let k = (7 - r) * 8 + f
            let conf = min(0.96, 0.55 + (d.scores.max() ?? 0))
            let white = d.scores[6..<12].reduce(0, +), black = d.scores[0..<6].reduce(0, +)
            let total = max(1e-6, white + black)
            let candidate = row(empty: 1 - conf, white: conf * white / total, black: conf * black / total, scores: d.scores)
            if rows[k].isEmpty || rows[k][0] > candidate[0] { rows[k] = candidate }
        }
        return (rows, centers)
    }

    /// The board window and orientation that best agree with a known position.
    /// The grid candidate, board window and orientation that best agree with a known position.
    static func best(_ candidates: [GridObservation], matching squares: [Character?]) -> BoardEvidence? {
        candidates.map { best($0, matching: squares) }.max { $0.fit < $1.fit }
    }

    static func best(_ obs: GridObservation, matching squares: [Character?]) -> BoardEvidence {
        var best: BoardEvidence?
        let lo = obs.lo, hi = obs.hi
        guard hi.x - lo.x <= 8, hi.y - lo.y <= 8 else {
            return BoardEvidence(rows: [[Float]](repeating: [], count: 64), centers: [], outline: [], fit: -.infinity)
        }
        for uo in (min(hi.x - 6, lo.x) - 1)...(max(hi.x - 6, lo.x) + 1) {
            for vo in (min(hi.y - 6, lo.y) - 1)...(max(hi.y - 6, lo.y) + 1) {
                for sym in 0..<8 {
                    let made = make(obs, uo: uo, vo: vo, sym: sym)
                    // Log-likelihood plus a reward per square seen, so a grid that sees little does not win by default.
                    var fit: Float = 0
                    for k in 0..<64 where !made.rows[k].isEmpty { fit += GameTracker.fit(made.rows[k], squares[k]) + 1 }
                    if let b = best, fit <= b.fit { continue }
                    let corners = [Pt(Double(uo - 1), Double(vo - 1)), Pt(Double(uo + 7), Double(vo - 1)),
                                   Pt(Double(uo + 7), Double(vo + 7)), Pt(Double(uo - 1), Double(vo + 7))]
                        .map { obs.toImage.apply($0) }.map { CGPoint(x: $0.x / obs.width, y: $0.y / obs.height) }
                    best = BoardEvidence(rows: made.rows, centers: made.centers, outline: corners, fit: fit)
                }
            }
        }
        return best!
    }
}
