#if os(macOS)
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import MappingCore

extension EditorController {
    @objc func collectProject() {
        let panel = NSSavePanel(); panel.title = "Create a portable project folder"; panel.nameFieldStringValue = "ApertureCue Show"; panel.canCreateDirectories = true
        guard panel.runModal() == .OK,let directory = panel.url else { return }
        let snapshot = project; workMessage = "Collecting media…"
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result { try ProjectStore.collect(snapshot,to:directory) }
            DispatchQueue.main.async {
                guard let self else { return }; self.workMessage = ""
                switch result {
                case .success(let url): let a = NSAlert(); a.messageText = "Portable copy saved"; a.informativeText = url.path; a.runModal()
                case .failure(let error): self.showError(error)
                }
            }
        }
    }
    @objc func importOBJ() {
        let generation = documentGeneration
        guard let url = chooseOBJFile() else { return }
        let alert = NSAlert(); alert.messageText = "Project OBJ into editable patches"
        alert.informativeText = "Bake a pinhole view into 2D quad patches. Each triangle becomes 3 patches. Camera looks at the origin. Materials and depth-buffer rendering are not imported."
        let z = ActionField("3",action:{_ in}),fov = ActionField("60",action:{_ in})
        let controls = stack([label("Camera Z / vertical field of view (degrees)"),stack([z,fov],vertical:false)]); controls.frame = NSRect(x:0,y:0,width:370,height:60)
        z.widthAnchor.constraint(equalToConstant:170).isActive = true; fov.widthAnchor.constraint(equalToConstant:170).isActive = true
        alert.accessoryView = controls; alert.addButton(withTitle:"Import patches"); alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, documentGeneration == generation,
              let cameraZ = Double(z.stringValue), let angle = Double(fov.stringValue) else { return }
        startOBJProjection(file: url, projection: .manual(Camera3D(position: Point3(0, 0, cameraZ), verticalFOV: angle)))
    }
    func addCamera() {
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for:.video) { [weak self] granted in DispatchQueue.main.async { if granted { self?.addCamera() } else { self?.showError(SystemFailure(message:"Camera access denied")) } } }; return
        case .authorized: break
        default: showError(SystemFailure(message:"Camera access is denied. Change it in macOS Privacy settings to use capture.")); return
        }
        let devices = MediaPool.availableCameras()
        guard !devices.isEmpty else { showError(SystemFailure(message:"No camera devices are currently available")); return }
        let a = NSAlert(); a.messageText = "Live camera source"
        let picker = ActionPopUp(items:devices.map(\.name),action:{_ in}); picker.frame = NSRect(x:0,y:0,width:320,height:28); a.accessoryView = picker
        a.addButton(withTitle:"Add camera"); a.addButton(withTitle:"Cancel")
        guard a.runModal() == .alertFirstButtonReturn, devices.indices.contains(picker.indexOfSelectedItem) else { return }
        let device = devices[picker.indexOfSelectedItem]
        installCameraSource(name: device.name, deviceID: device.id)
    }

    func installCameraSource(name: String, deviceID: String) {
        let targetID = selectedID
        let asset = MediaAsset(name: name, path: deviceID, kind: "camera", volume: 0)
        mutate("Add camera") { project in
            project.assets.append(asset)
            if let index = project.surfaces.firstIndex(where: { $0.id == targetID }) {
                project.surfaces[index].mediaID = asset.id
                project.surfaces[index].feedbackOutputID = nil
            } else {
                let surface = Surface(name: name, mediaID: asset.id)
                project.surfaces.append(surface)
                selectedID = surface.id
            }
        }
    }

    func configureAutomation() { showTimelineWindow() }
}
#endif
