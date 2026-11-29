#if os(macOS)
import AppKit
import MappingCore

extension EditorController {
    @objc func importLiveOBJ() {
        let generation = documentGeneration
        guard let file = chooseOBJFile(), documentGeneration == generation else { return }
        let request = UUID()
        let previous = project.liveOBJScene
        let availableTextures = Set(liveOBJTextureChoices.map(\.id))
        let selectedTexture = selectedMediaID ?? selectedIndex.flatMap { project.surfaces[$0].mediaID }
        let texture = selectedTexture.flatMap { availableTextures.contains($0) ? $0 : nil } ?? previous?.mediaID
        let route = previous?.outputID
        let output = route.flatMap { id in project.outputs.first { $0.id == id } } ?? project.outputs.first
        let aspect = output.map { Double($0.width) / Double($0.height) }
        objProjectionRequest = request
        workMessage = "Importing live OBJ…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let prepared = Result {
                let mesh = try OBJProjection.readMesh(file)
                return try LiveOBJScene.framed(name: file.deletingPathExtension().lastPathComponent,
                                               mesh: mesh, mediaID: texture, outputID: route,
                                               aspect: aspect ?? 16.0 / 9.0)
            }
            DispatchQueue.main.async {
                guard let self, self.objProjectionRequest == request, self.documentGeneration == generation else { return }
                if self.workMessage == "Importing live OBJ…" { self.workMessage = "" }
                guard self.project.liveOBJScene == previous else { return }
                do { try self.setLiveOBJScene(prepared.get(), action: "Import live OBJ") }
                catch { self.showError(error) }
            }
        }
    }

    @objc func configureLiveOBJ() {
        guard let original = project.liveOBJScene else {
            showError(SystemFailure(message: "Choose File → Import live OBJ… to add a model."))
            return
        }
        let generation = documentGeneration
        let textures = liveOBJTextureChoices
        let outputs = project.outputs
        let camera = original.camera
        let values = [camera.position.x, camera.position.y, camera.position.z,
                      camera.target.x, camera.target.y, camera.target.z,
                      camera.verticalFOV, camera.aspect, camera.near, camera.far]
        let names = ["Camera X", "Camera Y", "Camera Z", "Target X", "Target Y", "Target Z",
                     "Vertical FOV", "Aspect ratio", "Near clip", "Far clip"]
        let fields = zip(values, names).map { number, name in
            let field = ActionField(String(number), action: { _ in })
            field.setAccessibilityLabel(name)
            field.widthAnchor.constraint(equalToConstant: 104).isActive = true
            return field
        }
        let inputs = zip(fields, names).map { field, name in stack([label(name, size: 11), field], spacing: 3) }
        let texture = ActionPopUp(items: ["Checker"] + textures.enumerated().map { "\($0.offset + 1). \($0.element.name)" },
                                  selected: original.mediaID.flatMap { id in textures.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0,
                                  action: { _ in })
        let output = ActionPopUp(items: ["All outputs"] + outputTitles(outputs),
                                 selected: original.outputID.flatMap { id in outputs.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0,
                                 action: { _ in })
        texture.widthAnchor.constraint(equalToConstant: 330).isActive = true
        output.widthAnchor.constraint(equalToConstant: 330).isActive = true
        let contents = stack([stack(Array(inputs[0..<3]), vertical: false),
                              stack(Array(inputs[3..<6]), vertical: false),
                              stack(Array(inputs[6..<8]), vertical: false),
                              stack(Array(inputs[8..<10]), vertical: false),
                              label("Texture"), texture, label("Logical output"), output], spacing: 6)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 268))
        fill(contents, in: accessory, inset: 4)
        let alert = NSAlert()
        alert.messageText = "Live OBJ settings"
        alert.informativeText = "\(original.name) · \(original.mesh.indices.count / 3) triangles"
        alert.accessoryView = accessory
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove model")
        let response = alert.runModal()
        guard generation == documentGeneration, project.liveOBJScene == original else { return }
        do {
            if response == .alertThirdButtonReturn {
                try setLiveOBJScene(nil, action: "Remove live OBJ")
            } else if response == .alertFirstButtonReturn {
                let parsed = fields.compactMap { Double($0.stringValue) }
                guard parsed.count == values.count else { throw SystemFailure(message: "Enter a number in every camera field.") }
                var scene = original
                scene.camera.position = Point3(parsed[0], parsed[1], parsed[2])
                scene.camera.target = Point3(parsed[3], parsed[4], parsed[5])
                scene.camera.verticalFOV = parsed[6]
                scene.camera.aspect = parsed[7]
                scene.camera.near = parsed[8]
                scene.camera.far = parsed[9]
                scene.mediaID = textures.indices.contains(texture.indexOfSelectedItem - 1) ? textures[texture.indexOfSelectedItem - 1].id : nil
                scene.outputID = outputs.indices.contains(output.indexOfSelectedItem - 1) ? outputs[output.indexOfSelectedItem - 1].id : nil
                try setLiveOBJScene(scene, action: "Edit live OBJ")
            }
        } catch { showError(error) }
    }

    func setLiveOBJScene(_ scene: LiveOBJScene?, action: String) throws {
        var candidate = project
        candidate.liveOBJScene = scene
        try ProjectStore.validate(candidate)
        mutate(action) { $0 = candidate }
    }

    private var liveOBJTextureChoices: [(id: UUID, name: String)] {
        project.assets.filter { $0.kind != "audio" }.map { ($0.id, $0.name) }
            + project.montages.map { ($0.id, $0.name) }
    }
}
#endif
