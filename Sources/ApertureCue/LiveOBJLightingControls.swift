#if os(macOS)
import AppKit
import MappingCore

extension EditorController {
    @objc func configureLiveOBJLighting() {
        guard let scene = project.liveOBJScene else {
            showError(SystemFailure(message: "Choose File → Import live OBJ… to add a model."))
            return
        }
        let generation = documentGeneration
        let lighting = scene.lighting
        let enabled = NSButton(checkboxWithTitle: "Enable directional lighting", target: nil, action: nil)
        enabled.state = lighting.enabled ? .on : .off
        let values = [lighting.direction.x, lighting.direction.y, lighting.direction.z, lighting.ambient, lighting.diffuse]
        let names = ["Direction X", "Direction Y", "Direction Z", "Ambient", "Diffuse"]
        let fields = zip(values, names).map { value, name in
            let field = ActionField(String(value), action: { _ in })
            field.setAccessibilityLabel(name)
            field.widthAnchor.constraint(equalToConstant: 92).isActive = true
            return field
        }
        let inputs = zip(fields, names).map { field, name in stack([label(name, size: 11), field], spacing: 3) }
        let contents = stack([enabled, stack(Array(inputs.prefix(3)), vertical: false),
                              stack(Array(inputs.suffix(2)), vertical: false)], spacing: 8)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 126))
        fill(contents, in: accessory, inset: 4)
        let alert = NSAlert()
        alert.messageText = "Live OBJ lighting"
        alert.informativeText = "\(scene.name). Direction points towards the light in model coordinates. Ambient and diffuse each range from 0 to 1."
        alert.accessoryView = accessory
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, generation == documentGeneration,
              project.liveOBJScene == scene else { return }
        do {
            let parsed = fields.compactMap { Double($0.stringValue) }
            guard parsed.count == values.count else { throw SystemFailure(message: "Enter a number in every lighting field.") }
            var updated = lighting
            updated.enabled = enabled.state == .on
            updated.direction = Point3(parsed[0], parsed[1], parsed[2])
            updated.ambient = parsed[3]
            updated.diffuse = parsed[4]
            try setLiveOBJLighting(updated)
        } catch { showError(error) }
    }

    func setLiveOBJLighting(_ lighting: OBJLighting) throws {
        guard var scene = project.liveOBJScene else { throw SystemFailure(message: "The project has no live OBJ model.") }
        scene.lighting = lighting
        try setLiveOBJScene(scene, action: "Change live OBJ lighting")
    }
}
#endif
