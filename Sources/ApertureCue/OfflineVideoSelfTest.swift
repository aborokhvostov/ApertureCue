#if os(macOS)
import AVFoundation
import MappingCore

@MainActor enum OfflineVideoSelfTest {
    private struct Frame: Equatable {
        let time: CMTime
        let samples: [SIMD3<UInt8>]
    }

    static func run(sampleURL: URL? = nil) async -> Int32 {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ApertureCueExport-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let movie = folder.appendingPathComponent("source.mov")
            try SelfTest.makeMovie(at: movie)
            let images = folder.appendingPathComponent("sequence", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: false)
            for (name, sample) in [("one.png", [UInt8(255), 255, 0]), ("two.png", [UInt8(0), 255, 255])] {
                try StructuredLightFiles.writePNG(Data(Array(repeating: sample, count: 64).flatMap { $0 }), width: 8, height: 8,
                                                  components: 3, to: images.appendingPathComponent(name))
            }
            let output = OutputConfig(name: "Selected", width: 160, height: 96)
            let other = OutputConfig(name: "Excluded", width: 160, height: 96)
            let film = MediaAsset(name: "Film", path: "source.mov", kind: "video")
            let sequence = MediaAsset(name: "Sequence", path: "sequence", kind: "sequence",
                sequence: .init(frames: ["one.png", "two.png"], fps: 1))
            let left = Surface(mediaID: film.id, output: quad(0, 0, 0.5, 1), outputID: output.id)
            let topRight = Surface(mediaID: sequence.id, output: quad(0.5, 0, 1, 0.5))
            let bottomRight = Surface(output: quad(0.5, 0.5, 1, 1), color: [0, 1, 0], generator: "solid")
            let excluded = Surface(output: Point2.unitQuad, color: [1, 0, 1], outputID: other.id, generator: "solid")
            let track = AutomationTrack(name: "Ramp", surfaceID: bottomRight.id, parameter: "brightness",
                keyframes: [.init(time: 0.5, value: 0.25), .init(time: 1.4, value: 1)])
            let project = Project(assets: [film, sequence], surfaces: [left, topRight, bottomRight, excluded],
                                  outputs: [output, other], timeline: [track])
            let range = try OfflineVideoRange(start: 0.5, duration: 1.0, fps: 10)
            let partial = try OfflineVideoRange(start: 0, duration: 0.21, fps: 10)
            try expect(range.frameCount == 10 && partial.frameCount == 3 && range.timelineTime(9) == 1.4,
                       "The half-open timeline range produced unexpected frame times.")
            let video = folder.appendingPathComponent("export.mp4")
            var completed: [Int] = []
            try await OfflineVideoExporter.export(project: project, baseURL: folder, outputID: output.id, range: range,
                                                    destination: video) { completed.append($0) }
            let frames = try await inspect(video, range: range)
            try expect(completed == Array(1...10) && frames.count == 10, "The production encoder did not write exactly ten frames.")
            try expect(frames.enumerated().allSatisfy { $0.element.time == range.presentationTime($0.offset) }, "The MP4 presentation times differ from the export frame clock.")
            print("PASS video export: exact output frame count, timestamps, duration and H.264 format")
            let early = frames[0].samples, late = frames[9].samples
            try expect(early[0].x > 190 && early[0].z < 55 && late[0].z > 190 && late[0].x < 55,
                       "Local movie was not sampled from red to blue at the requested timeline offset. \(early), \(late)")
            try expect(early[1].x > 175 && early[1].y > 175 && early[1].z < 65 && late[1].x < 65 && late[1].y > 175 && late[1].z > 175,
                       "The frozen image sequence did not switch on its own sample clock. \(early), \(late)")
            try expect(early[2].y > 25 && early[2].y < 120 && late[2].y > 190 && late[2].x < 55 && late[2].z < 55,
                       "Output routing or the scalar timeline automation did not reach the encoded pixels. \(early), \(late)")
            print("PASS video export: selected route, local H.264 and image sequence, and scalar automation in decoded pixels")

            let repeatVideo = folder.appendingPathComponent("repeat.mp4")
            try await OfflineVideoExporter.export(project: project, baseURL: folder, outputID: output.id, range: range,
                                                    destination: repeatVideo) { _ in }
            let repeated = try await inspect(repeatVideo, range: range)
            try expect(repeated == frames, "Repeated exports produced different sampled decoded pixels or times.")
            print("PASS video export: repeated exports reproduce sampled pixels and timestamps")

            let original = try Data(contentsOf: video)
            var missing = project
            missing.assets[0].path = "missing.mov"
            do {
                try await OfflineVideoExporter.export(project: missing, baseURL: folder, outputID: output.id, range: range,
                                                        destination: video) { _ in }
                throw SystemFailure(message: "Missing source unexpectedly exported.")
            } catch {
                try expect(error.localizedDescription.hasPrefix("Film:"), "The exporter did not identify the missing source.")
            }
            try expect(try Data(contentsOf: video) == original, "Failed export replaced the existing file.")
            let cancelled = Task { @MainActor in
                try await OfflineVideoExporter.export(project: project, baseURL: folder, outputID: output.id, range: range,
                                                        destination: video) { count in
                    if count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do {
                _ = try await cancelled.value
                throw SystemFailure(message: "Cancelled video export completed.")
            } catch is CancellationError {}
            try expect(try Data(contentsOf: video) == original, "Cancelled export replaced the existing file.")
            try expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".aperturecue-export-") },
                       "A failed or cancelled export left a staging directory.")
            print("PASS video export: missing media and cancellation preserve the destination and remove staging")
            try await checkAudio(project: project, originalMovie: movie, folder: folder, range: range, output: output, other: other,
                                 videoFrames: frames)
            try await checkShow(folder: folder, output: output, sampleURL: sampleURL)
            return 0
        } catch {
            print("FAIL video export: \(error.localizedDescription)")
            return 1
        }
    }

    private static func quad(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Point2] {
        [Point2(x0, y0), Point2(x1, y0), Point2(x1, y1), Point2(x0, y1)]
    }

    private static func checkAudio(project: Project, originalMovie: URL, folder: URL, range: OfflineVideoRange,
                                   output: OutputConfig, other: OutputConfig, videoFrames: [Frame]) async throws {
        let stereo = folder.appendingPathComponent("movie-audio.wav")
        try writeTones(to: stereo, channels: 2) { frame, channel in
            if frame < 48_000 { return channel == 0 ? tone(440, frame, 0.34) : 0 }
            return channel == 1 ? tone(660, frame, 0.30) : 0
        }
        let movie = folder.appendingPathComponent("sound-movie.mov")
        try await combine(movie: originalMovie, audio: stereo, destination: movie)
        let mono = folder.appendingPathComponent("additional.wav")
        try writeTones(to: mono, channels: 1) { frame, _ in tone(880, frame, 0.4) }
        let added = MediaAsset(name: "Soundtrack", path: mono.lastPathComponent, kind: "audio", volume: 0.25,
                               audioRouting: .init(inputChannels: 1, outputChannels: 2, gains: [0, 1]))
        let excluded = MediaAsset(name: "Another output", path: mono.lastPathComponent, kind: "audio")
        let muted = MediaAsset(name: "Muted", path: mono.lastPathComponent, kind: "audio",
                               audioRouting: .init(inputChannels: 1, outputChannels: 2, gains: [1, 1], muted: true))
        var project = project
        project.assets[0].path = movie.lastPathComponent
        project.assets += [added, excluded, muted]
        project.surfaces += [Surface(mediaID: added.id, opacity: 0, outputID: output.id),
                             Surface(mediaID: added.id, opacity: 0),
                             Surface(mediaID: muted.id, opacity: 0),
                             Surface(mediaID: excluded.id, opacity: 0, outputID: other.id)]
        let path = folder.appendingPathComponent("with-audio.mp4")
        try await OfflineVideoExporter.export(project: project, baseURL: folder, outputID: output.id, range: range, destination: path) { _ in }
        let decoded = try await inspect(path, range: range, includesAudio: true)
        try expect(decoded == videoFrames, "Adding audio changed the decoded video pixels or timestamps.")
        let sound = try await inspectAudio(path)
        try expect(sound.count == 48_000, "AAC decoded to \(sound.count) frames instead of 48000.")
        let early = 9_600..<14_400, late = 33_600..<38_400
        try expect(strength(sound, early, 440, left: true) > 0.28 && strength(sound, late, 660, left: false) > 0.24 &&
                   strength(sound, late, 440, left: true) < 0.02 && strength(sound, early, 660, left: false) < 0.02,
                   "Movie audio did not follow the start offset and change with the video.")
        let beforeCut = 22_800..<23_760, afterCut = 24_240..<25_200
        try expect(strength(sound, beforeCut, 440, left: true) > 0.25 && strength(sound, afterCut, 660, left: false) > 0.22,
                   "The audio change did not land within one AAC packet of the video cut.")
        let extra = strength(sound, early, 880, left: false)
        try expect((0.07...0.13).contains(extra) && strength(sound, early, 880, left: true) < 0.025,
                   "Audio mix did not honor route, channel gains, volume, mute or source deduplication.")
        print("PASS video export: stereo AAC follows the movie cut and mixes separate audio with saved gain, matrix, mute and output routing")
        let silent = folder.appendingPathComponent("opt-out.mp4")
        try await OfflineVideoExporter.export(project: project, baseURL: folder, outputID: output.id, range: range,
                                               destination: silent, includeAudio: false) { _ in }
        let silentFrames = try await inspect(silent, range: range)
        try expect(silentFrames == videoFrames, "Disabling AAC changed the picture.")
        print("PASS video export: audio can be disabled with identical decoded video")
    }

    private static func checkShow(folder: URL, output: OutputConfig, sampleURL: URL?) async throws {
        let film = MediaAsset(name: "Generated movie", path: "sound-movie.mov", kind: "video")
        let card = MediaAsset(name: "Generated title", path: "sequence/one.png", kind: "image")
        func audio(_ name: String, frequency: Double) throws -> MediaAsset {
            let url = folder.appendingPathComponent(name + ".wav")
            try writeTones(to: url, channels: 1) { frame, _ in tone(frequency, frame, 0.28) }
            return MediaAsset(name: name, path: url.lastPathComponent, kind: "audio",
                              audioRouting: .init(inputChannels: 1, outputChannels: 2, gains: [0, 1]))
        }
        let music = try audio("music", frequency: 880)
        let incoming = try audio("incoming", frequency: 990)
        let cueMusic = try audio("scene", frequency: 330)
        let montage = MediaMontage(duration: 1.12, gapMode: .skip, clips: [
            MontageClip(assetID: film.id, duration: 0.6, sourceOut: 0.61, audioEnabled: true),
            MontageClip(assetID: film.id, start: 0.4, duration: 0.5, sourceIn: 1.10, sourceOut: 1.625, rate: -1, crossfadeIn: 0.2),
            MontageClip(assetID: card.id, start: 0.95, duration: 0.10),
            MontageClip(assetID: music.id, start: 0.15, duration: 0.55, sourceOut: 0.56),
            MontageClip(assetID: incoming.id, start: 0.5, duration: 0.6, sourceOut: 0.65, crossfadeIn: 0.2)
        ])
        let background = Surface(color: [0, 1, 0], generator: "solid")
        let picture = Surface(mediaID: montage.id, output: quad(0, 0, 0.5, 1), outputID: output.id)
        let intro = Cue(name: "Open montage", surfaces: [background, picture], duration: 0)

        var yellow = background
        yellow.color = [1, 1, 0]
        let track = Surface(mediaID: cueMusic.id, opacity: 0, outputID: output.id)
        let cut = Cue(name: "Scene cut", surfaces: [yellow, track], duration: 0)
        var blue = yellow
        blue.color = [0, 0, 1]
        var newTrack = track
        newTrack.mediaID = incoming.id
        let fade = Cue(name: "Selective fade", surfaces: [blue, newTrack], duration: 0.2, followAfter: 0.08,
                       scope: .selective, bindings: [.init(surfaceID: blue.id, parameters: [.color]),
                                                     .init(surfaceID: newTrack.id, parameters: [.source])], curve: .easeIn)
        var white = background
        white.color = [1, 1, 1]
        let ending = Cue(name: "Follow to closing scene", surfaces: [white], duration: 0)
        let markers = [TimelineMarker(name: "Open", time: 0.05, action: .cue, cueID: intro.id),
                       TimelineMarker(name: "Cut", time: 1.173, action: .cue, cueID: cut.id),
                       TimelineMarker(name: "Fade", time: 1.5, action: .cue, cueID: fade.id)]
        let project = Project(assets: [film, card, music, incoming, cueMusic], surfaces: [background], outputs: [output],
                              cues: [intro, cut, fade, ending], timelineSettings: .init(duration: 3, markers: markers), montages: [montage])
        let range = try OfflineVideoRange(start: 0.24, duration: 2, fps: 20)
        let mp4 = folder.appendingPathComponent("show.mp4")
        try await OfflineVideoExporter.export(project: project, baseURL: folder, outputID: output.id, range: range, destination: mp4) { _ in }
        let frames = try await inspect(mp4, range: range, includesAudio: true)
        try expect(frames.count == 40 && frames.enumerated().allSatisfy { $0.element.time == range.presentationTime($0.offset) },
                   "Show export did not preserve the video clock.")
        let red = frames[0].samples[0], blend = frames[5].samples[0], reversed = frames[8].samples[0]
        let title = frames[15].samples[0], gap = frames[18].samples[0], afterCut = frames[19].samples[0]
        try expect(red.x > 195 && red.z < 45 && blend.x > 55 && blend.z > 55 && reversed.x < 45 && reversed.z > 195,
                   "Montage pre-roll, picture crossfade or reverse clip missing: \(red), \(blend), \(reversed).")
        try expect(title.x > 185 && title.y > 185 && title.z < 65 && gap.x < 60 && gap.y > 185 && gap.z < 60 &&
                   afterCut.x > 185 && afterCut.y > 185 && afterCut.z < 65,
                   "Montage image, Skip gap or timed full scene cut missing: \(title), \(gap), \(afterCut).")
        let middle = frames[28].samples[1], completed = frames[30].samples[1], followed = frames[32].samples[1]
        try expect(middle.x > 80 && middle.z > 35 && completed.x < 55 && completed.z > 190 &&
                   followed.x > 185 && followed.y > 185 && followed.z > 185,
                   "Selective curve or cue follow missing: \(middle), \(completed), \(followed).")
        print("PASS show export: pre-roll, reverse montage clip, picture crossfade, image, transparent gap, full and selective recalls, and timed follow")

        let sound = try await inspectAudio(mp4, duration: 2)
        try expect(sound.count == 96_000, "Show duration did not match the AAC sample count.")
        func window(_ start: Double, _ end: Double) -> Range<Int> {
            Int(((start - range.start) * 48_000).rounded())..<Int(((end - range.start) * 48_000).rounded())
        }
        let movie = strength(sound, window(0.25, 0.38), 440, left: true)
        let reverse = strength(sound, window(0.71, 0.80), 440, left: true)
        let earlyMusic = strength(sound, window(0.25, 0.38), 880, left: false)
        let crossfade = window(0.585, 0.615)
        let fadeOut = strength(sound, crossfade, 880, left: false)
        let fadeIn = strength(sound, crossfade, 990, left: false)
        try expect(movie > 0.26 && reverse < 0.03 && earlyMusic > 0.22 && (0.08...0.20).contains(fadeOut) && (0.08...0.20).contains(fadeIn),
                   "Movie audio, reverse silence, or audio-lane crossfade missing: \(movie), \(reverse), \(earlyMusic), \(fadeOut), \(fadeIn).")
        let before = strength(sound, window(1.145, 1.168), 330, left: false)
        let after = strength(sound, window(1.180, 1.205), 330, left: false)
        let nearFade = strength(sound, window(1.59, 1.62), 330, left: false)
        let afterFade = strength(sound, window(1.665, 1.705), 990, left: false)
        let end = strength(sound, window(1.83, 1.92), 990, left: false)
        try expect(before < 0.035 && after > 0.21 && nearFade > 0.21 && afterFade > 0.21 && end < 0.025,
                   "Audio did not follow subframe scene cut, eased source switch and follow: \(before), \(after), \(nearFade), \(afterFade), \(end).")
        print("PASS show export: one continuous AAC track with movie audio, audio lane crossfade, subframe cue routing and silence after follow")

        let original = try Data(contentsOf: mp4)
        var missing = project
        missing.assets[1].path = "sequence/missing.png"
        do {
            try await OfflineVideoExporter.export(project: missing, baseURL: folder, outputID: output.id, range: range, destination: mp4) { _ in }
            throw SystemFailure(message: "A later missing montage image unexpectedly exported.")
        } catch {
            try expect(error.localizedDescription.hasPrefix("Generated title:"), "Late montage failure did not identify the missing media.")
        }
        try expect(try Data(contentsOf: mp4) == original, "Late montage failure replaced the existing MP4.")
        print("PASS show export: failure after a scene change preserves the existing MP4")
        if let sampleURL { try FileManager.default.copyItem(at: mp4, to: sampleURL) }
    }

    private static func writeTones(to url: URL, channels: Int, sample: (Int, Int) -> Float) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: AVAudioChannelCount(channels)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000), let pcm = buffer.floatChannelData else {
            throw SystemFailure(message: "Could not make the test audio source.")
        }
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<channels { for frame in 0..<96_000 { pcm[channel][frame] = sample(frame, channel) } }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private static func tone(_ frequency: Double, _ sample: Int, _ amplitude: Float = 1) -> Float {
        Float(sin(2 * .pi * frequency * Double(sample) / 48_000)) * amplitude
    }

    private static func strength(_ samples: [SIMD2<Float>], _ window: Range<Int>, _ frequency: Double, left: Bool) -> Double {
        let inPhase = window.reduce(0.0) { $0 + Double((left ? samples[$1].x : samples[$1].y) * tone(frequency, $1)) }
        let quadrature = window.reduce(0.0) { $0 + Double(left ? samples[$1].x : samples[$1].y) * cos(2 * .pi * frequency * Double($1) / 48_000) }
        return hypot(inPhase, quadrature) * 2 / Double(window.count)
    }

    private static func combine(movie: URL, audio: URL, destination: URL) async throws {
        let composition = AVMutableComposition()
        for (url, type) in [(movie, AVMediaType.video), (audio, AVMediaType.audio)] {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw SystemFailure(message: "Missing generated movie or audio track.")
            }
            let range = try await source.load(.timeRange)
            try target.insertTimeRange(range, of: source, at: .zero)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw SystemFailure(message: "Could not initialize the test fixture muxer.")
        }
        exporter.outputFileType = .mov
        exporter.outputURL = destination
        await withCheckedContinuation { done in exporter.exportAsynchronously { done.resume() } }
        guard exporter.status == .completed else { throw exporter.error ?? SystemFailure(message: "Could not mux test fixtures.") }
    }

    private static func inspectAudio(_ url: URL, duration: Double = 1) async throws -> [SIMD2<Float>] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count == 1, let track = tracks.first else { throw SystemFailure(message: "Expected one encoded audio track.") }
        let formats = try await track.load(.formatDescriptions)
        let range = try await track.load(.timeRange)
        guard let first = formats.first, CMFormatDescriptionGetMediaSubType(first) == kAudioFormatMPEG4AAC,
              let bits = CMAudioFormatDescriptionGetStreamBasicDescription(first), bits.pointee.mSampleRate == 48_000,
              bits.pointee.mChannelsPerFrame == 2, range.start == .zero, abs(range.duration.seconds - duration) < 1.0 / 48_000 else {
            throw SystemFailure(message: "AAC format or track duration differs from the requested MP4 timeline.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        try expect(reader.startReading(), "Could not decode the exported AAC.")
        var frames: [SIMD2<Float>] = []
        while let packet = output.copyNextSampleBuffer(), let block = packet.dataBuffer {
            let count = packet.numSamples
            var pcm = [SIMD2<Float>](repeating: .zero, count: count)
            let length = count * MemoryLayout<SIMD2<Float>>.stride
            try expect(CMBlockBufferGetDataLength(block) == length, "Unexpected audio decoding layout.")
            let copied = pcm.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            try expect(copied == noErr, "Could not read decoded stereo PCM.")
            let start = Int((packet.presentationTimeStamp.seconds * 48_000).rounded())
            try expect(start == frames.count, "AAC decode contains a timeline gap or overlap.")
            frames += pcm
        }
        try expect(reader.status == .completed, "The exported AAC decode did not finish.")
        return frames
    }

    private static func inspect(_ url: URL, range: OfflineVideoRange, includesAudio: Bool = false) async throws -> [Frame] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count == 1, let track = tracks.first else { throw SystemFailure(message: "Expected one exported video track.") }
        let formats = try await track.load(.formatDescriptions)
        let size = try await track.load(.naturalSize)
        try expect(duration == range.presentationTime(range.frameCount) && audio.count == (includesAudio ? 1 : 0) && size == CGSize(width: 160, height: 96) &&
                   formats.first.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_H264, "Unexpected exported duration, dimensions or codec.")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        try expect(reader.startReading(), "Could not decode the exported MP4.")
        var frames: [Frame] = []
        while let sample = output.copyNextSampleBuffer(), let pixel = sample.imageBuffer {
            try expect(CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess, "Decoded frame could not be locked.")
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            guard let bytes = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else {
                throw SystemFailure(message: "Decoded frame has no pixels.")
            }
            let stride = CVPixelBufferGetBytesPerRow(pixel)
            let points = [(35, 38), (114, 20), (114, 71)]
            frames.append(Frame(time: sample.presentationTimeStamp, samples: points.map { x, y in
                let p = y * stride + x * 4
                return SIMD3(bytes[p + 2], bytes[p + 1], bytes[p])
            }))
        }
        try expect(reader.status == .completed, "The exported MP4 decode did not finish.")
        return frames
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw SystemFailure(message: message) }
    }
}
#endif
