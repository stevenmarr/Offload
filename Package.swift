// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Offload",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OffloadCore", targets: ["OffloadCore"]),
        .executable(name: "offload", targets: ["offload"])
    ],
    targets: [
        .target(
            name: "OffloadCore",
            path: "Sources/OffloadCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(name: "offload", dependencies: ["OffloadCore"], path: "Sources/offload"),
        .testTarget(name: "OffloadCoreTests", dependencies: ["OffloadCore"], path: "Tests/OffloadCoreTests")
    ]
)
