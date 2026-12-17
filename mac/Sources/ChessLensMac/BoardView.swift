import SwiftUI
import AppKit

/// cburnett pieces, the same SVGs as the iPhone app (copied into the app by build.sh).
@MainActor
enum Pieces {
    private static var cache: [Character: NSImage] = [:]

    static func image(_ piece: Character) -> NSImage? {
        if let image = cache[piece] { return image }
        let name = BoardPosition.assetName(piece)
        let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "pieces")
            ?? devFolder?.appendingPathComponent(name + ".imageset/" + name + ".svg")
        guard let url, let image = NSImage(contentsOf: url) else { return nil }
        cache[piece] = image
        return image
    }

    /// `swift run` from mac/: read the pieces straight from the iPhone app's asset catalog.
    private static var devFolder: URL? {
        let here = URL(fileURLWithPath: #filePath)
        let assets = here.deletingLastPathComponent().appendingPathComponent("../../../../ios/ChessLens/Assets.xcassets").standardized
        return FileManager.default.fileExists(atPath: assets.path) ? assets : nil
    }
}

enum Squares {
    /// "e2" → board index (a8 = 0 … h1 = 63).
    static func index(_ name: Substring) -> Int? {
        let chars = Array(name)
        guard chars.count == 2, let file = "abcdefgh".firstIndex(of: chars[0]), let rank = chars[1].wholeNumberValue, (1...8).contains(rank) else { return nil }
        return (8 - rank) * 8 + "abcdefgh".distance(from: "abcdefgh".startIndex, to: file)
    }

    static func move(_ uci: String?) -> Set<Int> {
        guard let uci, uci.count >= 4 else { return [] }
        let from = index(uci.prefix(2)), to = index(uci.dropFirst(2).prefix(2))
        return Set([from, to].compactMap { $0 })
    }
}

struct BoardView: View {
    let squares: [Character?]
    var blackBottom = false
    var highlight: Set<Int> = []

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            Canvas { context, size in
                let cell = min(size.width, size.height) / 8
                for index in 0..<64 {
                    let display = blackBottom ? 63 - index : index
                    let rect = CGRect(x: CGFloat(display % 8) * cell, y: CGFloat(display / 8) * cell, width: cell, height: cell)
                    let light = (index / 8 + index % 8).isMultiple(of: 2)
                    context.fill(Path(rect), with: .color(light ? Theme.boardLight : Theme.boardDark))
                    if highlight.contains(index) { context.fill(Path(rect), with: .color(Theme.boardHighlight)) }
                    let name = BoardPosition.name(index)
                    let coordinate = light ? Theme.boardDark : Theme.boardLight
                    let font = Font.system(size: max(8, cell * 0.16), weight: .semibold, design: .serif)
                    if display % 8 == 0 {
                        context.draw(Text(String(name.suffix(1))).font(font).foregroundStyle(coordinate),
                                     at: CGPoint(x: rect.minX + cell * 0.1, y: rect.minY + cell * 0.13))
                    }
                    if display / 8 == 7 {
                        context.draw(Text(String(name.prefix(1))).font(font).foregroundStyle(coordinate),
                                     at: CGPoint(x: rect.maxX - cell * 0.1, y: rect.maxY - cell * 0.13))
                    }
                    if index < squares.count, let piece = squares[index], let image = Pieces.image(piece) {
                        var shadow = context
                        shadow.addFilter(.shadow(color: .black.opacity(0.22), radius: cell * 0.03, x: 0, y: cell * 0.02))
                        shadow.draw(Image(nsImage: image).resizable(), in: rect.insetBy(dx: cell * 0.04, dy: cell * 0.04))
                    }
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(6)
        .background(Theme.boardFrame, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }
}

/// Moves in two columns ("12. Nf3  Nc6"), the selected or latest one marked. Click a move to jump there.
struct NotationView: View {
    let san: [String]
    var whiteFirst = true
    var selected: Int?                    // ply index, nil = none
    var select: ((Int) -> Void)?

    private var rows: [(number: Int, white: Int?, black: Int?)] {
        var rows: [(Int, Int?, Int?)] = []
        var ply = 0
        var number = 1
        if !whiteFirst, !san.isEmpty { rows.append((1, nil, 0)); ply = 1; number = 2 }
        while ply < san.count {
            rows.append((number, ply, ply + 1 < san.count ? ply + 1 : nil))
            ply += 2; number += 1
        }
        return rows
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { offset, row in
                        HStack(spacing: 0) {
                            Text("\(row.number).").font(.system(.body, design: .monospaced)).foregroundStyle(Theme.muted)
                                .frame(width: 44, alignment: .leading)
                            cell(row.white)
                            cell(row.black)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(offset.isMultiple(of: 2) ? Color.clear : Theme.surface2.opacity(0.5))
                        .id(offset)
                    }
                    if san.isEmpty {
                        Text("No moves yet").foregroundStyle(Theme.muted).padding(.vertical, 24)
                    }
                }
            }
            .onChange(of: selected ?? san.count - 1) { _, ply in
                guard let row = rows.firstIndex(where: { $0.white == ply || $0.black == ply }) else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(row, anchor: .center) }
            }
        }
    }

    @ViewBuilder private func cell(_ ply: Int?) -> some View {
        if let ply {
            let isSelected = ply == (selected ?? san.count - 1)
            Text(san[ply])
                .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Theme.heroInk : Theme.ink)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(isSelected ? Theme.hero : .clear, in: RoundedRectangle(cornerRadius: 5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { select?(ply) }
        } else {
            Spacer().frame(maxWidth: .infinity)
        }
    }
}
