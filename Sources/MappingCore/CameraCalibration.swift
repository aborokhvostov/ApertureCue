import Foundation

public struct CameraCalibrationPair: Codable, Equatable, Sendable {
    public let world: Point3
    public let pixel: Point2

    public init(world: Point3, pixel: Point2) {
        self.world = world
        self.pixel = pixel
    }
}

/// Pixel coordinates use a continuous image plane with a top-left origin.
public struct CameraCalibrationInput: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let pairs: [CameraCalibrationPair]

    public init(width: Int, height: Int, pairs: [CameraCalibrationPair]) {
        self.width = width
        self.height = height
        self.pairs = pairs
    }
}

public struct CameraCalibrationResult: Sendable {
    public let camera: CalibratedCamera
    public let rmsPixels: Double
    public let maxErrorPixels: Double
    public let pairCount: Int
}

/// A fitted projective pinhole camera in the original model's coordinate system.
/// World centering remains explicit to preserve precision for translated models.
public struct CalibratedCamera: Equatable, Sendable {
    fileprivate let center: Point3
    fileprivate let worldFactor: Double
    fileprivate let matrix: [Double]
    fileprivate let depthNormal: Double

    /// Coordinates are normalized to the image dimensions. Points behind the
    /// camera or on its near plane are clipped. Offscreen points are retained.
    public func project(_ point: Point3) throws -> ProjectedPoint? {
        guard point.isFinite else { throw Scene3DError.invalid("non-finite projected point") }
        let x = (point.x - center.x) * worldFactor
        let y = (point.y - center.y) * worldFactor
        let z = (point.z - center.z) * worldFactor
        let w = matrix[8] * x + matrix[9] * y + matrix[10] * z + matrix[11]
        let normalizedDepth = w / depthNormal
        guard normalizedDepth.isFinite else { throw Scene3DError.invalid("non-finite calibrated depth") }
        guard normalizedDepth > 1e-8 else { return nil }
        let outputX = (matrix[0] * x + matrix[1] * y + matrix[2] * z + matrix[3]) / w
        let outputY = (matrix[4] * x + matrix[5] * y + matrix[6] * z + matrix[7]) / w
        let depth = normalizedDepth / worldFactor
        guard outputX.isFinite, outputY.isFinite, depth.isFinite else {
            throw Scene3DError.invalid("non-finite calibrated projection")
        }
        return ProjectedPoint(x: outputX, y: outputY, depth: depth)
    }
}

public enum CameraCalibration {
    public static let maximumRMSPixels = 2.0
    public static let maximumErrorPixels = 6.0

    /// Normalized direct linear transform with a bounded one-sided Jacobi SVD.
    /// Fits a single camera to every supplied pair and checks reprojection error
    /// in original image pixels. Lens distortion is outside this pinhole model.
    public static func fit(_ input: CameraCalibrationInput) throws -> CameraCalibrationResult {
        guard (1...16_384).contains(input.width), (1...16_384).contains(input.height) else {
            throw Scene3DError.invalid("calibration image dimensions must be 1…16384 pixels")
        }
        let pairs = input.pairs
        let width = Double(input.width), height = Double(input.height)
        guard (6...256).contains(pairs.count) else {
            throw Scene3DError.invalid("calibration requires 6…256 3D/pixel pairs")
        }
        try validatePairs(pairs, width: width, height: height)
        let normal = try Normalization(pairs)
        var columns = Array(repeating: [Double](), count: 12)
        for i in columns.indices { columns[i].reserveCapacity(pairs.count * 2) }
        for pair in pairs {
            let world = normal.worldCoordinates(pair.world)
            let u = (pair.pixel.x - normal.pixelCenter.x) * normal.imageFactor
            let v = (pair.pixel.y - normal.pixelCenter.y) * normal.imageFactor
            for (i, coordinate) in world.enumerated() {
                columns[i].append(coordinate)
                columns[i].append(0)
                columns[i + 4].append(0)
                columns[i + 4].append(coordinate)
                columns[i + 8].append(-u * coordinate)
                columns[i + 8].append(-v * coordinate)
            }
        }

        var matrix = try smallestRightVector(columns)
        let rowX = rowNorm(matrix, offset: 0), rowY = rowNorm(matrix, offset: 4)
        let depthNormal = rowNorm(matrix, offset: 8)
        let determinant = matrix[0] * (matrix[5] * matrix[10] - matrix[6] * matrix[9])
            - matrix[1] * (matrix[4] * matrix[10] - matrix[6] * matrix[8])
            + matrix[2] * (matrix[4] * matrix[9] - matrix[5] * matrix[8])
        guard min(rowX, rowY, depthNormal) > 1e-10,
              abs(determinant) > (rowX * rowY * depthNormal) * 1e-7 else {
            throw Scene3DError.invalid("calibration could not recover a finite pinhole camera")
        }
        // The null vector has arbitrary sign. All visible landmarks must lie
        // on the same side of the camera plane after selecting that sign.
        let world = normal.worldCoordinates(pairs[0].world)
        let firstDepth = zip(matrix[8..<12], world).reduce(0.0) { $0 + $1.0 * $1.1 }
        if firstDepth < 0 { matrix = matrix.map { -$0 } }
        for i in 0..<4 {
            matrix[i] = (matrix[i] / normal.imageFactor + normal.pixelCenter.x * matrix[i + 8]) / width
            matrix[i + 4] = (matrix[i + 4] / normal.imageFactor + normal.pixelCenter.y * matrix[i + 8]) / height
        }
        let camera = CalibratedCamera(center: normal.worldCenter, worldFactor: normal.worldFactor,
                                      matrix: matrix, depthNormal: depthNormal)
        return try residuals(camera, pairs: pairs, width: width, height: height)
    }

    private static func validatePairs(_ pairs: [CameraCalibrationPair], width: Double, height: Double) throws {
        for (i, pair) in pairs.enumerated() {
            let world = pair.world, pixel = pair.pixel
            guard world.isFinite, max(abs(world.x), abs(world.y), abs(world.z)) <= 1e9,
                  (0...width).contains(pixel.x), (0...height).contains(pixel.y) else {
                throw Scene3DError.invalid("calibration pair \(i + 1) has invalid world coordinates or pixels outside the image")
            }
            guard !pairs[..<i].contains(where: { $0.world == world || $0.pixel == pixel }) else {
                throw Scene3DError.invalid("calibration pair \(i + 1) repeats a world or pixel position")
            }
        }
    }

    private struct Normalization {
        let worldCenter: Point3
        let pixelCenter: Point2
        let worldFactor: Double
        let imageFactor: Double

        init(_ pairs: [CameraCalibrationPair]) throws {
            var world = Point3(0, 0, 0)
            var image = Point2(0, 0)
            let count = Double(pairs.count)
            for pair in pairs {
                world.x += pair.world.x / count
                world.y += pair.world.y / count
                world.z += pair.world.z / count
                image.x += pair.pixel.x / count
                image.y += pair.pixel.y / count
            }
            worldCenter = world
            pixelCenter = image
            var worldMeanSquared = 0.0
            var pixelMeanSquared = 0.0
            for pair in pairs {
                let delta = pair.world - world
                let dx = pair.pixel.x - image.x, dy = pair.pixel.y - image.y
                worldMeanSquared += (delta.x * delta.x + delta.y * delta.y + delta.z * delta.z) / count
                pixelMeanSquared += (dx * dx + dy * dy) / count
            }
            guard worldMeanSquared > 1e-20, pixelMeanSquared > 1e-12 else {
                throw Scene3DError.invalid("calibration landmarks need measurable spread in world and image coordinates")
            }
            worldFactor = sqrt(3 / worldMeanSquared)
            imageFactor = sqrt(2 / pixelMeanSquared)
        }

        func worldCoordinates(_ point: Point3) -> [Double] {
            let delta = point - worldCenter
            return [delta.x * worldFactor, delta.y * worldFactor, delta.z * worldFactor, 1]
        }
    }

    private static func rowNorm(_ matrix: [Double], offset: Int) -> Double {
        hypot(hypot(matrix[offset], matrix[offset + 1]), matrix[offset + 2])
    }

    private static func residuals(_ camera: CalibratedCamera, pairs: [CameraCalibrationPair],
                                  width: Double, height: Double) throws -> CameraCalibrationResult {
        var meanSquared = 0.0, worst = 0.0
        for pair in pairs {
            guard let point = try camera.project(pair.world) else {
                throw Scene3DError.invalid("calibration places some landmarks behind the pinhole camera")
            }
            let error = hypot(point.x * width - pair.pixel.x, point.y * height - pair.pixel.y)
            meanSquared += error * error / Double(pairs.count)
            worst = max(worst, error)
        }
        let rms = sqrt(meanSquared)
        guard rms <= maximumRMSPixels, worst <= maximumErrorPixels else {
            throw Scene3DError.invalid(String(format: "calibration residual is too high (%.2f px RMS, %.2f px maximum)", rms, worst))
        }
        return CameraCalibrationResult(camera: camera, rmsPixels: rms, maxErrorPixels: worst, pairCount: pairs.count)
    }

    private static func smallestRightVector(_ input: [[Double]]) throws -> [Double] {
        let count = input.count
        var columns = input
        var vectors = input.indices.map { i in input.indices.map { j in i == j ? 1.0 : 0.0 } }
        let floorSquared = columns.map { dot($0, $0) }.max()! * 1e-28
        var converged = false
        for _ in 0..<64 {
            var rotated = false
            for i in 0..<count {
                for j in (i + 1)..<count {
                    let a = dot(columns[i], columns[i]), b = dot(columns[j], columns[j])
                    guard min(a, b) > floorSquared else { continue }
                    let cross = dot(columns[i], columns[j])
                    guard abs(cross) > sqrt(a * b) * 1e-12 else { continue }
                    let zeta = (b - a) / (2 * cross)
                    let tangent = (zeta >= 0 ? 1.0 : -1.0) / (abs(zeta) + hypot(1, zeta))
                    let cosine = 1 / hypot(1, tangent)
                    let sine = cosine * tangent
                    rotate(&columns, i, j, cosine: cosine, sine: sine)
                    rotate(&vectors, i, j, cosine: cosine, sine: sine)
                    rotated = true
                }
            }
            if !rotated { converged = true; break }
        }
        guard converged else { throw Scene3DError.invalid("calibration solver did not converge") }
        let norms = columns.map { dot($0, $0) }
        let order = norms.indices.sorted { norms[$0] < norms[$1] }
        guard norms[order[1]] > norms[order[count - 1]] * 1e-12,
              norms[order[1]] > norms[order[0]] * 4 else {
            throw Scene3DError.invalid("calibration pairs are coplanar or do not constrain a unique camera")
        }
        return vectors[order[0]]
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var sum = 0.0
        for i in a.indices { sum += a[i] * b[i] }
        return sum
    }

    private static func rotate(_ columns: inout [[Double]], _ i: Int, _ j: Int, cosine: Double, sine: Double) {
        var first = columns[i], second = columns[j]
        for k in first.indices {
            let oldFirst = first[k], oldSecond = second[k]
            first[k] = cosine * oldFirst - sine * oldSecond
            second[k] = sine * oldFirst + cosine * oldSecond
        }
        columns[i] = first
        columns[j] = second
    }
}
