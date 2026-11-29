#if os(macOS)
import AppKit
import Foundation
import MappingCore

@MainActor enum CameraCalibrationSelfTest {
    static func run() -> Int32 {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ApertureCueCalibration-" + UUID().uuidString)
        let report = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("artifacts/local/camera-calibration/report.json")
        let started = ProcessInfo.processInfo.systemUptime
        var result: [String: Any] = ["hardwareVerification": false]
        var checks: [String] = []
        var problem: String?
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: folder) }
            let editor = EditorController()
            editor.timer?.invalidate()
            editor.window?.orderOut(nil)
            defer {
                editor.media.reset()
                editor.dirty = false
                editor.window?.close()
            }
            let mesh = folder.appendingPathComponent("Calibration.obj")
            try "v -1 -0.6 0\nv 1 -0.6 0\nv 0 1.1 0\nvt 0 0\nvt 1 0\nvt 0.5 1\nf 1/1 2/2 3/3\n"
                .write(to: mesh, atomically: true, encoding: .utf8)
            let reference = Camera3D(position: Point3(0.28, -0.12, 3.6), target: Point3(0, 0, 0.18), verticalFOV: 50, aspect: 1.5)
            let markers = [Point3(-1, -0.6, 0), Point3(1, -0.6, 0), Point3(0, 1.1, 0),
                           Point3(-0.48, 0.34, 0.8), Point3(0.57, -0.3, 0.49), Point3(0.21, 0.18, -0.72),
                           Point3(-0.83, 0.29, -0.37), Point3(0.82, 0.43, -0.35)]
            let pairs = try markers.map { point in
                guard let sample = try reference.project(point) else { throw SystemFailure(message: "Invalid reference landmark") }
                return CameraCalibrationPair(world: point, pixel: Point2(sample.x * 1200, sample.y * 800))
            }
            let landmarks = folder.appendingPathComponent("Landmarks.json")
            try JSONEncoder().encode(CameraCalibrationInput(width: 1200, height: 800, pairs: pairs)).write(to: landmarks)
            let texture = folder.appendingPathComponent("Red.png")
            try makeTexture(at: texture)
            let asset = MediaAsset(name: "Original calibration red", path: texture.path, kind: "image")
            editor.project = Project(name: "Original camera fit fixture", assets: [asset],
                                     surfaces: [Surface(name: "Hidden source", mediaID: asset.id, enabled: false)],
                                     outputs: [OutputConfig()])
            editor.reconcile()
            editor.refresh()
            let baseline = editor.project

            let projected = try OBJProjection.landmarks(landmarks).prepare(file: mesh, mediaID: asset.id)
            let manual = try OBJProjection.manual(reference).prepare(file: mesh, mediaID: asset.id)
            guard let fit = projected.fit else { throw SystemFailure(message: "Calibration did not return diagnostics") }
            try require(fit.pairCount == pairs.count && fit.rmsPixels < 0.00001 && fit.maxErrorPixels < 0.0001,
                        "Reference pixel residual exceeded tolerance")
            try require(projected.patches.count == 3 && manual.patches.count == 3 && manual.fit == nil,
                        "The two import workflows did not both create three patches")
            for (a, b) in zip(projected.patches, manual.patches) {
                try require(a.input == b.input && a.mediaID == asset.id, "Calibration lost the imported UV or media reference")
                for (p, q) in zip(a.output, b.output) {
                    try require(hypot(p.x - q.x, p.y - q.y) < 0.0000001, "Fitted geometry diverged from the reference camera")
                }
            }
            checks.append("Both file-based import paths preserve UV and project against the known camera")
            result["rmsPixels"] = fit.rmsPixels
            result["maximumErrorPixels"] = fit.maxErrorPixels
            result["landmarkCount"] = fit.pairCount

            let invalid = folder.appendingPathComponent("Bad.json")
            try Data("{\"pairs\":[]}".utf8).write(to: invalid)
            let invalidDecode = Result { try OBJProjection.landmarks(invalid).prepare(file: mesh, mediaID: nil) }
            try require((try? invalidDecode.get()) == nil && editor.project == baseline && !editor.history.canUndo,
                        "An invalid input changed the editor")
            checks.append("The importer rejects malformed landmarks without a project edit")

            try editor.applyOBJProjection(projected)
            let baked = editor.project
            try require(baked.surfaces.count == 4 && editor.selectedID == projected.patches.first?.id && editor.history.canUndo,
                        "Calibrated import did not select and record its new patches")
            editor.undoEdit()
            try require(editor.project == baseline, "One Undo did not restore the project")
            editor.redoEdit()
            try require(editor.project == baked, "Redo did not restore the calibrated patches")
            checks.append("All calibrated patches are one editor transaction with Undo and Redo")

            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while editor.media.texture(for: asset.id) == nil && ProcessInfo.processInfo.systemUptime < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            editor.updateRender()
            guard let center = try reference.project(Point3(0, -0.05, 0)),
                  let image = editor.renderer.snapshot(width: 96, height: 64), let pixels = image.bitmapData else {
                throw SystemFailure(message: "Could not render the calibrated output with Metal")
            }
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                let offset = y * image.bytesPerRow + x * 4
                return Array(UnsafeBufferPointer(start: pixels + offset, count: 4))
            }
            let inside = pixel(Int(center.x * 96), Int(center.y * 64))
            let outside = pixel(2, 2)
            try require(inside == [255, 0, 0, 255] && outside == [0, 0, 0, 255],
                        "Unexpected pixels in calibrated geometry: \(inside), \(outside)")
            result["metalSamplesRGBA"] = [inside, outside]
            result["metalOutputSize"] = [96, 64]
            checks.append("Production Metal draws the assigned image at the calibrated position")

            let saved = folder.appendingPathComponent("Calibration.aperturecue.json")
            editor.saveTo(saved)
            try fm.removeItem(at: landmarks)
            try fm.removeItem(at: mesh)
            editor.openProject(saved)
            try require(editor.project == baked && !editor.dirty, "Saved project did not retain its editable calibrated patches")
            checks.append("Save and Open preserve the baked edit without the original model and landmarks")
        } catch {
            problem = error.localizedDescription
        }
        result["passed"] = problem == nil
        result["checkCount"] = checks.count
        result["checks"] = checks
        result["elapsedSeconds"] = ProcessInfo.processInfo.systemUptime - started
        result["timestampUTC"] = ISO8601DateFormatter().string(from: Date())
        if let problem { result["failure"] = problem; fputs("FAIL Camera calibration: \(problem)\n", stderr) }
        do {
            try fm.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: report)
        } catch {
            fputs("Calibration report failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
        for check in checks { print("PASS Camera calibration: " + check) }
        return problem == nil ? 0 : 1
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ failure: String) throws {
        guard condition() else { throw SystemFailure(message: failure) }
    }

    private static func makeTexture(at url: URL) throws {
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 16, bitsPerPixel: 32),
              let pixels = image.bitmapData else { throw SystemFailure(message: "Could not make original calibration texture") }
        for offset in stride(from: 0, to: 64, by: 4) {
            pixels[offset] = 255
            pixels[offset + 1] = 0
            pixels[offset + 2] = 0
            pixels[offset + 3] = 255
        }
        guard let png = image.representation(using: .png, properties: [:]) else {
            throw SystemFailure(message: "Could not encode original calibration texture")
        }
        try png.write(to: url)
    }
}
#endif
