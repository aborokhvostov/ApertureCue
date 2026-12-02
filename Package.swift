// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ApertureCue",
    platforms: [.macOS(.v13)],
    products: [.library(name: "MappingCore", targets: ["MappingCore"]),
               .executable(name: "ApertureCue", targets: ["ApertureCue"]),
               .executable(name: "ApertureCueBridge", targets: ["ApertureCueBridge"])],
    targets: [
        .target(name: "MappingCore"),
        .executableTarget(name: "ApertureCue", dependencies: ["MappingCore"]),
        .executableTarget(name: "ApertureCueBridge", dependencies: ["MappingCore"]),
        .testTarget(name: "MappingCoreTests", dependencies: ["MappingCore"])
    ]
)
