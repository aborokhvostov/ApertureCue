import Foundation

/// A grayscale camera sample timestamped in the same monotonic host clock as presentation.
public struct StructuredLightSample: Sendable {
    public let width: Int
    public let height: Int
    public let gray: Data
    public let hostTime: Double

    public init(width: Int, height: Int, gray: Data, hostTime: Double) {
        self.width = width
        self.height = height
        self.gray = gray
        self.hostTime = hostTime
    }
}

/// This sequence waits for each presented pattern, then accepts one settled camera sample.
/// The device adapters enforce their own deadlines. No capture stack is retained here.
public struct StructuredLightAcquisition: Sendable {
    public static let settlingRange = 0.0...5.0
    public static let timeoutRange = 0.05...30.0

    public let plan: StructuredLightPlan
    public let settlingSeconds: Double
    public let presentationTimeout: Double
    public let captureTimeout: Double

    public init(plan: StructuredLightPlan, settlingSeconds: Double,
                presentationTimeout: Double = 3, captureTimeout: Double = 4) throws {
        guard Self.settlingRange.contains(settlingSeconds) else {
            throw StructuredLightError.invalid("settling time must be between 0 and 5 seconds")
        }
        guard Self.timeoutRange.contains(presentationTimeout), Self.timeoutRange.contains(captureTimeout) else {
            throw StructuredLightError.invalid("presentation and camera timeouts must be between 0.05 and 30 seconds")
        }
        self.plan = plan
        self.settlingSeconds = settlingSeconds
        self.presentationTimeout = presentationTimeout
        self.captureTimeout = captureTimeout
    }

    /// `present` returns when the pattern's presentation timestamp is known.
    /// `capture` receives an inclusive earliest host timestamp and the time
    /// allowed for a camera sample after that timestamp. `accept` consumes a
    /// checked sample before any subsequent pattern is sent to the presenter.
    public func run(present: (Data, Double) async throws -> Double,
                    capture: (Double, Double) async throws -> StructuredLightSample,
                    accept: (StructuredLightFrame, StructuredLightSample) async throws -> Void) async throws {
        var previousCaptureTime = 0.0
        var captureSize: (width: Int, height: Int, bytes: Int)?
        for frame in plan.frames {
            try Task.checkCancellation()
            let presentedAt = try await present(plan.pattern(for: frame.index), presentationTimeout)
            try Task.checkCancellation()
            guard presentedAt.isFinite, presentedAt > previousCaptureTime else {
                throw StructuredLightError.invalid("missing or out-of-order display timestamp for \(frame.fileName)")
            }
            let cutoff = presentedAt + settlingSeconds
            guard cutoff.isFinite, settlingSeconds == 0 || cutoff > presentedAt else {
                throw StructuredLightError.invalid("settling time cannot be represented for \(frame.fileName)")
            }
            let sample = try await capture(cutoff, captureTimeout)
            try Task.checkCancellation()
            guard sample.hostTime.isFinite, sample.hostTime >= cutoff else {
                throw StructuredLightError.invalid("camera timestamp precedes the settled pattern or is missing for \(frame.fileName)")
            }
            if captureSize == nil {
                let bytes = try plan.validateCaptureSize(cameraWidth: sample.width, cameraHeight: sample.height)
                captureSize = (sample.width, sample.height, bytes)
            }
            guard let size = captureSize, sample.width == size.width, sample.height == size.height else {
                throw StructuredLightError.invalid("camera pixel dimensions changed at \(frame.fileName)")
            }
            guard sample.gray.count == size.bytes else {
                throw StructuredLightError.invalid("camera grayscale raster length does not match its dimensions at \(frame.fileName)")
            }
            try await accept(frame, sample)
            try Task.checkCancellation()
            previousCaptureTime = sample.hostTime
        }
    }
}
