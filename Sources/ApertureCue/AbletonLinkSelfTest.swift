#if os(macOS)
import AppKit
import MetalKit
import MappingCore

@MainActor enum AbletonLinkSelfTest {
    private final class FixtureOutput: @unchecked Sendable {
        private let lock = NSLock()
        private let received = DispatchSemaphore(value: 0)
        private var buffer = [UInt8](repeating: 0, count: 256)
        private var current = Data()
        private var lines: [Data] = []
        private var closed = false

        func read(_ handle: FileHandle) {
            lock.withLock {
                guard !closed, let count = try? AbletonLinkPipe.read(handle, into: &buffer) else { return }
                guard count > 0 else { received.signal(); return }
                for byte in buffer.prefix(count) {
                    if byte == 10 {
                        if lines.count < 4 { lines.append(current); received.signal() }
                        current.removeAll(keepingCapacity: true)
                    } else if current.count < 256 {
                        current.append(byte)
                    }
                }
            }
        }

        func close(_ handle: FileHandle) {
            handle.readabilityHandler = nil
            lock.withLock {
                closed = true
                try? handle.close()
            }
        }

        func take(timeout: Double = 1) throws -> String {
            guard received.wait(timeout: .now() + timeout) == .success,
                  let line = lock.withLock({ lines.isEmpty ? nil : lines.removeFirst() }) else {
                throw SystemFailure(message: "Link fixture peer did not reply")
            }
            return String(decoding: line, as: UTF8.self)
        }
    }

    private final class Peer {
        let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private let reader = FixtureOutput()
        private var stopped = false

        init(_ executable: URL) throws {
            guard executable.lastPathComponent == "aperturecue-link-peer",
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw SystemFailure(message: "Select a built loopback fixture peer")
            }
            process.executableURL = executable
            process.standardInput = input
            process.standardOutput = output
            var environment = ProcessInfo.processInfo.environment
            environment["APERTURECUE_LINK_DIAGNOSTIC"] = "loopback-only"
            process.environment = environment
            try AbletonLinkPipe.configure(output.fileHandleForReading)
            output.fileHandleForReading.readabilityHandler = { [reader] handle in reader.read(handle) }
            try process.run()
            guard try reader.take(timeout: 3) == "ready" else { throw SystemFailure(message: "Invalid Link fixture peer greeting") }
        }

        deinit { stop() }

        func stop() {
            guard !stopped else { return }
            stopped = true
            if process.isRunning {
                try? send("quit")
                try? input.fileHandleForWriting.close()
            }
            reader.close(output.fileHandleForReading)
        }

        func send(_ text: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))
        }

        func sample(_ time: UInt64) throws -> (peers: Int, tempo: Double, phase: Double, isPlaying: Bool) {
            try send("sample \(time)")
            let values = try reader.take().split(separator: " ")
            guard values.count == 6, time == 0 || UInt64(values[1]) == time, let peers = Int(values[0]),
                  let tempo = Double(values[2]), let phase = Double(values[4]), (0..<4).contains(phase),
                  values[5] == "0" || values[5] == "1" else {
                throw SystemFailure(message: "Invalid common-time Link sample")
            }
            return (peers, tempo, phase, values[5] == "1")
        }
    }

    static func run(arguments: [String]) -> Int32 {
        guard arguments.count == 4, arguments[1] == "--ableton-link-test" else {
            fputs("Usage: --ableton-link-test /path/to/fixtures/aperturecue-link /path/to/fixtures/aperturecue-link-peer\n", stderr)
            return 2
        }
        let helper = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let fixtureURL = URL(fileURLWithPath: arguments[3]).standardizedFileURL
        let began = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var phaseErrors: [Double] = []
        var launchPhase: Double?
        var transportLaunchPhase: Double?
        var failure: String?
        func pass(_ issue: String) { checks.append(issue); print("PASS Ableton Link: " + issue) }
        do {
            NSApplication.shared.setActivationPolicy(.prohibited)
            try expect(MTLCreateSystemDefaultDevice() != nil, "A native test needs a logged-in Metal session")
            let editor = EditorController()
            editor.timer?.invalidate()
            editor.timer = nil
            editor.window?.orderOut(nil)
            editor.metalView.isPaused = true
            editor.lightingView.isPaused = true
            editor.network?.stop()
            editor.midi?.stop()
            editor.lighting.stop()
            let session = editor.abletonLinkSession
            defer {
                session.reset()
                editor.releaseExternalShowClock()
                editor.closeOutputs()
                editor.media.reset()
                editor.dirty = false
                editor.window?.close()
            }
            let base = Surface(name: "Original Live Link source")
            var target = base
            target.name = "Original quantized scene"
            target.opacity = 0.42
            let cue = Cue(name: "Original Link scene", surfaces: [target], duration: 0)
            editor.project = Project(name: "Original Link phase fixture", surfaces: [base], cues: [cue])
            editor.reconcile()
            editor.refresh()
            let peer = try Peer(fixtureURL)
            defer { peer.stop() }
            try session.connect(helper, fixture: true)
            var settledSince: UInt64?
            try expect(pump(6, editor) {
                guard let sample = session.observation, sample.peers == 1,
                      let other = try? peer.sample(sample.hostMicros), other.peers == 1,
                      abs(sample.tempo - other.tempo) < 0.002, phaseDistance(sample.phase, other.phase) < 0.025 else {
                    settledSince = nil
                    return false
                }
                if let settledSince { return sample.hostMicros - settledSince >= 200_000 }
                settledSince = sample.hostMicros
                return false
            }, "Two independent Link processes did not settle on common tempo and phase")
            try peer.send("tempo 137")
            try expect(pump(4, editor) { abs((session.observation?.tempo ?? 0) - 137) < 0.002 },
                       "Bridge did not follow the independent peer tempo")
            var previous: UInt64 = 0
            for _ in 0..<24 {
                try expect(pump(0.5, editor) { (session.observation?.sequence ?? 0) > previous }, "Link bridge stopped sending samples")
                guard let sample = session.observation else { throw SystemFailure(message: "Link lost while measuring phase") }
                let other = try peer.sample(sample.hostMicros)
                phaseErrors.append(phaseDistance(sample.phase, other.phase))
                previous = sample.sequence
            }
            try expect((phaseErrors.max() ?? .infinity) < 0.025, "Independent Link peers did not agree on phase")
            pass("selected bridge and independent loopback Link peer converged on tempo and phase")

            try peer.send("play")
            try expect(pump(2, editor) { (try? peer.sample(0).isPlaying) == true }, "Fixture did not enter Play")
            try expect(!pump(2.2, editor) { editor.showRuntime.isPlaying || session.observation?.transport != nil },
                       "Default connection followed remote transport without opt-in")
            try peer.send("pause")
            pass("default phase-only connection ignores peer Start/Stop")

            try expect(pump(3, editor) { (session.observation?.phase ?? 4) < 3.0 }, "No sufficiently distant 4-beat boundary")
            try session.queueCue(cue, document: editor.documentGeneration, project: editor.project)
            try expect(editor.project.surfaces == [base] && session.pendingCue == cue.id, "Scene ran before its Link boundary")
            try expect(pump(4, editor) { editor.project.surfaces == [target] }, "Link did not launch the queued scene")
            launchPhase = session.observation?.phase
            try expect((launchPhase ?? .infinity) < 0.32 && session.pendingCue == nil && !editor.showRuntime.isPlaying,
                       "Link cue was not one-shot near the boundary or changed the show transport")
            pass("selected native scene launched once near the next bar without changing show transport")

            try session.queueCue(cue, document: editor.documentGeneration, project: editor.project)
            editor.project.timelineSettings.duration += 1
            editor.pollAbletonLink()
            try expect(session.pendingCue == nil && session.message.contains("show changed"), "Timeline edit left a stale queued cue")
            try session.queueCue(cue, document: editor.documentGeneration, project: editor.project)
            editor.seekShow(to: 0.25)
            try expect(session.pendingCue == nil, "Manual seek did not cancel the queued cue")
            try expect(pump(3, editor) { (session.observation?.phase ?? 4) < 2.5 }, "Could not queue before peer departure")
            try session.queueCue(cue, document: editor.documentGeneration, project: editor.project)
            peer.stop()
            try expect(pump(7, editor) { session.observation?.peers == 0 }, "Link did not report last peer departure")
            try expect(session.pendingCue == nil && session.message.contains("signal was lost"),
                       "Last peer departure did not cancel the queued cue before launch")
            pass("timeline edit, seek and last peer departure cancel pending actions")

            let replacement = try Peer(fixtureURL)
            defer { replacement.stop() }
            try expect(pump(6, editor) { session.observation?.peers == 1 }, "Replacement peer did not reacquire Link")
            try expect(session.pendingCue == nil, "Reacquisition replayed the old queue")
            try session.queueCue(cue, document: editor.documentGeneration, project: editor.project)
            let panel = AbletonLinkWindow(editor: editor)
            session.window = panel
            panel.window?.close()
            try expect(session.pendingCue == nil && session.bridgeName == nil, "Closing the Link panel retained a helper or cue")
            pass("recovery does not replay and closing the native panel disarms")

            try expect(pump(7, editor) { (try? replacement.sample(0).peers) == 0 }, "Previous bridge did not leave Link")
            try replacement.send("play")
            try expect(pump(2, editor) { (try? replacement.sample(0).isPlaying) == true }, "Fixture did not prepare existing Play")
            try session.connect(helper, fixture: true, followTransport: true)
            try expect(pump(6, editor) { session.observation?.peers == 1 && session.observation?.transport != nil },
                       "Opt-in bridge did not provide Start/Stop samples")
            try expect(!pump(2.2, editor) { editor.showRuntime.isPlaying || session.pendingTransportStart },
                       "Joining an already playing peer adopted old transport")
            try replacement.send("pause")
            try expect(pump(2, editor) { session.observation?.transport?.isPlaying == false }, "Fixture did not return to Pause")

            editor.seekShow(to: 0.625)
            try expect(pump(3, editor) { (session.observation?.phase ?? 4) < 2.2 }, "Could not prepare a remote start before a boundary")
            try replacement.send("play")
            try expect(pump(1, editor) { session.pendingTransportStart }, "Peer Play did not wait for the next four-beat boundary")
            try expect(!editor.showRuntime.isPlaying, "Remote Play occurred before the boundary")
            try expect(pump(4, editor) { editor.showRuntime.isPlaying }, "Peer Play did not resume the show")
            transportLaunchPhase = session.observation?.phase
            try expect((transportLaunchPhase ?? .infinity) < 0.32 && editor.showRuntime.time == 0.625,
                       "Remote Play jumped time or missed the boundary")
            try replacement.send("pause")
            try expect(pump(2, editor) { !editor.showRuntime.isPlaying }, "Peer Pause did not pause the show")
            try expect(editor.showRuntime.time >= 0.625 && editor.showRuntime.time < 2,
                       "Remote Pause did not hold the current position")
            pass("opt-in joins without takeover, resumes in place at a Link boundary, and pauses in place")

            try expect(pump(3, editor) { (session.observation?.phase ?? 4) < 2.2 }, "Could not prepare a cancellable remote start")
            try replacement.send("play")
            try expect(pump(1, editor) { session.pendingTransportStart }, "No pending remote Play to cancel")
            try replacement.send("pause")
            try expect(pump(1, editor) { !session.pendingTransportStart && session.observation?.transport?.isPlaying == false },
                       "Peer Pause did not cancel queued Play")
            try expect(!pump(2.2, editor) { editor.showRuntime.isPlaying }, "Cancelled Start replayed after its boundary")

            try editor.armExternalShowClock(source: "link-test", port: 0)
            try replacement.send("play")
            try expect(pump(2, editor) { session.observation?.transport?.isPlaying == true }, "Peer Play was missing during clock precedence check")
            try expect(!pump(2.2, editor) { editor.showRuntime.isPlaying || session.pendingTransportStart || !editor.showControlSession.isClockArmed },
                       "Link commandeered the armed OSC clock")
            editor.releaseExternalShowClock()
            try expect(!pump(2.2, editor) { editor.showRuntime.isPlaying || session.pendingTransportStart },
                       "Stored Link command replayed when OSC released ownership")

            try replacement.send("pause")
            try expect(pump(2, editor) { session.observation?.transport?.isPlaying == false }, "Peer did not pause after clock release")
            editor.playShow()
            try expect(editor.showRuntime.isPlaying, "Local Play failed during Link session")
            try expect(!pump(0.5, editor) { (try? replacement.sample(0).isPlaying) == true },
                       "Local Play sent transport feedback to the peer")
            editor.pauseShow()
            pass("Pause cancels queued Start, OSC retains ownership, and local Play sends no Link transport feedback")

            try expect(pump(3, editor) { (session.observation?.phase ?? 4) < 2.2 }, "Could not prepare a remote start before local seek")
            try replacement.send("play")
            try expect(pump(1, editor) { session.pendingTransportStart }, "No pending remote Play before local seek")
            let end = editor.showRuntime.settings.duration
            editor.seekShow(to: end)
            try expect(!pump(2.2, editor) { editor.showRuntime.isPlaying || session.pendingTransportStart },
                       "Local seek retained the queued remote start")
            try replacement.send("pause")
            try expect(pump(2, editor) { session.observation?.transport?.isPlaying == false }, "Fixture did not prepare another remote start")
            try replacement.send("play")
            try expect(pump(2, editor) { session.pendingTransportStart }, "Remote Play did not reach the completed timeline")
            try expect(pump(4, editor) { !session.pendingTransportStart }, "Start at timeline end did not resolve")
            try expect(!editor.showRuntime.isPlaying && editor.showRuntime.time == end, "Remote Play rewound the completed timeline")
            pass("local seek discards pending Play and remote transport never rewinds the completed timeline")
        } catch {
            failure = error.localizedDescription
            fputs("FAIL Ableton Link: \(error.localizedDescription)\n", stderr)
        }
        var report: [String: Any] = [
            "schemaVersion": 1, "passed": failure == nil, "checkCount": checks.count, "checks": checks,
            "timestampUTC": ISO8601DateFormatter().string(from: Date()),
            "elapsedSeconds": ProcessInfo.processInfo.systemUptime - began, "phaseSampleCount": phaseErrors.count,
            "scope": "Native selected cue, independently built read-only Link bridge, separate controllable upstream peer, private loopback multicast"
        ]
        if let maximum = phaseErrors.max() { report["maximumPhaseErrorBeats"] = maximum }
        if let launchPhase { report["nativeLaunchPhaseBeats"] = launchPhase }
        if let transportLaunchPhase { report["nativeTransportLaunchPhaseBeats"] = transportLaunchPhase }
        if let failure { report["failure"] = failure }
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("artifacts/local/ableton-link", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"), options: .atomic)
        } catch {
            fputs("Link report failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
        return failure == nil ? 0 : 1
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        guard condition() else { throw SystemFailure(message: description) }
    }

    private static func phaseDistance(_ left: Double, _ right: Double) -> Double {
        let raw = abs(left - right)
        return min(raw, 4 - raw)
    }

    private static func pump(_ seconds: Double, _ editor: EditorController, until condition: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            editor.pollAbletonLink()
            if condition() { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        } while ProcessInfo.processInfo.systemUptime < end
        return condition()
    }
}
#endif
