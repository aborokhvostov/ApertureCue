import Foundation

/// Ambient and directional diffuse shading in the model's coordinate system.
public struct OBJLighting: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Direction from the model towards the light.
    public var direction: Point3
    public var ambient: Double
    public var diffuse: Double

    public init(enabled: Bool = false, direction: Point3 = Point3(0.4, 0.6, 1),
                ambient: Double = 0.25, diffuse: Double = 0.75) {
        self.enabled = enabled
        self.direction = direction
        self.ambient = ambient
        self.diffuse = diffuse
    }

    public func normalizedDirection() throws -> Point3 {
        try direction.normalizedOBJDirection()
    }

    public func validate() throws {
        guard (0...1).contains(ambient), (0...1).contains(diffuse) else {
            throw Scene3DError.invalid("live OBJ ambient and diffuse light must be within 0…1")
        }
        _ = try normalizedDirection()
    }
}

/// A mesh embedded in a project and projected at render time.
public struct LiveOBJScene: Codable, Equatable, Sendable {
    public static let maximumTriangles = 20_000
    public static let maximumVertices = maximumTriangles * 3

    public var name: String
    public var mesh: OBJMesh
    public var camera: Camera3D
    public var mediaID: UUID?
    /// Nil draws the scene on every output. The editor previews every route.
    public var outputID: UUID?
    public var lighting: OBJLighting

    public init(name: String, mesh: OBJMesh, camera: Camera3D, mediaID: UUID? = nil, outputID: UUID? = nil,
                lighting: OBJLighting = .init()) {
        self.name = name
        self.mesh = mesh
        self.camera = camera
        self.mediaID = mediaID
        self.outputID = outputID
        self.lighting = lighting
    }

    private enum CodingKeys: String, CodingKey { case name, mesh, camera, mediaID, outputID, lighting }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, legacyUnlit: false) }

    init(from decoder: Decoder, legacyUnlit: Bool) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        name = try fields.decode(String.self, forKey: .name)
        mesh = try OBJMesh(from: fields.superDecoder(forKey: .mesh), legacyUnlit: legacyUnlit)
        camera = try fields.decode(Camera3D.self, forKey: .camera)
        mediaID = try fields.decodeIfPresent(UUID.self, forKey: .mediaID)
        outputID = try fields.decodeIfPresent(UUID.self, forKey: .outputID)
        lighting = legacyUnlit ? .init() : try fields.decodeIfPresent(OBJLighting.self, forKey: .lighting) ?? .init()
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(name, forKey: .name)
        try fields.encode(mesh, forKey: .mesh)
        try fields.encode(camera, forKey: .camera)
        try fields.encodeIfPresent(mediaID, forKey: .mediaID)
        try fields.encodeIfPresent(outputID, forKey: .outputID)
        if lighting != .init() { try fields.encode(lighting, forKey: .lighting) }
    }

    func withoutLighting() -> Self {
        var scene = self
        scene.lighting = .init()
        for i in scene.mesh.vertices.indices where scene.mesh.vertices[i].normal != nil {
            scene.mesh.vertices[i].normal = nil
        }
        return scene
    }

    public static func framed(name: String, mesh: OBJMesh, mediaID: UUID? = nil, outputID: UUID? = nil,
                              aspect: Double = 16.0 / 9.0) throws -> Self {
        guard aspect.isFinite, (1e-6...1e6).contains(aspect) else {
            throw Scene3DError.invalid("live OBJ camera aspect is outside the working range")
        }
        let bounds = try validatedBounds(of: mesh)
        let center = Point3(
            bounds.minimum.x + (bounds.maximum.x - bounds.minimum.x) / 2,
            bounds.minimum.y + (bounds.maximum.y - bounds.minimum.y) / 2,
            bounds.minimum.z + (bounds.maximum.z - bounds.minimum.z) / 2
        )
        let half = bounds.maximum - center
        let radius = max(hypot(hypot(half.x, half.y), half.z), 1e-7)
        let view: (back: Point3, horizontal: Double, vertical: Double, depth: Double)
        if half.y < 0.05 * min(half.x, half.z) {
            // Look down at a nearly horizontal model without lining up the
            // camera with its world-up vector.
            view = (Point3(0, 0.8, 0.6), half.x, 0.6 * half.y + 0.8 * half.z, 0.8 * half.y + 0.6 * half.z)
        } else if half.x < 0.05 * min(half.y, half.z) {
            view = (Point3(1, 0, 0), half.z, half.y, half.x)
        } else {
            view = (Point3(0, 0, 1), half.x, half.y, half.z)
        }
        let halfFOVTangent = tan(Double.pi / 6)
        // Frame the bounds' nearest face as well as its center. Narrow routes
        // need additional distance to keep horizontal geometry inside the view.
        let framedDistance = view.depth + 1.35 * max(view.horizontal / aspect, view.vertical) / halfFOVTangent
        let distance = max(radius * 2.6, framedDistance)
        let near = max(1e-9, radius / 100, (distance - radius) / 100)
        let position = Point3(center.x + view.back.x * distance, center.y + view.back.y * distance, center.z + view.back.z * distance)
        let camera = Camera3D(position: position,
                              target: center, aspect: aspect, near: near, far: max(radius * 20, distance + radius * 2))
        let scene = Self(name: name, mesh: mesh, camera: camera, mediaID: mediaID, outputID: outputID)
        try scene.validateCameraAndName()
        return scene
    }

    public func validate() throws {
        try validateCameraAndName()
        try lighting.validate()
        _ = try Self.validatedBounds(of: mesh)
    }

    private func validateCameraAndName() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 4096, !name.contains("\0") else {
            throw Scene3DError.invalid("live OBJ scene requires a name up to 4096 bytes")
        }
        try camera.validate()
        let boundedVectors = [camera.position, camera.target, camera.up]
        guard boundedVectors.allSatisfy({ max(abs($0.x), abs($0.y), abs($0.z)) <= 1e10 }),
              camera.near >= 1e-9, camera.far <= 1e12,
              camera.far - camera.near >= camera.near * 1e-6 else {
            throw Scene3DError.invalid("live OBJ camera vectors or clipping range exceed the working limits")
        }
    }

    public static func validatedBounds(of mesh: OBJMesh) throws -> (minimum: Point3, maximum: Point3) {
        guard let first = mesh.vertices.first, mesh.vertices.count <= maximumVertices,
              !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3),
              mesh.indices.count / 3 <= maximumTriangles else {
            throw Scene3DError.invalid("live OBJ supports 1…\(maximumTriangles) triangles and up to \(maximumVertices) vertices")
        }
        var minimum = first.position
        var maximum = first.position
        for vertex in mesh.vertices {
            let p = vertex.position
            guard p.isFinite, max(abs(p.x), abs(p.y), abs(p.z)) <= 1e9 else {
                throw Scene3DError.invalid("live OBJ vertex is outside the finite working range")
            }
            if let uv = vertex.uv {
                guard uv.x.isFinite, uv.y.isFinite, max(abs(uv.x), abs(uv.y)) <= 1e9 else {
                    throw Scene3DError.invalid("live OBJ texture coordinate is outside the finite working range")
                }
            }
            if let normal = vertex.normal, !normal.isOBJDirection {
                throw Scene3DError.invalid("live OBJ vertex normal is not a finite, nonzero direction in the working range")
            }
            minimum = Point3(min(minimum.x, p.x), min(minimum.y, p.y), min(minimum.z, p.z))
            maximum = Point3(max(maximum.x, p.x), max(maximum.y, p.y), max(maximum.z, p.z))
        }
        for index in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Int(mesh.indices[index])
            let b = Int(mesh.indices[index + 1])
            let c = Int(mesh.indices[index + 2])
            guard max(a, b, c) < mesh.vertices.count else {
                throw Scene3DError.invalid("live OBJ triangle references a nonexistent vertex")
            }
            let origin = mesh.vertices[a].position
            let u = mesh.vertices[b].position - origin
            let v = mesh.vertices[c].position - origin
            let cross = Point3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            guard cross.x != 0 || cross.y != 0 || cross.z != 0 else {
                throw Scene3DError.invalid("live OBJ triangle has zero area")
            }
        }
        return (minimum, maximum)
    }
}
