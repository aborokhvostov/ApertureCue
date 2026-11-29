import Foundation

public enum StructuredLightError: LocalizedError, Equatable {
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): return "Invalid structured-light scan: " + detail
        }
    }
}

public struct StructuredLightFrame: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case black, white
        case column(bit: Int, inverse: Bool)
        case row(bit: Int, inverse: Bool)
    }

    public let index: Int
    public let kind: Kind

    public var fileName: String {
        let stem: String
        switch kind {
        case .black: stem = "black"
        case .white: stem = "white"
        case .column(let bit, let inverse): stem = "x\(bit)" + (inverse ? "-inverse" : "")
        case .row(let bit, let inverse): stem = "y\(bit)" + (inverse ? "-inverse" : "")
        }
        return String(format: "%03d", Int32(index)) + "-" + stem + ".png"
    }
}

public struct StructuredLightThresholds: Codable, Equatable, Sendable {
    public var referenceContrast: Int
    public var pairContrast: Int
    public var maximumPairDeviation: Int

    public init(referenceContrast: Int = 16, pairContrast: Int = 12, maximumPairDeviation: Int = 64) {
        self.referenceContrast = referenceContrast
        self.pairContrast = pairContrast
        self.maximumPairDeviation = maximumPairDeviation
    }

    public func validate() throws {
        guard (1...255).contains(referenceContrast), (1...255).contains(pairContrast),
              (0...510).contains(maximumPairDeviation) else {
            throw StructuredLightError.invalid("contrast thresholds must be 1…255 and pair deviation must be 0…510")
        }
    }
}

public struct StructuredLightSummary: Codable, Equatable, Sendable {
    public let valid: Int
    public let shadow: Int
    public let lowPairContrast: Int
    public let inconsistentPair: Int
    public let outOfRange: Int
}

public struct StructuredLightMap: Equatable, Sendable {
    public let cameraWidth: Int
    public let cameraHeight: Int
    public let projectorWidth: Int
    public let projectorHeight: Int
    /// Camera pixels in row-major order, with the top-left origin. Zero is
    /// invalid. Every other value is 1 + (projector y * projector width + x).
    public let indices: [UInt32]
    public let summary: StructuredLightSummary
}

public struct StructuredLightPlan: Codable, Equatable, Sendable {
    public static let maximumDimension = 4096
    public static let maximumFramePixels = 8 * 1024 * 1024
    public static let maximumCaptureBytes = 128 * 1024 * 1024

    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) throws {
        _ = try Self.framePixels(width: width, height: height, name: "projector")
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey { case width, height }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(width: values.decode(Int.self, forKey: .width), height: values.decode(Int.self, forKey: .height))
    }

    private var columnBitCount: Int { Int.bitWidth - (width - 1).leadingZeroBitCount }
    private var rowBitCount: Int { Int.bitWidth - (height - 1).leadingZeroBitCount }
    public var frameCount: Int { 2 + 2 * (columnBitCount + rowBitCount) }

    /// Capture order is fixed: references, columns, then rows. Each axis uses
    /// most-significant Gray bit first, with each inverse immediately following.
    public var frames: [StructuredLightFrame] {
        var kinds: [StructuredLightFrame.Kind] = [.black, .white]
        for bit in (0..<columnBitCount).reversed() {
            kinds.append(contentsOf: [.column(bit: bit, inverse: false), .column(bit: bit, inverse: true)])
        }
        for bit in (0..<rowBitCount).reversed() {
            kinds.append(contentsOf: [.row(bit: bit, inverse: false), .row(bit: bit, inverse: true)])
        }
        return kinds.enumerated().map { StructuredLightFrame(index: $0.offset, kind: $0.element) }
    }

    public func validateCaptureSize(cameraWidth: Int, cameraHeight: Int) throws -> Int {
        let pixels = try Self.framePixels(width: cameraWidth, height: cameraHeight, name: "camera")
        guard pixels <= Self.maximumCaptureBytes / frameCount else {
            throw StructuredLightError.invalid("grayscale captures exceed the 128 MiB stack budget")
        }
        return pixels
    }

    public func pattern(for index: Int) throws -> Data {
        guard (0..<frameCount).contains(index) else {
            throw StructuredLightError.invalid("pattern index is outside the plan")
        }
        switch frames[index].kind {
        case .black: return Data(repeating: 0, count: width * height)
        case .white: return Data(repeating: 255, count: width * height)
        case .column(let bit, let inverse):
            let stripe = (0..<width).map { Self.intensity(at: $0, bit: bit, inverse: inverse) }
            var pattern = Data(count: width * height)
            pattern.withUnsafeMutableBytes { destination in
                stripe.withUnsafeBytes { source in
                    for y in 0..<height {
                        destination.baseAddress!.advanced(by: y * width).copyMemory(from: source.baseAddress!, byteCount: width)
                    }
                }
            }
            return pattern
        case .row(let bit, let inverse):
            var pattern = Data(count: width * height)
            pattern.withUnsafeMutableBytes { destination in
                let bytes = destination.bindMemory(to: UInt8.self)
                for y in 0..<height {
                    bytes.baseAddress!.advanced(by: y * width).initialize(repeating: Self.intensity(at: y, bit: bit, inverse: inverse), count: width)
                }
            }
            return pattern
        }
    }

    /// A pixel is rejected at the first failing test in capture order. The
    /// complementary intensity sum catches some exposure and scene changes.
    public func decode(frames: [Data], cameraWidth: Int, cameraHeight: Int,
                       thresholds: StructuredLightThresholds = .init()) throws -> StructuredLightMap {
        try thresholds.validate()
        let pixels = try validateCaptureSize(cameraWidth: cameraWidth, cameraHeight: cameraHeight)
        guard frames.count == frameCount, frames.allSatisfy({ $0.count == pixels }) else {
            throw StructuredLightError.invalid("expected \(frameCount) grayscale captures with \(pixels) bytes each")
        }

        let lastColumnCapture = 2 + 2 * columnBitCount
        let endCapture = frameCount
        return Self.withCaptureBytes(frames) { captures in
            var indices = [UInt32](repeating: 0, count: pixels)
            var counts = (valid: 0, shadow: 0, lowPair: 0, inconsistent: 0, outOfRange: 0)
            indices.withUnsafeMutableBufferPointer { output in
                pixelLoop: for pixel in 0..<pixels {
                    let black = Int(captures[0][pixel]), white = Int(captures[1][pixel])
                    guard white - black >= thresholds.referenceContrast else {
                        counts.shadow += 1
                        continue
                    }
                    var x = 0, y = 0
                    for pair in stride(from: 2, to: endCapture, by: 2) {
                        let standard = Int(captures[pair][pixel]), inverse = Int(captures[pair + 1][pixel])
                        guard abs(standard - inverse) >= thresholds.pairContrast else {
                            counts.lowPair += 1
                            continue pixelLoop
                        }
                        guard abs(standard + inverse - white - black) <= thresholds.maximumPairDeviation else {
                            counts.inconsistent += 1
                            continue pixelLoop
                        }
                        let grayBit = standard > inverse ? 1 : 0
                        // A Gray bit flips the corresponding binary prefix bit.
                        if pair < lastColumnCapture { x = (x << 1) | ((x & 1) ^ grayBit) }
                        else { y = (y << 1) | ((y & 1) ^ grayBit) }
                    }
                    guard x < width, y < height else {
                        counts.outOfRange += 1
                        continue
                    }
                    output[pixel] = UInt32(y * width + x + 1)
                    counts.valid += 1
                }
            }
            let summary = StructuredLightSummary(valid: counts.valid, shadow: counts.shadow, lowPairContrast: counts.lowPair,
                                                 inconsistentPair: counts.inconsistent, outOfRange: counts.outOfRange)
            return StructuredLightMap(cameraWidth: cameraWidth, cameraHeight: cameraHeight,
                                      projectorWidth: width, projectorHeight: height, indices: indices, summary: summary)
        }
    }

    private static func intensity(at coordinate: Int, bit: Int, inverse: Bool) -> UInt8 {
        let gray = coordinate ^ (coordinate >> 1)
        let on = ((gray >> bit) & 1) != 0
        return on != inverse ? 255 : 0
    }

    private static func framePixels(width: Int, height: Int, name: String) throws -> Int {
        guard (1...maximumDimension).contains(width), (1...maximumDimension).contains(height),
              width <= maximumFramePixels / height else {
            throw StructuredLightError.invalid("\(name) image must fit 4096 per side and 8,388,608 pixels")
        }
        return width * height
    }

    /// Keep Data storage borrowed until decoding returns. This avoids another
    /// copy of the whole capture stack and also handles sliced Data at offset 0.
    private static func withCaptureBytes<Result>(_ frames: [Data],
        body: ([UnsafeBufferPointer<UInt8>]) -> Result) -> Result {
        var buffers: [UnsafeBufferPointer<UInt8>] = []
        buffers.reserveCapacity(frames.count)
        func borrow(_ index: Int) -> Result {
            guard index < frames.count else { return body(buffers) }
            return frames[index].withUnsafeBytes { capture in
                buffers.append(capture.bindMemory(to: UInt8.self))
                defer { buffers.removeLast() }
                return borrow(index + 1)
            }
        }
        return borrow(0)
    }
}
