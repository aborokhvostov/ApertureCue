#if os(macOS)
import AVFoundation
import MappingCore

/// Fixed stereo AAC input. Each block is mixed off the main thread and owns its PCM.
@MainActor final class OfflineVideoAudio {
    private struct Span {
        let start: Int64
        let ordinary: [UUID]
        let montages: [UUID]
    }

    /// All readers are used and retired on the same serial worker. Clip voices
    /// are independent from their source's ordinary playback and one another.
    private final class Mixer: @unchecked Sendable {
        let inputs: [UUID: OfflineAudioSource.Input]
        let playback: [UUID: MediaPlaybackSettings]
        let program: MontageProgram
        var ordinaryVoices: [UUID: OfflineAudioSource] = [:]
        var clipVoices: [UUID: OfflineAudioSource] = [:]

        init(inputs: [UUID: OfflineAudioSource.Input], playback: [UUID: MediaPlaybackSettings], program: MontageProgram) {
            self.inputs = inputs
            self.playback = playback
            self.program = program
        }

        func pcm(span: Span, range: OfflineVideoRange, start: Int64, count: Int) throws -> [Float] {
            let ids = Set(span.ordinary)
            ordinaryVoices = ordinaryVoices.filter { ids.contains($0.key) }
            var ordinary: [(OfflineAudioSource, MediaPlaybackSettings)] = []
            for id in span.ordinary {
                guard let input = inputs[id], let settings = playback[id] else { continue }
                let voice = ordinaryVoices[id] ?? OfflineAudioSource(input)
                ordinaryVoices[id] = voice
                ordinary.append((voice, settings))
            }
            if span.montages.isEmpty { clipVoices.removeAll() }
            var pcm = [Float](repeating: 0, count: count * 2)
            for i in 0..<count {
                let time = range.audioTime(start + Int64(i))
                var legs: [MontageLeg] = []
                if !span.montages.isEmpty {
                    legs = try span.montages.flatMap { try program.sample(id: $0, time: time)?.audio ?? [] }.filter {
                        $0.weight > 0 && inputs[$0.asset.id] != nil
                    }
                    try Self.checkCapacity(ordinary.count + legs.count)
                    if clipVoices.count != legs.count || legs.contains(where: { clipVoices[$0.clip.id] == nil }) {
                        let active = Set(legs.map { $0.clip.id })
                        clipVoices = clipVoices.filter { active.contains($0.key) }
                    }
                }
                var stereo = SIMD2<Float>.zero
                for (voice, settings) in ordinary { stereo += try voice.ordinarySample(at: time, settings: settings) }
                for leg in legs {
                    guard let input = inputs[leg.asset.id] else { continue }
                    let voice = clipVoices[leg.clip.id] ?? OfflineAudioSource(input)
                    clipVoices[leg.clip.id] = voice
                    stereo += try voice.sample(at: leg.sourceTime, through: leg.audioEnd, weight: leg.weight)
                }
                pcm[2 * i] = max(-1, min(1, stereo.x))
                pcm[2 * i + 1] = max(-1, min(1, stereo.y))
            }
            return pcm
        }

        static func checkCapacity(_ voices: Int) throws {
            guard voices <= 8 else { throw SystemFailure(message: "MP4 export supports up to eight simultaneous audio voices for one output.") }
        }
    }

    let input: AVAssetWriterInput
    private let spans: [Span]
    private let mixer: Mixer
    private let worker = DispatchQueue(label: "org.aperturecue.offline-audio", qos: .userInitiated)
    private let format: CMAudioFormatDescription
    private var written: Int64 = 0
    private var spanIndex = 0

    static func open(project: Project, program: MontageProgram, assignments: [OfflineShowTimeline.AudioSpan],
                     range: OfflineVideoRange, baseURL: URL) async throws -> OfflineVideoAudio? {
        let byMontage = Dictionary(uniqueKeysWithValues: project.montages.map { ($0.id, $0) })
        let assigned = assignments.reduce(into: Set<UUID>()) { $0.formUnion($1.sourceIDs) }
        var playback: [UUID: MediaPlaybackSettings] = [:]
        for asset in project.assets where assigned.contains(asset.id) && OfflineAudioSource.isAudible(asset) {
            playback[asset.id] = OfflineAudioSource.ordinaryPlayback(asset)
        }

        var windows: [UUID: [Range<Double>]] = [:]
        for (index, entry) in assignments.enumerated() {
            let next = index + 1 < assignments.count ? assignments[index + 1].startSample : range.audioSampleCount
            let start = range.audioTime(entry.startSample), end = range.audioTime(next)
            for id in entry.sourceIDs where byMontage[id] != nil && start < end { windows[id, default: []].append(start..<end) }
        }
        var clipAssets: [UUID: [MontageClip]] = [:]
        let audible = Set(project.assets.filter(OfflineAudioSource.isAudible).map(\.id))
        let audioFiles = Set(project.assets.filter { $0.kind == "audio" }.map(\.id))
        for montage in project.montages {
            guard let ranges = windows[montage.id] else { continue }
            for clip in montage.clips where audible.contains(clip.assetID) && (audioFiles.contains(clip.assetID) || clip.audioEnabled == true) {
                if ranges.contains(where: { overlaps(clip: clip, montage: montage, range: $0) }) {
                    clipAssets[clip.assetID, default: []].append(clip)
                }
            }
        }

        var inputs: [UUID: OfflineAudioSource.Input] = [:]
        for asset in project.assets where playback[asset.id] != nil || clipAssets[asset.id] != nil {
            try Task.checkCancellation()
            do {
                let url = OfflineVideoMedia.fileURL(asset.path, baseURL: baseURL)
                guard let input = try await OfflineAudioSource.open(asset, url: url) else { continue }
                if let settings = playback[asset.id] {
                    _ = try MediaPlayback.sample(elapsed: 0, duration: input.duration, settings: settings)
                }
                if clipAssets[asset.id]?.contains(where: { $0.sourceOut > input.duration + 1e-6 }) == true {
                    throw SystemFailure(message: "Montage audio Out exceeds the source duration.")
                }
                inputs[asset.id] = input
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SystemFailure(message: "\(asset.name): \(error.localizedDescription)")
            }
        }
        guard !inputs.isEmpty else { return nil }
        let spans = try assignments.map { entry in
            let ids = entry.sourceIDs.sorted { $0.uuidString < $1.uuidString }
            let ordinary = ids.filter { inputs[$0] != nil && playback[$0] != nil }
            try Mixer.checkCapacity(ordinary.count)
            return Span(start: entry.startSample, ordinary: ordinary, montages: ids.filter { byMontage[$0] != nil })
        }
        return try OfflineVideoAudio(spans: spans, mixer: Mixer(inputs: inputs, playback: playback, program: program))
    }

    private static func overlaps(clip: MontageClip, montage: MediaMontage, range: Range<Double>) -> Bool {
        if !montage.loop { return clip.start < range.upperBound && range.lowerBound < clip.end }
        let start = range.lowerBound.truncatingRemainder(dividingBy: montage.duration)
        let end = start + (range.upperBound - range.lowerBound)
        return (clip.start < end && start < clip.end) || clip.start < end - montage.duration
    }

    private init(spans: [Span], mixer: Mixer) throws {
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(OfflineVideoRange.audioRate),
                                      channels: 2, interleaved: true) else {
            throw SystemFailure(message: "Could not initialize stereo PCM for MP4 audio.")
        }
        self.spans = spans
        self.mixer = mixer
        format = pcm.formatDescription
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: OfflineVideoRange.audioRate,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
        ], sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
    }

    func append(through frame: Int, range: OfflineVideoRange, writer: AVAssetWriter, wave: OfflineWaveWriter?) async throws {
        let stop = range.audioSamples(through: frame)
        while written < stop {
            try Task.checkCancellation()
            let index = written
            while spanIndex + 1 < spans.count, spans[spanIndex + 1].start <= index { spanIndex += 1 }
            let end = spanIndex + 1 < spans.count ? min(stop, spans[spanIndex + 1].start) : stop
            let count = Int(min(4096, end - index))
            let span = spans[spanIndex], mixer = mixer
            let mixed: [Float] = try await withCheckedThrowingContinuation { result in
                worker.async {
                    result.resume(with: Result { try mixer.pcm(span: span, range: range, start: index, count: count) })
                }
            }
            try await OfflineVideoExporter.waitUntilReady(input, writer: writer, medium: "AAC audio")
            let packet = try makePacket(mixed, at: index, frameCount: count)
            guard input.append(packet) else { throw writer.error ?? SystemFailure(message: "Could not append an AAC audio block.") }
            try wave?.append(mixed)
            written += Int64(count)
        }
    }

    private func makePacket(_ values: [Float], at index: Int64, frameCount: Int) throws -> CMSampleBuffer {
        let length = values.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        let created = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
             blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: length,
             flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard created == noErr, let block else { throw SystemFailure(message: "Could not allocate an audio block.") }
        let copied = values.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { throw SystemFailure(message: "Could not copy stereo PCM into the audio block.") }
        let timescale = Int32(OfflineVideoRange.audioRate)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: timescale),
            presentationTimeStamp: CMTime(value: index, timescale: timescale), decodeTimeStamp: .invalid)
        var sampleSize = 2 * MemoryLayout<Float>.size
        var sample: CMSampleBuffer?
        let result = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: frameCount, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample)
        guard result == noErr, let sample else { throw SystemFailure(message: "Could not timestamp stereo PCM.") }
        return sample
    }
}
#endif
