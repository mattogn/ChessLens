import SwiftUI
import AVFoundation

/// First-run setup tour: welcome → fair play → camera → teach your set (required) → voice → ready.
/// The current page is saved, so closing the app mid-tour resumes where it stopped.
struct OnboardingView: View {
    @ObservedObject var model: ChessModel
    @ObservedObject var glasses: GlassesController
    let finish: () -> Void

    enum Page: Int, CaseIterable { case welcome, terms, camera, teach, contribute, voice, ready }

    @AppStorage("ChessLens.setupPage") private var savedPage = 0
    @AppStorage("ChessLens.cameraSource") private var cameraSource = "glasses"
    @State private var agreed = false
    @State private var phoneAllowed = false

    private var page: Page { Page(rawValue: savedPage) ?? .welcome }

    var body: some View {
        VStack(spacing: 0) {
            dots.padding(.top, 14).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content }
                    .padding(.horizontal, 20).padding(.vertical, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
        .background(Theme.paper)
        .animation(.smooth, value: savedPage)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(Page.allCases, id: \.self) { p in
                Capsule().fill(p.rawValue <= page.rawValue ? Theme.accent : Theme.line)
                    .frame(width: p == page ? 22 : 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(page.rawValue + 1) of \(Page.allCases.count)")
    }

    @ViewBuilder private var content: some View { pageView(page) }

    /// One page of the tour (also used by -uishots).
    @ViewBuilder func pageView(_ page: Page) -> some View {
        switch page {
        case .welcome: welcome
        case .terms: TermsView(onAccept: {}).pageBody(agreed: $agreed)
        case .camera: camera
        case .teach: TeachStartView(model: model, glasses: glasses, cameraSource: cameraSource)
        case .contribute: ContributePage(model: model) { BoardContribution.set(false); savedPage += 1 }
        case .voice: voice
        case .ready: ready
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if page != .welcome {
                Button { savedPage = max(0, savedPage - 1) } label: { Image(systemName: "chevron.left").frame(width: 24, height: 26) }
                    .buttonStyle(.glass).controlSize(.large).accessibilityLabel("Back")
            }
            Button { next() } label: {
                Text(nextTitle).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 26)
            }
            .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
            .disabled(!canContinue)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Theme.paper)
    }

    private var nextTitle: String {
        switch page {
        case .welcome: return "Get started"
        case .terms: return "I agree"
        case .contribute: return "Help improve ChessLens"
        case .teach: return model.calibrationPhotos >= TeachStartView.needed ? "Continue" : "Take \(TeachStartView.needed - model.calibrationPhotos) more"
        case .ready: return "Start using ChessLens"
        default: return "Continue"
        }
    }

    private var canContinue: Bool {
        switch page {
        case .terms: return agreed || FairPlay.accepted
        case .teach: return model.calibrationPhotos >= TeachStartView.needed
        default: return true
        }
    }

    private func next() {
        if page == .terms && !FairPlay.accepted { FairPlay.accept() }
        if page == .contribute { BoardContribution.set(true) }
        if page == .ready {
            UserDefaults.standard.set(true, forKey: "ChessLens.setupDone")
            savedPage = 0
            finish()
            return
        }
        savedPage = min(Page.allCases.count - 1, savedPage + 1)
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 28) {
            WelcomeHero()
            VStack(alignment: .leading, spacing: 10) {
                Text("ChessLens").font(Theme.display(44)).foregroundStyle(Theme.ink)
                Text("Play on a real board.\nThe notation writes itself.")
                    .font(.title3).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 14) {
                feature("list.number", "Automatic notation", "Every move, written down for you")
                feature("square.and.arrow.up", "Export and review", "PGN, Lichess, Stockfish review")
                feature("speaker.wave.2", "Hear every move", "Spoken in your glasses or phone")
            }
            Label("Runs fully on your iPhone. No account.", systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    private func feature(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(text).font(.subheadline).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(symbol: "camera.aperture", title: "Choose a camera", subtitle: "What watches the board while you play.")
            HStack(spacing: 12) {
                choice("glasses", "eyeglasses", "Meta glasses", "Hands-free, from your seat")
                choice("phone", "iphone.gen3", "iPhone", "On a stand by the board")
            }
            VStack(spacing: 0) {
                if cameraSource == "glasses" {
                    StepRow(number: 1, title: "Connect to Meta AI", detail: "Developer Mode on in the Meta AI app",
                            done: glasses.registration == .registered, action: "Connect",
                            disabled: glasses.registration == .registering) { Task { await glasses.connect() } }
                    Divider().overlay(Theme.line).padding(.leading, 58)
                    StepRow(number: 2, title: "Allow camera access", detail: "Approve it in Meta AI",
                            done: glasses.cameraAllowed || glasses.hasPreview, action: "Allow",
                            disabled: glasses.registration != .registered) { Task { await glasses.allowCamera() } }
                    Divider().overlay(Theme.line).padding(.leading, 58)
                    StepRow(number: 3, title: "Start the camera", detail: "Glasses on, looking at the board",
                            done: glasses.hasPreview, action: "Start",
                            disabled: glasses.registration != .registered || !(glasses.canStartSession || glasses.canStartPreview)) {
                        glasses.startCamera()
                    }
                } else {
                    StepRow(number: 1, title: "Allow camera access", detail: "ChessLens only looks at the board",
                            done: phoneAllowed, action: "Allow", disabled: false) {
                        AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { phoneAllowed = ok } }
                    }
                    Divider().overlay(Theme.line).padding(.leading, 58)
                    StepRow(number: 2, title: "Place it on a stand", detail: "Beside the board, all 64 squares in view",
                            done: false, action: nil, disabled: true) {}
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            if cameraSource == "glasses" { glassesStatus }
            Text("You can switch camera later in Settings.").font(.footnote).foregroundStyle(Theme.muted)
        }
        .onAppear { phoneAllowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized }
        .onChange(of: glasses.hasPreview) { _, on in
            if on { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    /// What the glasses report right now (link, worn, arms), plus a sound test through them.
    private var glassesStatus: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Your glasses")
            if glasses.deviceDiagnostics.isEmpty {
                Label("No glasses found yet. Open the Meta AI app and check the glasses are connected there.", systemImage: "eyeglasses")
                    .font(.subheadline).foregroundStyle(Theme.amber)
            } else {
                ForEach(glasses.deviceDiagnostics) { device in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "eyeglasses").foregroundStyle(glasses.hasActiveDevice ? Theme.accent : Theme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                            Text(device.summary).font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                }
                if glasses.deviceDiagnostics.allSatisfy({ $0.summary.contains("disconnected") }) {
                    Text("The glasses are not connected to this iPhone over Bluetooth. Switch them on (switch inside the left arm), take them out of the case, then open the Meta AI app until it shows them as connected.")
                        .font(.footnote).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                } else if !glasses.hasActiveDevice {
                    Text("Put the glasses on with the arms open. The camera can only start while they are worn and connected.")
                        .font(.footnote).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Button("Test sound", systemImage: "speaker.wave.2.fill") { model.previewVoice() }
                    .buttonStyle(.glass).font(.subheadline.weight(.semibold))
                Spacer()
                Text("Sound output").font(.footnote).foregroundStyle(Theme.muted)
                AudioRoutePicker().frame(width: 34, height: 34)
            }
            Text("Nothing in the glasses? Pick them as the sound output.").font(.footnote).foregroundStyle(Theme.muted)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func choice(_ tag: String, _ symbol: String, _ title: String, _ text: String) -> some View {
        let selected = cameraSource == tag
        return Button { withAnimation(.smooth) { cameraSource = tag } } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(selected ? Theme.accent : Theme.ink2)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? Theme.accent : Theme.line)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(text).font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
            .background(selected ? Theme.accentSoft : Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var voice: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(symbol: "waveform", title: "Pick a voice", subtitle: "Moves are said out loud, in your glasses or on the phone.")
            Card {
                Picker("Voice", selection: $model.voiceStyle) {
                    Text("Female").tag("female")
                    Text("Male").tag("male")
                    Text("iPhone").tag("standard")
                }.pickerStyle(.segmented)
                HStack {
                    Text(model.voiceName).foregroundStyle(Theme.ink2)
                    Spacer()
                    Button("Listen", systemImage: "play.circle.fill") { model.previewVoice() }.buttonStyle(.glass)
                }
                Toggle("Say every move out loud", isOn: $model.announceMoves).tint(Theme.accent)
            }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(symbol: "checkmark", title: "You're set", subtitle: "Three steps to your first recorded game.")
            VStack(spacing: 14) {
                feature("1.circle", "Set up the board", "Starting position, from your seat")
                feature("2.circle", "Tap Record", "Then just play, one move at a time")
                feature("3.circle", "Open Games", "Your notation, ready to export")
            }
            Text("If a move is misread, open the game in Games and hold the move to correct it.")
                .font(.footnote).foregroundStyle(Theme.muted)
        }
    }
}

extension TermsView {
    /// The terms as one page of the setup tour (agreement toggle bound by the tour; its footer button accepts).
    func pageBody(agreed: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(symbol: "checkmark.shield", title: FairPlay.title, subtitle: "Five rules before you start.")
            Card {
                ForEach(Array(FairPlay.points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)").font(Theme.display(18, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(point.0).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                            Text(point.1).font(.callout).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if index < FairPlay.points.count - 1 { Divider().overlay(Theme.line) }
                }
            }
            if !FairPlay.accepted {
                Toggle(isOn: agreed) {
                    Text("I will not use ChessLens to get help in games against other people.").font(.callout.weight(.medium))
                }.tint(Theme.accent)
            } else {
                Label("Accepted", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            }
        }
    }
}

/// The board check: photos of the user's own board in the starting position must be read well before recording.
struct TeachStartView: View {
    @ObservedObject var model: ChessModel
    @ObservedObject var glasses: GlassesController
    let cameraSource: String
    static let needed = 3

    @State private var busy = false
    @State private var last: (ok: Bool, text: String)?
    @State private var phoneCamera = false

    private var useGlasses: Bool { cameraSource == "glasses" && !glasses.isSimulator }
    private var done: Int { min(model.calibrationPhotos, Self.needed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(symbol: "checkerboard.rectangle", title: "Check your board",
                       subtitle: "Set up the starting position, then take \(Self.needed) photos from your seat.")
            viewfinder
            HStack(spacing: 8) {
                ForEach(0..<Self.needed, id: \.self) { i in
                    Capsule().fill(i < done ? Theme.accent : Theme.line).frame(height: 6)
                }
                Text("\(done)/\(Self.needed)").font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundStyle(done >= Self.needed ? Theme.accent : Theme.muted).padding(.leading, 4)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(done) of \(Self.needed) photos")
            if let last {
                Label(last.text, systemImage: last.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline).foregroundStyle(last.ok ? Theme.accent : Theme.amber)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(last.ok ? Theme.accentSoft : Theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            captureButtons
        }
        .sheet(isPresented: $phoneCamera) {
            PhoneCamera { image in
                phoneCamera = false
                if let image { Task { await learn(image) } }
            }.ignoresSafeArea()
        }
    }

    /// The glasses' live view when it runs, otherwise the position to set up.
    @ViewBuilder private var viewfinder: some View {
        if useGlasses && glasses.hasPreview {
            LivePreview(preview: glasses.preview)
        } else {
            BoardView(board: BoardPosition(squares: ChessGame.start.squares), blackBottom: false, uncertain: [], highlight: []) { _ in }
                .equatable().frame(maxWidth: 230).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var captureButtons: some View {
        VStack(spacing: 14) {
            if useGlasses && !glasses.hasPreview {
                Button { glasses.startCamera() } label: {
                    Label("Start glasses camera", systemImage: "eyeglasses")
                        .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
                .disabled(!(glasses.canStartSession || glasses.canStartPreview))
            } else if useGlasses {
                Button { Task { await glassesPhoto() } } label: {
                    Label(busy ? "Reading the board…" : "Take photo", systemImage: "camera.fill")
                        .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
                .disabled(busy || !glasses.canCapture || done >= Self.needed)
            } else {
                Button { phoneCamera = true } label: {
                    Label(busy ? "Reading the board…" : "Take photo", systemImage: "camera.fill")
                        .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.accent)
                .disabled(busy || done >= Self.needed || !UIImagePickerController.isSourceTypeAvailable(.camera))
            }
            if useGlasses {
                Button("Use the iPhone camera instead") { phoneCamera = true }
                    .font(.subheadline.weight(.medium)).tint(Theme.accent)
                    .disabled(busy || done >= Self.needed || !UIImagePickerController.isSourceTypeAvailable(.camera))
            }
        }
    }

    private func glassesPhoto() async {
        busy = true
        defer { busy = false }
        guard let data = await glasses.takePhoto(), let image = UIImage(data: data) else {
            last = (false, "No photo came back from the glasses. Try again."); return
        }
        await learn(image)
    }

    private func learn(_ image: UIImage) async {
        busy = true
        defer { busy = false }
        let result = await model.teachStartPosition(image)
        withAnimation(.smooth) { last = (result.ok, result.message) }
    }
}

/// The glasses' live picture, 4:3, rounded.
private struct LivePreview: View {
    @ObservedObject var preview: PreviewFeed
    var body: some View {
        Color(Theme.surface2)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image = preview.image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// Icon badge, serif title and one-line subtitle: the top of every setup page.
struct PageHeader: View {
    let symbol: String
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 52, height: 52)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Theme.display(34)).foregroundStyle(Theme.ink)
                Text(subtitle).font(.body).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One numbered setup step with its state and a small action button.
struct StepRow: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    let action: String?
    let disabled: Bool
    let perform: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(done ? Theme.accent : Theme.surface2).frame(width: 30, height: 30)
                if done {
                    Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.surface)
                } else {
                    Text("\(number)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink2)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(done ? Theme.ink2 : Theme.ink)
                Text(detail).font(.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let action, !done {
                Button(action, action: perform)
                    .buttonStyle(.glass).font(.subheadline.weight(.semibold)).disabled(disabled)
            }
        }
        .padding(14)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "To do")
    }
}

/// The welcome picture: a board in mid-game with the notation ChessLens writes for it.
private struct WelcomeHero: View {
    private static let position = try? BoardPosition(boardFEN: "r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R")

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let board = Self.position {
                BoardView(board: board, blackBottom: false, uncertain: [], highlight: [6, 21]) { _ in }
                    .equatable()
                    .frame(maxWidth: 250)
                    .shadow(color: .black.opacity(0.22), radius: 20, y: 12)
                    .padding(.trailing, 36)
            }
            VStack(alignment: .leading, spacing: 5) {
                Eyebrow(text: "Notation")
                Text("1. e4 e5\n2. Nf3 Nc6\n3. Bc4 Nf6").font(.callout.monospaced().weight(.medium)).foregroundStyle(Theme.ink)
                    .lineSpacing(2)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
            .offset(y: 22)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8).padding(.bottom, 22)
        .accessibilityHidden(true)
    }
}

/// Lets one button switch between two primitive button styles.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}


/// Setup page: ask to share board photos, showing exactly what is kept.
struct ContributePage: View {
    @ObservedObject var model: ChessModel
    let notNow: () -> Void
    @State private var showPrivacy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(symbol: "sparkles", title: "Help improve ChessLens",
                       subtitle: "Share a few board photos per game so recognition gets better for everyone.")
            ContributionExample(model: model)
            VStack(alignment: .leading, spacing: 10) {
                point("crop", "Only the board and its pieces. Everything around it is blacked out.")
                point("hand.raised.slash", "No photos with a hand over the board.")
                point("person.crop.circle.badge.xmark", "No name, account, location or device id.")
                point("lock", "Used only to train ChessLens. Never sold.")
            }
            HStack {
                Button("Privacy & what we keep") { showPrivacy = true }
                    .font(.subheadline.weight(.semibold)).tint(Theme.accent)
                Spacer()
                Button("Not now", action: notNow)
                    .font(.subheadline.weight(.medium)).tint(Theme.muted)
            }
        }
        .sheet(isPresented: $showPrivacy) { PrivacyView() }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 22)
            Text(text).font(.subheadline).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Before and after: the photo the camera took, and the board-only version that is kept.
struct ContributionExample: View {
    @ObservedObject var model: ChessModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            panel("Camera sees") {
                if let example = model.contributionExample {
                    Image(uiImage: example.original).resizable().scaledToFill()
                } else {
                    Illustration(cropped: false)
                }
            }
            Image(systemName: "arrow.right").font(.subheadline.weight(.bold)).foregroundStyle(Theme.muted).padding(.top, 70)
            panel("ChessLens keeps") {
                if let example = model.contributionExample {
                    Color.black.overlay { Image(uiImage: example.cropped).resizable().scaledToFit() }
                } else {
                    Illustration(cropped: true)
                }
            }
        }
    }

    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(3 / 4, contentMode: .fit)
                .overlay { content() }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
    }

    /// Stand-in before the user's own board check: a board in a room, and the same board alone on black.
    private struct Illustration: View {
        let cropped: Bool
        var body: some View {
            ZStack {
                if cropped {
                    Color.black
                } else {
                    LinearGradient(colors: [Color(light: 0xC9B9A0, dark: 0x4A4035), Color(light: 0x8D7B66, dark: 0x2C2620)],
                                   startPoint: .top, endPoint: .bottom)
                    VStack {
                        HStack {
                            RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.35)).frame(width: 34, height: 46)
                            Spacer()
                            Circle().fill(Color(light: 0xE8C9A8, dark: 0xB89878)).frame(width: 30, height: 30)
                        }
                        Spacer()
                    }.padding(12)
                }
                BoardView(board: BoardPosition(squares: ChessGame.start.squares), blackBottom: false, uncertain: [], highlight: []) { _ in }
                    .equatable()
                    .padding(cropped ? 10 : 22)
                    .rotation3DEffect(.degrees(38), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                    .offset(y: cropped ? 0 : 26)
            }
        }
    }
}

/// The privacy page: plain words, what is and is not kept.
struct PrivacyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PageHeader(symbol: "lock.shield", title: "Privacy", subtitle: "What ChessLens keeps, and why.")
                    ForEach(Array(PrivacyText.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.0).font(.headline).foregroundStyle(Theme.ink)
                            Text(section.1).font(.callout).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.paper)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
