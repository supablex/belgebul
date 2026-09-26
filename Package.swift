// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "BelgeBul",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "BelgeBul", targets: ["BelgeBul"]), .library(name: "BelgeBulCore", targets: ["BelgeBulCore"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "BelgeBulCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "BelgeBul", dependencies: ["BelgeBulCore"]),
        .testTarget(name: "BelgeBulCoreTests", dependencies: ["BelgeBulCore"])
    ]
)
