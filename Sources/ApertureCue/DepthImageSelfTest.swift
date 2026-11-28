#if os(macOS)
import AppKit
import CoreVideo
import ImageIO
import MappingCore
import UniformTypeIdentifiers

@MainActor enum DepthImageSelfTest {
    static func run() -> Int32 {
        let started = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var samples: [[Int]] = []
        var errorMessage: String?
        do {
            try exercise(checks: &checks, samples: &samples)
        } catch {
            errorMessage = error.localizedDescription
            fputs("Depth image test failed: \(error.localizedDescription)\n", stderr)
        }
        var report: [String: Any] = [
            "passed": errorMessage == nil,
            "checks": checks,
            "checkCount": checks.count,
            "elapsedSeconds": ProcessInfo.processInfo.systemUptime - started,
            "fixtureCodecs": ["HEIF with DepthFloat32", "JPEG with DisparityFloat16"],
            "fixtureMapSize": [64, 32],
            "renderSize": [64, 32],
            "renderSamplesRGBA": samples,
            "hardwareVerification": false,
            "timestampUTC": ISO8601DateFormatter().string(from: Date())
        ]
        if let errorMessage { report["error"] = errorMessage }
        do {
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("artifacts/local/depth-image")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"), options: .atomic)
        } catch {
            fputs("Depth image report failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
        for check in checks { print("PASS depth image: " + check) }
        return errorMessage == nil ? 0 : 1
    }

    private static func exercise(checks: inout [String], samples: inout [[Int]]) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aperturecue-depth-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("Original.heic")
        try fixture(source, type: .heic, auxiliaryType: kCGImageAuxiliaryDataTypeDepth,
                    pixelFormat: kCVPixelFormatType_DepthFloat32, columns: [Float(0.5), 1, 1.5, 2])
        let original = try Data(contentsOf: source)
        let png = try DepthImageImport.previewPNG(from: source)
        let unrotated = try decodedPNG(png)
        try expect(unrotated.width == 64 && unrotated.height == 32, "Decoded depth dimensions changed")
        try expect([8, 24, 40, 56].map { unrotated.shade($0, 16) } == [255, 170, 85, 0],
                   "HEIF depth scaling failed")
        checks.append("HEIF auxiliary distance map turns nearer values brighter")

        let disparity = directory.appendingPathComponent("OriginalDisparity.jpg")
        try fixture(disparity, type: .jpeg, auxiliaryType: kCGImageAuxiliaryDataTypeDisparity,
                    pixelFormat: kCVPixelFormatType_DisparityFloat16, columns: [Float16(0.125), 0.375, 0.625, 0.875], orientation: .right)
        let rotated = try decodedPNG(DepthImageImport.previewPNG(from: disparity))
        try expect(rotated.width == 32 && rotated.height == 64, "JPEG EXIF orientation did not rotate the map")
        try expect([8, 24, 40, 56].map { rotated.shade(16, $0) } == [0, 85, 170, 255],
                   "JPEG disparity scaling or orientation handling failed")
        checks.append("JPEG auxiliary Float16 disparity follows EXIF orientation and maps larger disparity to brighter pixels")

        let colorOnly = directory.appendingPathComponent("ColorOnly.jpg")
        try fixture(colorOnly, type: .jpeg, auxiliaryType: nil, pixelFormat: kCVPixelFormatType_DepthFloat32,
                    columns: [Float(1), 1, 1, 1])
        do {
            _ = try DepthImageImport.previewPNG(from: colorOnly)
            throw SystemFailure(message: "Ordinary color-only JPEG unexpectedly supplied a depth map")
        } catch DepthImageImport.Failure.missingMap {}
        let constant = directory.appendingPathComponent("Constant.heic")
        try fixture(constant, type: .heic, auxiliaryType: kCGImageAuxiliaryDataTypeDepth,
                    pixelFormat: kCVPixelFormatType_DepthFloat32, columns: [Float(1), 1, 1, 1])
        try expect(try decodedPNG(DepthImageImport.previewPNG(from: constant)).shade(8, 16) == 128,
                   "Constant depth map did not select mid gray")
        checks.append("Color-only images give a useful error and constant depth uses a defined mid gray")

        let destination = directory.appendingPathComponent("Original-depth.png")
        let alias = directory.appendingPathComponent("Alias.png")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
        do {
            try DepthImageImport.write(png, to: alias, preserving: source)
            throw SystemFailure(message: "Depth export accepted a path aliasing the original")
        } catch DepthImageImport.Failure.originalFile {}
        try DepthImageImport.write(png, to: destination, preserving: source)
        try expect(try Data(contentsOf: source) == original, "Depth export changed the original")
        checks.append("Atomic PNG export preserves the selected HEIF, including when the output path aliases it")

        NSApplication.shared.setActivationPolicy(.prohibited)
        let editor = EditorController()
        editor.timer?.invalidate()
        defer { editor.dirty = false; editor.window?.close() }
        let surface = Surface(name: "Depth fixture", output: Point2.unitQuad)
        editor.project = Project(name: "Depth image fixture", surfaces: [surface], outputs: [OutputConfig()])
        editor.selectedID = surface.id
        editor.reconcile()
        editor.refresh()
        editor.importMediaFiles([destination])
        guard let asset = editor.project.assets.first(where: { $0.kind == "image" && $0.path == destination.path }),
              editor.project.surfaces.first?.mediaID == asset.id else {
            throw SystemFailure(message: "Depth PNG did not enter the standard media library and surface")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while editor.media.texture(for: asset.id) == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        guard editor.media.texture(for: asset.id) != nil else {
            throw SystemFailure(message: "The derived PNG never loaded as a production texture")
        }
        editor.updateRender()
        guard let render = editor.renderer.snapshot(width: 64, height: 32), let bytes = render.bitmapData else {
            throw SystemFailure(message: "Cannot read the production Metal composition")
        }
        samples = [8, 24, 40, 56].map { x in
            let offset = 16 * render.bytesPerRow + x * 4
            return (0..<4).map { Int(bytes[offset + $0]) }
        }
        let expected = [[255,255,255,255], [170,170,170,255], [85,85,85,255], [0,0,0,255]]
        try expect(zip(samples, expected).allSatisfy { actual, goal in
            zip(actual, goal).allSatisfy { abs($0 - $1) <= 3 }
        }, "Production composition shades differ from the exported gray map, saw \(samples)")
        checks.append("The imported depth image renders through the standard aperture surface and Metal compositor")
    }

    private struct DecodedPNG {
        let image: CGImage
        let bytes: Data
        var width: Int { image.width }
        var height: Int { image.height }

        func shade(_ x: Int, _ y: Int) -> Int { Int(bytes[y * image.bytesPerRow + x * (image.bitsPerPixel / 8)]) }
    }

    private static func decodedPNG(_ data: Data) throws -> DecodedPNG {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.bitsPerComponent == 8, [8, 24, 32].contains(image.bitsPerPixel),
              let bytes = image.dataProvider?.data as Data? else {
            throw SystemFailure(message: "Cannot decode the generated grayscale PNG")
        }
        return DecodedPNG(image: image, bytes: bytes)
    }

    private static func fixture<Sample>(_ destination: URL, type: UTType, auxiliaryType: CFString?,
                                        pixelFormat: OSType, columns: [Sample], orientation: CGImagePropertyOrientation = .up) throws {
        let width = 64
        let height = 32
        let color = Data(repeating: 110, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: color as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let encoder = CGImageDestinationCreateWithURL(destination as CFURL, type.identifier as CFString, 1, nil) else {
            throw SystemFailure(message: "Cannot create original depth fixture")
        }
        CGImageDestinationAddImage(encoder, image, [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        if let auxiliaryType {
            let values = (0..<(width * height)).map { columns[($0 % width) / 16] }
            let valuesData = values.withUnsafeBytes { Data($0) }
            let description: [String: Any] = ["Width": width, "Height": height,
                "BytesPerRow": width * MemoryLayout<Sample>.stride, "PixelFormat": pixelFormat]
            let auxiliary: [AnyHashable: Any] = [kCGImageAuxiliaryDataInfoData: valuesData,
                kCGImageAuxiliaryDataInfoDataDescription: description,
                kCGImageAuxiliaryDataInfoMetadata: CGImageMetadataCreateMutable()]
            CGImageDestinationAddAuxiliaryDataInfo(encoder, auxiliaryType, auxiliary as CFDictionary)
        }
        guard CGImageDestinationFinalize(encoder) else {
            throw SystemFailure(message: "Cannot encode original fixture in \(type.identifier)")
        }
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw SystemFailure(message: message) }
    }
}
#endif
