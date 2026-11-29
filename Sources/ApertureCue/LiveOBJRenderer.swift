#if os(macOS)
import Metal
import MappingCore
import simd

/// One depth-tested scene rendered over the ordinary 2D composition. Geometry
/// stays in model space and is uploaded only when the mesh changes.
final class LiveOBJPass {
    private struct Vertex {
        let position: SIMD4<Float>
        let uv: SIMD2<Float>
        let normal: SIMD3<Float>
        let faceNormal: SIMD3<Float>
    }

    private struct Sampling {
        var mediaX: SIMD4<Float>
        var mediaY: SIMD4<Float>
        var blendX: SIMD4<Float>
        var blendY: SIMD4<Float>
        var lightDirection: SIMD4<Float> = .zero
        var lightLevels: SIMD4<Float> = .zero
    }

    private struct Geometry: @unchecked Sendable {
        let mesh: OBJMesh
        let origin: SIMD3<Double>
        let vertices: MTLBuffer
        let lease: CompositionGPUBudget.Lease
    }

    private struct State {
        let pipeline: MTLRenderPipelineState
        let depth: MTLDepthStencilState
    }

    private let device: MTLDevice
    private var geometry: Geometry?
    private lazy var state = Result { try makeState() }

    init(device: MTLDevice) { self.device = device }

    func removeGeometry() { geometry = nil }

    func encode(_ scene: LiveOBJScene, into color: MTLTexture, command: MTLCommandBuffer,
                resources: MediaFrameResources, fallback: MTLTexture, leases: CompositionGPULeases) throws {
        let state = try state.get()
        let geometry = try prepare(scene.mesh)
        var clip = try Self.clipTransform(scene.camera, origin: geometry.origin)
        try leases.reserve(color.width * color.height * MemoryLayout<Float>.stride)
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float,
            width: color.width, height: color.height, mipmapped: false)
        // Apple GPUs can keep this transient attachment in tile memory. Other
        // supported Metal devices use a private texture with the same pass.
        depthDescriptor.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
        depthDescriptor.usage = .renderTarget
        guard let depth = device.makeTexture(descriptor: depthDescriptor) else {
            throw Scene3DError.invalid("live OBJ depth texture allocation failed")
        }

        let texture = scene.mediaID.flatMap { resources.textures[$0] }
        let transform = scene.mediaID.flatMap { resources.uv[$0] } ?? .identity
        let blend = scene.mediaID.flatMap { resources.blends[$0] }
        var sampling = Sampling(mediaX: transform.x, mediaY: transform.y,
                                blendX: blend?.uv.x ?? .zero, blendY: blend?.uv.y ?? .zero)
        sampling.mediaX.w = texture == nil ? 0 : 1
        sampling.blendX.w = blend?.weight ?? 0
        if scene.lighting.enabled {
            let direction = try scene.lighting.normalizedDirection()
            sampling.lightDirection = SIMD4(Float(direction.x), Float(direction.y), Float(direction.z), 1)
            sampling.lightLevels = SIMD4(Float(scene.lighting.ambient), Float(scene.lighting.diffuse), 0, 0)
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw Scene3DError.invalid("live OBJ depth encoder unavailable")
        }
        encoder.label = "ApertureCue live OBJ"
        encoder.setRenderPipelineState(state.pipeline)
        encoder.setDepthStencilState(state.depth)
        encoder.setDepthClipMode(.clip)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(geometry.vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&clip, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        encoder.setFragmentBytes(&sampling, length: MemoryLayout<Sampling>.stride, index: 0)
        encoder.setFragmentTexture(texture ?? fallback, index: 0)
        encoder.setFragmentTexture(blend?.texture ?? fallback, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: geometry.mesh.indices.count)
        encoder.endEncoding()
        // Retain the geometry's budget lease if a new model replaces it before
        // the in-flight command finishes consuming the old vertex buffer.
        command.addCompletedHandler { _ in withExtendedLifetime(geometry) {} }
    }

    private func prepare(_ mesh: OBJMesh) throws -> Geometry {
        if let geometry, Self.sharesStorage(mesh.vertices, geometry.mesh.vertices),
           Self.sharesStorage(mesh.indices, geometry.mesh.indices) { return geometry }

        let bounds = try LiveOBJScene.validatedBounds(of: mesh)
        let origin = (Self.vector(bounds.minimum) + Self.vector(bounds.maximum)) * 0.5
        let lease = try CompositionGPUBudget.shared.reserve(mesh.indices.count * MemoryLayout<Vertex>.stride)
        var packed: [Vertex] = []
        packed.reserveCapacity(mesh.indices.count)
        let defaultUV: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1)]
        for first in stride(from: 0, to: mesh.indices.count, by: 3) {
            let face = mesh.indices[first..<(first + 3)].map { mesh.vertices[Int($0)] }
            let useAuthoredUV = face.allSatisfy { $0.uv != nil }
            let a = Self.vector(face[0].position)
            let faceNormal = Self.unitNormal(simd_cross(Self.vector(face[1].position) - a, Self.vector(face[2].position) - a))
            for (corner, vertex) in face.enumerated() {
                let p = Self.vector(vertex.position) - origin
                let uv = (useAuthoredUV ? vertex.uv : nil).map { SIMD2(Float($0.x), Float(1 - $0.y)) } ?? defaultUV[corner]
                let normal = vertex.normal.map { Self.unitNormal(Self.vector($0)) } ?? faceNormal
                packed.append(Vertex(position: SIMD4(Float(p.x), Float(p.y), Float(p.z), 1),
                                     uv: uv, normal: normal, faceNormal: faceNormal))
            }
        }
        guard let buffer = device.makeBuffer(bytes: packed, length: lease.bytes, options: .storageModeShared) else {
            throw Scene3DError.invalid("live OBJ vertex buffer allocation failed")
        }
        buffer.label = "ApertureCue live OBJ vertices"
        let prepared = Geometry(mesh: mesh, origin: origin, vertices: buffer, lease: lease)
        geometry = prepared
        return prepared
    }

    /// The cache retains the arrays, so mutations copy their storage before
    /// changing it. Compare both bases and counts without scanning the mesh.
    private static func sharesStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { lhs.baseAddress == $0.baseAddress }
        }
    }

    private static func vector(_ point: Point3) -> SIMD3<Double> { SIMD3(point.x, point.y, point.z) }

    private static func unitNormal(_ value: SIMD3<Double>) -> SIMD3<Float> {
        // Scale before taking the norm so that tiny, valid faces keep their direction.
        let scale = max(abs(value.x), abs(value.y), abs(value.z))
        guard scale > 0 else { return SIMD3(0, 0, 1) }
        let normal = simd_normalize(value / scale)
        return SIMD3(Float(normal.x), Float(normal.y), Float(normal.z))
    }

    private static func clipTransform(_ camera: Camera3D, origin: SIMD3<Double>) throws -> simd_float4x4 {
        try camera.validate()
        let position = vector(camera.position) - origin
        let forward = simd_normalize(vector(camera.target) - vector(camera.position))
        let right = simd_normalize(simd_cross(forward, vector(camera.up)))
        let up = simd_cross(right, forward)
        let verticalScale = 1 / tan(camera.verticalFOV * .pi / 360)
        let horizontal = right * (verticalScale / camera.aspect)
        let vertical = up * verticalScale
        let depthScale = camera.far / (camera.far - camera.near)
        let depth = forward * depthScale
        // Clip uses w = positive camera-space distance. Metal then maps near
        // to z/w = 0 and far to z/w = 1 and perspective-interpolates the UV.
        let x = SIMD4(Float(horizontal.x), Float(vertical.x), Float(depth.x), Float(forward.x))
        let y = SIMD4(Float(horizontal.y), Float(vertical.y), Float(depth.y), Float(forward.y))
        let z = SIMD4(Float(horizontal.z), Float(vertical.z), Float(depth.z), Float(forward.z))
        let offset = SIMD4(Float(-simd_dot(horizontal, position)), Float(-simd_dot(vertical, position)),
                           Float(-simd_dot(depth, position) - depthScale * camera.near), Float(-simd_dot(forward, position)))
        guard [x, y, z, offset].allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }) else {
            throw Scene3DError.invalid("live OBJ clip matrix exceeds rendering range")
        }
        return simd_float4x4(columns: (x, y, z, offset))
    }

    private func makeState() throws -> State {
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "ApertureCue live OBJ"
        descriptor.vertexFunction = library.makeFunction(name: "liveOBJVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "liveOBJFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: depthDescriptor) else {
            throw Scene3DError.invalid("live OBJ depth state unavailable")
        }
        return State(pipeline: pipeline, depth: depth)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    \(MetalRenderer.mediaSampleShaderSource)
    struct OBJVertex { float4 position; float2 uv; float3 normal; float3 faceNormal; };
    struct OBJFragment { float4 position [[position]]; float2 uv; float3 normal; float3 faceNormal [[flat]]; };
    struct OBJSampling {
        float4 mediaX; float4 mediaY; float4 blendX; float4 blendY;
        float4 lightDirection; float4 lightLevels;
    };

    vertex OBJFragment liveOBJVertex(const device OBJVertex* vertices [[buffer(0)]],
                                     constant float4x4& transform [[buffer(1)]], uint id [[vertex_id]]) {
        OBJVertex input = vertices[id];
        return {transform * input.position, input.uv, input.normal, input.faceNormal};
    }

    fragment float4 liveOBJFragment(OBJFragment in [[stage_in]], constant OBJSampling& s [[buffer(0)]],
                                    texture2d<float> image [[texture(0)]], texture2d<float> nextImage [[texture(1)]]) {
        float3 rgb;
        if (s.mediaX.w == 0.0) {
            float2 cell = floor(clamp(in.uv, 0.0, 1.0) * 12.0);
            float shade = fmod(cell.x + cell.y, 2.0) < 0.5 ? 0.25 : 0.78;
            rgb = float3(shade);
        } else {
            float4 color = apertureSampleMedia(image, nextImage, in.uv, s.mediaX, s.mediaY, s.blendX, s.blendY);
            if (color.a < 0.5) discard_fragment();
            rgb = color.rgb;
        }
        if (s.lightDirection.w != 0.0) {
            float lengthSquared = dot(in.normal, in.normal);
            float3 normal = lengthSquared > 1e-8 ? in.normal * rsqrt(lengthSquared) : in.faceNormal;
            float lambert = max(dot(normal, s.lightDirection.xyz), 0.0);
            rgb *= saturate(s.lightLevels.x + s.lightLevels.y * lambert);
        }
        return float4(rgb, 1.0);
    }
    """
}
#endif
