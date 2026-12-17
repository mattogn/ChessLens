import Foundation
import CoreML

/// ChessQueries (Seytre 2026, PolyForm Noncommercial): a ViT-L/DINOv2 model that reads all 64 squares of a
/// real board straight from a photo, trained on many boards, piece sets and camera angles.
/// Runs on the Neural Engine via Core ML (8-bit weights).
final class ChessQueriesRecognizer: @unchecked Sendable {
    static let side = 644
    /// Model classes: empty, white P N B R Q K, black p n b r q k. Squares in FEN order (a8 ... h1).
    static let classes: [Character?] = [nil, "P", "N", "B", "R", "\u{51}", "K", "p", "n", "b", "r", "q", "k"]

    private let model: MLModel
    private let lock = NSLock()

    /// ChessQueries is not part of the open-source app (its licence forbids commercial use). It is used only when
    /// a builder adds it themselves (scripts/fetch-chessqueries.sh); otherwise scans use the ChessCam models.
    static var isBundled: Bool { Bundle.main.url(forResource: "ChessQueries", withExtension: "mlmodelc") != nil }

    init() throws {
        guard let url = Bundle.main.url(forResource: "ChessQueries", withExtension: "mlmodelc") else {
            throw LensError.message("The real-board model is missing from the app.")
        }
        let configuration = MLModelConfiguration()
        // GPU: the A14 Neural Engine needs many minutes to prepare a model this large.
        let arguments = ProcessInfo.processInfo.arguments
        configuration.computeUnits = arguments.contains("-cqcpu") ? .cpuOnly : arguments.contains("-cqane") ? .all : .cpuAndGPU
        model = try MLModel(contentsOf: url, configuration: configuration)
    }

    /// 64 x 13 class probabilities (FEN order).
    /// `crop` is a part of the image in normalised coordinates (nil = whole photo).
    func probabilities(_ image: RGBAImage, crop: CGRect? = nil) throws -> [[Float]] {
        let side = Self.side, plane = side * side
        let area = crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let x0 = Double(area.minX) * Double(image.width), y0 = Double(area.minY) * Double(image.height)
        let sx = Double(area.width) * Double(image.width) / Double(side), sy = Double(area.height) * Double(image.height) / Double(side)
        let pixels = image.render(width: side, height: side, step: max(sx, sy)) { u, v in Pt(x0 + u * sx, y0 + v * sy) }
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let mean: [Float] = [0.485, 0.456, 0.406], std: [Float] = [0.229, 0.224, 0.225]
        let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * plane)
        for c in 0..<3 {
            for i in 0..<plane { pointer[c * plane + i] = (pixels[c * plane + i] - mean[c]) / std[c] }
        }
        let output = try lock.withLock {
            try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        }
        guard let probs = output.featureValue(for: "probs")?.multiArrayValue, probs.count == 64 * 13 else {
            throw LensError.message("The real-board model returned an unexpected result.")
        }
        return (0..<64).map { s in (0..<13).map { probs[[0, NSNumber(value: s), NSNumber(value: $0)]].floatValue } }
    }

    /// The board plus room for the pieces standing on the far ranks, as a square-ish normalised rectangle.
    static func boardCrop(_ outline: [CGPoint], aspect: Double) -> CGRect? {
        guard outline.count == 4 else { return nil }
        let xs = outline.map { Double($0.x) }, ys = outline.map { Double($0.y) }
        var x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!
        let w = x1 - x0, h = y1 - y0
        guard w > 0.15, h > 0.1 else { return nil }
        x0 -= 0.05 * w; x1 += 0.05 * w; y0 -= 0.2 * h; y1 += 0.05 * h
        // Square in pixels: aspect = image width / height.
        let pw = (x1 - x0) * aspect, ph = y1 - y0
        if pw < ph { let extra = (ph - pw) / aspect / 2; x0 -= extra; x1 += extra }
        else { let extra = (pw - ph) / 2; y0 -= extra; y1 += extra }
        x0 = max(0, x0); y0 = max(0, y0); x1 = min(1, x1); y1 = min(1, y1)
        guard x1 - x0 < 0.97 || y1 - y0 < 0.97 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Picks a piece per square; exactly one king per colour (the most likely square keeps it).
    static func decide(_ probs: [[Float]]) -> (squares: [Character?], uncertain: Set<Int>) {
        var labels = probs.map { row in row.indices.max(by: { row[$0] < row[$1] }) ?? 0 }
        var uncertain = Set<Int>()
        for (i, row) in probs.enumerated() where row[labels[i]] < 0.6 { uncertain.insert(i) }
        for king in [6, 12] {
            let found = labels.indices.filter { labels[$0] == king }
            if found.count > 1, let keep = found.max(by: { probs[$0][king] < probs[$1][king] }) {
                for i in found where i != keep {
                    var alt = probs[i]
                    alt[king] = -1
                    labels[i] = alt.indices.max(by: { alt[$0] < alt[$1] }) ?? 0
                    uncertain.insert(i)
                }
            } else if found.isEmpty, let best = probs.indices.max(by: { probs[$0][king] < probs[$1][king] }), probs[best][king] > 0.02 {
                labels[best] = king
                uncertain.insert(best)
            }
        }
        return (labels.map { classes[$0] }, uncertain)
    }
}
