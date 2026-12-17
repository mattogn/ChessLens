import Foundation
import ChessKitEngine

extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

struct EngineResult: Sendable {
    let move: String?
    let centipawns: Double?
    let mate: Int?
}

/// Stockfish 17 running inside the app (ChessKitEngine). NNUE files are bundled.
final class StockfishService: @unchecked Sendable {
    static let shared = StockfishService()

    private let engine = Engine(type: .stockfish)
    private let lock = NSLock()
    private var started = false
    private var listener: Task<Void, Never>?
    private var pending: CheckedContinuation<EngineResult, Error>?
    private var pendingToken = UUID()
    private var lastInfo: EngineResponse.Info?

    func prepare() async throws {
        let shouldStart = lock.withLock { () -> Bool in
            if started { return false }
            started = true
            return true
        }
        if shouldStart {
            await engine.start(coreCount: 4)
            if let stream = await engine.responseStream {
                listener = Task.detached { [weak self] in
                    for await response in stream { self?.handle(response) }
                }
            }
        }
        for _ in 0..<200 {
            if await engine.isRunning { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw LensError.message("Stockfish did not start on this iPhone.")
    }

    private func handle(_ response: EngineResponse) {
        switch response {
        case let .info(info):
            if info.score != nil, info.pv != nil { lock.withLock { lastInfo = info } }
        case let .bestmove(move, _):
            let (continuation, info) = lock.withLock { () -> (CheckedContinuation<EngineResult, Error>?, EngineResponse.Info?) in
                let c = pending
                pending = nil
                return (c, lastInfo)
            }
            let played = move == "(none)" || move == "0000" ? nil : move
            continuation?.resume(returning: EngineResult(move: played, centipawns: info?.score?.cp, mate: info?.score?.mate))
        default:
            break
        }
    }

    func bestMove(fen: String, millis: Int) async throws -> EngineResult {
        try await prepare()
        let token = UUID()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<EngineResult, Error>) in
            let previous = lock.withLock { () -> CheckedContinuation<EngineResult, Error>? in
                let p = pending
                pending = continuation
                pendingToken = token
                lastInfo = nil
                return p
            }
            previous?.resume(throwing: LensError.message("A newer position replaced this analysis."))
            let engine = self.engine
            Task {
                await engine.send(command: .position(.fen(fen)))
                await engine.send(command: .go(movetime: millis))
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(millis + 10_000) * 1_000_000)
                guard let self else { return }
                let stale = self.lock.withLock { () -> CheckedContinuation<EngineResult, Error>? in
                    guard self.pendingToken == token, let p = self.pending else { return nil }
                    self.pending = nil
                    return p
                }
                stale?.resume(throwing: LensError.message("Stockfish did not answer in time. Try again."))
            }
        }
    }

    /// A move at a chosen playing strength (Play vs Stockfish). 1320+ uses Stockfish's own Elo limiter;
    /// below that, Skill Level 0–5 with a very short think. Full strength is restored afterwards for analysis.
    func play(fen: String, elo: Int) async throws -> EngineResult {
        try await prepare()
        if elo >= 1320 {
            await engine.send(command: .setoption(id: "UCI_LimitStrength", value: "true"))
            await engine.send(command: .setoption(id: "UCI_Elo", value: String(min(3190, elo))))
        } else {
            await engine.send(command: .setoption(id: "Skill Level", value: String(max(0, min(5, (elo - 800) / 100)))))
        }
        let result = await Result(catching: { try await bestMove(fen: fen, millis: elo < 1320 ? 150 : 500) })
        // Back to full strength before anything else (hints, review) asks the engine.
        await engine.send(command: .setoption(id: "UCI_LimitStrength", value: "false"))
        await engine.send(command: .setoption(id: "Skill Level", value: "20"))
        return try result.get()
    }
}
