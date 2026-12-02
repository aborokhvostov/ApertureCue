#if os(macOS)
import Foundation
import MappingCore

/// A forward pass over the saved timeline. The timeline clock also drives media
/// and audio, including recalls before the first frame of a cropped export.
@MainActor final class OfflineShowTimeline {
    struct AudioSpan {
        let startSample: Int64
        let sourceIDs: Set<UUID>
    }

    private struct Recall {
        let time: Double
        let cue: Cue
    }

    private let project: Project
    private let recalls: [Recall]
    private let automation: TimelineProgram
    private let engine = CueEngine()
    private var current: [Surface]
    private var nextRecall = 0
    private var transitionEnd: Double?

    init(project: Project, end: Double) throws {
        self.project = project
        current = project.surfaces
        let owners = project.surfaces + project.cues.filter { $0.scope == .full }.flatMap(\.surfaces)
        automation = try TimelineProgram(tracks: project.timeline, surfaces: owners)
        let cues = Dictionary(uniqueKeysWithValues: project.cues.enumerated().map { ($0.element.id, $0.offset) })
        let markers = project.timelineSettings.markers.filter { $0.action == .cue && $0.time < end }.sorted { $0.time < $1.time }
        var recalls: [Recall] = []
        var follow: (time: Double, index: Int)?
        func append(_ index: Int, at time: Double) throws {
            guard recalls.count < 4096 else { throw SystemFailure(message: "The export exceeds 4096 scene recalls.") }
            let cue = project.cues[index]
            recalls.append(Recall(time: time, cue: cue))
            follow = nil
            if let delay = cue.followAfter, project.cues.indices.contains(index + 1) {
                let nextTime = time + cue.duration + delay
                if nextTime < end { follow = (nextTime, index + 1) }
            }
        }
        for marker in markers {
            // A saved marker takes priority over a follow at the same time.
            while let next = follow, next.time < marker.time { try append(next.index, at: next.time) }
            if let id = marker.cueID, let index = cues[id] { try append(index, at: marker.time) }
        }
        while let next = follow { try append(next.index, at: next.time) }
        self.recalls = recalls
    }

    func surfaces(at time: Double) throws -> [Surface] {
        while nextRecall < recalls.count, recalls[nextRecall].time <= time {
            let recall = recalls[nextRecall]
            advanceTransition(to: recall.time)
            var cue = recall.cue
            var candidate = project
            candidate.surfaces = current
            do { try CompositionTransition.validate(cue: cue, in: candidate) }
            catch { throw SystemFailure(message: "\(cue.name): \(error.localizedDescription)") }
            if cue.scope == .full {
                let captured = Set(cue.surfaces.map(\.id))
                for var surface in current where !captured.contains(surface.id) {
                    surface.enabled = false
                    cue.surfaces.append(surface)
                }
            }
            engine.begin(from: current, cue: cue, at: recall.time)
            transitionEnd = recall.time + cue.duration
            nextRecall += 1
        }
        advanceTransition(to: time)
        return try automation.apply(time: time, surfaces: current)
    }

    private func advanceTransition(to time: Double) {
        let sampleTime = time == transitionEnd ? time.nextUp : time
        if let reached = engine.sample(at: sampleTime) { current = reached }
    }

    func audioSpans(range: OfflineVideoRange, outputID: UUID, objMediaID: UUID?) throws -> [AudioSpan] {
        var starts: Set<Int64> = [0]
        func insert(_ time: Double) {
            if time < range.start { return }
            let sample = range.audioSample(atOrAfter: time)
            starts.insert(sample)
            starts.insert(sample + 1)
        }
        for recall in recalls {
            let start = recall.time
            insert(start)
            if recall.cue.duration > 0 {
                // Interpolated properties cannot change an audio assignment.
                // The first interior sample can enable a fading full layer;
                // source, output and parent switch at the eased halfway point.
                insert(start + recall.cue.duration * recall.cue.curve.discreteSwitch)
                insert(start + recall.cue.duration)
            }
        }
        var spans: [AudioSpan] = []
        for sample in starts.sorted() where sample < range.audioSampleCount {
            try Task.checkCancellation()
            let layers = try surfaces(at: range.audioTime(sample)).filter { $0.outputID == nil || $0.outputID == outputID }
            let active = try GroupEngine.resolveForComposition(surfaces: layers, groups: project.groups).filter(\.enabled)
            var ids = Set(active.compactMap(\.mediaID))
            if let objMediaID { ids.insert(objMediaID) }
            if spans.last?.sourceIDs != ids { spans.append(AudioSpan(startSample: sample, sourceIDs: ids)) }
        }
        // Restore the zero-time state for the render pass.
        current = project.surfaces
        engine.cancel()
        transitionEnd = nil
        nextRecall = 0
        return spans
    }
}

private extension CueCurve {
    /// Inverse of CueCurve.value at the discrete property switch.
    var discreteSwitch: Double {
        switch self {
        case .linear, .easeInOut: return 0.5
        case .easeIn: return (0.5).squareRoot()
        case .easeOut: return 1 - (0.5).squareRoot()
        }
    }
}
#endif
