import Foundation
import Network

/// The ChessLens iPhone ⇄ Mac link. Shared word for word by the iPhone app and the Mac app (mac/ links to this file).
///
/// The Mac advertises `_chesslens._tcp` on the local network; the iPhone finds it with Bonjour and connects (plain TCP,
/// home network only, nothing leaves it). The iPhone does all the seeing; the Mac shows it big, keeps every game as PGN
/// and collects the training photos for tools/improve.sh.
///
/// Wire format, one frame after another: [kind UInt8][length UInt32 big-endian][payload]
///  - message: JSON `LinkMessage`
///  - camera:  8 × Float32 board corners (x, y normalised, NaN = none) followed by a JPEG
///  - file:    [header length UInt16][JSON `LinkFileHeader`][file bytes]   (training photos and labels)
enum Link {
    static let service = "_chesslens._tcp"
    static let version = 1
    static let maxFrame = 64 * 1024 * 1024

    enum Kind: UInt8 { case message = 1, camera = 2, file = 3 }

    /// Mac → iPhone remote buttons.
    enum Command: String, Codable { case record, undo, repeatMove, pocket, newGameFromBoard }
}

/// What the iPhone is doing right now (sent whenever it changes).
struct LiveState: Codable, Equatable, Sendable {
    var source = "glasses"            // "glasses" or "phone"
    var cameraOn = false
    var recording = false
    var status = ""
    var boardFEN: String?             // piece placement only
    var sideToMove = "w"
    var mySide = "w"
    var moves: [String] = []          // the followed game in short notation (SAN)
    var lastMove: String?             // UCI, for the highlight
    var gameID: UUID?
    var engine = false
    var engineElo = 0
    var engineMove: String?           // Stockfish's move, to be played on the real board
    var hint: String?
    var battery: Int?                 // iPhone battery %, nil if unknown
}

struct LinkMessage: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case hello        // iPhone → Mac: name, device, version
        case welcome      // Mac → iPhone: name, version
        case state        // iPhone → Mac: state
        case games        // iPhone → Mac: games (new or changed), all of them right after connecting
        case deleted      // iPhone → Mac: id of a game deleted on the phone
        case trainList    // iPhone → Mac: files ("<game id>/<name>|<mtime>") of training folders that changed
        case trainWant    // Mac → iPhone: files it is missing ("<game id>/<name>")
        case command      // Mac → iPhone: command
    }
    var kind: Kind
    var name: String?
    var device: String?
    var version: Int?
    var state: LiveState?
    var games: [GameRecord]?
    var id: UUID?
    var files: [String]?
    var command: Link.Command?

    init(_ kind: Kind) { self.kind = kind }
}

struct LinkFileHeader: Codable, Sendable {
    var path: String                  // "<game id>/<file name>"
    var modified: Double              // seconds since 1970
}

enum LinkFrame {
    static func encode(_ kind: Link.Kind, _ payload: Data) -> Data {
        var data = Data([kind.rawValue])
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    static func message(_ message: LinkMessage) -> Data? {
        guard let json = try? JSONEncoder().encode(message) else { return nil }
        return encode(.message, json)
    }

    static func camera(jpeg: Data, outline: [CGPoint]) -> Data {
        var payload = Data(capacity: 32 + jpeg.count)
        for k in 0..<4 {
            let p = k < outline.count && outline.count == 4 ? outline[k] : CGPoint(x: CGFloat.nan, y: .nan)
            for v in [Float(p.x), Float(p.y)] {
                var bits = v.bitPattern.bigEndian
                withUnsafeBytes(of: &bits) { payload.append(contentsOf: $0) }
            }
        }
        payload.append(jpeg)
        return encode(.camera, payload)
    }

    static func parseCamera(_ payload: Data) -> (outline: [CGPoint], jpeg: Data)? {
        guard payload.count > 32 else { return nil }
        let bytes = [UInt8](payload.prefix(32))
        var values: [Float] = []
        for k in 0..<8 {
            let bits = bytes[k * 4 ..< k * 4 + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            values.append(Float(bitPattern: bits))
        }
        let outline = values.contains { $0.isNaN } ? [] : (0..<4).map { CGPoint(x: CGFloat(values[$0 * 2]), y: CGFloat(values[$0 * 2 + 1])) }
        return (outline, payload.dropFirst(32))
    }

    static func file(_ header: LinkFileHeader, data: Data) -> Data? {
        guard let json = try? JSONEncoder().encode(header), json.count < 65_000 else { return nil }
        var payload = Data()
        var length = UInt16(json.count).bigEndian
        withUnsafeBytes(of: &length) { payload.append(contentsOf: $0) }
        payload.append(json)
        payload.append(data)
        return encode(.file, payload)
    }

    static func parseFile(_ payload: Data) -> (LinkFileHeader, Data)? {
        guard payload.count >= 2 else { return nil }
        let bytes = [UInt8](payload.prefix(2))
        let length = Int(bytes[0]) << 8 | Int(bytes[1])
        guard payload.count >= 2 + length,
              let header = try? JSONDecoder().decode(LinkFileHeader.self, from: payload.dropFirst(2).prefix(length)),
              safePath(header.path) != nil else { return nil }
        return (header, payload.dropFirst(2 + length))
    }

    /// "<UUID>/<name>" with a plain file name, or nil. Nothing from the network may point anywhere else.
    static func safePath(_ path: String) -> (folder: String, name: String)? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, UUID(uuidString: parts[0]) != nil else { return nil }
        let name = parts[1]
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !name.isEmpty, !name.hasPrefix("."), name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return (parts[0], name)
    }
}

/// Reads frames from a connection, one after another, until it closes.
enum LinkReader {
    static func start(_ connection: NWConnection, frame: @escaping @Sendable (Link.Kind, Data) -> Void, closed: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { header, _, done, error in
            guard let header, header.count == 5, error == nil else { closed(); return }
            let bytes = [UInt8](header)
            let length = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])
            guard length <= Link.maxFrame else { connection.cancel(); closed(); return }
            let kind = Link.Kind(rawValue: bytes[0])
            let next = {
                if done { closed() } else { start(connection, frame: frame, closed: closed) }
            }
            if length == 0 { if let kind { frame(kind, Data()) }; next(); return }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, done2, error in
                guard let body, body.count == length, error == nil else { closed(); return }
                if let kind { frame(kind, body) }
                if done2 { closed() } else { start(connection, frame: frame, closed: closed) }
            }
        }
    }
}
