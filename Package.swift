// swift-tools-version: 6.4
import PackageDescription

// The folders and the FrostCore module keep the names they had in Frost, which this app is forked from.
let package = Package(
    name: "menubar-manager",
    defaultLocalization: "en",
    platforms: [.macOS(.v27)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .target(name: "FrostCore", path: "Packages/FrostCore/Sources/FrostCore"),
        .executableTarget(
            name: "menubar-manager",
            dependencies: ["FrostCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Frost",
            // scripts/bundle.sh puts the strings into the app, where Bundle.main finds them.
            exclude: ["Resources"]
        ),
        .testTarget(name: "FrostCoreTests", dependencies: ["FrostCore"],
                    path: "Packages/FrostCore/Tests/FrostCoreTests"),
    ]
)
