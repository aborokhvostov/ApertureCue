#if os(macOS)
import Foundation
import MappingCore

/// Shared by the actual display/camera session and the native injected-device test.
@MainActor enum StructuredLightLiveScan {
    struct Receipt: Codable, Sendable {
        let frame: String
        let presentedSeconds: Double
        let cutoffSeconds: Double
        let capturedSeconds: Double
    }

    struct Timing: Codable, Sendable {
        var version = 1
        let settlingSeconds: Double
        let cameraWidth: Int
        let cameraHeight: Int
        let frames: [Receipt]
    }

    static func run(plan: StructuredLightPlan, grid: StructuredLightGrid? = nil, settlingSeconds: Double, parent: URL,
                    present: (Data, Double) async throws -> Double,
                    capture: (Double, Double) async throws -> StructuredLightSample,
                    captureFinished: () -> Void,
                    progress: (Int) -> Void) async throws -> StructuredLightFiles.Export {
        var finishedCapture = false
        func finishCapture() {
            guard !finishedCapture else { return }
            finishedCapture = true
            captureFinished()
        }
        defer { finishCapture() }
        if let grid {
            guard grid.cellPixels > 1, try grid.makePlan() == plan else {
                throw SystemFailure(message: "Scanner grid does not match the capture plan.")
            }
        }
        let acquisition = try StructuredLightAcquisition(plan: plan, settlingSeconds: settlingSeconds)
        let package = try await Task.detached(priority: .userInitiated) {
            try StructuredLightFiles.stagePackage(in: parent, prefix: "Scanner Capture")
        }.value
        defer { package.discard() }
        try Task.checkCancellation()
        var epoch: Double?
        var presented: Double = 0
        var cutoff: Double = 0
        var receipts: [Receipt] = []
        var width = 0, height = 0
        try await acquisition.run(present: { pixels, timeout in
            let time = try await present(pixels, timeout)
            if epoch == nil { epoch = time }
            presented = time
            return time
        }, capture: { notBefore, timeout in
            cutoff = notBefore
            return try await capture(notBefore, timeout)
        }, accept: { frame, sample in
            let url = package.staging.appendingPathComponent(frame.fileName)
            try await Task.detached(priority: .userInitiated) {
                try StructuredLightFiles.writePNG(sample.gray, width: sample.width, height: sample.height, components: 1, to: url)
            }.value
            guard let epoch else { throw SystemFailure(message: "Scanner presentation clock is unavailable.") }
            width = sample.width
            height = sample.height
            receipts.append(Receipt(frame: frame.fileName, presentedSeconds: presented - epoch,
                                    cutoffSeconds: cutoff - epoch, capturedSeconds: sample.hostTime - epoch))
            progress(receipts.count)
        })
        finishCapture()
        try Task.checkCancellation()
        let timing = Timing(settlingSeconds: settlingSeconds, cameraWidth: width, cameraHeight: height, frames: receipts)
        try await Task.detached(priority: .userInitiated) {
            try StructuredLightFiles.writeManifest(plan, grid: grid, to: package.staging)
            try StructuredLightFiles.encode(timing, to: package.staging.appendingPathComponent("timing.json"))
            try package.publish()
        }.value
        try Task.checkCancellation()
        do {
            return try await Task.detached(priority: .userInitiated) {
                try StructuredLightFiles.decodeCaptures(in: package.destination, thresholds: grid?.automaticThresholds ?? .init())
            }.value
        } catch {
            throw SystemFailure(message: "The captured PNGs were saved in \(package.destination.path). Map decoding failed. \(error.localizedDescription)")
        }
    }
}
#endif
