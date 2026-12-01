#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import MappingCore
import UniformTypeIdentifiers

struct StructuredLightGrid: Codable, Equatable, Sendable {
    static let cellSizes = [1, 8, 16, 32, 64, 128]

    let raster: StructuredLightPlan
    let cellPixels: Int

    func makePlan() throws -> StructuredLightPlan {
        guard Self.cellSizes.contains(cellPixels) else {
            throw SystemFailure(message: "Unsupported scanner cell size.")
        }
        return try StructuredLightPlan(width: (raster.width + cellPixels - 1) / cellPixels,
                                       height: (raster.height + cellPixels - 1) / cellPixels)
    }

    var automaticThresholds: StructuredLightThresholds {
        .init(maximumPairDeviation: cellPixels == 1 ? 64 : 128)
    }
}

enum StructuredLightFiles {
    static let manifestName = "capture-plan.json"
    static let mapName = "correspondence.json"
    static let coverageName = "coverage.png"
    static let previewName = "projector-coordinates.png"

    struct Manifest: Codable {
        var format = "ApertureCue Structured Light Capture"
        var version = 1
        let projector: StructuredLightPlan
        let frames: [String]
        var grid: StructuredLightGrid? = nil
    }

    struct MapFile: Codable {
        var format = "ApertureCue Structured Light Map"
        var version = 1
        let cameraWidth: Int
        let cameraHeight: Int
        let projectorWidth: Int
        let projectorHeight: Int
        var encoding = "base64-uint32-le-row-major-projector-index-plus-one"
        let coordinates: Data
        let summary: StructuredLightSummary
        let thresholds: StructuredLightThresholds
        var grid: StructuredLightGrid? = nil
    }

    struct Export: Sendable {
        let folder: URL
        let frameCount: Int
        let summary: StructuredLightSummary?
    }

    struct StagedPackage: Sendable {
        let staging: URL
        let destination: URL

        func publish() throws {
            try FileManager.default.moveItem(at: staging, to: destination)
        }

        func discard() {
            try? FileManager.default.removeItem(at: staging)
        }
    }

    static func exportPatterns(_ plan: StructuredLightPlan, in parent: URL) throws -> Export {
        let directory = try makePackage(in: parent, prefix: "Scanner Patterns") { staging in
            try writeManifest(plan, to: staging)
            for frame in plan.frames {
                try writePNG(try plan.pattern(for: frame.index), width: plan.width, height: plan.height, components: 1,
                             to: staging.appendingPathComponent(frame.fileName))
            }
        }
        return Export(folder: directory, frameCount: plan.frames.count, summary: nil)
    }

    static func decodeCaptures(in folder: URL, thresholds: StructuredLightThresholds) throws -> Export {
        let parent = folder.resolvingSymlinksInPath().standardizedFileURL
        let manifestURL = try file(named: manifestName, in: parent, limit: 16_384)
        let handle = try FileHandle(forReadingFrom: manifestURL)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 16_385), !data.isEmpty, data.count <= 16_384 else {
            throw SystemFailure(message: "Capture plan is empty or exceeds 16 KiB.")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        let plan = manifest.projector
        guard manifest.format == Manifest(projector: plan, frames: []).format,
              manifest.frames == plan.frames.map(\.fileName) else {
            throw SystemFailure(message: "Capture plan format or ordered filenames do not match the projector plan.")
        }
        switch (manifest.version, manifest.grid) {
        case (1, nil): break
        case (2, let grid?) where grid.cellPixels > 1:
            guard try grid.makePlan() == plan else {
                throw SystemFailure(message: "Capture grid dimensions do not match its projector raster and cell size.")
            }
        default:
            throw SystemFailure(message: "Unsupported capture plan version or missing scanner grid.")
        }
        guard let first = manifest.frames.first else { throw SystemFailure(message: "Capture plan has no frames.") }
        let reference = try openCapture(first, in: parent)
        let width = reference.width, height = reference.height
        _ = try plan.validateCaptureSize(cameraWidth: width, cameraHeight: height)
        var captures = [try grayscale(reference)]
        for name in manifest.frames.dropFirst() {
            let image = try openCapture(name, in: parent)
            guard image.width == width, image.height == height else {
                throw SystemFailure(message: "\(name) must have the same pixel dimensions as \(first).")
            }
            captures.append(try grayscale(image))
        }
        let map = try plan.decode(frames: captures, cameraWidth: width, cameraHeight: height, thresholds: thresholds)
        captures.removeAll()
        let directory = try makePackage(in: parent, prefix: "Scanner Map") { staging in
            try writeMap(map, grid: manifest.grid, thresholds: thresholds, to: staging)
        }
        return Export(folder: directory, frameCount: manifest.frames.count, summary: map.summary)
    }

    static func writeManifest(_ plan: StructuredLightPlan, grid: StructuredLightGrid? = nil, to directory: URL) throws {
        let manifest = Manifest(version: grid == nil ? 1 : 2, projector: plan, frames: plan.frames.map(\.fileName), grid: grid)
        try encode(manifest, to: directory.appendingPathComponent(manifestName))
    }

    private static func writeMap(_ map: StructuredLightMap, grid: StructuredLightGrid?, thresholds: StructuredLightThresholds, to folder: URL) throws {
        let packed = map.indices.map(\.littleEndian).withUnsafeBytes { Data($0) }
        let file = MapFile(version: grid == nil ? 1 : 2, cameraWidth: map.cameraWidth, cameraHeight: map.cameraHeight,
                           projectorWidth: map.projectorWidth, projectorHeight: map.projectorHeight,
                           coordinates: packed, summary: map.summary, thresholds: thresholds, grid: grid)
        try encode(file, to: folder.appendingPathComponent(mapName))
        let coverage = Data(map.indices.map { $0 == 0 ? 0 : 255 })
        try writePNG(coverage, width: map.cameraWidth, height: map.cameraHeight, components: 1,
                     to: folder.appendingPathComponent(coverageName))
        var preview = Data(count: map.indices.count * 3)
        preview.withUnsafeMutableBytes { raw in
            let rgb = raw.bindMemory(to: UInt8.self)
            for (index, value) in map.indices.enumerated() where value > 0 {
                let pixel = Int(value) - 1
                rgb[index * 3] = UInt8((pixel % map.projectorWidth) * 255 / max(1, map.projectorWidth - 1))
                rgb[index * 3 + 1] = UInt8((pixel / map.projectorWidth) * 255 / max(1, map.projectorHeight - 1))
                rgb[index * 3 + 2] = 128
            }
        }
        try writePNG(preview, width: map.cameraWidth, height: map.cameraHeight, components: 3,
                     to: folder.appendingPathComponent(previewName))
    }

    private static func openCapture(_ name: String, in parent: URL) throws -> CGImage {
        let url = try file(named: name, in: parent, limit: 48 * 1024 * 1024)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options), CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as NSDictionary?,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...StructuredLightPlan.maximumDimension).contains(width),
              (1...StructuredLightPlan.maximumDimension).contains(height), width * height <= StructuredLightPlan.maximumFramePixels,
              (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == width, image.height == height, image.bitsPerComponent <= 16 else {
            throw SystemFailure(message: "\(name) must be one PNG with baked orientation and bounded pixel dimensions.")
        }
        return image
    }

    private static func grayscale(_ image: CGImage) throws -> Data {
        let count = image.width * image.height
        var rgba = Data(count: count * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard rendered else { throw SystemFailure(message: "Could not read PNG capture pixels.") }
        var gray = Data(count: count)
        let opaque = gray.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
            rgba.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                opaqueLuma(source.bindMemory(to: UInt8.self), into: target.bindMemory(to: UInt8.self))
            }
        }
        guard opaque else { throw SystemFailure(message: "Capture PNGs must be opaque.") }
        return gray
    }

    private static func opaqueLuma(_ rgba: UnsafeBufferPointer<UInt8>, into gray: UnsafeMutableBufferPointer<UInt8>) -> Bool {
        for index in gray.indices {
            let source = index * 4
            guard rgba[source + 3] == 255 else { return false }
            let red = 77 * Int(rgba[source])
            let green = 150 * Int(rgba[source + 1])
            let blue = 29 * Int(rgba[source + 2])
            let weighted = red + green + blue + 128
            gray[index] = UInt8(weighted / 256)
        }
        return true
    }

    static func writePNG(_ bytes: Data, width: Int, height: Int, components: Int, to url: URL) throws {
        guard (1...StructuredLightPlan.maximumDimension).contains(width),
              (1...StructuredLightPlan.maximumDimension).contains(height), width * height <= StructuredLightPlan.maximumFramePixels,
              components == 1 || components == 3, bytes.count == width * height * components else {
            throw SystemFailure(message: "Invalid PNG pixel buffer for \(url.lastPathComponent).")
        }
        let color = components == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: components * 8,
                                  bytesPerRow: width * components, space: color, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw SystemFailure(message: "Could not create \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw SystemFailure(message: "Could not save \(url.lastPathComponent).") }
    }

    private static func file(named name: String, in parent: URL, limit: Int) throws -> URL {
        let candidate = parent.appendingPathComponent(name)
        let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard let values, values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, (1...limit).contains(bytes) else {
            throw SystemFailure(message: "Missing, linked, or oversized scanner file \(name).")
        }
        return candidate
    }

    private static func makePackage(in parent: URL, prefix: String, write: (URL) throws -> Void) throws -> URL {
        let package = try stagePackage(in: parent, prefix: prefix)
        defer { package.discard() }
        try write(package.staging)
        try package.publish()
        return package.destination
    }

    static func stagePackage(in parent: URL, prefix: String) throws -> StagedPackage {
        let suffix = UUID().uuidString.lowercased()
        let staged = parent.appendingPathComponent(".aperturecue-scan-\(suffix)", isDirectory: true)
        let final = parent.appendingPathComponent("\(prefix) \(suffix.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        return StagedPackage(staging: staged, destination: final)
    }

    static func encode<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .withoutOverwriting)
    }
}
#endif
