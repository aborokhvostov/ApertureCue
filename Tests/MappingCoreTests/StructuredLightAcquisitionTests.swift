import Foundation
import XCTest
@testable import MappingCore

final class StructuredLightAcquisitionTests: XCTestCase {
    func testCapturesEachPatternInOrderAndForwardsDeadlines() async throws {
        let plan = try StructuredLightPlan(width: 3, height: 2)
        let acquisition = try StructuredLightAcquisition(plan: plan, settlingSeconds: 0.25,
                                                          presentationTimeout: 1.5, captureTimeout: 2.5)
        var events: [String] = []
        var bytes = Data()
        var accepted: [Data] = []
        try await acquisition.run(present: { pattern, timeout in
            let index = accepted.count
            XCTAssertEqual(timeout, 1.5)
            XCTAssertEqual(pattern, try plan.pattern(for: index))
            events.append("present\(index)")
            bytes = pattern
            return 100 + Double(index)
        }, capture: { cutoff, timeout in
            let index = accepted.count
            XCTAssertEqual(timeout, 2.5)
            XCTAssertEqual(cutoff, 100.25 + Double(index))
            events.append("capture\(index)")
            return StructuredLightSample(width: 3, height: 2, gray: bytes, hostTime: cutoff)
        }, accept: { frame, sample in
            XCTAssertEqual(frame, plan.frames[accepted.count])
            events.append("accept\(frame.index)")
            accepted.append(sample.gray)
        })
        let expected = (0..<plan.frameCount).flatMap { ["present\($0)", "capture\($0)", "accept\($0)"] }
        XCTAssertEqual(events, expected)
        let map = try plan.decode(frames: accepted, cameraWidth: 3, cameraHeight: 2)
        XCTAssertEqual(map.indices, [1, 2, 3, 4, 5, 6])
    }

    func testRejectsInvalidAndStaleTimestamps() async throws {
        let acquisition = try StructuredLightAcquisition(plan: StructuredLightPlan(width: 1, height: 1), settlingSeconds: 0.25)
        for invalid in [0, -1, Double.nan, Double.infinity] {
            var captureCount = 0
            await assertFailure("display timestamp") {
                try await acquisition.run(present: { _, _ in invalid }, capture: { cutoff, _ in
                    captureCount += 1
                    return Self.onePixel(at: cutoff)
                }, accept: { _, _ in })
            }
            XCTAssertEqual(captureCount, 0)
        }
        for stale in [10.249, Double.nan, Double.infinity] {
            var writeCount = 0
            await assertFailure("camera timestamp") {
                try await acquisition.run(present: { _, _ in 10 }, capture: { _, _ in Self.onePixel(at: stale) },
                                          accept: { _, _ in writeCount += 1 })
            }
            XCTAssertEqual(writeCount, 0)
        }
        var writeCount = 0
        await assertFailure("out-of-order display timestamp") {
            // The second presentation is later than the first presentation but precedes the first captured frame.
            try await acquisition.run(present: { _, _ in 10 + Double(writeCount) / 8 },
                                      capture: { cutoff, _ in Self.onePixel(at: cutoff) }, accept: { _, _ in writeCount += 1 })
        }
        XCTAssertEqual(writeCount, 1)
    }

    func testRejectsUnusableOrChangingCameraRasterBeforeWritingIt() async throws {
        let acquisition = try StructuredLightAcquisition(plan: StructuredLightPlan(width: 130, height: 130), settlingSeconds: 0)
        var writeCount = 0
        await assertFailure("128 MiB stack budget") {
            try await acquisition.run(present: { _, _ in 10 }, capture: { cutoff, _ in
                StructuredLightSample(width: 2600, height: 1900, gray: Data(), hostTime: cutoff)
            }, accept: { _, _ in writeCount += 1 })
        }
        await assertFailure("grayscale raster length") {
            try await acquisition.run(present: { _, _ in 10 }, capture: { cutoff, _ in
                StructuredLightSample(width: 2, height: 2, gray: Data([0, 1, 2]), hostTime: cutoff)
            }, accept: { _, _ in writeCount += 1 })
        }
        XCTAssertEqual(writeCount, 0)

        await assertFailure("pixel dimensions changed") {
            try await acquisition.run(present: { _, _ in 10 + Double(writeCount) }, capture: { cutoff, _ in
                if writeCount == 0 { return Self.onePixel(at: cutoff) }
                return StructuredLightSample(width: 2, height: 1, gray: Data([0, 1]), hostTime: cutoff)
            }, accept: { _, _ in writeCount += 1 })
        }
        XCTAssertEqual(writeCount, 1)
    }

    func testStopsOnAdapterOrWriterFailure() async throws {
        let acquisition = try StructuredLightAcquisition(plan: StructuredLightPlan(width: 1, height: 1), settlingSeconds: 0)
        for stage in 1...3 {
            var events: [Int] = []
            do {
                try await acquisition.run(present: { _, _ in
                    events.append(1)
                    if stage == 1 { throw FixtureError.failure }
                    return 10
                }, capture: { cutoff, _ in
                    events.append(2)
                    if stage == 2 { throw FixtureError.failure }
                    return Self.onePixel(at: cutoff)
                }, accept: { _, _ in
                    events.append(3)
                    if stage == 3 { throw FixtureError.failure }
                })
                XCTAssertTrue(false, "Expected the adapter error at stage \(stage)")
            } catch {
                XCTAssertEqual(error as? FixtureError, .failure)
            }
            XCTAssertEqual(events, Array(1...stage))
        }
    }

    func testCancellationBetweenStagesStopsTheSequence() async throws {
        let acquisition = try StructuredLightAcquisition(plan: StructuredLightPlan(width: 1, height: 1), settlingSeconds: 0)
        for stage in 1...3 {
            let child = Task { () -> (events: [Int], cancelled: Bool) in
                var events: [Int] = []
                do {
                    try await acquisition.run(present: { _, _ in
                        events.append(1)
                        if stage == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                        return 10
                    }, capture: { cutoff, _ in
                        events.append(2)
                        if stage == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                        return Self.onePixel(at: cutoff)
                    }, accept: { _, _ in
                        events.append(3)
                        if stage == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                    })
                    return (events, false)
                } catch {
                    return (events, error is CancellationError)
                }
            }
            let result = await child.value
            XCTAssertTrue(result.cancelled)
            XCTAssertEqual(result.events, Array(1...stage))
        }
    }

    func testValidatesTimingConfiguration() throws {
        let plan = try StructuredLightPlan(width: 1, height: 1)
        XCTAssertThrowsError(try StructuredLightAcquisition(plan: plan, settlingSeconds: .nan))
        XCTAssertThrowsError(try StructuredLightAcquisition(plan: plan, settlingSeconds: 5.01))
        XCTAssertThrowsError(try StructuredLightAcquisition(plan: plan, settlingSeconds: -0.01))
        XCTAssertThrowsError(try StructuredLightAcquisition(plan: plan, settlingSeconds: 0, presentationTimeout: 0))
        XCTAssertThrowsError(try StructuredLightAcquisition(plan: plan, settlingSeconds: 0, captureTimeout: .infinity))
        XCTAssertThrowsError(try StructuredLightAcquisition(plan: plan, settlingSeconds: 0, captureTimeout: 30.01))
        let boundary = try StructuredLightAcquisition(plan: plan, settlingSeconds: 5, presentationTimeout: 0.05, captureTimeout: 30)
        XCTAssertEqual(boundary.settlingSeconds, 5)
    }

    private enum FixtureError: Error { case failure }

    private static func onePixel(at hostTime: Double) -> StructuredLightSample {
        StructuredLightSample(width: 1, height: 1, gray: Data([0]), hostTime: hostTime)
    }

    private func assertFailure(_ expected: String, operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTAssertTrue(false, "Expected failure containing \(expected)")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(expected), error.localizedDescription)
        }
    }

}
