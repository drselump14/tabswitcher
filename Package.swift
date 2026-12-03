// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "tabswitcher",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "tabswitcher",
            dependencies: ["Yams"],
            path: "Sources/tabswitcher",
            linkerSettings: [
                .unsafeFlags(["-F/System/Library/PrivateFrameworks", "-framework", "SkyLight"]),
                .linkedFramework("ScreenCaptureKit"),
            ]
        ),
        .testTarget(
            name: "tabswitcherTests",
            dependencies: ["tabswitcher"],
            path: "Tests/tabswitcherTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
