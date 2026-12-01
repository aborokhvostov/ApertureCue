#if os(macOS)
import AppKit
import MappingCore

@MainActor final class StructuredLightLiveSession {
    private let displayID: UUID
    private let cameraID: String
    private let grid: StructuredLightGrid
    private let settlingSeconds: Double
    private let parent: URL
    private let completion: (Result<StructuredLightFiles.Export, Error>) -> Void
    private var task: Task<Void, Never>?
    private var presenter: StructuredLightPresenter?
    private var camera: StructuredLightCamera?
    private var panel: NSPanel?
    private let status = label("Waiting for camera access…")
    private lazy var cancelButton = ActionButton("Cancel scan") { [weak self] in self?.cancel() }

    init(displayID: UUID, cameraID: String, grid: StructuredLightGrid, settlingSeconds: Double,
         parent: URL, completion: @escaping (Result<StructuredLightFiles.Export, Error>) -> Void) {
        self.displayID = displayID
        self.cameraID = cameraID
        self.grid = grid
        self.settlingSeconds = settlingSeconds
        self.parent = parent
        self.completion = completion
    }

    func start() {
        guard task == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 98),
                            styleMask: [.titled, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Structured-light capture"
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        if let contentView = panel.contentView {
            let controls = stack([status, cancelButton], spacing: 13)
            fill(controls, in: contentView, inset: 14)
        }
        panel.center()
        panel.orderFront(nil)
        self.panel = panel
        task = Task { [weak self] in
            guard let self else { return }
            do { finish(.success(try await run())) }
            catch { finish(.failure(error)) }
        }
    }

    func cancel() {
        task?.cancel()
        stopHardware()
        status.stringValue = "Stopping scan…"
        cancelButton.isEnabled = false
    }

    func displayConfigurationChanged() {
        if presenter != nil { cancel() }
    }

    private func run() async throws -> StructuredLightFiles.Export {
        try await StructuredLightCameras.authorize()
        try Task.checkCancellation()
        try await waitForApplicationFocus()
        panel?.hidesOnDeactivate = true
        guard let display = ProjectionDisplay.target(displayID, in: ProjectionDisplay.connected) else {
            throw SystemFailure(message: "The selected scanner display is no longer available.")
        }
        let plan = try grid.makePlan()
        status.stringValue = "Preparing projector and camera…"
        let presenter = try StructuredLightPresenter(display: display, grid: grid) { [weak self] in
            self?.cancel()
        }
        self.presenter = presenter
        // Meter the scene under a neutral field before locking camera controls.
        _ = try await presenter.present(Data(repeating: 128, count: plan.width * plan.height), timeout: 3)
        try Task.checkCancellation()
        let camera = StructuredLightCamera(deviceID: cameraID)
        self.camera = camera
        try await camera.start()
        try Task.checkCancellation()
        status.stringValue = "Capturing frame 1 of \(plan.frameCount)…"
        return try await StructuredLightLiveScan.run(plan: plan, grid: grid.cellPixels == 1 ? nil : grid,
                                                     settlingSeconds: settlingSeconds, parent: parent,
            present: { pattern, timeout in try await presenter.present(pattern, timeout: timeout) },
            capture: { cutoff, timeout in
                let frame = try await camera.capture(after: cutoff, timeout: timeout)
                return StructuredLightSample(width: frame.width, height: frame.height, gray: frame.gray, hostTime: frame.hostTime)
            },
            captureFinished: {
                self.stopHardware()
                self.status.stringValue = "Saving captures and decoding map…"
                self.cancelButton.isEnabled = false
            }, progress: { count in
                self.status.stringValue = "Captured \(count) of \(plan.frameCount) frames"
            })
    }

    private func waitForApplicationFocus() async throws {
        guard !NSApp.isActive else { return }
        status.stringValue = "Bring ApertureCue to the front to start scanning."
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        guard !NSApp.isActive else { return }
        let attention = NSApp.requestUserAttention(.informationalRequest)
        defer { NSApp.cancelUserAttentionRequest(attention) }
        let deadline = ContinuousClock.now + .seconds(8)
        while !NSApp.isActive {
            guard ContinuousClock.now < deadline else {
                throw SystemFailure(message: "ApertureCue did not regain focus after camera authorization. Bring it to the front and start the scan again.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func stopHardware() {
        let activePresenter = presenter, activeCamera = camera
        presenter = nil
        camera = nil
        activeCamera?.stop()
        activePresenter?.stop()
    }

    private func finish(_ result: Result<StructuredLightFiles.Export, Error>) {
        stopHardware()
        panel?.close()
        panel = nil
        task = nil
        completion(result)
    }
}
#endif
