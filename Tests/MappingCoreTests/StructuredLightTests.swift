import Foundation
import XCTest
@testable import MappingCore

final class StructuredLightTests: XCTestCase {
    func testPatternOrderAndExactComplementPixels() throws {
        let plan = try StructuredLightPlan(width: 5, height: 3)
        XCTAssertEqual(plan.frameCount, 12)
        XCTAssertEqual(plan.frames.map(\.index), Array(0..<12))
        XCTAssertEqual(plan.frames.map(\.fileName), [
            "000-black.png", "001-white.png", "002-x2.png", "003-x2-inverse.png",
            "004-x1.png", "005-x1-inverse.png", "006-x0.png", "007-x0-inverse.png",
            "008-y1.png", "009-y1-inverse.png", "010-y0.png", "011-y0-inverse.png",
        ])
        XCTAssertEqual(try plan.pattern(for: 0), Data(repeating: 0, count: 15))
        XCTAssertEqual(try plan.pattern(for: 1), Data(repeating: 255, count: 15))
        XCTAssertEqual(try plan.pattern(for: 2), Data([0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255]))
        XCTAssertEqual(try plan.pattern(for: 6).prefix(5), Data([0, 255, 255, 0, 0]))
        XCTAssertEqual(try plan.pattern(for: 8), Data(repeating: 0, count: 10) + Data(repeating: 255, count: 5))
        for index in stride(from: 2, to: plan.frameCount, by: 2) {
            let positive = try plan.pattern(for: index)
            let inverse = try plan.pattern(for: index + 1)
            XCTAssertTrue(zip(positive, inverse).allSatisfy { Int($0) + Int($1) == 255 })
        }
    }

    func testDecodesIndependentWarpWithAlbedoAndOffset() throws {
        let plan = try StructuredLightPlan(width: 9, height: 5)
        // Deliberately not sourced from pattern(for:). A camera raster samples
        // mapped projector points with unrelated brightness/ambient per pixel.
        let grayColumns = [0, 1, 3, 2, 6, 7, 5, 4, 12]
        let grayRows = [0, 1, 3, 2, 6]
        let columns = [8, 6, 2, 1, 7, 0]
        let rows = [4, 1, 0, 2, 0, 3]
        let black: [UInt8] = [39, 42, 44, 12, 48, 30]
        let white: [UInt8] = [240, 166, 217, 200, 88, 95]
        var captures = [Data(black), Data(white)]
        for (values, bitCount) in [(columns.map { grayColumns[$0] }, 4), (rows.map { grayRows[$0] }, 3)] {
            for bit in (0..<bitCount).reversed() {
                captures.append(Data(values.indices.map { pixel in
                    values[pixel] & (1 << bit) > 0 ? white[pixel] - 2 : black[pixel] + 1
                }))
                captures.append(Data(values.indices.map { pixel in
                    values[pixel] & (1 << bit) == 0 ? white[pixel] - 1 : black[pixel] + 2
                }))
            }
        }
        let map = try plan.decode(frames: captures, cameraWidth: 3, cameraHeight: 2)
        XCTAssertEqual(map.cameraWidth, 3)
        XCTAssertEqual(map.cameraHeight, 2)
        XCTAssertEqual(map.projectorWidth, 9)
        XCTAssertEqual(map.projectorHeight, 5)
        XCTAssertEqual(map.indices, [45, 16, 3, 20, 8, 28])
        XCTAssertEqual(map.summary.valid, 6)
        XCTAssertEqual(map.summary.shadow + map.summary.lowPairContrast + map.summary.inconsistentPair + map.summary.outOfRange, 0)
    }

    func testRejectsShadowContrastInconsistencyAndUnusedCodes() throws {
        let plan = try StructuredLightPlan(width: 3, height: 2)
        let captures = [
            Data([20, 220, 20, 20, 20]), Data([210, 222, 210, 210, 210]),
            Data([210, 210, 113, 210, 210]), Data([20, 20, 109, 180, 20]),
            Data([210, 210, 210, 210, 20]), Data([20, 20, 20, 20, 210]),
            Data([210, 210, 210, 210, 210]), Data([20, 20, 20, 20, 20]),
        ]
        let map = try plan.decode(frames: captures, cameraWidth: 5, cameraHeight: 1)
        XCTAssertEqual(map.indices, [6, 0, 0, 0, 0])
        XCTAssertEqual(map.summary.valid, 1)
        XCTAssertEqual(map.summary.shadow, 1)
        XCTAssertEqual(map.summary.lowPairContrast, 1)
        XCTAssertEqual(map.summary.inconsistentPair, 1)
        XCTAssertEqual(map.summary.outOfRange, 1)
        let relaxed = try plan.decode(frames: captures, cameraWidth: 5, cameraHeight: 1,
                                      thresholds: StructuredLightThresholds(maximumPairDeviation: 510))
        XCTAssertEqual(relaxed.indices, [6, 0, 0, 6, 0])
        XCTAssertEqual(relaxed.summary.valid, 2)
        XCTAssertEqual(relaxed.summary.inconsistentPair, 0)
    }

    func testSingleProjectorPixelAndCaptureBudget() throws {
        let plan = try StructuredLightPlan(width: 1, height: 1)
        XCTAssertEqual(plan.frames.map(\.kind), [.black, .white])
        let capturedDark = Data([222, 12, 44, 19])[1...3]
        let capturedLight = Data([222, 30, 43, 30])[1...3]
        XCTAssertEqual(try plan.decode(frames: [capturedDark, capturedLight], cameraWidth: 3, cameraHeight: 1).indices, [1, 0, 0])
        let standard = try StructuredLightPlan(width: 1920, height: 1080)
        XCTAssertEqual(standard.frameCount, 46)
        XCTAssertEqual(try standard.validateCaptureSize(cameraWidth: 1920, cameraHeight: 1080), 2_073_600)
        XCTAssertThrowsError(try standard.validateCaptureSize(cameraWidth: 2560, cameraHeight: 1440))
        XCTAssertThrowsError(try standard.validateCaptureSize(cameraWidth: Int.max, cameraHeight: 1))
        XCTAssertThrowsError(try StructuredLightPlan(width: 4096, height: 4096))
    }

    func testRejectsMalformedCapturesAndPlan() throws {
        let plan = try StructuredLightPlan(width: 2, height: 1)
        let encoded = try JSONEncoder().encode(plan)
        XCTAssertEqual(try JSONDecoder().decode(StructuredLightPlan.self, from: encoded), plan)
        XCTAssertThrowsError(try JSONDecoder().decode(StructuredLightPlan.self, from: Data("{\"width\":1,\"height\":0}".utf8)))
        XCTAssertThrowsError(try plan.pattern(for: -1))
        XCTAssertThrowsError(try plan.pattern(for: plan.frameCount))
        XCTAssertThrowsError(try plan.decode(frames: [], cameraWidth: 1, cameraHeight: 1))
        XCTAssertThrowsError(try plan.decode(frames: [Data([0]), Data([255]), Data([0]), Data()], cameraWidth: 1, cameraHeight: 1))
        XCTAssertThrowsError(try plan.decode(frames: [Data([0]), Data([255]), Data([0]), Data([255])], cameraWidth: 1,
                                            cameraHeight: 1, thresholds: StructuredLightThresholds(pairContrast: 0)))
    }
}
