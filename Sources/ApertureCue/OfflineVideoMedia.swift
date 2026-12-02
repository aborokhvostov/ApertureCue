#if os(macOS)
import AVFoundation
import CoreVideo
import MetalKit
import MappingCore

/// Supplies only the selected offline frame's textures to the production compositor.
@MainActor final class OfflineVideoMedia: VirtualMediaFrames {
    private struct Source {
        let asset: MediaAsset
        let url: URL
    }

    private struct Movie {
        let generator: AVAssetImageGenerator
        let duration: Double
        let frameRate: Double
    }

    private enum Sample: Equatable {
        case image(URL)
        case movie(CMTime)
    }

    private struct Frame {
        let sample: Sample
        let resource: MediaFrameResource
    }

    private final class ClipReader {
        let decoder = MontageVideoDecoder()
        let lease = MontageDecodeLease()
        var epoch: MontageVideoEpoch?
        var decoded: MontageDecodedFrame?
        var resource: MediaFrameResource?
    }

    private let device: MTLDevice
    private let sources: [UUID: Source]
    private let loader: MTKTextureLoader
    private let program: MontageProgram
    private let document = UUID()
    private var clipReaders: [UUID: ClipReader] = [:]
    private var montageFrames: [UUID: MediaFrameResource] = [:]
    private var gapTextures: [MontageGapMode: MediaFrameResource] = [:]
    private var cache: CVMetalTextureCache?
    private var movies: [UUID: Movie] = [:]
    private var frames: [UUID: Frame] = [:]
    private(set) var skipped = Set<UUID>()

    init(device: MTLDevice, assets: [MediaAsset], program: MontageProgram, baseURL: URL) {
        self.device = device
        self.program = program
        loader = MTKTextureLoader(device: device)
        sources = Dictionary(uniqueKeysWithValues: assets.map { asset in
            (asset.id, Source(asset: asset, url: Self.fileURL(asset.path, baseURL: baseURL)))
        })
    }

    static func fileURL(_ path: String, baseURL: URL) -> URL {
        let url = NSString(string: path).isAbsolutePath ? URL(fileURLWithPath: path) : baseURL.appendingPathComponent(path)
        return url.standardizedFileURL
    }

    nonisolated func frameResource(for id: UUID) -> MediaFrameResource? {
        MainActor.assumeIsolated { frames[id]?.resource ?? montageFrames[id] }
    }

    func prepare(ids: Set<UUID>, time: Double) async throws {
        montageFrames.removeAll(keepingCapacity: true)
        skipped.removeAll(keepingCapacity: true)
        let ordered = ids.sorted { $0.uuidString < $1.uuidString }
        let samples = try ordered.compactMap { try program.sample(id: $0, time: time) }
        let montageIDs = Set(samples.map(\.montageID))
        let direct = ordered.filter { !montageIDs.contains($0) }
        let activeLegs = samples.flatMap(\.visual).filter { $0.weight > 0 }
        let videoLegs = activeLegs.filter { $0.asset.kind == "video" }
        let retained = Set(direct).union(activeLegs.filter { $0.asset.kind == "image" }.map { $0.asset.id })
        let clips = Set(videoLegs.map { $0.clip.id })
        frames = frames.filter { retained.contains($0.key) }
        movies = movies.filter { ids.contains($0.key) }
        clipReaders = clipReaders.filter { clips.contains($0.key) }
        guard direct.filter({ sources[$0]?.asset.kind == "video" }).count + videoLegs.count <= 8 else {
            throw SystemFailure(message: "Video export supports up to eight active movie sources per frame.")
        }
        var pixels = 0
        var countedImages = Set<UUID>()
        func count(_ resource: MediaFrameResource) throws {
            pixels += resource.texture.width * resource.texture.height
            guard pixels <= 16_777_216 else {
                throw SystemFailure(message: "The export frame exceeds the 16-megapixel source texture budget.")
            }
        }
        for id in direct {
            try Task.checkCancellation()
            guard let source = sources[id] else { throw SystemFailure(message: "The export references an unavailable media source.") }
            do {
                let sample = try await sample(source, at: time)
                try count(await prepareFrame(id: id, sample: sample))
                if source.asset.kind == "image" { countedImages.insert(id) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SystemFailure(message: "\(source.asset.name): \(error.localizedDescription)")
            }
        }
        for sample in samples {
            var legs: [MediaFrameResource?] = []
            for leg in sample.visual {
                guard leg.weight > 0 else { legs.append(nil); continue }
                try Task.checkCancellation()
                do {
                    if leg.asset.kind == "image" {
                        guard let url = sources[leg.asset.id]?.url else { throw SystemFailure(message: "Missing montage image source.") }
                        let image = try await prepareFrame(id: leg.asset.id, sample: .image(url))
                        if countedImages.insert(leg.asset.id).inserted { try count(image) }
                        legs.append(image)
                    } else {
                        let video = try await clipFrame(leg, in: sample)
                        if let video { try count(video) }
                        legs.append(video)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw SystemFailure(message: "\(leg.asset.name): \(error.localizedDescription)")
                }
            }
            if sample.gapMode == .skip, !legs.contains(where: { $0 != nil }) { skipped.insert(sample.montageID) }
            let gap = try gapFrame(sample.gapMode)
            var combined = legs.first.flatMap { $0 } ?? gap
            if legs.count == 2, sample.visual[1].weight > 0 {
                combined.blend(with: legs[1] ?? gap, weight: sample.visual[1].weight)
            }
            montageFrames[sample.montageID] = combined
        }
    }

    private func prepareFrame(id: UUID, sample: Sample) async throws -> MediaFrameResource {
        if let frame = frames[id], frame.sample == sample { return frame.resource }
        frames[id] = nil
        let resource = try await load(sample, id: id)
        frames[id] = Frame(sample: sample, resource: resource)
        return resource
    }

    private func clipFrame(_ leg: MontageLeg, in sample: MontageSample) async throws -> MediaFrameResource? {
        let id = leg.clip.id
        let reader = clipReaders[id] ?? ClipReader()
        clipReaders[id] = reader
        guard let source = sources[leg.asset.id] else { throw SystemFailure(message: "Missing montage video source.") }
        let epoch = MontageVideoEpoch(document: document, assetRevision: leg.asset.id, url: source.url,
                                      clip: leg.clip, montageCycle: sample.montageCycle, clipCycle: leg.clipCycle)
        if reader.epoch == epoch, let frame = reader.decoded, leg.sourceTime >= frame.pts - 1e-9,
           leg.sourceTime < frame.end, let resource = reader.resource { return resource }
        reader.epoch = epoch
        reader.decoded = nil
        reader.resource = nil
        let request = MontageDecodeRequest(epoch: epoch, time: leg.sourceTime, generation: reader.lease.advance(), lease: reader.lease)
        for _ in 0..<64 {
            try Task.checkCancellation()
            let result = await reader.decoder.decode(request)
            try Task.checkCancellation()
            if result.isGap { return nil }
            if result.needsMore { continue }
            guard let frame = result.frame else { throw SystemFailure(message: result.message) }
            if cache == nil { CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) }
            guard let cache, let resource = frame.makeResource(cache: cache) else {
                throw SystemFailure(message: "Could not prepare the montage video texture.")
            }
            reader.decoded = frame
            reader.resource = resource
            return resource
        }
        throw SystemFailure(message: "Montage video search exceeded its decode budget.")
    }

    private func gapFrame(_ mode: MontageGapMode) throws -> MediaFrameResource {
        if let existing = gapTextures[mode] { return existing }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw SystemFailure(message: "Could not allocate the montage gap texture.") }
        let color: [UInt8] = [0, 0, 0, mode == .black ? 255 : 0]
        color.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 4)
        }
        let gap = MediaFrameResource(texture: texture)
        gapTextures[mode] = gap
        return gap
    }

    private func sample(_ source: Source, at time: Double) async throws -> Sample {
        let settings = MediaPlayback.effectiveSettings(source.asset)
        switch source.asset.kind {
        case "image":
            return .image(source.url)
        case "sequence":
            guard let sequence = source.asset.sequence else { throw SystemFailure(message: "Missing image-sequence manifest.") }
            let position = try MediaPlayback.sample(elapsed: time, duration: sequence.duration, settings: settings, frameRate: sequence.fps).position
            return .image(source.url.appendingPathComponent(sequence.frames[try sequence.frameIndex(at: position)]))
        case "video":
            let movie: Movie
            if let existing = movies[source.asset.id] { movie = existing }
            else {
                movie = try await openMovie(source.url)
                movies[source.asset.id] = movie
            }
            let position = try MediaPlayback.sample(elapsed: time, duration: movie.duration, settings: settings, frameRate: movie.frameRate).position
            return .movie(CMTime(seconds: position, preferredTimescale: 1_000_000_000))
        default:
            throw SystemFailure(message: "This source type cannot be exported to video.")
        }
    }

    private func openMovie(_ url: URL) async throws -> Movie {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw SystemFailure(message: "The local movie has no video track.")
        }
        let size = try await track.load(.naturalSize)
        guard size.width > 0, size.height > 0, size.width <= 8192, size.height <= 8192,
              size.width * size.height <= 16_777_216 else {
            throw SystemFailure(message: "The movie exceeds the source dimension limit.")
        }
        let duration = try await asset.load(.duration).seconds
        let fps = Double(try await track.load(.nominalFrameRate))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return Movie(generator: generator, duration: duration, frameRate: (1.0 / 240...240).contains(fps) ? fps : 30)
    }

    private func load(_ sample: Sample, id: UUID) async throws -> MediaFrameResource {
        switch sample {
        case .image(let url):
            let device = device
            let image = try await Task.detached(priority: .userInitiated) {
                try MediaLoadedImage.load(url: url, device: device)
            }.value
            return MediaFrameResource(texture: image.texture, owners: [image])
        case .movie(let time):
            guard let generator = movies[id]?.generator else { throw SystemFailure(message: "The movie decoder is unavailable.") }
            let image = try await generator.image(at: time).image
            try Task.checkCancellation()
            let texture = try await loader.newTexture(cgImage: image, options: [
                .origin: MTKTextureLoader.Origin.topLeft, .SRGB: false,
                .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue)
            ])
            return MediaFrameResource(texture: texture)
        }
    }
}
#endif
