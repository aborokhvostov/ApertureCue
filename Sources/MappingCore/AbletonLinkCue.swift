import Foundation

public struct AbletonLinkTransportObservation: Codable, Equatable, Sendable {
    public let isPlaying: Bool
    public let hostMicros: UInt64

    public init(isPlaying: Bool, hostMicros: UInt64) {
        self.isPlaying = isPlaying
        self.hostMicros = hostMicros
    }
}

/// A read-only observation from the optional Link helper. macOS processes
/// sample the same monotonic clock. Beat numbers are local to the Link peer.
public struct AbletonLinkObservation: Codable, Equatable, Sendable {
    public let version: Int
    public let sequence: UInt64
    public let hostMicros: UInt64
    public let peers: Int
    public let tempo: Double
    public let beat: Double
    public let phase: Double
    public let transport: AbletonLinkTransportObservation?

    public init(version: Int = 1, sequence: UInt64, hostMicros: UInt64, peers: Int, tempo: Double, beat: Double, phase: Double,
                transport: AbletonLinkTransportObservation? = nil) {
        self.version = version
        self.sequence = sequence
        self.hostMicros = hostMicros
        self.peers = peers
        self.tempo = tempo
        self.beat = beat
        self.phase = phase
        self.transport = transport
    }

    public var isValid: Bool {
        guard version == 1, sequence > 0, hostMicros > 0, (0...4096).contains(peers),
              (1...1000).contains(tempo), (-1e9...1e9).contains(beat), (0..<AbletonLinkCueQueue.quantum).contains(phase) else { return false }
        let bar = (beat - phase) / AbletonLinkCueQueue.quantum
        return abs(bar - bar.rounded()) <= 0.000_1
    }

    fileprivate func nextBoundary(at now: UInt64) -> Double {
        let age = Double(now - hostMicros) / 1_000_000
        let localBeat = beat + age * tempo / 60
        let bar = beat - phase
        return bar + (floor((localBeat - bar) / AbletonLinkCueQueue.quantum) + 1) * AbletonLinkCueQueue.quantum
    }

    fileprivate func isFresh(at now: UInt64) -> Bool {
        now >= hostMicros && now - hostMicros <= AbletonLinkCueQueue.maximumSampleAge
    }
}

public enum AbletonLinkCueUpdate: Equatable, Sendable {
    case recall(UUID)
    case signalLost
    case clockMoved
    case boundaryMissed
}

/// One pending local cue. A scene launches on a confirmed crossing from fresh,
/// continuous Link observations. Acquisition and re-acquisition never replay it.
public struct AbletonLinkCueQueue: Sendable {
    public static let quantum = 4.0
    public static let maximumSampleAge: UInt64 = 250_000
    fileprivate static let maximumLaunchDelay = 0.15
    private static let beatDeviation = 0.10

    public private(set) var latest: AbletonLinkObservation?
    public private(set) var pendingCue: UUID?
    private var boundaryBeat: Double?
    private var lastAccepted: AbletonLinkObservation?

    public init() {}

    public mutating func cancel() {
        pendingCue = nil
        boundaryBeat = nil
    }

    @discardableResult public mutating func enqueue(_ cue: UUID, now: UInt64) throws -> Double {
        guard let latest, latest.peers > 0, latest.isFresh(at: now) else {
            throw ProjectError.invalid("wait for a live Link peer before lining up a cue")
        }
        let target = latest.nextBoundary(at: now)
        pendingCue = cue
        boundaryBeat = target
        return target
    }

    public mutating func observe(_ observation: AbletonLinkObservation?, now: UInt64) -> AbletonLinkCueUpdate? {
        guard let observation else {
            guard let latest, !latest.isFresh(at: now) else { return nil }
            self.latest = nil
            return cancelPending(with: .signalLost)
        }
        guard observation.isValid, observation.isFresh(at: now) else {
            latest = nil
            return cancelPending(with: .signalLost)
        }
        let previous = lastAccepted
        if previous == observation { return nil }
        if let previous, observation.sequence <= previous.sequence || observation.hostMicros <= previous.hostMicros {
            latest = nil
            return cancelPending(with: .clockMoved)
        }
        lastAccepted = observation
        latest = observation
        guard observation.peers > 0 else { return cancelPending(with: .signalLost) }
        guard let previous else { return nil }
        let micros = observation.hostMicros - previous.hostMicros
        guard micros <= Self.maximumSampleAge else {
            latest = nil
            return cancelPending(with: .signalLost)
        }
        let interval = Double(micros) / 1_000_000 / 60
        let difference = observation.beat - previous.beat
        let minimum = min(observation.tempo, previous.tempo) * interval - Self.beatDeviation
        let maximum = max(observation.tempo, previous.tempo) * interval + Self.beatDeviation
        guard (minimum...maximum).contains(difference) else {
            latest = nil
            return cancelPending(with: .clockMoved)
        }
        guard let cue = pendingCue, let boundaryBeat, observation.beat >= boundaryBeat else { return nil }
        cancel()
        let observationAge = Double(now - observation.hostMicros) / 1_000_000
        let pastBoundary = (observation.beat - boundaryBeat) * 60 / observation.tempo
        return observationAge + pastBoundary <= Self.maximumLaunchDelay ? .recall(cue) : .boundaryMissed
    }

    private mutating func cancelPending(with update: AbletonLinkCueUpdate) -> AbletonLinkCueUpdate? {
        guard pendingCue != nil else { return nil }
        cancel()
        return update
    }
}

public enum AbletonLinkTransportAction: Equatable, Sendable {
    case play
    case pause
}

/// Follow future remote intent after establishing a fresh baseline. A changed
/// peer count or interrupted stream clears queued work before adopting a baseline.
public struct AbletonLinkTransportFollower: Sendable {
    private var previous: AbletonLinkObservation?
    private var baseline: UInt64 = 0
    private var latestIntent: AbletonLinkTransportObservation?
    private var edge: AbletonLinkTransportObservation?
    public private(set) var startBoundary: Double?

    public init() {}

    public mutating func reset() { self = Self() }

    /// The native session supplies the cue queue's validated latest observation
    /// so transport and scene recall share the same beat continuity checks.
    public mutating func observe(_ sample: AbletonLinkObservation?, now: UInt64) -> AbletonLinkTransportAction? {
        guard let sample, sample.peers > 0, sample.isFresh(at: now), let transport = sample.transport else {
            reset()
            return nil
        }
        if previous == sample { return nil }
        let prior = previous
        previous = sample
        guard let prior, let oldIntent = latestIntent, prior.peers == sample.peers,
              sample.sequence > prior.sequence, sample.hostMicros > prior.hostMicros,
              sample.hostMicros - prior.hostMicros <= AbletonLinkCueQueue.maximumSampleAge else {
            baseline = sample.hostMicros
            latestIntent = transport
            edge = nil
            startBoundary = nil
            return nil
        }

        if transport.hostMicros > oldIntent.hostMicros {
            latestIntent = transport
            if transport.isPlaying != oldIntent.isPlaying {
                startBoundary = nil
                edge = transport.hostMicros > baseline ? transport : nil
            }
        }

        if let next = edge, now >= next.hostMicros {
            edge = nil
            guard now - next.hostMicros <= AbletonLinkCueQueue.maximumSampleAge else { return nil }
            if !next.isPlaying { return .pause }
            startBoundary = sample.nextBoundary(at: now)
        }

        guard let boundary = startBoundary, sample.beat >= boundary else { return nil }
        startBoundary = nil
        let delay = Double(now - sample.hostMicros) / 1_000_000 + (sample.beat - boundary) * 60 / sample.tempo
        return delay <= AbletonLinkCueQueue.maximumLaunchDelay ? .play : nil
    }
}
