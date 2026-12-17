import Foundation
import Network
import AppKit

/// The camera picture from the phone, in its own object so only the camera view redraws ~5 times a second.
@MainActor
final class CameraFeed: ObservableObject {
    @Published var image: NSImage?
    @Published var outline: [CGPoint] = []
    @Published var lastFrame = Date.distantPast
}

/// Advertises ChessLens on the local network and talks to the iPhone (see ios/ChessLens/Link/LinkProtocol.swift).
@MainActor
final class LinkServer: ObservableObject {
    @Published private(set) var phoneName: String?
    @Published private(set) var state: LiveState?
    @Published private(set) var listening = false
    @Published private(set) var problem: String?
    @Published private(set) var photosReceived = 0
    let camera = CameraFeed()
    let library: Library
    let macName = Host.current().localizedName ?? "Mac"

    private var listener: NWListener?
    private var connection: NWConnection?
    private var wantQueue: [String] = []

    init(library: Library) {
        self.library = library
        start()
    }

    var connected: Bool { phoneName != nil }

    func start() {
        listener?.cancel()
        do {
            let options = NWProtocolTCP.Options()
            options.noDelay = true
            options.enableKeepalive = true
            options.keepaliveIdle = 5
            let parameters = NWParameters(tls: nil, tcp: options)
            parameters.includePeerToPeer = false
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(name: macName, type: Link.service)
            listener.stateUpdateHandler = { state in
                print("[ChessLens] listener \(state)")
                DispatchQueue.main.async {
                    switch state {
                    case .ready: self.listening = true; self.problem = nil
                    case let .failed(error):
                        self.listening = false
                        self.problem = "The network is not available (\(error.localizedDescription)). Retrying…"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.start() }
                    case .cancelled: self.listening = false
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { connection in
                DispatchQueue.main.async { self.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            problem = "Could not open the network port: \(error.localizedDescription)"
        }
    }

    private func accept(_ new: NWConnection) {
        // One phone at a time: the newest connection wins (the phone reconnects after sleep or a Wi-Fi change).
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = new
        print("[ChessLens] incoming \(new.endpoint)")
        new.stateUpdateHandler = { [weak new] state in
            print("[ChessLens] connection \(state)")
            DispatchQueue.main.async {
                guard let new, new === self.connection else { return }
                switch state {
                case .failed, .cancelled: self.closed(new)
                default: break
                }
            }
        }
        LinkReader.start(new, frame: { kind, payload in
            DispatchQueue.main.async { self.received(kind, payload, from: new) }
        }, closed: {
            DispatchQueue.main.async { self.closed(new) }
        })
        new.start(queue: .main)
    }

    private func closed(_ old: NWConnection) {
        guard old === connection else { return }
        connection?.cancel()
        connection = nil
        phoneName = nil
        state = nil
        camera.image = nil
        camera.outline = []
        wantQueue = []
        inFlight = 0
    }

    private func send(_ message: LinkMessage) {
        guard let connection, let data = LinkFrame.message(message) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func command(_ command: Link.Command) {
        var message = LinkMessage(.command)
        message.command = command
        send(message)
    }

    private func received(_ kind: Link.Kind, _ payload: Data, from source: NWConnection) {
        guard source === connection else { return }
        switch kind {
        case .camera:
            guard let (outline, jpeg) = LinkFrame.parseCamera(payload), let image = NSImage(data: jpeg) else { return }
            camera.image = image
            camera.outline = outline
            camera.lastFrame = Date()
        case .file:
            guard let (header, data) = LinkFrame.parseFile(payload) else { return }
            if library.training.write(header, data: data), header.path.hasSuffix(".jpg") { photosReceived += 1 }
            fileArrived()
        case .message:
            guard let message = try? JSONDecoder().decode(LinkMessage.self, from: payload) else { return }
            handle(message)
        }
    }

    private func handle(_ message: LinkMessage) {
        switch message.kind {
        case .hello:
            phoneName = message.name ?? "iPhone"
            var welcome = LinkMessage(.welcome)
            welcome.name = macName
            welcome.version = Link.version
            send(welcome)
        case .state:
            state = message.state
        case .games:
            library.upsert(message.games ?? [])
        case .deleted:
            if let id = message.id { library.removedOnPhone(id) }
        case .trainList:
            let missing = library.training.missing(message.files ?? [])
            let pending = Set(wantQueue)
            wantQueue += missing.filter { !pending.contains($0) }
            requestMoreFiles()
        default:
            break
        }
    }

    /// Asks for training files in small batches, so the live board never waits behind hundreds of photos.
    private var inFlight = 0
    private var lastFileAt = Date.distantPast
    private var watchdog: Timer?

    private func fileArrived() {
        inFlight = max(0, inFlight - 1)
        lastFileAt = Date()
        requestMoreFiles()
    }

    private func requestMoreFiles() {
        if watchdog == nil {
            // A file the phone could not send must not stall the rest.
            watchdog = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if self.inFlight > 0, Date().timeIntervalSince(self.lastFileAt) > 8 { self.inFlight = 0; self.requestMoreFiles() }
                }
            }
        }
        guard inFlight == 0, connection != nil, !wantQueue.isEmpty else { return }
        let batch = Array(wantQueue.prefix(40))
        wantQueue.removeFirst(batch.count)
        inFlight = batch.count
        lastFileAt = Date()
        var message = LinkMessage(.trainWant)
        message.files = batch
        send(message)
    }
}
