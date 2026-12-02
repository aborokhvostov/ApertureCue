#if os(macOS)
import AppKit
import AVFoundation
import AVKit
import MappingCore

struct PortableShowPlayback {
    let manifest: PortableShowManifest
    let movie: AVURLAsset
    let lights: DMXSequence?
    let vectors: ILDAFrame.Sequence?

    static func open(_ directory: URL) async throws -> Self {
        guard directory.isFileURL, directory.pathExtension.lowercased() == PortableShowManifest.folderExtension else {
            throw SystemFailure(message: "Choose an ApertureCue .acshow folder.")
        }
        let directoryInfo = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directoryInfo.isDirectory == true, directoryInfo.isSymbolicLink != true else {
            throw SystemFailure(message: "Choose an ApertureCue .acshow folder.")
        }
        func file(_ name: String, limit: Int? = nil) throws -> URL {
            let url = directory.appendingPathComponent(name)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, limit.map({ size <= $0 }) ?? true else {
                throw SystemFailure(message: "Invalid local file in the show: \(name).")
            }
            return url
        }
        func read(_ name: String, limit: Int) throws -> Data {
            let handle = try FileHandle(forReadingFrom: file(name, limit: limit))
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard bytes.count <= limit else { throw SystemFailure(message: "Show file exceeds its size limit: \(name).") }
            return bytes
        }
        let manifest = try JSONDecoder().decode(PortableShowManifest.self, from: read(PortableShowManifest.filename, limit: 4096))
        try manifest.validate()
        let movie = AVURLAsset(url: try file(PortableShowManifest.movieFilename), options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        let video = try await movie.loadTracks(withMediaType: .video)
        let audio = try await movie.loadTracks(withMediaType: .audio)
        guard video.count == 1, let track = video.first, audio.count == (manifest.hasAudio ? 1 : 0) else {
            throw SystemFailure(message: "The MP4 track layout differs from the show manifest.")
        }
        let formats = try await track.load(.formatDescriptions)
        let extent = try await track.load(.timeRange)
        let dimensions = try await track.load(.naturalSize)
        let expected = CMTime(value: Int64(manifest.frameCount), timescale: Int32(manifest.fps))
        guard formats.first.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_H264,
              extent.start == .zero, extent.duration == expected,
              dimensions == CGSize(width: manifest.width, height: manifest.height) else {
            throw SystemFailure(message: "The MP4 dimensions, timing or codec differ from the show manifest.")
        }
        if let sound = audio.first {
            let formats = try await sound.load(.formatDescriptions)
            let soundRange = try await sound.load(.timeRange)
            let wave = try AVAudioFile(forReading: file(PortableShowManifest.soundFilename, limit: 700_000_044))
            let samples = (Int64(manifest.frameCount) * OfflineVideoRange.audioRate + Int64(manifest.fps) / 2) / Int64(manifest.fps)
            guard formats.first.map(CMFormatDescriptionGetMediaSubType) == kAudioFormatMPEG4AAC,
                  soundRange.start == .zero, abs(soundRange.duration.seconds - manifest.duration) <= 1.0 / 48_000 + 1e-9,
                  wave.fileFormat.sampleRate == 48_000, wave.fileFormat.channelCount == 2, wave.length == samples else {
                throw SystemFailure(message: "The audio files differ from the show manifest.")
            }
        }
        let lights = manifest.hasLighting ? try DMXSequence.load(from: file(PortableShowManifest.lightFilename)) : nil
        if let lights, lights.frames.first?.microseconds != 0 || lights.durationMicroseconds != manifest.microseconds(atFrame: manifest.frameCount) {
            throw SystemFailure(message: "The lighting duration or start differs from the show manifest.")
        }
        let vectors = manifest.hasVectors ? try ILDAFrame.Sequence(data: read(PortableShowManifest.vectorFilename, limit: ILDAFrame.maximumFileBytes),
                                                                    frameCount: manifest.frameCount) : nil
        return Self(manifest: manifest, movie: movie, lights: lights, vectors: vectors)
    }

    func frame(at seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0, seconds < manifest.duration else { return nil }
        return min(manifest.frameCount - 1, Int((seconds * Double(manifest.fps)).nextUp.rounded(.down)))
    }

    func levels(at seconds: Double) -> [Int: [UInt8]] {
        guard let frame = frame(at: seconds), let lights else { return [:] }
        return lights.snapshot(at: manifest.microseconds(atFrame: frame))
    }
}

@MainActor final class PortableShowWindow: NSWindowController, NSWindowDelegate {
    private let playback: PortableShowPlayback
    let player: AVPlayer
    var didClose: (() -> Void)?
    private let monitor = ShowSimulationView()
    private let route = NSPopUpButton()
    private let universes: [Int]
    private var observer: Any?
    private var lastFrame: Int?

    init(playback: PortableShowPlayback, name: String) {
        self.playback = playback
        player = AVPlayer(playerItem: AVPlayerItem(asset: playback.movie))
        // Baked shows are local. Start when a frame is available instead of
        // applying the buffering heuristic intended for streamed media.
        player.automaticallyWaitsToMinimizeStalling = false
        universes = playback.lights?.universeIDs.sorted() ?? []
        let hasSimulation = playback.manifest.hasLighting || playback.manifest.hasVectors
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: hasSimulation ? 660 : 520),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = name
        window.delegate = self
        window.collectionBehavior = .fullScreenPrimary
        window.minSize = NSSize(width: 460, height: hasSimulation ? 390 : 260)
        window.center()
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.setAccessibilityLabel("Show video")
        let contents = NSView()
        window.contentView = contents
        view.translatesAutoresizingMaskIntoConstraints = false
        contents.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: contents.leadingAnchor),
                                     view.trailingAnchor.constraint(equalTo: contents.trailingAnchor),
                                     view.topAnchor.constraint(equalTo: contents.topAnchor)])
        if hasSimulation {
            let title = label("Simulation", bold: true)
            var toolbar: [NSView] = [title]
            if !universes.isEmpty {
                route.addItems(withTitles: universes.map { "DMX universe \($0)" })
                route.target = self
                route.action = #selector(changeUniverse)
                toolbar.append(route)
            }
            monitor.hasLighting = playback.manifest.hasLighting
            monitor.hasVectors = playback.manifest.hasVectors
            let preview = stack([stack(toolbar, vertical: false), monitor], spacing: 6)
            contents.addSubview(preview)
            preview.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([view.bottomAnchor.constraint(equalTo: preview.topAnchor, constant: -8),
                                         preview.leadingAnchor.constraint(equalTo: contents.leadingAnchor, constant: 12),
                                         preview.trailingAnchor.constraint(equalTo: contents.trailingAnchor, constant: -12),
                                         preview.bottomAnchor.constraint(equalTo: contents.bottomAnchor, constant: -12),
                                         monitor.widthAnchor.constraint(equalTo: preview.widthAnchor),
                                         monitor.heightAnchor.constraint(equalToConstant: 128)])
        } else { view.bottomAnchor.constraint(equalTo: contents.bottomAnchor).isActive = true }

        if hasSimulation {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: Int32(playback.manifest.fps)), queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.refresh(at: time.seconds) }
            }
            refresh(at: 0, force: true)
        }
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        didClose?()
    }

    @objc private func changeUniverse() { refresh(at: player.currentTime().seconds, force: true) }

    private func refresh(at seconds: Double, force: Bool = false) {
        let frame = playback.frame(at: seconds)
        guard force || frame != lastFrame else { return }
        lastFrame = frame
        if universes.indices.contains(route.indexOfSelectedItem) {
            monitor.slots = playback.levels(at: seconds)[universes[route.indexOfSelectedItem]] ?? []
        }
        monitor.points = frame.flatMap { playback.vectors?.points(at: $0) } ?? []
        monitor.needsDisplay = true
    }
}

@MainActor private final class ShowSimulationView: NSView {
    var hasLighting = false
    var hasVectors = false
    var slots: [UInt8] = []
    var points: [ILDAPoint] = []

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let split = hasLighting && hasVectors
        if hasLighting {
            let width = (split ? bounds.width * 0.6 : bounds.width) / 32
            let height = bounds.height / 16
            for i in 0..<512 {
                let gain = slots.indices.contains(i) ? CGFloat(slots[i]) / 255 : 0
                NSColor(white: 0.08 + gain * 0.92, alpha: 1).setFill()
                NSRect(x: CGFloat(i % 32) * width, y: bounds.height - CGFloat(i / 32 + 1) * height,
                       width: max(1, width - 1), height: max(1, height - 1)).fill()
            }
        }
        if hasVectors {
            let area = NSRect(x: split ? 0.6 * bounds.width + 8 : 0, y: 0, width: split ? 0.4 * bounds.width - 8 : bounds.width,
                              height: bounds.height).insetBy(dx: 4, dy: 4)
            let size = min(area.width, area.height * 16 / 9)
            let canvas = NSRect(x: area.midX - size / 2, y: area.midY - size * 9 / 32, width: size, height: size * 9 / 16)
            func location(_ point: ILDAPoint) -> NSPoint {
                NSPoint(x: canvas.minX + CGFloat(Int(point.x) + 32768) * canvas.width / 65535,
                        y: canvas.minY + CGFloat(Int(point.y) + 32768) * canvas.height / 65535)
            }
            for (a, b) in zip(points, points.dropFirst()) where !b.blank {
                NSColor(srgbRed: CGFloat(b.red) / 255, green: CGFloat(b.green) / 255, blue: CGFloat(b.blue) / 255, alpha: 1).setStroke()
                NSBezierPath.strokeLine(from: location(a), to: location(b))
            }
        }
    }
}

@MainActor final class PortableShowApp: NSObject, NSApplicationDelegate {
    let url: URL
    private var playbackWindow: PortableShowWindow?

    init(url: URL) { self.url = url }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                let playback = try await PortableShowPlayback.open(url)
                let window = PortableShowWindow(playback: playback, name: url.deletingPathExtension().lastPathComponent)
                playbackWindow = window
                window.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                NSAlert(error: error).runModal()
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
