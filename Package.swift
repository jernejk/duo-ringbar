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
    dependencies: [
        .package(url: "https://github.com/GordonBeeming/mac-reactions", exact: "0.1.0"),
    ],
    targets: [
        .target(name: "RingBarCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "RingBarUI", dependencies: ["RingBarCore"]),
        .executableTarget(name: "RingBar", dependencies: [
            "RingBarCore", "RingBarUI", .product(name: "MacReactions", package: "mac-reactions"),
        ]),
        .executableTarget(name: "RingBarSnapshots", dependencies: ["RingBarCore", "RingBarUI"]),
        .testTarget(name: "RingBarCoreTests", dependencies: ["RingBarCore"]),
    ]
)
