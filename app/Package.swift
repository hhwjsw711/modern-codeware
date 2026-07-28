// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ModernCodeware",
    platforms: [.macOS("26.0")],
    dependencies: [
        // Pinned exactly: v0.15.5 carried a breaking DownloadUtils -> ModelHub
        // rename, so a range would silently move under us.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.15.5"),
    ],
    targets: [
        .executableTarget(
            name: "ModernCodeware",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/ModernCodeware"
        )
    ]
)
