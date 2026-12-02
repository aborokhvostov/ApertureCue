#if os(macOS)
import AppKit
import MappingCore
import UniformTypeIdentifiers

extension EditorController {
    @objc func exportVideo() { chooseOfflineExport(portable: false) }
    @objc func exportPortableShow() { chooseOfflineExport(portable: true) }

    @objc func openPortableShow() {
        let panel = NSOpenPanel()
        panel.title = "Open portable show"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [UTType(filenameExtension: PortableShowManifest.folderExtension, conformingTo: .package) ?? .package]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        presentPortableShow(url)
    }

    func presentPortableShow(_ url: URL) {
        portableShowOpenTask?.cancel()
        portableShowOpenTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.portableShowOpenTask = nil } }
            do {
                let playback = try await PortableShowPlayback.open(url)
                try Task.checkCancellation()
                guard let self else { return }
                let player = PortableShowWindow(playback: playback, name: url.deletingPathExtension().lastPathComponent)
                portableShowWindow?.close()
                portableShowWindow = player
                player.didClose = { [weak self, weak player] in
                    if self?.portableShowWindow === player { self?.portableShowWindow = nil }
                }
                player.showWindow(nil)
            } catch {
                if !Task.isCancelled { self?.showError(error) }
            }
        }
    }

    private func chooseOfflineExport(portable: Bool) {
        guard videoExportTask == nil else { return }
        let snapshot = project
        let base = baseURL
        let documentURL = projectURL?.resolvingSymlinksInPath().path
        guard !snapshot.outputs.isEmpty else {
            showError(SystemFailure(message: "Add a projection output before exporting video."))
            return
        }
        let outputs = snapshot.outputs.enumerated().map { index, output in
            "\(index + 1). \(output.name) (\(output.width) × \(output.height))"
        }
        let picker = ActionPopUp(items: outputs, action: { _ in })
        picker.setAccessibilityLabel("Projection output")
        picker.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let start = ActionField("0", action: { _ in })
        let duration = ActionField(String(min(3600, snapshot.timelineSettings.duration)), action: { _ in })
        let fps = ActionField("30", action: { _ in })
        let audio = NSButton(checkboxWithTitle: portable ? "Include sound (AAC and stereo WAVE)" : "Include audio (stereo AAC)", target: nil, action: nil)
        audio.state = .on
        let lighting = NSButton(checkboxWithTitle: "Include sampled fixture levels (.acdmx)", target: nil, action: nil)
        let vectors = NSButton(checkboxWithTitle: "Include stroke centerlines for simulation (.ild)", target: nil, action: nil)
        let numberFields = [("Start (seconds)", start), ("Duration (seconds)", duration), ("Frames per second", fps)]
        let fields = numberFields.map { title, field in
            field.setAccessibilityLabel(title)
            field.widthAnchor.constraint(equalToConstant: 104).isActive = true
            return stack([label(title), field], spacing: 4)
        }
        func updateFixtureOption(_ index: Int) {
            let id = snapshot.outputs.indices.contains(index) ? snapshot.outputs[index].id : nil
            lighting.isEnabled = snapshot.fixtures.contains { $0.outputID == nil || $0.outputID == id }
        }
        lighting.state = .on
        picker.actionBlock = updateFixtureOption
        updateFixtureOption(picker.indexOfSelectedItem)
        vectors.isEnabled = (snapshot.surfaces + snapshot.cues.flatMap(\.surfaces)).contains { $0.shape.isStroke }
        let form = stack([label("Projection output"), picker, stack(fields, vertical: false), audio] + (portable ? [lighting, vectors] : []), spacing: 8)
        form.frame = NSRect(x: 0, y: 0, width: 350, height: max(120, form.fittingSize.height))
        let alert = NSAlert()
        alert.messageText = portable ? "Export portable show" : "Export video"
        alert.informativeText = portable ? "Save a new .acshow folder with the rendered MP4 and optional synchronized tracks." :
            "Render the selected output with its montages and timeline scene markers. Include sound from local files and montage clips."
        alert.accessoryView = form
        alert.addButton(withTitle: portable ? "Choose destination…" : "Choose file…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            guard snapshot.outputs.indices.contains(picker.indexOfSelectedItem),
                  let from = Double(start.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let length = Double(duration.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let rate = Int(fps.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw SystemFailure(message: "Choose an output and enter valid numeric settings.")
            }
            let range = try OfflineVideoRange(start: from, duration: length, fps: rate)
            let output = snapshot.outputs[picker.indexOfSelectedItem]
            let includeAudio = audio.state == .on
            let includeLighting = lighting.isEnabled && lighting.state == .on
            let includeVectors = vectors.isEnabled && vectors.state == .on
            try OfflineVideoExporter.validateOutput(output)
            let save = NSSavePanel()
            save.allowedContentTypes = portable ? [UTType(filenameExtension: PortableShowManifest.folderExtension, conformingTo: .package) ?? .package] : [.mpeg4Movie]
            save.nameFieldStringValue = portable ? "ApertureCue-show.acshow" : "ApertureCue-output.mp4"
            save.prompt = "Export"
            guard save.runModal() == .OK, let destination = save.url, videoExportTask == nil else { return }
            guard documentURL != destination.resolvingSymlinksInPath().path else {
                throw SystemFailure(message: "Choose a file other than the open project.")
            }
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 95),
                                styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
            panel.title = portable ? "Exporting portable show" : "Exporting video"
            let status = label("Preparing \(range.frameCount) frames…")
            let cancel = ActionButton("Cancel export") { [weak self] in self?.videoExportTask?.cancel() }
            if let content = panel.contentView { fill(stack([status, cancel]), in: content, inset: 14) }
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            videoExportTask = Task { [weak self] in
                defer { panel.close(); self?.videoExportTask = nil }
                do {
                    let progress: @MainActor (Int) -> Void = { frame in
                        status.stringValue = frame == range.frameCount ? "Finalizing export…" : "Rendered \(frame) of \(range.frameCount) frames"
                    }
                    if portable {
                        try await PortableShowExport.export(project: snapshot, baseURL: base, outputID: output.id, range: range,
                            folder: destination, includeAudio: includeAudio, includeLighting: includeLighting, includeVectors: includeVectors, progress: progress)
                    } else {
                        try await OfflineVideoExporter.export(project: snapshot, baseURL: base, outputID: output.id, range: range,
                            destination: destination, includeAudio: includeAudio, progress: progress)
                    }
                    panel.orderOut(nil)
                    let done = NSAlert()
                    done.messageText = portable ? "Portable show exported" : "Video exported"
                    done.informativeText = "\(destination.lastPathComponent) · \(range.frameCount) frames"
                    done.addButton(withTitle: "Show in Finder")
                    done.addButton(withTitle: "Done")
                    if done.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([destination]) }
                } catch is CancellationError {
                    // The staged file is removed by the exporter.
                } catch {
                    panel.orderOut(nil)
                    self?.showError(error)
                }
            }
        } catch { showError(error) }
    }
}
#endif
