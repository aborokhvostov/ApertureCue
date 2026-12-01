#if os(macOS)
import AppKit
import Foundation
import MappingCore
import QuartzCore

/// A normal AppKit window gives the visible display test a foreground entry
/// point even on hosts that ignore programmatic activation requests.
@MainActor final class StructuredLightPresentationTestHost: NSObject, NSApplicationDelegate {
    private let title: String
    private let run: @MainActor () async -> Int32
    private var window: NSWindow?
    private var started = false

    init(title: String, run: @escaping @MainActor () async -> Int32) {
        self.title = title
        self.run = run
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 110),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = title
        let button = ActionButton("Run test") { [weak self] in self?.start() }
        if let content = window.contentView { fill(stack([button]), in: content, inset: 22) }
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            let deadline = CACurrentMediaTime() + 60
            while !started && CACurrentMediaTime() < deadline {
                if NSApp.isActive && window.isKeyWindow { start(); return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if !started { start() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func start() {
        guard !started else { return }
        started = true
        Task { @MainActor in exit(await run()) }
    }
}

@MainActor enum StructuredLightLiveTest {
    static func runHardware(displayName: String, cameraNumber: Int, cellPixels: Int,
                            settlingMilliseconds: Int, parent: URL) async -> Int32 {
        do {
            let displays = ProjectionDisplay.connected.filter { $0.screen.localizedName == displayName }
            let cameras = StructuredLightCameras.choices()
            guard displays.count == 1, let display = displays.first,
                  cameraNumber > 0, cameras.indices.contains(cameraNumber - 1),
                  (0...5000).contains(settlingMilliseconds),
                  (try? parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw SystemFailure(message: "Specify a unique display name, a 1-based camera number, a settling time of 0…5000 ms and an existing output folder.")
            }
            let raster = try StructuredLightPresenter.raster(for: display)
            let grid = StructuredLightGrid(raster: try StructuredLightPlan(width: raster.width, height: raster.height), cellPixels: cellPixels)
            _ = try grid.makePlan()
            var session: StructuredLightLiveSession?
            return await withCheckedContinuation { result in
                session = StructuredLightLiveSession(displayID: display.id, cameraID: cameras[cameraNumber - 1].id,
                    grid: grid, settlingSeconds: Double(settlingMilliseconds) / 1000, parent: parent) { outcome in
                    session = nil
                    switch outcome {
                    case .success(let export):
                        let valid = export.summary?.valid ?? 0
                        print("Scanner completed \(export.frameCount) frames and mapped \(valid) camera pixels.")
                        print(export.folder.path)
                        result.resume(returning: valid > 0 ? 0 : 1)
                    case .failure(let error):
                        fputs("\(error.localizedDescription)\n", stderr)
                        result.resume(returning: 1)
                    }
                }
                session?.start()
            }
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private struct SimulatedDevice {
        private(set) var presentCount = 0
        private(set) var pixels: Data = Data()
        private(set) var presentedTime = 0.0

        mutating func show(_ pixels: Data) -> Double {
            self.pixels = pixels
            presentedTime = 20 + 0.6 * Double(presentCount)
            presentCount += 1
            return presentedTime
        }
    }

    static func run() async -> Int32 {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ApertureCueScannerSync-" + UUID().uuidString, isDirectory: true)
        let started = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var metrics: [String: Any] = [:]
        var failure: String?
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: folder) }
            let grid = StructuredLightGrid(raster: try StructuredLightPlan(width: 129, height: 65), cellPixels: 32)
            let plan = try grid.makePlan()
            try require(plan.width == 5 && plan.height == 3, "Partial cells at raster edges were lost")
            let mapping = [14, 13, 12, 11, 9, 8, 7, 6, 4, 3, 2, 1]
            var mock = SimulatedDevice()
            var cleanupCount = 0
            var progress: [Int] = []
            let exported = try await StructuredLightLiveScan.run(plan: plan, grid: grid, settlingSeconds: 0.25, parent: folder,
                present: { pixels, timeout in
                    try require(timeout == 3, "Unexpected presentation timeout")
                    try require(mock.presentCount == progress.count, "A later pattern was shown before the preceding capture was saved")
                    return mock.show(pixels)
                }, capture: { cutoff, timeout in
                    try require(timeout == 4 && abs(cutoff - mock.presentedTime - 0.25) < 1e-8, "The camera cutoff was not derived from actual presentation")
                    let camera = Data(mapping.map { mock.pixels[$0] == 0 ? UInt8(30) : UInt8(215) })
                    return StructuredLightSample(width: 4, height: 3, gray: camera, hostTime: cutoff + 0.13)
                }, captureFinished: { cleanupCount += 1 }, progress: { progress.append($0) })
            try require(cleanupCount == 1 && progress == Array(1...plan.frameCount) && exported.summary?.valid == mapping.count,
                        "Live capture did not close exactly once or report every completed frame")
            let raw = exported.folder.deletingLastPathComponent()
            let manifest = try JSONDecoder().decode(StructuredLightFiles.Manifest.self,
                from: Data(contentsOf: raw.appendingPathComponent(StructuredLightFiles.manifestName)))
            let map = try JSONDecoder().decode(StructuredLightFiles.MapFile.self,
                from: Data(contentsOf: exported.folder.appendingPathComponent(StructuredLightFiles.mapName)))
            let packed = map.coordinates.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                stride(from: 0, to: bytes.count, by: 4).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)) }
            }
            try require(manifest.frames == plan.frames.map(\.fileName) && packed == mapping.map { UInt32($0 + 1) },
                        "The automatic file path did not reproduce the independent camera map")
            checks.append("Software-timestamped automatic acquisition saves each frame before advancing and emits the expected nonidentity map")
            try require(manifest.version == 2 && manifest.grid == grid && map.version == 2 && map.grid == grid &&
                        map.projectorWidth == 5 && map.projectorHeight == 3 && map.thresholds == grid.automaticThresholds &&
                        map.thresholds.maximumPairDeviation == 128, "Capture plan and map lost their physical projector grid or thresholds")
            let replay = try StructuredLightFiles.decodeCaptures(in: raw, thresholds: .init())
            let replayMap = try JSONDecoder().decode(StructuredLightFiles.MapFile.self,
                from: Data(contentsOf: replay.folder.appendingPathComponent(StructuredLightFiles.mapName)))
            try require(replayMap.grid == grid && replayMap.coordinates == map.coordinates && replayMap.thresholds == .init(),
                        "Offline re-decode did not preserve the grid or use the requested thresholds")
            checks.append("Coarse capture and re-decode preserve physical raster, clipped cells, logical coordinates and decoder thresholds")
            let timing = try JSONDecoder().decode(StructuredLightLiveScan.Timing.self,
                from: Data(contentsOf: raw.appendingPathComponent("timing.json")))
            try require(timing.cameraWidth == 4 && timing.cameraHeight == 3 && timing.settlingSeconds == 0.25,
                        "Timing record did not describe the capture")
            try require(timing.frames.map(\.frame) == manifest.frames, "Timing and PNG sequence order differ")
            for (index, item) in timing.frames.enumerated() {
                try require(abs(item.presentedSeconds - Double(index) * 0.6) < 1e-8 &&
                            abs(item.cutoffSeconds - item.presentedSeconds - 0.25) < 1e-8 &&
                            abs(item.capturedSeconds - item.cutoffSeconds - 0.13) < 1e-8,
                            "Timing record admitted a pre-settle frame or had the wrong clock origin")
            }
            metrics = ["patterns": plan.frameCount, "matchedCameraPixels": mapping.count, "simulatedSettlingSeconds": 0.25,
                       "simulatedAdditionalFrameDelaySeconds": 0.13]
            checks.append("Timing JSON records presentation, eligibility cutoff and accepted camera timestamp for every PNG")

            let faultFolder = folder.appendingPathComponent("Fault", isDirectory: true)
            try manager.createDirectory(at: faultFolder, withIntermediateDirectories: false)
            var failing = SimulatedDevice()
            var failedCleanup = 0
            var written = 0
            var rejected = false
            do {
                _ = try await StructuredLightLiveScan.run(plan: plan, settlingSeconds: 0.25, parent: faultFolder,
                    present: { pixels, _ in failing.show(pixels) }, capture: { cutoff, _ in
                        let lag = failing.presentCount == 1 ? 0.1 : -0.01
                        return StructuredLightSample(width: 2, height: 2, gray: Data(repeating: 100, count: 4), hostTime: cutoff + lag)
                    }, captureFinished: { failedCleanup += 1 }, progress: { written = $0 })
            } catch { rejected = error.localizedDescription.contains("precedes the settled pattern") }
            let faultFiles = try manager.contentsOfDirectory(atPath: faultFolder.path)
            try require(rejected && failedCleanup == 1 && written == 1 && failing.presentCount == 2 && faultFiles.isEmpty,
                        "A stale sample advanced the sequence, or left a partial capture on disk")
            checks.append("A stale second sample stops presentation, invokes cleanup once and removes the staged capture")

            var cancelling = SimulatedDevice()
            var awaiting = false
            var cancelledCleanup = 0
            let task = Task { @MainActor in
                try await StructuredLightLiveScan.run(plan: plan, settlingSeconds: 0, parent: faultFolder,
                    present: { pixels, _ in cancelling.show(pixels) }, capture: { _, _ in
                        awaiting = true
                        try await Task.sleep(nanoseconds: 4_000_000_000)
                        throw SystemFailure(message: "Cancellation did not stop the pending sample")
                    }, captureFinished: { cancelledCleanup += 1 }, progress: { _ in })
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while !awaiting && ProcessInfo.processInfo.systemUptime < deadline { await Task.yield() }
            task.cancel()
            var didCancel = false
            do { _ = try await task.value }
            catch is CancellationError { didCancel = true }
            let cancelledFiles = try manager.contentsOfDirectory(atPath: faultFolder.path)
            try require(awaiting && didCancel && cancelledCleanup == 1 && cancelling.presentCount == 1 && cancelledFiles.isEmpty,
                        "Cancelling while waiting for the camera did not clean up the session and staged folder")
            checks.append("Cancellation while the camera is waiting stops the session without publishing files")
        } catch { failure = error.localizedDescription }
        return report(directory: "structured-light-live", started: started, checks: checks, metrics: metrics, failure: failure)
    }

    static func runPresenter(reportRoot: URL?) async -> Int32 {
        let started = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var metrics: [String: Any] = [:]
        var failure: String?
        do {
            guard let display = ProjectionDisplay.connected.first(where: { (try? StructuredLightPresenter.raster(for: $0)) != nil }) else {
                throw SystemFailure(message: "A usable display is required for the Metal presentation test")
            }
            let raster = try StructuredLightPresenter.raster(for: display)
            let grid = StructuredLightGrid(raster: try StructuredLightPlan(width: raster.width, height: raster.height), cellPixels: 32)
            let plan = try grid.makePlan()
            var cancelled = false
            let presenter = try StructuredLightPresenter(display: display, grid: grid) { cancelled = true }
            defer { presenter.stop() }
            let first = try await presenter.present(try plan.pattern(for: 2), timeout: 3)
            try await Task.sleep(nanoseconds: 120_000_000)
            let second = try await presenter.present(try plan.pattern(for: 3), timeout: 3)
            try require(!cancelled && first > 0 && second > first && abs(CACurrentMediaTime() - second) < 3,
                        "The dedicated Metal window did not return two increasing host-clock presentation timestamps")
            presenter.stop()
            try require(!cancelled, "Programmatic close rang the cancellation callback")
            checks.append("Pixel-sized Metal window presented two grayscale rasters with increasing drawable timestamps and closed cleanly")
            metrics = ["displayRaster": [raster.width, raster.height], "displayTimestampDeltaSeconds": second - first,
                       "projectorCellPixels": grid.cellPixels, "grid": [plan.width, plan.height],
                       "scope": "Two visible application drawables; no camera, optical sensor or physical projector"]
        } catch { failure = error.localizedDescription }
        return report(directory: "structured-light-presenter", started: started, checks: checks, metrics: metrics, failure: failure, root: reportRoot)
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw SystemFailure(message: message) }
    }

    private static func report(directory: String, started: Double, checks: [String], metrics: [String: Any], failure: String?, root: URL? = nil) -> Int32 {
        var result: [String: Any] = ["checkCount": checks.count, "checks": checks, "metrics": metrics, "passed": failure == nil,
                                     "hardwareVerification": false, "elapsedSeconds": ProcessInfo.processInfo.systemUptime - started,
                                     "timestampUTC": ISO8601DateFormatter().string(from: Date())]
        if let failure { result["failure"] = failure; fputs("FAIL \(directory): \(failure)\n", stderr) }
        do {
            let current = root ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let folder = current.appendingPathComponent("artifacts/local/\(directory)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("report.json"))
        } catch { fputs("Structured light report error: \(error.localizedDescription)\n", stderr); return 1 }
        for check in checks { print("PASS \(directory): \(check)") }
        return failure == nil ? 0 : 1
    }
}
#endif
