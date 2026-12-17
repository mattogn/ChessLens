import Foundation
import UIKit
import simd
@preconcurrency import OnnxRuntimeBindings

enum LensError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case let .message(text): return text }
    }
}

typealias Pt = SIMD2<Double>

/// Upright RGBA pixels, row-major, top-left origin.
struct RGBAImage: @unchecked Sendable {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init?(image: UIImage, maxSide: CGFloat) {
        let pw = image.size.width * image.scale, ph = image.size.height * image.scale
        guard pw >= 32, ph >= 32 else { return nil }
        let s = min(1, maxSide / max(pw, ph))
        let w = max(1, Int((pw * s).rounded())), h = max(1, Int((ph * s).rounded()))
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            UIGraphicsPopContext()
            return true
        }
        guard ok else { return nil }
        width = w
        height = h
        pixels = buffer
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    /// Bilinear sample of channel c at pixel-centre coordinates.
    @inline(__always) func sample(_ x: Double, _ y: Double, _ c: Int) -> Float {
        let fx = min(max(x, 0), Double(width - 1)), fy = min(max(y, 0), Double(height - 1))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let ax = Float(fx - Double(x0)), ay = Float(fy - Double(y0))
        let p00 = Float(pixels[(y0 * width + x0) * 4 + c]), p10 = Float(pixels[(y0 * width + x1) * 4 + c])
        let p01 = Float(pixels[(y1 * width + x0) * 4 + c]), p11 = Float(pixels[(y1 * width + x1) * 4 + c])
        return (p00 * (1 - ax) + p10 * ax) * (1 - ay) + (p01 * (1 - ax) + p11 * ax) * ay
    }

    /// Renders a CHW float image (0...1). `map` takes continuous output coordinates and returns
    /// continuous source coordinates (nil = outside, keeps `fill`). Footprints > 1 source pixel are box-averaged.
    func render(width ow: Int, height oh: Int, fill: Float = 0, step: Double, map: (Double, Double) -> Pt?) -> [Float] {
        var out = [Float](repeating: fill, count: 3 * ow * oh)
        let k = max(1, min(4, Int(step.rounded(.up))))
        let plane = ow * oh
        let inv = 1.0 / Double(k)
        for oy in 0..<oh {
            for ox in 0..<ow {
                var r: Float = 0, g: Float = 0, b: Float = 0, count: Float = 0
                for sy in 0..<k {
                    for sx in 0..<k {
                        guard let p = map(Double(ox) + (Double(sx) + 0.5) * inv, Double(oy) + (Double(sy) + 0.5) * inv) else { continue }
                        r += sample(p.x - 0.5, p.y - 0.5, 0)
                        g += sample(p.x - 0.5, p.y - 0.5, 1)
                        b += sample(p.x - 0.5, p.y - 0.5, 2)
                        count += 1
                    }
                }
                if count > 0 {
                    let i = oy * ow + ox
                    let scale = 1 / (count * 255)
                    out[i] = r * scale
                    out[plane + i] = g * scale
                    out[2 * plane + i] = b * scale
                }
            }
        }
        return out
    }

    /// Aspect-preserving resize of `crop` into ow x oh with grey (114) padding, as ChessCam does.
    func letterbox(crop: CGRect, width ow: Int, height oh: Int) -> (tensor: [Float], scale: Double, padX: Double, padY: Double) {
        let cx = Double(crop.minX), cy = Double(crop.minY), cw = Double(crop.width), ch = Double(crop.height)
        let s = min(Double(ow) / cw, Double(oh) / ch)
        let nw = Double(Int(cw * s)), nh = Double(Int(ch * s))
        let px = Double((ow - Int(nw)) / 2), py = Double((oh - Int(nh)) / 2)
        let tensor = render(width: ow, height: oh, fill: 114.0 / 255.0, step: 1 / s) { u, v in
            guard u >= px, u < px + nw, v >= py, v < py + nh else { return nil }
            return Pt(cx + (u - px) / s, cy + (v - py) / s)
        }
        return (tensor, s, px, py)
    }
}

struct Homography: Sendable {
    var m: [Double]

    func apply(_ p: Pt) -> Pt {
        let w = m[6] * p.x + m[7] * p.y + m[8]
        return Pt((m[0] * p.x + m[1] * p.y + m[2]) / w, (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }

    var inverse: Homography? {
        let a = m
        let c00 = a[4] * a[8] - a[5] * a[7], c01 = a[5] * a[6] - a[3] * a[8], c02 = a[3] * a[7] - a[4] * a[6]
        let det = a[0] * c00 + a[1] * c01 + a[2] * c02
        guard abs(det) > 1e-14, det.isFinite else { return nil }
        let adj = [c00, a[2] * a[7] - a[1] * a[8], a[1] * a[5] - a[2] * a[4],
                   c01, a[0] * a[8] - a[2] * a[6], a[2] * a[3] - a[0] * a[5],
                   c02, a[1] * a[6] - a[0] * a[7], a[0] * a[4] - a[1] * a[3]]
        return Homography(m: adj.map { $0 / det })
    }

    static func * (a: Homography, b: Homography) -> Homography {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 { out[r * 3 + c] += a.m[r * 3 + k] * b.m[k * 3 + c] } } }
        return Homography(m: out)
    }

    /// Least-squares fit (normalised DLT with h33 = 1) mapping src onto dst.
    static func fit(_ src: [Pt], _ dst: [Pt]) -> Homography? {
        guard src.count >= 4, src.count == dst.count else { return nil }
        func normaliser(_ p: [Pt]) -> (Double, Pt) {
            let c = p.reduce(Pt(0, 0), +) / Double(p.count)
            let d = p.map { simd_length($0 - c) }.reduce(0, +) / Double(p.count)
            return (d > 1e-12 ? 1.41421356 / d : 1, c)
        }
        let (ss, sc) = normaliser(src), (ds, dc) = normaliser(dst)
        var ata = [Double](repeating: 0, count: 64), atb = [Double](repeating: 0, count: 8)
        for (s0, d0) in zip(src, dst) {
            let s = (s0 - sc) * ss, d = (d0 - dc) * ds
            let r1: [Double] = [s.x, s.y, 1, 0, 0, 0, -d.x * s.x, -d.x * s.y]
            let r2: [Double] = [0, 0, 0, s.x, s.y, 1, -d.y * s.x, -d.y * s.y]
            for (row, rhs) in [(r1, d.x), (r2, d.y)] {
                for i in 0..<8 {
                    atb[i] += row[i] * rhs
                    for j in 0..<8 { ata[i * 8 + j] += row[i] * row[j] }
                }
            }
        }
        guard let h = solveLinear(ata, atb, 8) else { return nil }
        let normalised = Homography(m: h + [1])
        let ts = Homography(m: [ss, 0, -ss * sc.x, 0, ss, -ss * sc.y, 0, 0, 1])
        let tdInverse = Homography(m: [1 / ds, 0, dc.x, 0, 1 / ds, dc.y, 0, 0, 1])
        let result = tdInverse * normalised * ts
        return result.m.allSatisfy { $0.isFinite } ? result : nil
    }
}

/// Gaussian elimination with partial pivoting.
func solveLinear(_ matrix: [Double], _ rhs: [Double], _ n: Int) -> [Double]? {
    var a = matrix, b = rhs
    for col in 0..<n {
        var pivot = col
        for r in (col + 1)..<max(col + 1, n) where abs(a[r * n + col]) > abs(a[pivot * n + col]) { pivot = r }
        guard abs(a[pivot * n + col]) > 1e-12 else { return nil }
        if pivot != col {
            for k in 0..<n { a.swapAt(col * n + k, pivot * n + k) }
            b.swapAt(col, pivot)
        }
        for r in 0..<n where r != col {
            let f = a[r * n + col] / a[col * n + col]
            if f == 0 { continue }
            for k in col..<n { a[r * n + k] -= f * a[col * n + k] }
            b[r] -= f * b[col]
        }
    }
    return (0..<n).map { b[$0] / a[$0 * n + $0] }
}

/// One ONNX model from the app bundle, run on the CPU with float32 tensors.
final class OrtModel: @unchecked Sendable {
    nonisolated(unsafe) private static let environment: ORTEnv? = try? ORTEnv(loggingLevel: ORTLoggingLevel.warning)
    private let session: ORTSession
    private let inputName: String
    private let outputName: String
    private let lock = NSLock()

    init(resource: String) throws {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "onnx") else {
            throw LensError.message("Missing model file " + resource + ".onnx in the app.")
        }
        guard let environment = Self.environment else { throw LensError.message("ONNX Runtime could not start.") }
        let options = try ORTSessionOptions()
        try options.setGraphOptimizationLevel(ORTGraphOptimizationLevel.all)
        try options.setIntraOpNumThreads(4)
        session = try ORTSession(env: environment, modelPath: url.path, sessionOptions: options)
        guard let input = try session.inputNames().first, let output = try session.outputNames().first else {
            throw LensError.message("Model " + resource + " has no inputs or outputs.")
        }
        inputName = input
        outputName = output
    }

    func run(_ input: [Float], shape: [Int]) throws -> [Float] {
        let data = input.withUnsafeBufferPointer { NSMutableData(bytes: $0.baseAddress, length: $0.count * MemoryLayout<Float>.stride) }
        let value = try ORTValue(tensorData: data, elementType: ORTTensorElementDataType.float, shape: shape.map { NSNumber(value: $0) })
        lock.lock()
        defer { lock.unlock() }
        let outputs = try session.run(withInputs: [inputName: value], outputNames: [outputName], runOptions: nil)
        guard let result = outputs[outputName] else { throw LensError.message("A model returned no output.") }
        let bytes = try result.tensorData() as Data
        return bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
