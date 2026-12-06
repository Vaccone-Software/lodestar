// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "lodestar-vm",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "lodestar-vm", path: "Sources/lodestar-vm"),
    ],
)
