#if os(macOS)
import AppKit
import Darwin
import Foundation
import MappingCore

@MainActor enum ExternalVideoSelfTest {
    static let artworkSize = [96, 64]
    private static let generatedBGRA: [UInt8] = [23, 92, 221, 255]
    private static let expectedRGBA: [UInt8] = [221, 92, 23, 255]
    private static let layoutBGRA: [[UInt8]] = [[24, 92, 222, 255], [212, 42, 24, 255]]
    private static let layoutRGBA: [[UInt8]] = [[222, 92, 24, 255], [24, 42, 212, 255]]

    private struct NDIFixture {
        let helper: URL
        let library: String
        let network: String
    }

    private enum Input {
        case local, layout, syphon(URL), ndi(NDIFixture)

        var reportName: String {
            switch self {
            case .local: return "external-video"
            case .layout: return "external-video-layout"
            case .syphon: return "syphon-loopback"
            case .ndi: return "ndi-loopback"
            }
        }

        var usesLayout: Bool {
            switch self {
            case .layout, .ndi: return true
            default: return false
            }
        }

        var isNDI: Bool {
            if case .ndi = self { return true }
            return false
        }
    }

    static func fixture() -> Project {
        let feed = MediaAsset(name: "Original external video", path: "demo-feed", kind: "external-video", loop: false, volume: 0)
        let picture = Surface(name: "External video", mediaID: feed.id,
                              output: [Point2(0.09, 0.15), Point2(0.68, 0.15), Point2(0.68, 0.85), Point2(0.09, 0.85)],
                              generator: "solid")
        let side = Surface(name: "Original comparison gradient",
                           output: [Point2(0.73, 0.15), Point2(0.91, 0.15), Point2(0.91, 0.85), Point2(0.73, 0.85)],
                           generator: "gradient")
        return Project(name: "ApertureCue External Video", assets: [feed], surfaces: [picture, side], outputs: [OutputConfig()])
    }

    static func publishDemo(arguments: [String]) -> Int32 {
        guard arguments.count == 4 || arguments.count == 5 else {
            fputs("Usage: --publish-demo-feed INBOX NAME [SECONDS]\n", stderr)
            return 2
        }
        do {
            let name = arguments[3]
            guard ExternalVideoFrame.isValidName(name) else { throw ProjectError.invalid("Invalid demo feed name") }
            let seconds = arguments.count == 5 ? Double(arguments[4]) ?? 0 : 30
            guard (0.5...3600).contains(seconds) else {
                throw ProjectError.invalid("Demo duration must be between 0.5 and 3600 seconds")
            }
            let root = try ExternalVideoInbox.verifyProducerDirectory(URL(fileURLWithPath: arguments[2]))
            let id = UUID()
            let fixture = arguments.count == 5 ? ProcessInfo.processInfo.environment["APERTURECUE_FRAME_FIXTURE"] : nil
            let layoutMarker = root.appendingPathComponent(".ndi-1.ready.next")
            let first = ProcessInfo.processInfo.systemUptime
            let width = artworkSize[0], height = artworkSize[1]
            var sequence: UInt64 = 0
            while ProcessInfo.processInfo.systemUptime - first < seconds, FileManager.default.fileExists(atPath: root.path) {
                sequence += 1
                var colors = generatedBGRA
                if fixture != "1" && fixture != "layout" {
                    colors[1] = UInt8(30 + (sequence % 30) * 6)
                    colors[0] = UInt8(199 - (sequence % 30) * 6)
                }
                var pixels = Data(capacity: width * height * 4)
                let swapped = fixture == "layout" &&
                    (try? ExternalVideoInbox.read(layoutMarker, maximumBytes: 1))?.bytes == Data([49])
                for row in 0..<height {
                    let half = row < height / 2 ? 0 : 1
                    let rowColor = fixture == "layout" ? layoutBGRA[swapped ? 1 - half : half] : colors
                    for _ in 0..<width { pixels.append(contentsOf: rowColor) }
                }
                let frame = try ExternalVideoFrame(producer: id, sequence: sequence, width: width, height: height, bgra: pixels)
                try ExternalVideoInbox.publish(frame, name: name, in: root)
                Thread.sleep(forTimeInterval: 1.0 / 20.0)
            }
            return 0
        } catch {
            fputs("Video producer: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func run(syphonHelper: URL? = nil) -> Int32 {
        run(input: syphonHelper.map(Input.syphon) ?? .local)
    }

    static func runLayout() -> Int32 { run(input: .layout) }

    static func runNDI(arguments: [String]) -> Int32 {
        guard arguments.count == 5,
              arguments[2].hasPrefix("/"), arguments[3].hasPrefix("/"),
              ["--loopback", "--test-network"].contains(arguments[4]) else {
            fputs("Usage: --ndi-loopback-test /absolute/helper /absolute/libndi.dylib --loopback|--test-network\n", stderr)
            return 2
        }
        let fixture = NDIFixture(helper: URL(fileURLWithPath: arguments[2]).standardizedFileURL,
                                 library: arguments[3], network: arguments[4])
        guard FileManager.default.isExecutableFile(atPath: fixture.helper.path),
              FileManager.default.isReadableFile(atPath: fixture.library) else {
            fputs("Provide a built aperturecue-ndi helper and an accessible NDI 6 runtime. https://ndi.video/\n", stderr)
            return 2
        }
        return run(input: .ndi(fixture))
    }

    private static func run(input: Input) -> Int32 {
        let modes = input.reportName
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("artifacts/local/" + modes)
        let start = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var failure: String?
        var samples: [[UInt8]] = []
        var measurements: [String: Double] = [:]
        do {
            _ = NSApplication.shared
            let editor = EditorController()
            editor.timer?.invalidate()
            defer { editor.externalVideo.stop(); editor.dirty = false; editor.window?.close() }
            let surface = Surface(name: "Only original video", output: Point2.unitQuad, generator: "checker")
            editor.project = Project(name: "Original bridge test", surfaces: [surface], outputs: [OutputConfig()])
            editor.selectedID = surface.id
            editor.reconcile()
            editor.refresh()
            let inbox = try editor.externalVideo.start()
            let feed = "original_fixture"
            let server = "ApertureCue-test-" + UUID().uuidString
            var processes: [Process] = []
            defer { processes.forEach(stop) }
            func launch(_ generation: Int) throws -> (Process, String?) {
                switch input {
                case .local, .layout:
                    let producer = try launchDemo(inbox: inbox, name: feed, layout: input.usesLayout)
                    processes.append(producer)
                    return (producer, nil)
                case .syphon(let helper):
                    let producer = try child(helper, ["original-fixture", server])
                    processes.append(producer)
                    return (producer, server)
                case .ndi(let fixture):
                    let ready = inbox.appendingPathComponent(".ndi-\(generation).ready")
                    let producer = try child(fixture.helper, [fixture.library, fixture.network, "test-send", server,
                                                               ready.path, "90"])
                    processes.append(producer)
                    var source: String?
                    let found = pump(12, editor) {
                        guard let data = try? ExternalVideoInbox.read(ready, maximumBytes: 1024),
                              let name = String(data: data.bytes, encoding: .utf8), name.hasSuffix("\n") else { return false }
                        let line = String(name.dropLast())
                        guard !line.isEmpty, !line.contains(where: { $0.isNewline || $0 == "\0" }) else { return false }
                        source = line
                        return true
                    }
                    try expect(found, "The NDI sender did not publish its SDK-reported source name")
                    return (producer, source)
                }
            }
            let acquisitionStart = ProcessInfo.processInfo.systemUptime
            let (publisher, source) = try launch(1)
            if let source {
                switch input {
                case .syphon(let helper): processes.append(try child(helper, ["receive", inbox.path, feed, source]))
                case .ndi(let fixture): processes.append(try child(fixture.helper, [fixture.library, fixture.network,
                                                                                   "receive", inbox.path, feed, source]))
                default: break
                }
            }
            let discoveryTimeout = input.isNDI ? 18.0 : 7.0
            try expect(pump(discoveryTimeout, editor) { editor.externalVideo.observedNames.contains(feed) },
                       "The independent producer was not discovered")
            switch input {
            case .syphon: checks.append("Official Syphon discovered an original server in a separate process")
            case .ndi: checks.append("The NDI SDK discovered and received an exact-name independent test sender")
            default: checks.append("Separate process published an inbox feed")
            }
            let mediaID = try editor.addExternalVideo(feed, assign: true)
            try expect(editor.project.surfaces[0].mediaID == mediaID, "Discovered feed was not assigned")
            try expect(pump(4, editor) { editor.externalVideo.isReceiving(feed) }, "Feed was discovered but did not upload a texture")
            let expected = input.usesLayout ? layoutRGBA : [expectedRGBA]
            let tolerance = input.isNDI ? 12 : 2
            let first = try pixels(editor, layout: input.usesLayout)
            try expect(close(first, to: expected, tolerance: tolerance), "Rendered external video did not match the original BGRA oracle: \(first)")
            samples.append(contentsOf: first)
            if input.isNDI { measurements["coldAcquisitionToMetalSeconds"] = ProcessInfo.processInfo.systemUptime - acquisitionStart }
            checks.append("Selected video feeds the regular Metal composition with matching display pixels")
            let phaseMarker = inbox.appendingPathComponent(".ndi-1.ready.next")
            if input.usesLayout {
                let phaseStart = ProcessInfo.processInfo.systemUptime
                try Data([49]).write(to: phaseMarker, options: .atomic)
                let swapped = Array(expected.reversed())
                var nextProbe = phaseStart
                var changed: [[UInt8]] = []
                let matched = pump(5, editor) {
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now >= nextProbe else { return false }
                    nextProbe = now + 0.02
                    guard let observed = try? pixels(editor, layout: true),
                          close(observed, to: swapped, tolerance: tolerance) else { return false }
                    changed = observed
                    return true
                }
                try expect(matched, "The fixture's color change did not reach Metal")
                measurements["fixtureChangeToMetalSeconds"] = ProcessInfo.processInfo.systemUptime - phaseStart
                samples.append(contentsOf: changed)
                checks.append("A running sender's timed color change appears in both output halves")
            }
            stop(publisher)
            if input.usesLayout { try FileManager.default.removeItem(at: phaseMarker) }
            let lossStart = ProcessInfo.processInfo.systemUptime
            try expect(pump(3, editor) { !editor.externalVideo.isReceiving(feed) }, "Stale video was retained after producer stopped")
            measurements["lossAfterProducerStopSeconds"] = ProcessInfo.processInfo.systemUptime - lossStart
            let black = Array(repeating: [UInt8(0), 0, 0, 255], count: expected.count)
            let dark = try pixels(editor, layout: input.usesLayout)
            try expect(close(dark, to: black, tolerance: 2), "Lost feed did not render the defined black source")
            samples.append(contentsOf: dark)
            checks.append("Loss expires an unchanged frame and the assigned surface renders black")
            let recoveryStart = ProcessInfo.processInfo.systemUptime
            let (_, restoredSource) = try launch(2)
            try expect(source == restoredSource, "The replacement sender changed its source name")
            try expect(pump(discoveryTimeout, editor) { editor.externalVideo.isReceiving(feed) }, "Replacement producer did not reacquire")
            let restored = try pixels(editor, layout: input.usesLayout)
            try expect(close(restored, to: expected, tolerance: tolerance), "Reconnected producer did not restore image")
            samples.append(contentsOf: restored)
            if input.isNDI { measurements["restartToMetalSeconds"] = ProcessInfo.processInfo.systemUptime - recoveryStart }
            checks.append("A replacement producer recovers without reassigning the surface")
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("aperturecue-external-document-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: temp) }
            let file = temp.appendingPathComponent("OwnBridge.aperturecue.json")
            editor.saveTo(file)
            try expect(!editor.dirty, "Cannot save test project")
            editor.openProject(file)
            try expect(editor.externalVideo.directory == nil && editor.project.assets[0].path == feed,
                       "Reload did not retain the feed name and stop the inbox")
            try expect(close(try pixels(editor, layout: input.usesLayout), to: black, tolerance: 2), "Saved source started itself during Open")
            checks.append("Schema 17 reopens the logical feed without rearming the session")
        } catch {
            failure = error.localizedDescription
            fputs("External video test failed: \(error.localizedDescription)\n", stderr)
        }
        var report: [String: Any] = [
            "passed": failure == nil, "checkCount": checks.count, "checks": checks, "scope": modes,
            "elapsedSeconds": ProcessInfo.processInfo.systemUptime - start, "hardwareVerification": false,
            "fixtureSize": artworkSize, "logicalOutputs": 1, "surfaceCount": 1, "samplesRGBA": samples,
            "measurements": measurements,
            "timestampUTC": ISO8601DateFormatter().string(from: Date())
        ]
        if let failure { report["error"] = failure }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"), options: .atomic)
        } catch { fputs("External video report failed: \(error.localizedDescription)\n", stderr); return 1 }
        for result in checks { print("PASS external video: " + result) }
        return failure == nil ? 0 : 1
    }

    private static func child(_ binary: URL, _ args: [String], fixture: String? = nil) throws -> Process {
        let process = Process()
        process.executableURL = binary
        process.arguments = args
        if let fixture {
            var environment = ProcessInfo.processInfo.environment
            environment["APERTURECUE_FRAME_FIXTURE"] = fixture
            process.environment = environment
        }
        try process.run()
        return process
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    private static func launchDemo(inbox: URL, name: String, layout: Bool) throws -> Process {
        let binary = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        return try child(binary, ["--publish-demo-feed", inbox.path, name, "18"], fixture: layout ? "layout" : "1")
    }

    private static func pump(_ duration: Double, _ editor: EditorController, until condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + duration
        repeat {
            if editor.externalVideo.update() { editor.updateRender() }
            if condition() { return true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private static func pixels(_ editor: EditorController, layout: Bool) throws -> [[UInt8]] {
        editor.updateRender()
        guard let image = editor.renderer.snapshot(width: 48, height: 32), let data = image.bitmapData else {
            throw SystemFailure(message: "Could not read test composition")
        }
        return (layout ? [8, 24] : [16]).map { row in
            let offset = row * image.bytesPerRow + 24 * 4
            return Array(UnsafeBufferPointer(start: data + offset, count: 4))
        }
    }

    private static func close(_ samples: [[UInt8]], to expected: [[UInt8]], tolerance: Int) -> Bool {
        samples.count == expected.count && zip(samples, expected).allSatisfy { actual, wanted in
            actual.count == wanted.count && zip(actual, wanted).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
        }
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ reason: String) throws {
        if try !condition() { throw SystemFailure(message: reason) }
    }
}
#endif
