import SwiftUI
import PhotosUI
import AVKit
import MWDATCore
import UIKit

struct ContentView: View {
    @ObservedObject var model: ChessModel
    /// First run: the setup tour. Later, if the fair-play terms change: just the terms.
    @State private var cover: Cover? = ContentView.initialCover
    enum Cover: String, Identifiable { case setup, terms; var id: String { rawValue } }
    static var initialCover: Cover? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uishots") || args.contains("-skipsetup") { return nil }
        if !UserDefaults.standard.bool(forKey: "ChessLens.setupDone") { return .setup }
        return FairPlay.accepted ? nil : .terms
    }
    @State private var tab = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-tab=") }.map { String($0.dropFirst(5)) } ?? "play"

    var body: some View {
        TabView(selection: $tab) {
            Tab("Record", systemImage: "record.circle", value: "play") {
                PlayScreen(model: model, glasses: model.glasses, phone: model.phone, showBoard: { tab = "board" }, showGames: { tab = "games" })
            }
            Tab("Games", systemImage: "list.number", value: "games") {
                GamesScreen(model: model)
            }
            Tab("Board", systemImage: "checkerboard.rectangle", value: "board") {
                BoardScreen(model: model)
            }
            Tab("Learn", systemImage: "book.fill", value: "learn") {
                LearnScreen(model: model)
            }
            Tab("Settings", systemImage: "gearshape", value: "settings") {
                SettingsScreen(model: model)
            }
        }
        .tint(Theme.accent)
        .fullScreenCover(item: $cover) { which in
            switch which {
            case .setup: OnboardingView(model: model, glasses: model.glasses) { cover = nil; tab = "play" }
            case .terms: TermsView(onAccept: { cover = nil })
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chessLensRunSetup)) { _ in cover = .setup }
        .onReceive(NotificationCenter.default.publisher(for: .chessLensShowTab)) { note in
            if let name = note.object as? String { tab = name }
        }
        .alert("Was every move recorded right?", isPresented: Binding(get: { model.trainingQuestion != nil }, set: { if !$0 { model.trainingQuestion = nil } })) {
            Button("Yes, learn from it") { if let id = model.trainingQuestion { TrainingFrames.confirm(id) }; model.trainingQuestion = nil }
            Button("Check the moves first") { model.trainingQuestion = nil; tab = "games" }
            Button("No, don't use it", role: .destructive) { if let id = model.trainingQuestion { TrainingFrames.discard(id) }; model.trainingQuestion = nil }
        } message: {
            Text("Then its photos teach ChessLens your board and pieces (they stay on your phone and Mac). Wrong moves fixed in Games are relabelled; confirm from the game's ⋯ menu.")
        }
        .alert("This position doesn't follow from the game", isPresented: $model.jumpQuestion) {
            Button("Fix the board") { tab = "board" }
            Button("Start a new game from it") { model.continueFromBoard(newGame: true) }
        } message: {
            Text("No legal moves lead from the recorded game to this board, even after dropping the last moves. Check the side to move and the pieces, or start a new game from this position.")
        }
        .alert("ChessLens", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .alert("Meta glasses", isPresented: Binding(get: { model.glasses.error != nil }, set: { if !$0 { model.glasses.error = nil } })) {
            Button("OK") { model.glasses.error = nil }
        } message: { Text(model.glasses.error ?? "") }
    }
}

// MARK: - Snapshots (-uishots: renders each screen to Documents/ui-*.png for design review)

@MainActor
enum UISnapshots {
    static func render(model: ChessModel) {
        let screens: [(String, AnyView)] = [
            ("play", AnyView(PlayScreen(model: model, glasses: model.glasses, phone: model.phone, showBoard: {}, showGames: {}).content)),
            ("board", AnyView(BoardScreen(model: model).content)),
            ("teach", AnyView(TeachScreen(model: model, glasses: model.glasses).snapshotContent)),
            ("learn", AnyView(LearnScreen(model: model).content)),
            ("games", AnyView(GamesScreen(model: model).content)),
            ("terms", AnyView(TermsView(onAccept: {}).page)),
            ("setup-welcome", AnyView(OnboardingView(model: model, glasses: model.glasses, finish: {}).pageView(.welcome).padding(20))),
            ("setup-camera", AnyView(OnboardingView(model: model, glasses: model.glasses, finish: {}).pageView(.camera).padding(20))),
            ("setup-teach", AnyView(OnboardingView(model: model, glasses: model.glasses, finish: {}).pageView(.teach).padding(20))),
            ("setup-contribute", AnyView(OnboardingView(model: model, glasses: model.glasses, finish: {}).pageView(.contribute).padding(20))),
            ("setup-terms", AnyView(OnboardingView(model: model, glasses: model.glasses, finish: {}).pageView(.terms).padding(20))),
        ] + (GameLibrary.shared.games.first.map { [("game", AnyView(GameDetailScreen(id: $0.id, model: model).snapshotContent))] } ?? [])
        var extra: [(String, AnyView)] = []
        if let paused = GameLibrary.shared.games.first(where: { $0.result == "*" }) {
            extra.append(("game-paused", AnyView(GameDetailScreen(id: paused.id, model: model).snapshotContent)))
            let saved = (model.playEngine, model.engineElo, model.boardKind, model.colourSetting)
            model.prepareResume(paused)
            extra.append(("play-resume", AnyView(PlayScreen(model: model, glasses: model.glasses, phone: model.phone, showBoard: {}, showGames: {}).content)))
            write(extra, folder: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
            model.cancelResume()
            model.playEngine = saved.0; model.engineElo = saved.1; model.boardKind = saved.2; model.colourSetting = saved.3
        }
        write(screens, folder: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    }

    private static func write(_ screens: [(String, AnyView)], folder: URL) {
        for (name, view) in screens {
            for scheme in [ColorScheme.light, .dark] {
                let page = view.frame(width: 393).background(Theme.paper).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: page)
                renderer.scale = 2
                if let image = renderer.uiImage, let png = image.pngData() {
                    try? png.write(to: folder.appendingPathComponent("ui-\(name)-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
    }
}

// MARK: - Play

private struct PlayScreen: View {
    @ObservedObject var model: ChessModel
    @ObservedObject var glasses: GlassesController
    @ObservedObject var phone: PhoneCameraFeed
    let showBoard: () -> Void
    let showGames: () -> Void
    @AppStorage("ChessLens.cameraSource") private var cameraSource = "glasses"
    @State private var showTerms = false
    @State private var showEngineSetup = false

    var body: some View {
        NavigationStack {
            ScrollView { content }
            .background(Theme.paper)
            .safeAreaInset(edge: .bottom) { busyBar }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showTerms) {
                TermsView(onAccept: { showTerms = false; model.trainingMode = true }, onCancel: { showTerms = false })
            }
            .sheet(isPresented: $showEngineSetup) { EngineSetupSheet(model: model) }
        }
    }

    // MARK: Camera, whichever one is in use

    private var usesPhone: Bool { cameraSource == "phone" }
    private var cameraOn: Bool { usesPhone ? phone.running : glasses.hasPreview }
    private var canStartCamera: Bool { usesPhone || glasses.canStartSession || glasses.canStartPreview }
    private var canScan: Bool { usesPhone ? phone.running : glasses.canCapture }
    private func startCamera() { if usesPhone { phone.start() } else { glasses.startCamera() } }
    private func stopCamera() {
        model.stopLive()
        if usesPhone { phone.stop() } else { Task { await glasses.endSession() } }
    }
    private func scan() { if usesPhone { model.scanPhoneFrame() } else { glasses.capture() } }

    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(title: "ChessLens", subtitle: subtitle, showsLogo: true)
            if let paused = model.resuming, !model.live { resumeCard(paused) } else { setupCard }
            HeroCard(model: model, camera: AnyView(cameraCard), cameraOn: cameraOn)
            if !usesPhone && glasses.isSimulator {
                Text("Simulator: the glasses are not available. Use the Board tab with a photo.").font(.footnote).foregroundStyle(Theme.muted)
            } else if !usesPhone && glasses.registration != .registered {
                primary("Connect glasses", "link", tint: Theme.accent) { Task { await glasses.connect() } }
                    .disabled(glasses.registration == .registering)
                Text("Connect once through the Meta AI app. Its Developer Mode must be on.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                actions
                if model.live { liveCard }
            }
            if model.board != nil && (model.resuming == nil || model.live) && (!model.live || model.playEngine) {
                SectionTitle(text: model.live ? "Position" : "Last position")
                PositionPanel(model: model, tap: { _ in showBoard() }, showActions: false)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 24)
    }

    private var subtitle: String {
        if !usesPhone && glasses.registration != .registered { return "Connect your Meta glasses to start" }
        if model.live { return model.trainingMode ? "Training · following the game" : "Recording the game" }
        return cameraOn ? (usesPhone ? "iPhone camera on" : "Glasses camera on") : (usesPhone ? "iPhone camera off" : "Glasses camera off")
    }

    @ViewBuilder private var busyBar: some View {
        if let busy = model.busy {
            HStack(spacing: 10) { ProgressView(); Text(busy).font(.callout.weight(.medium)) }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 8)
        }
    }

    private var cameraCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if usesPhone {
                CameraView(preview: phone.preview, overlay: model.overlay, live: model.live, on: phone.running, deviceName: "iPhone camera",
                           symbol: "iphone.gen3", onDark: true)
                if let problem = phone.error {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.amber)
                }
            } else {
                CameraView(preview: glasses.preview, overlay: model.overlay, live: model.live,
                           on: glasses.hasPreview, deviceName: glasses.deviceDiagnostics.first.map { $0.name } ?? "Meta glasses", onDark: true)
            }
        }
    }

    /// One main button for the next step, small secondary actions under it.
    @ViewBuilder private var actions: some View {
        VStack(spacing: 12) {
            if !cameraOn {
                primary(usesPhone ? "Start iPhone camera" : "Start glasses camera", "video.fill", tint: Theme.accent) { startCamera() }
                    .disabled(!canStartCamera)
                if !usesPhone && !canStartCamera {
                    Label(glassesProblem, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if usesPhone {
                    Text("Put the iPhone on a stand beside the board, all 64 squares in view.").font(.footnote).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if model.live {
                Button { model.stopLive() } label: {
                    Label("Stop game", systemImage: "stop.fill").font(.body.weight(.semibold))
                        .foregroundStyle(Theme.bad).frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.glass).controlSize(.large)
            } else if model.resuming != nil {
                primary("Continue game", "play.fill", tint: Theme.accent) { model.continueResumed() }
            } else {
                primary(model.playEngine ? "Start game vs Stockfish" : model.trainingMode ? "Start training" : "Start recording",
                        model.playEngine ? "cpu" : model.trainingMode ? "graduationcap.fill" : "record.circle", tint: Theme.accent) { model.toggleLive() }
                HStack(spacing: 20) {
                    Button { scan() } label: {
                        Label(model.trainingMode ? "Best move for this position" : "Scan this position", systemImage: "camera.viewfinder")
                    }
                    .disabled(!canScan || model.busy != nil)
                    Spacer()
                    Button("Stop camera", role: .destructive) { stopCamera() }
                }
                .font(.subheadline.weight(.medium)).tint(Theme.accent)
            }
        }
    }

    /// Games → Continue game: the position to set up on the board, then the same game carries on.
    private func resumeCard(_ game: GameRecord) -> some View {
        let final = game.line.final
        let opponent = model.playEngine ? "Stockfish \(model.engineElo)" : nil
        return Card(padding: 14) {
            HStack(alignment: .top, spacing: 14) {
                BoardView(board: BoardPosition(squares: final.squares), blackBottom: game.mySide == "b",
                          uncertain: [], highlight: []) { _ in }
                    .equatable()
                    .frame(width: 112, height: 112)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Continue game").font(.caption.weight(.bold)).foregroundStyle(Theme.accent).textCase(.uppercase)
                    Text(game.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                    Text("Set up your board like this. " + (final.whiteToMove ? "White" : "Black") + " to move"
                         + (opponent.map { " · vs \($0)" } ?? "") + ".")
                        .font(.footnote).foregroundStyle(Theme.muted)
                    Button("Cancel", role: .cancel) { withAnimation(.smooth) { model.cancelResume() } }
                        .font(.footnote.weight(.semibold)).tint(Theme.ink2)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Why the glasses camera cannot start, in plain words (from what the glasses report).
    private var glassesProblem: String {
        let states = glasses.deviceDiagnostics.map(\.summary)
        if states.isEmpty { return "No glasses found. Open the Meta AI app and connect your glasses there." }
        if states.allSatisfy({ $0.contains("disconnected") }) {
            return "Your glasses are not connected to this iPhone. Switch them off and on (switch inside the left arm), then open the Meta AI app until they show as connected."
        }
        if states.contains(where: { $0.contains("Arms closed") }) { return "Open the arms of the glasses and put them on." }
        if states.contains(where: { $0.contains("Not worn") }) { return "Put the glasses on to start the camera." }
        if states.contains(where: { $0.contains("update") }) { return "Your glasses or the Meta AI app need an update." }
        return "Waiting for the glasses. Keep them on, arms open, with Meta AI connected."
    }

    /// What ChessLens looks at, and what it does: two identical controls, plus colour as a minor row.
    private var setupCard: some View {
        VStack(spacing: 10) {
            SegmentedPill(options: [.init(tag: "record", symbol: "record.circle", title: "Record"),
                                    .init(tag: "ai", symbol: "cpu", title: "vs AI"),
                                    .init(tag: "train", symbol: "graduationcap.fill", title: "Train", tint: Theme.amber)],
                          selection: modeTag) { tag in
                switch tag {
                case "ai": model.playEngine = true
                case "train": if FairPlay.accepted { model.trainingMode = true } else { showTerms = true }
                default: model.playEngine = false; model.trainingMode = false
                }
            }
            if !model.playEngine {
                SegmentedPill(options: [.init(tag: "physical", symbol: "checkerboard.rectangle", title: "Over the board"),
                                        .init(tag: "screen", symbol: "display", title: "Online")],
                              selection: model.boardKind) { model.boardKind = $0 }
            }
            HStack {
                if model.playEngine {
                    Button { showEngineSetup = true } label: {
                        HStack(spacing: 5) {
                            Text("Stockfish \(model.engineElo) · " + Opening.named(model.engineOpening).name)
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                    }
                    .font(.footnote.weight(.semibold)).tint(Theme.accent).lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    Text(model.trainingMode ? "Train: best moves are spoken. Practice only." : "Record: every move is written down.")
                        .font(.footnote).foregroundStyle(model.trainingMode ? Theme.amber : Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 8)
                colourMenu
            }
            .padding(.horizontal, 6)
        }
        .disabled(model.live)
        .opacity(model.live ? 0.55 : 1)
    }

    private var modeTag: String { model.playEngine ? "ai" : model.trainingMode ? "train" : "record" }

    /// Colour is a minor setting: Auto works it out from which side is nearest (or at the bottom of a screen).
    private var colourMenu: some View {
        Menu {
            Picker("Your colour", selection: $model.colourSetting) {
                Label("Auto", systemImage: "wand.and.stars").tag("auto")
                Label("White", systemImage: "circle").tag("w")
                Label("Black", systemImage: "circle.fill").tag("b")
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "circle.lefthalf.filled")
                Text(model.colourSetting == "auto" ? "Auto colour" : model.colourSetting == "w" ? "White" : "Black")
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
        }
        .fixedSize()
    }

    private func primary(_ title: String, _ symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.glassProminent).controlSize(.large).tint(tint)
    }

    private var liveCard: some View {
        Card {
            Text(model.liveStatus.isEmpty ? "Watching the board…" : model.liveStatus)
                .font(.headline).foregroundStyle(Theme.ink).lineLimit(2)
            if !model.liveMoveList.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(model.liveMoveList.enumerated()), id: \.offset) { index, move in
                                Text(move).font(.callout.monospaced().weight(.medium))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(index == model.liveMoveList.count - 1 ? Theme.accentSoft : Theme.surface2, in: Capsule())
                                    .foregroundStyle(Theme.ink).id(index)
                            }
                        }
                    }
                    .onChange(of: model.liveMoveList.count) { _, count in withAnimation { proxy.scrollTo(count - 1) } }
                }
            }
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if model.playEngine {
                        if model.restoreTarget != nil {
                            ToolButton(symbol: "checkmark.circle.fill", title: "Board set") { model.finishRestore() }
                        } else if model.engineMove != nil {
                            ToolButton(symbol: "speaker.wave.2.fill", title: "Repeat") { model.repeatEngineMove() }
                        } else {
                            ToolButton(symbol: "lightbulb.fill", title: "Hint", disabled: !model.engineHints) { Task { await model.engineHint() } }
                        }
                        ToolButton(symbol: "arrow.uturn.backward", title: "Take back", disabled: !model.canTakeBack) { model.takeBack() }
                    } else {
                        ToolButton(symbol: "arrow.uturn.backward", title: "Undo", disabled: !model.canUndoLiveMove) { model.undoLiveMove() }
                    }
                    ToolButton(symbol: "square.and.pencil", title: "Fix board") { showBoard() }
                    ToolButton(symbol: "list.number", title: "Moves") { showGames() }
                }
            }
        }
    }

}

/// Strength, opening and hints for Play vs Stockfish.
private struct EngineSetupSheet: View {
    @ObservedObject var model: ChessModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(model.engineElo)").font(Theme.display(40)).foregroundStyle(Theme.ink).contentTransition(.numericText())
                            Text("rating").foregroundStyle(Theme.muted)
                            Spacer()
                            Text(level).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                        Slider(value: Binding(get: { Double(model.engineElo) }, set: { model.engineElo = Int($0) }), in: 800...2800, step: 100)
                            .tint(Theme.accent)
                    }
                } header: { Text("Strength") } footer: {
                    Text("Stockfish plays like a player of about this rating. Below 1300 it uses its beginner skill levels.")
                }
                Section {
                    Picker("Opening", selection: $model.engineOpening) {
                        ForEach(Opening.all) { opening in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(opening.name)
                                if !opening.line.isEmpty {
                                    Text(opening.line.prefix(6).joined(separator: " ")).font(.caption.monospaced()).foregroundStyle(Theme.muted)
                                }
                            }.tag(opening.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text("Opening to practise") } footer: {
                    Text("Stockfish follows this opening's main line for its side as long as you stay in it, then plays on by itself.")
                }
                Section {
                    Toggle("Hints", isOn: $model.engineHints).tint(Theme.accent)
                } footer: {
                    Text("Your side is the one nearest to you. Start from the starting position; if you play Black, Stockfish moves first. Take back puts the last moves back.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .navigationTitle("Play Stockfish")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    private var level: String {
        switch model.engineElo {
        case ..<1000: return "Beginner"
        case ..<1400: return "Casual"
        case ..<1800: return "Club"
        case ..<2200: return "Strong club"
        case ..<2500: return "Master"
        default: return "Grandmaster"
        }
    }
}

/// One square action in a row of equal tools: icon over a one-line label.
struct ToolButton: View {
    let symbol: String
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(disabled ? Theme.muted : Theme.accent)
            .frame(maxWidth: .infinity, minHeight: 54)
        }
        .buttonStyle(.glass)
        .disabled(disabled)
        .accessibilityLabel(title)
    }
}

/// A two-way choice in one capsule; used for every switch on the Record tab, so they all look the same.
private struct SegmentedPill: View {
    struct Option { let tag: String; let symbol: String; let title: String; var tint: Color = Theme.accent }
    let options: [Option]
    let selection: String
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.tag) { option in
                let selected = option.tag == selection
                Button { withAnimation(.smooth(duration: 0.25)) { choose(option.tag) } } label: {
                    HStack(spacing: 7) {
                        Image(systemName: option.symbol).foregroundStyle(selected ? option.tint : Theme.muted)
                        Text(option.title).foregroundStyle(selected ? Theme.ink : Theme.muted)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(selected ? Theme.surface : Color.clear, in: Capsule())
                    .overlay(Capsule().strokeBorder(selected ? Theme.line : Color.clear, lineWidth: 1))
                    .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 3, y: 1)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.surface2, in: Capsule())
    }
}

/// The big green card: the move to play, or what ChessLens is doing.
private struct HeroCard: View {
    @ObservedObject var model: ChessModel

    /// The live camera, shown at the top of the card (the card is the stage of the Record tab).
    var camera: AnyView? = nil
    var cameraOn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let camera { camera.padding(.bottom, 6) }
            Eyebrow(text: eyebrow, color: Theme.heroInk.opacity(0.75))
            if model.live && model.playEngine && (model.engineMoveSAN != nil || model.hintSAN != nil) {
                Text(model.engineMoveSAN ?? model.hintSAN ?? "").font(Theme.display(64, weight: .regular)).foregroundStyle(Theme.heroInk)
                    .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.5)
                Text(model.engineMoveSAN != nil ? "Make Stockfish's move on the board." : "Hint: your best move.")
                    .font(.title3).foregroundStyle(Theme.heroInk.opacity(0.9))
            } else if model.live && !model.trainingMode {
                Text(model.liveMoveList.last ?? "Ready").font(Theme.display(64, weight: .regular)).foregroundStyle(Theme.heroInk)
                    .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.5)
                Text(model.liveStatus).font(.title3).foregroundStyle(Theme.heroInk.opacity(0.9))
            } else if let result = model.result, let short = result.short {
                Text(short).font(Theme.display(64, weight: .regular)).foregroundStyle(Theme.heroInk)
                    .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.5)
                Text(result.speech).font(.title3).foregroundStyle(Theme.heroInk.opacity(0.9))
            } else {
                Text(title).font(Theme.display(34, weight: .regular)).foregroundStyle(Theme.heroInk)
                Text(detail).font(.callout).foregroundStyle(Theme.heroInk.opacity(0.8))
            }
            // Numbers only once there is something to count.
            if model.live || model.result != nil {
                Rectangle().fill(Theme.heroInk.opacity(0.18)).frame(height: 1)
                HStack(alignment: .top, spacing: 0) {
                    stat(model.trainingMode ? "Score" : "Result", model.trainingMode ? evaluation : (model.live ? "Ongoing" : "–"))
                    stat("Moves", model.live ? String(model.liveMoveList.count) : "–")
                    stat("You", model.mySide == "w" ? "White" : "Black")
                }
            }
            if let share = EvalBar.share(model.result) {
                EvalBar(whiteShare: share, vertical: false).frame(height: 6)
            }
            if model.result != nil {
                HStack(spacing: 10) {
                    Button { if let r = model.result { model.speak(r.speech) } } label: { Label("Say again", systemImage: "speaker.wave.2.fill") }
                        .buttonStyle(.glass)
                    if model.speaking {
                        Button { model.stopSpeech() } label: { Image(systemName: "stop.fill") }.buttonStyle(.glass)
                    }
                }.font(.subheadline)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Theme.hero, Theme.hero.opacity(0.88)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .environment(\.colorScheme, .dark)
        .animation(.smooth, value: model.result?.short)
    }

    private var eyebrow: String {
        if model.live && model.playEngine {
            if model.engineMoveSAN != nil { return "Stockfish \(model.engineElo) plays" }
            if model.hintSAN != nil { return "Hint" }
            return model.liveMoveList.isEmpty ? "vs Stockfish" : "vs Stockfish · last move"
        }
        if model.live && !model.trainingMode { return model.liveMoveList.isEmpty ? "Recording" : "Recording · last move" }
        if model.live { return model.result != nil ? "Training · your best move" : "Training" }
        return model.result != nil ? "Best move" : "Ready"
    }

    private var title: String {
        if model.live { return model.liveStatus.isEmpty ? "Watching" : "Watching the board" }
        if model.playEngine { return "Play Stockfish" }
        return model.board == nil ? (model.trainingMode ? "Train a game" : "Record a game") : "Position ready"
    }

    private var detail: String {
        if model.live { return model.liveStatus }
        if model.board != nil { return "Scan again, or find the best move on the Board tab." }
        if !cameraOn { return "Start the camera to begin." }
        if model.playEngine { return "Set up the starting position on your side of the board, then start the game." }
        return model.trainingMode ? "Look at the board, then tap Start training." : "Look at the board, then tap Start recording."
    }

    private var evaluation: String {
        guard let result = model.result else { return "–" }
        if let mate = result.mate { return mate > 0 ? "Mate in \(mate)" : "Mated in \(-mate)" }
        guard let cp = result.centipawns else { return "–" }
        return String(format: "%+.1f", cp / 100)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(text: label, color: Theme.heroInk.opacity(0.6))
            Text(value).font(Theme.display(22)).foregroundStyle(Theme.heroInk).lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The live glasses picture with the board overlay. Only this view redraws for every camera frame.
private struct CameraView: View {
    @ObservedObject var preview: PreviewFeed
    @ObservedObject var overlay: LiveOverlay
    let live: Bool
    let on: Bool
    let deviceName: String
    var symbol = "eyeglasses"
    /// Drawn inside the green stage card.
    var onDark = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image = preview.image {
                BoardImage(image: image, outline: live ? overlay.outline : [], centers: live ? overlay.centers : [],
                           squares: live ? overlay.squares : [], corner: 18)
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(onDark ? Color.white.opacity(0.07) : Theme.surface2)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: symbol).font(.system(size: 28, weight: .light))
                            Text("Camera off").font(.callout)
                        }.foregroundStyle(onDark ? Theme.heroInk.opacity(0.6) : Theme.muted)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(onDark ? Color.white.opacity(0.1) : Theme.line, lineWidth: 1))
            }
            HStack(spacing: 6) {
                Circle().fill(on ? Color.green : Theme.muted).frame(width: 7, height: 7)
                Text(deviceName).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            .padding(10)
        }
    }
}

/// The position with its evaluation bar and actions: the same panel on Play and Board.
private struct PositionPanel: View {
    @ObservedObject var model: ChessModel
    let tap: (Int) -> Void
    var showActions = true

    var body: some View {
        if let board = model.board {
            Card(padding: 14) {
                HStack {
                    Button { model.sideToMove = model.sideToMove == "w" ? "b" : "w" } label: {
                        HStack(spacing: 7) {
                            Circle().fill(model.sideToMove == "w" ? Color.white : Color.black)
                                .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1)).frame(width: 11, height: 11)
                            Text(model.sideToMove == "w" ? "White to move" : "Black to move").font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                            Image(systemName: "arrow.left.arrow.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.muted)
                        }
                    }.buttonStyle(.plain)
                    Spacer()
                    if !model.uncertain.isEmpty {
                        Label("\(model.uncertain.count) to check", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.amber)
                    } else if let text = evaluationText {
                        Text(text).font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.muted)
                    }
                }
                HStack(spacing: 10) {
                    EvalBar(whiteShare: EvalBar.share(model.result) ?? 0.5, whiteAtBottom: model.mySide != "b").frame(width: 8)
                    BoardView(board: board, blackBottom: model.mySide == "b", uncertain: model.uncertain,
                              highlight: model.moveSquares, arrow: model.moveArrow, select: tap)
                        .equatable()
                }.fixedSize(horizontal: false, vertical: true)
                if showActions {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button { model.rotateBoard() } label: {
                                Image(systemName: "rotate.right").font(.subheadline.weight(.semibold)).frame(width: 24, height: 24)
                            }.buttonStyle(.glass).controlSize(.large).accessibilityLabel("Rotate board")
                            if model.live {
                                Button { model.continueFromBoard() } label: {
                                    Label("Continue from this board", systemImage: "checkmark").font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                }.buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
                            } else if model.playEngine {
                                // Puzzles and any position: play it out against Stockfish (you play the side to move).
                                Button { model.followFromBoard() } label: {
                                    Label("Play Stockfish from here", systemImage: "cpu").font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                }.buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent).disabled(!model.cameraReady)
                            } else {
                                Button { Task { await model.analyze() } } label: {
                                    Label("Best move", systemImage: "sparkle").font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                }.buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent).disabled(model.busy != nil)
                                if model.cameraReady {
                                    Button { model.followFromBoard() } label: {
                                        Image(systemName: model.playEngine ? "cpu" : "play.fill").font(.subheadline.weight(.semibold)).frame(width: 24, height: 24)
                                    }.buttonStyle(.glass).controlSize(.large)
                                    .accessibilityLabel(model.playEngine ? "Play Stockfish from here" : "Follow a game from here")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var evaluationText: String? {
        guard let result = model.result else { return nil }
        if let mate = result.mate { return mate > 0 ? "Mate in \(mate)" : "Mated in \(-mate)" }
        return result.centipawns.map { String(format: "%+.1f", $0 / 100) }
    }
}

// MARK: - Board

private struct BoardScreen: View {
    @ObservedObject var model: ChessModel
    @State private var photo: PhotosPickerItem?
    @State private var selectedSquare: SelectedSquare?
    @State private var phoneCameraOpen = false
    @State private var manualFEN = ""
    @State private var showFEN = false
    @State private var photoOpen = false

    var body: some View {
        NavigationStack {
            ScrollView { content }
            .background(Theme.paper)
            .toolbar(.hidden, for: .navigationBar)
        }
        .modifier(BoardSheets(model: model, photo: $photo, selectedSquare: $selectedSquare, phoneCameraOpen: $phoneCameraOpen))
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(title: "Board", subtitle: model.board == nil ? "Scan a board, pick a photo or type a FEN" : "Tap any square to change it")
            if model.board != nil {
                PositionPanel(model: model, tap: { selectedSquare = SelectedSquare(index: $0) })
                if let result = model.result {
                    SectionTitle(text: "Best move")
                    moveCard(result)
                }
                if let image = model.image {
                    SectionTitle(text: "Camera")
                    scanCard(image)
                }
                SectionTitle(text: "Details")
                moreCard
            } else {
                emptyCard
            }
            SectionTitle(text: "Add a position")
            Card(padding: 12) { importRow }
            if showFEN { fenCard }
        }
        .padding(.horizontal, 16).padding(.bottom, 24)
    }

    private func moveCard(_ result: MoveSuggestion) -> some View {
        Card {
            HStack(alignment: .center, spacing: 14) {
                Text(result.short ?? "–").font(Theme.display(44)).foregroundStyle(Theme.ink)
                Text(result.speech).font(.callout).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { model.speak(result.speech) } label: { Image(systemName: "speaker.wave.2.fill") }
                    .buttonStyle(.glass).accessibilityLabel("Say again")
            }
        }
    }

    private func scanCard(_ image: UIImage) -> some View {
        Card(padding: 10) {
            ZStack(alignment: .topTrailing) {
                BoardImage(image: image, outline: model.outline, centers: model.pieceCenters,
                           squares: model.board?.squares ?? [], confidence: model.pieceConfidence, corner: 14)
                    .frame(maxHeight: 260)
                    .onTapGesture { photoOpen = true }
                Button { photoOpen = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote.weight(.semibold)) }
                    .buttonStyle(.glass).padding(8).accessibilityLabel("Show full size")
            }
        }
        .sheet(isPresented: $photoOpen) {
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                BoardImage(image: image, outline: model.outline, centers: model.pieceCenters,
                           squares: model.board?.squares ?? [], confidence: model.pieceConfidence, corner: 0)
                    .frame(maxHeight: .infinity)
                Button { photoOpen = false } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 22, height: 22) }
                    .buttonStyle(.glass).padding()
            }
        }
    }

    private var moreCard: some View {
        Card {
            DisclosureGroup {
                VStack(spacing: 10) {
                    castlingRow("White", king: $model.whiteKingCastle, queen: $model.whiteQueenCastle)
                    castlingRow("Black", king: $model.blackKingCastle, queen: $model.blackQueenCastle)
                }.padding(.top, 8)
            } label: {
                Label("Castling rights", systemImage: "crown").font(.callout.weight(.medium)).foregroundStyle(Theme.ink)
            }
            .tint(Theme.muted)
        }
    }

    private func castlingRow(_ side: String, king: Binding<Bool>, queen: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Text(side).font(.callout).foregroundStyle(Theme.ink2).frame(width: 52, alignment: .leading)
            chip("O-O", isOn: king)
            chip("O-O-O", isOn: queen)
            Spacer()
        }
    }

    private func chip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Text(title).font(.callout.monospaced().weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(isOn.wrappedValue ? Theme.accent : Theme.surface2, in: Capsule())
                .foregroundStyle(isOn.wrappedValue ? Color.white : Theme.ink2)
        }.buttonStyle(.plain)
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkerboard.rectangle").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.accent)
            Text("No position yet").font(Theme.display(24)).foregroundStyle(Theme.ink)
            Text("Scan with the glasses on the Play tab, or add a position below.")
                .font(.callout).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 36)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private var importRow: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                PhotosPicker(selection: $photo, matching: .images) {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle").font(.title3)
                        Text("Photo").font(.caption.weight(.semibold))
                    }.frame(maxWidth: .infinity, minHeight: 52)
                }
                    .buttonStyle(.glass)
                Button { phoneCameraOpen = true } label: { importLabel("Camera", "camera") }
                    .buttonStyle(.glass).disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                Button { withAnimation(.smooth) { showFEN.toggle() } } label: { importLabel("FEN", "character.cursor.ibeam") }
                    .buttonStyle(.glass)
            }
        }
        .disabled(model.busy != nil)
    }

    private func importLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.caption.weight(.semibold))
        }.frame(maxWidth: .infinity, minHeight: 52)
    }

    private var fenCard: some View {
        Card {
            TextField("Piece placement or full FEN", text: $manualFEN, axis: .vertical)
                .font(.callout.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(12).background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button { model.importFEN(manualFEN); showFEN = false } label: {
                Label("Use this position", systemImage: "checkmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).tint(Theme.accent)
            .disabled(manualFEN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

private struct BoardSheets: ViewModifier {
    @ObservedObject var model: ChessModel
    @Binding var photo: PhotosPickerItem?
    @Binding var selectedSquare: SelectedSquare?
    @Binding var phoneCameraOpen: Bool

    func body(content: Content) -> some View {
        content
        .sheet(isPresented: $phoneCameraOpen) {
            PhoneCamera { image in
                phoneCameraOpen = false
                if let image { model.accept(image) }
            }.ignoresSafeArea()
        }
        .sheet(item: $selectedSquare) { square in
            PiecePicker(square: square.index, current: model.board?.squares[square.index] ?? nil) { piece in
                model.setPiece(piece, at: square.index)
                selectedSquare = nil
            }
            .presentationDetents([.medium])
        }
        .onChange(of: photo) { _, selected in
            guard let selected else { return }
            Task {
                if let data = try? await selected.loadTransferable(type: Data.self) { model.acceptImage(data) }
                else { model.error = "The selected photo could not be loaded." }
                photo = nil
            }
        }
    }
}

// MARK: - Teach

private struct TeachScreen: View {
    @ObservedObject var model: ChessModel
    @ObservedObject var glasses: GlassesController

    var body: some View {
        let index = model.trainingIndex
        let position = ChessModel.trainingPositions[index]
        let custom = model.customTrainingFEN
        let board = (try? BoardPosition(boardFEN: custom ?? position.fen)) ?? BoardPosition(squares: Array(repeating: nil, count: 64))
        return NavigationStack {
            ScrollView { content(index: index, position: position, custom: custom, board: board) }
            .background(Theme.paper)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    var snapshotContent: some View {
        let index = model.trainingIndex
        let position = ChessModel.trainingPositions[index]
        return content(index: index, position: position, custom: nil, board: (try? BoardPosition(boardFEN: position.fen))!)
    }

    func content(index: Int, position: (fen: String, hint: String), custom: String?, board: BoardPosition) -> some View {
                VStack(alignment: .leading, spacing: 16) {
                    ScreenHeader(title: "Teach", subtitle: "Labelled photos of your own set make recognition better")
                    Card {
                        HStack {
                            Eyebrow(text: custom != nil ? "Book position" : "Position \(index + 1) of \(ChessModel.trainingPositions.count)")
                            Spacer()
                            Text(custom != nil ? "\(model.customTrainingCount) photos" : "\(model.trainingCounts[index]) photos")
                                .font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                        }
                        Text(custom != nil ? "Set up this position on your real board." : position.hint)
                            .font(.title3.weight(.medium)).foregroundStyle(Theme.ink)
                        BoardView(board: board, blackBottom: false, uncertain: [], highlight: []) { _ in }
                        GlassEffectContainer(spacing: 10) {
                            HStack(spacing: 10) {
                                Button { model.trainingIndex = max(0, index - 1) } label: { Image(systemName: "chevron.left").frame(width: 20, height: 20) }
                                    .buttonStyle(.glass).controlSize(.large).disabled(index == 0 || custom != nil)
                                Button { Task { await model.captureTraining() } } label: {
                                    Label(model.trainingBusy ? "Saving…" : "Take photo", systemImage: "camera.fill").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent).disabled(model.trainingBusy)
                                Button { model.trainingIndex = min(ChessModel.trainingPositions.count - 1, index + 1) } label: { Image(systemName: "chevron.right").frame(width: 20, height: 20) }
                                    .buttonStyle(.glass).controlSize(.large).disabled(index == ChessModel.trainingPositions.count - 1 || custom != nil)
                            }
                        }
                        Text("Take 3–4 photos with the glasses from slightly different spots, then go to the next position.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    SectionTitle(text: "Book positions", trailing: "\(model.trainingCounts.reduce(0, +) + model.customTrainingCount) photos")
                    Card {
                        Text("Scan a diagram in Screen mode, fix any wrong squares on the Board tab, then use it here and set it up on your real board.")
                            .font(.callout).foregroundStyle(Theme.ink2)
                        HStack(spacing: 10) {
                            Button { model.useBoardForTraining() } label: { Label("Use my last scan", systemImage: "book.fill").frame(maxWidth: .infinity) }
                                .buttonStyle(.glass)
                            if custom != nil {
                                Button { model.customTrainingFEN = nil } label: { Label("Set positions", systemImage: "list.number").frame(maxWidth: .infinity) }
                                    .buttonStyle(.glass)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
    }
}

// MARK: - Settings

private struct SettingsScreen: View {
    @ObservedObject var model: ChessModel
    @AppStorage("ChessLens.playerName") private var playerName = ""
    @State private var showTerms = false
    @State private var showTeach = false
    @State private var showPieces = false
    @State private var showPrivacy = false
    @State private var contributeTick = false
    @AppStorage("ChessLens.cameraSource") private var cameraSource = "glasses"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image("Logo").resizable().frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ChessLens").font(Theme.display(24, weight: .medium))
                            Text("Version " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }.padding(.vertical, 4)
                }
                Section {
                    TextField("Your name (for the scoresheet)", text: $playerName)
                        .textInputAutocapitalization(.words).autocorrectionDisabled()
                    Toggle("Say every move out loud", isOn: $model.announceMoves).tint(Theme.accent)
                } header: { Text("Recording") } footer: {
                    Text("Your name goes into the White or Black field of every game you record. Announcing moves also helps blind and low-vision players follow the game.")
                }
                Section {
                    Picker("Camera", selection: $cameraSource) {
                        Text("Meta glasses").tag("glasses")
                        Text("iPhone").tag("phone")
                    }
                    Button("Check my board again") { model.resetCalibration(); showTeach = true }
                    Button("Teach ChessLens your pieces") { showPieces = true }
                    Button("Run the setup tour again") {
                        UserDefaults.standard.set(0, forKey: "ChessLens.setupPage")
                        UserDefaults.standard.set(false, forKey: "ChessLens.setupDone")
                        NotificationCenter.default.post(name: .chessLensRunSetup, object: nil)
                    }
                } header: { Text("Board and camera") } footer: {
                    Text("The board check reads your starting position and tells you if the camera needs to move. Photos stay on this iPhone.")
                }
                MacSettingsSection()
                Section {
                    Toggle("Help improve ChessLens", isOn: Binding(get: { BoardContribution.enabled }, set: { BoardContribution.set($0); contributeTick.toggle() }))
                        .tint(Theme.accent)
                    Button("Privacy & what we keep") { showPrivacy = true }
                    if BoardContribution.enabled || BoardContribution.queuedCount > 0 {
                        HStack {
                            Text("Board photos waiting to be shared").foregroundStyle(Theme.ink2)
                            Spacer()
                            Text("\(BoardContribution.queuedCount)" + (contributeTick ? "" : "")).foregroundStyle(Theme.muted)
                        }
                    }
                } header: { Text("Board photos") } footer: {
                    Text("Shares a few photos per game, cut to just the board, to train ChessLens's recognition. Nothing else about you is attached.")
                }
                Section {
                    Toggle("Training mode", isOn: Binding(get: { model.trainingMode }, set: { on in
                        if on && !FairPlay.accepted { showTerms = true } else { model.trainingMode = on }
                    })).tint(Theme.accent)
                    Button("Fair-play terms") { showTerms = true }
                    if let date = FairPlay.acceptedDate {
                        Text("Accepted " + date.formatted(date: .abbreviated, time: .omitted)).font(.footnote).foregroundStyle(Theme.muted)
                    }
                } header: { Text("Training") } footer: {
                    Text("Speaks the engine's best move and the evaluation while a game is followed. For practice against yourself, puzzles and analysis only: never use it in a game against another person.")
                }
                Section {
                    Picker("Voice", selection: $model.voiceStyle) {
                        Text("Standard").tag("standard")
                        Text("Female").tag("female")
                        Text("Male").tag("male")
                    }.pickerStyle(.segmented)
                    HStack {
                        Text(model.voiceName).foregroundStyle(Theme.ink2)
                        Spacer()
                        Button("Listen", systemImage: "play.circle.fill") { model.previewVoice() }
                    }
                } header: { Text("Voice") } footer: {
                    Text("Female and Male are natural neural voices (Kokoro), built into the app and fully offline. Standard is the iPhone's own voice.")
                }
                Section("Audio") {
                    HStack { Text("Output (choose your glasses)"); Spacer(); AudioRoutePicker().frame(width: 36, height: 36) }
                    Toggle("Use the iPhone speaker when no glasses are connected", isOn: $model.allowPhoneSpeaker).tint(Theme.accent)
                    Text("Now: " + model.audioOutput).font(.footnote).foregroundStyle(Theme.muted)
                }
                Section("Glasses") {
                    Button("Allow camera access") { Task { await model.glasses.allowCamera() } }
                    ForEach(model.glasses.deviceDiagnostics) { device in
                        VStack(alignment: .leading) {
                            Text(device.name)
                            Text(device.summary).font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                }
                Section("About") {
                    Text("Everything runs on this iPhone. ChessLens is free software (AGPL-3.0). Real boards: ChessCam grid and piece detectors (AGPL-3.0), piece detector fine-tuned for ChessLens\(ChessQueriesRecognizer.isBundled ? "; scans: ChessQueries (PolyForm Noncommercial, added locally)" : ""). Screens: Chess_diagram_to_FEN (MIT). Engine: Stockfish 17 (GPL-3.0) via ChessKitEngine (MIT), networks CC0. Voices: Kokoro-82M (Apache-2.0). Pieces: cburnett by Colin M.L. Burnett (GPLv2+).")
                        .font(.footnote).foregroundStyle(Theme.ink2)
                    Text("Made for study and demonstrations, not for rated games.").font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .navigationTitle("Settings")
            .sheet(isPresented: $showPrivacy) { PrivacyView() }
            .sheet(isPresented: $showPieces) {
                TeachScreen(model: model, glasses: model.glasses).presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showTeach) {
                NavigationStack {
                    ScrollView { TeachStartView(model: model, glasses: model.glasses, cameraSource: cameraSource).padding(20) }
                        .background(Theme.paper)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showTeach = false } } }
                }
            }
            .sheet(isPresented: $showTerms) {
                TermsView(onAccept: { showTerms = false; model.trainingMode = true }, onCancel: { showTerms = false })
            }
        }
    }
}

/// A photo with what ChessLens found: the board's grid drawn in perspective and a small marker per piece.
private struct BoardImage: View {
    let image: UIImage
    let outline: [CGPoint]
    var centers: [CGPoint] = []
    var squares: [Character?] = []
    var confidence: [Float] = []
    var corner: CGFloat = 10

    var body: some View {
        Image(uiImage: image).resizable().scaledToFit()
            .overlay {
                GeometryReader { geometry in
                    let size = geometry.size
                    ZStack(alignment: .topLeading) {
                        if outline.count == 4 {
                            let corners = outline.map { Pt(Double($0.x * size.width), Double($0.y * size.height)) }
                            if let h = Homography.fit([Pt(0, 0), Pt(8, 0), Pt(8, 8), Pt(0, 8)], corners) {
                                Path { path in
                                    for k in 1..<8 {
                                        let t = Double(k)
                                        path.move(to: cg(h.apply(Pt(t, 0)))); path.addLine(to: cg(h.apply(Pt(t, 8))))
                                        path.move(to: cg(h.apply(Pt(0, t)))); path.addLine(to: cg(h.apply(Pt(8, t))))
                                    }
                                }.stroke(Color.white.opacity(0.45), lineWidth: 0.8)
                            }
                            Path { path in
                                path.addLines(outline.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
                                path.closeSubpath()
                            }
                            .stroke(Color(red: 0.62, green: 0.86, blue: 0.70), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                            .shadow(color: Color(red: 0.4, green: 0.9, blue: 0.6).opacity(0.6), radius: 4)
                        }
                        if centers.count == 64, squares.count == 64 {
                            ForEach(0..<64, id: \.self) { index in
                                if let piece = squares[index] {
                                    PieceTag(piece: piece, confidence: confidence.count == 64 ? confidence[index] : nil, size: max(16, size.width / 22))
                                        .position(x: centers[index].x * size.width, y: centers[index].y * size.height)
                                }
                            }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .frame(maxWidth: .infinity)
    }

    private func cg(_ p: Pt) -> CGPoint { CGPoint(x: p.x, y: p.y) }
}

/// A small round marker with the piece that was read on that square; amber ring when unsure.
private struct PieceTag: View {
    let piece: Character
    let confidence: Float?
    var size: CGFloat = 18

    var body: some View {
        let unsure = (confidence ?? 1) < 0.6
        Image(BoardPosition.assetName(piece)).resizable().scaledToFit()
            .padding(size * 0.12)
            .frame(width: size, height: size)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay(Circle().strokeBorder(unsure ? Theme.amber : Color.white.opacity(0.85), lineWidth: unsure ? 2 : 1))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

private struct SelectedSquare: Identifiable {
    let index: Int
    var id: Int { index }
}

/// The board, drawn in one pass (Canvas) so it stays smooth: warm squares in the app's green,
/// coordinates in the corners, an arrow for the suggested move, dashed amber squares to check.
struct BoardView: View, Equatable {
    let board: BoardPosition
    let blackBottom: Bool
    let uncertain: Set<Int>
    let highlight: Set<Int>
    var arrow: (from: Int, to: Int)? = nil
    let select: (Int) -> Void

    nonisolated static func == (a: BoardView, b: BoardView) -> Bool {
        a.board.squares == b.board.squares && a.blackBottom == b.blackBottom && a.uncertain == b.uncertain
            && a.highlight == b.highlight && a.arrow?.from == b.arrow?.from && a.arrow?.to == b.arrow?.to
    }

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            canvas
                .frame(width: side, height: side)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    let cell = side / 8
                    let column = min(7, max(0, Int(value.location.x / cell))), row = min(7, max(0, Int(value.location.y / cell)))
                    let display = row * 8 + column
                    select(blackBottom ? 63 - display : display)
                })
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(5)
        .background(Theme.boardFrame, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chess board")
    }

    private var canvas: some View {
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
                let font = Font.system(size: max(8, cell * 0.19), weight: .semibold, design: .serif)
                if display % 8 == 0 {
                    context.draw(Text(String(name.suffix(1))).font(font).foregroundStyle(coordinate),
                                 at: CGPoint(x: rect.minX + cell * 0.12, y: rect.minY + cell * 0.15))
                }
                if display / 8 == 7 {
                    context.draw(Text(String(name.prefix(1))).font(font).foregroundStyle(coordinate),
                                 at: CGPoint(x: rect.maxX - cell * 0.12, y: rect.maxY - cell * 0.15))
                }
                if let piece = board.squares[index] {
                    var shadow = context
                    shadow.addFilter(.shadow(color: .black.opacity(0.22), radius: cell * 0.03, x: 0, y: cell * 0.02))
                    shadow.draw(context.resolve(Image(BoardPosition.assetName(piece))), in: rect.insetBy(dx: cell * 0.04, dy: cell * 0.04))
                }
                if uncertain.contains(index) {
                    context.stroke(Path(rect.insetBy(dx: 1.5, dy: 1.5)), with: .color(Theme.amber),
                                   style: StrokeStyle(lineWidth: 2.5, dash: [5, 3]))
                }
            }
            if let arrow { drawArrow(context, from: center(arrow.from, cell), to: center(arrow.to, cell), cell: cell) }
        }
    }

    private func center(_ index: Int, _ cell: CGFloat) -> CGPoint {
        let display = blackBottom ? 63 - index : index
        return CGPoint(x: (CGFloat(display % 8) + 0.5) * cell, y: (CGFloat(display / 8) + 0.5) * cell)
    }

    private func drawArrow(_ context: GraphicsContext, from: CGPoint, to: CGPoint, cell: CGFloat) {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = max(1, sqrt(dx * dx + dy * dy))
        let ux = dx / length, uy = dy / length
        let head = cell * 0.42, width = cell * 0.17
        let tip = CGPoint(x: to.x - ux * cell * 0.12, y: to.y - uy * cell * 0.12)
        let base = CGPoint(x: tip.x - ux * head, y: tip.y - uy * head)
        var line = Path()
        line.move(to: CGPoint(x: from.x + ux * cell * 0.15, y: from.y + uy * cell * 0.15))
        line.addLine(to: base)
        context.stroke(line, with: .color(Theme.arrow), style: StrokeStyle(lineWidth: width, lineCap: .round))
        var triangle = Path()
        triangle.move(to: tip)
        triangle.addLine(to: CGPoint(x: base.x - uy * head * 0.62, y: base.y + ux * head * 0.62))
        triangle.addLine(to: CGPoint(x: base.x + uy * head * 0.62, y: base.y - ux * head * 0.62))
        triangle.closeSubpath()
        context.fill(triangle, with: .color(Theme.arrow))
    }
}

/// White's share of the winning chances, as a bar (vertical next to the board, or horizontal).
private struct EvalBar: View {
    let whiteShare: Double   // 0...1
    var vertical = true
    var whiteAtBottom = true

    var body: some View {
        GeometryReader { geometry in
            let length = vertical ? geometry.size.height : geometry.size.width
            let white = length * whiteShare
            ZStack(alignment: vertical ? (whiteAtBottom ? .bottom : .top) : .leading) {
                Capsule().fill(Color(white: 0.16))
                Capsule().fill(Color(white: 0.95))
                    .frame(width: vertical ? nil : white, height: vertical ? white : nil)
            }
            .animation(.smooth(duration: 0.5), value: whiteShare)
        }
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
    }

    /// White's winning share from a score for the side to move.
    static func share(_ result: MoveSuggestion?) -> Double? {
        guard let result else { return nil }
        let whiteToMove = result.fen.split(separator: " ").dropFirst().first == "w"
        var cp: Double
        if let mate = result.mate { cp = mate > 0 ? 3000 : -3000 } else if let c = result.centipawns { cp = c } else { return nil }
        if !whiteToMove { cp = -cp }
        return 1 / (1 + exp(-0.00368208 * cp))
    }
}

private struct PiecePicker: View {
    let square: Int
    let current: Character?
    let choose: (Character?) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Now: " + BoardPosition.pieceName(current)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 18) {
                    ForEach(BoardPosition.choices, id: \.self) { piece in
                        Button { choose(piece) } label: {
                            Image(BoardPosition.assetName(piece)).resizable().scaledToFit().frame(width: 46, height: 46)
                        }.accessibilityLabel(BoardPosition.pieceName(piece))
                    }
                }
                Button("Empty square", systemImage: "xmark.square") { choose(nil) }.buttonStyle(.bordered)
            }.padding()
            .navigationTitle("Edit " + BoardPosition.name(square)).navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct PhoneCamera: UIViewControllerRepresentable {
    let finish: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (UIImage?) -> Void
        init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    }
}



extension Notification.Name {
    static let chessLensRunSetup = Notification.Name("ChessLensRunSetup")
    static let chessLensShowTab = Notification.Name("ChessLensShowTab")
}
