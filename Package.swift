// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Silt",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "SiltCore"),
        .executableTarget(name: "Silt", dependencies: ["SiltCore"]),
        .testTarget(name: "SiltCoreTests", dependencies: ["SiltCore"]),
        .testTarget(name: "SiltTests", dependencies: ["Silt", "SiltCore"]),
    ]
)
