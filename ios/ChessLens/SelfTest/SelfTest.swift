import UIKit

/// Launch with -selftest (Simulator or device) to check recognition and Stockfish on bundled images.
enum SelfTest {
    nonisolated(unsafe) private static var lines: [String] = []
    private static func report(_ line: String) {
        print(line)
        lines.append(line)
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("selftest.txt")
        try? lines.joined(separator: String(UnicodeScalar(10))).write(to: url, atomically: true, encoding: .utf8)
    }

    /// -scantest: re-reads every saved real-board photo with and without the board crop.
    static func scanTest() {
        Task.detached {
            let fm = FileManager.default
            let folder = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("scans")
            let files = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix("physical.jpg") }.sorted()
            for file in files {
                guard let image = UIImage(contentsOfFile: folder.appendingPathComponent(file).path),
                      let pixels = RGBAImage(image: image, maxSide: 1440) else { continue }
                do {
                    let camera = try? Recognizers.shared.physicalModel().read(pixels, whiteNear: true)
                    let outline = camera?.outline ?? []
                    let model = try Recognizers.shared.chessQueriesModel()
                    var start = Date()
                    let full = try model.probabilities(pixels)
                    let t = Date().timeIntervalSince(start)
                    let crop = ChessQueriesRecognizer.boardCrop(outline, aspect: Double(pixels.width) / Double(pixels.height))
                    let o = outline.map { String(format: "%.3f,%.3f", $0.x, $0.y) }.joined(separator: ";")
                    var line = "SCAN " + file + " size=" + String(pixels.width) + "x" + String(pixels.height) + " t=" + String(format: "%.2f", t)
                        + " outline=" + o + " full=" + BoardPosition(squares: ChessQueriesRecognizer.decide(full).squares).boardFEN
                    if let crop {
                        start = Date()
                        let zoomed = try model.probabilities(pixels, crop: crop)
                        let mixed = (0..<64).map { s in (0..<13).map { (full[s][$0] + zoomed[s][$0]) / 2 } }
                        line += String(format: " crop=%.2f,%.2f,%.2f,%.2f", crop.minX, crop.minY, crop.width, crop.height)
                            + " zoom=" + BoardPosition(squares: ChessQueriesRecognizer.decide(zoomed).squares).boardFEN
                            + " mix=" + BoardPosition(squares: ChessQueriesRecognizer.decide(mixed).squares).boardFEN
                        _ = start
                    }
                    report(line)
                } catch { report("SCAN " + file + " error " + error.localizedDescription) }
            }
            report("SCAN done")
        }
    }

    /// -geotest: board grid + piece detector on the labelled "Teach my set" photos.
    static func geoTest() {
        Task.detached {
            let fm = FileManager.default
            let folder = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("training")
            let files = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") }.sorted()
            var seen = 0, wrong = 0, failed = 0
            for file in files {
                let json = folder.appendingPathComponent(String(file.dropLast(4)) + ".json")
                guard let data = try? Data(contentsOf: json),
                      let info = try? JSONSerialization.jsonObject(with: data) as? [String: String], let fen = info["fen"],
                      let truth = try? BoardPosition(boardFEN: fen).squares,
                      let image = UIImage(contentsOfFile: folder.appendingPathComponent(file).path),
                      let pixels = RGBAImage(image: image, maxSide: 1440) else { continue }
                let start = Date()
                guard let obs = try? Recognizers.shared.physicalModel().observe(pixels), let ev = BoardEvidence.best(obs, matching: truth) else {
                    failed += 1
                    report("GEO " + file + " no grid " + String(format: "%.2fs", Date().timeIntervalSince(start)))
                    continue
                }
                let bad = GameTracker.mismatches(ev.rows, truth)
                seen += ev.visible; wrong += bad
                report("GEO " + file + " visible=" + String(ev.visible) + " wrong=" + String(bad) + " grids=" + String(obs.count)
                       + " " + String(format: "%.2fs", Date().timeIntervalSince(start)))
            }
            report("GEO total visible=" + String(seen) + " wrong=" + String(wrong) + " nogrid=" + String(failed))
            report("GEO done")
        }
    }

    /// -replaytest: replays the saved Live frames (Documents/live) through the game tracker from the starting position.
    static func replayTest() {
        Task.detached {
            let fm = FileManager.default
            let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let named = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-replaydir=") }.map { String($0.dropFirst(11)) }
            let replay = documents.appendingPathComponent(named ?? "replay")
            let folder = fm.fileExists(atPath: replay.path) ? replay : documents.appendingPathComponent("live")
            let from = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-replayfrom=") }.map { String($0.dropFirst(12)) } ?? ""
            let to = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-replayto=") }.map { String($0.dropFirst(10)) } ?? "~"
            // -squares=d2,d3: print the evidence for these squares on every frame.
            let watch: [(String, Int)] = (ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-squares=") }.map { String($0.dropFirst(9)) } ?? "")
                .split(separator: ",").compactMap { name in
                    let c = Array(name); guard c.count == 2, let f = ChessRules.fileLetters.firstIndex(of: c[0]), let r = c[1].wholeNumberValue else { return nil }
                    return (String(name), ChessRules.index(f, r - 1))
                }
            let files = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") && $0 >= from && $0 <= to }.sorted()
            // Start from the position logged with the first frame (or the starting position).
            var startGame = ChessGame.start
            if let first = files.first,
               let line = try? String(contentsOf: folder.appendingPathComponent(String(first.dropLast(4)) + ".txt"), encoding: .utf8),
               let fen = line.components(separatedBy: " | ").first, let parsed = ChessGame(fen: fen) { startGame = parsed }
            var tracker = GameTracker(game: startGame, confirmations: 2)
            var hint: CGRect?
            var observeMs = 0.0, frames = 0
            report("REPLAY start " + startGame.fen)
            for file in files {
                let trace = ProcessInfo.processInfo.arguments.contains("-trace")
                if trace { PhysicalRecognizer.trace = { report("TRACE " + $0) } }
                if trace { report("TRACE " + file + " observe") }
                // Drain each frame's images (autorelease), or a long replay runs out of memory.
                let t1 = Date()
                let loaded: [GridObservation]? = autoreleasepool {
                    guard let image = UIImage(contentsOfFile: folder.appendingPathComponent(file).path),
                          let pixels = RGBAImage(image: image, maxSide: 1440),
                          let found = try? Recognizers.shared.physicalModel().observe(pixels, hint: ProcessInfo.processInfo.arguments.contains("-nohint") ? nil : hint) else { return nil }
                    hint = found.region
                    return found.fits
                }
                observeMs += Date().timeIntervalSince(t1) * 1000; frames += 1
                guard let obs = loaded else {
                    report("REPLAY " + file + " no board"); continue
                }
                if trace { report("TRACE grids " + obs.map { "\($0.lo.x),\($0.lo.y)..\($0.hi.x),\($0.hi.y)" }.joined(separator: " ")) }
                guard let ev = BoardEvidence.best(obs, matching: tracker.game.squares) else {
                    report("REPLAY " + file + " no board"); continue
                }
                let t0 = Date()
                for (name, k) in watch {
                    let row = ev.rows[k]
                    let classes = ChessQueriesRecognizer.classes
                    let top = row.isEmpty ? "unseen" : row.indices.sorted { row[$0] > row[$1] }.prefix(3)
                        .map { (classes[$0].map(String.init) ?? "-") + String(format: " %.2f", row[$0]) }.joined(separator: ", ")
                    report("SQUARE " + file + " " + name + ": " + top)
                }
                if trace { report("TRACE tracker") }
                let outcome = tracker.observe(ev.rows)
                if tracker.lostFrames >= 16, tracker.lostFrames % 4 == 0, let resynced = tracker.resynced() {
                    report("REPLAY " + file + " RESYNC offered " + resynced.fen)
                }
                report("REPLAY " + file + " " + String(describing: outcome) + " | " + tracker.debug + String(format: " | %.0f ms", Date().timeIntervalSince(t0) * 1000))
            }
            report("REPLAY moves " + tracker.game.moves.joined(separator: " "))
            report(String(format: "REPLAY average frame %.0f ms", observeMs / Double(max(1, frames))))
            report("REPLAY done")
        }
    }

    /// -voicetest: checks that typical sentences are fully covered by the natural-voice clips.
    @MainActor static func voiceTest() {
        let sentences = [
            "New game. You are White. Knight G 1 to F 3.",
            "They played Knight G 8 to F 6. Inaccuracy. Your best move: Bishop C 4 takes F 7. Check.",
            "They played Pawn E 7 to E 5. Best move. Evaluation: plus 0.5 for you. Your best move: Castle kingside.",
            "They played Queen D 8 to H 4. Blunder. You have mate in 2. Your best move: Queen D 1 takes H 5. Checkmate.",
            "Pawn E 7 to E 8. Promote to queen. Check.",
            "I re-read the board. Rook A 1 to D 1.",
        ]
        for voice in ["af_heart", "am_michael"] {
            guard let clips = ClipVoice.named(voice) else { report("VOICE " + voice + " missing"); continue }
            for sentence in sentences {
                report("VOICE " + voice + " " + (clips.clips(for: sentence).map { "\($0.count) clips" } ?? "NOT COVERED") + " | " + sentence)
            }
        }
        report("VOICE done")
    }

    /// -notationtest: SAN, PGN and the scoresheet on the Opera Game (checks, disambiguation, castling, mate).
    @MainActor static func notationTest() {
        let opera = "e4 e5 Nf3 d6 d4 Bg4 dxe5 Bxf3 Qxf3 dxe5 Bc4 Nf6 Qb3 Qe7 Nc3 c6 Bg5 b5 Nxb5 cxb5 Bxb5+ Nbd7 O-O-O Rd8 Rxd7 Rxd7 Rd1 Qe6 Bxd7+ Nxd7 Qb8+ Nxb8 Rd8#".split(separator: " ").map(String.init)
        var position = ChessGame.start
        var uci: [String] = []
        var ok = true
        for san in opera {
            guard let move = position.move(forSAN: san) else { report("NOTATION no legal move for " + san); ok = false; break }
            let back = position.san(move)
            if back != san { report("NOTATION " + san + " came back as " + back); ok = false }
            uci.append(move)
            position = position.playing(move)!
        }
        var game = GameRecord()
        game.white = "Paul Morphy"; game.black = "Duke Karl / Count Isouard"; game.event = "Paris Opera"
        game.moves = uci
        let line = game.line
        report("NOTATION plies \(line.san.count) result \(line.boardResult ?? "none")")
        game.result = line.boardResult ?? "*"
        report("NOTATION pgn\n" + game.pgn)
        report("NOTATION lichess " + (game.lichessURL?.absoluteString.prefix(80).description ?? "nil"))
        report("NOTATION pdf " + (Scoresheet.pdf(for: game) != nil ? "ok" : "FAILED"))
        report("NOTATION " + (ok && line.boardResult == "1-0" ? "PASS" : "FAIL"))
        if ProcessInfo.processInfo.arguments.contains("-savegame") {
            game.date = Date(timeIntervalSince1970: 1_792_000_000)
            Task { @MainActor in
                let reviewed = await GameReviewer.review(game, millis: 150) { _ in }
                GameLibrary.shared.save(reviewed)
                report("NOTATION saved + reviewed: " + reviewed.grades().map { $0 ?? "-" }.joined(separator: " "))
            }
        }
    }

    /// -calibtest: learn the set from 3 starting-position photos (Documents/training/pos1-*), then compare
    /// misread squares with and without the correction on all other labelled photos.
    /// -learntest: the Learn data loads, every repertoire line and every puzzle is legal, chapters have moves to learn.
    @MainActor static func learnTest() {
        let t0 = Date()
        report("LEARN openings \(OpeningNames.lines.count) named lines, puzzles \(PuzzleBank.all.count) (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")
        var ok = OpeningNames.lines.count > 3000 && PuzzleBank.all.count > 10000
        for chapter in Chapter.all {
            let t = Date()
            let lines = Repertoire.shared.lines(chapter)
            var bad = 0
            for line in lines {
                var g = ChessGame.start
                for san in line { if let m = g.move(forSAN: san), let n = g.playing(m) { g = n } else { bad += 1; break } }
            }
            let p = Repertoire.shared.progress(chapter)
            report("LEARN \(chapter.id): \(lines.count) lines, \(p.total) of your moves, \(bad) illegal, longest \(lines.map(\.count).max() ?? 0) plies, \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            report("LEARN \(chapter.id) sample: " + (lines.first?.joined(separator: " ") ?? "-") + " | " + (lines.last?.joined(separator: " ") ?? "-"))
            ok = ok && bad == 0 && p.total > 10
        }
        var badPuzzles = 0
        for p in PuzzleBank.all {
            guard var g = ChessGame(fen: p.fen) else { badPuzzles += 1; continue }
            for m in p.moves { if let n = g.playing(m), g.legalMoves().contains(m) { g = n } else { badPuzzles += 1; break } }
        }
        report("LEARN puzzles illegal: \(badPuzzles)")
        for set in PuzzleSet.all { report("LEARN set \(set.id): \(PuzzleStats.shared.count(in: set))") }
        for (id, path) in [("english", "c4 e5"), ("english", "c4 c5"), ("english", "c4 Nf6"), ("english", "c4 e6"), ("english", "c4 c6"),
                           ("qgd", "d4 d5 c4 e6 Nc3"), ("qgd", "d4 d5 c4 e6 Nc3 Nf6 Bg5"), ("qgd", "d4 d5 Nf3"), ("qgd", "d4 d5 Bf4"),
                           ("sicilian", "e4 c5 Nf3"), ("sicilian", "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3"), ("sicilian", "e4 c5 c3"), ("sicilian", "e4 c5 Nc3")] {
            let chapter = Chapter.all.first { $0.id == id }!
            let moves = path.split(separator: " ").map(String.init)
            report("LEARN pick \(path) -> " + (Repertoire.shared.myMove(after: moves, in: chapter) ?? "-"))
        }
        report("LEARN name: " + (OpeningNames.name(for: ["e4", "c5", "Nf3", "d6", "d4", "cxd4", "Nxd4", "Nf6", "Nc3", "a6"])?.name ?? "-"))
        report(ok && badPuzzles == 0 ? "LEARN PASS" : "LEARN FAIL")
    }

    static func calibTest() {
        Task.detached {
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("training")
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") }.sorted()
            func reading(_ file: String) -> (rows: [[Float]], truth: [Character?])? {
                autoreleasepool {
                    guard let json = try? Data(contentsOf: folder.appendingPathComponent(String(file.dropLast(4)) + ".json")),
                          let info = try? JSONSerialization.jsonObject(with: json) as? [String: String], let fen = info["fen"],
                          let truth = try? BoardPosition(boardFEN: String(fen.split(separator: " ")[0])),
                          let image = UIImage(contentsOfFile: folder.appendingPathComponent(file).path),
                          let pixels = RGBAImage(image: image, maxSide: 1440),
                          let found = try? Recognizers.shared.physicalModel().observe(pixels),
                          let evidence = BoardEvidence.best(found, matching: truth.squares), evidence.visible >= 40 else { return nil }
                    return (evidence.rows, truth.squares)
                }
            }
            var calibration = SetCalibration()
            let teach = files.filter { $0.hasPrefix("pos1-") }.prefix(3)
            for file in teach { if let r = reading(file) { calibration.learn(rows: r.rows, truth: r.truth) } }
            report("CALIB learned from \(calibration.photos) photos")
            var before = 0, after = 0, typeBefore = 0, typeAfter = 0, n = 0
            func typeErrors(_ rows: [[Float]], _ truth: [Character?]) -> Int {
                (0..<64).filter { rows[$0].count == 13 }.filter { s in
                    let k = rows[s].indices.max { rows[s][$0] < rows[s][$1] }!
                    return SetCalibration.classIndex(truth[s]) != k
                }.count
            }
            for file in files where !teach.contains(file) {
                let t0 = Date()
                guard let r = reading(file) else { report("CALIB skip " + file); continue }
                let fixed = calibration.apply(r.rows)
                report("CALIB " + file + " \(GameTracker.mismatches(r.rows, r.truth))->\(GameTracker.mismatches(fixed, r.truth)) " + String(format: "%.1fs", Date().timeIntervalSince(t0)))
                before += GameTracker.mismatches(r.rows, r.truth); after += GameTracker.mismatches(fixed, r.truth)
                typeBefore += typeErrors(r.rows, r.truth); typeAfter += typeErrors(fixed, r.truth); n += 1
            }
            report("CALIB \(n) other photos: occupancy/colour errors \(before) -> \(after); wrong piece type \(typeBefore) -> \(typeAfter)")
        }
    }

    /// -enginetest: opening book, Stockfish at reduced strength, then full strength again.
    static func engineTest() {
        Task {
            var game = ChessGame.start
            var played: [String] = []
            let italian = Opening.named("italian")
            for _ in 0..<12 {
                guard let move = italian.next(after: played, in: game) else { break }
                played.append(game.san(move)); game = game.playing(move)!
            }
            report("ENGINE book " + played.joined(separator: " "))
            for elo in [800, 1500, 2400] {
                let t = Date()
                let r = try? await StockfishService.shared.play(fen: game.fen, elo: elo)
                let legal = r?.move.map { game.legalMoves().contains($0) } ?? false
                report("ENGINE elo \(elo): " + (r?.move ?? "none") + (legal ? " legal" : " ILLEGAL") + String(format: " %.1fs", Date().timeIntervalSince(t)))
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let full = try? await StockfishService.shared.bestMove(fen: "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", millis: 500)
            report("ENGINE full strength back-rank: " + (full?.move ?? "none") + " mate \(full?.mate.map(String.init) ?? "-")")
        }
    }

    /// -croptest: the board-only photo that would be shared, for two starting-position photos (Documents/crop-*.jpg).
    static func cropTest() {
        Task.detached {
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("training").path)) ?? [])
                .filter { $0.hasPrefix("pos1-") && $0.hasSuffix(".jpg") }.sorted()
            for (n, file) in files.prefix(2).enumerated() {
                guard let image = UIImage(contentsOfFile: folder.appendingPathComponent("training/" + file).path),
                      let pixels = RGBAImage(image: image, maxSide: 1440),
                      let found = try? Recognizers.shared.physicalModel().observe(pixels),
                      let evidence = BoardEvidence.best(found, matching: ChessGame.start.squares),
                      let crop = BoardContribution.crop(image, outline: evidence.outline, centers: evidence.centers) else {
                    report("CROP failed " + file); continue
                }
                try? crop.image.jpegData(compressionQuality: 0.82)?.write(to: folder.appendingPathComponent("crop-\(n).jpg"))
                try? image.jpegData(compressionQuality: 0.6)?.write(to: folder.appendingPathComponent("crop-\(n)-original.jpg"))
                report("CROP ok " + file + " \(Int(crop.image.size.width))x\(Int(crop.image.size.height))")
            }
            report("CROP done")
        }
    }

    static func runIfRequested() {
        if ProcessInfo.processInfo.arguments.contains("-croptest") { cropTest(); return }
        if ProcessInfo.processInfo.arguments.contains("-enginetest") { engineTest(); return }
        // -finishsetup: mark the setup tour as done (terms stay as accepted, or not).
        if ProcessInfo.processInfo.arguments.contains("-finishsetup") {
            UserDefaults.standard.set(true, forKey: "ChessLens.setupDone")
            UserDefaults.standard.set(0, forKey: "ChessLens.setupPage")
        }
        // -resetsetup: back to a first launch (setup tour, terms, board check, settings). Recorded games are kept.
        if ProcessInfo.processInfo.arguments.contains("-resetsetup") {
            for key in ["ChessLens.setupDone", "ChessLens.setupPage", "ChessLens.termsVersion", "ChessLens.termsDate",
                        "ChessLens.calibration", "ChessLens.training", "ChessLens.cameraSource", "ChessLens.glassesCameraAllowed",
                        "ChessLens.voice", "ChessLens.announce", "ChessLens.autoSpeak", "ChessLens.colour", "ChessLens.boardKind"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        // -deletegames=<id>,<id>: remove games (e.g. fragments replaced by a repaired game copied in from the Mac).
        if let ids = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-deletegames=") })?.dropFirst(13) {
            Task { @MainActor in
                for id in ids.split(separator: ",").compactMap({ UUID(uuidString: String($0)) }) {
                    if let game = GameLibrary.shared.game(id) { GameLibrary.shared.delete(game) }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-calibtest") { calibTest(); return }
        if ProcessInfo.processInfo.arguments.contains("-notationtest") { Task { @MainActor in notationTest() }; return }
        if ProcessInfo.processInfo.arguments.contains("-voicetest") { Task { @MainActor in voiceTest() }; return }
        if ProcessInfo.processInfo.arguments.contains("-learntest") { Task { @MainActor in learnTest() }; return }
        if ProcessInfo.processInfo.arguments.contains("-replaytest") { replayTest(); return }
        if ProcessInfo.processInfo.arguments.contains("-scantest") { scanTest(); return }
        if ProcessInfo.processInfo.arguments.contains("-geotest") { geoTest(); return }
        guard ProcessInfo.processInfo.arguments.contains("-selftest") else { return }
        Task.detached {
            let cases: [(String, String, Bool, Bool?)] = [
                ("mate-white", "png", false, nil), ("middlegame-white", "png", false, nil),
                ("start-black", "png", false, nil), ("demo-frame0", "jpg", true, nil), ("otb-5piece", "jpg", true, nil),
            ]
            let loadStart = Date()
            _ = try? Recognizers.shared.chessQueriesModel()
            report("SELFTEST chessqueries load " + String(format: "%.1fs", Date().timeIntervalSince(loadStart)))
            let onlyPhysical = ProcessInfo.processInfo.arguments.contains("-cqonly")
            for (name, ext, physical, whiteNear) in cases where physical || !onlyPhysical {
                guard let url = Bundle.main.url(forResource: name, withExtension: ext),
                      let image = UIImage(contentsOfFile: url.path) else {
                    report("SELFTEST missing " + name)
                    continue
                }
                let start = Date()
                do {
                    let found = try Recognizers.shared.read(image, physical: physical, whiteNear: whiteNear, fallback: true)
                    let reading = found.reading
                    report("SELFTEST " + name + " " + BoardPosition(squares: reading.squares).boardFEN
                          + (found.whiteNear ? " me=white" : " me=black") + (found.confident ? "" : "(unsure)")
                          + " uncertain=" + String(reading.uncertain.count) + " " + String(format: "%.2fs", Date().timeIntervalSince(start)))
                } catch {
                    report("SELFTEST " + name + " error " + error.localizedDescription)
                }
            }
            do {
                let start = Date()
                let fen = "7k/6pp/5KQ1/8/8/8/8/8 w - - 0 1"
                let answer = try await StockfishService.shared.bestMove(fen: fen, millis: 800)
                let squares = try BoardPosition(boardFEN: "7k/6pp/5KQ1/8/8/8/8/8").squares
                report("SELFTEST engine " + (answer.move ?? "none") + " mate=" + String(answer.mate ?? 0) + " say="
                      + ChessRules.describe(answer.move ?? "", on: squares, mateIn: answer.mate)
                      + " " + String(format: "%.2fs", Date().timeIntervalSince(start)))
            } catch {
                report("SELFTEST engine error " + error.localizedDescription)
            }
            report("SELFTEST done")
        }
    }
}
