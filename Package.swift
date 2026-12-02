// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "tabswitcher",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "tabswitcher",
            path: "Sources/tabswitcher",
            linkerSettings: [
                .unsafeFlags(["-F/System/Library/PrivateFrameworks", "-framework", "SkyLight"]),
                .linkedFramework("ScreenCaptureKit"),
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
