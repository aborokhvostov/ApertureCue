#if os(macOS)
import AppKit
import MetalKit
import MappingCore

/// One opt-in logical output, one pending readback/write and one atomically replaced frame.
@MainActor final class SyphonOutputSession {
    private struct Publication {
        let helper: Process
        let directory: URL
        let document: UUID
        let output: UUID
        let producer: UUID
        let renderer: MetalRenderer
        let view: MTKView
    }

    private let worker = DispatchQueue(label: "org.aperturecue.syphon-output", qos: .utility)
    private var publication: Publication?
    private var pending = false
    private var nextFrameTime = 0.0
    private(set) var framesWritten: UInt64 = 0
    private(set) var message = "Output stopped"
    var isRunning: Bool { publication != nil }
    weak var window: SyphonOutputWindow?

    func start(helper url: URL, name: String, route: UUID, editor: EditorController) throws {
        guard publication == nil, editor.project.outputs.contains(where: { $0.id == route }),
              let device = editor.metalView.device else {
            throw SystemFailure(message: "Choose a current logical output before starting Syphon")
        }
        let helper = url.standardizedFileURL.resolvingSymlinksInPath()
        guard helper.isFileURL, helper.lastPathComponent == "aperturecue-syphon",
              try helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              FileManager.default.isExecutableFile(atPath: helper.path),
              (1...80).contains(name.utf8.count), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw SystemFailure(message: "Choose the built aperturecue-syphon helper and a 1–80 byte server name")
        }

        let view = MTKView(frame: .zero, device: device)
        guard let renderer = MetalRenderer(view: view, media: editor.media) else {
            throw SystemFailure(message: "Could not create the Syphon composition renderer")
        }
        view.isPaused = true
        let directory = try ExternalVideoInbox.create()
        let process = Process()
        process.executableURL = helper
        process.arguments = ["send", directory.path, name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        publication = Publication(helper: process, directory: directory, document: editor.documentGeneration,
                                  output: route, producer: UUID(), renderer: renderer, view: view)
        framesWritten = 0
        nextFrameTime = 0
        message = "Starting Syphon output"
        window?.reflectSession()
    }

    func stop(message: String = "Output stopped") {
        if let session = publication {
            publication = nil
            if session.helper.isRunning { session.helper.terminate() }
            let directory = session.directory
            worker.async { try? FileManager.default.removeItem(at: directory) }
        }
        self.message = message
        window?.reflectSession()
    }

    func tick(editor: EditorController, at now: Double) {
        guard let session = publication else { return }
        guard session.document == editor.documentGeneration,
              let route = editor.project.outputs.first(where: { $0.id == session.output }) else {
            stop(message: "Selected output changed. Start a new Syphon session.")
            return
        }
        guard session.helper.isRunning else {
            stop(message: "Syphon helper exited. Check the separately built helper and start again.")
            return
        }
        guard !pending, now >= nextFrameTime, route.width > 0, route.height > 0 else { return }
        // Keep the route aspect when downsizing to the local ACFRAME budget.
        let scale = min(1, Double(ExternalVideoFrame.maximumWidth) / Double(route.width),
                        Double(ExternalVideoFrame.maximumHeight) / Double(route.height))
        let width = max(1, Int(Double(route.width) * scale))
        let height = max(1, Int(Double(route.height) * scale))
        nextFrameTime = now + 1.0 / 24.0
        pending = true
        session.renderer.surfaces = editor.effectiveSurfaces
        session.renderer.outputID = route.id
        session.renderer.blackout = editor.blackout
        editor.configureCompositionRenderer(session.renderer)
        session.renderer.snapshotAsync(width: width, height: height) { [weak self] bitmap in
            guard let self else { return }
            guard self.publication?.producer == session.producer else { self.pending = false; return }
            guard let bitmap, let pixels = bitmap.bitmapData, bitmap.bytesPerRow == width * 4 else { self.pending = false; return }
            let rgba = Data(bytes: pixels, count: bitmap.bytesPerRow * height)
            let sequence = self.framesWritten + 1
            let producer = session.producer
            let directory = session.directory
            self.worker.async { [weak self] in
                let result = Self.write(rgba, width: width, height: height, sequence: sequence,
                                        producer: producer, directory: directory)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pending = false
                    guard self.publication?.producer == producer else { return }
                    if result {
                        self.framesWritten = sequence
                        if sequence == 1 {
                            self.message = "Feeding Syphon helper · \(width) × \(height)"
                            self.window?.reflectSession()
                        }
                    } else { self.stop(message: "Could not write the Syphon output frame") }
                }
            }
        }
    }

    private nonisolated static func write(_ rgba: Data, width: Int, height: Int,
                                           sequence: UInt64, producer: UUID, directory: URL) -> Bool {
        var bytes = rgba
        // MetalRenderer's image snapshot is RGBA. ACFRAME stores tightly packed BGRA.
        bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            for offset in stride(from: 0, to: buffer.count, by: 4) {
                let red = buffer[offset]
                buffer[offset] = buffer[offset + 2]
                buffer[offset + 2] = red
            }
        }
        do {
            let frame = try ExternalVideoFrame(producer: producer, sequence: sequence, width: width, height: height, bgra: bytes)
            try ExternalVideoInbox.publish(frame, name: "output", in: directory)
            return true
        } catch { return false }
    }
}

@MainActor extension EditorController {
    @objc func showSyphonOutput() {
        let panel = syphonOutputWindow ?? SyphonOutputWindow(editor: self)
        syphonOutputWindow = panel
        syphonOutput.window = panel
        panel.reflectSession()
        panel.showWindow(nil)
        panel.window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor final class SyphonOutputWindow: NSWindowController, NSWindowDelegate {
    private weak var editor: EditorController?
    private var helper: URL?
    private var routes: [OutputConfig] = []
    private let output = ActionPopUp(items: [], action: { _ in })
    private let name = NSTextField(string: "ApertureCue Output")
    private let choose = ActionButton("Choose helper…", action: {})
    private let start = ActionButton("Start Syphon output", action: {})
    private let stop = ActionButton("Stop output", action: {})
    private let status = label("")

    init(editor: EditorController) {
        self.editor = editor
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 180), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "ApertureCue · Syphon Output"
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        output.widthAnchor.constraint(equalToConstant: 275).isActive = true
        name.widthAnchor.constraint(equalToConstant: 275).isActive = true
        choose.actionBlock = { [weak self] in
            let picker = NSOpenPanel()
            picker.message = "Select the separately built aperturecue-syphon executable"
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            guard picker.runModal() == .OK else { return }
            self?.helper = picker.url
            self?.reflectSession()
        }
        start.actionBlock = { [weak self] in
            guard let self, let editor = self.editor, let helper = self.helper else { return }
            let route = routes.indices.contains(output.indexOfSelectedItem) ? routes[output.indexOfSelectedItem].id : nil
            guard let route else { return }
            do {
                try editor.syphonOutput.start(helper: helper, name: name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                              route: route, editor: editor)
            } catch { editor.showError(error) }
        }
        stop.actionBlock = { [weak self] in self?.editor?.syphonOutput.stop() }
        let body = stack([stack([label("Logical output"), output], vertical: false),
                          stack([label("Server name"), name], vertical: false),
                          stack([choose, start, stop], vertical: false), status], spacing: 12)
        if let content = window.contentView { fill(body, in: content, inset: 16) }
        reflectSession()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { editor?.syphonOutput.stop() }

    func reflectSession() {
        guard let editor else { return }
        let current = editor.project.outputs
        if routes != current || output.numberOfItems == 0 {
            let old = routes.indices.contains(output.indexOfSelectedItem) ? routes[output.indexOfSelectedItem].id : nil
            routes = current
            output.removeAllItems()
            // Add numeric prefixes so duplicate user-authored names remain selectable.
            output.addItems(withTitles: routes.isEmpty ? ["No outputs"] : routes.enumerated().map { "\($0.offset + 1). \($0.element.name)" })
            output.selectItem(at: old.flatMap { id in routes.firstIndex(where: { $0.id == id }) } ?? 0)
        }
        let session = editor.syphonOutput
        status.stringValue = session.message
        output.isEnabled = !session.isRunning && !routes.isEmpty
        name.isEnabled = !session.isRunning
        choose.isEnabled = !session.isRunning
        choose.title = helper == nil ? "Choose helper…" : "Change helper…"
        choose.toolTip = helper?.path
        start.isEnabled = !session.isRunning && !routes.isEmpty && helper != nil
        stop.isEnabled = session.isRunning
    }
}
#endif
