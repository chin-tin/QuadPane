// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "QuadPane",
    platforms: [.macOS(.v12)],
    targets: [
        .executableTarget(
            name: "QuadPane",
            path: "Sources/QuadPane"
        )
    ]
)
