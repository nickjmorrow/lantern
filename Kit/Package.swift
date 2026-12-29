// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LightsKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "LightsKit", targets: ["LightsKit"])],
    targets: [
        .target(name: "LightsKit", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "LightsKitTests", dependencies: ["LightsKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
