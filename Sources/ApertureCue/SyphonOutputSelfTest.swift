#if os(macOS)
import AppKit
import Darwin
import MappingCore

@MainActor enum SyphonOutputSelfTest {
    static func run(arguments: [String]) -> Int32 {
        guard (3...4).contains(arguments.count), arguments[1] == "--syphon-output-test" else {
            fputs("Usage: --syphon-output-test /path/to/aperturecue-syphon [soak-seconds]\n", stderr)
            return 2
        }
        let duration = arguments.count == 4 ? Double(arguments[3]) ?? -1 : 0
        guard duration.isFinite, duration == 0 || (10...300).contains(duration) else { return 2 }
        let helper = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let reportDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("artifacts/local/syphon-output", isDirectory: true)
        let began = ProcessInfo.processInfo.systemUptime
        var report: [String: Any] = ["hardwareVerification": false, "width": 640, "height": 360,
                                     "routeCount": 2, "surfaceCount": 3, "soakRequestedSeconds": duration]
        var checks: [String] = []
        var failure: String?
        do {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let editor = EditorController()
            editor.timer?.invalidate()
            editor.window?.orderOut(nil)
            editor.metalView.isPaused = true
            editor.lightingView.isPaused = true
            let session = editor.syphonOutput
            defer { session.stop(); editor.media.reset(); editor.dirty = false; editor.window?.close() }
            let sendRoute = OutputConfig(name: "Original Syphon route", width: 640, height: 360)
            let isolatedRoute = OutputConfig(name: "Original isolated route", width: 320, height: 180)
            let top = [Point2(0,0), Point2(1,0), Point2(1,0.5), Point2(0,0.5)]
            let bottom = [Point2(0,0.5), Point2(1,0.5), Point2(1,1), Point2(0,1)]
            let red = Surface(name: "Original top red", output: top, color: [1,0,0], outputID: sendRoute.id, generator: "solid")
            let blue = Surface(name: "Original bottom blue", output: bottom, color: [0,0,1], outputID: sendRoute.id, generator: "solid")
            let distractor = Surface(name: "Other route only", output: Point2.unitQuad, color: [0,1,0], outputID: isolatedRoute.id,
                                     generator: "solid")
            editor.project = Project(name: "Original Syphon output test", surfaces: [red,blue,distractor], outputs: [sendRoute,isolatedRoute])
            editor.selectedID = red.id
            editor.reconcile()
            editor.refresh()
            // The live route must remain independent of the editor's single-surface input preview.
            editor.modePicker.selectItem(at: 1)
            editor.updateRender()
            let receiverDirectory = try ExternalVideoInbox.create()
            defer { try? FileManager.default.removeItem(at: receiverDirectory) }
            let output = receiverDirectory.appendingPathComponent("result.acframe")
            let name = "ApertureCue-output-test-" + UUID().uuidString
            let receiver = Process()
            receiver.executableURL = helper
            receiver.arguments = ["receive", receiverDirectory.path, "result", name]
            receiver.standardInput = FileHandle.nullDevice
            try receiver.run()
            defer { if receiver.isRunning { receiver.terminate() } }
            try session.start(helper: helper, name: name, route: sendRoute.id, editor: editor)
            var lastFile: ExternalVideoInbox.Identity?
            var latest: ExternalVideoFrame?
            var received = 0
            func pump(_ seconds: Double, until condition: () -> Bool) -> Bool {
                let end = ProcessInfo.processInfo.systemUptime + seconds
                repeat {
                    session.tick(editor: editor, at: ProcessInfo.processInfo.systemUptime)
                    if let data = try? ExternalVideoInbox.read(output, after: lastFile) {
                        lastFile = data.identity
                        if let frame = try? ExternalVideoFrame(serialized: data.bytes) {
                            latest = frame
                            received += 1
                        }
                    }
                    if condition() { return true }
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.006))
                } while ProcessInfo.processInfo.systemUptime < end
                return false
            }
            try verify(pump(9) { latest != nil }, "The independent Syphon receiver did not discover the output")
            guard let first = latest else { throw SystemFailure(message: "No received frame") }
            let expectedTop: [UInt8] = [0,0,255,255]
            let expectedBottom: [UInt8] = [255,0,0,255]
            let black: [UInt8] = [0,0,0,255]
            let topPixel = pixel(first, y: 45), bottomPixel = pixel(first, y: 315)
            report["topBGRA"] = topPixel
            report["bottomBGRA"] = bottomPixel
            try verify(first.width == 640 && first.height == 360 && topPixel == expectedTop && bottomPixel == expectedBottom,
                       "Wrong orientation, channels, dimensions or route. Received \(topPixel) / \(bottomPixel)")
            checks.append("Independent official client received exact pixels from one selected logical route in editor input mode")

            if duration > 0 {
                let warm = ProcessInfo.processInfo.systemUptime + 3
                _ = pump(4) { ProcessInfo.processInfo.systemUptime >= warm }
                let samplesBefore = received
                let framesBefore = session.framesWritten
                let started = ProcessInfo.processInfo.systemUptime
                var samples: [UInt64] = [residentBytes()]
                var nextSample = started + 1
                var peersStayedLive = true
                var previousReceived = received
                _ = pump(duration + 1) {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now >= nextSample {
                        samples.append(residentBytes())
                        peersStayedLive = peersStayedLive && session.isRunning && receiver.isRunning && received > previousReceived
                        previousReceived = received
                        nextSample += 1
                    }
                    return now - started >= duration
                }
                let actualDuration = ProcessInfo.processInfo.systemUptime - started
                let newFrames = received - samplesBefore
                report["soak"] = ["seconds": actualDuration, "writtenFrames": session.framesWritten - framesBefore,
                                  "observedFrames": newFrames, "residentByteSamples": samples,
                                  "firstResidentBytes": samples.first ?? 0, "lastResidentBytes": samples.last ?? 0,
                                  "minimumResidentBytes": samples.min() ?? 0, "maximumResidentBytes": samples.max() ?? 0]
                try verify(peersStayedLive && newFrames > Int(duration * 2), "Syphon output stopped delivering during the soak")
                checks.append("Longer independent-client run delivered fresh frames across each one-second sample window")
            }

            editor.blackout = true
            try verify(pump(4) { latest.map { pixel($0, y: 45) == black && pixel($0, y: 315) == black } ?? false },
                       "Logical-output blackout did not reach the Syphon client")
            editor.blackout = false
            try verify(pump(4) { latest.map { pixel($0, y: 45) == expectedTop && pixel($0, y: 315) == expectedBottom } ?? false },
                       "Removing blackout did not restore the Syphon route")
            checks.append("Blackout and its removal reached the independent client")

            editor.project.outputs.removeAll { $0.id == sendRoute.id }
            try verify(pump(1) { !session.isRunning }, "Removing the selected logical route retained its helper")
            let settle = ProcessInfo.processInfo.systemUptime + 0.5
            _ = pump(1) { ProcessInfo.processInfo.systemUptime >= settle }
            let last = received
            _ = pump(1) { false }
            try verify(received == last, "Stopped helper still provided frames")
            checks.append("Removing the selected output stops publishing and expires in-flight frames")

            try session.start(helper: helper, name: name, route: isolatedRoute.id, editor: editor)
            let green: [UInt8] = [0,255,0,255]
            try verify(pump(7) { latest.map { $0.width == 320 && $0.height == 180 && pixel($0, y: 45) == green } ?? false },
                       "The independent client did not reacquire the explicitly restarted output")
            editor.documentGeneration = UUID()
            try verify(pump(1) { !session.isRunning }, "Document replacement retained its helper")
            checks.append("Explicit restart reacquires the same server name and document replacement disarms it")
        } catch {
            failure = error.localizedDescription
            fputs("Syphon output test: \(error.localizedDescription)\n", stderr)
        }
        report["checks"] = checks
        report["passed"] = failure == nil
        report["checkCount"] = checks.count
        report["elapsedSeconds"] = ProcessInfo.processInfo.systemUptime - began
        report["timestampUTC"] = ISO8601DateFormatter().string(from: Date())
        if let failure { report["error"] = failure }
        do {
            try FileManager.default.createDirectory(at: reportDirectory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: reportDirectory.appendingPathComponent("report.json"), options: .atomic)
        } catch { fputs("Syphon output report: \(error.localizedDescription)\n", stderr); return 1 }
        for check in checks { print("PASS Syphon output: " + check) }
        return failure == nil ? 0 : 1
    }

    private static func pixel(_ frame: ExternalVideoFrame, y: Int) -> [UInt8] {
        guard frame.height > y else { return [] }
        let offset = y * frame.bytesPerRow + frame.width / 2 * 4
        return Array(frame.bgra[offset..<(offset+4)])
    }

    private static func verify(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw SystemFailure(message: message) }
    }

    private static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }
}
#endif
