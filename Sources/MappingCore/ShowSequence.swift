import Foundation

/// Samples recorded scene markers, follows and scalar automation using media time.
/// Backwards seeks replay from the base project to preserve interrupted transitions.
public final class ShowSequence {
    public struct AudioSpan: Encodable {
        public let startSample: Int64
        public let sourceIDs: Set<UUID>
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
    private var lastTime: Double = 0

    public init(project: Project, end: Double) throws {
        guard end.isFinite, end >= 0 else { throw ProjectError.invalid("invalid scene sequence end") }
        self.project = project
        current = project.surfaces
        let owners = project.surfaces + project.cues.filter { $0.scope == .full }.flatMap(\.surfaces)
        automation = try TimelineProgram(tracks: project.timeline, surfaces: owners)
        let cues = Dictionary(uniqueKeysWithValues: project.cues.enumerated().map { ($0.element.id, $0.offset) })
        let markers = project.timelineSettings.markers.filter { $0.action == .cue && $0.time < end }.sorted { $0.time < $1.time }
        var recalls: [Recall] = []
        var follow: (time: Double, index: Int)?
        func append(_ index: Int, at time: Double) throws {
            guard recalls.count < 4096 else { throw ProjectError.invalid("the timeline exceeds 4096 scene recalls") }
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

    public func surfaces(at time: Double) throws -> [Surface] {
        guard time.isFinite, time >= 0 else { throw ProjectError.invalid("timeline sample time must be finite and nonnegative") }
        if time < lastTime { reset() }
        lastTime = time
        while nextRecall < recalls.count, recalls[nextRecall].time <= time {
            let recall = recalls[nextRecall]
            advanceTransition(to: recall.time)
            var cue = recall.cue
            var candidate = project
            candidate.surfaces = current
            do { try CompositionTransition.validate(cue: cue, in: candidate) }
            catch { throw ProjectError.invalid("\(cue.name): \(error.localizedDescription)") }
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

    public func audioSpans(start: Double, sampleRate: Int, sampleCount: Int64, outputID: UUID,
                           objMediaID: UUID?, checkCancellation: () throws -> Void = {}) throws -> [AudioSpan] {
        guard start.isFinite, start >= 0, start <= MediaPlayback.maximumTime, sampleRate > 0, sampleRate <= 192_000,
              sampleCount > 0 else { throw ProjectError.invalid("invalid scene audio range") }
        defer { reset() }
        let rate = Double(sampleRate)
        func time(_ sample: Int64) -> Double { min(MediaPlayback.maximumTime, start + Double(sample) / rate) }
        var starts: Set<Int64> = [0]
        for change in audioChangeTimes where change >= start && change <= MediaPlayback.maximumTime {
            let estimate = Int64(ceil((change - start) * rate))
            let sample: Int64
            if estimate > 0, time(estimate - 1) >= change { sample = estimate - 1 }
            else { sample = time(estimate) < change ? estimate + 1 : estimate }
            // A discrete interpolation may cross the threshold one sample after its mathematical boundary.
            starts.insert(sample)
            starts.insert(sample + 1)
        }
        var spans: [AudioSpan] = []
        for sample in starts.sorted() where sample < sampleCount {
            try checkCancellation()
            let layers = try surfaces(at: time(sample)).filter { $0.outputID == nil || $0.outputID == outputID }
            let active = try GroupEngine.resolveForComposition(surfaces: layers, groups: project.groups).filter(\.enabled)
            var ids = Set(active.compactMap(\.mediaID))
            if let objMediaID { ids.insert(objMediaID) }
            if spans.last?.sourceIDs != ids { spans.append(AudioSpan(startSample: sample, sourceIDs: ids)) }
        }
        return spans
    }

    private var audioChangeTimes: [Double] {
        recalls.flatMap { recall -> [Double] in
            let start = recall.time, duration = recall.cue.duration
            return duration > 0 ? [start, start + duration * recall.cue.curve.discreteSwitch, start + duration] : [start]
        }
    }

    public func reset() {
        current = project.surfaces
        engine.cancel()
        transitionEnd = nil
        nextRecall = 0
        lastTime = 0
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
