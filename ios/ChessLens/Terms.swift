import SwiftUI

/// Fair-play terms. Training mode (live best moves) only unlocks once the current version is accepted.
enum FairPlay {
    static let version = 1
    static let title = "Fair play"
    static let points: [(String, String)] = [
        ("Record, review, learn",
         "ChessLens writes your games down and helps you study them afterwards."),
        ("No help against people",
         "Never use ChessLens for advice during a game against another person: rated, club, tournament, online or casual, unless your opponent knows and agrees."),
        ("Training mode is for practice",
         "Best moves and evaluations during a game are for analysis, puzzles and games against yourself or an engine."),
        ("Follow the rules of your event",
         "Follow FIDE and federation fair-play rules. Most tournaments ban electronic devices at the board, so ask the arbiter before using ChessLens there, even just for recording."),
        ("Your responsibility",
         "ChessLens is free software provided as is, without warranty. You are responsible for how you use it."),
    ]

    static var accepted: Bool { UserDefaults.standard.integer(forKey: "ChessLens.termsVersion") >= version }

    static func accept() {
        UserDefaults.standard.set(version, forKey: "ChessLens.termsVersion")
        UserDefaults.standard.set(Date(), forKey: "ChessLens.termsDate")
    }

    static var acceptedDate: Date? { UserDefaults.standard.object(forKey: "ChessLens.termsDate") as? Date }
}

struct TermsView: View {
    /// Called after "I agree".
    let onAccept: () -> Void
    var onCancel: (() -> Void)? = nil
    @State private var agreed = false

    var body: some View {
        NavigationStack {
            ScrollView { page }
            .background(Theme.paper)
            .toolbar {
                if let onCancel { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) } }
            }
        }
        .interactiveDismissDisabled(onCancel == nil)
    }

    var page: some View {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "checkmark.shield").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accent)
                        Text(FairPlay.title).font(Theme.display(34)).foregroundStyle(Theme.ink)
                        Text("Please read this before you use ChessLens.").font(.callout).foregroundStyle(Theme.muted)
                    }
                    Card {
                        ForEach(Array(FairPlay.points.enumerated()), id: \.offset) { index, point in
                            HStack(alignment: .top, spacing: 12) {
                                Text("\(index + 1)").font(Theme.display(18, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 18)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(point.0).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                                    Text(point.1).font(.callout).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if index < FairPlay.points.count - 1 { Divider().overlay(Theme.line) }
                        }
                    }
                    Toggle(isOn: $agreed) {
                        Text("I will not use ChessLens to get help in games against other people.").font(.callout.weight(.medium))
                    }
                    .tint(Theme.accent)
                    Button { FairPlay.accept(); onAccept() } label: {
                        Text("I agree").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 26)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
                    .disabled(!agreed)
                }
                .padding(.horizontal, 20).padding(.vertical, 24)
    }
}
