#if os(macOS)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import MappingCore

struct ScannerCameraChoice {
    let id: String
    let name: String
}

enum StructuredLightCameras {
    static func choices() -> [ScannerCameraChoice] {
        MediaPool.availableCameras().map { ScannerCameraChoice(id: $0.id, name: $0.name) }
    }

    static func authorize() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .video) { return }
        default:
            break
        }
        throw SystemFailure(message: "Camera access is unavailable. Check System Settings → Privacy & Security → Camera.")
    }
}

struct ScannerCapturedFrame: Sendable {
    let width: Int
    let height: Int
    let gray: Data
    let hostTime: Double
}

/// A single scan owns an AVFoundation session. The worker serializes AV operations
/// and callbacks, while the lock lets cancellation and deadlines complete even
/// when AVFoundation is still inside startRunning or delivering a frame.
final class StructuredLightCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private struct Startup {
        let continuation: CheckedContinuation<Void, Error>
        let timer: DispatchSourceTimer
    }

    private enum Phase {
        case idle
        case starting(Startup)
        case running
        case stopped(Error)
    }

    private struct Capture {
        let id: UUID
        let cutoff: Double
        let continuation: CheckedContinuation<ScannerCapturedFrame, Error>
        let timer: DispatchSourceTimer
    }

    private struct CameraModes {
        let exposure: AVCaptureDevice.ExposureMode?
        let whiteBalance: AVCaptureDevice.WhiteBalanceMode?
        let focus: AVCaptureDevice.FocusMode?

        init?(locking device: AVCaptureDevice) throws {
            let exposure = device.isExposureModeSupported(.locked) ? device.exposureMode : nil
            let whiteBalance = device.isWhiteBalanceModeSupported(.locked) ? device.whiteBalanceMode : nil
            let focus = device.isFocusModeSupported(.locked) ? device.focusMode : nil
            guard exposure != nil || whiteBalance != nil || focus != nil else { return nil }
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            self.exposure = exposure
            self.whiteBalance = whiteBalance
            self.focus = focus
            if exposure != nil { device.exposureMode = .locked }
            if whiteBalance != nil { device.whiteBalanceMode = .locked }
            if focus != nil { device.focusMode = .locked }
        }

        func restore(on device: AVCaptureDevice) {
            guard device.isConnected, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            if let exposure, device.isExposureModeSupported(exposure) { device.exposureMode = exposure }
            if let whiteBalance, device.isWhiteBalanceModeSupported(whiteBalance) { device.whiteBalanceMode = whiteBalance }
            if let focus, device.isFocusModeSupported(focus) { device.focusMode = focus }
        }
    }

    private let deviceID: String
    private let worker = DispatchQueue(label: "org.aperturecue.scanner-camera", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let lock = NSLock()
    private var phase = Phase.idle
    private var pending: Capture?

    // These members are accessed only on the worker queue during operation.
    private var device: AVCaptureDevice?
    private var output: AVCaptureVideoDataOutput?
    private var observers: [NSObjectProtocol] = []
    private var modes: CameraModes?
    private var warmupStarted: Double?
    private var lastSampleTime: Double?

    init(deviceID: String) { self.deviceID = deviceID }

    func start() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard case .idle = phase else {
                    let error = unavailableError()
                    lock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                let timer = deadline(after: 8) { [weak self] in
                    self?.failStartup(SystemFailure(message: "The camera did not deliver synchronized frames within 8 seconds."))
                }
                phase = .starting(Startup(continuation: continuation, timer: timer))
                lock.unlock()
                worker.async { self.configure() }
            }
        } onCancel: {
            self.finish(CancellationError())
        }
    }

    func capture(after hostTime: Double, timeout: Double) async throws -> ScannerCapturedFrame {
        let remaining = hostTime - CMClockGetTime(CMClockGetHostTimeClock()).seconds
        guard hostTime.isFinite, remaining.isFinite, remaining <= 10,
              timeout.isFinite, timeout > 0, timeout <= 30 else {
            throw SystemFailure(message: "Camera cutoff or capture timeout is outside the scanner timing range.")
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard case .running = phase, pending == nil else {
                    let error = unavailableError()
                    lock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                let timer = deadline(after: max(0, remaining) + timeout) { [weak self] in
                    self?.completeCapture(id, with: .failure(SystemFailure(message: "No fresh synchronized camera frame arrived before the timeout.")))
                }
                pending = Capture(id: id, cutoff: hostTime, continuation: continuation, timer: timer)
                lock.unlock()
            }
        } onCancel: {
            self.completeCapture(id, with: .failure(CancellationError()))
        }
    }

    func stop() { finish(CancellationError()) }

    private func configure() {
        guard isStarting else { return }
        do {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                throw SystemFailure(message: "Camera access has not been granted.")
            }
            guard let device = AVCaptureDevice(uniqueID: deviceID), device.isConnected, device.hasMediaType(.video) else {
                throw SystemFailure(message: "The selected camera is no longer available.")
            }
            self.device = device
            try configureSession(on: device)
            observe(Notification.Name("AVCaptureDeviceWasDisconnectedNotification"), on: device, message: "The scan camera was disconnected.")
            observe(AVCaptureSession.wasInterruptedNotification, on: session, message: "The scan camera was interrupted.")
            observe(AVCaptureSession.runtimeErrorNotification, on: session, message: "The scan camera reported a runtime error.")
            observe(AVCaptureSession.didStopRunningNotification, on: session, message: "The scan camera stopped.")
            guard isStarting else { return }
            session.startRunning()
            if !session.isRunning {
                throw SystemFailure(message: "The scan camera could not start.")
            }
        } catch {
            finish(error)
        }
    }

    private func configureSession(on device: AVCaptureDevice) throws {
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        session.beginConfiguration()
        do {
            defer { session.commitConfiguration() }
            guard session.canAddInput(input) else { throw SystemFailure(message: "The selected scan camera cannot be attached.") }
            session.addInput(input)
            let presets: [AVCaptureSession.Preset] = [.hd1920x1080, .hd1280x720, .vga640x480, .medium]
            guard let preset = presets.first(where: { session.canSetSessionPreset($0) }) else {
                throw SystemFailure(message: "The scan camera does not support a bounded capture resolution.")
            }
            session.sessionPreset = preset
            guard session.canAddOutput(output) else { throw SystemFailure(message: "The scan camera has no supported video output.") }
            session.addOutput(output)
        }
        guard output.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_32BGRA) else {
            throw SystemFailure(message: "The scan camera cannot deliver BGRA frames.")
        }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        output.setSampleBufferDelegate(self, queue: worker)
        self.output = output
    }

    private func observe(_ name: Notification.Name, on object: AnyObject, message: String) {
        let token = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] note in
            let detail = (note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription
            self?.finish(SystemFailure(message: detail.map { message + " " + $0 } ?? message))
        }
        observers.append(token)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard CMSampleBufferDataIsReady(sampleBuffer), let clock = session.synchronizationClock else { return }
        let timestamp = sampleBuffer.presentationTimeStamp
        guard timestamp.isNumeric else { return }
        let hostClock = CMClockGetHostTimeClock()
        let hostTime = clock.convertTime(timestamp, to: hostClock).seconds
        let age = CMClockGetTime(hostClock).seconds - hostTime
        guard hostTime.isFinite, (-0.05...1).contains(age), hostTime > (lastSampleTime ?? -.infinity) else { return }
        let observedInterval = lastSampleTime.map { hostTime - $0 } ?? 0
        lastSampleTime = hostTime
        if isStarting {
            warmUp(at: hostTime)
            return
        }
        guard let request = waitingCapture() else { return }
        // macOS does not publish a per-frame exposure duration via AVCaptureDevice.
        // Give the exposure/readout a software pad after settling, based on the
        // cadence. This does not establish the optical phase of a particular rig.
        let reportedInterval = positiveDuration(sampleBuffer.duration.seconds)
        let configuredInterval = positiveDuration(device?.activeVideoMaxFrameDuration.seconds ?? 0)
        let pad = max(0.1, 2 * max(observedInterval, reportedInterval, configuredInterval))
        guard hostTime >= request.cutoff + pad, let buffer = sampleBuffer.imageBuffer else { return }
        completeCapture(request.id, with: Result { try Self.copyGray(buffer, hostTime: hostTime) })
    }

    private func warmUp(at time: Double) {
        guard let device else { return }
        guard let warmupStarted else { self.warmupStarted = time; return }
        let interval = time - warmupStarted
        let adjusting = device.isAdjustingExposure || device.isAdjustingWhiteBalance || device.isAdjustingFocus
        guard interval >= 0.6, !adjusting || interval >= 2 else { return }
        do {
            modes = try CameraModes(locking: device)
            completeStartup()
        } catch {
            finish(error)
        }
    }

    private func positiveDuration(_ time: Double) -> Double { time.isFinite && time > 0 ? time : 0 }

    private static func copyGray(_ buffer: CVPixelBuffer, hostTime: Double) throws -> ScannerCapturedFrame {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA, !CVPixelBufferIsPlanar(buffer),
              (1...StructuredLightPlan.maximumDimension).contains(width), (1...StructuredLightPlan.maximumDimension).contains(height),
              width * height <= StructuredLightPlan.maximumFramePixels, stride >= width * 4,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw SystemFailure(message: "Scan camera frame has unsupported dimensions, format, or pixel storage.")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer) else { throw SystemFailure(message: "Scan camera frame has no pixels.") }
        let source = bytes.assumingMemoryBound(to: UInt8.self)
        var gray = Data(count: width * height)
        gray.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
            let luma = target.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let row = source.advanced(by: y * stride)
                for x in 0..<width {
                    let offset = x * 4
                    let blue = 29 * Int(row[offset])
                    let green = 150 * Int(row[offset + 1])
                    let red = 77 * Int(row[offset + 2])
                    let weighted = red + green + blue + 128
                    luma[y * width + x] = UInt8(weighted / 256)
                }
            }
        }
        return ScannerCapturedFrame(width: width, height: height, gray: gray, hostTime: hostTime)
    }

    private var isStarting: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .starting = phase { return true }
        return false
    }

    /// Caller holds lock.
    private func unavailableError() -> Error {
        if case .stopped(let failure) = phase { return failure }
        return SystemFailure(message: "The scan camera is not ready or already has a pending operation.")
    }

    private func waitingCapture() -> Capture? {
        lock.lock()
        defer { lock.unlock() }
        return pending
    }

    private func deadline(after delay: Double, execute: @escaping @Sendable () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.setEventHandler(handler: execute)
        timer.schedule(deadline: .now() + delay)
        timer.activate()
        return timer
    }

    private func completeStartup() {
        lock.lock()
        guard case .starting(let startup) = phase else { lock.unlock(); return }
        phase = .running
        lock.unlock()
        startup.timer.cancel()
        startup.continuation.resume()
    }

    private func completeCapture(_ id: UUID, with result: Result<ScannerCapturedFrame, Error>) {
        lock.lock()
        guard let pending, pending.id == id else { lock.unlock(); return }
        self.pending = nil
        lock.unlock()
        pending.timer.cancel()
        pending.continuation.resume(with: result)
    }

    private func failStartup(_ error: Error) { finish(error, onlyIfStarting: true) }

    private func finish(_ error: Error, onlyIfStarting: Bool = false) {
        lock.lock()
        if case .stopped = phase { lock.unlock(); return }
        let startup: Startup?
        if case .starting(let value) = phase { startup = value } else { startup = nil }
        if onlyIfStarting, startup == nil { lock.unlock(); return }
        let pending = self.pending
        self.pending = nil
        phase = .stopped(error)
        lock.unlock()
        startup?.timer.cancel()
        startup?.continuation.resume(throwing: error)
        pending?.timer.cancel()
        pending?.continuation.resume(throwing: error)
        worker.async { self.releaseHardware() }
    }

    private func releaseHardware() {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        output?.setSampleBufferDelegate(nil, queue: nil)
        output = nil
        if session.isRunning { session.stopRunning() }
        if let device { modes?.restore(on: device) }
        modes = nil
        device = nil
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        let session = session, output = output, device = device, modes = modes
        worker.async {
            output?.setSampleBufferDelegate(nil, queue: nil)
            if session.isRunning { session.stopRunning() }
            if let device { modes?.restore(on: device) }
        }
    }
}
#endif
