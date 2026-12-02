#if os(macOS)
import AppKit
import Darwin
import Metal
import MappingCore

/// Streams a RIFF PCM mirror of the AAC encoder's input. The package is staged
/// in a private sibling folder, so nobody can open a partial WAVE or manifest.
final class OfflineWaveWriter {
    private let file: FileHandle
    private var remaining: Int64

    init(url: URL, samples: Int64) throws {
        guard samples > 0, samples <= (Int64(UInt32.max) - 36) / 4 else {
            throw SystemFailure(message: "Stereo WAVE exceeds its RIFF size limit.")
        }
        remaining = samples * 2
        let bytes = UInt32(samples * 4)
        let rate = UInt32(OfflineVideoRange.audioRate)
        var header = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ number: T) {
            var value = number.littleEndian
            withUnsafeBytes(of: &value) { header.append(contentsOf: $0) }
        }
        append(bytes + 36)
        header.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(2))
        append(rate); append(rate * 4); append(UInt16(4)); append(UInt16(16))
        header.append(contentsOf: "data".utf8)
        append(bytes)
        try header.write(to: url, options: .withoutOverwriting)
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
    }

    func append(_ values: [Float]) throws {
        guard values.count <= remaining else { throw SystemFailure(message: "Unexpected PCM sample count.") }
        let samples = values.map { Int16((max(-1, min(1, $0)) * 32767).rounded()).littleEndian }
        try samples.withUnsafeBytes { try file.write(contentsOf: $0) }
        remaining -= Int64(values.count)
    }

    func finish() throws {
        guard remaining == 0 else { throw SystemFailure(message: "Stereo WAVE is incomplete.") }
        try file.close()
    }
}

@MainActor enum PortableShowExport {
    static func export(project: Project, baseURL: URL, outputID: UUID, range: OfflineVideoRange,
                       folder: URL, includeAudio: Bool, includeLighting: Bool, includeVectors: Bool,
                       progress: @escaping @MainActor (Int) -> Void) async throws {
        guard folder.isFileURL, folder.pathExtension.lowercased() == PortableShowManifest.folderExtension,
              let output = project.outputs.first(where: { $0.id == outputID }) else {
            throw SystemFailure(message: "Choose an output and a new .acshow folder.")
        }
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            throw SystemFailure(message: "Choose a new name. An existing show folder is preserved.")
        }
        let fixtures = includeLighting ? project.fixtures.filter { $0.outputID == nil || $0.outputID == outputID } : []
        let layout = try PortableShowManifest(width: output.width, height: output.height, fps: Int(range.fps), frameCount: range.frameCount,
                                              hasAudio: false, hasLighting: !fixtures.isEmpty, hasVectors: includeVectors)
        let stage = folder.deletingLastPathComponent().appendingPathComponent(".aperturecue-show-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }

        let writer = try Sidecars(stage: stage, layout: layout, fixtures: fixtures, outputID: outputID)
        let hasAudio = try await OfflineVideoExporter.export(project: project, baseURL: baseURL, outputID: outputID, range: range,
            destination: stage.appendingPathComponent(PortableShowManifest.movieFilename), includeAudio: includeAudio,
            waveDestination: includeAudio ? stage.appendingPathComponent(PortableShowManifest.soundFilename) : nil,
            observe: layout.hasLighting || layout.hasVectors ? writer.capture : nil, progress: progress)
        try writer.finish()
        let manifest = try PortableShowManifest(width: layout.width, height: layout.height, fps: layout.fps, frameCount: layout.frameCount,
                                                hasAudio: hasAudio, hasLighting: layout.hasLighting, hasVectors: layout.hasVectors)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: stage.appendingPathComponent(PortableShowManifest.filename))
        try Task.checkCancellation()
        guard renamex_np(stage.path, folder.path, UInt32(RENAME_EXCL)) == 0 else {
            throw SystemFailure(message: "Could not publish the new show folder: \(String(cString: strerror(errno)))")
        }
    }

    @MainActor private final class Sidecars {
        let stage: URL
        let layout: PortableShowManifest
        let outputID: UUID
        let fixtures: [Fixture]
        let patch: FixturePatchPlan?
        let vectors: FileHandle?
        var recorder = DMXSequenceRecorder()
        var vectorBytes = 0

        init(stage: URL, layout: PortableShowManifest, fixtures: [Fixture], outputID: UUID) throws {
            self.stage = stage
            self.layout = layout
            self.fixtures = fixtures
            self.outputID = outputID
            patch = fixtures.isEmpty ? nil : try FixtureSampler.makePlan(fixtures: fixtures)
            if layout.hasVectors {
                let url = stage.appendingPathComponent(PortableShowManifest.vectorFilename)
                try Data().write(to: url, options: .withoutOverwriting)
                vectors = try FileHandle(forWritingTo: url)
            } else { vectors = nil }
        }

        func capture(_ frame: Int, texture: MTLTexture, surfaces: [Surface]) throws {
            if let patch {
                guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: texture.width, pixelsHigh: texture.height,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: texture.width * 4, bitsPerPixel: 32), let bytes = image.bitmapData else {
                    throw SystemFailure(message: "Could not allocate fixture export pixels.")
                }
                texture.getBytes(bytes, bytesPerRow: image.bytesPerRow, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
                guard let raster = LightingRaster(image, withArea: fixtures.contains { $0.sampling != nil }, bgra: true) else {
                    throw SystemFailure(message: "Could not read fixture export pixels.")
                }
                let overrides = LightingController.fixtureOverrides(fixtures: fixtures, surfaces: surfaces)
                let levels = try patch.sample(overrides: overrides) { fixture, point in raster.color(at: point, area: fixture.sampling) }
                try recorder.capture(levels, at: layout.microseconds(atFrame: frame))
            }
            if let vectors {
                let routed = surfaces.filter { $0.outputID == nil || $0.outputID == outputID }
                let data = try ILDAFrame.encode(Self.vectorPoints(routed), index: frame, total: layout.frameCount)
                guard vectorBytes + data.count + ILDAFrame.terminator.count <= ILDAFrame.maximumFileBytes else {
                    throw SystemFailure(message: "The vector track exceeds 32 MiB.")
                }
                try vectors.write(contentsOf: data)
                vectorBytes += data.count
            }
        }

        func finish() throws {
            if patch != nil {
                let duration = layout.microseconds(atFrame: layout.frameCount)
                try recorder.finish(at: duration).save(to: stage.appendingPathComponent(PortableShowManifest.lightFilename))
            }
            if let vectors {
                try vectors.write(contentsOf: ILDAFrame.terminator)
                try vectors.close()
            }
        }

        private static func vectorPoints(_ surfaces: [Surface]) throws -> [ILDAPoint] {
            var result: [ILDAPoint] = []
            for surface in surfaces where surface.enabled && surface.opacity > 0 && surface.shape.isStroke {
                let mapping = try Homography.solve(from: Point2.unitQuad, to: surface.output)
                let points = try StrokeGeometry.samples(surface: surface).map(mapping.applying)
                guard result.count + points.count + 2 <= Int(UInt16.max) else {
                    throw SystemFailure(message: "The vector frame exceeds the ILDA point budget.")
                }
                func component(_ i: Int) -> UInt8 {
                    UInt8((max(0, min(1, surface.color[i] * surface.brightness * surface.opacity)) * 255).rounded())
                }
                let red = component(0), green = component(1), blue = component(2)
                for (index, point) in points.enumerated() {
                    guard (-1e-8...1.00000001).contains(point.x), (-1e-8...1.00000001).contains(point.y) else {
                        throw SystemFailure(message: "\(surface.name): the vector centerline lies outside the output canvas.")
                    }
                    let x = Int16((min(1, max(0, point.x)) * 65535 - 32768).rounded())
                    let y = Int16(((1 - min(1, max(0, point.y))) * 65535 - 32768).rounded())
                    if index == 0 { result.append(ILDAPoint(x: x, y: y, blank: true)) }
                    result.append(ILDAPoint(x: x, y: y, red: red, green: green, blue: blue))
                    if index + 1 == points.count { result.append(ILDAPoint(x: x, y: y, blank: true)) }
                }
            }
            return result.isEmpty ? [ILDAPoint(x: 0, y: 0, blank: true)] : result
        }
    }
}
#endif
