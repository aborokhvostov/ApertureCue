#if os(macOS)
import AppKit
import Foundation
import MappingCore
import UniformTypeIdentifiers

enum OBJProjection: Sendable {
    case manual(Camera3D)
    case landmarks(URL)

    struct Prepared: Sendable {
        let patches: [Surface]
        let fit: CameraCalibrationResult?
    }

    func prepare(file: URL, mediaID: UUID?) throws -> Prepared {
        let mesh = try Self.readMesh(file)
        switch self {
        case .manual(let camera):
            return Prepared(patches: try mesh.projectedSurfaces(camera: camera, mediaID: mediaID), fit: nil)
        case .landmarks(let url):
            let data = try Self.read(url, limit: 256 * 1024, kind: "Landmark JSON")
            let input: CameraCalibrationInput
            do {
                input = try JSONDecoder().decode(CameraCalibrationInput.self, from: data)
            } catch {
                throw SystemFailure(message: "The landmark file must provide width, height and world/pixel pairs. \(error.localizedDescription)")
            }
            let fitted = try CameraCalibration.fit(input)
            let patches = try mesh.projectedSurfaces(camera: fitted.camera, mediaID: mediaID)
            return Prepared(patches: patches, fit: fitted)
        }
    }

    static func readMesh(_ file: URL) throws -> OBJMesh {
        let data = try read(file, limit: 16 * 1024 * 1024, kind: "OBJ")
        guard let source = String(data: data, encoding: .utf8) else {
            throw SystemFailure(message: "The OBJ file must contain UTF-8 text.")
        }
        return try OBJMesh.parse(source)
    }

    private static func read(_ url: URL, limit: Int, kind: String) throws -> Data {
        let file = url.resolvingSymlinksInPath()
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size > 0, size <= limit else {
            throw SystemFailure(message: "Choose a regular \(kind) file between 1 and \(limit) bytes.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw SystemFailure(message: "The \(kind) file is empty or exceeds \(limit) bytes.")
        }
        return data
    }
}

extension EditorController {
    func chooseOBJFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Wavefront OBJ model"
        panel.allowedContentTypes = [UTType(filenameExtension: "obj") ?? .plainText]
        return panel.runModal() == .OK ? panel.url : nil
    }

    @objc func importCalibratedOBJ() {
        let generation = documentGeneration
        guard let obj = chooseOBJFile() else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a 3D to pixel landmark file"
        panel.prompt = "Fit camera"
        panel.directoryURL = obj.deletingLastPathComponent()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, documentGeneration == generation, let landmarks = panel.url else { return }
        startOBJProjection(file: obj, projection: .landmarks(landmarks))
    }

    func startOBJProjection(file: URL, projection: OBJProjection) {
        let generation = documentGeneration
        let request = UUID()
        let media = selectedIndex.flatMap { project.surfaces[$0].mediaID }
        objProjectionRequest = request
        workMessage = "Projecting OBJ…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let prepared = Result { try projection.prepare(file: file, mediaID: media) }
            DispatchQueue.main.async {
                guard let self, self.objProjectionRequest == request, self.documentGeneration == generation else { return }
                self.workMessage = ""
                do {
                    let ready = try prepared.get()
                    if let fit = ready.fit {
                        let alert = NSAlert()
                        alert.messageText = "Camera fit ready"
                        let error = String(format: "%.2f px RMS · %.2f px maximum", fit.rmsPixels, fit.maxErrorPixels)
                        alert.informativeText = "\(fit.pairCount) landmarks · \(error)\n\(ready.patches.count) editable output patches"
                        alert.addButton(withTitle: "Import patches")
                        alert.addButton(withTitle: "Cancel")
                        guard alert.runModal() == .alertFirstButtonReturn,
                              self.objProjectionRequest == request, self.documentGeneration == generation else { return }
                    }
                    try self.applyOBJProjection(ready)
                } catch { self.showError(error) }
            }
        }
    }

    func applyOBJProjection(_ ready: OBJProjection.Prepared) throws {
        var candidate = project
        candidate.surfaces.append(contentsOf: ready.patches)
        try ProjectStore.validate(candidate)
        mutate(ready.fit == nil ? "Import projected OBJ" : "Import calibrated OBJ") { project in
            project = candidate
            selectedID = ready.patches.first?.id
        }
    }
}
#endif
