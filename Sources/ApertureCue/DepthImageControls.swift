#if os(macOS)
import AppKit
import UniformTypeIdentifiers

@MainActor extension EditorController {
    @objc func importDepthImage() {
        let panel = NSOpenPanel()
        panel.title = "Import a depth image"
        panel.allowedContentTypes = [.heif, .heic, .jpeg]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let source = panel.url else { return }
        let document = documentGeneration
        Task { [weak self] in
            do {
                let png = try await Task.detached(priority: .userInitiated) {
                    try DepthImageImport.previewPNG(from: source)
                }.value
                guard let self, document == documentGeneration else { return }
                let save = NSSavePanel()
                save.title = "Save the derived depth PNG"
                save.allowedContentTypes = [.png]
                save.directoryURL = source.deletingLastPathComponent()
                save.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-depth.png"
                guard save.runModal() == .OK, let destination = save.url, document == documentGeneration else { return }
                try DepthImageImport.write(png, to: destination, preserving: source)
                importMediaFiles([destination])
            } catch {
                guard let self, document == documentGeneration else { return }
                showError(error)
            }
        }
    }
}
#endif
