// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "NavigatorPlayer",
    platforms: [
        .iOS(.v18),
        .tvOS(.v18),
        // For `swift test` on the Mac. The app ships on iOS and tvOS only.
        .macOS(.v15),
    ],
    products: [
        .library(name: "NavigatorPlayer", targets: ["NavigatorPlayer"]),
    ],
    dependencies: [
        .package(path: "../NavigatorKit"),
        // Default traits only, as in the mobile and desktop apps. The TrueHD and
        // DTS:X height channels and the Dolby Vision FEL options are separate
        // traits that may need patent licences; see apple/README.md.
        .package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.79.1"),
    ],
    targets: [
        // Rules with no engine or UI: clocks, timeline math, layout, track
        // names, subtitle style and preview planning. Tested on the Mac.
        .target(
            name: "NavigatorPlayerCore"
        ),
        // The `PlayerEngine` protocol, the AetherEngine and AVPlayer adapters,
        // their video surfaces and the preview loaders.
        .target(
            name: "NavigatorPlayer",
            dependencies: [
                "NavigatorPlayerCore",
                .product(name: "NavigatorKit", package: "NavigatorKit"),
                .product(name: "AetherEngine", package: "AetherEngine"),
            ]
        ),
        .testTarget(
            name: "NavigatorPlayerCoreTests",
            dependencies: ["NavigatorPlayerCore"]
        ),
    ]
)
