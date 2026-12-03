#if os(macOS)
import Foundation
import MappingCore

/// A forward pass over the saved timeline. The timeline clock also drives media
/// and audio, including recalls before the first frame of a cropped export.
@MainActor final class OfflineShowTimeline {
    typealias AudioSpan = ShowSequence.AudioSpan
    private let sequence: ShowSequence

    init(project: Project, end: Double) throws {
        sequence = try ShowSequence(project: project, end: end)
    }

    func surfaces(at time: Double) throws -> [Surface] { try sequence.surfaces(at: time) }

    func audioSpans(range: OfflineVideoRange, outputID: UUID, objMediaID: UUID?) throws -> [AudioSpan] {
        try sequence.audioSpans(start: range.start, sampleRate: Int(OfflineVideoRange.audioRate),
                                sampleCount: range.audioSampleCount, outputID: outputID,
                                objMediaID: objMediaID) { try Task.checkCancellation() }
    }
}
#endif
