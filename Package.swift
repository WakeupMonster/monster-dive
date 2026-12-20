// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MonsterDive",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MonsterDive",
            path: "Sources/MonsterDive",
            linkerSettings: [
                .linkedFramework("AppKit"), .linkedFramework("AVFoundation"),
                .linkedFramework("ScreenCaptureKit"), .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
            ]
        )
    ]
)
