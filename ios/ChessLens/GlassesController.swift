import Foundation
import UIKit
import Combine
import MWDATCore
import MWDATCamera

struct GlassesDeviceDiagnostic: Identifiable {
    let id: DeviceIdentifier
    let name: String
    let summary: String
}

/// Integration uses the public Meta DAT 1.0.1 interfaces, not modified glasses firmware.
@MainActor
final class GlassesController: ObservableObject {
    @Published private(set) var registration: RegistrationState = .unavailable
    @Published private(set) var sessionState: DeviceSessionState = .stopped
    @Published private(set) var streamState: StreamState = .stopped
    /// Camera frames live in their own object, so only the camera view redraws 7 times a second.
    let preview = PreviewFeed()
    var previewImage: UIImage? { preview.image }
    @Published private(set) var capturePending = false
    @Published private(set) var isStopping = false
    @Published private(set) var isStartingPreview = false
    @Published private(set) var isEndingSession = false
    @Published private(set) var devices = "No glasses discovered"
    @Published private(set) var deviceDiagnostics: [GlassesDeviceDiagnostic] = []
    @Published private(set) var hasActiveDevice = false
    @Published var error: String?
    var onCapture: ((Data) -> Void)?
    var onFrame: ((UIImage) -> Void)?
    private var startPreviewWhenReady = false
    private var photoWaiter: CheckedContinuation<Data?, Never>?

    private var wearables: (any WearablesInterface)?
    private var deviceSelector: AutoDeviceSelector?
    private var session: DeviceSession?
    private var camera: Camera?
    private var sessionTokens: [any AnyListenerToken] = []
    private var cameraTokens: [any AnyListenerToken] = []
    private var registrationTask: Task<Void, Never>?
    private var devicesTask: Task<Void, Never>?
    private var selectorTask: Task<Void, Never>?
    private var terminalCleanupTask: Task<Void, Never>?
    private var deviceStateTokens: [DeviceIdentifier: any AnyListenerToken] = [:]
    private var deviceStateGenerations: [DeviceIdentifier: UUID] = [:]
    private var deviceStates: [DeviceIdentifier: DeviceState] = [:]
    private var deviceNames: [DeviceIdentifier: String] = [:]
    private var captureTimeout: Task<Void, Never>?
    private var cameraGeneration = UUID()
    private var hasReceivedPreviewFrame = false
    private var sessionGeneration = UUID()

    var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    init() {
        #if targetEnvironment(simulator)
        // DAT's real Bluetooth/device setup cannot initialize in Simulator.
        // Keep the independent photo/manual study flows available without a fake device.
        devices = "Simulator · glasses hardware unavailable"
        #else
        do {
            try Wearables.configure()
            let sdk = Wearables.shared
            wearables = sdk
            let selector = AutoDeviceSelector(wearables: sdk)
            deviceSelector = selector
            hasActiveDevice = selector.activeDevice != nil
            print("[ChessLens glasses] Selector initialized; eligible=\(hasActiveDevice)")
            selectorTask = Task { [weak self] in
                for await identifier in selector.activeDeviceStream() {
                    guard !Task.isCancelled else { return }
                    self?.hasActiveDevice = identifier != nil
                    print("[ChessLens glasses] Selector eligible=\(identifier != nil)")
                }
            }
            registration = sdk.registrationState
            registrationTask = Task { [weak self] in
                for await value in sdk.registrationStateStream() {
                    guard !Task.isCancelled else { return }
                    self?.registration = value
                    print("[ChessLens glasses] Registration=\(value.description)")
                }
            }
            observeDevices(sdk.devices, sdk: sdk)
            devicesTask = Task { [weak self] in
                for await identifiers in sdk.devicesStream() {
                    guard !Task.isCancelled else { return }
                    self?.observeDevices(identifiers, sdk: sdk)
                }
            }
        } catch { self.error = "Meta SDK could not start: \(error.localizedDescription)" }
        #endif
    }

    isolated deinit {
        registrationTask?.cancel()
        devicesTask?.cancel()
        selectorTask?.cancel()
        terminalCleanupTask?.cancel()
        captureTimeout?.cancel()
        session?.stop()
        let tokens = Array(deviceStateTokens.values) + sessionTokens + cameraTokens
        Task { for token in tokens { await token.cancel() } }
    }

    var canStartSession: Bool {
        registration == .registered && hasActiveDevice && deviceSelector?.activeDevice != nil
            && session == nil && !isStopping && !isEndingSession
    }
    var sessionReadiness: String {
        hasActiveDevice
            ? "Glasses ready for a session."
            : "Waiting for an eligible connection. Wear the glasses with arms open and keep Meta AI connected."
    }
    var canStartPreview: Bool { sessionState == .started && camera == nil && !isStopping && !isStartingPreview && !isEndingSession }
    var canCapture: Bool { streamState == .streaming && !capturePending && !isStopping && !isEndingSession }
    var hasSession: Bool { session != nil }
    var hasPreview: Bool { camera != nil }

    private func observeDevices(_ identifiers: [DeviceIdentifier], sdk: any WearablesInterface) {
        let current = Set(identifiers)
        for identifier in Array(deviceStateTokens.keys) where !current.contains(identifier) {
            if let token = deviceStateTokens.removeValue(forKey: identifier) {
                Task { await token.cancel() }
            }
            deviceStateGenerations.removeValue(forKey: identifier)
            deviceStates.removeValue(forKey: identifier)
            deviceNames.removeValue(forKey: identifier)
        }
        for identifier in identifiers {
            guard deviceStateTokens[identifier] == nil, let device = sdk.deviceForIdentifier(identifier) else { continue }
            let fallback: String
            switch device.deviceType() {
            case .rayBanMeta: fallback = "Ray-Ban Meta"
            case .oakleyMetaHSTN: fallback = "Oakley Meta HSTN"
            case .oakleyMetaVanguard: fallback = "Oakley Meta Vanguard"
            case .metaRayBanDisplay: fallback = "Meta Ray-Ban Display"
            case .rayBanMetaOptics: fallback = "Ray-Ban Meta Optics"
            case .metaGlasses, .unknown: fallback = "Meta glasses"
            @unknown default: fallback = "Meta glasses"
            }
            let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            deviceNames[identifier] = name.isEmpty || name == identifier || name.count > 80 ? fallback : name
            deviceStates[identifier] = DeviceState(
                linkState: device.linkState, compatibility: device.compatibility(),
                batteryLevel: device.batteryLevel, chargingState: device.chargingState,
                donState: device.donState, hingeState: device.hingeState, thermalLevel: device.thermalLevel
            )
            let generation = UUID()
            deviceStateGenerations[identifier] = generation
            deviceStateTokens[identifier] = device.addDeviceStateListener { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.deviceStateGenerations[identifier] == generation else { return }
                    self.deviceStates[identifier] = state
                    self.refreshDeviceDiagnostics()
                }
            }
        }
        refreshDeviceDiagnostics()
    }

    private func refreshDeviceDiagnostics() {
        let previous = deviceDiagnostics.map(\.summary)
        deviceDiagnostics = deviceStates.keys.sorted().compactMap { identifier in
            guard let state = deviceStates[identifier] else { return nil }
            let link: String
            switch state.linkState {
            case .connected: link = "Bluetooth connected"
            case .connecting: link = "Bluetooth connecting"
            case .disconnected: link = "Bluetooth disconnected"
            }
            let compatibility: String
            switch state.compatibility {
            case .compatible: compatibility = "Compatible"
            case .deviceUpdateRequired: compatibility = "Glasses update needed"
            case .sdkUpdateRequired: compatibility = "App SDK update needed"
            case .undefined: compatibility = "Compatibility unknown"
            @unknown default: compatibility = "Compatibility unknown"
            }
            let hinge: String
            switch state.hingeState {
            case .open: hinge = "Arms open"
            case .closed: hinge = "Arms closed"
            case .unknown: hinge = "Arms unknown"
            }
            let worn: String
            switch state.donState {
            case .donned: worn = "Worn"
            case .doffed: worn = "Not worn"
            case .unknown: worn = "Wear state unknown"
            }
            return GlassesDeviceDiagnostic(id: identifier, name: deviceNames[identifier] ?? "Meta glasses",
                                           summary: [link, compatibility, hinge, worn].joined(separator: " · "))
        }
        devices = deviceDiagnostics.isEmpty ? "No glasses discovered" : deviceDiagnostics.map(\.name).joined(separator: ", ")
        let summaries = deviceDiagnostics.map(\.summary)
        if summaries != previous {
            print("[ChessLens glasses] Device state: \(summaries.isEmpty ? "none discovered" : summaries.joined(separator: "; "))")
        }
    }

    // These two user-visible buttons explicitly explain the switch to Meta AI.
    func connect() async {
        guard let wearables else { return }
        do { try await wearables.startRegistration() }
        catch { self.error = error.localizedDescription }
    }

    /// Camera access granted in Meta AI (remembered; also true once a camera stream has run).
    @Published private(set) var cameraAllowed = UserDefaults.standard.bool(forKey: "ChessLens.glassesCameraAllowed")

    func allowCamera() async {
        guard let wearables else { return }
        do {
            guard try await wearables.requestPermission(.camera) == .granted else {
                throw LensError.message("Camera permission was not granted in Meta AI.")
            }
            cameraAllowed = true
            UserDefaults.standard.set(true, forKey: "ChessLens.glassesCameraAllowed")
        } catch { self.error = error.localizedDescription }
    }

    func handleURL(_ url: URL) async {
        guard url.scheme?.lowercased() == "chesslens", let wearables else { return }
        do { _ = try await wearables.handleUrl(url) }
        catch { self.error = "Meta AI callback failed: \(error.localizedDescription)" }
    }

    /// One tap: start the session (if needed) and then the camera preview.
    func startCamera() {
        if session != nil {
            Task { await startPreview() }
        } else {
            startPreviewWhenReady = true
            startSession()
        }
    }

    func startSession() {
        guard registration == .registered, session == nil, !isStopping, !isEndingSession,
              let wearables, let selector = deviceSelector else { return }
        guard selector.activeDevice != nil else {
            hasActiveDevice = false
            print("[ChessLens glasses] Session start blocked: selector has no eligible device")
            error = sessionReadiness
            return
        }
        let generation = UUID()
        sessionGeneration = generation
        do {
            let newSession = try wearables.createSession(deviceSelector: selector)
            session = newSession
            sessionState = newSession.state
            sessionTokens = [
                newSession.statePublisher.listen { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == generation, self.session != nil else { return }
                        self.sessionState = value
                        if value == .started, self.startPreviewWhenReady {
                            self.startPreviewWhenReady = false
                            Task { await self.startPreview() }
                        }
                        print("[ChessLens glasses] Session=\(value.description)")
                        self.cleanupTerminalSessionIfNeeded()
                    }
                },
                newSession.errorPublisher.listen { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard self?.sessionGeneration == generation else { return }
                        print("[ChessLens glasses] Session error=\(Self.sessionErrorCode(value))")
                        self?.error = value.localizedDescription
                    }
                }
            ]
            guard selector.activeDevice == newSession.deviceId else { throw DeviceSessionError.noEligibleDevice }
            sessionState = .starting
            print("[ChessLens glasses] Starting session; selector eligible=true")
            try newSession.start()
        } catch {
            if let sessionError = error as? DeviceSessionError {
                print("[ChessLens glasses] Session start error=\(Self.sessionErrorCode(sessionError))")
            }
            self.error = error.localizedDescription
            guard session != nil else { sessionState = .stopped; return }
            // Block a new start synchronously: an unscoped deferred endSession()
            // could otherwise stop a later successful retry.
            isEndingSession = true
            Task { [weak self] in
                guard let self else { return }
                defer { self.isEndingSession = false; self.cleanupTerminalSessionIfNeeded() }
                do { try await self.stopSessionResources() }
                catch { print("[ChessLens glasses] Failed-start cleanup is still pending") }
            }
        }
    }

    private static func sessionErrorCode(_ value: DeviceSessionError) -> String {
        switch value {
        case .noEligibleDevice: return "noEligibleDevice"
        case .sessionAlreadyStopped: return "sessionAlreadyStopped"
        case .sessionAlreadyExists: return "sessionAlreadyExists"
        case .sessionIdle: return "sessionIdle"
        case .capabilityAlreadyActive: return "capabilityAlreadyActive"
        case .capabilityNotFound: return "capabilityNotFound"
        case .unexpectedError: return "unexpectedError"
        case .thermalCritical: return "thermalCritical"
        case .thermalEmergency: return "thermalEmergency"
        case .peakPowerShutdown: return "peakPowerShutdown"
        case .batteryCritical: return "batteryCritical"
        case .datAppOnTheGlassesUpdateRequired: return "datAppOnTheGlassesUpdateRequired"
        case .dwaUnavailable: return "dwaUnavailable"
        case .insufficientSDKVersion: return "insufficientSDKVersion"
        case .dwaOutOfStuRange: return "dwaOutOfStuRange"
        @unknown default: return "unknown"
        }
    }

    private func cleanupTerminalSessionIfNeeded() {
        guard !isStopping, !isEndingSession, let active = session, active.state == .stopped else { return }
        guard camera != nil else { releaseSessionResources(); return }
        // A terminal parent event does not prove the camera child has stopped.
        // Preserve its reference until the same bounded shutdown used by speech
        // has observed both the stream and camera resource in .stopped.
        let generation = sessionGeneration
        isEndingSession = true
        terminalCleanupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isEndingSession = false; self.terminalCleanupTask = nil }
            do {
                try await self.stopPreview()
                guard self.sessionGeneration == generation, self.session === active,
                      active.state == .stopped else { return }
                self.releaseSessionResources()
            } catch {
                // Keep resources for an explicit End session retry, and preserve
                // any SDK error that explains the original terminal event.
                if self.error == nil { self.error = error.localizedDescription }
            }
        }
    }

    private func releaseCameraResources() {
        captureTimeout?.cancel()
        if let waiter = photoWaiter {
            photoWaiter = nil
            waiter.resume(returning: nil)
        }
        capturePending = false
        camera?.stop()
        camera = nil
        cameraGeneration = UUID()
        let tokens = cameraTokens
        cameraTokens.removeAll()
        Task { for token in tokens { await token.cancel() } }
        streamState = .stopped
        preview.image = nil
        hasReceivedPreviewFrame = false
    }

    private func releaseSessionResources() {
        releaseCameraResources()
        session = nil
        sessionState = .stopped
        let tokens = sessionTokens
        sessionTokens.removeAll()
        Task { for token in tokens { await token.cancel() } }
        // Keep this generation until the next start so an already queued SDK
        // one-shot error still reaches the alert after the terminal state.
        print("[ChessLens glasses] Terminal session resources released")
    }

    func startPreview() async {
        guard canStartPreview, let session, let wearables else { return }
        isStartingPreview = true
        defer { isStartingPreview = false }
        let activeGeneration = sessionGeneration
        do {
            guard try await wearables.checkPermissionStatus(.camera) == .granted else {
                throw LensError.message("Tap ‘Allow camera in Meta AI’, approve access, then start the preview again.")
            }
            print("[ChessLens glasses] Camera permission granted")
            guard activeGeneration == sessionGeneration, self.session === session,
                  session.state == .started, camera == nil, !isStopping, !isEndingSession else { return }
            guard let attached = try session.addCamera(config: StreamConfiguration(videoCodec: .raw, resolution: .high, frameRate: 7)) else {
                throw LensError.message("Wait until the glasses session has started, then try preview again.")
            }
            camera = attached
            hasReceivedPreviewFrame = false
            let generation = UUID()
            cameraGeneration = generation
            let stream = attached.stream
            streamState = stream.state
            print("[ChessLens glasses] Camera attached; resource=\(String(describing: attached.state)); preview=\(String(describing: stream.state))")
            cameraTokens = [
                attached.statePublisher.listen { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard self?.cameraGeneration == generation else { return }
                        print("[ChessLens glasses] Camera resource=\(String(describing: value))")
                    }
                },
                stream.statePublisher.listen { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard self?.cameraGeneration == generation else { return }
                        self?.streamState = value
                        print("[ChessLens glasses] Preview=\(String(describing: value))")
                    }
                },
                stream.videoFramePublisher.listen { [weak self] frame in
                    // Decode off the main thread; only hand the finished image to the UI.
                    let decoded = frame.makeUIImage().map { ImageBox(image: $0) }
                    Task { @MainActor [weak self] in
                        guard self?.cameraGeneration == generation else { return }
                        guard let self else { return }
                        let image = decoded?.image
                        self.preview.image = image
                        if let image { self.onFrame?(image) }
                        if !self.hasReceivedPreviewFrame {
                            self.hasReceivedPreviewFrame = true
                            print("[ChessLens glasses] First camera frame; image decoded=\(image != nil)")
                        }
                    }
                },
                stream.photoDataPublisher.listen { [weak self] photo in
                    Task { @MainActor [weak self] in
                        guard let self, self.cameraGeneration == generation, self.capturePending else { return }
                        self.captureTimeout?.cancel()
                        self.capturePending = false
                        if let waiter = self.photoWaiter {
                            self.photoWaiter = nil
                            waiter.resume(returning: photo.data)
                        } else {
                            self.onCapture?(photo.data)
                        }
                    }
                },
                stream.errorPublisher.listen { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.cameraGeneration == generation else { return }
                        self.capturePending = false
                        self.captureTimeout?.cancel()
                        self.error = value.localizedDescription
                        print("[ChessLens glasses] Preview error=\(Self.streamErrorCode(value))")
                    }
                }
            ]
            print("[ChessLens glasses] Starting preview: raw/high/7fps")
            stream.start()
        } catch {
            print("[ChessLens glasses] Preview setup failed")
            self.error = error.localizedDescription
        }
    }

    private static func streamErrorCode(_ value: StreamError) -> String {
        switch value {
        case .internalError: return "internalError"
        case .deviceNotFound: return "deviceNotFound"
        case .deviceNotConnected: return "deviceNotConnected"
        case .timeout: return "timeout"
        case .videoStreamingError: return "videoStreamingError"
        case .audioStreamingError: return "audioStreamingError"
        case .permissionDenied: return "permissionDenied"
        case .hingesClosed: return "hingesClosed"
        case .thermalHot: return "thermalHot"
        case .batteryLow: return "batteryLow"
        case .peakPowerLimit: return "peakPowerLimit"
        case .photoCaptureFailed: return "photoCaptureFailed"
        @unknown default: return "unknown"
        }
    }

    func capture() {
        guard canCapture, let stream = camera?.stream else { return }
        capturePending = true
        guard stream.capturePhoto(format: .jpeg) else {
            capturePending = false
            error = "The glasses could not start a photo capture. Wait for preview, then retry."
            return
        }
        captureTimeout?.cancel()
        captureTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self, self.capturePending else { return }
            self.capturePending = false
            self.error = "Photo capture timed out. Stop and restart the preview before trying again."
        }
    }

    /// Takes a full-resolution photo and returns it directly (used by Live on real boards).
    func takePhoto() async -> Data? {
        guard canCapture, photoWaiter == nil, let stream = camera?.stream else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            photoWaiter = continuation
            capturePending = true
            guard stream.capturePhoto(format: .jpeg) else {
                capturePending = false
                photoWaiter = nil
                continuation.resume(returning: nil)
                return
            }
            captureTimeout?.cancel()
            captureTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, let self, let waiter = self.photoWaiter else { return }
                self.photoWaiter = nil
                self.capturePending = false
                waiter.resume(returning: nil)
            }
        }
    }

    /// Wait for the SDK to report stopped before speech can use audio playback.
    func stopPreview() async throws {
        guard !isStopping else { throw LensError.message("The camera is still stopping. Try again in a moment.") }
        guard let camera else { return }
        isStopping = true
        defer { isStopping = false; cleanupTerminalSessionIfNeeded() }
        captureTimeout?.cancel()
        capturePending = false
        let stream = camera.stream
        stream.stop()
        for _ in 0..<100 {
            if stream.state == .stopped { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard stream.state == .stopped else {
            throw LensError.message("The glasses camera has not stopped yet. End the session before speaking.")
        }
        camera.stop()
        for _ in 0..<100 {
            if camera.state == .stopped { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard camera.state == .stopped else {
            throw LensError.message("The camera resource has not stopped yet. End the session and retry.")
        }
        releaseCameraResources()
    }

    func endSessionForPlayback() async throws {
        guard !isEndingSession else { throw LensError.message("The glasses session is still ending. Try again in a moment.") }
        isEndingSession = true
        defer { isEndingSession = false; cleanupTerminalSessionIfNeeded() }
        try await stopSessionResources()
    }

    private func stopSessionResources() async throws {
        for _ in 0..<200 {
            if !isStopping { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !isStopping else { throw LensError.message("Camera shutdown is still in progress. Retry ending the session.") }
        try await stopPreview()
        guard let active = session else { return }
        active.stop()
        for _ in 0..<100 {
            if active.state == .stopped { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard active.state == .stopped else {
            throw LensError.message("The glasses session has not ended yet. Speech is paused until it stops.")
        }
        releaseSessionResources()
    }

    func endSession() async {
        do { try await endSessionForPlayback() }
        catch { self.error = error.localizedDescription }
    }
}


/// The latest camera frame from the glasses.
@MainActor
final class PreviewFeed: ObservableObject {
    @Published var image: UIImage?
}
