import Foundation
import MappingCore

private struct Request: Decodable {
    let action: String
    var path: String?
    var project: Project?
    var surfaceID: UUID?
    var assetID: UUID?
    var points: [Point2]?
    var input: Bool?
    var name: String?
    var shape: SurfaceShape?
    var generator: String?
    var enabled: Bool?
    var opacity: Double?
    var color: [Double]?
    var outputID: UUID?
    var clearOutput: Bool?
    var mask: CompositionMask?
    var maskID: UUID?
    var maskScope: String?
    var groupID: UUID?
    var camera: Camera3D?
    var lighting: OBJLighting?
    var montage: MediaMontage?
    var montageID: UUID?
    var time: Double?
}

private struct DesktopDocument: Encodable {
    struct Layer: Encodable {
        let id: UUID
        let name: String
        let assetID: UUID?
        let outputID: UUID?
        let shape: SurfaceShape
        let triangle: [Point2]
        let stroke: [Point2]
        let strokeWidth: Double
        let output: [Point2]
        let input: [Point2]
        let outputInverse: [Double]
        let source: [Double]
        let generator: String
        let color: [Double]
        let opacity: Double
        let brightness: Double
        let gamma: Double
        let feather: Double
        let blendMode: String
        let enabled: Bool
        let editable: Bool
        let ancestry: [UUID]
        let masks: [RenderMask]
        let unsupported: String?
    }

    struct RenderMask: Encodable {
        let contour: [Point2]
        let settings: PolygonMaskSettings
        let legacy: Bool

        static func scoped(_ masks: [CompositionMask]) throws -> [Self] {
            try masks.filter(\.enabled).map { mask in
                let contour = try mask.curve?.flattened(tolerance: 0.25 / 4096, maximumSegments: 512) ?? mask.polygon()
                return Self(contour: contour, settings: mask.settings, legacy: false)
            }
        }
    }

    struct CompositeGroup: Encodable {
        let inverse: [Double]
        let opacity: Double
        let blendMode: String
        let masks: [RenderMask]
    }

    let project: Project
    let layers: [Layer]
    let groups: [String: CompositeGroup]
    let globalMasks: [RenderMask]
    let liveOBJ: DesktopOBJ?
    let warnings: [String]
    let presentationIssues: [String: String]

    init(_ project: Project) throws {
        self.project = project
        try ProjectStore.validate(project)
        let assets = Dictionary(uniqueKeysWithValues: project.assets.map { ($0.id, $0) })
        let montages = Dictionary(uniqueKeysWithValues: project.montages.map { ($0.id, $0) })
        let indexedGroups = Dictionary(uniqueKeysWithValues: project.groups.map { ($0.id, $0) })
        groups = try Dictionary(uniqueKeysWithValues: project.groups.filter(\.composites).map { group in
            let inverse = try GroupEngine.worldTransform(for: group.id, groups: project.groups).inverse()
            return (group.id.uuidString, CompositeGroup(inverse: inverse.values, opacity: group.opacity,
                blendMode: group.blendMode, masks: try RenderMask.scoped(group.masks)))
        })
        globalMasks = try RenderMask.scoped(project.globalMasks)
        liveOBJ = try project.liveOBJScene.map(DesktopOBJ.init)
        let resolved = try GroupEngine.resolveForComposition(surfaces: project.surfaces, groups: project.groups)
        layers = try resolved.map { surface in
            let unsupported = Self.unsupported(surface, assets: assets, montages: montages)
            let shape = surface.shape
            let stroke = shape.isStroke ? try StrokeGeometry.samples(surface: surface) : []
            var ancestry: [UUID] = []
            var cursor = surface.groupID
            while let id = cursor, let group = indexedGroups[id] {
                if group.composites { ancestry.append(id) }
                cursor = group.parentID
            }
            var masks = try RenderMask.scoped(surface.masks)
            if !surface.mask.isEmpty {
                masks.append(RenderMask(contour: surface.mask, settings: surface.maskSettings, legacy: true))
            }
            return Layer(id: surface.id, name: surface.name, assetID: surface.mediaID, outputID: surface.outputID,
                shape: shape, triangle: surface.triangleVertices, stroke: stroke, strokeWidth: surface.stroke.width,
                output: surface.output, input: surface.input,
                outputInverse: try Homography.solve(from: surface.output, to: Point2.unitQuad).values,
                source: try Homography.solve(from: Point2.unitQuad, to: surface.input).values,
                generator: surface.generator, color: surface.color, opacity: surface.opacity,
                brightness: surface.brightness, gamma: surface.gamma, feather: surface.feather,
                blendMode: surface.blendMode, enabled: surface.enabled,
                editable: !project.geometryLockedSurfaceIDs.contains(surface.id), ancestry: ancestry.reversed(),
                masks: masks, unsupported: unsupported)
        }
        var warnings: [String] = []
        if project.groups.contains(where: { $0.effects != .init() }) {
            warnings.append("Group color effects require the macOS compositor.")
        }
        if project.outputs.contains(where: { $0.edgeBlend != .init() }) { warnings.append("This project uses edge blending.") }
        if !project.timeline.isEmpty || !project.timelineSettings.markers.isEmpty {
            warnings.append("Parameter automation and timed scene recalls are preserved for the full editor. Play a baked show for those effects.")
        }
        self.warnings = warnings
        var issues: [String: String] = [:]
        for output in project.outputs {
            let reason: String?
            if layers.contains(where: { layer in
                layer.enabled && (layer.outputID == nil || layer.outputID == output.id) &&
                layer.ancestry.contains { id in indexedGroups[id].map { $0.effects != .init() } ?? false }
            }) {
                reason = "This output uses group color effects."
            } else if output.edgeBlend != .init() {
                reason = "This output uses edge blending."
            } else if !project.timeline.isEmpty || !project.timelineSettings.markers.isEmpty {
                reason = "This project uses timed automation."
            } else if let layer = layers.first(where: { $0.enabled && $0.unsupported != nil && ($0.outputID == nil || $0.outputID == output.id) }) {
                reason = "The layer \(layer.name) uses \(layer.unsupported ?? "an unsupported feature")."
            } else {
                reason = nil
            }
            if let reason { issues[output.id.uuidString] = reason + " Play an exported .acshow to present the full scene." }
        }
        presentationIssues = issues
    }

    private static func unsupported(_ layer: Surface, assets: [UUID: MediaAsset], montages: [UUID: MediaMontage]) -> String? {
        if !layer.mesh.isEmpty || !layer.inputMesh.isEmpty || layer.bezierWarp != nil || layer.inputWarp != nil { return "Mesh warp" }
        if layer.materialID != nil || layer.effects != .init() { return "Material or color effect" }
        if layer.feedbackOutputID != nil { return "Output feedback" }
        guard let id = layer.mediaID else { return nil }
        if let montage = montages[id] {
            return montage.clips.contains { assets[$0.assetID]?.audioRouting != nil && ($0.audioEnabled == true || assets[$0.assetID]?.kind == "audio") }
                ? "Custom montage audio routing" : nil
        }
        guard let asset = assets[id] else { return "Missing source" }
        guard ["image", "video", "sequence", "audio"].contains(asset.kind) else { return "Live media source" }
        if let playback = asset.playback, ![MediaPlaybackMode.once, .loop].contains(playback.mode) || playback.rate <= 0 {
            return "Source playback mode"
        }
        if asset.audioRouting != nil { return "Custom audio routing" }
        return nil
    }
}

private struct Show: Encodable {
    let manifest: PortableShowManifest
    let movie: String
    let lights: String?
    let vectors: String?

    init(folder: URL) throws {
        guard folder.pathExtension.lowercased() == PortableShowManifest.folderExtension else {
            throw ProjectError.invalid("choose a .acshow folder")
        }
        let properties = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else {
            throw ProjectError.invalid("a regular .acshow folder is required")
        }
        func file(_ name: String, limit: Int? = nil) throws -> URL {
            let url = folder.appendingPathComponent(name)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, limit.map({ size <= $0 }) ?? true else {
                throw ProjectError.invalid("malformed portable show file \(name)")
            }
            return url
        }
        manifest = try JSONDecoder().decode(PortableShowManifest.self,
            from: boundedRead(try FileHandle(forReadingFrom: file(PortableShowManifest.filename, limit: 4096)), limit: 4096))
        try manifest.validate()
        movie = try file(PortableShowManifest.movieFilename).path
        if manifest.hasAudio { _ = try file(PortableShowManifest.soundFilename) }
        if manifest.hasLighting {
            let url = try file(PortableShowManifest.lightFilename, limit: DMXSequence.maximumFileBytes)
            let sequence = try DMXSequence.load(from: url)
            guard sequence.frames.first?.microseconds == 0,
                  sequence.durationMicroseconds == manifest.microseconds(atFrame: manifest.frameCount) else {
                throw ProjectError.invalid("portable show lighting clock differs from its manifest")
            }
            lights = url.path
        } else { lights = nil }
        if manifest.hasVectors {
            let url = try file(PortableShowManifest.vectorFilename, limit: ILDAFrame.maximumFileBytes)
            let handle = try FileHandle(forReadingFrom: url)
            _ = try ILDAFrame.Sequence(data: boundedRead(handle, limit: ILDAFrame.maximumFileBytes), frameCount: manifest.frameCount)
            vectors = url.path
        } else { vectors = nil }
    }
}

private func boundedRead(_ handle: FileHandle, limit: Int) throws -> Data {
    defer { if handle !== FileHandle.standardInput { try? handle.close() } }
    var result = Data()
    while result.count <= limit {
        let next = try handle.read(upToCount: min(64 * 1024, limit + 1 - result.count)) ?? Data()
        if next.isEmpty { return result }
        result.append(next)
    }
    throw ProjectError.tooLarge
}

private func path(_ request: Request) throws -> URL {
    guard let value = request.path, !value.isEmpty, value.utf8.count <= 32_768, !value.contains("\0") else {
        throw ProjectError.invalid("a local path is required")
    }
    return URL(fileURLWithPath: value).standardizedFileURL
}

private func localAsset(_ url: URL) throws -> MediaAsset {
    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        throw ProjectError.invalid("select a local media file")
    }
    let kind: String
    switch url.pathExtension.lowercased() {
    case "png", "jpg", "jpeg", "bmp", "webp": kind = "image"
    case "webm", "mp4", "mov", "m4v": kind = "video"
    case "wav", "mp3", "ogg", "flac", "m4a": kind = "audio"
    default: throw ProjectError.invalid("unsupported local media extension")
    }
    return MediaAsset(name: url.lastPathComponent, path: url.path, kind: kind)
}

private struct DesktopMontageSample: Encodable {
    struct Leg: Encodable {
        let id: UUID
        let time: Double
        let weight: Double
        let clipCycle: Int

        init(_ leg: MontageLeg) {
            id = leg.clip.id
            time = leg.sourceTime
            weight = leg.weight
            clipCycle = leg.clipCycle
        }
    }
    let visual: [Leg]
    let audio: [Leg]

    init(_ request: Request) throws {
        guard let project = request.project, let id = request.montageID, let time = request.time,
              let sample = try MontageProgram(montages: project.montages, assets: project.assets).sample(id: id, time: time) else {
            throw ProjectError.invalid("choose an existing montage and sample time")
        }
        visual = sample.visual.map(Leg.init)
        audio = sample.audio.map(Leg.init)
    }
}

private func desktop(_ request: Request) throws -> DesktopDocument {
    if request.action == "new" {
        return try DesktopDocument(Project(name: "Untitled", surfaces: [Surface(name: "Surface 1")],
                                           outputs: [OutputConfig(name: "Output 1")]))
    }
    if request.action == "demo" { return try DesktopDocument(Project.demo()) }
    if request.action == "open" { return try DesktopDocument(ProjectStore.load(from: path(request))) }
    guard var project = request.project else { throw ProjectError.invalid("a project is required") }
    try ProjectStore.validate(project)
    if request.action == "save" {
        let target = try path(request)
        guard target.lastPathComponent.lowercased().hasSuffix(".aperturecue.json") else {
            throw ProjectError.invalid("select a .aperturecue.json file")
        }
        try ProjectStore.save(project, to: target)
        return try DesktopDocument(ProjectStore.load(from: target))
    }
    if request.action == "add" {
        let shape = request.shape ?? .quad
        project.surfaces.append(Surface(name: "Surface \(project.surfaces.count + 1)", outputID: request.outputID,
                                        shape: shape, stroke: shape == .bezier ? .bezier : .line))
        return try DesktopDocument(project)
    }
    if request.action == "addOutput" {
        project.outputs.append(OutputConfig(name: "Output \(project.outputs.count + 1)"))
        return try DesktopDocument(project)
    }
    if request.action == "importOBJ" {
        let url = try path(request)
        guard url.pathExtension.lowercased() == "obj", try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Scene3DError.invalid("choose a local .obj file")
        }
        let data = try boundedRead(FileHandle(forReadingFrom: url), limit: 16 * 1024 * 1024)
        guard let source = String(data: data, encoding: .utf8) else { throw Scene3DError.invalid("OBJ must be UTF-8") }
        let output = request.outputID.flatMap { id in project.outputs.first { $0.id == id } }
        let aspect = output.map { Double($0.width) / Double($0.height) } ?? 16.0 / 9.0
        project.liveOBJScene = try LiveOBJScene.framed(name: url.deletingPathExtension().lastPathComponent,
            mesh: OBJMesh.parse(source), outputID: output?.id, aspect: aspect)
        return try DesktopDocument(project)
    }
    if request.action == "configureOBJ" {
        guard var model = project.liveOBJScene, let camera = request.camera, let lighting = request.lighting else {
            throw Scene3DError.invalid("choose a model with complete camera and lighting settings")
        }
        model.camera = camera
        model.lighting = lighting
        model.mediaID = request.assetID
        model.outputID = request.outputID
        project.liveOBJScene = model
        return try DesktopDocument(project)
    }
    if request.action == "removeOBJ" {
        project.liveOBJScene = nil
        return try DesktopDocument(project)
    }
    if request.action == "importMontageAsset" {
        project.assets.append(try localAsset(path(request)))
        return try DesktopDocument(project)
    }
    if request.action == "saveMontage" {
        guard let montage = request.montage, !montage.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProjectError.invalid("enter a name and timing for the montage")
        }
        if let index = project.montages.firstIndex(where: { $0.id == montage.id }) { project.montages[index] = montage }
        else { project.montages.append(montage) }
        return try DesktopDocument(project)
    }
    if request.action == "removeMontage" {
        guard let index = project.montages.firstIndex(where: { $0.id == request.montageID }) else {
            throw ProjectError.invalid("choose a montage to remove")
        }
        let id = project.montages[index].id
        guard !(project.surfaces + project.cues.flatMap(\.surfaces)).contains(where: { $0.mediaID == id }),
              project.liveOBJScene?.mediaID != id else {
            throw ProjectError.invalid("remove the montage from surfaces, scenes and the 3D model first")
        }
        project.montages.remove(at: index)
        return try DesktopDocument(project)
    }
    if request.action == "saveMask" || request.action == "removeMask" {
        func update(_ masks: inout [CompositionMask]) throws {
            if let mask = request.mask, request.action == "saveMask" {
                if let index = masks.firstIndex(where: { $0.id == mask.id }) { masks[index] = mask }
                else { masks.append(mask) }
            } else if let id = request.maskID, let index = masks.firstIndex(where: { $0.id == id }), request.action == "removeMask" {
                masks.remove(at: index)
            } else { throw ProjectError.invalid("choose a mask to edit") }
        }
        switch request.maskScope {
        case "global": try update(&project.globalMasks)
        case "group":
            guard let index = project.groups.firstIndex(where: { $0.id == request.groupID }) else {
                throw ProjectError.invalid("select a group")
            }
            try update(&project.groups[index].masks)
        case "layer":
            guard let index = project.surfaces.firstIndex(where: { $0.id == request.surfaceID }),
                  !project.geometryLockedSurfaceIDs.contains(project.surfaces[index].id) else {
                throw ProjectError.invalid("select an unlocked surface")
            }
            try update(&project.surfaces[index].masks)
        default: throw ProjectError.invalid("choose a mask scope")
        }
        return try DesktopDocument(project)
    }
    guard let id = request.surfaceID, let index = project.surfaces.firstIndex(where: { $0.id == id }) else {
        throw ProjectError.invalid("select an existing surface")
    }
    switch request.action {
    case "cage":
        guard !project.geometryLockedSurfaceIDs.contains(id), let points = request.points else {
            throw ProjectError.invalid("geometry is locked or the cage is incomplete")
        }
        project = try SurfaceEditing.editingCage(surfaceID: id, points: points, input: request.input == true, in: project)
    case "edit":
        if let name = request.name { project.surfaces[index].name = name }
        if let opacity = request.opacity { project.surfaces[index].opacity = opacity }
        if let color = request.color { project.surfaces[index].color = color }
        if let generator = request.generator { project.surfaces[index].generator = generator }
        if let enabled = request.enabled { project.surfaces[index].enabled = enabled }
        if request.clearOutput == true { project.surfaces[index].outputID = nil }
        else if let output = request.outputID { project.surfaces[index].outputID = output }
    case "import":
        let asset = try localAsset(path(request))
        project.assets.append(asset)
        project.surfaces[index].mediaID = asset.id
        project.surfaces[index].feedbackOutputID = nil
        if asset.kind == "audio" { project.surfaces[index].opacity = 0 }
    case "source":
        project.surfaces[index].mediaID = request.assetID
        project.surfaces[index].feedbackOutputID = nil
    default:
        throw ProjectError.invalid("unrecognized desktop operation")
    }
    return try DesktopDocument(project)
}

do {
    let frame = try boundedRead(.standardInput, limit: 32 * 1024 * 1024)
    let request = try JSONDecoder().decode(Request.self, from: frame)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data: Data
    switch request.action {
    case "show": data = try encoder.encode(Show(folder: path(request)))
    case "sampleMontage": data = try encoder.encode(DesktopMontageSample(request))
    default: data = try encoder.encode(desktop(request))
    }
    try FileHandle.standardOutput.write(contentsOf: data)
} catch {
    let message = error.localizedDescription + "\n"
    try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
    exit(1)
}
