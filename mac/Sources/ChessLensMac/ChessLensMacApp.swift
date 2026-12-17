import SwiftUI
import AppKit
import ServiceManagement

@main
struct ChessLensMacApp: App {
    @StateObject private var library: Library
    @StateObject private var server: LinkServer
    @Environment(\.openWindow) private var openWindow

    init() {
        let library = Library()
        _library = StateObject(wrappedValue: library)
        _server = StateObject(wrappedValue: LinkServer(library: library))
    }

    var body: some Scene {
        Window("ChessLens", id: "main") {
            MainView(server: server, library: library)
                .frame(minWidth: 1080, minHeight: 660)
        }
        .defaultSize(width: 1380, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Game") {
                Button(server.state?.recording == true ? "Stop Recording" : "Start Recording") { server.command(.record) }
                    .keyboardShortcut("r").disabled(!server.connected)
                Button("Take Back Last Move") { server.command(.undo) }
                    .keyboardShortcut(.delete, modifiers: .command).disabled(server.state?.recording != true)
                Button("Repeat Stockfish's Move") { server.command(.repeatMove) }
                    .keyboardShortcut("e").disabled(server.state?.engine != true)
                Divider()
                Button("Phone Pocket Screen") { server.command(.pocket) }
                    .keyboardShortcut("b").disabled(!server.connected)
            }
        }

        MenuBarExtra {
            Text(server.phoneName.map { "Connected: " + $0 } ?? "Waiting for your iPhone")
            if let state = server.state { Text(state.recording ? "Recording · \(state.moves.count) moves" : "Not recording") }
            Divider()
            Button("Open ChessLens") { openWindow(id: "main"); NSApp.activate() }
            Button("Show Games Folder") { NSWorkspace.shared.open(library.pgnFolder) }
            Divider()
            Button("Quit ChessLens") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(systemName: server.connected ? (server.state?.recording == true ? "record.circle" : "eyeglasses") : "eyeglasses")
                .symbolRenderingMode(.hierarchical)
                .opacity(server.connected ? 1 : 0.55)
        }

        Settings {
            SettingsView(library: library)
        }
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case live = "Live", games = "Games", training = "Training"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .live: return "dot.radiowaves.left.and.right"
        case .games: return "list.number"
        case .training: return "sparkles"
        }
    }
}

struct MainView: View {
    @ObservedObject var server: LinkServer
    @ObservedObject var library: Library
    @State private var section: Pane? = .live
    @State private var openGame: UUID?

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                ForEach(Pane.allCases) { item in
                    Label(item.rawValue, systemImage: item.symbol)
                        .badge(item == .games ? library.games.count : 0)
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
            .safeAreaInset(edge: .bottom) { PhonePill(server: server).padding(12) }
        } detail: {
            Group {
                switch section ?? .live {
                case .live: LiveView(server: server, library: library) { id in openGame = id; section = .games }
                case .games: GamesView(library: library, selection: $openGame)
                case .training: TrainingView(training: library.training, server: server)
                }
            }
            .background(Theme.paper)
        }
        .tint(Theme.accent)
    }
}

/// Bottom of the sidebar: which phone is connected, and its battery.
struct PhonePill: View {
    @ObservedObject var server: LinkServer
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(server.connected ? Color.green : Theme.muted.opacity(0.6)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(server.phoneName ?? "No iPhone").font(.callout.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.surface2.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var detail: String {
        guard server.connected, let state = server.state else { return server.listening ? "Open ChessLens on it" : "Starting…" }
        var parts = [state.source == "phone" ? "iPhone camera" : "Meta glasses"]
        if let battery = state.battery { parts.append("\(battery)%") }
        return parts.joined(separator: " · ")
    }
}

struct SettingsView: View {
    @ObservedObject var library: Library
    @State private var repoPath = UserDefaults.standard.string(forKey: TrainingStore.repoKey)
        ?? (Bundle.main.object(forInfoDictionaryKey: "ChessLensRepo") as? String) ?? ""
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Toggle("Open ChessLens when I log in", isOn: $atLogin)
                .onChange(of: atLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { atLogin = SMAppService.mainApp.status == .enabled }
                }
            LabeledContent("Games (PGN)") {
                Button("Show in Finder") { NSWorkspace.shared.open(library.pgnFolder) }
            }
            LabeledContent("ChessLens project folder") {
                HStack {
                    Text(repoPath.isEmpty ? "Not set" : (repoPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { choose() }
                }
            }
            Text("Training photos go to research/alldata/phone/train-games in this folder, where tools/improve.sh finds them.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use this folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: TrainingStore.repoKey)
        repoPath = url.path
        library.training.recount()
    }
}
