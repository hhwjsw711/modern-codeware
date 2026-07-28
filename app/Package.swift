// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ModernCodeware",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "ModernCodeware",
            path: "Sources/ModernCodeware"
        )
    ]
)
