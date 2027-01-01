// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacTV",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacTV", targets: ["MacTV"]),
        .library(name: "DockTile", type: .dynamic, targets: ["DockTile"]),
    ],
    dependencies: [
        // Opt-in, anonymous usage analytics (off until the user agrees). https://telemetrydeck.com
        // Vendored in Packages/TelemetryDeck: see its Package.swift for why.
        .package(path: "Packages/TelemetryDeck"),
    ],
    targets: [
        // The app icons people can choose, shared by the app and its Dock tile plug-in.
        .target(name: "AppIcons", path: "Sources/AppIcons"),
        .executableTarget(
            name: "MacTV",
            dependencies: ["AppIcons", .product(name: "TelemetryDeck", package: "TelemetryDeck")],
            path: "Sources/MacTV",
            exclude: ["DesignSystem/InputHints.md"],
            // The phone remote's web page (Features/Remote/RemotePage.swift serves it).
            resources: [.copy("Features/Remote/Page")]
        ),
        // Keeps the chosen icon in the Dock while Mac TV is closed; build.sh makes it a plug-in.
        .target(name: "DockTile", dependencies: ["AppIcons"], path: "Sources/DockTile", exclude: ["Info.plist"]),
        .testTarget(name: "MacTVTests", dependencies: ["MacTV", "AppIcons"], path: "Tests/MacTVTests")
    ]
)
