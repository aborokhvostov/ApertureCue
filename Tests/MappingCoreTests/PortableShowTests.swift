import Foundation
import XCTest
@testable import MappingCore

final class PortableShowTests: XCTestCase {
    func testManifestTimingAndFutureRejection() throws {
        let manifest = try PortableShowManifest(width: 160, height: 96, fps: 30, frameCount: 31,
                                                hasAudio: true, hasLighting: true, hasVectors: true)
        XCTAssertEqual(try JSONDecoder().decode(PortableShowManifest.self, from: JSONEncoder().encode(manifest)), manifest)
        XCTAssertEqual(manifest.microseconds(atFrame: 1), 33_333)
        XCTAssertEqual(manifest.microseconds(atFrame: 2), 66_667)
        XCTAssertEqual(manifest.microseconds(atFrame: 31), 1_033_333)
        let future = Data(#"{"version":2,"width":160,"height":96,"fps":30,"frameCount":31,"hasAudio":true,"hasLighting":true,"hasVectors":true}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(PortableShowManifest.self, from: future).validate())
        XCTAssertThrowsError(try PortableShowManifest(width: 160, height: 96, fps: 60, frameCount: 65_536,
                                                       hasAudio: false, hasLighting: false, hasVectors: true))
    }

    func testVectorFormatGoldenAndCorruption() throws {
        let blank = ILDAPoint(x: -32768, y: 32767, red: 255, blank: true)
        let paint = ILDAPoint(x: 123, y: -123, red: 3, green: 2, blue: 1)
        let frame = try ILDAFrame.encode([blank, paint], index: 0, total: 1)
        XCTAssertEqual(Array(frame.prefix(8)), [73, 76, 68, 65, 0, 0, 0, 5])
        XCTAssertEqual(Array(frame.suffix(16)), [128, 0, 127, 255, 64, 0, 0, 0, 0, 123, 255, 133, 128, 1, 2, 3])
        let file = frame + ILDAFrame.terminator
        XCTAssertEqual(try ILDAFrame.Sequence(data: file, frameCount: 1).points(at: 0), [blank, paint])
        XCTAssertThrowsError(try ILDAFrame.Sequence(data: frame, frameCount: 1))
        var malformed = file
        malformed[36] |= 0x80
        XCTAssertThrowsError(try ILDAFrame.Sequence(data: malformed, frameCount: 1))
    }
}
