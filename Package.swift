// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AIPokeToken",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "PokeTokenCore",
            resources: [.process("Resources"), .copy("Sprites")]
        ),
        .executableTarget(
            name: "PokeTokenBar",
            dependencies: ["PokeTokenCore"]
        ),
        .testTarget(
            name: "PokeTokenCoreTests",
            dependencies: ["PokeTokenCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
