// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Glide",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Glide", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "GlideTests", dependencies: ["Glide"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
