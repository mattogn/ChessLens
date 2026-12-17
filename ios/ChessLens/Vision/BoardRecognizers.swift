import Foundation
import CoreGraphics
import simd

/// What one image says about the board.
struct BoardReading: Sendable {
    /// 64 squares (a1 = 0 ... h8 = 63) x 12 classes in PieceClasses.symbols order. Physical boards only.
    var scores: [[Float]]
    /// Squares in BoardPosition order (a8 ... h1).
    var squares: [Character?]
    /// Indices (BoardPosition order) the models were unsure about.
    var uncertain: Set<Int>
    /// Board outline in normalised image coordinates.
    var outline: [CGPoint]
    /// Centre of every square in the photo (normalised, BoardPosition order), for on-photo labels.
    var centers: [CGPoint] = []
    /// How sure the model is about each square (0...1, BoardPosition order).
    var confidence: [Float] = []
}

enum PieceClasses {
    static let symbols: [Character] = Array("bknpqrBKNPQR")

    /// Turns per-square class scores into pieces. Enforces exactly one king of each colour
    /// (the detector often confuses kings and queens), never adding other pieces by assumption.
    static func decide(_ scores: [[Float]], threshold: Float = 0.3) -> (squares: [Character?], uncertain: Set<Int>) {
        var board = [Character?](repeating: nil, count: 64)
        var unsure = Set<Int>()
        for sq in 0..<64 {
            let row = scores[sq]
            guard let best = row.indices.max(by: { row[$0] < row[$1] }) else { continue }
            let top = row[best]
            let second = row.enumerated().filter { $0.offset != best }.map { $0.element }.max() ?? 0
            if top >= threshold { board[sq] = symbols[best] }
            if (top >= 0.12 && top < 0.55) || (top >= threshold && top - second < 0.15) { unsure.insert(sq) }
        }
        for king in [Character("K"), Character("k")] {
            guard let ci = symbols.firstIndex(of: king) else { continue }
            let found = (0..<64).filter { board[$0] == king }
            if found.count > 1, let keep = found.max(by: { scores[$0][ci] < scores[$1][ci] }) {
                for sq in found where sq != keep {
                    var alt = scores[sq]
                    alt[ci] = 0
                    if let other = alt.indices.max(by: { alt[$0] < alt[$1] }) { board[sq] = symbols[other] }
                    unsure.insert(sq)
                }
            } else if found.isEmpty, let best = (0..<64).max(by: { scores[$0][ci] < scores[$1][ci] }), scores[best][ci] > 0.02 {
                board[best] = king
                unsure.insert(best)
            }
        }
        var ordered = [Character?](repeating: nil, count: 64)
        var uncertain = Set<Int>()
        for sq in 0..<64 {
            let index = (7 - sq / 8) * 8 + sq % 8
            ordered[index] = board[sq]
            if unsure.contains(sq) { uncertain.insert(index) }
        }
        return (ordered, uncertain)
    }
}

/// Physical (3D) boards: ChessCam's LeYOLO piece detector plus its grid-corner detector.
/// The board is found automatically from the 7x7 inner grid corners; no tapping needed.
final class PhysicalRecognizer: @unchecked Sendable {
    nonisolated(unsafe) static var trace: ((String) -> Void)?
    private let pieces: OrtModel
    private let xcorners: OrtModel

    init() throws {
        pieces = try OrtModel(resource: "chesscam_pieces")
        xcorners = try OrtModel(resource: "chesscam_xcorners")
    }

    private struct Output {
        let n: Int
        let v: [Float]
        func at(_ c: Int, _ i: Int) -> Double { Double(v[c * n + i]) }
    }

    private func infer(_ model: OrtModel, _ image: RGBAImage, _ box: CGRect, channels: Int) throws -> Output {
        let crop = box.intersection(image.bounds).integral
        guard crop.width >= 16, crop.height >= 16 else { return Output(n: 0, v: []) }
        let lb = image.letterbox(crop: crop, width: 480, height: 288)
        var v = try model.run(lb.tensor, shape: [1, 3, 288, 480])
        let n = v.count / channels
        let x0 = Double(crop.minX), y0 = Double(crop.minY)
        for i in 0..<n {
            v[i] = Float((Double(v[i]) - lb.padX) / lb.scale + x0)
            v[n + i] = Float((Double(v[n + i]) - lb.padY) / lb.scale + y0)
            v[2 * n + i] = Float(Double(v[2 * n + i]) / lb.scale)
            v[3 * n + i] = Float(Double(v[3 * n + i]) / lb.scale)
        }
        return Output(n: n, v: v)
    }

    private func gridPoints(_ image: RGBAImage, _ box: CGRect) throws -> [Pt] {
        let out = try infer(xcorners, image, box, channels: 5)
        var candidates: [(Pt, Double)] = []
        for i in 0..<out.n where out.at(4, i) >= 0.25 {
            candidates.append((Pt(out.at(0, i), out.at(1, i)), out.at(4, i)))
        }
        candidates.sort { $0.1 > $1.1 }
        let radius = 0.006 * Double(max(min(box.width, CGFloat(image.width)), min(box.height, CGFloat(image.height))))
        var kept: [Pt] = []
        for (p, _) in candidates where kept.allSatisfy({ simd_distance($0, p) > radius }) { kept.append(p) }
        return kept
    }

    /// Finds the homography taking image points onto an integer lattice (one unit per square).
    private func fitGrid(_ pts: [Pt]) -> (Homography, [SIMD2<Int>])? {
        let n = pts.count
        guard n >= 10 else { return nil }
        let unit = [Pt(0, 0), Pt(1, 0), Pt(1, 1), Pt(0, 1)]
        var best: (Int, Homography)?
        for i in 0..<n {
            let p = pts[i]
            let neighbours = (0..<n).filter { $0 != i }.sorted { simd_distance(p, pts[$0]) < simd_distance(p, pts[$1]) }.prefix(4)
            let nb = Array(neighbours)
            for x in 0..<nb.count {
                for y in (x + 1)..<nb.count {
                    let pa = pts[nb[x]], pb = pts[nb[y]]
                    let da = simd_distance(p, pa), db = simd_distance(p, pb)
                    let ea = pa - p, eb = pb - p
                    if abs(ea.x * eb.y - ea.y * eb.x) < 0.3 * da * db { continue }
                    let c = pa + pb - p
                    guard let k = pts.indices.min(by: { simd_distance(pts[$0], c) < simd_distance(pts[$1], c) }),
                          simd_distance(pts[k], c) <= 0.35 * min(da, db),
                          let h = Homography.fit([p, pa, pts[k], pb], unit) else { continue }
                    var inliers = 0
                    for q in pts {
                        let g = h.apply(q)
                        if max(abs(g.x - g.x.rounded()), abs(g.y - g.y.rounded())) < 0.2 { inliers += 1 }
                    }
                    if best == nil || inliers > best!.0 { best = (inliers, h) }
                }
            }
        }
        guard let found = best, found.0 >= 10 else { return nil }
        var h = found.1
        func lattice(_ h: Homography) -> ([Pt], [Pt]) {
            var src: [Pt] = [], dst: [Pt] = []
            for q in pts {
                let g = h.apply(q)
                guard g.x.isFinite, g.y.isFinite, abs(g.x) < 1000, abs(g.y) < 1000 else { continue }
                let r = Pt(g.x.rounded(), g.y.rounded())
                if max(abs(g.x - r.x), abs(g.y - r.y)) < 0.25 { src.append(q); dst.append(r) }
            }
            return (src, dst)
        }
        for _ in 0..<3 {
            let (src, dst) = lattice(h)
            guard src.count >= 8, let refit = Homography.fit(src, dst) else { break }
            h = refit
        }
        let (_, dst) = lattice(h)
        guard dst.count >= 10 else { return nil }
        return (h, dst.map { SIMD2<Int>(Int($0.x), Int($0.y)) })
    }

    /// Picks which 7 consecutive lattice lines are the board's inner lines.
    private func window(_ values: [Int], _ anchors: [Double]) -> Int {
        guard let lo = values.min(), let hi = values.max() else { return 0 }
        let candidates: [Int] = hi - lo <= 6 ? Array((hi - 6)...lo) : Array(lo...(hi - 6))
        var best: (Int, Int, Double, Int)?
        for o in candidates {
            let inside = values.filter { $0 >= o && $0 <= o + 6 }.count
            let onBoard = anchors.filter { $0 > Double(o - 1) && $0 < Double(o + 7) }.count
            let centred = -abs(Double(o + 3) - Double(lo + hi) / 2)
            if let b = best, (inside, onBoard, centred) <= (b.0, b.1, b.2) { continue }
            best = (inside, onBoard, centred, o)
        }
        return best?.3 ?? lo
    }

    /// Board grid candidates plus piece detections for one frame, without deciding which side is which:
    /// the caller picks the grid, board window and orientation that best fit the game it is following.
    func observe(_ image: RGBAImage) throws -> [GridObservation] { try observe(image, hint: nil).fits }

    /// `hint`: where the board was in the previous frame. When the board is found there again, the whole-picture
    /// searches are skipped (3 model runs instead of 9), which roughly triples the frame rate during Live.
    func observe(_ image: RGBAImage, hint: CGRect?) throws -> (fits: [GridObservation], region: CGRect?) {
        let w = Double(image.width), hgt = Double(image.height)
        typealias Fit = (Homography, [SIMD2<Int>])
        var fits: [Fit] = []
        func add(_ box: CGRect) throws {
            guard let f = try fitGrid(gridPoints(image, box)), f.0.inverse != nil else { return }
            // The board's inner corners span 7 x 7 lattice points; a wider spread means stray points were included.
            let xs = f.1.map { $0.x }, ys = f.1.map { $0.y }
            guard xs.max()! - xs.min()! <= 8, ys.max()! - ys.min()! <= 8 else { return }
            fits.append(f)
        }
        var whole: [Detection] = []
        var quick = false
        if let hint {
            // Head movement between frames is small: look a little wider than last time.
            try add(hint.insetBy(dx: -0.12 * hint.width, dy: -0.12 * hint.height))
            quick = (fits.first?.1.count ?? 0) >= 16
            if !quick { fits.removeAll() }
        }
        if !quick {
            Self.trace?("obs: full")
            try add(image.bounds)
            Self.trace?("obs: bands")
            // Far-away boards: also look in the lower, middle and upper bands of the picture.
            for (top, bottom) in [(0.25, 1.0), (0.35, 0.9), (0.15, 0.75)] {
                try add(CGRect(x: 0, y: top * hgt, width: w, height: (bottom - top) * hgt))
            }
            Self.trace?("obs: detect whole")
            whole = try detect(image, image.bounds)
            Self.trace?("obs: pieces box \(whole.count)")
            if whole.count >= 2 {
                let xs = whole.map { $0.base.x }, ys = whole.map { $0.base.y }
                let m = 0.5 * max(xs.max()! - xs.min()!, ys.max()! - ys.min()!) + 50
                try add(CGRect(x: xs.min()! - m, y: ys.min()! - m, width: xs.max()! - xs.min()! + 2 * m, height: ys.max()! - ys.min()! + 2 * m))
            }
        }
        func extent(_ ints: [SIMD2<Int>]) -> (SIMD2<Int>, SIMD2<Int>) {
            (SIMD2(ints.map { $0.x }.min()!, ints.map { $0.y }.min()!), SIMD2(ints.map { $0.x }.max()!, ints.map { $0.y }.max()!))
        }
        func box(_ toImage: Homography, _ lo: Pt, _ hi: Pt) -> CGRect? {
            let q = [Pt(lo.x, lo.y), Pt(hi.x, lo.y), Pt(hi.x, hi.y), Pt(lo.x, hi.y)].map { toImage.apply($0) }
            let xs = q.map { $0.x }, ys = q.map { $0.y }
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max(),
                  [x0, x1, y0, y1].allSatisfy({ $0.isFinite }), x1 - x0 < 4 * w, y1 - y0 < 4 * hgt else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        Self.trace?("obs: zoom, fits \(fits.count)")
        // Zoomed-in second pass on the best first guess, for sharper and more corners (not needed on the quick path:
        // the hint region already is zoomed in).
        var boardRegion: CGRect?
        if let top = fits.max(by: { $0.1.count < $1.1.count }), let toImage = top.0.inverse {
            let (lo, hi) = extent(top.1)
            if let region = box(toImage, Pt(Double(hi.x - 8), Double(hi.y - 8)), Pt(Double(lo.x + 8), Double(lo.y + 8))) {
                let zoom = CGRect(x: region.minX - 0.05 * region.width, y: region.minY - 0.15 * region.height,
                                  width: region.width * 1.1, height: region.height * 1.2)
                boardRegion = zoom.intersection(image.bounds)
                if !quick { try add(zoom) }
            }
        }
        guard let largest = fits.max(by: { $0.1.count < $1.1.count }), let largestInverse = largest.0.inverse else { return ([], nil) }
        Self.trace?("obs: pieces")
        // Pieces (independent of the grid): zoomed on the board, or the whole picture if that finds more.
        var found = whole
        let (lo, hi) = extent(largest.1)
        if let region = box(largestInverse, Pt(Double(lo.x) - 1.5, Double(lo.y) - 1.5), Pt(Double(hi.x) + 1.5, Double(hi.y) + 1.5)) {
            let zoomed = try detect(image, CGRect(x: region.minX, y: region.minY - 0.3 * region.height,
                                                  width: region.width, height: region.height * 1.35))
            if zoomed.count > found.count { found = zoomed }
            // The far half separately: a wide, short crop fills the detector's input, so the small
            // far-side pieces get about 1.5x more pixels. Merge, keeping the most confident box per piece.
            let halfHeight = region.height / 2
            let farBox = CGRect(x: region.minX, y: region.minY - 0.3 * halfHeight, width: region.width, height: halfHeight * 1.4)
            let far = try detect(image, farBox)
            // A piece cut by the bottom of this crop has its box ending too high: its base would land a rank
            // further away (real games: a queen on d2 read on d3 while nobody touched it). Only whole pieces count.
            let cut = Double(min(farBox.maxY, CGFloat(image.height)) - 0.03 * farBox.height)
            for d in far where d.bottom < cut {
                if let i = found.firstIndex(where: { simd_distance($0.base, d.base) <= 0.45 * max($0.width, d.width) }) {
                    if (d.scores.max() ?? 0) > (found[i].scores.max() ?? 0) { found[i] = d }
                } else if (d.scores.max() ?? 0) >= 0.35 {
                    found.append(d)   // only confident new pieces: the crop edge can create false ones
                }
            }
        }
        let observations = fits.compactMap { fit -> GridObservation? in
            guard let toImage = fit.0.inverse else { return nil }
            let (lo, hi) = extent(fit.1)
            return GridObservation(toLattice: fit.0, toImage: toImage, lo: lo, hi: hi, width: w, height: hgt, pieces: found)
        }
        return (observations, boardRegion.flatMap { $0.isNull || $0.width < 32 ? nil : $0 })
    }

    struct Detection: Sendable {
        let base: Pt
        let scores: [Float]   // PieceClasses.symbols order: b k n p q r B K N P Q R
        let width: Double
        var bottom: Double = .infinity   // box bottom in the picture
    }

    private func detect(_ image: RGBAImage, _ box: CGRect) throws -> [Detection] {
        let det = try infer(pieces, image, box, channels: 16)
        var all: [Detection] = []
        for i in 0..<det.n {
            let s = (0..<12).map { Float(det.at(4 + $0, i)) }
            guard (s.max() ?? 0) >= 0.2 else { continue }
            all.append(Detection(base: Pt(det.at(0, i), det.at(1, i) + det.at(3, i) / 2 - det.at(2, i) / 3), scores: s, width: det.at(2, i),
                                 bottom: det.at(1, i) + det.at(3, i) / 2))
        }
        var kept: [Detection] = []
        for d in all.sorted(by: { ($0.scores.max() ?? 0) > ($1.scores.max() ?? 0) })
        where kept.allSatisfy({ simd_distance($0.base, d.base) > 0.45 * d.width }) {
            kept.append(d)
        }
        return kept
    }

    /// Which colour stands nearer the camera, from where the detected pieces are in the photo (needs no board grid).
    /// Positive: White's pieces are lower in the picture, i.e. nearer the wearer.
    func whiteNearByHeight(_ image: RGBAImage) throws -> Double? {
        let det = try infer(pieces, image, image.bounds, channels: 16)
        var white: [Double] = [], black: [Double] = []
        for i in 0..<det.n {
            let s = (0..<12).map { Float(det.at(4 + $0, i)) }
            guard let best = s.indices.max(by: { s[$0] < s[$1] }), s[best] > 0.3 else { continue }
            let base = det.at(1, i) + det.at(3, i) / 2
            if best >= 6 { white.append(base) } else { black.append(base) }
        }
        guard !white.isEmpty, !black.isEmpty else { return nil }
        let w = white.reduce(0, +) / Double(white.count), b = black.reduce(0, +) / Double(black.count)
        return (w - b) / Double(image.height)
    }

    /// `whiteNear`: White sits on the board edge closest to the camera (the wearer playing White).
    func read(_ image: RGBAImage, whiteNear: Bool) throws -> BoardReading {
        let full = image.bounds
        var grid = fitGrid(try gridPoints(image, full))
        if grid == nil {
            // Zoom in on where pieces are and look for the grid again.
            let det = try infer(pieces, image, full, channels: 16)
            var xs: [Double] = [], ys: [Double] = []
            for i in 0..<det.n where (4..<16).map({ det.at($0, i) }).max() ?? 0 > 0.3 {
                xs.append(det.at(0, i)); ys.append(det.at(1, i))
            }
            if xs.count >= 2, let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() {
                let m = 0.5 * max(x1 - x0, y1 - y0)
                grid = fitGrid(try gridPoints(image, CGRect(x: x0 - m, y: y0 - m, width: x1 - x0 + 2 * m, height: y1 - y0 + 2 * m)))
            }
        }
        guard let found = grid, let foundInverse = found.0.inverse else {
            throw LensError.message("No chessboard found. Get the whole board in view, a little closer, and try again.")
        }
        var h = found.0, ints = found.1, toImage = foundInverse
        var uo = window(ints.map { $0.x }, []), vo = window(ints.map { $0.y }, [])
        func outline() -> [Pt] {
            [Pt(Double(uo - 1), Double(vo - 1)), Pt(Double(uo + 7), Double(vo - 1)),
             Pt(Double(uo + 7), Double(vo + 7)), Pt(Double(uo - 1), Double(vo + 7))].map { toImage.apply($0) }
        }
        let first = outline()
        let xs = first.map { $0.x }, ys = first.map { $0.y }
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(),
              [minX, maxX, minY, maxY].allSatisfy({ $0.isFinite }) else {
            throw LensError.message("The board grid was unclear. Try again from a steadier angle.")
        }
        let bw = maxX - minX, bh = maxY - minY
        let box = CGRect(x: minX - 0.15 * bw, y: minY - 0.3 * bh, width: bw * 1.3, height: bh * 1.525)
        // Second, zoomed-in pass for sharper grid corners and bigger pieces.
        if let refined = fitGrid(try gridPoints(image, box)), refined.1.count >= ints.count, let inverse = refined.0.inverse {
            h = refined.0; ints = refined.1; toImage = inverse
        }
        let det = try infer(pieces, image, box, channels: 16)
        var anchors: [(Pt, [Float])] = []
        for i in 0..<det.n {
            let s = (0..<12).map { Float(det.at(4 + $0, i)) }
            guard (s.max() ?? 0) > 0.1 else { continue }
            // ChessCam anchor: the piece's base, slightly above the box bottom.
            let base = Pt(det.at(0, i), det.at(1, i) + det.at(3, i) / 2 - det.at(2, i) / 3)
            let g = h.apply(base)
            if g.x.isFinite, g.y.isFinite, abs(g.x) < 1000, abs(g.y) < 1000 { anchors.append((g, s)) }
        }
        uo = window(ints.map { $0.x }, anchors.map { $0.0.x })
        vo = window(ints.map { $0.y }, anchors.map { $0.0.y })
        // The board edge nearest the camera is the wearer's side.
        let centre = Pt(Double(uo) + 3, Double(vo) + 3)
        let directions = [Pt(1, 0), Pt(-1, 0), Pt(0, 1), Pt(0, -1)]
        let near = directions.max { toImage.apply(centre + 4 * $0).y < toImage.apply(centre + 4 * $1).y } ?? Pt(0, 1)
        var lateral = Pt(-near.y, near.x)
        if toImage.apply(centre + 4 * near + 3 * lateral).x < toImage.apply(centre + 4 * near - 3 * lateral).x { lateral = -lateral }
        var scores = [[Float]](repeating: [Float](repeating: 0, count: 12), count: 64)
        for (g, s) in anchors {
            let i = Int((g.x - Double(uo - 1)).rounded(.down)), j = Int((g.y - Double(vo - 1)).rounded(.down))
            guard (0..<8).contains(i), (0..<8).contains(j) else { continue }
            let rel = Pt(Double(i) - 3.5, Double(j) - 3.5)
            let distance = min(7, max(0, Int((4 - simd_dot(rel, near)).rounded(.down))))
            let across = min(7, max(0, Int((simd_dot(rel, lateral) + 4).rounded(.down))))
            let rank = whiteNear ? distance : 7 - distance, file = whiteNear ? across : 7 - across
            let sq = rank * 8 + file
            for k in 0..<12 { scores[sq][k] = max(scores[sq][k], s[k]) }
        }
        let decided = PieceClasses.decide(scores)
        let w = Double(image.width), hgt = Double(image.height)
        var centers = [CGPoint](repeating: .zero, count: 64)
        for index in 0..<64 {
            let rank = 7 - index / 8, file = index % 8
            let distance = Double(whiteNear ? rank : 7 - rank), across = Double(whiteNear ? file : 7 - file)
            let p = toImage.apply(centre + (3.5 - distance) * near + (across - 3.5) * lateral)
            centers[index] = CGPoint(x: p.x / w, y: p.y / hgt)
        }
        var confidence = [Float](repeating: 0, count: 64)
        for sq in 0..<64 { confidence[(7 - sq / 8) * 8 + sq % 8] = scores[sq].max() ?? 0 }
        return BoardReading(scores: scores, squares: decided.squares, uncertain: decided.uncertain,
                            outline: outline().map { CGPoint(x: $0.x / w, y: $0.y / hgt) },
                            centers: centers, confidence: confidence)
    }
}

/// 2D boards on a screen or printed diagram: tsoj/Chess_diagram_to_FEN models (MIT).
final class ScreenRecognizer: @unchecked Sendable {
    private let quad: OrtModel
    private let position: OrtModel
    private static let symbols: [Character] = Array("PNBRQKpnbrqk")

    init() throws {
        quad = try OrtModel(resource: "screen_quad")
        position = try OrtModel(resource: "screen_position")
    }

    private static func stretch(_ t: inout [Float], centre: Bool) {
        guard let lo = t.min(), let hi = t.max() else { return }
        let range = max(hi - lo, 1e-6)
        for i in t.indices { t[i] = (t[i] - lo) / range }
        if centre {
            let mean = t.reduce(0, +) / Float(t.count)
            for i in t.indices { t[i] -= mean }
        }
    }

    private func corners(_ image: RGBAImage, _ region: CGRect) throws -> [Pt]? {
        let side = 512
        let x0 = Double(region.minX), y0 = Double(region.minY)
        let sx = Double(region.width) / Double(side), sy = Double(region.height) / Double(side)
        var t = image.render(width: side, height: side, step: max(sx, sy)) { u, v in Pt(x0 + u * sx, y0 + v * sy) }
        Self.stretch(&t, centre: false)
        let mask = try quad.run(t, shape: [1, 3, side, side])
        guard mask.count == side * side else { return nil }
        var label = [Int32](repeating: 0, count: side * side)
        var bestLabel: Int32 = 0, bestSize = 0, next: Int32 = 0
        var stack: [Int] = []
        for start in 0..<(side * side) where mask[start] > 0 && label[start] == 0 {
            next += 1
            label[start] = next
            stack = [start]
            var size = 0
            while let p = stack.popLast() {
                size += 1
                let x = p % side, y = p / side
                if x > 0, mask[p - 1] > 0, label[p - 1] == 0 { label[p - 1] = next; stack.append(p - 1) }
                if x < side - 1, mask[p + 1] > 0, label[p + 1] == 0 { label[p + 1] = next; stack.append(p + 1) }
                if y > 0, mask[p - side] > 0, label[p - side] == 0 { label[p - side] = next; stack.append(p - side) }
                if y < side - 1, mask[p + side] > 0, label[p + side] == 0 { label[p + side] = next; stack.append(p + side) }
            }
            if size > bestSize { bestSize = size; bestLabel = next }
        }
        guard bestSize >= side * side / 25 else { return nil }
        var tl = (Int.max, 0, 0), br = (Int.min, 0, 0), tr = (Int.max, 0, 0), bl = (Int.min, 0, 0)
        for p in 0..<(side * side) where label[p] == bestLabel {
            let x = p % side, y = p / side
            let s = x + y, d = y - x
            if s < tl.0 { tl = (s, x, y) }
            if s > br.0 { br = (s, x, y) }
            if d < tr.0 { tr = (d, x, y) }
            if d > bl.0 { bl = (d, x, y) }
        }
        return [tl, tr, br, bl].map { Pt(x0 + (Double($0.1) + 0.5) * sx, y0 + (Double($0.2) + 0.5) * sy) }
    }

    func read(_ image: RGBAImage, whiteBottom: Bool) throws -> BoardReading {
        let full = image.bounds
        guard var c = try corners(image, full) else {
            throw LensError.message("No screen board found. Show the whole board, straight on, and try again.")
        }
        let w = (simd_distance(c[1], c[0]) + simd_distance(c[2], c[3])) / 2
        let h = (simd_distance(c[3], c[0]) + simd_distance(c[2], c[1])) / 2
        if w < 0.7 * Double(image.width) || h < 0.7 * Double(image.height) {
            let xs = c.map { $0.x }, ys = c.map { $0.y }
            if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                let dx = (maxX - minX) * 0.1, dy = (maxY - minY) * 0.1
                let region = CGRect(x: minX - dx, y: minY - dy, width: maxX - minX + 2 * dx, height: maxY - minY + 2 * dy).intersection(full)
                if region.width > 32, region.height > 32, let zoomed = try corners(image, region) { c = zoomed }
            }
        }
        let square = [Pt(0, 0), Pt(256, 0), Pt(256, 256), Pt(0, 256)]
        guard let toImage = Homography.fit(square, c) else {
            throw LensError.message("The board edges were unclear. Try again straight on.")
        }
        var t = image.render(width: 256, height: 256, step: max(w, h) / 256) { u, v in toImage.apply(Pt(u, v)) }
        Self.stretch(&t, centre: true)
        let out = try position.run(t, shape: [1, 3, 256, 256])
        guard out.count == 64 * 13 else { throw LensError.message("Screen recognition returned an unexpected result.") }
        var squares = [Character?](repeating: nil, count: 64)
        var uncertain = Set<Int>()
        var centers = [CGPoint](repeating: .zero, count: 64)
        var confidence = [Float](repeating: 0, count: 64)
        for i in 0..<64 {
            let row = (0..<13).map { out[i * 13 + $0] }
            guard let best = row.indices.max(by: { row[$0] < row[$1] }) else { continue }
            let clamped = row.map { min(1, max(0, $0)) }.sorted(by: >)
            let index = whiteBottom ? i : 63 - i
            if best < 12 { squares[index] = Self.symbols[best] }
            let p = toImage.apply(Pt((Double(i % 8) + 0.5) * 32, (Double(i / 8) + 0.5) * 32))
            centers[index] = CGPoint(x: p.x / Double(image.width), y: p.y / Double(image.height))
            confidence[index] = clamped[0]
            if clamped[0] < 0.65 || clamped[0] - clamped[1] < 0.3 { uncertain.insert(index) }
        }
        let iw = Double(image.width), ih = Double(image.height)
        return BoardReading(scores: [], squares: squares, uncertain: uncertain,
                            outline: c.map { CGPoint(x: $0.x / iw, y: $0.y / ih) },
                            centers: centers, confidence: confidence)
    }
}

extension BoardReading {
    /// The same reading seen from the other side of the board (a1 <-> h8).
    func rotated180() -> BoardReading {
        BoardReading(scores: scores.isEmpty ? [] : Array(scores.reversed()),
                     squares: Array(squares.reversed()),
                     uncertain: Set(uncertain.map { 63 - $0 }),
                     outline: outline,
                     centers: Array(centers.reversed()),
                     confidence: Array(confidence.reversed()))
    }
}

extension PieceClasses {
    /// Positive when the position looks like White sits on the near/bottom side, negative for Black.
    /// Squares are in BoardPosition order as read with White assumed near. Pawns and kings count double.
    static func whiteNearScore(_ squares: [Character?]) -> Double {
        var score = 0.0
        for (index, piece) in squares.enumerated() {
            guard let piece else { continue }
            let rank = Double(7 - index / 8)
            let kind = Character(piece.lowercased())
            let weight: Double = kind == "p" || kind == "k" ? 2 : 1
            score += weight * (piece.isUppercase ? 3.5 - rank : rank - 3.5)
        }
        return score
    }
}
