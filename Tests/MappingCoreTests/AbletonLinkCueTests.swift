import Foundation
import XCTest
@testable import MappingCore

final class AbletonLinkCueTests: XCTestCase {
    private func sample(_ sequence: UInt64, _ micros: UInt64, _ beat: Double, peers: Int = 1, tempo: Double = 120,
                        playing: Bool? = nil, changed: UInt64 = 0) -> AbletonLinkObservation {
        let phase = beat - floor(beat / 4) * 4
        let transport = playing.map { AbletonLinkTransportObservation(isPlaying: $0, hostMicros: changed) }
        return AbletonLinkObservation(sequence: sequence, hostMicros: micros, peers: peers, tempo: tempo, beat: beat, phase: phase,
                                     transport: transport)
    }

    func testQueuesStrictNextBoundaryAndRecallsOneTime() throws {
        let cue = UUID()
        var queue = AbletonLinkCueQueue()
        XCTAssertThrowsError(try queue.enqueue(cue, now: 1_000_000))
        let initial = sample(1, 1_000_000, 3.9)
        XCTAssertNil(queue.observe(initial, now: 1_000_000))
        XCTAssertEqual(try queue.enqueue(cue, now: 1_000_000), 4, accuracy: 1e-10)
        XCTAssertNil(queue.observe(sample(2, 1_040_000, 3.98), now: 1_050_000))
        let boundary = sample(3, 1_065_000, 4.03)
        XCTAssertEqual(queue.observe(boundary, now: 1_080_000), .recall(cue))
        XCTAssertNil(queue.observe(boundary, now: 1_090_000))
        XCTAssertNil(queue.pendingCue)
        XCTAssertEqual(try queue.enqueue(cue, now: 1_095_000), 8, accuracy: 1e-10)
        queue.cancel()
        XCTAssertNil(queue.pendingCue)

        queue = AbletonLinkCueQueue()
        _ = queue.observe(sample(1, 5_000_000, 3.99), now: 5_018_000)
        XCTAssertEqual(try queue.enqueue(cue, now: 5_019_000), 8, accuracy: 1e-10)
    }

    func testCancelsOnSignalLossDiscontinuityAndLateCrossing() throws {
        let cue = UUID()
        var queue = AbletonLinkCueQueue()
        _ = queue.observe(sample(1, 1_000_000, 3.5), now: 1_000_000)
        try queue.enqueue(cue, now: 1_000_000)
        XCTAssertEqual(queue.observe(sample(2, 1_025_000, 3.55, peers: 0), now: 1_025_000), .signalLost)
        XCTAssertThrowsError(try queue.enqueue(cue, now: 1_025_000))
        XCTAssertNil(queue.observe(sample(3, 1_050_000, 3.6), now: 1_050_000))
        try queue.enqueue(cue, now: 1_050_000)
        XCTAssertEqual(queue.observe(sample(4, 1_075_000, 7.65), now: 1_075_000), .clockMoved)
        XCTAssertThrowsError(try queue.enqueue(cue, now: 1_075_000))
        XCTAssertNil(queue.observe(sample(5, 1_100_000, 7.7), now: 1_100_000))
        try queue.enqueue(cue, now: 1_100_000)
        XCTAssertEqual(queue.observe(sample(4, 1_110_000, 7.72), now: 1_110_000), .clockMoved)
        XCTAssertThrowsError(try queue.enqueue(cue, now: 1_110_000))
        XCTAssertNil(queue.observe(sample(6, 1_125_000, 7.75), now: 1_125_000))
        try queue.enqueue(cue, now: 1_125_000)
        XCTAssertEqual(queue.observe(nil, now: 1_400_000), .signalLost)

        queue = AbletonLinkCueQueue()
        _ = queue.observe(sample(1, 1_000_000, 3.95), now: 1_000_000)
        try queue.enqueue(cue, now: 1_000_000)
        XCTAssertEqual(queue.observe(sample(2, 1_135_000, 4.22), now: 1_205_000), .boundaryMissed)
        XCTAssertNil(queue.pendingCue)
    }

    func testTransportFollowsOneQuantizedStartAndScheduledPause() {
        var transport = AbletonLinkTransportFollower()
        XCTAssertNil(transport.observe(sample(1, 1_000_000, 3.8, playing: false), now: 1_000_000))
        XCTAssertNil(transport.observe(sample(2, 1_025_000, 3.85, playing: true, changed: 1_010_000), now: 1_025_000))
        XCTAssertEqual(transport.startBoundary, 4)
        XCTAssertNil(transport.observe(sample(3, 1_050_000, 3.9, playing: false, changed: 1_005_000), now: 1_050_000))
        XCTAssertEqual(transport.startBoundary, 4)
        let crossing = sample(4, 1_110_000, 4.02, playing: true, changed: 1_010_000)
        XCTAssertEqual(transport.observe(crossing, now: 1_110_000), .play)
        XCTAssertNil(transport.observe(crossing, now: 1_120_000))
        XCTAssertNil(transport.startBoundary)
        XCTAssertNil(transport.observe(sample(5, 1_150_000, 4.1, playing: false, changed: 1_170_000), now: 1_150_000))
        XCTAssertEqual(transport.observe(sample(6, 1_175_000, 4.15, playing: false, changed: 1_170_000), now: 1_175_000), .pause)
        XCTAssertNil(transport.observe(sample(7, 1_200_000, 4.2, playing: false, changed: 1_170_000), now: 1_200_000))
        XCTAssertNil(transport.observe(sample(8, 1_225_000, 4.25, playing: true, changed: 1_010_000), now: 1_225_000))
        XCTAssertNil(transport.startBoundary)
    }

    func testTransportIgnoresExistingStateAndClearsPendingAcrossLoss() {
        var transport = AbletonLinkTransportFollower()
        XCTAssertNil(transport.observe(sample(1, 1_000_000, 3.8, playing: false), now: 1_000_000))
        XCTAssertNil(transport.observe(sample(2, 1_020_000, 3.84, playing: true, changed: 900_000), now: 1_020_000))
        XCTAssertNil(transport.startBoundary)
        XCTAssertEqual(transport.observe(sample(3, 1_040_000, 3.88, playing: false, changed: 1_030_000), now: 1_040_000), .pause)
        XCTAssertNil(transport.observe(sample(4, 1_060_000, 3.92, playing: true, changed: 1_050_000), now: 1_060_000))
        XCTAssertEqual(transport.startBoundary, 4)
        XCTAssertEqual(transport.observe(sample(5, 1_070_000, 3.94, playing: false, changed: 1_065_000), now: 1_070_000), .pause)
        XCTAssertNil(transport.startBoundary)
        XCTAssertNil(transport.observe(sample(6, 1_080_000, 3.96, playing: true, changed: 1_075_000), now: 1_080_000))
        XCTAssertEqual(transport.startBoundary, 4)
        XCTAssertNil(transport.observe(sample(7, 1_110_000, 4.02, peers: 0, playing: true, changed: 1_075_000), now: 1_110_000))
        XCTAssertNil(transport.startBoundary)
        XCTAssertNil(transport.observe(sample(8, 1_130_000, 4.06, playing: true, changed: 1_075_000), now: 1_130_000))
        XCTAssertNil(transport.observe(sample(9, 1_150_000, 4.1, peers: 2, playing: false, changed: 1_140_000), now: 1_150_000))
        XCTAssertNil(transport.startBoundary)

        transport.reset()
        XCTAssertNil(transport.observe(sample(1, 2_000_000, 3.9, playing: false), now: 2_000_000))
        XCTAssertNil(transport.observe(sample(2, 2_020_000, 3.94, playing: true, changed: 2_010_000), now: 2_020_000))
        XCTAssertEqual(transport.startBoundary, 4)
        XCTAssertNil(transport.observe(sample(3, 2_200_000, 4.3, playing: true, changed: 2_010_000), now: 2_240_000))
        XCTAssertNil(transport.startBoundary)
        XCTAssertNil(transport.observe(sample(4, 2_250_000, 4.4, playing: false, changed: 2_040_000), now: 2_325_000))
    }
}
