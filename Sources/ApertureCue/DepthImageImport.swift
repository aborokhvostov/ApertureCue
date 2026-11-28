#if os(macOS)
import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts a still image's auxiliary depth map to ordinary projection artwork.
/// The values are normalized within this map, regardless of its accuracy or unit.
enum DepthImageImport {
    private static let maxInputBytes = 256 * 1024 * 1024
    private static let maxEdge = 4096

    enum Failure: LocalizedError {
        case unsupportedImage, missingMap, unsupportedMap, oversizedMap, noUsableDepth, exportFailed, originalFile

        var errorDescription: String? {
            switch self {
            case .unsupportedImage: return "Choose a readable HEIF or JPEG image no larger than 256 MiB."
            case .missingMap: return "This image has no embedded depth or disparity map."
            case .unsupportedMap: return "The embedded depth or disparity map could not be decoded."
            case .oversizedMap: return "The embedded depth map exceeds 4096 pixels on one edge."
            case .noUsableDepth: return "The depth map has no finite positive samples."
            case .exportFailed: return "The derived depth image could not be encoded as PNG."
            case .originalFile: return "Save the depth image to a separate PNG to preserve the original."
            }
        }
    }

    static func previewPNG(from url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true,
              let size = info.fileSize, (1...maxInputBytes).contains(size),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier),
              type.conforms(to: .heif) || type.conforms(to: .heic) || type.conforms(to: .jpeg) else {
            throw Failure.unsupportedImage
        }

        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard index < CGImageSourceGetCount(source) else { throw Failure.unsupportedImage }
        guard let auxiliary = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeDepth)
                ?? CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypeDisparity) else {
            throw Failure.missingMap
        }
        guard let representation = auxiliary as? [AnyHashable: Any],
              let description = representation[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
              let width = description["Width"] as? Int, let height = description["Height"] as? Int,
              width > 0, height > 0 else { throw Failure.unsupportedMap }
        guard width <= maxEdge, height <= maxEdge else { throw Failure.oversizedMap }
        guard var depth = try? AVDepthData(fromDictionaryRepresentation: representation) else {
            throw Failure.unsupportedMap
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        if let value = properties?[kCGImagePropertyOrientation] as? UInt32,
           let orientation = CGImagePropertyOrientation(rawValue: value), orientation != .up {
            depth = depth.applyingExifOrientation(orientation)
        }
        let nearerIsGreater: Bool
        let format: OSType
        switch depth.depthDataType {
        case kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DepthFloat32:
            nearerIsGreater = false
            format = kCVPixelFormatType_DepthFloat32
        case kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DisparityFloat32:
            nearerIsGreater = true
            format = kCVPixelFormatType_DisparityFloat32
        default: throw Failure.unsupportedMap
        }
        if depth.depthDataType != format {
            guard depth.availableDepthDataTypes.contains(format) else { throw Failure.unsupportedMap }
            depth = depth.converting(toDepthDataType: format)
        }
        return try png(from: depth.depthDataMap, nearerIsGreater: nearerIsGreater)
    }

    static func write(_ png: Data, to destination: URL, preserving source: URL) throws {
        guard destination.standardizedFileURL.resolvingSymlinksInPath() != source.standardizedFileURL.resolvingSymlinksInPath() else {
            throw Failure.originalFile
        }
        try png.write(to: destination, options: .atomic)
    }

    private static func png(from pixels: CVPixelBuffer, nearerIsGreater: Bool) throws -> Data {
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard (1...maxEdge).contains(width), (1...maxEdge).contains(height) else { throw Failure.oversizedMap }
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        guard stride >= width * MemoryLayout<Float>.stride,
              stride.isMultiple(of: MemoryLayout<Float>.alignment),
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
            throw Failure.unsupportedMap
        }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { throw Failure.unsupportedMap }

        var minimum = Float.infinity
        var maximum = -Float.infinity
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
            for value in UnsafeBufferPointer(start: row, count: width) where value.isFinite && value > 0 {
                minimum = min(minimum, value)
                maximum = max(maximum, value)
            }
        }
        guard minimum.isFinite else { throw Failure.noUsableDepth }
        let range = Double(maximum) - Double(minimum)
        var shades = Data(count: width * height * 4)
        shades.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    let value = row[x]
                    guard value.isFinite, value > 0 else { continue }
                    let lowDistance = nearerIsGreater ? Double(value) - Double(minimum) : Double(maximum) - Double(value)
                    let shade: UInt8 = range == 0 ? 128 : UInt8((255 * lowDistance / range).rounded())
                    let offset = (y * width + x) * 4
                    bytes[offset] = shade
                    bytes[offset + 1] = shade
                    bytes[offset + 2] = shade
                }
            }
        }
        let output = NSMutableData()
        // Materialize all three RGB components for the ordinary Metal image texture.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: shades as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.exportFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.exportFailed }
        return output as Data
    }
}
#endif
