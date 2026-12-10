// CameraCapture — the Mac's camera, turned into a frame stream for a guest.
//
// One AVCaptureSession for the process; every running VM that has webcam
// sharing on gets the same frames (converted to YUY2, the format the Linux
// loopback device and the protocol carry). Nothing is captured until a VM's
// camera op starts sharing, and the session stops when the last target goes
// away. Frames are latest-wins: a guest that cannot keep up gets a lower
// frame rate, never a growing queue.
import AVFoundation
import CoreVideo
import Foundation

nonisolated final class CameraCaptureService: NSObject, @unchecked Sendable {
    static let shared = CameraCaptureService()

    static let width = 640
    static let height = 480
    static let fps = 30

    private static var bundleID: String { Bundle.main.bundleIdentifier ?? "dev.openvm.app" }

    private let lock = NSLock()
    private var session: AVCaptureSession?
    private var targets: [String: LiveGuest] = [:]
    private var inFlight = false
    private let frameQueue = DispatchQueue(label: "openvm.camera.frames", qos: .userInitiated)

    /// VMs currently receiving frames (for the list row's `webcam` flag).
    func isStreaming(_ uuid: String) -> Bool {
        lock.withLock { targets[uuid] != nil }
    }

    /// Camera permission, asked once. Throws in plain words when refused or
    /// when this Mac has no camera to give.
    func ensureAuthorized() throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return
        case .notDetermined:
            let gate = DispatchSemaphore(value: 0)
            var granted = false
            AVCaptureDevice.requestAccess(for: .video) { granted = $0; gate.signal() }
            _ = gate.wait(timeout: .now() + 10)
            guard granted else {
                throw GuestBootError.failure(
                    "camera access was not granted. If openVM does not appear in System Settings "
                        + "▸ Privacy & Security ▸ Camera, run `tccutil reset Camera \(Self.bundleID)` "
                        + "in Terminal and try again")
            }
        case .denied, .restricted:
            // Denied with no Settings entry is a known orphaned-record state after
            // an ad-hoc re-sign: the reset command is the way out, macOS asks again.
            throw GuestBootError.failure(
                "camera access is denied for openVM. If openVM is not listed in System Settings "
                    + "▸ Privacy & Security ▸ Camera, run `tccutil reset Camera \(Self.bundleID)` "
                    + "in Terminal, then try again")
        @unknown default:
            throw GuestBootError.failure("camera access is unavailable")
        }
    }

    /// Starts (or joins) the capture session feeding this guest. The caller has
    /// already had the guest agent open its virtual device.
    func start(guest: LiveGuest) throws {
        try ensureAuthorized()
        lock.lock()
        defer { lock.unlock() }
        if session == nil {
            try buildSessionLocked()
        }
        targets[guest.uuid] = guest
        let session = self.session!
        frameQueue.async { if !session.isRunning { session.startRunning() } }
    }

    func stop(uuid: String) {
        lock.lock()
        targets[uuid] = nil
        let running = session?.isRunning ?? false
        let empty = targets.isEmpty
        let session = self.session
        lock.unlock()
        if empty, running {
            DispatchQueue.global(qos: .userInitiated).async { session?.stopRunning() }
        }
    }

    private func buildSessionLocked() throws {
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw GuestBootError.failure("this Mac has no camera")
        }
        let session = AVCaptureSession()
        session.sessionPreset = .vga640x480
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw GuestBootError.failure("could not open this Mac's camera")
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else {
            throw GuestBootError.failure("could not use this Mac's camera")
        }
        session.addOutput(output)
        self.session = session
    }

    /// BGRA → YUY2 (BT.601, integer), chroma shared per pixel pair.
    static func yuy2(from pixel: CVPixelBuffer) -> (width: Int, height: Int, data: Data)? {
        let width = CVPixelBufferGetWidth(pixel)
        let height = CVPixelBufferGetHeight(pixel)
        guard width >= 2, width % 2 == 0, height > 0,
            CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess,
            let base = CVPixelBufferGetBaseAddress(pixel)
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        var out = Data(count: width * height * 2)
        let src = base.assumingMemoryBound(to: UInt8.self)
        out.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self).baseAddress!
            var di = 0
            for y in 0..<height {
                let row = src.advanced(by: y * stride)
                var x = 0
                while x < width {
                    let r1 = Int(row[x * 4 + 2]), g1 = Int(row[x * 4 + 1]), b1 = Int(row[x * 4])
                    let r2 = Int(row[x * 4 + 6]), g2 = Int(row[x * 4 + 5]), b2 = Int(row[x * 4 + 4])
                    let y1 = (77 * r1 + 150 * g1 + 29 * b1) >> 8
                    let y2 = (77 * r2 + 150 * g2 + 29 * b2) >> 8
                    let r = (r1 + r2) / 2, g = (g1 + g2) / 2, b = (b1 + b2) / 2
                    let u = 128 + ((-43 * r - 85 * g + 128 * b) >> 8)
                    let v = 128 + ((157 * r - 131 * g - 26 * b) >> 8)
                    dst[di] = UInt8(clamping: y1)
                    dst[di + 1] = UInt8(clamping: u)
                    dst[di + 2] = UInt8(clamping: y2)
                    dst[di + 3] = UInt8(clamping: v)
                    di += 4
                    x += 2
                }
            }
        }
        return (width, height, out)
    }
}

extension CameraCaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let current: [String: LiveGuest] = lock.withLock { targets }
        guard !current.isEmpty,
            let pixel = CMSampleBufferGetImageBuffer(sampleBuffer),
            let frame = Self.yuy2(from: pixel)
        else { return }
        let busy: Bool = lock.withLock {
            if inFlight { return true }
            inFlight = true
            return false
        }
        guard !busy else { return }  // latest wins: drop, never queue up latency
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { lock.withLock { inFlight = false } }
            for (uuid, guest) in current {
                guard let live = liveVMs.peek(uuid), live.boot == guest.boot else {
                    stop(uuid: uuid)
                    continue
                }
                do {
                    try GuestChannel.cameraFrame(live, width: frame.width, height: frame.height, data: frame.data)
                } catch {
                    note("openvmd: camera frame to a guest failed: \(error)")
                    stop(uuid: uuid)
                }
            }
        }
    }
}
