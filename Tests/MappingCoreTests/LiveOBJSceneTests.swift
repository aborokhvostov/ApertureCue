import Foundation
import XCTest
@testable import MappingCore

final class LiveOBJSceneTests: XCTestCase {
    private let model = """
    v -1 -1 0
    v 1 -1 0
    v 0 1 0.2
    vt 0 0
    vt 1 0
    vt 0.5 1
    f 1/1 2/2 3/3
    """

    func testInitialCameraFramesTranslatedAndTinyGeometry() throws {
        let mesh = try OBJMesh.parse(model)
        let offset = Point3(9e8, -8e8, 5e8)
        let translated = OBJMesh(vertices: mesh.vertices.map { vertex in
            let p = vertex.position
            return OBJVertex(position: Point3(p.x + offset.x, p.y + offset.y, p.z + offset.z), uv: vertex.uv)
        }, indices: mesh.indices)
        let tiny = OBJMesh(vertices: mesh.vertices.map { vertex in
            let p = vertex.position
            return OBJVertex(position: Point3(p.x * 1e-8, p.y * 1e-8, p.z * 1e-8), uv: vertex.uv)
        }, indices: mesh.indices)
        for candidate in [mesh, translated, tiny] {
            let scene = try LiveOBJScene.framed(name: "Generated triangle", mesh: candidate)
            let portrait = try LiveOBJScene.framed(name: "Generated portrait", mesh: candidate, aspect: 9.0 / 16.0)
            try scene.validate()
            try portrait.validate()
            XCTAssertEqual(portrait.camera.aspect, 9.0 / 16.0)
            let bounds = try LiveOBJScene.validatedBounds(of: candidate)
            let expectedCenter = Point3(
                bounds.minimum.x + (bounds.maximum.x - bounds.minimum.x) / 2,
                bounds.minimum.y + (bounds.maximum.y - bounds.minimum.y) / 2,
                bounds.minimum.z + (bounds.maximum.z - bounds.minimum.z) / 2
            )
            for framed in [scene, portrait] {
                XCTAssertEqual(framed.camera.target, expectedCenter)
                for vertex in candidate.vertices {
                    let projected = try XCTUnwrap(framed.camera.project(vertex.position))
                    XCTAssertTrue((0.12...0.88).contains(projected.x))
                    XCTAssertTrue((0.12...0.88).contains(projected.y))
                    XCTAssertGreaterThan(projected.depth, framed.camera.near)
                    XCTAssertGreaterThan(framed.camera.far, projected.depth)
                }
            }
        }
        for source in ["v -1 0 -1\nv 1 0 -1\nv 0 0 1\nf 1 2 3", "v 0 -1 -1\nv 0 -1 1\nv 0 1 0\nf 1 2 3"] {
            let plane = try OBJMesh.parse(source)
            let camera = try LiveOBJScene.framed(name: "Flat panel", mesh: plane).camera
            let points = try plane.vertices.map { try XCTUnwrap(camera.project($0.position)) }
            let twiceArea = (points[1].x - points[0].x) * (points[2].y - points[0].y)
                - (points[1].y - points[0].y) * (points[2].x - points[0].x)
            XCTAssertGreaterThan(abs(twiceArea), 0.03)
        }
    }

    func testRejectsMalformedSceneMeshCameraAndBudgets() throws {
        let mesh = try OBJMesh.parse(model)
        var scene = try LiveOBJScene.framed(name: "Original fixture", mesh: mesh)
        let invalidIndices: [[UInt32]] = [[], [0, 1], [0, 1, UInt32.max], [0, 0, 1]]
        for indices in invalidIndices {
            scene.mesh.indices = indices
            XCTAssertThrowsError(try scene.validate())
        }
        scene.mesh = mesh
        scene.mesh.indices.reserveCapacity((LiveOBJScene.maximumTriangles + 1) * 3)
        for _ in 1..<LiveOBJScene.maximumTriangles { scene.mesh.indices.append(contentsOf: mesh.indices) }
        try scene.validate()
        scene.mesh.indices.append(contentsOf: mesh.indices)
        XCTAssertThrowsError(try scene.validate())
        scene.mesh = mesh
        scene.mesh.vertices = Array(repeating: mesh.vertices[0], count: LiveOBJScene.maximumVertices + 1)
        XCTAssertThrowsError(try scene.validate())
        scene.mesh = mesh
        scene.mesh.vertices[2].position = Point3(0, -1, 0)
        XCTAssertThrowsError(try scene.validate())
        scene.mesh = mesh
        scene.mesh.vertices[0].uv = Point2(.infinity, 0)
        XCTAssertThrowsError(try scene.validate())
        scene.mesh = mesh
        scene.camera.near = 1e-50
        XCTAssertThrowsError(try scene.validate())
        scene.camera = Camera3D()
        scene.camera.far = scene.camera.near.nextUp
        XCTAssertThrowsError(try scene.validate())
        scene.camera = Camera3D()
        scene.camera.position = Point3(0, 0, 1e11)
        XCTAssertThrowsError(try scene.validate())
    }

    func testValidatesVisualMediaAndOutputLinks() throws {
        let texture = MediaAsset(name: "Image", path: "/original.png", kind: "image")
        let audio = MediaAsset(name: "Audio", path: "/original.wav", kind: "audio")
        let montage = MediaMontage()
        let output = OutputConfig()
        let scene = try LiveOBJScene.framed(name: "Original fixture", mesh: OBJMesh.parse(model),
                                            mediaID: texture.id, outputID: output.id)
        var project = Project(assets: [texture, audio], outputs: [output], montages: [montage], liveOBJScene: scene)
        try ProjectStore.validate(project)
        project.liveOBJScene?.mediaID = montage.id
        try ProjectStore.validate(project)
        project.liveOBJScene?.mediaID = audio.id
        XCTAssertThrowsError(try ProjectStore.validate(project))
        project.liveOBJScene?.mediaID = UUID()
        XCTAssertThrowsError(try ProjectStore.validate(project))
        project.liveOBJScene?.mediaID = nil
        try ProjectStore.validate(project)
        project.liveOBJScene?.outputID = UUID()
        XCTAssertThrowsError(try ProjectStore.validate(project))
        project.liveOBJScene?.outputID = nil
        try ProjectStore.validate(project)
    }

    func testSchemaSeventeenIgnoresAnUnrecognizedSceneField() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("OriginalLiveOBJMigration-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("legacy.aperturecue.json")
        let scene = try LiveOBJScene.framed(name: "New schema fixture", mesh: OBJMesh.parse(model))
        let older = Project(version: 17, surfaces: [Surface()], liveOBJScene: scene)
        let encoded = try JSONEncoder().encode(older)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["liveOBJScene"])
        fields["liveOBJScene"] = ["unknown payload"]
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        let upgraded = try ProjectStore.load(from: file)
        XCTAssertEqual(upgraded.version, Project.currentVersion)
        XCTAssertEqual(upgraded.surfaces, older.surfaces)
        XCTAssertNil(upgraded.liveOBJScene)
        try ProjectStore.save(older, to: file)
        XCTAssertEqual(try ProjectStore.load(from: file), upgraded)
        fields["version"] = Project.currentVersion
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        XCTAssertThrowsError(try ProjectStore.load(from: file))
    }

    func testSchemaEighteenPreservesEmbeddedSceneAndIgnoresUndefinedLighting() throws {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appendingPathComponent("OriginalUnlitMigration-" + UUID().uuidString)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("legacy.aperturecue.json")
        let output = OutputConfig()
        let mesh = try OBJMesh.parse(model)
        let unlit = try LiveOBJScene.framed(name: "Schema 18 fixture", mesh: mesh, outputID: output.id)
        var currentScene = unlit
        currentScene.mesh.vertices[0].normal = Point3(0, 0, 1)
        currentScene.lighting = OBJLighting(enabled: true)
        let legacy = Project(version: 18, outputs: [output], liveOBJScene: currentScene)

        let encoded = try JSONEncoder().encode(legacy)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var payload = try XCTUnwrap(fields["liveOBJScene"] as? [String: Any])
        var legacyMesh = try XCTUnwrap(payload["mesh"] as? [String: Any])
        var vertices = try XCTUnwrap(legacyMesh["vertices"] as? [[String: Any]])
        XCTAssertNil(payload["lighting"])
        XCTAssertNil(vertices[0]["normal"])
        vertices[0]["normal"] = "unknown vertex extension"
        legacyMesh["vertices"] = vertices
        payload["mesh"] = legacyMesh
        payload["lighting"] = ["unknown scene extension"]
        fields["liveOBJScene"] = payload
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        let migrated = try ProjectStore.load(from: file)
        XCTAssertEqual(migrated.version, Project.currentVersion)
        XCTAssertEqual(migrated.liveOBJScene, unlit)
        try ProjectStore.save(legacy, to: file)
        XCTAssertEqual(try ProjectStore.load(from: file), migrated)
        fields["version"] = Project.currentVersion
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        XCTAssertThrowsError(try ProjectStore.load(from: file))
    }

    func testRejectsInvalidLightingAndVertexNormalDirections() throws {
        let tiny = OBJLighting(enabled: true, direction: Point3(0, -Double.leastNonzeroMagnitude, 0))
        let large = OBJLighting(enabled: true, direction: Point3(1e9, 1e9, 0))
        XCTAssertEqual(try tiny.normalizedDirection(), Point3(0, -1, 0))
        XCTAssertEqual(try large.normalizedDirection().x, 1 / sqrt(2.0), accuracy: 1e-15)
        let mesh = try OBJMesh.parse(model)
        var scene = try LiveOBJScene.framed(name: "Lighting validation fixture", mesh: mesh)
        scene.lighting = large
        try scene.validate()
        for direction in [Point3(0, 0, 0), Point3(.infinity, 0, 1), Point3(0, 0, 1e10)] {
            scene.lighting.direction = direction
            XCTAssertThrowsError(try scene.validate())
            scene.lighting = large
            scene.mesh.vertices[0].normal = direction
            XCTAssertThrowsError(try scene.validate())
            scene.mesh = mesh
        }
        scene.lighting.ambient = -.leastNonzeroMagnitude
        XCTAssertThrowsError(try scene.validate())
        scene.lighting = large
        scene.lighting.diffuse = 1.0.nextUp
        XCTAssertThrowsError(try scene.validate())
        scene.lighting.diffuse = .nan
        XCTAssertThrowsError(try scene.validate())
    }

    func testDenseAuthoredNormalsSaveWithinBoundedCompactProject() throws {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appendingPathComponent("OriginalDenseLitMesh-" + UUID().uuidString)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("dense.aperturecue.json")
        let normal = Point3(0.5643221764599416, -0.6538414491308717, 0.5040011145462286)
        let triangle = [
            OBJVertex(position: Point3(-1.6786546082766436, -1.1316200845434437, -0.2168720959012325),
                      uv: Point2(0.0734439937745355, 0.18999542348755648), normal: normal),
            OBJVertex(position: Point3(0.6423317759207137, -1.1316200845434437, -0.2168720959012325),
                      uv: Point2(0.8734439937745355, 0.17329753976026858), normal: normal),
            OBJVertex(position: Point3(0.9066899132766515, 1.1153589965250124, 0.21213051542829058),
                      uv: Point2(0.5673639737190163, 0.71355079903596745), normal: normal)
        ]
        let vertices = Array(repeating: triangle, count: 16_000).flatMap { $0 }
        let mesh = OBJMesh(vertices: vertices, indices: vertices.indices.map(UInt32.init))
        var scene = try LiveOBJScene.framed(name: "Dense authored normals", mesh: mesh)
        scene.lighting.enabled = true
        let project = Project(liveOBJScene: scene)
        let pretty = JSONEncoder()
        pretty.outputFormatting = [.prettyPrinted]
        XCTAssertTrue(try pretty.encode(project).count > ProjectStore.maximumFileSize)

        try ProjectStore.save(project, to: file)
        XCTAssertTrue(try Data(contentsOf: file).count <= ProjectStore.maximumFileSize)
        XCTAssertEqual(try ProjectStore.load(from: file), project)
    }

    func testEmbeddedGeometrySurvivesHistorySaveRecoveryAndCollect() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OriginalLiveOBJPersistence-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("triangle.obj")
        try model.write(to: input, atomically: true, encoding: .utf8)
        let texture = root.appendingPathComponent("original.png")
        let textureBytes = Data([60, 120, 240, 255])
        try textureBytes.write(to: texture)
        let asset = MediaAsset(name: "Original texture", path: texture.path, kind: "image")
        let output = OutputConfig()
        let mesh = try OBJMesh.parse(String(contentsOf: input, encoding: .utf8))
        let before = Project(assets: [asset], outputs: [output])
        var after = before
        after.liveOBJScene = try LiveOBJScene.framed(name: "Embedded triangle", mesh: mesh,
                                                    mediaID: asset.id, outputID: output.id)
        let history = EditHistory()
        history.commit(before: before, after: after, label: "Import live OBJ")
        XCTAssertEqual(history.undo(current: after), before)
        XCTAssertEqual(history.redo(current: before), after)
        let document = root.appendingPathComponent("scene.aperturecue.json")
        let baseline = try ProjectStore.saveWithRecoveryBaseline(after, to: document)
        try fm.removeItem(at: input)
        XCTAssertEqual(try ProjectStore.load(from: document), after)
        var moved = after
        moved.liveOBJScene?.camera.position.x += 0.25
        moved.liveOBJScene?.lighting = OBJLighting(enabled: true, direction: Point3(-1, 2, 3), ambient: 0.2, diffuse: 0.7)
        moved.liveOBJScene?.mesh.vertices[0].normal = Point3(0, 0, 1)
        history.commit(before: after, after: moved, label: "Edit live OBJ lighting")
        XCTAssertEqual(history.undo(current: moved), after)
        XCTAssertEqual(history.redo(current: after), moved)
        try ProjectStore.saveRecovery(moved, for: document, baseline: baseline)
        XCTAssertEqual(try ProjectStore.loadRecovery(for: document), moved)
        let copy = try ProjectStore.collect(moved, to: root.appendingPathComponent("portable"))
        try fm.removeItem(at: texture)
        let collected = try ProjectStore.load(from: copy)
        XCTAssertEqual(collected.liveOBJScene, moved.liveOBJScene)
        let collectedTexture = try XCTUnwrap(collected.assets.first)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: collectedTexture.path)), textureBytes)
        XCTAssertTrue(collectedTexture.path != asset.path)
    }
}
