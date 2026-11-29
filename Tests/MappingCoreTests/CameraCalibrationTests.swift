import Foundation
import XCTest
@testable import MappingCore

final class CameraCalibrationTests: XCTestCase {
    private let width = 1280, height = 960
    private let landmarks: [Point3] = [
        Point3(-1.5, -0.5, -1.0), Point3(1.0, 0.4, -1.1), Point3(1.5, -1.2, 0.6),
        Point3(-1.0, 0.9, 1.2), Point3(0.4, 1.1, 0.1), Point3(-0.4, -0.9, 0.9),
        Point3(1.7, 0.8, 0.7), Point3(-0.7, -1.1, -0.3), Point3(0.9, 0.2, 1.5),
        Point3(-1.3, 1.3, -0.8), Point3(0.4, -1.5, -0.8), Point3(-0.9, 0.0, 0.7)
    ]

    // Independent camera with unequal focal lengths, off-axis principal point,
    // skew and a rotated model base. No calibration projection is reused.
    private func knownPixel(_ point: Point3) -> Point2 {
        let horizontal = 0.8 * point.x + 0.6 * point.z - 0.2
        let vertical = -0.6 * point.x + 0.8 * point.z - 0.4
        let distance = point.y + 5.5
        return Point2(500 + (700 * horizontal + 20 * vertical) / distance, 375 - 550 * vertical / distance)
    }

    private var fixture: CameraCalibrationInput {
        CameraCalibrationInput(width: width, height: height,
                               pairs: landmarks.map { CameraCalibrationPair(world: $0, pixel: knownPixel($0)) })
    }

    func testFitsIndependentOffAxisCameraAndChecksHeldOutPoints() throws {
        let loaded = try JSONDecoder().decode(CameraCalibrationInput.self, from: JSONEncoder().encode(fixture))
        XCTAssertEqual(loaded, fixture)
        let result = try CameraCalibration.fit(loaded)
        XCTAssertEqual(result.pairCount, landmarks.count)
        XCTAssertGreaterThan(1e-7, result.rmsPixels)
        XCTAssertGreaterThan(1e-6, result.maxErrorPixels)
        for holdout in [Point3(0.1, 0.2, 0.3), Point3(0.6, -0.1, -0.7), Point3(7, -1.2, 5.5)] {
            let fitted = try XCTUnwrap(result.camera.project(holdout))
            let expected = knownPixel(holdout)
            XCTAssertEqual(fitted.x * Double(width), expected.x, accuracy: 1e-6)
            XCTAssertEqual(fitted.y * Double(height), expected.y, accuracy: 1e-6)
            XCTAssertEqual(fitted.depth, holdout.y + 5.5, accuracy: 1e-7)
        }
        XCTAssertNil(try result.camera.project(Point3(0, -6, 0)))
        XCTAssertThrowsError(try result.camera.project(Point3(.nan, 0, 0)))
    }

    func testCalibratedBakeKeepsPerspectiveUVAndProjectValidity() throws {
        let model = try OBJMesh.parse("v 0 0 0\nv 1 0.5 0\nv 0 0.1 1\nvt 0 0\nvt 1 0\nvt 0 1\nf 1/1 2/2 3/3")
        let fit = try CameraCalibration.fit(fixture)
        let asset = MediaAsset(name: "Fixture", path: "fixture.png", kind: "image")
        let patches = try model.projectedSurfaces(camera: fit.camera, mediaID: asset.id)
        XCTAssertEqual(patches.count, 3)
        XCTAssertEqual(patches[0].input[1], Point2(0.5, 1))
        let midpoint = knownPixel(Point3(0.5, 0.25, 0))
        XCTAssertEqual(patches[0].output[1].x, midpoint.x / Double(width), accuracy: 1e-9)
        XCTAssertEqual(patches[0].output[1].y, midpoint.y / Double(height), accuracy: 1e-9)
        XCTAssertTrue(patches.allSatisfy { $0.mediaID == asset.id })
        try ProjectStore.validate(Project(assets: [asset], surfaces: patches))
    }

    func testToleratesSmallImageNoiseAndLargeModelTranslation() throws {
        let offset = Point3(90_000_000, -5_000_000, 1_500_000)
        func translated(_ world: Point3) -> Point3 {
            Point3(offset.x + world.x * 0.1, offset.y + world.y * 0.1, offset.z + world.z * 0.1)
        }
        let noisy = landmarks.enumerated().map { (i, world) in
            let pixel = knownPixel(world)
            return CameraCalibrationPair(world: translated(world),
                pixel: Point2(pixel.x + Double(i % 3 - 1) * 0.3, pixel.y + Double(i % 4 - 2) * 0.2))
        }
        let fit = try CameraCalibration.fit(.init(width: width, height: height, pairs: noisy))
        XCTAssertGreaterThan(fit.rmsPixels, 0.01)
        XCTAssertGreaterThan(0.6, fit.rmsPixels)
        let holdout = Point3(0.2, 0.1, 0.5)
        let projected = try XCTUnwrap(fit.camera.project(translated(holdout)))
        XCTAssertEqual(projected.x * Double(width), knownPixel(holdout).x, accuracy: 0.6)
        XCTAssertEqual(projected.y * Double(height), knownPixel(holdout).y, accuracy: 0.6)
    }

    func testRejectsInvalidDimensionsLandmarkCountDuplicatesAndRange() throws {
        let pairs = fixture.pairs
        XCTAssertThrowsError(try CameraCalibration.fit(.init(width: 0, height: height, pairs: pairs)))
        XCTAssertThrowsError(try CameraCalibration.fit(.init(width: width, height: 16_385, pairs: pairs)))
        XCTAssertThrowsError(try CameraCalibration.fit(.init(width: width, height: height, pairs: Array(pairs.prefix(5)))))
        XCTAssertThrowsError(try CameraCalibration.fit(.init(width: width, height: height, pairs: Array(repeating: pairs[0], count: 257))))
        let duplicates: [CameraCalibrationPair] = [
            .init(world: pairs[1].world, pixel: pairs[0].pixel), .init(world: pairs[0].world, pixel: pairs[1].pixel)
        ]
        let badRange: [CameraCalibrationPair] = [
            .init(world: Point3(.infinity, 0, 0), pixel: pairs[0].pixel),
            .init(world: Point3(1e10, 0, 0), pixel: pairs[0].pixel),
            .init(world: pairs[0].world, pixel: Point2(-1, 0)),
            .init(world: pairs[0].world, pixel: Point2(0, .nan))
        ]
        for replacement in duplicates + badRange {
            XCTAssertThrowsError(try CameraCalibration.fit(.init(width: width, height: height,
                                                                 pairs: [replacement] + pairs.dropFirst())))
        }
    }

    func testRejectsCoplanarLandmarksAndLargeResidual() throws {
        let plane = landmarks.map { Point3($0.x, 0.2, $0.z) }
        let planarPairs = plane.map { CameraCalibrationPair(world: $0, pixel: knownPixel($0)) }
        XCTAssertThrowsError(try CameraCalibration.fit(.init(width: width, height: height, pairs: planarPairs))) { error in
            XCTAssertTrue(error.localizedDescription.contains("coplanar"))
        }
        var pairs = fixture.pairs
        let last = pairs.removeLast()
        pairs.append(.init(world: last.world, pixel: Point2(last.pixel.x + 65, last.pixel.y - 40)))
        XCTAssertThrowsError(try CameraCalibration.fit(.init(width: width, height: height, pairs: pairs))) { error in
            XCTAssertTrue(error.localizedDescription.contains("residual"))
        }
    }
}
