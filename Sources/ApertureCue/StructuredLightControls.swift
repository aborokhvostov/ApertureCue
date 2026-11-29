#if os(macOS)
import AppKit
import MappingCore

@MainActor private enum StructuredLightJob {
    static var busy = false
    static let queue = DispatchQueue(label: "org.aperturecue.structured-light", qos: .userInitiated)
}

extension EditorController {
    @objc func exportStructuredLightPatterns() {
        guard !StructuredLightJob.busy else { return }
        let generation = documentGeneration
        let output = project.outputs.first
        let inputs = scannerInputs([("Projector width", output?.width ?? 1920), ("Projector height", output?.height ?? 1080)])
        let alert = NSAlert()
        alert.messageText = "Export structured-light patterns"
        alert.informativeText = "Enter the projector's pixel dimensions. The exported plan gives the frame order and filenames for capture."
        alert.accessoryView = inputs.view
        alert.addButton(withTitle: "Choose destination…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, documentGeneration == generation else { return }
        do {
            let values = try scannerIntegers(inputs.fields)
            let plan = try StructuredLightPlan(width: values[0], height: values[1])
            guard let parent = chooseScannerFolder(title: "Choose a folder for scanner patterns", prompt: "Export"),
                  documentGeneration == generation else { return }
            runStructuredLightJob("Exporting scanner patterns…") { try StructuredLightFiles.exportPatterns(plan, in: parent) }
        } catch { showError(error) }
    }

    @objc func decodeStructuredLightCaptures() {
        guard !StructuredLightJob.busy else { return }
        let generation = documentGeneration
        let defaults = StructuredLightThresholds()
        let inputs = scannerInputs([("Reference contrast", defaults.referenceContrast), ("Pair contrast", defaults.pairContrast),
                                    ("Pair deviation limit", defaults.maximumPairDeviation)])
        let alert = NSAlert()
        alert.messageText = "Decode structured-light captures"
        alert.informativeText = "Choose a folder with capture-plan.json and captured PNGs named as listed in the plan. A new map folder will appear inside it."
        alert.accessoryView = inputs.view
        alert.addButton(withTitle: "Choose captures…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, documentGeneration == generation else { return }
        do {
            let values = try scannerIntegers(inputs.fields)
            let thresholds = StructuredLightThresholds(referenceContrast: values[0], pairContrast: values[1], maximumPairDeviation: values[2])
            try thresholds.validate()
            guard let folder = chooseScannerFolder(title: "Choose the scanner capture folder", prompt: "Decode"),
                  documentGeneration == generation else { return }
            runStructuredLightJob("Decoding scanner captures…") { try StructuredLightFiles.decodeCaptures(in: folder, thresholds: thresholds) }
        } catch { showError(error) }
    }

    private func scannerInputs(_ labels: [(String, Int)]) -> (view: NSView, fields: [ActionField]) {
        let fields = labels.map { name, number in
            let field = ActionField(String(number), action: { _ in })
            field.widthAnchor.constraint(equalToConstant: 78).isActive = true
            field.setAccessibilityLabel(name)
            return field
        }
        let groups = zip(labels, fields).map { entry, field in stack([label(entry.0, size: 11), field], spacing: 3) }
        let contents = stack(groups, vertical: false, spacing: 12)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 49))
        contents.setContentHuggingPriority(.defaultLow, for: .horizontal)
        fill(contents, in: view, inset: 4)
        return (view, fields)
    }

    private func scannerIntegers(_ fields: [ActionField]) throws -> [Int] {
        let values = fields.compactMap { Int($0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard values.count == fields.count else { throw SystemFailure(message: "Scanner settings require whole numbers.") }
        return values
    }

    private func chooseScannerFolder(title: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func runStructuredLightJob(_ status: String, run: @escaping @Sendable () throws -> StructuredLightFiles.Export) {
        guard !StructuredLightJob.busy else { return }
        StructuredLightJob.busy = true
        let generation = documentGeneration
        workMessage = status
        StructuredLightJob.queue.async { [weak self] in
            let result = Result { try run() }
            DispatchQueue.main.async { [weak self] in
                StructuredLightJob.busy = false
                guard let self, self.documentGeneration == generation else { return }
                if self.workMessage == status { self.workMessage = "" }
                do { self.showScannerExport(try result.get()) }
                catch { self.showError(error) }
            }
        }
    }

    private func showScannerExport(_ result: StructuredLightFiles.Export) {
        let alert = NSAlert()
        if let map = result.summary {
            let rejected = map.shadow + map.lowPairContrast + map.inconsistentPair + map.outOfRange
            alert.messageText = "Scanner map saved"
            alert.informativeText = "\(map.valid) of \(map.valid + rejected) camera pixels matched. See correspondence.json and coverage.png for the results."
        } else {
            alert.messageText = "Scanner patterns saved"
            alert.informativeText = "\(result.frameCount) PNGs and capture-plan.json are ready. Use the plan's names and order when taking captures."
        }
        alert.addButton(withTitle: "Show files")
        alert.addButton(withTitle: "Done")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([result.folder]) }
    }
}
#endif
