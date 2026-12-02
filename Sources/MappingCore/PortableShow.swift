import Foundation

/// A baked projection output and optional data sharing the movie's zero point.
/// Fixed filenames keep the package relocatable and exclude external references.
public struct PortableShowManifest: Codable, Equatable, Sendable {
    public static let folderExtension = "acshow"
    public static let filename = "show.json"
    public static let movieFilename = "video.mp4"
    public static let soundFilename = "audio.wav"
    public static let lightFilename = "lights.acdmx"
    public static let vectorFilename = "vectors.ild"
    public let version: Int
    public let width: Int
    public let height: Int
    public let fps: Int
    public let frameCount: Int
    public let hasAudio: Bool
    public let hasLighting: Bool
    public let hasVectors: Bool

    public init(width: Int, height: Int, fps: Int, frameCount: Int, hasAudio: Bool, hasLighting: Bool, hasVectors: Bool) throws {
        version = 1
        self.width = width
        self.height = height
        self.fps = fps
        self.frameCount = frameCount
        self.hasAudio = hasAudio
        self.hasLighting = hasLighting
        self.hasVectors = hasVectors
        try validate()
    }

    public func validate() throws {
        guard version == 1, (2...4096).contains(width), (2...4096).contains(height),
              width.isMultiple(of: 2), height.isMultiple(of: 2), width * height <= 8_388_608,
              (1...60).contains(fps), (1...(fps * 3600)).contains(frameCount),
              !hasVectors || frameCount <= ILDAFrame.maximumFrames else {
            throw ProjectError.invalid("unsupported portable show manifest version, dimensions or timing")
        }
    }

    public var duration: Double { Double(frameCount) / Double(fps) }
    public func microseconds(atFrame index: Int) -> UInt64 {
        (UInt64(index) * 1_000_000 + UInt64(fps) / 2) / UInt64(fps)
    }
}

public struct ILDAPoint: Equatable, Sendable {
    public let x: Int16
    public let y: Int16
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let blank: Bool

    public init(x: Int16, y: Int16, red: UInt8 = 0, green: UInt8 = 0, blue: UInt8 = 0, blank: Bool = false) {
        self.x = x
        self.y = y
        self.red = blank ? 0 : red
        self.green = blank ? 0 : green
        self.blue = blank ? 0 : blue
        self.blank = blank
    }
}

/// ILDA IDTF Format 5, restricted to the single 2D track this exporter writes.
public enum ILDAFrame {
    public static let maximumFrames = 65_535
    public static let maximumFileBytes = 32 * 1024 * 1024
    private static let headerBytes = 32
    private static let pointBytes = 8

    public static func encode(_ points: [ILDAPoint], index: Int, total: Int) throws -> Data {
        guard (1...maximumFrames).contains(total), (0..<total).contains(index),
              (1...Int(UInt16.max)).contains(points.count) else { throw ProjectError.invalid("ILDA frame or point count") }
        var data = header(count: points.count, index: index, total: total)
        data.reserveCapacity(headerBytes + points.count * pointBytes)
        for (offset, point) in points.enumerated() {
            append(UInt16(bitPattern: point.x), to: &data)
            append(UInt16(bitPattern: point.y), to: &data)
            let status: UInt8 = (point.blank ? 0x40 : 0) | (offset + 1 == points.count ? 0x80 : 0)
            data.append(contentsOf: [status, point.blue, point.green, point.red])
        }
        return data
    }

    public static var terminator: Data { header(count: 0, index: 0, total: 0) }

    private static func header(count: Int, index: Int, total: Int) -> Data {
        var data = Data("ILDA".utf8)
        data.append(contentsOf: [0, 0, 0, 5])
        data.append(contentsOf: "ACVECTORAPERTURE".utf8)
        for value in [count, index, total, 0] { append(UInt16(value), to: &data) }
        return data
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }

    public struct Sequence: Sendable {
        private let data: Data
        private let records: [Range<Int>]
        public var frameCount: Int { records.count }

        public init(data: Data, frameCount: Int) throws {
            guard (1...maximumFrames).contains(frameCount), data.count <= maximumFileBytes else {
                throw ProjectError.invalid("ILDA sequence exceeds its frame or file limit")
            }
            let bytes = Data(data)
            var records: [Range<Int>] = []
            var offset = 0
            for frame in 0..<frameCount {
                guard bytes.count - offset >= headerBytes, Self.headerIsFormat5(bytes, offset),
                      Self.word(bytes, offset + 26) == frame, Self.word(bytes, offset + 28) == frameCount,
                      bytes[offset + 30] == 0 else { throw ProjectError.invalid("unexpected ILDA frame header") }
                let count = Self.word(bytes, offset + 24)
                let start = offset + headerBytes
                let end = start + count * pointBytes
                guard count > 0, end <= bytes.count else { throw ProjectError.invalid("truncated or empty ILDA frame") }
                for point in stride(from: start, to: end, by: pointBytes) {
                    guard (bytes[point + 4] & 0x80 != 0) == (point + pointBytes == end) else {
                        throw ProjectError.invalid("invalid ILDA last point marker")
                    }
                }
                records.append(start..<end)
                offset = end
            }
            guard bytes.count - offset == headerBytes, Self.headerIsFormat5(bytes, offset),
                  Self.word(bytes, offset + 24) == 0 else { throw ProjectError.invalid("missing ILDA end header") }
            self.data = bytes
            self.records = records
        }

        public func points(at index: Int) -> [ILDAPoint] {
            guard records.indices.contains(index) else { return [] }
            let range = records[index]
            return stride(from: range.lowerBound, to: range.upperBound, by: pointBytes).map { offset in
                ILDAPoint(x: Int16(bitPattern: UInt16(Self.word(data, offset))),
                          y: Int16(bitPattern: UInt16(Self.word(data, offset + 2))),
                          red: data[offset + 7], green: data[offset + 6], blue: data[offset + 5], blank: data[offset + 4] & 0x40 != 0)
            }
        }

        private static func headerIsFormat5(_ bytes: Data, _ offset: Int) -> Bool {
            bytes[offset..<(offset + 4)].elementsEqual("ILDA".utf8) && bytes[offset + 7] == 5
        }

        private static func word(_ bytes: Data, _ offset: Int) -> Int {
            Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }
    }
}
