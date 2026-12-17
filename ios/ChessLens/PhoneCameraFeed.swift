import AVFoundation
import UIKit
import CoreImage

/// iPhone-only mode: the back camera on a stand next to the board feeds the same recognition as the glasses.
@MainActor
final class PhoneCameraFeed: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var running = false
    @Published var error: String?
    /// Small live picture for the camera card (same type the glasses use).
    let preview = PreviewFeed()
    /// Called on the main thread with every frame (about 7 a second); recognition takes what it can.
    var onFrame: ((UIImage) -> Void)?
    private(set) var latest: UIImage?

    nonisolated(unsafe) private let session = AVCaptureSession()
    nonisolated private let queue = DispatchQueue(label: "ChessLens.phoneCamera")
    nonisolated(unsafe) private let context = CIContext()
    nonisolated(unsafe) private var configured = false
    nonisolated(unsafe) private var lastFrame = Date.distantPast

    func start() {
        Task {
            let allowed: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: allowed = true
            case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
            default: allowed = false
            }
            guard allowed else { error = "Allow camera access for ChessLens in iPhone Settings."; return }
            queue.async { [self] in
                if !configured { configure() }
                guard configured else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.error = "The iPhone camera could not be started." } }
                    return
                }
                session.startRunning()
                let ok = session.isRunning
                DispatchQueue.main.async { MainActor.assumeIsolated { self.running = ok } }
            }
        }
    }

    func stop() {
        running = false
        preview.image = nil
        latest = nil
        queue.async { [self] in session.stopRunning() }
    }

    /// Runs on `queue`.
    nonisolated private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080
        // The ultra-wide lens fits the whole board from a short stand; fall back to the normal lens.
        let device = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration(); return
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { session.commitConfiguration(); return }
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90   // portrait, like a photo taken holding the phone upright
        }
        session.commitConfiguration()
        configured = true
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastFrame) > 0.14, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        let image = CIImage(cvPixelBuffer: buffer)
        guard let cg = context.createCGImage(image, from: image.extent) else { return }
        let frame = UIImage(cgImage: cg)
        nonisolated(unsafe) let box = frame
        DispatchQueue.main.async { [self] in
            let frame = box
            MainActor.assumeIsolated {
                preview.image = frame
                latest = frame
                onFrame?(frame)
            }
        }
    }
}
