#if os(macOS)
import AppKit
import MappingCore

@MainActor enum LiveOBJSelfTest {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let size = 96
    private static let center = SIMD2<Int>(48, 58)
    private static let red: [UInt8] = [255, 0, 0, 255]
    private static let green: [UInt8] = [0, 255, 0, 255]
    private static let black: [UInt8] = [0, 0, 0, 255]

    static func run() -> Int32 {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ApertureCueLiveOBJ-" + UUID().uuidString)
        let report = URL(fileURLWithPath: manager.currentDirectoryPath)
            .appendingPathComponent("artifacts/local/live-obj/report.json")
        let start = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var samples: [String: [UInt8]] = [:]
        var problem: String?
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: folder) }
            let editor = EditorController()
            editor.timer?.invalidate()
            editor.metalView.isPaused = true
            defer {
                editor.closeOutputs()
                editor.media.reset()
                editor.dirty = false
                editor.window?.close()
            }
            let png = folder.appendingPathComponent("Original colors.png")
            try makeTexture(at: png)
            let asset = MediaAsset(name: "Original UV colors", path: png.path, kind: "image")
            let illustrated = OutputConfig(name: "Model route", width: size, height: size)
            let other = OutputConfig(name: "Empty route", width: size, height: size)
            editor.project = Project(name: "Original live 3D fixture", assets: [asset], outputs: [illustrated, other])
            editor.selectedID = nil
            editor.reconcile()
            editor.refresh()

            let redUV = Point2(0.125, 0.5), greenUV = Point2(0.375, 0.5)
            let crossing = triangle(depths: [1.5, 4, 2.5], uv: [redUV, redUV, redUV])
                + triangle(depths: [4, 1.5, 2.5], uv: [greenUV, greenUV, greenUV])
            let meshFile = folder.appendingPathComponent("Crossing.obj")
            try obj(crossing).write(to: meshFile, atomically: true, encoding: .utf8)
            let mesh = try OBJProjection.readMesh(meshFile)
            var scene = try LiveOBJScene.framed(name: "Crossing", mesh: mesh, mediaID: asset.id, outputID: illustrated.id)
            scene.camera = Camera3D(position: Point3(0, 0, 0), target: Point3(0, 0, -1), verticalFOV: 90, aspect: 1,
                                    near: 0.5, far: 12)
            try editor.setLiveOBJScene(scene, action: "Import live OBJ")
            try require(editor.history.canUndo && editor.project.liveOBJScene == scene && editor.project.surfaces.isEmpty,
                        "Live mesh import did not create one persistent scene")
            editor.undoEdit()
            try require(editor.project.liveOBJScene == nil && editor.renderer.liveOBJScene == nil, "Undo left a live model behind")
            editor.redoEdit()
            try require(editor.project.liveOBJScene == scene, "Redo did not restore the scene")
            try require(wait { editor.media.texture(for: asset.id) != nil }, "A live-only media source did not load")
            checks.append("Production OBJ import journals one persistent scene and loads a live-only texture")

            let left = SIMD2<Int>(31, 62), right = SIMD2<Int>(64, 62)
            let crossingFrame = try frame(editor.renderer)
            try expect(crossingFrame, at: left, red, "left intersection", samples: &samples)
            try expect(crossingFrame, at: right, green, "right intersection", samples: &samples)
            try expect(crossingFrame, at: SIMD2(2, 2), black, "outside model", samples: &samples)
            var reversed = scene
            reversed.mesh.indices = Array(mesh.indices.suffix(3)) + Array(mesh.indices.prefix(3))
            try editor.setLiveOBJScene(reversed, action: "Reverse test triangles")
            let reversedFrame = try frame(editor.renderer)
            try expect(reversedFrame, at: left, red, "left with reversed order", samples: &samples)
            try expect(reversedFrame, at: right, green, "right with reversed order", samples: &samples)
            checks.append("Each crossing face wins at the closer pixel, independent of triangle ordering")

            var clipped = scene
            clipped.mesh = madeMesh(triangle(depths: [1.5, 1.5, 0.1], uv: [redUV, redUV, redUV]))
            try editor.setLiveOBJScene(clipped, action: "Clip test")
            let clipFrame = try frame(editor.renderer)
            try expect(clipFrame, at: SIMD2(48, 75), red, "near-plane retained segment", samples: &samples)
            try expect(clipFrame, at: SIMD2(48, 34), black, "near-plane clipped segment", samples: &samples)
            clipped.mesh = madeMesh(triangle(depths: [13, 13, 13], uv: [redUV, redUV, redUV]))
            try editor.setLiveOBJScene(clipped, action: "Far clip test")
            try expect(frame(editor.renderer), at: center, black, "beyond far plane", samples: &samples)
            checks.append("Metal clips a crossing triangle at the near plane and rejects geometry beyond the far plane")

            var textured = scene
            textured.mesh = madeMesh(triangle(depths: [1, 8, 1], uv: [Point2(0.1, 0.75), Point2(0.6, 0.75), Point2(0.1, 0.75)]))
            try editor.setLiveOBJScene(textured, action: "Perspective UV test")
            // A linear screen interpolation at this sample gives u≈0.42 (green).
            // Reciprocal-depth interpolation gives u≈0.19 in the red band.
            try expect(frame(editor.renderer), at: SIMD2(62, 72), red, "perspective texture coordinate", samples: &samples)
            let topUV = Point2(0.625, 0.75)
            textured.mesh = madeMesh(triangle(depths: [2, 2, 2], uv: [topUV, topUV, topUV]))
            try editor.setLiveOBJScene(textured, action: "UV origin test")
            try expect(frame(editor.renderer), at: center, [0, 0, 255, 255], "OBJ bottom-left UV", samples: &samples)
            let transparentUV = Point2(0.875, 0.5)
            textured.mesh = madeMesh(triangle(depths: [1, 1, 1], uv: [transparentUV, transparentUV, transparentUV])
                + triangle(depths: [3, 3, 3], uv: [redUV, redUV, redUV]))
            try editor.setLiveOBJScene(textured, action: "Alpha cutout test")
            try expect(frame(editor.renderer), at: center, red, "discarded alpha does not write depth", samples: &samples)
            checks.append("UVs interpolate through perspective, use the OBJ vertical origin and respect alpha cutout depth")

            try editor.setLiveOBJScene(scene, action: "Restore intersection")
            editor.openOutput(illustrated, fullscreen: false, showWindow: false)
            editor.openOutput(other, fullscreen: false, showWindow: false)
            guard let modelOutput = editor.outputWindows[.preview(illustrated.id)]?.1,
                  let emptyOutput = editor.outputWindows[.preview(other.id)]?.1 else { throw Failure(message: "Could not open logical previews") }
            try expect(frame(modelOutput), at: left, red, "matching logical route", samples: &samples)
            try expect(frame(emptyOutput), at: left, black, "unmatched logical route", samples: &samples)
            let underlay = Surface(name: "2D underlay", output: Point2.unitQuad, color: [0, 0, 1], generator: "solid")
            editor.mutate("Add test underlay") { $0.surfaces = [underlay] }
            let layered = try frame(modelOutput)
            try expect(layered, at: left, red, "model over 2D surface", samples: &samples)
            try expect(layered, at: SIMD2(2, 2), [0, 0, 255, 255], "2D surface outside model", samples: &samples)
            let rightMask = CompositionMask(points: [Point2(0.5, 0), Point2(1, 0), Point2(1, 1), Point2(0.5, 1)])
            editor.mutate("Set test output mask") { $0.globalMasks = [rightMask] }
            let masked = try frame(modelOutput)
            try expect(masked, at: left, black, "global mask removes model pixel", samples: &samples)
            try expect(masked, at: right, green, "global mask retains model pixel", samples: &samples)
            editor.undoEdit()
            editor.undoEdit()
            editor.blackout = true
            editor.updateRender()
            try expect(frame(modelOutput), at: left, black, "output blackout", samples: &samples)
            editor.blackout = false
            editor.modePicker.selectItem(at: 1)
            editor.updateRender()
            try require(editor.renderer.liveOBJScene == nil, "The model obscured the editor input view")
            guard let exported = editor.compositionExportFrame(width: size, height: size) else { throw Failure(message: "Editor export failed") }
            try expect(exported, at: left, red, "export while editing input", samples: &samples)
            try require(editor.renderer.liveOBJScene == nil, "Export did not restore the editor input renderer")
            editor.modePicker.selectItem(at: 0)
            editor.updateRender()
            checks.append("Logical windows respect routing, global masks and blackout, and export includes the model during input editing")

            let projectFile = folder.appendingPathComponent("Live OBJ.aperturecue.json")
            editor.saveTo(projectFile)
            try manager.removeItem(at: meshFile)
            editor.openProject(projectFile)
            try require(editor.project.liveOBJScene == scene && !editor.dirty, "Reopened project lost the camera or embedded mesh")
            try require(wait { editor.media.texture(for: asset.id) != nil }, "The reopened texture did not load")
            try expect(frame(editor.renderer), at: left, red, "reopened scene pixel", samples: &samples)
            var cameraMove = scene
            cameraMove.camera.target = Point3(2.5, 0, -1)
            try editor.setLiveOBJScene(cameraMove, action: "Move test camera")
            try expect(frame(editor.renderer), at: left, black, "camera turned away", samples: &samples)
            editor.undoEdit()
            try expect(frame(editor.renderer), at: left, red, "camera after Undo", samples: &samples)
            checks.append("Save/Open works without the original OBJ, and camera edits reproject the stored geometry with Undo")

            try verifyLighting(editor, scene: scene, folder: folder, redUV: redUV, checks: &checks, samples: &samples)

            let clip = folder.appendingPathComponent("Original time colors.mov")
            try MontageSelfTest.makeMovie(at: clip, fps: 15)
            let movie = MediaAsset(name: "Original H.264", path: clip.path, kind: "video", volume: 0)
            editor.mutate("Add test movie") { $0.assets.append(movie) }
            var animated = scene
            animated.mediaID = movie.id
            try editor.setLiveOBJScene(animated, action: "Texture with test movie")
            try require(wait { editor.media.duration(for: movie.id) > 3.9 }, "A scene-only movie was not admitted to the decoder")
            for (time, color, name) in [(0.4, 0, "movie before seek"), (1.4, 1, "movie after seek")] {
                editor.seekShow(to: time)
                try require(wait {
                    editor.media.update()
                    return editor.media.texture(for: movie.id) != nil
                }, "The 3D video texture did not publish after seek to \(time)")
                let pixel = try rgba(frame(editor.renderer), at: left)
                samples[name] = pixel
                try require(pixel[color] > 175 && pixel[1 - color] < 70 && pixel[2] < 70 && pixel[3] == 255,
                            "\(name): wrong decoded RGB channels \(pixel)")
            }
            checks.append("A scene-only H.264 texture follows the production show transport and updates the rendered model")
        } catch {
            problem = error.localizedDescription
        }
        var result: [String: Any] = ["passed": problem == nil, "checkCount": checks.count, "checks": checks, "samplesRGBA": samples,
                                     "resolution": [size, size], "fixtureMedia": "original PNG and 160×96 H.264 MOV at 15 fps", "logicalOutputCount": 2,
                                     "timestampUTC": ISO8601DateFormatter().string(from: Date()),
                                     "elapsedSeconds": ProcessInfo.processInfo.systemUptime - start, "hardwareVerification": false]
        if let problem { result["failure"] = problem; fputs("FAIL live OBJ: \(problem)\n", stderr) }
        do {
            try manager.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: report)
        } catch {
            fputs("Live OBJ report failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
        for check in checks { print("PASS live OBJ: " + check) }
        return problem == nil ? 0 : 1
    }

    private static func triangle(depths: [Double], uv: [Point2]) -> [OBJVertex] {
        let plane = [Point2(-0.75, -0.65), Point2(0.75, -0.65), Point2(0, 0.8)]
        return plane.indices.map { i in OBJVertex(position: Point3(plane[i].x * depths[i], plane[i].y * depths[i], -depths[i]), uv: uv[i]) }
    }

    private static func verifyLighting(_ editor: EditorController, scene: LiveOBJScene, folder: URL, redUV: Point2,
                                       checks: inout [String], samples: inout [String: [UInt8]]) throws {
        guard let mediaID = scene.mediaID else { throw Failure(message: "Missing lighting fixture texture") }
        let flat = triangle(depths: [2, 2, 2], uv: [redUV, redUV, redUV])
        var lit = scene
        lit.mesh = madeMesh(flat)
        try editor.setLiveOBJScene(lit, action: "Use lighting test mesh")
        var light = lit.lighting
        light.enabled = true
        light.direction = Point3(0, 0, 8)
        light.ambient = 0.25
        light.diffuse = 0.5
        try editor.setLiveOBJLighting(light)
        try expect(frame(editor.renderer), at: center, [191, 0, 0, 255], "Lambert from fallback normal", samples: &samples)
        editor.undoEdit()
        try expect(frame(editor.renderer), at: center, red, "unlit texture after Undo", samples: &samples)
        editor.redoEdit()
        try expect(frame(editor.renderer), at: center, [191, 0, 0, 255], "lighting after Redo", samples: &samples)

        let authored = """
        v -1.5 -1.3 -2
        v 1.5 -1.3 -2
        v 0 1.6 -2
        vt 0.125 0.5
        vn 0 0 -4
        f 1/1/1 2/1/1 3/1/1
        """
        let normalFile = folder.appendingPathComponent("Authored normal.obj")
        try authored.write(to: normalFile, atomically: true, encoding: .utf8)
        lit.mesh = try OBJProjection.readMesh(normalFile)
        lit.lighting = light
        try editor.setLiveOBJScene(lit, action: "Use authored OBJ normal")
        try expect(frame(editor.renderer), at: center, [64, 0, 0, 255], "ambient from authored normal facing away", samples: &samples)
        checks.append("Geometric and authored normals control ambient and diffuse texture pixels, with Undo and Redo")

        var smooth = flat
        smooth[1].normal = Point3(1, 0, 0)
        lit.mesh = madeMesh(smooth)
        try editor.setLiveOBJScene(lit, action: "Use interpolated normals")
        let image = try frame(editor.renderer)
        for (pixel, name) in [(SIMD2<Int>(31, 62), "interpolation near geometric normal"),
                              (SIMD2<Int>(64, 62), "interpolation near authored normal")] {
            let x = (Double(pixel.x) + 0.5) * 2 / Double(size) - 1
            let y = 1 - (Double(pixel.y) + 0.5) * 2 / Double(size)
            let top = (y + 0.65) / 1.45
            let right = (x + 0.75 * (1 - top)) / 1.5
            let cosine = (1 - right) / hypot(right, 1 - right)
            let component = UInt8((255 * (0.25 + 0.5 * cosine)).rounded())
            try expect(image, at: pixel, [component, 0, 0, 255], name, samples: &samples)
        }
        let saved = folder.appendingPathComponent("Lit mesh.aperturecue.json")
        editor.saveTo(saved)
        editor.openProject(saved)
        try require(editor.project.liveOBJScene == lit && !editor.dirty, "Reopened schema lost lighting or normals")
        try require(wait { editor.media.texture(for: mediaID) != nil }, "Lit texture did not load after reopening")
        let reopened = try rgba(frame(editor.renderer), at: SIMD2(31, 62))
        try require(reopened == samples["interpolation near geometric normal"], "Reopened lit mesh did not reproduce its frame")
        checks.append("Metal interpolates and normalizes mixed vertex normals and reproduces lighting after project reopen")
    }

    private static func madeMesh(_ vertices: [OBJVertex]) -> OBJMesh {
        OBJMesh(vertices: vertices, indices: vertices.indices.map(UInt32.init))
    }

    private static func obj(_ vertices: [OBJVertex]) -> String {
        let positions = vertices.map { "v \($0.position.x) \($0.position.y) \($0.position.z)" }
        let texture = vertices.compactMap(\.uv).map { "vt \($0.x) \($0.y)" }
        let faces = stride(from: 1, through: vertices.count, by: 3).map { "f \($0)/\($0) \($0 + 1)/\($0 + 1) \($0 + 2)/\($0 + 2)" }
        return (positions + texture + faces).joined(separator: "\n") + "\n"
    }

    private static func wait(_ condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.015))
        }
        return condition()
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message: message) }
    }

    private static func frame(_ renderer: MetalRenderer) throws -> NSBitmapImageRep {
        guard let image = renderer.snapshot(width: size, height: size), renderer.errorDescription.isEmpty else {
            throw Failure(message: "Metal snapshot failed: " + renderer.errorDescription)
        }
        return image
    }

    private static func expect(_ image: NSBitmapImageRep, at pixel: SIMD2<Int>, _ expected: [UInt8], _ name: String,
                               samples: inout [String: [UInt8]]) throws {
        let result = try rgba(image, at: pixel)
        samples[name] = result
        try require(zip(result, expected).allSatisfy { abs(Int($0) - Int($1)) <= 1 }, "\(name): expected \(expected), saw \(result)")
    }

    private static func rgba(_ image: NSBitmapImageRep, at pixel: SIMD2<Int>) throws -> [UInt8] {
        guard let bytes = image.bitmapData else { throw Failure(message: "Metal snapshot has no pixels") }
        let offset = pixel.y * image.bytesPerRow + pixel.x * 4
        return (0..<4).map { bytes[offset + $0] }
    }

    private static func makeTexture(at url: URL) throws {
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 8,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 64, bitsPerPixel: 32),
              let bytes = image.bitmapData else { throw Failure(message: "Original fixture bitmap allocation failed") }
        for y in 0..<8 {
            let bands: [[UInt8]] = [red, green, y < 4 ? [0, 0, 255, 255] : [255, 255, 0, 255], [0, 0, 0, 0]]
            for x in 0..<16 {
                for c in 0..<4 { bytes[y * 64 + x * 4 + c] = bands[x / 4][c] }
            }
        }
        guard let png = image.representation(using: .png, properties: [:]) else { throw Failure(message: "Original fixture PNG encoding failed") }
        try png.write(to: url)
    }
}
#endif
