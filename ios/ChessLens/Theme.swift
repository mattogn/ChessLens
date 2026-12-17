import SwiftUI
import UIKit

/// ChessLens look: warm paper, deep green, serif display type (same family as School Autopilot), in light and dark.
enum Theme {
    static let paper = Color(light: 0xF5F2ED, dark: 0x16150F)
    static let surface = Color(light: 0xFFFDF9, dark: 0x201E17)
    static let surface2 = Color(light: 0xEFEBE2, dark: 0x2A271E)
    static let line = Color(light: 0xE5E1D7, dark: 0x322F25)
    static let ink = Color(light: 0x1D1A15, dark: 0xEFEADD)
    static let ink2 = Color(light: 0x57534A, dark: 0xB3AD9D)
    static let muted = Color(light: 0x6F6A5E, dark: 0x948E80)
    static let accent = Color(light: 0x325E4C, dark: 0x7FAE95)
    static let accentSoft = Color(light: 0xE3EBE5, dark: 0x22322A)
    static let hero = Color(light: 0x36694F, dark: 0x2F5A47)
    static let heroInk = Color(light: 0xF6F3E6, dark: 0xF2EFE0)
    static let bad = Color(light: 0xB03A46, dark: 0xE5848C)
    static let amber = Color(light: 0xB7791F, dark: 0xE0B25C)

    static let boardLight = Color(light: 0xECE7D9, dark: 0xCFC8B3)
    static let boardDark = Color(light: 0x7A9883, dark: 0x5F7F69)
    static let boardFrame = Color(light: 0x2F5544, dark: 0x1F3A2E)
    static let boardHighlight = Color(light: 0xE6C25A, dark: 0xD9B24C).opacity(0.55)
    static let arrow = Color(red: 0.13, green: 0.42, blue: 0.29).opacity(0.78)

    static func display(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .serif) }
    static let eyebrow = Font.system(size: 11, weight: .semibold).width(.expanded)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
}

/// A rounded paper card with a hairline border.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// Small uppercase label above a section or value.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.muted
    var body: some View { Text(text.uppercased()).font(Theme.eyebrow).tracking(0.8).foregroundStyle(color) }
}

/// Section title used between cards.
struct SectionTitle: View {
    let text: String
    var trailing: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.headline).foregroundStyle(Theme.ink)
            Spacer()
            if let trailing { Text(trailing).font(.subheadline).foregroundStyle(Theme.muted) }
        }.padding(.horizontal, 4).padding(.top, 6)
    }
}

/// Screen header: serif title with the app mark.
struct ScreenHeader: View {
    let title: String
    var subtitle: String?
    var showsLogo = false
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if showsLogo {
                Image("Logo").resizable().frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.display(34, weight: .medium)).foregroundStyle(Theme.ink)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 4).padding(.top, 8)
    }
}
