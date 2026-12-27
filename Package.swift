// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CellUse",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CellUse", targets: ["CellUse"]),
        .library(name: "CellUseTunnel", targets: ["CellUseTunnel"]),
        .library(name: "MuseLink", targets: ["MuseLink"])
    ],
    targets: [
        .target(name: "CellUse"),
        .target(name: "CellUseTunnel"),
        // The Muse protocol code is taken unchanged from a Swift 5 project.
        .target(name: "MuseLink", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MuseLinkTests", dependencies: ["MuseLink"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "CellUseTests", dependencies: ["CellUse"]),
        .testTarget(name: "CellUseTunnelTests", dependencies: ["CellUseTunnel"])
    ]
)
