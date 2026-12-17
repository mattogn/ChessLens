import SwiftUI
import AppKit

/// Your games teach your model: the phone's training photos land here by themselves; one button trains.
struct TrainingView: View {
    @ObservedObject var training: TrainingStore
    @ObservedObject var server: LinkServer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Training").font(Theme.display(34, weight: .medium)).foregroundStyle(Theme.ink)
                Text("Every recorded game keeps a few photos of each position on the phone. They are copied here over Wi-Fi while ChessLens is open on both, so no cable and no export.")
                    .foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 14) {
                    stat("\(training.games)", "games with photos")
                    stat("\(training.confirmed)", "confirmed by you")
                    stat("\(training.photos)", "photos")
                }

                Card {
                    Eyebrow(text: "Copying")
                    HStack {
                        Circle().fill(server.connected ? Color.green : Theme.muted).frame(width: 8, height: 8)
                        Text(server.connected ? "Connected to \(server.phoneName ?? "iPhone")" : "iPhone not connected").foregroundStyle(Theme.ink)
                        Spacer()
                        if server.photosReceived > 0 { Text("\(server.photosReceived) new photos this session").foregroundStyle(Theme.muted) }
                    }
                    if let last = training.lastFile {
                        Text("Last photo " + last.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(Theme.muted)
                    }
                    HStack {
                        Text((training.root.path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption.monospaced()).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(at: training.root, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(training.root)
                        }
                    }
                }

                Card {
                    Eyebrow(text: "Improve my model")
                    Text("Labels the confirmed games, trains the piece detector, and keeps the new model only if it reads your held-out game better. Then it builds and installs the app on the phone (plug it in and unlock it for that last step). Takes a while; runs in Terminal.")
                        .foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button { training.improve() } label: { Label("Improve now", systemImage: "sparkles") }
                            .buttonStyle(.borderedProminent).tint(Theme.hero).controlSize(.large)
                            .disabled(training.repo == nil || training.confirmed == 0)
                        if training.repo == nil {
                            Text("Choose the ChessLens project folder in Settings first.").font(.callout).foregroundStyle(Theme.amber)
                        } else if training.confirmed == 0 {
                            Text("After a game, answer “Yes, learn from it” on the phone.").font(.callout).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .onAppear { training.recount() }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.display(34, weight: .medium)).foregroundStyle(Theme.accent).monospacedDigit()
            Text(label).font(.callout).foregroundStyle(Theme.muted)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
    }
}
