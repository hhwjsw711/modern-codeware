// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ModernCodeware",
    platforms: [.macOS("26.0")],
    dependencies: [
        // On-device speech-to-text via CoreML on the Neural Engine — replaces the fal hosted
        // ASR. No API key, no upload, ~0.2–0.8s. Same package parrot uses.
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
    ],
    targets: [
        .executableTarget(
            name: "ModernCodeware",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            path: "Sources/ModernCodeware"
        )
    ]
)
