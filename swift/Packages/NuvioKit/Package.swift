// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "NuvioKit",
    platforms: [
        .iOS(.v18),
        .tvOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "NuvioKit", targets: ["NuvioKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.1"),
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", exact: "1.10.0"),
    ],
    targets: [
        // QuickJS-ng 0.19.0 (MIT), unchanged, plus shim.c.
        .target(
            name: "CQuickJS",
            exclude: ["LICENSE"],
            cSettings: [
                .define("_GNU_SOURCE"),
                .define("QUICKJS_NG_BUILD"),
            ]
        ),
        .target(
            name: "NuvioKit",
            dependencies: ["CQuickJS", "SwiftSoup", "CryptoSwift"]
        ),
        .testTarget(
            name: "NuvioKitTests",
            dependencies: ["NuvioKit"]
        ),
    ]
)
