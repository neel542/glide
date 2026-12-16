// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Glide",
    platforms: [.macOS(.v14)],
    dependencies: [
        // speech in and out on the Neural Engine; pinned to the commit the speed test measured
        .package(url: "https://github.com/FluidInference/FluidAudio.git", revision: "e2097ea7cca9e1457c927d16e3aea97053f0e3b0"),
    ],
    targets: [
        .target(name: "GlideCore"),
        .target(name: "GlideHUD"),
        .target(name: "GlideVoice", dependencies: ["GlideCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        .target(name: "GlideMCP"),
        .executableTarget(name: "Glide", dependencies: ["GlideCore", "GlideHUD", "GlideVoice", "GlideMCP"]),
        // Without Xcode (Command Line Tools only) the compiler finds the test macros on some runs and not on others, so point at them.
        .testTarget(name: "GlideCoreTests", dependencies: ["GlideCore"], swiftSettings: [
            .unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"]),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
