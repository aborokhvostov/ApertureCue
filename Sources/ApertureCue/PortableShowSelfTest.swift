#if os(macOS)
import AppKit
import AVFoundation
import MetalKit
import MappingCore

@MainActor enum PortableShowSelfTest {
    static func run(sample: URL?) async -> Int32 {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("ApertureCuePortable-\(UUID())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let source = temporary.appendingPathComponent("original.wav")
            try writeTone(source)
            let audio = MediaAsset(name: "Generated tone", path: source.lastPathComponent, kind: "audio")
            let output = OutputConfig(name: "Portable fixture", width: 160, height: 96)
            let other = OutputConfig(name: "Other", width: 160, height: 96)
            let picture = Surface(output: Point2.unitQuad, color: [1, 0, 0], generator: "solid")
            let line = Surface(name: "Original stroke", output: Point2.unitQuad, color: [0, 1, 0], outputID: output.id, generator: "solid", shape: .line)
            let track = Surface(mediaID: audio.id, opacity: 0)
            var blue = picture
            blue.color = [0, 0, 1]
            var nextLine = line
            nextLine.color = [1, 1, 0]
            let cue = Cue(name: "Second scene", surfaces: [blue, nextLine, track], duration: 0)
            let marker = TimelineMarker(time: 0.45, action: .cue, cueID: cue.id)
            let local = Fixture(name: "Fixture", universe: 1, address: 4, points: [.init(0.8, 0.8)], outputID: output.id)
            let excluded = Fixture(name: "Other fixture", universe: 2, points: [.init(0.8, 0.8)], outputID: other.id)
            let project = Project(assets: [audio], surfaces: [picture, line, track], outputs: [output, other], cues: [cue],
                                  fixtures: [local, excluded], timelineSettings: .init(duration: 1, markers: [marker]))
            let range = try OfflineVideoRange(start: 0, duration: 1, fps: 20)
            let folder = temporary.appendingPathComponent("Original.acshow", isDirectory: true)
            try await PortableShowExport.export(project: project, baseURL: temporary, outputID: output.id, range: range,
                    folder: folder, includeAudio: true, includeLighting: true, includeVectors: true) { _ in }
            let relocated = temporary.appendingPathComponent("Relocated.acshow", isDirectory: true)
            try FileManager.default.moveItem(at: folder, to: relocated)
            try FileManager.default.removeItem(at: source)
            let playback = try await PortableShowPlayback.open(relocated)
            try require(playback.manifest.frameCount == 20 && playback.manifest.hasAudio && playback.manifest.hasLighting &&
                        playback.manifest.hasVectors && playback.manifest.duration == 1, "The relocated show has an unexpected layout.")
            let wave = try AVAudioFile(forReading: relocated.appendingPathComponent(PortableShowManifest.soundFilename))
            let buffer = AVAudioPCMBuffer(pcmFormat: wave.processingFormat, frameCapacity: 48_000)!
            try wave.read(into: buffer)
            try require(buffer.frameLength == 48_000, "The PCM mirror has an unexpected frame count.")
            let samples = buffer.floatChannelData!
            var magnitude = 0.0
            for index in 0..<48_000 { magnitude += Double(samples[0][index]) * sin(Double(index) * 2 * .pi * 330 / 48_000) }
            try require((0.18...0.22).contains(magnitude * 2 / 48_000) &&
                        abs(samples[0][47_123] - samples[1][47_123]) < 1e-6, "The PCM mirror lost its tone or channel layout.")
            print("PASS portable show: MP4, WAV, fixtures and vectors reopen after relocation and source deletion")

            try require(playback.lights?.universeIDs == [1] && playback.levels(at: 0.4499)[1].map { Array($0[3..<6]) } == [255, 0, 0] &&
                        playback.levels(at: 0.45)[1].map { Array($0[3..<6]) } == [0, 0, 255] && playback.levels(at: 1).isEmpty,
                        "Offline fixture bytes or covering-frame timestamps are wrong.")
            let first = playback.vectors?.points(at: 0) ?? [], after = playback.vectors?.points(at: 9) ?? []
            try require(first.count == 4 && first.first?.blank == true && first.last?.blank == true &&
                        first[1].green == 255 && first[1].red == 0 && after.count == 4 && after[1].red == 255 && after[1].green == 255,
                        "ILDA color, geometry or blanking did not follow the scene.")
            print("PASS portable show: DMX bytes and ILDA points change at the movie frame, and another output is excluded")

            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            let window = PortableShowWindow(playback: playback, name: "Portable show verification")
            defer { window.close() }
            let player = window.player
            player.isMuted = true
            let ready = ContinuousClock.now + .seconds(10)
            while player.currentItem?.status == .unknown, ContinuousClock.now < ready {
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(player.currentItem?.status == .readyToPlay,
                        "The standalone movie did not become ready: \(player.currentItem?.error?.localizedDescription ?? "no item error").")
            let sought = await player.seek(to: CMTime(value: 12, timescale: 20), toleranceBefore: .zero, toleranceAfter: .zero)
            let reached = player.currentTime().seconds
            try require(sought && abs(reached - 0.6) < 0.001 && playback.frame(at: reached) == 12 &&
                        playback.levels(at: reached)[1]?[5] == 255, "The standalone AVPlayer clock did not seek the aligned show.")
            let back = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            try require(back && playback.frame(at: player.currentTime().seconds) == 0, "Standalone rewind did not restore the first frame.")
            player.play()
            let limit = ContinuousClock.now + .seconds(10)
            var advanced = false
            while ContinuousClock.now < limit {
                let seconds = player.currentTime().seconds
                if seconds.isFinite, seconds >= 0.12 { advanced = true; break }
                if player.currentItem?.status == .failed { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let waitReason = player.reasonForWaitingToPlay?.rawValue ?? "none"
            let playState = player.timeControlStatus.rawValue
            player.pause()
            try require(advanced, "The standalone player clock did not advance (state \(playState), waiting reason: \(waitReason)).")
            print("PASS portable show: real muted AVPlayer playback and seeks use the shared frame clock")

            let manifestURL = relocated.appendingPathComponent(PortableShowManifest.filename)
            let manifestData = try Data(contentsOf: manifestURL)
            try Data(#"{"version":77}"#.utf8).write(to: manifestURL)
            do {
                _ = try await PortableShowPlayback.open(relocated)
                throw SystemFailure(message: "The player accepted an invalid manifest.")
            } catch is DecodingError {}
            try manifestData.write(to: manifestURL)
            let cancelled = temporary.appendingPathComponent("Cancelled.acshow", isDirectory: true)
            let job = Task { @MainActor in
                try await PortableShowExport.export(project: project, baseURL: temporary, outputID: output.id, range: range,
                    folder: cancelled, includeAudio: false, includeLighting: true, includeVectors: true) { frame in
                        if frame == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    }
            }
            do {
                try await job.value
                throw SystemFailure(message: "A cancelled portable show was published.")
            } catch is CancellationError {}
            let names = try FileManager.default.contentsOfDirectory(atPath: temporary.path)
            try require(!names.contains(cancelled.lastPathComponent) && names.allSatisfy { !$0.hasPrefix(".aperturecue-show-") },
                        "Cancellation left an incomplete portable show.")
            print("PASS portable show: invalid manifest is rejected and cancellation cleans staging")
            try writeTone(source)
            let oddRate = try OfflineVideoRange(start: 0, duration: 0.10, fps: 29)
            let oddFolder = temporary.appendingPathComponent("Odd-rate.acshow", isDirectory: true)
            try await PortableShowExport.export(project: project, baseURL: temporary, outputID: output.id, range: oddRate,
                    folder: oddFolder, includeAudio: true, includeLighting: false, includeVectors: false) { _ in }
            let oddShow = try await PortableShowPlayback.open(oddFolder)
            try require(oddShow.manifest.frameCount == 3 && oddShow.manifest.fps == 29 && oddShow.manifest.hasAudio &&
                        oddShow.lights == nil && oddShow.vectors == nil, "The fractional movie duration or optional tracks did not round-trip.")
            print("PASS portable show: 29 fps preserves an exact fractional video duration and a rounded PCM duration")
            if let sample { try FileManager.default.copyItem(at: relocated, to: sample) }
            return 0
        } catch {
            print("FAIL portable show: \(error.localizedDescription)")
            return 1
        }
    }

    static func provider(endpoint: String) async -> Int32 {
        do {
            let definition = try await MaterialProvider.generate(endpoint: endpoint, prompt: "Original magenta gradient")
            try require(definition.name == "Generated Gradient" && definition.credit == "Local test fixture", "Provider metadata was lost.")
            guard let device = MTLCreateSystemDefaultDevice() else { throw SystemFailure(message: "Metal unavailable.") }
            let view = MTKView(frame: .zero, device: device)
            let pool = MediaPool(device: device)
            guard let renderer = MetalRenderer(view: view, media: pool) else { throw SystemFailure(message: MetalRenderer.lastInitializationError) }
            try renderer.validateMaterial(definition)
            do {
                _ = try MaterialProvider.request(endpoint: "https://example.org/material", prompt: "private")
                throw SystemFailure(message: "External provider URL accepted.")
            } catch let error as SystemFailure where error.localizedDescription.hasPrefix("Enter a prompt") {}
            do {
                _ = try MaterialProvider.validate(Data(#"{"name":"Bad","expression":"injected(1)"}"#.utf8))
                throw SystemFailure(message: "Invalid provider expression compiled.")
            } catch {
                try require(!error.localizedDescription.hasPrefix("Invalid provider expression compiled"), "Invalid expression accepted.")
            }
            print("PASS material provider: real loopback HTTP, credit, CPU and Metal validation, external URL and invalid expression rejection")
            return 0
        } catch {
            print("FAIL material provider: \(error.localizedDescription)")
            return 1
        }
    }

    private static func writeTone(_ path: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        for index in 0..<48_000 { samples[index] = Float(sin(Double(index) * 2 * .pi * 330 / 48_000) * 0.2) }
        try AVAudioFile(forWriting: path, settings: format.settings).write(from: buffer)
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw SystemFailure(message: message) }
    }
}
#endif
