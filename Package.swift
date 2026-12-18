// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AndroidMirroring",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "AndroidMirroring",
            path: "Sources/AndroidMirroring",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
