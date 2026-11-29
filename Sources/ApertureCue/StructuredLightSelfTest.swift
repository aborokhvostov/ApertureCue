#if os(macOS)
import Foundation
import ImageIO
import MappingCore

enum StructuredLightSelfTest {
    private struct Fixture {
        let folder: URL
        let expected: [UInt32]
    }

    static func generateFixture(in parent: URL) throws -> URL { try capture(in: parent).folder }

    static func run() -> Int32 {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ApertureCueStructuredLight-" + UUID().uuidString)
        let report = URL(fileURLWithPath: manager.currentDirectoryPath)
            .appendingPathComponent("artifacts/local/structured-light/report.json")
        let started = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var counts: [String: Int] = [:]
        var detail: String?
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: folder) }
            let plan = try StructuredLightPlan(width: 11, height: 7)
            let output = try StructuredLightFiles.exportPatterns(plan, in: folder)
            let archived = try JSONDecoder().decode(StructuredLightFiles.Manifest.self,
                                                     from: Data(contentsOf: output.folder.appendingPathComponent(StructuredLightFiles.manifestName)))
            try require(archived.projector == plan && archived.frames == plan.frames.map(\.fileName) && output.frameCount == 16,
                        "Pattern package lost the expected order or projector dimensions.")
            let identity = try StructuredLightFiles.decodeCaptures(in: output.folder, thresholds: .init())
            let identityMap = try map(in: identity.folder)
            try require(words(identityMap.coordinates) == (1...77).map(UInt32.init), "Exported PNGs did not round-trip their exact pixel orientation and order.")
            checks.append("Numbered PNG export and manifest round-trip every projector pixel without axis inversion")

            let fixture = try capture(in: folder)
            let decoded = try StructuredLightFiles.decodeCaptures(in: fixture.folder, thresholds: .init())
            let artifact = try map(in: decoded.folder)
            try require(artifact.cameraWidth == 7 && artifact.cameraHeight == 4 && artifact.projectorWidth == 11 && artifact.projectorHeight == 7,
                        "Map file mixed up the camera and projector dimensions.")
            try require(words(artifact.coordinates) == fixture.expected, "The packed map did not match the independent warped-ray oracle.")
            counts = ["valid": artifact.summary.valid, "shadow": artifact.summary.shadow,
                      "lowPairContrast": artifact.summary.lowPairContrast, "inconsistentPair": artifact.summary.inconsistentPair,
                      "outOfRange": artifact.summary.outOfRange]
            try require(counts == ["valid": 25, "shadow": 1, "lowPairContrast": 1, "inconsistentPair": 1, "outOfRange": 0],
                        "The reject counters did not identify the deliberately changed samples: \(counts)")
            checks.append("PNG decoding reproduces the synthetic nonidentity camera map and classifies three invalid rays")

            for name in [StructuredLightFiles.coverageName, StructuredLightFiles.previewName] {
                let url = decoded.folder.appendingPathComponent(name)
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      image.width == 7, image.height == 4 else { throw SystemFailure(message: "Map preview missing or incorrectly shaped: \(name)") }
            }
            let repeated = try StructuredLightFiles.decodeCaptures(in: fixture.folder, thresholds: .init())
            let first = try Data(contentsOf: decoded.folder.appendingPathComponent(StructuredLightFiles.mapName))
            let second = try Data(contentsOf: repeated.folder.appendingPathComponent(StructuredLightFiles.mapName))
            try require(repeated.folder != decoded.folder && first == second, "Repeat decode replaced a result or changed deterministic map bytes.")
            checks.append("Coverage and coordinate previews match the camera shape, and repeated decode preserves previous maps")

            guard let last = plan.frames.last else { throw SystemFailure(message: "Scanner fixture lacks pattern frames.") }
            let damaged = fixture.folder.appendingPathComponent(last.fileName)
            try StructuredLightFiles.writePNG(Data(repeating: 0, count: 2), width: 2, height: 1, components: 1, to: damaged)
            var rejected = false
            do { _ = try StructuredLightFiles.decodeCaptures(in: fixture.folder, thresholds: .init()) }
            catch { rejected = error.localizedDescription.contains("same pixel dimensions") }
            let resultFolders = try manager.contentsOfDirectory(atPath: fixture.folder.path).filter { $0.hasPrefix("Scanner Map") }
            try require(rejected && resultFolders.count == 2, "A wrong-size capture produced a partial or replacement map.")
            checks.append("A malformed capture fails with a diagnostic and leaves no partial output")
        } catch {
            detail = error.localizedDescription
        }
        var record: [String: Any] = ["passed": detail == nil, "checkCount": checks.count, "checks": checks, "counts": counts,
                                     "cameraResolution": [7, 4], "projectorResolution": [11, 7], "frameCount": 16,
                                     "elapsedSeconds": ProcessInfo.processInfo.systemUptime - started, "hardwareVerification": false,
                                     "timestampUTC": ISO8601DateFormatter().string(from: Date())]
        if let detail { record["failure"] = detail; fputs("FAIL structured light: \(detail)\n", stderr) }
        do {
            try manager.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: report)
        } catch {
            fputs("Scanner test report failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
        for check in checks { print("PASS structured light: " + check) }
        return detail == nil ? 0 : 1
    }

    private static func capture(in parent: URL) throws -> Fixture {
        let plan = try StructuredLightPlan(width: 11, height: 7)
        let cameraWidth = 7, cameraHeight = 4
        let folder = parent.appendingPathComponent("Original Scanner Capture \(UUID().uuidString.prefix(8))", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try StructuredLightFiles.writeManifest(plan, to: folder)
            let rays: [Int] = (0..<(cameraWidth * cameraHeight)).map { index in
                let x = index % cameraWidth, y = index / cameraWidth
                return ((3 * x + 2 * y + 1) % 7) * 11 + (2 * x + y) % 11
            }
            for frame in plan.frames {
                let intensity = try plan.pattern(for: frame.index)
                var rgb = Data()
                for (index, ray) in rays.enumerated() {
                    var brightness: UInt8 = intensity[ray] == 0 ? 24 : 216
                    if index == 0 && frame.index < 2 { brightness = frame.index == 0 ? 24 : 30 }
                    if index == 1 && (2...3).contains(frame.index) { brightness = 120 }
                    if index == 2 && (2...3).contains(frame.index) { brightness = frame.index == 2 ? 245 : 110 }
                    rgb.append(contentsOf: [brightness, brightness, brightness])
                }
                try StructuredLightFiles.writePNG(rgb, width: cameraWidth, height: cameraHeight, components: 3,
                                                  to: folder.appendingPathComponent(frame.fileName))
            }
            return Fixture(folder: folder, expected: rays.enumerated().map { $0.offset < 3 ? 0 : UInt32($0.element + 1) })
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    private static func map(in folder: URL) throws -> StructuredLightFiles.MapFile {
        try JSONDecoder().decode(StructuredLightFiles.MapFile.self,
                                 from: Data(contentsOf: folder.appendingPathComponent(StructuredLightFiles.mapName)))
    }

    private static func words(_ data: Data) -> [UInt32] {
        data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 4).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)) }
        }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw SystemFailure(message: message) }
    }
}
#endif
