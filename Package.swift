// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Glide",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit", exact: "1.1.1"),
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.7"),
    ],
    targets: [
        .target(name: "ObjCExceptionCatcher"),
        .executableTarget(name: "Glide", dependencies: [
            "ObjCExceptionCatcher",
            .product(name: "WhisperKit", package: "WhisperKit"),
            .product(name: "FluidAudio", package: "FluidAudio"),
        ], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "GlideTests", dependencies: ["Glide"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
