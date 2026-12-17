// swift-tools-version:5.9
// Builds the Foundation-only core so its tests also run on Linux (CI and local). The iOS app
// compiles the same sources directly through project.yml.
import PackageDescription

let package = Package(
    name: "PillpackKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PillpackKit", targets: ["PillpackKit"])],
    targets: [
        .target(name: "PillpackKit", path: "PillpackKit"),
        .testTarget(name: "PillpackKitTests", dependencies: ["PillpackKit"], path: "PillpackKitTests"),
    ]
)
