// Pretends to be the iPhone: finds ChessLens on this Mac, sends a live state, a camera frame, two games and
// a training folder, then answers the Mac's file requests. For testing the Mac app without the phone.
//   cd mac && swift tools/fakephone.swift <any.jpg> [seconds]
import Foundation
import Network
import AppKit

let args = CommandLine.arguments
let jpeg = (try? Data(contentsOf: URL(fileURLWithPath: args.count > 1 ? args[1] : ""))) ?? Data()
let seconds = Double(args.count > 2 ? args[2] : "8") ?? 8
let gameID = UUID(uuidString: "00000000-0000-4000-8000-00000000C1E5")!
let trainDir = FileManager.default.temporaryDirectory.appendingPathComponent("fakephone-train/" + gameID.uuidString)
try? FileManager.default.createDirectory(at: trainDir, withIntermediateDirectories: true)
try? jpeg.write(to: trainDir.appendingPathComponent("20261106-200000-000.jpg"))
try? "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1 | unchanged | ply 1".write(to: trainDir.appendingPathComponent("20261106-200000-000.txt"), atomically: true, encoding: .utf8)
try? "".write(to: trainDir.appendingPathComponent("confirmed"), atomically: true, encoding: .utf8)

var connection: NWConnection?
func send(_ data: Data?) { if let data { connection?.send(content: data, completion: .contentProcessed { _ in }) } }

let browser = NWBrowser(for: .bonjour(type: Link.service, domain: nil), using: NWParameters())
browser.browseResultsChangedHandler = { results, _ in
    guard connection == nil, let result = results.first else { return }
    print("found", result.endpoint)
    let c = NWConnection(to: result.endpoint, using: .tcp)
    connection = c
    c.stateUpdateHandler = { state in
        print("state", state)
        guard case .ready = state else { return }
        var hello = LinkMessage(.hello); hello.name = "Test iPhone"; hello.version = Link.version; send(LinkFrame.message(hello))
        var state = LiveState()
        state.cameraOn = true; state.recording = true; state.status = "Your move."
        state.boardFEN = "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R"; state.sideToMove = "w"
        state.moves = ["e4", "e5", "Nf3", "Nc6"]; state.lastMove = "b8c6"; state.gameID = gameID; state.battery = 81
        state.engine = true; state.engineElo = 1800
        var m = LinkMessage(.state); m.state = state; send(LinkFrame.message(m))
        send(LinkFrame.camera(jpeg: jpeg, outline: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.22), CGPoint(x: 0.85, y: 0.8), CGPoint(x: 0.15, y: 0.78)]))
        var game = GameRecord()
        game.id = gameID; game.white = "You"; game.black = "Stockfish 1800"; game.moves = ["e2e4", "e7e5", "g1f3", "b8c6"]
        var other = GameRecord()
        other.white = "Club player"; other.black = "You"; other.mySide = "b"; other.result = "0-1"; other.event = "Club"; other.finished = true
        other.moves = ["d2d4", "d7d5", "c2c4", "e7e6", "b1c3", "g8f6"]
        var g = LinkMessage(.games); g.games = [game, other]; send(LinkFrame.message(g))
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: trainDir.path)) ?? []).map { name -> String in
            let date = (try? FileManager.default.attributesOfItem(atPath: trainDir.appendingPathComponent(name).path))?[.modificationDate] as? Date
            return gameID.uuidString + "/" + name + "|" + String(Int(date?.timeIntervalSince1970 ?? 0))
        }
        var t = LinkMessage(.trainList); t.files = files; send(LinkFrame.message(t))
    }
    LinkReader.start(c, frame: { kind, payload in
        guard kind == .message, let message = try? JSONDecoder().decode(LinkMessage.self, from: payload) else { return }
        print("mac says", message.kind, message.name ?? "", message.files ?? [])
        if message.kind == .trainWant {
            for path in message.files ?? [] {
                let url = trainDir.deletingLastPathComponent().appendingPathComponent(path)
                guard let data = try? Data(contentsOf: url) else { continue }
                let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                send(LinkFrame.file(LinkFileHeader(path: path, modified: date?.timeIntervalSince1970 ?? 0), data: data))
            }
        }
    }, closed: { print("closed") })
    c.start(queue: .main)
}
browser.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { print("done"); exit(0) }
dispatchMain()
