// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RingBar",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RingBarCore", targets: ["RingBarCore"]),
        .executable(name: "RingBar", targets: ["RingBar"]),
        .executable(name: "RingBarSnapshots", targets: ["RingBarSnapshots"]),
    ],
    targets: [
        .target(name: "RingBarCore"),
        .target(name: "RingBarUI", dependencies: ["RingBarCore"]),
        .executableTarget(name: "RingBar", dependencies: ["RingBarCore", "RingBarUI"]),
        .executableTarget(name: "RingBarSnapshots", dependencies: ["RingBarCore", "RingBarUI"]),
        .testTarget(name: "RingBarCoreTests", dependencies: ["RingBarCore"]),
    ]
)
