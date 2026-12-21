// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "NavigatorKit",
    platforms: [
        .iOS(.v18),
        .tvOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "NavigatorKit", targets: ["NavigatorKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jellyfin/jellyfin-sdk-swift", exact: "3.4.0"),
    ],
    targets: [
        .target(
            name: "NavigatorKit",
            dependencies: [
                .product(name: "JellyfinAPI", package: "jellyfin-sdk-swift"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "NavigatorKitTests",
            dependencies: ["NavigatorKit"]
        ),
    ]
)
