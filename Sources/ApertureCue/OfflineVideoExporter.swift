#if os(macOS)
import AVFoundation
import Darwin
import MetalKit
import MappingCore

struct OfflineVideoRange {
    static let audioRate: Int64 = 48_000
    let start: Double
    let fps: Int32
    let frameCount: Int

    init(start: Double, duration: Double, fps: Int) throws {
        guard start.isFinite, start >= 0, duration.isFinite, (0.001...3600).contains(duration),
              start + duration <= MediaPlayback.maximumTime, (1...60).contains(fps) else {
            throw SystemFailure(message: "Enter a nonnegative start, a duration of 0.001–3600 seconds and a frame rate of 1–60.")
        }
        self.start = start
        self.fps = Int32(fps)
        // The range is half-open. Ignore one floating-point rounding step at an exact frame boundary.
        frameCount = Int(ceil((duration * Double(fps)).nextDown))
    }

    func timelineTime(_ frame: Int) -> Double { start + presentationTime(frame).seconds }
    func presentationTime(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: fps) }
    var audioSampleCount: Int64 { audioSamples(through: frameCount) }
    func audioSamples(through frame: Int) -> Int64 {
        let timescale = Int64(fps)
        return (Int64(frame) * Self.audioRate + timescale / 2) / timescale
    }
    func audioTime(_ index: Int64) -> Double { min(MediaPlayback.maximumTime, start + Double(index) / Double(Self.audioRate)) }
    func audioSample(atOrAfter time: Double) -> Int64 {
        let estimate = Int64(max(0, (time - start) * Double(Self.audioRate)).rounded(.up))
        if estimate > 0, audioTime(estimate - 1) >= time { return estimate - 1 }
        if audioTime(estimate) < time { return estimate + 1 }
        return estimate
    }
}

@MainActor enum OfflineVideoExporter {
    @discardableResult
    static func export(project: Project, baseURL: URL, outputID: UUID, range: OfflineVideoRange,
                       destination: URL, includeAudio: Bool = true, waveDestination: URL? = nil,
                       observe: (@MainActor (Int, MTLTexture, [Surface]) throws -> Void)? = nil,
                       progress: @escaping @MainActor (Int) -> Void) async throws -> Bool {
        try ProjectStore.validate(project)
        guard let output = project.outputs.first(where: { $0.id == outputID }) else {
            throw SystemFailure(message: "Choose a projection output to export.")
        }
        try validateOutput(output)
        guard destination.isFileURL, destination.pathExtension.lowercased() == "mp4" else {
            throw SystemFailure(message: "Choose an MP4 file for the export.")
        }

        let scene = project.liveOBJScene.flatMap { $0.outputID == nil || $0.outputID == outputID ? $0 : nil }
        let live = project.assets.filter { !["image", "sequence", "video", "audio"].contains($0.kind) }
        let liveNames = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0.name) })
        let destinationPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        guard !project.assets.filter(\.hasLocalFile).contains(where: {
            OfflineVideoMedia.fileURL($0.path, baseURL: baseURL).resolvingSymlinksInPath().path == destinationPath
        }) else { throw SystemFailure(message: "Choose an output file that is not a project media source.") }

        guard let device = MTLCreateSystemDefaultDevice() else { throw SystemFailure(message: "Metal is unavailable.") }
        let view = MTKView(frame: .zero, device: device)
        let media = MediaPool(device: device)
        let timeline = try OfflineShowTimeline(project: project, end: range.timelineTime(range.frameCount))
        let program = try MontageProgram(montages: project.montages, assets: project.assets)
        let audioOnlyIDs = Set(project.assets.filter { $0.kind == "audio" }.map(\.id))
        let audio: OfflineVideoAudio?
        if includeAudio {
            let assignments = try timeline.audioSpans(range: range, outputID: outputID, objMediaID: scene?.mediaID)
            audio = try await OfflineVideoAudio.open(project: project, program: program, assignments: assignments,
                                                     range: range, baseURL: baseURL)
        } else { audio = nil }
        let wave: OfflineWaveWriter?
        if let waveDestination, audio != nil { wave = try OfflineWaveWriter(url: waveDestination, samples: range.audioSampleCount) }
        else { wave = nil }
        let source = OfflineVideoMedia(device: device, assets: project.assets, program: program, baseURL: baseURL)
        media.virtualSources = source
        guard let renderer = MetalRenderer(view: view, media: media) else {
            throw SystemFailure(message: MetalRenderer.lastInitializationError)
        }
        view.isPaused = true
        renderer.outputID = outputID
        renderer.edgeBlend = output.edgeBlend
        renderer.compositionGroups = project.groups
        renderer.globalMasks = project.globalMasks
        renderer.materialDefinitions = project.materials
        renderer.liveOBJScene = scene
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: output.width,
                                                                   height: output.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let target = device.makeTexture(descriptor: descriptor) else {
            throw SystemFailure(message: "Could not allocate the offline render target.")
        }

        let stage = destination.deletingLastPathComponent().appendingPathComponent(".aperturecue-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stage) }
        let temporary = stage.appendingPathComponent("video.mp4")
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .mp4)
        // A common integer scale avoids rounding the video end at frame rates
        // such as 29 or 59 while keeping the PCM clock exactly representable.
        let audioScale = Int32(OfflineVideoRange.audioRate)
        var divisor = audioScale, remainder = range.fps
        while remainder != 0 { (divisor, remainder) = (remainder, divisor % remainder) }
        writer.movieTimeScale = audioScale / divisor * range.fps
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: output.width, AVVideoHeightKey: output.height,
            AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: Int(range.fps),
                                              AVVideoAllowFrameReorderingKey: false],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = range.fps
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: output.width, kCVPixelBufferHeightKey as String: output.height
        ])
        guard writer.canAdd(input) else { throw SystemFailure(message: "The H.264 encoder rejected this output size.") }
        writer.add(input)
        if let audio {
            guard writer.canAdd(audio.input) else { throw SystemFailure(message: "The MP4 writer rejected stereo AAC.") }
            writer.add(audio.input)
        }
        guard writer.startWriting() else { throw writer.error ?? SystemFailure(message: "The H.264 encoder could not start.") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        // AVFoundation interleaves the tracks. Each input must be able to make
        // progress while the other input is backpressured by the writer.
        try await withThrowingTaskGroup(of: Void.self) { group in
            if let audio {
                group.addTask { @MainActor in
                    try await audio.append(through: range.frameCount, range: range, writer: writer, wave: wave)
                    try wave?.finish()
                    audio.input.markAsFinished()
                }
            }
            group.addTask { @MainActor in
                for index in 0..<range.frameCount {
                    try Task.checkCancellation()
                    let time = range.timelineTime(index)
                    let animated = try timeline.surfaces(at: time)
                    let allSurfaces = try GroupEngine.resolveForComposition(surfaces: animated, groups: project.groups)
                    let surfaces = allSurfaces.filter { $0.outputID == nil || $0.outputID == outputID }
                    for layer in surfaces where layer.enabled {
                        if layer.feedbackOutputID != nil {
                            throw SystemFailure(message: "\(layer.name) uses output feedback, which this export mode cannot render.")
                        }
                        if let id = layer.mediaID, let name = liveNames[id] {
                            throw SystemFailure(message: "\(name) uses a live input. Choose a local file for export.")
                        }
                    }
                    var used = Set(surfaces.filter { $0.enabled && $0.opacity > 0 }.compactMap(\.mediaID))
                    if let id = scene?.mediaID {
                        if let name = liveNames[id] { throw SystemFailure(message: "\(name) uses a live input. Choose a local file for export.") }
                        used.insert(id)
                    }
                    try await source.prepare(ids: used.subtracting(audioOnlyIDs), time: time)
                    renderer.surfaces = surfaces.map { surface in
                        guard let id = surface.mediaID, source.skipped.contains(id) else { return surface }
                        var hidden = surface
                        hidden.enabled = false
                        return hidden
                    }
                    renderer.materialTime = time
                    try await waitUntilReady(input, writer: writer, medium: "H.264 video")
                    try autoreleasepool {
                        try render(renderer, into: target)
                        try observe?(index, target, allSurfaces)
                        let pixel = try readback(target, adaptor: adaptor)
                        guard adaptor.append(pixel, withPresentationTime: range.presentationTime(index)) else {
                            throw writer.error ?? SystemFailure(message: "The H.264 encoder rejected frame \(index + 1).")
                        }
                    }
                    progress(index + 1)
                    // Yield to AppKit between offline frames.
                    try await Task.sleep(for: .milliseconds(1))
                }
                input.markAsFinished()
            }
            while try await group.next() != nil {}
        }
        writer.endSession(atSourceTime: range.presentationTime(range.frameCount))
        writer.finishWriting {}
        let finishDeadline = ContinuousClock.now + .seconds(30)
        while writer.status == .writing && ContinuousClock.now < finishDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard writer.status == .completed else { throw writer.error ?? SystemFailure(message: "The MP4 file could not be finalized.") }
        try Task.checkCancellation()
        if rename(temporary.path, destination.path) != 0 {
            throw SystemFailure(message: "Could not save the finished MP4: \(String(cString: strerror(errno)))")
        }
        return audio != nil
    }

    static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter, medium: String) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !input.isReadyForMoreMediaData && writer.status == .writing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try Task.checkCancellation()
        guard input.isReadyForMoreMediaData, writer.status == .writing else {
            throw writer.error ?? SystemFailure(message: "The encoder stopped accepting \(medium).")
        }
    }

    static func validateOutput(_ output: OutputConfig) throws {
        guard (2...4096).contains(output.width), (2...4096).contains(output.height),
              output.width.isMultiple(of: 2), output.height.isMultiple(of: 2), output.width * output.height <= 8_388_608 else {
            throw SystemFailure(message: "Video export requires even output dimensions up to 4096 per side and 8,388,608 pixels in total.")
        }
    }

    private static func render(_ renderer: MetalRenderer, into target: MTLTexture) throws {
        guard let command = renderer.queue.makeCommandBuffer() else { throw SystemFailure(message: "Metal command allocation failed.") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        let resources = renderer.encode(descriptor: pass, buffer: command)
        command.commit()
        command.waitUntilCompleted()
        withExtendedLifetime(resources) {}
        guard command.status == .completed else { throw command.error ?? SystemFailure(message: "Metal could not render the export frame.") }
        if !renderer.errorDescription.isEmpty { throw SystemFailure(message: renderer.errorDescription) }
    }

    private static func readback(_ target: MTLTexture, adaptor: AVAssetWriterInputPixelBufferAdaptor) throws -> CVPixelBuffer {
        var pixel: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel,
              CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else {
            throw SystemFailure(message: "Could not allocate the encoder's frame buffer.")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let memory = CVPixelBufferGetBaseAddress(pixel) else { throw SystemFailure(message: "The encoder's frame buffer is inaccessible.") }
        target.getBytes(memory, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                        from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        return pixel
    }
}
#endif
