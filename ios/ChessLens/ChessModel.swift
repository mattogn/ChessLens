import Foundation
import UIKit
import AVFoundation
import Combine

struct MoveSuggestion: Sendable {
    let uci: String?
    let speech: String
    let evaluation: String
    let fen: String
    var centipawns: Double? = nil   // for the side to move
    var mate: Int? = nil
    var short: String? = nil        // e.g. "Nf3"
}

struct ImageBox: @unchecked Sendable { let image: UIImage }

/// What the camera view draws over the live glasses picture: board outline and piece positions.
@MainActor
final class LiveOverlay: ObservableObject {
    @Published private(set) var outline: [CGPoint] = []
    @Published private(set) var centers: [CGPoint] = []
    @Published private(set) var squares: [Character?] = []

    func update(outline: [CGPoint], centers: [CGPoint], squares: [Character?]) {
        if outline != self.outline { self.outline = outline }
        if centers != self.centers { self.centers = centers }
        if squares != self.squares { self.squares = squares }
    }
}

/// While Live follows a real game: every frame and what the tracker made of it (Documents/live), newest 400 files.
enum LiveLog {
    static func save(_ box: ImageBox, line: String) {
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let folder = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("live")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let name = formatter.string(from: Date())
            if let jpeg = box.image.jpegData(compressionQuality: 0.8) { try? jpeg.write(to: folder.appendingPathComponent(name + ".jpg")) }
            try? line.write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil), files.count > 400 {
                for old in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(files.count - 400) {
                    try? fm.removeItem(at: old)
                }
            }
        }
    }
}

/// Keeps every scanned photo (Files app → ChessLens → scans) so real-board recognition can be checked and retrained.
enum ScanArchive {
    static func save(_ box: ImageBox, kind: String, placement: String, side: String) {
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let folder = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("scans")
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let name = formatter.string(from: Date()) + "-" + kind
            guard let jpeg = box.image.jpegData(compressionQuality: 0.92) else { return }
            try? jpeg.write(to: folder.appendingPathComponent(name + ".jpg"))
            let info: [String: String] = ["kind": kind, "detected": placement, "mySide": side]
            if let json = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
                try? json.write(to: folder.appendingPathComponent(name + ".json"))
            }
            // Keep the newest 300 files.
            if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil), files.count > 300 {
                for old in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(files.count - 300) {
                    try? fm.removeItem(at: old)
                }
            }
        }
    }
}

extension BoardPosition {
    init(squares: [Character?]) { self.squares = squares }
}

/// Loads each vision model once and runs it off the main thread.
final class Recognizers: @unchecked Sendable {
    static let shared = Recognizers()
    private let lock = NSLock()
    private var physical: PhysicalRecognizer?
    private var screen: ScreenRecognizer?
    private var queries: ChessQueriesRecognizer?

    func physicalModel() throws -> PhysicalRecognizer {
        try lock.withLock {
            if let physical { return physical }
            let model = try PhysicalRecognizer()
            physical = model
            return model
        }
    }

    private let queriesLock = NSLock()

    func chessQueriesModel() throws -> ChessQueriesRecognizer {
        try queriesLock.withLock {
            if let queries { return queries }
            let model = try ChessQueriesRecognizer()
            queries = model
            return model
        }
    }

    func screenModel() throws -> ScreenRecognizer {
        try lock.withLock {
            if let screen { return screen }
            let model = try ScreenRecognizer()
            screen = model
            return model
        }
    }

    /// A board outline must lie in the photo, be convex and cover a reasonable part of it.
    static func plausible(_ outline: [CGPoint]) -> Bool {
        guard outline.count == 4, outline.allSatisfy({ (-0.03...1.03).contains($0.x) && (-0.03...1.03).contains($0.y) }) else { return false }
        var sign: CGFloat = 0, area: CGFloat = 0
        for i in 0..<4 {
            let a = outline[i], b = outline[(i + 1) % 4], c = outline[(i + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if sign == 0 { sign = cross } else if sign * cross <= 0 { return false }
            area += a.x * b.y - b.x * a.y
        }
        return abs(area) / 2 > 0.08
    }

    /// ChessQueries on the whole photo, averaged with a second pass zoomed onto the board when its outline is known:
    /// on glasses photos the board is small and far away, and the zoomed view reads the pieces much better.
    static func zoomedProbabilities(_ pixels: RGBAImage, outline: [CGPoint]) throws -> [[Float]] {
        let model = try Recognizers.shared.chessQueriesModel()
        let full = try model.probabilities(pixels)
        // Measured on real glasses photos: the zoomed pass doubled the time (3 s → 6 s) without reading better.
        guard ProcessInfo.processInfo.arguments.contains("-zoom"),
              let crop = ChessQueriesRecognizer.boardCrop(outline, aspect: Double(pixels.width) / Double(pixels.height)) else { return full }
        let zoomed = try model.probabilities(pixels, crop: crop)
        return (0..<64).map { s in (0..<13).map { (full[s][$0] + zoomed[s][$0]) / 2 } }
    }

    /// Reads a board. `whiteNear` nil = work out which colour is on the near/bottom side from the pieces;
    /// `fallback` is used when the position is too ambiguous to tell.
    func read(_ image: UIImage, physical isPhysical: Bool, whiteNear fixed: Bool?, fallback: Bool)
        throws -> (reading: BoardReading, whiteNear: Bool, confident: Bool) {
        guard let pixels = RGBAImage(image: image, maxSide: 1440) else {
            throw LensError.message("This image could not be read.")
        }
        if isPhysical && !ChessQueriesRecognizer.isBundled {
            // Open-source build: ChessCam reads the pieces as well. Which colour is near: from the pieces, then from height.
            var whiteNear = fixed ?? fallback, confident = fixed != nil
            if fixed == nil {
                if let asWhite = try? physicalModel().read(pixels, whiteNear: true) {
                    let score = PieceClasses.whiteNearScore(asWhite.squares)
                    if abs(score) >= 2 { whiteNear = score > 0; confident = true }
                }
                if !confident, let height = try? physicalModel().whiteNearByHeight(pixels), abs(height) > 0.04 {
                    whiteNear = height > 0; confident = true
                }
            }
            let reading = try physicalModel().read(pixels, whiteNear: whiteNear)
            return (reading, whiteNear, confident)
        }
        if isPhysical {
            // ChessQueries reads the pieces (absolute position); ChessCam finds the board outline and
            // tells which side of the board is nearest the camera, i.e. which colour you play.
            // ChessCam's grid fit sometimes lands off the board; drop outlines that are not a sensible quadrilateral.
            let camera = (try? physicalModel().read(pixels, whiteNear: true)).flatMap { Self.plausible($0.outline) ? $0 : nil }
            let probs = try Self.zoomedProbabilities(pixels, outline: camera?.outline ?? [])
            let decided = ChessQueriesRecognizer.decide(probs)
            var whiteNear = fallback, confident = false
            if let fixed {
                whiteNear = fixed; confident = true
            } else if let camera {
                let seen = Set(camera.squares.indices.filter { camera.squares[$0] != nil })
                let actual = Set(decided.squares.indices.filter { decided.squares[$0] != nil })
                let same = seen.intersection(actual).count
                let turned = seen.intersection(Set(actual.map { 63 - $0 })).count
                let score = PieceClasses.whiteNearScore(camera.squares)
                if max(same, turned) >= 3 && abs(same - turned) >= 2 {
                    whiteNear = same > turned; confident = true
                } else if abs(score) >= 2 {
                    whiteNear = score > 0; confident = true
                }
            }
            if fixed == nil, !confident, let height = try? physicalModel().whiteNearByHeight(pixels), abs(height) > 0.04 {
                whiteNear = height > 0; confident = true
            }
            // ChessCam's square centres assume White is near; turn them to match the real position.
            let centers = camera.map { whiteNear ? $0.centers : Array($0.centers.reversed()) } ?? []
            let reading = BoardReading(scores: probs, squares: decided.squares, uncertain: decided.uncertain,
                                       outline: camera?.outline ?? [], centers: centers,
                                       confidence: probs.map { $0.max() ?? 0 })
            return (reading, whiteNear, confident)
        }
        let asWhite = try screenModel().read(pixels, whiteBottom: true)
        if let fixed { return (fixed ? asWhite : asWhite.rotated180(), fixed, true) }
        let score = PieceClasses.whiteNearScore(asWhite.squares)
        let confident = abs(score) >= 2
        let whiteNear = confident ? score > 0 : fallback
        return (whiteNear ? asWhite : asWhite.rotated180(), whiteNear, confident)
    }
}

@MainActor
final class ChessModel: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    let glasses = GlassesController()
    /// iPhone-only mode: the back camera on a stand instead of the glasses.
    let phone = PhoneCameraFeed()
    var usesPhone: Bool { UserDefaults.standard.string(forKey: "ChessLens.cameraSource") == "phone" }
    var cameraReady: Bool { usesPhone ? phone.running : glasses.hasPreview }

    @Published var boardKind: String {
        didSet { UserDefaults.standard.set(boardKind, forKey: "ChessLens.boardKind"); resetLive() }
    }
    /// "auto", "w" or "b": which colour you play (your pieces are nearest to you / at the bottom).
    @Published var colourSetting: String {
        didSet {
            UserDefaults.standard.set(colourSetting, forKey: "ChessLens.colour")
            resetLive()
            applyColourSetting()
        }
    }
    /// The colour actually in use (detected when colourSetting is auto).
    @Published private(set) var mySide = "w"
    @Published var autoSpeak: Bool {
        didSet { UserDefaults.standard.set(autoSpeak, forKey: "ChessLens.autoSpeak") }
    }
    /// Speak through the iPhone speaker when no glasses or headphones are the audio output (on by default).
    @Published var allowPhoneSpeaker: Bool = UserDefaults.standard.object(forKey: "ChessLens.phoneSpeaker") as? Bool ?? true {
        didSet { UserDefaults.standard.set(allowPhoneSpeaker, forKey: "ChessLens.phoneSpeaker") }
    }

    @Published private(set) var image: UIImage?
    @Published private(set) var outline: [CGPoint] = []
    @Published private(set) var pieceCenters: [CGPoint] = []
    @Published private(set) var pieceConfidence: [Float] = []
    @Published private(set) var board: BoardPosition?
    @Published private(set) var uncertain: Set<Int> = []
    @Published var sideToMove = "w" { didSet { resultStale() } }
    @Published var whiteKingCastle = false { didSet { resultStale() } }
    @Published var whiteQueenCastle = false { didSet { resultStale() } }
    @Published var blackKingCastle = false { didSet { resultStale() } }
    @Published var blackQueenCastle = false { didSet { resultStale() } }
    @Published private(set) var result: MoveSuggestion?
    @Published private(set) var busy: String?
    @Published var error: String?
    @Published private(set) var live = false
    @Published private(set) var liveStatusText = ""
    /// Set every frame; only publishes (and redraws the UI) when the text actually changes.
    var liveStatus: String {
        get { liveStatusText }
        set { if newValue != liveStatusText { liveStatusText = newValue } }
    }
    /// Per-frame board overlay for the camera view (kept apart so the rest of the app does not redraw).
    let overlay = LiveOverlay()
    @Published private(set) var audioOutput = "Nothing spoken yet"
    @Published private(set) var speaking = false
    /// Training mode: live best-move hints and spoken evaluations. Off by default; recording works without it.
    @Published var trainingMode: Bool {
        didSet {
            if trainingMode && !FairPlay.accepted { trainingMode = false; return }
            UserDefaults.standard.set(trainingMode, forKey: "ChessLens.training")
            if trainingMode && playEngine { playEngine = false }
        }
    }
    /// While recording, say every move out loud (both sides).
    @Published var announceMoves: Bool { didSet { UserDefaults.standard.set(announceMoves, forKey: "ChessLens.announce") } }
    // Play vs Stockfish: you play on the real board, Stockfish's moves are spoken and you make them for it.
    @Published var playEngine: Bool = UserDefaults.standard.bool(forKey: "ChessLens.playEngine") {
        didSet {
            UserDefaults.standard.set(playEngine, forKey: "ChessLens.playEngine")
            if playEngine { trainingMode = false; if boardKind != "physical" { boardKind = "physical" } }
        }
    }
    @Published var engineElo: Int = UserDefaults.standard.object(forKey: "ChessLens.engineElo") as? Int ?? 1500 {
        didSet { UserDefaults.standard.set(engineElo, forKey: "ChessLens.engineElo") }
    }
    @Published var engineOpening: String = UserDefaults.standard.string(forKey: "ChessLens.engineOpening") ?? "any" {
        didSet { UserDefaults.standard.set(engineOpening, forKey: "ChessLens.engineOpening") }
    }
    @Published var engineHints: Bool = UserDefaults.standard.object(forKey: "ChessLens.engineHints") as? Bool ?? true {
        didSet { UserDefaults.standard.set(engineHints, forKey: "ChessLens.engineHints") }
    }
    /// Stockfish's move that still has to be made on the board (UCI and SAN).
    @Published private(set) var engineMove: String?
    @Published private(set) var engineMoveSAN: String?
    @Published private(set) var hintSAN: String?

    /// The game being recorded right now (in GameLibrary).
    @Published private(set) var recordingID: UUID?
    /// A paused game to carry on (Games → Continue game): set up its last position, then Record continues the same game.
    @Published private(set) var resuming: GameRecord?

    private let synthesizer = AVSpeechSynthesizer()
    private var ownsAudioSession = false
    private var analysisRevision = UUID()

    // Live mode
    private var liveBusy = false
    private var lastLiveFrame = Date.distantPast
    private var candidate: String?
    private var candidateCount = 0
    private var tracker: GameTracker?
    @Published private(set) var liveMoves: [String] = []
    private var lostAnnounced = false
    /// A new position is on the board: keep one board photo of it (if the user opted in).
    private var contributionDue = false
    /// Settled frames in a row (no move, no hand): such a position is worth keeping for training.
    private var steadyFrames = 0
    private var trainingSaved: (ply: Int, count: Int, last: Date) = (-1, 0, .distantPast)
    /// Lost track: the re-read position and how many times in a row it came back the same.
    private var catchUp: (squares: [Character?], count: Int)?
    /// A finished game with training frames: ask whether it was recorded correctly.
    @Published var trainingQuestion: UUID?
    /// Continue from this board: the position does not follow from the game being recorded.
    @Published var jumpQuestion = false
    /// Stockfish's move for each position of this game, so after a take-back it plays the same move again.
    private var engineMemory: [String: String] = [:]
    /// After a take-back: the position the board has to be set back to. Until then nothing on the board counts as a move.
    @Published private(set) var restoreTarget: ChessGame?
    private var restoreSquares: [Int] = []
    private var restoreFrom: [Character?]?
    private var restoreFrames = 0
    /// A move on Stockfish's side that is not its move: said once; if it stays on the board, it is accepted.
    private var rejected: (squares: [Character?], since: Date, count: Int)?
    /// Where the board was in the last frame (pixels), so the next frame can look there first.
    private var boardHint: CGRect?

    /// While Live runs: the board below (fixed by hand) becomes the position being followed.
    func continueFromBoard(newGame: Bool = false) {
        guard var current = tracker, let board else { return }
        let whiteToMove = sideToMove == "w"
        if let problem = ChessRules.problem(board.squares, whiteToMove: whiteToMove) { error = problem; return }
        let likely = ChessRules.likelyCastling(board.squares)
        var rights = ""
        if whiteKingCastle && likely.whiteKing { rights += "K" }
        if whiteQueenCastle && likely.whiteQueen { rights += "\u{51}" }
        if blackKingCastle && likely.blackKing { rights += "k" }
        if blackQueenCastle && likely.blackQueen { rights += "q" }
        let target = ChessGame(squares: board.squares, whiteToMove: whiteToMove, castling: rights, enPassant: nil)
        // Never start a new game behind your back: if this position can't follow from the game, ask first.
        if !newGame, !followsFromGame(target) { jumpQuestion = true; return }
        current.replace(with: target)
        tracker = current
        recordJump(to: current.game)
        lostAnnounced = false
        uncertain = []
        liveStatus = "Continuing from your board."
        if playEngine {
            engineMove = nil; engineMoveSAN = nil; hintSAN = nil
            let game = current.game
            if game.whiteToMove != (mySide == "w") { Task { await engineTurn(game) } } else { liveStatus = "Your move." }
        } else if trainingMode {
            if whiteToMove == (mySide == "w") { Task { await suggestForTrackedGame(prefix: "") } } else { startBaseline(current.game) }
        }
    }
    private var liveSide: Bool?
    private var liveTask: Task<Void, Never>?
    private var confidentWhite: Bool?

    override init() {
        let defaults = UserDefaults.standard
        boardKind = defaults.string(forKey: "ChessLens.boardKind") == "screen" ? "screen" : "physical"
        let savedColour = defaults.string(forKey: "ChessLens.colour") ?? "auto"
        let colour = ["auto", "w", "b"].contains(savedColour) ? savedColour : "auto"
        colourSetting = colour
        mySide = colour == "b" ? "b" : "w"
        autoSpeak = defaults.object(forKey: "ChessLens.autoSpeak") as? Bool ?? true
        // Training mode needs the current fair-play terms to be accepted.
        trainingMode = defaults.bool(forKey: "ChessLens.training") && FairPlay.accepted
        announceMoves = defaults.object(forKey: "ChessLens.announce") as? Bool ?? true
        super.init()
        synthesizer.delegate = self
        loadTrainingCounts()
        glasses.onCapture = { [weak self] data in self?.acceptImage(data) }
        glasses.onFrame = { [weak self] frame in self?.liveFrame(frame) }
        phone.onFrame = { [weak self] frame in self?.liveFrame(frame) }
        if ProcessInfo.processInfo.arguments.contains("-enginegametest") {
            Task { @MainActor [weak self] in await self?.engineGameTest() }
        }
        if ProcessInfo.processInfo.arguments.contains("-phonetest") {
            // Starts the iPhone camera and writes what came back to Documents/phonetest.txt.
            phone.start()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard let self else { return }
                var text = "running \(self.phone.running) error \(self.phone.error ?? "-")"
                if let frame = self.phone.latest { text += " frame \(Int(frame.size.width))x\(Int(frame.size.height))" }
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("phonetest.txt")
                try? text.write(to: url, atomically: true, encoding: .utf8)
                self.phone.stop()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-demophoto"),
           let url = Bundle.main.url(forResource: "otb-5piece", withExtension: "jpg"),
           let photo = UIImage(contentsOfFile: url.path) {
            boardKind = "physical"
            allowPhoneSpeaker = true
            accept(photo)
        }
        if ProcessInfo.processInfo.arguments.contains("-demoboard") {
            importFEN("r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQ1RK1 b kq - 0 1")
            allowPhoneSpeaker = true
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await self.analyze() }
        }
        // Recognition models and Stockfish load on first use, so browsing games
        // or practising without a camera does not retain the vision models.
    }

    // MARK: Scanning

    func acceptImage(_ data: Data) {
        guard let original = UIImage(data: data) else {
            error = "This image could not be opened."
            return
        }
        accept(original)
    }

    func accept(_ original: UIImage) {
        let longest = max(original.size.width, original.size.height)
        guard longest > 0 else { return }
        let scale = min(1, 1600 / longest)
        let size = CGSize(width: original.size.width * scale, height: original.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            original.draw(in: CGRect(origin: .zero, size: size))
        }
        image = upright
        outline = []
        Task { await scan(upright) }
    }

    func scan(_ picture: UIImage) async {
        guard busy == nil else { return }
        if live { stopLive() }
        busy = "Reading the board…"
        error = nil
        result = nil
        let physical = boardKind == "physical"
        let fixed = fixedSide, fallback = confidentWhite ?? true
        let box = ImageBox(image: picture)
        do {
            let found = try await Task.detached(priority: .userInitiated) {
                try Recognizers.shared.read(box.image, physical: physical, whiteNear: fixed, fallback: fallback)
            }.value
            busy = nil
            adoptSide(found.whiteNear, confident: found.confident)
            let reading = found.reading
            outline = reading.outline
            pieceCenters = reading.centers
            pieceConfidence = reading.confidence
            show(reading.squares, uncertain: reading.uncertain)
            ScanArchive.save(box, kind: boardKind, placement: BoardPosition(squares: reading.squares).boardFEN, side: mySide)
            if autoSpeak && trainingMode { await analyze() }
        } catch {
            busy = nil
            self.error = error.localizedDescription
        }
    }

    private func show(_ squares: [Character?], uncertain unsure: Set<Int>) {
        board = BoardPosition(squares: squares)
        uncertain = unsure
        sideToMove = mySide
        let castling = ChessRules.likelyCastling(squares)
        whiteKingCastle = castling.whiteKing
        whiteQueenCastle = castling.whiteQueen
        blackKingCastle = castling.blackKing
        blackQueenCastle = castling.blackQueen
        result = nil
    }

    private var fixedSide: Bool? { colourSetting == "auto" ? nil : colourSetting == "w" }

    private func adoptSide(_ whiteNear: Bool, confident: Bool) {
        mySide = whiteNear ? "w" : "b"
        if confident && colourSetting == "auto" { confidentWhite = whiteNear }
    }

    /// A manual colour choice flips an already-detected board if it disagrees.
    private func applyColourSetting() {
        guard colourSetting != "auto", colourSetting != mySide else { return }
        mySide = colourSetting
        guard let current = board else { return }
        let flipped = BoardReading(scores: [], squares: current.squares, uncertain: uncertain, outline: outline,
                                   centers: pieceCenters, confidence: pieceConfidence).rotated180()
        pieceCenters = flipped.centers
        pieceConfidence = flipped.confidence
        show(flipped.squares, uncertain: flipped.uncertain)
    }

    /// The suggested move as an arrow (from, to) in BoardPosition indices.
    var moveArrow: (from: Int, to: Int)? {
        guard let uci = result?.uci else { return nil }
        let c = Array(uci)
        guard c.count >= 4, let ff = ChessRules.fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = ChessRules.fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue,
              (1...8).contains(fr), (1...8).contains(tr) else { return nil }
        return (ChessRules.index(ff, fr - 1), ChessRules.index(tf, tr - 1))
    }

    /// From/to squares of the suggested move (BoardPosition indices) for highlighting.
    var moveSquares: Set<Int> {
        guard let uci = result?.uci else { return [] }
        let c = Array(uci)
        guard c.count >= 4, let ff = ChessRules.fileLetters.firstIndex(of: c[0]), let fr = c[1].wholeNumberValue,
              let tf = ChessRules.fileLetters.firstIndex(of: c[2]), let tr = c[3].wholeNumberValue,
              (1...8).contains(fr), (1...8).contains(tr) else { return [] }
        return [ChessRules.index(ff, fr - 1), ChessRules.index(tf, tr - 1)]
    }

    // MARK: Editing

    func setPiece(_ piece: Character?, at index: Int) {
        guard var next = board, next.squares.indices.contains(index) else { return }
        next.squares[index] = piece
        board = next
        uncertain.remove(index)
        resultStale()
    }

    /// Rotates the detected position 90° clockwise (use when the board was seen from the side).
    func rotateBoard() {
        guard let current = board else { return }
        pieceCenters = []
        var rotated = [Character?](repeating: nil, count: 64)
        var unsure = Set<Int>()
        for index in 0..<64 {
            let row = index / 8, column = index % 8
            let target = column * 8 + (7 - row)
            rotated[target] = current.squares[index]
            if uncertain.contains(index) { unsure.insert(target) }
        }
        show(rotated, uncertain: unsure)
    }

    func importFEN(_ text: String) {
        let fields = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let placement = fields.first else { return }
        do {
            let parsed = try BoardPosition(boardFEN: placement)
            image = nil
            outline = []
            show(parsed.squares, uncertain: [])
            if fields.count > 1, ["w", "b"].contains(fields[1]) { sideToMove = fields[1] }
            if fields.count > 2 {
                let rights = fields[2]
                whiteKingCastle = rights.contains("K")
                whiteQueenCastle = rights.contains("\u{51}")
                blackKingCastle = rights.contains("k")
                blackQueenCastle = rights.contains("q")
            }
        } catch { self.error = error.localizedDescription }
    }

    var fen: String? {
        guard let board else { return nil }
        let likely = ChessRules.likelyCastling(board.squares)
        var castling = ""
        if whiteKingCastle && likely.whiteKing { castling += "K" }
        if whiteQueenCastle && likely.whiteQueen { castling += "\u{51}" }
        if blackKingCastle && likely.blackKing { castling += "k" }
        if blackQueenCastle && likely.blackQueen { castling += "q" }
        if castling.isEmpty { castling = "-" }
        return board.boardFEN + " " + sideToMove + " " + castling + " - 0 1"
    }

    private func resultStale() {
        analysisRevision = UUID()
        result = nil
        stopSpeech()
    }

    // MARK: Engine

    /// Engine answer computed ahead of time for a move that is still being confirmed (Live).
    private var speculation: (fen: String, task: Task<EngineResult?, Never>)?

    /// Starts thinking about the position a pending move leads to, before the move is even confirmed.
    private func speculate(on fen: String) {
        guard speculation?.fen != fen else { return }
        let task = Task<EngineResult?, Never> { try? await StockfishService.shared.bestMove(fen: fen, millis: 700) }
        speculation = (fen, task)
    }

    func analyze(fenOverride: String? = nil, prefix: String = "", millis: Int = 1200,
                 decorate: (@MainActor (EngineResult) -> String)? = nil) async {
        guard let board, busy == nil else { return }
        let whiteToMove = sideToMove == "w"
        if let problem = ChessRules.problem(board.squares, whiteToMove: whiteToMove) {
            error = problem
            return
        }
        guard let fen = fenOverride ?? fen else { return }
        busy = "Thinking…"
        let revision = UUID()
        analysisRevision = revision
        do {
            let answer: EngineResult
            if let speculation, speculation.fen == fen, let ready = await speculation.task.value {
                answer = ready
            } else {
                answer = try await StockfishService.shared.bestMove(fen: fen, millis: millis)
            }
            speculation = nil
            busy = nil
            guard analysisRevision == revision else { return }
            let suggestion = Self.suggestion(answer, squares: board.squares, fen: fen, whiteToMove: whiteToMove)
            result = suggestion
            speak((decorate?(answer) ?? prefix) + suggestion.speech)
        } catch {
            busy = nil
            self.error = error.localizedDescription
        }
    }

    private static func suggestion(_ answer: EngineResult, squares: [Character?], fen: String, whiteToMove: Bool) -> MoveSuggestion {
        guard let move = answer.move else {
            let checked = ChessRules.king(white: whiteToMove, squares).map {
                ChessRules.attacked($0.0, $0.1, byWhite: !whiteToMove, squares)
            } ?? false
            return MoveSuggestion(uci: nil, speech: checked ? "Checkmate. There are no legal moves." : "Stalemate. There are no legal moves.",
                                  evaluation: "Game over", fen: fen)
        }
        let evaluation: String
        if let mate = answer.mate {
            evaluation = (mate > 0 ? "You mate in " : "You get mated in ") + String(abs(mate))
        } else if let cp = answer.centipawns {
            let white = whiteToMove ? cp : -cp
            evaluation = "Evaluation " + String(format: "%+.1f", white / 100) + " (White's view)"
        } else {
            evaluation = ""
        }
        return MoveSuggestion(uci: move, speech: ChessRules.describe(move, on: squares, mateIn: answer.mate),
                              evaluation: evaluation, fen: fen, centipawns: answer.centipawns, mate: answer.mate,
                              short: ChessRules.short(move, on: squares))
    }

    // MARK: Live mode (follows a whole game)

    func toggleLive() { live ? stopLive() : startLive(fromBoard: false) }

    /// Live from the position shown in the app (after fixing a scan by hand).
    func followFromBoard() {
        guard let board else { return }
        if let problem = ChessRules.problem(board.squares, whiteToMove: sideToMove == "w") { error = problem; return }
        // Play Stockfish from a puzzle or any position: you play the side to move (unless your colour is set).
        if playEngine && colourSetting == "auto" { mySide = sideToMove }
        startLive(fromBoard: true)
    }

    var canUndoLiveMove: Bool { live && !(tracker?.history.isEmpty ?? true) }

    func undoLiveMove() {
        guard var current = tracker else { return }
        current.undo()
        tracker = current
        recordUndo()
        showGame(current.game)
        liveStatus = "Took back the last move. Waiting…"
    }

    /// Games → Continue game: show the game's last position and get Record ready to carry on the same game
    /// (vs Stockfish at the same strength, or plain recording).
    func prepareResume(_ record: GameRecord) {
        if live { stopLive() }
        let kind = record.event == "Online game" ? "screen" : "physical"
        if boardKind != kind { boardKind = kind }
        if let bot = [record.white, record.black].first(where: { $0.hasPrefix("Stockfish") }) {
            playEngine = true
            if let elo = Int(bot.filter(\.isNumber)) { engineElo = elo }
        } else {
            playEngine = false
        }
        if colourSetting != "auto" && colourSetting != record.mySide { colourSetting = "auto" }
        mySide = record.mySide
        result = nil
        let position = ChessGame(fen: record.line.final.fen) ?? record.line.final
        board = BoardPosition(squares: position.squares)
        uncertain = []
        pieceConfidence = []
        sideToMove = position.whiteToMove ? "w" : "b"
        whiteKingCastle = position.castling.contains("K")
        whiteQueenCastle = position.castling.contains("\u{51}")
        blackKingCastle = position.castling.contains("k")
        blackQueenCastle = position.castling.contains("q")
        resuming = record
    }

    func cancelResume() { resuming = nil }

    /// Record → Continue game: follow from the paused game's last position, writing into the same game.
    func continueResumed() {
        guard let record = resuming else { return }
        let position = ChessGame(fen: record.line.final.fen) ?? record.line.final
        mySide = record.mySide
        startLive(fromBoard: true, position: position)
    }

    private func startLive(fromBoard: Bool, position: ChessGame? = nil) {
        guard cameraReady else {
            error = usesPhone ? "Start the iPhone camera first, then tap Record." : "Start the glasses camera first, then tap Record."
            return
        }
        resetLive()
        result = nil
        if let position {
            tracker = GameTracker(game: position, confirmations: confirmations)
            liveSide = mySide == "w"
        } else if fromBoard, let board {
            let likely = ChessRules.likelyCastling(board.squares)
            var rights = ""
            if whiteKingCastle && likely.whiteKing { rights += "K" }
            if whiteQueenCastle && likely.whiteQueen { rights += "\u{51}" }
            if blackKingCastle && likely.blackKing { rights += "k" }
            if blackQueenCastle && likely.blackQueen { rights += "q" }
            let game = ChessGame(squares: board.squares, whiteToMove: sideToMove == "w", castling: rights, enPassant: nil)
            tracker = GameTracker(game: game, confirmations: confirmations)
            liveSide = mySide == "w"
        }
        live = true
        liveStatus = tracker == nil ? "Looking for the board…" : "Following from this board…"
        if let game = tracker?.game { Task { await self.startedGame(game, newGame: false) } }
    }

    private var confirmations: Int { boardKind == "physical" ? 2 : 3 }

    /// Scan with the iPhone camera (phone mode): reads the latest frame.
    func scanPhoneFrame() {
        guard let frame = phone.latest else { error = "Start the iPhone camera first."; return }
        accept(frame)
    }

    private func physicalLiveLoop() async {
        while live && !Task.isCancelled {
            guard busy == nil, !liveBusy, let data = await glasses.takePhoto(), let photo = UIImage(data: data) else {
                try? await Task.sleep(nanoseconds: 700_000_000)
                continue
            }
            guard live else { return }
            await recogniseLive(photo)
        }
    }

    func stopLive() {
        let finished = recordingID
        liveTask?.cancel()
        liveTask = nil
        live = false
        liveStatus = ""
        resetLive()
        if let finished, GameLibrary.shared.game(finished) != nil, TrainingFrames.count(finished) >= 4, !TrainingFrames.isConfirmed(finished) {
            trainingQuestion = finished
        }
    }

    private func resetLive() {
        finishRecording()
        restoreTarget = nil; restoreFrom = nil; restoreSquares = []; rejected = nil
        steadyFrames = 0; trainingSaved = (-1, 0, .distantPast); catchUp = nil
        candidate = nil
        candidateCount = 0
        liveSide = nil
        tracker = nil
        liveMoves = []
        liveMoveList = []
        engineMove = nil; engineMoveSAN = nil; hintSAN = nil
        overlay.update(outline: [], centers: [], squares: [])
    }

    private func liveFrame(_ frame: UIImage) {
        guard live, !liveBusy, busy == nil, Date().timeIntervalSince(lastLiveFrame) > 0.25 else { return }
        lastLiveFrame = Date()
        Task { await recogniseLive(frame) }
    }

    private func recogniseLive(_ frame: UIImage) async {
        guard !liveBusy else { return }
        liveBusy = true
        defer { liveBusy = false }
        let physical = boardKind == "physical"
        if physical {
            // Real boards: find the board grid in every video frame and see which squares hold a piece.
            // No single frame has to show everything: squares out of view keep what the game already knows.
            let box = ImageBox(image: frame)
            let hint = boardHint
            let result = try? await Task.detached(priority: .userInitiated) { () -> ([GridObservation], CGRect?) in
                guard let pixels = RGBAImage(image: box.image, maxSide: 1440) else { return ([], nil) }
                let found = try Recognizers.shared.physicalModel().observe(pixels, hint: hint)
                return (found.fits, found.region)
            }.value
            boardHint = result?.1
            let observation = result?.0
            guard live else { return }
            guard let observation, !observation.isEmpty else {
                overlay.update(outline: [], centers: [], squares: [])
                liveStatus = "Looking for the board…"
                return
            }
            await followPhysical(observation, frame: box)
            return
        }
        let fixed = fixedSide ?? liveSide, fallback = confidentWhite ?? true
        let box = ImageBox(image: frame)
        do {
            let found = try await Task.detached(priority: .userInitiated) {
                try Recognizers.shared.read(box.image, physical: physical, whiteNear: fixed, fallback: fallback)
            }.value
            guard live else { return }
            if tracker == nil {
                adoptSide(found.whiteNear, confident: found.confident)
                if liveSide == nil, found.confident { liveSide = found.whiteNear }
            }
            overlay.update(outline: found.reading.outline, centers: found.reading.centers, squares: found.reading.squares)
            await follow(found.reading, frame: box)
        } catch {
            if live { liveStatus = "Looking for the board…" }
        }
    }

    private func follow(_ reading: BoardReading, frame: ImageBox) async {
        let probs = reading.scores.first?.count == 13
            ? reading.scores : GameTracker.probabilities(squares: reading.squares, uncertain: reading.uncertain)
        let iAmWhite = mySide == "w"
        guard var current = tracker else {
            // Starting: the initial position is recognised directly, or as a stable, legal reading.
            let start = ChessGame.start
            let startFit = min(GameTracker.mismatches(probs, start.squares), GameTracker.mismatches(Array(probs.reversed()), start.squares))
            if startFit <= 8 {
                tracker = GameTracker(game: start, confirmations: confirmations)
                showGame(start)
                snapshot(frame, outline: overlay.outline, centers: overlay.centers)
                ScanArchive.save(frame, kind: boardKind, placement: BoardPosition(squares: start.squares).boardFEN, side: mySide)
                await startedGame(start, newGame: true)
                return
            }
            let placement = BoardPosition(squares: reading.squares).boardFEN
            board = BoardPosition(squares: reading.squares)
            uncertain = reading.uncertain
            if placement == candidate { candidateCount += 1 } else { candidate = placement; candidateCount = 1 }
            guard candidateCount >= confirmations else { liveStatus = "Checking the position…"; return }
            guard ChessRules.problem(reading.squares, whiteToMove: iAmWhite) == nil else {
                liveStatus = "Board not clear yet. Hold still, or fix it and tap Follow from this board."
                return
            }
            let likely = ChessRules.likelyCastling(reading.squares)
            let rights = (likely.whiteKing ? "K" : "") + (likely.whiteQueen ? "\u{51}" : "") + (likely.blackKing ? "k" : "") + (likely.blackQueen ? "q" : "")
            let game = ChessGame(squares: reading.squares, whiteToMove: iAmWhite, castling: rights, enPassant: nil)
            tracker = GameTracker(game: game, confirmations: confirmations)
            showGame(game)
            ScanArchive.save(frame, kind: boardKind, placement: placement, side: mySide)
            await startedGame(game, newGame: false)
            return
        }
        let before = current.game
        let outcome = current.observe(probs)
        tracker = current
        switch outcome {
        case .unclear(let why):
            liveStatus = why + " (hand in the way?)"
        case .unchanged:
            liveStatus = waitingStatus(current.game)
        case .waiting:
            liveStatus = "Seen a move, confirming…"
            // Get the engine going on the position this move leads to, so the answer is ready when it is confirmed.
            if trainingMode, let moves = current.pendingMoves {
                var next = current.game
                for move in moves { next = next.playing(move) ?? next }
                if next.whiteToMove == iAmWhite, !next.legalMoves().isEmpty { speculate(on: next.fen) }
            }
        case .moved(let moves):
            showGame(current.game)
            snapshot(frame, outline: overlay.outline, centers: overlay.centers)
            ScanArchive.save(frame, kind: boardKind, placement: BoardPosition(squares: current.game.squares).boardFEN, side: mySide)
            await afterMoves(moves, before: before, current: current.game)
        }
    }

    private func followPhysical(_ observation: [GridObservation], frame: ImageBox) async {
        let iAmWhite = mySide == "w"
        guard var current = tracker else {
            // Wait for the starting position; it also tells which side of the board is yours.
            let start = ChessGame.start
            guard let evidence = BoardEvidence.best(observation, matching: start.squares) else { return }
            overlay.update(outline: evidence.outline, centers: [], squares: [])
            let wrong = GameTracker.mismatches(evidence.rows, start.squares)
            guard evidence.visible >= 32, wrong <= 4 else {
                liveStatus = "Show me the starting position (or set up the board and tap Follow from this board)."
                return
            }
            if colourSetting == "auto" {
                // The visible square lowest in the picture is on your side.
                let nearest = (0..<64).filter { !evidence.rows[$0].isEmpty }.max { evidence.centers[$0].y < evidence.centers[$1].y } ?? 63
                let whiteNear = nearest / 8 >= 4
                mySide = whiteNear ? "w" : "b"
                liveSide = whiteNear
            }
            tracker = GameTracker(game: start, confirmations: 2)
            contributionDue = true
            showGame(start)
            snapshot(frame, outline: evidence.outline, centers: evidence.centers)
            ScanArchive.save(frame, kind: boardKind, placement: BoardPosition(squares: start.squares).boardFEN, side: mySide)
            await startedGame(start, newGame: true)
            return
        }
        if let target = restoreTarget {
            let tracked = current, watch = restoreSquares
            let work = await Task.detached(priority: .userInitiated) { () -> (BoardEvidence, Bool?, GameTracker)? in
                guard let evidence = BoardEvidence.best(observation, matching: target.squares) else { return nil }
                var copy = tracked
                return (evidence, copy.settle(evidence.rows, watching: watch), copy)
            }.value
            guard live, restoreTarget != nil, let (evidence, matches, updated) = work else { return }
            tracker = updated
            overlay.update(outline: evidence.outline, centers: evidence.centers, squares: target.squares)
            restoreFrames = matches == true ? restoreFrames + 1 : 0
            if restoreFrames >= 2 { finishRestore() }
            return
        }
        // The grid fit and the move search run off the main thread, so the UI never stutters.
        let tracked = current
        let work = await Task.detached(priority: .userInitiated) { () -> (BoardEvidence, GameTracker.Outcome, GameTracker)? in
            guard let evidence = BoardEvidence.best(observation, matching: tracked.game.squares) else { return nil }
            var copy = tracked
            let outcome = copy.observe(evidence.rows)
            return (evidence, outcome, copy)
        }.value
        guard live, let (evidence, outcome, updated) = work else { return }
        overlay.update(outline: evidence.outline, centers: evidence.centers, squares: tracked.game.squares)
        let before = tracked.game
        current = updated
        tracker = current
        // Lost track (a move was missed): re-read the position from the board and offer it. It is not applied
        // automatically: on real games a confusing view (a piece hidden behind others) produced wrong re-reads.
        // Lost track (a move missed or misread): re-read the board as legal moves from the game. When the same
        // answer comes back three times in a row it is applied by itself and announced, so no phone is needed.
        // The board shows an earlier position of the game again: a misread move had been accepted (the camera now
        // sees the piece where it really is). Go back to it instead of inventing moves.
        if current.lostFrames >= 4, !lostAnnounced {
            var copy = current
            let steps = copy.rolledBack()
            if let steps {
                copy.rewind(steps)
                current = copy
                tracker = current
                LiveLog.save(frame, line: before.fen + " | wentBack(\(steps)) | " + current.debug)
                await wentBack(to: current.game)
                return
            }
            current = copy
            tracker = current
        }
        if current.lostFrames >= 8, current.lostFrames % 2 == 0, !lostAnnounced {
            let (found, updated) = await Task.detached(priority: .userInitiated) { [current] () -> (ChessGame?, GameTracker) in
                var copy = current
                let found = copy.resynced()
                return (found, copy)
            }.value
            current = updated
            tracker = current
            if let found, found.moves.count > before.moves.count, Array(found.moves.prefix(before.moves.count)) == before.moves {
                let agreed = catchUp?.squares == found.squares ? (catchUp?.count ?? 0) + 1 : 1
                catchUp = (found.squares, agreed)
                if agreed >= 2 {
                    catchUp = nil
                    let moves = Array(found.moves.dropFirst(before.moves.count))
                    current.replace(with: found)
                    tracker = current
                    contributionDue = true
                    showGame(found)
                    snapshot(frame, outline: evidence.outline, centers: evidence.centers)
                    LiveLog.save(frame, line: before.fen + " | caughtUp(" + moves.joined(separator: ",") + ") | " + current.debug)
                    await afterMoves(moves, before: before, current: found)
                    return
                }
            } else if found == nil {
                catchUp = nil
            }
        }
        // Still lost (~12 s): say so once and mark the doubtful squares to fix by hand.
        if current.lostFrames >= 24, !lostAnnounced {
            lostAnnounced = true
            board = BoardPosition(squares: current.game.squares)
            uncertain = current.disagreeing
            speak("I lost track of the game. Fix the marked squares on your phone, then tap Continue from this board.")
        } else if current.lostFrames == 0 {
            lostAnnounced = false
        }
        LiveLog.save(frame, line: before.fen + " | " + String(describing: outcome) + " | " + current.debug
                     + " | visible " + String(evidence.visible) + " grids " + String(observation.count))
        if case .unchanged = outcome { steadyFrames += 1 } else { steadyFrames = 0 }
        // Your own games teach your own model: two frames of every settled position (see TrainingFrames).
        if steadyFrames >= 3, current.lostFrames == 0, TrainingFrames.enabled, let id = recordingID, let ply = recording?.moves.count {
            if trainingSaved.ply != ply { trainingSaved = (ply, 0, .distantPast) }
            if trainingSaved.count < 2, Date().timeIntervalSince(trainingSaved.last) > 2.5 {
                trainingSaved = (ply, trainingSaved.count + 1, Date())
                TrainingFrames.save(frame, game: id, ply: ply, fen: current.game.fen)
            }
        }
        switch outcome {
        case .unclear(let why):
            liveStatus = why + " (hand in the way?)"
        case .unchanged:
            liveStatus = waitingStatus(current.game)
            // One labelled board photo per position, taken once the position has settled (no hand, no doubt).
            if contributionDue, current.lostFrames == 0, BoardContribution.enabled {
                contributionDue = false
                let outline = evidence.outline, centers = evidence.centers
                let placement = BoardPosition(squares: current.game.squares).boardFEN, whiteNear = mySide == "w"
                Task.detached(priority: .utility) {
                    BoardContribution.queue(frame.image, outline: outline, centers: centers, placement: placement, whiteNear: whiteNear)
                }
            }
        case .waiting:
            liveStatus = "Seen a move, confirming…"
            // Get the engine going on the position this move leads to, so the answer is ready when it is confirmed.
            if trainingMode, let moves = current.pendingMoves {
                var next = current.game
                for move in moves { next = next.playing(move) ?? next }
                if next.whiteToMove == iAmWhite, !next.legalMoves().isEmpty { speculate(on: next.fen) }
            }
        case .moved(let moves):
            contributionDue = true
            showGame(current.game)
            snapshot(frame, outline: overlay.outline, centers: overlay.centers)
            ScanArchive.save(frame, kind: boardKind, placement: BoardPosition(squares: current.game.squares).boardFEN, side: mySide)
            await afterMoves(moves, before: before, current: current.game)
        }
    }

    /// The followed game's moves in short notation ("e4", "Nf3", …), for display.
    @Published private(set) var liveMoveList: [String] = []

    /// The frame shown on the Board tab: updated when something happens, not on every frame.
    private func snapshot(_ frame: ImageBox, outline: [CGPoint], centers: [CGPoint]) {
        image = frame.image
        self.outline = outline
        pieceCenters = centers
        pieceConfidence = []
    }

    private func showGame(_ game: ChessGame) {
        var position = tracker?.history.first ?? game
        if tracker?.history.isEmpty ?? true { position = game }
        var list: [String] = []
        let start = position.moves.count
        for move in game.moves.dropFirst(start) {
            list.append(ChessRules.short(move, on: position.squares))
            guard let next = position.playing(move) else { break }
            position = next
        }
        liveMoveList = list
        board = BoardPosition(squares: game.squares)
        uncertain = []
        pieceConfidence = []
        liveMoves = game.moves
        sideToMove = game.whiteToMove ? "w" : "b"
        whiteKingCastle = game.castling.contains("K")
        whiteQueenCastle = game.castling.contains("\u{51}")
        blackKingCastle = game.castling.contains("k")
        blackQueenCastle = game.castling.contains("q")
    }

    // MARK: Recording (every followed game is written down as notation, saved in Games)

    private func startedGame(_ game: ChessGame, newGame: Bool) async {
        beginRecording(game)
        let iAmWhite = mySide == "w"
        let intro = newGame ? "New game. " + (iAmWhite ? "You are White. " : "You are Black. ") : ""
        if playEngine {
            engineMove = nil; engineMoveSAN = nil; hintSAN = nil
            if game.whiteToMove != iAmWhite {
                await engineTurn(game, intro: intro)
            } else {
                liveStatus = "Your move. Stockfish \(engineElo) is waiting."
                speak(intro.trimmingCharacters(in: .whitespaces))
            }
            return
        }
        if trainingMode {
            if game.whiteToMove == iAmWhite { await suggestForTrackedGame(prefix: intro) }
            else {
                liveStatus = "Waiting for your opponent…"
                if !intro.isEmpty { speak(intro.trimmingCharacters(in: .whitespaces)) }
                startBaseline(game)
            }
        } else {
            liveStatus = "Recording. " + (game.whiteToMove ? "White to move." : "Black to move.")
            if !intro.isEmpty && announceMoves { speak(intro.trimmingCharacters(in: .whitespaces)) }
        }
    }

    /// After confirmed moves: write them down, then say them (recording) or give your best move (training mode).
    private func afterMoves(_ moves: [String], before: ChessGame, current game: ChessGame) async {
        if playEngine { await afterMovesVsEngine(moves, before: before, current: game); return }
        recordPlayed(moves)
        let iAmWhite = mySide == "w"
        var position = before
        var spoken: [String] = []
        var theirs: String?
        var theirMove: (move: String, from: ChessGame)?
        for move in moves {
            let said = ChessRules.describe(move, on: position.squares, mateIn: nil)
            if position.whiteToMove != iAmWhite { theirs = said; theirMove = (move, position); spoken.append("They played " + said) }
            else { spoken.append(said) }
            position = position.playing(move) ?? position
        }
        let over = game.legalMoves().isEmpty
        if trainingMode && !over {
            if game.whiteToMove == iAmWhite {
                await suggestForTrackedGame(prefix: theirs.map { "They played " + $0 + " " } ?? "", opponent: theirMove)
            } else {
                liveStatus = "Your move is in. Waiting for your opponent…"
                startBaseline(game)
            }
            return
        }
        if over {
            let end = game.inCheck ? "Checkmate." : "Stalemate."
            liveStatus = end + " The game is saved in Games."
            var text = spoken.joined(separator: " ")
            if text.hasSuffix(" Check.") { text = String(text.dropLast(7)) }
            speak(text + " " + end)
            return
        }
        let last = liveMoveList.last.map { "Last move " + $0 + ". " } ?? ""
        liveStatus = last + (game.whiteToMove == iAmWhite ? "Your move." : "Waiting for your opponent…")
        if announceMoves { speak(spoken.joined(separator: " ")) }
    }

    // MARK: Play vs Stockfish

    /// Picks Stockfish's move (book move of the chosen opening while the game is on its line), says it and waits for it.
    private func engineTurn(_ game: ChessGame, intro: String = "") async {
        guard live, !game.legalMoves().isEmpty else { return }
        liveStatus = "Stockfish is thinking…"
        let played = recording?.line.san ?? []
        // The opening book only applies to games from the normal starting position (not puzzles).
        let key = Self.positionKey(game)
        var move = engineMemory[key]
        if move == nil, recording?.isStandardStart ?? false { move = Opening.named(engineOpening).next(after: played, in: game) }
        if move == nil {
            move = (try? await StockfishService.shared.play(fen: game.fen, elo: engineElo))?.move
        }
        // Taken back (or the game moved on) while Stockfish was thinking: this answer is for an old position.
        guard live, restoreTarget == nil, tracker?.game.squares == game.squares, tracker?.game.whiteToMove == game.whiteToMove else { return }
        guard let move, game.playing(move) != nil else { liveStatus = "Stockfish could not move. Tap Stop."; return }
        engineMemory[key] = move
        rejected = nil
        engineMove = move
        engineMoveSAN = game.san(move)
        hintSAN = nil
        liveStatus = "Stockfish plays \(engineMoveSAN ?? move). Make its move on the board."
        speak(intro + ChessRules.describe(move, on: game.squares, mateIn: nil))
    }

    /// Checks that the engine's side played what Stockfish asked for, records the moves and continues.
    private func afterMovesVsEngine(_ moves: [String], before: ChessGame, current _: ChessGame) async {
        let iAmWhite = mySide == "w"
        var position = before
        var accepted: [String] = []
        var kept: String?
        for move in moves {
            if position.whiteToMove != iAmWhite {
                // The same other move stays on the board (about 4 s): you mean it, so it becomes Stockfish's move.
                if let expected = engineMove, move.prefix(4) != expected.prefix(4), let seen = position.playing(move),
                   keepsWrongMove(seen.squares) {
                    engineMemory[Self.positionKey(position)] = move
                    engineMove = move
                    kept = ChessRules.describe(move, on: position.squares, mateIn: nil)
                }
                guard let expected = engineMove, move.prefix(4) == expected.prefix(4) else {
                    // Not the move Stockfish asked for (or Stockfish had not moved yet): keep the moves before it,
                    // go back to that position and say what to play.
                    recordPlayed(accepted)
                    if var current = tracker { current.replace(with: position); tracker = current; showGame(position) }
                    if let expected = engineMove {
                        liveStatus = "That's not Stockfish's move. Put it back and play \(engineMoveSAN ?? expected) (or leave it and I'll take it)."
                        // Said once only; the board is checked silently after that.
                        if rejected?.count == 1 { speak("Not that. " + ChessRules.describe(expected, on: position.squares, mateIn: nil)) }
                    } else {
                        liveStatus = "Wait for Stockfish's move. Put the piece back."
                        await engineTurn(position)
                    }
                    return
                }
                engineMove = nil; engineMoveSAN = nil
                accepted.append(expected)   // Stockfish's own move (keeps its promotion piece)
                position = position.playing(expected) ?? position
                continue
            }
            accepted.append(move)
            position = position.playing(move) ?? position
        }
        recordPlayed(accepted)
        rejected = nil
        if let kept { speak("OK, keeping " + kept) }
        // If the camera saw a different promotion piece than Stockfish chose, follow Stockfish's.
        if accepted != moves, var current = tracker { current.replace(with: position); tracker = current; showGame(position) }
        let game = position
        hintSAN = nil
        if game.legalMoves().isEmpty {
            let end = game.inCheck ? "Checkmate." : "Stalemate."
            liveStatus = end + " The game is saved in Games."
            speak(end)
            return
        }
        if game.whiteToMove != iAmWhite {
            await engineTurn(game)
        } else {
            let book = Opening.named(engineOpening)
            let inBook = book.id != "any" && (recording?.isStandardStart ?? false) && book.stillInBook(recording?.line.san ?? [])
            liveStatus = "Your move." + (inBook ? " Still in the \(book.name)." : "")
        }
    }

    /// Your best move at full strength, shown and spoken (Play vs Stockfish, when hints are on).
    func engineHint() async {
        guard playEngine, engineHints, let game = tracker?.game, game.whiteToMove == (mySide == "w") else { return }
        let book = Opening.named(engineOpening)
        if recording?.isStandardStart ?? false, let move = book.next(after: recording?.line.san ?? [], in: game) {
            hintSAN = game.san(move)
            speak(ChessRules.describe(move, on: game.squares, mateIn: nil))
            return
        }
        guard let answer = try? await StockfishService.shared.bestMove(fen: game.fen, millis: 800), let move = answer.move else { return }
        hintSAN = game.san(move)
        speak(ChessRules.describe(move, on: game.squares, mateIn: answer.mate))
    }

    /// -enginegametest: a scripted game against Stockfish without the camera, checking the notation at every step.
    /// Writes Documents/enginegametest.txt.
    private func engineGameTest() async {
        var log: [String] = []
        func note(_ text: String) {
            let moves = recording?.line.san.joined(separator: " ") ?? "-"
            log.append(text + " | record: " + moves + " | engine: " + (engineMoveSAN ?? "-") + " | tracker: " + (tracker?.game.fen.split(separator: " ").prefix(2).joined(separator: " ") ?? "-"))
        }
        let savedOpening = engineOpening
        playEngine = true; engineOpening = "italian"; mySide = "w"; live = true
        var game = ChessGame.start
        tracker = GameTracker(game: game, confirmations: 2)
        await startedGame(game, newGame: true); note("start")
        func play(_ moves: [String]) async {
            let before = tracker?.game ?? game
            var after = before
            for m in moves { after = after.playing(m) ?? after }
            if var t = tracker { t.replace(with: after); tracker = t }
            await afterMovesVsEngine(moves, before: before, current: after)
            game = tracker?.game ?? after
        }
        await play(["e2e4"]); note("you e4")
        await play(["d7d5"]); note("wrong move for Stockfish")
        if let m = engineMove { await play([m]) }; note("Stockfish's move made")
        await play(["g1f3"]); note("you Nf3")
        if let m = engineMove { await play([m, "f1c4"]) }; note("its move + your Bc4 in one go")
        takeBack(); finishRestore(); note("take back")
        if let pos = tracker?.game { game = pos }
        await play(["f1c4"]); note("you Bc4 again")
        // A different move for Stockfish that stays on the board: said once, then accepted (no repeating).
        await play(["g8f6"]); note("other move for Stockfish (1)")
        for i in 2...4 { try? await Task.sleep(nanoseconds: 1_600_000_000); await play(["g8f6"]); note("same other move (\(i))") }
        // Puzzle start: mate in one for White from a custom position.
        resetLive(); live = true; mySide = "w"
        game = ChessGame(fen: "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1")!
        tracker = GameTracker(game: game, confirmations: 2)
        await startedGame(game, newGame: false); note("puzzle start")
        await play(["d1d8"]); note("you Rd8#")
        log.append("PGN\n" + (recording?.pgn ?? "-"))
        live = false
        resetLive()
        // Remove the test games from the library (only games with exactly these test moves).
        for g in GameLibrary.shared.games where (g.white + g.black).contains("Stockfish")
            && [["e2e4", "e7e5", "g1f3", "b8c6", "f1c4"], ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6"], ["d1d8"]].contains(g.moves) { GameLibrary.shared.delete(g) }
        engineOpening = savedOpening; playEngine = false
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("enginegametest.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// The status line while nothing changes on the board.
    private func waitingStatus(_ game: ChessGame) -> String {
        let mine = game.whiteToMove == (mySide == "w")
        if playEngine {
            if let san = engineMoveSAN { return "Make Stockfish's move: \(san)" }
            return mine ? "Your move." : "Stockfish is thinking…"
        }
        return mine ? "Your move." : "Waiting for your opponent…"
    }

    /// Says Stockfish's move again.
    func repeatEngineMove() {
        guard let move = engineMove, let game = tracker?.game else { return }
        speak(ChessRules.describe(move, on: game.squares, mateIn: nil))
    }

    var canTakeBack: Bool { live && playEngine && (recording?.moves.count ?? 0) > 0 }

    /// Takes back your last move (and Stockfish's reply, if it was made). Set the board back as shown.
    func takeBack() {
        guard playEngine, var record = recording, var current = tracker else { return }
        let iAmWhite = mySide == "w"
        let line = record.line
        var keep = line.uci.count
        if engineMove == nil, keep > 0, line.positions[keep - 1].whiteToMove != iAmWhite { keep -= 1 }   // Stockfish's reply
        if keep > 0, line.positions[keep - 1].whiteToMove == iAmWhite { keep -= 1 }                      // your move
        guard keep < line.uci.count else { return }
        // What is physically on the board: every recorded move (Stockfish's pending move is not made yet).
        if restoreTarget == nil { restoreFrom = line.positions[line.uci.count].squares }
        let steps = (keep..<line.uci.count).reversed().map { Self.undoText(line.uci[$0], on: line.positions[$0]) }
        record.moves = Array(line.uci.prefix(keep))
        record.result = "*"
        GameLibrary.shared.save(record)
        let target = line.positions[keep]
        current.replace(with: target)
        tracker = current
        engineMove = nil; engineMoveSAN = nil; hintSAN = nil
        rejected = nil
        restoreTarget = target
        restoreSquares = (0..<64).filter { restoreFrom?[$0] != target.squares[$0] }
        restoreFrames = 0
        showGame(target)
        liveStatus = "Take back. " + steps.joined(separator: " ") + " I'll go on once the board matches (or tap Board set)."
        speak("Take back. " + steps.joined(separator: " "))
    }

    /// "Knight d5 back to f6, and the pawn back on d5."
    private static func undoText(_ move: String, on position: ChessGame) -> String {
        let c = Array(move)
        guard c.count >= 4, let ff = c[0].asciiValue, let fr = c[1].asciiValue, let tf = c[2].asciiValue, let tr = c[3].asciiValue else { return "" }
        let from = ChessRules.index(Int(ff) - 97, Int(fr) - 49), to = ChessRules.index(Int(tf) - 97, Int(tr) - 49)
        let name = { (p: Character?) in BoardPosition.pieceName(p).split(separator: " ").last.map(String.init) ?? "piece" }
        let a = String(c[0...1]), b = String(c[2...3])
        guard let piece = position.squares[from] else { return "" }
        if piece.lowercased() == "k", abs(Int(tf) - Int(ff)) == 2 { return "Uncastle: king \(b) back to \(a), and the rook back." }
        var text = name(piece).capitalized + " \(b) back to \(a)"
        if let taken = position.squares[to] { text += ", and the \(name(taken)) back on \(b)" }
        return text + "."
    }

    /// The board is set back after a take-back (seen by the camera, or Board set tapped): carry on.
    func finishRestore() {
        guard let target = restoreTarget else { return }
        restoreTarget = nil; restoreFrom = nil; restoreSquares = []; restoreFrames = 0
        if target.whiteToMove == (mySide == "w") {
            liveStatus = "Board is set. Your move."
            speak("Your move.")
        } else {
            Task { await engineTurn(target) }
        }
    }

    /// The same wrong move keeps being seen: count it; true once it has stayed for about 4 seconds.
    private func keepsWrongMove(_ seen: [Character?]) -> Bool {
        if let r = rejected, r.squares == seen {
            rejected?.count += 1
            return r.count + 1 >= 3 && Date().timeIntervalSince(r.since) >= 4
        }
        rejected = (seen, Date(), 1)
        return false
    }

    private static func positionKey(_ game: ChessGame) -> String { game.fen.split(separator: " ").prefix(4).joined(separator: " ") }

    private func beginRecording(_ game: ChessGame) {
        finishRecording()
        engineMemory = [:]
        // Continue game: carry on in the paused game's record.
        if let paused = resuming, var record = GameLibrary.shared.game(paused.id),
           ChessModel.positionKey(record.line.final) == ChessModel.positionKey(game) {
            resuming = nil
            record.finished = false
            record.result = "*"
            recordingID = record.id
            GameLibrary.shared.save(record)
            return
        }
        resuming = nil
        var record = GameRecord()
        record.startFEN = game.fen
        record.mySide = mySide
        record.event = boardKind == "screen" ? "Online game" : "Over-the-board game"
        let me = UserDefaults.standard.string(forKey: "ChessLens.playerName") ?? ""
        if mySide == "w" { record.white = me } else { record.black = me }
        if playEngine {
            let bot = "Stockfish (\(engineElo))"
            if mySide == "w" { record.black = bot } else { record.white = bot }
            let opening = Opening.named(engineOpening)
            record.event = "Training vs Stockfish" + (opening.id == "any" || !record.isStandardStart ? "" : " · " + opening.name)
        }
        recordingID = record.id
        GameLibrary.shared.save(record)
        engineMemory = [:]
    }

    /// The game being recorded, as currently saved (header edits made on the Games tab included).
    private var recording: GameRecord? { recordingID.flatMap { GameLibrary.shared.game($0) } }

    private func recordPlayed(_ moves: [String]) {
        guard var record = recording, !moves.isEmpty else { return }
        record.moves = record.line.uci + moves
        record.review = nil; record.reviewBest = nil
        if let result = record.line.boardResult { record.result = result }
        GameLibrary.shared.save(record)
    }

    private func recordUndo() {
        guard var record = recording, !record.moves.isEmpty else { return }
        record.moves.removeLast()
        if record.result != "*" && record.line.boardResult == nil { record.result = "*" }
        GameLibrary.shared.save(record)
    }

    /// Went back to an earlier position (a misread move undone by the camera): the record drops the moves after it.
    private func wentBack(to target: ChessGame) async {
        if var record = recording {
            let line = record.line
            if let k = (0..<line.positions.count).reversed().first(where: {
                line.positions[$0].squares == target.squares && line.positions[$0].whiteToMove == target.whiteToMove }) {
                record.moves = Array(line.uci.prefix(k))
                if record.result != "*" && record.line.boardResult == nil { record.result = "*" }
                GameLibrary.shared.save(record)
            }
        }
        engineMove = nil; engineMoveSAN = nil; hintSAN = nil
        rejected = nil; catchUp = nil
        showGame(target)
        let mine = target.whiteToMove == (mySide == "w")
        if playEngine {
            speak(mine ? "Sorry, I misread a move. It's your move." : "Sorry, I misread a move.")
            if mine { liveStatus = "Misread move undone. Your move." } else { await engineTurn(target) }
        } else {
            speak("Sorry, I misread the last move.")
            liveStatus = "Misread move undone. " + waitingStatus(target)
        }
    }

    /// How the record reaches a position set by hand: moves to keep (a prefix of the record, dropping misread
    /// moves at the end) and up to two legal moves to add. nil if the position does not follow from the game.
    private func connection(to game: ChessGame) -> (keep: Int, add: [String])? {
        guard let record = recording else { return nil }
        let line = record.line
        func same(_ a: ChessGame) -> Bool { a.squares == game.squares && a.whiteToMove == game.whiteToMove }
        // Latest first: the record as it is, then without its last moves (up to 12 plies back).
        for keep in stride(from: line.uci.count, through: max(0, line.uci.count - 12), by: -1) {
            let from = line.positions[keep]
            if same(from) { return (keep, []) }
            for a in from.legalMoves() {
                guard let p1 = from.playing(a) else { continue }
                if same(p1) { return (keep, [a]) }
                for b in p1.legalMoves() where p1.playing(b).map(same) ?? false { return (keep, [a, b]) }
            }
        }
        return nil
    }

    /// Whether a position set by hand can carry on in the game being recorded (see `connection`).
    func followsFromGame(_ game: ChessGame) -> Bool { recording == nil || connection(to: game) != nil }

    /// The followed position was set by hand (Continue from board): connect it to the record (dropping misread
    /// moves at the end if needed), otherwise carry on in a new game record from that position.
    private func recordJump(to game: ChessGame) {
        guard var record = recording else { beginRecording(game); return }
        if let link = connection(to: game) {
            if link.keep < record.line.uci.count {
                record.moves = Array(record.line.uci.prefix(link.keep))
                record.review = nil; record.reviewBest = nil
                if record.result != "*" && record.line.boardResult == nil { record.result = "*" }
                GameLibrary.shared.save(record)
            }
            recordPlayed(link.add)
            return
        }
        beginRecording(game)
        if var fresh = recording {
            fresh.white = record.white; fresh.black = record.black; fresh.event = record.event; fresh.round = record.round
            GameLibrary.shared.save(fresh)
        }
    }

    private func finishRecording() {
        guard var record = recording else { recordingID = nil; return }
        recordingID = nil
        if record.moves.isEmpty { GameLibrary.shared.delete(record); return }
        if let result = record.line.boardResult { record.result = result }
        record.finished = true
        // Name the opening that was really played (the chosen book can be left at move 1).
        if record.event.hasPrefix("Training vs Stockfish"), record.isStandardStart {
            record.event = "Training vs Stockfish" + (OpeningNames.name(for: record.line.san).map { " · " + $0.name.components(separatedBy: ":")[0] } ?? "")
        }
        GameLibrary.shared.save(record)
    }

    /// The recorded game's moves were changed on the Games tab while recording: follow from its new final position.
    func recordingEdited(_ game: GameRecord) {
        guard recordingID == game.id, var current = tracker else { return }
        current.replace(with: game.line.final)
        tracker = current
        showGame(current.game)
    }

    // MARK: Move quality and evaluation (Live)

    /// Engine view of the position your opponent is about to move in: their best move and score (their point of view).
    private var baseline: (fen: String, score: Double, best: String?)?

    /// Centipawns from the side to move; mates become large scores.
    private static func score(_ r: EngineResult) -> Double? {
        if let mate = r.mate { return mate > 0 ? 10000 - 100 * Double(mate) : -10000 - 100 * Double(mate) }
        return r.centipawns
    }

    /// Lichess-style winning chances (0...100) for a centipawn score.
    private static func winChance(_ cp: Double) -> Double {
        50 + 50 * (2 / (1 + exp(-0.00368208 * max(-1500, min(1500, cp)))) - 1)
    }

    private func startBaseline(_ game: ChessGame) {
        let fen = game.fen
        baseline = nil
        Task { [weak self] in
            guard let answer = try? await StockfishService.shared.bestMove(fen: fen, millis: 800), let score = Self.score(answer) else { return }
            self?.baseline = (fen, score, answer.move)
        }
    }

    /// "Best move.", "Good move.", "Inaccuracy.", "Mistake." or "Blunder." for the opponent's move, given your engine answer.
    private func quality(of move: String, from before: ChessGame, answer: EngineResult) -> String? {
        guard let base = baseline, base.fen == before.fen else { return nil }
        if move == base.best { return "Best move." }
        guard let mine = Self.score(answer) ?? (answer.move == nil ? -10000 : nil) else { return nil }
        // Their winning chances before (best play) minus after their move (your score turned to their side).
        let lost = Self.winChance(base.score) - Self.winChance(-mine)
        switch lost {
        case ..<10: return "Good move."
        case ..<20: return "Inaccuracy."
        case ..<30: return "Mistake."
        default: return "Blunder."
        }
    }

    private static func spokenEvaluation(_ answer: EngineResult) -> String? {
        if let mate = answer.mate { return mate > 0 ? "You have mate in \(mate)." : "They have mate in \(-mate)." }
        guard let cp = answer.centipawns else { return nil }
        let pawns = (cp / 100 * 10).rounded() / 10
        if pawns == 0 { return "Evaluation: equal." }
        return "Evaluation: " + (pawns > 0 ? "plus " : "minus ") + String(format: "%.1f", abs(pawns)) + " for you."
    }

    private func suggestForTrackedGame(prefix: String, opponent: (move: String, from: ChessGame)? = nil) async {
        guard let game = tracker?.game else { return }
        if game.legalMoves().isEmpty {
            let text = game.inCheck ? "Checkmate." : "Stalemate."
            liveStatus = text
            speak(prefix + text)
            return
        }
        liveStatus = "Thinking…"
        // Every 5th move of your opponent, also say who is better.
        let iAmWhite = mySide == "w"
        let theirMoves = game.moves.enumerated().filter { index, _ in
            let whiteMoved = (index % 2 == 0) == (tracker?.history.first?.whiteToMove ?? true)
            return whiteMoved != iAmWhite
        }.count
        await analyze(fenOverride: game.fen, prefix: prefix, millis: 700) { [weak self] answer in
            var text = prefix
            if let opponent, let label = self?.quality(of: opponent.move, from: opponent.from, answer: answer) { text += label + " " }
            if opponent != nil, theirMoves > 0, theirMoves % 5 == 0, let evaluation = Self.spokenEvaluation(answer) { text += evaluation + " " }
            return text + (opponent != nil ? "Your best move: " : "")
        }
        if live { liveStatus = "Move spoken. Waiting for it to be played…" }
    }

    // MARK: Teach my set (labelled photos for adapting the piece model to this board and set)

    static let trainingPositions: [(fen: String, hint: String)] = [
        ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR", "Starting position. Take photos from White's side AND from Black's side."),
        ("rnbqkbnr/8/8/pppppppp/PPPPPPPP/8/8/RNBQKBNR", "All pawns in the middle, pieces at home."),
        ("r1bq1rk1/pppp1ppp/2n2n2/2b1p3/2B1P3/2NP1N2/PPP2PPP/R1BQ1RK1", "Italian Game, both sides castled."),
        ("2kr3r/ppp2ppp/2nqbn2/3pp3/3PP3/2NQBN2/PPP2PPP/2KR3R", "Queens, bishops and knights in front of the pawns."),
        ("3k4/8/1q2r3/3n4/4N3/3R2Q1/8/4K3", "Kings and queens far apart (kings vs queens)."),
        ("7k/5Q2/6pp/8/8/7K/8/8", "Your endgame: queen + king vs king + 2 pawns."),
        ("4k3/1Q6/8/2b3n1/5B2/1N6/6q1/3K4", "Mixed pieces on far and near ranks."),
        ("r3k2r/1b3pp1/p1n1p2p/1p6/3P4/P1N1PN2/1P3PPP/R3K2R", "Middlegame with many pieces."),
    ]
    @Published var trainingIndex = 0
    /// A position from a book diagram (scanned in Screen mode, fixed by hand if needed) to set up and photograph.
    @Published var customTrainingFEN: String?
    @Published private(set) var customTrainingCount = 0

    func useBoardForTraining() {
        guard let board else { error = "Scan a book diagram first (Screen mode), fix any wrong squares, then try again."; return }
        customTrainingFEN = board.boardFEN
        customTrainingCount = 0
    }
    @Published private(set) var trainingCounts = [Int](repeating: 0, count: ChessModel.trainingPositions.count)
    @Published private(set) var trainingBusy = false

    private static var trainingFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("training")
    }

    func loadTrainingCounts() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Self.trainingFolder.path)) ?? []
        trainingCounts = Self.trainingPositions.indices.map { i in files.filter { $0.hasPrefix("pos\(i + 1)-") && $0.hasSuffix(".jpg") }.count }
    }

    func captureTraining() async {
        guard !trainingBusy else { return }
        guard glasses.canCapture else { error = "Start the glasses camera first."; return }
        trainingBusy = true
        defer { trainingBusy = false }
        guard let data = await glasses.takePhoto() else { error = "No photo came back from the glasses. Try again."; return }
        let index = trainingIndex
        let fen = customTrainingFEN ?? Self.trainingPositions[index].fen
        let folder = Self.trainingFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = (customTrainingFEN == nil ? "pos\(index + 1)-" : "book-") + formatter.string(from: Date())
        do {
            try data.write(to: folder.appendingPathComponent(name + ".jpg"))
            let info = ["fen": fen]
            try JSONSerialization.data(withJSONObject: info).write(to: folder.appendingPathComponent(name + ".json"))
            if customTrainingFEN == nil { trainingCounts[index] += 1 } else { customTrainingCount += 1 }
            if let photo = UIImage(data: data) { image = photo; outline = []; pieceCenters = [] }
        } catch { self.error = error.localizedDescription }
    }

    // MARK: Board check (setup tour): the starting position must be seen and read well. The readings are kept
    // in SetCalibration for statistics; applying them as a correction did not improve accuracy in tests (calibtest).

    private var calibration = SetCalibration.load()
    /// The last board-check photo and the board-only version of it, to show users exactly what would be shared.
    @Published private(set) var contributionExample: (original: UIImage, cropped: UIImage)?
    @Published private(set) var calibrationPhotos = SetCalibration.load().photos

    /// Learns from one photo of the starting position. Returns whether it was usable, and a message for the user.
    func teachStartPosition(_ photo: UIImage) async -> (ok: Bool, message: String) {
        let box = ImageBox(image: photo)
        let start = ChessGame.start
        let found = try? await Task.detached(priority: .userInitiated) { () -> [GridObservation] in
            guard let pixels = RGBAImage(image: box.image, maxSide: 1440) else { return [] }
            return try Recognizers.shared.physicalModel().observe(pixels)
        }.value
        guard let found, let evidence = BoardEvidence.best(found, matching: start.squares), evidence.visible >= 40 else {
            return (false, "I couldn't find the board. Make sure all 64 squares are in view and try again.")
        }
        let wrong = GameTracker.mismatches(evidence.rows, start.squares)
        guard evidence.visible >= 56 else {
            return (false, "I only see \(evidence.visible) of 64 squares. Move back or tilt the camera so the whole board is in view.")
        }
        guard wrong <= 8 else {
            return (false, "\(wrong) squares were misread. Check the starting position is set up, add light, or move the camera a little closer, then try again.")
        }
        if let crop = BoardContribution.crop(photo, outline: evidence.outline, centers: evidence.centers) {
            contributionExample = (photo, crop.image)
        }
        calibration.learn(rows: evidence.rows, truth: start.squares)
        calibration.save()
        calibrationPhotos = calibration.photos
        // Keep the labelled photo too (stays on this phone).
        if let data = photo.jpegData(compressionQuality: 0.9) {
            let folder = Self.trainingFolder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
            let name = "setup-" + formatter.string(from: Date())
            try? data.write(to: folder.appendingPathComponent(name + ".jpg"))
            try? JSONSerialization.data(withJSONObject: ["fen": start.fen.split(separator: " ")[0]]).write(to: folder.appendingPathComponent(name + ".json"))
        }
        let seen = evidence.visible
        return (true, wrong == 0 ? "All \(seen) squares seen and read correctly." : "\(seen) squares seen, \(64 - wrong) of 64 read correctly. Good enough to record.")
    }

    func resetCalibration() {
        SetCalibration.reset()
        calibration = SetCalibration()
        calibrationPhotos = 0
    }

    // MARK: Speech

    /// Voice for spoken moves: "standard", "female" or "male".
    @Published var voiceStyle: String = UserDefaults.standard.string(forKey: "ChessLens.voice") ?? "standard" {
        didSet { UserDefaults.standard.set(voiceStyle, forKey: "ChessLens.voice") }
    }

    /// The best installed English voice of a gender (Premium > Enhanced > default), US/UK/AU/IE first.
    static func bestVoice(_ gender: AVSpeechSynthesisVoiceGender) -> AVSpeechSynthesisVoice? {
        let preferred = ["en-US", "en-GB", "en-AU", "en-IE", "en-ZA", "en-IN"]
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en") && $0.gender == gender && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        return candidates.max { a, b in
            let qa = a.quality.rawValue, qb = b.quality.rawValue
            if qa != qb { return qa < qb }
            let ia = preferred.firstIndex(of: a.language) ?? 99, ib = preferred.firstIndex(of: b.language) ?? 99
            return ia > ib
        }
    }

    /// Name of the voice in use, e.g. "Ava (Premium)".
    var voiceName: String {
        if voiceStyle == "female" { return "Heart (natural, Kokoro)" }
        if voiceStyle == "male" { return "Michael (natural, Kokoro)" }
        let voice = currentVoice()
        let quality = voice?.quality == .premium ? " (Premium)" : voice?.quality == .enhanced ? " (Enhanced)" : ""
        return (voice?.name ?? "System") + quality
    }

    private func currentVoice() -> AVSpeechSynthesisVoice? {
        switch voiceStyle {
        case "female": return Self.bestVoice(.female) ?? AVSpeechSynthesisVoice(language: "en-GB")
        case "male": return Self.bestVoice(.male) ?? AVSpeechSynthesisVoice(language: "en-GB")
        default: return AVSpeechSynthesisVoice(language: "en-GB")
        }
    }

    /// Plays a short sample with the chosen voice (also on the iPhone speaker).
    func previewVoice() {
        let allowed = allowPhoneSpeaker
        allowPhoneSpeaker = true
        speak("New game. You are White. Knight G 1 to F 3.")
        allowPhoneSpeaker = allowed
    }

    func speak(_ text: String) {
        stopSpeech()
        guard UIApplication.shared.applicationState == .active else { return }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try audio.setActive(true)
            ownsAudioSession = true
            let outputs = audio.currentRoute.outputs
            audioOutput = outputs.map { $0.portName }.joined(separator: ", ")
            let bluetooth = outputs.contains { [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType) }
            guard bluetooth || allowPhoneSpeaker else {
                stopSpeech()
                audioOutput = "Not spoken: no glasses connected and the iPhone speaker is off in Settings"
                return
            }
            // Natural voices: pre-rendered clips when every part of the sentence has one.
            if let clipVoice = clipVoiceName.flatMap(ClipVoice.named), let urls = clipVoice.clips(for: text) {
                let player = AVQueuePlayer(items: urls.map { AVPlayerItem(url: $0) })
                if let last = player.items().last {
                    clipObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: last, queue: .main) { [weak self] _ in
                        Task { @MainActor in self?.stopSpeech() }
                    }
                }
                clipPlayer = player
                speaking = true
                player.play()
                return
            }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = currentVoice()
            switch voiceStyle {
            case "female":   // calm and warm: a little slower and softer
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.88
                utterance.pitchMultiplier = 0.96
            case "male":     // relaxed, natural pace
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.93
                utterance.pitchMultiplier = 0.97
            default:
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
            }
            utterance.preUtteranceDelay = 0.05
            speaking = true
            synthesizer.speak(utterance)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var clipPlayer: AVQueuePlayer?
    private var clipObserver: NSObjectProtocol?

    /// Kokoro clip voice for the chosen style (nil = system voice).
    private var clipVoiceName: String? {
        switch voiceStyle {
        case "female": return "af_heart"
        case "male": return "am_michael"
        default: return nil
        }
    }

    func stopSpeech() {
        clipPlayer?.pause()
        clipPlayer = nil
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        clipObserver = nil
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            ownsAudioSession = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.stopSpeech() }
    }
}
