import UIKit

/// Opt-in board photos that help train ChessLens's recognition. Only the board is kept: the photo is cut to the
/// board plus room for the pieces standing on it, and everything else is blacked out. Each photo is labelled with the
/// position the game tracker knew at that moment. No account, device id, location or other metadata is attached.
/// Photos wait in Documents/contribute until an upload service is configured.
enum BoardContribution {
    static let key = "ChessLens.contribute"
    /// nil until the user chose in the setup tour or Settings.
    static var choice: Bool? { UserDefaults.standard.object(forKey: key) as? Bool }
    static var enabled: Bool { choice ?? false }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("contribute")
    }
    static let maxQueued = 1500
    static var queuedCount: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") }.count
    }

    /// The board-only image that would be sent, and the 64 square centres in its coordinates (0...1).
    /// `outline`: board corners, `centers`: square centres (BoardPosition order), both normalised to the photo.
    static func crop(_ image: UIImage, outline: [CGPoint], centers: [CGPoint], maxSide: CGFloat = 640) -> (image: UIImage, centers: [CGPoint])? {
        // Work on the upright picture (photos from files carry a rotation flag; the board outline is upright).
        let upright: UIImage
        if image.imageOrientation == .up {
            upright = image
        } else {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
        }
        guard outline.count == 4, let cg = upright.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // The board corners, pushed out a little so pieces on the edge squares keep their bases.
        let raw = outline.map { CGPoint(x: $0.x * w, y: $0.y * h) }
        let mid = CGPoint(x: raw.map(\.x).reduce(0, +) / 4, y: raw.map(\.y).reduce(0, +) / 4)
        let corners = raw.map { CGPoint(x: mid.x + ($0.x - mid.x) * 1.06, y: mid.y + ($0.y - mid.y) * 1.06) }
        guard corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        // Room for the pieces: each corner is also raised by about a king's height (1.35 squares).
        var points = corners
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4], c = corners[(i + 3) % 4]
            let square = (hypot(a.x - b.x, a.y - b.y) + hypot(a.x - c.x, a.y - c.y)) / 16
            points.append(CGPoint(x: a.x, y: a.y - 1.35 * square))
        }
        let hull = convexHull(points)
        guard hull.count >= 3 else { return nil }
        var box = hull.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        box = box.insetBy(dx: -0.02 * box.width, dy: -0.02 * box.height).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard box.width > 64, box.height > 64 else { return nil }
        let scale = min(1, maxSide / max(box.width, box.height))
        let size = CGSize(width: (box.width * scale).rounded(), height: (box.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let out = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let path = UIBezierPath()
            for (i, p) in hull.enumerated() {
                let q = CGPoint(x: (p.x - box.minX) * scale, y: (p.y - box.minY) * scale)
                if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
            }
            path.close()
            path.addClip()
            UIImage(cgImage: cg).draw(in: CGRect(x: -box.minX * scale, y: -box.minY * scale, width: w * scale, height: h * scale))
        }
        let mapped = centers.map { CGPoint(x: ($0.x * w - box.minX) / box.width, y: ($0.y * h - box.minY) / box.height) }
        return (out, mapped)
    }

    /// Queues one labelled board photo (only when the user opted in).
    static func queue(_ image: UIImage, outline: [CGPoint], centers: [CGPoint], placement: String, whiteNear: Bool) {
        guard enabled, queuedCount < maxQueued, let cropped = crop(image, outline: outline, centers: centers),
              let jpeg = cropped.image.jpegData(compressionQuality: 0.82) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString
        let label: [String: Any] = [
            "placement": placement,                     // FEN piece placement
            "whiteNear": whiteNear,
            "centers": cropped.centers.map { [Double($0.x), Double($0.y)] },   // a8 ... h1, in the image (0...1)
            "app": "ChessLens", "version": 1,
        ]
        try? jpeg.write(to: folder.appendingPathComponent(name + ".jpg"))
        if let data = try? JSONSerialization.data(withJSONObject: label) {
            try? data.write(to: folder.appendingPathComponent(name + ".json"))
        }
    }

    private static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
        let p = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard p.count > 2 else { return p }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for q in p {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}

/// What ChessLens collects (shown from the setup tour and Settings). Also in the repository as PRIVACY.md.
enum PrivacyText {
    static let sections: [(String, String)] = [
        ("Everything runs on your iPhone",
         "Recognition, Stockfish, notation and your games all stay on this iPhone. ChessLens has no account and shows no ads."),
        ("Board photos, only if you agree",
         "If you choose “Help improve ChessLens”, the app keeps a few photos per game to train its board recognition. Each one is cut to the chessboard and the pieces on it, plus a thin strip above the far edge where those pieces stand; everything else is blacked out before it is saved. Photos where a hand is over the board are skipped."),
        ("What comes with each photo",
         "Only the chess position at that moment and where the squares are in the photo. No name, account, device id, location, time zone or other metadata."),
        ("What they are used for",
         "Only to train and test ChessLens's own recognition models. They are not sold, and not used for advertising or to identify anyone."),
        ("Your choice",
         "You can switch this off at any time in Settings. From then on no more photos are kept."),
    ]
}
