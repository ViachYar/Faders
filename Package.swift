// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Faders",
    platforms: [.macOS("14.4")],
    targets: [
        // Realtime code is plain C: no locks, allocation, ARC or runtime calls on the audio thread.
        .target(name: "RenderCore", cSettings: [.unsafeFlags(["-O2"])]),
        .target(name: "MixerCore", dependencies: ["RenderCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Faders", dependencies: ["MixerCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Plain executable, because XCTest does not ship with the Command Line Tools.
        .executableTarget(name: "faders-checks", dependencies: ["MixerCore", "RenderCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
