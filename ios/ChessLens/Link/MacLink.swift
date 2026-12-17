import Foundation
import Network
import UIKit
import Combine
import SwiftUI

/// Sends what the iPhone sees to ChessLens on the Mac: live board, moves and camera, every game (as it is recorded)
/// and the training photos. Finds the Mac by itself on the home network; the first time, the phone asks once.
@MainActor
final class MacLink: ObservableObject {
    static let shared = MacLink()

    @Published private(set) var macName: String?            // connected Mac
    @Published private(set) var nearby: [String] = []        // Macs running ChessLens on this network
    @Published var askToPair: String?                        // a new Mac: "Connect to …?"
    @Published private(set) var lastSync: Date?
    @Published private(set) var photosSent = 0
    @Published var pocket = false                            // black screen while the phone is in a pocket

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey); newValue ? resume() : stop(); objectWillChange.send() }
    }
    private static let enabledKey = "ChessLens.macLink"
    private static let trustedKey = "ChessLens.trustedMacs"
    private var trusted: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.trustedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.trustedKey) }
    }

    private weak var model: ChessModel?
    private var bag = Set<AnyCancellable>()
    private var browser: NWBrowser?
    private var endpoints: [String: NWEndpoint] = [:]
    private var declined: Set<String> = []
    private var connection: NWConnection?
    private var connectingTo: String?
    private var ready = false
    private var lastState: LiveState?
    private var sentGames: [UUID: GameRecord] = [:]
    private var trainSignatures: [String: String] = [:]
    private var frameBusy = false
    private var lastFrame = Date.distantPast
    private var trainTimer: Timer?
    private var retry: Task<Void, Never>?

    func attach(_ model: ChessModel) {
        guard self.model == nil else { return }
        self.model = model
        let glassesFrame = model.glasses.onFrame
        model.glasses.onFrame = { [weak self] frame in glassesFrame?(frame); self?.offer(frame) }
        let phoneFrame = model.phone.onFrame
        model.phone.onFrame = { [weak self] frame in phoneFrame?(frame); self?.offer(frame) }
        model.objectWillChange
            .throttle(for: .milliseconds(150), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.pushState() } }
            .store(in: &bag)
        GameLibrary.shared.$games
            .throttle(for: .milliseconds(400), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] games in self?.pushGames(games) }
            .store(in: &bag)
        UIDevice.current.isBatteryMonitoringEnabled = true
        resume()
    }

    // MARK: Finding the Mac

    func resume() {
        guard enabled, model != nil else { return }
        if browser == nil { browse() }
        if connection == nil { connectIfPossible() }
    }

    func stop() {
        browser?.cancel(); browser = nil
        drop()
        nearby = []; endpoints = [:]
    }

    private func browse() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: Link.service, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { results, _ in
            MainActor.assumeIsolated {
                var found: [String: NWEndpoint] = [:]
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint { found[name] = result.endpoint }
                }
                self.endpoints = found
                print("[ChessLens mac] found \(found.keys.sorted()) trusted \(self.trusted)")
                self.nearby = found.keys.sorted()
                self.connectIfPossible()
            }
        }
        browser.stateUpdateHandler = { state in
            print("[ChessLens mac] browser \(state)")
            MainActor.assumeIsolated {
                if case .failed = state { self.browser?.cancel(); self.browser = nil; self.scheduleRetry() }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func connectIfPossible() {
        guard enabled, connection == nil else { return }
        if let name = trusted.first(where: { endpoints[$0] != nil }) { connect(name); return }
        // A Mac never paired before: ask once (only if none of the trusted ones is around).
        if askToPair == nil, let name = endpoints.keys.sorted().first(where: { !declined.contains($0) && !trusted.contains($0) }) {
            askToPair = name
        }
    }

    func answerPair(_ yes: Bool) {
        guard let name = askToPair else { return }
        askToPair = nil
        if yes { trusted = [name] + trusted.filter { $0 != name }; connect(name) } else { declined.insert(name) }
    }

    func forgetMacs() {
        trusted = []
        declined = []
        drop()
        connectIfPossible()
        objectWillChange.send()
    }

    var trustedMacs: [String] { trusted }

    private func connect(_ name: String) {
        guard let endpoint = endpoints[name] else { return }
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        options.keepaliveIdle = 5
        let connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: options))
        self.connection = connection
        connectingTo = name
        print("[ChessLens mac] connecting to \(name) \(endpoint)")
        connection.stateUpdateHandler = { [weak connection] state in
            print("[ChessLens mac] connection \(state)")
            MainActor.assumeIsolated {
                guard let connection, connection === self.connection else { return }
                switch state {
                case .ready: self.opened(name)
                case .failed, .cancelled: self.drop(); self.scheduleRetry()
                case .waiting: connection.cancel()
                default: break
                }
            }
        }
        LinkReader.start(connection, frame: { kind, payload in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.received(kind, payload, from: connection) } }
        }, closed: {
            DispatchQueue.main.async { MainActor.assumeIsolated { if connection === self.connection { self.drop(); self.scheduleRetry() } } }
        })
        connection.start(queue: .main)
    }

    private func scheduleRetry() {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.resume()
        }
    }

    private func opened(_ name: String) {
        ready = true
        macName = name
        sentGames = [:]
        trainSignatures = [:]
        lastState = nil
        var hello = LinkMessage(.hello)
        hello.name = UIDevice.current.name
        hello.device = UIDevice.current.identifierForVendor?.uuidString
        hello.version = Link.version
        send(hello)
        pushState()
        pushGames(GameLibrary.shared.games)
        pushTraining()
        trainTimer?.invalidate()
        trainTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { self.pushTraining() }
        }
    }

    private func drop() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        connectingTo = nil
        ready = false
        macName = nil
        frameBusy = false
        trainTimer?.invalidate(); trainTimer = nil
    }

    // MARK: Sending

    private func send(_ message: LinkMessage) {
        guard ready, let data = LinkFrame.message(message) else { return }
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func pushState() {
        guard ready, let model else { return }
        var state = LiveState()
        state.source = model.usesPhone ? "phone" : "glasses"
        state.cameraOn = model.cameraReady
        state.recording = model.live
        state.status = model.liveStatusText
        state.boardFEN = model.board?.boardFEN
        state.sideToMove = model.sideToMove
        state.mySide = model.mySide
        state.moves = model.liveMoveList
        state.lastMove = model.live ? model.liveMoves.last : nil
        state.gameID = model.recordingID
        state.engine = model.playEngine
        state.engineElo = model.engineElo
        state.engineMove = model.engineMoveSAN
        state.hint = model.hintSAN
        let level = UIDevice.current.batteryLevel
        state.battery = level >= 0 ? Int((level * 100).rounded()) : nil
        guard state != lastState else { return }
        lastState = state
        var message = LinkMessage(.state)
        message.state = state
        send(message)
    }

    private func pushGames(_ games: [GameRecord]) {
        guard ready else { return }
        let changed = games.filter { sentGames[$0.id] != $0 }
        let current = Set(games.map(\.id))
        for id in sentGames.keys where !current.contains(id) {
            var message = LinkMessage(.deleted)
            message.id = id
            send(message)
            sentGames[id] = nil
        }
        guard !changed.isEmpty else { return }
        // In batches, so one huge message never holds up the live board.
        for start in stride(from: 0, to: changed.count, by: 25) {
            var message = LinkMessage(.games)
            message.games = Array(changed[start..<min(changed.count, start + 25)])
            send(message)
        }
        for game in changed { sentGames[game.id] = game }
        lastSync = Date()
    }

    /// Training folders whose files changed since the last look: their file lists go to the Mac, which asks for what it lacks.
    private func pushTraining() {
        guard ready else { return }
        let known = trainSignatures
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let root = TrainingFrames.root
            var lists: [String] = []
            var signatures: [String: String] = [:]
            for folder in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where UUID(uuidString: folder) != nil {
                let dir = root.appendingPathComponent(folder)
                let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
                var entries: [String] = []
                for name in names where LinkFrame.safePath(folder + "/" + name) != nil {
                    let attributes = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
                    let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    entries.append(folder + "/" + name + "|" + String(Int(modified)))
                }
                let signature = String(entries.count) + ":" + String(entries.joined().hashValue)
                signatures[folder] = signature
                if known[folder] != signature { lists += entries }
            }
            let changed = lists
            await MainActor.run {
                self.trainSignatures = signatures
                guard !changed.isEmpty else { return }
                var message = LinkMessage(.trainList)
                message.files = changed
                self.send(message)
            }
        }
    }

    private func sendFiles(_ paths: [String]) {
        guard ready, let connection else { return }
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            var sent = 0
            for path in paths {
                guard let parts = LinkFrame.safePath(path) else { continue }
                let url = TrainingFrames.root.appendingPathComponent(parts.folder).appendingPathComponent(parts.name)
                guard let data = try? Data(contentsOf: url) else { continue }
                let modified = ((try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                guard let frame = LinkFrame.file(LinkFileHeader(path: path, modified: modified), data: data) else { continue }
                // One file at a time: wait until the network has taken it.
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    connection.send(content: frame, completion: .contentProcessed { _ in done.resume() })
                }
                sent += 1
            }
            let count = sent
            await MainActor.run { self.photosSent += count; self.lastSync = Date() }
        }
    }

    /// Camera frames for the Mac's big view: about 5 a second, smaller JPEGs, never queued up.
    private func offer(_ frame: UIImage) {
        guard ready, !frameBusy, Date().timeIntervalSince(lastFrame) > 0.18, let connection, let model else { return }
        frameBusy = true
        lastFrame = Date()
        let box = ImageBox(image: frame)
        let outline = model.live ? model.overlay.outline : []
        Task.detached(priority: .utility) {
            let image = box.image
            let side: CGFloat = 960
            let scale = min(1, side / max(image.size.width, image.size.height))
            let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let jpeg = small.jpegData(compressionQuality: 0.6) else {
                await MainActor.run { self.frameBusy = false }; return
            }
            let data = LinkFrame.camera(jpeg: jpeg, outline: outline)
            connection.send(content: data, completion: .contentProcessed { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.frameBusy = false } }
            })
        }
    }

    // MARK: Receiving

    private func received(_ kind: Link.Kind, _ payload: Data, from connection: NWConnection) {
        guard connection === self.connection, kind == .message,
              let message = try? JSONDecoder().decode(LinkMessage.self, from: payload) else { return }
        switch message.kind {
        case .welcome:
            if let name = message.name { macName = name }
        case .trainWant:
            sendFiles(message.files ?? [])
        case .command:
            guard let model, let command = message.command else { return }
            switch command {
            case .record: model.toggleLive()
            case .undo: if model.canUndoLiveMove { model.undoLiveMove() }
            case .repeatMove: model.repeatEngineMove()
            case .pocket: pocket.toggle()
            case .newGameFromBoard: model.continueFromBoard(newGame: true)
            }
        default: break
        }
    }
}

// MARK: Phone UI

/// "Connect to this Mac?" and the pocket screen, on top of the whole app.
struct MacLinkUI: ViewModifier {
    @ObservedObject var link = MacLink.shared

    func body(content: Content) -> some View {
        content
            .alert("Connect to \(link.askToPair ?? "this Mac")?", isPresented: Binding(get: { link.askToPair != nil }, set: { if !$0 { link.answerPair(false) } })) {
                Button("Connect") { link.answerPair(true) }
                Button("Not now", role: .cancel) { link.answerPair(false) }
            } message: {
                Text("ChessLens is open on this Mac. It will show the board and camera big, keep every game as PGN and collect your training photos. Over your Wi-Fi only.")
            }
            .overlay { if link.pocket { PocketScreen { link.pocket = false } } }
    }
}

/// Black screen for the pocket: no accidental taps, little battery. The camera and recording keep running.
private struct PocketScreen: View {
    let wake: () -> Void
    @State private var brightness: CGFloat = 0.5
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "hand.tap").font(.system(size: 28, weight: .light))
                Text("Double-tap to wake").font(.footnote)
            }.foregroundStyle(.white.opacity(0.25))
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { wake() }
        .onAppear {
            if let screen = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.screen }).first {
                brightness = screen.brightness
                screen.brightness = 0.01
            }
        }
        .onDisappear {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first?.brightness = brightness
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }
}

/// Settings › Mac.
struct MacSettingsSection: View {
    @ObservedObject var link = MacLink.shared
    var body: some View {
        Section {
            Toggle("Connect to my Mac", isOn: Binding(get: { link.enabled }, set: { link.enabled = $0 })).tint(Theme.accent)
            if link.enabled {
                HStack {
                    Circle().fill(link.macName != nil ? Color.green : Theme.muted).frame(width: 8, height: 8)
                    Text(link.macName.map { "Connected to " + $0 } ?? (link.nearby.isEmpty ? "Looking for ChessLens on your Mac…" : "Mac found: " + link.nearby.joined(separator: ", ")))
                        .foregroundStyle(Theme.ink2)
                }
                if link.macName != nil {
                    Button("Black screen for the pocket") { link.pocket = true }
                }
                if !link.trustedMacs.isEmpty {
                    Button("Forget paired Macs", role: .destructive) { link.forgetMacs() }
                }
            }
        } header: { Text("Mac") } footer: {
            Text("Open ChessLens on your Mac (same Wi-Fi) and it connects by itself: big live board and camera, every game saved as PGN, training photos copied for you. Keep this app open; the black screen saves battery while the phone is in your pocket.")
        }
    }
}
