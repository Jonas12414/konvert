// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Konvert",
    platforms: [
        .macOS(.v14),
    ],
    targets: [
        // UI-free conversion engine. Everything the app can do must be reachable from here.
        .target(name: "KonvertCore"),
        .executableTarget(
            name: "Konvert",
            dependencies: ["KonvertCore"]
        ),
        .executableTarget(
            name: "konvert-cli",
            dependencies: ["KonvertCore"]
        ),
        .testTarget(
            name: "KonvertCoreTests",
            dependencies: ["KonvertCore"]
        ),
    ]
)
