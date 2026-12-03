import Foundation
import MappingCore

struct DesktopOBJ: Encodable {
    let scene: LiveOBJScene
    let origin: Point3
    let clip: [Double]
    let light: Point3

    init(_ scene: LiveOBJScene) throws {
        self.scene = scene
        let bounds = try LiveOBJScene.validatedBounds(of: scene.mesh)
        origin = Point3((bounds.minimum.x + bounds.maximum.x) / 2,
                        (bounds.minimum.y + bounds.maximum.y) / 2,
                        (bounds.minimum.z + bounds.maximum.z) / 2)
        clip = try scene.camera.webGLClipTransform(relativeTo: origin)
        light = try scene.lighting.normalizedDirection()
    }
}
